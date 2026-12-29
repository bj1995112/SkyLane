/// Local domain matching against cached rule-set contents, for the
/// match simulator （匹配模拟）.
///
/// Cache reality (see ruleset_updater.dart): source-format sets are
/// stored as sing-box source JSON (`<tag>.json`, YAML/text lists are
/// converted to that form on store), binary sets as `.srs` files.
/// Both are evaluated locally:
///
///  - source JSON cache → definite hit / miss, evaluated with the
///    same field semantics the kernel uses for domain matching
///    (domain / domain_suffix / domain_keyword / domain_regex,
///    logical `and`/`or` nesting, `invert`);
///  - `.srs` cache → parsed by srs_ruleset.dart (succinct-trie
///    domain matcher, IP ranges, AdGuard matcher) and evaluated
///    the same way, so bundled/downloaded preset sets decide
///    definitely instead of always falling through as unknown;
///  - missing/unreadable/corrupt cache, or a rule that only
///    carries fields the input cannot supply (ip_cidr for a bare
///    domain, port, process…)
///    → [RulesetVerdict.unknown], reported honestly by the UI
///    instead of a guessed conclusion.
///
/// Verdicts are three-valued and combine with Kleene logic, so a
/// class mixing explicit suffixes with a binary rule-set can still
/// produce a definite hit (suffix matched) or, under AND, a definite
/// miss (suffix did not match).
library;

import 'dart:convert';
import 'dart:io';

import 'custom_ruleset.dart' show RulesetInspection, inspectRulesetBytes;
import 'models.dart';
import 'srs_ruleset.dart';

/// Three-valued match outcome for one domain.
enum RulesetVerdict {
  hit,
  miss,
  unknown;

  /// OR combination: any hit wins, all-miss is a miss.
  RulesetVerdict or(RulesetVerdict other) {
    if (this == RulesetVerdict.hit || other == RulesetVerdict.hit) {
      return RulesetVerdict.hit;
    }
    if (this == RulesetVerdict.miss && other == RulesetVerdict.miss) {
      return RulesetVerdict.miss;
    }
    return RulesetVerdict.unknown;
  }

  /// AND combination: any miss wins, all-hit is a hit.
  RulesetVerdict and(RulesetVerdict other) {
    if (this == RulesetVerdict.miss || other == RulesetVerdict.miss) {
      return RulesetVerdict.miss;
    }
    if (this == RulesetVerdict.hit && other == RulesetVerdict.hit) {
      return RulesetVerdict.hit;
    }
    return RulesetVerdict.unknown;
  }

  RulesetVerdict get inverted => switch (this) {
        RulesetVerdict.hit => RulesetVerdict.miss,
        RulesetVerdict.miss => RulesetVerdict.hit,
        RulesetVerdict.unknown => RulesetVerdict.unknown,
      };
}

/// One verdict plus the human-readable reason shown in the
/// simulator's Why section.
class DomainVerdict {
  const DomainVerdict(this.verdict, this.detail);

  final RulesetVerdict verdict;

  /// e.g. `命中规则集 geosite-openai 的后缀 openai.com`,
  /// `规则集 geosite-cn 尚未下载缓存，无法本地判定`.
  final String detail;
}

bool _suffixMatches(String domain, String suffix) {
  final String s = suffix.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  return domain == s || domain.endsWith('.$s');
}

/// Parses an IPv4/IPv6 literal to bytes, or null when invalid.
List<int>? parseIpBytes(String ip) {
  final String text = ip.trim().toLowerCase();
  if (text.contains('.') && !text.contains(':')) {
    final List<String> parts = text.split('.');
    if (parts.length != 4) return null;
    final List<int> out = <int>[];
    for (final String part in parts) {
      final int? v = int.tryParse(part);
      if (v == null || v < 0 || v > 255 || part.isEmpty) return null;
      out.add(v);
    }
    return out;
  }
  if (!text.contains(':')) return null;
  // IPv6, with optional :: compression and embedded IPv4 tail.
  String body = text;
  List<int> tail = const <int>[];
  if (body.contains('.')) {
    final int at = body.lastIndexOf(':');
    if (at < 0) return null;
    final List<int>? v4 = parseIpBytes(body.substring(at + 1));
    if (v4 == null) return null;
    tail = v4;
    body = body.substring(0, at + 1);
    if (body.endsWith(':') && !body.endsWith('::')) {
      body = body.substring(0, body.length - 1);
    }
  }
  final List<String> halves = body.split('::');
  if (halves.length > 2) return null;
  List<int> parseGroups(String part) {
    if (part.isEmpty) return const <int>[];
    final List<int> out = <int>[];
    for (final String g in part.split(':')) {
      if (g.isEmpty) return const <int>[-1];
      final int? v = int.tryParse(g, radix: 16);
      if (v == null || v < 0 || v > 0xffff) return const <int>[-1];
      out.add(v >> 8);
      out.add(v & 0xff);
    }
    return out;
  }

  final List<int> head = parseGroups(halves[0]);
  final List<int> rest =
      halves.length == 2 ? parseGroups(halves[1]) : const <int>[];
  if (head.contains(-1) || rest.contains(-1)) return null;
  final int known = head.length + rest.length + tail.length;
  if (halves.length == 1 && known != 16) return null;
  if (known > 16) return null;
  return <int>[
    ...head,
    ...List<int>.filled(16 - known, 0),
    ...rest,
    ...tail,
  ];
}

