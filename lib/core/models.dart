/// SkyLane core data models (route D: engine / rules).
///
/// Pure Dart, no platform dependencies. Everything here is JSON
/// serialisable so profiles, subscriptions and nodes can be persisted as
/// plain JSON files by the platform layer.
///
/// The routing model has four layers, mirroring the product concept:
///   1. [FlowClass]  — what traffic looks like (match conditions)
///   2. [FlowAction] — what to do with it (route / direct / block / ...)
///   3. [FlowPolicy] — binds a class + action to an exit pool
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
/// [forceUsable] treats an info-looking node as a real exit.
/// [deleted] is the 已删除名单 for subscription nodes: the node
/// leaves every list / pool and a subscription update does not
/// bring it back; it can be restored from 全部节点 → 已删除.
/// Legacy [hidden] (the old 隐藏节点 switch) is read as the
/// same deleted state so old data lands in that list instead
/// of vanishing with no way back.
class NodeOverride {
  const NodeOverride({
    this.alias,
    this.region,
    this.forceUsable = false,
    this.hidden = false,
    this.deleted = false,
  });

  final String? alias;

  /// Region code override; null = keep the node's own, empty =
  /// explicitly unknown.
  final String? region;
  final bool forceUsable;
  final bool hidden;
  final bool deleted;

  /// Deleted-list state, including legacy hidden data.
  bool get isDeleted => deleted || hidden;

  NodeOverride copyWith({
    String? alias,
    String? region,
    bool? forceUsable,
    bool? hidden,
    bool? deleted,
  }) =>
      NodeOverride(
        alias: alias ?? this.alias,
        region: region ?? this.region,
        forceUsable: forceUsable ?? this.forceUsable,
        hidden: hidden ?? this.hidden,
        deleted: deleted ?? this.deleted,
      );

  bool get isEmpty =>
      (alias == null || alias!.trim().isEmpty) &&
      region == null &&
      !forceUsable &&
      !hidden &&
      !deleted;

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
        if (deleted) 'deleted': true,
      };

  factory NodeOverride.fromJson(Map<String, dynamic> json) => NodeOverride(
        alias: _strOrNull(json['alias']),
        region: json.containsKey('region') ? _str(json['region']) : null,
        forceUsable: _bool(json['forceUsable']),
        hidden: _bool(json['hidden']),
        deleted: _bool(json['deleted']),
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
/// When [chainHops] is non-empty the pool is a proxy chain
/// （代理链） instead: traffic enters the first hop and each hop
/// dials through the previous one, leaving from the last hop.
/// Each hop is a whole pool or a specified node (the shared
/// ChainHop model). Legacy stored [chainNodeIds] migrate to
/// node hops on load; [chainNodeIds] remains as the derived
/// node-hop mirror so member counting / display keep working.
/// Exit kind is a pool attribute and decides where it appears:
/// dedicated pools in the dedicated list, shared pools in the
/// shared list, single-node exits as single cards.
enum ExitKind { dedicated, shared, single }

class ExitPool {
  ExitPool({
    required this.id,
    required this.name,
    List<String>? nodeIds,
    List<String>? regionFilter,
    List<String>? excludedNodeIds,
    List<String>? chainNodeIds,
    List<ChainHop>? chainHops,
    List<ChainHop>? frontChainHops,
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
    this.originRuleId,
    this.originPoolId,
    this.generatedByRule = false,
    this.showOnHome = true,
    this.sourceTemplateId,
    this.sourceModified = false,
    this.customName = false,
  })  : urltestUrl = _normalizedUrltestUrl(urltestUrl),
        nodeIds = nodeIds ?? <String>[],
        regionFilter = regionFilter ?? <String>[],
        excludedNodeIds = excludedNodeIds ?? <String>[],
        chainHops = List<ChainHop>.unmodifiable(
          chainHops ??
              <ChainHop>[
                for (final String id in chainNodeIds ?? const <String>[])
                  ChainHop.node(id),
              ],
        ),
        frontChainHops =
            List<ChainHop>.unmodifiable(frontChainHops ?? const <ChainHop>[]),
        sourceSubscriptionIds = sourceSubscriptionIds ?? <String>[],
        protocolFilter = protocolFilter ?? <String>[],
        nameKeywords = nameKeywords ?? <String>[],
        nameExcludeKeywords = nameExcludeKeywords ?? <String>[];

  final String id;
  final String name;
  final List<String> nodeIds;

  /// Ordered hops for a proxy chain （代理链）: hop 1 is dialed
  /// directly, hop i+1 is dialed through hop i, and traffic
  /// exits from the last hop. Each hop is a whole pool
  /// （经过池， by its own selector mode) or a specified node.
  /// Empty (the default) = ordinary pool. Any unknown /
  /// WireGuard / duplicate / cyclic hop breaks the whole chain
  /// in the compiler (fallback / reject); it never skips the
  /// hop or degrades to ordinary pool behaviour.
  final List<ChainHop> chainHops;

  /// Node-hop ids of [chainHops], in order — the legacy mirror
  /// member counting / display / reference cleanup read. Pool
  /// hops have no node id and do not appear here.
  List<String> get chainNodeIds => <String>[
        for (final ChainHop hop in chainHops)
          if (hop.nodeId != null) hop.nodeId!,
      ];

  /// Pool-hop ids of [chainHops], in order.
  List<String> get chainHopPoolIds => <String>[
        for (final ChainHop hop in chainHops)
          if (hop.poolId != null) hop.poolId!,
      ];

  /// Whether this pool is configured as a proxy chain.
  bool get isChain => chainHops.isNotEmpty;

  /// Front chain hops （出口池链式代理） in dial order
  /// （本机 → 跳1 → … → 池成员 → 目标）: every member clone of
  /// this pool dials through these hops, wherever the pool is
  /// used (final exit, rule exit, fallback, or itself a hop of
  /// a rule / node chain — the fronts stack, never bypass).
  /// Empty (the default) = chain off, members dial as before
  /// (their own fronts apply). A none hop strips members' own
  /// fronts, a tail inherit hop inserts them after the
  /// concrete hops, exactly like a rule chain. Any invalid
  /// hop (missing / WireGuard / duplicate / self / cyclic
  /// across pools) makes the whole pool fail closed in the
  /// compiler; it never skips the hop or dials members bare.
  final List<ChainHop> frontChainHops;

  /// Whether this pool carries a front chain.
  bool get frontChainEnabled => frontChainHops.isNotEmpty;

  /// True when every front hop is none: member clones compile
  /// detour-free, so their own fronts do not apply.
  bool get frontChainAllNone =>
      frontChainHops.isNotEmpty &&
      frontChainHops.every((ChainHop h) => h.mode == ChainFrontMode.none);

  /// Whether the front chain has a concrete hop （经过池 /
  /// 指定节点） members must dial through: a DIRECT member or
  /// a WireGuard member cannot honour it and must not be
  /// offered as a bypass around the chain.
  bool get frontChainHasConcrete =>
      frontChainHops.any((ChainHop h) => h.isConcrete);

  /// Every pool / node referenced by a front hop, in hop order.
  List<String> get frontHopPoolIds => <String>[
        for (final ChainHop hop in frontChainHops)
          if (hop.poolId != null) hop.poolId!,
      ];

  /// Every pool referenced by this pool's own dial path:
  /// front-chain hops plus proxy-chain hops. Reference
  /// retention / deletion checks read this so a pool hop is
  /// never deleted from under a chain.
  List<String> get referencedHopPoolIds => <String>[
        ...frontHopPoolIds,
        ...chainHopPoolIds,
      ];

  List<String> get frontHopNodeIds => <String>[
        for (final ChainHop hop in frontChainHops)
          if (hop.nodeId != null) hop.nodeId!,
      ];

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

  /// The pool IS the group: members + this selector mode + the
  /// manual pin below live on the pool, and a rule only binds
  /// [FlowPolicy.poolId]. Every pool-bound rule owns a dedicated
  /// pool ([generatedByRule] / [originRuleId]) cloned from the
  /// template pool it first picked, so editing this mode or pin
  /// moves only that rule (or, for a template / final pool, only
  /// the final exit and future clones — never existing rules).
  /// The one exception is a rule's direct single-node pin
  /// ([FlowPolicy.directNodeId]), which builds no pool.
  /// Switching mode never clears [selectedNodeId]: the pin is
  /// kept on the pool and restored when switching back to
  /// manual. Interval / tolerance are global per mode (settings),
  /// so they survive mode switches by construction.
  final SelectorType selectorType;

  /// Manual pin for [SelectorType.manual]: the member (or the
  /// DIRECT / REJECT sentinel) this group currently exits via.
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
  /// (the pool outbound itself and chain clones of it).
  /// Interval / tolerance have no per-pool override: those stay
  /// global per selector mode. A malformed value is kept as
  /// stored (so the editor can show and fix it) but the compiler
  /// falls back to the global URL and validation warns.
  final String? urltestUrl;

  /// Rule this pool is dedicated to: the rule cloned it from a
  /// template pool when it was created (or when legacy data was
  /// migrated), and only that rule's edits land here. Null for
  /// template / final / manually created pools. The proxy page
  /// folds / labels dedicated pools by this marker instead of
  /// guessing from the name.
  final String? originRuleId;

  /// Template pool this dedicated pool was cloned from, or null
  /// when the definition was built fresh in the rule editor.
  /// Provenance only: later template edits never propagate here.
  final String? originPoolId;

  /// True when this pool is a rule's dedicated pool (see
  /// [originRuleId] / [originPoolId]). Old JSON without the
  /// marker loads as false and migration re-clones.
  final bool generatedByRule;

  /// Whether this pool is shown in the home multi-pool area.
  /// A per-pool display attribute (not an AppSettings item, so
  /// it does not join the settings 一键推荐 registry): preset
  /// template pools, manually created pools and rule-dedicated
  /// pools all default to shown, and the user can hide any of
  /// them from the proxy page pool card. Old JSON without the
  /// key loads as shown; only an explicit false is serialised,
  /// so untouched pools keep their previous JSON shape. A
  /// stashed preset template (see
  /// [RoutingProfile.preservedBuiltinPools]) keeps its flag in
  /// the stash and still counts for home display through
  /// [RoutingProfile.homePools] — hiding it there is the same
  /// switch, not a second setting.
  final bool showOnHome;

  /// Built-in template （场景模板 id, e.g. `preset-full`) this
  /// pool came from when that template was applied: a preset
  /// template pool itself, or the dedicated pool cloned for one
  /// of its rules. Null = a user pool (self-made / imported /
  /// cloned for a user rule) — including every pool in JSON
  /// saved before source marking existed, which therefore
  /// counts as a user asset and is never cancelled by a scene
  /// switch. See [FlowPolicy.sourceTemplateId].
  final String? sourceTemplateId;

  /// True once the user edits this template-sourced pool
  /// (members / mode / pin / …) through a core save path (see
  /// [markSourceModifications]). A modified dedicated pool is
  /// stashed — not dropped — when its unmodified template rule
  /// is cancelled by a scene switch, and restored as the same
  /// pool when the template returns. Meaningless (false) when
  /// [sourceTemplateId] is null.
  final bool sourceModified;

  /// User renamed this dedicated exit; rule renames no longer
  /// overwrite it.
  final bool customName;

  /// Whether this pool was stamped by applying a built-in
  /// template (see [sourceTemplateId]).
  bool get isTemplateSourced => sourceTemplateId != null;

  /// Whether this pool is a subscription-imported group
  /// (see [sourceSubscriptionId]). A rule's dedicated clone
  /// deliberately does not carry the marker: it follows its
  /// rule's classification instead.
  bool get isSubscriptionSourced =>
      (sourceSubscriptionId ?? '').trim().isNotEmpty;

  /// Template-sourced and never edited since: scene switches
  /// may cancel / stash it with its rule.
  bool get isUnmodifiedTemplatePool =>
      sourceTemplateId != null && !sourceModified;

  /// True when this pool is one rule's dedicated pool （专属池）:
  /// the generatedByRule flag, or an origin rule left by an
  /// older build that only stamped [originRuleId].
  bool get isDedicatedPool => generatedByRule || originRuleId != null;

  ExitKind get exitKind =>
      isDedicatedPool ? ExitKind.dedicated : ExitKind.shared;

  /// True for a built-in purpose template pool (AI / 流媒体 /
  /// 游戏 / 社交 / 开发）: a clone source for new rules, never
  /// the catch-all. Unreferenced ones leave the live pool list
  /// for [RoutingProfile.preservedBuiltinPools] (see
  /// [stashUnreferencedTemplatePools]); referenced ones stay
  /// live and are labelled as such.
  bool get isBuiltinTemplatePool =>
      isReservedBuiltinPoolId(id) && id != kReservedFallbackPoolId;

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
    List<ChainHop>? chainHops,
    List<ChainHop>? frontChainHops,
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
    String? originRuleId,
    bool clearOriginRuleId = false,
    String? originPoolId,
    bool clearOriginPoolId = false,
    bool? generatedByRule,
    bool? showOnHome,
    String? sourceTemplateId,
    bool clearSourceTemplateId = false,
    bool? sourceModified,
    bool? customName,
  }) {
    return ExitPool(
      id: id,
      name: name ?? this.name,
      nodeIds: nodeIds ?? List<String>.of(this.nodeIds),
      regionFilter: regionFilter ?? List<String>.of(this.regionFilter),
      excludedNodeIds: excludedNodeIds ?? List<String>.of(this.excludedNodeIds),
      // Explicit chainHops win; explicit legacy chainNodeIds
      // convert to node hops; omitting both keeps stored hops.
      chainHops: chainHops ??
          (chainNodeIds == null
              ? List<ChainHop>.of(this.chainHops)
              : <ChainHop>[
                  for (final String id in chainNodeIds) ChainHop.node(id),
                ]),
      // An explicit empty list switches the front chain off;
      // omitting the parameter keeps the stored hops.
      frontChainHops: frontChainHops ?? List<ChainHop>.of(this.frontChainHops),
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
      originRuleId:
          clearOriginRuleId ? null : (originRuleId ?? this.originRuleId),
      originPoolId:
          clearOriginPoolId ? null : (originPoolId ?? this.originPoolId),
      generatedByRule: generatedByRule ?? this.generatedByRule,
      showOnHome: showOnHome ?? this.showOnHome,
      sourceTemplateId: clearSourceTemplateId
          ? null
          : (sourceTemplateId ?? this.sourceTemplateId),
      sourceModified: clearSourceTemplateId
          ? false
          : (sourceModified ?? this.sourceModified),
      customName: customName ?? this.customName,
    );
  }

  /// Copy under a new [id] and/or [name], every other field
  /// (membership, selector, pin, source marker, probe URL)
  /// preserved exactly. Load-time pool-id de-duplication and
  /// fallback-pool self-heal move a definition this way instead
  /// of rebuilding it field by field and risking a dropped one.
  ExitPool copyWithIdentity({String? id, String? name}) => ExitPool(
        id: id ?? this.id,
        name: name ?? this.name,
        nodeIds: List<String>.of(nodeIds),
        regionFilter: List<String>.of(regionFilter),
        excludedNodeIds: List<String>.of(excludedNodeIds),
        chainHops: List<ChainHop>.of(chainHops),
        frontChainHops: List<ChainHop>.of(frontChainHops),
        sourceSubscriptionIds: List<String>.of(sourceSubscriptionIds),
        protocolFilter: List<String>.of(protocolFilter),
        nameKeywords: List<String>.of(nameKeywords),
        nameExcludeKeywords: List<String>.of(nameExcludeKeywords),
        excludeMultiplierAbove: excludeMultiplierAbove,
        includeAll: includeAll,
        includeDirect: includeDirect,
        includeReject: includeReject,
        selectorType: selectorType,
        selectedNodeId: selectedNodeId,
        sourceSubscriptionId: sourceSubscriptionId,
        urltestUrl: urltestUrl,
        originRuleId: originRuleId,
        originPoolId: originPoolId,
        generatedByRule: generatedByRule,
        showOnHome: showOnHome,
        sourceTemplateId: sourceTemplateId,
        sourceModified: sourceModified,
        customName: customName,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'nodeIds': nodeIds,
        'regionFilter': regionFilter,
        if (excludedNodeIds.isNotEmpty) 'excludedNodeIds': excludedNodeIds,
        // Omitted when empty so ordinary pools serialise exactly as
        // before chains existed; fromJson defaults a missing key
        // to an empty list for the reverse direction.
        if (chainHops.isNotEmpty)
          'chainHops': chainHops.map((ChainHop h) => h.toJson()).toList(),
        // Omitted when the front chain is off, so pools without
        // one serialise exactly as before it existed.
        if (frontChainHops.isNotEmpty)
          'frontChainHops':
              frontChainHops.map((ChainHop h) => h.toJson()).toList(),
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
        if (originRuleId != null) 'originRuleId': originRuleId,
        if (originPoolId != null) 'originPoolId': originPoolId,
        if (generatedByRule) 'generatedByRule': true,
        // Omitted when shown (the default), so pools the user
        // never hid serialise exactly as before showOnHome.
        if (!showOnHome) 'showOnHome': false,
        // Omitted for user pools / unmodified template pools, so
        // their JSON shape is unchanged; old JSON without the
        // keys loads as a user pool (never scene-cancelled).
        if (sourceTemplateId != null) 'sourceTemplateId': sourceTemplateId,
        if (sourceModified) 'sourceModified': true,
        if (customName) 'customName': true,
      };

  factory ExitPool.fromJson(Map<String, dynamic> json) => ExitPool(
        id: _str(json['id']),
        // Default fallback pool renamed Proxy → 兜底池;
        // a user-customised name is preserved verbatim.
        name: _str(json['id']) == 'pool-proxy' &&
                _str(json['name']) == 'Proxy' &&
                !_bool(json['customName'])
            ? '兜底池'
            : _str(json['name']),
        nodeIds: _strList(json['nodeIds']),
        regionFilter: _strList(json['regionFilter']),
        excludedNodeIds: _strList(json['excludedNodeIds']),
        // New chainHops win; legacy chainNodeIds migrate to
        // node hops in the constructor.
        chainNodeIds: _strList(json['chainNodeIds']),
        chainHops: json['chainHops'] == null
            ? null
            : chainHopsFromJson(json['chainHops']),
        frontChainHops: chainHopsFromJson(json['frontChainHops']),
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
        originRuleId: _strOrNull(json['originRuleId']),
        originPoolId: _strOrNull(json['originPoolId']),
        generatedByRule: _bool(json['generatedByRule']),
        // Old JSON has no key: shown, matching the preset /
        // manual / dedicated default.
        showOnHome: _bool(json['showOnHome'], true),
        sourceTemplateId: _strOrNull(json['sourceTemplateId']),
        sourceModified: _bool(json['sourceModified']),
        customName: _bool(json['customName']),
      );
}

