/// Rule-set sources the user can switch between.
///
/// Three built-in sources (all GPL-family, audited in
/// docs/rulesets.md) plus a custom URL template. Paths and category
/// availability were HEAD-verified 2026-12-28:
///
/// - SagerNet: `sing-geosite/rule-set/geosite-<cat>.srs`,
///   `sing-geoip/rule-set/geoip-<cc>.srs` — every preset category.
/// - MetaCubeX meta-rules-dat `sing` branch:
///   `geo/geosite/<cat>.srs`, `geo/geoip/<cc>.srs` — every preset
///   category checked (ads/cn/openai/youtube/... all 200).
/// - DustinWin ruleset_geodata `sing-box-ruleset` branch: flat
///   `<name>.srs` with its own naming (ads / ai / games / cnip /
///   apple-cn / microsoft-cn) and only a subset of categories;
///   unmapped categories are reported unsupported and keep their
///   previous source URL instead of pointing at a 404.
library;

/// Source ids (persisted on the profile).
///
/// Built-ins are fixed; custom library entries use the legacy
/// singleton id `custom` (migrated profiles) or `custom:<stable-id>`
/// for every source created in the library. The id — never the
/// display name — is the variant tag suffix.
abstract final class RulesetSource {
  static const String sagernet = 'sagernet';
  static const String metacubex = 'metacubex';
  static const String dustinwin = 'dustinwin';
  static const String loyalsoldier = 'loyalsoldier';

  /// Legacy singleton custom source id (pre-library profiles).
  static const String custom = 'custom';

  /// Built-in ids in recommendation order for the source picker.
  static const List<String> builtinIds = <String>[
    sagernet,
    dustinwin,
    metacubex,
    loyalsoldier,
  ];

  /// Iteration order is the recommendation ranking shown in the
  /// source picker. The `custom` entry is only the fallback label
  /// for the migrated legacy source; library entries show their
  /// own names.
  static const Map<String, String> labels = <String, String>{
    sagernet: 'SagerNet 官方',
    dustinwin: 'DustinWin',
    metacubex: 'MetaCubeX',
    loyalsoldier: 'Loyalsoldier GeoIP',
    custom: '自定义模板',
  };
}

bool isBuiltinRulesetSource(String source) =>
    RulesetSource.builtinIds.contains(source);

/// True for the legacy `custom` id and every library `custom:<id>`.
bool isCustomRulesetSource(String source) =>
    source == RulesetSource.custom || source.startsWith('custom:');

/// Logical category of a preset tag: `geosite-openai` -> `openai`,
/// `geoip-cn` -> `geoip-cn` (kept whole, it is the IP set).
String? logicalCategoryOf(String tag) {
  if (tag.startsWith('geosite-')) return tag.substring('geosite-'.length);
  if (tag.startsWith('geoip-')) return tag;
  return null;
}

/// DustinWin file names for the categories it actually publishes.
/// Anything absent here is unsupported by that source.
const Map<String, String> _dustinNames = <String, String>{
  'category-ads-all': 'ads',
  'private': 'private',
  'openai': 'ai',
  'anthropic': 'ai',
  'category-ai-!cn': 'ai',
  'youtube': 'youtube',
  'netflix': 'netflix',
  'spotify': 'spotify',
  'disney': 'disney',
  'tiktok': 'tiktok',
  'cn': 'cn',
  'geoip-cn': 'cnip',
  'category-games': 'games',
  'apple': 'apple-cn',
  'microsoft': 'microsoft-cn',
};

/// URL for [tag] under [source], or null when the source does not
/// publish that category (caller keeps the previous URL and labels
/// the set as unsupported by the chosen source).
///
/// [customTemplate] may contain `{tag}` (full tag, e.g.
/// `geosite-cn`) and `{category}` (e.g. `cn`; `geoip-cn` stays
/// whole).
String? rulesetUrlFor(
  String source,
  String tag, {
  String? customTemplate,
}) {
  final category = logicalCategoryOf(tag);
  if (category == null) return null;
  final isGeoip = category.startsWith('geoip-');
  switch (source) {
    case RulesetSource.sagernet:
      return isGeoip
          ? 'https://raw.githubusercontent.com/SagerNet/sing-geoip/'
              'rule-set/$category.srs'
          : 'https://raw.githubusercontent.com/SagerNet/sing-geosite/'
              'rule-set/geosite-$category.srs';
    case RulesetSource.metacubex:
      return isGeoip
          ? 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/'
              'sing/geo/geoip/${category.substring('geoip-'.length)}.srs'
          : 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/'
              'sing/geo/geosite/$category.srs';
    case RulesetSource.dustinwin:
      final name = _dustinNames[category];
      if (name == null) return null;
      return 'https://raw.githubusercontent.com/DustinWin/'
          'ruleset_geodata/sing-box-ruleset/$name.srs';
    case RulesetSource.loyalsoldier:
      final name = _loyalNames[category];
      if (name == null) return null;
      return 'https://raw.githubusercontent.com/Loyalsoldier/geoip/'
          'release/srs/$name.srs';
    default:
      if (!isCustomRulesetSource(source)) return null;
      final template = customTemplate?.trim() ?? '';
      if (template.isEmpty) return null;
      return expandCustomRulesetTemplate(template, tag);
  }
}

