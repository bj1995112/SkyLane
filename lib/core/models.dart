/// SkyLane core data models (route D: engine / rules).
///
/// Pure Dart, no platform dependencies. Everything here is JSON
/// serialisable so profiles, subscriptions and nodes can be persisted as
/// plain JSON files by the platform layer.
///
/// The routing model has four layers, mirroring the product concept:
///   1. [FlowClass]  — what traffic looks like (match conditions)
///   2. [FlowAction] — what to do with it (route / direct / block / ...)
///   3. [FlowPolicy] — binds a class + action to an exit pool + selector
///   4. [ExitPool]   — a set of nodes traffic can leave through
library;

// ---------------------------------------------------------------------------
// JSON helpers (kept private; tolerant of missing / mistyped fields so old
// persisted files never crash a newer build).
// ---------------------------------------------------------------------------

String _str(Object? v, [String fallback = '']) =>
    v == null ? fallback : v.toString();

String? _strOrNull(Object? v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

int _int(Object? v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(_str(v)) ?? fallback;
}

bool _bool(Object? v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is String) return v.toLowerCase() == 'true';
  return fallback;
}

List<String> _strList(Object? v) {
  if (v is List) {
    return v.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
  }
  if (v is String && v.isNotEmpty) return <String>[v];
  return <String>[];
}

List<int> _intList(Object? v) {
  if (v is List) return v.map((e) => _int(e)).toList();
  if (v is num) return <int>[v.toInt()];
  return <int>[];
}

Map<String, dynamic> _map(Object? v) {
  if (v is Map) {
    return v.map((k, value) => MapEntry(k.toString(), value));
  }
  return <String, dynamic>{};
}

// ---------------------------------------------------------------------------
// Proxy nodes & subscriptions
// ---------------------------------------------------------------------------

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
  r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Protocols SkyLane can import and compile to sing-box outbounds.
enum ProxyProtocol {
  shadowsocks,
  vmess,
  vless,
  trojan,
  hysteria2,
  hysteria,
  anytls,
  tuic,
  wireguard,
  socks,
  http,
  unknown;

  /// sing-box outbound `type` value (also used as the JSON wire name).
  String get wireName => name;

  static ProxyProtocol fromWire(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'shadowsocks':
      case 'ss':
        return ProxyProtocol.shadowsocks;
      case 'vmess':
        return ProxyProtocol.vmess;
      case 'vless':
        return ProxyProtocol.vless;
      case 'trojan':
        return ProxyProtocol.trojan;
      case 'hysteria2':
      case 'hy2':
        return ProxyProtocol.hysteria2;
      case 'hysteria':
        return ProxyProtocol.hysteria;
      case 'anytls':
        return ProxyProtocol.anytls;
      case 'tuic':
        return ProxyProtocol.tuic;
      case 'wireguard':
      case 'wg':
        return ProxyProtocol.wireguard;
      case 'socks':
      case 'socks5':
      case 'socks4':
        return ProxyProtocol.socks;
      case 'http':
      case 'https':
        return ProxyProtocol.http;
      default:
        return ProxyProtocol.unknown;
    }
  }
}

/// One proxy endpoint.
///
/// Common credentials are typed fields ([password], [uuid], [method]);
/// everything protocol-specific that does not deserve a column (TLS SNI,
/// REALITY keys, transport options, obfs, plugin options, ...) lives in
/// [options] with stable camelCase keys understood by the compiler and the
/// parsers, e.g. `sni`, `insecure`, `flow`, `transportType`, `wsPath`,
/// `wsHost`, `grpcServiceName`, `realityPublicKey`, `realityShortId`,
/// `fingerprint`, `alpn`, `plugin`, `pluginOpts`, `obfsType`,
/// `obfsPassword`, `upMbps`, `downMbps`, `congestionControl`,
/// `udpRelayMode`, `alterId`, `security`, `privateKey`, `peerPublicKey`,
/// `preSharedKey`, `localAddress`, `reserved`, `mtu`, `username`.
class ProxyNode {
  ProxyNode({
    required this.id,
    required this.name,
    required this.protocol,
    required this.server,
    required this.port,
    this.password,
    this.uuid,
    this.method,
    this.region,
    List<String>? tags,
    this.subscriptionId,
    this.forceUsable = false,
    Map<String, dynamic>? options,
  })  : tags = tags ?? <String>[],
        options = options ?? <String, dynamic>{};

  final String id;
  final String name;
  final ProxyProtocol protocol;
  final String server;
  final int port;

  /// shadowsocks / trojan / hysteria2 / tuic password.
  final String? password;

  /// vmess / vless / tuic user id.
  final String? uuid;

  /// shadowsocks cipher, e.g. `aes-256-gcm`, `2022-blake3-aes-128-gcm`.
  final String? method;

  /// ISO-ish region code guessed from the name (`HK`, `JP`, `US`, ...),
  /// or set manually. Used by [ExitPool.regionFilter].
  final String? region;

  final List<String> tags;

  /// Owning subscription, if imported from one.
  final String? subscriptionId;

  /// Protocol-specific extras; see class doc for the key vocabulary.
  final Map<String, dynamic> options;

  /// Local overlay only （节点本地覆盖层）: the user marked this
  /// info-looking node as a real exit. Never set by parsers and
  /// never serialised — it exists only on the transient copy
  /// [NodeOverride.applyTo] produces, so a subscription update
  /// cannot bake it into the stored node.
  final bool forceUsable;

  /// Subscription "info" pseudo-node （剩余流量 / 到期 / 官网 …): it
  /// carries account metadata in its name, not a usable exit. Such
  /// nodes stay visible (marked 信息） in the node list but never
  /// enter exit pools, the compiled config, or default-exit picks.
  bool get isInfoNode => isInfoNodeName(name);

  /// xhttp / splithttp transport: sing-box has no equivalent, so
  /// the node can never connect through this kernel. It stays
  /// imported / visible / exportable (parameters preserved for
  /// other clients) but is excluded from exit pools, chains,
  /// detours, speed tests and the compiled config — compiling it
  /// as bare TCP only produced handshake 400s and fake timeouts.
  bool get isXhttpNode {
    final String t = (optionString('transportType') ?? '').toLowerCase();
    return t == 'xhttp' || t == 'splithttp';
  }

  /// Legacy Tailscale endpoint (stored as a wireguard-protocol node
  /// with `endpointType: tailscale`). The bundled libbox build does
  /// not include the Tailscale endpoint component (see
  /// docs/kernel-features.md), so it can never carry traffic here:
  /// like xhttp it stays visible/exportable but is excluded from
  /// exit pools and the compiled config, with an explicit
  /// unsupported warning instead of compiling into a bogus
  /// WireGuard endpoint with empty keys/server.
  bool get isTailscaleEndpoint =>
      (optionString('endpointType') ?? '').toLowerCase() == 'tailscale';

  /// Can actually carry traffic as an exit in this kernel.
  bool get isUsableExit =>
      protocol != ProxyProtocol.unknown &&
      (!isInfoNode || forceUsable) &&
      !isXhttpNode &&
      !isTailscaleEndpoint;

  /// [isUsableExit] plus the parameter completeness the compiler's
  /// pre-start validation requires (server/port, credentials in a
  /// form the kernel accepts, ShadowTLS handshake host, a transport
  /// sing-box can dial). A node failing this may still sit in a pool
  /// (the compiler isolates broken non-pinned members), but it must
  /// never be offered where picking it makes the whole config fail
  /// validation — chain hops / node upstreams keep broken fronts as
  /// hard errors instead of isolating them.
  bool get isCompilableExit {
    if (!isUsableExit) return false;
    if (server.trim().isEmpty || port < 1 || port > 65535) return false;
    bool blank(String? v) => v == null || v.trim().isEmpty;
    final bool credentialsOk = switch (protocol) {
      ProxyProtocol.shadowsocks => !blank(method) && !blank(password),
      ProxyProtocol.vmess ||
      ProxyProtocol.vless =>
        _uuidPattern.hasMatch((uuid ?? '').trim()),
      ProxyProtocol.trojan ||
      ProxyProtocol.hysteria2 ||
      ProxyProtocol.anytls =>
        !blank(password),
      ProxyProtocol.tuic =>
        _uuidPattern.hasMatch((uuid ?? '').trim()) && !blank(password),
      ProxyProtocol.wireguard => !blank(optionString('privateKey')) &&
          !blank(optionString('peerPublicKey')) &&
          _wireguardAddressesOk,
      _ => true,
    };
    if (!credentialsOk) return false;
    final bool hasShadowTls = options.containsKey('shadowTlsPassword') ||
        options.containsKey('shadowTlsVersion') ||
        options.containsKey('shadowTlsHost');
    if (hasShadowTls && blank(optionString('shadowTlsHost'))) return false;
    // Transports / encryption the compiler can only warn about and
    // then dial wrong (bare TCP / no encryption): not a real front.
    final String transport =
        (optionString('transportType') ?? '').trim().toLowerCase();
    if (!const <String>{
      '',
      'tcp',
      'raw',
      'none',
      'ws',
      'websocket',
      'grpc',
      'http',
      'h2',
      'httpupgrade',
      'quic',
    }.contains(transport)) {
      return false;
    }
    final String? vlessEncryption = optionString('vlessEncryption');
    if (protocol == ProxyProtocol.vless &&
        vlessEncryption != null &&
        vlessEncryption.trim().toLowerCase() != 'none') {
      return false;
    }
    return true;
  }

  bool get _wireguardAddressesOk {
    final Object? local = options['localAddress'];
    if (local is! List) return true;
    for (final Object? addr in local) {
      final String value = '$addr'.trim();
      final int slash = value.lastIndexOf('/');
      final String host = slash < 0 ? value : value.substring(0, slash);
      final int? prefix =
          slash < 0 ? null : int.tryParse(value.substring(slash + 1));
      final bool v6 = host.contains(':');
      if (host.isEmpty ||
          (slash >= 0 &&
              (prefix == null || prefix < 0 || prefix > (v6 ? 128 : 32)))) {
        return false;
      }
    }
    return true;
  }

  String? optionString(String key) => _strOrNull(options[key]);
  bool optionBool(String key, [bool fallback = false]) =>
      _bool(options[key], fallback);
  int? optionInt(String key) =>
      options[key] == null ? null : _int(options[key]);

  ProxyNode copyWith({
    String? name,
    String? region,
    List<String>? tags,
    String? subscriptionId,
    bool? forceUsable,
    Map<String, dynamic>? options,
  }) {
    return ProxyNode(
      id: id,
      name: name ?? this.name,
      protocol: protocol,
      server: server,
      port: port,
      password: password,
      uuid: uuid,
      method: method,
      region: region ?? this.region,
      tags: tags ?? List<String>.of(this.tags),
      subscriptionId: subscriptionId ?? this.subscriptionId,
      forceUsable: forceUsable ?? this.forceUsable,
      options: options ?? Map<String, dynamic>.of(this.options),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'protocol': protocol.wireName,
        'server': server,
        'port': port,
        if (password != null) 'password': password,
        if (uuid != null) 'uuid': uuid,
        if (method != null) 'method': method,
        if (region != null) 'region': region,
        'tags': tags,
        if (subscriptionId != null) 'subscriptionId': subscriptionId,
        'options': options,
      };

  factory ProxyNode.fromJson(Map<String, dynamic> json) => ProxyNode(
        id: _str(json['id']),
        name: _str(json['name'], _str(json['server'])),
        protocol: ProxyProtocol.fromWire(_strOrNull(json['protocol'])),
        server: _str(json['server']),
        port: _int(json['port']),
        password: _strOrNull(json['password']),
        uuid: _strOrNull(json['uuid']),
        method: _strOrNull(json['method']),
        region: _strOrNull(json['region']),
        tags: _strList(json['tags']),
        subscriptionId: _strOrNull(json['subscriptionId']),
        options: _map(json['options']),
      );
}

/// Local per-node overlay （节点本地覆盖层）: user corrections that
/// live beside the subscription, keyed by node id in the store,
/// so a subscription update (which replaces nodes wholesale)
/// never wipes them. Applied to a transient copy at consumption
/// time ([applyTo]); the stored node is never mutated.
///
/// [alias] replaces the display / outbound-tag name, [region]
/// replaces the guessed region (empty string = clear to unknown),
/// [forceUsable] treats an info-looking node as a real exit, and
/// [hidden] removes the node from pools / selection lists (it
/// stays in the per-source list so it can be unhidden).
class NodeOverride {
  const NodeOverride({
    this.alias,
    this.region,
    this.forceUsable = false,
    this.hidden = false,
  });

  final String? alias;

  /// Region code override; null = keep the node's own, empty =
  /// explicitly unknown.
  final String? region;
  final bool forceUsable;
  final bool hidden;

  bool get isEmpty =>
      (alias == null || alias!.trim().isEmpty) &&
      region == null &&
      !forceUsable &&
      !hidden;