/// Built-in （兜底/用途） pool ids and their reserved display
/// names. This is the model-layer copy of the preset table in
/// presets.dart (`builtinPoolIds` / `purposePools`): models.dart
/// cannot import presets.dart (presets imports models), and the
/// identity guards below must live where every layer — editor,
/// import mapper, compiler, engine upsert — can reach them
/// without a cycle. Keep the two tables in sync; a pool id in
/// this map is a built-in pool, and its name is reserved for
/// that id alone (a user/imported pool may not take `兜底池`,
/// `AI池`, … even in a scene that does not preset that pool,
/// because a later scene switch would then hold two pools
/// answering to the same name).
const Map<String, String> kReservedBuiltinPoolNames = <String, String>{
  'pool-proxy': '兜底池',
  'pool-ai': 'AI池',
  'pool-streaming': '流媒体池',
  'pool-game': '游戏池',
  'pool-social': '社交池',
  'pool-dev': '开发池',
};

/// The catch-all （兜底） pool id; see [kReservedBuiltinPoolNames].
const String kReservedFallbackPoolId = 'pool-proxy';

bool isReservedBuiltinPoolId(String id) =>
    kReservedBuiltinPoolNames.containsKey(id);

/// Name comparison key for pool-name uniqueness: trimmed and
/// case-folded, so `Proxy`, ` proxy ` and `PROXY` are one name.
String normalizedPoolName(String name) => name.trim().toLowerCase();

/// Why [name] may not be given to the pool [poolId] (null = a
/// pool being created) given the [otherPoolNames] already in
/// the profile, or null when the name is free. A built-in pool
/// may keep (or return to) its own reserved name, but may not
/// take another built-in's; any other pool may not take a
/// reserved name at all. The pool editor blocks saving on a
/// non-null result instead of merely warning.
String? poolNameConflict(
  String name, {
  String? poolId,
  Iterable<String> otherPoolNames = const <String>[],
}) {
  final String wanted = normalizedPoolName(name);
  if (wanted.isEmpty) return '先给出口池起个名字';
  for (final String other in otherPoolNames) {
    if (normalizedPoolName(other) == wanted) {
      return '已有同名出口池「${name.trim()}」，请换一个名称';
    }
  }
  for (final MapEntry<String, String> builtin
      in kReservedBuiltinPoolNames.entries) {
    if (normalizedPoolName(builtin.value) == wanted && builtin.key != poolId) {
      return '「${builtin.value}」是内置出口池的名称，不能给其他池使用，请换一个名称';
    }
  }
  return null;
}

/// One pool-identity violation found by [poolIdentityIssues].
class PoolIdentityIssue {
  const PoolIdentityIssue(this.code, this.message, {this.poolId});

  /// Stable machine-readable id: `pool_id_duplicate`,
  /// `pool_name_duplicate`, `pool_name_reserved`,
  /// `builtin_pool_source_marked`, `pool_id_empty`,
  /// `pool_name_empty`.
  final String code;
  final String message;
  final String? poolId;

  @override
  String toString() => 'PoolIdentityIssue($code, $message)';
}

/// Every identity violation in [pools]: duplicate ids,
/// duplicate names (trim/case-folded), a built-in pool
/// stamped with
/// [ExitPool.sourceSubscriptionId] (the marker that lets a
/// subscription re-import replace a pool in place — on a
/// built-in id that replacement silently overwrites the
/// catch-all/purpose definition, which is exactly the
/// corruption the load-time self-heal repairs), and empty
/// ids/names. Reserved built-in names are only checked with
/// [checkReservedNames]: a full-strategy import legitimately
/// carries its own `Proxy` group as the profile's only pool,
/// so the write-path guard must not reject it — reserving
/// built-in names is the pool editor's job (see
/// [poolNameConflict]) plus the import mapper's refusal to
/// overwrite a built-in pool. Pure check;
/// [assertPoolIdentitiesValid] is the throwing form.
List<PoolIdentityIssue> poolIdentityIssues(
  List<ExitPool> pools, {
  bool checkReservedNames = false,
}) {
  final List<PoolIdentityIssue> issues = <PoolIdentityIssue>[];
  final Set<String> seenIds = <String>{};
  final Map<String, String> nameOwner = <String, String>{};
  for (final ExitPool pool in pools) {
    if (pool.id.trim().isEmpty) {
      issues
          .add(PoolIdentityIssue('pool_id_empty', '出口池「${pool.name}」的 id 为空'));
    } else if (!seenIds.add(pool.id)) {
      issues.add(PoolIdentityIssue(
          'pool_id_duplicate', '出口池 id 重复：${pool.id}（「${pool.name}」）',
          poolId: pool.id));
    }
    if (pool.name.trim().isEmpty) {
      issues.add(PoolIdentityIssue('pool_name_empty', '出口池 ${pool.id} 的名称为空',
          poolId: pool.id));
    } else {
      final String key = normalizedPoolName(pool.name);
      final String? owner = nameOwner[key];
      if (owner != null && owner != pool.id) {
        issues.add(PoolIdentityIssue(
            'pool_name_duplicate', '出口池名称重复：「${pool.name}」',
            poolId: pool.id));
      } else {
        nameOwner[key] = pool.id;
      }
      final String? conflict = checkReservedNames
          ? poolNameConflict(pool.name, poolId: pool.id)
          : null;
      if (conflict != null) {
        issues.add(
            PoolIdentityIssue('pool_name_reserved', conflict, poolId: pool.id));
      }
    }
    if (isReservedBuiltinPoolId(pool.id) &&
        (pool.sourceSubscriptionId ?? '').trim().isNotEmpty) {
      issues.add(PoolIdentityIssue(
          'builtin_pool_source_marked',
          '内置出口池「${pool.name}」（${pool.id}）不能带订阅来源标记，'
              '否则订阅更新会把导入组写进内置池',
          poolId: pool.id));
    }
  }
  return issues;
}

/// Write-path guard for pool identity: throws [StateError]
/// listing every violation when [pools] breaks the rules in
/// [poolIdentityIssues]. The engine's `upsertPool` /
/// `applyProfile` layer calls this on the pool list it is
/// about to persist (for an upsert: the existing pools with
/// the incoming pool applied), so a duplicate id/name or a
/// source-marked built-in can never be written in the first
/// place; load-time repair (fromJson de-duplication, fallback
/// self-heal) is only for documents older builds already
/// wrote. [context] names the caller in the error.
void assertPoolIdentitiesValid(List<ExitPool> pools, {String context = ''}) {
  final List<PoolIdentityIssue> issues = poolIdentityIssues(pools);
  if (issues.isNotEmpty) {
    throw StateError(
      '${context.isEmpty ? '出口池身份校验失败' : context}：'
      '${issues.map((PoolIdentityIssue i) => i.message).join('；')}',
    );
  }
}

