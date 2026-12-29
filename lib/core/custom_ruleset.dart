/// Custom (user-added) rule-set support: URL extraction / inference,
/// content inspection + conversion, and a curated recommended catalog.
///
/// The UI flow is: paste anything → [extractRulesetUrls] →
/// [inferCustomRuleset] per URL (editable draft) → download →
/// [inspectRulesetBytes] validates the real bytes and, for Clash YAML /
/// plain-text lists, converts them to sing-box source JSON
/// ([RulesetInspection.storedBytes]) so the kernel only ever sees
/// `binary` (.srs) or `source` (JSON) rule-sets.
///
/// Contract note: the UI lane calls the public names in this file
/// exactly as declared here; do not rename them.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:yaml/yaml.dart';

// ---------------------------------------------------------------------------
// Draft inference
// ---------------------------------------------------------------------------

/// Editable draft for one custom rule-set, inferred from its URL.
class CustomRulesetDraft {
  const CustomRulesetDraft({
    required this.url,
    required this.name,
    required this.tag,
    required this.format,
  });

  /// Normalized download URL (GitHub blob links already rewritten).
  final String url;

  /// Display name inferred from the file name (extension stripped).
  final String name;

  /// sing-box rule-set tag: lowercase, hyphenated, de-conflicted
  /// against existing tags with a `-2` / `-3` suffix.
  final String tag;

  /// `binary` (.srs) or `source` (JSON, incl. YAML/text lists that
  /// [inspectRulesetBytes] converts to source JSON before storing).
  final String format;

  /// Human label for [format], refined by the URL extension.
  String get formatLabel {
    switch (_extensionOf(url)) {
      case 'srs':
        return '二进制规则集（.srs）';
      case 'json':
        return '源码规则集（JSON）';
      case 'yaml':
      case 'yml':
        return 'Clash YAML 列表（自动转换）';
      case 'txt':
      case 'list':
        return '文本列表（自动转换）';
      default:
        return format == 'binary' ? '二进制规则集（.srs）' : '自动识别格式';
    }
  }
}

final RegExp _urlPattern = RegExp(
  r'''https?://[^\s<>"'，。；、）】》」』]+''',
  caseSensitive: false,
);

/// Extracts every http(s) URL from free-form [text] (multi-line paste,
/// markdown, prose with links mixed in), normalized via
/// [normalizeRulesetUrl] and de-duplicated in first-seen order.
List<String> extractRulesetUrls(String text) {
  final seen = <String>{};
  final urls = <String>[];
  for (final match in _urlPattern.allMatches(text)) {
    var raw = match.group(0)!;
    // Trailing sentence punctuation / markdown closers are not part
    // of the URL: `（见 https://x/y.srs）。` or `[a](https://x/y.srs)`.
    while (raw.isNotEmpty && '),.;:!?]}>'.contains(raw[raw.length - 1])) {
      raw = raw.substring(0, raw.length - 1);
    }
    if (raw.isEmpty) continue;
    final url = normalizeRulesetUrl(raw);
    if (seen.add(url)) urls.add(url);
  }
  return urls;
}

/// Rewrites a GitHub web URL to its raw-content form:
/// `github.com/<owner>/<repo>/blob/<branch>/<path>` (or `/raw/`) →
/// `raw.githubusercontent.com/<owner>/<repo>/<branch>/<path>`.
/// Anything else is returned trimmed but otherwise unchanged.
String normalizeRulesetUrl(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return trimmed;
  final host = uri.host.toLowerCase();
  if (host != 'github.com' && host != 'www.github.com') return trimmed;
  final parts = uri.pathSegments;
  if (parts.length < 5 || (parts[2] != 'blob' && parts[2] != 'raw')) {
    return trimmed;
  }
  final rest = parts.skip(3).map(Uri.encodeComponent).join('/');
  return 'https://raw.githubusercontent.com/${parts[0]}/${parts[1]}/$rest';
}

