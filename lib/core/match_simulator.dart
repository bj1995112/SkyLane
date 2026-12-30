/// Match simulator （匹配模拟） evaluated against the *actual
/// compiled config* — the same `route.rules` list, in the same
/// order, that the kernel receives on connect (sniff, DNS hijack,
/// private-IP direct, custom rules, QUIC guard, policies sorted by
/// priority, `route.final`). Nothing here re-derives routing from
/// the policy model, so what the simulator shows is what the
/// kernel would do with the same inputs, modulo the inputs a
/// bare domain cannot decide.
///
/// Three-valued verdicts throughout: a rule whose fields need
/// information the user did not supply (resolved IP for a domain,
/// sniffed domain for a bare IP, port, package, Wi-Fi…) or whose
/// rule-set cache is missing/corrupt is [RulesetVerdict.unknown],
/// never silently treated as a miss. The result therefore says
/// "确定命中" only when every earlier rule definitely missed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'probe_auth.dart';
import 'ruleset_match.dart';
import 'ruleset_sources.dart';

/// One simulated connection. [domain] and [ip] are mutually
/// exclusive in practice (the user types one target); the other
/// fields are optional refinements.
class SimInput {
  const SimInput({
    this.domain,
    this.ip,
    this.port,
    this.network,
    this.protocol,
    this.packageName,
    this.processName,
    this.processPath,
    this.wifiSsid,
    this.sourceIp,
    this.sourcePort,
    this.resolvedIps = const <String>[],
    this.dnsMs,
    this.dnsError,
  });

  final String? domain;
  final String? ip;
  final int? port;

  /// `tcp` / `udp` when known.
  final String? network;

  /// Sniffed protocol (`tls`, `http`, `quic`, `dns`, `stun`…)
  /// when known.
  final String? protocol;
  final String? packageName;
  final String? processName;
  final String? processPath;
  final String? wifiSsid;
  final String? sourceIp;
  final int? sourcePort;

  /// Real DNS answers for [domain] (system resolver, see
  /// [resolveSimInput]); empty when not resolved / resolution
  /// failed. IP-based rules (geoip rule-sets, ip_cidr,
  /// ip_is_private) are judged against these, like the kernel
  /// judges the address it actually dials.
  final List<String> resolvedIps;

  /// DNS lookup time / failure reason, for the explanation.
  final int? dnsMs;
  final String? dnsError;

  /// Addresses IP rules judge: the literal IP, or every resolved
  /// address. Mixed outcomes across addresses stay unknown —
  /// which address a real connection picks is not ours to guess.
  List<String> get effectiveIps => ip != null ? <String>[ip!] : resolvedIps;

  SimInput withResolution(List<String> ips, {int? ms, String? error}) =>
      SimInput(
        domain: domain,
        ip: ip,
        port: port,
        network: network,
        protocol: protocol,
        packageName: packageName,
        processName: processName,
        processPath: processPath,
        wifiSsid: wifiSsid,
        sourceIp: sourceIp,
        sourcePort: sourcePort,
        resolvedIps: ips,
        dnsMs: ms,
        dnsError: error,
      );

  String get targetLabel => domain ?? ip ?? packageName ?? '(无目标)';
}

/// Real DNS resolution for a domain input (system resolver — the
/// same answers the device would dial; while the VPN is up these
/// come through the tunnel's DNS, which is the realistic case).
/// IP inputs and already-resolved inputs pass through. Failure
/// is recorded on the input, never thrown: IP rules then stay
/// honestly unknown. [lookup] injectable for tests.
Future<SimInput> resolveSimInput(
  SimInput input, {
  Duration timeout = const Duration(seconds: 6),
  Future<List<InternetAddress>> Function(String host)? lookup,
}) async {
  final String? domain = input.domain;
  if (domain == null || input.resolvedIps.isNotEmpty) return input;
  final Stopwatch watch = Stopwatch()..start();
  try {
    final List<InternetAddress> result =
        await (lookup ?? InternetAddress.lookup)(domain).timeout(timeout);
    watch.stop();
    final List<String> ips = <String>{
      for (final InternetAddress a in result) a.address,
    }.toList()
      ..sort((String a, String b) =>
          (a.contains(':') ? 1 : 0).compareTo(b.contains(':') ? 1 : 0));
    if (ips.isEmpty) {
      return input.withResolution(const <String>[],
          ms: watch.elapsedMilliseconds, error: '无解析结果');
    }
    return input.withResolution(ips, ms: watch.elapsedMilliseconds);
  } on TimeoutException {
    return input.withResolution(const <String>[], error: 'DNS 解析超时');
  } catch (e) {
    return input.withResolution(const <String>[], error: 'DNS 解析失败：$e');
  }
}

/// Splits batch input (one target per line, or comma/semicolon/
/// space separated) into parsed inputs, de-duplicated, capped.
List<SimInput> parseSimBatch(
  String raw, {
  int? port,
  String? packageName,
  String? network,
  String? protocol,
  String? processName,
  String? wifiSsid,
  String? sourceIp,
  int? sourcePort,
  bool useEmbeddedPort = true,
  int cap = 50,
}) {
  final List<SimInput> out = <SimInput>[];
  final Set<String> seen = <String>{};
  for (final String token in raw.split(RegExp(r'[\s,;，；、]+'))) {
    if (token.trim().isEmpty) continue;
    final SimInput? input = parseSimTarget(
      token,
      port: port,
      packageName: packageName,
      network: network,
      protocol: protocol,
      processName: processName,
      wifiSsid: wifiSsid,
      sourceIp: sourceIp,
      sourcePort: sourcePort,
      useEmbeddedPort: useEmbeddedPort,
    );
    if (input == null) continue;
    if (!seen.add(input.targetLabel)) continue;
    out.add(input);
    if (out.length >= cap) break;
  }
  return out;
}

/// Batch simulation: resolves every domain (real DNS, in
/// parallel) then judges each against the same compiled config.
Future<List<SimOutcome>> simulateBatch(
  Map<String, dynamic> config,
  RoutingProfile profile,
  List<SimInput> inputs, {
  bool resolve = true,
  Future<List<InternetAddress>> Function(String host)? lookup,
}) async {
  final List<SimInput> ready = resolve
      ? await Future.wait(<Future<SimInput>>[
          for (final SimInput i in inputs) resolveSimInput(i, lookup: lookup),
        ])
      : inputs;
  return <SimOutcome>[
    for (final SimInput i in ready)
      await simulateCompiledConfig(config, profile, i),
  ];
}