/// Expands `{tag}` (full tag, e.g. `geosite-cn`) and `{category}`
/// (e.g. `cn`; `geoip-cn` stays whole) in a custom URL template.
String expandCustomRulesetTemplate(String template, String tag) {
  final String category = logicalCategoryOf(tag) ?? tag;
  return template
      .trim()
      .replaceAll('{tag}', tag)
      .replaceAll('{category}', category);
}

/// Validates a custom source URL template for saving. Returns a
/// plain-Chinese error, or null when usable: http/https URL with a
/// host, containing `{tag}` or `{category}` (so every category
/// maps to its own file), and no unknown placeholders. Format
/// only — reachability/content are checked by downloading.
String? validateCustomRulesetTemplate(String template) {
  final String value = template.trim();
  if (value.isEmpty) return '请填写 URL 模板';
  if (RegExp(r'\s').hasMatch(value)) return 'URL 模板不能包含空格';
  if (!value.contains('{tag}') && !value.contains('{category}')) {
    return 'URL 模板需包含 {tag} 或 {category} 占位符';
  }
  final String expanded = expandCustomRulesetTemplate(value, 'geosite-cn');
  if (expanded.contains('{') || expanded.contains('}')) {
    return 'URL 模板包含未知占位符，只支持 {tag} 和 {category}';
  }
  final Uri? uri = Uri.tryParse(expanded);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return 'URL 模板需以 http:// 或 https:// 开头';
  }
  if (uri.host.isEmpty) return 'URL 模板缺少域名';
  return null;
}

/// Host shown on a custom source card (never the full template,
/// which may carry a query token). Empty when unparseable.
String customRulesetTemplateHost(String template) {
  final Uri? uri =
      Uri.tryParse(expandCustomRulesetTemplate(template, 'geosite-cn'));
  return uri?.host ?? '';
}

/// Positioning + licence shown on each source card.
const Map<String, String> rulesetSourceInfo = <String, String>{
  RulesetSource.sagernet: 'sing-box 官方分类 · GPL-3.0-or-later',
  RulesetSource.metacubex: 'MetaCubeX 官方 sing 分支 .srs（已实测）· GPL-3.0',
  RulesetSource.dustinwin: '国内优化分类 · GPL-3.0',
  RulesetSource.loyalsoldier: '服务级 IP 分类 · CC-BY-SA-4.0 + GPL-3.0（需署名）',
  RulesetSource.custom: '用户 URL 模板',
};

/// Loyalsoldier/geoip `release/srs/<name>.srs` (HEAD-verified
/// 2026-12-28): service-level IP sets only.
const Map<String, String> _loyalNames = <String, String>{
  'geoip-cn': 'cn',
  'private': 'private',
  'netflix': 'netflix',
  'telegram': 'telegram',
  'twitter': 'twitter',
  'facebook': 'facebook',
  'google': 'google',
};

/// Whether [source] publishes [tag].
bool sourceSupports(String source, String tag, {String? customTemplate}) =>
    rulesetUrlFor(source, tag, customTemplate: customTemplate) != null;