String _extensionOf(String url) {
  final uri = Uri.tryParse(url);
  final path = uri?.path ?? url;
  final name = path.split('/').last;
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

const Set<String> _knownExtensions = <String>{
  'srs',
  'json',
  'yaml',
  'yml',
  'txt',
  'list',
};

/// Infers name / tag / format for [url] from its file name.
///
/// The tag is the lowercased, hyphenated file base name; when it
/// collides with [existingTags] a `-2`, `-3`, … suffix is appended.
/// `.srs` is `binary`; `.json` and the convertible list formats
/// (`.yaml` / `.yml` / `.txt` / `.list`, plus unknown extensions whose
/// content will be sniffed at download time) are `source`.
CustomRulesetDraft inferCustomRuleset(
  String url, {
  Set<String> existingTags = const <String>{},
}) {
  final normalized = normalizeRulesetUrl(url);
  final uri = Uri.tryParse(normalized);
  var fileName = '';
  if (uri != null && uri.pathSegments.isNotEmpty) {
    fileName = uri.pathSegments.last;
  }
  try {
    fileName = Uri.decodeComponent(fileName);
  } catch (_) {
    // Keep the raw segment; slugifying below still yields a tag.
  }
  final ext = _extensionOf(normalized);
  var base = fileName;
  if (_knownExtensions.contains(ext) && base.length > ext.length + 1) {
    base = base.substring(0, base.length - ext.length - 1);
  }
  final name = base.trim().isEmpty ? '自定义规则集' : base.trim();
  var slug = name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.isEmpty) slug = 'custom-ruleset';
  var tag = slug;
  var suffix = 2;
  while (existingTags.contains(tag)) {
    tag = '$slug-${suffix++}';
  }
  return CustomRulesetDraft(
    url: normalized,
    name: name,
    tag: tag,
    format: ext == 'srs' ? 'binary' : 'source',
  );
}

// ---------------------------------------------------------------------------
// Inspection / conversion
// ---------------------------------------------------------------------------

/// Result of validating (and possibly converting) downloaded bytes.
class RulesetInspection {
  const RulesetInspection({
    required this.format,
    required this.entryCount,
    required this.sizeBytes,
    required this.storedBytes,
    required this.summary,
  });

  /// `binary` (.srs) or `source` (sing-box source JSON).
  final String format;

  /// Number of matcher entries, when countable. Null for `.srs`
  /// binaries (the compressed payload is not decoded here).
  final int? entryCount;

  /// Size of [storedBytes] — what will be written to the cache.
  final int sizeBytes;

  /// Bytes to persist: original bytes for `.srs` / source JSON,
  /// converted source-JSON bytes for YAML / text lists.
  final List<int> storedBytes;

  /// One-line Chinese summary for the UI, e.g. `源码规则集 · 123 条`.
  final String summary;
}