/// Single-pool upsert guard: [incoming] itself must be
/// writable into [existing] — non-empty id/name, no other
/// pool (different id) answering to its name, and no source
/// marker on a built-in id. Scoped to the incoming pool on
/// purpose: a legacy profile already carrying a duplicate
/// elsewhere must not make every unrelated pool save throw;
/// whole-list validation is [assertPoolIdentitiesValid],
/// for profile-level writes.
void assertPoolUpsertValid(List<ExitPool> existing, ExitPool incoming) {
  final List<String> problems = <String>[
    if (incoming.id.trim().isEmpty) '出口池「${incoming.name}」的 id 为空',
    if (incoming.name.trim().isEmpty) '出口池 ${incoming.id} 的名称为空',
    if (existing.any((ExitPool pool) =>
        pool.id != incoming.id &&
        normalizedPoolName(pool.name) == normalizedPoolName(incoming.name)))
      '已有同名出口池「${incoming.name}」，请换一个名称',
    if (isReservedBuiltinPoolId(incoming.id) &&
        (incoming.sourceSubscriptionId ?? '').trim().isNotEmpty)
      '内置出口池「${incoming.name}」（${incoming.id}）不能带订阅来源标记',
  ];
  if (problems.isNotEmpty) {
    throw StateError('保存出口池「${incoming.name}」被拒绝：${problems.join('；')}');
  }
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

/// How a pool (the group) picks its current node. sing-box natively
/// offers `selector` (manual) and `urltest` (lowest latency). Every
/// non-manual mode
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

  /// selector: user-picked node ([ExitPool.selectedNodeId]).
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

  /// Inverse of [encode]; null on a damaged entry.
  static ChainHop? decode(String raw) {
    final List<String> parts = raw.split(':');
    if (parts.length != 3) return null;
    return switch (parts[0]) {
      'none' => const ChainHop.none(),
      'inherit' => const ChainHop.inherit(),
      'node' => parts[2].isEmpty ? null : ChainHop.node(parts[2]),
      'pool' => parts[1].isEmpty ? null : ChainHop.pool(parts[1]),
      _ => null,
    };
  }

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

/// Layer 3 — binds a [FlowClass] + [FlowAction] to an exit.
/// Policies are evaluated top-down; first match wins. The exit
/// is the rule's own dedicated pool ([poolId], cloned from the
/// template it first picked; members + mode + pin live there),
/// or a direct single-node pin ([directNodeId]) that builds no
/// pool at all.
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
    this.sourceTemplateId,
    this.sourceModified = false,
    this.sourceSubscriptionId,
    this.sharedExit = false,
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
  /// [FlowActionType.route], ignored otherwise. One rule, one
  /// pool: a pool-bound rule's [poolId] is its own dedicated
  /// pool (cloned from the template it first picked, marked
  /// [ExitPool.generatedByRule] / [ExitPool.originRuleId]);
  /// members, mode and pin live on that pool alone. A direct
  /// single-node pin rule keeps [poolId] pointing at that same
  /// dedicated pool — the retention is the whole mechanism, so
  /// switching back to a pool mode rebinds the same pool and
  /// never clones a new one; the pool group is also the
  /// fallback when the pinned node disappears. [poolId] may
  /// point at a template pool only before migration / first
  /// pool-mode save (a pin rule that never picked a pool, or
  /// legacy data), and may be null for a rule created straight
  /// as a direct pin.
  final String? poolId;

  /// Direct-pin marker, and nothing else. Mode lives on the
  /// dedicated pool ([ExitPool.selectorType]), never on the
  /// rule: [SelectorType.manual] + [selectedNodeId] is a direct
  /// single-node pin (see [directNodeId]); every other value is
  /// inert legacy data that migration folds into the rule's
  /// dedicated clone and normalises back to
  /// [SelectorType.auto] with no pin. Writers therefore store
  /// exactly two shapes: pool-bound = auto + no pin + [poolId]
  /// is the dedicated pool; direct pin = manual + node id.
  final SelectorType selectorType;

  /// The direct single-node pin when [selectorType] is
  /// [SelectorType.manual]: the rule routes straight to that
  /// node's outbound (or direct / reject for the sentinels),
  /// creating no pool and no selector group. Null = follow the
  /// bound pool's group. A pin left over from a non-manual
  /// legacy mode is inert and cleared by migration.
  final String? selectedNodeId;

  /// The direct single-node pin this rule routes to, or null
  /// when it follows its bound pool's group. Inside a chain the
  /// pin is inert except the REJECT sentinel (the chain exit
  /// group follows the pool's mode/pin); callers that compile
  /// the chain exclude it.
  String? get directNodeId =>
      selectorType == SelectorType.manual ? selectedNodeId : null;

  /// Whether this rule carries a direct single-node pin.
  bool get hasDirectPin => directNodeId != null;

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

  /// Built-in template （场景模板 id, e.g. `preset-full`) this
  /// rule came from when that template was applied. Null = a
  /// user rule: created by the user, imported, duplicated, or
  /// loaded from JSON saved before source marking existed
  /// (stock data counts as user rules, so a scene switch never
  /// cancels a rule it cannot prove came from a template).
  /// User rules and modified template rules survive scene
  /// switches; an unmodified template rule the target scene
  /// does not contain is cancelled and its dedicated pool
  /// stashed (see [RoutingProfile.preservedScenePools]).
  final String? sourceTemplateId;

  /// True once the user edits this template rule (conditions /
  /// action / enabled / exit binding / direct pin / chain /
  /// fallback / …) through a core save path (see
  /// [markSourceModifications]). A modified template rule is
  /// retained across scene switches like a user rule, keeping
  /// its original [sourceTemplateId] so previews can say where
  /// it came from. Meaningless (false) for user rules.
  final bool sourceModified;

  /// Subscription this rule was imported from (strategy /
  /// template import), null for built-in template rules and
  /// rules the user created or copied. Stock rules saved
  /// before this marker existed load as null and count as
  /// self-built unless a provable source (the subscription
  /// template / merge base containing this rule id, an
  /// `imported-policy-*` id inside that template, or the
  /// applied `sub-template-<id>` profile) backfills it —
  /// never guessed from the rule name or conditions.
  final String? sourceSubscriptionId;

  /// Explicitly shares [poolId] with other rules/final instead
  /// of owning a dedicated clone. Migration must not split it.
  final bool sharedExit;

  /// Whether this rule was stamped by applying a built-in
  /// template (see [sourceTemplateId]).
  bool get isTemplateSourced => sourceTemplateId != null;

  /// Whether this rule came from a subscription import
  /// (see [sourceSubscriptionId]).
  bool get isSubscriptionSourced =>
      (sourceSubscriptionId ?? '').trim().isNotEmpty;

  /// The user's own rule: created from scratch or copied
  /// from a template / subscription rule (a copy strips
  /// both source markers). Self-built rules are never
  /// stashed or cleared by a template switch.
  bool get isSelfBuiltRule =>
      sourceTemplateId == null && !isSubscriptionSourced;

  /// Template-sourced and never edited since: a scene switch
  /// to a template without this rule cancels it (dedicated
  /// pool stashed for the return trip).
  bool get isUnmodifiedTemplateRule =>
      sourceTemplateId != null && !sourceModified;

  /// User rule, or a template rule the user has made their
  /// own: retained across scene switches either way.
  bool get survivesSceneSwitch => sourceTemplateId == null || sourceModified;

  FlowPolicy copyWith({
    String? name,
    FlowClass? flowClass,
    FlowAction? action,
    String? poolId,
    bool clearPoolId = false,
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
    String? sourceTemplateId,
    bool clearSourceTemplateId = false,
    bool? sourceModified,
    String? sourceSubscriptionId,
    bool clearSourceSubscriptionId = false,
    bool? sharedExit,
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
      poolId: clearPoolId ? null : (poolId ?? this.poolId),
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
      sourceTemplateId: clearSourceTemplateId
          ? null
          : (sourceTemplateId ?? this.sourceTemplateId),
      sourceModified: clearSourceTemplateId
          ? false
          : (sourceModified ?? this.sourceModified),
      sourceSubscriptionId: clearSourceSubscriptionId
          ? null
          : (sourceSubscriptionId ?? this.sourceSubscriptionId),
      sharedExit: sharedExit ?? this.sharedExit,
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
        // Omitted for user rules / unmodified template rules;
        // old JSON without the keys loads as a user rule.
        if (sourceTemplateId != null) 'sourceTemplateId': sourceTemplateId,
        if (sourceModified) 'sourceModified': true,
        if (sourceSubscriptionId != null)
          'sourceSubscriptionId': sourceSubscriptionId,
        if (sharedExit) 'sharedExit': true,
      };

  factory FlowPolicy.fromJson(Map<String, dynamic> json) => FlowPolicy(
        id: _str(json['id']),
        name: _str(json['name']),
        flowClass: FlowClass.fromJson(_map(json['flowClass'])),
        action: FlowAction.fromJson(_map(json['action'])),
        // Legacy lastPoolId / followPoolMode keys are ignored:
        // poolId retention + the manual pin are the whole state.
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
        sourceTemplateId: _strOrNull(json['sourceTemplateId']),
        sourceModified: _bool(json['sourceModified']),
        sourceSubscriptionId: _strOrNull(json['sourceSubscriptionId']),
        sharedExit: _bool(json['sharedExit']),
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
    this.selectedNodeId,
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

  /// The rule's dedicated pool (retained also while the rule
  /// is a direct pin, exactly as on [FlowPolicy.poolId]).
  final String? poolId;

  /// Direct single-node pin stashed with the binding (see
  /// [FlowPolicy.directNodeId]); null = the rule follows its
  /// pool's group. Rides along so a scene round-trip cannot
  /// silently turn a direct-pin rule into a pool-following
  /// one (or the reverse).
  final String? selectedNodeId;

  /// The policy's chain hops, stashed whole so a scene
  /// round-trip does not forget a multi-hop front.
  final List<ChainHop> chainHops;
  final String? fallbackPoolId;
  final bool fallbackDirect;

  bool get isEmpty =>
      poolId == null &&
      selectedNodeId == null &&
      chainHops.isEmpty &&
      fallbackPoolId == null &&
      !fallbackDirect;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (poolId != null) 'poolId': poolId,
        if (selectedNodeId != null) 'selectedNodeId': selectedNodeId,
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
        // Legacy lastPoolId was the retained dedicated pool of
        // a direct-pin rule whose poolId was stashed empty.
        poolId: _strOrNull(json['poolId']) ?? _strOrNull(json['lastPoolId']),
        selectedNodeId: _strOrNull(json['selectedNodeId']),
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

/// [seed] pool ids plus every pool reachable through their
/// front chains （出口池链式代理）, transitively: a pool a
/// referenced pool dials through is itself referenced, and so
/// is that pool's front, and so on. Expansion starts from the
/// seed only, so a front reference from an unreferenced pool
/// (or a self / cyclic front with no live root) keeps nothing
/// alive. [pools] supplies the definitions to expand through
/// (live pools, plus stashed ones where the caller wants a
/// stashed definition's front to count as retention).
Set<String> expandFrontPoolReferences(
  Set<String> seed,
  Iterable<ExitPool> pools,
) {
  final Map<String, ExitPool> byId = <String, ExitPool>{};
  for (final ExitPool pool in pools) {
    byId.putIfAbsent(pool.id, () => pool);
  }
  final Set<String> out = <String>{...seed};
  final List<String> queue = seed.toList();
  while (queue.isNotEmpty) {
    final ExitPool? pool = byId[queue.removeLast()];
    if (pool == null) continue;
    for (final String frontId in pool.referencedHopPoolIds) {
      if (out.add(frontId)) queue.add(frontId);
    }
  }
  return out;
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
    Map<String, ExitPool>? preservedScenePools,
    List<FlowPolicy>? preservedSubscriptionPolicies,
    Map<String, ExitPool>? preservedSubscriptionPools,
    List<String>? loadPoolIdRepairs,
  })  : loadPoolIdRepairs = loadPoolIdRepairs ?? const <String>[],
        policies = policies ?? <FlowPolicy>[],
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
        preservedBuiltinPools = preservedBuiltinPools ?? <String, ExitPool>{},
        preservedScenePools = preservedScenePools ?? <String, ExitPool>{},
        preservedSubscriptionPolicies =
            preservedSubscriptionPolicies ?? <FlowPolicy>[],
        preservedSubscriptionPools =
            preservedSubscriptionPools ?? <String, ExitPool>{};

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

  /// Built-in purpose template pools (AI / 流媒体 / …) kept out
  /// of the live pool list, keyed by pool id. Template pools
  /// are clone sources only: a template no live wiring
  /// references (no policy binding / fallback / chain hop, not
  /// the final exit) lives here instead of in [pools] — see
  /// [stashUnreferencedTemplatePools] — whether it is pristine
  /// or carries user edits (members, selector, pick,
  /// showOnHome), so the proxy page template fold and the rule
  /// editor clone-source picker read one definition. A
  /// referenced template stays in [pools] and has no entry
  /// here (the live definition supersedes any stash copy).
  /// Empty in profiles saved before template pools converged.
  final Map<String, ExitPool> preservedBuiltinPools;

  /// Dedicated pools stashed when a scene switch cancelled
  /// their unmodified template rule (the target scene does not
  /// contain that rule), keyed by pool id. Stashed pools are
  /// NOT live: they are absent from [pools], so they do not
  /// show on home / the proxy page and take no part in
  /// speedtests or compilation. When a scene containing the
  /// rule returns, the same pool (same id, members, mode, pin
  /// and edits) is restored live and rebound — never
  /// re-cloned, never duplicated. A pool referenced by live
  /// wiring (a retained rule's fallback / chain hop, the final
  /// exit) stays / returns live instead of stashing. Empty in
  /// profiles saved before source marking existed.
  final Map<String, ExitPool> preservedScenePools;

  /// Subscription rules put away by a template switch
  /// （一起收起）: not live — absent from [policies], so they
  /// neither match, show in the rule table, nor compile —
  /// but still subscription assets (their
  /// [FlowPolicy.sourceSubscriptionId] is kept), restored
  /// live automatically when that subscription's template
  /// is applied again. Empty unless the user chose to stash
  /// on a switch.
  final List<FlowPolicy> preservedSubscriptionPolicies;

  /// Pools put away with [preservedSubscriptionPolicies]:
  /// subscription groups and those rules' dedicated pools,
  /// keyed by pool id. A subscription group a self-built
  /// rule still references is NOT stashed (it stays live);
  /// see [resolveSubscriptionAssetsOnSwitch].
  final Map<String, ExitPool> preservedSubscriptionPools;

  /// Pool-id repairs [RoutingProfile.fromJson] had to make
  /// while loading this profile (duplicate/empty pool ids
  /// re-keyed, preserved-pool key/id mismatches fixed), one
  /// human-readable line each. Transient: never serialised,
  /// empty for profiles built in memory or loaded clean. The
  /// load layer surfaces these so a re-keyed pool is reported,
  /// never silent; references (policies, finalPoolId) keep
  /// pointing at the first pool that carried the id, which is
  /// the one they resolved to before the repair too.
  final List<String> loadPoolIdRepairs;

  ExitPool? poolById(String? id) {
    if (id == null) return null;
    for (final p in pools) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// The pool definition for [id] wherever it lives: the live
  /// pool first, else the stashed preset template. Clone-source
  /// pickers and template displays resolve through this, never
  /// [poolById] alone — an unreferenced template is stashed by
  /// design and must still be selectable / editable.
  ExitPool? poolOrPreservedById(String? id) =>
      poolById(id) ??
      (id == null
          ? null
          : preservedBuiltinPools[id] ??
              preservedScenePools[id] ??
              preservedSubscriptionPools[id]);

  /// Whether [poolId] is a stashed preset template (not live).
  bool isPreservedTemplatePool(String? poolId) =>
      poolId != null &&
      poolById(poolId) == null &&
      preservedBuiltinPools.containsKey(poolId);

  /// Whether [poolId] is a dedicated pool stashed with its
  /// cancelled template rule (not live, not shown, not probed).
  bool isPreservedScenePool(String? poolId) =>
      poolId != null &&
      poolById(poolId) == null &&
      preservedScenePools.containsKey(poolId);

  /// Whether [poolId] is a pool stashed with the subscription
  /// rules (not live, not shown, not probed).
  bool isPreservedSubscriptionPool(String? poolId) =>
      poolId != null &&
      poolById(poolId) == null &&
      preservedSubscriptionPools.containsKey(poolId);

  /// Live subscription rules in this profile.
  List<FlowPolicy> get subscriptionPolicies => <FlowPolicy>[
        for (final FlowPolicy policy in policies)
          if (policy.isSubscriptionSourced) policy
      ];

  /// Live subscription groups in this profile. Built-in
  /// pools never count, even if corrupt data stamped one,
  /// and a rule's dedicated clone follows its rule instead
  /// of counting as a group.
  List<ExitPool> get subscriptionPools => <ExitPool>[
        for (final ExitPool pool in pools)
          if (pool.isSubscriptionSourced &&
              !pool.isDedicatedPool &&
              !isReservedBuiltinPoolId(pool.id))
            pool,
      ];

  /// Subscription rules live + stashed (stashed assets are
  /// still subscription assets), de-duplicated by id.
  int get subscriptionRuleCount => <String>{
        for (final FlowPolicy policy in subscriptionPolicies) policy.id,
        for (final FlowPolicy policy in preservedSubscriptionPolicies)
          if (policy.isSubscriptionSourced) policy.id,
      }.length;

  /// Subscription groups live + stashed, de-duplicated by id.
  int get subscriptionPoolCount => <String>{
        for (final ExitPool pool in subscriptionPools) pool.id,
        for (final ExitPool pool in preservedSubscriptionPools.values)
          if (pool.isSubscriptionSourced &&
              !pool.isDedicatedPool &&
              !isReservedBuiltinPoolId(pool.id))
            pool.id,
      }.length;

  /// Whether any subscription rule/group exists, live or
  /// stashed — the switch prompt asks only then.
  bool get hasSubscriptionAssets =>
      subscriptionRuleCount > 0 || subscriptionPoolCount > 0;

  /// Subscription rule/group counts a switch to
  /// [targetSubscriptionId]'s template must ask about:
  /// every subscription asset except that subscription's
  /// own (its live assets stay, its stashed assets restore
  /// automatically). Live and stashed both count.
  ({int rules, int pools}) subscriptionAssetCountsExcluding(
    String? targetSubscriptionId,
  ) {
    final Set<String> ruleIds = <String>{
      for (final FlowPolicy policy in <FlowPolicy>[
        ...policies,
        ...preservedSubscriptionPolicies,
      ])
        if (policy.isSubscriptionSourced &&
            policy.sourceSubscriptionId != targetSubscriptionId)
          policy.id,
    };
    final Set<String> poolIds = <String>{
      for (final ExitPool pool in <ExitPool>[
        ...pools,
        ...preservedSubscriptionPools.values,
      ])
        if (pool.isSubscriptionSourced &&
            !pool.isDedicatedPool &&
            !isReservedBuiltinPoolId(pool.id) &&
            pool.sourceSubscriptionId != targetSubscriptionId)
          pool.id,
    };
    return (rules: ruleIds.length, pools: poolIds.length);
  }

  /// The stashed dedicated pool of rule [policyId], if any:
  /// the pool a returning scene restores instead of cloning.
  ExitPool? preservedScenePoolForRule(String policyId) {
    for (final ExitPool pool in preservedScenePools.values) {
      if (pool.originRuleId == policyId) return pool;
    }
    return null;
  }

  /// Every pool definition this profile carries, live first:
  /// the expansion source for front-chain references (a
  /// referenced pool's front may itself sit in a stash).
  List<ExitPool> get _allPoolDefinitions => <ExitPool>[
        ...pools,
        ...preservedBuiltinPools.values,
        ...preservedScenePools.values,
        ...preservedSubscriptionPools.values,
      ];

  /// Pool ids live wiring references: every policy's binding,
  /// fallback pool and chain-hop pools, plus the final exit,
  /// expanded through referenced pools' front chains (a pool
  /// a referenced pool dials through is referenced too).
  /// Provenance ([ExitPool.originPoolId]), stashed scene
  /// bindings and the stashed final exit are NOT references —
  /// those definitions live in the stash by design. This is
  /// the set that keeps a preset template in the live list.
  Set<String> get referencedPoolIds => expandFrontPoolReferences(
        <String>{
          for (final FlowPolicy policy in policies)
            ...<String?>[
              policy.poolId,
              policy.fallbackPoolId,
              ...policy.hopPoolIds,
            ].whereType<String>(),
          if (finalPoolId != null) finalPoolId!,
        },
        _allPoolDefinitions,
      );

  bool isPoolReferenced(String poolId) => referencedPoolIds.contains(poolId);

  /// Whether [poolId] is the default exit: the pool unmatched
  /// traffic leaves through (route.final). One definition for
  /// every 「默认出口」 label, so the rule card, the shared-pool
  /// picker and the fallback picker can never disagree. A
  /// stored [finalPoolId] behind final-direct is not the
  /// current default exit and is not labelled as one.
  bool isDefaultExitPool(String? poolId) =>
      !finalDirect && poolId != null && finalPoolId == poolId;

  /// Pool ids stashed wiring references: every preserved
  /// policy binding's pool / fallback / chain hops, plus the
  /// stashed final exit. These are not live references (see
  /// [referencedPoolIds] — they never keep a template pool in
  /// the live list), but they are retention references: a
  /// pool named here must survive deletion and must not be
  /// treated as an unreferenced orphan while the scene that
  /// restores the binding is away.
  Set<String> get preservedReferencedPoolIds => expandFrontPoolReferences(
        <String>{
          if (preservedFinalPoolId != null) preservedFinalPoolId!,
          for (final PolicyPoolBinding binding
              in preservedPolicyBindings.values)
            ...<String?>[
              binding.poolId,
              binding.fallbackPoolId,
              for (final ChainHop hop in binding.chainHops) hop.poolId,
            ].whereType<String>(),
          // A stashed pool definition's own front chain is
          // retention too: restoring the pool must not find
          // its front deleted from under it.
          for (final ExitPool pool in <ExitPool>[
            ...preservedBuiltinPools.values,
            ...preservedScenePools.values,
            ...preservedSubscriptionPools.values,
          ])
            ...pool.referencedHopPoolIds,
        },
        _allPoolDefinitions,
      );

  /// Every pool id any wiring references, live or stashed:
  /// the retention set deletion / conversion checks must use
  /// so a stashed binding or final exit is never silently
  /// dropped or rebound by an edit to the live list.
  Set<String> get allReferencedPoolIds => <String>{
        ...referencedPoolIds,
        ...preservedReferencedPoolIds,
      };

  /// Policies whose exit is [poolId] (pool-bound, not a direct
  /// single-node pin retained pool reference alone is still the
  /// rule's exit definition, so it counts for display).
  List<FlowPolicy> policiesUsingPool(String poolId) => <FlowPolicy>[
        for (final FlowPolicy policy in policies)
          if (policy.poolId == poolId && !policy.hasDirectPin) policy,
      ];

  /// How many wirings reference [poolId]: rule bindings,
  /// fallbacks, chain hops, other pools' front hops, the live
  /// final exit and stashed scene bindings / final exit.
  int poolReferenceCount(String poolId) {
    var n = 0;
    for (final FlowPolicy p in policies) {
      if (p.poolId == poolId) n++;
      if (p.fallbackPoolId == poolId) n++;
      if (p.hopPoolIds.contains(poolId)) n++;
    }
    if (finalPoolId == poolId) n++;
    if (preservedFinalPoolId == poolId) n++;
    // Another pool dialing through this one as its front hop
    // is a reference; a pool's own self-front is not (it is
    // an invalid chain, not a use).
    for (final ExitPool pool in _allPoolDefinitions) {
      if (pool.id != poolId && pool.referencedHopPoolIds.contains(poolId)) n++;
    }
    for (final PolicyPoolBinding b in preservedPolicyBindings.values) {
      if (b.poolId == poolId) n++;
      if (b.fallbackPoolId == poolId) n++;
      if (b.chainHops.any((ChainHop h) => h.poolId == poolId)) n++;
    }
    return n;
  }

  /// A shared pool nothing references any more （存量残留）:
  /// kept for the user to delete in one tap, labelled
  /// 未被使用， and inactive (not compiled, not probed).
  /// The fallback pool is hard-exempt — it stays on standby
  /// even when the default exit moves elsewhere — and
  /// dedicated / built-in template pools keep their own
  /// inactive / stash rules.
  bool isUnusedPool(ExitPool pool) =>
      pool.id != kReservedFallbackPoolId &&
      !pool.isDedicatedPool &&
      !pool.isBuiltinTemplatePool &&
      // Reachability, not the raw count: a pool named only by
      // an unreferenced pool's front chain (or a rootless
      // front cycle) routes nothing and is unused, even
      // though poolReferenceCount counts that front hop.
      !allReferencedPoolIds.contains(pool.id);

  List<ExitPool> get unusedPools =>
      pools.where(isUnusedPool).toList(growable: false);

  /// This profile with every currently-unused shared pool
  /// removed (one-tap cleanup of stock residue).
  RoutingProfile withoutUnusedPools() {
    final Set<String> drop = unusedPools.map((ExitPool p) => p.id).toSet();
    if (drop.isEmpty) return this;
    return copyWith(
      pools: pools.where((ExitPool p) => !drop.contains(p.id)).toList(),
    );
  }

  /// Auto-cleanup after an edit: shared pools that *became*
  /// unreferenced in this edit (referenced in [previous],
  /// zero references now) are deleted, so peeling the last
  /// rule off a shared pool leaves no 共用·0条 orphan.
  /// Pools already unused in [previous] are stock residue
  /// and stay until the user deletes them.
  RoutingProfile prunePoolsBecameUnused(RoutingProfile previous) {
    final Set<String> drop = <String>{
      for (final ExitPool pool in pools)
        if (isUnusedPool(pool) && previous.poolReferenceCount(pool.id) > 0)
          pool.id,
    };
    if (drop.isEmpty) return this;

    return copyWith(
        pools: pools.where((ExitPool p) => !drop.contains(p.id)).toList());
  }

  /// Dedicated pool kept only so a fixed-single-node rule can
  /// switch back: not a current exit, never listed/compiled/probed.
  bool isRetainedPinPool(ExitPool pool) {
    if (!pool.isDedicatedPool || pool.originRuleId == null) return false;
    final FlowPolicy? owner =
        policies.where((FlowPolicy p) => p.id == pool.originRuleId).firstOrNull;
    return owner != null &&
        owner.hasDirectPin &&
        owner.poolId == pool.id &&
        !_activeReferencePoolIds.contains(pool.id);
  }

  /// Pool ids kept active by wiring other than a dedicated
  /// pool's own rule actually using it: enabled route rules'
  /// fallback / chain hops, another enabled route rule binding
  /// the same pool as its exit, the live final exit, and every
  /// stashed reference ([preservedReferencedPoolIds] — a
  /// preserved binding / final exit naming the pool keeps it
  /// from reading as an unreferenced orphan). A disabled,
  /// direct/block-action or direct-pin rule's own binding is
  /// retention only and keeps nothing compiling or probing.
  Set<String> get _activeReferencePoolIds {
    final Set<String> out = <String>{...preservedReferencedPoolIds};
    // Front-chain expansion roots: every pool live wiring
    // actually dials through, including a rule's own dedicated
    // exit (its front must stay active even though the exit
    // itself is kept by ownerUses, not by this set).
    final Set<String> roots = <String>{...preservedReferencedPoolIds};
    for (final FlowPolicy policy in policies) {
      if (!policy.enabled || policy.action.type != FlowActionType.route) {
        continue;
      }
      if (policy.fallbackPoolId != null) {
        out.add(policy.fallbackPoolId!);
        roots.add(policy.fallbackPoolId!);
      }
      out.addAll(policy.hopPoolIds);
      roots.addAll(policy.hopPoolIds);
      final String? bound = policy.poolId;
      if (bound != null && !policy.hasDirectPin) {
        roots.add(bound);
        final ExitPool? pool = poolById(bound);
        // Another enabled rule sharing a pool keeps it active;
        // the owning rule itself is handled by whether it
        // actually uses the pool (see inactiveDedicatedPoolIds).
        if (pool == null || pool.originRuleId != policy.id) out.add(bound);
      }
    }
    if (!finalDirect && finalPoolId != null) {
      out.add(finalPoolId!);
      roots.add(finalPoolId!);
    }
    // A front pool of an active pool is active wiring: it
    // compiles and probes with the pool dialing through it.
    // An inactive pool's front gets no such root, so closing
    // a rule still lets its whole front chain go inactive.
    out.addAll(expandFrontPoolReferences(roots, _allPoolDefinitions));
    return out;
  }

  /// Dedicated pools no live wiring actually uses and no other
  /// reference keeps: the owning rule is gone (orphan, incl. a
  /// generated pool whose origin rule was never stamped),
  /// disabled, on a direct/block (or any non-route) action, on
  /// a direct single-node pin, or rebound to a different exit
  /// leaving this pool behind. Derived, never stored: closing
  /// / rebinding a rule stops its old pool compiling/probing/
  /// showing on home; reopening / rebinding back restores the
  /// same pool in place. A pool another enabled route rule
  /// binds, a fallback / chain hop / the final exit names, or
  /// stashed wiring ([preservedReferencedPoolIds]) references
  /// stays active.
  Set<String> get inactiveDedicatedPoolIds {
    final Set<String> keep = _activeReferencePoolIds;
    final Map<String, FlowPolicy> byId = <String, FlowPolicy>{
      for (final FlowPolicy policy in policies) policy.id: policy,
    };
    bool ownerUses(ExitPool pool) {
      final FlowPolicy? owner =
          pool.originRuleId == null ? null : byId[pool.originRuleId];
      return owner != null &&
          owner.enabled &&
          owner.action.type == FlowActionType.route &&
          !owner.hasDirectPin &&
          owner.poolId == pool.id;
    }

    return <String>{
      for (final ExitPool pool in pools)
        if (pool.isDedicatedPool && !ownerUses(pool) && !keep.contains(pool.id))
          pool.id,
    };
  }

  /// A dedicated pool whose rule no longer uses it: greyed,
  /// hidden on home, not compiled or probed.
  bool isPoolInactive(ExitPool pool) =>
      inactiveDedicatedPoolIds.contains(pool.id);

  /// Not compiled and not probed: an inactive dedicated
  /// pool, or a shared pool nothing references （未被使用
  /// stock residue). Unused pools still show on the exit
  /// page / home with their 未被使用 badge so the user can
  /// delete or rebind them.
  bool isPoolNotCompiled(ExitPool pool) =>
      isPoolInactive(pool) || isUnusedPool(pool);

  /// Exit kind for display/filtering: dedicated = one rule's own
  /// pool; shared = a live pool other rules/final may share.
  /// Single-node exits are policies with a direct pin, not pools.
  bool isSharedPool(ExitPool pool) => !pool.isDedicatedPool;

  /// Shared exit pools a rule may pick. Built-in purpose
  /// templates are not exit pools and never appear here;
  /// other rules' dedicated pools are listed separately only
  /// when the user turns on 显示专属池.
  List<ExitPool> get sharedPools => <ExitPool>[
        for (final ExitPool pool in pools)
          if (!pool.isDedicatedPool && !pool.isBuiltinTemplatePool) pool,
      ];

  @Deprecated('use sharedPools')
  List<ExitPool> get cloneSourcePools => sharedPools;

  /// Pools shown on home: shared pools, then active dedicated pools.
  List<ExitPool> get homePools {
    final List<ExitPool> out = <ExitPool>[];
    final ExitPool? fallback = poolById(kReservedFallbackPoolId);
    if (fallback != null && fallback.showOnHome) out.add(fallback);
    for (final ExitPool pool in pools) {
      if (!pool.showOnHome ||
          pool.id == kReservedFallbackPoolId ||
          pool.isBuiltinTemplatePool ||
          pool.isDedicatedPool) {
        continue;
      }
      out.add(pool);
    }
    for (final ExitPool pool in pools) {
      if (pool.showOnHome && pool.isDedicatedPool && !isPoolInactive(pool))
        out.add(pool);
    }
    return out;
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
    Map<String, ExitPool>? preservedScenePools,
    List<FlowPolicy>? preservedSubscriptionPolicies,
    Map<String, ExitPool>? preservedSubscriptionPools,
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
      preservedScenePools: preservedScenePools ??
          Map<String, ExitPool>.of(this.preservedScenePools),
      preservedSubscriptionPolicies: preservedSubscriptionPolicies ??
          List<FlowPolicy>.of(this.preservedSubscriptionPolicies),
      preservedSubscriptionPools: preservedSubscriptionPools ??
          Map<String, ExitPool>.of(this.preservedSubscriptionPools),
      loadPoolIdRepairs: loadPoolIdRepairs,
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
        if (preservedScenePools.isNotEmpty)
          'preservedScenePools': <String, dynamic>{
            for (final MapEntry<String, ExitPool> e
                in preservedScenePools.entries)
              e.key: e.value.toJson(),
          },
        if (preservedSubscriptionPolicies.isNotEmpty)
          'preservedSubscriptionPolicies': preservedSubscriptionPolicies
              .map((FlowPolicy p) => p.toJson())
              .toList(),
        if (preservedSubscriptionPools.isNotEmpty)
          'preservedSubscriptionPools': <String, dynamic>{
            for (final MapEntry<String, ExitPool> e
                in preservedSubscriptionPools.entries)
              e.key: e.value.toJson(),
          },
      };

  factory RoutingProfile.fromJson(Map<String, dynamic> json) {
    // Pool ids are the join key for policies, finalPoolId,
    // chain hops and compiled tags (poolTags is keyed by id):
    // a document carrying two pools under one id used to load
    // with the second silently shadowing the first in every
    // id-keyed map. Re-key later duplicates (and empty ids)
    // on load and report each repair on the profile; the
    // first pool keeps the id, so existing references keep
    // resolving to the pool they resolved to before.
    final List<String> poolIdRepairs = <String>[];
    final List<ExitPool> pools = _dedupeLoadedPoolIds(
      (json['pools'] is List)
          ? (json['pools'] as List)
              .whereType<Map>()
              .map((e) => ExitPool.fromJson(_map(e)))
              .toList()
          : <ExitPool>[],
      poolIdRepairs,
    );
    final Map<String, ExitPool> preservedBuiltinPools =
        json['preservedBuiltinPools'] is Map
            ? <String, ExitPool>{
                for (final MapEntry<dynamic, dynamic> e
                    in (json['preservedBuiltinPools'] as Map).entries)
                  if (e.value is Map)
                    e.key.toString(): _preservedPoolWithKeyId(
                      e.key.toString(),
                      ExitPool.fromJson(_map(e.value)),
                      poolIdRepairs,
                    ),
              }
            : <String, ExitPool>{};
    final Map<String, ExitPool> preservedScenePools =
        json['preservedScenePools'] is Map
            ? <String, ExitPool>{
                for (final MapEntry<dynamic, dynamic> e
                    in (json['preservedScenePools'] as Map).entries)
                  if (e.value is Map)
                    e.key.toString(): _preservedPoolWithKeyId(
                      e.key.toString(),
                      ExitPool.fromJson(_map(e.value)),
                      poolIdRepairs,
                    ),
              }
            : <String, ExitPool>{};
    final Map<String, ExitPool> preservedSubscriptionPools =
        json['preservedSubscriptionPools'] is Map
            ? <String, ExitPool>{
                for (final MapEntry<dynamic, dynamic> e
                    in (json['preservedSubscriptionPools'] as Map).entries)
                  if (e.value is Map)
                    e.key.toString(): _preservedPoolWithKeyId(
                      e.key.toString(),
                      ExitPool.fromJson(_map(e.value)),
                      poolIdRepairs,
                    ),
              }
            : <String, ExitPool>{};
    final List<FlowPolicy> preservedSubscriptionPolicies =
        (json['preservedSubscriptionPolicies'] is List)
            ? (json['preservedSubscriptionPolicies'] as List)
                .whereType<Map>()
                .map((e) => FlowPolicy.fromJson(_map(e)))
                .where((FlowPolicy policy) => policy.id.isNotEmpty)
                .toList()
            : <FlowPolicy>[];
    // Dedicated-pool migration (see migrateProfileSimpleGroups):
    // every pool-bound rule is rebound to its own dedicated pool
    // cloned from the pool it bound, a manual pin becomes a
    // direct single-node pin, and legacy per-rule modes fold
    // into the clone. Behaviour is unchanged; the rewrite is
    // idempotent because migrated rules already bind a pool
    // marked as theirs.
    final List<Map<dynamic, dynamic>> rawPolicies = (json['policies'] is List)
        ? (json['policies'] as List).whereType<Map<dynamic, dynamic>>().toList()
        : <Map<dynamic, dynamic>>[];
    final Set<String> missingSelectorIds = <String>{
      for (final Map<dynamic, dynamic> raw in rawPolicies)
        if (!raw.containsKey('selectorType')) _str(raw['id']),
    };
    // Oversized legacy profiles heal BEFORE migration:
    // healOversizedPolicies aggregates same-target rules by
    // their (shared) poolId, but migration rebinds every rule
    // to its own dedicated clone, after which no two rules
    // share a target key and the heal can only hard-cap the
    // list — silently dropping thousands of conditions and
    // leaving thousands of orphan clones. Aggregating first
    // keeps every condition and migrates the handful of
    // merged rules. At or below the heal soft cap (600) the
    // order stays migrate-then-heal, so ordinary profiles
    // keep exact one-rule-one-pool granularity.
    final List<FlowPolicy> parsedPolicies = <FlowPolicy>[
      for (final Map<dynamic, dynamic> raw in rawPolicies)
        FlowPolicy.fromJson(_map(raw)),
    ];
    final bool oversized = parsedPolicies.length > 600;
    final ({List<FlowPolicy> policies, List<ExitPool> pools}) migrated =
        migrateSimpleGroupPolicies(
      oversized ? healOversizedPolicies(parsedPolicies) : parsedPolicies,
      pools,
      missingSelectorPolicyIds: missingSelectorIds,
      finalPoolId: _strOrNull(json['finalPoolId']),
      preservedPools: preservedBuiltinPools,
    );
    final RoutingProfile loaded = RoutingProfile(
      id: _str(json['id']),
      name: _str(json['name']),
      description: _str(json['description']),
      // Profiles saved by older builds can carry thousands of
      // one-rule policies from a full-strategy import; collapse
      // consecutive same-target runs on load so the strategy
      // page (and every profile clone) stays responsive. The
      // merge is order-preserving, see compactConsecutivePolicies.
      // Oversized profiles already healed pre-migration (above);
      // healing again post-migration would re-cap by dedicated
      // poolId. Migration may append cloned pools, so policies
      // and pools come from the migrated pair together.
      policies: oversized
          ? migrated.policies
          : healOversizedPolicies(migrated.policies),
      pools: migrated.pools,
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
      preservedBuiltinPools: preservedBuiltinPools,
      preservedScenePools: preservedScenePools,
      preservedSubscriptionPolicies: preservedSubscriptionPolicies,
      preservedSubscriptionPools: preservedSubscriptionPools,
      loadPoolIdRepairs: poolIdRepairs,
    );
    // Stock convergence: templates migration just unreferenced
    // (and any already unreferenced in the saved document)
    // exit the live list for the stash on load, so a profile
    // saved by an older build lands in the same shape a scene
    // switch produces. Referenced templates stay live.
    return stashUnreferencedTemplatePools(loaded);
  }
}

/// Whether two pools carry the same member definition (the
/// fields a migration clone copies): explicit members, dynamic
/// conditions, exclusions, DIRECT/REJECT membership and the
/// per-pool probe URL. Mode / pin / name / identity are compared
/// by the caller where they matter.
bool exitPoolMemberDefinitionEquals(ExitPool a, ExitPool b) {
  bool listEq(List<String> x, List<String> y) =>
      x.length == y.length &&
      List<bool>.generate(x.length, (int i) => x[i] == y[i]).every((e) => e);
  return listEq(a.nodeIds, b.nodeIds) &&
      listEq(a.regionFilter, b.regionFilter) &&
      listEq(a.excludedNodeIds, b.excludedNodeIds) &&
      listEq(a.sourceSubscriptionIds, b.sourceSubscriptionIds) &&
      listEq(a.protocolFilter, b.protocolFilter) &&
      listEq(a.nameKeywords, b.nameKeywords) &&
      listEq(a.nameExcludeKeywords, b.nameExcludeKeywords) &&
      a.excludeMultiplierAbove == b.excludeMultiplierAbove &&
      a.includeAll == b.includeAll &&
      a.includeDirect == b.includeDirect &&
      a.includeReject == b.includeReject &&
      a.urltestUrl == b.urltestUrl;
}

/// Mode label words （自动最优 / 智能选择 / …), the same labels
/// the pool editor shows. Dedicated pools are named after
/// their rule, not their mode; this is display text only.
String dedicatedPoolModeLabel(SelectorType mode) => switch (mode) {
      SelectorType.auto => '自动最优',
      SelectorType.smart => '智能选择',
      SelectorType.manual => '手动选择',
      SelectorType.failover => '故障转移',
      SelectorType.loadBalance => '负载均衡',
    };

/// Whether [pool] is the dedicated pool of rule [ruleId]:
/// cloned for that rule and edited only through it.
bool isDedicatedPoolForRule(ExitPool pool, String ruleId) =>
    pool.generatedByRule && pool.originRuleId == ruleId;

/// The name a rule's dedicated pool carries: the rule name
/// itself, with a numeric suffix (`甲 2`, `甲 3`, …) past
/// collisions with other pools and reserved built-in names.
/// Never blocks and never prompts — a rename that collides
/// just suffixes. [excludePoolId] is the dedicated pool being
/// renamed, so keeping its current name stays stable instead
/// of suffixing against itself.
String uniqueDedicatedPoolName(
  String ruleName,
  Iterable<ExitPool> existingPools, {
  String? excludePoolId,
}) {
  final Set<String> takenNames = <String>{
    for (final ExitPool pool in existingPools)
      if (pool.id != excludePoolId) normalizedPoolName(pool.name),
    for (final String name in kReservedBuiltinPoolNames.values)
      normalizedPoolName(name)
  };
  final String trimmed = ruleName.trim();
  final String baseName = trimmed.isEmpty ? '规则' : trimmed;
  String name = baseName;
  int suffix = 2;
  while (!takenNames.add(normalizedPoolName(name))) {
    name = '$baseName ${suffix++}';
  }
  return name;
}

/// Clones [template] into rule [ruleId]'s dedicated pool — the
/// one place a rule pool is born. The full definition copies:
/// member口径 (explicit members, includeAll, region / source /
/// protocol / name筛选， exclusions), chain hops, DIRECT /
/// REJECT membership, mode, manual pin and the per-pool probe
/// URL. [ExitPool.sourceSubscriptionId] does not copy: the clone
/// is not subscription-owned, so a subscription update never
/// overwrites it. The template itself is never mutated, and
/// later template edits never propagate into the clone.
///
/// [selectorType] / [selectedNodeId] override the template's
/// mode / pin (legacy migration folding a per-rule mode in, or
/// the editor saving a mode the user just picked on the
/// template); [overrideSelectedNodeId] distinguishes "pin =
/// null" from "keep the template pin". The name is the rule
/// name itself ([uniqueDedicatedPoolName]: numeric suffix
/// past collisions and reserved built-in names, never a
/// prompt); the id is `pool-rule-<ruleId>` with the same
/// suffixing. [existingPools] must list every pool the clone
/// will sit beside (the template included).
ExitPool clonePoolForRule({
  required ExitPool template,
  required String ruleId,
  required String ruleName,
  required Iterable<ExitPool> existingPools,
  SelectorType? selectorType,
  String? selectedNodeId,
  bool overrideSelectedNodeId = false,
  String? sourceTemplateId,
  bool sourceModified = false,
}) {
  final SelectorType mode = selectorType ?? template.selectorType;
  final String name = uniqueDedicatedPoolName(ruleName, existingPools);
  final Set<String> takenIds = <String>{
    for (final ExitPool pool in existingPools) pool.id
  };
  final String safeRuleId = ruleId.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-');
  String id = 'pool-rule-$safeRuleId';
  int idSuffix = 2;
  while (!takenIds.add(id)) {
    id = 'pool-rule-$safeRuleId-${idSuffix++}';
  }
  return ExitPool(
    id: id,
    name: name,
    nodeIds: List<String>.of(template.nodeIds),
    regionFilter: List<String>.of(template.regionFilter),
    excludedNodeIds: List<String>.of(template.excludedNodeIds),
    chainHops: List<ChainHop>.of(template.chainHops),
    // The clone dials through the same front chain as its
    // template; dropping it would silently reroute the rule
    // around the configured front.
    frontChainHops: List<ChainHop>.of(template.frontChainHops),
    sourceSubscriptionIds: List<String>.of(template.sourceSubscriptionIds),
    protocolFilter: List<String>.of(template.protocolFilter),
    nameKeywords: List<String>.of(template.nameKeywords),
    nameExcludeKeywords: List<String>.of(template.nameExcludeKeywords),
    excludeMultiplierAbove: template.excludeMultiplierAbove,
    includeAll: template.includeAll,
    includeDirect: template.includeDirect,
    includeReject: template.includeReject,
    selectorType: mode,
    selectedNodeId:
        overrideSelectedNodeId ? selectedNodeId : template.selectedNodeId,
    urltestUrl: template.urltestUrl,
    originRuleId: ruleId,
    originPoolId: template.id,
    generatedByRule: true,
    // Source marking follows the RULE, not the template pool:
    // a user rule picking a template pool stays a user asset,
    // a template rule's dedicated pool carries its template.
    sourceTemplateId: sourceTemplateId,
    sourceModified: sourceModified,
    // A new dedicated pool defaults to shown on home even
    // when its template was hidden: hiding the template hides
    // the template card, not every rule cloned from it.
    showOnHome: true,
  );
}

/// Removes rule [policyId] and its dedicated pool(s) — a
/// dedicated pool dies with its rule, but only when nothing
/// else references it: another rule's binding / fallback /
/// chain hop, the final exit (live or stashed), or a stashed
/// scene binding. A still-referenced pool stays (its markers
/// remain as provenance). Returns [profile] itself when the
/// rule does not exist.
RoutingProfile removePolicyWithDedicatedPool(
  RoutingProfile profile,
  String policyId,
) {
  if (!profile.policies.any((FlowPolicy p) => p.id == policyId)) {
    return profile;
  }
  final List<FlowPolicy> policies =
      profile.policies.where((FlowPolicy p) => p.id != policyId).toList();
  final Set<String> referenced = expandFrontPoolReferences(
    <String>{
      for (final FlowPolicy p in policies)
        ...<String?>[
          p.poolId,
          p.fallbackPoolId,
          ...p.hopPoolIds,
        ].whereType<String>(),
      if (profile.finalPoolId != null) profile.finalPoolId!,
      if (profile.preservedFinalPoolId != null) profile.preservedFinalPoolId!,
      for (final PolicyPoolBinding binding
          in profile.preservedPolicyBindings.values)
        ...<String?>[
          binding.poolId,
          binding.fallbackPoolId,
          for (final ChainHop hop in binding.chainHops) hop.poolId,
        ].whereType<String>()
    },
    // Surviving pools only: the dying dedicated pool's own
    // front chain must not keep itself (or its front) alive,
    // but another pool dialing through it does.
    <ExitPool>[
      for (final ExitPool pool in profile.pools)
        if (pool.originRuleId != policyId) pool,
      ...profile.preservedBuiltinPools.values,
      ...profile.preservedScenePools.values,
      ...profile.preservedSubscriptionPools.values,
    ],
  );
  return profile.copyWith(
    policies: policies,
    pools: profile.pools
        .where((ExitPool pool) =>
            pool.originRuleId != policyId || referenced.contains(pool.id))
        .toList(),
    // The rule's stashed dedicated pool dies with it too,
    // unless live wiring still references it.
    preservedScenePools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in profile.preservedScenePools.entries)
        if (e.value.originRuleId != policyId || referenced.contains(e.key))
          e.key: e.value,
    },
  );
}