  ProxyNode applyTo(ProxyNode node) {
    if (isEmpty) return node;
    final String? name =
        (alias != null && alias!.trim().isNotEmpty) ? alias!.trim() : null;
    return ProxyNode(
      id: node.id,
      name: name ?? node.name,
      protocol: node.protocol,
      server: node.server,
      port: node.port,
      password: node.password,
      uuid: node.uuid,
      method: node.method,
      region: region == null
          ? node.region
          : (region!.trim().isEmpty ? null : region!.trim().toUpperCase()),
      tags: List<String>.of(node.tags),
      subscriptionId: node.subscriptionId,
      forceUsable: forceUsable || node.forceUsable,
      options: Map<String, dynamic>.of(node.options),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (alias != null && alias!.trim().isNotEmpty) 'alias': alias!.trim(),
        if (region != null) 'region': region,
        if (forceUsable) 'forceUsable': true,
        if (hidden) 'hidden': true,
      };

  factory NodeOverride.fromJson(Map<String, dynamic> json) => NodeOverride(
        alias: _strOrNull(json['alias']),
        region: json.containsKey('region') ? _str(json['region']) : null,
        forceUsable: _bool(json['forceUsable']),
        hidden: _bool(json['hidden']),
      );
}

/// Traffic multiplier a provider baked into a node name
/// (`香港 2x`, `x2.5`, `倍率:3`, `日本 1.5倍`), or null when the
/// name carries none (treated as 1x by pool conditions).
double? nodeNameMultiplier(String name) {
  for (final RegExp pattern in _multiplierPatterns) {
    final RegExpMatch? m = pattern.firstMatch(name);
    if (m == null) continue;
    final double? value = double.tryParse(m.group(1)!);
    if (value != null && value > 0 && value <= 100) return value;
  }
  return null;
}

final List<RegExp> _multiplierPatterns = <RegExp>[
  RegExp(r'倍率\s*[:：]?\s*(\d+(?:\.\d+)?)'),
  RegExp(r'(\d+(?:\.\d+)?)\s*倍'),
  RegExp(r'(?<![A-Za-z0-9])[x×]\s*(\d+(?:\.\d+)?)(?![\d.])',
      caseSensitive: false),
  RegExp(r'(\d+(?:\.\d+)?)\s*[x×](?![A-Za-z])', caseSensitive: false),
];

/// Whether [name] looks like a subscription info pseudo-node rather
/// than a real exit: providers inject entries such as
/// `剩余流量：655.1 GB`, `到期时间：2027-01-01`, `官网：example.com` or
/// `Traffic Remaining: 100 GB` into the node list. Matching is by
/// keyword so existing imports are recognised without re-importing;
/// ordinary region/protocol names (`香港 01`, `US Los Angeles`) do
/// not match.
bool isInfoNodeName(String name) {
  final String n = name.trim();
  if (n.isEmpty) return false;
  for (final String keyword in _infoNodeKeywords) {
    if (n.contains(keyword)) return true;
  }
  return _infoNodePattern.hasMatch(n);
}

const List<String> _infoNodeKeywords = <String>[
  // 流量 / 套餐 (simplified + traditional).
  '剩余流量', '剩餘流量', '已用流量', '总流量', '總流量', '流量剩余',
  '流量剩餘', '流量已用', '流量重置', '重置时间', '重置時間', '下次重置',
  '套餐', '账户余额', '帳戶餘額', '剩余', '剩餘',
  // 到期 / 过期.
  '到期', '过期', '過期', '有效期',
  // 官网 / 公告 / 账户.
  '官网', '官網', '公告', '订阅信息', '訂閱信息', '账户信息', '帳戶信息',
  '账号信息', '帳號信息', '请更新订阅', '請更新訂閱', '更新订阅', '更新訂閱',
  '续费', '續費', '充值', '客服',
];

/// English info-node markers, word-bounded so e.g. `Traffic` in a
/// plan notice matches but a node merely containing the letters
/// inside another word does not.
final RegExp _infoNodePattern = RegExp(
  r'\b(traffic|expire[sd]?|expiry|expiration|remaining|quota|'
  r'announcement|official\s+website)\b',
  caseSensitive: false,
);

/// Why [node] cannot be used as an exit for lack of credentials,
/// or null when its credential set is complete. Info pseudo-nodes
/// are exempt (providers give them dummy endpoints); socks/http
/// may legitimately be unauthenticated. Parsers reject nodes this
/// flags instead of importing an exit that can only fail — or,
/// worse, compile into an unauthenticated outbound.
String? nodeCredentialError(ProxyNode node) {
  if (node.isTailscaleEndpoint) {
    return 'Tailscale 端点当前内核构建未包含，暂不支持（已排除出出口池）';
  }
  if (node.isInfoNode) return null;
  bool blank(String? v) => v == null || v.trim().isEmpty;
  return switch (node.protocol) {
    ProxyProtocol.shadowsocks => blank(node.method)
        ? 'shadowsocks 缺少加密方式'
        : blank(node.password)
            ? 'shadowsocks 缺少密码'
            : null,
    ProxyProtocol.vmess => blank(node.uuid) ? 'vmess 缺少 UUID' : null,
    ProxyProtocol.vless => blank(node.uuid) ? 'vless 缺少 UUID' : null,
    ProxyProtocol.trojan => blank(node.password) ? 'trojan 缺少密码' : null,
    ProxyProtocol.hysteria2 => blank(node.password) ? 'hysteria2 缺少密码' : null,
    ProxyProtocol.anytls => blank(node.password) ? 'anytls 缺少密码' : null,
    ProxyProtocol.tuic => blank(node.uuid)
        ? 'tuic 缺少 UUID'
        : blank(node.password)
            ? 'tuic 缺少密码'
            : null,
    ProxyProtocol.wireguard => blank(node.optionString('privateKey'))
        ? 'wireguard 缺少私钥'
        : blank(node.optionString('peerPublicKey'))
            ? 'wireguard 缺少对端公钥'
            : null,
    _ => null,
  };
}

/// How a subscription import treats routing info bundled with the nodes.
///
/// When a subscription carries policy groups / rules in addition to
/// nodes, the UI asks the user to pick one of these (bottom sheet:
/// 「导入节点（推荐）」 vs 「导入节点和策略」). The choice is remembered
/// per subscription ([Subscription.lastImportMode]) and offered as the
/// default on the next update, still changeable.
enum ImportMode {
  /// Import nodes only; keep SkyLane's preset routing profile.
  nodesOnly,

  /// Import nodes and turn the subscription's policy groups into
  /// exit pools, keeping the local policies / rules untouched.
  nodesAndPools,

  /// Import nodes and map the subscription's policy groups / rules into
  /// the four-layer routing model.
  nodesAndPolicies;

  static ImportMode fromWire(String? raw) {
    for (final v in ImportMode.values) {
      if (v.name == raw) return v;
    }
    return ImportMode.nodesOnly;
  }
}

/// Which kernel payload shape to request / parse an import as.
///
/// For URL subscriptions this is a *request* format: it selects the
/// User-Agent sent to the provider (panels dispatch Clash YAML vs
/// sing-box JSON vs Base64 by UA) and is remembered per
/// subscription for updates. [auto] (the default) requests Clash
/// YAML and sniffs the payload; if a provider ignores the UA and
/// returns another shape, parsing auto-corrects with a notice.
/// [custom] parses through a user-saved [CustomImportTemplate].
enum ImportFormatChoice {
  auto('自动识别'),
  clashYaml('Clash YAML'),
  singBoxJson('sing-box JSON'),
  shareLinks('分享链接'),
  base64('Base64'),
  custom('自定义模板');

  const ImportFormatChoice(this.label);
  final String label;

  static ImportFormatChoice fromWire(String? raw) {
    for (final v in ImportFormatChoice.values) {
      if (v.name == raw) return v;
    }
    return ImportFormatChoice.auto;
  }
}

/// User-defined field mapping for payloads none of the built-in
/// kernel shapes match: where the node list lives and which field
/// of each entry carries name / server / port / protocol /
/// credentials. Field names may be dot paths (`auth.uuid`).
/// Saved templates are reusable across imports.
class CustomImportTemplate {
  const CustomImportTemplate({
    required this.id,
    required this.name,
    this.listPath = '',
    this.nameField = 'name',
    this.serverField = 'server',
    this.portField = 'port',
    this.protocolField = 'type',
    this.defaultProtocol = 'trojan',
    this.uuidField = 'uuid',
    this.passwordField = 'password',
    this.methodField = 'cipher',
    this.usernameField = 'username',
  });

  final String id;
  final String name;

  /// Dot path to the node list inside the payload root; empty =
  /// root list, or the first of proxies/nodes/servers/outbounds/
  /// items/data found at the root.
  final String listPath;
  final String nameField;
  final String serverField;
  final String portField;
  final String protocolField;

  /// Protocol used when [protocolField] is absent on an entry.
  final String defaultProtocol;
  final String uuidField;
  final String passwordField;
  final String methodField;
  final String usernameField;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'listPath': listPath,
        'nameField': nameField,
        'serverField': serverField,
        'portField': portField,
        'protocolField': protocolField,
        'defaultProtocol': defaultProtocol,
        'uuidField': uuidField,
        'passwordField': passwordField,
        'methodField': methodField,
        'usernameField': usernameField,
      };

  factory CustomImportTemplate.fromJson(Map<String, dynamic> json) {
    String s(String key, String fallback) {
      final String v = (json[key] ?? '').toString().trim();
      return v.isEmpty ? fallback : v;
    }

    return CustomImportTemplate(
      id: (json['id'] ?? '').toString(),
      name: s('name', '自定义模板'),
      listPath: (json['listPath'] ?? '').toString().trim(),
      nameField: s('nameField', 'name'),
      serverField: s('serverField', 'server'),
      portField: s('portField', 'port'),
      protocolField: s('protocolField', 'type'),
      defaultProtocol: s('defaultProtocol', 'trojan'),
      uuidField: s('uuidField', 'uuid'),
      passwordField: s('passwordField', 'password'),
      methodField: s('methodField', 'cipher'),
      usernameField: s('usernameField', 'username'),
    );
  }
}

/// A remote subscription and the nodes last fetched from it.
class Subscription {
  Subscription({
    required this.id,
    required this.name,
    required this.url,
    this.updateIntervalHours = 24,
    List<ProxyNode>? nodes,
    this.lastUpdatedAt,
    this.userAgent,
    this.requestFormat = ImportFormatChoice.auto,
    this.customTemplateId,
    this.lastImportMode = ImportMode.nodesOnly,
  }) : nodes = nodes ?? <ProxyNode>[];

  final String id;
  final String name;
  final String url;

  /// Auto-refresh period; 0 disables auto-refresh.
  final int updateIntervalHours;

  final List<ProxyNode> nodes;
  final DateTime? lastUpdatedAt;

  /// Custom User-Agent override for this subscription. Null uses
  /// the preset UA for [requestFormat]; a remembered working UA
  /// from a fallback retry is stored here too.
  final String? userAgent;

  /// Requested payload shape, remembered for updates so the same
  /// User-Agent preset is sent every fetch.
  final ImportFormatChoice requestFormat;

  /// Saved custom template to parse with when [requestFormat] is
  /// [ImportFormatChoice.custom].
  final String? customTemplateId;

  /// Last import mode chosen for this subscription; default for updates.
  final ImportMode lastImportMode;

  Subscription copyWith({
    String? name,
    String? url,
    int? updateIntervalHours,
    List<ProxyNode>? nodes,
    DateTime? lastUpdatedAt,
    String? userAgent,
    bool clearUserAgent = false,
    ImportFormatChoice? requestFormat,
    String? customTemplateId,
    bool clearCustomTemplateId = false,
    ImportMode? lastImportMode,
  }) =>
      Subscription(
        id: id,
        name: name ?? this.name,
        url: url ?? this.url,
        updateIntervalHours: updateIntervalHours ?? this.updateIntervalHours,
        nodes: nodes ?? this.nodes,
        lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
        userAgent: clearUserAgent ? null : (userAgent ?? this.userAgent),
        requestFormat: requestFormat ?? this.requestFormat,
        customTemplateId: clearCustomTemplateId
            ? null
            : (customTemplateId ?? this.customTemplateId),
        lastImportMode: lastImportMode ?? this.lastImportMode,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'url': url,
        'updateIntervalHours': updateIntervalHours,
        'nodes': nodes.map((n) => n.toJson()).toList(),
        if (lastUpdatedAt != null)
          'lastUpdatedAt': lastUpdatedAt!.toIso8601String(),
        if (userAgent != null) 'userAgent': userAgent,
        'requestFormat': requestFormat.name,
        if (customTemplateId != null) 'customTemplateId': customTemplateId,
        'lastImportMode': lastImportMode.name,
      };

  factory Subscription.fromJson(Map<String, dynamic> json) => Subscription(
        id: _str(json['id']),
        name: _str(json['name']),
        url: _str(json['url']),
        updateIntervalHours: _int(json['updateIntervalHours'], 24),
        nodes: (json['nodes'] is List)
            ? (json['nodes'] as List)
                .whereType<Map>()
                .map((e) => ProxyNode.fromJson(_map(e)))
                .toList()
            : <ProxyNode>[],
        lastUpdatedAt: DateTime.tryParse(_str(json['lastUpdatedAt'])),
        userAgent: _strOrNull(json['userAgent']),
        requestFormat:
            ImportFormatChoice.fromWire(_strOrNull(json['requestFormat'])),
        customTemplateId: _strOrNull(json['customTemplateId']),
        lastImportMode: ImportMode.fromWire(_strOrNull(json['lastImportMode'])),
      );
}

// ---------------------------------------------------------------------------
// Four-layer routing model
// ---------------------------------------------------------------------------

/// How the conditions of a [FlowClass] combine.
///
/// [or]: any condition group hits (the compiler emits one route rule
/// per matcher field; values inside one list are OR as in sing-box).
/// This is the default and matches how preset classes mix rule-sets
/// with hand-written suffixes. [and]: every non-empty field must hit
/// (the compiler nests one sub-rule per field in a sing-box
/// `logical` rule — a flat default rule would OR its address
/// fields together in the kernel).
enum FlowLogic { or, and }

/// Layer 1 — match conditions describing a class of traffic.
///
/// Every non-empty field contributes a sing-box route-rule matcher;
/// field groups combine per [logic] (OR by default), values within
/// one list always combine with OR. An all-empty class matches
/// everything (catch-all).
class FlowClass {
  FlowClass({
    required this.id,
    required this.name,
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
    List<String>? wifiSsids,
    List<String>? sourceIpCidrs,
    List<int>? sourcePorts,
    this.ipIsPrivate,
    this.logic = FlowLogic.or,
    this.invert = false,
  })  : domains = domains ?? <String>[],
        domainSuffixes = domainSuffixes ?? <String>[],
        domainKeywords = domainKeywords ?? <String>[],
        domainRegexes = domainRegexes ?? <String>[],
        ipCidrs = ipCidrs ?? <String>[],
        ports = ports ?? <int>[],
        portRanges = portRanges ?? <String>[],
        processNames = processNames ?? <String>[],
        processPaths = processPaths ?? <String>[],
        packageNames = packageNames ?? <String>[],
        protocols = protocols ?? <String>[],
        networks = networks ?? <String>[],
        ruleSetTags = ruleSetTags ?? <String>[],
        wifiSsids = wifiSsids ?? <String>[],
        sourceIpCidrs = sourceIpCidrs ?? <String>[],
        sourcePorts = sourcePorts ?? <int>[];

  final String id;
  final String name;

  /// Exact domains (`domain`).
  final List<String> domains;

  /// Domain suffixes (`domain_suffix`), e.g. `openai.com`.
  final List<String> domainSuffixes;