String _sizeLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Validates downloaded rule-set [bytes] and returns what to store.
///
/// Recognised inputs:
/// - sing-box `.srs` binary (magic `SRS` + version byte);
/// - sing-box source JSON (`{version, rules: [...]}`);
/// - Clash / mihomo rule-provider YAML (`payload:` list);
/// - plain-text lists: `DOMAIN,` / `DOMAIN-SUFFIX,` /
///   `DOMAIN-KEYWORD,` / `IP-CIDR,` / `IP-CIDR6,` lines, `+.domain`
///   suffix entries, bare domains and bare CIDRs.
///
/// YAML / text inputs are converted to sing-box source JSON in
/// [RulesetInspection.storedBytes]. [urlHint] (the download URL) only
/// sharpens error messages; content sniffing always wins.
///
/// Throws [FormatException] with a plain-Chinese reason when the
/// content is empty, an HTML error page, or not a rule-set at all.
RulesetInspection inspectRulesetBytes(List<int> bytes, {String? urlHint}) {
  if (bytes.isEmpty) {
    throw const FormatException('规则集内容为空，下载到的文件是空的');
  }
  // .srs magic "SRS" + a binary version byte. A text file merely
  // starting with the letters SRS has a printable 4th byte instead.
  if (bytes.length >= 4 &&
      bytes[0] == 0x53 &&
      bytes[1] == 0x52 &&
      bytes[2] == 0x53 &&
      bytes[3] < 0x20) {
    if (bytes.length < 5) {
      throw const FormatException('二进制规则集（.srs）文件不完整，可能下载中断');
    }
    return RulesetInspection(
      format: 'binary',
      entryCount: null,
      sizeBytes: bytes.length,
      storedBytes: bytes,
      summary: '二进制规则集（.srs）· ${_sizeLabel(bytes.length)}',
    );
  }

  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    final hint = urlHint != null && _extensionOf(urlHint) == 'srs'
        ? '地址指向 .srs 文件，但下载到的内容不是二进制规则集，'
            '链接可能已失效或返回了错误页'
        : '下载到的内容不是规则集（既不是 .srs 二进制，'
            '也不是 JSON / YAML / 文本列表）';
    throw FormatException(hint);
  }
  final body = text.startsWith('\uFEFF') ? text.substring(1) : text;
  final trimmed = body.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('规则集内容为空，下载到的文件是空的');
  }
  final lowerHead = trimmed.toLowerCase();
  if (lowerHead.startsWith('<!doctype html') ||
      lowerHead.startsWith('<html') ||
      lowerHead.startsWith('<head') ||
      lowerHead.startsWith('<body')) {
    throw const FormatException(
      '下载到的是网页（HTML）而不是规则集，地址可能已失效、需要登录，'
      '或填的是介绍页链接而不是文件直链',
    );
  }

  if (trimmed.startsWith('{')) {
    return _inspectSourceJson(bytes, trimmed);
  }
  return _inspectListText(body, urlHint: urlHint);
}

/// Async wrapper: large text/JSON payloads are parsed+converted in
/// a background isolate so batch updates do not jank the UI.
/// Small payloads and .srs binaries (magic check only) stay sync.
Future<RulesetInspection> inspectRulesetBytesAsync(List<int> bytes,
    {String? urlHint}) {
  final bool isSrs = bytes.length >= 4 &&
      bytes[0] == 0x53 &&
      bytes[1] == 0x52 &&
      bytes[2] == 0x53 &&
      bytes[3] < 0x20;
  if (isSrs || bytes.length < 256 * 1024) {
    return Future<RulesetInspection>.value(
        inspectRulesetBytes(bytes, urlHint: urlHint));
  }
  final Uint8List copy = Uint8List.fromList(bytes);
  return Isolate.run(() => inspectRulesetBytes(copy, urlHint: urlHint));
}

const List<String> _countableFields = <String>[
  'domain',
  'domain_suffix',
  'domain_keyword',
  'domain_regex',
  'ip_cidr',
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
];

int _countSourceRule(Object? rule) {
  if (rule is! Map) return 0;
  var count = 0;
  for (final field in _countableFields) {
    final value = rule[field];
    if (value is List) {
      count += value.length;
    } else if (value != null) {
      count += 1;
    }
  }
  final nested = rule['rules'];
  if (nested is List) {
    for (final child in nested) {
      count += _countSourceRule(child);
    }
  }
  if (count == 0 && rule.isNotEmpty) count = 1;
  return count;
}