/// True when [ip] falls inside [cidr] (`addr/prefix`, bare addr
/// means host route). Family mismatch is a miss, not an error.
bool ipInCidr(String ip, String cidr) {
  final List<String> parts = cidr.trim().split('/');
  final List<int>? addr = parseIpBytes(ip);
  final List<int>? base = parseIpBytes(parts.first);
  if (addr == null || base == null || addr.length != base.length) {
    return false;
  }
  final int bits = addr.length * 8;
  final int prefix = parts.length > 1 ? (int.tryParse(parts[1]) ?? -1) : bits;
  if (prefix < 0 || prefix > bits) return false;
  for (int i = 0; i < prefix; i++) {
    final int byte = i ~/ 8;
    final int mask = 0x80 >> (i % 8);
    if ((addr[byte] & mask) != (base[byte] & mask)) return false;
  }
  return true;
}

/// Private / loopback / link-local / CGNAT / ULA ranges, matching
/// the kernel's `ip_is_private` notion closely enough for routing
/// simulation.
bool isPrivateIp(String ip) {
  const List<String> ranges = <String>[
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '127.0.0.0/8',
    '169.254.0.0/16',
    '100.64.0.0/10',
    '192.0.0.0/24',
    '198.18.0.0/15',
    '::1/128',
    'fc00::/7',
    'fe80::/10',
  ];
  return ranges.any((String r) => ipInCidr(ip, r));
}

List<String> _stringValues(Object? value) {
  if (value is List) {
    return value.map((Object? v) => v.toString()).toList();
  }
  if (value is String && value.isNotEmpty) return <String>[value];
  return const <String>[];
}

/// Fields in a source rule that a bare domain cannot decide.
const List<String> _nonDomainFields = <String>[
  'source_ip_cidr',
  'port',
  'port_range',
  'source_port',
  'source_port_range',
  'process_name',
  'process_path',
  'package_name',
  'network',
  'protocol',
  'wifi_ssid',
  'source_ip_is_private',
];