  /// Domain keywords (`domain_keyword`).
  final List<String> domainKeywords;

  /// Domain regexes (`domain_regex`).
  final List<String> domainRegexes;

  /// Destination CIDRs (`ip_cidr`), v4 and/or v6.
  final List<String> ipCidrs;

  /// Destination ports (`port`).
  final List<int> ports;

  /// Destination port ranges (`port_range`), sing-box syntax `1000:2000`.
  final List<String> portRanges;

  /// Process names (`process_name`); desktop / rooted Android only.
  final List<String> processNames;

  /// Process paths (`process_path`).
  final List<String> processPaths;

  /// Android package names (`package_name`) — per-app routing.
  final List<String> packageNames;

  /// Sniffed application protocols (`protocol`): dns, tls, http, quic,
  /// stun, bittorrent, ...
  final List<String> protocols;

  /// Transport networks (`network`): `tcp`, `udp`.
  final List<String> networks;

  /// Tags of [RuleSetRef]s declared on the profile (`rule_set`).
  final List<String> ruleSetTags;

  /// Wi-Fi SSIDs (`wifi_ssid`); Android needs location permission to
  /// read the current SSID, otherwise this never matches.
  final List<String> wifiSsids;

  /// Source CIDRs (`source_ip_cidr`), e.g. a LAN segment.
  final List<String> sourceIpCidrs;

  /// Source ports (`source_port`).
  final List<int> sourcePorts;

  /// Match private destination IPs (`ip_is_private`); null = unset.
  final bool? ipIsPrivate;

  /// How condition groups combine; see [FlowLogic].
  final FlowLogic logic;

  /// Invert the whole match (`invert`): NOT of the [logic]
  /// combination of every condition group. Multi-group classes
  /// compile to a `logical` rule carrying the invert, so the
  /// kernel inverts the class logic, not its own field grouping.
  final bool invert;

  /// Number of non-empty condition groups.
  int get conditionCount => <bool>[
        domains.isNotEmpty,
        domainSuffixes.isNotEmpty,
        domainKeywords.isNotEmpty,
        domainRegexes.isNotEmpty,
        ipCidrs.isNotEmpty,
        ports.isNotEmpty,
        portRanges.isNotEmpty,
        processNames.isNotEmpty,
        processPaths.isNotEmpty,
        packageNames.isNotEmpty,
        protocols.isNotEmpty,
        networks.isNotEmpty,
        ruleSetTags.isNotEmpty,
        wifiSsids.isNotEmpty,
        sourceIpCidrs.isNotEmpty,
        sourcePorts.isNotEmpty,
        ipIsPrivate != null,
      ].where((bool b) => b).length;

  FlowClass copyWith({
    String? id,
    String? name,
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
    List<String>? wifiSsids,
    List<String>? sourceIpCidrs,
    List<int>? sourcePorts,
    bool? ipIsPrivate,
    bool clearIpIsPrivate = false,
    FlowLogic? logic,
    bool? invert,
  }) =>
      FlowClass(
        id: id ?? this.id,
        name: name ?? this.name,
        domains: domains ?? this.domains,
        domainSuffixes: domainSuffixes ?? this.domainSuffixes,
        domainKeywords: domainKeywords ?? this.domainKeywords,
        domainRegexes: domainRegexes ?? this.domainRegexes,
        ipCidrs: ipCidrs ?? this.ipCidrs,
        ports: ports ?? this.ports,
        portRanges: portRanges ?? this.portRanges,
        processNames: processNames ?? this.processNames,
        processPaths: processPaths ?? this.processPaths,
        packageNames: packageNames ?? this.packageNames,
        protocols: protocols ?? this.protocols,
        networks: networks ?? this.networks,
        ruleSetTags: ruleSetTags ?? this.ruleSetTags,
        wifiSsids: wifiSsids ?? this.wifiSsids,
        sourceIpCidrs: sourceIpCidrs ?? this.sourceIpCidrs,
        sourcePorts: sourcePorts ?? this.sourcePorts,
        ipIsPrivate:
            clearIpIsPrivate ? null : (ipIsPrivate ?? this.ipIsPrivate),
        logic: logic ?? this.logic,
        invert: invert ?? this.invert,
      );

  bool get isCatchAll =>
      domains.isEmpty &&
      domainSuffixes.isEmpty &&
      domainKeywords.isEmpty &&
      domainRegexes.isEmpty &&
      ipCidrs.isEmpty &&
      ports.isEmpty &&
      portRanges.isEmpty &&
      processNames.isEmpty &&
      processPaths.isEmpty &&
      packageNames.isEmpty &&
      protocols.isEmpty &&
      networks.isEmpty &&
      ruleSetTags.isEmpty &&
      wifiSsids.isEmpty &&
      sourceIpCidrs.isEmpty &&
      sourcePorts.isEmpty &&
      ipIsPrivate == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'domains': domains,
        'domainSuffixes': domainSuffixes,
        'domainKeywords': domainKeywords,
        'domainRegexes': domainRegexes,
        'ipCidrs': ipCidrs,
        'ports': ports,
        'portRanges': portRanges,
        'processNames': processNames,
        'processPaths': processPaths,
        'packageNames': packageNames,
        'protocols': protocols,
        'networks': networks,
        'ruleSetTags': ruleSetTags,
        'wifiSsids': wifiSsids,
        'sourceIpCidrs': sourceIpCidrs,
        'sourcePorts': sourcePorts,
        'ipIsPrivate': ipIsPrivate,
        'logic': logic.name,
        'invert': invert,
      };

  factory FlowClass.fromJson(Map<String, dynamic> json) => FlowClass(
        id: _str(json['id']),
        name: _str(json['name']),
        domains: _strList(json['domains']),
        domainSuffixes: _strList(json['domainSuffixes']),
        domainKeywords: _strList(json['domainKeywords']),
        domainRegexes: _strList(json['domainRegexes']),
        ipCidrs: _strList(json['ipCidrs']),
        ports: _intList(json['ports']),
        portRanges: _strList(json['portRanges']),
        processNames: _strList(json['processNames']),
        processPaths: _strList(json['processPaths']),
        packageNames: _strList(json['packageNames']),
        protocols: _strList(json['protocols']),
        networks: _strList(json['networks']),
        ruleSetTags: _strList(json['ruleSetTags']),
        wifiSsids: _strList(json['wifiSsids']),
        sourceIpCidrs: _strList(json['sourceIpCidrs']),
        sourcePorts: _intList(json['sourcePorts']),
        ipIsPrivate:
            json['ipIsPrivate'] is bool ? json['ipIsPrivate'] as bool : null,
        // Profiles saved before logic existed mixed rule-sets with
        // suffixes intending OR; default to or for compatibility.
        logic: json['logic'] == 'and' ? FlowLogic.and : FlowLogic.or,
        invert: _bool(json['invert']),
      );
}

/// Layer 2 — what happens to matched traffic.
enum FlowActionType {
  /// Send through the policy's exit pool.
  route,

  /// Send directly (`direct` outbound).
  direct,

  /// Reject the connection (sing-box reject route action).
  block,

  /// Reject with a route-rule `reject` action (preferred on sing-box
  /// >= 1.11; replies RST / ICMP unreachable, or drops).
  reject,

  /// Hand to the internal DNS module (`hijack-dns` action).
  dns;

  static FlowActionType fromWire(String? raw) {
    for (final v in FlowActionType.values) {
      if (v.name == raw) return v;
    }
    return FlowActionType.route;
  }
}

class FlowAction {
  const FlowAction(this.type, {this.rejectMethod});

  const FlowAction.route() : this(FlowActionType.route);
  const FlowAction.direct() : this(FlowActionType.direct);
  const FlowAction.block() : this(FlowActionType.block);
  const FlowAction.reject({String? method})
      : this(FlowActionType.reject, rejectMethod: method);
  const FlowAction.dns() : this(FlowActionType.dns);

  final FlowActionType type;

  /// sing-box reject method: `default` (RST / ICMP unreachable) or `drop`.
  final String? rejectMethod;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': type.name,
        if (rejectMethod != null) 'rejectMethod': rejectMethod,
      };

  factory FlowAction.fromJson(Map<String, dynamic> json) => FlowAction(
        FlowActionType.fromWire(_strOrNull(json['type'])),
        rejectMethod: _strOrNull(json['rejectMethod']),
      );
}

/// [ExitPool.selectedNodeId] sentinel: the DIRECT member is picked.
const String kDirectMemberId = '__direct__';

/// [ExitPool.selectedNodeId] sentinel: the REJECT member is picked.
const String kRejectMemberId = '__reject__';

/// Layer 4 — a set of nodes traffic can leave through.
///
/// Membership is [nodeIds] plus the dynamic set: every node
/// matching the pool's dynamic conditions (see
/// [poolDynamicMatches]). With no condition beyond the legacy
/// ones that is every node ([includeAll]) or every node whose
/// [ProxyNode.region] is in [regionFilter]; the extended
/// conditions （来源/协议/名称/地区/排除倍率） intersect. Explicit
/// picks always join; [excludedNodeIds] always removes.
///
/// When [chainNodeIds] is non-empty the pool is a proxy chain
/// （代理链） instead: traffic enters the first hop and each hop
/// dials through the previous one, leaving from the last hop.
/// By convention [nodeIds] then mirrors [chainNodeIds] so member
/// counting / display keep working unchanged.
class ExitPool {
  ExitPool({
    required this.id,
    required this.name,
    List<String>? nodeIds,
    List<String>? regionFilter,
    List<String>? excludedNodeIds,
    List<String>? chainNodeIds,
    List<String>? sourceSubscriptionIds,
    List<String>? protocolFilter,
    List<String>? nameKeywords,
    List<String>? nameExcludeKeywords,
    this.excludeMultiplierAbove,
    this.includeAll = false,
    this.includeDirect = false,
    this.includeReject = false,
    this.selectorType = SelectorType.auto,
    this.selectedNodeId,
    this.sourceSubscriptionId,
    String? urltestUrl,
  })  : urltestUrl = _normalizedUrltestUrl(urltestUrl),
        nodeIds = nodeIds ?? <String>[],
        regionFilter = regionFilter ?? <String>[],
        excludedNodeIds = excludedNodeIds ?? <String>[],
        chainNodeIds = chainNodeIds ?? <String>[],
        sourceSubscriptionIds = sourceSubscriptionIds ?? <String>[],
        protocolFilter = protocolFilter ?? <String>[],
        nameKeywords = nameKeywords ?? <String>[],
        nameExcludeKeywords = nameExcludeKeywords ?? <String>[];

  final String id;
  final String name;
  final List<String> nodeIds;

  /// Ordered hop node ids for a proxy chain （代理链）: hop 1 is
  /// dialed directly, hop i+1 is dialed through hop i, and traffic
  /// exits from the last hop. Empty (the default) = ordinary pool.
  /// Any unknown / WireGuard / duplicate hop breaks the whole
  /// chain in the compiler (fallback / reject); it never skips
  /// the hop or degrades to ordinary pool behaviour.
  final List<String> chainNodeIds;

  /// Whether this pool is configured as a proxy chain.
  bool get isChain => chainNodeIds.isNotEmpty;

  /// Region codes (`HK`, `JP`, ...) whose nodes join the pool.
  final List<String> regionFilter;

  /// Dynamic condition — 来源： subscription ids whose nodes join
  /// dynamically; the sentinel [kManualSourceId] matches manual
  /// nodes (no subscription). Empty = any source.
  final List<String> sourceSubscriptionIds;

  /// Dynamic condition — 协议： [ProxyProtocol.wireName] values.
  /// Empty = any protocol.
  final List<String> protocolFilter;

  /// Dynamic condition — 名称包含： case-insensitive substrings,
  /// any one matches. Empty = any name.
  final List<String> nameKeywords;

  /// Dynamic condition — 名称排除： a node whose name contains
  /// any of these never joins dynamically (explicit picks still
  /// join; use [excludedNodeIds] to remove those too).
  final List<String> nameExcludeKeywords;

  /// Dynamic condition — 排除倍率： nodes whose name multiplier
  /// (see [nodeNameMultiplier]) exceeds this never join
  /// dynamically. Null = no multiplier cap.
  final double? excludeMultiplierAbove;

  /// Whether any extended dynamic condition is set (beyond the
  /// legacy [includeAll] / [regionFilter]).
  bool get hasDynamicConditions =>
      sourceSubscriptionIds.isNotEmpty ||
      protocolFilter.isNotEmpty ||
      nameKeywords.isNotEmpty ||
      nameExcludeKeywords.isNotEmpty ||
      excludeMultiplierAbove != null;

  /// Whether the pool has any dynamic membership definition.
  bool get hasDynamicMembership =>
      includeAll || regionFilter.isNotEmpty || hasDynamicConditions;

  /// Node ids removed from membership even when [nodeIds],
  /// [regionFilter] or [includeAll] would include them.
  final List<String> excludedNodeIds;

  /// Pool contains every known node (the usual "Proxy" pool).
  final bool includeAll;

  /// DIRECT is a selectable member (Clash select groups commonly
  /// offer it next to nodes, e.g. 漏网之鱼 / 广告拦截）. Compiles to
  /// the `direct` outbound inside the group; selected via
  /// [kDirectMemberId] as [selectedNodeId].
  final bool includeDirect;

  /// REJECT is a selectable member. sing-box has no reject
  /// outbound, so a manual pool pinned to [kRejectMemberId]
  /// compiles its policies to the reject route action instead.
  final bool includeReject;

  /// How this pool picks its node. Lives on the pool (not only on
  /// policies) so the final pool of presets like 全局代理 — which no
  /// policy binds — still has an editable selector.
  final SelectorType selectorType;
  final String? selectedNodeId;

  /// Subscription this pool was imported from (nodes+pools /
  /// full-strategy imports), null for built-in and user-made
  /// pools. A re-import/update from the same subscription
  /// replaces its pools in place instead of appending suffixed
  /// duplicates every time.
  final String? sourceSubscriptionId;

  /// This pool's own urltest probe URL （本池测速网址）. Null or
  /// empty (normalised to null) follows the global
  /// `AppSettings.probeUrl`; a non-empty value wins over the
  /// global one for every urltest group compiled from this pool
  /// (the pool outbound itself and policy/chain clones of it).
  /// Interval / tolerance have no per-pool override: those stay
  /// global per selector mode. A malformed value is kept as
  /// stored (so the editor can show and fix it) but the compiler
  /// falls back to the global URL and validation warns.
  final String? urltestUrl;