RulesetInspection _inspectSourceJson(List<int> bytes, String trimmed) {
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    throw const FormatException('内容看起来像 JSON，但解析失败，文件可能损坏或被截断');
  }
  if (decoded is! Map) {
    throw const FormatException('JSON 内容不是 sing-box 源码规则集（缺少 rules 列表）');
  }
  final rules = decoded['rules'];
  if (rules is! List || rules.isEmpty) {
    final message = decoded['message'];
    if (message is String && message.isNotEmpty) {
      throw FormatException('服务器返回错误信息「$message」，不是规则集，地址可能不存在');
    }
    throw const FormatException('JSON 内容不是 sing-box 源码规则集（缺少 rules 列表）');
  }
  var entryCount = 0;
  for (final rule in rules) {
    if (rule is! Map || rule.isEmpty) {
      throw const FormatException('源码规则集的 rules 里有无效条目，文件可能损坏');
    }
    entryCount += _countSourceRule(rule);
  }
  if (entryCount == 0) {
    throw const FormatException('源码规则集里没有任何有效规则');
  }
  return RulesetInspection(
    format: 'source',
    entryCount: entryCount,
    sizeBytes: bytes.length,
    storedBytes: bytes,
    summary: '源码规则集（JSON）· $entryCount 条 · ${_sizeLabel(bytes.length)}',
  );
}

/// Accumulates converted matcher values, de-duplicated per field.
class _ConvertedRules {
  final Map<String, List<String>> _byField = <String, List<String>>{};
  final Map<String, Set<String>> _seen = <String, Set<String>>{};
  int skipped = 0;

  void add(String field, String value) {
    if ((_seen[field] ??= <String>{}).add(value)) {
      (_byField[field] ??= <String>[]).add(value);
    }
  }

  int get entryCount =>
      _byField.values.fold(0, (sum, list) => sum + list.length);

  List<int> toStoredBytes() {
    // One rule per field: inside a single sing-box rule the
    // different matcher fields combine with AND (only the values
    // within one field are OR), so a mixed text list such as
    // DOMAIN-SUFFIX + IP-CIDR merged into one rule would require
    // a connection to match the domain *and* the CIDR at once and
    // effectively never hit. Separate rules combine with OR,
    // which is what list authors mean.
    final rules = <Map<String, dynamic>>[
      for (final entry in _byField.entries)
        <String, dynamic>{
          entry.key: (entry.key == 'port' || entry.key == 'source_port')
              // sing-box expects port lists as numbers, not strings.
              ? entry.value.map(int.parse).toList()
              : entry.value,
        },
    ];
    // Version 1 covers every field emitted here and is accepted by
    // all sing-box kernels SkyLane ships.
    return utf8.encode(jsonEncode(<String, dynamic>{
      'version': 1,
      'rules': rules,
    }));
  }
}

final RegExp _domainPattern = RegExp(
  r'^(?=.{1,253}$)[a-z0-9_-]+(\.[a-z0-9_-]+)+$',
);
final RegExp _ipv4Pattern =
    RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');

bool _isIpv4(String value) {
  final match = _ipv4Pattern.firstMatch(value);
  if (match == null) return false;
  for (var i = 1; i <= 4; i++) {
    if (int.parse(match.group(i)!) > 255) return false;
  }
  return true;
}

bool _isIpv6(String value) {
  if (!value.contains(':')) return false;
  if (!RegExp(r'^[0-9a-fA-F:]+$').hasMatch(value)) return false;
  return value.contains('::') || ':'.allMatches(value).length >= 2;
}

/// Validates `addr[/prefix]`; returns the normalized CIDR or null.
/// A bare IP gains its host prefix (`/32` / `/128`).
String? _normalizeCidr(String raw) {
  final value = raw.trim();
  final slash = value.lastIndexOf('/');
  final addr = slash < 0 ? value : value.substring(0, slash);
  final isV4 = _isIpv4(addr);
  final isV6 = !isV4 && _isIpv6(addr);
  if (!isV4 && !isV6) return null;
  if (slash < 0) return '$addr/${isV4 ? 32 : 128}';
  final prefix = int.tryParse(value.substring(slash + 1));
  if (prefix == null || prefix < 0 || prefix > (isV4 ? 32 : 128)) {
    return null;
  }
  return '$addr/$prefix';
}

