/// Subscription / node import parsers (route D).
///
/// Supported inputs:
///   * share links: ss:// vmess:// vless:// trojan:// hysteria2:// (hy2://)
///     and tuic://, one per line
///   * a whole subscription body base64-encoded (the common airport format)
///   * Clash / mihomo YAML (`proxies:` list), via package:yaml
///   * sing-box JSON (`outbounds:` / `endpoints:`)
///
/// [parseSubscription] auto-detects the format. Every entry is parsed in
/// isolation: a broken line is skipped and reported in
/// [ParseResult.errors] instead of failing the whole import.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show sha256;
import 'package:yaml/yaml.dart';

import 'models.dart';
import 'presets.dart';
import 'ruleset_updater.dart' show sanitizeImportedRulesetRef;

/// Import progress: fraction 0..1 plus a human stage label.
/// Reported from the background isolate for large payloads so
/// the UI can show real progress instead of freezing.
typedef ImportProgress = void Function(double fraction, String stage);

/// Summary of one policy group found in a subscription, for the UI
/// import-choice sheet (group name / type / member count).
class ProxyGroupSummary {
  const ProxyGroupSummary({
    required this.name,
    required this.type,
    required this.memberCount,
  });

  final String name;

  /// Raw group type: select / url-test / fallback / load-balance / ...
  final String type;
  final int memberCount;
}

/// Summary of the routing info bundled with a subscription's nodes.
class RoutingSummary {
  const RoutingSummary({
    this.groups = const <ProxyGroupSummary>[],
    this.ruleCount = 0,
    this.ruleProviderCount = 0,
    this.hasDns = false,
  });

  final List<ProxyGroupSummary> groups;
  final int ruleCount;
  final int ruleProviderCount;
  final bool hasDns;

  bool get hasRoutingInfo =>
      groups.isNotEmpty || ruleCount > 0 || ruleProviderCount > 0;
}

/// Raw routing payload retained for [applyImportMode] mapping.
/// Not persisted; rebuilt on every subscription fetch.
class RoutingData {
  RoutingData({
    List<Map<String, dynamic>>? clashGroups,
    List<String>? clashRules,
    Map<String, Map<String, dynamic>>? clashRuleProviders,
    List<Map<String, dynamic>>? singBoxGroups,
    Map<String, dynamic>? singBoxRoute,
    Map<String, dynamic>? singBoxDns,
  })  : clashGroups = clashGroups ?? <Map<String, dynamic>>[],
        clashRules = clashRules ?? <String>[],
        clashRuleProviders =
            clashRuleProviders ?? <String, Map<String, dynamic>>{},
        singBoxGroups = singBoxGroups ?? <Map<String, dynamic>>[],
        singBoxRoute = singBoxRoute,
        singBoxDns = singBoxDns;

  final List<Map<String, dynamic>> clashGroups;
  final List<String> clashRules;
  final Map<String, Map<String, dynamic>> clashRuleProviders;

  /// selector/urltest outbounds from a sing-box config.
  final List<Map<String, dynamic>> singBoxGroups;
  final Map<String, dynamic>? singBoxRoute;
  final Map<String, dynamic>? singBoxDns;
}

/// Outcome of an import attempt.
class ParseResult {
  ParseResult({
    required this.nodes,
    required this.errors,
    required this.format,
    this.routingSummary = const RoutingSummary(),
    this.notices = const <String>[],
    RoutingData? routingData,
  }) : routingData = routingData ?? RoutingData();

  final List<ProxyNode> nodes;

  /// Non-fatal explanations (for example a forced/requested format
  /// that did not match the payload and was auto-corrected). These
  /// are shown to the user but do not count as skipped entries.
  final List<String> notices;

  /// One human-readable message per skipped entry.
  final List<String> errors;

  /// Detected format: `links`, `base64-links`, `clash-yaml`,
  /// `singbox-json`, or `unknown`.
  final String format;

  /// Policy-group / rule summary; drives the UI import-choice sheet.
  final RoutingSummary routingSummary;

  /// Raw routing payload for [ImportMode.nodesAndPolicies] mapping.
  final RoutingData routingData;

  /// True when the subscription bundles policy groups / rules beyond
  /// plain nodes — the UI should ask nodes-only vs nodes+policies.
  bool get hasRoutingInfo => routingSummary.hasRoutingInfo;

  bool get isEmpty => nodes.isEmpty;
}

/// Result of applying an [ImportMode] to a [ParseResult].
class ImportOutcome {
  ImportOutcome({
    required this.mode,
    required this.nodes,
    required this.profile,
    required this.warnings,
  });

  final ImportMode mode;
  final List<ProxyNode> nodes;

  /// Routing profile to activate: the preset for
  /// [ImportMode.nodesOnly], the mapped subscription policies for
  /// [ImportMode.nodesAndPolicies].
  final RoutingProfile profile;

  /// Anything that could not be mapped faithfully. Never silently
  /// dropped: unmapped groups/rules/providers land here for the UI.
  final List<String> warnings;
}

// ---------------------------------------------------------------------------
// Entry point / format detection
// ---------------------------------------------------------------------------

/// Parses any supported subscription body.
///
/// [format] defaults to [ImportFormatChoice.auto] (sniff the
/// payload); any other value forces that kernel shape so a
/// mis-detected subscription can be corrected by hand.
/// [ImportFormatChoice.custom] requires [customTemplate].
/// Largest payload the parser accepts. Mirrors the fetch cap;
/// pasted/file imports get the same protection against a
/// pathological document freezing or OOM-ing the isolate.
const int maxSubscriptionChars = 32 * 1024 * 1024;

/// Strips anything credential-shaped from a user-facing parse
/// error: whole URLs (subscription tokens live in them),
/// `key=value` secrets, and long opaque tokens. Parse errors
/// are shown in toasts and persisted as `lastError`, so a
/// broken line must never echo its own credentials back.
/// What remains is line/index, protocol and reason.
String sanitizeParseError(String error) {
  String out = error
      .replaceAll(RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://\S+'), '<链接已隐藏>')
      .replaceAll(
        RegExp(
          r'(password|passwd|uuid|token|secret|auth|pbk|private[-_ ]?key)\s*[:=]\s*[^\s,;]+',
          caseSensitive: false,
        ),
        r'$1=<已隐藏>',
      )
      .replaceAll(RegExp(r'[A-Za-z0-9+/=_-]{40,}'), '<已隐藏>');
  return out.trim();
}

ParseResult parseSubscription(
  String content, {
  ImportFormatChoice format = ImportFormatChoice.auto,
  CustomImportTemplate? customTemplate,
  ImportProgress? onProgress,
}) =>
    content.length > maxSubscriptionChars
        ? ParseResult(
            nodes: const [],
            errors: const ['订阅内容过大（超过 32 MB 上限），已拒绝解析'],
            format: 'unknown',
          )
        : _parseSubscription(
            content,
            format: format,
            customTemplate: customTemplate,
            onProgress: onProgress,
            depth: 0,
          );

ParseResult _parseSubscription(
  String content, {
  required ImportFormatChoice format,
  CustomImportTemplate? customTemplate,
  ImportProgress? onProgress,
  required int depth,
}) {
  final String text = content.replaceFirst('\uFEFF', '').trim();
  if (text.isEmpty) {
    return ParseResult(
      nodes: const [],
      errors: const ['订阅内容为空'],
      format: 'unknown',
    );
  }
  onProgress?.call(0.05, '识别格式');

  if (_looksLikeHtml(text)) {
    return ParseResult(
      nodes: const [],
      errors: const [
        '订阅返回的是网页（HTML），不是节点数据：链接可能已失效、需要登录，或机场不接受当前请求格式',
      ],
      format: 'unknown',
    );
  }

  if (format != ImportFormatChoice.auto) {
    final ParseResult forced = _parseForced(
      text,
      format: format,
      customTemplate: customTemplate,
      onProgress: onProgress,
      depth: depth,
    );
    if (_isUsable(forced)) return _humanize(forced);

    // The requested shape is primarily a hint to the provider (via
    // User-Agent for URL imports). Providers do not always honour
    // it, so never hard-fail on a mismatch when the payload itself
    // is recognisable: fall through to the trial-parse cascade and
    // tell the user what actually arrived.
    final ParseResult corrected = _parseCascade(
      text,
      onProgress: onProgress,
      depth: depth,
    );
    if (_isUsable(corrected)) {
      return _humanize(
        _withNotice(
          corrected,
          '所选请求格式「${format.label}」与实际内容不符，已按'
          '「${_formatName(corrected.format)}」解析',
        ),
      );
    }
    return _humanize(
      ParseResult(
        nodes: const [],
        errors: <String>[
          if (forced.errors.isNotEmpty) forced.errors.first,
          '已尝试自动识别其他格式，仍未解析到节点；请确认订阅链接有效，'
              '或换一种请求格式重试',
        ],
        format: forced.format,
      ),
    );
  }

  return _humanize(
    _parseCascade(text, onProgress: onProgress, depth: depth),
  );
}

bool _looksLikeHtml(String text) {
  final String head =
      (text.length > 512 ? text.substring(0, 512) : text).toLowerCase();
  return head.startsWith('<!doctype html') || head.startsWith('<html');
}

bool _isUsable(ParseResult result) =>
    result.nodes.isNotEmpty || result.hasRoutingInfo;

String _formatName(String format) => switch (format) {
      'clash-yaml' => 'Clash YAML',
      'singbox-json' => 'sing-box JSON',
      'skylane-json' => 'SkyLane 节点 JSON',
      'base64-links' => 'Base64',
      'links' => '分享链接',
      'surge-text' => 'Surge/Quantumult X',
      'custom' => '自定义模板',
      _ => '自动识别格式',
    };

ParseResult _withNotice(ParseResult result, String notice) => ParseResult(
      nodes: result.nodes,
      errors: result.errors,
      format: result.format,
      routingSummary: result.routingSummary,
      notices: <String>[notice, ...result.notices],
      routingData: result.routingData,
    );

/// Trial-parse cascade. Cheap content hints only order the
/// candidates; a candidate wins by actually producing nodes (or
/// routing info), not by matching a regex. This covers quoted YAML
/// keys, anchors, provider-only configs and panels that ignore the
/// requested User-Agent format.
ParseResult _parseCascade(
  String text, {
  ImportProgress? onProgress,
  required int depth,
}) {
  final List<ParseResult Function()> candidates = <ParseResult Function()>[];
  final Set<String> queued = <String>{};
  void queue(String key, ParseResult Function() parse) {
    if (queued.add(key)) candidates.add(parse);
  }

  final bool jsonLike = text.startsWith('{') || text.startsWith('[');
  final bool clashHint = RegExp(
    "(^|\\n)\\s*[\"']?(proxies|proxy-groups|proxy-providers|mixed-port)[\"']?\\s*:|\"(proxies|proxy-groups|proxy-providers)\"\\s*:",
  ).hasMatch(text);
  final bool singBoxHint = RegExp(
    "(^|\\n)\\s*[\"']?(outbounds|endpoints)[\"']?\\s*:|\"(outbounds|endpoints)\"\\s*:",
  ).hasMatch(text);

  void queueClash() =>
      queue('clash', () => parseClashYaml(text, onProgress: onProgress));
  void queueSingBox() => queue('singbox', () {
        if (jsonLike) return parseSingBoxJson(text);
        try {
          final Object? doc = loadYaml(text);
          if (doc is Map || doc is List) {
            return parseSingBoxJson(jsonEncode(_deepPlain(doc)));
          }
        } catch (_) {
          // Not YAML either; the cascade reports a human error.
        }
        return ParseResult(
          nodes: const [],
          errors: const ['内容不是 sing-box JSON/YAML 配置'],
          format: 'singbox-json',
        );
      });
  void queueLinks() => queue('links', () => parseShareLinks(text));
  void queueSurge() => queue(
        'surge',
        () =>
            tryParseSurgeLines(text) ??
            ParseResult(
              nodes: const [],
              errors: const ['内容不是 Surge/Quantumult X 文本'],
              format: 'surge-text',
            ),
      );
  void queueBase64() => queue('base64', () {
        if (depth >= 3) {
          return ParseResult(
            nodes: const [],
            errors: const ['Base64 嵌套层数过多'],
            format: 'base64-links',
          );
        }
        final String? decoded = tryDecodeBase64Text(text);
        if (decoded == null || decoded.trim().isEmpty) {
          return ParseResult(
            nodes: const [],
            errors: const ['内容不是有效的 Base64'],
            format: 'base64-links',
          );
        }
        final ParseResult inner = _parseSubscription(
          decoded,
          format: ImportFormatChoice.auto,
          onProgress: onProgress,
          depth: depth + 1,
        );
        return ParseResult(
          nodes: inner.nodes,
          errors: inner.errors,
          format: inner.format == 'links' ? 'base64-links' : inner.format,
          routingSummary: inner.routingSummary,
          notices: inner.notices,
          routingData: inner.routingData,
        );
      });

  if (jsonLike && RegExp(r'"skylaneNodeVersion"\s*:').hasMatch(text)) {
    // SkyLane's own lossless node JSON (the share fallback for
    // WireGuard / lossy-link nodes).
    queue('skylane-json', () => parseSkyLaneNodeJson(text));
  }
  if (jsonLike) {
    if (clashHint && !singBoxHint) {
      queueClash();
      queueSingBox();
    } else {
      queueSingBox();
      queueClash();
    }
  } else if (clashHint) {
    queueClash();
    if (singBoxHint) queueSingBox();
  } else if (singBoxHint) {
    queueSingBox();
    queueClash();
  }
  if (text.contains('://')) queueLinks();
  queueSurge();
  // Whole-body base64 is the classic airport shape. Only queue it
  // when the body plausibly is base64, so a huge YAML config is
  // never pointlessly decoded.
  if (_looksLikeBase64(text)) queueBase64();
  // Broad fallbacks for small payloads whose shape gave no hint
  // (for example a bare YAML node list). Large payloads rely on
  // the hints above instead of re-parsing megabytes per candidate.
  if (text.length < 256 * 1024) {
    queueClash();
    queueSingBox();
    if (!text.contains('://')) queueLinks();
  }

  ParseResult? bestFailure;
  for (final ParseResult Function() parse in candidates) {
    final ParseResult result = parse();
    if (_isUsable(result)) return result;
    // Keep the most specific failure (proxy-providers-only, invalid
    // base64, ...) for the final message.
    final int bestLength = bestFailure == null || bestFailure.errors.isEmpty
        ? 0
        : bestFailure.errors.first.length;
    if (bestFailure == null ||
        (result.errors.isNotEmpty && result.errors.first.length > bestLength)) {
      bestFailure = result;
    }
  }
  return ParseResult(
    nodes: const [],
    errors: <String>[
      if (bestFailure != null && bestFailure.errors.isNotEmpty)
        bestFailure.errors.first,
      '无法识别订阅格式：支持 Clash YAML/JSON、sing-box JSON/YAML、'
          '分享链接、Base64、Surge/Quantumult X 文本；'
          '也可以换一种请求格式重试',
    ],
    format: 'unknown',
  );
}

bool _looksLikeBase64(String text) {
  final String compact = text.replaceAll(RegExp(r'\s+'), '');
  if (compact.length < 16) return false;
  return RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact);
}

ParseResult _parseForced(
  String text, {
  required ImportFormatChoice format,
  CustomImportTemplate? customTemplate,
  ImportProgress? onProgress,
  required int depth,
}) {
  switch (format) {
    case ImportFormatChoice.clashYaml:
      return parseClashYaml(text, onProgress: onProgress);
    case ImportFormatChoice.singBoxJson:
      if (RegExp(r'"skylaneNodeVersion"\s*:').hasMatch(text)) {
        return parseSkyLaneNodeJson(text);
      }
      if (text.startsWith('{') || text.startsWith('[')) {
        return parseSingBoxJson(text);
      }
      // sing-box configs also circulate as YAML.
      try {
        final Object? doc = loadYaml(text);
        if (doc is Map || doc is List) {
          return parseSingBoxJson(jsonEncode(_deepPlain(doc)));
        }
      } catch (_) {
        // Fall through to the human error below.
      }
      return ParseResult(
        nodes: const [],
        errors: const ['内容不是 sing-box JSON/YAML 配置'],
        format: 'singbox-json',
      );
    case ImportFormatChoice.shareLinks:
      return parseShareLinks(text);
    case ImportFormatChoice.base64:
      if (depth >= 3) {
        return ParseResult(
          nodes: const [],
          errors: const ['Base64 嵌套层数过多'],
          format: 'base64-links',
        );
      }
      final String? decoded = tryDecodeBase64Text(text);
      if (decoded == null) {
        return ParseResult(
          nodes: const [],
          errors: const ['内容不是有效的 Base64'],
          format: 'base64-links',
        );
      }
      final ParseResult inner = _parseSubscription(
        decoded,
        format: ImportFormatChoice.auto,
        onProgress: onProgress,
        depth: depth + 1,
      );
      return ParseResult(
        nodes: inner.nodes,
        errors: inner.errors,
        format: inner.format == 'links' ? 'base64-links' : inner.format,
        routingSummary: inner.routingSummary,
        notices: inner.notices,
        routingData: inner.routingData,
      );
    case ImportFormatChoice.custom:
      if (customTemplate == null) {
        return ParseResult(
          nodes: const [],
          errors: const ['未选择自定义模板'],
          format: 'custom',
        );
      }
      return parseCustomTemplate(text, customTemplate);
    case ImportFormatChoice.auto:
      return _parseCascade(text, onProgress: onProgress, depth: depth);
  }
}

/// Strips raw exception wording from user-facing errors. The UI
/// shows these verbatim in toasts/warnings, so `FormatException:
/// Unexpected character...` must never reach it.
ParseResult _humanize(ParseResult result) {
  String clean(String error) {
    String out = error
        .replaceAll(RegExp(r'FormatException:\s*'), '')
        .replaceAll(RegExp(r'\s*\(at character \d+\)'), '')
        .trim();
    if (out.startsWith('invalid JSON')) {
      out = '内容不是有效的 JSON';
    } else if (out.startsWith('invalid Clash config')) {
      out = '内容不是有效的 Clash 配置';
    } else if (out == 'no outbounds in JSON') {
      out = 'sing-box 配置里没有 outbounds 节点列表';
    } else if (out == 'Clash config root is not a mapping') {
      out = 'Clash 配置根节点不是对象';
    } else if (out == 'empty subscription content') {
      out = '订阅内容为空';
    }
    return out;
  }

  return ParseResult(
    nodes: result.nodes,
    errors:
        result.errors.map((String e) => sanitizeParseError(clean(e))).toList(),
    format: result.format,
    routingSummary: result.routingSummary,
    notices: result.notices,
    routingData: result.routingData,
  );
}

/// Background-isolate parse for large payloads: YAML decoding and
/// rule mapping for a 9k-rule Clash config must not freeze the UI.
/// Small payloads parse inline (isolate startup would dominate).
Future<ParseResult> parseSubscriptionAsync(
  String content, {
  ImportFormatChoice format = ImportFormatChoice.auto,
  CustomImportTemplate? customTemplate,
  ImportProgress? onProgress,
  Duration timeout = const Duration(seconds: 60),
}) async {
  if (content.length < 64 * 1024) {
    return parseSubscription(
      content,
      format: format,
      customTemplate: customTemplate,
      onProgress: onProgress,
    );
  }
  onProgress?.call(0.02, '后台解析中');
  final ReceivePort port = ReceivePort();
  final Isolate isolate = await Isolate.spawn(
    _parseIsolateEntry,
    <Object?>[port.sendPort, content, format, customTemplate],
    errorsAreFatal: false,
  );
  try {
    await for (final Object? message in port.timeout(timeout)) {
      if (message is List && message.length == 3 && message[0] == 'progress') {
        onProgress?.call(
          (message[1] as num).toDouble(),
          message[2].toString(),
        );
      } else if (message is ParseResult) {
        onProgress?.call(1, '解析完成');
        return message;
      } else if (message is List &&
          message.isNotEmpty &&
          message[0] == 'error') {
        return ParseResult(
          nodes: const [],
          errors: <String>['后台解析失败：${sanitizeParseError('${message[1]}')}'],
          format: 'unknown',
        );
      }
    }
    return ParseResult(
      nodes: const [],
      errors: const ['后台解析中断'],
      format: 'unknown',
    );
  } on TimeoutException {
    // A pathological payload must not wedge the update (and its
    // in-flight marker) forever: kill the isolate, keep old nodes.
    return ParseResult(
      nodes: const [],
      errors: <String>['订阅解析超时（${timeout.inSeconds}s），已保留原有节点'],
      format: 'unknown',
    );
  } finally {
    isolate.kill(priority: Isolate.immediate);
    port.close();
  }
}

void _parseIsolateEntry(List<Object?> args) {
  final SendPort port = args[0] as SendPort;
  try {
    final ParseResult result = parseSubscription(
      args[1] as String,
      format: args[2] as ImportFormatChoice,
      customTemplate: args[3] as CustomImportTemplate?,
      onProgress: (double f, String stage) =>
          port.send(<Object?>['progress', f, stage]),
    );
    port.send(result);
  } catch (e) {
    port.send(<Object?>['error', e.toString()]);
  }
}

/// Background-isolate [applyImportMode] for large rule lists,
/// with the same small-payload inline shortcut.
Future<ImportOutcome> applyImportModeAsync(
  ParseResult result,
  ImportMode mode, {
  RoutingProfile? presetProfile,
  String profileName = '订阅策略',
  ImportProgress? onProgress,
  String? sourceSubscriptionId,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final int ruleCount = result.routingData.clashRules.length +
      ((result.routingData.singBoxRoute?['rules'] as List?)?.length ?? 0);
  if (ruleCount < 500) {
    return applyImportMode(
      result,
      mode,
      presetProfile: presetProfile,
      profileName: profileName,
      onProgress: onProgress,
      sourceSubscriptionId: sourceSubscriptionId,
    );
  }
  onProgress?.call(0.05, '后台映射策略');
  final ReceivePort port = ReceivePort();
  final Isolate isolate = await Isolate.spawn(
    _applyIsolateEntry,
    <Object?>[
      port.sendPort,
      result,
      mode,
      presetProfile,
      profileName,
      sourceSubscriptionId
    ],
    errorsAreFatal: false,
  );
  try {
    await for (final Object? message in port.timeout(timeout)) {
      if (message is List && message.length == 3 && message[0] == 'progress') {
        onProgress?.call(
          (message[1] as num).toDouble(),
          message[2].toString(),
        );
      } else if (message is ImportOutcome) {
        onProgress?.call(1, '映射完成');
        return message;
      } else if (message is List &&
          message.isNotEmpty &&
          message[0] == 'error') {
        throw FormatException('后台映射失败：${sanitizeParseError('${message[1]}')}');
      }
    }
    throw const FormatException('后台映射中断');
  } on TimeoutException {
    throw FormatException('策略映射超时（${timeout.inSeconds}s），已保留原有策略');
  } finally {
    isolate.kill(priority: Isolate.immediate);
    port.close();
  }
}

void _applyIsolateEntry(List<Object?> args) {
  final SendPort port = args[0] as SendPort;
  try {
    port.send(applyImportMode(
      args[1] as ParseResult,
      args[2] as ImportMode,
      presetProfile: args[3] as RoutingProfile?,
      profileName: args[4] as String,
      sourceSubscriptionId: args[5] as String?,
      onProgress: (double f, String stage) =>
          port.send(<Object?>['progress', f, stage]),
    ));
  } catch (e) {
    port.send(<Object?>['error', e.toString()]);
  }
}

/// Parses a payload through a user-saved field mapping
/// ([CustomImportTemplate]): JSON or YAML root, node list at
/// [CustomImportTemplate.listPath] (or a well-known root key),
/// each entry mapped field-by-field. Entries missing a usable
/// server/port are skipped with an error, never guessed.
ParseResult parseCustomTemplate(
  String content,
  CustomImportTemplate template,
) {
  Object? root;
  try {
    root = jsonDecode(content);
  } catch (_) {
    try {
      root = loadYaml(content);
    } catch (e) {
      return ParseResult(
        nodes: const [],
        errors: const <String>['自定义模板：内容不是 JSON/YAML'],
        format: 'custom',
      );
    }
  }
  root = _deepPlain(root);

  Object? atPath(Object? node, String path) {
    Object? cur = node;
    for (final String part in path.split('.')) {
      final String key = part.trim();
      if (key.isEmpty) continue;
      if (cur is Map) {
        cur = cur[key];
      } else if (cur is List) {
        final int? i = int.tryParse(key);
        cur = (i != null && i >= 0 && i < cur.length) ? cur[i] : null;
      } else {
        return null;
      }
      if (cur == null) return null;
    }
    return cur;
  }

  Object? listRaw =
      template.listPath.trim().isEmpty ? null : atPath(root, template.listPath);
  if (listRaw == null && template.listPath.trim().isEmpty) {
    if (root is List) {
      listRaw = root;
    } else if (root is Map) {
      for (final String key in const <String>[
        'proxies',
        'nodes',
        'servers',
        'outbounds',
        'items',
        'data',
      ]) {
        if (root[key] is List) {
          listRaw = root[key];
          break;
        }
      }
    }
  }
  if (listRaw is! List) {
    return ParseResult(
      nodes: const [],
      errors: <String>[
        '自定义模板「${template.name}」：在'
            '${template.listPath.isEmpty ? '根节点' : '路径 ${template.listPath}'}'
            '未找到节点列表，请检查列表路径',
      ],
      format: 'custom',
    );
  }

  final List<ProxyNode> nodes = <ProxyNode>[];
  final List<String> errors = <String>[];
  String fieldOf(Map<dynamic, dynamic> entry, String field) {
    final Object? v = atPath(entry, field);
    return v == null ? '' : v.toString().trim();
  }

  for (int i = 0; i < listRaw.length; i++) {
    final Object? raw = listRaw[i];
    if (raw is! Map) {
      errors.add('自定义模板第 ${i + 1} 条不是对象，已跳过');
      continue;
    }
    final String server = fieldOf(raw, template.serverField);
    final int? port = int.tryParse(fieldOf(raw, template.portField));
    if (server.isEmpty || port == null || port <= 0 || port > 65535) {
      errors.add('自定义模板第 ${i + 1} 条缺少可用服务器/端口，已跳过');
      continue;
    }
    final String protocolRaw = fieldOf(raw, template.protocolField);
    final ProxyProtocol protocol = ProxyProtocol.fromWire(
      protocolRaw.isEmpty ? template.defaultProtocol : protocolRaw,
    );
    if (protocol == ProxyProtocol.unknown) {
      errors.add(
        '自定义模板第 ${i + 1} 条协议「$protocolRaw」不支持，已跳过',
      );
      continue;
    }
    String name = fieldOf(raw, template.nameField);
    if (name.isEmpty) name = '$server:$port';
    final String uuid = fieldOf(raw, template.uuidField);
    final String password = fieldOf(raw, template.passwordField);
    final String method = fieldOf(raw, template.methodField);
    final String username = fieldOf(raw, template.usernameField);
    final ProxyNode node = ProxyNode(
      id: stableNodeId(
        'custom|${template.id}|$name|${protocol.wireName}|$server|$port|'
        '$uuid|$password|$method',
      ),
      name: name,
      protocol: protocol,
      server: server,
      port: port,
      uuid: uuid.isEmpty ? null : uuid,
      password: password.isEmpty ? null : password,
      method: method.isEmpty ? null : method,
      region: guessRegion(name),
      options: <String, dynamic>{
        if (username.isNotEmpty) 'username': username,
        'customTemplate': template.id,
      },
    );
    final String? credentialError = nodeCredentialError(node);
    if (credentialError != null) {
      errors.add('自定义模板第 ${i + 1} 条已跳过：$credentialError');
      continue;
    }
    nodes.add(node);
  }
  return ParseResult(nodes: nodes, errors: errors, format: 'custom');
}

/// Converts yaml package nodes (YamlMap/YamlList) into plain
/// Dart maps/lists so path walking works uniformly.
Object? _deepPlain(Object? value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e in value.entries)
        e.key.toString(): _deepPlain(e.value),
    };
  }
  if (value is List) return value.map(_deepPlain).toList();
  return value;
}

