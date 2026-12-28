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

  /// Subscription "info" pseudo-node （剩余流量 / 到期 / 官网 …): it
  /// carries account metadata in its name, not a usable exit. Such
  /// nodes stay visible (marked 信息） in the node list but never
  /// enter exit pools, the compiled config, or default-exit picks.
  bool get isInfoNode => isInfoNodeName(name);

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

/// Which kernel payload shape an import should be parsed as.
///
/// [auto] (the default) sniffs the payload; the rest force one
/// shape so a mis-detected subscription can be corrected by hand
/// instead of failing. [custom] parses through a user-saved
/// [CustomImportTemplate] field mapping.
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
    this.lastImportMode = ImportMode.nodesOnly,
  }) : nodes = nodes ?? <ProxyNode>[];

  final String id;
  final String name;
  final String url;

  /// Auto-refresh period; 0 disables auto-refresh.
  final int updateIntervalHours;

  final List<ProxyNode> nodes;
  final DateTime? lastUpdatedAt;

  /// Some providers gate the Clash format behind a client User-Agent.
  final String? userAgent;

  /// Last import mode chosen for this subscription; default for updates.
  final ImportMode lastImportMode;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'url': url,
        'updateIntervalHours': updateIntervalHours,
        'nodes': nodes.map((n) => n.toJson()).toList(),
        if (lastUpdatedAt != null)
          'lastUpdatedAt': lastUpdatedAt!.toIso8601String(),
        if (userAgent != null) 'userAgent': userAgent,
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
/// (a single sing-box route rule).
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

  /// Invert the whole match (`invert`). Only meaningful with
  /// [FlowLogic.and]; the compiler keeps a single rule then.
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
        id: id,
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

/// Layer 4 — a set of nodes traffic can leave through.
///
/// Membership is [nodeIds] plus, optionally, every node whose
/// [ProxyNode.region] is in [regionFilter], plus every node when
/// [includeAll] is set. Filters union; the compiler de-duplicates.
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
    this.includeAll = false,
    this.selectorType = SelectorType.auto,
    this.selectedNodeId,
  })  : nodeIds = nodeIds ?? <String>[],
        regionFilter = regionFilter ?? <String>[],
        excludedNodeIds = excludedNodeIds ?? <String>[],
        chainNodeIds = chainNodeIds ?? <String>[];

  final String id;
  final String name;
  final List<String> nodeIds;

  /// Ordered hop node ids for a proxy chain （代理链）: hop 1 is
  /// dialed directly, hop i+1 is dialed through hop i, and traffic
  /// exits from the last hop. Empty (the default) = ordinary pool.
  /// The compiler skips unknown / WireGuard / duplicate hops and
  /// falls back to ordinary pool behaviour when no hop is usable.
  final List<String> chainNodeIds;

  /// Whether this pool is configured as a proxy chain.
  bool get isChain => chainNodeIds.isNotEmpty;

  /// Region codes (`HK`, `JP`, ...) whose nodes join the pool.
  final List<String> regionFilter;

  /// Node ids removed from membership even when [nodeIds],
  /// [regionFilter] or [includeAll] would include them.
  final List<String> excludedNodeIds;

  /// Pool contains every known node (the usual "Proxy" pool).
  final bool includeAll;

  /// How this pool picks its node. Lives on the pool (not only on
  /// policies) so the final pool of presets like 全局代理 — which no
  /// policy binds — still has an editable selector.
  final SelectorType selectorType;
  final String? selectedNodeId;

  ExitPool copyWith({
    String? name,
    List<String>? nodeIds,
    List<String>? regionFilter,
    List<String>? excludedNodeIds,
    List<String>? chainNodeIds,
    bool? includeAll,
    SelectorType? selectorType,
    String? selectedNodeId,
    bool clearSelectedNodeId = false,
  }) {
    return ExitPool(
      id: id,
      name: name ?? this.name,
      nodeIds: nodeIds ?? List<String>.of(this.nodeIds),
      regionFilter: regionFilter ?? List<String>.of(this.regionFilter),
      excludedNodeIds: excludedNodeIds ?? List<String>.of(this.excludedNodeIds),
      chainNodeIds: chainNodeIds ?? List<String>.of(this.chainNodeIds),
      includeAll: includeAll ?? this.includeAll,
      selectorType: selectorType ?? this.selectorType,
      selectedNodeId:
          clearSelectedNodeId ? null : (selectedNodeId ?? this.selectedNodeId),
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
        'selectorType': selectorType.name,
        if (selectedNodeId != null) 'selectedNodeId': selectedNodeId,
      };

  factory ExitPool.fromJson(Map<String, dynamic> json) => ExitPool(
        id: _str(json['id']),
        name: _str(json['name']),
        nodeIds: _strList(json['nodeIds']),
        regionFilter: _strList(json['regionFilter']),
        excludedNodeIds: _strList(json['excludedNodeIds']),
        chainNodeIds: _strList(json['chainNodeIds']),
        includeAll: _bool(json['includeAll']),
        selectorType: SelectorType.fromWire(_strOrNull(json['selectorType'])),
        selectedNodeId: _strOrNull(json['selectedNodeId']),
      );
}