  static String? _normalizedUrltestUrl(String? raw) {
    final String trimmed = (raw ?? '').trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Whether [raw] is a usable probe URL: http(s) with a host.
  static bool isValidProbeUrl(String? raw) {
    final Uri? uri = Uri.tryParse((raw ?? '').trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// Effective probe URL for this pool given the [globalProbeUrl]
  /// setting: the pool's own valid URL first, then a valid
  /// global, else [fallback] (the compiler's default URL).
  String effectiveUrltestUrl(String globalProbeUrl, {String fallback = ''}) {
    if (isValidProbeUrl(urltestUrl)) return urltestUrl!.trim();
    final String global = globalProbeUrl.trim();
    if (isValidProbeUrl(global)) return global;
    return fallback;
  }

  ExitPool copyWith({
    String? name,
    List<String>? nodeIds,
    List<String>? regionFilter,
    List<String>? excludedNodeIds,
    List<String>? chainNodeIds,
    List<String>? sourceSubscriptionIds,
    List<String>? protocolFilter,
    List<String>? nameKeywords,
    List<String>? nameExcludeKeywords,
    double? excludeMultiplierAbove,
    bool clearExcludeMultiplierAbove = false,
    bool? includeAll,
    bool? includeDirect,
    bool? includeReject,
    SelectorType? selectorType,
    String? selectedNodeId,
    bool clearSelectedNodeId = false,
    String? sourceSubscriptionId,
    bool clearSourceSubscriptionId = false,
    String? urltestUrl,
    bool clearUrltestUrl = false,
  }) {
    return ExitPool(
      id: id,
      name: name ?? this.name,
      nodeIds: nodeIds ?? List<String>.of(this.nodeIds),
      regionFilter: regionFilter ?? List<String>.of(this.regionFilter),
      excludedNodeIds: excludedNodeIds ?? List<String>.of(this.excludedNodeIds),
      chainNodeIds: chainNodeIds ?? List<String>.of(this.chainNodeIds),
      sourceSubscriptionIds:
          sourceSubscriptionIds ?? List<String>.of(this.sourceSubscriptionIds),
      protocolFilter: protocolFilter ?? List<String>.of(this.protocolFilter),
      nameKeywords: nameKeywords ?? List<String>.of(this.nameKeywords),
      nameExcludeKeywords:
          nameExcludeKeywords ?? List<String>.of(this.nameExcludeKeywords),
      excludeMultiplierAbove: clearExcludeMultiplierAbove
          ? null
          : (excludeMultiplierAbove ?? this.excludeMultiplierAbove),
      includeAll: includeAll ?? this.includeAll,
      includeDirect: includeDirect ?? this.includeDirect,
      includeReject: includeReject ?? this.includeReject,
      selectorType: selectorType ?? this.selectorType,
      selectedNodeId:
          clearSelectedNodeId ? null : (selectedNodeId ?? this.selectedNodeId),
      sourceSubscriptionId: clearSourceSubscriptionId
          ? null
          : (sourceSubscriptionId ?? this.sourceSubscriptionId),
      // clearUrltestUrl （清空跟随全局） wins over a passed value;
      // an empty/blank passed value also normalises to null.
      urltestUrl: clearUrltestUrl ? null : (urltestUrl ?? this.urltestUrl),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'nodeIds': nodeIds,
        'regionFilter': regionFilter,
        if (excludedNodeIds.isNotEmpty) 'excludedNodeIds': excludedNodeIds,
        // Omitted when empty so ordinary pools serialise exactly as
        // before chains existed; fromJson defaults a missing key
        // to an empty list for the reverse direction.
        if (chainNodeIds.isNotEmpty) 'chainNodeIds': chainNodeIds,
        'includeAll': includeAll,
        if (includeDirect) 'includeDirect': true,
        if (includeReject) 'includeReject': true,
        'selectorType': selectorType.name,
        if (selectedNodeId != null) 'selectedNodeId': selectedNodeId,
        if (sourceSubscriptionId != null)
          'sourceSubscriptionId': sourceSubscriptionId,
        if (sourceSubscriptionIds.isNotEmpty)
          'sourceSubscriptionIds': sourceSubscriptionIds,
        if (protocolFilter.isNotEmpty) 'protocolFilter': protocolFilter,
        if (nameKeywords.isNotEmpty) 'nameKeywords': nameKeywords,
        if (nameExcludeKeywords.isNotEmpty)
          'nameExcludeKeywords': nameExcludeKeywords,
        if (excludeMultiplierAbove != null)
          'excludeMultiplierAbove': excludeMultiplierAbove,
        // Omitted when following the global probe URL, so pools
        // without an own URL serialise exactly as before.
        if (urltestUrl != null) 'urltestUrl': urltestUrl,
      };

  factory ExitPool.fromJson(Map<String, dynamic> json) => ExitPool(
        id: _str(json['id']),
        name: _str(json['name']),
        nodeIds: _strList(json['nodeIds']),
        regionFilter: _strList(json['regionFilter']),
        excludedNodeIds: _strList(json['excludedNodeIds']),
        chainNodeIds: _strList(json['chainNodeIds']),
        includeAll: _bool(json['includeAll']),
        includeDirect: _bool(json['includeDirect']),
        includeReject: _bool(json['includeReject']),
        selectorType: SelectorType.fromWire(_strOrNull(json['selectorType'])),
        selectedNodeId: _strOrNull(json['selectedNodeId']),
        sourceSubscriptionId: _strOrNull(json['sourceSubscriptionId']),
        sourceSubscriptionIds: _strList(json['sourceSubscriptionIds']),
        protocolFilter: _strList(json['protocolFilter']),
        nameKeywords: _strList(json['nameKeywords']),
        nameExcludeKeywords: _strList(json['nameExcludeKeywords']),
        excludeMultiplierAbove: json['excludeMultiplierAbove'] is num
            ? (json['excludeMultiplierAbove'] as num).toDouble()
            : double.tryParse(_str(json['excludeMultiplierAbove'])),
        // Per-pool probe URL is restored: empty/missing follows
        // the global AppSettings.probeUrl. Legacy per-pool
        // urltestIntervalSeconds / urltestToleranceMs keys stay
        // ignored: interval / tolerance are global per mode.
        urltestUrl: _strOrNull(json['urltestUrl']),
      );
}

/// [ExitPool.sourceSubscriptionIds] sentinel matching manual
/// nodes (no owning subscription).
const String kManualSourceId = '__manual__';

/// Whether [node] joins [pool] through its dynamic conditions
/// （来源/协议/名称/地区/排除倍率）, ignoring explicit picks and
/// exclusions. Condition groups intersect (AND); values inside a
/// group union (OR). Legacy pools keep their exact meaning:
/// [ExitPool.includeAll] alone (or with only a region filter,
/// which the old union semantics made redundant) matches every
/// node, and a lone region filter matches by region. As soon as
/// an extended condition is set, every set group — region
/// included — must match, so “全部 + trojan + 排除 2 倍以上”
/// reads the way the editor shows it.
bool poolDynamicMatches(ExitPool pool, ProxyNode node) {
  if (!pool.hasDynamicMembership) return false;
  if (!pool.hasDynamicConditions) {
    if (pool.includeAll) return true;
    final String? region = node.region;
    return region != null &&
        pool.regionFilter
            .any((String r) => r.toUpperCase() == region.toUpperCase());
  }
  if (pool.sourceSubscriptionIds.isNotEmpty &&
      !pool.sourceSubscriptionIds
          .contains(node.subscriptionId ?? kManualSourceId)) {
    return false;
  }
  if (pool.protocolFilter.isNotEmpty &&
      !pool.protocolFilter.any((String p) =>
          ProxyProtocol.fromWire(p) == node.protocol ||
          p.toLowerCase() == node.protocol.wireName)) {
    return false;
  }
  if (pool.regionFilter.isNotEmpty) {
    final String? region = node.region;
    if (region == null ||
        !pool.regionFilter
            .any((String r) => r.toUpperCase() == region.toUpperCase())) {
      return false;
    }
  }
  final String name = node.name.toLowerCase();
  final List<String> include = pool.nameKeywords
      .map((String k) => k.trim().toLowerCase())
      .where((String k) => k.isNotEmpty)
      .toList();
  if (include.isNotEmpty && !include.any(name.contains)) return false;
  if (pool.nameExcludeKeywords.any((String k) =>
      k.trim().isNotEmpty && name.contains(k.trim().toLowerCase()))) {
    return false;
  }
  final double? cap = pool.excludeMultiplierAbove;
  if (cap != null) {
    final double multiplier = nodeNameMultiplier(node.name) ?? 1;
    if (multiplier > cap) return false;
  }
  return true;
}

/// How a pool picks its current node. sing-box natively offers `selector`
/// (manual) and `urltest` (lowest latency). Every non-manual mode
/// compiles to urltest and differs only in probe interval /
/// switch tolerance: smart has no kernel-side scoring, failover
/// is not ordered first-healthy, and loadBalance does not spread
/// connections (see compiler.dart).
enum SelectorType {
  /// urltest: lowest measured latency wins.
  auto,

  /// urltest with the smart interval / tolerance settings
  /// （智能）: still lowest-latency selection in the kernel; the
  /// app-side smart score is a display prediction only.
  smart,

  /// selector: user-picked node ([FlowPolicy.selectedNodeId]).
  manual,

  /// urltest with the failover interval and zero tolerance:
  /// lowest latency wins at each check; not ordered failover
  /// and it does not stick to the first healthy member.
  failover,

  /// urltest with the load-balance interval / tolerance; no
  /// native sing-box load balancer, so connections are not
  /// spread across members.
  loadBalance;

  static SelectorType fromWire(String? raw) {
    for (final v in SelectorType.values) {
      if (v.name == raw) return v;
    }
    return SelectorType.auto;
  }
}

/// One hop of a chain （链式代理的一跳）: how this stage of the
/// dial path is fronted. The same four choices repeat per hop,
/// for a rule's chain and for a node's upstream chain alike.
///
/// Dial order is list order: 本机 → 跳1 → 跳2 → … → 出口 → 目标.
/// Each concrete hop (node / pool) dials through the previous
/// hop; the first concrete hop dials as itself (its own front,
/// if any, applies). An [inherit] hop inserts the following
/// stage's own front (dialer-proxy) as a hop; a [none] hop adds
/// nothing. With no hops at all the chain is off: a rule then
/// follows exit nodes' own fronts, a node follows its own.
enum ChainFrontMode {
  /// This hop adds no front; dialing passes through it. A chain
  /// of only none hops clones exit members detour-free, so their
  /// own fronts do not apply.
  none,

  /// This hop is the following stage's own front (the exit
  /// node's / next hop node's dialer-proxy front). No own front
  /// means this hop adds nothing.
  inherit,

  /// One chosen node is this hop.
  node,

  /// A whole exit pool is this hop, picking by its own selector
  /// mode （自动 / 智能 / 手动 / …).
  pool,
}

/// One configured chain hop. Exactly one of [poolId] / [nodeId]
/// is set, matching [mode]; none/inherit hops carry neither.
class ChainHop {
  const ChainHop.none()
      : mode = ChainFrontMode.none,
        poolId = null,
        nodeId = null;
  const ChainHop.inherit()
      : mode = ChainFrontMode.inherit,
        poolId = null,
        nodeId = null;
  const ChainHop.node(String id)
      : mode = ChainFrontMode.node,
        poolId = null,
        nodeId = id;
  const ChainHop.pool(String id)
      : mode = ChainFrontMode.pool,
        poolId = id,
        nodeId = null;

  final ChainFrontMode mode;
  final String? poolId;
  final String? nodeId;

  bool get isConcrete =>
      mode == ChainFrontMode.node || mode == ChainFrontMode.pool;

  /// Stable encoding for snapshots / hashes / equality keys.
  String get encode => '${mode.name}:${poolId ?? ''}:${nodeId ?? ''}';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode.name,
        if (poolId != null) 'poolId': poolId,
        if (nodeId != null) 'nodeId': nodeId,
      };

  /// Parses one hop; null when the mode is unknown or a
  /// node/pool hop carries no id (a damaged entry is dropped,
  /// never guessed at).
  static ChainHop? fromJson(Map<String, dynamic> json) {
    final String? poolId = _strOrNull(json['poolId']);
    final String? nodeId = _strOrNull(json['nodeId']);
    return switch (_strOrNull(json['mode'])) {
      'none' => const ChainHop.none(),
      'inherit' => const ChainHop.inherit(),
      'node' => nodeId == null ? null : ChainHop.node(nodeId),
      'pool' => poolId == null ? null : ChainHop.pool(poolId),
      _ => null,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is ChainHop &&
      other.mode == mode &&
      other.poolId == poolId &&
      other.nodeId == nodeId;

  @override
  int get hashCode => Object.hash(mode, poolId, nodeId);

  @override
  String toString() => 'ChainHop($encode)';
}

/// Parses a stored hop list, dropping damaged entries.
List<ChainHop> chainHopsFromJson(Object? raw) => <ChainHop>[
      if (raw is List)
        for (final Object? entry in raw)
          if (entry is Map)
            if (ChainHop.fromJson(
              entry.map((k, v) => MapEntry(k.toString(), v)),
            )
                case final ChainHop hop)
              hop,
    ];

/// Parses the node-id -> hops map (node upstream chains).
Map<String, List<ChainHop>> nodeChainHopsFromJson(Object? raw) =>
    <String, List<ChainHop>>{
      if (raw is Map)
        for (final MapEntry<dynamic, dynamic> e in raw.entries)
          if (chainHopsFromJson(e.value) case final List<ChainHop> hops
              when hops.isNotEmpty)
            e.key.toString(): hops,
    };

/// Legacy single-front wiring as a one-hop chain: the old
/// `chainPoolId` / `chainNodeId` / `chainFrontNone` keys (and a
/// node's old single detour) migrate to exactly one hop.
List<ChainHop> legacyChainHops({
  String? chainPoolId,
  String? chainNodeId,
  bool chainFrontNone = false,
}) =>
    <ChainHop>[
      if (chainNodeId != null)
        ChainHop.node(chainNodeId)
      else if (chainPoolId != null)
        ChainHop.pool(chainPoolId)
      else if (chainFrontNone)
        const ChainHop.none(),
    ];

/// Layer 3 — binds a [FlowClass] + [FlowAction] to an [ExitPool] and a
/// selector strategy. Policies are evaluated top-down; first match wins.
class FlowPolicy {
  FlowPolicy({
    required this.id,
    required this.name,
    required this.flowClass,
    this.action = const FlowAction.route(),
    this.poolId,
    this.selectorType = SelectorType.auto,
    this.selectedNodeId,
    this.enabled = true,
    this.priority = 0,
    List<ChainHop>? chainHops,
    String? chainPoolId,
    String? chainNodeId,
    bool chainFrontNone = false,
    this.logHits = true,
    this.fallbackPoolId,
    this.fallbackDirect = false,
  }) : chainHops = List<ChainHop>.unmodifiable(
          chainHops ??
              legacyChainHops(
                chainPoolId: chainPoolId,
                chainNodeId: chainNodeId,
                chainFrontNone: chainFrontNone,
              ),
        );

  final String id;
  final String name;
  final FlowClass flowClass;

  /// Higher matches first; equal priorities keep list order.
  final int priority;
  final FlowAction action;

  /// Target [ExitPool.id]; required when [action] is
  /// [FlowActionType.route], ignored otherwise.
  final String? poolId;

  final SelectorType selectorType;

  /// Manually chosen node for [SelectorType.manual] (selector `default`).
  final String? selectedNodeId;

  final bool enabled;

  /// Chain hops in dial order （本机 → 跳1 → … → 出口）; empty =
  /// chain off, exit nodes' own fronts apply as before. Legacy
  /// single-front keys migrate to one hop (see [legacyChainHops])
  /// and a one-hop chain still mirrors them back on save, so
  /// older builds keep reading single-hop rules.
  final List<ChainHop> chainHops;

  bool get chainEnabled => chainHops.isNotEmpty;

  /// True when every hop is none: exit members compile
  /// detour-free under `<policy>出口` instead of `<policy>二跳`.
  bool get chainAllNone =>
      chainHops.isNotEmpty &&
      chainHops.every((ChainHop h) => h.mode == ChainFrontMode.none);

  /// Legacy single-hop views (null/false unless the chain is
  /// exactly that one hop). Multi-hop chains report null here;
  /// use [chainHops] / [hopPoolIds] for reference checks.
  String? get chainPoolId =>
      chainHops.length == 1 && chainHops.single.mode == ChainFrontMode.pool
          ? chainHops.single.poolId
          : null;
  String? get chainNodeId =>
      chainHops.length == 1 && chainHops.single.mode == ChainFrontMode.node
          ? chainHops.single.nodeId
          : null;
  bool get chainFrontNone =>
      chainHops.length == 1 && chainHops.single.mode == ChainFrontMode.none;

  /// Every pool / node referenced by a hop, in hop order.
  List<String> get hopPoolIds => <String>[
        for (final ChainHop hop in chainHops)
          if (hop.poolId != null) hop.poolId!,
      ];
  List<String> get hopNodeIds => <String>[
        for (final ChainHop hop in chainHops)
          if (hop.nodeId != null) hop.nodeId!,
      ];

  /// Whether hits of this policy are recorded in hit analysis.
  final bool logHits;

  /// Per-policy fallback exit, used when this policy's pool /
  /// chain has no usable exit. Null + [fallbackDirect] false =
  /// follow the global final （跟随全局兜底）: final-direct routes
  /// direct, a usable final pool routes there, an unusable
  /// final rejects. A specified [fallbackPoolId] that is
  /// missing / unusable rejects instead of becoming global.
  final String? fallbackPoolId;
  final bool fallbackDirect;

  FlowPolicy copyWith({
    String? name,
    FlowClass? flowClass,
    FlowAction? action,
    String? poolId,
    SelectorType? selectorType,
    String? selectedNodeId,
    bool clearSelectedNodeId = false,
    bool? enabled,
    int? priority,
    List<ChainHop>? chainHops,
    String? chainPoolId,
    bool clearChainPoolId = false,
    String? chainNodeId,
    bool clearChainNodeId = false,
    bool? chainFrontNone,
    bool? logHits,
    String? fallbackPoolId,
    bool clearFallback = false,
    bool? fallbackDirect,
  }) {
    // Legacy single-front params replace the whole chain with
    // one hop; clear flags drop hops of that mode. An explicit
    // [chainHops] wins over both.
    List<ChainHop> hops = chainHops ?? this.chainHops;
    if (chainHops == null) {
      if (chainNodeId != null) {
        hops = <ChainHop>[ChainHop.node(chainNodeId)];
      } else if (chainPoolId != null) {
        hops = <ChainHop>[ChainHop.pool(chainPoolId)];
      } else if (chainFrontNone == true) {
        hops = const <ChainHop>[ChainHop.none()];
      } else {
        if (clearChainPoolId) {
          hops = hops
              .where((ChainHop h) => h.mode != ChainFrontMode.pool)
              .toList();
        }
        if (clearChainNodeId) {
          hops = hops
              .where((ChainHop h) => h.mode != ChainFrontMode.node)
              .toList();
        }
        if (chainFrontNone == false) {
          hops = hops
              .where((ChainHop h) => h.mode != ChainFrontMode.none)
              .toList();
        }
      }
    }
    return FlowPolicy(
      id: id,
      name: name ?? this.name,
      flowClass: flowClass ?? this.flowClass,
      action: action ?? this.action,
      poolId: poolId ?? this.poolId,
      selectorType: selectorType ?? this.selectorType,
      selectedNodeId:
          clearSelectedNodeId ? null : (selectedNodeId ?? this.selectedNodeId),
      enabled: enabled ?? this.enabled,
      priority: priority ?? this.priority,
      chainHops: hops,
      logHits: logHits ?? this.logHits,
      fallbackPoolId:
          clearFallback ? null : (fallbackPoolId ?? this.fallbackPoolId),
      fallbackDirect:
          clearFallback ? false : (fallbackDirect ?? this.fallbackDirect),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'flowClass': flowClass.toJson(),
        'priority': priority,
        'action': action.toJson(),
        if (poolId != null) 'poolId': poolId,
        'selectorType': selectorType.name,
        if (selectedNodeId != null) 'selectedNodeId': selectedNodeId,
        'enabled': enabled,
        if (chainHops.isNotEmpty)
          'chainHops': chainHops.map((ChainHop h) => h.toJson()).toList(),
        // Legacy mirror for one-hop chains (older builds).
        if (chainPoolId != null) 'chainPoolId': chainPoolId,
        if (chainNodeId != null) 'chainNodeId': chainNodeId,
        if (chainFrontNone) 'chainFrontNone': true,
        if (!logHits) 'logHits': false,
        if (fallbackPoolId != null) 'fallbackPoolId': fallbackPoolId,
        if (fallbackDirect) 'fallbackDirect': true,
      };

  factory FlowPolicy.fromJson(Map<String, dynamic> json) => FlowPolicy(
        id: _str(json['id']),
        name: _str(json['name']),
        flowClass: FlowClass.fromJson(_map(json['flowClass'])),
        action: FlowAction.fromJson(_map(json['action'])),
        poolId: _strOrNull(json['poolId']),
        selectorType: SelectorType.fromWire(_strOrNull(json['selectorType'])),
        selectedNodeId: _strOrNull(json['selectedNodeId']),
        enabled: _bool(json['enabled'], true),
        chainHops: json['chainHops'] is List
            ? chainHopsFromJson(json['chainHops'])
            : null,
        chainPoolId: _strOrNull(json['chainPoolId']),
        chainNodeId: _strOrNull(json['chainNodeId']),
        chainFrontNone: _bool(json['chainFrontNone']),
        logHits: json['logHits'] != false,
        fallbackPoolId: _strOrNull(json['fallbackPoolId']),
        fallbackDirect: _bool(json['fallbackDirect']),
        priority:
            json['priority'] is num ? (json['priority'] as num).toInt() : 0,
      );
}

/// Where a newly created user policy belongs in the match order:
/// after the built-in guard policies （广告拦截 / 局域网直连） but
/// before the broad category policies （国内直连 / AI / 流媒体…).
/// Appending a specific user rule (per-app, a domain, …) behind
/// those broad rules meant it was shadowed by whichever category
/// claimed the traffic first — added, saved, and never matched.
int newPolicyInsertionIndex(List<FlowPolicy> policies) {
  int index = 0;
  while (index < policies.length &&
      (policies[index].id == 'policy-ads' ||
          policies[index].id == 'policy-private')) {
    index++;
  }
  return index;
}

/// Renumbers [policies] so priority order equals list order.
/// List order is what the UI shows; a policy created with the
/// default priority 0 in a renumbered profile otherwise sorts
/// last in the compiler regardless of where it sits in the list.
/// Where the user chose to put a newly created rule. Simple and
/// explicit: no automatic guessing from the condition type.
enum NewRulePlacement { first, beforeCn, afterCn, end }

int newRulePlacementIndex(
  List<FlowPolicy> policies,
  NewRulePlacement placement,
) {
  final int cnIndex = policies.indexWhere((p) => p.id == 'policy-cn');
  return switch (placement) {
    NewRulePlacement.first => 0,
    NewRulePlacement.beforeCn =>
      cnIndex >= 0 ? cnIndex : newPolicyInsertionIndex(policies),
    NewRulePlacement.afterCn => cnIndex >= 0 ? cnIndex + 1 : policies.length,
    // End of the rule table, but before a trailing catch-all so
    // the new rule can still match.
    NewRulePlacement.end =>
      policies.isNotEmpty && policies.last.flowClass.isCatchAll
          ? policies.length - 1
          : policies.length,
  };
}

List<FlowPolicy> renumberPolicyPriorities(List<FlowPolicy> policies) =>
    <FlowPolicy>[
      for (int i = 0; i < policies.length; i++)
        policies[i].copyWith(priority: (policies.length - i) * 10),
    ];

/// Heals user per-app policies created before [newPolicyInsertionIndex]
/// existed: they were appended behind the broad category policies
/// (and often left at priority 0), so CN-direct / category rules
/// claimed the app's traffic first and the rule never matched.
/// Moves enabled user (`pol-*`) package policies that sit behind
/// `policy-cn` up to the new-policy slot and renumbers. Policies
/// the user placed elsewhere on purpose keep their slot unless
/// they are package policies behind CN-direct.
List<FlowPolicy> healMisplacedAppPolicies(List<FlowPolicy> policies) {
  final int cnIndex = policies.indexWhere((p) => p.id == 'policy-cn');
  if (cnIndex < 0) return policies;
  final List<FlowPolicy> misplaced = <FlowPolicy>[
    for (int i = cnIndex + 1; i < policies.length; i++)
      if (policies[i].enabled &&
          policies[i].id.startsWith('pol-') &&
          policies[i].flowClass.packageNames.isNotEmpty)
        policies[i],
  ];
  if (misplaced.isEmpty) return policies;
  final List<FlowPolicy> rest = <FlowPolicy>[
    for (final FlowPolicy p in policies)
      if (!misplaced.contains(p)) p,
  ];
  final int at = newPolicyInsertionIndex(rest);
  return renumberPolicyPriorities(<FlowPolicy>[
    ...rest.sublist(0, at),
    ...misplaced,
    ...rest.sublist(at),
  ]);
}

// ---------------------------------------------------------------------------
// Rule sets, DNS, profiles
// ---------------------------------------------------------------------------

/// A sing-box rule-set reference (`route.rule_set[]`).
///
/// Remote sets are `.srs` binaries fetched from [url]; local sets read
/// [path] on device. [format] is `binary` (.srs) or `source` (JSON).
class RuleSetRef {
  const RuleSetRef({
    required this.tag,
    this.url,
    this.path,
    this.format = 'binary',
    this.updateIntervalHours = 168,
    this.downloadDetour,
    this.version,
    this.contentHash,
    this.updatedAt,
    this.enabled = true,
    this.sizeBytes,
    this.lastSource,
    this.sourceId = 'sagernet',
    this.displayName,
    this.entryCount,
    this.lastError,
    this.myRecommended = false,
  });

  /// Tag referenced from [FlowClass.ruleSetTags].
  final String tag;

  /// Remote `.srs` URL (mutually exclusive with [path]).
  final String? url;

  /// Local file path (mutually exclusive with [url]).
  final String? path;

  final String format;

  /// Remote refresh period; 0 = sing-box default.
  final int updateIntervalHours;

  /// Outbound tag used to download the set. Defaults to `direct` in the
  /// compiler so first launch cannot deadlock on an uncached set; the UI
  /// may point it at a pool once nodes are known to work.
  final String? downloadDetour;

  /// Upstream version stamp (ETag / Last-Modified) of the response
  /// that served the locally cached copy, set by the ruleset
  /// updater. Null when the serving response carried no stamp:
  /// the stamp is never carried over from a previous download,
  /// so it always describes [path]'s bytes (see [contentHash]).
  final String? version;

  /// SHA-256 (hex) of the locally cached file's bytes, recorded
  /// when the copy was stored. Binds [version]/[updatedAt] to the
  /// actual content: cache validation rejects a file whose hash
  /// no longer matches (replaced/corrupted under the same path)
  /// instead of trusting the stamp. Null on refs saved before
  /// this field existed (validated by parse only, rebound on the
  /// next download).
  final String? contentHash;

  /// When the local copy was last refreshed.
  final DateTime? updatedAt;

  /// Disabled sets are omitted from the compiled config (and from
  /// route rules referencing them).
  final bool enabled;

  /// Size of the locally cached copy, recorded by the updater.
  final int? sizeBytes;

  /// Host that served the last successful download (mirror visibility).
  final String? lastSource;

  /// Which rule-set source this variant belongs to. Several variants
  /// of one logical category (tag without `@source`) can coexist
  /// when multiple sources are enabled; policies reference the
  /// logical tag and the compiler expands to all variants.
  final String sourceId;

  /// User-facing name for custom rule-sets (presets derive theirs
  /// from [tag]); null on data saved before this field existed.
  final String? displayName;

  /// Matcher entry count of the cached copy, when countable
  /// (source / converted sets; null for .srs binaries).
  final int? entryCount;

  /// Last download / validation failure, in plain Chinese, shown in
  /// the UI until a successful update clears it.
  final String? lastError;

  /// User pinned this set into 「我的推荐」: the one-tap recommended
  /// enable keeps it on across scenes even when no enabled policy
  /// in the current scene references it.
  final bool myRecommended;

  String get logicalTag => tag.split('@').first;

  bool get isRemote => url != null && url!.isNotEmpty;

  RuleSetRef copyWith({
    String? url,
    String? path,
    String? format,
    String? version,
    String? contentHash,
    DateTime? updatedAt,
    bool? enabled,
    int? sizeBytes,
    String? lastSource,
    String? sourceId,
    String? displayName,
    int? entryCount,
    String? lastError,
    bool? myRecommended,
    bool clearLastError = false,
    bool clearEntryCount = false,
    bool clearCache = false,
    bool clearVersion = false,
  }) {
    return RuleSetRef(
      tag: tag,
      url: url ?? this.url,
      path: clearCache ? null : (path ?? this.path),
      format: format ?? this.format,
      updateIntervalHours: updateIntervalHours,
      downloadDetour: downloadDetour,
      // A changed URL invalidates the upstream stamp (it described
      // the old source's response); the content hash still binds
      // the cached file itself, so it survives until re-download.
      version: clearCache ||
              clearVersion ||
              (url != null && url != this.url && version == null)
          ? null
          : (version ?? this.version),
      contentHash: clearCache ? null : (contentHash ?? this.contentHash),
      updatedAt: clearCache ? null : (updatedAt ?? this.updatedAt),
      enabled: enabled ?? this.enabled,
      sizeBytes: clearCache ? null : (sizeBytes ?? this.sizeBytes),
      lastSource: clearCache ? null : (lastSource ?? this.lastSource),
      sourceId: sourceId ?? this.sourceId,
      displayName: displayName ?? this.displayName,
      entryCount: (clearCache || clearEntryCount)
          ? null
          : (entryCount ?? this.entryCount),
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      myRecommended: myRecommended ?? this.myRecommended,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tag': tag,
        'enabled': enabled,
        if (url != null) 'url': url,
        if (path != null) 'path': path,
        'format': format,
        'updateIntervalHours': updateIntervalHours,
        if (downloadDetour != null) 'downloadDetour': downloadDetour,
        if (version != null) 'version': version,
        if (contentHash != null) 'contentHash': contentHash,
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
        if (lastSource != null) 'lastSource': lastSource,
        'sourceId': sourceId,
        if (displayName != null) 'displayName': displayName,
        if (entryCount != null) 'entryCount': entryCount,
        if (lastError != null) 'lastError': lastError,
        if (myRecommended) 'myRecommended': true,
      };

  factory RuleSetRef.fromJson(Map<String, dynamic> json) => RuleSetRef(
        tag: _str(json['tag']),
        url: _strOrNull(json['url']),
        path: _strOrNull(json['path']),
        format: _str(json['format'], 'binary'),
        updateIntervalHours: _int(json['updateIntervalHours'], 168),
        downloadDetour: _strOrNull(json['downloadDetour']),
        version: _strOrNull(json['version']),
        contentHash: _strOrNull(json['contentHash']),
        updatedAt: DateTime.tryParse(_str(json['updatedAt'])),
        enabled: json['enabled'] != false,
        sizeBytes: json['sizeBytes'] == null ? null : _int(json['sizeBytes']),
        lastSource: _strOrNull(json['lastSource']),
        sourceId: _str(json['sourceId'], 'sagernet'),
        // Absent on profiles saved before custom rule-sets existed.
        displayName: _strOrNull(json['displayName']),
        entryCount:
            json['entryCount'] == null ? null : _int(json['entryCount']),
        lastError: _strOrNull(json['lastError']),
        myRecommended: json['myRecommended'] == true,
      );
}

/// Default DoH host for foreign names (resolved via the proxy).
const String kDefaultRemoteDnsServer = 'dns.google';

/// Default DoH host for domestic names (resolved directly).
/// Must be a host that actually serves DoH over HTTPS — the plain
/// public-DNS IPs (223.5.5.5 / 119.29.29.29) do not, and emitting
/// them as `type: https` servers just breaks direct resolution.
const String kDefaultDirectDnsServer = 'dns.alidns.com';

/// Foreign DoH presets offered in the DNS settings drawer.
/// Domestic providers deliberately do not belong here: the remote
/// resolver is reached through the proxy exit, so a domestic DoH
/// would both leak the query set home and return domestic CDN
/// answers for foreign names.
const List<(String, String)> kRemoteDohPresets = <(String, String)>[
  ('dns.google', 'Google DoH'),
  ('cloudflare-dns.com', 'Cloudflare DoH'),
  ('dns.quad9.net', 'Quad9 DoH'),
];

/// Domestic DoH presets: only hosts that truly serve DoH.
/// Plain UDP/53 public-DNS IPs are not DoH endpoints and must
/// never be offered (or emitted) as `type: https` servers.
/// 114DNS and Baidu public DNS are deliberately absent: neither
/// offers a usable public DoH endpoint, so inventing a preset for
/// them would only break direct resolution. 360's endpoint applies
/// its security filtering; OneDNS uses its unfiltered ("pure")
/// endpoint so the preset does not silently change answer policy.
const List<(String, String)> kDirectDohPresets = <(String, String)>[
  ('dns.alidns.com', '阿里 DoH'),
  ('doh.pub', '腾讯 DoH'),
  ('doh.360.cn', '360 DoH'),
  ('doh-pure.onedns.net', 'OneDNS 纯净 DoH'),
];

/// Maps a well-known plain-DNS IP (the old, broken presets/default)
/// to the same provider's real DoH host; anything else passes
/// through unchanged so deliberate custom hosts/IPs keep working.
String normalizeDohServerHost(String host) =>
    switch (host.trim().toLowerCase()) {
      '223.5.5.5' || '223.6.6.6' => 'dns.alidns.com',
      '119.29.29.29' => 'doh.pub',
      // 360 Secure DNS plain-DNS addresses (carrier-specific pairs).
      '101.226.4.6' ||
      '218.30.118.6' ||
      '123.125.81.6' ||
      '140.207.198.6' =>
        'doh.360.cn',
      // OneDNS unfiltered plain-DNS addresses.
      '117.50.10.10' || '52.80.52.52' => 'doh-pure.onedns.net',
      _ => host.trim(),
    };

/// DNS behaviour compiled into the sing-box `dns` section.
///
/// Servers use the typed format of sing-box >= 1.12
/// (`{type: https, server: ..., path: ...}`); the legacy `address` URI
/// form was removed upstream, so we do not emit it.
class DnsSettings {
  const DnsSettings({
    this.remoteServer = kDefaultRemoteDnsServer,
    this.remotePath = '/dns-query',
    this.directServer = kDefaultDirectDnsServer,
    this.directPath = '/dns-query',
    this.strategy = 'prefer_ipv4',
    this.fakeIpEnabled = true,
    this.fakeIpInet4Range = '198.18.0.0/15',
    this.fakeIpInet6Range = 'fc00::/18',
  });

  /// DoH host reached through the proxy pool (foreign names).
  final String remoteServer;
  final String remotePath;

  /// DoH host reached directly (CN / private names).
  final String directServer;
  final String directPath;

  /// prefer_ipv4 / prefer_ipv6 / ipv4_only / ipv6_only.
  final String strategy;

  final bool fakeIpEnabled;
  final String fakeIpInet4Range;
  final String fakeIpInet6Range;

  DnsSettings copyWith({
    String? remoteServer,
    String? remotePath,
    String? directServer,
    String? directPath,
    String? strategy,
    bool? fakeIpEnabled,
    String? fakeIpInet4Range,
    String? fakeIpInet6Range,
  }) =>
      DnsSettings(
        remoteServer: remoteServer ?? this.remoteServer,
        remotePath: remotePath ?? this.remotePath,
        directServer: directServer ?? this.directServer,
        directPath: directPath ?? this.directPath,
        strategy: strategy ?? this.strategy,
        fakeIpEnabled: fakeIpEnabled ?? this.fakeIpEnabled,
        fakeIpInet4Range: fakeIpInet4Range ?? this.fakeIpInet4Range,
        fakeIpInet6Range: fakeIpInet6Range ?? this.fakeIpInet6Range,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'remoteServer': remoteServer,
        'remotePath': remotePath,
        'directServer': directServer,
        'directPath': directPath,
        'strategy': strategy,
        'fakeIpEnabled': fakeIpEnabled,
        'fakeIpInet4Range': fakeIpInet4Range,
        'fakeIpInet6Range': fakeIpInet6Range,
      };

  factory DnsSettings.fromJson(Map<String, dynamic> json) => DnsSettings(
        // normalize*: profiles persisted with the old plain-DNS IP
        // presets/default migrate to the provider's real DoH host
        // instead of staying broken as an https server.
        remoteServer: normalizeDohServerHost(
            _str(json['remoteServer'], kDefaultRemoteDnsServer)),
        remotePath: _str(json['remotePath'], '/dns-query'),
        directServer: normalizeDohServerHost(
            _str(json['directServer'], kDefaultDirectDnsServer)),
        directPath: _str(json['directPath'], '/dns-query'),
        // Whitelist: an imported/hand-edited strategy the kernel
        // does not know would reject the whole config at start.
        strategy: const <String>{
          'prefer_ipv4',
          'prefer_ipv6',
          'ipv4_only',
          'ipv6_only',
        }.contains(json['strategy'])
            ? json['strategy'] as String
            : 'prefer_ipv4',
        fakeIpEnabled: _bool(json['fakeIpEnabled'], true),
        fakeIpInet4Range: _str(json['fakeIpInet4Range'], '198.18.0.0/15'),
        fakeIpInet6Range: _str(json['fakeIpInet6Range'], 'fc00::/18'),
      );
}

/// One user-defined rule-set source in the custom source library.
///
/// [id] is the stable source id used in
/// [RoutingProfile.enabledRulesetSources], [RuleSetRef.sourceId] and
/// the variant tag suffix (`geosite-cn@custom:<id>`). It never
/// derives from [name], so renaming a source does not invalidate
/// tags or cached files. The pre-library singleton keeps the legacy
/// id `custom`; sources created afterwards use `custom:<stable-id>`.
class CustomRulesetSource {
  const CustomRulesetSource({
    required this.id,
    required this.name,
    required this.urlTemplate,
  });

  final String id;
  final String name;

  /// URL template containing `{tag}` and/or `{category}`.
  final String urlTemplate;

  CustomRulesetSource copyWith({String? name, String? urlTemplate}) =>
      CustomRulesetSource(
        id: id,
        name: name ?? this.name,
        urlTemplate: urlTemplate ?? this.urlTemplate,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'urlTemplate': urlTemplate,
      };

  factory CustomRulesetSource.fromJson(Map<String, dynamic> json) =>
      CustomRulesetSource(
        id: _str(json['id']).trim(),
        name: _str(json['name']).trim(),
        // `template` / `url` are tolerated for hand-written or
        // transitional backups; toJson always writes urlTemplate.
        urlTemplate: _str(
          json['urlTemplate'] ?? json['template'] ?? json['url'],
        ).trim(),
      );

  @override
  bool operator ==(Object other) =>
      other is CustomRulesetSource &&
      other.id == id &&
      other.name == name &&
      other.urlTemplate == urlTemplate;

  @override
  int get hashCode => Object.hash(id, name, urlTemplate);
}

final RegExp _customRulesetSourceIdPattern =
    RegExp(r'^custom(?::[A-Za-z0-9][A-Za-z0-9_-]{0,63})?$');

const Set<String> _builtinRulesetSourceIds = <String>{
  'sagernet',
  'metacubex',
  'dustinwin',
  'loyalsoldier',
};

/// Normalizes the custom source library and migrates the legacy
/// singleton [legacyTemplate] when no library was stored.
///
/// A stored library is authoritative even when the legacy mirror
/// field is also present: the mirror may describe the active
/// `custom:<id>` source for downgrade compatibility, and treating
/// it as a second legacy entity would resurrect a deleted `custom`
/// source. Invalid / duplicate ids and empty templates are dropped
/// (backup tolerance); template *format* is validated at edit time,
/// not here, so a legacy template that predates validation is
/// preserved for the user to fix instead of silently vanishing.
List<CustomRulesetSource> _normalizeCustomRulesetSources(
  List<CustomRulesetSource>? sources,
  String? legacyTemplate,
) {
  final List<CustomRulesetSource> out = <CustomRulesetSource>[];
  final Set<String> seen = <String>{};
  for (final CustomRulesetSource source
      in sources ?? const <CustomRulesetSource>[]) {
    final String id = source.id.trim();
    final String template = source.urlTemplate.trim();
    if (!_customRulesetSourceIdPattern.hasMatch(id) ||
        template.isEmpty ||
        !seen.add(id)) {
      continue;
    }
    final String name = source.name.trim();
    out.add(CustomRulesetSource(
      id: id,
      name: name.isEmpty ? (id == 'custom' ? '自定义模板' : '未命名来源') : name,
      urlTemplate: template,
    ));
  }
  if (out.isEmpty) {
    final String template = legacyTemplate?.trim() ?? '';
    if (template.isNotEmpty) {
      out.add(CustomRulesetSource(
        id: 'custom',
        name: '自定义模板',
        urlTemplate: template,
      ));
    }
  }
  return out;
}

bool _isKnownRulesetSource(
  String source,
  List<CustomRulesetSource> customSources,
) =>
    _builtinRulesetSourceIds.contains(source) ||
    customSources.any((CustomRulesetSource s) => s.id == source);

/// Drops dangling source ids (a deleted custom source still named
/// by an old scene/backup, unknown ids from a newer build) so the
/// rebuild never produces a profile with no usable source. Legacy
/// multi-source lists are otherwise preserved; single-select is
/// enforced by the switch operations, not by rewriting history.
List<String> _normalizeEnabledRulesetSources(
  List<String>? enabled,
  String rulesetSource,
  List<CustomRulesetSource> customSources,
) {
  final List<String> out = <String>[];
  for (final String source in enabled ?? const <String>[]) {
    final String id = source.trim();
    if (_isKnownRulesetSource(id, customSources) && !out.contains(id)) {
      out.add(id);
    }
  }
  if (out.isEmpty) {
    out.add(_isKnownRulesetSource(rulesetSource, customSources)
        ? rulesetSource
        : 'sagernet');
  }
  return out;
}

String _normalizeRulesetSource(
  String rulesetSource,
  List<String> enabled,
  List<CustomRulesetSource> customSources,
) =>
    _isKnownRulesetSource(rulesetSource, customSources)
        ? rulesetSource
        : enabled.first;

/// Legacy `customRulesetTemplate` mirror: the active custom
/// source's template when one is in use, else the legacy `custom`
/// entity's. Only a downgrade/compat hint — the library list wins
/// whenever both are stored (see [_normalizeCustomRulesetSources]).
String? _legacyCustomRulesetTemplate(
  List<CustomRulesetSource> customSources,
  List<String> enabled,
) {
  for (final String id in enabled) {
    for (final CustomRulesetSource source in customSources) {
      if (source.id == id) return source.urlTemplate;
    }
  }
  for (final CustomRulesetSource source in customSources) {
    if (source.id == 'custom') return source.urlTemplate;
  }
  return null;
}

/// A user-chosen pool binding for one preset policy, stashed on
/// the profile while the active scene does not contain that
/// policy (e.g. AI bound to a region pool, then passing through
/// 极简 which has no AI policy). Scene switches restore it when a
/// scene with the policy returns, so the binding is not forgotten
/// by an intermediate scene. Only user wiring is stashed: a
/// non-built-in [poolId], plus any chain / fallback exit.
class PolicyPoolBinding {
  PolicyPoolBinding({
    this.poolId,
    List<ChainHop>? chainHops,
    String? chainPoolId,
    String? chainNodeId,
    bool chainFrontNone = false,
    this.fallbackPoolId,
    this.fallbackDirect = false,
  }) : chainHops = List<ChainHop>.unmodifiable(
          chainHops ??
              legacyChainHops(
                chainPoolId: chainPoolId,
                chainNodeId: chainNodeId,
                chainFrontNone: chainFrontNone,
              ),
        );

  final String? poolId;

  /// The policy's chain hops, stashed whole so a scene
  /// round-trip does not forget a multi-hop front.
  final List<ChainHop> chainHops;
  final String? fallbackPoolId;
  final bool fallbackDirect;

  bool get isEmpty =>
      poolId == null &&
      chainHops.isEmpty &&
      fallbackPoolId == null &&
      !fallbackDirect;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (poolId != null) 'poolId': poolId,
        if (chainHops.isNotEmpty)
          'chainHops': chainHops.map((ChainHop h) => h.toJson()).toList(),
        if (chainHops.length == 1 &&
            chainHops.single.mode == ChainFrontMode.pool)
          'chainPoolId': chainHops.single.poolId,
        if (chainHops.length == 1 &&
            chainHops.single.mode == ChainFrontMode.node)
          'chainNodeId': chainHops.single.nodeId,
        if (chainHops.length == 1 &&
            chainHops.single.mode == ChainFrontMode.none)
          'chainFrontNone': true,
        if (fallbackPoolId != null) 'fallbackPoolId': fallbackPoolId,
        if (fallbackDirect) 'fallbackDirect': true,
      };

  factory PolicyPoolBinding.fromJson(Map<String, dynamic> json) =>
      PolicyPoolBinding(
        poolId: _strOrNull(json['poolId']),
        chainHops: json['chainHops'] is List
            ? chainHopsFromJson(json['chainHops'])
            : null,
        chainPoolId: _strOrNull(json['chainPoolId']),
        chainNodeId: _strOrNull(json['chainNodeId']),
        chainFrontNone: _bool(json['chainFrontNone']),
        fallbackPoolId: _strOrNull(json['fallbackPoolId']),
        fallbackDirect: _bool(json['fallbackDirect']),
      );
}

/// A complete routing profile （分流方案）: ordered policies, exit pools,
/// rule-set references and DNS settings, plus inbound/API switches.
class RoutingProfile {
  RoutingProfile({
    required this.id,
    required this.name,
    this.description = '',
    List<FlowPolicy>? policies,
    List<ExitPool>? pools,
    List<RuleSetRef>? ruleSets,
    this.dns = const DnsSettings(),
    this.finalPoolId,
    this.finalDirect = false,
    this.blockQuic = false,
    this.tunEnabled = true,
    this.mixedPort = 7890,
    this.clashApiEnabled = true,
    this.clashApiPort = 9090,
    this.logLevel = 'info',
    String rulesetSource = 'sagernet',
    List<String>? enabledRulesetSources,
    List<CustomRulesetSource>? customRulesetSources,
    String? customRulesetTemplate,
    Map<String, PolicyPoolBinding>? preservedPolicyBindings,
    this.preservedFinalPoolId,
    Map<String, ExitPool>? preservedBuiltinPools,
  })  : policies = policies ?? <FlowPolicy>[],
        pools = pools ?? <ExitPool>[],
        ruleSets = ruleSets ?? <RuleSetRef>[],
        customRulesetSources = _normalizeCustomRulesetSources(
          customRulesetSources,
          customRulesetTemplate,
        ),
        enabledRulesetSources = _normalizeEnabledRulesetSources(
          enabledRulesetSources,
          rulesetSource,
          _normalizeCustomRulesetSources(
            customRulesetSources,
            customRulesetTemplate,
          ),
        ),
        rulesetSource = _normalizeRulesetSource(
          rulesetSource,
          _normalizeEnabledRulesetSources(
            enabledRulesetSources,
            rulesetSource,
            _normalizeCustomRulesetSources(
              customRulesetSources,
              customRulesetTemplate,
            ),
          ),
          _normalizeCustomRulesetSources(
            customRulesetSources,
            customRulesetTemplate,
          ),
        ),
        customRulesetTemplate = _legacyCustomRulesetTemplate(
          _normalizeCustomRulesetSources(
            customRulesetSources,
            customRulesetTemplate,
          ),
          _normalizeEnabledRulesetSources(
            enabledRulesetSources,
            rulesetSource,
            _normalizeCustomRulesetSources(
              customRulesetSources,
              customRulesetTemplate,
            ),
          ),
        ),
        preservedPolicyBindings =
            preservedPolicyBindings ?? <String, PolicyPoolBinding>{},
        preservedBuiltinPools = preservedBuiltinPools ?? <String, ExitPool>{};

  final String id;
  final String name;
  final String description;

  /// Evaluated top-down, first match wins.
  final List<FlowPolicy> policies;

  final List<ExitPool> pools;
  final List<RuleSetRef> ruleSets;

  final DnsSettings dns;

  /// Pool for traffic no policy matched (`route.final`).
  final String? finalPoolId;

  /// When true, unmatched traffic goes direct regardless of [finalPoolId].
  final bool finalDirect;

  /// Reject QUIC (UDP/443, sniffed `quic`) after the
  /// ads/private/CN policies and before the remaining
  /// categories, forcing browsers onto TCP so domain routing
  /// stays accurate. Only QUIC actually claimed by those
  /// earlier policies is exempt — domestic/game QUIC the CN
  /// sets miss is rejected too.
  final bool blockQuic;

  final bool tunEnabled;

  /// Local mixed (HTTP + SOCKS) inbound port; 0 disables it.
  final int mixedPort;

  /// Expose the Clash-compatible API for traffic stats / selector control.
  final bool clashApiEnabled;
  final int clashApiPort;

  final String logLevel;

  /// Primary rule-set source id (legacy single-source field, kept
  /// as the first enabled source).
  final String rulesetSource;

  /// Enabled source ids. The picker is single-select (exactly one
  /// entry); a legacy multi-source list is preserved until the
  /// next switch collapses it to one.
  final List<String> enabledRulesetSources;

  /// The user's custom rule-set source library. Empty in profiles
  /// saved before the library existed and never configured with a
  /// custom template.
  final List<CustomRulesetSource> customRulesetSources;

  /// Legacy mirror of the active (or legacy `custom`) source's URL
  /// template, kept for downgrade/backup compatibility. Derived
  /// from [customRulesetSources]; never the source of truth when
  /// the library is present.
  final String? customRulesetTemplate;

  /// Stashed user pool bindings for preset policies absent from
  /// this scene, keyed by policy id; see [PolicyPoolBinding].
  /// Empty in profiles saved before purpose pools existed.
  final Map<String, PolicyPoolBinding> preservedPolicyBindings;

  /// Stashed final exit while a scene that cannot use it is
  /// active (a final-direct scene, or one that does not preset
  /// the built-in pool it points at); restored by the next scene
  /// switch that can.
  final String? preservedFinalPoolId;

  /// Customized built-in purpose pools (AI / 流媒体 / …) stashed
  /// while the active scene does not preset them, keyed by pool
  /// id. Scene switches remove purpose pools the target scene
  /// does not own instead of leaving them in the pool list, but
  /// the user's edits (members, selector, pick) are kept here
  /// and restored when a scene that presets the pool returns.
  /// Pristine pools are not stashed — they recreate fresh.
  /// Empty in profiles saved before scene pool pruning existed.
  final Map<String, ExitPool> preservedBuiltinPools;

  ExitPool? poolById(String? id) {
    if (id == null) return null;
    for (final p in pools) {
      if (p.id == id) return p;
    }
    return null;
  }

  CustomRulesetSource? customRulesetSourceById(String? id) {
    if (id == null) return null;
    for (final CustomRulesetSource source in customRulesetSources) {
      if (source.id == id) return source;
    }
    return null;
  }

  /// URL template for a custom [sourceId], or null for built-in /
  /// unknown sources.
  String? customTemplateForSource(String sourceId) =>
      customRulesetSourceById(sourceId)?.urlTemplate;

  /// Source id -> template for every library entry (variant
  /// rebuilds resolve each enabled source through this).
  Map<String, String> get customRulesetTemplatesById => <String, String>{
        for (final CustomRulesetSource source in customRulesetSources)
          source.id: source.urlTemplate,
      };

  RoutingProfile copyWith({
    String? id,
    String? name,
    String? description,
    List<FlowPolicy>? policies,
    List<ExitPool>? pools,
    List<RuleSetRef>? ruleSets,
    DnsSettings? dns,
    String? finalPoolId,
    bool? finalDirect,
    bool? blockQuic,
    bool? tunEnabled,
    int? mixedPort,
    bool? clashApiEnabled,
    int? clashApiPort,
    String? logLevel,
    String? rulesetSource,
    List<String>? enabledRulesetSources,
    List<CustomRulesetSource>? customRulesetSources,
    String? customRulesetTemplate,
    bool clearCustomRulesetTemplate = false,
    Map<String, PolicyPoolBinding>? preservedPolicyBindings,
    String? preservedFinalPoolId,
    bool clearPreservedFinalPoolId = false,
    Map<String, ExitPool>? preservedBuiltinPools,
  }) {
    // Legacy template writes upsert/remove the `custom` library
    // entry; an explicit library list always wins.
    final List<CustomRulesetSource> nextCustomSources;
    if (customRulesetSources != null) {
      nextCustomSources = customRulesetSources;
    } else if (clearCustomRulesetTemplate ||
        (customRulesetTemplate != null &&
            customRulesetTemplate.trim().isEmpty)) {
      nextCustomSources = this
          .customRulesetSources
          .where((CustomRulesetSource s) => s.id != 'custom')
          .toList();
    } else if (customRulesetTemplate != null) {
      final CustomRulesetSource? legacy = customRulesetSourceById('custom');
      nextCustomSources = <CustomRulesetSource>[
        for (final CustomRulesetSource s in this.customRulesetSources)
          if (s.id != 'custom') s,
        CustomRulesetSource(
          id: 'custom',
          name: legacy?.name ?? '自定义模板',
          urlTemplate: customRulesetTemplate.trim(),
        ),
      ];
    } else {
      nextCustomSources = List<CustomRulesetSource>.of(
        this.customRulesetSources,
      );
    }
    return RoutingProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      policies: policies ?? List<FlowPolicy>.of(this.policies),
      pools: pools ?? List<ExitPool>.of(this.pools),
      ruleSets: ruleSets ?? List<RuleSetRef>.of(this.ruleSets),
      dns: dns ?? this.dns,
      finalPoolId: finalPoolId ?? this.finalPoolId,
      finalDirect: finalDirect ?? this.finalDirect,
      blockQuic: blockQuic ?? this.blockQuic,
      tunEnabled: tunEnabled ?? this.tunEnabled,
      mixedPort: mixedPort ?? this.mixedPort,
      clashApiEnabled: clashApiEnabled ?? this.clashApiEnabled,
      clashApiPort: clashApiPort ?? this.clashApiPort,
      logLevel: logLevel ?? this.logLevel,
      rulesetSource: rulesetSource ?? this.rulesetSource,
      enabledRulesetSources:
          enabledRulesetSources ?? List<String>.of(this.enabledRulesetSources),
      customRulesetSources: nextCustomSources,
      preservedPolicyBindings: preservedPolicyBindings ??
          Map<String, PolicyPoolBinding>.of(this.preservedPolicyBindings),
      preservedFinalPoolId: clearPreservedFinalPoolId
          ? null
          : (preservedFinalPoolId ?? this.preservedFinalPoolId),
      preservedBuiltinPools: preservedBuiltinPools ??
          Map<String, ExitPool>.of(this.preservedBuiltinPools),
    );
  }

  /// Deep copy via JSON round-trip (safe to mutate lists afterwards).
  RoutingProfile clone() => RoutingProfile.fromJson(toJson());

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'description': description,
        'policies': policies.map((p) => p.toJson()).toList(),
        'pools': pools.map((p) => p.toJson()).toList(),
        'ruleSets': ruleSets.map((r) => r.toJson()).toList(),
        'dns': dns.toJson(),
        if (finalPoolId != null) 'finalPoolId': finalPoolId,
        'finalDirect': finalDirect,
        'blockQuic': blockQuic,
        'tunEnabled': tunEnabled,
        'mixedPort': mixedPort,
        'clashApiEnabled': clashApiEnabled,
        'clashApiPort': clashApiPort,
        'logLevel': logLevel,
        'rulesetSource': rulesetSource,
        'enabledRulesetSources': enabledRulesetSources,
        if (customRulesetSources.isNotEmpty)
          'customRulesetSources':
              customRulesetSources.map((s) => s.toJson()).toList(),
        if (customRulesetTemplate != null)
          'customRulesetTemplate': customRulesetTemplate,
        if (preservedPolicyBindings.isNotEmpty)
          'preservedPolicyBindings': <String, dynamic>{
            for (final MapEntry<String, PolicyPoolBinding> e
                in preservedPolicyBindings.entries)
              e.key: e.value.toJson(),
          },
        if (preservedFinalPoolId != null)
          'preservedFinalPoolId': preservedFinalPoolId,
        if (preservedBuiltinPools.isNotEmpty)
          'preservedBuiltinPools': <String, dynamic>{
            for (final MapEntry<String, ExitPool> e
                in preservedBuiltinPools.entries)
              e.key: e.value.toJson(),
          },
      };

  factory RoutingProfile.fromJson(Map<String, dynamic> json) => RoutingProfile(
        id: _str(json['id']),
        name: _str(json['name']),
        description: _str(json['description']),
        // Profiles saved by older builds can carry thousands of
        // one-rule policies from a full-strategy import; collapse
        // consecutive same-target runs on load so the strategy
        // page (and every profile clone) stays responsive. The
        // merge is order-preserving, see compactConsecutivePolicies.
        policies: (json['policies'] is List)
            ? healOversizedPolicies((json['policies'] as List)
                .whereType<Map>()
                .map((e) => FlowPolicy.fromJson(_map(e)))
                .toList())
            : <FlowPolicy>[],
        pools: (json['pools'] is List)
            ? (json['pools'] as List)
                .whereType<Map>()
                .map((e) => ExitPool.fromJson(_map(e)))
                .toList()
            : <ExitPool>[],
        ruleSets: (json['ruleSets'] is List)
            ? (json['ruleSets'] as List)
                .whereType<Map>()
                .map((e) => RuleSetRef.fromJson(_map(e)))
                .toList()
            : <RuleSetRef>[],
        // Legacy `customRules` in old data is ignored (concept removed).
        dns: DnsSettings.fromJson(_map(json['dns'])),
        finalPoolId: _strOrNull(json['finalPoolId']),
        finalDirect: _bool(json['finalDirect']),
        blockQuic: _bool(json['blockQuic']),
        tunEnabled: _bool(json['tunEnabled'], true),
        mixedPort: _int(json['mixedPort'], 7890),
        clashApiEnabled: _bool(json['clashApiEnabled'], true),
        clashApiPort: _int(json['clashApiPort'], 9090),
        logLevel: _str(json['logLevel'], 'info'),
        rulesetSource: _str(json['rulesetSource'], 'sagernet'),
        enabledRulesetSources: _strList(json['enabledRulesetSources']).isEmpty
            ? <String>[_str(json['rulesetSource'], 'sagernet')]
            : _strList(json['enabledRulesetSources']),
        // Old profiles/backups carry only customRulesetTemplate:
        // the constructor migrates it to the `custom` library
        // entry named 自定义模板. New profiles carry the library.
        customRulesetSources: (json['customRulesetSources'] is List)
            ? (json['customRulesetSources'] as List)
                .whereType<Map>()
                .map((e) => CustomRulesetSource.fromJson(_map(e)))
                .toList()
            : null,
        customRulesetTemplate: _strOrNull(json['customRulesetTemplate']),
        preservedPolicyBindings: json['preservedPolicyBindings'] is Map
            ? <String, PolicyPoolBinding>{
                for (final MapEntry<dynamic, dynamic> e
                    in (json['preservedPolicyBindings'] as Map).entries)
                  if (e.value is Map)
                    e.key.toString(): PolicyPoolBinding.fromJson(_map(e.value)),
              }
            : <String, PolicyPoolBinding>{},
        preservedFinalPoolId: _strOrNull(json['preservedFinalPoolId']),
        preservedBuiltinPools: json['preservedBuiltinPools'] is Map
            ? <String, ExitPool>{
                for (final MapEntry<dynamic, dynamic> e
                    in (json['preservedBuiltinPools'] as Map).entries)
                  if (e.value is Map)
                    e.key.toString(): ExitPool.fromJson(_map(e.value)),
              }
            : <String, ExitPool>{},
      );
}

// ---------------------------------------------------------------------------
// Policy compaction (large imported rule lists)
// ---------------------------------------------------------------------------

/// Merges two OR classes into one: every matcher list unions
/// (de-duplicated, order preserved). Exact domains already covered
/// by a suffix and suffixes covered by a parent suffix are pruned,
/// which is semantics-preserving inside one OR class.
FlowClass mergeFlowClassesOr(FlowClass a, FlowClass b, {String? name}) =>
    _mergeFlowClassesOrAll(<FlowClass>[a, b], name: name);

/// Batch OR-merge: one pass with sets, so healing a 9k-policy
/// profile stays linear instead of re-unioning a growing list
/// on every policy (O(n^2) allocations froze load).
FlowClass _mergeFlowClassesOrAll(List<FlowClass> classes, {String? name}) {
  List<String> unionAll(List<String> Function(FlowClass) pick) {
    final Set<String> seen = <String>{};
    return <String>[
      for (final FlowClass c in classes)
        for (final String v in pick(c))
          if (seen.add(v)) v,
    ];
  }

  List<int> unionIntAll(List<int> Function(FlowClass) pick) {
    final Set<int> seen = <int>{};
    return <int>[
      for (final FlowClass c in classes)
        for (final int v in pick(c))
          if (seen.add(v)) v,
    ];
  }

  final FlowClass a = classes.first;
  List<String> suffixes = unionAll((FlowClass c) => c.domainSuffixes)
      .map((String e) => e.toLowerCase())
      .toList();
  // Lower-casing can create duplicates the raw union kept.
  suffixes = suffixes.toSet().toList();
  final Set<String> suffixSet = suffixes.toSet();
  bool coveredBySuffix(String domain, {required bool strict}) {
    final List<String> labels = domain.toLowerCase().split('.');
    for (int i = strict ? 1 : 0; i < labels.length - 1; i++) {
      if (suffixSet.contains(labels.sublist(i).join('.'))) return true;
    }
    return false;
  }

  suffixes = <String>[
    for (final String s in suffixes)
      if (!coveredBySuffix(s, strict: true)) s,
  ];
  final List<String> domains = <String>[
    for (final String d in unionAll((FlowClass c) => c.domains))
      if (!coveredBySuffix(d, strict: false)) d,
  ];
  bool? ipIsPrivate;
  for (final FlowClass c in classes) {
    ipIsPrivate ??= c.ipIsPrivate;
  }

  return FlowClass(
    id: a.id,
    name: name ?? a.name,
    domains: domains,
    domainSuffixes: suffixes,
    domainKeywords: unionAll((FlowClass c) => c.domainKeywords),
    domainRegexes: unionAll((FlowClass c) => c.domainRegexes),
    ipCidrs: unionAll((FlowClass c) => c.ipCidrs),
    ports: unionIntAll((FlowClass c) => c.ports),
    portRanges: unionAll((FlowClass c) => c.portRanges),
    processNames: unionAll((FlowClass c) => c.processNames),
    processPaths: unionAll((FlowClass c) => c.processPaths),
    packageNames: unionAll((FlowClass c) => c.packageNames),
    protocols: unionAll((FlowClass c) => c.protocols),
    networks: unionAll((FlowClass c) => c.networks),
    ruleSetTags: unionAll((FlowClass c) => c.ruleSetTags),
    wifiSsids: unionAll((FlowClass c) => c.wifiSsids),
    sourceIpCidrs: unionAll((FlowClass c) => c.sourceIpCidrs),
    sourcePorts: unionIntAll((FlowClass c) => c.sourcePorts),
    ipIsPrivate: ipIsPrivate,
    logic: FlowLogic.or,
  );
}

bool _samePolicyTarget(FlowPolicy a, FlowPolicy b) =>
    a.enabled == b.enabled &&
    a.priority == b.priority &&
    a.action.type == b.action.type &&
    a.action.rejectMethod == b.action.rejectMethod &&
    a.poolId == b.poolId &&
    a.selectorType == b.selectorType &&
    a.selectedNodeId == b.selectedNodeId &&
    a.chainHops.map((ChainHop h) => h.encode).join(',') ==
        b.chainHops.map((ChainHop h) => h.encode).join(',') &&
    a.logHits == b.logHits &&
    a.fallbackPoolId == b.fallbackPoolId &&
    a.fallbackDirect == b.fallbackDirect &&
    a.flowClass.logic == FlowLogic.or &&
    b.flowClass.logic == FlowLogic.or &&
    !a.flowClass.invert &&
    !b.flowClass.invert &&
    // A catch-all must stay its own policy (it pins the tail and
    // would swallow the merged class into match-everything).
    !a.flowClass.isCatchAll &&
    !b.flowClass.isCatchAll &&
    // ip_is_private true/false in one OR class cannot both hold.
    (a.flowClass.ipIsPrivate == null ||
        b.flowClass.ipIsPrivate == null ||
        a.flowClass.ipIsPrivate == b.flowClass.ipIsPrivate);

/// Collapses consecutive same-target OR policies into one policy
/// whose class is the union of their conditions.
///
/// Only *consecutive* runs merge, so first-match order against
/// every other target is preserved exactly: a Clash subscription
/// with 9k rules grouped by target becomes a handful of policies
/// instead of 9k rows that freeze the strategy page. The first
/// policy of a run keeps its id; the name gains a rule count when
/// it looks like a raw imported rule.
List<FlowPolicy> compactConsecutivePolicies(
  List<FlowPolicy> policies, {
  int threshold = 0,
}) {
  if (policies.length < 2 || policies.length <= threshold) return policies;
  // Collect runs first, then batch-merge each run once:
  // incremental pairwise merging is O(n^2) on a 9k-rule import.
  final List<List<FlowPolicy>> runs = <List<FlowPolicy>>[];
  for (final FlowPolicy policy in policies) {
    bool joinsRun = false;
    if (runs.isNotEmpty && _samePolicyTarget(runs.last.last, policy)) {
      // ip_is_private true and false cannot share one OR class,
      // even with nulls in between.
      bool? effective;
      for (final FlowPolicy p in runs.last) {
        effective ??= p.flowClass.ipIsPrivate;
      }
      joinsRun = effective == null ||
          policy.flowClass.ipIsPrivate == null ||
          effective == policy.flowClass.ipIsPrivate;
    }
    if (joinsRun) {
      runs.last.add(policy);
    } else {
      runs.add(<FlowPolicy>[policy]);
    }
  }
  if (runs.length == policies.length) return policies;
  final List<FlowPolicy> out = <FlowPolicy>[
    for (final List<FlowPolicy> run in runs)
      if (run.length == 1)
        run.first
      else
        run.first.copyWith(
          flowClass: _mergeFlowClassesOrAll(
            <FlowClass>[for (final FlowPolicy p in run) p.flowClass],
          ),
        ),
  ];
  final List<int> runCounts = <int>[
    for (final List<FlowPolicy> run in runs) run.length,
  ];
  return <FlowPolicy>[
    for (int i = 0; i < out.length; i++)
      if (runCounts[i] > 1)
        out[i].copyWith(
          name: out[i].name.contains('条规则')
              ? out[i].name
              : '${_compactPolicyName(out[i])} · ${runCounts[i]} 条规则',
          flowClass: out[i].flowClass.copyWith(
                name: '${_compactPolicyName(out[i])} · ${runCounts[i]} 条规则',
              ),
        )
      else
        out[i],
  ];
}

String _compactPolicyName(FlowPolicy policy) {
  final String raw = policy.name.trim();
  // Raw imported rule names look like `DOMAIN-SUFFIX,example.com,Proxy`:
  // the target (last field) is the meaningful label.
  if (raw.contains(',')) {
    final String target = raw.split(',').last.trim();
    if (target.isNotEmpty) return target;
  }
  return raw.isEmpty ? '导入规则' : raw;
}

/// Emergency self-heal for profiles saved by older builds that
/// turned every imported rule into its own policy (9k+ rows froze
/// / crashed the strategy page and made the profile unopenable).
///
/// Steps, in order:
/// 1. consecutive same-target compaction (exact semantics);
/// 2. if still oversized, merge same-target OR policies across
///    the whole list into their first occurrence (routing order
///    between different targets can shift for overlapping
///    conditions, but the profile becomes usable again instead
///    of crashing — re-importing restores exact grouping);
/// 3. hard cap as a last resort so no stored profile can ever
///    take the UI down again.
List<FlowPolicy> healOversizedPolicies(List<FlowPolicy> policies) {
  const int softCap = 600;
  const int hardCap = 2000;
  if (policies.length <= softCap) {
    return compactConsecutivePolicies(policies, threshold: 120);
  }
  List<FlowPolicy> healed = compactConsecutivePolicies(policies);
  if (healed.length > softCap) {
    final List<FlowPolicy> merged = <FlowPolicy>[];
    final Map<String, int> indexByKey = <String, int>{};
    final Map<int, List<FlowClass>> classesByIndex = <int, List<FlowClass>>{};
    for (final FlowPolicy policy in healed) {
      final bool mergeable = policy.flowClass.logic == FlowLogic.or &&
          !policy.flowClass.invert &&
          !policy.flowClass.isCatchAll;
      if (!mergeable) {
        merged.add(policy);
        continue;
      }
      final String key = <Object?>[
        policy.enabled,
        policy.priority,
        policy.action.type.name,
        policy.action.rejectMethod,
        policy.poolId,
        policy.selectorType.name,
        policy.selectedNodeId,
        policy.chainHops.map((ChainHop h) => h.encode).join(','),
        policy.logHits,
        policy.fallbackPoolId,
        policy.fallbackDirect,
        policy.flowClass.ipIsPrivate,
      ].join('|');
      final int? at = indexByKey[key];
      if (at == null) {
        indexByKey[key] = merged.length;
        classesByIndex[merged.length] = <FlowClass>[policy.flowClass];
        merged.add(policy);
      } else {
        classesByIndex[at]!.add(policy.flowClass);
      }
    }
    // Batch-merge each target group once (linear, not O(n^2)).
    classesByIndex.forEach((int at, List<FlowClass> classes) {
      if (classes.length > 1) {
        merged[at] = merged[at].copyWith(
          flowClass: _mergeFlowClassesOrAll(classes),
        );
      }
    });
    healed = merged;
  }
  if (healed.length > hardCap) {
    healed = healed.sublist(0, hardCap);
  }
  return healed;
}