// ---------------------------------------------------------------------------
// Share links
// ---------------------------------------------------------------------------

/// Parses a newline-separated list of share links.
ParseResult parseShareLinks(String content) {
  final nodes = <ProxyNode>[];
  final errors = <String>[];
  final List<String> lines = content.split(RegExp(r'\r?\n'));
  for (int i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    try {
      nodes.add(parseShareLink(line));
    } catch (e) {
      // Line number + protocol + reason only: the line itself
      // carries credentials and must never reach a toast/log.
      final int schemeEnd = line.indexOf('://');
      final String protocol =
          schemeEnd > 0 ? line.substring(0, schemeEnd).toLowerCase() : '未知协议';
      final String reason =
          e is FormatException ? e.message.toString() : '格式无法识别';
      errors.add('第 ${i + 1} 行 $protocol 链接已跳过：${sanitizeParseError(reason)}');
    }
  }
  return ParseResult(nodes: nodes, errors: errors, format: 'links');
}

/// Parses one share link. Throws [FormatException] on malformed input;
/// batch callers catch per line (see [parseShareLinks]).
ProxyNode parseShareLink(String link) {
  final trimmed = link.trim();
  final schemeEnd = trimmed.indexOf('://');
  if (schemeEnd <= 0) {
    throw FormatException('missing scheme');
  }
  final scheme = trimmed.substring(0, schemeEnd).toLowerCase();
  switch (scheme) {
    case 'ss':
      return _parseShadowsocks(trimmed);
    case 'vmess':
      return _parseVmess(trimmed);
    case 'vless':
      return _parseVlessOrTrojan(trimmed, ProxyProtocol.vless);
    case 'trojan':
      return _parseVlessOrTrojan(trimmed, ProxyProtocol.trojan);
    case 'hysteria2':
    case 'hy2':
      return _parseHysteria2(trimmed);
    case 'tuic':
      return _parseTuic(trimmed);
    case 'anytls':
      return _parseAnyTls(trimmed);
    case 'hysteria':
      return _parseHysteria(trimmed);
    case 'socks5':
    case 'socks4a':
    case 'socks4':
    case 'socks':
    case 'http':
    case 'https':
      return _parseSocksOrHttp(trimmed, scheme);
    default:
      throw FormatException('unsupported scheme: $scheme');
  }
}

ProxyNode _parseShadowsocks(String link) {
  // SIP002: ss://base64(method:password)@host:port/?plugin=...#name
  //        ss://method:password@host:port#name        (plain userinfo)
  // Legacy: ss://base64(method:password@host:port)#name
  var rest = link.substring('ss://'.length);
  var name = '';
  final hash = rest.indexOf('#');
  if (hash >= 0) {
    name = _decodeComponent(rest.substring(hash + 1));
    rest = rest.substring(0, hash);
  }
  var query = const <String, String>{};
  final q = rest.indexOf('?');
  if (q >= 0) {
    query = Uri.splitQueryString(rest.substring(q + 1));
    rest = rest.substring(0, q);
  }
  rest = rest.replaceAll(RegExp(r'/+$'), '');

  String method;
  String password;
  String hostPort;
  final at = rest.lastIndexOf('@');
  if (at >= 0) {
    final userInfo = rest.substring(0, at);
    hostPort = rest.substring(at + 1);
    String decoded;
    if (userInfo.contains(':')) {
      decoded = _decodeComponent(userInfo);
    } else {
      decoded = tryDecodeBase64Text(userInfo) ??
          (throw FormatException('invalid ss userinfo'));
    }
    final colon = decoded.indexOf(':');
    if (colon <= 0) throw FormatException('invalid ss credentials');
    method = decoded.substring(0, colon);
    password = decoded.substring(colon + 1);
  } else {
    final decoded = tryDecodeBase64Text(rest) ??
        (throw FormatException('invalid legacy ss link'));
    final innerAt = decoded.lastIndexOf('@');
    final colon = decoded.indexOf(':');
    if (innerAt <= 0 || colon <= 0 || colon > innerAt) {
      throw FormatException('invalid legacy ss link');
    }
    method = decoded.substring(0, colon);
    password = decoded.substring(colon + 1, innerAt);
    hostPort = decoded.substring(innerAt + 1);
  }

  final hostPortPair = _splitHostPort(hostPort);
  final options = <String, dynamic>{};
  final plugin = query['plugin'];
  if (plugin != null && plugin.isNotEmpty) {
    // plugin value looks like "obfs-local;obfs=http;obfs-host=..." or
    // "v2ray-plugin;mode=websocket;host=...;path=...".
    final parts = plugin.split(';');
    if (parts.first == 'shadow-tls') {
      // ShadowTLS is a detour layer under the ss outbound in
      // sing-box, not an ss plugin (same mapping as the Clash
      // importer): keep structured options for the compiler.
      final Map<String, String> kv = <String, String>{
        for (final String part in parts.skip(1))
          if (part.contains('='))
            part.substring(0, part.indexOf('=')):
                part.substring(part.indexOf('=') + 1),
      };
      options['shadowTlsHost'] = kv['host'] ?? '';
      options['shadowTlsPassword'] = kv['password'] ?? '';
      options['shadowTlsVersion'] = int.tryParse(kv['version'] ?? '3') ?? 3;
    } else {
      options['plugin'] = parts.first;
      if (parts.length > 1) options['pluginOpts'] = parts.skip(1).join(';');
    }
  }
  _applyCommonLinkOptions(options, query, tlsOptions: false);

  return _node(
    link: link,
    name: name,
    protocol: ProxyProtocol.shadowsocks,
    server: hostPortPair.$1,
    port: hostPortPair.$2,
    password: password,
    method: method,
    options: options,
  );
}

ProxyNode _parseVmess(String link) {
  // vmess://base64({v, ps, add, port, id, aid, scy, net, type, host,
  //                path, tls, sni, alpn, fp})
  var body = link.substring('vmess://'.length);
  final hash = body.indexOf('#');
  if (hash >= 0) body = body.substring(0, hash);
  final decoded = tryDecodeBase64Text(body) ??
      (throw FormatException('invalid vmess base64'));
  final Object? json;
  try {
    json = jsonDecode(decoded);
  } catch (_) {
    throw FormatException('invalid vmess JSON');
  }
  if (json is! Map) throw FormatException('invalid vmess JSON');
  final m = json.map((k, v) => MapEntry(k.toString(), v));

  String s(String key) => (m[key] ?? '').toString();
  final options = <String, dynamic>{
    'security': s('scy').isEmpty ? 'auto' : s('scy'),
    'alterId': int.tryParse(s('aid')) ?? 0,
  };
  // Extension keys SkyLane's own share export writes into the
  // vmess JSON payload (headers/mode/extra ride the transport);
  // other clients ignore unknown keys.
  final Object? rawHeaders = m['headers'];
  final Object? rawExtra = m['extra'];
  _applyTransportOptions(
    options,
    type: s('net'),
    host: s('host'),
    path: s('path'),
    headerType: s('type'),
    mode: s('mode'),
    extra: rawExtra == null
        ? ''
        : rawExtra is String
            ? rawExtra
            : jsonEncode(rawExtra),
    headers: rawHeaders is Map
        ? <String, String>{
            for (final MapEntry<dynamic, dynamic> e in rawHeaders.entries)
              e.key.toString(): e.value.toString(),
          }
        : _parseHeaderParam(rawHeaders?.toString()),
  );
  if (s('tls') == 'tls' || _truthy(s('tls'))) options['tls'] = true;
  if (s('sni').isNotEmpty) options['sni'] = s('sni');
  if (s('fp').isNotEmpty) options['fingerprint'] = s('fp');
  if (s('alpn').isNotEmpty) {
    options['alpn'] = s('alpn').split(',').map((e) => e.trim()).toList();
  }
  // Explicit allowInsecure/insecure (including 0/false, which
  // overrides the global skip-verify default) is preserved.
  if (m.containsKey('allowInsecure') || m.containsKey('insecure')) {
    options['insecure'] = _truthy(s('allowInsecure')) || _truthy(s('insecure'));
  }
  if (s('pinSHA256').isNotEmpty) options['certPinSha256'] = s('pinSHA256');
  if (_truthy(s('disableSNI')) ||
      _truthy(s('disable_sni')) ||
      _truthy(s('disableSni'))) {
    options['disableSni'] = true;
  }
  if (s('ech').isNotEmpty) options['echConfig'] = s('ech');
  final String dialer =
      s('dialer-proxy').isNotEmpty ? s('dialer-proxy') : s('dialerProxy');
  if (dialer.isNotEmpty) options['dialerProxy'] = dialer;
  if (s('packetEncoding').isNotEmpty) {
    options['packetEncoding'] = s('packetEncoding');
  }
  if (_truthy(s('globalPadding'))) options['globalPadding'] = true;
  if (_truthy(s('authenticatedLength'))) {
    options['authenticatedLength'] = true;
  }

  return _node(
    link: link,
    name: s('ps'),
    protocol: ProxyProtocol.vmess,
    server: s('add'),
    port: int.tryParse(s('port')) ??
        (throw FormatException('invalid vmess port')),
    uuid: s('id'),
    options: options,
  );
}

ProxyNode _parseVlessOrTrojan(String link, ProxyProtocol protocol) {
  final uri = Uri.tryParse(link);
  if (uri == null || uri.host.isEmpty) {
    throw FormatException('invalid ${protocol.wireName} link');
  }
  final credential = _decodeComponent(uri.userInfo);
  if (credential.isEmpty) {
    throw FormatException('missing credential');
  }
  final q = uri.queryParameters;
  final options = <String, dynamic>{};

  final security = (q['security'] ?? '').toLowerCase();
  if (security.isNotEmpty) options['security'] = security;
  if (protocol == ProxyProtocol.trojan ||
      security == 'tls' ||
      security == 'reality' ||
      security == 'xtls' ||
      // Omitted security but TLS-only params present: dialing
      // plaintext at an HTTPS port is a classic HTTP 400.
      (security != 'none' &&
          ((q['sni'] ?? '').isNotEmpty ||
              (q['alpn'] ?? '').isNotEmpty ||
              (q['fp'] ?? '').isNotEmpty ||
              (q['pbk'] ?? '').isNotEmpty))) {
    options['tls'] = true;
  }
  if ((q['pbk'] ?? '').isNotEmpty) {
    options['realityPublicKey'] = q['pbk'];
    options['realityShortId'] = q['sid'] ?? '';
  } else if (security == 'reality') {
    options['realityShortId'] = q['sid'] ?? '';
  } else if ((q['sid'] ?? '').isNotEmpty) {
    options['realityShortId'] = q['sid'];
  }
  if ((q['spx'] ?? '').isNotEmpty) {
    options['realitySpiderX'] = q['spx'];
  }
  _applyCommonLinkOptions(options, q);
  if ((q['flow'] ?? '').isNotEmpty) options['flow'] = q['flow'];
  if ((q['packetEncoding'] ?? '').isNotEmpty) {
    options['packetEncoding'] = q['packetEncoding'];
  }
  if ((q['encryption'] ?? '').isNotEmpty && q['encryption'] != 'none') {
    options['vlessEncryption'] = q['encryption'];
  }
  _applyTransportOptions(
    options,
    type: q['type'] ?? 'tcp',
    host: q['host'] ?? '',
    path: q['path'] ?? '',
    serviceName: q['serviceName'] ?? q['service_name'] ?? '',
    headerType: q['headerType'] ?? '',
    mode: q['mode'] ?? '',
    extra: q['extra'] ?? '',
    headers: _parseHeaderParam(q['headers']),
  );

  return _node(
    link: link,
    name: _decodeComponent(uri.fragment),
    protocol: protocol,
    server: uri.host,
    port: uri.hasPort ? uri.port : 443,
    password: protocol == ProxyProtocol.trojan ? credential : null,
    uuid: protocol == ProxyProtocol.vless ? credential : null,
    options: options,
  );
}

/// Normalises a hysteria port-hopping spec (`443,8443`,
/// `20000-30000`, `20000-30000,40000-50000`, already-colonised
/// `20000:30000`) into sing-box `server_ports` ranges. Each
/// comma-separated entry becomes its own `start:end` range; a
/// lone port becomes `port:port`. Invalid entries are dropped.
/// (The old share-link conversion joined the whole list with
/// colons, turning `443,8443,9443` into the unparseable single
/// range `443:8443:9443` and breaking kernel start.)
List<String> normalizeServerPorts(Iterable<String> specs) {
  final List<String> out = <String>[];
  for (final String spec in specs) {
    for (final String raw in spec.split(',')) {
      final String entry = raw.trim();
      final RegExpMatch? range =
          RegExp(r'^(\d+)\s*[-:]\s*(\d+)$').firstMatch(entry);
      if (range != null) {
        final int start = int.parse(range.group(1)!);
        final int end = int.parse(range.group(2)!);
        if (start >= 1 && end >= start && end <= 65535) {
          out.add('$start:$end');
        }
        continue;
      }
      final int? single = int.tryParse(entry);
      if (single != null && single >= 1 && single <= 65535) {
        out.add('$single:$single');
      }
    }
  }
  return out;
}

ProxyNode _parseHysteria2(String link) {
  // hysteria2://password@host:port/?sni=&insecure=1&obfs=salamander&
  //             obfs-password=&up=&down=#name
  // Port may be a hopping range: host:20000-30000 or host:443,8443.
  var rest = link.substring(link.indexOf('://') + 3);
  var name = '';
  final hash = rest.indexOf('#');
  if (hash >= 0) {
    name = _decodeComponent(rest.substring(hash + 1));
    rest = rest.substring(0, hash);
  }
  var query = const <String, String>{};
  final q = rest.indexOf('?');
  if (q >= 0) {
    query = Uri.splitQueryString(rest.substring(q + 1));
    rest = rest.substring(0, q);
  }
  rest = rest.replaceAll(RegExp(r'/+$'), '');

  final at = rest.lastIndexOf('@');
  if (at <= 0) throw FormatException('invalid hysteria2 link');
  final password = _decodeComponent(rest.substring(0, at));
  final hostPort = rest.substring(at + 1);

  String server;
  int port;
  final options = <String, dynamic>{'tls': true};
  final rangeMatch =
      RegExp(r'^(.+):(\d+)[-,](\d+(?:[-,]\d+)*)$').firstMatch(hostPort);
  if (rangeMatch != null && !hostPort.startsWith('[')) {
    server = rangeMatch.group(1)!;
    port = int.parse(rangeMatch.group(2)!);
    // Rebuild the full spec (`443,8443` / `20000-30000,40000-50000`)
    // and normalise per entry; joining with colons produced
    // invalid multi-colon ranges for port lists.
    final String spec = hostPort.substring(server.length + 1);
    final List<String> ports = normalizeServerPorts(<String>[spec]);
    if (ports.isNotEmpty) options['serverPorts'] = ports;
  } else {
    final pair = _splitHostPort(hostPort);
    server = pair.$1;
    port = pair.$2;
  }

  _applyCommonLinkOptions(options, query);
  if ((query['obfs'] ?? '').isNotEmpty) {
    options['obfsType'] = query['obfs'];
  }
  // obfs-password without an obfs type is still stored (a node
  // exported that way must not lose the password on re-import).
  if ((query['obfs-password'] ?? '').isNotEmpty) {
    options['obfsPassword'] = query['obfs-password'];
  }
  final up = int.tryParse(query['up'] ?? '');
  final down = int.tryParse(query['down'] ?? '');
  if (up != null) options['upMbps'] = up;
  if (down != null) options['downMbps'] = down;
  // Official hysteria2 URI form carries hopping ports as
  // ?mport=20000-30000 (or a comma list) instead of in the host.
  final String mport = query['mport'] ?? query['ports'] ?? '';
  if (mport.isNotEmpty && options['serverPorts'] == null) {
    final List<String> ports = normalizeServerPorts(<String>[mport]);
    if (ports.isNotEmpty) options['serverPorts'] = ports;
  }

  return _node(
    link: link,
    name: name,
    protocol: ProxyProtocol.hysteria2,
    server: server,
    port: port,
    password: password,
    options: options,
  );
}

ProxyNode _parseAnyTls(String link) {
  // anytls://password@host:port?sni=&insecure=1#name
  final uri = Uri.tryParse(link);
  if (uri == null || uri.host.isEmpty) {
    throw FormatException('invalid anytls link');
  }
  final q = uri.queryParameters;
  final options = <String, dynamic>{'tls': true};
  _applyCommonLinkOptions(options, q);
  return _node(
    link: link,
    name: _decodeComponent(uri.fragment),
    protocol: ProxyProtocol.anytls,
    server: uri.host,
    port: uri.hasPort ? uri.port : 443,
    password: _decodeComponent(uri.userInfo),
    options: options,
  );
}

ProxyNode _parseHysteria(String link) {
  // hysteria://host:port?auth=&peer=&insecure=1&upmbps=&downmbps=&obfs=#name
  final uri = Uri.tryParse(link);
  if (uri == null || uri.host.isEmpty) {
    throw FormatException('invalid hysteria link');
  }
  final q = uri.queryParameters;
  final options = <String, dynamic>{'tls': true};
  _applyCommonLinkOptions(options, q);
  final String peer = q['peer'] ?? '';
  if (peer.isNotEmpty) options['sni'] = peer;
  final up = int.tryParse(q['upmbps'] ?? '');
  final down = int.tryParse(q['downmbps'] ?? '');
  if (up != null) options['upMbps'] = up;
  if (down != null) options['downMbps'] = down;
  if ((q['obfs'] ?? '').isNotEmpty) options['obfsPassword'] = q['obfs'];
  return _node(
    link: link,
    name: _decodeComponent(uri.fragment),
    protocol: ProxyProtocol.hysteria,
    server: uri.host,
    port: uri.hasPort ? uri.port : 443,
    password: q['auth'] ?? q['auth_str'] ?? '',
    options: options,
  );
}

ProxyNode _parseTuic(String link) {
  // tuic://uuid:password@host:port?sni=&congestion_control=bbr&
  //        udp_relay_mode=native&alpn=h3&allow_insecure=1#name
  final uri = Uri.tryParse(link);
  if (uri == null || uri.host.isEmpty) {
    throw FormatException('invalid tuic link');
  }
  final userInfo = _decodeComponent(uri.userInfo);
  final colon = userInfo.indexOf(':');
  if (colon <= 0) throw FormatException('invalid tuic credentials');
  final q = uri.queryParameters;
  final options = <String, dynamic>{
    'tls': true,
    'congestionControl': q['congestion_control'] ?? 'bbr',
    'udpRelayMode': q['udp_relay_mode'] ?? 'native',
  };
  _applyCommonLinkOptions(options, q);

  return _node(
    link: link,
    name: _decodeComponent(uri.fragment),
    protocol: ProxyProtocol.tuic,
    server: uri.host,
    port: uri.hasPort ? uri.port : 443,
    uuid: userInfo.substring(0, colon),
    password: userInfo.substring(colon + 1),
    options: options,
  );
}

/// Parses a share-link `headers` parameter: JSON object, or
/// `Key: value|Key2: value2` pairs. Empty when absent/broken.
Map<String, String> _parseHeaderParam(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <String, String>{};
  final String text = raw.trim();
  if (text.startsWith('{')) {
    try {
      final Object? decoded = jsonDecode(text);
      if (decoded is Map) {
        return <String, String>{
          for (final MapEntry<dynamic, dynamic> e in decoded.entries)
            e.key.toString(): e.value.toString(),
        };
      }
    } catch (_) {
      return const <String, String>{};
    }
  }
  final Map<String, String> out = <String, String>{};
  for (final String pair in text.split(RegExp(r'[|;]'))) {
    final int colon = pair.indexOf(':');
    if (colon <= 0) continue;
    out[pair.substring(0, colon).trim()] = pair.substring(colon + 1).trim();
  }
  return out;
}

/// Strips Xray ws early-data (`?ed=2048`) from a transport path
/// into `wsMaxEarlyData`. The query is a client hint, not part
/// of the request path; keeping it makes strict servers answer
/// the ws upgrade with HTTP 400.
String _stripEarlyData(Map<String, dynamic> options, String rawPath) {
  final int q = rawPath.indexOf('?');
  if (q < 0) return rawPath.isEmpty ? '/' : rawPath;
  final String base = rawPath.substring(0, q);
  final List<String> kept = <String>[];
  for (final String pair in rawPath.substring(q + 1).split('&')) {
    if (pair.isEmpty) continue;
    final int eq = pair.indexOf('=');
    final String key = eq < 0 ? pair : pair.substring(0, eq);
    if (key == 'ed') {
      final int? ed = eq < 0 ? null : int.tryParse(pair.substring(eq + 1));
      if (ed != null && ed > 0) options['wsMaxEarlyData'] ??= ed;
    } else {
      kept.add(pair);
    }
  }
  final String path = base.isEmpty ? '/' : base;
  return kept.isEmpty ? path : '$path?${kept.join('&')}';
}