String? _normalizeDomain(String raw, {bool requireDot = true}) {
  var value = raw.trim().toLowerCase();
  if (value.endsWith('.')) value = value.substring(0, value.length - 1);
  if (value.isEmpty || value.contains(' ') || value.contains('/')) {
    return null;
  }
  if (_domainPattern.hasMatch(value)) return value;
  if (!requireDot && RegExp(r'^[a-z0-9_-]+$').hasMatch(value)) return value;
  return null;
}

/// Converts one list entry (Clash classical line, `+.domain`, bare
/// domain / CIDR) into [out]. Returns false when unrecognised.
bool _convertEntry(String rawLine, _ConvertedRules out) {
  var line = rawLine.trim();
  if (line.isEmpty ||
      line.startsWith('#') ||
      line.startsWith('//') ||
      line.startsWith(';')) {
    return true; // Blank / comment: not an error, not skipped.
  }
  // Strip surrounding quotes left by sloppy YAML / text exports.
  if (line.length >= 2 &&
      ((line.startsWith("'") && line.endsWith("'")) ||
          (line.startsWith('"') && line.endsWith('"')))) {
    line = line.substring(1, line.length - 1).trim();
  }

  final comma = line.indexOf(',');
  if (comma > 0) {
    final type = line.substring(0, comma).trim().toUpperCase();
    final rest = line.substring(comma + 1).trim();
    // Classical entries may carry trailing options / policy
    // (`IP-CIDR,1.2.3.0/24,no-resolve`); the value is the first field,
    // except regexes which may legitimately contain commas.
    final value = rest.split(',').first.trim();
    switch (type) {
      case 'DOMAIN':
        final domain = _normalizeDomain(value, requireDot: false);
        if (domain == null) return false;
        out.add('domain', domain);
        return true;
      case 'DOMAIN-SUFFIX':
        final domain = _normalizeDomain(value, requireDot: false);
        if (domain == null) return false;
        out.add('domain_suffix', domain);
        return true;
      case 'DOMAIN-KEYWORD':
        if (value.isEmpty) return false;
        out.add('domain_keyword', value.toLowerCase());
        return true;
      case 'DOMAIN-REGEX':
        if (rest.isEmpty) return false;
        out.add('domain_regex', rest);
        return true;
      case 'IP-CIDR':
      case 'IP-CIDR6':
        final cidr = _normalizeCidr(value);
        if (cidr == null) return false;
        out.add('ip_cidr', cidr);
        return true;
      case 'SRC-IP-CIDR':
        final cidr = _normalizeCidr(value);
        if (cidr == null) return false;
        out.add('source_ip_cidr', cidr);
        return true;
      case 'DST-PORT':
        final port = int.tryParse(value);
        if (port == null || port < 0 || port > 65535) return false;
        out.add('port', '$port');
        return true;
      case 'PROCESS-NAME':
        if (value.isEmpty) return false;
        out.add('process_name', value);
        return true;
      default:
        // GEOIP / RULE-SET / MATCH / … cannot be expressed inside a
        // single rule-set; count as skipped, keep converting the rest.
        return false;
    }
  }

  if (line.startsWith('+.') || line.startsWith('*.')) {
    final domain = _normalizeDomain(line.substring(2));
    if (domain == null) return false;
    out.add('domain_suffix', domain);
    return true;
  }
  if (line.startsWith('.')) {
    final domain = _normalizeDomain(line.substring(1));
    if (domain == null) return false;
    out.add('domain_suffix', domain);
    return true;
  }
  final cidr = _normalizeCidr(line);
  if (cidr != null) {
    out.add('ip_cidr', cidr);
    return true;
  }
  // Bare domain: list authors mean "this domain and its subdomains".
  final domain = _normalizeDomain(line);
  if (domain != null) {
    out.add('domain_suffix', domain);
    return true;
  }
  return false;
}

