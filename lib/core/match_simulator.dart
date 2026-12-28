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

import 'dart:convert';

import 'models.dart';
import 'ruleset_match.dart';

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

  String get targetLabel => domain ?? ip ?? '(无目标)';
}

/// Parses free-form simulator input: a domain, an IP, optionally
/// with `:port` (or `[v6]:port`), a scheme and a path. Returns
/// null when nothing usable remains.
SimInput? parseSimTarget(String raw, {int? port, String? packageName}) {
  var text = raw.trim().toLowerCase();
  text = text.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
  text = text.split('/').first.split('?').first;
  int? parsedPort = port;
  String host = text;
  final RegExpMatch? v6 =
      RegExp(r'^\[([0-9a-f:]+)\](?::(\d+))?$').firstMatch(text);
  if (v6 != null) {
    host = v6.group(1)!;
    parsedPort ??= int.tryParse(v6.group(2) ?? '');
  } else if (RegExp(r'^[^:]+:\d+$').hasMatch(text)) {
    final int at = text.lastIndexOf(':');
    parsedPort ??= int.tryParse(text.substring(at + 1));
    host = text.substring(0, at);
  }
  host = host.replaceFirst(RegExp(r'\.$'), '');
  if (host.isEmpty) return null;
  if (parseIpBytes(host) != null) {
    return SimInput(ip: host, port: parsedPort, packageName: packageName);
  }
  if (!host.contains('.') || host.contains(' ') || host.contains('_')) {
    return null;
  }
  return SimInput(domain: host, port: parsedPort, packageName: packageName);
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

/// Full simulation outcome.
class SimOutcome {
  const SimOutcome({
    required this.input,
    required this.steps,
    required this.hit,
    required this.unknownBefore,
    required this.finalOutbound,
    required this.binaryRulesets,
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

  bool get certain => unknownBefore.isEmpty;

  /// Effective outbound tag (hit's outbound, `reject`, `hijack-dns`
  /// or route.final).
  String get outboundTag {
    final SimRuleStep? h = hit;
    if (h == null) return finalOutbound;
    return h.outbound ?? h.action ?? finalOutbound;
  }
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
        await _evalRule(rule, input, refsByTag, binaryRulesets);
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

  return SimOutcome(
    input: input,
    steps: steps,
    hit: hit,
    unknownBefore: unknownBefore,
    finalOutbound: finalOutbound,
    binaryRulesets: binaryRulesets.toList(),
  );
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

/// Evaluates one compiled rule. Field groups AND together (kernel
/// semantics); inside a group any value matching is a hit.
Future<(RulesetVerdict, String)> _evalRule(
  Map<String, dynamic> rule,
  SimInput input,
  Map<String, RuleSetRef> refsByTag,
  Set<String> binaryRulesets,
) async {
  // Logical rules (not emitted by our compiler today, but valid
  // sing-box): recurse over children with mode and/or.
  final Object? nested = rule['rules'];
  if (nested is List && nested.isNotEmpty) {
    final bool isAnd = rule['mode'] == 'and';
    RulesetVerdict combined = isAnd ? RulesetVerdict.hit : RulesetVerdict.miss;
    final List<String> details = <String>[];
    for (final Object? child in nested) {
      if (child is! Map) continue;
      final (RulesetVerdict v, String d) = await _evalRule(
        child.cast<String, dynamic>(),
        input,
        refsByTag,
        binaryRulesets,
      );
      combined = isAnd ? combined.and(v) : combined.or(v);
      if (d.isNotEmpty) details.add(d);
    }
    final RulesetVerdict out =
        rule['invert'] == true ? combined.inverted : combined;
    return (out, details.join('；'));
  }

  RulesetVerdict combined = RulesetVerdict.hit;
  final List<String> hitDetails = <String>[];
  final List<String> unknownDetails = <String>[];
  bool hasMatcher = false;

  void group(RulesetVerdict v, String hitDetail, String unknownDetail) {
    hasMatcher = true;
    combined = combined.and(v);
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
      group(RulesetVerdict.unknown, '', '$label 条件需嗅探域名，裸 IP 输入无法判定');
      return;
    }
    final String? matched = values.where(test).firstOrNull;
    group(
      matched != null ? RulesetVerdict.hit : RulesetVerdict.miss,
      matched != null ? '$label $matched' : '',
      '',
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
        group(RulesetVerdict.unknown, '', '域名正则需嗅探域名，裸 IP 输入无法判定');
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
        );
      }
    }
  }

  // -- IP groups ------------------------------------------------------
  {
    final List<String> cidrs = _strings(rule['ip_cidr']);
    if (cidrs.isNotEmpty) {
      if (ip == null) {
        group(RulesetVerdict.unknown, '',
            'IP 段条件需解析后 IP，域名输入无法判定（FakeIP/嗅探后内核可判）');
      } else {
        final String? matched =
            cidrs.where((String c) => ipInCidr(ip, c)).firstOrNull;
        group(
          matched != null ? RulesetVerdict.hit : RulesetVerdict.miss,
          matched != null ? 'IP 段 $matched' : '',
          '',
        );
      }
    }
  }
  if (rule['ip_is_private'] is bool) {
    final bool want = rule['ip_is_private'] as bool;
    if (ip == null) {
      group(RulesetVerdict.unknown, '', '私有 IP 条件需解析后 IP，域名输入无法判定');
    } else {
      final bool priv = isPrivateIp(ip);
      group(
        priv == want ? RulesetVerdict.hit : RulesetVerdict.miss,
        priv == want ? '私有 IP=$want' : '',
        '',
      );
    }
  }

  // -- port / network / protocol --------------------------------------
  {
    final List<int> ports = _ints(rule['port']);
    if (ports.isNotEmpty) {
      if (input.port == null) {
        group(RulesetVerdict.unknown, '', '端口条件 ${ports.join('/')}，未输入端口无法判定');
      } else {
        group(
          ports.contains(input.port) ? RulesetVerdict.hit : RulesetVerdict.miss,
          ports.contains(input.port) ? '端口 ${input.port}' : '',
          '',
        );
      }
    }
    final List<String> ranges = _strings(rule['port_range']);
    if (ranges.isNotEmpty) {
      if (input.port == null) {
        group(RulesetVerdict.unknown, '', '端口范围条件，未输入端口无法判定');
      } else {
        final String? matched = ranges
            .where((String r) => _portRangeMatches(input.port!, r))
            .firstOrNull;
        group(
          matched != null ? RulesetVerdict.hit : RulesetVerdict.miss,
          matched != null ? '端口范围 $matched' : '',
          '',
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

  // Fields a simulator input can never supply.
  for (final (String field, String label) in const <(String, String)>[
    ('process_path', '进程路径'),
    ('wifi_ssid', 'Wi-Fi SSID'),
    ('source_ip_cidr', '源 IP 段'),
    ('source_port', '源端口'),
    ('source_port_range', '源端口范围'),
    ('source_ip_is_private', '源私有 IP'),
    ('inbound', '入站'),
    ('auth_user', '认证用户'),
    ('clash_mode', 'Clash 模式'),
  ]) {
    if (rule[field] != null && _strings(rule[field]).isNotEmpty) {
      group(RulesetVerdict.unknown, '', '$label 条件模拟输入无法提供');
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
        final DomainVerdict v = await matchTargetInCachedRuleset(
          ref,
          domain: domain,
          ip: ip,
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
      );
    }
  }

  if (!hasMatcher) {
    // Matcher-less rule: catch-all (or sniff with no fields).
    final RulesetVerdict out =
        rule['invert'] == true ? RulesetVerdict.miss : RulesetVerdict.hit;
    return (out, out == RulesetVerdict.hit ? '无条件规则，匹配全部' : '无条件取反');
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