/// How a pool picks its current node. sing-box natively offers `selector`
/// (manual) and `urltest` (lowest latency); failover and load balancing
/// are approximated with urltest by the compiler (see compiler.dart).
enum SelectorType {
  /// urltest: lowest measured latency wins.
  auto,

  /// urltest probed more often with a wider tolerance: reacts
  /// faster to a degrading node without flapping between
  /// near-equal exits （智能）.
  smart,

  /// selector: user-picked node ([FlowPolicy.selectedNodeId]).
  manual,

  /// urltest with a short interval and zero tolerance: stick to the first
  /// healthy node, move only when it dies / slows drastically.
  failover,

  /// No native sing-box load balancer; compiled to urltest for now.
  loadBalance;

  static SelectorType fromWire(String? raw) {
    for (final v in SelectorType.values) {
      if (v.name == raw) return v;
    }
    return SelectorType.auto;
  }
}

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
    this.chainPoolId,
    this.logHits = true,
    this.fallbackPoolId,
    this.fallbackDirect = false,
  });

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

  /// Optional second-hop exit pool (chain proxy): traffic first
  /// dials through this pool, then exits via [poolId] members.
  final String? chainPoolId;

  /// Whether hits of this policy are recorded in hit analysis.
  final bool logHits;

  /// Per-policy fallback exit, used when this policy's pool has no
  /// usable members. Null + [fallbackDirect] false = follow the
  /// global final. Distinct per policy (not the global value).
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
    String? chainPoolId,
    bool clearChainPoolId = false,
    bool? logHits,
    String? fallbackPoolId,
    bool clearFallback = false,
    bool? fallbackDirect,
  }) {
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
      chainPoolId: clearChainPoolId ? null : (chainPoolId ?? this.chainPoolId),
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
        if (chainPoolId != null) 'chainPoolId': chainPoolId,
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
        chainPoolId: _strOrNull(json['chainPoolId']),
        logHits: json['logHits'] != false,
        fallbackPoolId: _strOrNull(json['fallbackPoolId']),
        fallbackDirect: _bool(json['fallbackDirect']),
        priority:
            json['priority'] is num ? (json['priority'] as num).toInt() : 0,
      );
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

  /// Version stamp of the locally cached copy (e.g. upstream commit /
  /// release date / content hash), set by the ruleset updater.
  final String? version;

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
  }) {
    return RuleSetRef(
      tag: tag,
      url: url ?? this.url,
      path: clearCache ? null : (path ?? this.path),
      format: format ?? this.format,
      updateIntervalHours: updateIntervalHours,
      downloadDetour: downloadDetour,
      version: clearCache ? null : (version ?? this.version),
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

/// A user-defined rule with the highest routing priority (after DNS
/// hijack / private-IP handling). [value] is a domain (matched as
/// domain_suffix) or an IP / CIDR (matched as ip_cidr).
class CustomRule {
  const CustomRule({
    required this.id,
    required this.value,
    this.action = FlowActionType.route,
    this.enabled = true,
  });

  final String id;
  final String value;

  /// route （代理） / direct （直连） / reject （拦截）.
  final FlowActionType action;
  final bool enabled;

  bool get isIp {
    final v = value.trim();
    return v.contains('/') ||
        RegExp(r'^[0-9.]+$').hasMatch(v) ||
        v.contains(':');
  }

  CustomRule copyWith({String? value, FlowActionType? action, bool? enabled}) =>
      CustomRule(
        id: id,
        value: value ?? this.value,
        action: action ?? this.action,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'value': value,
        'action': action.name,
        'enabled': enabled,
      };

  factory CustomRule.fromJson(Map<String, dynamic> json) => CustomRule(
        id: _str(json['id']),
        value: _str(json['value']),
        action: FlowActionType.fromWire(_strOrNull(json['action'])),
        enabled: json['enabled'] != false,
      );
}

/// DNS behaviour compiled into the sing-box `dns` section.
///
/// Servers use the typed format of sing-box >= 1.12
/// (`{type: https, server: ..., path: ...}`); the legacy `address` URI
/// form was removed upstream, so we do not emit it.
class DnsSettings {
  const DnsSettings({
    this.remoteServer = 'dns.google',
    this.remotePath = '/dns-query',
    this.directServer = '223.5.5.5',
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
        remoteServer: _str(json['remoteServer'], 'dns.google'),
        remotePath: _str(json['remotePath'], '/dns-query'),
        directServer: _str(json['directServer'], '223.5.5.5'),
        directPath: _str(json['directPath'], '/dns-query'),
        strategy: _str(json['strategy'], 'prefer_ipv4'),
        fakeIpEnabled: _bool(json['fakeIpEnabled'], true),
        fakeIpInet4Range: _str(json['fakeIpInet4Range'], '198.18.0.0/15'),
        fakeIpInet6Range: _str(json['fakeIpInet6Range'], 'fc00::/18'),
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
    List<CustomRule>? customRules,
    this.dns = const DnsSettings(),
    this.finalPoolId,
    this.finalDirect = false,
    this.blockQuic = false,
    this.tunEnabled = true,
    this.mixedPort = 7890,
    this.clashApiEnabled = true,
    this.clashApiPort = 9090,
    this.logLevel = 'info',
    this.rulesetSource = 'sagernet',
    List<String>? enabledRulesetSources,
    this.customRulesetTemplate,
  })  : policies = policies ?? <FlowPolicy>[],
        pools = pools ?? <ExitPool>[],
        ruleSets = ruleSets ?? <RuleSetRef>[],
        customRules = customRules ?? <CustomRule>[],
        enabledRulesetSources = enabledRulesetSources ?? <String>['sagernet'];

  final String id;
  final String name;
  final String description;

  /// Evaluated top-down, first match wins.
  final List<FlowPolicy> policies;

  final List<ExitPool> pools;
  final List<RuleSetRef> ruleSets;

  /// Highest-priority user rules, evaluated before all policies.
  final List<CustomRule> customRules;
  final DnsSettings dns;

  /// Pool for traffic no policy matched (`route.final`).
  final String? finalPoolId;

  /// When true, unmatched traffic goes direct regardless of [finalPoolId].
  final bool finalDirect;

  /// Reject QUIC (UDP/443, sniffed `quic`) after private/custom/ads/CN
  /// policies have claimed their traffic, forcing browsers onto TCP
  /// so domain routing stays accurate. Domestic QUIC that matched
  /// CN-direct earlier is unaffected. Off in the game scene.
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

  /// Independently switchable sources; several can be enabled at
  /// once and their sets merge per logical category.
  final List<String> enabledRulesetSources;

  /// URL template for the custom source ({tag} / {category}).
  final String? customRulesetTemplate;

  ExitPool? poolById(String? id) {
    if (id == null) return null;
    for (final p in pools) {
      if (p.id == id) return p;
    }
    return null;
  }

  RoutingProfile copyWith({
    String? id,
    String? name,
    String? description,
    List<FlowPolicy>? policies,
    List<ExitPool>? pools,
    List<RuleSetRef>? ruleSets,
    List<CustomRule>? customRules,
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
    String? customRulesetTemplate,
  }) {
    return RoutingProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      policies: policies ?? List<FlowPolicy>.of(this.policies),
      pools: pools ?? List<ExitPool>.of(this.pools),
      ruleSets: ruleSets ?? List<RuleSetRef>.of(this.ruleSets),
      customRules: customRules ?? List<CustomRule>.of(this.customRules),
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
      customRulesetTemplate:
          customRulesetTemplate ?? this.customRulesetTemplate,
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
        'customRules': customRules.map((r) => r.toJson()).toList(),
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
        if (customRulesetTemplate != null)
          'customRulesetTemplate': customRulesetTemplate,
      };

  factory RoutingProfile.fromJson(Map<String, dynamic> json) => RoutingProfile(
        id: _str(json['id']),
        name: _str(json['name']),
        description: _str(json['description']),
        policies: (json['policies'] is List)
            ? (json['policies'] as List)
                .whereType<Map>()
                .map((e) => FlowPolicy.fromJson(_map(e)))
                .toList()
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
        customRules: (json['customRules'] is List)
            ? (json['customRules'] as List)
                .whereType<Map>()
                .map((e) => CustomRule.fromJson(_map(e)))
                .toList()
            : <CustomRule>[],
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
        customRulesetTemplate: _strOrNull(json['customRulesetTemplate']),
      );
}