/// Parses free-form simulator input: a domain, an IP, optionally
/// with `:port` (or `[v6]:port`), a scheme and a path. Returns
/// null when nothing usable remains.
SimInput? parseSimTarget(
  String raw, {
  int? port,
  String? packageName,
  String? network,
  String? protocol,
  String? processName,
  String? wifiSsid,
  String? sourceIp,
  int? sourcePort,
  bool useEmbeddedPort = true,
}) {
  var text = raw.trim().toLowerCase();
  text = text.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
  text = text.split('/').first.split('?').first;
  int? parsedPort = port;
  String host = text;
  final RegExpMatch? v6 =
      RegExp(r'^\[([0-9a-f:]+)\](?::(\d+))?$').firstMatch(text);
  if (v6 != null) {
    host = v6.group(1)!;
    if (useEmbeddedPort) parsedPort ??= int.tryParse(v6.group(2) ?? '');
  } else if (RegExp(r'^[^:]+:\d+$').hasMatch(text)) {
    final int at = text.lastIndexOf(':');
    if (useEmbeddedPort) {
      parsedPort ??= int.tryParse(text.substring(at + 1));
    }
    host = text.substring(0, at);
  }
  host = host.replaceFirst(RegExp(r'\.$'), '');
  if (host.isEmpty) return null;
  if (parseIpBytes(host) != null) {
    return SimInput(
        ip: host,
        port: parsedPort,
        packageName: packageName,
        network: network,
        protocol: protocol,
        processName: processName,
        wifiSsid: wifiSsid,
        sourceIp: sourceIp,
        sourcePort: sourcePort);
  }
  if (!host.contains('.') || host.contains(' ') || host.contains('_')) {
    return null;
  }
  return SimInput(
      domain: host,
      port: parsedPort,
      packageName: packageName,
      network: network,
      protocol: protocol,
      processName: processName,
      wifiSsid: wifiSsid,
      sourceIp: sourceIp,
      sourcePort: sourcePort);
}

/// Verdict for one compiled route rule.
class SimRuleStep {
  const SimRuleStep({
    required this.index,
    required this.rule,
    required this.verdict,
    required this.detail,
    required this.terminal,
  });

  /// 0-based index into `route.rules`, as in the compiled config.
  final int index;

  /// The rule object exactly as compiled (shown verbatim in UI).
  final Map<String, dynamic> rule;
  final RulesetVerdict verdict;

  /// Why: matched field/value, or why it cannot be decided.
  final String detail;

  /// Sniff / hijack-dns style actions do not end routing the way
  /// route/reject do; a hit on a non-terminal rule is reported
  /// but evaluation continues, like the kernel.
  final bool terminal;

  String get ruleJson => const JsonEncoder.withIndent('  ').convert(rule);
  String? get action => rule['action']?.toString();
  String? get outbound => rule['outbound']?.toString();
}

/// A disabled policy whose conditions would have matched the
/// simulated input. Disabled policies compile to nothing, so
/// without this shadow verdict the simulator silently reports
/// the next rule / final and the user concludes their condition
/// "does not match" when it is merely switched off.
class DisabledPolicyShadow {
  const DisabledPolicyShadow({
    required this.policyId,
    required this.policyName,
    required this.detail,
  });

  final String policyId;
  final String policyName;
  final String detail;
}

/// Full simulation outcome.
class SimOutcome {
  const SimOutcome({
    required this.input,
    required this.steps,
    required this.hit,
    required this.unknownBefore,
    required this.finalOutbound,
    required this.binaryRulesets,
    this.notes = const <String>[],
    this.disabledShadows = const <DisabledPolicyShadow>[],
  });

  final SimInput input;

  /// Every rule evaluated up to and including the terminal hit
  /// (or all rules when nothing terminal hit).
  final List<SimRuleStep> steps;

  /// First terminal hit, or null when routing falls to
  /// `route.final`.
  final SimRuleStep? hit;

  /// Non-terminal-action rules before [hit] (or before final)
  /// that could not be decided locally. Non-empty ⇒ the outcome
  /// is a candidate, not a certainty.
  final List<SimRuleStep> unknownBefore;

  /// `route.final` outbound tag from the compiled config.
  final String finalOutbound;

  /// Rule-set tags that blocked a definite verdict because their
  /// cache is missing/corrupt or needs inputs the
  /// simulator did not supply — the UI offers the
  /// update/convert path for these.
  final List<String> binaryRulesets;

  /// Honesty notes that are not tied to one rule (FakeIP
  /// answers excluded from IP judgement, ...).
  final List<String> notes;

  /// Disabled policies that would have matched (shadow verdict).
  final List<DisabledPolicyShadow> disabledShadows;

  bool get certain => unknownBefore.isEmpty;

  /// Plain-language explanation: why this outcome, what is still
  /// undecided, and what to change to get a different result.
  List<String> explain({String Function(String tag)? labelOf}) {
    String label(String tag) => labelOf?.call(tag) ?? tag;
    final List<String> lines = <String>[];
    final SimInput i = input;
    if (i.domain != null) {
      if (i.resolvedIps.isNotEmpty) {
        lines.add('真实 DNS 解析 ${i.domain} → ${i.resolvedIps.join('、')}'
            '${i.dnsMs != null ? '（${i.dnsMs} ms）' : ''}，'
            'IP 类规则（geoip/私有 IP/IP 段）按这些地址判定。');
      } else if (i.dnsError != null) {
        lines.add('${i.dnsError}，IP 类规则无法判定，只能按域名规则给候选结果。');
      }
    }
    final SimRuleStep? h = hit;
    if (h != null) {
      lines.add('自上而下首中即停：规则 #${h.index} 命中'
          '${h.detail.isEmpty ? '' : '（${h.detail}）'}，'
          '出口为 ${label(outboundTag)}；排在它后面的规则不再判定。');
      lines.add('想改结果：编辑这条规则对应的流分类/流策略，'
          '或把目标策略拖到它前面（顺序更靠前者先命中）。');
    } else {
      lines.add('没有任何终局规则命中，落到兜底 route.final → '
          '${label(finalOutbound)}。');
      lines.add('想改结果：给它加一条流分类（域名后缀/规则集）'
          '并绑定目标出口，或改兜底出口。');
    }
    if (!certain) {
      lines.add('注意：更靠前的规则 '
          '${unknownBefore.map((SimRuleStep s) => '#${s.index}').join('、')} '
          '本地无法判定（${unknownBefore.map((SimRuleStep s) => s.detail).where((String d) => d.isNotEmpty).join('；')}），'
          '真实连接可能先命中它们，所以这是候选结果不是确定结论。');
    }
    if (binaryRulesets.isNotEmpty) {
      lines.add('规则集 ${binaryRulesets.join('、')} 缓存缺失/不可读，'
          '去规则集页更新后可确定判定。');
    }
    for (final DisabledPolicyShadow shadow in disabledShadows) {
      lines.add('停用策略「${shadow.policyName}」本可命中'
          '${shadow.detail.isEmpty ? '' : '（${shadow.detail}）'}，'
          '但它已停用，所以不参与判定；启用后结果可能改变。');
    }
    lines.addAll(notes);
    return lines;
  }

