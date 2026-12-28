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

import 'dart:convert';

import 'package:yaml/yaml.dart';

import 'models.dart';
import 'presets.dart';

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
    RoutingData? routingData,
  }) : routingData = routingData ?? RoutingData();

  final List<ProxyNode> nodes;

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
ParseResult parseSubscription(
  String content, {
  ImportFormatChoice format = ImportFormatChoice.auto,
  CustomImportTemplate? customTemplate,
}) {
  final text = content.trim();
  if (text.isEmpty) {
    return ParseResult(
      nodes: const [],
      errors: const ['empty subscription content'],
      format: 'unknown',
    );
  }

  switch (format) {
    case ImportFormatChoice.clashYaml:
      return parseClashYaml(text);
    case ImportFormatChoice.singBoxJson:
      return parseSingBoxJson(text);
    case ImportFormatChoice.shareLinks:
      return parseShareLinks(text);
    case ImportFormatChoice.base64:
      final decoded = tryDecodeBase64Text(text);
      if (decoded == null) {
        return ParseResult(
          nodes: const [],
          errors: const ['内容不是有效的 Base64'],
          format: 'base64-links',
        );
      }
      final inner = parseSubscription(decoded);
      return ParseResult(
        nodes: inner.nodes,
        errors: inner.errors,
        format: 'base64-links',
        routingSummary: inner.routingSummary,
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
      break;
  }

  // JSON (sing-box config or a bare outbound list).
  if (text.startsWith('{') || text.startsWith('[')) {
    return parseSingBoxJson(text);
  }

  // Clash YAML: a top-level `proxies:` key. Checked before base64 because
  // YAML is never valid base64 (it contains ':' and newlines with spaces).
  if (RegExp(r'(^|\n)\s*proxies\s*:').hasMatch(text)) {
    return parseClashYaml(text);
  }

  // Plain share-link list.
  if (text.contains('://')) {
    return parseShareLinks(text);
  }

  // Whole-body base64 (standard airport subscription).
  final decoded = tryDecodeBase64Text(text);
  if (decoded != null && decoded.contains('://')) {
    final inner = parseShareLinks(decoded);
    return ParseResult(
      nodes: inner.nodes,
      errors: inner.errors,
      format: 'base64-links',
    );
  }
  if (decoded != null && decoded.trim().startsWith('{')) {
    return parseSingBoxJson(decoded);
  }

  return ParseResult(
    nodes: const [],
    errors: const ['unrecognised subscription format'],
    format: 'unknown',
  );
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
        errors: <String>['自定义模板：内容不是 JSON/YAML（$e）'],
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
      errors.add(
        '自定义模板第 ${i + 1} 条缺少可用服务器/端口'
        '（${template.serverField}=$server, '
        '${template.portField}=${fieldOf(raw, template.portField)}），已跳过',
      );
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
    nodes.add(
      ProxyNode(
        id: stableNodeId(
          'custom|${template.id}|$name|${protocol.wireName}|$server|$port',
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
      ),
    );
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
  for (final rawLine in content.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    try {
      nodes.add(parseShareLink(line));
    } catch (e) {
      errors.add('skipped link (${_shorten(line)}): $e');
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
    throw FormatException('missing scheme', link);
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
    default:
      throw FormatException('unsupported scheme: $scheme', link);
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
          (throw FormatException('invalid ss userinfo', link));
    }
    final colon = decoded.indexOf(':');
    if (colon <= 0) throw FormatException('invalid ss credentials', link);
    method = decoded.substring(0, colon);
    password = decoded.substring(colon + 1);
  } else {
    final decoded = tryDecodeBase64Text(rest) ??
        (throw FormatException('invalid legacy ss link', link));
    final innerAt = decoded.lastIndexOf('@');
    final colon = decoded.indexOf(':');
    if (innerAt <= 0 || colon <= 0 || colon > innerAt) {
      throw FormatException('invalid legacy ss link', link);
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
    options['plugin'] = parts.first;
    if (parts.length > 1) options['pluginOpts'] = parts.skip(1).join(';');
  }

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
      (throw FormatException('invalid vmess base64', link));
  final Object? json;
  try {
    json = jsonDecode(decoded);
  } catch (_) {
    throw FormatException('invalid vmess JSON', link);
  }
  if (json is! Map) throw FormatException('invalid vmess JSON', link);
  final m = json.map((k, v) => MapEntry(k.toString(), v));

  String s(String key) => (m[key] ?? '').toString();
  final options = <String, dynamic>{
    'security': s('scy').isEmpty ? 'auto' : s('scy'),
    'alterId': int.tryParse(s('aid')) ?? 0,
  };
  _applyTransportOptions(
    options,
    type: s('net'),
    host: s('host'),
    path: s('path'),
    headerType: s('type'),
  );
  if (s('tls') == 'tls') options['tls'] = true;
  if (s('sni').isNotEmpty) options['sni'] = s('sni');
  if (s('fp').isNotEmpty) options['fingerprint'] = s('fp');
  if (s('alpn').isNotEmpty) {
    options['alpn'] = s('alpn').split(',').map((e) => e.trim()).toList();
  }

  return _node(
    link: link,
    name: s('ps'),
    protocol: ProxyProtocol.vmess,
    server: s('add'),
    port: int.tryParse(s('port')) ??
        (throw FormatException('invalid vmess port', link)),
    uuid: s('id'),
    options: options,
  );
}

ProxyNode _parseVlessOrTrojan(String link, ProxyProtocol protocol) {
  final uri = Uri.tryParse(link);
  if (uri == null || uri.host.isEmpty) {
    throw FormatException('invalid ${protocol.wireName} link', link);
  }
  final credential = _decodeComponent(uri.userInfo);
  if (credential.isEmpty) {
    throw FormatException('missing credential', link);
  }
  final q = uri.queryParameters;
  final options = <String, dynamic>{};

  final security = (q['security'] ?? '').toLowerCase();
  if (protocol == ProxyProtocol.trojan ||
      security == 'tls' ||
      security == 'reality') {
    options['tls'] = true;
  }
  if (security == 'reality') {
    if ((q['pbk'] ?? '').isNotEmpty) {
      options['realityPublicKey'] = q['pbk'];
    }
    options['realityShortId'] = q['sid'] ?? '';
  }
  final sni = q['sni'] ?? q['peer'];
  if (sni != null && sni.isNotEmpty) options['sni'] = sni;
  if ((q['fp'] ?? '').isNotEmpty) options['fingerprint'] = q['fp'];
  if ((q['alpn'] ?? '').isNotEmpty) {
    options['alpn'] = q['alpn']!.split(',').map((e) => e.trim()).toList();
  }
  if (_truthy(q['allowInsecure']) || _truthy(q['insecure'])) {
    options['insecure'] = true;
  }
  if ((q['flow'] ?? '').isNotEmpty) options['flow'] = q['flow'];
  if ((q['packetEncoding'] ?? '').isNotEmpty) {
    options['packetEncoding'] = q['packetEncoding'];
  }
  _applyTransportOptions(
    options,
    type: q['type'] ?? 'tcp',
    host: q['host'] ?? '',
    path: q['path'] ?? '',
    serviceName: q['serviceName'] ?? q['service_name'] ?? '',
    headerType: q['headerType'] ?? '',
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
  if (at <= 0) throw FormatException('invalid hysteria2 link', link);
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
    // sing-box server_ports wants ranges like "20000:30000".
    final tail = rangeMatch.group(3)!.replaceAll('-', ':');
    options['serverPorts'] = <String>['$port:$tail'.replaceAll(',', ':')];
  } else {
    final pair = _splitHostPort(hostPort);
    server = pair.$1;
    port = pair.$2;
  }

  if ((query['sni'] ?? '').isNotEmpty) options['sni'] = query['sni'];
  if (_truthy(query['insecure'])) options['insecure'] = true;
  if ((query['obfs'] ?? '').isNotEmpty) {
    options['obfsType'] = query['obfs'];
    options['obfsPassword'] = query['obfs-password'] ?? '';
  }
  final up = int.tryParse(query['up'] ?? '');
  final down = int.tryParse(query['down'] ?? '');
  if (up != null) options['upMbps'] = up;
  if (down != null) options['downMbps'] = down;
  if ((query['alpn'] ?? '').isNotEmpty) {
    options['alpn'] = query['alpn']!.split(',').map((e) => e.trim()).toList();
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
    throw FormatException('invalid anytls link', link);
  }
  final q = uri.queryParameters;
  final options = <String, dynamic>{'tls': true};
  if ((q['sni'] ?? '').isNotEmpty) options['sni'] = q['sni'];
  if (_truthy(q['insecure']) || _truthy(q['allowInsecure'])) {
    options['insecure'] = true;
  }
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
    throw FormatException('invalid hysteria link', link);
  }
  final q = uri.queryParameters;
  final options = <String, dynamic>{'tls': true};
  final String peer = q['peer'] ?? q['sni'] ?? '';
  if (peer.isNotEmpty) options['sni'] = peer;
  if (_truthy(q['insecure'])) options['insecure'] = true;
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
    throw FormatException('invalid tuic link', link);
  }
  final userInfo = _decodeComponent(uri.userInfo);
  final colon = userInfo.indexOf(':');
  if (colon <= 0) throw FormatException('invalid tuic credentials', link);
  final q = uri.queryParameters;
  final options = <String, dynamic>{
    'tls': true,
    'congestionControl': q['congestion_control'] ?? 'bbr',
    'udpRelayMode': q['udp_relay_mode'] ?? 'native',
  };
  if ((q['sni'] ?? '').isNotEmpty) options['sni'] = q['sni'];
  if (_truthy(q['allow_insecure']) || _truthy(q['insecure'])) {
    options['insecure'] = true;
  }
  if ((q['alpn'] ?? '').isNotEmpty) {
    options['alpn'] = q['alpn']!.split(',').map((e) => e.trim()).toList();
  }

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

/// Normalises v2ray-style transport parameters into node options.
void _applyTransportOptions(
  Map<String, dynamic> options, {
  required String type,
  String host = '',
  String path = '',
  String serviceName = '',
  String headerType = '',
}) {
  switch (type.toLowerCase()) {
    case 'ws':
    case 'websocket':
      options['transportType'] = 'ws';
      options['wsPath'] = path.isEmpty ? '/' : path;
      if (host.isNotEmpty) options['wsHost'] = host;
      break;
    case 'grpc':
      options['transportType'] = 'grpc';
      options['grpcServiceName'] = serviceName.isNotEmpty ? serviceName : path;
      break;
    case 'http':
    case 'h2':
      options['transportType'] = 'http';
      options['httpPath'] = path.isEmpty ? '/' : path;
      if (host.isNotEmpty) options['httpHost'] = host.split(',').first;
      break;
    case 'httpupgrade':
      options['transportType'] = 'httpupgrade';
      options['wsPath'] = path.isEmpty ? '/' : path;
      if (host.isNotEmpty) options['wsHost'] = host;
      break;
    case 'quic':
      options['transportType'] = 'quic';
      break;
    default:
      // tcp / raw / kcp: no transport object. (kcp is not supported by
      // sing-box; such nodes will simply fail to connect.)
      break;
  }
}

// ---------------------------------------------------------------------------
// Clash / mihomo YAML
// ---------------------------------------------------------------------------

/// Parses a Clash/mihomo YAML config, converting its `proxies:` list.
ParseResult parseClashYaml(String content) {
  final Object? doc;
  try {
    doc = loadYaml(content);
  } catch (e) {
    return ParseResult(
      nodes: const [],
      errors: <String>['invalid YAML: $e'],
      format: 'clash-yaml',
    );
  }
  if (doc is! Map) {
    return ParseResult(
      nodes: const [],
      errors: const ['YAML root is not a mapping'],
      format: 'clash-yaml',
    );
  }
  final proxies = doc['proxies'];
  if (proxies is! List) {
    return ParseResult(
      nodes: const [],
      errors: const ['no proxies: list in YAML'],
      format: 'clash-yaml',
    );
  }

  final nodes = <ProxyNode>[];
  final errors = <String>[];
  for (final entry in proxies) {
    try {
      if (entry is! Map) {
        throw const FormatException('proxy entry is not a mapping');
      }
      nodes.add(_nodeFromClashProxy(_plainMap(entry)));
    } catch (e) {
      errors.add('skipped clash proxy: $e');
    }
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
              memberCount:
                  g['proxies'] is List ? (g['proxies'] as List).length : 0,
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
    throw FormatException('missing server/port for $name');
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
  if (s('client-fingerprint').isNotEmpty) {
    options['fingerprint'] = s('client-fingerprint');
  }
  if (m['alpn'] is List) {
    options['alpn'] = (m['alpn'] as List).map((e) => e.toString()).toList();
  }
  if (s('flow').isNotEmpty) options['flow'] = s('flow');

  final reality = m['reality-opts'];
  if (reality is Map) {
    final r = _plainMap(reality);
    if ((r['public-key'] ?? '').toString().isNotEmpty) {
      options['tls'] = true;
      options['realityPublicKey'] = r['public-key'].toString();
      options['realityShortId'] = (r['short-id'] ?? '').toString();
    }
  }

  // Transport.
  final network = s('network').toLowerCase();
  if (network == 'ws') {
    options['transportType'] = 'ws';
    final wsOpts = m['ws-opts'] is Map ? _plainMap(m['ws-opts'] as Map) : {};
    options['wsPath'] = (wsOpts['path'] ?? '/').toString();
    final headers =
        wsOpts['headers'] is Map ? _plainMap(wsOpts['headers'] as Map) : {};
    final host = (headers['Host'] ?? headers['host'] ?? '').toString();
    if (host.isNotEmpty) options['wsHost'] = host;
  } else if (network == 'grpc') {
    options['transportType'] = 'grpc';
    final grpcOpts =
        m['grpc-opts'] is Map ? _plainMap(m['grpc-opts'] as Map) : {};
    options['grpcServiceName'] =
        (grpcOpts['grpc-service-name'] ?? '').toString();
  } else if (network == 'h2' || network == 'http') {
    options['transportType'] = 'http';
    final h2Opts = m['h2-opts'] is Map ? _plainMap(m['h2-opts'] as Map) : {};
    options['httpPath'] = (h2Opts['path'] ?? '/').toString();
    final hosts = h2Opts['host'];
    if (hosts is List && hosts.isNotEmpty) {
      options['httpHost'] = hosts.first.toString();
    }
  }

  // Protocol extras.
  switch (protocol) {
    case ProxyProtocol.vmess:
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
          options['shadowTlsPassword'] =
              (opts['password'] ?? '').toString();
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
        options['serverPorts'] = s('ports')
            .split(',')
            .map((e) => e.trim().replaceAll('-', ':'))
            .toList();
      }
      break;
    case ProxyProtocol.hysteria:
      final upH = int.tryParse(s('up').replaceAll(RegExp(r'[^0-9]'), ''));
      final downH =
          int.tryParse(s('down').replaceAll(RegExp(r'[^0-9]'), ''));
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
ParseResult parseSingBoxJson(String content) {
  final Object? doc;
  try {
    doc = jsonDecode(content);
  } catch (e) {
    return ParseResult(
      nodes: const [],
      errors: <String>['invalid JSON: $e'],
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
    'dns',
  };
  final nodes = <ProxyNode>[];
  final errors = <String>[];
  final groups = <Map<String, dynamic>>[];
  for (final entry in entries) {
    final type = (entry['type'] ?? '').toString().toLowerCase();
    if (type == 'selector' || type == 'urltest') groups.add(entry);
    if (structural.contains(type)) continue;
    try {
      nodes.add(_nodeFromSingBoxOutbound(entry));
    } catch (e) {
      errors.add('skipped outbound ${entry['tag']}: $e');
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
  final server = s('server');
  final port = m['server_port'] is num
      ? (m['server_port'] as num).toInt()
      : int.tryParse(s('server_port')) ?? 0;
  if (server.isEmpty || port <= 0) {
    throw const FormatException('missing server/server_port');
  }

  final options = <String, dynamic>{};
  final tls = m['tls'];
  if (tls is Map) {
    final t = _plainMap(tls);
    if (t['enabled'] == true) options['tls'] = true;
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
      options['realityPublicKey'] = reality['public_key'].toString();
      options['realityShortId'] = (reality['short_id'] ?? '').toString();
    }
  }

  final transport = m['transport'];
  if (transport is Map) {
    final t = _plainMap(transport);
    switch ((t['type'] ?? '').toString().toLowerCase()) {
      case 'ws':
        options['transportType'] = 'ws';
        options['wsPath'] = (t['path'] ?? '/').toString();
        final headers =
            t['headers'] is Map ? _plainMap(t['headers'] as Map) : {};
        final host = (headers['Host'] ?? headers['host'] ?? '').toString();
        if (host.isNotEmpty) options['wsHost'] = host;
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
        } else if (hosts is String && hosts.isNotEmpty) {
          options['httpHost'] = hosts;
        }
        break;
      case 'httpupgrade':
        options['transportType'] = 'httpupgrade';
        options['wsPath'] = (t['path'] ?? '/').toString();
        if ((t['host'] ?? '').toString().isNotEmpty) {
          options['wsHost'] = t['host'].toString();
        }
        break;
      case 'quic':
        options['transportType'] = 'quic';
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
        options['serverPorts'] =
            (m['server_ports'] as List).map((e) => e.toString()).toList();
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
  if (server.isEmpty) throw const FormatException('missing server');
  if (port <= 0 || port > 65535) {
    throw FormatException('invalid port: $port');
  }
  final displayName =
      name.trim().isEmpty ? '${protocol.wireName} $server:$port' : name.trim();
  return ProxyNode(
    id: stableNodeId(link),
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
    if (close < 0) throw FormatException('invalid host: $hostPort');
    final host = trimmed.substring(1, close);
    final rest = trimmed.substring(close + 1);
    if (!rest.startsWith(':')) {
      throw FormatException('missing port: $hostPort');
    }
    final port = int.tryParse(rest.substring(1));
    if (port == null) throw FormatException('invalid port: $hostPort');
    return (host, port);
  }
  final colon = trimmed.lastIndexOf(':');
  if (colon <= 0) throw FormatException('missing port: $hostPort');
  final port = int.tryParse(trimmed.substring(colon + 1));
  if (port == null) throw FormatException('invalid port: $hostPort');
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

String _shorten(String s) => s.length <= 40 ? s : '${s.substring(0, 40)}…';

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
}) {
  if (mode == ImportMode.nodesOnly || !result.hasRoutingInfo) {
    return ImportOutcome(
      mode: ImportMode.nodesOnly,
      nodes: result.nodes,
      profile: presetProfile ?? defaultProfile(),
      warnings: const <String>[],
    );
  }
  final mapper = _PolicyMapper(result, profileName);
  if (mode == ImportMode.nodesAndPools) {
    return mapper.mapPoolsOnly(presetProfile ?? defaultProfile());
  }
  return mapper.map();
}

class _PolicyMapper {
  _PolicyMapper(this.result, this.profileName);

  final ParseResult result;
  final String profileName;
  final List<String> warnings = <String>[];
  final List<ExitPool> pools = <ExitPool>[];
  final Map<String, String> _poolIdByName = <String, String>{};
  final Map<String, SelectorType> _selectorByPoolId = <String, SelectorType>{};
  final Map<String, RuleSetRef> _ruleSets = <String, RuleSetRef>{};

  Map<String, ProxyNode> get _nodesByName =>
      <String, ProxyNode>{for (final n in result.nodes) n.name: n};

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
    final Set<String> usedIds = <String>{
      for (final ExitPool p in profile.pools) p.id,
    };
    final Set<String> usedNames = <String>{
      for (final ExitPool p in profile.pools) p.name,
    };
    for (final ExitPool pool in pools) {
      String id = pool.id;
      if (!usedIds.add(id)) {
        int suffix = 2;
        while (!usedIds.add('$id-$suffix')) {
          suffix++;
        }
        id = '$id-$suffix';
      }
      String name = pool.name;
      if (!usedNames.add(name)) {
        int suffix = 2;
        while (!usedNames.add('$name $suffix')) {
          suffix++;
        }
        name = '$name $suffix';
      }
      profile.pools.add(
        ExitPool(
          id: id,
          name: name,
          nodeIds: List<String>.of(pool.nodeIds),
          includeAll: pool.includeAll,
          selectorType: _selectorByPoolId[pool.id] ?? SelectorType.auto,
        ),
      );
    }
    if (pools.isEmpty) {
      warnings.add('该订阅未检测到策略组，已按仅节点导入');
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

    return ImportOutcome(
      mode: ImportMode.nodesAndPolicies,
      nodes: result.nodes,
      profile: RoutingProfile(
        id: 'profile-imported-${stableNodeId(profileName)}',
        name: profileName,
        description: '由订阅策略组/规则映射生成',
        policies: policies,
        pools: pools,
        ruleSets: _ruleSets.values.toList(),
        finalPoolId: finalPoolId,
        finalDirect: finalDirect,
      ),
      warnings: warnings,
    );
  }

  // -- pools ------------------------------------------------------------------

  SelectorType _clashSelector(String type, String groupName) {
    switch (type.toLowerCase()) {
      case 'select':
        return SelectorType.manual;
      case 'url-test':
        return SelectorType.auto;
      case 'fallback':
        return SelectorType.failover;
      case 'load-balance':
        return SelectorType.loadBalance;
      default:
        warnings.add('策略组「$groupName」类型 $type 无对应选择器，已按自动测速处理');
        return SelectorType.auto;
    }
  }

  void _buildClashPools(List<Map<String, dynamic>> groups) {
    final groupNames = groups
        .map((g) => (g['name'] ?? '').toString())
        .where((n) => n.isNotEmpty)
        .toSet();

    List<String> expandMembers(
      List<dynamic> members,
      Set<String> visiting,
      String owner,
    ) {
      final ids = <String>[];
      for (final raw in members) {
        final member = raw.toString();
        final upper = member.toUpperCase();
        if (upper == 'DIRECT' || upper == 'REJECT' || upper == 'REJECT-DROP') {
          warnings.add('策略组「$owner」包含 $member，已忽略该成员');
          continue;
        }
        final node = _nodesByName[member];
        if (node != null) {
          if (!ids.contains(node.id)) ids.add(node.id);
          continue;
        }
        if (groupNames.contains(member)) {
          if (!visiting.add(member)) {
            warnings.add('策略组「$owner」存在循环引用 $member，已跳过');
            continue;
          }
          final nested = groups.firstWhere(
            (g) => (g['name'] ?? '').toString() == member,
          );
          final nestedMembers =
              nested['proxies'] is List ? nested['proxies'] as List : const [];
          for (final id in expandMembers(nestedMembers, visiting, owner)) {
            if (!ids.contains(id)) ids.add(id);
          }
          visiting.remove(member);
          continue;
        }
        warnings.add('策略组「$owner」成员「$member」未找到对应节点，已忽略');
      }
      return ids;
    }

    for (final group in groups) {
      final name = (group['name'] ?? '').toString();
      if (name.isEmpty) continue;
      final members =
          group['proxies'] is List ? group['proxies'] as List : const [];
      if (group['use'] is List && (group['use'] as List).isNotEmpty) {
        warnings.add('策略组「$name」使用了 proxy-provider（use），成员按全部节点处理');
      }
      final nodeIds = expandMembers(members, <String>{name}, name);
      final poolId = 'pool-${stableNodeId(name)}';
      pools.add(
        ExitPool(
          id: poolId,
          name: name,
          nodeIds: nodeIds,
          includeAll: nodeIds.isEmpty,
        ),
      );
      _poolIdByName[name] = poolId;
      _selectorByPoolId[poolId] =
          _clashSelector((group['type'] ?? 'select').toString(), name);
    }
  }

  void _buildSingBoxPools(List<Map<String, dynamic>> groups) {
    for (final group in groups) {
      final name = (group['tag'] ?? '').toString();
      if (name.isEmpty) continue;
      final members =
          group['outbounds'] is List ? group['outbounds'] as List : const [];
      final nodeIds = <String>[];
      for (final raw in members) {
        final node = _nodesByName[raw.toString()];
        if (node != null) {
          nodeIds.add(node.id);
        } else {
          warnings.add('出口组「$name」成员「$raw」未找到对应节点，已忽略');
        }
      }
      final poolId = 'pool-${stableNodeId(name)}';
      pools.add(
        ExitPool(
          id: poolId,
          name: name,
          nodeIds: nodeIds,
          includeAll: nodeIds.isEmpty,
        ),
      );
      _poolIdByName[name] = poolId;
      _selectorByPoolId[poolId] = (group['type'] ?? '').toString() == 'selector'
          ? SelectorType.manual
          : SelectorType.auto;
    }
  }

  /// Resolves a rule target to (action, poolId). Creates a single-node
  /// pool when the target is a node name.
  (FlowAction, String?) _resolveTarget(String target) {
    final upper = target.toUpperCase();
    if (upper == 'DIRECT') return (const FlowAction.direct(), null);
    if (upper == 'REJECT' || upper == 'REJECT-DROP') {
      return (const FlowAction.reject(), null);
    }
    final poolId = _poolIdByName[target];
    if (poolId != null) return (const FlowAction.route(), poolId);
    final node = _nodesByName[target];
    if (node != null) {
      final singleId = 'pool-node-${node.id}';
      if (!_poolIdByName.containsValue(singleId)) {
        pools.add(
          ExitPool(id: singleId, name: node.name, nodeIds: [node.id]),
        );
        _selectorByPoolId[singleId] = SelectorType.manual;
      }
      return (const FlowAction.route(), singleId);
    }
    warnings.add('规则目标「$target」未找到对应策略组/节点，已按直连处理');
    return (const FlowAction.direct(), null);
  }

  FlowPolicy _policy(
    int index,
    String name,
    FlowClass flowClass,
    String target,
  ) {
    final resolved = _resolveTarget(target);
    return FlowPolicy(
      id: 'imported-policy-$index',
      name: name,
      flowClass: flowClass,
      action: resolved.$1,
      poolId: resolved.$2,
      selectorType: resolved.$2 == null
          ? SelectorType.auto
          : (_selectorByPoolId[resolved.$2] ?? SelectorType.auto),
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

  (List<FlowPolicy>, String?, bool) _mapClashRules(RoutingData data) {
    final policies = <FlowPolicy>[];
    String? finalPoolId;
    var finalDirect = false;
    var index = 0;

    for (final rawRule in data.clashRules) {
      index++;
      final parts = rawRule.split(',').map((e) => e.trim()).toList();
      if (parts.isEmpty) continue;
      final type = parts[0].toUpperCase();

      if (type == 'MATCH' || type == 'FINAL') {
        final target = parts.length > 1 ? parts[1] : 'DIRECT';
        final resolved = _resolveTarget(target);
        if (resolved.$1.type == FlowActionType.direct) {
          finalDirect = true;
        } else {
          finalPoolId = resolved.$2;
        }
        continue;
      }
      if (parts.length < 3) {
        warnings.add('规则「$rawRule」格式无法识别，已跳过');
        continue;
      }
      final value = parts[1];
      final target = parts[2];
      final classId = 'imported-class-$index';

      FlowClass? flowClass;
      switch (type) {
        case 'DOMAIN':
          flowClass = FlowClass(id: classId, name: rawRule, domains: [value]);
          break;
        case 'DOMAIN-SUFFIX':
          flowClass =
              FlowClass(id: classId, name: rawRule, domainSuffixes: [value]);
          break;
        case 'DOMAIN-KEYWORD':
          flowClass =
              FlowClass(id: classId, name: rawRule, domainKeywords: [value]);
          break;
        case 'DOMAIN-REGEX':
          flowClass =
              FlowClass(id: classId, name: rawRule, domainRegexes: [value]);
          break;
        case 'IP-CIDR':
        case 'IP-CIDR6':
          flowClass = FlowClass(id: classId, name: rawRule, ipCidrs: [value]);
          break;
        case 'GEOIP':
          final code = value.toLowerCase();
          if (code == 'private' || code == 'lan') {
            flowClass = FlowClass(
              id: classId,
              name: rawRule,
              ruleSetTags: [_ensureGeosite('private').tag],
            );
          } else {
            flowClass = FlowClass(
              id: classId,
              name: rawRule,
              ruleSetTags: [_ensureGeoip(code).tag],
            );
          }
          break;
        case 'GEOSITE':
          flowClass = FlowClass(
            id: classId,
            name: rawRule,
            ruleSetTags: [_ensureGeosite(value.toLowerCase()).tag],
          );
          break;
        case 'PROCESS-NAME':
          flowClass =
              FlowClass(id: classId, name: rawRule, processNames: [value]);
          break;
        case 'PROCESS-PATH':
          flowClass =
              FlowClass(id: classId, name: rawRule, processPaths: [value]);
          break;
        case 'DST-PORT':
          final port = int.tryParse(value);
          if (port != null) {
            flowClass = FlowClass(id: classId, name: rawRule, ports: [port]);
          }
          break;
        case 'NETWORK':
          flowClass = FlowClass(
            id: classId,
            name: rawRule,
            networks: [value.toLowerCase()],
          );
          break;
        case 'RULE-SET':
          final provider = data.clashRuleProviders[value];
          final url = (provider?['url'] ?? '').toString();
          if (url.endsWith('.srs')) {
            final tag = 'provider-$value';
            _ruleSets.putIfAbsent(
              tag,
              () => RuleSetRef(tag: tag, url: url),
            );
            flowClass =
                FlowClass(id: classId, name: rawRule, ruleSetTags: [tag]);
          } else {
            warnings.add(
              'RULE-SET「$value」不是 sing-box .srs 规则集'
              '（${url.isEmpty ? '无 URL' : url}），已跳过该规则',
            );
          }
          break;
        default:
          warnings.add('规则类型 $type 暂不支持映射（$rawRule），已跳过');
          break;
      }
      if (flowClass != null) {
        policies.add(_policy(index, rawRule, flowClass, target));
      }
    }
    return (policies, finalPoolId, finalDirect);
  }

  // -- sing-box route -----------------------------------------------------------

  (List<FlowPolicy>, String?, bool) _mapSingBoxRoute(RoutingData data) {
    final policies = <FlowPolicy>[];
    final route = data.singBoxRoute ?? const <String, dynamic>{};

    final rawRuleSets = route['rule_set'];
    if (rawRuleSets is List) {
      for (final raw in rawRuleSets.whereType<Map>()) {
        final rs = _plainMap(raw);
        final tag = (rs['tag'] ?? '').toString();
        if (tag.isEmpty) continue;
        _ruleSets[tag] = RuleSetRef(
          tag: tag,
          url: (rs['url'] ?? '').toString().isEmpty
              ? null
              : rs['url'].toString(),
          path: (rs['path'] ?? '').toString().isEmpty
              ? null
              : rs['path'].toString(),
          format: (rs['format'] ?? 'binary').toString(),
        );
      }
    }

    List<String> strings(Object? v) {
      if (v is List) return v.map((e) => e.toString()).toList();
      if (v is String && v.isNotEmpty) return [v];
      return const [];
    }

    final rawRules = route['rules'];
    var index = 0;
    if (rawRules is List) {
      for (final raw in rawRules.whereType<Map>()) {
        index++;
        final rule = _plainMap(raw);
        if (rule['type'] == 'logical') {
          warnings.add('sing-box logical 复合规则暂不支持映射，已跳过');
          continue;
        }
        final actionName = (rule['action'] ?? 'route').toString();
        if (actionName == 'sniff' || actionName == 'resolve') {
          continue; // compiler always emits sniff itself
        }
        final flowClass = FlowClass(
          id: 'imported-class-$index',
          name: '规则 $index',
          domains: strings(rule['domain']),
          domainSuffixes: strings(rule['domain_suffix']),
          domainKeywords: strings(rule['domain_keyword']),
          domainRegexes: strings(rule['domain_regex']),
          ipCidrs: strings(rule['ip_cidr']),
          ports: rule['port'] is List
              ? (rule['port'] as List)
                  .map((e) => e is num ? e.toInt() : 0)
                  .where((e) => e > 0)
                  .toList()
              : const [],
          processNames: strings(rule['process_name']),
          packageNames: strings(rule['package_name']),
          protocols: strings(rule['protocol']),
          networks: strings(rule['network']),
          ruleSetTags: strings(rule['rule_set']),
          invert: rule['invert'] == true,
        );
        if (flowClass.isCatchAll && actionName == 'route') {
          warnings.add('sing-box 无条件路由规则已跳过（由 final 兜底）');
          continue;
        }
        if (actionName == 'reject') {
          policies.add(
            FlowPolicy(
              id: 'imported-policy-$index',
              name: '规则 $index',
              flowClass: flowClass,
              action: const FlowAction.reject(),
            ),
          );
        } else if (actionName == 'hijack-dns') {
          policies.add(
            FlowPolicy(
              id: 'imported-policy-$index',
              name: '规则 $index',
              flowClass: flowClass,
              action: const FlowAction.dns(),
            ),
          );
        } else {
          final target = (rule['outbound'] ?? 'direct').toString();
          policies.add(_policy(index, '规则 $index', flowClass, target));
        }
      }
    }

    String? finalPoolId;
    var finalDirect = false;
    final finalTarget = (route['final'] ?? '').toString();
    if (finalTarget.isNotEmpty) {
      final resolved = _resolveTarget(finalTarget);
      if (resolved.$1.type == FlowActionType.direct) {
        finalDirect = true;
      } else {
        finalPoolId = resolved.$2;
      }
    }
    if (data.singBoxDns != null) {
      warnings.add('订阅包含自定义 DNS 配置，暂未映射，使用 SkyLane 默认 DNS 设置');
    }
    return (policies, finalPoolId, finalDirect);
  }
}