/// Evaluates one source-JSON rule object against [domain]
/// (already lower-cased). Returns the verdict and, on a hit, which
/// field/value matched.
(RulesetVerdict, String?) _evalSourceRule(
  Map<dynamic, dynamic> rule,
  String? domain, {
  String? ip,
}) {
  final Object? nested = rule['rules'];
  if (nested is List && nested.isNotEmpty) {
    // Logical rule: mode and/or over child rules.
    if (rule['mode'] != 'and' && rule['mode'] != 'or') {
      return (RulesetVerdict.unknown, null);
    }
    final bool isAnd = rule['mode'] == 'and';
    RulesetVerdict combined = isAnd ? RulesetVerdict.hit : RulesetVerdict.miss;
    String? hitDetail;
    for (final Object? child in nested) {
      if (child is! Map) continue;
      final (RulesetVerdict v, String? d) =
          _evalSourceRule(child, domain, ip: ip);
      if (v == RulesetVerdict.hit) hitDetail ??= d;
      combined = isAnd ? combined.and(v) : combined.or(v);
    }
    final RulesetVerdict out =
        rule['invert'] == true ? combined.inverted : combined;
    return (out, out == RulesetVerdict.hit ? hitDetail : null);
  }

  bool hasDomainField = false;
  String? hitDetail;
  for (final String v in _stringValues(rule['domain'])) {
    hasDomainField = true;
    if (domain != null && domain == v.toLowerCase()) hitDetail ??= '域名 $v';
  }
  for (final String v in _stringValues(rule['domain_suffix'])) {
    hasDomainField = true;
    if (domain != null && _suffixMatches(domain, v)) hitDetail ??= '后缀 $v';
  }
  for (final String v in _stringValues(rule['domain_keyword'])) {
    hasDomainField = true;
    if (domain != null && domain.contains(v.toLowerCase())) {
      hitDetail ??= '关键词 $v';
    }
  }
  bool regexUndecidable = false;
  for (final String v in _stringValues(rule['domain_regex'])) {
    hasDomainField = true;
    if (domain == null) continue;
    try {
      if (RegExp(v).hasMatch(domain)) hitDetail ??= '正则 $v';
    } catch (_) {
      // A regex Dart cannot compile might still be valid for the
      // kernel (RE2); the domain group is undecidable unless
      // another address field already hit (address fields OR).
      regexUndecidable = true;
    }
  }
  bool present(String f) {
    final Object? v = rule[f];
    return v != null && !(v is List && v.isEmpty) && v != '';
  }

  // Fields we do not model (or cannot decide from domain/IP)
  // make the rule unknown, never a guessed hit/miss. Presence
  // counts, not string values: source_ip_is_private is a bool.
  const Set<String> knownFields = <String>{
    'type',
    'mode',
    'rules',
    'invert',
    'domain',
    'domain_suffix',
    'domain_keyword',
    'domain_regex',
    'ip_cidr',
    'ip_is_private',
  };
  final bool hasNonDomain = _nonDomainFields.any(present) ||
      rule.keys.any(
        (Object? k) => !knownFields.contains(k.toString()) && present('$k'),
      );
  // Kernel default-rule grouping: the address fields (domain*,
  // ip_cidr, ip_is_private) OR together; non-address fields AND
  // with that bucket. A field whose input was not supplied
  // (domain fields with a bare IP, IP fields with a bare
  // domain) is unknown, never a guessed miss — but an unknown
  // address field does not veto a hit from another one.
  RulesetVerdict address = RulesetVerdict.miss;
  bool anyGroup = false;
  if (hasDomainField) {
    anyGroup = true;
    address = address.or(
      domain == null
          ? RulesetVerdict.unknown
          : hitDetail != null
              ? RulesetVerdict.hit
              : regexUndecidable
                  ? RulesetVerdict.unknown
                  : RulesetVerdict.miss,
    );
  }
  final List<String> cidrs = _stringValues(rule['ip_cidr']);
  if (cidrs.isNotEmpty) {
    anyGroup = true;
    if (ip == null) {
      address = address.or(RulesetVerdict.unknown);
    } else {
      final String? matched =
          cidrs.where((String c) => ipInCidr(ip, c)).firstOrNull;
      if (matched != null) hitDetail ??= 'IP 段 $matched';
      address = address
          .or(matched != null ? RulesetVerdict.hit : RulesetVerdict.miss);
    }
  }
  if (rule['ip_is_private'] is bool) {
    anyGroup = true;
    final bool want = rule['ip_is_private'] as bool;
    if (ip == null) {
      address = address.or(RulesetVerdict.unknown);
    } else {
      final bool ok = isPrivateIp(ip) == want;
      if (ok) hitDetail ??= '私有 IP=$want';
      address = address.or(ok ? RulesetVerdict.hit : RulesetVerdict.miss);
    }
  }
  RulesetVerdict combined = anyGroup ? address : RulesetVerdict.unknown;
  if (hasNonDomain) combined = combined.and(RulesetVerdict.unknown);
  final RulesetVerdict out =
      rule['invert'] == true ? combined.inverted : combined;
  return (out, out == RulesetVerdict.hit ? hitDetail : null);
}

/// Matches [domain] against decoded source-JSON rule-set content
/// (`{version, rules: [...]}`). Pure; unit-tested directly.
DomainVerdict matchDomainInSourceRuleset(
  Map<String, dynamic> decoded,
  String? domain,
  String tag, {
  String? ip,
}) {
  final Object? rules = decoded['rules'];
  if (rules is! List || rules.isEmpty) {
    return DomainVerdict(
      RulesetVerdict.unknown,
      '规则集 $tag 缓存内容无法识别',
    );
  }
  RulesetVerdict combined = RulesetVerdict.miss;
  String? hitDetail;
  for (final Object? rule in rules) {
    if (rule is! Map) continue;
    final (RulesetVerdict v, String? d) = _evalSourceRule(rule, domain, ip: ip);
    if (v == RulesetVerdict.hit) hitDetail ??= d;
    combined = combined.or(v);
    if (combined == RulesetVerdict.hit) break;
  }
  return switch (combined) {
    RulesetVerdict.hit =>
      DomainVerdict(combined, '命中规则集 $tag（${hitDetail ?? '域名规则'}）'),
    RulesetVerdict.miss => DomainVerdict(combined, '未命中规则集 $tag 的规则'),
    RulesetVerdict.unknown => DomainVerdict(
        combined,
        '规则集 $tag 含当前输入无法判定的条件',
      ),
  };
}