  /// Effective outbound tag (hit's outbound, `reject`, `hijack-dns`
  /// or route.final).
  String get outboundTag {
    final SimRuleStep? h = hit;
    if (h == null) return finalOutbound;
    return h.outbound ?? h.action ?? finalOutbound;
  }
}

/// 规则集速查 category for one set. The split that matters for
/// troubleshooting: a hit in a disabled set explains nothing
/// about live routing — it is belonging only, currently inert.
enum RulesetLookupCategory {
  /// Enabled and the target belongs to the set.
  enabledHit,

  /// Disabled, but the target belongs to the set. Shown so
  /// "why is this not blocked / not direct" can be answered:
  /// the set would match if it were turned on.
  disabledHit,

  /// Cache missing/corrupt, or the set needs inputs the target
  /// cannot supply (geoip set vs unresolved domain, geosite
  /// set vs bare IP). Never reported as a miss.
  unknown,

  /// Definitely not in the set.
  miss,
}

/// One policy referencing a rule-set (via its flow class).
class RulesetLookupReference {
  const RulesetLookupReference({
    required this.policyName,
    required this.className,
    required this.policyEnabled,
    required this.actionLabel,
  });

  final String policyName;
  final String className;
  final bool policyEnabled;

  /// 代理 / 直连 / 拦截 / DNS — what the policy does on a hit.
  final String actionLabel;
}

/// One rule-set row in the 规则集速查 list.
class RulesetLookupEntry {
  const RulesetLookupEntry({
    required this.ref,
    required this.verdict,
    required this.detail,
    required this.sourceLabel,
    required this.references,
  });

  final RuleSetRef ref;
  final RulesetVerdict verdict;

  /// Why, from the same cache matcher the simulator uses
  /// (matched suffix / IP range, or why it cannot be decided).
  final String detail;

  /// Human source name (SagerNet 官方 / custom library name / …).
  final String sourceLabel;

  /// Policies whose flow class references this set's logical
  /// tag, enabled first. Empty = nothing routes by this set.
  final List<RulesetLookupReference> references;

  String get displayName => ref.displayName ?? ref.logicalTag;

  RulesetLookupCategory get category => switch (verdict) {
        RulesetVerdict.hit => ref.enabled
            ? RulesetLookupCategory.enabledHit
            : RulesetLookupCategory.disabledHit,
        RulesetVerdict.unknown => RulesetLookupCategory.unknown,
        RulesetVerdict.miss => RulesetLookupCategory.miss,
      };
}

/// Full 规则集速查 outcome for one target, entries sorted
/// enabled-hit → disabled-hit → unknown → miss (referenced
/// sets first inside a category, then by name).
class RulesetLookupResult {
  const RulesetLookupResult(this.entries);

  final List<RulesetLookupEntry> entries;

  int countOf(RulesetLookupCategory c) =>
      entries.where((RulesetLookupEntry e) => e.category == c).length;

  List<RulesetLookupEntry> ofCategory(RulesetLookupCategory c) =>
      entries.where((RulesetLookupEntry e) => e.category == c).toList();
}

String _lookupSourceLabel(RoutingProfile profile, RuleSetRef ref) {
  final String? custom = profile.customRulesetSourceById(ref.sourceId)?.name;
  if (custom != null && custom.trim().isNotEmpty) return custom.trim();
  return RulesetSource.labels[ref.sourceId] ??
      (isCustomRulesetSource(ref.sourceId) ? '自定义来源' : ref.sourceId);
}

String _lookupActionLabel(FlowActionType type) => switch (type) {
      FlowActionType.route => '代理',
      FlowActionType.direct => '直连',
      FlowActionType.block || FlowActionType.reject => '拦截',
      FlowActionType.dns => 'DNS',
    };

/// 规则集速查： judges [input] against every rule-set declared
/// on [profile] — enabled and disabled alike — using only the
/// local caches and the exact matcher the simulator's rule
/// evaluation uses ([matchTargetInCachedRuleset], .srs binary
/// parsing included). No download is triggered and the target
/// never leaves the device.
///
/// [input] should be the simulator outcome's effective input
/// (FakeIP answers already excluded), so a domain is judged by
/// name plus every real resolved address: all-hit / all-miss
/// is definite, a mix across addresses stays unknown, exactly
/// like a compiled `rule_set` rule in the simulator.
///
/// The single-source rule-set口径 is untouched: variants are
/// reported as they exist on the profile, never merged across
/// sources.
Future<RulesetLookupResult> lookupRulesetsForInput(
  RoutingProfile profile,
  SimInput input,
) async {
  final Map<String, List<RulesetLookupReference>> refsByTag =
      <String, List<RulesetLookupReference>>{};
  for (final FlowPolicy policy in profile.policies) {
    for (final String tag in policy.flowClass.ruleSetTags) {
      (refsByTag[tag] ??= <RulesetLookupReference>[]).add(
        RulesetLookupReference(
          policyName: policy.name,
          className: policy.flowClass.name,
          policyEnabled: policy.enabled,
          actionLabel: _lookupActionLabel(policy.action.type),
        ),
      );
    }
  }
  for (final List<RulesetLookupReference> refs in refsByTag.values) {
    refs.sort((RulesetLookupReference a, RulesetLookupReference b) =>
        (b.policyEnabled ? 1 : 0).compareTo(a.policyEnabled ? 1 : 0));
  }

  final List<String> ips = input.effectiveIps;
  Future<RulesetLookupEntry> judge(RuleSetRef ref) async {
    final List<DomainVerdict> perTarget = <DomainVerdict>[
      if (ips.isEmpty)
        await matchTargetInCachedRuleset(ref,
            domain: input.domain, ip: input.ip)
      else
        for (final String addr in ips)
          await matchTargetInCachedRuleset(ref, domain: input.domain, ip: addr),
    ];
    final DomainVerdict verdict = perTarget.length == 1
        ? perTarget.single
        : DomainVerdict(
            perTarget
                    .every((DomainVerdict d) => d.verdict == RulesetVerdict.hit)
                ? RulesetVerdict.hit
                : perTarget.every(
                        (DomainVerdict d) => d.verdict == RulesetVerdict.miss)
                    ? RulesetVerdict.miss
                    : RulesetVerdict.unknown,
            perTarget
                .map((DomainVerdict d) => d.detail)
                .where((String d) => d.isNotEmpty)
                .toSet()
                .join('；'),
          );
    return RulesetLookupEntry(
      ref: ref,
      verdict: verdict.verdict,
      detail: verdict.detail,
      sourceLabel: _lookupSourceLabel(profile, ref),
      references: refsByTag[ref.logicalTag] ?? const <RulesetLookupReference>[],
    );
  }

  final List<RulesetLookupEntry> entries = await Future.wait(
    <Future<RulesetLookupEntry>>[
      for (final RuleSetRef ref in profile.ruleSets) judge(ref),
    ],
  );
  int rank(RulesetLookupEntry e) => switch (e.category) {
        RulesetLookupCategory.enabledHit => 0,
        RulesetLookupCategory.disabledHit => 1,
        RulesetLookupCategory.unknown => 2,
        RulesetLookupCategory.miss => 3,
      };
  entries.sort((RulesetLookupEntry a, RulesetLookupEntry b) {
    final int byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final int byRef = (b.references.isNotEmpty ? 1 : 0)
        .compareTo(a.references.isNotEmpty ? 1 : 0);
    if (byRef != 0) return byRef;
    return a.displayName.compareTo(b.displayName);
  });
  return RulesetLookupResult(entries);
}