/// Normalises v2ray-style transport parameters into node options.
/// xhttp and full ws/http header sets are preserved verbatim
/// (the compiler may not consume every field yet, but import
/// must not silently drop them — re-export stays faithful).
void _applyTransportOptions(
  Map<String, dynamic> options, {
  required String type,
  String host = '',
  String path = '',
  String serviceName = '',
  String headerType = '',
  String mode = '',
  String extra = '',
  Map<String, String> headers = const <String, String>{},
}) {
  switch (type.toLowerCase()) {
    case 'ws':
    case 'websocket':
      options['transportType'] = 'ws';
      options['wsPath'] = _stripEarlyData(options, path);
      final String wsHost =
          (host.isNotEmpty ? host : (headers['Host'] ?? headers['host'] ?? ''))
              .split(',')
              .first
              .trim();
      if (wsHost.isNotEmpty) options['wsHost'] = wsHost;
      if (headers.isNotEmpty) options['wsHeaders'] = headers;
      break;
    case 'grpc':
      options['transportType'] = 'grpc';
      options['grpcServiceName'] = serviceName.isNotEmpty ? serviceName : path;
      break;
    case 'http':
    case 'h2':
      options['transportType'] = 'http';
      options['httpPath'] = path.isEmpty ? '/' : path;
      if (host.isNotEmpty) {
        options['httpHost'] = host.split(',').first;
        options['httpHosts'] =
            host.split(',').map((String e) => e.trim()).toList();
      }
      if (headers.isNotEmpty) options['httpHeaders'] = headers;
      break;
    case 'httpupgrade':
      options['transportType'] = 'httpupgrade';
      options['wsPath'] = _stripEarlyData(options, path);
      if (host.isNotEmpty) options['wsHost'] = host;
      if (headers.isNotEmpty) options['wsHeaders'] = headers;
      break;
    case 'xhttp':
    case 'splithttp':
      options['transportType'] = 'xhttp';
      options['xhttpPath'] = path.isEmpty ? '/' : path;
      if (host.isNotEmpty) options['xhttpHost'] = host;
      if (mode.isNotEmpty) options['xhttpMode'] = mode;
      if (extra.isNotEmpty) options['xhttpExtra'] = extra;
      if (headers.isNotEmpty) options['xhttpHeaders'] = headers;
      break;
    case 'quic':
      options['transportType'] = 'quic';
      break;
    case 'tcp':
    case 'raw':
    case '':
      // HTTP header camouflage over TCP.
      if (headerType.toLowerCase() == 'http') {
        options['transportType'] = 'http';
        options['httpPath'] = path.isEmpty ? '/' : path;
        if (host.isNotEmpty) {
          options['httpHost'] = host.split(',').first.trim();
          options['httpHosts'] =
              host.split(',').map((String e) => e.trim()).toList();
        }
        if (headers.isNotEmpty) options['httpHeaders'] = headers;
      } else if (headerType.isNotEmpty && headerType.toLowerCase() != 'none') {
        options['transportType'] = headerType.toLowerCase();
      }
      break;
    default:
      // Unknown transport (kcp/mkcp/...): preserve verbatim so
      // the compiler warns instead of silently dialing bare TCP.
      options['transportType'] = type.toLowerCase();
      break;
  }
}

ProxyNode _parseSocksOrHttp(String link, String scheme) {
  final uri = Uri.tryParse(link);
  if (uri == null || uri.host.isEmpty) {
    throw FormatException('invalid $scheme link');
  }
  final String userInfo = _decodeComponent(uri.userInfo);
  final int colon = userInfo.indexOf(':');
  final Map<String, dynamic> options = <String, dynamic>{};
  if (colon > 0) {
    options['username'] = userInfo.substring(0, colon);
  } else if (colon < 0 && userInfo.isNotEmpty) {
    options['username'] = userInfo;
  }
  // colon == 0 is a password-only userinfo (`:pass@host`): the
  // password below still applies, there is just no username.
  if (scheme == 'socks4') options['version'] = '4';
  if (scheme == 'socks4a') options['version'] = '4a';
  if (scheme == 'https') options['tls'] = true;
  // An https proxy carries its TLS parameters in the query
  // (sni/insecure/alpn/fp/pinSHA256/disableSNI/ech); socks links
  // only carry the dialer.
  _applyCommonLinkOptions(
    options,
    uri.queryParameters,
    tlsOptions: !scheme.startsWith('socks'),
  );
  return _node(
    link: link,
    name: _decodeComponent(uri.fragment),
    protocol:
        scheme.startsWith('socks') ? ProxyProtocol.socks : ProxyProtocol.http,
    server: uri.host,
    port: uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 1080),
    password: colon >= 0 ? userInfo.substring(colon + 1) : null,
    options: options,
  );
}

// ---------------------------------------------------------------------------
// Surge / Quantumult X / Loon text lines
// ---------------------------------------------------------------------------

/// Parses Surge-style `Name = ss, server, port, encrypt-method=…,
/// password=…` lines and Quantumult X `shadowsocks=server:port,
/// method=…, password=…, tag=Name` lines. Returns null when the
/// payload does not look like either (so auto-detection can move
/// on); unsupported line types are reported, not fatal.
ParseResult? tryParseSurgeLines(String content) {
  final List<ProxyNode> nodes = <ProxyNode>[];
  final List<String> errors = <String>[];
  int recognised = 0;
  final List<String> rawLines = content.split(RegExp(r'\r?\n'));
  for (int lineIndex = 0; lineIndex < rawLines.length; lineIndex++) {
    final String rawLine = rawLines[lineIndex];
    final String line = rawLine.trim();
    if (line.isEmpty ||
        line.startsWith('#') ||
        line.startsWith('[') ||
        line.startsWith('//')) {
      continue;
    }
    // Quantumult X: type=server:port, key=value, ..., tag=Name
    final RegExpMatch? qx = RegExp(
      r'^(shadowsocks|trojan|vmess|http|socks5)\s*=\s*([^,]+),?(.*)$',
      caseSensitive: false,
    ).firstMatch(line);
    // Surge: Name = type, server, port, key=value, ...
    final RegExpMatch? surge = RegExp(
      r'^([^=]+?)\s*=\s*(ss|trojan|vmess|vless|http|socks5|hysteria2|tuic)\s*,\s*([^,]+?)\s*,\s*(\d+)\s*(?:,(.*))?$',
      caseSensitive: false,
    ).firstMatch(line);
    if (qx == null && surge == null) continue;
    recognised++;
    try {
      if (surge != null) {
        final Map<String, String> kv = _kvPairs(surge.group(5) ?? '');
        nodes.add(_nodeFromSurgeFields(
          name: surge.group(1)!.trim(),
          type: surge.group(2)!.toLowerCase(),
          server: surge.group(3)!.trim(),
          port: int.parse(surge.group(4)!),
          kv: kv,
          source: line,
        ));
      } else {
        final (String server, int port) = _splitHostPort(qx!.group(2)!.trim());
        final Map<String, String> kv = _kvPairs(qx.group(3) ?? '');
        nodes.add(_nodeFromSurgeFields(
          name: kv['tag'] ?? kv['remark'] ?? '',
          type: qx.group(1)!.toLowerCase(),
          server: server,
          port: port,
          kv: kv,
          source: line,
        ));
      }
    } catch (e) {
      final String type = surge?.group(2)?.toLowerCase() ??
          qx?.group(1)?.toLowerCase() ??
          '未知协议';
      final String reason =
          e is FormatException ? e.message.toString() : '格式无法识别';
      errors.add(
        '第 ${lineIndex + 1} 行 Surge/Quantumult X $type 已跳过：'
        '${sanitizeParseError(reason)}',
      );
    }
  }
  if (recognised == 0) return null;
  return ParseResult(nodes: nodes, errors: errors, format: 'surge-text');
}

Map<String, String> _kvPairs(String rest) {
  final Map<String, String> kv = <String, String>{};
  for (final String part in rest.split(',')) {
    final int eq = part.indexOf('=');
    if (eq <= 0) continue;
    kv[part.substring(0, eq).trim().toLowerCase()] =
        part.substring(eq + 1).trim();
  }
  return kv;
}

ProxyNode _nodeFromSurgeFields({
  required String name,
  required String type,
  required String server,
  required int port,
  required Map<String, String> kv,
  required String source,
}) {
  final ProxyProtocol protocol = switch (type) {
    'ss' || 'shadowsocks' => ProxyProtocol.shadowsocks,
    'socks5' => ProxyProtocol.socks,
    _ => ProxyProtocol.fromWire(type),
  };
  if (protocol == ProxyProtocol.unknown) {
    throw FormatException('unsupported type: $type');
  }
  final Map<String, dynamic> options = <String, dynamic>{};
  final String sni = kv['sni'] ?? kv['peer'] ?? kv['host'] ?? '';
  if (protocol == ProxyProtocol.trojan ||
      protocol == ProxyProtocol.hysteria2 ||
      protocol == ProxyProtocol.tuic ||
      kv['tls'] == 'true') {
    options['tls'] = true;
  }
  if (sni.isNotEmpty) options['sni'] = sni;
  if (_truthy(kv['skip-cert-verify']) || _truthy(kv['allow-insecure'])) {
    options['insecure'] = true;
  }
  if ((kv['username'] ?? '').isNotEmpty) options['username'] = kv['username'];
  if ((kv['pinsha256'] ?? '').isNotEmpty) {
    options['certPinSha256'] = kv['pinsha256'];
  }
  if ((kv['underlying-proxy'] ?? '').isNotEmpty) {
    options['dialerProxy'] = kv['underlying-proxy'];
  }
  final String wsPath = kv['ws-path'] ?? kv['path'] ?? '';
  if (kv['ws'] == 'true' || wsPath.isNotEmpty) {
    options['transportType'] = 'ws';
    options['wsPath'] = _stripEarlyData(options, wsPath);
    final Map<String, String> headers = _parseHeaderParam(kv['ws-headers']);
    if (headers.isNotEmpty) {
      options['wsHeaders'] = headers;
      final String host = headers['Host'] ?? headers['host'] ?? '';
      if (host.isNotEmpty) options['wsHost'] = host;
    }
  }
  return _node(
    link: 'surge:$source',
    name: name,
    protocol: protocol,
    server: server,
    port: port,
    password: kv['password'],
    uuid: kv['uuid'] ?? kv['id'],
    method: kv['encrypt-method'] ?? kv['method'] ?? kv['cipher'],
    options: options,
  );
}

// ---------------------------------------------------------------------------
// Clash / mihomo YAML
// ---------------------------------------------------------------------------

/// Parses a Clash/mihomo config (YAML, or the same shape as
/// JSON), converting its `proxies:` list plus groups/rules.
ParseResult parseClashYaml(String content, {ImportProgress? onProgress}) {
  final Object? doc;
  try {
    doc = content.trimLeft().startsWith('{')
        ? jsonDecode(content)
        : loadYaml(content);
  } catch (e) {
    // The YAML/JSON exception embeds a source snippet, which can
    // contain node credentials: report the line, never the text.
    int? line;
    try {
      final dynamic span = (e as dynamic).span;
      line = (span.start.line as int) + 1;
    } catch (_) {}
    return ParseResult(
      nodes: const [],
      errors: <String>[
        'Clash 配置解析失败${line == null ? '' : '（第 $line 行附近）'}，请检查格式',
      ],
      format: 'clash-yaml',
    );
  }
  if (doc is! Map) {
    return ParseResult(
      nodes: const [],
      errors: const ['Clash config root is not a mapping'],
      format: 'clash-yaml',
    );
  }
  onProgress?.call(0.35, '解析节点');
  final proxies = doc['proxies'];
  final bool hasProviders = doc['proxy-providers'] is Map &&
      (doc['proxy-providers'] as Map).isNotEmpty;
  if (proxies is! List && !hasProviders) {
    return ParseResult(
      nodes: const [],
      errors: const ['Clash 配置里没有 proxies 节点列表'],
      format: 'clash-yaml',
    );
  }

  final nodes = <ProxyNode>[];
  final errors = <String>[];
  if (proxies is List) {
    for (int i = 0; i < proxies.length; i++) {
      final Object? entry = proxies[i];
      if (i % 200 == 199) {
        onProgress?.call(
          0.35 + 0.25 * (i + 1) / proxies.length,
          '解析节点 ${i + 1}/${proxies.length}',
        );
      }
      try {
        if (entry is! Map) {
          throw const FormatException('proxy entry is not a mapping');
        }
        final Map<String, dynamic> map = _plainMap(entry);
        final String type = (map['type'] ?? '').toString().toLowerCase();
        // Structural entries some configs list as proxies.
        if (type == 'direct' || type == 'reject' || type == 'reject-drop') {
          continue;
        }
        nodes.add(_nodeFromClashProxy(map));
      } catch (e) {
        final String type = entry is Map
            ? (entry['type'] ?? '未知协议').toString().toLowerCase()
            : '未知协议';
        final String reason =
            e is FormatException ? e.message.toString() : '格式无法识别';
        errors.add(
          'Clash 第 ${i + 1} 个节点（$type）已跳过：${sanitizeParseError(reason)}',
        );
      }
    }
  }
  if (nodes.isEmpty && hasProviders) {
    errors.add(
      '该 Clash 配置的节点只在 proxy-providers 里（需另行下载），'
      '本地没有可导入节点；请换用含 proxies 的订阅链接',
    );
  }

  // Routing part: proxy-groups / rules / rule-providers.
  final groups = <Map<String, dynamic>>[];
  final rawGroups = doc['proxy-groups'];
  if (rawGroups is List) {
    groups.addAll(rawGroups.whereType<Map>().map(_plainMap));
  }
  final rules = <String>[];
  final rawRules = doc['rules'];
  if (rawRules is List) {
    rules.addAll(rawRules.map((e) => e.toString()));
  }
  final providers = <String, Map<String, dynamic>>{};
  final rawProviders = doc['rule-providers'];
  if (rawProviders is Map) {
    for (final entry in _plainMap(rawProviders).entries) {
      if (entry.value is Map) {
        providers[entry.key] = _plainMap(entry.value as Map);
      }
    }
  }
  onProgress?.call(0.65, '解析策略组与规则');

  return ParseResult(
    nodes: nodes,
    errors: errors,
    format: 'clash-yaml',
    routingSummary: RoutingSummary(
      groups: groups
          .map(
            (g) => ProxyGroupSummary(
              name: (g['name'] ?? '').toString(),
              type: (g['type'] ?? 'select').toString(),
              memberCount: _clashGroupMemberCount(g, nodes.length),
            ),
          )
          .toList(),
      ruleCount: rules.length,
      ruleProviderCount: providers.length,
      hasDns: doc['dns'] is Map,
    ),
    routingData: RoutingData(
      clashGroups: groups,
      clashRules: rules,
      clashRuleProviders: providers,
    ),
  );
}

/// Compiles a Clash/mihomo proxy-group `filter` / `exclude-filter`
/// pattern for Dart. Those patterns are written for Go RE2 /
/// regexp2, whose inline flags Dart rejects in bare form —
/// `(?i)hk|hong` is the common case and used to throw here, after
/// which the group silently became the whole node pool.
///
/// Flags are applied textually, never via Dart scoped-modifier
/// groups: bare `(?i)` / `(?im-s)` / `(?-i)` (rest of the
/// enclosing group) and scoped `(?i:…)` only change the
/// translator's flag state, and the body is rewritten —
/// case-insensitive letters become `[hH]` (character classes gain
/// their case counterparts), `s` turns `.` into `[\s\S]`, `m`
/// turns `^`/`$` into line anchors, `x` drops whitespace and
/// comments, `U` swaps quantifier greediness. (Dart's own
/// `(?i:hk|jp)` modifier groups parse but only apply the flag to
/// the last alternative in the current VM, so they cannot be
/// trusted for alternations.)
///
/// Also rewritten: `(?P<name>…)` / `(?'name'…)` named groups,
/// `(?P=name)` back-references, `\pL` property shorthands, POSIX
/// classes (`[[:alpha:]]`), `\Q…\E` quoting and `\A`/`\z`
/// anchors. Anything Dart cannot express (atomic groups,
/// conditionals, possessive quantifiers, unknown flags, …)
/// throws [FormatException]; the caller must fail closed (add
/// no nodes) rather than fall back to an unfiltered pool.
RegExp compileClashFilterRegExp(String pattern) {
  final _ClashFilterTranslator translator = _ClashFilterTranslator();
  final String translated = translator.translate(pattern);
  return RegExp(translated, unicode: translator.needsUnicode);
}

class _RegexFlags {
  const _RegexFlags({
    this.i = false,
    this.m = false,
    this.s = false,
    this.x = false,
    this.u = false,
  });

  final bool i;
  final bool m;
  final bool s;
  final bool x;

  /// RE2 `U`: quantifiers are lazy by default, `*?` is greedy.
  final bool u;

  _RegexFlags apply(String set, String unset) {
    bool pick(String flag, bool current) =>
        set.contains(flag) ? true : (unset.contains(flag) ? false : current);
    return _RegexFlags(
      i: pick('i', i),
      m: pick('m', m),
      s: pick('s', s),
      x: pick('x', x),
      u: pick('U', u),
    );
  }
}

class _RegexFrame {
  _RegexFrame(this.flagsBefore);

  /// Flags to restore when this group closes.
  final _RegexFlags flagsBefore;
}

class _ClashFilterTranslator {
  bool needsUnicode = false;

  static const Map<String, String> _posixClasses = <String, String>{
    'alnum': '0-9A-Za-z',
    'alpha': 'A-Za-z',
    'ascii': r'\x00-\x7F',
    'blank': r' \t',
    'cntrl': r'\x00-\x1F\x7F',
    'digit': '0-9',
    'graph': r'\x21-\x7E',
    'lower': 'a-z',
    'print': r'\x20-\x7E',
    'punct': r'!-/:-@\[-`{-~',
    'space': r'\s',
    'upper': 'A-Z',
    'word': r'\w',
    'xdigit': '0-9A-Fa-f',
  };

  static final RegExp _letter = RegExp(r'\p{L}', unicode: true);

  /// `[xX]` for a case-insensitive literal letter, or the letter
  /// itself when it has no single-character case counterpart.
  static String _foldedLetter(String ch) {
    if (!_letter.hasMatch(ch)) return ch;
    final String upper = ch.toUpperCase();
    final String lower = ch.toLowerCase();
    if (upper.length != 1 || lower.length != 1 || upper == lower) {
      return ch;
    }
    return '[$lower$upper]';
  }

  /// Opposite-case counterpart of a single letter, or null.
  static String? _counterpart(String ch) {
    if (ch.length != 1 || !_letter.hasMatch(ch)) return null;
    final String upper = ch.toUpperCase();
    final String lower = ch.toLowerCase();
    if (upper.length != 1 || lower.length != 1 || upper == lower) {
      return null;
    }
    return ch == lower ? upper : lower;
  }

  String translate(String pattern) {
    final StringBuffer out = StringBuffer();
    _RegexFlags flags = const _RegexFlags();
    // Bottom frame is the whole pattern; bare flags there apply
    // to the remainder of the input.
    final List<_RegexFrame> stack = <_RegexFrame>[_RegexFrame(flags)];
    int pos = 0;

    bool startsWith(String token) => pattern.startsWith(token, pos);

    void emitQuantifier(String quantifier, int after) {
      bool lazy = false;
      if (after < pattern.length && pattern[after] == '+') {
        throw const FormatException('possessive quantifier unsupported');
      }
      if (after < pattern.length && pattern[after] == '?') {
        lazy = true;
        after++;
      }
      out.write(quantifier);
      if (flags.u ? !lazy : lazy) out.write('?');
      pos = after;
    }

    while (pos < pattern.length) {
      final String ch = pattern[pos];

      if (ch == r'\') {
        pos = _translateEscape(pattern, pos, out, flags);
        continue;
      }
      if (flags.x && ' \t\n\r\f\v'.contains(ch)) {
        pos++;
        continue;
      }
      if (flags.x && ch == '#') {
        while (pos < pattern.length && pattern[pos] != '\n') {
          pos++;
        }
        continue;
      }
      if (ch == '[') {
        pos = _translateClass(pattern, pos, out, flags);
        continue;
      }
      if (ch == '.') {
        out.write(flags.s ? r'[\s\S]' : '.');
        pos++;
        continue;
      }
      if (ch == '^') {
        out.write(flags.m ? r'(?:^|(?<=\n))' : '^');
        pos++;
        continue;
      }
      if (ch == r'$') {
        out.write(flags.m ? r'(?:$|(?=\n))' : r'$');
        pos++;
        continue;
      }
      if (ch == '(') {
        if (!startsWith('(?')) {
          out.write('(');
          stack.add(_RegexFrame(flags));
          pos++;
          continue;
        }
        // (?#comment) — dropped, no group.
        if (startsWith('(?#')) {
          final int end = pattern.indexOf(')', pos + 3);
          if (end < 0) {
            throw const FormatException('unterminated (?#comment)');
          }
          pos = end + 1;
          continue;
        }
        if (startsWith('(?>')) {
          throw const FormatException('atomic group unsupported');
        }
        if (startsWith('(?(')) {
          throw const FormatException('conditional group unsupported');
        }
        // (?<name>…) / (?P<name>…) / (?'name'…); (?<= and (?<!
        // are look-behind, handled by the plain-group branch.
        final Match? quoted = RegExp(r"\(\?'([A-Za-z_][A-Za-z0-9_]*)'>")
            .matchAsPrefix(pattern, pos);
        if (quoted != null) {
          out.write('(?<${quoted.group(1)}>');
          stack.add(_RegexFrame(flags));
          pos = quoted.end;
          continue;
        }
        final Match? named = RegExp(r'\(\?(?:P<|<)([A-Za-z_][A-Za-z0-9_]*)>')
            .matchAsPrefix(pattern, pos);
        if (named != null && !startsWith('(?<=') && !startsWith('(?<!')) {
          out.write('(?<${named.group(1)}>');
          stack.add(_RegexFrame(flags));
          pos = named.end;
          continue;
        }
        final Match? backref = RegExp(r'\(\?P=([A-Za-z_][A-Za-z0-9_]*)\)')
            .matchAsPrefix(pattern, pos);
        if (backref != null) {
          if (flags.i) {
            throw const FormatException(
              'case-insensitive back-reference unsupported',
            );
          }
          out.write(r'\k<');
          out.write(backref.group(1));
          out.write('>');
          pos = backref.end;
          continue;
        }
        // Inline flags: (?flags) bare or (?flags:…) scoped.
        // Both only change the flag state; the body is rewritten
        // textually (see the doc on compileClashFilterRegExp).
        final Match? flagGroup =
            RegExp(r'\(\?([A-Za-z]*)(?:-([A-Za-z]*))?([:)])')
                .matchAsPrefix(pattern, pos);
        if (flagGroup != null &&
            ((flagGroup.group(1) ?? '').isNotEmpty ||
                (flagGroup.group(2) ?? '').isNotEmpty)) {
          final String set = flagGroup.group(1) ?? '';
          final String unset = flagGroup.group(2) ?? '';
          for (final String flag in (set + unset).split('')) {
            if (!'imsxU'.contains(flag)) {
              throw FormatException('unsupported regex flag: $flag');
            }
          }
          if (flagGroup.group(3) == ':') {
            out.write('(?:');
            stack.add(_RegexFrame(flags));
          }
          flags = flags.apply(set, unset);
          pos = flagGroup.end;
          continue;
        }
        // Plain non-capturing / look-around groups pass through.
        bool plain = false;
        for (final String token in const <String>[
          '(?:',
          '(?=',
          '(?!',
          '(?<=',
          '(?<!',
        ]) {
          if (startsWith(token)) {
            out.write(token);
            stack.add(_RegexFrame(flags));
            pos += token.length;
            plain = true;
            break;
          }
        }
        if (plain) continue;
        throw FormatException(
          'unsupported regex group at ${pattern.substring(pos)}',
        );
      }
      if (ch == ')') {
        if (stack.length <= 1) {
          throw const FormatException('unbalanced ) in regex');
        }
        final _RegexFrame frame = stack.removeLast();
        out.write(')');
        flags = frame.flagsBefore;
        pos++;
        continue;
      }
      if (ch == '*' || ch == '+' || ch == '?') {
        emitQuantifier(ch, pos + 1);
        continue;
      }
      if (ch == '{') {
        final Match? brace =
            RegExp(r'\{\d+(?:,\d*)?\}').matchAsPrefix(pattern, pos);
        if (brace != null) {
          emitQuantifier(brace.group(0)!, brace.end);
          continue;
        }
      }
      out.write(flags.i ? _foldedLetter(ch) : ch);
      pos++;
    }
    if (stack.length != 1) {
      throw const FormatException('unbalanced ( in regex');
    }
    return out.toString();
  }