/// Mirror candidates for a rule-set URL, primary first.
///
/// raw.githubusercontent.com is frequently unreachable direct in CN
/// networks, so a no-proxy download must not depend on it alone.
/// Verified by GET + SHA-256 against the raw bytes on 2026-12-29:
/// cdn.statically.io, fastly/gcore jsDelivr and gh-proxy.com/.org
/// all serve the exact .srs bytes. (cdn.jsdelivr.net answered but
/// with a stale cached copy, so it is deliberately not listed;
/// ghfast.top / mirror.ghproxy.com did not answer at all.)
///
/// Order is the hedged-race start order: raw first (freshest),
/// then the CDNs, then the gh-proxy relays. The downloader starts
/// later candidates only if earlier ones have not answered yet, so
/// a blocked raw host costs one hedge delay, not a full timeout.
List<String> mirrorCandidatesFor(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host != 'raw.githubusercontent.com') {
    return <String>[url];
  }
  final parts = uri.pathSegments;
  if (parts.length < 4) return <String>[url];
  final rest = parts.skip(2).join('/');
  // jsDelivr addresses a branch as `@<branch>/<path>`; our sources
  // all use single-segment branch names (rule-set / sing /
  // sing-box-ruleset / release). A custom URL whose branch contains
  // a slash simply 404s on these two candidates and the race falls
  // through to the relays.
  final jsdelivrPath =
      '${parts[0]}/${parts[1]}@${parts[2]}/${parts.skip(3).join('/')}';
  return <String>[
    url,
    'https://cdn.statically.io/gh/${parts[0]}/${parts[1]}/$rest',
    'https://fastly.jsdelivr.net/gh/$jsdelivrPath',
    'https://gcore.jsdelivr.net/gh/$jsdelivrPath',
    'https://gh-proxy.com/$url',
    'https://gh-proxy.org/$url',
  ];
}

/// Mirror URL for kernel-side remote refresh (statically CDN).
String mirrorUrlFor(String url) {
  final candidates = mirrorCandidatesFor(url);
  return candidates.length > 1 ? candidates[1] : url;
}

// ---------------------------------------------------------------------------
// Tag / cache-path safety
// ---------------------------------------------------------------------------

/// Characters allowed verbatim in a rule-set cache file name.
/// Preset / variant tags (`geosite-cn@metacubex`, `category-ai-!cn`)
/// stay unchanged; anything else (path separators above all) is
/// replaced, so a hostile imported tag such as `../../etc/x` can
/// never traverse out of the cache directory when it is turned
/// into a file name.
final RegExp _safeTagChars = RegExp(r'[^A-Za-z0-9._@!+-]');

/// Whether [tag] can be used as a cache file base name as-is.
bool isSafeRulesetTag(String tag) =>
    tag.isNotEmpty &&
    tag != '.' &&
    tag != '..' &&
    !tag.startsWith('.') &&
    !_safeTagChars.hasMatch(tag);

/// Deterministic cache file base name for [tag] (no extension).
///
/// Safe tags pass through unchanged, so existing caches and the
/// bundled installer keep matching. Unsafe tags are whitelist-
/// sanitized and suffixed with a short hash of the original, so
/// two distinct hostile tags (`a/b` vs `a_b`) cannot collide onto
/// one cache file.
String sanitizeRulesetTagForFile(String tag) {
  if (isSafeRulesetTag(tag)) return tag;
  var cleaned = tag.replaceAll(_safeTagChars, '_');
  cleaned = cleaned.replaceAll(RegExp(r'^\.+'), '');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    cleaned = 'ruleset';
  }
  // FNV-1a 32-bit over the original tag: stable across runs and
  // platforms, unlike String.hashCode.
  var hash = 0x811c9dc5;
  for (final unit in tag.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return '$cleaned-${hash.toRadixString(16).padLeft(8, '0')}';
}

/// Normalizes a POSIX-style path for containment checks: collapses
/// `.` / `..` segments and duplicate separators without touching
/// the filesystem (no symlink resolution — cache dirs are
/// app-private, and the check guards imported path strings).
String normalizeRulesetPath(String path) {
  final bool absolute = path.startsWith('/');
  final List<String> out = <String>[];
  for (final String segment in path.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (out.isNotEmpty && out.last != '..') {
        out.removeLast();
      } else if (!absolute) {
        out.add('..');
      }
      continue;
    }
    out.add(segment);
  }
  final String joined = out.join('/');
  return absolute ? '/$joined' : joined;
}

/// True when [path] names a file strictly inside [directory]
/// (after normalization, so `dir/../secret` is outside).
bool isPathInsideDirectory(String path, String directory) {
  final String dir = normalizeRulesetPath(directory);
  final String file = normalizeRulesetPath(path);
  if (dir.isEmpty || file.isEmpty || file == dir) return false;
  return file.startsWith('$dir/');
}