/// Auto-cleans the old dedicated pool(s) of rule [policyId]
/// after the rule's exit attribute changed （专属 → 共用 /
/// 固定单节点， or 代理 → 直连 / 拦截）: a dedicated pool the
/// rule no longer exits through is residue and is removed
/// instead of lingering in the live list (and in the stash,
/// where a scene switch would resurrect it).
///
/// A pool is kept — never silently deleted — when anything
/// still needs it: it is the rule's current dedicated exit,
/// it is [keepPoolId] (the member-draft holder a single-node
/// save just wrote), it is the default exit ([finalPoolId],
/// live or stashed — unmatched traffic still leaves through
/// it), another rule binds / falls back / hops through it,
/// this rule's own fallback / chain hops name it, or stashed
/// scene wiring references it. Shared / template pools are
/// never touched: they are standalone exits, not residue.
/// When the removed pool was the rule's retained [poolId]
/// reference, that reference (and a stale sharedExit) is
/// cleared with it, so no dangling binding remains. Returns
/// [profile] itself when there is nothing to clean.
RoutingProfile pruneDedicatedPoolResidue(
  RoutingProfile profile,
  String policyId, {
  String? keepPoolId,
}) {
  final FlowPolicy? owner =
      profile.policies.where((FlowPolicy p) => p.id == policyId).firstOrNull;
  if (owner == null) return profile;
  final Set<String> referenced = expandFrontPoolReferences(
    <String>{
      if (profile.finalPoolId != null) profile.finalPoolId!,
      ...profile.preservedReferencedPoolIds,
      for (final FlowPolicy p in profile.policies)
        ...<String?>[
          // The owner's own binding is the residue reference
          // being cleaned, not a reason to keep the pool; its
          // fallback / hops are real wiring and do keep it.
          if (p.id != policyId) p.poolId,
          p.fallbackPoolId, ...p.hopPoolIds,
        ].whereType<String>(),
    },
    // Another pool dialing through the residue pool as its
    // front keeps it; the residue pool's own front does not.
    <ExitPool>[
      for (final ExitPool pool in profile.pools)
        if (!isDedicatedPoolForRule(pool, policyId)) pool,
      ...profile.preservedBuiltinPools.values,
      ...profile.preservedScenePools.values,
      ...profile.preservedSubscriptionPools.values,
    ],
  );
  bool isCurrentExit(ExitPool pool) =>
      owner.action.type == FlowActionType.route &&
      !owner.hasDirectPin &&
      !owner.sharedExit &&
      owner.poolId == pool.id;
  final Set<String> removed = <String>{
    for (final ExitPool pool in profile.pools)
      if (isDedicatedPoolForRule(pool, policyId) &&
          pool.id != keepPoolId &&
          !isCurrentExit(pool) &&
          !referenced.contains(pool.id))
        pool.id,
  };
  if (removed.isEmpty) return profile;
  return profile.copyWith(
    policies: <FlowPolicy>[
      for (final FlowPolicy p in profile.policies)
        if (p.id == policyId && removed.contains(p.poolId))
          p.copyWith(clearPoolId: true, sharedExit: false)
        else
          p,
    ],
    pools: profile.pools
        .where((ExitPool pool) => !removed.contains(pool.id))
        .toList(),
    preservedBuiltinPools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in profile.preservedBuiltinPools.entries)
        if (!removed.contains(e.key)) e.key: e.value
    },
    preservedScenePools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in profile.preservedScenePools.entries)
        if (!removed.contains(e.key)) e.key: e.value
    },
  );
}