  /// Translates one escape sequence starting at [pos] (the
  /// backslash); returns the index just past it.
  int _translateEscape(
    String pattern,
    int pos,
    StringBuffer out,
    _RegexFlags flags,
  ) {
    if (pos + 1 >= pattern.length) {
      throw const FormatException('trailing backslash in regex');
    }
    final String c = pattern[pos + 1];
    switch (c) {
      case 'Q':
        // \Q…\E literal quoting (RE2).
        final int end = pattern.indexOf(r'\E', pos + 2);
        final String literal = end < 0
            ? pattern.substring(pos + 2)
            : pattern.substring(pos + 2, end);
        if (flags.i) {
          for (final String ch in literal.split('')) {
            out.write(
                _letter.hasMatch(ch) ? _foldedLetter(ch) : RegExp.escape(ch));
          }
        } else {
          out.write(RegExp.escape(literal));
        }
        return end < 0 ? pattern.length : end + 2;
      case 'p':
      case 'P':
        return _translateProperty(pattern, pos, out);
      case 'A':
        out.write(r'(?<![\s\S])');
        return pos + 2;
      case 'z':
        out.write(r'(?![\s\S])');
        return pos + 2;
      case 'C':
        throw const FormatException(r'\C unsupported');
      case 'a':
        out.write(r'\x07');
        return pos + 2;
      case 'e':
        out.write(r'\x1B');
        return pos + 2;
      case 'k':
        final Match? named = RegExp(
          r"\\k(?:<([A-Za-z_][A-Za-z0-9_]*)>|'([A-Za-z_][A-Za-z0-9_]*)')",
        ).matchAsPrefix(pattern, pos);
        if (named == null) {
          throw const FormatException(r'unsupported \k escape');
        }
        if (flags.i) {
          throw const FormatException(
            'case-insensitive back-reference unsupported',
          );
        }
        out.write(r'\k<${named.group(1) ?? named.group(2)}>');
        return named.end;
      case 'x':
      case 'u':
        // \xHH / \uHHHH / \x{…} / \u{…}: consume the whole
        // escape so its hex digits are not folded as literals,
        // and fold the decoded letter under (?i).
        final (int end, int? codePoint) = _scanHexEscape(pattern, pos);
        final String? decoded =
            codePoint == null ? null : String.fromCharCode(codePoint);
        if (flags.i && decoded != null && _counterpart(decoded) != null) {
          out.write(_foldedLetter(decoded));
        } else if (pattern[pos + 1] == 'x' &&
            pos + 2 < pattern.length &&
            pattern[pos + 2] == '{') {
          // RE2 \x{10FFFF} is Dart \u{10FFFF}.
          needsUnicode = true;
          out.write(r'\u');
          out.write(pattern.substring(pos + 2, end));
        } else {
          out.write(pattern.substring(pos, end));
        }
        return end;
      case 'c':
        // \cX control character: consume the letter as-is.
        if (pos + 2 >= pattern.length) {
          throw const FormatException(r'unterminated \c escape');
        }
        out.write(pattern.substring(pos, pos + 3));
        return pos + 3;
      default:
        if ('123456789'.contains(c) && flags.i) {
          throw const FormatException(
            'case-insensitive back-reference unsupported',
          );
        }
        // Identity escapes of punctuation (\-, \_, \ , \#…)
        // are literal characters; emit them bare so a later
        // unicode-mode compile (for \p) does not reject them.
        // Regex syntax characters keep their escape.
        const String syntax = r'^$\.*+?()[]{}|/';
        final bool alphanumeric = RegExp(r'[A-Za-z0-9]').hasMatch(c);
        if (!alphanumeric && !syntax.contains(c)) {
          out.write(c);
        } else {
          out.write(r'\');
          out.write(c);
        }
        return pos + 2;
    }
  }

  /// Scans `\xHH`, `\uHHHH`, `\x{…}` or `\u{…}` at [pos];
  /// returns the end index and the decoded code point (null
  /// when the escape is malformed and left for Dart to reject).
  (int, int?) _scanHexEscape(String pattern, int pos) {
    if (pos + 2 < pattern.length && pattern[pos + 2] == '{') {
      final int end = pattern.indexOf('}', pos + 3);
      if (end < 0) {
        throw FormatException('unterminated \\${pattern[pos + 1]}{…}');
      }
      return (
        end + 1,
        int.tryParse(pattern.substring(pos + 3, end), radix: 16),
      );
    }
    final int digits = pattern[pos + 1] == 'x' ? 2 : 4;
    final int end = pos + 2 + digits;
    if (end > pattern.length) return (pattern.length, null);
    final String hex = pattern.substring(pos + 2, end);
    if (!RegExp(r'^[0-9A-Fa-f]+$').hasMatch(hex)) return (end, null);
    return (end, int.parse(hex, radix: 16));
  }

  int _translateProperty(String pattern, int pos, StringBuffer out) {
    // \pL / \PL shorthand or \p{…} / \P{…}.
    needsUnicode = true;
    final String kind = pattern[pos + 1];
    if (pos + 2 < pattern.length && pattern[pos + 2] == '{') {
      final int end = pattern.indexOf('}', pos + 3);
      if (end < 0) {
        throw const FormatException(r'unterminated \p{…}');
      }
      out.write('\\$kind{${pattern.substring(pos + 3, end)}}');
      return end + 1;
    }
    if (pos + 2 >= pattern.length ||
        !RegExp(r'[A-Za-z]').hasMatch(pattern[pos + 2])) {
      throw const FormatException(r'unsupported \p escape');
    }
    out.write('\\$kind{${pattern[pos + 2]}}');
    return pos + 3;
  }

  /// Translates one character class starting at [pos] (`[`);
  /// returns the index just past the closing `]`. Under (?i)
  /// the class gains the case counterparts of its letters and
  /// letter ranges (inside a negated class too, so [^a] also
  /// excludes A).
  int _translateClass(
    String pattern,
    int pos,
    StringBuffer out,
    _RegexFlags flags,
  ) {
    int i = pos + 1;
    bool negated = false;
    if (i < pattern.length && pattern[i] == '^') {
      negated = true;
      i++;
    }
    final StringBuffer body = StringBuffer();
    final StringBuffer extras = StringBuffer();
    bool first = true;

    // One class atom at [i]: its source text, end index, and
    // decoded single character when it is a literal.
    (String, int, String?) atom(int i) {
      final String ch = pattern[i];
      if (ch != r'\') return (ch, i + 1, ch);
      if (i + 1 >= pattern.length) {
        throw const FormatException('trailing backslash in regex');
      }
      final String c = pattern[i + 1];
      if (c == 'x' || c == 'u') {
        final (int end, int? codePoint) = _scanHexEscape(pattern, i);
        return (
          pattern.substring(i, end),
          end,
          codePoint == null ? null : String.fromCharCode(codePoint),
        );
      }
      return (pattern.substring(i, i + 2), i + 2, null);
    }

    while (i < pattern.length) {
      final String ch = pattern[i];
      if (ch == ']' && !first) {
        String bodyText = body.toString();
        if (extras.isNotEmpty &&
            bodyText.endsWith('-') &&
            !bodyText.endsWith(r'\-')) {
          // A trailing literal '-' would form a range with the
          // first extra; escape it.
          bodyText = '${bodyText.substring(0, bodyText.length - 1)}\\-';
        }
        out.write('[');
        if (negated) out.write('^');
        out.write(bodyText);
        out.write(extras);
        out.write(']');
        return i + 1;
      }
      if (ch == ']' && first) {
        // RE2 []a] is a class containing ] and a; Dart reads
        // [] as an empty class, so escape the leading ].
        body.write(r'\]');
        first = false;
        i++;
        continue;
      }
      first = false;
      // POSIX class [:alpha:] / [:^alpha:] inside the brackets.
      if (ch == '[' && i + 1 < pattern.length && pattern[i + 1] == ':') {
        final int end = pattern.indexOf(':]', i + 2);
        if (end >= 0) {
          String name = pattern.substring(i + 2, end);
          final bool posixNegated = name.startsWith('^');
          if (posixNegated) name = name.substring(1);
          final String? ranges = _posixClasses[name];
          if (ranges == null) {
            throw FormatException('unsupported POSIX class: $name');
          }
          if (posixNegated) {
            // Only the sole-content form [[:^alpha:]] (or its
            // double negation) has a direct Dart equivalent.
            final bool sole = body.isEmpty &&
                extras.isEmpty &&
                end + 2 < pattern.length &&
                pattern[end + 2] == ']';
            if (!sole) {
              throw const FormatException(
                'negated POSIX class in a compound class unsupported',
              );
            }
            out.write(posixNegated == negated ? '[$ranges]' : '[^$ranges]');
            return end + 3;
          }
          body.write(ranges);
          if (flags.i && name == 'lower') extras.write('A-Z');
          if (flags.i && name == 'upper') extras.write('a-z');
          i = end + 2;
          continue;
        }
      }
      if (ch == '-' && i + 1 < pattern.length && pattern[i + 1] == '[') {
        throw const FormatException('character class subtraction unsupported');
      }
      if (ch == '&' && i + 1 < pattern.length && pattern[i + 1] == '&') {
        throw const FormatException('character class intersection unsupported');
      }
      if (ch == r'\' &&
          i + 1 < pattern.length &&
          (pattern[i + 1] == 'p' || pattern[i + 1] == 'P')) {
        i = _translateProperty(pattern, i, body);
        continue;
      }
      if (ch == r'\' &&
          i + 1 < pattern.length &&
          (pattern[i + 1] == 'Q' || pattern[i + 1] == 'C')) {
        throw FormatException('\\${pattern[i + 1]} in character class '
            'unsupported');
      }
      // Range atom-atom, or a single atom.
      final (String firstText, int afterFirst, String? firstChar) = atom(i);
      final bool isRange = afterFirst + 1 < pattern.length &&
          pattern[afterFirst] == '-' &&
          pattern[afterFirst + 1] != ']';
      if (isRange) {
        final (String lastText, int afterLast, String? lastChar) =
            atom(afterFirst + 1);
        body.write(firstText);
        body.write('-');
        body.write(lastText);
        if (flags.i) {
          extras.write(_rangeCounterpart(firstChar, lastChar));
        }
        i = afterLast;
        continue;
      }
      body.write(firstText);
      if (flags.i && firstChar != null) {
        final String? counterpart = _counterpart(firstChar);
        if (counterpart != null) extras.write(counterpart);
      }
      i = afterFirst;
    }
    throw const FormatException('unterminated character class');
  }

  /// Case counterpart range for a class range under (?i), or
  /// '' when the range needs none. Throws when the range covers
  /// letters partially in a way with no simple counterpart.
  String _rangeCounterpart(String? first, String? last) {
    if (first == null ||
        last == null ||
        first.length != 1 ||
        last.length != 1) {
      return '';
    }
    final int lo = first.codeUnitAt(0);
    final int hi = last.codeUnitAt(0);
    bool within(int a, int b) => lo >= a && hi <= b;
    if (within(0x61, 0x7A)) {
      return '${first.toUpperCase()}-${last.toUpperCase()}';
    }
    if (within(0x41, 0x5A)) {
      return '${first.toLowerCase()}-${last.toLowerCase()}';
    }
    final bool coversLower = lo <= 0x61 && hi >= 0x7A;
    final bool coversUpper = lo <= 0x41 && hi >= 0x5A;
    if (coversLower && coversUpper) return '';
    final bool touchesLetters =
        (lo <= 0x7A && hi >= 0x61) || (lo <= 0x5A && hi >= 0x41);
    if (touchesLetters) {
      throw FormatException(
        'case-insensitive class range $first-$last unsupported',
      );
    }
    return '';
  }
}

int _clashGroupMemberCount(Map<String, dynamic> group, int nodeCount) {
  final int listed =
      group['proxies'] is List ? (group['proxies'] as List).length : 0;
  final bool includeAll = group['include-all'] == true ||
      group['include-all-proxies'] == true ||
      group['include-all-providers'] == true ||
      (group['use'] is List && (group['use'] as List).isNotEmpty);
  return includeAll ? nodeCount + listed : listed;
}

ProxyNode _nodeFromClashProxy(Map<String, dynamic> m) {
  String s(String key) => (m[key] ?? '').toString();
  bool b(String key) => m[key] == true || s(key).toLowerCase() == 'true';

  final protocol = ProxyProtocol.fromWire(s('type'));
  if (protocol == ProxyProtocol.unknown) {
    throw FormatException('unsupported clash type: ${s('type')}');
  }
  final name = s('name');
  final server = s('server');
  final port = m['port'] is num
      ? (m['port'] as num).toInt()
      : int.tryParse(s('port')) ?? 0;
  if (server.isEmpty || port <= 0) {
    throw const FormatException('missing server/port');
  }

  final options = <String, dynamic>{};
  if (b('tls') ||
      protocol == ProxyProtocol.trojan ||
      protocol == ProxyProtocol.hysteria2 ||
      protocol == ProxyProtocol.hysteria ||
      protocol == ProxyProtocol.anytls ||
      protocol == ProxyProtocol.tuic) {
    options['tls'] = true;
  }
  final sni = s('sni').isNotEmpty ? s('sni') : s('servername');
  if (sni.isNotEmpty) options['sni'] = sni;
  if (b('skip-cert-verify')) options['insecure'] = true;
  if (b('disable-sni')) options['disableSni'] = true;
  if (s('client-fingerprint').isNotEmpty) {
    options['fingerprint'] = s('client-fingerprint');
  }
  if (m['alpn'] is List) {
    options['alpn'] = (m['alpn'] as List).map((e) => e.toString()).toList();
  } else if (s('alpn').isNotEmpty) {
    options['alpn'] = s('alpn').split(',').map((String e) => e.trim()).toList();
  }
  if (s('packet-encoding').isNotEmpty) {
    options['packetEncoding'] = s('packet-encoding');
  }
  if (s('encryption').isNotEmpty && s('encryption') != 'none') {
    options['vlessEncryption'] = s('encryption');
  }
  if (s('flow').isNotEmpty) options['flow'] = s('flow');
  if (s('dialer-proxy').isNotEmpty) {
    options['dialerProxy'] = s('dialer-proxy');
  }
  // mihomo `fingerprint` pins the TLS certificate (SHA-256);
  // `client-fingerprint` above is the uTLS fingerprint.
  if (s('fingerprint').isNotEmpty) {
    options['certPinSha256'] = s('fingerprint');
  }
  if (s('certificate').isNotEmpty) {
    options['tlsCertificate'] = s('certificate');
  }
  if (m['udp'] is bool) options['udp'] = m['udp'];
  if (s('ip-version').isNotEmpty) options['ipVersion'] = s('ip-version');
  if (b('tfo')) options['tcpFastOpen'] = true;
  if (b('mptcp')) options['mptcp'] = true;
  final Object? echOpts = m['ech-opts'];
  if (echOpts is Map) {
    final Map<String, dynamic> ech = _plainMap(echOpts);
    if (ech['enable'] == true) options['echEnabled'] = true;
    if ((ech['config'] ?? '').toString().isNotEmpty) {
      options['echConfig'] = ech['config'].toString();
    }
    if ((ech['query-server-name'] ?? '').toString().isNotEmpty) {
      options['echQueryServerName'] = ech['query-server-name'].toString();
      options['echEnabled'] = true;
    }
  }
  final Object? smux = m['smux'];
  if (smux is Map) {
    final Map<String, dynamic> mux = _plainMap(smux);
    if (mux['enabled'] is bool) {
      options['multiplexEnabled'] = mux['enabled'];
    }
    if ((mux['protocol'] ?? '').toString().isNotEmpty) {
      options['multiplexProtocol'] = mux['protocol'].toString();
    }
  }

  final reality = m['reality-opts'];
  if (reality is Map) {
    final r = _plainMap(reality);
    if ((r['public-key'] ?? '').toString().isNotEmpty) {
      options['tls'] = true;
      options['realityPublicKey'] = r['public-key'].toString();
      options['realityShortId'] = (r['short-id'] ?? '').toString();
      options['security'] = 'reality';
      if ((r['spider-x'] ?? '').toString().isNotEmpty) {
        options['realitySpiderX'] = r['spider-x'].toString();
      }
    }
  }

  // Transport.
  final network = s('network').toLowerCase();
  if (network == 'ws') {
    final Map<String, dynamic> wsOpts = m['ws-opts'] is Map
        ? _plainMap(m['ws-opts'] as Map)
        : <String, dynamic>{
            // Legacy Clash top-level ws fields.
            if (s('ws-path').isNotEmpty) 'path': s('ws-path'),
            if (m['ws-headers'] is Map) 'headers': m['ws-headers'],
          };
    // mihomo marks HTTPUpgrade nodes as network: ws +
    // ws-opts.v2ray-http-upgrade; dialing them as ws gets 400.
    options['transportType'] =
        wsOpts['v2ray-http-upgrade'] == true ? 'httpupgrade' : 'ws';
    options['wsPath'] =
        _stripEarlyData(options, (wsOpts['path'] ?? '/').toString());
    final Map<String, dynamic> headers = wsOpts['headers'] is Map
        ? _plainMap(wsOpts['headers'] as Map)
        : <String, dynamic>{};
    final host = (headers['Host'] ?? headers['host'] ?? '').toString();
    if (host.isNotEmpty) options['wsHost'] = host;
    if (headers.isNotEmpty) {
      options['wsHeaders'] = <String, String>{
        for (final MapEntry<String, dynamic> e in headers.entries)
          e.key: e.value.toString(),
      };
    }
    if (wsOpts['max-early-data'] is num) {
      options['wsMaxEarlyData'] = (wsOpts['max-early-data'] as num).toInt();
    }
    if ((wsOpts['early-data-header-name'] ?? '').toString().isNotEmpty) {
      options['wsEarlyDataHeader'] =
          wsOpts['early-data-header-name'].toString();
    }
  } else if (network == 'grpc') {
    options['transportType'] = 'grpc';
    final grpcOpts =
        m['grpc-opts'] is Map ? _plainMap(m['grpc-opts'] as Map) : {};
    options['grpcServiceName'] =
        (grpcOpts['grpc-service-name'] ?? '').toString();
  } else if (network == 'h2' || network == 'http') {
    options['transportType'] = 'http';
    // mihomo: h2 parameters live in h2-opts, http transport
    // parameters in http-opts{method,path,headers}; reading only
    // h2-opts dropped path/host for network: http nodes.
    final Map<String, dynamic> h2Opts = m['h2-opts'] is Map
        ? _plainMap(m['h2-opts'] as Map)
        : (m['http-opts'] is Map
            ? _plainMap(m['http-opts'] as Map)
            : <String, dynamic>{});
    final Object? rawPath = h2Opts['path'];
    options['httpPath'] =
        (rawPath is List && rawPath.isNotEmpty ? rawPath.first : rawPath ?? '/')
            .toString();
    final Map<String, dynamic> httpHeaders = h2Opts['headers'] is Map
        ? _plainMap(h2Opts['headers'] as Map)
        : <String, dynamic>{};
    if (httpHeaders.isNotEmpty) {
      options['httpHeaders'] = <String, String>{
        for (final MapEntry<String, dynamic> e in httpHeaders.entries)
          e.key: (e.value is List && (e.value as List).isNotEmpty
                  ? (e.value as List).first
                  : e.value)
              .toString(),
      };
    }
    final Object? hosts =
        h2Opts['host'] ?? httpHeaders['Host'] ?? httpHeaders['host'];
    if (hosts is List && hosts.isNotEmpty) {
      options['httpHost'] = hosts.first.toString();
      options['httpHosts'] = hosts.map((Object? e) => e.toString()).toList();
    } else if (hosts is String && hosts.isNotEmpty) {
      options['httpHost'] = hosts;
      options['httpHosts'] = <String>[hosts];
    }
  } else if (network == 'httpupgrade') {
    options['transportType'] = 'httpupgrade';
    final Map<String, dynamic> upOpts = m['httpupgrade-opts'] is Map
        ? _plainMap(m['httpupgrade-opts'] as Map)
        : (m['ws-opts'] is Map ? _plainMap(m['ws-opts'] as Map) : {});
    options['wsPath'] =
        _stripEarlyData(options, (upOpts['path'] ?? '/').toString());
    final Map<String, dynamic> headers =
        upOpts['headers'] is Map ? _plainMap(upOpts['headers'] as Map) : {};
    final String host =
        (upOpts['host'] ?? headers['Host'] ?? headers['host'] ?? '').toString();
    if (host.isNotEmpty) options['wsHost'] = host;
    if (headers.isNotEmpty) {
      options['wsHeaders'] = <String, String>{
        for (final MapEntry<String, dynamic> e in headers.entries)
          e.key: e.value.toString(),
      };
    }
  } else if (network == 'xhttp' || network == 'splithttp') {
    options['transportType'] = 'xhttp';
    final Map<String, dynamic> xOpts =
        m['xhttp-opts'] is Map ? _plainMap(m['xhttp-opts'] as Map) : {};
    options['xhttpPath'] = (xOpts['path'] ?? '/').toString();
    if ((xOpts['host'] ?? '').toString().isNotEmpty) {
      options['xhttpHost'] = xOpts['host'].toString();
    }
    if ((xOpts['mode'] ?? '').toString().isNotEmpty) {
      options['xhttpMode'] = xOpts['mode'].toString();
    }
    if (xOpts['headers'] is Map) {
      options['xhttpHeaders'] = <String, String>{
        for (final MapEntry<String, dynamic> e
            in _plainMap(xOpts['headers'] as Map).entries)
          e.key: e.value.toString(),
      };
    }
    if (xOpts['extra'] != null) options['xhttpExtra'] = xOpts['extra'];
  } else if (network.isNotEmpty && network != 'tcp') {
    // mkcp/quic/...: preserve so the compiler warns instead of
    // silently dialing bare TCP.
    options['transportType'] = network;
  }

  // Protocol extras.
  switch (protocol) {
    case ProxyProtocol.vmess:
      if (b('global-padding')) options['globalPadding'] = true;
      if (b('authenticated-length')) options['authenticatedLength'] = true;
      options['security'] = s('cipher').isEmpty ? 'auto' : s('cipher');
      options['alterId'] = m['alterId'] is num
          ? (m['alterId'] as num).toInt()
          : int.tryParse(s('alterId')) ?? 0;
      break;
    case ProxyProtocol.shadowsocks:
      if (s('plugin').isNotEmpty) {
        final pluginOpts = m['plugin-opts'];
        final Map<String, dynamic> opts =
            pluginOpts is Map ? _plainMap(pluginOpts) : <String, dynamic>{};
        if (s('plugin') == 'shadow-tls') {
          // ShadowTLS is a detour layer under the ss outbound in
          // sing-box, not an ss plugin: keep structured options
          // for the compiler instead of plugin/plugin_opts.
          options['shadowTlsHost'] = (opts['host'] ?? '').toString();
          options['shadowTlsPassword'] = (opts['password'] ?? '').toString();
          options['shadowTlsVersion'] =
              int.tryParse((opts['version'] ?? '3').toString()) ?? 3;
        } else {
          options['plugin'] = s('plugin');
          if (opts.isNotEmpty) {
            options['pluginOpts'] =
                opts.entries.map((e) => '${e.key}=${e.value}').join(';');
          }
        }
      }
      break;
    case ProxyProtocol.hysteria2:
      if (s('obfs').isNotEmpty) {
        options['obfsType'] = s('obfs');
        options['obfsPassword'] = s('obfs-password');
      }
      final up = int.tryParse(s('up').replaceAll(RegExp(r'[^0-9]'), ''));
      final down = int.tryParse(s('down').replaceAll(RegExp(r'[^0-9]'), ''));
      if (up != null) options['upMbps'] = up;
      if (down != null) options['downMbps'] = down;
      if (s('ports').isNotEmpty) {
        final List<String> ports = normalizeServerPorts(<String>[s('ports')]);
        if (ports.isNotEmpty) options['serverPorts'] = ports;
      }
      break;
    case ProxyProtocol.hysteria:
      final upH = int.tryParse(s('up').replaceAll(RegExp(r'[^0-9]'), ''));
      final downH = int.tryParse(s('down').replaceAll(RegExp(r'[^0-9]'), ''));
      if (upH != null) options['upMbps'] = upH;
      if (downH != null) options['downMbps'] = downH;
      if (s('obfs').isNotEmpty) options['obfsPassword'] = s('obfs');
      break;
    case ProxyProtocol.anytls:
      break; // password + tls handled generically
    case ProxyProtocol.tuic:
      options['congestionControl'] = s('congestion-controller').isEmpty
          ? 'bbr'
          : s('congestion-controller');
      options['udpRelayMode'] =
          s('udp-relay-mode').isEmpty ? 'native' : s('udp-relay-mode');
      break;
    case ProxyProtocol.wireguard:
      options['privateKey'] = s('private-key');
      options['peerPublicKey'] = s('public-key');
      if (s('pre-shared-key').isNotEmpty) {
        options['preSharedKey'] = s('pre-shared-key');
      }
      final local = <String>[
        if (s('ip').isNotEmpty) s('ip'),
        if (s('ipv6').isNotEmpty) s('ipv6'),
      ];
      if (local.isNotEmpty) options['localAddress'] = local;
      if (m['reserved'] is List) {
        options['reserved'] = (m['reserved'] as List)
            .map((e) => e is num ? e.toInt() : 0)
            .toList();
      }
      if (m['mtu'] is num) options['mtu'] = (m['mtu'] as num).toInt();
      break;
    case ProxyProtocol.socks:
    case ProxyProtocol.http:
      if (s('username').isNotEmpty) options['username'] = s('username');
      break;
    default:
      break;
  }

  return _node(
    link: 'clash:$name@$server:$port',
    name: name,
    protocol: protocol,
    server: server,
    port: port,
    password: s('password').isEmpty ? null : s('password'),
    uuid: s('uuid').isEmpty ? null : s('uuid'),
    method: s('cipher').isEmpty ? null : s('cipher'),
    options: options,
  );
}

// ---------------------------------------------------------------------------
// sing-box JSON
// ---------------------------------------------------------------------------

/// Parses a sing-box config JSON, converting node `outbounds:` (and
/// WireGuard `endpoints:`). Selector/urltest/direct/block/dns entries
/// are structural and skipped silently.
/// Parses SkyLane node JSON (`{"skylaneNodeVersion":1,"node":{...}}`),
/// the lossless share fallback `shareNodeJson` in
/// lib/data/share_link.dart produces for nodes a standard link
/// cannot carry. Options are restored verbatim; the node id is
/// regenerated from the content and any subscription owner in the
/// payload is dropped, so a shared node imports as a fresh
/// manual node instead of colliding with the sender's bookkeeping.
ParseResult parseSkyLaneNodeJson(String content) {
  ParseResult fail(String message) => ParseResult(
        nodes: const [],
        errors: <String>[message],
        format: 'skylane-json',
      );
  final Object? doc;
  try {
    doc = jsonDecode(content);
  } catch (_) {
    return fail('SkyLane 节点 JSON 解析失败，请检查格式');
  }
  if (doc is! Map || doc['skylaneNodeVersion'] != 1 || doc['node'] is! Map) {
    return fail('不是 SkyLane 节点 JSON（缺少 skylaneNodeVersion/node）');
  }
  final Map<String, dynamic> body = _plainMap(doc['node'] as Map);
  final ProxyNode parsed = ProxyNode.fromJson(body);
  if (parsed.server.trim().isEmpty || parsed.port < 1 || parsed.port > 65535) {
    return fail('SkyLane 节点 JSON 缺少有效的服务器/端口');
  }
  final ProxyNode node = ProxyNode(
    id: stableNodeId('skylane-json|${jsonEncode(body)}'),
    name: parsed.name,
    protocol: parsed.protocol,
    server: parsed.server,
    port: parsed.port,
    password: parsed.password,
    uuid: parsed.uuid,
    method: parsed.method,
    region: parsed.region,
    tags: parsed.tags,
    options: parsed.options,
  );
  final String? credentialError = nodeCredentialError(node);
  if (credentialError != null) return fail(credentialError);
  return ParseResult(
    nodes: <ProxyNode>[node],
    errors: const [],
    format: 'skylane-json',
  );
}

ParseResult parseSingBoxJson(String content) {
  final Object? doc;
  try {
    doc = jsonDecode(content);
  } catch (e) {
    return ParseResult(
      nodes: const [],
      errors: const <String>['内容不是有效的 JSON'],
      format: 'singbox-json',
    );
  }

  final entries = <Map<String, dynamic>>[];
  Map<String, dynamic>? route;
  Map<String, dynamic>? dns;
  if (doc is Map) {
    for (final key in const ['outbounds', 'endpoints']) {
      final list = doc[key];
      if (list is List) {
        entries.addAll(
          list.whereType<Map>().map(_plainMap),
        );
      }
    }
    if (doc['route'] is Map) route = _plainMap(doc['route'] as Map);
    if (doc['dns'] is Map) dns = _plainMap(doc['dns'] as Map);
  } else if (doc is List) {
    entries.addAll(doc.whereType<Map>().map(_plainMap));
  }
  if (entries.isEmpty) {
    return ParseResult(
      nodes: const [],
      errors: const ['no outbounds in JSON'],
      format: 'singbox-json',
    );
  }

  const structural = <String>{
    'selector',
    'urltest',
    'direct',
    'block',
    'reject',
    'dns',
  };
  final nodes = <ProxyNode>[];
  final errors = <String>[];
  final groups = <Map<String, dynamic>>[];
  for (int i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final type = (entry['type'] ?? '').toString().toLowerCase();
    if (type == 'selector' || type == 'urltest') groups.add(entry);
    if (structural.contains(type)) continue;
    if (type == 'tailscale') {
      // Not silently swallowed: the bundled libbox build has no
      // Tailscale endpoint component, so importing it would create
      // a dead exit. Name it in the import errors instead (the
      // auth key is deliberately not echoed).
      final String tag = (entry['tag'] ?? '').toString().trim();
      errors.add(
        'sing-box 第 ${i + 1} 个 endpoint（tailscale'
        '${tag.isEmpty ? '' : '「$tag」'}）已跳过：'
        '当前内核构建未包含 Tailscale 组件，暂不支持导入为出口',
      );
      continue;
    }
    try {
      nodes.add(_nodeFromSingBoxOutbound(entry));
    } catch (e) {
      final String reason =
          e is FormatException ? e.message.toString() : '格式无法识别';
      errors.add(
        'sing-box 第 ${i + 1} 个 outbound（$type）已跳过：'
        '${sanitizeParseError(reason)}',
      );
    }
  }

  final routeRules =
      route?['rules'] is List ? route!['rules'] as List : const <dynamic>[];
  final routeRuleSets = route?['rule_set'] is List
      ? route!['rule_set'] as List
      : const <dynamic>[];
  return ParseResult(
    nodes: nodes,
    errors: errors,
    format: 'singbox-json',
    routingSummary: RoutingSummary(
      groups: groups
          .map(
            (g) => ProxyGroupSummary(
              name: (g['tag'] ?? '').toString(),
              type: (g['type'] ?? '').toString(),
              memberCount:
                  g['outbounds'] is List ? (g['outbounds'] as List).length : 0,
            ),
          )
          .toList(),
      ruleCount: routeRules.length,
      ruleProviderCount: routeRuleSets.length,
      hasDns: dns != null,
    ),
    routingData: RoutingData(
      singBoxGroups: groups,
      singBoxRoute: route,
      singBoxDns: dns,
    ),
  );
}

ProxyNode _nodeFromSingBoxOutbound(Map<String, dynamic> m) {
  String s(String key) => (m[key] ?? '').toString();
  final protocol = ProxyProtocol.fromWire(s('type'));
  if (protocol == ProxyProtocol.unknown) {
    throw FormatException('unsupported outbound type: ${s('type')}');
  }
  var server = s('server');
  var port = m['server_port'] is num
      ? (m['server_port'] as num).toInt()
      : int.tryParse(s('server_port')) ?? 0;
  // Panels may emit only `server_ports` (hysteria/hysteria2 port
  // hopping, which conflicts with and replaces `server_port`), or use
  // address/port field names, or nest the peer (WireGuard endpoints).
  if (port <= 0 && m['server_ports'] is List) {
    for (final raw in m['server_ports'] as List) {
      final first = raw.toString().split(':').first.split('-').first;
      port = int.tryParse(first.trim()) ?? 0;
      if (port > 0) break;
    }
  }
  if (server.isEmpty) {
    for (final key in const ['address', 'host', 'server_address']) {
      final v = m[key];
      if (v is String && v.isNotEmpty && !v.contains('/')) {
        server = v;
        break;
      }
    }
  }
  if (port <= 0) {
    port = m['port'] is num
        ? (m['port'] as num).toInt()
        : int.tryParse(s('port')) ?? 0;
  }
  final peers = m['peers'];
  if ((server.isEmpty || port <= 0) &&
      peers is List &&
      peers.isNotEmpty &&
      peers.first is Map) {
    final peer = _plainMap(peers.first as Map);
    if (server.isEmpty) {
      server = (peer['address'] ?? peer['server'] ?? '').toString();
    }
    if (port <= 0) {
      final pv = peer['port'] ?? peer['server_port'];
      port = pv is num ? pv.toInt() : int.tryParse('$pv') ?? 0;
    }
  }
  if (server.isEmpty || port <= 0) {
    throw const FormatException('missing server/server_port');
  }

  final options = <String, dynamic>{};
  if (s('detour').isNotEmpty) options['dialerProxy'] = s('detour');
  if (s('domain_resolver').isNotEmpty) {
    options['domainResolver'] = s('domain_resolver');
  }
  if (s('network').isNotEmpty) options['network'] = s('network');
  if (m['tcp_fast_open'] == true) options['tcpFastOpen'] = true;
  if (m['multiplex'] is Map) {
    final Map<String, dynamic> mux = _plainMap(m['multiplex'] as Map);
    if (mux['enabled'] is bool) {
      options['multiplexEnabled'] = mux['enabled'];
    }
    if ((mux['protocol'] ?? '').toString().isNotEmpty) {
      options['multiplexProtocol'] = mux['protocol'].toString();
    }
  }
  final tls = m['tls'];
  if (tls is Map) {
    final t = _plainMap(tls);
    // Panels sometimes omit `enabled` and only give
    // server_name/utls/reality; that still means TLS.
    if (t['enabled'] == true ||
        (t['enabled'] != false &&
            ((t['server_name'] ?? '').toString().isNotEmpty ||
                t['utls'] is Map ||
                t['reality'] is Map))) {
      options['tls'] = true;
    }
    if (t['disable_sni'] == true) options['disableSni'] = true;
    if ((t['server_name'] ?? '').toString().isNotEmpty) {
      options['sni'] = t['server_name'].toString();
    }
    if (t['insecure'] == true) options['insecure'] = true;
    if (t['alpn'] is List) {
      options['alpn'] = (t['alpn'] as List).map((e) => e.toString()).toList();
    }
    final utls = t['utls'];
    if (utls is Map && (utls['fingerprint'] ?? '').toString().isNotEmpty) {
      options['fingerprint'] = utls['fingerprint'].toString();
    }
    final reality = t['reality'];
    if (reality is Map && (reality['public_key'] ?? '').toString().isNotEmpty) {
      options['tls'] = true;
      options['security'] = 'reality';
      options['realityPublicKey'] = reality['public_key'].toString();
      options['realityShortId'] = (reality['short_id'] ?? '').toString();
    }
    final Object? certPin = t['certificate_sha256'];
    if (certPin is List && certPin.isNotEmpty) {
      // Whole-certificate hash (base64 upstream): store as hex
      // so the compiler routes it to certificate_sha256, not
      // the public-key pin.
      final List<String> hexPins = <String>[
        for (final Object? e in certPin)
          if (_base64ToHex('$e') != null) _base64ToHex('$e')!,
      ];
      if (hexPins.isNotEmpty) {
        options['certPinSha256'] = hexPins.first;
        options['certPinSha256List'] = hexPins;
      }
    } else if (certPin is String && certPin.isNotEmpty) {
      final String? hex = _base64ToHex(certPin);
      if (hex != null) options['certPinSha256'] = hex;
    }
    final Object? pin = t['certificate_public_key_sha256'];
    if (pin is List && pin.isNotEmpty) {
      options['certPinSha256'] = pin.first.toString();
      options['certPinSha256List'] =
          pin.map((Object? e) => e.toString()).toList();
    } else if (pin is String && pin.isNotEmpty) {
      options['certPinSha256'] = pin;
    }
    if ((t['certificate'] ?? '').toString().isNotEmpty) {
      options['tlsCertificate'] = t['certificate'].toString();
    }
    if (t['ech'] is Map) {
      final Map<String, dynamic> ech = _plainMap(t['ech'] as Map);
      if (ech['enabled'] == true) options['echEnabled'] = true;
      final Object? config = ech['config'];
      if (config is List && config.isNotEmpty) {
        options['echConfig'] = config.map((Object? e) => '$e').join('\n');
      } else if (config is String && config.isNotEmpty) {
        options['echConfig'] = config;
      }
      if ((ech['query_server_name'] ?? '').toString().isNotEmpty) {
        options['echQueryServerName'] = ech['query_server_name'].toString();
      }
    }
  }

  final transport = m['transport'];
  if (transport is Map) {
    final t = _plainMap(transport);
    switch ((t['type'] ?? '').toString().toLowerCase()) {
      case 'ws':
        options['transportType'] = 'ws';
        options['wsPath'] =
            _stripEarlyData(options, (t['path'] ?? '/').toString());
        final Map<String, dynamic> headers = t['headers'] is Map
            ? _plainMap(t['headers'] as Map)
            : <String, dynamic>{};
        final host = (headers['Host'] ?? headers['host'] ?? '').toString();
        if (host.isNotEmpty) options['wsHost'] = host;
        if (headers.isNotEmpty) {
          options['wsHeaders'] = <String, String>{
            for (final MapEntry<String, dynamic> e in headers.entries)
              e.key: e.value.toString(),
          };
        }
        if (t['max_early_data'] is num) {
          options['wsMaxEarlyData'] = (t['max_early_data'] as num).toInt();
        }
        if ((t['early_data_header_name'] ?? '').toString().isNotEmpty) {
          options['wsEarlyDataHeader'] = t['early_data_header_name'].toString();
        }
        break;
      case 'grpc':
        options['transportType'] = 'grpc';
        options['grpcServiceName'] = (t['service_name'] ?? '').toString();
        break;
      case 'http':
        options['transportType'] = 'http';
        options['httpPath'] = (t['path'] ?? '/').toString();
        final hosts = t['host'];
        if (hosts is List && hosts.isNotEmpty) {
          options['httpHost'] = hosts.first.toString();
          options['httpHosts'] =
              hosts.map((Object? e) => e.toString()).toList();
        } else if (hosts is String && hosts.isNotEmpty) {
          options['httpHost'] = hosts;
        }
        if (t['headers'] is Map) {
          options['httpHeaders'] = <String, String>{
            for (final MapEntry<String, dynamic> e
                in _plainMap(t['headers'] as Map).entries)
              e.key: e.value.toString(),
          };
        }
        break;
      case 'httpupgrade':
        options['transportType'] = 'httpupgrade';
        options['wsPath'] =
            _stripEarlyData(options, (t['path'] ?? '/').toString());
        if ((t['host'] ?? '').toString().isNotEmpty) {
          options['wsHost'] = t['host'].toString();
        }
        if (t['headers'] is Map) {
          options['wsHeaders'] = <String, String>{
            for (final MapEntry<String, dynamic> e
                in _plainMap(t['headers'] as Map).entries)
              e.key: e.value.toString(),
          };
        }
        break;
      case 'quic':
        options['transportType'] = 'quic';
        break;
      case 'xhttp':
      case 'splithttp':
        options['transportType'] = 'xhttp';
        options['xhttpPath'] = (t['path'] ?? '/').toString();
        if ((t['host'] ?? '').toString().isNotEmpty) {
          options['xhttpHost'] = t['host'].toString();
        }
        if ((t['mode'] ?? '').toString().isNotEmpty) {
          options['xhttpMode'] = t['mode'].toString();
        }
        if (t['headers'] is Map) {
          options['xhttpHeaders'] = <String, String>{
            for (final MapEntry<String, dynamic> e
                in _plainMap(t['headers'] as Map).entries)
              e.key: e.value.toString(),
          };
        }
        break;
      default:
        // Unknown transport: preserve it verbatim instead of
        // silently downgrading the node to plain TCP.
        final String transportType = (t['type'] ?? '').toString().toLowerCase();
        if (transportType.isNotEmpty && transportType != 'tcp') {
          options['transportType'] = transportType;
          options['transportRaw'] = t;
        }
        break;
    }
  }

  switch (protocol) {
    case ProxyProtocol.vmess:
      options['security'] = s('security').isEmpty ? 'auto' : s('security');
      options['alterId'] =
          m['alter_id'] is num ? (m['alter_id'] as num).toInt() : 0;
      break;
    case ProxyProtocol.vless:
      if (s('flow').isNotEmpty) options['flow'] = s('flow');
      if (s('packet_encoding').isNotEmpty) {
        options['packetEncoding'] = s('packet_encoding');
      }
      break;
    case ProxyProtocol.shadowsocks:
      if (s('plugin').isNotEmpty) {
        options['plugin'] = s('plugin');
        options['pluginOpts'] = s('plugin_opts');
      }
      break;
    case ProxyProtocol.hysteria2:
      if (m['up_mbps'] is num) {
        options['upMbps'] = (m['up_mbps'] as num).toInt();
      }
      if (m['down_mbps'] is num) {
        options['downMbps'] = (m['down_mbps'] as num).toInt();
      }
      final obfs = m['obfs'];
      if (obfs is Map && (obfs['type'] ?? '').toString().isNotEmpty) {
        options['obfsType'] = obfs['type'].toString();
        options['obfsPassword'] = (obfs['password'] ?? '').toString();
      }
      if (m['server_ports'] is List) {
        final List<String> ports = normalizeServerPorts(
          (m['server_ports'] as List).map((e) => e.toString()),
        );
        if (ports.isNotEmpty) options['serverPorts'] = ports;
      }
      break;
    case ProxyProtocol.hysteria:
      if (m['up_mbps'] is num) {
        options['upMbps'] = (m['up_mbps'] as num).toInt();
      }
      if (m['down_mbps'] is num) {
        options['downMbps'] = (m['down_mbps'] as num).toInt();
      }
      if (s('obfs').isNotEmpty) options['obfsPassword'] = s('obfs');
      break;
    case ProxyProtocol.anytls:
      break;
    case ProxyProtocol.tuic:
      options['congestionControl'] =
          s('congestion_control').isEmpty ? 'bbr' : s('congestion_control');
      options['udpRelayMode'] =
          s('udp_relay_mode').isEmpty ? 'native' : s('udp_relay_mode');
      break;
    case ProxyProtocol.wireguard:
      options['privateKey'] = s('private_key');
      options['peerPublicKey'] = s('peer_public_key');
      if (s('pre_shared_key').isNotEmpty) {
        options['preSharedKey'] = s('pre_shared_key');
      }
      // Endpoint form uses `address`; legacy outbound `local_address`.
      final local = m['local_address'] ?? m['address'];
      if (local is List) {
        options['localAddress'] = local.map((e) => e.toString()).toList();
      }
      if (m['reserved'] is List) {
        options['reserved'] = (m['reserved'] as List)
            .map((e) => e is num ? e.toInt() : 0)
            .toList();
      }
      if (m['mtu'] is num) options['mtu'] = (m['mtu'] as num).toInt();
      // Endpoint form nests the peer; best-effort extraction.
      final peers = m['peers'];
      if (peers is List && peers.isNotEmpty && peers.first is Map) {
        final peer = _plainMap(peers.first as Map);
        if ((peer['public_key'] ?? '').toString().isNotEmpty) {
          options['peerPublicKey'] = peer['public_key'].toString();
        }
        if ((peer['address'] ?? '').toString().isNotEmpty) {
          // server/port already required above; endpoint imports without
          // a top-level server are rejected earlier. See docs/rulesets.md
          // risk notes — WireGuard endpoint shape needs on-device checks.
        }
      }
      break;
    case ProxyProtocol.socks:
      options['version'] = s('version').isEmpty ? '5' : s('version');
      if (s('username').isNotEmpty) options['username'] = s('username');
      break;
    case ProxyProtocol.http:
      if (s('username').isNotEmpty) options['username'] = s('username');
      break;
    default:
      break;
  }

  return _node(
    link: 'singbox:${s('tag')}@$server:$port',
    name: s('tag'),
    protocol: protocol,
    server: server,
    port: port,
    password: s('password').isNotEmpty
        ? s('password')
        : (s('auth_str').isEmpty ? null : s('auth_str')),
    uuid: s('uuid').isEmpty ? null : s('uuid'),
    method: s('method').isEmpty ? null : s('method'),
    options: options,
  );
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

ProxyNode _node({
  required String link,
  required String name,
  required ProxyProtocol protocol,
  required String server,
  required int port,
  String? password,
  String? uuid,
  String? method,
  Map<String, dynamic>? options,
}) {
  if (server.trim().isEmpty) throw const FormatException('missing server');
  if (port <= 0 || port > 65535) {
    throw const FormatException('invalid port');
  }
  final displayName =
      name.trim().isEmpty ? '${protocol.wireName} $server:$port' : name.trim();
  final ProxyNode node = ProxyNode(
    // The id hashes credentials + options too: same-name /
    // same-endpoint nodes that differ only by credential or
    // transport are distinct exits and must not share an id
    // (pool membership references ids). Truly identical nodes
    // still collide here and are uniquified by the importer,
    // which keeps every one of them.
    id: stableNodeId(
      '$link|${password ?? ''}|${uuid ?? ''}|${method ?? ''}|'
      '${jsonEncode(options ?? const <String, dynamic>{})}',
    ),
    name: displayName,
    protocol: protocol,
    server: server,
    port: port,
    password: password,
    uuid: uuid,
    method: method,
    region: guessRegion(displayName),
    options: options ?? <String, dynamic>{},
  );
  final String? credentialError = nodeCredentialError(node);
  if (credentialError != null) {
    throw FormatException(credentialError);
  }
  return node;
}

/// Deterministic id for an imported node (FNV-1a over the source text),
/// so re-importing the same subscription de-duplicates cleanly.
String stableNodeId(String source) {
  var hash = 0x811c9dc5;
  for (final unit in source.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return 'n${hash.toRadixString(16).padLeft(8, '0')}';
}

/// Tolerant base64 decode: accepts URL-safe alphabets, missing padding
/// and embedded whitespace/newlines. Returns null instead of throwing.
String? tryDecodeBase64Text(String input) {
  var s = input.replaceAll(RegExp(r'\s+'), '');
  if (s.isEmpty) return null;
  s = s.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = s.length % 4;
  if (remainder == 1) return null; // never valid base64
  if (remainder != 0) s = s.padRight(s.length + (4 - remainder), '=');
  try {
    return utf8.decode(base64.decode(s), allowMalformed: true);
  } catch (_) {
    return null;
  }
}

/// Splits `host:port`, honouring bracketed IPv6 (`[::1]:443`).
(String, int) _splitHostPort(String hostPort) {
  final trimmed = hostPort.trim();
  if (trimmed.startsWith('[')) {
    final close = trimmed.indexOf(']');
    if (close < 0) throw const FormatException('invalid host');
    final host = trimmed.substring(1, close);
    final rest = trimmed.substring(close + 1);
    if (!rest.startsWith(':')) {
      throw const FormatException('missing port');
    }
    final port = int.tryParse(rest.substring(1));
    if (port == null) throw const FormatException('invalid port');
    return (host, port);
  }
  final colon = trimmed.lastIndexOf(':');
  if (colon <= 0) throw const FormatException('missing port');
  final port = int.tryParse(trimmed.substring(colon + 1));
  if (port == null) throw const FormatException('invalid port');
  return (trimmed.substring(0, colon), port);
}

String _decodeComponent(String value) {
  try {
    return Uri.decodeComponent(value);
  } catch (_) {
    return value;
  }
}

bool _truthy(String? value) {
  final v = (value ?? '').toLowerCase();
  return v == '1' || v == 'true' || v == 'yes';
}

/// First present boolean query parameter among [keys], or null
/// when none is present. Presence matters for `insecure`: an
/// explicit `0` overrides the global skip-verify default, while
/// an absent parameter inherits it.
bool? _boolParam(Map<String, String> q, List<String> keys) {
  for (final String key in keys) {
    if (q.containsKey(key)) return _truthy(q[key]);
  }
  return null;
}

/// TLS-ish share-link query parameters shared by the query-form
/// protocols, under every alias clients use for them: sni/peer,
/// allowInsecure/allow_insecure/insecure (explicit false kept),
/// alpn, fp, pinSHA256, disableSNI/disable_sni/disable-sni, ech
/// and dialer-proxy. With [tlsOptions] false only the dialer is
/// read (ss/socks links carry no TLS layer of their own).
void _applyCommonLinkOptions(
  Map<String, dynamic> options,
  Map<String, String> q, {
  bool tlsOptions = true,
}) {
  final String dialer = q['dialer-proxy'] ?? q['dialerProxy'] ?? '';
  if (dialer.isNotEmpty) options['dialerProxy'] = dialer;
  if (!tlsOptions) return;
  final String sni = q['sni'] ?? q['peer'] ?? '';
  if (sni.isNotEmpty) options['sni'] = sni;
  final bool? insecure = _boolParam(
    q,
    const <String>['allowInsecure', 'allow_insecure', 'insecure'],
  );
  if (insecure != null) options['insecure'] = insecure;
  if ((q['alpn'] ?? '').isNotEmpty) {
    options['alpn'] = q['alpn']!.split(',').map((e) => e.trim()).toList();
  }
  if ((q['fp'] ?? '').isNotEmpty) options['fingerprint'] = q['fp'];
  if ((q['pinSHA256'] ?? '').isNotEmpty) {
    options['certPinSha256'] = q['pinSHA256'];
  }
  final bool? disableSni = _boolParam(
    q,
    const <String>['disableSNI', 'disable_sni', 'disable-sni', 'disableSni'],
  );
  if (disableSni == true) options['disableSni'] = true;
  if ((q['ech'] ?? '').isNotEmpty) options['echConfig'] = q['ech'];
}

/// Base64 (std or url-safe) -> lowercase hex, null when invalid.
String? _base64ToHex(String value) {
  try {
    String v = value.trim().replaceAll('-', '+').replaceAll('_', '/');
    final int remainder = v.length % 4;
    if (remainder == 1) return null;
    if (remainder != 0) v = v.padRight(v.length + (4 - remainder), '=');
    return base64
        .decode(v)
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  } on FormatException {
    return null;
  }
}

/// Converts YAML/JSON maps (possibly YamlMap) to plain string-keyed maps.
Map<String, dynamic> _plainMap(Map<dynamic, dynamic> map) {
  return map.map((k, v) => MapEntry(k.toString(), _plainValue(v)));
}

Object? _plainValue(Object? value) {
  if (value is Map) return _plainMap(value);
  if (value is List) return value.map(_plainValue).toList();
  return value;
}

/// Best-effort region guess from a node name (flag emoji or keywords).
/// Returns an ISO-ish code (`HK`, `JP`, `US`, ...) or null.
String? guessRegion(String name) {
  const keywords = <String, List<String>>{
    'HK': ['🇭🇰', '香港', 'hong kong', 'hongkong', ' hk', 'hk '],
    'TW': ['🇹🇼', '台湾', '台灣', 'taiwan', ' tw', 'tw '],
    'JP': ['🇯🇵', '日本', '东京', '東京', '大阪', 'japan', 'tokyo', ' jp'],
    'SG': ['🇸🇬', '新加坡', '狮城', 'singapore', ' sg'],
    'KR': ['🇰🇷', '韩国', '韓國', '首尔', '首爾', 'korea', 'seoul', ' kr'],
    'US': [
      '🇺🇸',
      '美国',
      '美國',
      '洛杉矶',
      '硅谷',
      '西雅图',
      '纽约',
      'united states',
      'america',
      'los angeles',
      'san jose',
      'seattle',
      'new york',
      ' us',
      'usa',
    ],
    'GB': ['🇬🇧', '英国', '英國', '伦敦', '倫敦', 'london', ' uk', ' gb'],
    'DE': ['🇩🇪', '德国', '德國', '法兰克福', 'germany', 'frankfurt', ' de'],
    'FR': ['🇫🇷', '法国', '法國', '巴黎', 'france', 'paris', ' fr'],
    'NL': ['🇳🇱', '荷兰', '荷蘭', '阿姆斯特丹', 'netherlands', 'amsterdam'],
    'AU': ['🇦🇺', '澳大利亚', '澳洲', '悉尼', 'australia', 'sydney', ' au'],
    'CA': ['🇨🇦', '加拿大', '多伦多', 'canada', 'toronto', ' ca'],
    'IN': ['🇮🇳', '印度', '孟买', 'india', 'mumbai', ' in'],
    'CN': ['🇨🇳', '中国', '中國', '回国', '回國', ' cn'],
  };
  final lower = ' ${name.toLowerCase()} ';
  for (final entry in keywords.entries) {
    for (final keyword in entry.value) {
      if (lower.contains(keyword)) return entry.key;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// Import modes: nodes only vs nodes + policies
// ---------------------------------------------------------------------------

/// Applies the user's [ImportMode] choice to a parsed subscription.
///
/// [ImportMode.nodesOnly] keeps the preset profile (recommended by
/// default). [ImportMode.nodesAndPolicies] maps the subscription's
/// policy groups / rules into the four-layer model; anything that has
/// no faithful equivalent is reported in [ImportOutcome.warnings].
ImportOutcome applyImportMode(
  ParseResult result,
  ImportMode mode, {
  RoutingProfile? presetProfile,
  String profileName = '订阅策略',
  ImportProgress? onProgress,
  String? sourceSubscriptionId,
}) {
  if (mode == ImportMode.nodesOnly || !result.hasRoutingInfo) {
    return ImportOutcome(
      mode: ImportMode.nodesOnly,
      nodes: result.nodes,
      profile: presetProfile ?? defaultProfile(),
      warnings: const <String>[],
    );
  }
  final mapper = _PolicyMapper(
    result,
    profileName,
    onProgress: onProgress,
    sourceSubscriptionId: sourceSubscriptionId,
  );
  if (mode == ImportMode.nodesAndPools) {
    return mapper.mapPoolsOnly(presetProfile ?? defaultProfile());
  }
  return mapper.map();
}

/// One parsed Clash rule condition (before target resolution).
class _RuleCondition {
  _RuleCondition(this.flowClass);

  final FlowClass flowClass;
}

class _PolicyMapper {
  _PolicyMapper(
    this.result,
    this.profileName, {
    this.onProgress,
    this.sourceSubscriptionId,
  });

  final ParseResult result;
  final String profileName;
  final ImportProgress? onProgress;

  /// Subscription the pools came from; stamped onto imported
  /// pools so a re-import replaces them in place.
  final String? sourceSubscriptionId;
  final List<String> warnings = <String>[];
  final Set<String> _warned = <String>{};
  final List<ExitPool> pools = <ExitPool>[];
  final Map<String, String> _poolIdByName = <String, String>{};
  final Map<String, SelectorType> _selectorByPoolId = <String, SelectorType>{};
  final Map<String, RuleSetRef> _ruleSets = <String, RuleSetRef>{};

  /// Occurrence counts for content-derived policy/class ids:
  /// identical rules keep distinct ids (`-2`, `-3`, ...) while
  /// every other rule's id is independent of its position.
  final Map<String, int> _stableIdCounts = <String, int>{};

  String _dedupeStableId(String base) {
    final int count = (_stableIdCounts[base] ?? 0) + 1;
    _stableIdCounts[base] = count;
    return count == 1 ? base : '$base-$count';
  }

  /// Canonical form of a flow class for id derivation: condition
  /// content only (no id/name, list order normalised), so the
  /// same rule re-imported at a different position — or with
  /// its conditions listed in another order — hashes identically.
  String _canonicalClass(FlowClass flowClass) {
    final Map<String, dynamic> json = flowClass.toJson()
      ..remove('id')
      ..remove('name');
    final List<String> keys = json.keys.toList()..sort();
    return keys.map((String key) {
      final Object? value = json[key];
      if (value is List) {
        final List<String> items = value.map((Object? e) => '$e').toList()
          ..sort();
        return '$key=[${items.join(',')}]';
      }
      return '$key=$value';
    }).join('|');
  }

  /// Stable id for an imported policy, derived from its match
  /// conditions + action + target pool instead of its index in
  /// the source file. Re-importing an updated subscription used
  /// to renumber every policy after the first inserted/removed
  /// rule, orphaning user bindings (enabled state, pool
  /// overrides, hit history) keyed by policy id. Compaction
  /// keeps the first rule's id, so appending rules to a merged
  /// run also preserves identity.
  String _stablePolicyId(
    FlowClass flowClass,
    FlowAction action,
    String? poolId,
  ) {
    final String material = <String>[
      _canonicalClass(flowClass),
      action.type.name,
      action.rejectMethod ?? '',
      poolId ?? '',
    ].join('||');
    final String hash =
        sha256.convert(utf8.encode(material)).toString().substring(0, 16);
    return _dedupeStableId('imported-policy-$hash');
  }

  /// Stable class id matching [_stablePolicyId]'s derivation.
  String _stableClassId(FlowClass flowClass) {
    final String hash = sha256
        .convert(utf8.encode(_canonicalClass(flowClass)))
        .toString()
        .substring(0, 16);
    return _dedupeStableId('imported-class-$hash');
  }

  void _warn(String message) {
    if (_warned.add(message)) warnings.add(message);
  }

  /// Name -> every node carrying it. Subscriptions are never
  /// de-duplicated, so a group member name can legitimately
  /// refer to several distinct exits; all of them join the pool.
  Map<String, List<ProxyNode>> get _nodesByName {
    final Map<String, List<ProxyNode>> byName = <String, List<ProxyNode>>{};
    for (final ProxyNode n in result.nodes) {
      byName.putIfAbsent(n.name, () => <ProxyNode>[]).add(n);
    }
    return byName;
  }

  /// 节点+出口池： subscription groups become exit pools appended
  /// to the local profile; local policies / rules / final stay
  /// exactly as they were. Same-name pools get a suffix instead of
  /// overwriting a local pool a policy may bind.
  ImportOutcome mapPoolsOnly(RoutingProfile base) {
    final data = result.routingData;
    if (data.clashGroups.isNotEmpty) {
      _buildClashPools(data.clashGroups);
    } else {
      _buildSingBoxPools(data.singBoxGroups);
    }
    final RoutingProfile profile = base.clone();
    // Pools previously imported from this same subscription are
    // replaced in place (same position, refreshed membership)
    // instead of accumulating a suffixed copy on every update.
    // User/built-in pools and other subscriptions' pools are
    // never touched; a name clash with those still suffixes.
    // Pre-existing source pools, by index. An imported pool
    // may have been suffixed on first import (name clash with
    // a local pool), so matching accepts `Name` and `Name N`.
    // Built-in pools are never replace targets, even when a
    // corrupt document stamped one with this subscription's
    // source marker: matching it here is exactly how an
    // imported `Proxy` select group overwrote the catch-all
    // definition in place. The imported group then appends
    // as its own suffixed pool instead, and load-time
    // self-heal repairs the stamped built-in.
    final Set<int> preExistingSourceIndexes = <int>{
      if (sourceSubscriptionId != null)
        for (int i = 0; i < profile.pools.length; i++)
          if (profile.pools[i].sourceSubscriptionId == sourceSubscriptionId &&
              !isReservedBuiltinPoolId(profile.pools[i].id))
            i,
    };
    int? replaceIndexFor(String incomingName, Set<int> alreadyReplaced) {
      for (final int i in preExistingSourceIndexes) {
        if (alreadyReplaced.contains(i)) continue;
        final String existing = profile.pools[i].name;
        if (existing == incomingName ||
            RegExp('^${RegExp.escape(incomingName)} \\d+\$')
                .hasMatch(existing)) {
          return i;
        }
      }
      return null;
    }

    final Set<int> replacedIndexes = <int>{};
    final Set<String> usedIds = <String>{
      for (final ExitPool p in profile.pools) p.id,
    };
    // Reserved built-in names are always taken, whether or
    // not this scene presets that pool and even when the
    // built-in pool itself carries a (corrupt) source marker:
    // an imported `Proxy`/`AI池` group must land as a suffixed
    // pool of its own, never as a second pool answering to
    // the built-in name. Name comparison is trim/case-folded
    // via the normalised keys below.
    final Set<String> usedNames = <String>{
      for (final String reserved in kReservedBuiltinPoolNames.values)
        normalizedPoolName(reserved),
      for (final ExitPool p in profile.pools)
        if (p.sourceSubscriptionId != sourceSubscriptionId ||
            sourceSubscriptionId == null ||
            isReservedBuiltinPoolId(p.id))
          normalizedPoolName(p.name),
    };
    for (final ExitPool pool in pools) {
      final int? replaceAt = replaceIndexFor(pool.name, replacedIndexes);
      if (replaceAt != null && replacedIndexes.add(replaceAt)) {
        final ExitPool old = profile.pools[replaceAt];
        // The local membership definition wins over the
        // provider's on update. Turning 「自动加入新节点」
        // off saves the checked set with every condition
        // cleared and includeAll false; re-importing the
        // provider's include-all group must not revive the
        // dynamic membership the user switched off — neither
        // through includeAll itself nor through the incoming
        // snapshot nodeIds (every current node), which would
        // resurrect the full set as explicit picks. The same
        // snapshot must not bypass conditions the user kept
        // with the switch on, so whenever either side is
        // dynamic the stored nodeIds stay; only a plain
        // explicit-list group refreshing a manual pool takes
        // the provider's member list. Chain hops always
        // follow the provider, nodeIds mirroring them.
        final bool keepLocalNodeIds = pool.chainNodeIds.isEmpty &&
            (old.hasDynamicMembership || pool.includeAll);
        profile.pools[replaceAt] = ExitPool(
          // Keep the existing pool id (and display name, which
          // may carry a clash suffix) so policies bound to it
          // keep working across the update.
          id: old.id,
          name: old.name,
          nodeIds:
              List<String>.of(keepLocalNodeIds ? old.nodeIds : pool.nodeIds),
          regionFilter: List<String>.of(old.regionFilter),
          excludedNodeIds: List<String>.of(old.excludedNodeIds),
          chainNodeIds: List<String>.of(pool.chainNodeIds),
          // Local dynamic conditions are user edits on this
          // pool; an update must not wipe them. includeAll is
          // one of those conditions (the switch's 全部 form),
          // so it too comes from the stored pool, never from
          // the incoming group.
          sourceSubscriptionIds: List<String>.of(old.sourceSubscriptionIds),
          protocolFilter: List<String>.of(old.protocolFilter),
          nameKeywords: List<String>.of(old.nameKeywords),
          nameExcludeKeywords: List<String>.of(old.nameExcludeKeywords),
          excludeMultiplierAbove: old.excludeMultiplierAbove,
          includeAll: old.includeAll,
          includeDirect: pool.includeDirect,
          includeReject: pool.includeReject,
          selectorType: pool.selectorType,
          selectedNodeId: pool.selectedNodeId,
          sourceSubscriptionId: sourceSubscriptionId,
          // Provider's own probe URL follows the provider (like
          // the selector); the import diff prompt offers
          // overwriting it with the global URL.
          urltestUrl: pool.urltestUrl,
        );
        usedNames.add(normalizedPoolName(old.name));
        continue;
      }
      String id = pool.id;
      // An imported pool never takes a built-in id (with its
      // source marker that would let the next update replace
      // the built-in definition); suffix it like a clash.
      if (isReservedBuiltinPoolId(id) || !usedIds.add(id)) {
        int suffix = 2;
        while (!usedIds.add('$id-$suffix')) {
          suffix++;
        }
        id = '$id-$suffix';
      }
      String name = pool.name;
      if (!usedNames.add(normalizedPoolName(name))) {
        int suffix = 2;
        while (!usedNames.add(normalizedPoolName('$name $suffix'))) {
          suffix++;
        }
        name = '$name $suffix';
      }
      profile.pools.add(
        ExitPool(
          id: id,
          name: name,
          nodeIds: List<String>.of(pool.nodeIds),
          regionFilter: List<String>.of(pool.regionFilter),
          excludedNodeIds: List<String>.of(pool.excludedNodeIds),
          chainNodeIds: List<String>.of(pool.chainNodeIds),
          sourceSubscriptionIds: List<String>.of(pool.sourceSubscriptionIds),
          protocolFilter: List<String>.of(pool.protocolFilter),
          nameKeywords: List<String>.of(pool.nameKeywords),
          nameExcludeKeywords: List<String>.of(pool.nameExcludeKeywords),
          excludeMultiplierAbove: pool.excludeMultiplierAbove,
          includeAll: pool.includeAll,
          includeDirect: pool.includeDirect,
          includeReject: pool.includeReject,
          selectorType: pool.selectorType,
          selectedNodeId: pool.selectedNodeId,
          sourceSubscriptionId: sourceSubscriptionId,
          urltestUrl: pool.urltestUrl,
        ),
      );
    }
    // Source pools the provider no longer sends are removed,
    // unless a policy still binds them (then they stay, marked,
    // so routing does not silently change under the user).
    if (sourceSubscriptionId != null) {
      final Set<String> boundPoolIds = <String>{
        for (final FlowPolicy p in profile.policies)
          if (p.poolId != null) p.poolId!,
        if (profile.finalPoolId != null) profile.finalPoolId!,
      };
      final Set<String> staleIds = <String>{
        for (final int i in preExistingSourceIndexes)
          if (!replacedIndexes.contains(i)) profile.pools[i].id,
      };
      profile.pools.removeWhere(
        (ExitPool p) => staleIds.contains(p.id) && !boundPoolIds.contains(p.id),
      );
    }
    if (pools.isEmpty) {
      _warn('该订阅未检测到策略组，已按仅节点导入');
    }
    return ImportOutcome(
      mode: ImportMode.nodesAndPools,
      nodes: result.nodes,
      profile: profile,
      warnings: warnings,
    );
  }

  ImportOutcome map() {
    final data = result.routingData;
    final List<FlowPolicy> policies;
    String? finalPoolId;
    var finalDirect = false;

    if (data.clashGroups.isNotEmpty || data.clashRules.isNotEmpty) {
      _buildClashPools(data.clashGroups);
      final mapped = _mapClashRules(data);
      policies = mapped.$1;
      finalPoolId = mapped.$2;
      finalDirect = mapped.$3;
    } else {
      _buildSingBoxPools(data.singBoxGroups);
      final mapped = _mapSingBoxRoute(data);
      policies = mapped.$1;
      finalPoolId = mapped.$2;
      finalDirect = mapped.$3;
    }

    if (pools.isEmpty) {
      pools.add(proxyPool());
      finalPoolId ??= 'pool-proxy';
    }
    onProgress?.call(1, '映射完成');

    return ImportOutcome(
      mode: ImportMode.nodesAndPolicies,
      nodes: result.nodes,
      profile: RoutingProfile(
        id: 'profile-imported-${stableNodeId(profileName)}',
        name: profileName,
        description: '由订阅策略组/规则映射生成',
        policies: policies,
        pools: pools,
        // Imported refs must not carry another install's local
        // cache path / version stamps into this profile.
        ruleSets: _ruleSets.values.map(sanitizeImportedRulesetRef).toList(),
        finalPoolId: finalPoolId,
        finalDirect: finalDirect,
      ),
      warnings: warnings,
    );
  }

  // -- pools ------------------------------------------------------------------

  /// Null when the group type has no faithful equivalent: the
  /// group is skipped (rules targeting it are then skipped with
  /// their own warning) instead of being silently downgraded
  /// to auto-select, which changes where traffic exits.
  SelectorType? _clashSelector(String type, String groupName) {
    switch (type.toLowerCase()) {
      case 'select':
        return SelectorType.manual;
      case 'url-test':
        return SelectorType.auto;
      case 'fallback':
        return SelectorType.failover;
      case 'load-balance':
        return SelectorType.loadBalance;
      case 'smart':
        return SelectorType.smart;
      case 'relay':
        // Chain pool; selector is nominal (hops are ordered).
        return SelectorType.manual;
      default:
        _warn('策略组「$groupName」类型 $type 无对应选择器，已跳过该组');
        return null;
    }
  }

  /// A group's own probe URL as [ExitPool.urltestUrl]: Clash
  /// proxy-groups and sing-box urltest outbounds both spell it
  /// `url`. Empty/missing follows the global probe URL; a
  /// malformed value is kept (compiler falls back + warns, the
  /// import diff prompt can overwrite it with the global one).
  /// Group `interval` / `tolerance` are deliberately not read:
  /// interval/tolerance stay global per selector mode.
  String? _groupProbeUrl(Map<String, dynamic> group) {
    final String raw = (group['url'] ?? '').toString().trim();
    return raw.isEmpty ? null : raw;
  }

  void _buildClashPools(List<Map<String, dynamic>> groups) {
    final Map<String, Map<String, dynamic>> groupByName =
        <String, Map<String, dynamic>>{
      for (final g in groups)
        if ((g['name'] ?? '').toString().isNotEmpty)
          (g['name'] ?? '').toString(): g,
    };

    // Expands members to (nodeIds in listed order, hasDirect,
    // hasReject, firstMemberId). Nested groups expand inline;
    // DIRECT/REJECT become special selectable members instead of
    // being dropped.
    (List<String>, bool, bool, String?) expandMembers(
      List<dynamic> members,
      Set<String> visiting,
      String owner,
    ) {
      final ids = <String>[];
      var hasDirect = false;
      var hasReject = false;
      String? first;
      void note(String id) => first ??= id;
      for (final raw in members) {
        final member = raw.toString();
        final upper = member.toUpperCase();
        if (upper == 'DIRECT') {
          hasDirect = true;
          note(kDirectMemberId);
          continue;
        }
        if (upper == 'REJECT' || upper == 'REJECT-DROP') {
          hasReject = true;
          note(kRejectMemberId);
          continue;
        }
        final List<ProxyNode>? named = _nodesByName[member];
        if (named != null) {
          // Same-name nodes are distinct exits (no de-dupe):
          // every one joins, in subscription order.
          for (final ProxyNode node in named) {
            if (!ids.contains(node.id)) ids.add(node.id);
            note(node.id);
          }
          continue;
        }
        final nested = groupByName[member];
        if (nested != null) {
          if (!visiting.add(member)) {
            _warn('策略组「$owner」存在循环引用 $member，已跳过');
            continue;
          }
          final nestedMembers =
              nested['proxies'] is List ? nested['proxies'] as List : const [];
          final sub = expandMembers(nestedMembers, visiting, owner);
          for (final id in sub.$1) {
            if (!ids.contains(id)) ids.add(id);
          }
          hasDirect = hasDirect || sub.$2;
          hasReject = hasReject || sub.$3;
          if (sub.$4 != null) note(sub.$4!);
          visiting.remove(member);
          continue;
        }
        _warn('策略组「$owner」成员「$member」未找到对应节点，已忽略');
      }
      return (ids, hasDirect, hasReject, first);
    }

    for (final group in groups) {
      final name = (group['name'] ?? '').toString();
      if (name.isEmpty) continue;
      final members =
          group['proxies'] is List ? group['proxies'] as List : const [];
      final expanded = expandMembers(members, <String>{name}, name);
      List<String> nodeIds = expanded.$1;
      String? first = expanded.$4;

      // include-all / use proxy-providers: membership is every
      // node (provider payloads are not fetched at parse time),
      // narrowed by filter / exclude-filter regexes when present.
      final bool includeAll = group['include-all'] == true ||
          group['include-all-proxies'] == true ||
          group['include-all-providers'] == true ||
          (group['use'] is List && (group['use'] as List).isNotEmpty);
      final String filter = (group['filter'] ?? '').toString();
      final String excludeFilter = (group['exclude-filter'] ?? '').toString();
      bool filtered = false;
      if (includeAll || filter.isNotEmpty) {
        RegExp? includeRe;
        RegExp? excludeRe;
        // Fail closed: a filter we cannot compile must add NO
        // nodes. Ignoring it (the old behaviour) turned a
        // narrowed group into the whole pool — e.g. every
        // `(?i)…` filter, which Dart rejects untranslated —
        // and an uncompilable exclude-filter silently kept the
        // nodes it was meant to keep out. Explicitly listed
        // members stay; the filtered expansion adds nothing and
        // the group does not fall back to dynamic include-all.
        bool filterFailed = false;
        if (filter.isNotEmpty) {
          try {
            includeRe = compileClashFilterRegExp(filter);
          } catch (_) {
            filterFailed = true;
            _warn('策略组「$name」的 filter 正则无法解析，已放弃按过滤加入节点'
                '（不会变成全池）');
          }
        }
        if (excludeFilter.isNotEmpty) {
          try {
            excludeRe = compileClashFilterRegExp(excludeFilter);
          } catch (_) {
            filterFailed = true;
            _warn('策略组「$name」的 exclude-filter 正则无法解析，已放弃按过滤加入节点'
                '（不会变成全池）');
          }
        }
        final List<String> matched = filterFailed
            ? const <String>[]
            : <String>[
                for (final ProxyNode n in result.nodes)
                  if (n.isUsableExit &&
                      (includeRe == null || includeRe.hasMatch(n.name)) &&
                      (excludeRe == null || !excludeRe.hasMatch(n.name)))
                    n.id,
              ];
        filtered = filterFailed || includeRe != null || excludeRe != null;
        for (final String id in matched) {
          if (!nodeIds.contains(id)) nodeIds.add(id);
        }
        if (first == null && matched.isNotEmpty) first = matched.first;
      }

      final String groupType =
          (group['type'] ?? 'select').toString().toLowerCase();
      final SelectorType? selector = _clashSelector(groupType, name);
      if (selector == null) continue;
      final bool isRelay = groupType == 'relay';
      // Clash select default = first listed member (or an
      // explicit default-selected when the config carries one).
      String? selected;
      if (selector == SelectorType.manual) {
        final String explicit = (group['default-selected'] ?? '').toString();
        if (explicit.isNotEmpty) {
          final upper = explicit.toUpperCase();
          selected = upper == 'DIRECT'
              ? kDirectMemberId
              : (upper == 'REJECT' || upper == 'REJECT-DROP')
                  ? kRejectMemberId
                  : _nodesByName[explicit]?.first.id ?? first;
        } else {
          selected = first;
        }
      }
      String poolId = 'pool-${stableNodeId(name)}';
      if (isReservedBuiltinPoolId(poolId) ||
          pools.any((ExitPool p) => p.id == poolId)) {
        // Duplicate group name (or a hash landing on a
        // built-in id): keep both pools addressable under
        // distinct ids; name-based rule targets resolve to
        // the first group.
        int suffix = 2;
        while (pools.any((ExitPool p) => p.id == '$poolId-$suffix')) {
          suffix++;
        }
        poolId = '$poolId-$suffix';
      }
      // Pool names stay unique within the import: a second
      // group answering to the same name gets a suffix, so
      // the applied profile never holds two pools one name
      // refers to (rules still target the first by name).
      String poolName = name;
      if (pools.any((ExitPool p) =>
          normalizedPoolName(p.name) == normalizedPoolName(poolName))) {
        _warn('策略组「$name」重名，已保留两组，后一组改名为「$name 2」起，规则目标指向第一组');
        int suffix = 2;
        while (pools.any((ExitPool p) =>
            normalizedPoolName(p.name) ==
            normalizedPoolName('$name $suffix'))) {
          suffix++;
        }
        poolName = '$name $suffix';
      }
      pools.add(
        ExitPool(
          id: poolId,
          name: poolName,
          nodeIds: nodeIds,
          chainNodeIds: isRelay ? List<String>.of(nodeIds) : const <String>[],
          // Unfiltered include-all stays dynamic so subscription
          // updates refresh membership; a filtered snapshot is
          // explicit ids (the filter already ran).
          includeAll: includeAll && !filtered && nodeIds.isEmpty
              ? true
              : (includeAll && !filtered && members.isEmpty),
          includeDirect: expanded.$2,
          includeReject: expanded.$3,
          selectorType: selector,
          selectedNodeId: selected,
          sourceSubscriptionId: sourceSubscriptionId,
          urltestUrl: _groupProbeUrl(group),
        ),
      );
      _poolIdByName.putIfAbsent(name, () => poolId);
      _selectorByPoolId[poolId] = selector;
    }
  }

  void _buildSingBoxPools(List<Map<String, dynamic>> groups) {
    final Map<String, Map<String, dynamic>> groupByName =
        <String, Map<String, dynamic>>{
      for (final Map<String, dynamic> g in groups)
        if ((g['tag'] ?? '').toString().isNotEmpty)
          (g['tag'] ?? '').toString(): g,
    };

    (List<String>, bool, bool, String?) expand(
      List<dynamic> members,
      Set<String> visiting,
      String owner,
    ) {
      final List<String> ids = <String>[];
      bool hasDirect = false;
      bool hasReject = false;
      String? first;
      for (final Object? raw in members) {
        final String member = raw.toString();
        final String upper = member.toUpperCase();
        if (upper == 'DIRECT') {
          hasDirect = true;
          first ??= kDirectMemberId;
          continue;
        }
        if (upper == 'REJECT' || upper == 'BLOCK') {
          hasReject = true;
          first ??= kRejectMemberId;
          continue;
        }
        final List<ProxyNode>? named = _nodesByName[member];
        if (named != null) {
          for (final ProxyNode node in named) {
            if (!ids.contains(node.id)) ids.add(node.id);
            first ??= node.id;
          }
          continue;
        }
        final Map<String, dynamic>? nested = groupByName[member];
        if (nested != null) {
          if (!visiting.add(member)) {
            _warn('出口组「$owner」存在循环引用 $member，已跳过');
            continue;
          }
          final List<dynamic> nestedMembers = nested['outbounds'] is List
              ? nested['outbounds'] as List
              : const [];
          final sub = expand(nestedMembers, visiting, owner);
          for (final String id in sub.$1) {
            if (!ids.contains(id)) ids.add(id);
          }
          hasDirect = hasDirect || sub.$2;
          hasReject = hasReject || sub.$3;
          first ??= sub.$4;
          visiting.remove(member);
          continue;
        }
        _warn('出口组「$owner」成员「$member」未找到对应节点，已忽略');
      }
      return (ids, hasDirect, hasReject, first);
    }

    for (final group in groups) {
      final name = (group['tag'] ?? '').toString();
      if (name.isEmpty) continue;
      final members =
          group['outbounds'] is List ? group['outbounds'] as List : const [];
      final expanded = expand(members, <String>{name}, name);
      final List<String> nodeIds = expanded.$1;
      final bool hasDirect = expanded.$2;
      final bool hasReject = expanded.$3;
      final String? first = expanded.$4;
      final SelectorType selector =
          (group['type'] ?? '').toString() == 'selector'
              ? SelectorType.manual
              : SelectorType.auto;
      String? selected;
      if (selector == SelectorType.manual) {
        final String def = (group['default'] ?? '').toString();
        selected = def.isEmpty
            ? first
            : (_nodesByName[def]?.first.id ??
                (def.toUpperCase() == 'DIRECT'
                    ? kDirectMemberId
                    : (def.toUpperCase() == 'REJECT' ||
                            def.toUpperCase() == 'BLOCK'
                        ? kRejectMemberId
                        : first)));
      }
      String poolId = 'pool-${stableNodeId(name)}';
      if (isReservedBuiltinPoolId(poolId) ||
          pools.any((ExitPool p) => p.id == poolId)) {
        int suffix = 2;
        while (pools.any((ExitPool p) => p.id == '$poolId-$suffix')) {
          suffix++;
        }
        poolId = '$poolId-$suffix';
      }
      String poolName = name;
      if (pools.any((ExitPool p) =>
          normalizedPoolName(p.name) == normalizedPoolName(poolName))) {
        _warn('出口组「$name」重名，已保留两组，后一组改名为「$name 2」起，规则目标指向第一组');
        int suffix = 2;
        while (pools.any((ExitPool p) =>
            normalizedPoolName(p.name) ==
            normalizedPoolName('$name $suffix'))) {
          suffix++;
        }
        poolName = '$name $suffix';
      }
      pools.add(
        ExitPool(
          id: poolId,
          name: poolName,
          nodeIds: nodeIds,
          // An empty/unknown-member group stays empty (rules
          // targeting it are skipped with a warning); inventing
          // include-all membership would reroute traffic to
          // nodes the provider never put in this group.
          includeAll: false,
          includeDirect: hasDirect,
          includeReject: hasReject,
          selectorType: selector,
          selectedNodeId: selected,
          sourceSubscriptionId: sourceSubscriptionId,
          urltestUrl: _groupProbeUrl(group),
        ),
      );
      _poolIdByName.putIfAbsent(name, () => poolId);
      _selectorByPoolId[poolId] = selector;
    }
  }

  /// Resolves a rule target to (action, poolId), or null when
  /// it cannot be mapped faithfully — the caller then skips
  /// the rule with this warning. Never downgrades an unknown
  /// target to direct: that would silently leak traffic the
  /// provider meant to proxy (or block). Creates a pool when
  /// the target is a node name (all same-name nodes join).
  (FlowAction, String?)? _resolveTarget(String target) {
    final String trimmed = target.trim();
    final upper = trimmed.toUpperCase();
    if (upper == 'DIRECT') return (const FlowAction.direct(), null);
    if (upper == 'REJECT') return (const FlowAction.reject(), null);
    if (upper == 'REJECT-DROP') {
      return (const FlowAction.reject(method: 'drop'), null);
    }
    final poolId = _poolIdByName[trimmed];
    if (poolId != null) {
      final ExitPool pool = pools.firstWhere((ExitPool p) => p.id == poolId);
      if (pool.nodeIds.isEmpty &&
          !pool.includeAll &&
          !pool.includeDirect &&
          !pool.includeReject &&
          !pool.hasDynamicMembership) {
        _warn('规则目标「$trimmed」是空策略组（无可用成员），相关规则已跳过');
        return null;
      }
      return (const FlowAction.route(), poolId);
    }
    final List<ProxyNode>? named = _nodesByName[trimmed];
    if (named != null && named.isNotEmpty) {
      final String singleId = 'pool-node-${named.first.id}';
      if (!pools.any((ExitPool p) => p.id == singleId)) {
        String singleName = named.first.name;
        if (pools.any((ExitPool p) =>
            normalizedPoolName(p.name) == normalizedPoolName(singleName))) {
          int suffix = 2;
          while (pools.any((ExitPool p) =>
              normalizedPoolName(p.name) ==
              normalizedPoolName('${named.first.name} $suffix'))) {
            suffix++;
          }
          singleName = '${named.first.name} $suffix';
        }
        pools.add(
          ExitPool(
            id: singleId,
            name: singleName,
            nodeIds: <String>[for (final ProxyNode n in named) n.id],
            selectorType: SelectorType.manual,
            selectedNodeId: named.first.id,
            sourceSubscriptionId: sourceSubscriptionId,
          ),
        );
        _selectorByPoolId[singleId] = SelectorType.manual;
      }
      return (const FlowAction.route(), singleId);
    }
    _warn('规则目标「$trimmed」未找到对应策略组/节点，相关规则已跳过（未降级为直连）');
    return null;
  }

  /// Null when the target cannot be mapped (see [_resolveTarget])
  /// or is PASS (mihomo: fall through to the next rule — no
  /// policy is exactly that behaviour).
  FlowPolicy? _policy(
    int index,
    String name,
    FlowClass flowClass,
    String target,
  ) {
    if (target.trim().toUpperCase() == 'PASS') return null;
    final resolved = _resolveTarget(target);
    if (resolved == null) return null;
    return FlowPolicy(
      id: _stablePolicyId(flowClass, resolved.$1, resolved.$2),
      name: name,
      flowClass: flowClass,
      action: resolved.$1,
      poolId: resolved.$2,
      selectorType: resolved.$2 == null
          ? SelectorType.auto
          : (_selectorByPoolId[resolved.$2] ?? SelectorType.auto),
      sourceSubscriptionId: sourceSubscriptionId,
    );
  }

  RuleSetRef _ensureGeosite(String category) {
    final tag = 'geosite-$category';
    return _ruleSets.putIfAbsent(
      tag,
      () => RuleSetRef(tag: tag, url: geositeUrl(category)),
    );
  }

  RuleSetRef _ensureGeoip(String country) {
    final tag = 'geoip-$country';
    return _ruleSets.putIfAbsent(
      tag,
      () => RuleSetRef(tag: tag, url: geoipUrl(country)),
    );
  }

  // -- Clash rules --------------------------------------------------------------

  /// Splits a Clash rule on top-level commas (logical rules nest
  /// sub-rules in parentheses, which contain commas).
  List<String> _splitRule(String raw) {
    final List<String> parts = <String>[];
    int depth = 0;
    int start = 0;
    for (int i = 0; i < raw.length; i++) {
      final String ch = raw[i];
      if (ch == '(') depth++;
      if (ch == ')') depth--;
      if (ch == ',' && depth == 0) {
        parts.add(raw.substring(start, i).trim());
        start = i + 1;
      }
    }
    parts.add(raw.substring(start).trim());
    return parts;
  }

  /// Sub-rules of a logical rule body: `((A,x),(B,y))` -> [A,x ; B,y]
  /// as raw strings.
  List<String> _logicalSubRules(String body) {
    String inner = body.trim();
    if (inner.startsWith('(') && inner.endsWith(')')) {
      inner = inner.substring(1, inner.length - 1).trim();
    }
    final List<String> subs = <String>[];
    int depth = 0;
    int start = -1;
    for (int i = 0; i < inner.length; i++) {
      final String ch = inner[i];
      if (ch == '(') {
        if (depth == 0) start = i + 1;
        depth++;
      } else if (ch == ')') {
        depth--;
        if (depth == 0 && start >= 0) {
          subs.add(inner.substring(start, i).trim());
          start = -1;
        }
      }
    }
    return subs;
  }

  /// Merges condition fragments for AND. Faithfulness rules:
  ///  - a field appearing twice must intersect (exact values,
  ///    nested suffixes/CIDRs/port ranges); an empty
  ///    intersection is unsatisfiable -> null (skip + warn),
  ///    never an emptied field (that would broaden the class);
  ///  - fields whose list semantics are OR (keywords, regexes,
  ///    rule-sets) cannot express "both" unless one value
  ///    implies the other -> otherwise null;
  ///  - inverted fragments and private-IP conflicts -> null.
  FlowClass? _mergeAnd(List<FlowClass> parts, String id, String name) {
    FlowClass merged = FlowClass(id: id, name: name, logic: FlowLogic.and);
    for (final FlowClass part in parts) {
      if (part.invert) return null;
      if (merged.ipIsPrivate != null &&
          part.ipIsPrivate != null &&
          merged.ipIsPrivate != part.ipIsPrivate) {
        return null;
      }
      // Exact-value fields: intersect, empty means unsatisfiable.
      List<String>? narrow(List<String> cur, List<String> next) {
        if (cur.isEmpty) return next;
        if (next.isEmpty) return cur;
        final List<String> kept = cur.where(next.contains).toList();
        return kept.isEmpty ? null : kept;
      }

      List<int>? narrowInt(List<int> cur, List<int> next) {
        if (cur.isEmpty) return next;
        if (next.isEmpty) return cur;
        final List<int> kept = cur.where(next.contains).toList();
        return kept.isEmpty ? null : kept;
      }

      // Suffixes: keep those nested under the other set.
      List<String>? suffixes = merged.domainSuffixes;
      if (part.domainSuffixes.isNotEmpty) {
        if (suffixes.isEmpty) {
          suffixes = part.domainSuffixes;
        } else {
          final List<String> kept = <String>[
            for (final String s in suffixes)
              for (final String t in part.domainSuffixes)
                if (s == t || s.endsWith('.$t'))
                  s
                else if (t.endsWith('.$s'))
                  t,
          ];
          if (kept.isEmpty) return null;
          suffixes = kept.toSet().toList();
        }
      }
      // CIDRs: nested blocks keep the narrower, disjoint -> null.
      List<String>? cidrs = merged.ipCidrs;
      if (part.ipCidrs.isNotEmpty) {
        if (cidrs.isEmpty) {
          cidrs = part.ipCidrs;
        } else {
          final List<String> kept = <String>[];
          for (final String a in cidrs) {
            for (final String b in part.ipCidrs) {
              final String? narrower = _narrowerCidr(a, b);
              if (narrower != null) kept.add(narrower);
            }
          }
          if (kept.isEmpty) return null;
          cidrs = kept.toSet().toList();
        }
      }
      // Keywords: containing the longer implies the shorter.
      List<String>? keywords = merged.domainKeywords;
      if (part.domainKeywords.isNotEmpty) {
        if (keywords.isEmpty) {
          keywords = part.domainKeywords;
        } else {
          final List<String> kept = <String>[];
          for (final String a in keywords) {
            for (final String b in part.domainKeywords) {
              if (a.contains(b)) {
                kept.add(a);
              } else if (b.contains(a)) {
                kept.add(b);
              }
            }
          }
          if (kept.isEmpty) return null;
          keywords = kept.toSet().toList();
        }
      }
      // Regexes / rule-sets: only identical values can AND.
      List<String>? regexes = merged.domainRegexes;
      if (part.domainRegexes.isNotEmpty) {
        if (regexes.isEmpty) {
          regexes = part.domainRegexes;
        } else {
          final List<String> kept =
              regexes.where(part.domainRegexes.contains).toList();
          if (kept.isEmpty ||
              kept.length != regexes.length ||
              kept.length != part.domainRegexes.length) {
            return null;
          }
          regexes = kept;
        }
      }
      List<String>? ruleSets = merged.ruleSetTags;
      if (part.ruleSetTags.isNotEmpty) {
        if (ruleSets.isEmpty) {
          ruleSets = part.ruleSetTags;
        } else {
          final List<String> kept =
              ruleSets.where(part.ruleSetTags.contains).toList();
          if (kept.isEmpty ||
              kept.length != ruleSets.length ||
              kept.length != part.ruleSetTags.length) {
            return null;
          }
          ruleSets = kept;
        }
      }
      // Port ranges: pairwise overlap.
      List<String>? ranges = merged.portRanges;
      if (part.portRanges.isNotEmpty) {
        if (ranges.isEmpty) {
          ranges = part.portRanges;
        } else {
          final List<String> kept = <String>[];
          for (final String a in ranges) {
            for (final String b in part.portRanges) {
              final String? overlap = _overlapPortRange(a, b);
              if (overlap != null) kept.add(overlap);
            }
          }
          if (kept.isEmpty) return null;
          ranges = kept.toSet().toList();
        }
      }
      final List<String>? domains = narrow(merged.domains, part.domains);
      final List<int>? ports = narrowInt(merged.ports, part.ports);
      final List<String>? networks = narrow(merged.networks, part.networks);
      final List<String>? processNames =
          narrow(merged.processNames, part.processNames);
      final List<String>? processPaths =
          narrow(merged.processPaths, part.processPaths);
      final List<String>? packageNames =
          narrow(merged.packageNames, part.packageNames);
      final List<String>? protocols = narrow(merged.protocols, part.protocols);
      final List<String>? wifiSsids = narrow(merged.wifiSsids, part.wifiSsids);
      final List<String>? sourceIpCidrs =
          narrow(merged.sourceIpCidrs, part.sourceIpCidrs);
      final List<int>? sourcePorts =
          narrowInt(merged.sourcePorts, part.sourcePorts);
      if (domains == null ||
          ports == null ||
          networks == null ||
          processNames == null ||
          processPaths == null ||
          packageNames == null ||
          protocols == null ||
          wifiSsids == null ||
          sourceIpCidrs == null ||
          sourcePorts == null) {
        return null;
      }
      merged = FlowClass(
        id: id,
        name: name,
        domains: domains,
        domainSuffixes: suffixes,
        domainKeywords: keywords,
        domainRegexes: regexes,
        ipCidrs: cidrs,
        ports: ports,
        portRanges: ranges,
        processNames: processNames,
        processPaths: processPaths,
        packageNames: packageNames,
        protocols: protocols,
        networks: networks,
        ruleSetTags: ruleSets,
        wifiSsids: wifiSsids,
        sourceIpCidrs: sourceIpCidrs,
        sourcePorts: sourcePorts,
        ipIsPrivate: merged.ipIsPrivate ?? part.ipIsPrivate,
        logic: FlowLogic.and,
      );
    }
    return merged;
  }

  /// The narrower of two CIDRs when one contains the other,
  /// else null (disjoint, or unparseable).
  String? _narrowerCidr(String a, String b) {
    (List<int>, int)? parse(String cidr) {
      final List<String> parts = cidr.trim().split('/');
      final List<int>? addr = _parseIpBytes(parts.first);
      if (addr == null) return null;
      final int bits = addr.length * 8;
      final int prefix =
          parts.length > 1 ? (int.tryParse(parts[1]) ?? -1) : bits;
      if (prefix < 0 || prefix > bits) return null;
      return (addr, prefix);
    }

    final (List<int>, int)? pa = parse(a);
    final (List<int>, int)? pb = parse(b);
    if (pa == null || pb == null || pa.$1.length != pb.$1.length) {
      return null;
    }
    bool contains((List<int>, int) outer, (List<int>, int) inner) {
      if (outer.$2 > inner.$2) return false;
      for (int i = 0; i < outer.$2; i++) {
        final int mask = 0x80 >> (i % 8);
        if ((outer.$1[i ~/ 8] & mask) != (inner.$1[i ~/ 8] & mask)) {
          return false;
        }
      }
      return true;
    }

    if (contains(pa, pb)) return b;
    if (contains(pb, pa)) return a;
    return null;
  }

  List<int>? _parseIpBytes(String ip) {
    final String text = ip.trim().toLowerCase();
    if (!text.contains(':')) {
      final List<String> parts = text.split('.');
      if (parts.length != 4) return null;
      final List<int> out = <int>[];
      for (final String part in parts) {
        final int? v = int.tryParse(part);
        if (v == null || v < 0 || v > 255) return null;
        out.add(v);
      }
      return out;
    }
    final List<String> halves = text.split('::');
    if (halves.length > 2) return null;
    List<int>? groups(String part) {
      if (part.isEmpty) return const <int>[];
      final List<int> out = <int>[];
      for (final String g in part.split(':')) {
        final int? v = int.tryParse(g, radix: 16);
        if (v == null || v < 0 || v > 0xffff) return null;
        out.add(v >> 8);
        out.add(v & 0xff);
      }
      return out;
    }

    final List<int>? head = groups(halves[0]);
    final List<int>? rest =
        halves.length == 2 ? groups(halves[1]) : const <int>[];
    if (head == null || rest == null) return null;
    final int known = head.length + rest.length;
    if (halves.length == 1 && known != 16) return null;
    if (known > 16) return null;
    return <int>[...head, ...List<int>.filled(16 - known, 0), ...rest];
  }

  /// Overlap of two `lo:hi` port ranges, or null when disjoint.
  String? _overlapPortRange(String a, String b) {
    (int, int)? parse(String range) {
      final List<String> parts = range.split(':');
      if (parts.length != 2) return null;
      final int lo = parts[0].isEmpty ? 0 : (int.tryParse(parts[0]) ?? -1);
      final int hi = parts[1].isEmpty ? 65535 : (int.tryParse(parts[1]) ?? -1);
      if (lo < 0 || hi < lo) return null;
      return (lo, hi);
    }

    final (int, int)? pa = parse(a);
    final (int, int)? pb = parse(b);
    if (pa == null || pb == null) return null;
    final int lo = pa.$1 > pb.$1 ? pa.$1 : pb.$1;
    final int hi = pa.$2 < pb.$2 ? pa.$2 : pb.$2;
    if (hi < lo) return null;
    return '$lo:$hi';
  }

  /// Parses one Clash rule condition (type,value) into a class.
  /// Returns null (with a warning) when unmappable.
  _RuleCondition? _clashCondition(
    String type,
    String value,
    String classId,
    String rawRule,
    RoutingData data,
  ) {
    FlowClass cls({
      List<String>? domains,
      List<String>? domainSuffixes,
      List<String>? domainKeywords,
      List<String>? domainRegexes,
      List<String>? ipCidrs,
      List<int>? ports,
      List<String>? portRanges,
      List<String>? processNames,
      List<String>? processPaths,
      List<String>? packageNames,
      List<String>? protocols,
      List<String>? networks,
      List<String>? ruleSetTags,
      List<String>? sourceIpCidrs,
      List<int>? sourcePorts,
      bool? ipIsPrivate,
    }) =>
        FlowClass(
          id: classId,
          name: rawRule,
          domains: domains,
          domainSuffixes: domainSuffixes,
          domainKeywords: domainKeywords,
          domainRegexes: domainRegexes,
          ipCidrs: ipCidrs,
          ports: ports,
          portRanges: portRanges,
          processNames: processNames,
          processPaths: processPaths,
          packageNames: packageNames,
          protocols: protocols,
          networks: networks,
          ruleSetTags: ruleSetTags,
          sourceIpCidrs: sourceIpCidrs,
          sourcePorts: sourcePorts,
          ipIsPrivate: ipIsPrivate,
        );

    (List<int>, List<String>) parsePorts(String raw) {
      final List<int> ports = <int>[];
      final List<String> ranges = <String>[];
      for (final String piece in raw.split('/')) {
        final String v = piece.trim();
        if (v.contains('-')) {
          final List<String> ends = v.split('-');
          if (ends.length == 2) ranges.add('${ends[0]}:${ends[1]}');
        } else {
          final int? port = int.tryParse(v);
          if (port != null) ports.add(port);
        }
      }
      return (ports, ranges);
    }

    switch (type) {
      case 'DOMAIN':
        return _RuleCondition(cls(domains: [value.toLowerCase()]));
      case 'DOMAIN-SUFFIX':
        return _RuleCondition(cls(domainSuffixes: [
          value.toLowerCase().replaceFirst(RegExp(r'^\.'), '')
        ]));
      case 'DOMAIN-KEYWORD':
        return _RuleCondition(cls(domainKeywords: [value.toLowerCase()]));
      case 'DOMAIN-REGEX':
        return _RuleCondition(cls(domainRegexes: [value]));
      case 'DOMAIN-WILDCARD':
        final String v = value.toLowerCase();
        if (v.startsWith('*.')) {
          return _RuleCondition(cls(domainSuffixes: [v.substring(2)]));
        }
        if (!v.contains('*')) return _RuleCondition(cls(domains: [v]));
        final String regex = '^${RegExp.escape(v).replaceAll(r'\*', '.*')}\$';
        return _RuleCondition(cls(domainRegexes: [regex]));
      case 'IP-CIDR':
      case 'IP-CIDR6':
        return _RuleCondition(cls(ipCidrs: [value]));
      case 'SRC-IP-CIDR':
        return _RuleCondition(cls(sourceIpCidrs: [value]));
      case 'GEOIP':
        final code = value.toLowerCase();
        if (code == 'private' || code == 'lan') {
          return _RuleCondition(cls(ipIsPrivate: true));
        }
        return _RuleCondition(cls(ruleSetTags: [_ensureGeoip(code).tag]));
      case 'GEOSITE':
        return _RuleCondition(
            cls(ruleSetTags: [_ensureGeosite(value.toLowerCase()).tag]));
      case 'PROCESS-NAME':
        return _RuleCondition(cls(processNames: [value]));
      case 'PROCESS-PATH':
        return _RuleCondition(cls(processPaths: [value]));
      case 'PROCESS-PATH-REGEX':
        _warn('规则类型 PROCESS-PATH-REGEX 暂不支持映射，已跳过');
        return null;
      case 'DST-PORT':
        final (ports, ranges) = parsePorts(value);
        if (ports.isEmpty && ranges.isEmpty) break;
        return _RuleCondition(cls(ports: ports, portRanges: ranges));
      case 'SRC-PORT':
        final (ports, ranges) = parsePorts(value);
        if (ranges.isNotEmpty) {
          _warn('SRC-PORT 范围 $value 暂不支持映射，已跳过');
          return null;
        }
        if (ports.isEmpty) break;
        return _RuleCondition(cls(sourcePorts: ports));
      case 'NETWORK':
        return _RuleCondition(cls(networks: [value.toLowerCase()]));
      case 'RULE-SET':
        return _ruleSetCondition(value, classId, rawRule, data);
      default:
        _warn('规则类型 $type 暂不支持映射（$rawRule），已跳过');
        return null;
    }
    _warn('规则「$rawRule」格式无法识别，已跳过');
    return null;
  }

  _RuleCondition? _ruleSetCondition(
    String name,
    String classId,
    String rawRule,
    RoutingData data,
  ) {
    final Map<String, dynamic>? provider = data.clashRuleProviders[name];
    if (provider == null) {
      _warn('RULE-SET「$name」在 rule-providers 里找不到，已跳过该规则');
      return null;
    }
    final String behavior =
        (provider['behavior'] ?? 'classical').toString().toLowerCase();
    // Inline payload: conditions are right here, fold them into
    // the class instead of inventing a downloadable set.
    final Object? payload = provider['payload'];
    if (payload is List && payload.isNotEmpty) {
      FlowClass? merged;
      for (final Object? entry in payload) {
        final String line = entry.toString().trim();
        if (line.isEmpty) continue;
        final _RuleCondition? cond = switch (behavior) {
          'domain' => _RuleCondition(FlowClass(
              id: classId,
              name: rawRule,
              domains: line.startsWith('+.') ? const [] : [line.toLowerCase()],
              domainSuffixes: line.startsWith('+.')
                  ? [line.substring(2).toLowerCase()]
                  : const [],
            )),
          'ipcidr' => _RuleCondition(
              FlowClass(id: classId, name: rawRule, ipCidrs: [line])),
          _ => () {
              final List<String> parts = _splitRule(line);
              if (parts.length < 2) return null;
              return _clashCondition(
                parts[0].toUpperCase(),
                parts[1],
                classId,
                rawRule,
                data,
              );
            }(),
        };
        if (cond == null) continue;
        merged = merged == null
            ? cond.flowClass
            : mergeFlowClassesOr(merged, cond.flowClass, name: rawRule);
      }
      if (merged != null) return _RuleCondition(merged);
      _warn('RULE-SET「$name」inline payload 无可映射条目，已跳过');
      return null;
    }

    final String url = (provider['url'] ?? '').toString();
    final String format = (provider['format'] ?? '').toString().toLowerCase();
    if (url.isEmpty) {
      _warn('RULE-SET「$name」没有 URL 也没有 inline payload，已跳过');
      return null;
    }
    if (format == 'mrs' || url.toLowerCase().endsWith('.mrs')) {
      _warn('RULE-SET「$name」是 mihomo .mrs 格式，sing-box 无法使用，已跳过');
      return null;
    }
    // .srs binary, sing-box source JSON, and Clash YAML/text
    // lists (converted to source JSON by the ruleset updater on
    // download, like user-added custom sets).
    final bool binary = format == 'srs' || url.toLowerCase().endsWith('.srs');
    final String tag = 'provider-$name';
    _ruleSets.putIfAbsent(
      tag,
      () => sanitizeImportedRulesetRef(RuleSetRef(
        tag: tag,
        url: url,
        format: binary ? 'binary' : 'source',
        sourceId: 'custom-single',
        displayName: name,
      )),
    );
    return _RuleCondition(
        FlowClass(id: classId, name: rawRule, ruleSetTags: [tag]));
  }

  (List<FlowPolicy>, String?, bool) _mapClashRules(RoutingData data) {
    final policies = <FlowPolicy>[];
    String? finalPoolId;
    var finalDirect = false;
    final int total = data.clashRules.length;
    // Exact duplicate conditions are unreachable after the first
    // occurrence (first match wins), whatever the later target.
    final Set<String> seenConditions = <String>{};

    for (int i = 0; i < total; i++) {
      if (i % 500 == 499) {
        onProgress?.call(0.7 + 0.25 * (i + 1) / total, '映射规则 ${i + 1}/$total');
      }
      final String rawRule = data.clashRules[i].trim();
      if (rawRule.isEmpty) continue;
      final List<String> parts = _splitRule(rawRule);
      if (parts.isEmpty) continue;
      final String type = parts[0].toUpperCase();
      final int index = i + 1;
      // Content-derived, not positional: see _stablePolicyId.
      final String classId = _dedupeStableId(
        'imported-class-'
        '${sha256.convert(utf8.encode(rawRule)).toString().substring(0, 16)}',
      );

      if (type == 'MATCH' || type == 'FINAL') {
        // MATCH is terminal in Clash semantics: rules after it
        // are unreachable in the source and must not become
        // reachable policies here.
        final int trailing = data.clashRules
            .skip(i + 1)
            .where((String r) => r.trim().isNotEmpty)
            .length;
        if (parts.length < 2 || parts[1].trim().isEmpty) {
          _warn('MATCH 规则缺少目标，已跳过（未按直连处理）');
        } else {
          final String target = parts[1];
          if (target.trim().toUpperCase() != 'PASS') {
            final resolved = _resolveTarget(target);
            if (resolved == null) {
              // Warning already recorded; final stays unset
              // rather than downgrading to direct.
            } else if (resolved.$1.type == FlowActionType.direct) {
              finalDirect = true;
              finalPoolId = null;
            } else if (resolved.$1.type == FlowActionType.reject) {
              // MATCH,REJECT(-DROP): reject-all final via a
              // catch-all policy, method preserved.
              final FlowClass matchClass =
                  FlowClass(id: classId, name: rawRule);
              policies.add(FlowPolicy(
                id: _stablePolicyId(matchClass, resolved.$1, null),
                name: rawRule,
                flowClass: matchClass,
                action: resolved.$1,
                sourceSubscriptionId: sourceSubscriptionId,
              ));
            } else {
              finalPoolId = resolved.$2;
              finalDirect = false;
            }
          }
        }
        if (trailing > 0) {
          _warn('MATCH 之后的 $trailing 条规则在原配置中不可达，已忽略');
        }
        break;
      }

      if (type == 'AND' || type == 'OR' || type == 'NOT') {
        if (parts.length < 3) {
          _warn('逻辑规则「$rawRule」格式无法识别，已跳过');
          continue;
        }
        // Trailing options (no-resolve) may follow the target.
        final bool noResolve = parts.last.trim().toLowerCase() == 'no-resolve';
        final String target = noResolve ? parts[parts.length - 2] : parts.last;
        final String body = parts
            .sublist(1, noResolve ? parts.length - 2 : parts.length - 1)
            .join(',');
        final List<FlowClass> subs = <FlowClass>[];
        bool ok = true;
        for (final String sub in _logicalSubRules(body)) {
          final List<String> subParts = _splitRule(sub);
          if (subParts.length < 2) {
            ok = false;
            break;
          }
          final _RuleCondition? cond = _clashCondition(
            subParts[0].toUpperCase(),
            subParts[1],
            classId,
            rawRule,
            data,
          );
          if (cond == null) {
            ok = false;
            break;
          }
          subs.add(cond.flowClass);
        }
        if (!ok || subs.isEmpty) {
          _warn('逻辑规则「$rawRule」含不支持的子规则，已跳过');
          continue;
        }
        if (noResolve) _warnNoResolve(rawRule);
        FlowClass? flowClass;
        if (type == 'OR') {
          // OR of private/non-private cannot live in one class.
          final Set<bool> privates = <bool>{
            for (final FlowClass s in subs)
              if (s.ipIsPrivate != null) s.ipIsPrivate!,
          };
          if (privates.length > 1) {
            _warn('逻辑规则「$rawRule」含私有/非私有 IP 的或条件，无法表示，已跳过');
            continue;
          }
          flowClass = subs.reduce(
            (a, b) => mergeFlowClassesOr(a, b, name: rawRule),
          );
        } else if (type == 'AND') {
          flowClass = _mergeAnd(subs, classId, rawRule);
        } else {
          // NOT inverts exactly one condition; NOT of several
          // sub-rules is ambiguous across implementations.
          if (subs.length != 1) {
            _warn('逻辑规则「$rawRule」的 NOT 含多个子规则，无法忠实映射，已跳过');
            continue;
          }
          flowClass = subs.single.copyWith(invert: true, logic: FlowLogic.and);
        }
        if (flowClass == null) {
          _warn('逻辑规则「$rawRule」条件无法忠实表示，已跳过');
          continue;
        }
        final FlowPolicy? policy = _policy(index, rawRule, flowClass, target);
        if (policy != null) policies.add(policy);
        continue;
      }

      if (parts.length < 3) {
        _warn('规则「$rawRule」格式无法识别，已跳过');
        continue;
      }
      final String value = parts[1];
      final String target = parts[2];
      final List<String> options = parts.skip(3).toList();
      if (options.any((String o) => o.trim().toLowerCase() == 'no-resolve') &&
          (type.startsWith('GEOIP') ||
              type.startsWith('IP-CIDR') ||
              type == 'RULE-SET')) {
        _warnNoResolve(rawRule);
      }
      final String conditionKey = '$type,$value';
      if (!seenConditions.add(conditionKey)) continue;
      final _RuleCondition? cond =
          _clashCondition(type, value, classId, rawRule, data);
      if (cond == null) continue;
      final FlowPolicy? policy =
          _policy(index, rawRule, cond.flowClass, target);
      if (policy != null) policies.add(policy);
    }
    // Aggregate consecutive same-target runs: 9k grouped rules
    // become a handful of policies (order-preserving).
    return (compactConsecutivePolicies(policies), finalPoolId, finalDirect);
  }

  void _warnNoResolve(String rawRule) {
    _warn(
      '规则「$rawRule」带 no-resolve：sing-box 无完全对应语义，'
      '已按普通 IP 规则映射，域名流量可能多一次解析判定',
    );
  }

  // -- sing-box route -----------------------------------------------------------

  (List<FlowPolicy>, String?, bool) _mapSingBoxRoute(RoutingData data) {
    final policies = <FlowPolicy>[];
    // clash_mode 是外部 Clash 模式门控，SkyLane 无此模式：
    // 带真实匹配条件的规则忽略该字段、保留规则，全部规则
    // 处理完只提示一次。但仅含 clash_mode 的 direct/global
    // 规则是模式门控本身（模板里通常排在真实规则之前）：
    // 忽略字段会把它变成无条件兜底，截断后面全部规则，
    // 必须整条跳过、不作兜底。clash_mode 含 rule 的无条件
    // 规则在规则模式下本就是兜底，照常保留。
    // 同类字段（inbound / auth_user / query_type /
    // network_type / wifi_bssid / *_regex / source_geoip
    // 等）真实收窄流量，丢弃会扩大命中，仍整条跳过。
    var clashModeIgnored = 0;
    var clashModeGatesSkipped = 0;
    final route = data.singBoxRoute ?? const <String, dynamic>{};

    final rawRuleSets = route['rule_set'];
    if (rawRuleSets is List) {
      for (final raw in rawRuleSets.whereType<Map>()) {
        final rs = _plainMap(raw);
        final tag = (rs['tag'] ?? '').toString();
        if (tag.isEmpty) continue;
        // A sing-box import may carry a local `path` from the
        // exporting install; sanitize drops it (and any cache
        // metadata) so the set re-downloads into our cache dir.
        _ruleSets[tag] = sanitizeImportedRulesetRef(RuleSetRef(
          tag: tag,
          url: (rs['url'] ?? '').toString().isEmpty
              ? null
              : rs['url'].toString(),
          path: (rs['path'] ?? '').toString().isEmpty
              ? null
              : rs['path'].toString(),
          format: (rs['format'] ?? 'binary').toString(),
        ));
      }
    }

    FlowClass? classOf(Map<String, dynamic> rule, int index) {
      final Object? clashMode = rule['clash_mode'];
      if (clashMode != null &&
          clashMode != '' &&
          !(clashMode is List && clashMode.isEmpty)) {
        clashModeIgnored++;
      }
      List<String> strings(Object? v) {
        if (v is List) return v.map((e) => e.toString()).toList();
        if (v is String && v.isNotEmpty) return [v];
        return const [];
      }

      List<int> ints(Object? v) {
        if (v is List) {
          return v
              .map((e) => e is num ? e.toInt() : int.tryParse('$e') ?? 0)
              .where((e) => e > 0)
              .toList();
        }
        if (v is num) return [v.toInt()];
        return const [];
      }

      if ((rule['type'] ?? '').toString() == 'logical') {
        final String mode = (rule['mode'] ?? 'and').toString().toLowerCase();
        if (mode != 'and' && mode != 'or') {
          _warn('sing-box 规则 $index 逻辑模式「$mode」不支持，已跳过');
          return null;
        }
        final List<FlowClass> subs = <FlowClass>[];
        final Object? subRules = rule['rules'];
        if (subRules is List) {
          for (final Map<dynamic, dynamic> raw in subRules.whereType<Map>()) {
            final FlowClass? sub = classOf(_plainMap(raw), index);
            if (sub == null) return null;
            subs.add(sub);
          }
        }
        if (subs.isEmpty) return null;
        FlowClass? merged;
        if (mode == 'or') {
          final Set<bool> privates = <bool>{
            for (final FlowClass s in subs)
              if (s.ipIsPrivate != null) s.ipIsPrivate!,
          };
          if (privates.length > 1) return null;
          merged = subs.reduce(
            (a, b) => mergeFlowClassesOr(a, b, name: '规则 $index'),
          );
        } else {
          merged = _mergeAnd(subs, 'imported-class-$index', '规则 $index');
        }
        if (merged == null) return null;
        return rule['invert'] == true
            ? merged.copyWith(invert: true, logic: FlowLogic.and)
            : merged;
      }

      // Any matcher field we do not model (query_type,
      // source_geoip, auth_user, network_type, ...) makes the
      // rule unfaithful if dropped: skip it with a warning
      // instead of matching more traffic than the source rule.
      // Sole exception: clash_mode (see above) is ignored and
      // the rule is kept.
      const Set<String> knownFields = <String>{
        'type',
        'mode',
        'rules',
        'invert',
        'action',
        'outbound',
        'method',
        'no_drop',
        'domain',
        'domain_suffix',
        'domain_keyword',
        'domain_regex',
        'ip_cidr',
        'port',
        'port_range',
        'process_name',
        'process_path',
        'package_name',
        'protocol',
        'network',
        'rule_set',
        'wifi_ssid',
        'clash_mode',
        'source_ip_cidr',
        'source_port',
        'ip_is_private',
      };
      final List<String> unknownFields = <String>[
        for (final MapEntry<String, dynamic> e in rule.entries)
          if (!knownFields.contains(e.key) &&
              e.value != null &&
              !(e.value is List && (e.value as List).isEmpty) &&
              e.value != '')
            e.key,
      ];
      if (unknownFields.isNotEmpty) {
        _warn(
          'sing-box 规则 $index 含不支持的条件字段 '
          '${unknownFields.join('、')}，已跳过',
        );
        return null;
      }
      // Rule-set references must exist in route.rule_set;
      // a dangling tag would compile to nothing.
      for (final String tag in strings(rule['rule_set'])) {
        if (!_ruleSets.containsKey(tag)) {
          _warn('sing-box 规则 $index 引用的规则集「$tag」未声明，已跳过');
          return null;
        }
      }
      return FlowClass(
        id: 'imported-class-$index',
        name: '规则 $index',
        domains: strings(rule['domain']),
        domainSuffixes: strings(rule['domain_suffix']),
        domainKeywords: strings(rule['domain_keyword']),
        domainRegexes: strings(rule['domain_regex']),
        ipCidrs: strings(rule['ip_cidr']),
        ports: ints(rule['port']),
        portRanges: strings(rule['port_range']),
        processNames: strings(rule['process_name']),
        processPaths: strings(rule['process_path']),
        packageNames: strings(rule['package_name']),
        protocols: strings(rule['protocol']),
        networks: strings(rule['network']),
        ruleSetTags: strings(rule['rule_set']),
        wifiSsids: strings(rule['wifi_ssid']),
        sourceIpCidrs: strings(rule['source_ip_cidr']),
        sourcePorts: ints(rule['source_port']),
        ipIsPrivate: rule['ip_is_private'] is bool
            ? rule['ip_is_private'] as bool
            : null,
        // Multiple matcher fields in one sing-box rule are AND.
        logic: FlowLogic.and,
        invert: rule['invert'] == true,
      );
    }

    String? finalPoolId;
    var finalDirect = false;
    var finalSetByCatchAll = false;
    final rawRules = route['rules'];
    var index = 0;
    if (rawRules is List) {
      for (final raw in rawRules.whereType<Map>()) {
        index++;
        if (index % 500 == 0) {
          onProgress?.call(
            0.7 + 0.25 * index / rawRules.length,
            '映射规则 $index/${rawRules.length}',
          );
        }
        final rule = _plainMap(raw);
        final actionName = (rule['action'] ?? 'route').toString();
        if (actionName == 'sniff' || actionName == 'resolve') {
          continue; // compiler always emits sniff itself
        }
        if (actionName != 'route' &&
            actionName != 'reject' &&
            actionName != 'hijack-dns') {
          _warn('sing-box 规则 $index 动作「$actionName」不支持映射，已跳过');
          continue;
        }
        // Mode-gate rule: clash_mode is its only matcher and
        // the mode is direct/global (never rule). Skipping it
        // is the faithful mapping — keeping it with the field
        // ignored would make it an unconditional catch-all
        // that sets the final exit and truncates every real
        // rule after it, so a 节点+完整策略 import landed with
        // no policies at all. A rule carrying any other
        // matcher (known or unknown) is not a gate and keeps
        // the ignore-the-field behaviour in classOf.
        final List<String> clashModes = switch (rule['clash_mode']) {
          final String mode when mode.isNotEmpty => <String>[
              mode.toLowerCase(),
            ],
          final List<dynamic> modes => modes
              .map((Object? e) => e.toString().toLowerCase())
              .where((String e) => e.isNotEmpty)
              .toList(),
          _ => const <String>[],
        };
        const Set<String> gateOnlyKeys = <String>{
          'clash_mode',
          'action',
          'outbound',
          'method',
          'no_drop',
          'invert',
        };
        final bool hasOtherMatcher = rule.entries.any(
          (MapEntry<String, dynamic> e) =>
              !gateOnlyKeys.contains(e.key) &&
              e.value != null &&
              e.value != '' &&
              !(e.value is List && (e.value as List).isEmpty),
        );
        if (clashModes.isNotEmpty &&
            !clashModes.contains('rule') &&
            !hasOtherMatcher &&
            rule['invert'] != true) {
          clashModeGatesSkipped++;
          continue;
        }
        final FlowClass? flowClass = classOf(rule, index);
        if (flowClass == null) {
          _warn('sing-box 规则 $index 条件无法映射，已跳过');
          continue;
        }
        // Single-field AND classes aggregate like OR ones; keep
        // logic or so consecutive same-target rules can merge.
        final FlowClass logicNormalized =
            flowClass.conditionCount <= 1 && !flowClass.invert
                ? flowClass.copyWith(logic: FlowLogic.or)
                : flowClass;
        // Content-derived class id (the builders above still
        // stamp positional ids on sub-classes).
        final FlowClass normalized =
            logicNormalized.copyWith(id: _stableClassId(logicNormalized));
        final bool catchAll = normalized.isCatchAll && !normalized.invert;
        if (actionName == 'reject') {
          policies.add(
            FlowPolicy(
              id: _stablePolicyId(
                normalized,
                FlowAction.reject(
                  method: (rule['method'] ?? '').toString() == 'drop'
                      ? 'drop'
                      : null,
                ),
                null,
              ),
              name: '规则 $index',
              flowClass: normalized,
              action: FlowAction.reject(
                method:
                    (rule['method'] ?? '').toString() == 'drop' ? 'drop' : null,
              ),
              sourceSubscriptionId: sourceSubscriptionId,
            ),
          );
        } else if (actionName == 'hijack-dns') {
          policies.add(
            FlowPolicy(
              id: _stablePolicyId(normalized, const FlowAction.dns(), null),
              name: '规则 $index',
              flowClass: normalized,
              action: const FlowAction.dns(),
              sourceSubscriptionId: sourceSubscriptionId,
            ),
          );
        } else {
          final String target = (rule['outbound'] ?? '').toString();
          if (target.isEmpty) {
            _warn('sing-box 规则 $index 缺少 outbound，已跳过（未按直连处理）');
            continue;
          }
          if (catchAll) {
            // Unconditional route = the final exit; it is not
            // skipped in favour of route.final, it *is* final,
            // and everything after it is unreachable.
            finalSetByCatchAll = true;
            final resolved = _resolveTarget(target);
            if (resolved != null) {
              if (resolved.$1.type == FlowActionType.direct) {
                finalDirect = true;
                finalPoolId = null;
              } else if (resolved.$1.type == FlowActionType.reject) {
                policies.add(FlowPolicy(
                  id: _stablePolicyId(normalized, resolved.$1, null),
                  name: '规则 $index',
                  flowClass: normalized,
                  action: resolved.$1,
                  sourceSubscriptionId: sourceSubscriptionId,
                ));
              } else {
                finalPoolId = resolved.$2;
                finalDirect = false;
              }
            }
            final int trailing = rawRules.length - index;
            if (trailing > 0) {
              _warn('sing-box 无条件路由规则之后的 $trailing 条规则不可达，已忽略');
            }
            break;
          }
          final FlowPolicy? policy =
              _policy(index, '规则 $index', normalized, target);
          if (policy != null) policies.add(policy);
        }
        if (catchAll) {
          finalSetByCatchAll = true;
          final int trailing = rawRules.length - index;
          if (trailing > 0) {
            _warn('sing-box 无条件规则之后的 $trailing 条规则不可达，已忽略');
          }
          break;
        }
      }
    }

    final String finalTarget = (route['final'] ?? '').toString();
    if (finalTarget.isNotEmpty && !finalSetByCatchAll) {
      final resolved = _resolveTarget(finalTarget);
      if (resolved == null) {
        // Warned already; final stays unset, never direct.
      } else if (resolved.$1.type == FlowActionType.direct) {
        finalDirect = true;
      } else if (resolved.$1.type == FlowActionType.reject) {
        policies.add(FlowPolicy(
          id: 'imported-policy-final',
          name: '兜底拦截',
          flowClass: FlowClass(id: 'imported-class-final', name: '兜底拦截'),
          action: resolved.$1,
          sourceSubscriptionId: sourceSubscriptionId,
        ));
      } else {
        finalPoolId = resolved.$2;
      }
    }
    if (data.singBoxDns != null) {
      _warn('订阅包含自定义 DNS 配置，暂未映射，使用 SkyLane 默认 DNS 设置');
    }
    if (clashModeIgnored > 0 || clashModeGatesSkipped > 0) {
      _warn(
        <String>[
          if (clashModeIgnored > 0)
            '$clashModeIgnored 条 sing-box 规则含 clash_mode 条件：'
                'SkyLane 无 Clash 模式，已忽略该字段并保留规则',
          if (clashModeGatesSkipped > 0)
            '$clashModeGatesSkipped 条 sing-box 规则仅含 clash_mode '
                'direct/global 模式门控：SkyLane 无 Clash 模式，已跳过'
                '（不作为兜底，后续规则照常映射）',
        ].join('；'),
      );
    }
    return (compactConsecutivePolicies(policies), finalPoolId, finalDirect);
  }
}