/// Parsed `.srs` sets by `path|size|mtime`, so repeated
/// simulations do not re-decompress large sets (ads-all etc.).
/// Bounded: cleared wholesale past a handful of entries.
final Map<String, SrsRuleSet> _srsCache = <String, SrsRuleSet>{};

Future<SrsRuleSet> _parsedSrs(String path, List<int> bytes) async {
  String stamp = '$path|${bytes.length}';
  try {
    final FileStat stat = await File(path).stat();
    stamp = '$path|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
  } catch (_) {
    // Fall back to the size stamp; correctness only needs the
    // parse to match these bytes, and size+path is close enough
    // for a cache key when stat is unavailable.
  }
  final SrsRuleSet? cached = _srsCache[stamp];
  if (cached != null) return cached;
  final SrsRuleSet parsed = SrsRuleSet.parse(bytes);
  if (_srsCache.length > 32) _srsCache.clear();
  _srsCache[stamp] = parsed;
  return parsed;
}

/// Matches [domain] against the cached file for [ref].
///
/// Missing/unreadable/corrupt caches yield
/// [RulesetVerdict.unknown] with the reason — never a guess.
Future<DomainVerdict> matchDomainInCachedRuleset(
  RuleSetRef ref,
  String domain,
) =>
    matchTargetInCachedRuleset(ref, domain: domain);

/// Like [matchDomainInCachedRuleset] but for a domain and/or IP
/// target. Binary `.srs` caches are parsed and evaluated locally
/// (see srs_ruleset.dart).
Future<DomainVerdict> matchTargetInCachedRuleset(
  RuleSetRef ref, {
  String? domain,
  String? ip,
}) async {
  final String tag = ref.logicalTag;
  final String? path = ref.path;
  if (path == null || path.isEmpty) {
    return DomainVerdict(
      RulesetVerdict.unknown,
      '规则集 $tag 尚未下载缓存，无法本地判定',
    );
  }
  final List<int> bytes;
  try {
    bytes = await File(path).readAsBytes();
  } catch (_) {
    return DomainVerdict(
      RulesetVerdict.unknown,
      '规则集 $tag 缓存文件不可读，无法本地判定',
    );
  }
  if (bytes.isEmpty) {
    return DomainVerdict(
      RulesetVerdict.unknown,
      '规则集 $tag 缓存为空，无法本地判定',
    );
  }
  // inspectRulesetBytes sniffs the real format and converts
  // YAML/text caches to source JSON; .srs stays binary.
  final RulesetInspection inspection;
  try {
    inspection = inspectRulesetBytes(bytes, urlHint: ref.url);
  } on FormatException {
    return DomainVerdict(
      RulesetVerdict.unknown,
      '规则集 $tag 缓存内容无法识别，无法本地判定',
    );
  }
  if (inspection.format == 'binary') {
    try {
      final SrsRuleSet parsed = await _parsedSrs(path, bytes);
      final (SrsVerdict verdict, String detail) =
          parsed.evaluate(domain: domain, ip: ip);
      return switch (verdict) {
        SrsVerdict.hit =>
          DomainVerdict(RulesetVerdict.hit, '命中规则集 $tag（$detail）'),
        SrsVerdict.miss =>
          DomainVerdict(RulesetVerdict.miss, '未命中规则集 $tag 的规则'),
        SrsVerdict.unknown => DomainVerdict(
            RulesetVerdict.unknown,
            '规则集 $tag 含当前输入无法判定的条件'
            '${domain != null && ip == null ? '（IP 段需解析后 IP）' : ''}',
          ),
      };
    } on FormatException catch (e) {
      return DomainVerdict(
        RulesetVerdict.unknown,
        '规则集 $tag 二进制缓存解析失败（${e.message}），'
        '请在规则集页更新该规则集后重试',
      );
    }
  }
  try {
    final Object? decoded = jsonDecode(utf8.decode(inspection.storedBytes));
    if (decoded is! Map) {
      return DomainVerdict(
        RulesetVerdict.unknown,
        '规则集 $tag 缓存内容无法识别',
      );
    }
    return matchDomainInSourceRuleset(
      decoded.cast<String, dynamic>(),
      domain,
      tag,
      ip: ip,
    );
  } catch (_) {
    return DomainVerdict(
      RulesetVerdict.unknown,
      '规则集 $tag 缓存解析失败，无法本地判定',
    );
  }
}