/// Duplicates rule [policyId] as a new rule (`<name> 副本`,
/// suffixed past collisions) inserted right after it, cloning
/// its dedicated pool for the copy — the two rules never share
/// a pool, so editing one cannot move the other. A direct-pin
/// rule copies its pin and clones the dedicated pool its
/// [FlowPolicy.poolId] retains; a rule still bound to a
/// template pool (not yet migrated) clones that template,
/// folding any legacy per-rule mode into the clone exactly as
/// migration would. Chain hops and the fallback pool keep
/// pointing where they pointed. Returns the new profile and
/// the copy, or null when the rule does not exist.
({RoutingProfile profile, FlowPolicy policy})? duplicatePolicyWithDedicatedPool(
  RoutingProfile profile,
  String policyId, {
  required String newPolicyId,
}) {
  final int index = profile.policies.indexWhere(
    (FlowPolicy p) => p.id == policyId,
  );
  if (index < 0) return null;
  final FlowPolicy source = profile.policies[index];
  final Set<String> takenNames =
      profile.policies.map((FlowPolicy p) => p.name).toSet();
  String name = '${source.name} 副本';
  int suffix = 2;
  while (!takenNames.add(name)) {
    name = '${source.name} 副本 ${suffix++}';
  }
  final ExitPool? sourcePool = source.action.type == FlowActionType.route
      ? profile.poolOrPreservedById(source.poolId)
      : null;
  // Legacy fold, mirroring migrateSimpleGroupPolicies: only a
  // template-bound, non-chain, non-direct-pin rule carries a
  // per-rule mode worth folding into its clone.
  final bool foldLegacyMode = sourcePool != null &&
      !source.hasDirectPin &&
      !sourcePool.isChain &&
      !sourcePool.generatedByRule;
  // Exit-kind invariant: only a route rule bound to a
  // non-dedicated pool without a direct pin may truly share
  // it. A sharedExit flag on a dedicated pool, a pin rule or
  // a non-route rule is stale data, never a licence for the
  // copy to share the source's dedicated pool.
  final bool trulyShared = sourcePool != null &&
      !sourcePool.isDedicatedPool &&
      source.sharedExit &&
      !source.hasDirectPin &&
      source.action.type == FlowActionType.route;
  final ExitPool? clone = sourcePool == null || trulyShared
      ? null
      : clonePoolForRule(
          template: sourcePool,
          ruleId: newPolicyId,
          ruleName: name,
          // Stashed pools count for name/id uniqueness: the
          // copy must not collide with a pool a scene switch
          // later restores. No source marking: a duplicate is
          // a user rule even when its source was a template.
          existingPools: <ExitPool>[
            ...profile.pools,
            ...profile.preservedBuiltinPools.values,
            ...profile.preservedScenePools.values,
          ],
          selectorType: foldLegacyMode ? source.selectorType : null,
          selectedNodeId: source.selectorType == SelectorType.manual
              ? (source.selectedNodeId ??
                  (sourcePool.selectorType == SelectorType.manual
                      ? sourcePool.selectedNodeId
                      : null))
              : null,
          overrideSelectedNodeId:
              foldLegacyMode && source.selectorType == SelectorType.manual,
        );
  final Map<String, dynamic> classJson = source.flowClass.toJson()
    ..['id'] = 'class-$newPolicyId'
    ..['name'] = name;
  final FlowPolicy copy = FlowPolicy(
    id: newPolicyId,
    name: name,
    flowClass: FlowClass.fromJson(classJson),
    action: source.action,
    poolId: clone?.id ?? source.poolId,
    // Pool-bound copies normalise to the inert auto shape;
    // direct pins keep manual + node.
    selectorType: source.hasDirectPin ? SelectorType.manual : SelectorType.auto,
    selectedNodeId: source.directNodeId,
    enabled: source.enabled,
    priority: source.priority,
    chainHops: source.chainHops,
    logHits: source.logHits,
    fallbackPoolId: source.fallbackPoolId,
    fallbackDirect: source.fallbackDirect,
    sharedExit: trulyShared,
  );
  final List<FlowPolicy> policies = List<FlowPolicy>.of(profile.policies)
    ..insert(index + 1, copy);
  return (
    profile: profile.copyWith(
        policies: renumberPolicyPriorities(policies),
        pools: <ExitPool>[...profile.pools, if (clone != null) clone]),
    policy: copy,
  );
}

/// Dedicated-pool migration (v2, one rule one pool): every
/// pool-bound rule owns its own pool, cloned from the template
/// pool it first picked, so no rule's mode / members / pin can
/// move another rule or the final exit. Rewrites legacy and
/// shared-pool data into that model without changing where
/// any rule exits. The whole state is [FlowPolicy.poolId] +
/// the manual direct-pin marker; there is no follow flag and
/// no remembered-pool field.
///
/// Per route rule bound to an existing pool, in order:
/// - manual + pin differing from the pool's manual pin, no
///   chain hops (or a REJECT pin over a chain): a direct
///   single-node pin — kept exactly as stored, no pool is
///   created, [FlowPolicy.poolId] keeps pointing where it
///   pointed (its dedicated pool when it has one, so switching
///   back rebinds it; a template otherwise, cloned once when
///   the rule later switches to a pool mode);
/// - already bound to its own dedicated pool
///   ([isDedicatedPoolForRule]): kept, apart from normalising
///   a leftover legacy selector to the inert auto shape —
///   this is what makes migration idempotent;
/// - anything else (template / shared pool, legacy per-rule
///   mode, manual pin identical to the pool's, another rule's
///   dedicated pool): rebound to a clone of the bound pool.
///   A template-bound rule's legacy mode folds into the clone
///   (manual folds its pin too; manual with no pin over a
///   manual pool keeps the pool pin, as the baseline compiler
///   routed it via the pool group; a chained rule folds the
///   same way, because the baseline chain clone group's
///   default / urltest mode came from the rule selector). A
///   rule with no stored selector (very old JSON rode its
///   pool), a rule bound to a chain pool (legacy selector
///   inert there, pin included except REJECT) and a rule
///   splitting off a shared dedicated pool copy the bound
///   pool's mode + pin exactly. When the rule already owns a
///   dedicated pool elsewhere (rebound to a template by an
///   editor save), that pool's definition is overwritten in
///   place — same id, name synced to the rule name, no new
///   pool, no orphan —
///   unless the final exit / a fallback / a hop references
///   it, in which case a fresh clone is appended instead.
///
/// Template, preset and final pools stay in place as
/// templates; only rules move. Direct / reject / DNS-action
/// rules and rules whose pool is missing pass through
/// untouched, so a dangling reference keeps failing closed
/// exactly as before.
///
/// Idempotent: a migrated rule binds its own dedicated pool
/// (or carries a direct pin), and re-running returns the
/// input lists themselves when nothing changed.
({List<FlowPolicy> policies, List<ExitPool> pools}) migrateSimpleGroupPolicies(
    List<FlowPolicy> policies, List<ExitPool> pools,
    {Set<String> missingSelectorPolicyIds = const <String>{},
    String? finalPoolId,
    Map<String, ExitPool> preservedPools = const <String, ExitPool>{},
    Set<String> preservedReferencedPoolIds = const <String>{},
    Iterable<ExitPool> reservedNamePools = const <ExitPool>[]}) {
  // A rule bound to a stashed preset template (it exited the
  // live list as a clone source) still clones that template:
  // the stash is a definition source here, never an output
  // pool — the clone lands in [pools], the template stays
  // stashed.
  final Map<String, ExitPool> poolById = <String, ExitPool>{
    ...preservedPools,
    for (final ExitPool pool in pools) pool.id: pool,
  };
  final List<ExitPool> outPools = List<ExitPool>.of(pools);
  // Dedicated pools already serving their rule in this run: a
  // second rule claiming the same pool (shared anomaly, or a
  // duplicated rule id) splits off its own clone instead.
  final Set<String> claimedDedicated = <String>{};
  // References that would make overwriting a dedicated pool
  // in place move something besides its rule (another rule's
  // binding / retained pin reference, a fallback / hop, the
  // final exit, or any stashed binding / final exit): such a
  // pool is not reused.
  final Set<String> otherReferences = <String>{
    if (finalPoolId != null) finalPoolId,
    ...preservedReferencedPoolIds,
    for (final FlowPolicy p in policies)
      ...<String?>[
        p.poolId,
        p.fallbackPoolId,
        ...p.hopPoolIds,
      ].whereType<String>(),
    // A pool another pool dials through as its front must not
    // be overwritten in place either (a self-front is invalid
    // data, not a reference).
    for (final ExitPool pool in <ExitPool>[...pools, ...preservedPools.values])
      for (final String frontId in pool.referencedHopPoolIds)
        if (frontId != pool.id) frontId,
  };
  // Stashed pool names stay reserved: a clone / rename must
  // not take a name a scene switch later restores live.
  List<ExitPool> namingPools() => <ExitPool>[
        ...outPools,
        ...preservedPools.values,
        ...reservedNamePools,
      ];
  bool changed = false;

  // A dedicated pool is named after its rule: converge a
  // stored name (older `规则名·模式` clones, a rule renamed
  // elsewhere) to the rule name, suffixing past collisions.
  // Stable once converged, so migration stays idempotent.
  void syncDedicatedName(ExitPool pool, String ruleName) {
    if (pool.customName) return;
    final String name = uniqueDedicatedPoolName(
      ruleName,
      namingPools(),
      excludePoolId: pool.id,
    );
    if (name == pool.name) return;
    final int index = outPools.indexWhere(
      (ExitPool candidate) => candidate.id == pool.id,
    );
    if (index < 0) return;
    outPools[index] = pool.copyWithIdentity(name: name);
    changed = true;
  }

  // Exit-kind invariant, enforced on every migrated binding:
  // sharedExit is true only for a route rule truly sharing a
  // non-dedicated pool; a dedicated binding always clears it.
  FlowPolicy poolBound(
    FlowPolicy policy,
    String poolId, {
    bool sharedExit = false,
  }) {
    if (policy.poolId == poolId &&
        policy.selectorType == SelectorType.auto &&
        policy.selectedNodeId == null &&
        policy.sharedExit == sharedExit) {
      return policy;
    }
    changed = true;
    return policy.copyWith(
      poolId: poolId,
      selectorType: SelectorType.auto,
      clearSelectedNodeId: true,
      sharedExit: sharedExit,
    );
  }

  // A direct pin / non-route / dangling-pool rule never
  // carries sharedExit; its poolId is retention only.
  FlowPolicy notShared(FlowPolicy policy) {
    if (!policy.sharedExit) return policy;
    changed = true;
    return policy.copyWith(sharedExit: false);
  }

  final List<FlowPolicy> outPolicies = <FlowPolicy>[];
  for (final FlowPolicy policy in policies) {
    final ExitPool? pool = poolById[policy.poolId];
    if (policy.action.type != FlowActionType.route || pool == null) {
      outPolicies.add(notShared(policy));
      continue;
    }
    final String? pin = policy.directNodeId;
    if (pin != null && pin == kRejectMemberId ||
        pin != null && !policy.chainEnabled && !pool.isChain) {
      final bool sameAsPool = !policy.chainEnabled &&
          pool.selectorType == SelectorType.manual &&
          pool.selectedNodeId == pin;
      // Differing manual pin = direct single-node pin, kept
      // exactly as stored; identical = a pool-bound rule whose
      // dedicated clone carries that pin.
      if (!sameAsPool) {
        if (isDedicatedPoolForRule(pool, policy.id)) {
          claimedDedicated.add(pool.id);
          syncDedicatedName(pool, policy.name);
        }
        // Single node: the pin and its retained pool reference
        // stay exactly as stored, sharedExit never does.
        outPolicies.add(notShared(policy));
        continue;
      }
    }
    if (policy.sharedExit && !pool.isDedicatedPool) {
      outPolicies.add(poolBound(policy, pool.id, sharedExit: true));
      continue;
    }
    if (isDedicatedPoolForRule(pool, policy.id) &&
        claimedDedicated.add(pool.id)) {
      syncDedicatedName(pool, policy.name);
      outPolicies.add(poolBound(policy, pool.id));
      continue;
    }
    final bool foldLegacyMode = !missingSelectorPolicyIds.contains(policy.id) &&
        !pool.isChain &&
        !pool.generatedByRule;
    ExitPool clone = clonePoolForRule(
      template: pool,
      ruleId: policy.id,
      ruleName: policy.name,
      existingPools: namingPools(),
      sourceTemplateId: policy.sourceTemplateId,
      sourceModified: policy.sourceModified,
      selectorType: foldLegacyMode ? policy.selectorType : null,
      selectedNodeId: policy.selectorType == SelectorType.manual
          ? (policy.selectedNodeId ??
              (pool.selectorType == SelectorType.manual
                  ? pool.selectedNodeId
                  : null))
          : null,
      overrideSelectedNodeId:
          foldLegacyMode && policy.selectorType == SelectorType.manual,
    );
    final ExitPool? existingDedicated = outPools
        .where(
          (ExitPool candidate) =>
              isDedicatedPoolForRule(candidate, policy.id) &&
              candidate.id != pool.id &&
              !claimedDedicated.contains(candidate.id) &&
              !otherReferences.contains(candidate.id),
        )
        .firstOrNull;
    if (existingDedicated != null) {
      clone = clone
          .copyWithIdentity(
            id: existingDedicated.id,
            name: existingDedicated.customName
                ? existingDedicated.name
                : uniqueDedicatedPoolName(
                    policy.name,
                    namingPools(),
                    excludePoolId: existingDedicated.id,
                  ),
          )
          .copyWith(customName: existingDedicated.customName);
      outPools[outPools.indexWhere(
              (ExitPool candidate) => candidate.id == existingDedicated.id)] =
          clone;
    } else {
      outPools.add(clone);
    }
    claimedDedicated.add(clone.id);
    changed = true;
    outPolicies.add(poolBound(policy, clone.id));
  }
  if (!changed) return (policies: policies, pools: pools);
  return (policies: outPolicies, pools: outPools);
}