RulesetInspection _inspectListText(String body, {String? urlHint}) {
  final hintExt = urlHint == null ? '' : _extensionOf(urlHint);
  final hasPayload = RegExp(r'^\s*payload\s*:', multiLine: true).hasMatch(body);
  final lines = body.split('\n');
  final nonEmpty = lines.where((l) => l.trim().isNotEmpty).toList();
  final dashLines = nonEmpty.where((l) => l.trimLeft().startsWith('- ')).length;
  final looksYaml = hasPayload ||
      hintExt == 'yaml' ||
      hintExt == 'yml' ||
      (nonEmpty.isNotEmpty && dashLines * 2 > nonEmpty.length);

  final converted = _ConvertedRules();
  var sourceLabel = '文本列表';
  if (looksYaml) {
    final entries = _yamlEntries(body, required: hasPayload);
    if (entries != null) {
      sourceLabel = 'Clash YAML 列表';
      for (final entry in entries) {
        if (!_convertEntry(entry, converted)) converted.skipped++;
      }
    }
  }
  if (converted.entryCount == 0 && converted.skipped == 0) {
    // Not YAML (or YAML without a usable payload): plain-text lines.
    sourceLabel = '文本列表';
    for (final line in lines) {
      if (!_convertEntry(line, converted)) converted.skipped++;
    }
  }
  if (converted.entryCount == 0) {
    throw const FormatException(
      '没有识别到有效的域名或 IP 规则，下载到的内容不是规则集，'
      '或格式不受支持（支持 .srs、sing-box JSON、Clash YAML payload、'
      '域名/IP 文本列表）',
    );
  }
  final stored = converted.toStoredBytes();
  final skippedNote =
      converted.skipped > 0 ? '，跳过 ${converted.skipped} 条不支持的条目' : '';
  return RulesetInspection(
    format: 'source',
    entryCount: converted.entryCount,
    sizeBytes: stored.length,
    storedBytes: stored,
    summary: '$sourceLabel（已转换）· ${converted.entryCount} 条$skippedNote',
  );
}

/// Payload / top-level list entries of a Clash YAML document, or null
/// when the document has neither. Throws when a `payload:` document
/// is malformed YAML.
List<String>? _yamlEntries(String body, {required bool required}) {
  final Object? doc;
  try {
    doc = loadYaml(body);
  } on YamlException {
    if (required) {
      throw const FormatException('Clash YAML 解析失败，文件可能损坏或格式不对');
    }
    return null;
  }
  Object? list;
  if (doc is Map) {
    list = doc['payload'];
  } else if (doc is List) {
    list = doc;
  }
  if (list is! List) return null;
  return list.map((e) => e.toString()).toList();
}

// ---------------------------------------------------------------------------
// Recommended catalog
// ---------------------------------------------------------------------------

/// One entry of the one-tap recommended catalog.
class RecommendedRuleset {
  const RecommendedRuleset({
    required this.name,
    required this.tag,
    required this.url,
    required this.description,
    required this.group,
    required this.suggestedAction,
  });

  final String name;

  /// `custom-` prefixed so it never collides with preset tags.
  final String tag;
  final String url;

  /// Chinese one-liner shown under the name.
  final String description;

  /// 广告 / AI / 国内直连 / 流媒体 / 社交 / 游戏.
  final String group;

  /// Suggested routing action: `proxy` / `direct` / `reject`.
  final String suggestedAction;
}