/// Evaluates a whole [FlowClass] against [domain], combining its
/// explicit domain conditions, its rule-sets (via
/// [matchDomainInCachedRuleset] over the enabled variants declared
/// in [profile]) and any non-domain conditions under the class
/// logic/invert, with three-valued semantics.
Future<DomainVerdict> evaluateFlowClassDomain(
  FlowClass flowClass,
  RoutingProfile profile,
  String domain,
) async {
  if (flowClass.isCatchAll) {
    return flowClass.invert
        ? const DomainVerdict(RulesetVerdict.miss, '无条件分类取反，匹配不到任何流量')
        : const DomainVerdict(RulesetVerdict.hit, '兜底分类，匹配全部流量');
  }
  final bool isAnd = flowClass.logic == FlowLogic.and;
  RulesetVerdict combined = isAnd ? RulesetVerdict.hit : RulesetVerdict.miss;
  final List<String> details = <String>[];
  void absorb(RulesetVerdict v, String? detail) {
    combined = isAnd ? combined.and(v) : combined.or(v);
    if (detail != null && detail.isNotEmpty) details.add(detail);
  }

  // Explicit domain conditions: each field is its own condition
  // group (OR inside the field's list), combining under the
  // class logic like every other group — an AND class with a
  // suffix and a keyword needs both, matching the logical rule
  // the compiler emits.
  void explicitGroup(
      List<String> values, bool Function(String) test, String label) {
    if (values.isEmpty) return;
    String? hit;
    for (final String v in values) {
      if (test(v)) hit ??= '命中显式$label $v';
    }
    absorb(hit != null ? RulesetVerdict.hit : RulesetVerdict.miss, hit);
  }

  explicitGroup(
      flowClass.domains, (String v) => domain == v.toLowerCase(), '域名');
  explicitGroup(
      flowClass.domainSuffixes, (String v) => _suffixMatches(domain, v), '后缀');
  explicitGroup(flowClass.domainKeywords,
      (String v) => domain.contains(v.toLowerCase()), '关键词');
  if (flowClass.domainRegexes.isNotEmpty) {
    String? hit;
    var regexUnknown = false;
    for (final String v in flowClass.domainRegexes) {
      try {
        if (RegExp(v).hasMatch(domain)) hit ??= '命中显式正则 $v';
      } catch (_) {
        regexUnknown = true;
      }
    }
    absorb(
      hit != null
          ? RulesetVerdict.hit
          : regexUnknown
              ? RulesetVerdict.unknown
              : RulesetVerdict.miss,
      hit,
    );
  }

  // Rule-sets: a logical tag matches when any enabled source
  // variant matches (compiler expansion); no enabled variant means
  // the reference is dropped from the compiled config entirely.
  for (final String tag in flowClass.ruleSetTags) {
    final List<RuleSetRef> variants = profile.ruleSets
        .where((RuleSetRef r) => r.enabled && r.logicalTag == tag)
        .toList();
    if (variants.isEmpty) {
      absorb(RulesetVerdict.miss, '规则集 $tag 未启用，不参与匹配');
      continue;
    }
    RulesetVerdict tagVerdict = RulesetVerdict.miss;
    String? tagDetail;
    for (final RuleSetRef variant in variants) {
      final DomainVerdict v = await matchDomainInCachedRuleset(variant, domain);
      if (v.verdict == RulesetVerdict.hit) tagDetail = v.detail;
      tagVerdict = tagVerdict.or(v.verdict);
      if (tagVerdict == RulesetVerdict.hit) break;
      tagDetail ??= v.detail;
    }
    absorb(tagVerdict, tagDetail);
  }

  // Non-domain conditions cannot be decided from a domain alone.
  final bool hasNonDomain = flowClass.ipCidrs.isNotEmpty ||
      flowClass.ports.isNotEmpty ||
      flowClass.portRanges.isNotEmpty ||
      flowClass.processNames.isNotEmpty ||
      flowClass.processPaths.isNotEmpty ||
      flowClass.packageNames.isNotEmpty ||
      flowClass.protocols.isNotEmpty ||
      flowClass.networks.isNotEmpty ||
      flowClass.wifiSsids.isNotEmpty ||
      flowClass.sourceIpCidrs.isNotEmpty ||
      flowClass.sourcePorts.isNotEmpty ||
      flowClass.ipIsPrivate != null;
  if (hasNonDomain) {
    absorb(RulesetVerdict.unknown, '含端口/IP/应用等非域名条件，单凭域名无法判定');
  }

  final RulesetVerdict out = flowClass.invert ? combined.inverted : combined;
  final String detail = details.join('；');
  return DomainVerdict(
    out,
    flowClass.invert && detail.isNotEmpty ? '$detail（分类取反）' : detail,
  );
}