bool _isTerminalAction(String? action) =>
    action == 'route' || action == 'reject' || action == null;

/// Evaluates [input] against the compiled [config]'s route rules
/// in order. [profile] supplies rule-set refs for cache lookup by
/// compiled tag.
Future<SimOutcome> simulateCompiledConfig(
  Map<String, dynamic> config,
  RoutingProfile profile,
  SimInput input,
) async {
  final Map<String, dynamic> route =
      (config['route'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
  final List<dynamic> rules =
      route['rules'] as List<dynamic>? ?? const <dynamic>[];
  final String finalOutbound = route['final']?.toString() ?? 'direct';
  final Map<String, RuleSetRef> refsByTag = <String, RuleSetRef>{
    for (final RuleSetRef r in profile.ruleSets) r.tag: r,
  };

  // FakeIP answers are synthetic: judging geoip / ip_cidr /
  // ip_is_private against 198.18.x.x would invent a definite
  // verdict (it even looks "private"). Exclude addresses in
  // the profile's FakeIP ranges (and the benchmark range
  // generally) from IP judgement; IP rules then stay unknown
  // unless a real address is also present.
  final List<String> notes = <String>[];
  SimInput effectiveInput = input;
  if (input.domain != null && input.resolvedIps.isNotEmpty) {
    bool isFake(String addr) =>
        ipInCidr(addr, profile.dns.fakeIpInet4Range) ||
        ipInCidr(addr, profile.dns.fakeIpInet6Range) ||
        ipInCidr(addr, '198.18.0.0/15');
    final List<String> fake = input.resolvedIps.where(isFake).toList();
    if (fake.isNotEmpty) {
      final List<String> real =
          input.resolvedIps.where((String a) => !isFake(a)).toList();
      effectiveInput = input.withResolution(
        real,
        ms: input.dnsMs,
        error: real.isEmpty
            ? '解析结果是 FakeIP（${fake.join('、')}），不是真实地址'
            : input.dnsError,
      );
      notes.add(
        '解析结果含 FakeIP ${fake.join('、')}：这是内核合成地址，'
        'geoip/IP 段/私有 IP 规则不按它判定'
        '${real.isEmpty ? '，相关规则只能给无法判定' : '，只按真实地址 ${real.join('、')} 判定'}。',
      );
    }
  }

  final List<SimRuleStep> steps = <SimRuleStep>[];
  final List<SimRuleStep> unknownBefore = <SimRuleStep>[];
  final Set<String> binaryRulesets = <String>{};
  SimRuleStep? hit;

  for (int i = 0; i < rules.length; i++) {
    final Object? raw = rules[i];
    if (raw is! Map) continue;
    final Map<String, dynamic> rule = raw.cast<String, dynamic>();
    final String? action = rule['action']?.toString();
    final bool terminal = _isTerminalAction(action);
    final (RulesetVerdict verdict, String detail) =
        await _evalRule(rule, effectiveInput, refsByTag, binaryRulesets);
    final SimRuleStep step = SimRuleStep(
      index: i,
      rule: rule,
      verdict: verdict,
      detail: detail,
      terminal: terminal,
    );
    steps.add(step);
    if (verdict == RulesetVerdict.unknown && terminal) {
      unknownBefore.add(step);
    }
    if (verdict == RulesetVerdict.hit && terminal) {
      hit = step;
      break;
    }
    // Non-terminal hits (sniff, hijack-dns) are recorded in steps
    // but routing continues, matching kernel behaviour. A
    // hijack-dns hit does end this connection's routing in
    // practice, so stop there too and report it as the hit.
    if (verdict == RulesetVerdict.hit && action == 'hijack-dns') {
      hit = step;
      break;
    }
  }

  // Per-app near-miss diagnosis: filling a package name and
  // landing on final (or another rule) otherwise looks like the
  // package condition is broken. Name the enabled policies that
  // carry this package and why they did not carry this input —
  // most often an AND class whose other conditions (domain
  // suffix / rule-set / port…) did not also match, or no enabled
  // policy carrying the package at all (exact package mismatch).
  final String? inputPackage = effectiveInput.packageName?.trim();
  if (inputPackage != null && inputPackage.isNotEmpty) {
    final List<FlowPolicy> carriers = profile.policies
        .where((FlowPolicy p) =>
            p.enabled &&
            p.flowClass.packageNames.any((String pkg) =>
                pkg.trim().toLowerCase() == inputPackage.toLowerCase()))
        .toList();
    final bool hitByPackage = hit != null &&
        _strings(hit.rule['package_name']).any((String pkg) =>
            pkg.trim().toLowerCase() == inputPackage.toLowerCase());
    if (!hitByPackage) {
      if (carriers.isEmpty) {
        notes.add('没有任何已启用策略包含应用包名 $inputPackage，'
            '所以按应用条件不会命中；请核对策略里选的应用与这里选的是同一个，'
            '且所属策略已启用。');
      } else {
        for (final FlowPolicy policy in carriers) {
          final FlowClass c = policy.flowClass;
          final List<String> others = <String>[
            if (c.domains.isNotEmpty) '域名 ${c.domains.join('、')}',
            if (c.domainSuffixes.isNotEmpty)
              '域名后缀 ${c.domainSuffixes.join('、')}',
            if (c.domainKeywords.isNotEmpty)
              '域名关键词 ${c.domainKeywords.join('、')}',
            if (c.domainRegexes.isNotEmpty) '域名正则',
            if (c.ipCidrs.isNotEmpty) 'IP 段 ${c.ipCidrs.join('、')}',
            if (c.ports.isNotEmpty) '端口 ${c.ports.join('、')}',
            if (c.portRanges.isNotEmpty) '端口范围 ${c.portRanges.join('、')}',
            if (c.ruleSetTags.isNotEmpty) '规则集 ${c.ruleSetTags.join('、')}',
            if (c.protocols.isNotEmpty) '协议 ${c.protocols.join('、')}',
            if (c.networks.isNotEmpty) '网络 ${c.networks.join('、')}',
            if (c.wifiSsids.isNotEmpty) 'Wi-Fi ${c.wifiSsids.join('、')}',
            if (c.processNames.isNotEmpty) '进程 ${c.processNames.join('、')}',
          ];
          if (c.logic == FlowLogic.and && others.isNotEmpty) {
            notes.add('策略「${policy.name}」包含该应用，但条件逻辑是'
                '「全部命中」：还必须同时满足 ${others.join('；')}。'
                '本次输入未全部满足，所以包名命中了整条也不命中；'
                '只想按应用走指定出口时，把该分类改成「任一命中」，'
                '或单独新建只有应用条件的分类。');
          } else if (hit != null) {
            notes.add('策略「${policy.name}」包含该应用，但更靠前的规则 '
                '#${hit.index} 已先命中，首中即停；把该策略移到更前面'
                '才能按应用走。');
          } else {
            notes.add('策略「${policy.name}」包含该应用但本次未命中，'
                '请看逐条判定里该策略规则的 verdict 与条件组合。');
          }
        }
      }
    }
  }

  if (effectiveInput.domain == null && effectiveInput.ip == null) {
    notes.add('本次只按应用判定（未填域名/IP）：显示的是应用条件命中的策略与出口；'
        '真实连接的域名若被更靠前的域名/规则集规则先命中，结果可能不同，'
        '填上域名可得到确定结论。');
  }
  final List<DisabledPolicyShadow> disabledShadows =
      await _disabledPolicyShadows(profile, effectiveInput, refsByTag);
  return SimOutcome(
    input: effectiveInput,
    steps: steps,
    hit: hit,
    unknownBefore: unknownBefore,
    finalOutbound: finalOutbound,
    binaryRulesets: binaryRulesets.toList(),
    notes: notes,
    disabledShadows: disabledShadows,
  );
}

/// Shadow-judges every disabled policy's conditions with the
/// same field grouping the compiler emits (OR groups flat,
/// AND / inverted nested logical), reusing [_evalRule] so the
/// verdict semantics cannot drift from live simulation.
Future<List<DisabledPolicyShadow>> _disabledPolicyShadows(
  RoutingProfile profile,
  SimInput input,
  Map<String, RuleSetRef> refsByTag,
) async {
  final List<DisabledPolicyShadow> out = <DisabledPolicyShadow>[];
  for (final FlowPolicy policy in profile.policies) {
    if (policy.enabled) continue;
    final FlowClass c = policy.flowClass;
    final List<MapEntry<String, Object>> groups = <MapEntry<String, Object>>[
      if (c.domains.isNotEmpty) MapEntry('domain', c.domains),
      if (c.domainSuffixes.isNotEmpty)
        MapEntry('domain_suffix', c.domainSuffixes),
      if (c.domainKeywords.isNotEmpty)
        MapEntry('domain_keyword', c.domainKeywords),
      if (c.domainRegexes.isNotEmpty) MapEntry('domain_regex', c.domainRegexes),
      if (c.ipCidrs.isNotEmpty) MapEntry('ip_cidr', c.ipCidrs),
      if (c.ports.isNotEmpty) MapEntry('port', c.ports),
      if (c.portRanges.isNotEmpty) MapEntry('port_range', c.portRanges),
      if (c.processNames.isNotEmpty) MapEntry('process_name', c.processNames),
      if (c.processPaths.isNotEmpty) MapEntry('process_path', c.processPaths),
      if (c.packageNames.isNotEmpty) MapEntry('package_name', c.packageNames),
      if (c.protocols.isNotEmpty) MapEntry('protocol', c.protocols),
      if (c.networks.isNotEmpty) MapEntry('network', c.networks),
      if (c.wifiSsids.isNotEmpty) MapEntry('wifi_ssid', c.wifiSsids),
      if (c.sourceIpCidrs.isNotEmpty)
        MapEntry('source_ip_cidr', c.sourceIpCidrs),
      if (c.sourcePorts.isNotEmpty) MapEntry('source_port', c.sourcePorts),
      if (c.ipIsPrivate != null) MapEntry('ip_is_private', c.ipIsPrivate!),
      if (c.ruleSetTags.isNotEmpty)
        MapEntry('rule_set', <String>[
          for (final String tag in c.ruleSetTags)
            for (final RuleSetRef r in profile.ruleSets)
              if (r.logicalTag == tag) r.tag,
        ]),
    ]..removeWhere((MapEntry<String, Object> e) =>
        e.value is List && (e.value as List).isEmpty);
    if (groups.isEmpty) continue;
    final List<Map<String, dynamic>> rules =
        groups.length > 1 && (c.logic == FlowLogic.and || c.invert)
            ? <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'logical',
                  'mode': c.logic.name,
                  'rules': <Map<String, dynamic>>[
                    for (final MapEntry<String, Object> e in groups)
                      <String, dynamic>{e.key: e.value},
                  ],
                  if (c.invert) 'invert': true,
                  'action': 'route',
                  'outbound': 'direct',
                },
              ]
            : <Map<String, dynamic>>[
                for (final MapEntry<String, Object> e in groups)
                  <String, dynamic>{
                    e.key: e.value,
                    if (c.invert) 'invert': true,
                    'action': 'route',
                    'outbound': 'direct',
                  },
              ];
    for (final Map<String, dynamic> rule in rules) {
      final (RulesetVerdict verdict, String detail) =
          await _evalRule(rule, input, refsByTag, <String>{});
      if (verdict == RulesetVerdict.hit) {
        out.add(DisabledPolicyShadow(
          policyId: policy.id,
          policyName: policy.name,
          detail: detail,
        ));
        break;
      }
    }
  }
  return out;
}