/// Curated open-source rule-sets for one-tap adding.
///
/// Every URL is one already verified in `ruleset_sources.dart`
/// (HEAD-checked 2026-12-28): DustinWin `sing-box-ruleset` branch,
/// Loyalsoldier geoip `release/srs`, MetaCubeX `sing` branch.
/// Do not add URLs that have not been verified the same way — a 404
/// rule-set prevents the kernel from starting.
const List<RecommendedRuleset> recommendedRulesets = <RecommendedRuleset>[
  // -- 广告 -------------------------------------------------------------
  RecommendedRuleset(
    name: '广告拦截（DustinWin）',
    tag: 'custom-dustin-ads',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/ads.srs',
    description: '常见广告与跟踪域名，配合拦截动作使用',
    group: '广告',
    suggestedAction: 'reject',
  ),
  // -- AI ---------------------------------------------------------------
  RecommendedRuleset(
    name: 'AI 服务（DustinWin）',
    tag: 'custom-dustin-ai',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/ai.srs',
    description: 'OpenAI、Claude 等 AI 服务域名，国内优化分类',
    group: 'AI',
    suggestedAction: 'proxy',
  ),
  RecommendedRuleset(
    name: 'OpenAI（MetaCubeX）',
    tag: 'custom-meta-openai',
    url: 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/'
        'sing/geo/geosite/openai.srs',
    description: 'MetaCubeX 维护的 OpenAI 域名集',
    group: 'AI',
    suggestedAction: 'proxy',
  ),
  // -- 国内直连 -----------------------------------------------------------
  RecommendedRuleset(
    name: '国内域名（DustinWin）',
    tag: 'custom-dustin-cn',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/cn.srs',
    description: '国内站点域名，直连更快',
    group: '国内直连',
    suggestedAction: 'direct',
  ),
  RecommendedRuleset(
    name: '国内 IP（DustinWin）',
    tag: 'custom-dustin-cnip',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/cnip.srs',
    description: '国内 IP 段，域名解析后按 IP 直连兜底',
    group: '国内直连',
    suggestedAction: 'direct',
  ),
  RecommendedRuleset(
    name: '国内域名（MetaCubeX）',
    tag: 'custom-meta-cn',
    url: 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/'
        'sing/geo/geosite/cn.srs',
    description: 'MetaCubeX 维护的国内域名集',
    group: '国内直连',
    suggestedAction: 'direct',
  ),
  RecommendedRuleset(
    name: 'Apple 国内服务（DustinWin）',
    tag: 'custom-dustin-apple-cn',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/apple-cn.srs',
    description: 'Apple 国内 CDN 等服务，直连下载更快',
    group: '国内直连',
    suggestedAction: 'direct',
  ),
  RecommendedRuleset(
    name: 'Microsoft 国内服务（DustinWin）',
    tag: 'custom-dustin-microsoft-cn',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/microsoft-cn.srs',
    description: 'Microsoft 国内服务域名，直连更稳',
    group: '国内直连',
    suggestedAction: 'direct',
  ),
  // -- 流媒体 -------------------------------------------------------------
  RecommendedRuleset(
    name: 'YouTube（DustinWin）',
    tag: 'custom-dustin-youtube',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/youtube.srs',
    description: 'YouTube 域名，走代理解锁与加速',
    group: '流媒体',
    suggestedAction: 'proxy',
  ),
  RecommendedRuleset(
    name: 'Netflix 域名（DustinWin）',
    tag: 'custom-dustin-netflix',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/netflix.srs',
    description: 'Netflix 域名，走代理解锁',
    group: '流媒体',
    suggestedAction: 'proxy',
  ),
  RecommendedRuleset(
    name: 'Netflix IP（Loyalsoldier）',
    tag: 'custom-loyal-netflix-ip',
    url: 'https://raw.githubusercontent.com/Loyalsoldier/geoip/'
        'release/srs/netflix.srs',
    description: 'Netflix IP 段，配合域名集防漏',
    group: '流媒体',
    suggestedAction: 'proxy',
  ),
  RecommendedRuleset(
    name: 'Google IP（Loyalsoldier）',
    tag: 'custom-loyal-google',
    url: 'https://raw.githubusercontent.com/Loyalsoldier/geoip/'
        'release/srs/google.srs',
    description: 'Google 服务 IP 段',
    group: '流媒体',
    suggestedAction: 'proxy',
  ),
  // -- 社交 ---------------------------------------------------------------
  RecommendedRuleset(
    name: 'Telegram IP（Loyalsoldier）',
    tag: 'custom-loyal-telegram',
    url: 'https://raw.githubusercontent.com/Loyalsoldier/geoip/'
        'release/srs/telegram.srs',
    description: 'Telegram 服务器 IP 段，客户端直连 IP 时靠它命中',
    group: '社交',
    suggestedAction: 'proxy',
  ),
  RecommendedRuleset(
    name: 'Twitter / X IP（Loyalsoldier）',
    tag: 'custom-loyal-twitter',
    url: 'https://raw.githubusercontent.com/Loyalsoldier/geoip/'
        'release/srs/twitter.srs',
    description: 'Twitter / X 服务 IP 段',
    group: '社交',
    suggestedAction: 'proxy',
  ),
  RecommendedRuleset(
    name: 'Facebook IP（Loyalsoldier）',
    tag: 'custom-loyal-facebook',
    url: 'https://raw.githubusercontent.com/Loyalsoldier/geoip/'
        'release/srs/facebook.srs',
    description: 'Facebook / Meta 服务 IP 段',
    group: '社交',
    suggestedAction: 'proxy',
  ),
  // -- 游戏 ---------------------------------------------------------------
  RecommendedRuleset(
    name: '游戏平台（DustinWin）',
    tag: 'custom-dustin-games',
    url: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/games.srs',
    description: 'Steam、Epic 等游戏平台域名',
    group: '游戏',
    suggestedAction: 'proxy',
  ),
];