/// Moves preset template pools out of the live pool list:
/// a built-in purpose template (AI / 流媒体 / 游戏 / 社交 /
/// 开发） that no live wiring references — no policy binding,
/// fallback pool or chain hop, and not the final exit (see
/// [RoutingProfile.referencedPoolIds]) — moves to
/// [RoutingProfile.preservedBuiltinPools], where it remains
/// available purely as a clone source for new rules and as a
/// home-display card. Stock profiles saved while templates
/// sat in the live list converge on load / apply / scene
/// landing through here; pristine and customized templates
/// stash alike (the definition, showOnHome included, is kept
/// exactly, never recreated fresh over user edits). A
/// referenced template stays live — the UI labels it as
/// referenced — and any stale stash copy of a live pool is
/// dropped so one id never carries two definitions. The
/// fallback pool, manual / imported / chain pools and
/// rule-dedicated pools never move. Returns [profile] itself
/// when nothing needed moving, so callers can identity-check.
RoutingProfile stashUnreferencedTemplatePools(RoutingProfile profile) {
  final Set<String> referenced = profile.referencedPoolIds;
  final List<ExitPool> live = <ExitPool>[];
  final Map<String, ExitPool> stash = Map<String, ExitPool>.of(
    profile.preservedBuiltinPools,
  );
  var changed = false;
  for (final ExitPool pool in profile.pools) {
    if (pool.isBuiltinTemplatePool && !referenced.contains(pool.id)) {
      // The live definition is the newest one; it supersedes
      // any older stash copy of the same template.
      stash[pool.id] = pool;
      changed = true;
    } else {
      live.add(pool);
    }
  }
  final Set<String> liveIds = <String>{
    for (final ExitPool pool in live) pool.id
  };
  final int stashBefore = stash.length;
  stash.removeWhere((String id, ExitPool pool) => liveIds.contains(id));
  if (stash.length != stashBefore) changed = true;
  // The reverse direction: a stashed template live wiring now
  // references (a rule bound straight to it before migration
  // could clone, a fallback / hop / final exit naming it)
  // returns to the live list — referenced templates are live
  // and labelled, never dangling references into the stash.
  for (final String id in kReservedBuiltinPoolNames.keys) {
    final ExitPool? stashed = stash[id];
    if (stashed != null && referenced.contains(id)) {
      live.add(stashed);
      stash.remove(id);
      changed = true;
    }
  }
  // Scene-stashed dedicated pools converge the same way: a
  // live definition supersedes its stash copy, and a stashed
  // pool live wiring references (its rule returned, or a
  // retained rule's fallback / hop / the final exit names it)
  // returns live instead of dangling into the stash. An
  // unreferenced stashed pool stays stashed — that is the
  // whole point (not shown, not probed, restored later).
  final Map<String, ExitPool> sceneStash = Map<String, ExitPool>.of(
    profile.preservedScenePools,
  );
  final Set<String> liveIdsNow = <String>{
    for (final ExitPool pool in live) pool.id,
  };
  final int sceneStashBefore = sceneStash.length;
  sceneStash.removeWhere((String id, ExitPool pool) => liveIdsNow.contains(id));
  if (sceneStash.length != sceneStashBefore) changed = true;
  for (final String id in sceneStash.keys.toList()) {
    if (referenced.contains(id)) {
      live.add(sceneStash.remove(id)!);
      changed = true;
    }
  }
  // Subscription-stashed pools converge the same way: a live
  // definition supersedes its stash copy, and a pool live
  // (self-built) wiring references returns live — stashing
  // never breaks a self-built rule that uses the group.
  final Map<String, ExitPool> subscriptionStash = Map<String, ExitPool>.of(
    profile.preservedSubscriptionPools,
  );
  final int subscriptionStashBefore = subscriptionStash.length;
  subscriptionStash.removeWhere(
    (String id, ExitPool pool) => liveIdsNow.contains(id),
  );
  if (subscriptionStash.length != subscriptionStashBefore) changed = true;
  for (final String id in subscriptionStash.keys.toList()) {
    if (referenced.contains(id)) {
      live.add(subscriptionStash.remove(id)!);
      changed = true;
    }
  }
  if (!changed) return profile;
  return profile.copyWith(
    pools: live,
    preservedBuiltinPools: stash,
    preservedScenePools: sceneStash,
    preservedSubscriptionPools: subscriptionStash,
  );
}

// ---------------------------------------------------------------------------
// Subscription asset classification + template-switch handling
// ---------------------------------------------------------------------------

/// What a template switch does with subscription rules and
/// groups （订阅规则与分组） that are not the target
/// template's own. Asked on every switch that has such
/// assets; [retain] is the default and the last retain/stash
/// pick is remembered (no settings entry). [clear] is only
/// armed from the prompt's clear button after a second
/// confirmation — it is never the remembered preselect.
enum SubscriptionAssetChoice {
  /// Keep them live in the new template, still marked as
  /// subscription assets.
  retain,

  /// Put them away together （一起收起）: stashed, not
  /// effective, not shown; applying that subscription's
  /// template again restores them automatically.
  stash,

  /// Delete them when the switch is applied (cancelling
  /// the switch changes nothing; re-importing the
  /// subscription brings them back). A group a self-built
  /// rule still references becomes a self-built pool
  /// instead of being deleted under it.
  clear;

  /// The remembered preselect: only retain/stash can be
  /// remembered; anything else (incl. a stored `clear`)
  /// falls back to [retain].
  static SubscriptionAssetChoice rememberedFromName(Object? name) =>
      name == stash.name ? stash : retain;
}

/// A copy of [profile] with live rule/pool source markers
/// stripped: copying a template rule, or saving a template
/// as a new user template （另存新模板）, makes the copy the
/// user's own — self-built rules and pools that a later
/// switch never cancels, stashes or clears as template /
/// subscription assets. The original template is untouched
/// and keeps its classification. Stashed subscription
/// assets stay subscription assets (they are not part of
/// the copied live wiring; stashing never reclassifies).
RoutingProfile stripCopiedSourceMarkers(RoutingProfile profile) =>
    profile.copyWith(
      policies: profile.policies
          .map(
            (FlowPolicy policy) => policy.copyWith(
              clearSourceTemplateId: true,
              clearSourceSubscriptionId: true,
            ),
          )
          .toList(),
      pools: profile.pools
          .map(
            (ExitPool pool) => pool.copyWith(
              clearSourceTemplateId: true,
              clearSourceSubscriptionId: true,
            ),
          )
          .toList(),
      preservedBuiltinPools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedBuiltinPools.entries)
          e.key: e.value.copyWith(clearSourceTemplateId: true),
      },
      preservedScenePools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedScenePools.entries)
          e.key: e.value.copyWith(clearSourceTemplateId: true),
      },
    );

/// Stamps the provably-subscription rules/groups of a
/// subscription template [profile] with [subscriptionId]:
/// rules whose id is `imported-policy-*` (the import
/// mapper's own id shape) or in [provenPolicyIds] (the
/// template's merge base), and non-dedicated groups in
/// [provenPoolIds] or already marked for this subscription.
/// Anything else — a self-built rule the user added while
/// the template was applied, an unmarked group — is left
/// exactly as classified; provenance is never guessed.
RoutingProfile stampSubscriptionProfile(
  RoutingProfile profile,
  String subscriptionId, {
  Set<String> provenPolicyIds = const <String>{},
  Set<String> provenPoolIds = const <String>{},
}) {
  if (subscriptionId.trim().isEmpty) return profile;
  return profile.copyWith(
    policies: profile.policies
        .map(
          (FlowPolicy policy) => !policy.isSubscriptionSourced &&
                  (policy.id.startsWith('imported-policy-') ||
                      provenPolicyIds.contains(policy.id))
              ? policy.copyWith(sourceSubscriptionId: subscriptionId)
              : policy,
        )
        .toList(),
    pools: profile.pools
        .map(
          (ExitPool pool) => !pool.isDedicatedPool &&
                  !isReservedBuiltinPoolId(pool.id) &&
                  (provenPoolIds.contains(pool.id) ||
                      pool.sourceSubscriptionId == subscriptionId)
              ? pool.copyWith(sourceSubscriptionId: subscriptionId)
              : pool,
        )
        .toList(),
    preservedSubscriptionPolicies: profile.preservedSubscriptionPolicies
        .map(
          (FlowPolicy policy) => !policy.isSubscriptionSourced &&
                  (policy.id.startsWith('imported-policy-') ||
                      provenPolicyIds.contains(policy.id))
              ? policy.copyWith(sourceSubscriptionId: subscriptionId)
              : policy,
        )
        .toList(),
  );
}

/// Stock backfill: stamps unmarked rules/groups whose source
/// is proven by [policyEvidence] / [poolEvidence] (rule or
/// pool id -> the one subscription that provably owns it,
/// built by the caller from subscription templates and
/// their merge bases; ambiguous ids are omitted there).
/// Already-marked entries and everything without evidence
/// keep their classification — unprovable stock counts as
/// self-built.
RoutingProfile backfillSubscriptionMarkers(
  RoutingProfile profile, {
  Map<String, String> policyEvidence = const <String, String>{},
  Map<String, String> poolEvidence = const <String, String>{},
}) {
  FlowPolicy stampPolicy(FlowPolicy policy) {
    final String? source = policyEvidence[policy.id];
    return !policy.isSubscriptionSourced && source != null
        ? policy.copyWith(sourceSubscriptionId: source)
        : policy;
  }

  ExitPool stampPool(ExitPool pool) {
    final String? source = poolEvidence[pool.id];
    return !pool.isSubscriptionSourced &&
            !pool.isDedicatedPool &&
            !isReservedBuiltinPoolId(pool.id) &&
            source != null
        ? pool.copyWith(sourceSubscriptionId: source)
        : pool;
  }

  return profile.copyWith(
    policies: profile.policies.map(stampPolicy).toList(),
    pools: profile.pools.map(stampPool).toList(),
    preservedSubscriptionPolicies:
        profile.preservedSubscriptionPolicies.map(stampPolicy).toList(),
    preservedSubscriptionPools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in profile.preservedSubscriptionPools.entries)
        e.key: stampPool(e.value)
    },
  );
}