List<String> _strings(Object? v) => switch (v) {
      final List<dynamic> l => l.map((Object? e) => e.toString()).toList(),
      final String s when s.isNotEmpty => <String>[s],
      _ => const <String>[],
    };

List<int> _ints(Object? v) => switch (v) {
      final List<dynamic> l => l
          .map((Object? e) => int.tryParse(e.toString()))
          .whereType<int>()
          .toList(),
      final int n => <int>[n],
      _ => const <int>[],
    };

bool _suffixMatches(String domain, String suffix) {
  final String s = suffix.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  return domain == s || domain.endsWith('.$s');
}

bool _portRangeMatches(int port, String range) {
  final List<String> parts = range.split(':');
  if (parts.length != 2) return false;
  final int? lo = int.tryParse(parts[0]);
  final int? hi = int.tryParse(parts[1]);
  if (lo == null && hi == null) return false;
  return (lo == null || port >= lo) && (hi == null || port <= hi);
}

/// Evaluates one compiled rule with kernel semantics. A `logical`
/// rule combines its sub-rules with mode and/or (then invert). A
/// default rule is NOT a flat AND of its fields: the kernel ORs
/// the address fields (domain/suffix/keyword/regex/ip_cidr/
/// ip_is_private/rule_set), ORs port with port_range, ORs the
/// source-address and source-port fields, and ANDs those buckets
/// with every other field. Inside one field any value matching
/// is a hit. (AND / inverted policies compile to logical rules
/// precisely so this grouping cannot widen them.)
Future<(RulesetVerdict, String)> _evalRule(
  Map<String, dynamic> rule,
  SimInput input,
  Map<String, RuleSetRef> refsByTag,
  Set<String> binaryRulesets,
) async {
  // Logical rules (AND / inverted policies compile to these):
  // recurse over children with mode and/or, then invert.
  final Object? nested = rule['rules'];
  if (rule['type'] == 'logical' || nested is List) {
    if (rule['mode'] != 'and' && rule['mode'] != 'or') {
      return (
        RulesetVerdict.unknown,
        '逻辑规则模式「${rule['mode']}」模拟器无法判定',
      );
    }
    final bool isAnd = rule['mode'] == 'and';
    // Vacuous cases follow the kernel: and of nothing hits,
    // or of nothing misses.
    RulesetVerdict combined = isAnd ? RulesetVerdict.hit : RulesetVerdict.miss;
    final List<String> hitDetails = <String>[];
    final List<String> unknownDetails = <String>[];
    if (nested is List) {
      for (final Object? child in nested) {
        if (child is! Map) continue;
        final (RulesetVerdict v, String d) = await _evalRule(
          child.cast<String, dynamic>(),
          input,
          refsByTag,
          binaryRulesets,
        );
        combined = isAnd ? combined.and(v) : combined.or(v);
        if (d.isEmpty) continue;
        if (v == RulesetVerdict.hit) hitDetails.add(d);
        if (v == RulesetVerdict.unknown) unknownDetails.add(d);
      }
    }
    final bool invert = rule['invert'] == true;
    final RulesetVerdict out = invert ? combined.inverted : combined;
    final String detail = switch (out) {
      RulesetVerdict.hit => invert
          ? '逻辑${isAnd ? '与' : '或'}取反后命中（子条件${isAnd ? '未全部' : '无一'}命中）'
          : hitDetails.join('；'),
      RulesetVerdict.unknown => unknownDetails.join('；'),
      RulesetVerdict.miss =>
        invert ? '逻辑${isAnd ? '与' : '或'}子条件命中，取反后不命中' : '条件不匹配',
    };
    return (out, detail);
  }

  // Kernel buckets (see the doc above): fields inside the
  // address / port / source-address / source-port buckets OR
  // together; every other field ANDs individually. Buckets
  // then AND together for the rule verdict.
  final Map<String, RulesetVerdict> buckets = <String, RulesetVerdict>{};
  final List<String> hitDetails = <String>[];
  final List<String> unknownDetails = <String>[];
  bool hasMatcher = false;

  void group(
    RulesetVerdict v,
    String hitDetail,
    String unknownDetail, {
    String bucket = 'other',
  }) {
    hasMatcher = true;
    final RulesetVerdict? prev = buckets[bucket];
    buckets[bucket] = prev == null
        ? v
        : bucket == 'other'
            ? prev.and(v)
            : prev.or(v);
    if (v == RulesetVerdict.hit && hitDetail.isNotEmpty) {
      hitDetails.add(hitDetail);
    }
    if (v == RulesetVerdict.unknown && unknownDetail.isNotEmpty) {
      unknownDetails.add(unknownDetail);
    }
  }

  final String? domain = input.domain;
  final String? ip = input.ip;

  // -- domain groups -------------------------------------------------
  void domainGroup(
    String field,
    bool Function(String value) test,
    String label,
  ) {
    final List<String> values = _strings(rule[field]);
    if (values.isEmpty) return;
    if (domain == null) {
      group(RulesetVerdict.unknown, '', '$label 条件需嗅探域名，裸 IP 输入无法判定',
          bucket: 'address');
      return;
    }
    final String? matched = values.where(test).firstOrNull;
    group(
      matched != null ? RulesetVerdict.hit : RulesetVerdict.miss,
      matched != null ? '$label $matched' : '',
      '',
      bucket: 'address',
    );
  }

  domainGroup('domain', (String v) => domain == v.toLowerCase(), '域名');
  domainGroup('domain_suffix', (String v) => _suffixMatches(domain!, v), '后缀');
  domainGroup(
      'domain_keyword', (String v) => domain!.contains(v.toLowerCase()), '关键词');
  {
    final List<String> values = _strings(rule['domain_regex']);
    if (values.isNotEmpty) {
      if (domain == null) {
        group(RulesetVerdict.unknown, '', '域名正则需嗅探域名，裸 IP 输入无法判定',
            bucket: 'address');
      } else {
        String? matched;
        bool undecidable = false;
        for (final String v in values) {
          try {
            if (RegExp(v).hasMatch(domain)) matched ??= v;
          } catch (_) {
            undecidable = true;
          }
        }
        group(
          matched != null
              ? RulesetVerdict.hit
              : undecidable
                  ? RulesetVerdict.unknown
                  : RulesetVerdict.miss,
          matched != null ? '正则 $matched' : '',
          undecidable ? '正则本地无法编译（内核 RE2 可能可判）' : '',
          bucket: 'address',
        );
      }
    }
  }

  // -- IP groups ------------------------------------------------------
  // Judged against every effective address (literal IP or real
  // DNS answers): all-hit / all-miss is definite, a mix stays
  // unknown because a real connection dials one of them.
  final List<String> ips = input.effectiveIps;
  {
    final List<String> cidrs = _strings(rule['ip_cidr']);
    if (cidrs.isNotEmpty) {
      if (ips.isEmpty) {
        group(RulesetVerdict.unknown, '', 'IP 段条件需解析后 IP，域名未解析成功无法判定',
            bucket: 'address');
      } else {
        final List<bool> perIp = <bool>[
          for (final String addr in ips)
            cidrs.any((String c) => ipInCidr(addr, c)),
        ];
        if (perIp.every((bool v) => v)) {
          final String matched =
              cidrs.where((String c) => ipInCidr(ips.first, c)).first;
          group(RulesetVerdict.hit, 'IP 段 $matched（${ips.join('、')}）', '',
              bucket: 'address');
        } else if (perIp.every((bool v) => !v)) {
          group(RulesetVerdict.miss, '', '', bucket: 'address');
        } else {
          group(RulesetVerdict.unknown, '',
              '解析地址 ${ips.join('、')} 部分命中 IP 段，实际拨哪个地址决定结果',
              bucket: 'address');
        }
      }
    }
  }
  if (rule['ip_is_private'] is bool) {
    final bool want = rule['ip_is_private'] as bool;
    if (ips.isEmpty) {
      group(RulesetVerdict.unknown, '', '私有 IP 条件需解析后 IP，域名未解析成功无法判定',
          bucket: 'address');
    } else {
      final List<bool> perIp = <bool>[
        for (final String addr in ips) isPrivateIp(addr) == want,
      ];
      if (perIp.every((bool v) => v)) {
        group(RulesetVerdict.hit, '私有 IP=$want（${ips.join('、')}）', '',
            bucket: 'address');
      } else if (perIp.every((bool v) => !v)) {
        group(RulesetVerdict.miss, '', '', bucket: 'address');
      } else {
        group(RulesetVerdict.unknown, '',
            '解析地址 ${ips.join('、')} 私有/公网混合，实际拨哪个地址决定结果',
            bucket: 'address');
      }
    }
  }

  // -- port / network / protocol --------------------------------------
  {
    final List<int> ports = _ints(rule['port']);
    if (ports.isNotEmpty) {
      if (input.port == null) {
        group(RulesetVerdict.unknown, '', '端口条件 ${ports.join('/')}，未输入端口无法判定',
            bucket: 'port');
      } else {
        group(
          ports.contains(input.port) ? RulesetVerdict.hit : RulesetVerdict.miss,
          ports.contains(input.port) ? '端口 ${input.port}' : '',
          '',
          bucket: 'port',
        );
      }
    }
    final List<String> ranges = _strings(rule['port_range']);
    if (ranges.isNotEmpty) {
      if (input.port == null) {
        group(RulesetVerdict.unknown, '', '端口范围条件，未输入端口无法判定', bucket: 'port');
      } else {
        final String? matched = ranges
            .where((String r) => _portRangeMatches(input.port!, r))
            .firstOrNull;
        group(
          matched != null ? RulesetVerdict.hit : RulesetVerdict.miss,
          matched != null ? '端口范围 $matched' : '',
          '',
          bucket: 'port',
        );
      }
    }
  }
  void stringGroup(
    String field,
    String? actual,
    String label,
    String missingHint,
  ) {
    final List<String> values = _strings(rule[field]);
    if (values.isEmpty) return;
    if (actual == null || actual.isEmpty) {
      group(RulesetVerdict.unknown, '', missingHint);
      return;
    }
    final bool matched = values
        .map((String v) => v.toLowerCase())
        .contains(actual.toLowerCase());
    group(
      matched ? RulesetVerdict.hit : RulesetVerdict.miss,
      matched ? '$label $actual' : '',
      '',
    );
  }

  stringGroup('network', input.network, '网络', '网络类型条件，未指定 tcp/udp 无法判定');
  stringGroup('protocol', input.protocol, '协议', '嗅探协议条件，未指定协议无法判定（内核嗅探后可判）');
  stringGroup('package_name', input.packageName, '应用包名', '应用条件，未输入包名无法判定');
  stringGroup('process_name', input.processName, '进程', '进程条件，未输入进程名无法判定');
  stringGroup('process_path', input.processPath, '进程路径', '进程路径条件，未输入进程路径无法判定');
  stringGroup('wifi_ssid', input.wifiSsid, 'Wi-Fi', 'Wi-Fi 条件，未输入 SSID 无法判定');
  {
    final List<String> cidrs = _strings(rule['source_ip_cidr']);
    if (cidrs.isNotEmpty) {
      if (input.sourceIp == null || input.sourceIp!.isEmpty) {
        group(RulesetVerdict.unknown, '', '源 IP 条件，未输入源 IP 无法判定',
            bucket: 'sourceAddress');
      } else {
        final bool matched =
            cidrs.any((String c) => ipInCidr(input.sourceIp!, c));
        group(matched ? RulesetVerdict.hit : RulesetVerdict.miss,
            matched ? '源 IP ${input.sourceIp}' : '', '',
            bucket: 'sourceAddress');
      }
    }
    if (rule['source_ip_is_private'] is bool) {
      final bool want = rule['source_ip_is_private'] as bool;
      if (input.sourceIp == null || input.sourceIp!.isEmpty) {
        group(RulesetVerdict.unknown, '', '源私有 IP 条件，未输入源 IP 无法判定',
            bucket: 'sourceAddress');
      } else {
        final bool matched = isPrivateIp(input.sourceIp!) == want;
        group(matched ? RulesetVerdict.hit : RulesetVerdict.miss,
            matched ? '源私有 IP=$want' : '', '',
            bucket: 'sourceAddress');
      }
    }
    final List<int> sports = _ints(rule['source_port']);
    if (sports.isNotEmpty) {
      if (input.sourcePort == null) {
        group(RulesetVerdict.unknown, '', '源端口条件，未输入源端口无法判定',
            bucket: 'sourcePort');
      } else {
        final bool matched = sports.contains(input.sourcePort);
        group(matched ? RulesetVerdict.hit : RulesetVerdict.miss,
            matched ? '源端口 ${input.sourcePort}' : '', '',
            bucket: 'sourcePort');
      }
    }
    final List<String> sranges = _strings(rule['source_port_range']);
    if (sranges.isNotEmpty) {
      if (input.sourcePort == null) {
        group(RulesetVerdict.unknown, '', '源端口范围条件，未输入源端口无法判定',
            bucket: 'sourcePort');
      } else {
        final bool matched =
            sranges.any((String r) => _portRangeMatches(input.sourcePort!, r));
        group(matched ? RulesetVerdict.hit : RulesetVerdict.miss,
            matched ? '源端口范围 ${input.sourcePort}' : '', '',
            bucket: 'sourcePort');
      }
    }
  }

  // Fields a simulator input can never supply. Presence is
  // what counts (source_ip_is_private is a bool, ports are
  // numbers): checking string values would miss them and
  // invent a definite verdict.
  bool present(String field) {
    final Object? v = rule[field];
    return v != null && !(v is List && v.isEmpty) && v != '';
  }

  // Per-pool measurement rules (auth_user probe-<poolId> on the
  // mixed inbound) sit at the top of every compiled config.
  // Simulated traffic is ordinary app traffic: it is never
  // authenticated as a probe user, so these rules are a
  // definite miss, not an unknown that would poison every
  // simulation's certainty. A rule mixing probe and non-probe
  // users keeps the honest unknown below.
  final List<String> authUsers = _strings(rule['auth_user']);
  final bool probeOnlyRule =
      authUsers.isNotEmpty && authUsers.every(isProbeUsername);
  if (probeOnlyRule) {
    group(RulesetVerdict.miss, '', '');
  }

  for (final (String field, String label) in const <(String, String)>[
    ('process_path_regex', '进程路径正则'),
    ('package_name_regex', '应用包名正则'),
    ('wifi_bssid', 'Wi-Fi BSSID'),
    ('source_geoip', '源 GeoIP'),
    ('inbound', '入站'),
    ('auth_user', '认证用户'),
    ('clash_mode', 'Clash 模式'),
    ('query_type', 'DNS 查询类型'),
    ('network_type', '网络类型'),
    ('network_is_expensive', '计费网络'),
    ('network_is_constrained', '受限网络'),
    ('rule_set_ip_cidr_match_source', '规则集源 IP 匹配'),
  ]) {
    if (present(field)) {
      // Source fields join their kernel OR buckets; the rest
      // are individual AND fields.
      group(
        RulesetVerdict.unknown,
        '',
        '$label 条件模拟输入无法提供',
        bucket: switch (field) {
          'source_ip_cidr' ||
          'source_geoip' ||
          'source_ip_is_private' =>
            'sourceAddress',
          'source_port' || 'source_port_range' => 'sourcePort',
          _ => 'other',
        },
      );
    }
  }
  // Any other field we do not model is unknown, never ignored:
  // ignoring it could turn a conditional rule into a catch-all
  // definite hit.
  const Set<String> knownFields = <String>{
    'action', 'outbound', 'invert', 'mode', 'rules', 'method', 'type',
    'no_drop', 'domain', 'domain_suffix', 'domain_keyword',
    'domain_regex', 'ip_cidr', 'ip_is_private', 'port',
    'port_range', 'network', 'protocol', 'package_name',
    'process_name', 'rule_set', 'process_path',
    'process_path_regex', 'package_name_regex', 'wifi_ssid',
    'wifi_bssid', 'source_ip_cidr', 'source_geoip',
    'source_port', 'source_port_range', 'source_ip_is_private',
    'inbound', 'auth_user', 'clash_mode', 'query_type',
    'network_type', 'network_is_expensive',
    'network_is_constrained', 'rule_set_ip_cidr_match_source',
    // Non-matcher action options the compiler emits.
    'sniffer', 'timeout', 'server', 'strategy', 'disable_cache',
    'rewrite_ttl', 'client_subnet',
  };
  for (final String field in rule.keys) {
    if (!knownFields.contains(field) && present(field)) {
      group(RulesetVerdict.unknown, '', '未知条件字段 $field 模拟器无法判定');
    }
  }

  // -- rule-sets -------------------------------------------------------
  {
    final List<String> tags = _strings(rule['rule_set']);
    if (tags.isNotEmpty) {
      RulesetVerdict tagVerdict = RulesetVerdict.miss;
      final List<String> tagDetails = <String>[];
      for (final String tag in tags) {
        final RuleSetRef? ref = refsByTag[tag];
        if (ref == null) {
          tagVerdict = tagVerdict.or(RulesetVerdict.unknown);
          tagDetails.add('规则集 $tag 在方案中找不到引用');
          binaryRulesets.add(tag);
          continue;
        }
        // Judge domain + each resolved address: all-hit/all-miss
        // definite, mixed unknown (real dial picks one address).
        final List<DomainVerdict> perTarget = <DomainVerdict>[
          if (ips.isEmpty)
            await matchTargetInCachedRuleset(ref, domain: domain, ip: ip)
          else
            for (final String addr in ips)
              await matchTargetInCachedRuleset(ref, domain: domain, ip: addr),
        ];
        final DomainVerdict v = perTarget.length == 1
            ? perTarget.single
            : DomainVerdict(
                perTarget.every(
                        (DomainVerdict d) => d.verdict == RulesetVerdict.hit)
                    ? RulesetVerdict.hit
                    : perTarget.every((DomainVerdict d) =>
                            d.verdict == RulesetVerdict.miss)
                        ? RulesetVerdict.miss
                        : RulesetVerdict.unknown,
                perTarget
                    .map((DomainVerdict d) => d.detail)
                    .where((String d) => d.isNotEmpty)
                    .toSet()
                    .join('；'),
              );
        // Only cache problems belong on the "go update/convert"
        // list; an honest unknown (e.g. geoip set vs a bare
        // domain, decided by the resolved IP in the kernel) is
        // not a broken cache and must not be reported as one.
        if (v.verdict == RulesetVerdict.unknown &&
            (v.detail.contains('尚未下载') ||
                v.detail.contains('不可读') ||
                v.detail.contains('为空') ||
                v.detail.contains('无法识别') ||
                v.detail.contains('解析失败'))) {
          binaryRulesets.add(tag);
        }
        tagVerdict = tagVerdict.or(v.verdict);
        if (v.detail.isNotEmpty) tagDetails.add(v.detail);
        if (tagVerdict == RulesetVerdict.hit) break;
      }
      group(
        tagVerdict,
        tagVerdict == RulesetVerdict.hit ? tagDetails.join('；') : '',
        tagVerdict == RulesetVerdict.unknown ? tagDetails.join('；') : '',
        bucket: 'address',
      );
    }
  }

  if (!hasMatcher) {
    // Matcher-less rule: catch-all (or sniff with no fields).
    final RulesetVerdict out =
        rule['invert'] == true ? RulesetVerdict.miss : RulesetVerdict.hit;
    return (out, out == RulesetVerdict.hit ? '无条件规则，匹配全部' : '无条件取反');
  }

  // Buckets AND together (address && port && source && other).
  RulesetVerdict combined = RulesetVerdict.hit;
  for (final RulesetVerdict v in buckets.values) {
    combined = combined.and(v);
  }
  final RulesetVerdict out =
      rule['invert'] == true ? combined.inverted : combined;
  final String detail = switch (out) {
    RulesetVerdict.hit =>
      '${hitDetails.join('；')}${rule['invert'] == true ? '（规则取反后命中）' : ''}',
    RulesetVerdict.unknown => unknownDetails.join('；'),
    RulesetVerdict.miss => '条件不匹配',
  };
  return (out, detail);
}