// ---------------------------------------------------------------------------
// Add templates (custom add sheet)
// ---------------------------------------------------------------------------

/// One-tap template for the custom-add sheet: fills an example
/// link and pre-selects the matching disposition. Real entries
/// reuse verified catalog URLs; format templates use an
/// `example.com` placeholder the user replaces with their link.
class RulesetAddTemplate {
  const RulesetAddTemplate({
    required this.label,
    required this.exampleUrl,
    required this.actionLabel,
    required this.hint,
    this.isPlaceholder = false,
  });

  final String label;
  final String exampleUrl;

  /// 代理 / 直连 / 拦截 — pre-selected disposition in the sheet.
  final String actionLabel;
  final String hint;
  final bool isPlaceholder;
}

const List<RulesetAddTemplate> rulesetAddTemplates = <RulesetAddTemplate>[
  RulesetAddTemplate(
    label: '广告拦截 · .srs',
    exampleUrl: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/ads.srs',
    actionLabel: '拦截',
    hint: '已填入广告集示例，处置预选「拦截」，可直接添加或换成你的链接',
  ),
  RulesetAddTemplate(
    label: '国内直连 · .srs',
    exampleUrl: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/cn.srs',
    actionLabel: '直连',
    hint: '已填入国内域名集示例，处置预选「直连」',
  ),
  RulesetAddTemplate(
    label: 'AI 代理 · .srs',
    exampleUrl: 'https://raw.githubusercontent.com/DustinWin/'
        'ruleset_geodata/sing-box-ruleset/ai.srs',
    actionLabel: '代理',
    hint: '已填入 AI 服务集示例，处置预选「代理」',
  ),
  RulesetAddTemplate(
    label: 'sing-box JSON 模板',
    exampleUrl: 'https://example.com/rules.json',
    actionLabel: '代理',
    hint: '把 example.com 换成你的源码 JSON 直链（{version, rules:[…]}）',
    isPlaceholder: true,
  ),
  RulesetAddTemplate(
    label: 'Clash YAML 模板',
    exampleUrl: 'https://example.com/rules.yaml',
    actionLabel: '代理',
    hint: '把 example.com 换成你的 Clash rule-provider YAML 直链（payload 列表）',
    isPlaceholder: true,
  ),
  RulesetAddTemplate(
    label: '文本列表模板',
    exampleUrl: 'https://example.com/rules.txt',
    actionLabel: '代理',
    hint: '把 example.com 换成你的文本列表直链（DOMAIN-SUFFIX,example.com 每行一条）',
    isPlaceholder: true,
  ),
];