/// Applies the user's [choice] for subscription rules and
/// groups to a template switch that would land [landed]
/// from [previous]. [targetSubscriptionId] is the
/// subscription whose template is being applied, if any:
/// its own assets stay (and its stashed assets restore
/// automatically), the choice governs every other
/// subscription's assets. Self-built and template rules
/// are never stashed or cleared by this; a subscription
/// group a remaining rule (self-built included) or the
/// final exit still references stays live on stash and
/// becomes a self-built pool on clear, so no remaining
/// wiring dangles.
RoutingProfile resolveSubscriptionAssetsOnSwitch({
  required RoutingProfile landed,
  required RoutingProfile previous,
  required SubscriptionAssetChoice choice,
  String? targetSubscriptionId,
}) {
  bool isTargetOwned(String? source) =>
      targetSubscriptionId != null && source == targetSubscriptionId;

  // Candidate subscription policies, landed definition
  // winning over the previous live one over the stashed one.
  final Map<String, FlowPolicy> candidateById = <String, FlowPolicy>{};
  final Set<String> wasLive = <String>{};
  void addCandidate(FlowPolicy policy, {required bool live}) {
    if (!policy.isSubscriptionSourced) return;
    candidateById.putIfAbsent(policy.id, () => policy);
    if (live) wasLive.add(policy.id);
  }

  for (final FlowPolicy policy in landed.policies) {
    addCandidate(policy, live: true);
  }
  for (final FlowPolicy policy in previous.policies) {
    addCandidate(policy, live: true);
  }
  for (final FlowPolicy policy in landed.preservedSubscriptionPolicies) {
    addCandidate(policy, live: false);
  }
  for (final FlowPolicy policy in previous.preservedSubscriptionPolicies) {
    addCandidate(policy, live: false);
  }
  // A landed self-built/template rule with the same id wins
  // over a previous subscription rule: the copy in the
  // target template is the user's own.
  final Set<String> landedNonSubIds = <String>{
    for (final FlowPolicy policy in landed.policies)
      if (!policy.isSubscriptionSourced) policy.id
  };
  candidateById.removeWhere(
    (String id, FlowPolicy policy) => landedNonSubIds.contains(id),
  );
  final Set<String> livePolicyIds = <String>{};
  final Set<String> stashedPolicyIds = <String>{};
  for (final FlowPolicy policy in candidateById.values) {
    final bool targetOwned = isTargetOwned(policy.sourceSubscriptionId);
    final bool live = switch (choice) {
      SubscriptionAssetChoice.retain =>
        wasLive.contains(policy.id) || targetOwned,
      SubscriptionAssetChoice.stash => targetOwned,
      SubscriptionAssetChoice.clear => targetOwned,
    };
    if (live) {
      livePolicyIds.add(policy.id);
    } else if (choice != SubscriptionAssetChoice.clear) {
      stashedPolicyIds.add(policy.id);
    }
  }

  final List<FlowPolicy> remainingPolicies = <FlowPolicy>[
    for (final FlowPolicy policy in landed.policies)
      if (!policy.isSubscriptionSourced || livePolicyIds.contains(policy.id))
        policy
  ];
  // Retained / restored policies that are not already in
  // the landed list merge in at the user-rule slot, in
  // their previous order (live first, then stashed).
  final Set<String> remainingIds =
      remainingPolicies.map((FlowPolicy p) => p.id).toSet();
  final List<FlowPolicy> insertedPolicies = <FlowPolicy>[];
  for (final FlowPolicy policy in <FlowPolicy>[
    ...previous.policies,
    ...previous.preservedSubscriptionPolicies,
    ...landed.preservedSubscriptionPolicies,
  ]) {
    if (livePolicyIds.contains(policy.id) && remainingIds.add(policy.id)) {
      insertedPolicies.add(candidateById[policy.id]!);
    }
  }
  final int insertAt = newPolicyInsertionIndex(remainingPolicies);

  final List<FlowPolicy> policies = renumberPolicyPriorities(<FlowPolicy>[
    ...remainingPolicies.sublist(0, insertAt),
    ...insertedPolicies,
    ...remainingPolicies.sublist(insertAt),
  ]);

  // Pool references the remaining wiring still needs.
  final Set<String> remainingRefs = expandFrontPoolReferences(
    <String>{
      for (final FlowPolicy policy in policies)
        ...<String?>[
          policy.poolId,
          policy.fallbackPoolId,
          ...policy.hopPoolIds,
        ].whereType<String>(),
      if (landed.finalPoolId != null) landed.finalPoolId!,
    },
    // A remaining pool's front chain is remaining wiring too:
    // its front pools must not be stashed / cleared away.
    <ExitPool>[
      ...landed.pools,
      ...previous.pools,
      ...landed.preservedSubscriptionPools.values,
      ...previous.preservedSubscriptionPools.values,
    ],
  );

  // Candidate pools: every subscription group and every
  // dedicated pool of a candidate subscription rule, from
  // wherever it currently lives. Landed live wins, then
  // previous live, then either stash.
  final Map<String, ExitPool> poolById = <String, ExitPool>{};
  final Set<String> poolWasLive = <String>{};
  bool isCandidatePool(ExitPool pool) =>
      (pool.isSubscriptionSourced &&
          !pool.isDedicatedPool &&
          !isReservedBuiltinPoolId(pool.id)) ||
      (pool.originRuleId != null &&
          candidateById.containsKey(pool.originRuleId));
  void addPool(ExitPool pool, {required bool live}) {
    if (!isCandidatePool(pool)) return;
    poolById.putIfAbsent(pool.id, () => pool);
    if (live) poolWasLive.add(pool.id);
  }

  for (final ExitPool pool in landed.pools) {
    addPool(pool, live: true);
  }
  for (final ExitPool pool in previous.pools) {
    addPool(pool, live: true);
  }
  for (final ExitPool pool in landed.preservedSubscriptionPools.values) {
    addPool(pool, live: false);
  }
  for (final ExitPool pool in previous.preservedSubscriptionPools.values) {
    addPool(pool, live: false);
  }
  for (final ExitPool pool in previous.preservedScenePools.values) {
    addPool(pool, live: false);
  }

  final Map<String, ExitPool> livePools = <String, ExitPool>{};
  final Map<String, ExitPool> stashedPools = <String, ExitPool>{};
  for (final ExitPool pool in poolById.values) {
    final bool referenced = remainingRefs.contains(pool.id);
    final bool targetOwned = isTargetOwned(pool.sourceSubscriptionId) ||
        (pool.originRuleId != null &&
            livePolicyIds.contains(pool.originRuleId) &&
            isTargetOwned(
              candidateById[pool.originRuleId]?.sourceSubscriptionId,
            ));
    final bool ownerLive =
        pool.originRuleId != null && livePolicyIds.contains(pool.originRuleId);
    switch (choice) {
      case SubscriptionAssetChoice.retain:
        if (poolWasLive.contains(pool.id) || targetOwned || ownerLive) {
          livePools[pool.id] = pool;
        } else {
          stashedPools[pool.id] = pool;
        }
      case SubscriptionAssetChoice.stash:
        if (targetOwned || ownerLive || referenced) {
          // Referenced by remaining (e.g. self-built) wiring:
          // stays live, still a subscription group.
          livePools[pool.id] = pool;
        } else {
          stashedPools[pool.id] = pool;
        }
      case SubscriptionAssetChoice.clear:
        if (targetOwned || ownerLive) {
          livePools[pool.id] = pool;
        } else if (referenced) {
          // Still used by a self-built rule / the final
          // exit: becomes a self-built pool, never deleted
          // from under the remaining wiring.
          livePools[pool.id] = pool.copyWith(clearSourceSubscriptionId: true);
        }
    }
  }

  final List<ExitPool> pools = <ExitPool>[
    for (final ExitPool pool in landed.pools)
      if (!poolById.containsKey(pool.id))
        pool
      else if (livePools.containsKey(pool.id))
        livePools[pool.id]!,
    for (final ExitPool pool in livePools.values)
      if (!landed.pools.any((ExitPool p) => p.id == pool.id)) pool,
  ];
  // A remaining reference to a previous pool that is not a
  // subscription candidate (e.g. a self-built group the
  // snapshot does not carry) merges back live rather than
  // dangling.
  final Set<String> livePoolIds = pools.map((ExitPool p) => p.id).toSet();
  for (final String id in remainingRefs) {
    if (livePoolIds.contains(id)) continue;
    final ExitPool? pool = previous.poolOrPreservedById(id);
    if (pool != null && livePoolIds.add(id)) pools.add(pool);
  }

  // Rule-sets retained/restored rules reference ride along.
  final Set<String> landedTags =
      landed.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet();
  final Set<String> neededTags = <String>{
    for (final FlowPolicy policy in policies) ...policy.flowClass.ruleSetTags,
  };
  final List<RuleSetRef> ruleSets = <RuleSetRef>[
    ...landed.ruleSets,
    for (final RuleSetRef ref in previous.ruleSets)
      if (neededTags.contains(ref.logicalTag) && landedTags.add(ref.logicalTag))
        ref,
  ];
  final Map<String, ExitPool> sceneStash =
      Map<String, ExitPool>.of(landed.preservedScenePools)
        ..removeWhere(
          (String id, ExitPool pool) =>
              livePoolIds.contains(id) || stashedPools.containsKey(id),
        );
  String? preservedFinalPoolId = landed.preservedFinalPoolId;
  if (choice == SubscriptionAssetChoice.clear &&
      preservedFinalPoolId != null &&
      poolById.containsKey(preservedFinalPoolId) &&
      !livePoolIds.contains(preservedFinalPoolId)) {
    preservedFinalPoolId = null;
  }

  return landed.copyWith(
    policies: policies,
    pools: pools,
    ruleSets: ruleSets,
    preservedScenePools: sceneStash,
    preservedFinalPoolId: preservedFinalPoolId,
    clearPreservedFinalPoolId: preservedFinalPoolId == null,
    preservedSubscriptionPolicies: <FlowPolicy>[
      for (final FlowPolicy policy in <FlowPolicy>[
        ...previous.policies,
        ...previous.preservedSubscriptionPolicies,
        ...landed.policies,
        ...landed.preservedSubscriptionPolicies,
      ])
        if (stashedPolicyIds.remove(policy.id)) candidateById[policy.id]!,
    ],
    preservedSubscriptionPools: stashedPools,
  );
}

bool _jsonDeepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final Object? key in a.keys) {
      if (!b.containsKey(key) || !_jsonDeepEquals(a[key], b[key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!_jsonDeepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Substantive policy definition for source-modification
/// diffing: everything except the source marking itself and
/// [FlowPolicy.priority] (a renumbering artefact — list order
/// is the user-visible order and a scene switch resets it
/// either way, so a priority-only change never marks a
/// template rule modified). [FlowPolicy.poolId] is normalised
/// by the caller (dedicated pool vs the template it cloned).
Map<String, dynamic> _policySubstance(FlowPolicy policy) =>
    Map<String, dynamic>.of(policy.toJson())
      ..remove('sourceTemplateId')
      ..remove('sourceModified')
      ..remove('sourceSubscriptionId')
      ..remove('priority')
      ..remove('poolId');

/// Substantive pool definition for source-modification
/// diffing: everything except the source marking,
/// [ExitPool.showOnHome] (a display preference) and
/// [ExitPool.urltestUrl] (a probe setting, bulk-applied by
/// the settings page) — neither counts as modifying a
/// template rule. A dedicated pool's name is derived from its
/// rule name, so it is excluded too (renaming the rule syncs
/// it; that rename marks the rule itself).
Map<String, dynamic> _poolSubstance(ExitPool pool) =>
    Map<String, dynamic>.of(pool.toJson())
      ..remove('sourceTemplateId')
      ..remove('sourceModified')
      ..remove('sourceSubscriptionId')
      ..remove('showOnHome')
      ..remove('urltestUrl')
      ..remove('name');

/// The one place "the user modified a template rule" is
/// decided: a diff of [after] against [before], run by the
/// engine's core save paths (applyProfile and the engine
/// edit methods) so no UI entry point marks anything itself.
///
/// Rules:
///  - a template rule whose substantive definition changed
///    (name / conditions / action / enabled / exit binding /
///    direct pin / chain / fallback / logHits) is marked
///    [FlowPolicy.sourceModified]; priority-only changes do
///    not count;
///  - editing a rule's dedicated pool (members / mode / pin /
///    chain / origin template) marks BOTH the pool and its
///    owning rule — the pool is the rule's exit, so the rule
///    counts as modified and survives scene switches with
///    its pool live. showOnHome / urltestUrl-only pool edits
///    do not count;
///  - editing a built-in template pool (AI池 / 流媒体池 / … /
///    the catch-all) marks nothing: templates are clone
///    sources, their edits are preserved by the template
///    stash itself and must not pin rules into other scenes;
///  - source / origin markers an editor dropped while
///    rebuilding an object (e.g. the proxy-chain editor
///    constructing a fresh [ExitPool] without
///    [ExitPool.originRuleId]) are restored from [before] for
///    the same id, so provenance cannot be lost by an edit
///    path that forgets to copy it;
///  - new ids keep whatever marking they arrived with (user
///    creation paths construct them unmarked); deleted ids
///    are simply gone (no tombstone — a deleted template
///    rule returns with its template, a known boundary).
///
/// Returns [after] itself when nothing needed marking.
RoutingProfile markSourceModifications(
  RoutingProfile before,
  RoutingProfile after,
) {
  final Map<String, FlowPolicy> beforePolicies = <String, FlowPolicy>{
    for (final FlowPolicy policy in before.policies) policy.id: policy,
  };
  Map<String, ExitPool> poolIndex(RoutingProfile profile) => <String, ExitPool>{
        for (final ExitPool pool in profile.pools) pool.id: pool,
        ...profile.preservedBuiltinPools,
        ...profile.preservedScenePools,
        ...profile.preservedSubscriptionPools,
      };
  final Map<String, ExitPool> beforePools = poolIndex(before);
  final Map<String, ExitPool> afterPools = poolIndex(after);

  // Binding normalisation: binding the dedicated pool and
  // binding the template it was cloned from are the same exit
  // choice (editors save the template id, migration clones /
  // rebinds the dedicated pool). Any other pool id is a
  // different choice.
  String? bindingKey(RoutingProfile profile, FlowPolicy policy) {
    final String? poolId = policy.poolId;
    if (poolId == null) return null;
    final ExitPool? pool = profile.poolOrPreservedById(poolId);
    if (pool != null && isDedicatedPoolForRule(pool, policy.id)) {
      return 'pool:${pool.originPoolId ?? pool.id}';
    }
    return 'pool:$poolId';
  }

  final Set<String> modifiedPolicyIds = <String>{};
  final Set<String> modifiedPoolIds = <String>{};

  // Pools first: a dedicated-pool edit maps onto its rule.
  for (final ExitPool pool in afterPools.values) {
    final ExitPool? old = beforePools[pool.id];
    if (old == null) continue;
    // Template pools: edits mark nothing (see above).
    if (isReservedBuiltinPoolId(pool.id)) continue;
    if (_jsonDeepEquals(_poolSubstance(old), _poolSubstance(pool))) {
      continue;
    }
    if (pool.sourceTemplateId != null || old.sourceTemplateId != null) {
      modifiedPoolIds.add(pool.id);
    }
    final String? ownerRuleId = pool.originRuleId ?? old.originRuleId;
    if (ownerRuleId != null &&
        (beforePolicies[ownerRuleId]?.isTemplateSourced ?? false)) {
      modifiedPolicyIds.add(ownerRuleId);
    }
  }
  for (final FlowPolicy policy in after.policies) {
    final FlowPolicy? old = beforePolicies[policy.id];
    if (old == null || !old.isTemplateSourced) continue;
    if (!_jsonDeepEquals(_policySubstance(old), _policySubstance(policy)) ||
        bindingKey(before, old) != bindingKey(after, policy)) {
      modifiedPolicyIds.add(policy.id);
    }
  }
  if (modifiedPolicyIds.isEmpty && modifiedPoolIds.isEmpty) {
    // Still restore dropped markers below if any are missing.
    final bool markersDropped = after.policies.any(
          (FlowPolicy policy) =>
              (policy.sourceTemplateId == null &&
                  beforePolicies[policy.id]?.sourceTemplateId != null) ||
              (policy.sourceSubscriptionId == null &&
                  beforePolicies[policy.id]?.sourceSubscriptionId != null),
        ) ||
        afterPools.values.any((ExitPool pool) =>
            (pool.sourceTemplateId == null &&
                beforePools[pool.id]?.sourceTemplateId != null) ||
            (pool.sourceSubscriptionId == null &&
                beforePools[pool.id]?.sourceSubscriptionId != null) ||
            (pool.originRuleId == null &&
                beforePools[pool.id]?.originRuleId != null));
    if (!markersDropped) return after;
  }

  FlowPolicy markPolicy(FlowPolicy policy) {
    final FlowPolicy? old = beforePolicies[policy.id];
    if (old == null) return policy;
    FlowPolicy out = policy;
    if (out.sourceTemplateId == null && old.sourceTemplateId != null) {
      out = out.copyWith(
        sourceTemplateId: old.sourceTemplateId,
        sourceModified: old.sourceModified,
      );
    }
    if (out.sourceSubscriptionId == null && old.sourceSubscriptionId != null) {
      out = out.copyWith(sourceSubscriptionId: old.sourceSubscriptionId);
    }
    if (modifiedPolicyIds.contains(policy.id) &&
        out.isTemplateSourced &&
        !out.sourceModified) {
      out = out.copyWith(sourceModified: true);
    }
    return out;
  }

  ExitPool markPool(ExitPool pool) {
    final ExitPool? old = beforePools[pool.id];
    if (old == null) return pool;
    ExitPool out = pool;
    // Intentional dedicated -> shared conversion clears
    // ownership; do not restore it as a dropped marker. The
    // conversion is recognisable when a route rule now truly
    // shares the pool, or when the old owner no longer binds
    // it at all (orphan / rebound old dedicated pool — no
    // editor save drops markers on a pool its rule has left).
    // An owner still bound with sharedExit=false is the
    // dropped-marker case and keeps being repaired below.
    final FlowPolicy? oldOwner = old.originRuleId == null
        ? null
        : after.policies
            .where((FlowPolicy policy) => policy.id == old.originRuleId)
            .firstOrNull;
    final bool convertedToShared = old.isDedicatedPool &&
        !pool.isDedicatedPool &&
        (after.policies.any((FlowPolicy policy) =>
                policy.poolId == pool.id &&
                policy.sharedExit &&
                !policy.hasDirectPin &&
                policy.action.type == FlowActionType.route) ||
            oldOwner == null ||
            oldOwner.poolId != pool.id);
    if (!convertedToShared &&
        out.originRuleId == null &&
        old.originRuleId != null) {
      out = out.copyWith(
        originRuleId: old.originRuleId,
        originPoolId: out.originPoolId ?? old.originPoolId,
        generatedByRule: true,
      );
    }
    // Intentional shared -> dedicated conversion likewise
    // clears the pool's source marking; do not restore it
    // over the new owner's dedicated pool.
    final bool convertedToDedicated = !old.isDedicatedPool &&
        pool.isDedicatedPool &&
        pool.originRuleId != null &&
        after.policies.any((FlowPolicy policy) =>
            policy.id == pool.originRuleId &&
            policy.poolId == pool.id &&
            !policy.sharedExit &&
            !policy.hasDirectPin &&
            policy.action.type == FlowActionType.route);
    if (!convertedToShared &&
        !convertedToDedicated &&
        out.sourceTemplateId == null &&
        old.sourceTemplateId != null) {
      out = out.copyWith(
        sourceTemplateId: old.sourceTemplateId,
        sourceModified: old.sourceModified,
      );
    }
    if (!convertedToDedicated &&
        out.sourceSubscriptionId == null &&
        old.sourceSubscriptionId != null) {
      out = out.copyWith(sourceSubscriptionId: old.sourceSubscriptionId);
    }
    if (modifiedPoolIds.contains(pool.id) &&
        out.isTemplateSourced &&
        !out.sourceModified) {
      out = out.copyWith(sourceModified: true);
    }
    return out;
  }

  return after.copyWith(
    policies: after.policies.map(markPolicy).toList(),
    pools: after.pools.map(markPool).toList(),
    preservedBuiltinPools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in after.preservedBuiltinPools.entries)
        e.key: markPool(e.value),
    },
    preservedScenePools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in after.preservedScenePools.entries)
        e.key: markPool(e.value),
    },
    preservedSubscriptionPools: <String, ExitPool>{
      for (final MapEntry<String, ExitPool> e
          in after.preservedSubscriptionPools.entries)
        e.key: markPool(e.value),
    },
  );
}

/// [migrateSimpleGroupPolicies] over a whole profile; returns
/// the profile itself when nothing needed rewriting. The
/// engine applies this at its profile-entry points (load via
/// [RoutingProfile.fromJson], applyProfile, import, scene /
/// preset merge) so every pool-bound rule lands on its own
/// dedicated pool however the profile arrived. Template-pool
/// convergence ([stashUnreferencedTemplatePools]) runs last:
/// migration rebinds template-bound rules onto dedicated
/// clones, and the templates they left behind — now
/// unreferenced — exit the live list for the stash, while a
/// template live wiring still references (a direct pin's
/// retained clone source, a fallback / hop / final exit)
/// stays live.
RoutingProfile migrateProfileSimpleGroups(
  RoutingProfile profile, {
  Set<String> missingSelectorPolicyIds = const <String>{},
}) {
  final ({List<FlowPolicy> policies, List<ExitPool> pools}) migrated =
      migrateSimpleGroupPolicies(
    profile.policies,
    profile.pools,
    missingSelectorPolicyIds: missingSelectorPolicyIds,
    finalPoolId: profile.finalPoolId,
    preservedPools: profile.preservedBuiltinPools,
    preservedReferencedPoolIds: profile.preservedReferencedPoolIds,
    reservedNamePools: profile.preservedScenePools.values,
  );
  final RoutingProfile out = identical(migrated.policies, profile.policies) &&
          identical(migrated.pools, profile.pools)
      ? profile
      : profile.copyWith(policies: migrated.policies, pools: migrated.pools);
  return stashUnreferencedTemplatePools(out);
}

/// Re-keys duplicate/empty pool ids in a loaded pool list:
/// the first pool carrying an id keeps it, later ones move to
/// `<id>-dup2`, `<id>-dup3`, … (empty ids to
/// `pool-recovered-<n>`), never colliding with an id already
/// present later in the list. Names are deliberately left
/// alone — two same-name pools are evidence the fallback
/// self-heal reads, and renaming here would destroy it.
/// Every repair is appended to [repairs] for reporting.
List<ExitPool> _dedupeLoadedPoolIds(
  List<ExitPool> pools,
  List<String> repairs,
) {
  final Set<String> taken = <String>{
    for (final ExitPool pool in pools)
      if (pool.id.trim().isNotEmpty) pool.id,
  };
  final Set<String> seen = <String>{};
  final List<ExitPool> out = <ExitPool>[];
  for (int i = 0; i < pools.length; i++) {
    final ExitPool pool = pools[i];
    if (pool.id.trim().isNotEmpty && seen.add(pool.id)) {
      out.add(pool);
      continue;
    }
    final String base =
        pool.id.trim().isEmpty ? 'pool-recovered-${i + 1}' : '${pool.id}-dup';
    String candidate = pool.id.trim().isEmpty ? base : '${base}2';
    int suffix = pool.id.trim().isEmpty ? 2 : 3;
    while (!taken.add(candidate)) {
      candidate = '$base${pool.id.trim().isEmpty ? '-' : ''}$suffix';
      suffix++;
    }
    seen.add(candidate);
    repairs.add(
      pool.id.trim().isEmpty
          ? '出口池「${pool.name}」的 id 为空，已改为 $candidate'
          : '出口池「${pool.name}」的 id 与已有池重复（${pool.id}），'
              '已改为 $candidate，原引用仍指向第一个同 id 的池',
    );
    out.add(pool.copyWithIdentity(id: candidate));
  }
  return out;
}

/// A preserved built-in pool is keyed by its pool id; a stored
/// entry whose inner id disagrees with its key would restore
/// under the wrong identity, so the key wins and the repair
/// is reported.
ExitPool _preservedPoolWithKeyId(
  String key,
  ExitPool pool,
  List<String> repairs,
) {
  if (pool.id == key) return pool;
  repairs.add('暂存内置池「${pool.name}」的 id（${pool.id}）与暂存键（$key）不一致，已按暂存键修正');
  return pool.copyWithIdentity(id: key);
}

// ---------------------------------------------------------------------------
// Fallback-pool self-heal （存量自愈）
// ---------------------------------------------------------------------------

/// Outcome kind of [healFallbackPool].
enum PoolSelfHealKind {
  /// Nothing anomalous; profile untouched, no notice.
  none,

  /// Strong evidence of an imported group having overwritten
  /// the catch-all pool: definition split out, catch-all
  /// restored, snapshot + one notice produced.
  healed,

  /// Weak evidence only (plausible intentional narrowing):
  /// profile untouched, one advisory notice produced.
  attentionOnly,
}

/// Result of [healFallbackPool]. [profile] is the healed
/// profile when [kind] is [PoolSelfHealKind.healed], the
/// original otherwise. [snapshotJson] is a deep copy of the
/// pre-heal profile JSON (rollback source) and is non-null
/// exactly when the profile changed. [notice] is the
/// one-time user-facing explanation (healed or advisory);
/// the load layer persists [fingerprint] once shown/applied
/// so the same state never re-notices or re-heals after a
/// rollback, while a different corruption fingerprints
/// differently and heals again.
class PoolSelfHealResult {
  const PoolSelfHealResult({
    required this.profile,
    required this.kind,
    required this.evidence,
    required this.fingerprint,
    this.notice,
    this.snapshotJson,
    this.importedPoolId,
  });

  final RoutingProfile profile;
  final PoolSelfHealKind kind;

  /// Evidence codes that fired, e.g.
  /// `fallback_source_marked`,
  /// `fallback_explicit_far_below_total_manual_pin`,
  /// `duplicate_proxy_name`, `other_builtin_source_marked`,
  /// `fallback_narrowed_manual_pin`.
  final List<String> evidence;
  final String fingerprint;
  final String? notice;
  final Map<String, dynamic>? snapshotJson;

  /// Id of the split-out imported pool (`Proxy（订阅）`), when
  /// the definition occupying the catch-all was moved.
  final String? importedPoolId;

  bool get changed => kind == PoolSelfHealKind.healed;
  bool get needsAttention => kind != PoolSelfHealKind.none;
}

Object? _deepCopyJsonValue(Object? value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e in value.entries)
        e.key.toString(): _deepCopyJsonValue(e.value),
    };
  }
  if (value is List) {
    return <dynamic>[for (final Object? e in value) _deepCopyJsonValue(e)];
  }
  return value;
}

bool _isPristineFallback(ExitPool pool) =>
    pool.id == kReservedFallbackPoolId &&
    normalizedPoolName(pool.name) == 'proxy' &&
    pool.includeAll &&
    pool.selectorType == SelectorType.auto &&
    pool.selectedNodeId == null &&
    pool.nodeIds.isEmpty &&
    pool.regionFilter.isEmpty &&
    pool.excludedNodeIds.isEmpty &&
    pool.chainNodeIds.isEmpty &&
    !pool.hasDynamicConditions &&
    !pool.includeDirect &&
    !pool.includeReject &&
    (pool.sourceSubscriptionId ?? '').trim().isEmpty;

/// Stable fingerprint of the anomalous state [healFallbackPool]
/// would act on: the catch-all definition plus any other pool
/// answering to `Proxy`. Node totals are excluded on purpose —
/// a subscription update changing the node count must not
/// re-arm a notice the user already saw (or a heal they
/// rolled back).
String poolSelfHealFingerprint(RoutingProfile profile) {
  final StringBuffer out = StringBuffer(profile.id);
  for (final ExitPool pool in profile.pools) {
    if (pool.id == kReservedFallbackPoolId ||
        normalizedPoolName(pool.name) == 'proxy' ||
        (isReservedBuiltinPoolId(pool.id) &&
            (pool.sourceSubscriptionId ?? '').trim().isNotEmpty)) {
      out
        ..write('|')
        ..write(pool.toJson().toString());
    }
  }
  return out.toString();
}

/// Load-time repair for the catch-all pool having been
/// overwritten by an imported subscription group (the
/// `Proxy` select group of a Clash subscription landing on
/// `pool-proxy`): the fallback then holds only that group's
/// explicit members, pinned manually, and every other node
/// falls out of the catch-all （未分组）.
///
/// Strong evidence — any one heals automatically:
///  * `pool-proxy` carries [ExitPool.sourceSubscriptionId]
///    (built-ins are never subscription-owned);
///  * the catch-all is explicit-members-only, manually
///    pinned, and its members are far below the node total
///    (at most a third, with at least 9 nodes known);
///  * two pools answer to the name `Proxy`, one of them the
///    catch-all.
/// Healing preserves every definition: the imported
/// definition occupying `pool-proxy` moves to a fresh id
/// renamed `Proxy（订阅）` (selector, pin, members and source
/// marker intact), a same-name imported pool already beside
/// the catch-all is renamed `Proxy（订阅）` in place, and the
/// catch-all is restored in its original position to
/// include-all + auto. Policies, `finalPoolId` and every
/// other reference keep pointing where they pointed — at the
/// restored catch-all. A pre-heal snapshot and a one-time
/// notice ride along in the result; nothing is silent.
///
/// Weak evidence — explicit-only manual narrowing that is
/// not far below the total, or duplicate `Proxy` names with
/// no catch-all pool at all — is plausible user intent: the
/// profile is returned untouched with an advisory notice
/// only. Region/dynamic narrowing, auto selection and a
/// pristine catch-all never trigger anything.
PoolSelfHealResult healFallbackPool(
  RoutingProfile profile, {
  required int totalNodeCount,
}) {
  final String fingerprint = poolSelfHealFingerprint(profile);
  PoolSelfHealResult untouched(
    PoolSelfHealKind kind,
    List<String> evidence, [
    String? notice,
  ]) =>
      PoolSelfHealResult(
        profile: profile,
        kind: kind,
        evidence: evidence,
        fingerprint: fingerprint,
        notice: notice,
      );

  final int fallbackIndex =
      profile.pools.indexWhere((ExitPool p) => p.id == kReservedFallbackPoolId);
  final List<ExitPool> proxyNamesakes = <ExitPool>[
    for (final ExitPool pool in profile.pools)
      if (pool.id != kReservedFallbackPoolId &&
          normalizedPoolName(pool.name) == 'proxy')
        pool,
  ];
  if (fallbackIndex < 0) {
    if (proxyNamesakes.length >= 2) {
      return untouched(
        PoolSelfHealKind.attentionOnly,
        const <String>['duplicate_proxy_name'],
        '检测到 ${proxyNamesakes.length} 个名为「Proxy」的出口池，但没有内置兜底池，'
        '无法判断哪个是兜底，未自动修改；请在出口池列表里改名区分。',
      );
    }
    return untouched(PoolSelfHealKind.none, const <String>[]);
  }
  final ExitPool fallback = profile.pools[fallbackIndex];
  final bool sourceMarked =
      (fallback.sourceSubscriptionId ?? '').trim().isNotEmpty;
  final bool explicitOnly = !fallback.includeAll &&
      fallback.regionFilter.isEmpty &&
      !fallback.hasDynamicConditions &&
      fallback.chainNodeIds.isEmpty &&
      fallback.nodeIds.isNotEmpty;
  final bool manualPin = fallback.selectorType == SelectorType.manual &&
      fallback.selectedNodeId != null &&
      fallback.nodeIds.contains(fallback.selectedNodeId);
  final int explicitCount = fallback.nodeIds.toSet().length;
  final bool farBelowTotal =
      totalNodeCount >= 9 && explicitCount * 3 <= totalNodeCount;
  final bool duplicateProxy = proxyNamesakes.isNotEmpty;
  final List<ExitPool> otherMarkedBuiltins = <ExitPool>[
    for (final ExitPool pool in profile.pools)
      if (pool.id != kReservedFallbackPoolId &&
          isReservedBuiltinPoolId(pool.id) &&
          (pool.sourceSubscriptionId ?? '').trim().isNotEmpty)
        pool,
  ];

  final List<String> evidence = <String>[
    if (sourceMarked) 'fallback_source_marked',
    if (explicitOnly && manualPin && farBelowTotal)
      'fallback_explicit_far_below_total_manual_pin',
    if (duplicateProxy) 'duplicate_proxy_name',
    if (otherMarkedBuiltins.isNotEmpty) 'other_builtin_source_marked',
  ];
  if (evidence.isEmpty) {
    if (explicitOnly && manualPin && explicitCount < totalNodeCount) {
      return untouched(
        PoolSelfHealKind.attentionOnly,
        const <String>['fallback_narrowed_manual_pin'],
        '兜底池当前只包含 $explicitCount 个手动指定的节点'
        '（全部节点 $totalNodeCount 个），其余节点不在兜底池内。'
        '这也可能是你有意收窄，未自动修改；如非有意，'
        '请把兜底池改回「全部节点 + 自动」。',
      );
    }
    return untouched(PoolSelfHealKind.none, const <String>[]);
  }

  // Strong evidence: split definitions apart, restore the
  // catch-all in place, keep every reference as-is.
  final Map<String, dynamic> snapshot =
      _deepCopyJsonValue(profile.toJson()) as Map<String, dynamic>;
  final Set<String> usedIds = <String>{
    for (final ExitPool pool in profile.pools) pool.id,
  };
  final Set<String> usedNames = <String>{
    for (final ExitPool pool in profile.pools) normalizedPoolName(pool.name),
  };
  String freshImportedId() {
    String candidate = 'pool-proxy-subscription';
    int suffix = 2;
    while (!usedIds.add(candidate)) {
      candidate = 'pool-proxy-subscription-$suffix';
      suffix++;
    }
    return candidate;
  }

  String freshImportedName() {
    String candidate = 'Proxy（订阅）';
    int suffix = 2;
    while (!usedNames.add(normalizedPoolName(candidate))) {
      candidate = 'Proxy（订阅）$suffix';
      suffix++;
    }
    return candidate;
  }

  final List<ExitPool> pools = List<ExitPool>.of(profile.pools);
  // A same-name imported pool already beside the catch-all
  // keeps its id and members; only its name was colliding.
  for (int i = 0; i < pools.length; i++) {
    final ExitPool pool = pools[i];
    if (pool.id != kReservedFallbackPoolId &&
        normalizedPoolName(pool.name) == 'proxy') {
      usedNames.remove(normalizedPoolName(pool.name));
      pools[i] = pool.copyWithIdentity(name: freshImportedName());
    }
  }
  // Other built-ins keep their definition; only the source
  // marker that would let a re-import overwrite them goes.
  for (int i = 0; i < pools.length; i++) {
    final ExitPool pool = pools[i];
    if (pool.id != kReservedFallbackPoolId &&
        isReservedBuiltinPoolId(pool.id) &&
        (pool.sourceSubscriptionId ?? '').trim().isNotEmpty) {
      pools[i] = pool.copyWith(clearSourceSubscriptionId: true);
    }
  }

  String? importedPoolId;
  final bool moveDefinition = !_isPristineFallback(fallback) &&
      (sourceMarked ||
          (explicitOnly && manualPin && farBelowTotal) ||
          duplicateProxy);
  if (moveDefinition) {
    importedPoolId = freshImportedId();
    final ExitPool imported = fallback.copyWithIdentity(
      id: importedPoolId,
      name: freshImportedName(),
    );
    pools[fallbackIndex] = ExitPool(
      id: kReservedFallbackPoolId,
      name: '兜底池',
      includeAll: true,
      selectorType: SelectorType.auto,
      // The pool's own probe URL is a user setting of the
      // catch-all slot, not part of the imported definition.
      urltestUrl: fallback.urltestUrl,
    );
    pools.insert(fallbackIndex + 1, imported);
  } else if (sourceMarked) {
    // Pristine apart from the marker: clearing it is the
    // whole repair, no duplicate pool is invented.
    pools[fallbackIndex] = fallback.copyWith(clearSourceSubscriptionId: true);
  }

  final StringBuffer notice = StringBuffer('已自动修复兜底池：');
  if (importedPoolId != null) {
    notice.write('检测到订阅导入的「Proxy」组占用了兜底池，'
        '已把导入定义移到新池「${pools[fallbackIndex + 1].name}」'
        '（成员与手动选择保留），兜底池已恢复为全部节点 + 自动；');
  } else if (duplicateProxy) {
    notice.write('检测到导入的「Proxy」组与兜底池重名，'
        '导入的那个已改名为「Proxy（订阅）」，兜底池保持全部节点 + 自动；');
  } else if (sourceMarked) {
    notice.write('兜底池带有订阅来源标记，已清除，'
        '避免订阅更新覆盖兜底池；');
  }
  if (otherMarkedBuiltins.isNotEmpty) {
    notice.write(
        '内置池${otherMarkedBuiltins.map((ExitPool p) => '「${p.name}」').join('、')}'
        '的订阅来源标记也已清除（定义保留）；');
  }
  notice.write('原有规则与默认出口引用未改动。修复前快照已保存，可回滚。');

  return PoolSelfHealResult(
    profile: profile.copyWith(pools: pools),
    kind: PoolSelfHealKind.healed,
    evidence: evidence,
    fingerprint: fingerprint,
    notice: notice.toString(),
    snapshotJson: snapshot,
    importedPoolId: importedPoolId,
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
    // Never merge across source classification: a merged
    // rule would carry only the first rule's marker, so a
    // subscription rule could swallow a self-built one
    // (or the reverse) and switch handling would misfire.
    a.sourceTemplateId == b.sourceTemplateId &&
    a.sourceModified == b.sourceModified &&
    a.sourceSubscriptionId == b.sourceSubscriptionId &&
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
        policy.sourceTemplateId,
        policy.sourceModified,
        policy.sourceSubscriptionId,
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
