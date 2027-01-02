/// Compiles a [RoutingProfile] + nodes into a sing-box configuration.
///
/// Target: sing-box 1.15 (bundled core 1.15.0-beta.7) (typed DNS servers, route-rule `action`
/// fields: sniff / hijack-dns / reject / route). Field names follow the
/// official configuration docs (sing-box.sagernet.org). Places where the
/// upstream format is version-sensitive or where SkyLane approximates a
/// feature sing-box does not have natively are marked with comments.
library;

import 'dart:convert' show base64;

import 'models.dart';
import 'probe_auth.dart';
import 'ruleset_sources.dart'
    show isPathInsideDirectory, isSafeRulesetTag, mirrorUrlFor;

/// Default urltest probe URL (204 No Content, tiny response),
/// used when [CompileOptions.probeUrl] is malformed.
const String kDefaultProbeUrl = 'https://www.gstatic.com/generate_204';

/// Measurement username pinned to one node's outbound, for
/// node-level expiry补测： the kernel urltest trigger only
/// tests a whole group, so the app probes an expired member
/// directly through the mixed inbound as this user and the
/// compiler routes it to exactly that node (same mechanism
/// as the per-pool / per-rule probe users). A pool literally
/// id'd `node-<nodeId>` claims the name first; that node then
/// gets no probe user and the engine falls back to a group
/// trigger for it.
String probeUsernameForNode(String nodeId) => 'probe-node-$nodeId';

/// Well-known outbound tags emitted by the compiler.
const String kDirectTag = 'direct';
const String kTunInTag = 'tun-in';
const String kMixedInTag = 'mixed-in';
const String kLanInTag = 'lan-in';

/// Emitted as the sole `include_package` when per-app include
/// mode has no usable package. It is not a real package, so
/// openTun's addAllowedApplication fails for every entry and the
/// VPN service refuses to start (fail closed) instead of falling
/// back to proxying all apps.
const String kPerAppIncludeEmptySentinel = 'com.skylane.invalid.no-package';

final RegExp _packageNamePattern =
    RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$');

/// Android applicationId syntax (dot-separated identifiers).
bool isValidPackageName(String pkg) => _packageNamePattern.hasMatch(pkg);

/// Severity of a [CompileIssue]. Errors must block starting the
/// kernel; warnings describe fail-closed degradation the user
/// should see (traffic rejected rather than leaked).
enum CompileIssueSeverity { error, warning }

/// One structured precheck / compile diagnostic. [code] is a
/// stable machine-readable id, [message] is user-facing Chinese,
/// [subjectId] is the pool / policy / node / rule-set tag at
/// fault when there is one.
class CompileIssue {
  const CompileIssue({
    required this.severity,
    required this.code,
    required this.message,
    this.subjectId,
  });

  final CompileIssueSeverity severity;
  final String code;
  final String message;
  final String? subjectId;

  bool get isError => severity == CompileIssueSeverity.error;

  @override
  String toString() => 'CompileIssue(${severity.name}, $code, $message)';
}

/// [compileConfigWithWarnings] result: the sing-box config plus
/// every fail-closed degradation applied while compiling it
/// (empty pools rejected, shadow-tls layers preserved, ...).
class CompileResult {
  const CompileResult({required this.config, required this.warnings});

  final Map<String, dynamic> config;
  final List<CompileIssue> warnings;
}

/// Global settings consumed by the compiler (settings page switches).
///
/// Defaults reproduce the historical hard-coded config exactly, so
/// existing callers/tests see no change. The engine builds this from
/// `AppSettings` on every connect / hot-reload.
class CompileOptions {
  const CompileOptions({
    this.tunStack = 'gvisor',
    this.tunMtu = 9000,
    this.killSwitch = true,
    this.sniffEnabled = true,
    this.dnsLeakProtection = true,
    this.ipv6LeakProtection = true,
    this.ipv6Mode = '',
    this.webrtcLeakProtection = false,
    this.dnsRespectRules = true,
    this.dnsFallbackFilter = true,
    this.tlsSkipVerify = false,
    this.tlsFingerprint = '',
    this.lanShareEnabled = false,
    this.lanPort = 7890,
    this.lanAuthEnabled = true,
    this.lanUsername = '',
    this.lanPassword = '',
    this.perAppMode = 'off',
    this.perAppPackages = const <String>[],
    this.verboseCoreLogs = false,
    this.urltestIntervalMinutes = 15,
    this.urltestToleranceMs = 50,
    this.failoverCheckIntervalSeconds = 120,
    this.smartUrltestIntervalSeconds = 450,
    this.smartUrltestToleranceMs = 100,
    this.loadBalanceCheckIntervalSeconds = 120,
    this.loadBalanceToleranceMs = 50,
    this.probeUrl = kDefaultProbeUrl,
    this.dnsEcsSubnet = '',
    this.dnsCacheCapacity = 0,
    this.dnsDisableCache = false,
    this.dnsDisableExpire = false,
    this.dnsReverseMapping = false,
    this.dnsOptimisticCache = false,
    this.dnsQueryTimeoutSeconds = 0,
    this.cacheFileEnabled = true,
    this.cacheStoreDns = false,
    this.clashApiEnabled = false,
    this.clashApiPort = 9090,
    this.clashApiSecret = '',
    this.multiplexEnabled = false,
    this.multiplexProtocol = 'h2mux',
    this.brutalUpMbps = 0,
    this.brutalDownMbps = 0,
    this.tcpFastOpen = false,
    this.udpFragment = false,
    this.connectTimeoutSeconds = 0,
    this.networkStrategy = '',
    this.sniffTimeoutMs = 0,
    this.tlsFragment = '',
    this.socksInboundPort = 0,
    this.httpInboundPort = 0,
    this.rulesetCacheDirectory = '',
    this.nodeDomainResolverDirectDoh = false,
    this.interruptExistConnections = false,
  });

  /// TUN stack preference (`gvisor` / `system` / `mixed`).
  /// sing-box 1.15 deprecated the tun `stack` field (sing-tun's
  /// own stack is the only one in our build), so this is kept
  /// persisted for rollback but intentionally not emitted; the
  /// settings UI labels it as such instead of pretending.
  final String tunStack;

  /// TUN MTU, clamped to 576..9000 at compile time.
  final int tunMtu;

  /// strict_route on the TUN inbound: unsupported/leaking traffic is
  /// forced into the tunnel instead of bypassing it.
  final bool killSwitch;

  /// Emit the `sniff` route action (forced on when
  /// [webrtcLeakProtection] needs STUN detection).
  final bool sniffEnabled;

  /// Emit the `hijack-dns` route rule.
  final bool dnsLeakProtection;

  /// Carry an IPv6 address/route on TUN so v6 cannot bypass it.
  /// Off removes the v6 TUN address (v6 then goes direct).
  final bool ipv6LeakProtection;

  /// `tunnel` / `block` / `direct`; empty derives from
  /// [ipv6LeakProtection] (legacy callers/tests).
  final String ipv6Mode;

  String get effectiveIpv6Mode =>
      const <String>{'tunnel', 'block', 'direct'}.contains(ipv6Mode)
          ? ipv6Mode
          : (ipv6LeakProtection ? 'tunnel' : 'direct');

  /// Reject sniffed STUN (WebRTC ICE) so browsers cannot learn the
  /// real local/public addresses via WebRTC. Breaks WebRTC calls.
  final bool webrtcLeakProtection;

  /// DNS server selection follows routing categories (CN/private
  /// names resolve direct). Off: everything except ads/fake-IP uses
  /// the remote (proxied) resolver.
  final bool dnsRespectRules;

  /// Fallback filter (evaluate + match_response): names no category
  /// claimed are first probed against the direct resolver and only
  /// handed back real when the answer is private/CN, so unlisted
  /// domestic names still route direct. Trade-off: every such name
  /// is exposed to the domestic resolver. The engine resolves the
  /// persisted tri-state (auto: off in the privacy scene, on
  /// elsewhere; explicit on/off wins) into this bool. Only takes
  /// effect together with [dnsRespectRules].
  final bool dnsFallbackFilter;

  /// Global TLS skip-verify default; a node that explicitly sets
  /// `insecure` (true or false) keeps its own value.
  final bool tlsSkipVerify;

  /// Global uTLS fingerprint default; empty = follow each node
  /// (REALITY nodes still default to chrome).
  final String tlsFingerprint;

  /// Expose a mixed inbound on 0.0.0.0:[lanPort] for LAN devices.
  /// When [lanPort] equals the profile mixed port the local mixed
  /// inbound is widened instead of adding a second listener.
  /// LAN authentication is mandatory: the inbound is only ever
  /// emitted with [lanUsername]/[lanPassword] as its sole user,
  /// and incomplete credentials fail closed (no LAN listener at
  /// all) instead of degrading into an open LAN proxy.
  /// [lanAuthEnabled] is kept for persisted-settings compatibility
  /// only — the compiler ignores it, there is no unauthenticated
  /// LAN mode to switch back to.
  final bool lanShareEnabled;
  final int lanPort;
  final bool lanAuthEnabled;
  final String lanUsername;
  final String lanPassword;

  /// Per-app proxy: `off` / `include` (only these apps enter TUN) /
  /// `exclude` (these apps bypass TUN). Compiled to the TUN
  /// inbound's `include_package` / `exclude_package`, which libbox
  /// hands to `VpnService.Builder.addAllowed/DisallowedApplication`
  /// in openTun. Include mode with no usable package fails closed:
  /// it compiles to [kPerAppIncludeEmptySentinel] so openTun
  /// refuses to start instead of silently proxying every app
  /// (the exact opposite of the user's intent); [validateCompileInputs]
  /// reports it as an error before that.
  final String perAppMode;
  final List<String> perAppPackages;

  /// Allow trace/debug core logs. Off (default) caps the compiled
  /// log level at info: profiles persisted while the compiler
  /// forced debug (or a user once picked Debug) must not flood
  /// the UI log / notifications forever. The settings switch
  /// re-enables verbose levels explicitly.
  final bool verboseCoreLogs;

  /// Auto urltest interval (minutes, clamped 1..60) and switch
  /// tolerance (ms, clamped 0..1000).
  final int urltestIntervalMinutes;
  final int urltestToleranceMs;

  /// Failover urltest check interval in seconds (clamped
  /// 10..3600); failover tolerance stays 0 so a dead node is
  /// left immediately.
  final int failoverCheckIntervalSeconds;

  /// Smart （智能） urltest interval in seconds (clamped 60..3600)
  /// and switch tolerance in ms (clamped 0..1000). Explicit
  /// fields (defaults 450s / 100ms reproduce the old derived
  /// smart cadence) so 智能 genuinely differs from 自动 instead
  /// of only relabelling it.
  final int smartUrltestIntervalSeconds;
  final int smartUrltestToleranceMs;

  /// Load-balance urltest check interval in seconds (clamped
  /// 10..3600) and switch tolerance in ms (clamped 0..1000).
  final int loadBalanceCheckIntervalSeconds;
  final int loadBalanceToleranceMs;

  /// Global urltest probe URL for every auto/smart/failover/
  /// load-balance group whose pool carries no own
  /// [ExitPool.urltestUrl] (a pool's own valid URL wins; empty
  /// follows this global). Validated by [effectiveProbeUrl]: a
  /// malformed value (not http(s) with a host) falls back to
  /// [kDefaultProbeUrl] instead of compiling a config the
  /// kernel would reject / probe nowhere.
  final String probeUrl;

  /// [probeUrl] trimmed when it is a valid http(s) URL with a
  /// host, otherwise [kDefaultProbeUrl].
  String get effectiveProbeUrl =>
      ExitPool.isValidProbeUrl(probeUrl) ? probeUrl.trim() : kDefaultProbeUrl;

  /// Effective probe URL for [pool]: the pool's own valid
  /// [ExitPool.urltestUrl] first, then [effectiveProbeUrl]
  /// (global, itself falling back to [kDefaultProbeUrl]).
  String effectiveProbeUrlForPool(ExitPool pool) =>
      pool.effectiveUrltestUrl(probeUrl, fallback: kDefaultProbeUrl);

  /// EDNS Client Subnet (dns.client_subnet, since 1.9); empty off.
  final String dnsEcsSubnet;

  /// dns.cache_capacity LRU size; <1024 ignored upstream, 0 = default.
  final int dnsCacheCapacity;

  /// dns.disable_cache.
  final bool dnsDisableCache;

  /// dns.disable_expire.
  final bool dnsDisableExpire;

  /// dns.reverse_mapping: IP->domain for routing.
  final bool dnsReverseMapping;

  /// dns.optimistic (1.14+); conflicts disable_cache/expire.
  final bool dnsOptimisticCache;

  /// dns.timeout seconds; 0 = upstream 10s.
  final int dnsQueryTimeoutSeconds;

  /// experimental.cache_file.enabled.
  final bool cacheFileEnabled;

  /// cache_file.store_dns (1.14+, replaces store_rdrc).
  final bool cacheStoreDns;

  /// experimental.clash_api; needs with_clash_api build tag.
  final bool clashApiEnabled;

  /// Clash API loopback port.
  final int clashApiPort;

  /// Clash API bearer secret.
  final String clashApiSecret;

  /// Multiplex on ss/vmess/vless/trojan outbounds.
  final bool multiplexEnabled;

  /// smux/yamux/h2mux (h2mux upstream default).
  final String multiplexProtocol;

  /// TCP Brutal declared up bandwidth; 0 off. Not a hard limit.
  final int brutalUpMbps;

  /// TCP Brutal declared down bandwidth; 0 off.
  final int brutalDownMbps;

  /// Dial tcp_fast_open (not AnyTLS: incompatible upstream).
  final bool tcpFastOpen;

  /// Dial udp_fragment.
  final bool udpFragment;

  /// Dial connect_timeout; 0 = upstream default.
  final int connectTimeoutSeconds;

  /// route.default_network_strategy: default/hybrid/fallback.
  final String networkStrategy;

  /// sniff action timeout; 0 = upstream 300ms.
  final int sniffTimeoutMs;

  /// tls.fragment method (1.15): segment/disorder/record.
  final String tlsFragment;

  /// Extra loopback SOCKS inbound; 0 off.
  final int socksInboundPort;

  /// Extra loopback HTTP inbound; 0 off.
  final int httpInboundPort;

  /// App-private rule-set cache directory. When set, a rule-set's
  /// local [RuleSetRef.path] is only honoured inside this
  /// directory: an imported profile pointing the kernel at an
  /// arbitrary file (`/data/.../secret.srs`, `../../x`) has its
  /// path dropped and falls back to the remote URL (or the set is
  /// omitted when it has none). Empty = not wired yet, legacy
  /// behaviour (path trusted); the engine should always pass it.
  final String rulesetCacheDirectory;

  /// Resolve outbound server domains through the direct DoH
  /// resolver (`dns-direct`, encrypted, direct) instead of the
  /// platform local resolver (`dns-local`, plaintext to the
  /// network's resolver). Off by default: local resolution is the
  /// bootstrap path that cannot deadlock on a blocked DoH host,
  /// and a domestic DoH answer for a foreign node domain can be
  /// polluted. On trades bootstrap robustness for not exposing
  /// node domains to the local network in plaintext. The proxied
  /// resolver is never an option here: dialing the first node
  /// needs its address before any proxy exists.
  final bool nodeDomainResolverDirectDoh;

  /// `interrupt_exist_connections` on every selector/urltest
  /// group: when the selected outbound changes (manual live
  /// switch via libbox selectOutbound, or a urltest re-pick),
  /// existing connections through the old exit are torn down so
  /// traffic moves immediately instead of draining on the old
  /// node. Off (default) keeps long-lived connections pinned to
  /// the exit they started on.
  final bool interruptExistConnections;

  String get _urltestInterval => '${urltestIntervalMinutes.clamp(1, 60)}m';
  int get _urltestTolerance => urltestToleranceMs.clamp(0, 1000).toInt();

  /// Smart urltest interval formatted for sing-box (`7m30s`
  /// for the 450s default), clamped 60..3600s.
  String get _smartUrltestInterval {
    final int seconds = smartUrltestIntervalSeconds.clamp(60, 3600).toInt();
    final int minutes = seconds ~/ 60;
    final int rest = seconds % 60;
    return rest == 0 ? '${minutes}m' : '${minutes}m${rest}s';
  }

  int get _smartUrltestTolerance =>
      smartUrltestToleranceMs.clamp(0, 1000).toInt();
  String get _failoverInterval =>
      '${failoverCheckIntervalSeconds.clamp(10, 3600)}s';
  String get _loadBalanceInterval =>
      '${loadBalanceCheckIntervalSeconds.clamp(10, 3600)}s';
  int get _loadBalanceTolerance =>
      loadBalanceToleranceMs.clamp(0, 1000).toInt();

  /// Effective sing-box log level for [profileLevel].
  String effectiveLogLevel(String profileLevel) {
    const known = <String>{
      'trace',
      'debug',
      'info',
      'warn',
      'error',
      'fatal',
      'panic',
    };
    final level = known.contains(profileLevel) ? profileLevel : 'info';
    if (!verboseCoreLogs && (level == 'trace' || level == 'debug')) {
      return 'info';
    }
    return level;
  }

  String get effectiveStack =>
      const <String>{'gvisor', 'system', 'mixed'}.contains(tunStack)
          ? tunStack
          : 'gvisor';

  int get effectiveMtu => tunMtu.clamp(576, 9000).toInt();

  /// De-duplicated, trimmed, syntactically valid package names
  /// for the active mode. Invalid entries (whitespace, path
  /// separators, no dot) are dropped here so the include-empty
  /// fail-closed check sees the same list openTun would.
  List<String> get effectivePerAppPackages {
    if (perAppMode != 'include' && perAppMode != 'exclude') {
      return const <String>[];
    }
    final seen = <String>{};
    return <String>[
      for (final pkg in perAppPackages)
        if (isValidPackageName(pkg.trim()) && seen.add(pkg.trim())) pkg.trim(),
    ];
  }

  /// Include mode is on but filtering left nothing to allow:
  /// starting would either proxy everything (fail open) or
  /// nothing. The engine must refuse to start.
  bool get perAppIncludeEmpty =>
      perAppMode == 'include' && effectivePerAppPackages.isEmpty;
}

/// Chinese mode word for a pool's selector mode （自动 / 智能 /
/// 手动 / 故障转移 / 负载均衡）, for labels that name a mode.
String selectorModeTagWord(SelectorType mode) => switch (mode) {
      SelectorType.auto => '自动',
      SelectorType.smart => '智能',
      SelectorType.manual => '手动',
      SelectorType.failover => '故障转移',
      SelectorType.loadBalance => '负载均衡',
    };

/// Route-outbound tag a policy's rule points at, as the kernel
/// reports it at the head (last element) of a connection's chain:
/// the bound dedicated pool's name (one pool, one
/// selector/urltest outbound; mode lives on the pool, never
/// the rule), `<policy>二跳` / `<policy>出口` for a chained
/// policy, the pinned node's name for a direct single-node pin
/// (pass [nodes] to resolve it; without them the node id is
/// returned), `direct` for direct policies and direct pins, and
/// '' for reject/DNS (no outbound is reported).
///
/// This is the *head* tag, not the final node: libbox connection
/// events carry the final outbound (the selected node) in
/// `outbound` and the full chain final→outward in `chainList`, so
/// hit attribution must compare against the chain head. Name
/// collisions claimed with a ` #2` suffix by the compiler are
/// not reproduced here (callers that care strip the suffix, as
/// the insights pool lookup already does). Each pool-bound
/// rule owns its dedicated pool, so its head tag names that
/// rule's exit alone.
String policyOutboundTagLabel(
  RoutingProfile profile,
  FlowPolicy policy, {
  List<ProxyNode> nodes = const <ProxyNode>[],
}) {
  switch (policy.action.type) {
    case FlowActionType.direct:
      return kDirectTag;
    case FlowActionType.reject:
    case FlowActionType.block:
    case FlowActionType.dns:
      return '';
    case FlowActionType.route:
      final String? directPin = policy.directNodeId;
      if (directPin == kRejectMemberId) return '';
      // A chain clones members under `<policy>二跳`; an all-none
      // chain clones them detour-free under `<policy>出口` (see
      // _policyChainTag). A direct pin is inert inside a chain
      // (except REJECT above): the chain exit group governs.
      if (policy.chainEnabled) {
        return policy.chainAllNone ? '${policy.name}出口' : '${policy.name}二跳';
      }
      if (directPin == kDirectMemberId) return kDirectTag;
      if (directPin != null) {
        for (final ProxyNode node in nodes) {
          if (node.id == directPin) return node.name;
        }
        return directPin;
      }
      final ExitPool? pool = profile.poolById(policy.poolId);
      if (pool == null) return '';
      return pool.name;
  }
}

/// Credential problems that make the kernel reject [node]'s
/// outbound (empty/malformed UUID, missing password, ...).
/// Shared by [validateCompileInputs] (errors for nodes that will
/// actually compile) and the node selection below (isolation of
/// broken members). The ss method-missing case is a warning in
/// validation, not a kernel rejection, so it is not listed here.
List<({String code, String message})> _nodeCredentialProblems(
  ProxyNode node,
) {
  final List<({String code, String message})> problems =
      <({String code, String message})>[];
  final String label = node.name.trim().isEmpty ? node.id : node.name;
  void add(String code, String message) =>
      problems.add((code: code, message: message));
  if (node.isTailscaleEndpoint) {
    add('node_tailscale_unsupported',
        '节点「$label」是 Tailscale 端点，当前内核构建未包含该组件，暂不支持，已排除出出口池');
    return problems;
  }
  if (node.server.trim().isEmpty) {
    add('node_server_empty', '节点「$label」缺少服务器地址');
  }
  if (node.port < 1 || node.port > 65535) {
    add('node_port_invalid', '节点「$label」端口 ${node.port} 不合法');
  }
  switch (node.protocol) {
    case ProxyProtocol.vmess:
    case ProxyProtocol.vless:
    case ProxyProtocol.tuic:
      final String uuid = (node.uuid ?? '').trim();
      if (uuid.isEmpty) {
        add('node_uuid_empty', '节点「$label」缺少 UUID');
      } else if (!_uuidPattern.hasMatch(uuid)) {
        add('node_uuid_invalid', '节点「$label」的 UUID 格式不合法');
      }
      if (node.protocol == ProxyProtocol.tuic &&
          (node.password ?? '').isEmpty) {
        add('node_password_empty', '节点「$label」缺少密码');
      }
    case ProxyProtocol.shadowsocks:
    case ProxyProtocol.trojan:
    case ProxyProtocol.hysteria2:
    case ProxyProtocol.anytls:
      if ((node.password ?? '').isEmpty) {
        add('node_password_empty', '节点「$label」缺少密码');
      }
    case ProxyProtocol.wireguard:
      if ((node.optionString('privateKey') ?? '').isEmpty ||
          (node.optionString('peerPublicKey') ?? '').isEmpty) {
        add('node_wireguard_key_missing', '节点「$label」缺少 WireGuard 密钥');
      }
      final Object? local = node.options['localAddress'];
      if (local is List) {
        for (final Object? addr in local) {
          if (!isValidCidr('$addr', allowBareIp: true)) {
            add('node_wireguard_address_invalid', '节点「$label」的本地地址 $addr 不合法');
          }
        }
      }
    case ProxyProtocol.socks:
    case ProxyProtocol.http:
    case ProxyProtocol.hysteria:
    case ProxyProtocol.unknown:
      break;
  }
  // ShadowTLS plugin options without a handshake host would
  // silently compile to a plain outbound (the ShadowTLS layer
  // dropped without a word).
  final bool hasShadowTls = node.options.containsKey('shadowTlsPassword') ||
      node.options.containsKey('shadowTlsVersion') ||
      node.options.containsKey('shadowTlsHost');
  if (hasShadowTls &&
      (node.optionString('shadowTlsHost') ?? '').trim().isEmpty) {
    add('node_shadowtls_host_missing',
        '节点「$label」带 ShadowTLS 插件但缺少握手域名，已拒绝按普通节点启动');
  }
  return problems;
}

/// Member nodes of [pool] among [usable], mirroring
/// [_Compiler._poolMembers] (explicit ids first, dynamic
/// membership appended, exclusions honoured, identity-keyed).
List<ProxyNode> _poolMemberNodes(ExitPool pool, List<ProxyNode> usable) {
  final Set<String> excluded = pool.excludedNodeIds.toSet();
  final List<ProxyNode> members = <ProxyNode>[];
  final Set<ProxyNode> seen = <ProxyNode>{};
  void add(ProxyNode node) {
    if (!excluded.contains(node.id) && seen.add(node)) members.add(node);
  }

  final Map<String, List<ProxyNode>> byId = <String, List<ProxyNode>>{};
  for (final ProxyNode node in usable) {
    byId.putIfAbsent(node.id, () => <ProxyNode>[]).add(node);
  }
  for (final String id in pool.nodeIds) {
    for (final ProxyNode node in byId[id] ?? const <ProxyNode>[]) {
      add(node);
    }
  }
  if (pool.hasDynamicMembership) {
    for (final ProxyNode node in usable) {
      if (poolDynamicMatches(pool, node)) add(node);
    }
  }
  return members;
}

/// Shared validity oracle for every chain shape: a node's own
/// upstream chain, a rule chain, and a pool's front chain
/// ([ExitPool.frontChainHops]). One truth for selection
/// (usable nodes), validation and the compiler proper (kept
/// nodes), so a hop shape one layer accepts is never rejected
/// — or worse, silently bypassed — by another.
///
/// A hop list is valid when every concrete hop resolves to a
/// real dial path: node hops exist, are not WireGuard, are not
/// duplicated and are not already on the dial path
/// ([visitingNodes]); pool hops exist, can front (see
/// [poolCanFront]), are not duplicated and are not already on
/// the path ([visitingPools] — this is what makes a cross-pool
/// front cycle A → B → A, a pool fronting through its own exit
/// pool, or a node fronting through a pool whose front leads
/// back to the node all fail closed instead of emitting a
/// detour loop). The first concrete hop dials as itself (its
/// own front applies) and an inherit layer inserts the next
/// stage's own front, so those own fronts must themselves be
/// valid in this visiting context; later concrete hops clone
/// over the previous stage and their own fronts are stripped,
/// so they are not consulted.
class _FrontValidator {
  _FrontValidator({
    required this.profile,
    required List<ProxyNode> nodes,
    required this.detourByNodeId,
    required this.chainHopsByNodeId,
    required this.membersOf,
    this.poolCompiled,
  }) : nodeById = <String, ProxyNode>{
          for (final ProxyNode node in nodes) node.id: node,
        };

  final RoutingProfile profile;

  /// First node per id in the caller's node set (usable for
  /// selection, kept for the compiler): hop lookup is id-based
  /// and resolves to the first copy, mirroring emission.
  final Map<String, ProxyNode> nodeById;
  final Map<String, String> detourByNodeId;
  final Map<String, List<ChainHop>> chainHopsByNodeId;

  /// Member nodes of a pool in the caller's node set.
  final List<ProxyNode> Function(ExitPool pool) membersOf;

  /// Whether a pool compiles to an outbound at all, when the
  /// caller knows (the compiler proper): a hop pool with no
  /// group outbound cannot front. Selection leaves this null:
  /// a node chain referencing the pool is what compiles it.
  final bool Function(ExitPool pool)? poolCompiled;

  final Map<String, bool> _nodeMemo = <String, bool>{};

  /// Whether [nodeId]'s own front (upstream chain, else legacy
  /// detour) compiles as configured in this visiting context.
  bool nodeFrontValid(
    String nodeId, {
    Set<String> visitingNodes = const <String>{},
    Set<String> visitingPools = const <String>{},
  }) {
    if (visitingNodes.contains(nodeId)) return false;
    final bool rootContext = visitingNodes.isEmpty && visitingPools.isEmpty;
    if (rootContext) {
      final bool? cached = _nodeMemo[nodeId];
      if (cached != null) return cached;
    }
    final Set<String> nextNodes = <String>{...visitingNodes, nodeId};
    final List<ChainHop> hops = chainHopsByNodeId[nodeId] ?? const <ChainHop>[];
    final bool valid;
    if (hops.isEmpty) {
      valid = _legacyFrontValid(nodeId, nextNodes, visitingPools);
    } else {
      final int? layers = hopsValid(
        hops,
        visitingNodes: nextNodes,
        visitingPools: visitingPools,
      );
      valid = layers != null &&
          (layers == 0 || _legacyFrontValid(nodeId, nextNodes, visitingPools));
    }
    if (rootContext) _nodeMemo[nodeId] = valid;
    return valid;
  }

  bool _legacyFrontValid(
    String nodeId,
    Set<String> visitingNodes,
    Set<String> visitingPools,
  ) {
    final String? frontId = detourByNodeId[nodeId];
    if (frontId == null) return true;
    final ProxyNode? front = nodeById[frontId];
    return front != null &&
        front.protocol != ProxyProtocol.wireguard &&
        nodeFrontValid(
          frontId,
          visitingNodes: visitingNodes,
          visitingPools: visitingPools,
        );
  }

  /// Validates [hops] in dial order, returning the inherit
  /// layers still pending for the following stage (the exit
  /// members / the node itself), or null when any hop is
  /// invalid. [firstConcreteOwnFront] is false when the hops
  /// stack on an earlier concrete stage (a rule chain under a
  /// pool front, a pool front under a rule chain): the first
  /// concrete hop then clones over that stage and its own
  /// front applies only through an inherit layer.
  int? hopsValid(
    List<ChainHop> hops, {
    Set<String> visitingNodes = const <String>{},
    Set<String> visitingPools = const <String>{},
    bool firstConcreteOwnFront = true,
  }) {
    int inheritLayers = 0;
    bool firstConcrete = firstConcreteOwnFront;
    final Set<String> usedNodes = <String>{};
    final Set<String> usedPools = <String>{};
    for (final ChainHop hop in hops) {
      switch (hop.mode) {
        case ChainFrontMode.none:
          break;
        case ChainFrontMode.inherit:
          inheritLayers++;
        case ChainFrontMode.node:
          final ProxyNode? front = nodeById[hop.nodeId];
          if (front == null ||
              front.protocol == ProxyProtocol.wireguard ||
              visitingNodes.contains(hop.nodeId) ||
              usedNodes.contains(hop.nodeId)) {
            return null;
          }
          if ((firstConcrete || inheritLayers > 0) &&
              !nodeFrontValid(
                front.id,
                visitingNodes: <String>{...visitingNodes, ...usedNodes},
                visitingPools: <String>{...visitingPools, ...usedPools},
              )) {
            return null;
          }
          usedNodes.add(hop.nodeId!);
          inheritLayers = 0;
          firstConcrete = false;
        case ChainFrontMode.pool:
          final ExitPool? pool = profile.poolById(hop.poolId);
          if (pool == null ||
              visitingPools.contains(hop.poolId) ||
              usedPools.contains(hop.poolId)) {
            return null;
          }
          if (!poolCanFront(
            pool,
            visitingNodes: <String>{...visitingNodes, ...usedNodes},
            visitingPools: <String>{...visitingPools, ...usedPools},
            // Clone path (later stage, or an inherit layer
            // pending): DIRECT / WireGuard members would
            // bypass the previous stage or the inherit layer.
            laterHop: !firstConcrete || inheritLayers > 0,
            memberOwnFrontsApply: firstConcrete || inheritLayers > 0,
          )) {
            return null;
          }
          usedPools.add(hop.poolId!);
          inheritLayers = 0;
          firstConcrete = false;
      }
    }
    return inheritLayers;
  }

  /// Whether [pool]'s own front chain compiles as configured:
  /// every hop valid with the pool itself on the visiting path
  /// (self-reference and cross-pool cycles fail), and a tail
  /// inherit layer's member own fronts do not lead back onto
  /// the path. A member whose own front is broken in isolation
  /// is isolated by selection and does not poison the pool;
  /// only a member valid alone but cyclic here does.
  bool poolFrontValid(
    ExitPool pool, {
    Set<String> visitingNodes = const <String>{},
    Set<String> visitingPools = const <String>{},
  }) {
    if (!pool.frontChainEnabled) return true;
    if (visitingPools.contains(pool.id)) return false;
    final Set<String> nextPools = <String>{...visitingPools, pool.id};
    final int? layers = hopsValid(
      pool.frontChainHops,
      visitingNodes: visitingNodes,
      visitingPools: nextPools,
    );
    if (layers == null) return false;
    if (layers == 0) return true;
    // Tail inherit: member clones dial through their own
    // fronts after the concrete hops (a chain pool's first
    // hop likewise). WireGuard members cannot clone and are
    // dropped from the group, so they are not consulted.
    final List<ProxyNode> tailMembers = pool.isChain
        ? <ProxyNode>[
            if (pool.chainNodeIds.isNotEmpty &&
                nodeById[pool.chainNodeIds.first] != null)
              nodeById[pool.chainNodeIds.first]!,
          ]
        : membersOf(pool)
            .where((ProxyNode n) => n.protocol != ProxyProtocol.wireguard)
            .toList();
    for (final ProxyNode member in tailMembers) {
      if (!nodeFrontValid(
            member.id,
            visitingNodes: visitingNodes,
            visitingPools: nextPools,
          ) &&
          nodeFrontValid(member.id)) {
        return false;
      }
    }
    return true;
  }

  /// Members of [pool] that can clone under its front chain:
  /// WireGuard members drop out unless the front is all-none
  /// (detour-free clones reference the endpoint directly).
  List<ProxyNode> frontCloneMembers(ExitPool pool) {
    final List<ProxyNode> members = membersOf(pool);
    if (!pool.frontChainEnabled || pool.frontChainAllNone) return members;
    return members
        .where((ProxyNode n) => n.protocol != ProxyProtocol.wireguard)
        .toList();
  }

  /// Whether a proxy-chain pool's hops all resolve: node hops
  /// exist / non-WireGuard / unduplicated, pool hops can front
  /// in this visiting context, no hop repeats or cycles back
  /// to the chain pool itself. All-node chains keep the legacy
  /// check (first hop own front consulted only when it applies
  /// on this path); chains with a pool hop validate as one
  /// concatenated stage list, exactly as they compile.
  bool chainPoolValid(
    ExitPool pool, {
    Set<String> visitingNodes = const <String>{},
    Set<String> visitingPools = const <String>{},
    bool memberOwnFrontsApply = true,
  }) {
    if (pool.chainHops.isEmpty ||
        pool.chainHops.any((ChainHop h) => !h.isConcrete)) {
      return false;
    }
    if (pool.chainHopPoolIds.isEmpty) {
      final Set<String> seen = <String>{};
      final bool valid = pool.chainNodeIds.every((String id) {
        final ProxyNode? hop = nodeById[id];
        return seen.add(id) &&
            hop != null &&
            hop.protocol != ProxyProtocol.wireguard;
      });
      if (!valid) return false;
      if (memberOwnFrontsApply && !pool.frontChainEnabled) {
        final String firstId = pool.chainNodeIds.first;
        if (!nodeFrontValid(
              firstId,
              visitingNodes: visitingNodes,
              visitingPools: <String>{...visitingPools, pool.id},
            ) &&
            nodeFrontValid(firstId)) {
          return false;
        }
      }
      return true;
    }
    return hopsValid(
          pool.chainHops,
          visitingNodes: visitingNodes,
          visitingPools: <String>{...visitingPools, pool.id},
          firstConcreteOwnFront: memberOwnFrontsApply,
        ) !=
        null;
  }

  /// Whether [pool] has a real dial path as a hop: a usable
  /// chain, a non-WireGuard member clone, or (first hop only,
  /// no concrete front of its own) a DIRECT member — detouring
  /// through it is then a deliberate no-op front. As a later
  /// hop ([laterHop]) member clones dial through the previous
  /// stage, so DIRECT and WireGuard members would bypass that
  /// stage and never count; a manual pin to either likewise
  /// cannot be honoured there and blocks the hop instead of
  /// silently switching the pin to another member. A pool
  /// whose own front chain is invalid cannot front at all.
  bool poolCanFront(
    ExitPool pool, {
    Set<String> visitingNodes = const <String>{},
    Set<String> visitingPools = const <String>{},
    bool laterHop = false,
    bool memberOwnFrontsApply = true,
  }) {
    if (visitingPools.contains(pool.id)) return false;
    if (poolCompiled != null && !poolCompiled!(pool)) return false;
    if (!pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId) {
      return false;
    }
    if (!poolFrontValid(
      pool,
      visitingNodes: visitingNodes,
      visitingPools: visitingPools,
    )) {
      return false;
    }
    final bool manualDirectPin = !pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId;
    if (manualDirectPin && (laterHop || pool.frontChainHasConcrete)) {
      return false;
    }
    if (pool.isChain) {
      if (!chainPoolValid(
        pool,
        visitingNodes: visitingNodes,
        visitingPools: visitingPools,
        memberOwnFrontsApply: memberOwnFrontsApply,
      )) {
        return false;
      }
      return true;
    }
    final List<ProxyNode> members = membersOf(pool);
    final ProxyNode? pin = pool.selectorType == SelectorType.manual
        ? nodeById[pool.selectedNodeId]
        : null;
    if (pin != null &&
        pin.protocol == ProxyProtocol.wireguard &&
        members.any((ProxyNode n) => n.id == pin.id) &&
        (laterHop || (pool.frontChainEnabled && !pool.frontChainAllNone))) {
      return false;
    }
    final List<ProxyNode> cloneMembers = frontCloneMembers(pool)
        .where((ProxyNode n) =>
            n.protocol != ProxyProtocol.wireguard ||
            (!laterHop && pool.frontChainAllNone))
        .toList();
    final bool directPath =
        pool.includeDirect && !laterHop && !pool.frontChainHasConcrete;
    if (cloneMembers.isEmpty && !directPath) return false;
    // Member own fronts apply only when the pool has no front
    // chain of its own to replace them (a tail inherit is
    // already checked in poolFrontValid, none strips them)
    // and the calling stage references the group or inserts
    // them through an inherit layer. A member cyclic only in
    // this context blocks the hop; a member broken in
    // isolation is isolated by selection instead.
    if (memberOwnFrontsApply && !pool.frontChainEnabled) {
      for (final ProxyNode member in cloneMembers) {
        if (member.protocol == ProxyProtocol.wireguard) continue;
        if (!nodeFrontValid(
              member.id,
              visitingNodes: visitingNodes,
              visitingPools: <String>{...visitingPools, pool.id},
            ) &&
            nodeFrontValid(member.id)) {
          return false;
        }
      }
    }
    return true;
  }
}

/// Node ids whose configured front （节点上游链 / legacy detour)
/// cannot compile as configured: a hop is missing, WireGuard,
/// duplicated, cyclic, or a hop pool cannot front. Such a node
/// must never dial without its front (that silently bypasses
/// the chain the user configured), so selection isolates it;
/// pools then fall back / reject through the normal empty-pool
/// path instead of leaking around the front.
Set<String> _brokenFrontNodeIds(
  RoutingProfile profile,
  List<ProxyNode> usable,
  Map<String, String> detourByNodeId,
  Map<String, List<ChainHop>> chainHopsByNodeId,
) {
  final _FrontValidator validator = _FrontValidator(
    profile: profile,
    nodes: usable,
    detourByNodeId: detourByNodeId,
    chainHopsByNodeId: chainHopsByNodeId,
    membersOf: (ExitPool pool) => _poolMemberNodes(pool, usable),
  );
  return <String>{
    for (final ProxyNode n in usable)
      if (!validator.nodeFrontValid(n.id)) n.id,
  };
}

/// Which usable nodes actually compile into outbounds.
///
/// Pruning: a node no pool/chain/detour references never reaches
/// the config. It used to compile anyway, so one broken node in
/// a big subscription (never selected, in no pool) made the
/// kernel reject the whole config — and every unused node
/// bloated the config handed to the service.
///
/// Isolation: a credential-broken node whose only role is pool
/// membership is dropped from the group (with a warning) when
/// the pool keeps another exit, instead of poisoning the whole
/// start. A broken node the user pinned (manual selection),
/// a chain hop, or a detour front is kept so validation reports
/// it as the error it is — silently rerouting around those
/// would change where traffic exits. Likewise a pool whose
/// members are all broken keeps them, so the error names the
/// broken nodes instead of a mysteriously empty pool.
/// A pool is not compiled when inactive/unused — unless a
/// node's upstream chain hops reference it as a front pool
/// (that wiring lives outside the profile, so the profile
/// alone reads it as unreferenced), or a compiled pool dials
/// through it as its front hop (the profile's own reference
/// expansion covers roots it can see; a pool compiled only
/// through a node chain still needs its front compiled).
/// The visiting set keeps a rootless front cycle uncompiled
/// instead of the cycle compiling itself.
bool _poolNotCompiled(
  RoutingProfile profile,
  ExitPool pool,
  Map<String, List<ChainHop>> chainHopsByNodeId, [
  Set<String> visiting = const <String>{},
]) {
  if (!profile.isPoolNotCompiled(pool)) return false;
  if (chainHopsByNodeId.values.any(
      (List<ChainHop> hops) => hops.any((ChainHop h) => h.poolId == pool.id))) {
    return false;
  }
  if (visiting.contains(pool.id)) return true;
  final Set<String> next = <String>{...visiting, pool.id};
  return !profile.pools.any((ExitPool other) =>
      other.id != pool.id &&
      other.referencedHopPoolIds.contains(pool.id) &&
      !_poolNotCompiled(profile, other, chainHopsByNodeId, next));
}

({
  List<ProxyNode> kept,
  List<ProxyNode> isolated,
  List<ProxyNode> prunedInvalid,
  List<ProxyNode> brokenFront,
}) _selectCompiledNodes(
  RoutingProfile profile,
  List<ProxyNode> usable,
  Map<String, String> detourByNodeId, [
  Map<String, List<ChainHop>> chainHopsByNodeId =
      const <String, List<ChainHop>>{},
]) {
  final Map<ExitPool, List<ProxyNode>> membersOf = <ExitPool, List<ProxyNode>>{
    for (final ExitPool pool in profile.pools)
      pool: _poolNotCompiled(profile, pool, chainHopsByNodeId)
          ? const <ProxyNode>[]
          : _poolMemberNodes(pool, usable),
  };
  final Set<ProxyNode> referenced = <ProxyNode>{
    for (final List<ProxyNode> members in membersOf.values) ...members,
  };
  // Chain hops: first usable copy per id wins the clone (the
  // compiler's hop lookup is id-based).
  final Set<ProxyNode> chainHops = <ProxyNode>{};
  final Map<String, ProxyNode> firstById = <String, ProxyNode>{};
  for (final ProxyNode node in usable) {
    firstById.putIfAbsent(node.id, () => node);
  }
  for (final ExitPool pool in profile.pools) {
    if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) continue;
    for (final String id in pool.chainNodeIds) {
      final ProxyNode? hop = firstById[id];
      if (hop != null && hop.protocol != ProxyProtocol.wireguard) {
        chainHops.add(hop);
        referenced.add(hop);
      }
    }
  }
  // Node hops of policy chains and of pools' front chains:
  // the hop node must compile even when no pool contains it,
  // and a credential-broken hop is kept (like a chain hop) so
  // validation names it instead of silently isolating the
  // chosen front away.
  final Set<ProxyNode> policyFronts = <ProxyNode>{};
  void keepFrontNode(String frontId) {
    final ProxyNode? front = firstById[frontId];
    if (front != null && front.protocol != ProxyProtocol.wireguard) {
      policyFronts.add(front);
      referenced.add(front);
    }
  }

  for (final FlowPolicy policy in profile.policies) {
    if (!policy.enabled) continue;
    policy.hopNodeIds.forEach(keepFrontNode);
  }
  for (final ExitPool pool in profile.pools) {
    if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) continue;
    pool.frontHopNodeIds.forEach(keepFrontNode);
  }
  // Direct single-node pins: the pinned node must compile even
  // when no pool contains it (the rule routes straight to its
  // outbound). Chained rules' pins are inert and do not pull a
  // node in on their own.
  for (final FlowPolicy policy in profile.policies) {
    if (!policy.enabled ||
        policy.action.type != FlowActionType.route ||
        policy.chainEnabled) {
      continue;
    }
    final ProxyNode? pinned = firstById[policy.directNodeId];
    if (pinned != null) referenced.add(pinned);
  }
  // Detour fronts of referenced nodes (transitively): the front
  // outbound must exist or the detour dangles. A node's own
  // upstream chain hops are fronts too, so they join the same
  // transitive walk (a hop node's own chain/front follows).
  final Set<ProxyNode> detourFronts = <ProxyNode>{};
  final List<ProxyNode> queue = referenced.toList();
  while (queue.isNotEmpty) {
    final ProxyNode node = queue.removeLast();
    final List<String> frontIds = <String>[
      if (detourByNodeId[node.id] != null) detourByNodeId[node.id]!,
      for (final ChainHop hop
          in chainHopsByNodeId[node.id] ?? const <ChainHop>[])
        if (hop.nodeId != null) hop.nodeId!,
    ];
    for (final String frontId in frontIds) {
      if (frontId == node.id) continue;
      final ProxyNode? front = firstById[frontId];
      if (front == null || front.protocol == ProxyProtocol.wireguard) {
        continue;
      }
      if (detourFronts.add(front) && referenced.add(front)) {
        queue.add(front);
      }
    }
  }
  // Manual pins: pool group pins and direct single-node pins.
  // A credential-broken pinned node is kept so validation
  // names it instead of silently rerouting around the pick.
  final Set<String> pinnedIds = <String>{
    for (final ExitPool pool in profile.pools)
      if (!_poolNotCompiled(profile, pool, chainHopsByNodeId) &&
          pool.selectorType == SelectorType.manual &&
          pool.selectedNodeId != null)
        pool.selectedNodeId!,
    for (final FlowPolicy policy in profile.policies)
      if (policy.enabled && policy.directNodeId != null) policy.directNodeId!,
  };
  bool invalid(ProxyNode node) => _nodeCredentialProblems(node).isNotEmpty;
  final Set<String> brokenFrontIds =
      _brokenFrontNodeIds(profile, usable, detourByNodeId, chainHopsByNodeId);
  final Set<ProxyNode> isolated = <ProxyNode>{
    for (final ProxyNode node in referenced)
      if (brokenFrontIds.contains(node.id) ||
          (invalid(node) &&
              !chainHops.contains(node) &&
              !policyFronts.contains(node) &&
              !detourFronts.contains(node) &&
              !pinnedIds.contains(node.id)))
        node,
  };
  // A pool left with no exit at all by isolation keeps its
  // broken members so validation can name them.
  for (final ExitPool pool in profile.pools) {
    final List<ProxyNode> members = membersOf[pool]!;
    if (members.isEmpty) continue;
    final Set<String> chainSeen = <String>{};
    final bool hasChain = pool.isChain &&
        pool.chainNodeIds.every((String id) {
          final ProxyNode? hop = firstById[id];
          return chainSeen.add(id) &&
              hop != null &&
              hop.protocol != ProxyProtocol.wireguard &&
              !brokenFrontIds.contains(id);
        });
    final bool rejectPinned = !pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId;
    if (hasChain || pool.includeDirect || rejectPinned) continue;
    if (members.every(isolated.contains)) {
      // Broken-front members stay isolated (dialing them would
      // bypass their configured front); credential-broken ones
      // are kept so validation can name them.
      isolated.removeAll(
          members.where((ProxyNode n) => !brokenFrontIds.contains(n.id)));
    }
  }
  final List<ProxyNode> kept = <ProxyNode>[
    for (final ProxyNode node in usable)
      if (referenced.contains(node) && !isolated.contains(node)) node,
  ];
  return (
    kept: kept,
    isolated: <ProxyNode>[
      for (final ProxyNode node in usable)
        if (isolated.contains(node)) node,
    ],
    prunedInvalid: <ProxyNode>[
      for (final ProxyNode node in usable)
        if (!referenced.contains(node) && invalid(node)) node,
    ],
    brokenFront: <ProxyNode>[
      for (final ProxyNode node in usable)
        if (referenced.contains(node) && brokenFrontIds.contains(node.id)) node,
    ],
  );
}

/// Duplicate pool ids make every id-keyed structure
/// (poolTags, policy/final references, chain hops) ambiguous:
/// the later pool silently shadows the earlier in each map.
/// Compilation therefore refuses outright instead of
/// overwriting; [validateCompileInputs] reports the same
/// condition as an error issue for the pre-start check, and
/// [RoutingProfile.fromJson] re-keys duplicates on load, so
/// reaching here means an in-memory profile was built wrong.
void _assertNoDuplicatePoolIds(RoutingProfile profile) {
  final Set<String> seen = <String>{};
  for (final ExitPool pool in profile.pools) {
    if (!seen.add(pool.id)) {
      throw StateError(
        '出口池 id 重复：${pool.id}（「${pool.name}」），已拒绝编译，'
        '不会静默覆盖同 id 的池',
      );
    }
  }
}

/// Outbound tags the compiler will assign: pool id -> tag and
/// node id -> tag, using the same claim order as [compileConfig]
/// (direct reserved, pools first, then nodes). The engine uses this
/// to map libbox urltest group reports (keyed by tag) back to nodes.
({
  Map<String, String> poolTags,
  Map<String, String> nodeTags,
  Map<String, String> tagToNodeId,
}) compileTags(
  RoutingProfile profile,
  List<ProxyNode> nodes, {
  Map<String, String> detourByNodeId = const <String, String>{},
  Map<String, List<ChainHop>> chainHopsByNodeId =
      const <String, List<ChainHop>>{},
}) {
  _assertNoDuplicatePoolIds(profile);
  final used = <String>{kDirectTag};
  String claim(String wanted, String fallback) {
    var base = wanted.trim();
    if (base.isEmpty) base = fallback;
    var tag = base;
    var i = 2;
    while (!used.add(tag)) {
      tag = '$base #$i';
      i++;
    }
    return tag;
  }

  final poolTags = <String, String>{
    for (final pool in profile.pools)
      if (!_poolNotCompiled(profile, pool, chainHopsByNodeId))
        pool.id: claim(pool.name, pool.id),
  };
  final nodeTags = <String, String>{};
  final tagToNodeId = <String, String>{};
  // Same selection as the compiler: unreferenced nodes are
  // pruned and broken non-pinned members isolated, so they get
  // no tag and urltest sweeps never wait on them.
  final List<ProxyNode> kept = _selectCompiledNodes(
    profile,
    nodes.where((ProxyNode n) => n.isUsableExit).toList(),
    detourByNodeId,
    chainHopsByNodeId,
  ).kept;
  for (final node in kept) {
    // No de-duplication: a repeated node id (same node listed by
    // two subscriptions) still gets its own tag/outbound, mirroring
    // compileConfig. nodeTags keeps the first tag per id;
    // tagToNodeId maps every claimed tag back.
    final String tag = claim(node.name, node.id);
    nodeTags.putIfAbsent(node.id, () => tag);
    tagToNodeId[tag] = node.id;
  }
  return (poolTags: poolTags, nodeTags: nodeTags, tagToNodeId: tagToNodeId);
}

/// Pool ids that compile to a real kernel urltest group: a
/// non-chain pool whose own mode is a urltest mode （自动 / 智能 /
/// 故障转移 / 负载均衡） with at least one usable member. Simple
/// group model: rules carry no mode, so a manual pool never
/// auto-probes no matter what legacy selector its bound rules
/// still store, and a urltest pool probes once for every rule
/// bound to it. Chain pools compile to a selector on the last
/// hop, never a urltest over their mirrored members. A pool
/// whose members were all isolated as broken compiles to no
/// group at all and is excluded.
Set<String> urltestPoolIds(RoutingProfile profile, List<ProxyNode> nodes) {
  final List<ProxyNode> usable = _selectCompiledNodes(
    profile,
    nodes.where((ProxyNode n) => n.isUsableExit).toList(),
    const <String, String>{},
  ).kept;
  final _FrontValidator validator = _FrontValidator(
    profile: profile,
    nodes: usable,
    detourByNodeId: const <String, String>{},
    chainHopsByNodeId: const <String, List<ChainHop>>{},
    membersOf: (ExitPool pool) => _poolMemberNodes(pool, usable),
  );
  return <String>{
    for (final ExitPool pool in profile.pools)
      if (!profile.isPoolNotCompiled(pool) &&
          !pool.isChain &&
          pool.selectorType != SelectorType.manual &&
          // A broken front chain compiles to no group, and a
          // fronted group urltests its member clones: only
          // cloneable members (or a soft-front DIRECT member)
          // make it a real urltest group.
          validator.poolFrontValid(pool) &&
          (validator.frontCloneMembers(pool).isNotEmpty ||
              (pool.includeDirect && !pool.frontChainHasConcrete)))
        pool.id,
  };
}

/// Usable member ids of [pool] (explicit ∪ dynamic conditions,
/// minus excluded) — shared by [urltestPoolIds] / [dnsEffectiveState].
Set<String> _poolMemberIds(
  ExitPool pool,
  List<ProxyNode> usable,
  Map<String, ProxyNode> byId,
) {
  return <String>{
    for (final String id in pool.nodeIds)
      if (byId.containsKey(id)) id,
    if (pool.hasDynamicMembership)
      for (final ProxyNode n in usable)
        if (poolDynamicMatches(pool, n)) n.id,
  }..removeAll(pool.excludedNodeIds);
}

/// The DNS strategy actually emitted: IPv6-block mode forces
/// ipv4_only, and an unknown imported value falls back to
/// prefer_ipv4 instead of making the kernel reject the config.
/// Every resolver the compiler emits (dns.strategy, the direct
/// outbound, route.default_domain_resolver, the DoH servers'
/// bootstrap domain_resolver) must use this one value — a
/// resolver left on the raw profile strategy would resolve v6
/// answers that IPv6-block then rejects at route time.
String effectiveDnsStrategy(String strategy, String ipv6Mode) =>
    ipv6Mode == 'block'
        ? 'ipv4_only'
        : const <String>{
            'prefer_ipv4',
            'prefer_ipv6',
            'ipv4_only',
            'ipv6_only',
          }.contains(strategy)
            ? strategy
            : 'prefer_ipv4';

/// What the DNS settings actually do in the compiled config for
/// [profile], so the drawer can label switches that are on but
/// inert in the current scene instead of implying they work.
/// Mirrors [_Compiler._dns] gating exactly:
/// - respect-rules needs geosite-cn / geosite-private declared;
/// - fallback filter additionally needs geoip-cn, a proxy final
///   (not final-direct) and a usable final pool;
/// - final-direct resolves foreign names direct (no detour);
/// - an empty/reject final pool refuses foreign DNS (fail-closed);
/// - IPv6 block forces strategy ipv4_only whatever is picked.
({
  bool respectRulesEffective,
  bool fallbackEffective,
  String? fallbackBlockedReason,
  bool remoteDirect,
  bool remoteRejected,
  String effectiveStrategy,
}) dnsEffectiveState(
  RoutingProfile profile,
  List<ProxyNode> nodes, {
  required bool respectRules,
  required bool fallbackFilter,
  required String ipv6Mode,
}) {
  final Set<String> declared = <String>{
    for (final RuleSetRef r in profile.ruleSets)
      if (r.enabled) r.logicalTag,
  };
  final bool hasDirectTags =
      declared.contains('geosite-cn') || declared.contains('geosite-private');
  // Kept nodes only, mirroring the compiler: broken members that
  // get isolated do not make the final pool "usable" for DNS.
  final List<ProxyNode> usable = _selectCompiledNodes(
    profile,
    nodes.where((ProxyNode n) => n.isUsableExit).toList(),
    const <String, String>{},
  ).kept;
  final ExitPool? finalPool = profile.finalDirect
      ? null
      : profile.poolById(profile.finalPoolId) ??
          (profile.pools.isNotEmpty ? profile.pools.first : null);
  final _FrontValidator validator = _FrontValidator(
    profile: profile,
    nodes: usable,
    detourByNodeId: const <String, String>{},
    chainHopsByNodeId: const <String, List<ChainHop>>{},
    membersOf: (ExitPool pool) => _poolMemberNodes(pool, usable),
  );
  bool poolUsable(ExitPool pool) {
    if (!pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId) {
      return true;
    }
    // A broken front chain fails the pool closed for DNS too:
    // foreign names are refused, never resolved around it.
    if (!validator.poolFrontValid(pool)) return false;
    if (pool.isChain) return validator.chainPoolValid(pool);
    return validator.frontCloneMembers(pool).isNotEmpty ||
        (pool.includeDirect && !pool.frontChainHasConcrete);
  }

  final bool finalRejects = finalPool != null &&
      !finalPool.isChain &&
      finalPool.selectorType == SelectorType.manual &&
      finalPool.selectedNodeId == kRejectMemberId;
  final bool finalUsable = profile.finalDirect ||
      (finalPool != null && poolUsable(finalPool) && !finalRejects);
  final bool respectEffective = respectRules && hasDirectTags;
  String? blocked;
  if (!fallbackFilter) {
    blocked = null;
  } else if (!respectRules) {
    blocked = '「遵循路由规则」关闭';
  } else if (!declared.contains('geoip-cn')) {
    blocked = '未启用 geoip-cn 规则集';
  } else if (profile.finalDirect) {
    blocked = '当前是直连场景';
  } else if (!finalUsable) {
    blocked = '默认出口没有可用节点';
  }
  return (
    respectRulesEffective: respectEffective,
    fallbackEffective: fallbackFilter && blocked == null,
    fallbackBlockedReason: blocked,
    remoteDirect: profile.finalDirect,
    remoteRejected: !profile.finalDirect && !finalUsable,
    effectiveStrategy: effectiveDnsStrategy(profile.dns.strategy, ipv6Mode),
  );
}

/// Compiles [profile] against the currently known [nodes].
///
/// Pure function: same input, same output map (JSON-encodable). Unknown
/// node ids in pools are ignored; a pool that resolves to zero usable
/// exits fails closed — policies bound to it reject, an empty final
/// pool rejects unmatched traffic, and foreign DNS is refused rather
/// than resolved direct. Use [compileConfigWithWarnings] to surface
/// those degradations, and [validateCompileInputs] before starting.
///
/// A pool with [ExitPool.chainNodeIds] compiles to a proxy chain:
/// one cloned outbound per usable hop (`<poolTag>链路1..N`), each
/// hop's `detour` pointing at the previous hop's clone, and the
/// pool itself a selector on the last hop. Unusable hops (unknown,
/// WireGuard, duplicates) are skipped; with none left the pool
/// compiles as an ordinary pool.
Map<String, dynamic> compileConfig(
  RoutingProfile profile,
  List<ProxyNode> nodes, {
  Map<String, String> detourByNodeId = const <String, String>{},
  Map<String, List<ChainHop>> chainHopsByNodeId =
      const <String, List<ChainHop>>{},
  CompileOptions options = const CompileOptions(),
}) {
  return compileConfigWithWarnings(
    profile,
    nodes,
    detourByNodeId: detourByNodeId,
    chainHopsByNodeId: chainHopsByNodeId,
    options: options,
  ).config;
}

/// [compileConfig] plus structured warnings for every fail-closed
/// degradation (empty exit pool, dropped detour, untrusted
/// rule-set path, ...). The engine should log / surface these
/// instead of the old silent fallbacks.
CompileResult compileConfigWithWarnings(
  RoutingProfile profile,
  List<ProxyNode> nodes, {
  Map<String, String> detourByNodeId = const <String, String>{},
  Map<String, List<ChainHop>> chainHopsByNodeId =
      const <String, List<ChainHop>>{},
  CompileOptions options = const CompileOptions(),
}) {
  _assertNoDuplicatePoolIds(profile);
  final compiler =
      _Compiler(profile, nodes, detourByNodeId, chainHopsByNodeId, options);
  final config = compiler.compile();
  return CompileResult(config: config, warnings: compiler.warnings);
}

/// Whether [value] is a valid IPv4 or IPv6 address literal.
bool isValidIpAddress(String value) {
  final String v = value.trim();
  if (v.contains(':')) return _isValidIpv6(v);
  final List<String> parts = v.split('.');
  if (parts.length != 4) return false;
  for (final String part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    if (part.length > 1 && part.startsWith('0')) return false;
    final int? n = int.tryParse(part);
    if (n == null || n < 0 || n > 255 || part != '$n') return false;
  }
  return true;
}

bool _isValidIpv6(String v) {
  if (v.contains('%')) return false; // zone ids are not routable CIDRs
  String addr = v;
  // Embedded IPv4 tail (::ffff:1.2.3.4) counts as two groups.
  int embeddedGroups = 0;
  if (addr.contains('.')) {
    final int cut = addr.lastIndexOf(':');
    if (cut < 0 || !isValidIpAddress(addr.substring(cut + 1))) return false;
    embeddedGroups = 2;
    addr = addr.substring(0, cut);
    if (addr.endsWith(':')) addr = '$addr:';
  }
  final int doubleColon = addr.indexOf('::');
  if (doubleColon >= 0 && addr.indexOf('::', doubleColon + 2) >= 0) {
    return false;
  }
  final List<String> groups = addr.split(':');
  int count = embeddedGroups;
  for (final String group in groups) {
    if (group.isEmpty) continue; // part of ::
    if (group.length > 4 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(group)) {
      return false;
    }
    count++;
  }
  if (doubleColon >= 0) return count < 8;
  return count == 8 && !addr.startsWith(':') && !addr.endsWith(':');
}

/// Whether [value] is a valid CIDR (`addr/prefix`); a bare IP is
/// accepted only when [allowBareIp] (custom rules gain /32|/128
/// at compile time, flow classes must carry the prefix).
bool isValidCidr(String value, {bool allowBareIp = false}) {
  final String v = value.trim();
  final int slash = v.lastIndexOf('/');
  if (slash < 0) return allowBareIp && isValidIpAddress(v);
  final String addr = v.substring(0, slash);
  final int? prefix = int.tryParse(v.substring(slash + 1));
  if (prefix == null || !isValidIpAddress(addr)) return false;
  return prefix >= 0 && prefix <= (addr.contains(':') ? 128 : 32);
}

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
  r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Pure pre-start validation for the engine: same inputs as
/// [compileConfig], no I/O, no mutation. Errors (empty/malformed
/// credentials the kernel would reject, illegal CIDRs, dangling
/// pool/rule-set references, per-app include with nothing to
/// allow) must block starting; warnings flag fail-closed
/// degradation that still starts (empty pool → reject).
List<CompileIssue> validateCompileInputs(
  RoutingProfile profile,
  List<ProxyNode> nodes, {
  Map<String, String> detourByNodeId = const <String, String>{},
  Map<String, List<ChainHop>> chainHopsByNodeId =
      const <String, List<ChainHop>>{},
  CompileOptions options = const CompileOptions(),
}) {
  final List<CompileIssue> issues = <CompileIssue>[];
  void error(String code, String message, [String? subjectId]) =>
      issues.add(CompileIssue(
        severity: CompileIssueSeverity.error,
        code: code,
        message: message,
        subjectId: subjectId,
      ));
  void warn(String code, String message, [String? subjectId]) =>
      issues.add(CompileIssue(
        severity: CompileIssueSeverity.warning,
        code: code,
        message: message,
        subjectId: subjectId,
      ));

  final List<ProxyNode> usable =
      nodes.where((ProxyNode n) => n.isUsableExit).toList();
  // Same selection the compiler applies: only kept nodes can
  // block the start. Broken unreferenced nodes are pruned and
  // broken non-pinned members isolated, both as warnings — one
  // bad node in a subscription must not take the tunnel down.
  final selection =
      _selectCompiledNodes(profile, usable, detourByNodeId, chainHopsByNodeId);
  final List<ProxyNode> kept = selection.kept;
  final Set<String> usableIds = kept.map((ProxyNode n) => n.id).toSet();
  final Map<String, ProxyNode> byId = <String, ProxyNode>{
    for (final ProxyNode n in kept) n.id: n,
  };

  // -- per-app include must allow something -------------------------------
  if (options.perAppIncludeEmpty) {
    error(
      'per_app_include_empty',
      '分应用代理为「仅代理所选应用」，但没有可用的应用包名，'
          '为避免变成代理全部应用，已拒绝启动，请先选择应用',
    );
  }

  // -- LAN sharing fails closed without credentials ----------------------
  if (options.lanShareEnabled &&
      (options.lanUsername.trim().isEmpty || options.lanPassword.isEmpty)) {
    warn(
      'lan_auth_incomplete',
      '局域网共享已开启但未设置用户名/密码：认证为强制要求，'
          '本次不开放局域网代理，请在设置中补齐凭据',
    );
  }

  // -- node credentials (the kernel validates every outbound) -------------
  for (final ProxyNode node in kept) {
    for (final problem in _nodeCredentialProblems(node)) {
      error(problem.code, problem.message, node.id);
    }
    if (node.protocol == ProxyProtocol.shadowsocks &&
        (node.method ?? '').trim().isEmpty) {
      final String label = node.name.trim().isEmpty ? node.id : node.name;
      warn('node_method_missing', '节点「$label」未指定加密方式，将使用 aes-256-gcm', node.id);
    }
  }
  final List<ProxyNode> credentialIsolated = selection.isolated
      .where((ProxyNode n) => !selection.brokenFront.contains(n))
      .toList();
  if (credentialIsolated.isNotEmpty) {
    final String names = credentialIsolated
        .take(3)
        .map((ProxyNode n) => n.name.trim().isEmpty ? n.id : n.name)
        .join('、');
    warn(
      'node_isolated_invalid',
      '${credentialIsolated.length} 个参数不完整的节点已隔离出出口池'
          '（$names${credentialIsolated.length > 3 ? ' 等' : ''}），'
          '其余节点正常启动；补齐参数后自动恢复',
    );
  }
  for (final ProxyNode node in selection.brokenFront) {
    warn(
      'node_front_broken',
      '节点「${node.name}」的前置链路失效（跳不存在、为空、重复、成环或为 WireGuard），'
          '已隔离该节点，不会绕过前置直接拨号；修复前置后自动恢复',
      node.id,
    );
  }
  if (selection.prunedInvalid.isNotEmpty) {
    warn(
      'node_unused_invalid_pruned',
      '${selection.prunedInvalid.length} 个未被任何出口池引用的'
          '参数不完整节点未写入内核配置，不影响启动',
    );
  }

  // -- detour references ----------------------------------------------------
  for (final MapEntry<String, String> entry in detourByNodeId.entries) {
    if (!usableIds.contains(entry.key)) continue;
    final ProxyNode? front = byId[entry.value];
    if (front == null || front.protocol == ProxyProtocol.wireguard) {
      warn('detour_front_missing', '节点的前置节点不存在或为 WireGuard，该节点将被隔离（不会绕过前置直连）',
          entry.key);
      continue;
    }
    final Set<String> seen = <String>{entry.key};
    String? cursor = entry.value;
    bool cycle = false;
    while (cursor != null) {
      if (!seen.add(cursor)) {
        cycle = true;
        break;
      }
      cursor = detourByNodeId[cursor];
    }
    if (cycle) {
      warn('detour_cycle', '前置链路存在环路，相关节点将被隔离（不会绕过前置直连）', entry.key);
    }
  }

  // -- pools ------------------------------------------------------------------
  final _FrontValidator frontValidator = _FrontValidator(
    profile: profile,
    nodes: kept,
    detourByNodeId: detourByNodeId,
    chainHopsByNodeId: chainHopsByNodeId,
    membersOf: (ExitPool pool) => _poolMemberNodes(pool, kept),
    poolCompiled: (ExitPool pool) =>
        !_poolNotCompiled(profile, pool, chainHopsByNodeId),
  );
  bool poolHasExit(ExitPool pool) {
    if (!pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId) {
      return true;
    }
    // A broken front chain (or a pin it cannot honour) closes
    // the whole pool, mirroring the compiler.
    if (!frontValidator.poolFrontValid(pool)) return false;
    if (!pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId &&
        pool.frontChainHasConcrete) {
      return false;
    }
    if (pool.isChain) return frontValidator.chainPoolValid(pool);
    return frontValidator.frontCloneMembers(pool).isNotEmpty ||
        (pool.includeDirect && !pool.frontChainHasConcrete);
  }

  if (options.probeUrl.trim() != options.effectiveProbeUrl) {
    warn('probe_url_invalid', '全局测速网址不合法，将使用默认测速地址');
  }
  final Set<String> poolIds = <String>{};
  final Set<String> poolNames = <String>{};
  for (final ExitPool pool in profile.pools) {
    if (!poolIds.add(pool.id)) {
      error('pool_id_duplicate', '出口池 id 重复：${pool.id}', pool.id);
    }
    if (!poolNames.add(normalizedPoolName(pool.name))) {
      warn('pool_name_duplicate', '出口池名称重复：「${pool.name}」，同名池容易混淆，请改名区分',
          pool.id);
    }
    if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) continue;
    if (isReservedBuiltinPoolId(pool.id) &&
        (pool.sourceSubscriptionId ?? '').trim().isNotEmpty) {
      warn(
          'builtin_pool_source_marked',
          '内置出口池「${pool.name}」带有订阅来源标记，订阅更新可能覆盖它；'
              '重启 App 会自动修复，或手动编辑该池保存一次',
          pool.id);
    }
    // A pool's own probe URL wins over the global one, but a
    // malformed own URL must not compile into a group probing
    // nowhere: it falls back to the global URL, said out loud.
    if (pool.urltestUrl != null && !ExitPool.isValidProbeUrl(pool.urltestUrl)) {
      warn(
        'pool_probe_url_invalid',
        '出口池「${pool.name}」的测速网址不合法，将改用全局测速网址',
        pool.id,
      );
    }
    for (final String id in pool.chainNodeIds) {
      // Look in all usable nodes, not just kept: a WireGuard hop
      // is pruned from the config but must warn as WireGuard,
      // not as missing.
      final ProxyNode? hop =
          usable.where((ProxyNode n) => n.id == id).firstOrNull;
      if (hop == null) {
        warn('chain_hop_missing',
            '代理链「${pool.name}」的跳板节点不存在，整条链不可用（不会跳过该跳或退化为普通池）', pool.id);
      } else if (hop.protocol == ProxyProtocol.wireguard) {
        warn('chain_hop_wireguard',
            '代理链「${pool.name}」的跳板为 WireGuard，无法串联，整条链不可用（不会跳过该跳）', pool.id);
      }
    }
    if (pool.chainHops.map((ChainHop h) => h.encode).toSet().length !=
        pool.chainHops.length) {
      warn('chain_hop_duplicate', '代理链「${pool.name}」有重复跳板，整条链不可用（不会自动去重退化）',
          pool.id);
    }
    if (pool.frontChainEnabled && !frontValidator.poolFrontValid(pool)) {
      warn(
          'pool_front_chain_invalid',
          '出口池「${pool.name}」的链式前置有失效跳（不存在、为空、重复、自引用、成环或为 WireGuard），'
              '整池不可用，命中它的流量将按兜底走；兜底也不可用时将被拒绝（不会跳过前置直连）',
          pool.id);
    } else if (!poolHasExit(pool)) {
      warn('empty_exit_pool',
          '出口池「${pool.name}」没有可用节点，命中它的流量将按兜底走；兜底也不可用时将被拒绝（不会直连）', pool.id);
    }
    // 手动 pin 节点被订阅更新删掉/不在成员内：编译回退到
    // 首个成员（不生成指向不存在 tag 的 default），但要
    // 明说，不能静默换出口。
    final String? poolPin = pool.selectedNodeId;
    if (!pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        poolPin == kDirectMemberId &&
        !pool.includeDirect) {
      warn(
          'pool_pin_missing',
          '出口池「${pool.name}」手动指定的直连成员已被移除，该池不可用，'
              '命中流量将按兜底走；兜底也不可用时将被拒绝（不会改走池内节点）',
          pool.id);
    }
    if (!pool.isChain &&
        pool.selectorType == SelectorType.manual &&
        poolPin != null &&
        poolPin != kDirectMemberId &&
        poolPin != kRejectMemberId &&
        poolHasExit(pool) &&
        !_poolMemberIds(pool, kept, byId).contains(poolPin)) {
      warn(
          'pool_pin_missing',
          '出口池「${pool.name}」手动指定的节点已不存在（可能被订阅更新删除），'
              '将回退到池内第一个可用节点；请重新指定节点',
          pool.id);
    }
  }
  if (!profile.finalDirect) {
    final ExitPool? finalPool = profile.poolById(profile.finalPoolId);
    if (profile.finalPoolId != null && finalPool == null) {
      error('final_pool_missing', '默认出口池不存在：${profile.finalPoolId}');
    } else if (finalPool == null && profile.pools.isEmpty) {
      warn('empty_exit_pool', '没有任何出口池，未匹配流量将被拒绝（不会直连）');
    } else if (finalPool != null && !poolHasExit(finalPool)) {
      warn(
          'final_pool_empty',
          '默认出口池「${finalPool.name}」没有可用节点，未匹配流量与境外 DNS '
              '将被拒绝（不会直连）',
          finalPool.id);
    }
  }

  // -- rule-sets ---------------------------------------------------------------
  final Set<String> declaredLogical = <String>{};
  final Set<String> declaredTags = <String>{};
  for (final RuleSetRef ref in profile.ruleSets) {
    if (!declaredTags.add(ref.tag)) {
      error('ruleset_tag_duplicate', '规则集 tag 重复：${ref.tag}', ref.tag);
    }
    // Only refs the compiler will actually declare count as
    // usable for a policy: an enabled local-only set with no
    // path, or a path outside the cache directory, is dropped
    // at compile time exactly like a disabled set.
    final String? refPath = ref.path;
    final bool pathUsable = refPath != null &&
        refPath.isNotEmpty &&
        (options.rulesetCacheDirectory.isEmpty ||
            isPathInsideDirectory(refPath, options.rulesetCacheDirectory));
    if (ref.enabled && (ref.isRemote || pathUsable)) {
      declaredLogical.add(ref.logicalTag);
    }
    if (!isSafeRulesetTag(ref.tag)) {
      warn('ruleset_tag_sanitized', '规则集 tag「${ref.tag}」含不安全字符，落盘时将被净化',
          ref.tag);
    }
    final String? path = ref.path;
    if (path != null && path.isNotEmpty) {
      if (options.rulesetCacheDirectory.isEmpty) {
        warn('ruleset_path_unverified', '规则集「${ref.tag}」使用本地路径，但未提供缓存目录校验',
            ref.tag);
      } else if (!isPathInsideDirectory(path, options.rulesetCacheDirectory)) {
        warn('ruleset_path_outside_cache', '规则集「${ref.tag}」的本地路径不在缓存目录内，将被丢弃',
            ref.tag);
      }
    }
    if (ref.enabled && !ref.isRemote && (path == null || path.isEmpty)) {
      error('ruleset_source_missing', '规则集「${ref.tag}」既无远程地址也无本地文件', ref.tag);
    }
    if (ref.format != 'binary' && ref.format != 'source') {
      error('ruleset_format_invalid', '规则集「${ref.tag}」格式 ${ref.format} 不受支持',
          ref.tag);
    }
  }

  // -- policies --------------------------------------------------
  for (final FlowPolicy policy in profile.policies) {
    if (!policy.enabled) continue;
    final FlowClass c = policy.flowClass;
    for (final String cidr in <String>[...c.ipCidrs, ...c.sourceIpCidrs]) {
      if (!isValidCidr(cidr)) {
        error('policy_cidr_invalid', '策略「${policy.name}」的 CIDR $cidr 不合法',
            policy.id);
      }
    }
    for (final int port in <int>[...c.ports, ...c.sourcePorts]) {
      if (port < 1 || port > 65535) {
        error('policy_port_invalid', '策略「${policy.name}」的端口 $port 不合法',
            policy.id);
      }
    }
    final List<String> missingRuleSets = <String>[
      for (final String tag in c.ruleSetTags)
        if (!declaredLogical.contains(tag)) tag,
    ];
    if (missingRuleSets.isNotEmpty) {
      // Closing a rule-set is not always a narrowing: spell out
      // what dropping the matcher does under this class logic.
      final bool allMissing =
          missingRuleSets.length >= c.ruleSetTags.toSet().length;
      final bool broadens = c.conditionCount > 1 &&
          (c.invert || (c.logic == FlowLogic.and && allMissing));
      final String consequence = allMissing && c.conditionCount <= 1
          ? '该策略唯一条件已失效，本次不会命中（不会变成全匹配）'
          : broadens
              ? (c.invert
                  ? '取反分类少了这一条件后匹配范围会扩大，请核对'
                  : '「全部命中」少了规则集这一条件后，只凭其余条件即可命中，'
                      '匹配范围会扩大，请核对')
              : '该规则集条件本次不参与匹配，其余条件照常';
      warn(
        broadens ? 'policy_ruleset_missing_logic' : 'policy_ruleset_missing',
        '策略「${policy.name}」引用的规则集 ${missingRuleSets.join('、')} '
        '未启用或无可用本地副本；$consequence',
        policy.id,
      );
    }
    if (policy.action.type == FlowActionType.route) {
      final ExitPool? pinPool = profile.poolById(policy.poolId);
      final String? directPin =
          policy.chainEnabled ? null : policy.directNodeId;
      final bool directPinUsable = directPin != null &&
          (directPin == kDirectMemberId ||
              directPin == kRejectMemberId ||
              byId.containsKey(directPin));
      if (pinPool == null && !directPinUsable) {
        warn('policy_pool_missing',
            '策略「${policy.name}」的出口池不存在，命中流量将按兜底走；兜底也不可用时将被拒绝（不会直连）', policy.id);
      }
      // 直达节点被订阅更新删掉/隔离：编译回退到绑定池的组
      // （按池模式选出口），池也不可用时再按规则兜底/全局兜底，
      // 仍不可用则拒绝——不生成指向不存在 tag 的路由，界面明说。
      if (directPin != null &&
          directPin != kDirectMemberId &&
          directPin != kRejectMemberId &&
          !byId.containsKey(directPin)) {
        warn(
            'policy_pin_missing',
            '策略「${policy.name}」直达指定的节点已不存在（可能被订阅更新删除），'
                '${pinPool != null && poolHasExit(pinPool) ? '将回退到出口池「${pinPool.name}」按池模式走' : '绑定池也不可用，将按兜底走，兜底也不可用时将被拒绝（不会直连）'}；请重新指定节点',
            policy.id);
      }
      // Every chain hop must resolve: a missing / WireGuard /
      // duplicated hop or a hop pool equal to the exit pool
      // rejects the policy's traffic (fail closed, see compiler).
      final Set<String> hopPools = <String>{};
      final Set<String> hopNodes = <String>{};
      for (int i = 0; i < policy.chainHops.length; i++) {
        final ChainHop hop = policy.chainHops[i];
        if (hop.mode == ChainFrontMode.pool) {
          if (profile.poolById(hop.poolId) == null) {
            warn(
                'policy_chain_pool_missing',
                '策略「${policy.name}」第 ${i + 1} 跳的前置池不存在，命中流量将按兜底走；兜底也不可用时将被拒绝',
                policy.id);
          } else if (hop.poolId == policy.poolId) {
            warn(
                'policy_chain_pool_same',
                '策略「${policy.name}」第 ${i + 1} 跳的前置池与出口池相同，命中流量将按兜底走；兜底也不可用时将被拒绝',
                policy.id);
          } else if (!frontValidator
              .poolFrontValid(profile.poolById(hop.poolId)!)) {
            warn(
                'policy_chain_pool_front_invalid',
                '策略「${policy.name}」第 ${i + 1} 跳的前置池链式前置失效，命中流量将按兜底走；兜底也不可用时将被拒绝（不会绕过前置）',
                policy.id);
            hopPools.add(hop.poolId!);
          } else if (!hopPools.add(hop.poolId!)) {
            warn(
                'policy_chain_hop_duplicate',
                '策略「${policy.name}」第 ${i + 1} 跳的前置池与前面重复成环，命中流量将按兜底走；兜底也不可用时将被拒绝',
                policy.id);
          }
        } else if (hop.mode == ChainFrontMode.node) {
          final ProxyNode? front =
              usable.where((ProxyNode n) => n.id == hop.nodeId).firstOrNull;
          if (front == null || front.protocol == ProxyProtocol.wireguard) {
            warn(
                'policy_chain_node_missing',
                front == null
                    ? '策略「${policy.name}」第 ${i + 1} 跳的前置节点不存在，命中流量将按兜底走；兜底也不可用时将被拒绝'
                    : '策略「${policy.name}」第 ${i + 1} 跳的前置节点为 WireGuard，无法当前置，命中流量将按兜底走；兜底也不可用时将被拒绝',
                policy.id);
          } else if (!hopNodes.add(hop.nodeId!)) {
            warn(
                'policy_chain_hop_duplicate',
                '策略「${policy.name}」第 ${i + 1} 跳的前置节点与前面重复成环，命中流量将按兜底走；兜底也不可用时将被拒绝',
                policy.id);
          }
        }
      }
      // Rule hops + exit pool front hops dial as one chain: a
      // hop repeated across the two lists (or a front leading
      // back to a rule hop) is a cycle the per-list checks
      // above cannot see.
      final ExitPool? exitPool = profile.poolById(policy.poolId);
      if (policy.chainEnabled &&
          exitPool != null &&
          exitPool.frontChainEnabled &&
          frontValidator.hopsValid(
                <ChainHop>[...policy.chainHops, ...exitPool.frontChainHops],
                visitingPools: <String>{exitPool.id},
              ) ==
              null &&
          frontValidator.poolFrontValid(exitPool)) {
        warn(
            'policy_chain_front_conflict',
            '策略「${policy.name}」的链式跳与出口池「${exitPool.name}」的链式前置重复或成环，'
                '命中流量将按兜底走；兜底也不可用时将被拒绝（不会绕过任一前置）',
            policy.id);
      }
      if (policy.fallbackPoolId != null &&
          profile.poolById(policy.fallbackPoolId) == null) {
        warn(
            'policy_fallback_pool_missing',
            '策略「${policy.name}」指定的兜底池不存在，出口不可用时命中流量将被拒绝（不会改走全局兜底或直连）',
            policy.id);
      }
    }
  }
  // -- node upstream chains --------------------------------------------------
  for (final MapEntry<String, List<ChainHop>> entry
      in chainHopsByNodeId.entries) {
    final Set<String> hopPools = <String>{};
    final Set<String> hopNodes = <String>{};
    for (int i = 0; i < entry.value.length; i++) {
      final ChainHop hop = entry.value[i];
      if (hop.mode == ChainFrontMode.pool) {
        if (profile.poolById(hop.poolId) == null) {
          warn('node_chain_pool_missing',
              '节点上游链第 ${i + 1} 跳的前置池不存在，该节点将被隔离（不会绕过前置直连）', entry.key);
        } else if (!frontValidator
            .poolFrontValid(profile.poolById(hop.poolId)!)) {
          warn('node_chain_pool_front_invalid',
              '节点上游链第 ${i + 1} 跳的前置池链式前置失效，该节点将被隔离（不会绕过前置直连）', entry.key);
          hopPools.add(hop.poolId!);
        } else if (!hopPools.add(hop.poolId!)) {
          warn('node_chain_hop_duplicate',
              '节点上游链第 ${i + 1} 跳的前置池与前面重复成环，该节点将被隔离（不会绕过前置直连）', entry.key);
        }
      } else if (hop.mode == ChainFrontMode.node) {
        final ProxyNode? front =
            usable.where((ProxyNode n) => n.id == hop.nodeId).firstOrNull;
        if (hop.nodeId == entry.key) {
          warn('node_chain_hop_self',
              '节点上游链第 ${i + 1} 跳不能是节点自己，该节点将被隔离（不会绕过前置直连）', entry.key);
        } else if (front == null || front.protocol == ProxyProtocol.wireguard) {
          warn(
              'node_chain_node_missing',
              front == null
                  ? '节点上游链第 ${i + 1} 跳的前置节点不存在，该节点将被隔离（不会绕过前置直连）'
                  : '节点上游链第 ${i + 1} 跳的前置节点为 WireGuard，无法当前置，该节点将被隔离（不会绕过前置直连）',
              entry.key);
        } else if (!hopNodes.add(hop.nodeId!)) {
          warn('node_chain_hop_duplicate',
              '节点上游链第 ${i + 1} 跳的前置节点与前面重复成环，该节点将被隔离（不会绕过前置直连）', entry.key);
        }
      }
    }
  }
  // -- DNS -----------------------------------------------------------------------
  if (profile.dns.remoteServer.trim().isEmpty ||
      profile.dns.directServer.trim().isEmpty) {
    error('dns_server_empty', 'DNS 服务器地址不能为空');
  }
  if (profile.dns.fakeIpEnabled) {
    // Family must match the field too: a v6 CIDR in inet4_range
    // (or vice versa) is a valid CIDR yet the kernel rejects it.
    if (!isValidCidr(profile.dns.fakeIpInet4Range) ||
        profile.dns.fakeIpInet4Range.contains(':') ||
        !isValidCidr(profile.dns.fakeIpInet6Range) ||
        !profile.dns.fakeIpInet6Range.contains(':')) {
      error('dns_fakeip_range_invalid', 'FakeIP 地址段不合法');
    }
  }
  if (options.dnsEcsSubnet.trim().isNotEmpty &&
      !isValidCidr(options.dnsEcsSubnet, allowBareIp: true)) {
    warn('dns_ecs_invalid', 'ECS 子网不合法，将被忽略');
  }
  return issues;
}

class _Compiler {
  _Compiler(
    this.profile,
    List<ProxyNode> nodes,
    this.detourByNodeId,
    this.chainHopsByNodeId,
    this.options,
  )   : _selection = _selectCompiledNodes(
          profile,
          _usableNodes(nodes),
          detourByNodeId,
          chainHopsByNodeId,
        ),
        _xhttpExcluded =
            nodes.where((ProxyNode n) => n.isXhttpNode && !n.isInfoNode).length,
        _tailscaleExcluded = nodes
            .where((ProxyNode n) => n.isTailscaleEndpoint && !n.isInfoNode)
            .length;

  /// Prune/isolate selection (see [_selectCompiledNodes]):
  /// [nodes] is only the kept set, so unreferenced and isolated
  /// broken nodes never reach an outbound.
  final ({
    List<ProxyNode> kept,
    List<ProxyNode> isolated,
    List<ProxyNode> prunedInvalid,
    List<ProxyNode> brokenFront,
  }) _selection;

  /// Global settings (stack/MTU/TLS/LAN/per-app/...).
  final CompileOptions options;

  /// Chain proxy: node id -> front node id (outbound `detour`).
  /// The node's own/legacy single front; an inherit hop resolves
  /// to it, and it is the whole front when no chain override is
  /// stored for the node.
  final Map<String, String> detourByNodeId;

  /// Node id -> upstream chain hops (multi-hop override of the
  /// single detour above; empty/absent = follow [detourByNodeId]).
  final Map<String, List<ChainHop>> chainHopsByNodeId;

  final RoutingProfile profile;
  List<ProxyNode> get nodes => _selection.kept;

  /// Strategy every emitted resolver uses (see
  /// [effectiveDnsStrategy]).
  String get _dnsStrategy =>
      effectiveDnsStrategy(profile.dns.strategy, options.effectiveIpv6Mode);

  /// xhttp nodes dropped before compile (aggregated warning).
  final int _xhttpExcluded;

  /// Tailscale endpoints dropped before compile (aggregated
  /// warning; bundled libbox has no Tailscale component).
  final int _tailscaleExcluded;

  /// Node object -> outbound tag. Keyed by identity, not id, so
  /// kept duplicate-id nodes each get their own outbound instead
  /// of being merged away.
  final Map<ProxyNode, String> _nodeTags = <ProxyNode, String>{};

  /// First tag claimed for [nodeId] (selected-node lookups are
  /// id-based and inherently pick the first kept copy).
  String? _tagOfId(String? nodeId) {
    if (nodeId == null) return null;
    for (final ProxyNode node in nodes) {
      if (node.id == nodeId) return _nodeTags[node];
    }
    return null;
  }

  /// pool id -> outbound tag (pool name, de-duplicated against nodes).
  final Map<String, String> _poolTags = <String, String>{};

  /// Every outbound tag claimed so far (pools, nodes, chain clones).
  final Set<String> _usedTags = <String>{kDirectTag};

  /// pool id -> usable chain hops, in order (see [_chainHops]).
  final Map<String, List<ProxyNode>> _chainHopsCache =
      <String, List<ProxyNode>>{};

  /// Set by [_ruleSet] when a remote rule-set downloads direct.
  bool _needsDirectHttpClient = false;

  /// pool id -> cloned outbound tag per hop, parallel to [_chainHops].
  final Map<String, List<String>> _chainTagsCache = <String, List<String>>{};

  /// Front-chain validity over the kept nodes (see
  /// [_FrontValidator]): the same oracle selection applied to
  /// usable nodes, now that isolated nodes are gone.
  late final _FrontValidator _frontValidator = _FrontValidator(
    profile: profile,
    nodes: nodes,
    detourByNodeId: detourByNodeId,
    chainHopsByNodeId: chainHopsByNodeId,
    membersOf: _poolMembers,
    poolCompiled: (ExitPool pool) =>
        !_poolNotCompiled(profile, pool, chainHopsByNodeId),
  );

  /// pool id -> front-chain validity in the root context
  /// (no visiting path); [_poolUsable] asks this per policy.
  final Map<String, bool> _poolFrontValidCache = <String, bool>{};

  bool _poolFrontValid(ExitPool pool) => _poolFrontValidCache.putIfAbsent(
        pool.id,
        () => _frontValidator.poolFrontValid(pool),
      );

  /// Fail-closed degradations applied by this compile, de-duplicated
  /// by code+subject (see [compileConfigWithWarnings]).
  final List<CompileIssue> warnings = <CompileIssue>[];
  final Set<String> _warnedKeys = <String>{};

  void _warn(String code, String message, [String? subjectId]) {
    if (!_warnedKeys.add('$code|${subjectId ?? ''}')) return;
    warnings.add(CompileIssue(
      severity: CompileIssueSeverity.warning,
      code: code,
      message: message,
      subjectId: subjectId,
    ));
  }

  /// Node object -> shared shadowtls companion tag (plain outbound).
  final Map<ProxyNode, String> _shadowTlsTags = <ProxyNode, String>{};

  /// Extra shadowtls companions cloned for chain/detour contexts,
  /// each detouring through that context's front outbound so the
  /// ShadowTLS layer is never silently overwritten.
  final List<Map<String, dynamic>> _extraShadowTlsOutbounds =
      <Map<String, dynamic>>[];

  /// Nodes that compile to outbounds. No de-duplication: repeated
  /// ids / identical endpoints all keep their own outbound (tags
  /// are claimed per node object, see [_nodeTags]).
  static List<ProxyNode> _usableNodes(List<ProxyNode> input) {
    // Unknown-protocol / info pseudo-nodes / xhttp never compile
    // to outbounds or pool members (a manual pool pinned to one
    // falls back to its first real member, since the pinned tag
    // is absent from memberTags) — unless the local overlay
    // force-marked an info node usable. xhttp stays excluded
    // even then: the kernel cannot dial it at all.
    return input.where((ProxyNode n) => n.isUsableExit).toList();
  }

  Map<String, dynamic> compile() {
    _assignTags();
    _collectWarnings();
    final outbounds = <Map<String, dynamic>>[
      ..._poolOutbounds(),
      ..._chainOutbounds(),
      ..._policyChainOutbounds(),
      ...nodes
          .where((n) => n.protocol != ProxyProtocol.wireguard)
          .map(_nodeOutbound),
      // Chain stage clones/groups built while emitting policy
      // and node outbounds above.
      ..._extraChainOutbounds,
      ..._shadowTlsOutbounds(),
      ..._extraShadowTlsOutbounds,
      <String, dynamic>{
        'type': 'direct',
        'tag': kDirectTag,
        // 1.15 form of the removed `domain_strategy` dial field:
        // domains routed direct resolve with the profile DNS
        // strategy, so prefer_ipv4 really picks v4 instead of
        // dialing an unreachable v6 on v4-only Wi-Fi.
        'domain_resolver': <String, dynamic>{
          'server': 'dns-direct',
          'strategy': _dnsStrategy,
        },
      },
      // No block/dns outbounds: removed in sing-box 1.13. Blocking is
      // the reject route action, DNS hijack is hijack-dns (see _route).
    ];

    final route = _route();
    return <String, dynamic>{
      'log': <String, dynamic>{
        // Capped at info unless verbose logs are explicitly on
        // (see CompileOptions.verboseCoreLogs).
        'level': options.effectiveLogLevel(profile.logLevel),
        'timestamp': true,
      },
      'dns': _dns(),
      'inbounds': _inbounds(),
      'outbounds': outbounds,
      'route': route,
      // Explicit direct HTTP client for remote rule-sets whose
      // download detour resolves to direct (see _ruleSet).
      if (_needsDirectHttpClient)
        'http_clients': <Map<String, dynamic>>[
          <String, dynamic>{'tag': 'ruleset-direct'},
        ],
      if (_endpoints().isNotEmpty) 'endpoints': _endpoints(),
      'experimental': _experimental(),
    };
  }

  // -- tags -----------------------------------------------------------------

  /// Claims a unique outbound tag, suffixing ` #2`, ` #3`, ... on
  /// collision with an already-claimed tag.
  String _claimTag(String wanted, String fallback) {
    var base = wanted.trim();
    if (base.isEmpty) base = fallback;
    var tag = base;
    var i = 2;
    while (!_usedTags.add(tag)) {
      tag = '$base #$i';
      i++;
    }
    return tag;
  }

  void _assignTags() {
    for (final pool in profile.pools) {
      if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) continue;
      _poolTags[pool.id] = _claimTag(pool.name, pool.id);
    }
    for (final node in nodes) {
      _nodeTags[node] = _claimTag(node.name, node.id);
    }
    // ShadowTLS companions claim tags too (per node object, so a
    // duplicate-id node with a different server never silently
    // reuses the first node's companion).
    for (final node in nodes) {
      final String? host = node.optionString('shadowTlsHost');
      if (host != null && host.trim().isNotEmpty) {
        _shadowTlsTags[node] =
            _claimTag('shadowtls-${node.id}', 'shadowtls-${node.id}');
      }
    }
  }

  /// Warnings that do not depend on emission order.
  void _collectWarnings() {
    if (options.perAppIncludeEmpty) {
      _warn('per_app_include_empty', '分应用代理为「仅代理所选应用」但没有可用应用，已拒绝启动（不会代理全部应用）');
    }
    if (_xhttpExcluded > 0) {
      _warn('node_xhttp_unsupported',
          '$_xhttpExcluded 个 xhttp 节点 sing-box 内核不支持，已排除出出口池（参数保留，可导出到其他客户端）');
    }
    if (_tailscaleExcluded > 0) {
      _warn('node_tailscale_unsupported',
          '$_tailscaleExcluded 个 Tailscale 端点当前内核构建未包含该组件，暂不支持，已排除出出口池（不会按 WireGuard 启动）');
    }
    final List<ProxyNode> credentialIsolated = _selection.isolated
        .where((ProxyNode n) => !_selection.brokenFront.contains(n))
        .toList();
    if (credentialIsolated.isNotEmpty) {
      final String names = credentialIsolated
          .take(3)
          .map((ProxyNode n) => n.name.trim().isEmpty ? n.id : n.name)
          .join('、');
      _warn(
        'node_isolated_invalid',
        '${credentialIsolated.length} 个参数不完整的节点已隔离出出口池'
            '（$names${credentialIsolated.length > 3 ? ' 等' : ''}），'
            '其余节点正常启动；补齐参数后自动恢复',
      );
    }
    for (final ProxyNode node in _selection.brokenFront) {
      _warn(
        'node_front_broken',
        '节点「${node.name}」的前置链路失效（跳不存在、为空、重复、成环或为 WireGuard），'
            '已隔离该节点，不会绕过前置直接拨号；修复前置后自动恢复',
        node.id,
      );
    }
    if (_selection.prunedInvalid.isNotEmpty) {
      _warn(
        'node_unused_invalid_pruned',
        '${_selection.prunedInvalid.length} 个未被任何出口池引用的'
            '参数不完整节点未写入内核配置，不影响启动',
      );
    }
    for (final ExitPool pool in profile.pools) {
      if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) continue;
      if (pool.frontChainEnabled && !_poolFrontValid(pool)) {
        _warn(
            'pool_front_chain_invalid',
            '出口池「${pool.name}」的链式前置有失效跳（不存在、为空、重复、自引用、成环或为 WireGuard），'
                '整池不可用，命中它的流量将按兜底走；兜底也不可用时将被拒绝（不会跳过前置直连）',
            pool.id);
      } else if (!_poolUsable(pool)) {
        _warn('empty_exit_pool',
            '出口池「${pool.name}」没有可用节点，命中它的流量将按兜底走；兜底也不可用时将被拒绝（不会直连）', pool.id);
      }
    }
    if (!profile.finalDirect && !_finalUsable) {
      _warn('final_pool_empty', '默认出口没有可用节点，未匹配流量与境外 DNS 将被拒绝（不会直连）',
          _finalPool?.id);
    }
    for (final ProxyNode node in nodes) {
      final bool hasShadowTls = node.options.containsKey('shadowTlsPassword') ||
          node.options.containsKey('shadowTlsVersion') ||
          node.options.containsKey('shadowTlsHost');
      if (hasShadowTls && !_shadowTlsTags.containsKey(node)) {
        _warn('node_shadowtls_host_missing',
            '节点「${node.name}」带 ShadowTLS 插件但缺少握手域名', node.id);
      }
    }
  }

  /// Pool that [route.final] points at, or null for final-direct /
  /// no pools. A dangling finalPoolId falls back to the first
  /// pool for tag purposes (precheck reports it as an error).
  ExitPool? get _finalPool {
    if (profile.finalDirect) return null;
    return profile.poolById(profile.finalPoolId) ??
        (profile.pools.isNotEmpty ? profile.pools.first : null);
  }

  /// True when unmatched traffic has a real exit: explicit final
  /// direct, or a final pool with usable members / DIRECT member.
  /// A REJECT-pinned final pool is usable-as-reject, not as exit.
  bool get _finalUsable {
    if (profile.finalDirect) return true;
    final ExitPool? pool = _finalPool;
    return pool != null && _poolUsable(pool) && !_poolRejects(pool);
  }

  /// True when unmatched traffic must be rejected: no exit at
  /// all, or the final pool is pinned to REJECT.
  bool get _finalRejects =>
      !profile.finalDirect && (!_finalUsable || _poolRejects(_finalPool));

  String get _finalTag {
    if (profile.finalDirect) return kDirectTag;
    final ExitPool? pool = _finalPool;
    // An empty final pool emits no outbound at all (no empty
    // selector placeholder); final points at direct only as a
    // syntactic tag while the trailing match-all reject in
    // _route keeps unmatched traffic from ever reaching it.
    if (pool != null && _poolHasOutbound(pool)) {
      return _poolTags[pool.id]!;
    }
    return kDirectTag;
  }

  /// Whether [pool] emits a group outbound: a usable chain, or
  /// at least one member tag (nodes / DIRECT member). Empty and
  /// broken-chain pools emit nothing — route rules fall back /
  /// reject instead of pointing at an empty selector.
  bool _poolHasOutbound(ExitPool pool) =>
      !_poolNotCompiled(profile, pool, chainHopsByNodeId) &&
      // A broken front chain emits no group at all (see
      // _poolOutbounds), so nothing may point at its tag. A
      // REJECT pin rejects before the group is consulted and
      // keeps its ordinary group.
      (_poolRejects(pool) || _poolFrontValid(pool)) &&
      !_frontPinBypass(pool) &&
      (_chainTags(pool).isNotEmpty || _memberTags(pool).isNotEmpty);

  /// A manual pin the front chain cannot honour: DIRECT under
  /// a concrete hop would bypass the chain, and a WireGuard
  /// pin cannot clone through a front that is not all-none.
  /// Either makes the pool fail closed instead of silently
  /// switching the pin to another member.
  bool _frontPinBypass(ExitPool pool) {
    if (pool.isChain || pool.selectorType != SelectorType.manual) {
      return false;
    }
    if (pool.selectedNodeId == kDirectMemberId) {
      return pool.frontChainHasConcrete;
    }
    final ProxyNode? pin = _keptNodeById(pool.selectedNodeId);
    return pin != null &&
        pin.protocol == ProxyProtocol.wireguard &&
        pool.frontChainEnabled &&
        !pool.frontChainAllNone &&
        _poolMembers(pool).any((ProxyNode n) => n.id == pin.id);
  }

  // -- pools ----------------------------------------------------------------

  List<ProxyNode> _poolMembers(ExitPool pool) {
    final excluded = pool.excludedNodeIds.toSet();
    final members = <ProxyNode>[];
    final seen = <ProxyNode>{};
    void add(ProxyNode node) {
      if (!excluded.contains(node.id) && seen.add(node)) members.add(node);
    }

    // Explicit members first, in pool order: a Clash select
    // group's first member is its default, and url-test /
    // fallback order is meaningful. Dynamic membership
    // (region / include-all) appends afterwards in node order.
    final Map<String, List<ProxyNode>> byId = <String, List<ProxyNode>>{};
    for (final ProxyNode node in nodes) {
      byId.putIfAbsent(node.id, () => <ProxyNode>[]).add(node);
    }
    for (final String id in pool.nodeIds) {
      for (final ProxyNode node in byId[id] ?? const <ProxyNode>[]) {
        add(node);
      }
    }
    if (pool.hasDynamicMembership) {
      for (final ProxyNode node in nodes) {
        if (poolDynamicMatches(pool, node)) add(node);
      }
    }
    return members;
  }

  /// Member outbound tags of [pool], including the DIRECT member
  /// when the pool offers one (Clash select groups). REJECT has
  /// no outbound; it is honoured in [_applyAction] instead.
  /// Chain pools have no selectable members: their mirrored
  /// [ExitPool.nodeIds] are hops, and grouping them as ordinary
  /// members would bypass the chain.
  List<String> _memberTags(ExitPool pool) => pool.isChain
      ? const <String>[]
      : <String>[
          // Under a front chain the group holds member clones
          // (built in _poolOutbounds); this list then only
          // answers "is there a cloneable member", so
          // WireGuard members a front would drop and a DIRECT
          // member a concrete hop would bypass do not count.
          for (final ProxyNode n in _frontValidator.frontCloneMembers(pool))
            _nodeTags[n]!,
          if (pool.includeDirect && !pool.frontChainHasConcrete) kDirectTag,
        ];

  /// A pool can carry traffic (or deliberately reject it) when it
  /// has members, a DIRECT member, a fully usable chain, or is
  /// pinned to its REJECT member. An unpinned REJECT member alone
  /// is not an exit: the pool is empty and fails closed. A chain
  /// with any invalid hop is unusable as a whole — it never
  /// degrades to its remaining hops or mirrored members.
  bool _poolUsable(ExitPool pool) {
    if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) return false;
    // A REJECT pin rejects whatever the front chain says:
    // traffic never dials, so there is no front to bypass.
    if (_poolRejects(pool)) return true;
    // An invalid front hop fails the whole pool closed: no
    // member dials bare around the configured front.
    if (!_poolFrontValid(pool) || _frontPinBypass(pool)) return false;
    if (pool.isChain) return _frontValidator.chainPoolValid(pool);
    // A manual DIRECT pin whose DIRECT member was removed must
    // not degrade to the first proxy member.
    if (pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId &&
        !pool.includeDirect) {
      return false;
    }
    return _frontValidator.frontCloneMembers(pool).isNotEmpty ||
        (pool.includeDirect && !pool.frontChainHasConcrete);
  }

  /// True when [pool]'s group is manual pinned to its REJECT
  /// member: the final exit and every rule bound to the pool
  /// reject (a direct single-node pin on a rule is the one
  /// exception, honoured before this in [_applyAction]).
  bool _poolRejects(ExitPool? pool) =>
      pool != null &&
      !pool.isChain &&
      pool.selectorType == SelectorType.manual &&
      pool.selectedNodeId == kRejectMemberId;

  List<Map<String, dynamic>> _poolOutbounds() {
    // Exactly one selector/urltest outbound per pool: a rule's
    // dedicated pool serves that rule alone, a template pool
    // the final exit / fallback / hop uses. Tags are claimed in
    // _assignTags (pools before nodes), so group tags are
    // globally unique including the final pool. An empty /
    // broken-chain pool emits NO outbound: no empty selector,
    // no placeholder pointing at direct — route rules fall
    // back or reject (see _applyAction / _finalRejects) and
    // validation warns empty_exit_pool.
    return profile.pools.expand((pool) sync* {
      if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) return;
      // A broken front chain (or a pin it cannot honour) emits
      // no group at all: route rules fall back / reject
      // instead of dialing members around the front. A REJECT
      // pin never dials and keeps its ordinary group below.
      if (!_poolRejects(pool) &&
          (!_poolFrontValid(pool) || _frontPinBypass(pool))) {
        return;
      }
      // Proxy chain with a pool hop: front stages + chain hops
      // build as one concatenated stage list and the pool is a
      // selector pinned to the last stage (the exit). Any
      // invalid hop fails the whole chain closed.
      if (pool.isChain && pool.chainHopPoolIds.isNotEmpty) {
        if (!_frontValidator.chainPoolValid(pool)) return;
        final ({String? tag, int inheritLayers})? stages = _buildChainStages(
          <ChainHop>[...pool.frontChainHops, ...pool.chainHops],
          tagPrefix: '${pool.name}链路',
          baseTag: null,
          visitedPoolIds: <String>{pool.id},
          strict: true,
        );
        if (stages == null || stages.tag == null) return;
        yield <String, dynamic>{
          'type': 'selector',
          'tag': _poolTags[pool.id]!,
          'outbounds': <String>[stages.tag!],
          'default': stages.tag!,
          'interrupt_exist_connections': options.interruptExistConnections,
        };
        return;
      }
      // Proxy chain: the pool is a selector pinned to the last
      // hop's clone (the exit); earlier hops exist only as the
      // detour path of that clone (see _chainOutbounds). The
      // pool's selectorType does not apply to a chain.
      final List<String> chainTags = _chainTags(pool);
      if (chainTags.isNotEmpty) {
        yield <String, dynamic>{
          'type': 'selector',
          'tag': _poolTags[pool.id]!,
          'outbounds': <String>[chainTags.last],
          'default': chainTags.last,
          'interrupt_exist_connections': options.interruptExistConnections,
        };
        return;
      }
      if (pool.isChain) return; // broken chain: no outbound

      final String tag = _poolTags[pool.id]!;
      final selector = pool.selectorType;
      // Front chain: the group holds member clones dialing
      // through the front stages, keeping the pool's mode and
      // manual pin (urltest probes the clones, so it measures
      // the whole fronted path). Without a front the group
      // holds the member outbounds themselves, as before. A
      // REJECT pin keeps the ordinary group: it never dials.
      final List<String> memberTags;
      String? pinnedCloneTag;
      if (pool.frontChainEnabled && !_poolRejects(pool)) {
        final List<ProxyNode> members = _frontValidator.frontCloneMembers(pool);
        final ({String? tag, int inheritLayers})? stages = _buildChainStages(
          pool.frontChainHops,
          tagPrefix: '${pool.name}前置',
          baseTag: null,
          visitedPoolIds: <String>{pool.id},
          strict: true,
        );
        if (stages == null) return; // validity said otherwise; fail closed
        final List<String> cloneTags = <String>[];
        for (int i = 0; i < members.length; i++) {
          final ProxyNode member = members[i];
          if (member.protocol == ProxyProtocol.wireguard) {
            // All-none front only (see frontCloneMembers): no
            // clone, the endpoint tag itself joins the group.
            cloneTags.add(_nodeTags[member]!);
            continue;
          }
          final String cloneTag =
              _claimTag('$tag·${member.name}', '$tag·${i + 1}');
          cloneTags.add(cloneTag);
          if (member.id == pool.selectedNodeId) pinnedCloneTag = cloneTag;
          yield _buildNodeOutbound(
            member,
            cloneTag,
            frontTag: _detourFor(
              member,
              stages.tag,
              stages.inheritLayers,
              const <String>{},
              visitedPoolIds: <String>{pool.id},
            ),
          );
        }
        memberTags = <String>[
          ...cloneTags,
          // A DIRECT member under a concrete hop would bypass
          // the chain; it joins only soft (none/inherit) fronts.
          if (pool.includeDirect && !pool.frontChainHasConcrete) kDirectTag,
        ];
      } else {
        memberTags = _memberTags(pool);
      }
      if (memberTags.isEmpty) return; // empty pool: no outbound

      switch (selector) {
        case SelectorType.manual:
          final selected = pool.selectedNodeId;
          final defaultTag = selected == kDirectMemberId &&
                  memberTags.contains(kDirectTag)
              ? kDirectTag
              : pinnedCloneTag ??
                  ((selected != null && memberTags.contains(_tagOfId(selected)))
                      ? _tagOfId(selected)!
                      : memberTags.first);
          yield <String, dynamic>{
            'type': 'selector',
            'tag': tag,
            'outbounds': memberTags,
            'default': defaultTag,
            'interrupt_exist_connections': options.interruptExistConnections,
          };
        case SelectorType.auto:
        case SelectorType.smart:
        case SelectorType.failover:
        case SelectorType.loadBalance:
          // Per-mode tuning (auto/smart/failover/load-balance
          // interval + tolerance; probe URL = pool's own, else
          // global) lives in _urltestParams. sing-box has no
          // ordered-failover or load-balancing outbound; urltest
          // is the approximation.
          yield _poolUrltest(tag, memberTags, pool, selector);
      }
    }).toList();
  }

  /// Effective urltest parameters for [pool] under [selector]:
  /// each mode reads its own global interval/tolerance from
  /// [CompileOptions] (auto / smart / failover with tolerance 0
  /// / load-balance — no per-pool interval/tolerance override),
  /// while the probe URL is the pool's own valid
  /// [ExitPool.urltestUrl] when set, else the global
  /// [CompileOptions.effectiveProbeUrl] (invalid values fall
  /// back, ultimately to [kDefaultProbeUrl]).
  ({String url, String interval, int tolerance}) _urltestParams(
    SelectorType selector,
    ExitPool pool,
  ) {
    final (String interval, int tolerance) = switch (selector) {
      SelectorType.smart => (
          options._smartUrltestInterval,
          options._smartUrltestTolerance
        ),
      SelectorType.failover => (options._failoverInterval, 0),
      SelectorType.loadBalance => (
          options._loadBalanceInterval,
          options._loadBalanceTolerance
        ),
      _ => (options._urltestInterval, options._urltestTolerance),
    };
    return (
      url: options.effectiveProbeUrlForPool(pool),
      interval: interval,
      tolerance: tolerance,
    );
  }

  /// idle_timeout for a urltest [interval] string (`15m`,
  /// `7m30s`, `2h`...): at least 30m, never below the interval.
  static String _idleTimeoutFor(String interval) {
    int seconds = 0;
    for (final RegExpMatch m in RegExp(r'(\d+)(h|m|s)').allMatches(interval)) {
      final int v = int.parse(m.group(1)!);
      seconds += switch (m.group(2)) { 'h' => v * 3600, 'm' => v * 60, _ => v };
    }
    return _formatUrltestInterval(seconds < 1800 ? 1800 : seconds);
  }

  static String _formatUrltestInterval(int seconds) {
    final int h = seconds ~/ 3600;
    final int m = (seconds % 3600) ~/ 60;
    final int sec = seconds % 60;
    return <String>[
      if (h > 0) '${h}h',
      if (m > 0) '${m}m',
      if (sec > 0 || (h == 0 && m == 0)) '${sec}s',
    ].join();
  }

  Map<String, dynamic> _urltest(
    String tag,
    List<String> memberTags, {
    required String interval,
    required int tolerance,
    String url = kDefaultProbeUrl,
  }) {
    return <String, dynamic>{
      'type': 'urltest',
      'tag': tag,
      'outbounds': memberTags,
      'url': url,
      'interval': interval,
      'tolerance': tolerance,
      // sing-box requires interval <= idle_timeout: a 60m auto
      // interval must not compile into a config the kernel
      // rejects.
      'idle_timeout': _idleTimeoutFor(interval),
      'interrupt_exist_connections': options.interruptExistConnections,
    };
  }

  /// Urltest outbound for [pool] under [selector]: the mode's
  /// global interval/tolerance, and the pool's own probe URL
  /// when set (else the global one). Policy and chain clones
  /// route through here too, so they inherit the pool's URL.
  Map<String, dynamic> _poolUrltest(
    String tag,
    List<String> memberTags,
    ExitPool pool,
    SelectorType selector,
  ) {
    final ({String url, String interval, int tolerance}) params =
        _urltestParams(selector, pool);
    return _urltest(tag, memberTags,
        interval: params.interval,
        tolerance: params.tolerance,
        url: params.url);
  }

  // -- proxy chains -----------------------------------------------------------

  /// Hops of a chain pool, in order, only when every configured
  /// hop is usable: a duplicate, unknown id, isolated node or
  /// WireGuard hop (an endpoint cannot take a detour chain)
  /// breaks the whole chain and this returns empty, so the pool
  /// fails closed through the fallback path instead of silently
  /// skipping the hop or degrading to an ordinary pool.
  /// Membership filters ([ExitPool.excludedNodeIds] etc.) do not
  /// apply: the hop list is explicit, and by convention
  /// [ExitPool.nodeIds] mirrors it.
  List<ProxyNode> _chainHops(ExitPool pool) {
    return _chainHopsCache.putIfAbsent(pool.id, () {
      final Map<String, ProxyNode> byId = <String, ProxyNode>{
        for (final ProxyNode node in nodes) node.id: node,
      };
      final Set<String> seen = <String>{};
      final List<ProxyNode> hops = <ProxyNode>[];
      for (final String id in pool.chainNodeIds) {
        final ProxyNode? node = byId[id];
        if (!seen.add(id) ||
            node == null ||
            node.protocol == ProxyProtocol.wireguard) {
          _warn(
            !seen.contains(id) ||
                    pool.chainNodeIds.where((e) => e == id).length > 1
                ? 'chain_hop_duplicate'
                : node == null
                    ? 'chain_hop_missing'
                    : 'chain_hop_wireguard',
            '代理链「${pool.name}」有重复、不存在或为 WireGuard 的跳板，'
            '整条链不可用（不会跳过该跳或退化为普通池）',
            pool.id,
          );
          return const <ProxyNode>[];
        }
        hops.add(node);
      }
      return hops;
    });
  }

  /// Cloned outbound tags for a chain pool's hops:
  /// `<poolTag>链路1..N`, claimed unique against pool / node tags.
  List<String> _chainTags(ExitPool pool) {
    return _chainTagsCache.putIfAbsent(pool.id, () {
      final String poolTag = _poolTags[pool.id]!;
      final int hopCount = _chainHops(pool).length;
      return <String>[
        for (int i = 0; i < hopCount; i++)
          _claimTag('$poolTag链路${i + 1}', '$poolTag链路${i + 1}'),
      ];
    });
  }

  /// One cloned outbound per chain hop across all pools. Hop i
  /// (i > 0) detours through hop i-1's clone; the first hop
  /// detours through the pool's front chain stages when one is
  /// configured, else dials direct. Clones otherwise never
  /// inherit the global per-node detours ([detourByNodeId]):
  /// those describe the node's own outbound, and inheriting
  /// them here could cycle back into the chain (a front tail
  /// inherit is the explicit exception).
  List<Map<String, dynamic>> _chainOutbounds() {
    final List<Map<String, dynamic>> outbounds = <Map<String, dynamic>>[];
    for (final ExitPool pool in profile.pools) {
      if (_poolNotCompiled(profile, pool, chainHopsByNodeId)) continue;
      // Pool-hop chains build their stages in _poolOutbounds.
      if (pool.chainHopPoolIds.isNotEmpty) continue;
      // A broken front chain closes the whole pool: no hop
      // clones at all, so nothing can dial the chain bare.
      if (!_poolFrontValid(pool)) continue;
      final List<ProxyNode> hops = _chainHops(pool);
      if (hops.isEmpty) continue;
      final List<String> tags = _chainTags(pool);
      // The pool's front chain dials before the chain itself:
      // the first hop clone detours through the front stages
      // (a tail inherit inserts the first hop's own front),
      // later hops keep detouring through the previous clone.
      String? firstFrontTag;
      if (pool.frontChainEnabled) {
        final ({String? tag, int inheritLayers})? stages = _buildChainStages(
          pool.frontChainHops,
          tagPrefix: '${pool.name}前置',
          baseTag: null,
          visitedPoolIds: <String>{pool.id},
          strict: true,
        );
        if (stages == null) continue;
        firstFrontTag = _detourFor(
          hops.first,
          stages.tag,
          stages.inheritLayers,
          const <String>{},
          visitedPoolIds: <String>{pool.id},
        );
      }
      for (int i = 0; i < hops.length; i++) {
        outbounds.add(_buildNodeOutbound(
          hops[i],
          tags[i],
          frontTag: i > 0 ? tags[i - 1] : firstFrontTag,
        ));
      }
    }
    return outbounds;
  }

  /// Chain stages （链式多跳）: hops compile to cloned stage
  /// outbounds in dial order 本机 → 跳1 → 跳2 → … → 出口. Each
  /// concrete hop dials through the previous stage; the first
  /// concrete hop dials as itself (node/pool own outbound, own
  /// fronts included — legacy one-hop behaviour). Later hops
  /// clone with detour = previous stage, so their own fronts do
  /// not stack; an inherit hop before a stage inserts that
  /// stage members' own fronts as an extra layer, a none hop
  /// adds nothing. Exit members clone under `<policy>二跳` (or
  /// `<policy>出口` for an all-none chain, detour-free).
  final Map<String, String> _policyChainTags = <String, String>{};

  /// Stage clones/groups built by [_buildChainStages] while
  /// emitting policy/node outbounds; spread into the config
  /// after node outbounds (see compile()).
  final List<Map<String, dynamic>> _extraChainOutbounds =
      <Map<String, dynamic>>[];

  /// Members a chain exit clones: a chain pool's hops when the
  /// exit pool is itself a proxy chain (the chain then dials
  /// the first hop, later hops keep detouring through the
  /// previous clone), else the pool members. WireGuard members
  /// cannot take a detour, so concrete/inherit hops drop them;
  /// an all-none chain keeps them (no front to suppress) and
  /// references their endpoint tag directly.
  List<ProxyNode> _frontMembers(FlowPolicy policy, ExitPool pool) {
    // A broken pool front closes the exit: no members clone
    // around it under the rule chain either.
    if (!_poolFrontValid(pool)) return const <ProxyNode>[];
    final List<ProxyNode> hops = _chainHops(pool);
    if (hops.isNotEmpty) return hops;
    if (pool.isChain) return const <ProxyNode>[];
    final List<ProxyNode> members = _frontValidator.frontCloneMembers(pool);
    if (policy.chainAllNone) return members;
    return members.where((n) => n.protocol != ProxyProtocol.wireguard).toList();
  }

  /// A pool can be a hop when it has a real dial path in this
  /// visiting context (see [_FrontValidator.poolCanFront]):
  /// usable chain hops, a non-WireGuard member clone, or —
  /// first hop only, no concrete front of its own — a DIRECT
  /// member. Empty, REJECT-pinned, WireGuard-only and
  /// broken-front pools cannot.
  bool _poolCanFront(
    ExitPool chain, {
    Set<String> visitingNodes = const <String>{},
    Set<String> visitingPools = const <String>{},
    bool laterHop = false,
    bool memberOwnFrontsApply = true,
  }) =>
      _poolUsable(chain) &&
      !_poolRejects(chain) &&
      _frontValidator.poolCanFront(
        chain,
        visitingNodes: visitingNodes,
        visitingPools: visitingPools,
        laterHop: laterHop,
        memberOwnFrontsApply: memberOwnFrontsApply,
      );

  ProxyNode? _keptNodeById(String? id) =>
      nodes.where((ProxyNode n) => n.id == id).firstOrNull;

  /// Detour tag for [member] dialing through [prevTag] with
  /// [inheritLayers] inherit hops pending before it: each layer
  /// inserts the member's own front path (its stored upstream
  /// chain, else its legacy single detour) built on [prevTag].
  /// No own front = the layer adds nothing. [visited] breaks
  /// own-front cycles (A's chain through B, B's through A):
  /// the cyclic layer is dropped with a warning instead of
  /// emitting a detour loop the kernel would reject.
  String? _detourFor(
    ProxyNode member,
    String? prevTag,
    int inheritLayers,
    Set<String> visited, {
    bool useChainOverride = true,
    Set<String> visitedPoolIds = const <String>{},
  }) {
    if (inheritLayers <= 0) return prevTag;
    final List<ChainHop> ownHops =
        useChainOverride && (chainHopsByNodeId[member.id]?.isNotEmpty ?? false)
            ? chainHopsByNodeId[member.id]!
            : legacyChainHops(chainNodeId: detourByNodeId[member.id]);
    if (ownHops.isEmpty) return prevTag;
    if (visited.contains(member.id)) {
      _warn('chain_front_cycle', '节点「${member.name}」的前置链路存在环路，该节点已隔离（不会绕过前置直连）',
          member.id);
      return prevTag;
    }
    final ({String? tag, int inheritLayers})? result = _buildChainStages(
      ownHops,
      tagPrefix: '${member.name}自带',
      baseTag: prevTag,
      initialInheritLayers: inheritLayers - 1,
      visited: <String>{...visited, member.id},
      visitedPoolIds: visitedPoolIds,
      strict: false,
    );
    if (result == null) return prevTag;
    if (result.inheritLayers > 0) {
      // The own chain itself ends in inherit hops: resolve them
      // against the member's legacy front, visited-guarded.
      return _detourFor(
        member,
        result.tag,
        result.inheritLayers,
        <String>{...visited, member.id},
        useChainOverride: false,
        visitedPoolIds: visitedPoolIds,
      );
    }
    return result.tag;
  }

  /// Builds the concrete stages of [hops] on top of [baseTag]
  /// (null = dial direct), returning the last stage tag plus
  /// inherit layers still pending for the following stage.
  /// [strict] (policy / pool front chains) fails the whole
  /// chain on an invalid hop so traffic rejects; non-strict
  /// (a node's own front inserted by an inherit layer) skips
  /// the invalid hop with a warning — selection isolates such
  /// nodes, so that path is defensive only. Duplicate
  /// node/pool hops and hops already in [visited] /
  /// [visitedPoolIds] (the dial path so far, including an exit
  /// pool whose front these hops are) are cycle attempts. A
  /// pool hop's own front chain stacks between the previous
  /// stage and its member clones, never bypassed.
  ({String? tag, int inheritLayers})? _buildChainStages(
    List<ChainHop> hops, {
    required String tagPrefix,
    required String? baseTag,
    int initialInheritLayers = 0,
    Set<String> visited = const <String>{},
    Set<String> visitedPoolIds = const <String>{},
    String? exitPoolId,
    required bool strict,
  }) {
    String? prevTag = baseTag;
    int inheritLayers = initialInheritLayers;
    bool firstConcrete = baseTag == null;
    final Set<String> usedNodes = <String>{};
    final Set<String> usedPools = <String>{};
    for (int i = 0; i < hops.length; i++) {
      final ChainHop hop = hops[i];
      switch (hop.mode) {
        case ChainFrontMode.none:
          continue;
        case ChainFrontMode.inherit:
          inheritLayers++;
        case ChainFrontMode.node:
          final ProxyNode? front = _keptNodeById(hop.nodeId);
          final bool invalid = front == null ||
              front.protocol == ProxyProtocol.wireguard ||
              visited.contains(hop.nodeId) ||
              !usedNodes.add(hop.nodeId!);
          if (invalid) {
            if (strict) return null;
            _warn(
                'chain_hop_invalid',
                '链式第 ${i + 1} 跳的前置节点不存在、为 WireGuard 或成环，该节点已隔离（不会跳过该跳直连）',
                hop.nodeId);
            continue;
          }
          if (firstConcrete && inheritLayers == 0) {
            // Dial as itself: own outbound, own front included.
            prevTag = _nodeTags[front];
          } else {
            final String cloneTag = _claimTag(
                '$tagPrefix跳${i + 1}·${front.name}', '$tagPrefix跳${i + 1}');
            _extraChainOutbounds.add(_buildNodeOutbound(
              front,
              cloneTag,
              frontTag: _detourFor(
                front,
                prevTag,
                inheritLayers,
                // Earlier hops only: _detourFor adds the member
                // itself when resolving its own front.
                <String>{
                  ...visited,
                  ...usedNodes.where((String id) => id != front.id),
                },
                visitedPoolIds: <String>{
                  ...visitedPoolIds,
                  ...usedPools,
                  if (exitPoolId != null) exitPoolId,
                },
              ),
            ));
            prevTag = cloneTag;
          }
          inheritLayers = 0;
          firstConcrete = false;
        case ChainFrontMode.pool:
          final ExitPool? chain = profile.poolById(hop.poolId);
          final Set<String> pathPools = <String>{
            ...visitedPoolIds,
            ...usedPools,
            if (exitPoolId != null) exitPoolId,
          };
          final bool invalid = chain == null ||
              hop.poolId == exitPoolId ||
              visitedPoolIds.contains(hop.poolId) ||
              !_poolCanFront(
                chain,
                visitingNodes: <String>{...visited, ...usedNodes},
                visitingPools: pathPools,
                laterHop: !firstConcrete || inheritLayers > 0,
                memberOwnFrontsApply: firstConcrete || inheritLayers > 0,
              ) ||
              !usedPools.add(hop.poolId!);
          if (invalid) {
            if (strict) return null;
            _warn(
                'chain_hop_invalid',
                '链式第 ${i + 1} 跳的前置池不存在、为空、与出口相同或成环，该节点已隔离（不会跳过该跳直连）',
                hop.poolId);
            continue;
          }
          if (firstConcrete && inheritLayers == 0) {
            // The pool's own group, whose member clones already
            // dial through its front chain.
            prevTag = _poolTags[chain.id];
          } else {
            final String groupTag = _claimTag(
                '$tagPrefix跳${i + 1}·${chain.name}', '$tagPrefix跳${i + 1}');
            // The hop pool's front chain stacks on the previous
            // stage: 本机 → … → 前一跳 → 该池前置 → 该池成员.
            // Outer hops already used are on the visiting path,
            // so a front hop repeating one is a cycle, and the
            // pending inherit layers insert the front stage's
            // own front exactly as in one concatenated chain.
            final ({String? tag, int inheritLayers})? frontStages =
                _buildChainStages(
              chain.frontChainHops,
              tagPrefix: '$groupTag前置',
              baseTag: prevTag,
              initialInheritLayers: inheritLayers,
              visited: <String>{...visited, ...usedNodes},
              visitedPoolIds: <String>{...pathPools, chain.id},
              strict: strict,
            );
            if (frontStages == null) {
              if (strict) return null;
              _warn('chain_hop_invalid',
                  '链式第 ${i + 1} 跳的前置池链式前置失效，该节点已隔离（不会跳过该跳直连）', hop.poolId);
              continue;
            }
            if (chain.isChain && chain.chainHopPoolIds.isNotEmpty) {
              // The hop pool is itself a proxy chain with pool
              // hops: its hops build as stages on the previous
              // stage, pinned as this hop's group.
              final ({String? tag, int inheritLayers})? subStages =
                  _buildChainStages(
                chain.chainHops,
                tagPrefix: groupTag,
                baseTag: frontStages.tag,
                initialInheritLayers: frontStages.inheritLayers,
                visited: <String>{...visited, ...usedNodes},
                visitedPoolIds: <String>{...pathPools, chain.id},
                strict: strict,
              );
              if (subStages == null || subStages.tag == null) {
                if (strict) return null;
                continue;
              }
              _extraChainOutbounds.add(<String, dynamic>{
                'type': 'selector',
                'tag': groupTag,
                'outbounds': <String>[subStages.tag!],
                'default': subStages.tag!,
                'interrupt_exist_connections':
                    options.interruptExistConnections,
              });
              prevTag = groupTag;
              inheritLayers = 0;
              firstConcrete = false;
              continue;
            }
            final List<ProxyNode> chainHops = _chainHops(chain);
            final bool chainPool = chainHops.isNotEmpty;
            final List<ProxyNode> members = chainPool
                ? chainHops
                : _frontValidator
                    .frontCloneMembers(chain)
                    .where((n) => n.protocol != ProxyProtocol.wireguard)
                    .toList();
            final List<String> cloneTags = <String>[];
            for (int m = 0; m < members.length; m++) {
              final ProxyNode member = members[m];
              final String cloneTag =
                  _claimTag('$groupTag·${member.name}', '$groupTag·${m + 1}');
              cloneTags.add(cloneTag);
              _extraChainOutbounds.add(_buildNodeOutbound(
                member,
                cloneTag,
                // Chain pool: only its first hop dials through
                // the front stages; later hops keep the chain.
                frontTag: chainPool && m > 0
                    ? cloneTags[m - 1]
                    : _detourFor(
                        member,
                        frontStages.tag,
                        frontStages.inheritLayers,
                        <String>{...visited, ...usedNodes},
                        visitedPoolIds: <String>{...pathPools, chain.id},
                      ),
              ));
            }
            // No DIRECT member in a clone group: it would
            // bypass every previous stage (and the pool's own
            // front). A direct-only pool fronts only as the
            // first hop, through its own group above.
            final List<String> groupTags = cloneTags;
            if (chainPool) {
              _extraChainOutbounds.add(<String, dynamic>{
                'type': 'selector',
                'tag': groupTag,
                'outbounds': <String>[cloneTags.last],
                'default': cloneTags.last,
                'interrupt_exist_connections':
                    options.interruptExistConnections,
              });
            } else if (chain.selectorType == SelectorType.manual) {
              final int selectedIndex =
                  members.indexWhere((n) => n.id == chain.selectedNodeId);
              _extraChainOutbounds.add(<String, dynamic>{
                'type': 'selector',
                'tag': groupTag,
                'outbounds': groupTags,
                'default': chain.selectedNodeId == kDirectMemberId &&
                        groupTags.contains(kDirectTag)
                    ? kDirectTag
                    : selectedIndex >= 0
                        ? cloneTags[selectedIndex]
                        : groupTags.first,
                'interrupt_exist_connections':
                    options.interruptExistConnections,
              });
            } else {
              // The hop pool keeps its own selector mode
              // （自动/智能/故障转移/负载均衡 urltest over clones
              // dialing through the previous stage).
              _extraChainOutbounds.add(
                  _poolUrltest(groupTag, groupTags, chain, chain.selectorType));
            }
            prevTag = groupTag;
          }
          inheritLayers = 0;
          firstConcrete = false;
      }
    }
    return (tag: prevTag, inheritLayers: inheritLayers);
  }

  /// Whether a policy chain can compile: the rule hops and
  /// the exit pool's front hops as one concatenated chain
  /// (本机 → 规则跳 → 池前置跳 → 出口成员） all resolve with
  /// no duplicates / collisions / cycles, and the exit has
  /// members to clone. Invalid chains reject (fail closed) —
  /// a broken pool front is never bypassed by the rule chain,
  /// nor the rule chain by the pool front.
  bool _policyChainValid(FlowPolicy policy, ExitPool pool) {
    if (_frontPinBypass(pool)) return false;
    if (pool.isChain && pool.chainHopPoolIds.isNotEmpty) {
      // Rule hops + pool front + the chain's own hops compile
      // as one concatenated stage list.
      return _frontValidator.hopsValid(
            <ChainHop>[
              ...policy.chainHops,
              ...pool.frontChainHops,
              ...pool.chainHops,
            ],
            visitingPools: <String>{pool.id},
          ) !=
          null;
    }
    final int? layers = _frontValidator.hopsValid(
      <ChainHop>[...policy.chainHops, ...pool.frontChainHops],
      visitingPools: <String>{pool.id},
    );
    if (layers == null) return false;
    return _frontMembers(policy, pool).isNotEmpty ||
        (policy.chainAllNone &&
            pool.includeDirect &&
            !pool.frontChainHasConcrete);
  }

  String? _policyChainTag(FlowPolicy policy) {
    if (policy.action.type != FlowActionType.route || !policy.chainEnabled) {
      return null;
    }
    final ExitPool? pool = profile.poolById(policy.poolId);
    if (pool == null || !_policyChainValid(policy, pool)) return null;
    final String suffix = policy.chainAllNone ? '出口' : '二跳';
    return _policyChainTags.putIfAbsent(policy.id,
        () => _claimTag('${policy.name}$suffix', '${policy.id}$suffix'));
  }

  List<Map<String, dynamic>> _policyChainOutbounds() {
    final List<Map<String, dynamic>> outbounds = <Map<String, dynamic>>[];
    for (final FlowPolicy policy in profile.policies) {
      final String? tag = _policyChainTag(policy);
      if (tag == null) continue;
      final ExitPool pool = profile.poolById(policy.poolId)!;
      // Rule hops and the exit pool's front hops build as one
      // concatenated chain, so the fronts stack in dial order
      // and a hop repeated across the two lists is a cycle.
      if (pool.isChain && pool.chainHopPoolIds.isNotEmpty) {
        final ({String? tag, int inheritLayers}) chainStages =
            _buildChainStages(
          <ChainHop>[
            ...policy.chainHops,
            ...pool.frontChainHops,
            ...pool.chainHops,
          ],
          tagPrefix: policy.name,
          baseTag: null,
          exitPoolId: pool.id,
          strict: true,
        )!;
        outbounds.add(<String, dynamic>{
          'type': 'selector',
          'tag': tag,
          'outbounds': <String>[chainStages.tag!],
          'default': chainStages.tag!,
          'interrupt_exist_connections': options.interruptExistConnections,
        });
        continue;
      }
      final ({String? tag, int inheritLayers}) stages = _buildChainStages(
        <ChainHop>[...policy.chainHops, ...pool.frontChainHops],
        tagPrefix: policy.name,
        baseTag: null,
        exitPoolId: pool.id,
        strict: true,
      )!;
      final bool chainExit = _chainHops(pool).isNotEmpty;
      final List<ProxyNode> members = _frontMembers(policy, pool);
      final List<String> cloneTags = <String>[];
      for (int i = 0; i < members.length; i++) {
        final ProxyNode member = members[i];
        if (member.protocol == ProxyProtocol.wireguard) {
          // All-none chain only (see _frontMembers): no clone,
          // the endpoint tag itself joins the group.
          cloneTags.add(_nodeTags[member]!);
          continue;
        }
        final String cloneTag =
            _claimTag('$tag·${member.name}', '$tag·${i + 1}');
        cloneTags.add(cloneTag);
        outbounds.add(_buildNodeOutbound(
          member,
          cloneTag,
          // Chain exit: only the first hop dials through the
          // chain stages; later hops detour through the previous
          // clone, preserving the chain instead of flattening it.
          frontTag: chainExit && i > 0
              ? cloneTags[i - 1]
              : _detourFor(
                  member,
                  stages.tag,
                  stages.inheritLayers,
                  const <String>{},
                  visitedPoolIds: <String>{pool.id},
                ),
        ));
      }
      final List<String> groupTags = <String>[
        ...cloneTags,
        // DIRECT joins only when nothing concrete dials before
        // it: an all-none rule chain and no concrete pool front.
        if (policy.chainAllNone &&
            pool.includeDirect &&
            !pool.frontChainHasConcrete)
          kDirectTag,
      ];
      final bool softHopsOnly = policy.chainHops.every((ChainHop h) =>
          h.mode == ChainFrontMode.none || h.mode == ChainFrontMode.inherit);
      if (chainExit) {
        // Like the chain pool itself: pinned to the last hop.
        outbounds.add(<String, dynamic>{
          'type': 'selector',
          'tag': tag,
          'outbounds': <String>[cloneTags.last],
          'default': cloneTags.last,
          'interrupt_exist_connections': options.interruptExistConnections,
        });
      } else if (softHopsOnly && pool.selectorType != SelectorType.manual) {
        // None/inherit-only chains must not degrade a urltest
        // pool to first-member manual: clones keep the pool's
        // urltest behaviour. (Concrete hops keep the historical
        // selector group.) The exit group mode/pin is the
        // dedicated pool's, never a per-rule selector.
        outbounds.add(_poolUrltest(tag, groupTags, pool, pool.selectorType));
      } else {
        final int selectedIndex = pool.selectorType == SelectorType.manual
            ? members.indexWhere((n) => n.id == pool.selectedNodeId)
            : -1;
        outbounds.add(<String, dynamic>{
          'type': 'selector',
          'tag': tag,
          'outbounds': groupTags,
          'default': pool.selectedNodeId == kDirectMemberId &&
                  groupTags.contains(kDirectTag)
              ? kDirectTag
              : selectedIndex >= 0
                  ? cloneTags[selectedIndex]
                  : groupTags.first,
          'interrupt_exist_connections': options.interruptExistConnections,
        });
      }
    }
    return outbounds;
  }

  // -- node outbounds ---------------------------------------------------------

  Map<String, dynamic> _nodeOutbound(ProxyNode node) {
    final List<ChainHop> hops =
        chainHopsByNodeId[node.id] ?? const <ChainHop>[];
    String? frontTag;
    if (hops.isEmpty) {
      frontTag = _detourTagFor(node);
    } else {
      // Multi-hop upstream override: stages dial in order, the
      // node itself is the exit. Trailing inherit hops resolve
      // against the node's legacy single front.
      // Strict: a broken upstream hop isolates the node in
      // selection, so a null here is only a defensive fallback;
      // never dial the node without its configured front.
      final ({String? tag, int inheritLayers})? built = _buildChainStages(
        hops,
        tagPrefix: '${node.name}上游',
        baseTag: null,
        visited: <String>{node.id},
        strict: true,
      );
      if (built == null) {
        _warn('node_front_broken', '节点「${node.name}」的前置链路失效，已隔离该节点（不会绕过前置直连）',
            node.id);
        // Self-detour: unreachable when selection isolated the
        // node as designed; if a future path reaches here the
        // kernel refuses the config instead of dialing direct
        // around the configured front.
        return _buildNodeOutbound(node, _nodeTags[node]!,
            frontTag: _nodeTags[node]);
      }
      final ({String? tag, int inheritLayers}) stages = built;
      frontTag = _detourFor(
        node,
        stages.tag,
        stages.inheritLayers,
        <String>{node.id},
        useChainOverride: false,
      );
    }
    return _buildNodeOutbound(
      node,
      _nodeTags[node]!,
      frontTag: frontTag,
    );
  }

  /// A node's outbound under an explicit [tag]. [frontTag] is the
  /// outbound this node dials through (global front node, previous
  /// chain hop, policy chain pool). For a ShadowTLS node the
  /// detour lands on a cloned shadowtls companion, never on the
  /// inner outbound itself: `inner -> shadowtls -> front`, so
  /// chaining can no longer silently strip the ShadowTLS layer
  /// by overwriting `detour`.
  Map<String, dynamic> _buildNodeOutbound(
    ProxyNode node,
    String tag, {
    String? frontTag,
  }) {
    final base = <String, dynamic>{
      'type': node.protocol.wireName,
      'tag': tag,
      'server': node.server,
      'server_port': node.port,
    };

    switch (node.protocol) {
      case ProxyProtocol.shadowsocks:
        base['method'] = node.method ?? 'aes-256-gcm';
        base['password'] = node.password ?? '';
        final plugin = node.optionString('plugin');
        if (plugin != null) {
          base['plugin'] = plugin;
          base['plugin_opts'] = node.optionString('pluginOpts') ?? '';
        }
        break;
      case ProxyProtocol.vmess:
        base['uuid'] = node.uuid ?? '';
        base['security'] = node.optionString('security') ?? 'auto';
        base['alter_id'] = node.optionInt('alterId') ?? 0;
        final String? vmessPacketEncoding = _normalizedPacketEncoding(node);
        if (vmessPacketEncoding != null) {
          base['packet_encoding'] = vmessPacketEncoding;
        }
        if (node.optionBool('globalPadding')) {
          base['global_padding'] = true;
        }
        if (node.optionBool('authenticatedLength')) {
          base['authenticated_length'] = true;
        }
        _applyTlsAndTransport(base, node);
        break;
      case ProxyProtocol.vless:
        base['uuid'] = node.uuid ?? '';
        final flow = node.optionString('flow');
        if (flow != null) {
          // xtls-rprx-vision only works over raw TCP + TLS/REALITY.
          // Subscriptions sometimes carry it on ws/grpc nodes
          // (mihomo ignores it there); sing-box would send vision
          // padding over the transport and the server answers
          // HTTP 400, so drop it outside raw TCP.
          final String transport =
              (node.optionString('transportType') ?? 'tcp').toLowerCase();
          final bool rawTcp =
              transport == 'tcp' || transport == 'raw' || transport.isEmpty;
          final bool tlsOn = node.optionBool('tls') ||
              node.optionString('realityPublicKey') != null;
          final String normalizedFlow =
              flow.trim().toLowerCase().replaceAll('-udp443', '');
          if (rawTcp && tlsOn && normalizedFlow == 'xtls-rprx-vision') {
            base['flow'] = normalizedFlow;
          } else {
            _warn(
              'node_flow_dropped',
              '节点「${node.name}」的 flow=$flow 与传输层 $transport 不兼容，已忽略（vision 仅支持 TCP+TLS）',
              node.id,
            );
          }
        }
        final String? packetEncoding = _normalizedPacketEncoding(node);
        if (packetEncoding != null) {
          base['packet_encoding'] = packetEncoding;
        }
        final String? vlessEncryption = node.optionString('vlessEncryption');
        if (vlessEncryption != null && vlessEncryption != 'none') {
          _warn(
            'node_vless_encryption_unsupported',
            '节点「${node.name}」要求 VLESS encryption，sing-box 内核不支持，该节点大概率无法连接，请换节点或换订阅格式',
            node.id,
          );
        }
        _applyTlsAndTransport(base, node);
        break;
      case ProxyProtocol.trojan:
        base['password'] = node.password ?? '';
        // Trojan is TLS by definition.
        _applyTlsAndTransport(base, node, forceTls: true);
        break;
      case ProxyProtocol.hysteria2:
        base['password'] = node.password ?? '';
        final up = node.optionInt('upMbps');
        final down = node.optionInt('downMbps');
        if (up != null) base['up_mbps'] = up;
        if (down != null) base['down_mbps'] = down;
        final obfsType = node.optionString('obfsType');
        if (obfsType != null) {
          base['obfs'] = <String, dynamic>{
            'type': obfsType,
            'password': node.optionString('obfsPassword') ?? '',
          };
        }
        final serverPorts = node.options['serverPorts'];
        if (serverPorts is List && serverPorts.isNotEmpty) {
          // Sanitise stored values: nodes imported before the
          // port-list fix may carry invalid multi-colon ranges
          // (`443:8443:9443`) that make the kernel refuse to
          // start. Keep only well-formed ranges (a lone port
          // becomes `port:port`); if none survive, omit
          // server_ports so server_port is used instead.
          final List<String> validPorts = <String>[];
          for (final Object? raw in serverPorts) {
            final String entry = raw.toString().trim();
            final RegExpMatch? range =
                RegExp(r'^(\d+):(\d+)$').firstMatch(entry);
            if (range != null) {
              final int start = int.parse(range.group(1)!);
              final int end = int.parse(range.group(2)!);
              if (start >= 1 && end >= start && end <= 65535) {
                validPorts.add('$start:$end');
              }
              continue;
            }
            final int? single = int.tryParse(entry);
            if (single != null && single >= 1 && single <= 65535) {
              validPorts.add('$single:$single');
            }
          }
          if (validPorts.isNotEmpty) {
            base['server_ports'] = validPorts;
            // server_port is ignored by sing-box when server_ports is set.
          }
        }
        // TLS is required for hysteria2.
        base['tls'] = _tls(node, force: true);
        break;
      case ProxyProtocol.tuic:
        base['uuid'] = node.uuid ?? '';
        base['password'] = node.password ?? '';
        base['congestion_control'] =
            node.optionString('congestionControl') ?? 'bbr';
        base['udp_relay_mode'] = node.optionString('udpRelayMode') ?? 'native';
        base['tls'] = _tls(node, force: true, defaultAlpn: const ['h3']);
        break;
      case ProxyProtocol.wireguard:
        // WireGuard is an endpoint since sing-box 1.11 (outbound form
        // removed); see _endpoints(). Filtered out of outbounds above.
        break;
      case ProxyProtocol.socks:
        base['version'] = node.optionString('version') ?? '5';
        final user = node.optionString('username');
        if (user != null) base['username'] = user;
        if (node.password != null) base['password'] = node.password;
        break;
      case ProxyProtocol.http:
        final user = node.optionString('username');
        if (user != null) base['username'] = user;
        if (node.password != null) base['password'] = node.password;
        if (node.optionBool('tls')) base['tls'] = _tls(node, force: true);
        break;
      case ProxyProtocol.hysteria:
        // Hysteria v1: up/down bandwidth are Required upstream;
        // default 100 Mbps when the subscription omits them.
        base['up_mbps'] = node.optionInt('upMbps') ?? 100;
        base['down_mbps'] = node.optionInt('downMbps') ?? 100;
        if (node.password != null && node.password!.isNotEmpty) {
          base['auth_str'] = node.password;
        }
        final obfs = node.optionString('obfsPassword');
        if (obfs != null) base['obfs'] = obfs;
        base['tls'] = _tls(node, force: true);
        break;
      case ProxyProtocol.anytls:
        base['password'] = node.password ?? '';
        // TLS is required upstream (ErrTLSRequired otherwise).
        base['tls'] = _tls(node, force: true);
        break;
      case ProxyProtocol.unknown:
        break; // filtered out in _usableNodes
    }
    _applyDialFields(base, node);
    final String? stTag = _shadowTlsTags[node];
    if (stTag != null) {
      if (frontTag == null) {
        base['detour'] = stTag;
      } else {
        final String cloneTag = _claimTag('$tag·shadowtls', '$tag·shadowtls');
        _extraShadowTlsOutbounds
            .add(_shadowTlsOutbound(node, cloneTag, detour: frontTag));
        base['detour'] = cloneTag;
      }
    } else if (frontTag != null) {
      base['detour'] = frontTag;
    }
    return base;
  }

  /// Shared dial fields + multiplex, per official Dial Fields /
  /// Multiplex docs. AnyTLS is explicitly incompatible with TCP
  /// Fast Open upstream, so it never gets tcp_fast_open.
  /// sing-box only accepts xudp/packetaddr; Xray's `none`,
  /// uppercase or unknown values can make the kernel reject
  /// (or panic on) the whole config.
  String? _normalizedPacketEncoding(ProxyNode node) {
    final String raw =
        (node.optionString('packetEncoding') ?? '').trim().toLowerCase();
    if (raw.isEmpty || raw == 'none') return null;
    if (raw == 'xudp' || raw == 'packetaddr') return raw;
    _warn(
      'node_packet_encoding_dropped',
      '节点「${node.name}」的 packetEncoding=$raw 内核不支持，已忽略',
      node.id,
    );
    return null;
  }

  void _applyDialFields(Map<String, dynamic> base, ProxyNode node) {
    if (options.tcpFastOpen && node.protocol != ProxyProtocol.anytls) {
      base['tcp_fast_open'] = true;
    }
    if (options.udpFragment) base['udp_fragment'] = true;
    if (options.connectTimeoutSeconds > 0) {
      base['connect_timeout'] =
          '${options.connectTimeoutSeconds.clamp(1, 120)}s';
    }
    const muxProtocols = <ProxyProtocol>{
      ProxyProtocol.shadowsocks,
      ProxyProtocol.vmess,
      ProxyProtocol.vless,
      ProxyProtocol.trojan,
    };
    // Node-level smux (from the subscription) wins over the
    // global switch; vision nodes never multiplex.
    final bool nodeMux = node.options['multiplexEnabled'] is bool
        ? node.optionBool('multiplexEnabled')
        : options.multiplexEnabled;
    final bool vision = base['flow'] == 'xtls-rprx-vision';
    if (nodeMux && !vision && muxProtocols.contains(node.protocol)) {
      final String wanted =
          node.optionString('multiplexProtocol') ?? options.multiplexProtocol;
      final String proto =
          const <String>{'smux', 'yamux', 'h2mux'}.contains(wanted)
              ? wanted
              : 'h2mux';
      base['multiplex'] = <String, dynamic>{
        'enabled': true,
        'protocol': proto,
        if (options.brutalUpMbps > 0 || options.brutalDownMbps > 0)
          'brutal': <String, dynamic>{
            'enabled': true,
            'up_mbps': options.brutalUpMbps > 0
                ? options.brutalUpMbps
                : options.brutalDownMbps,
            'down_mbps': options.brutalDownMbps > 0
                ? options.brutalDownMbps
                : options.brutalUpMbps,
          },
      };
    }
    // ShadowTLS detour wiring lives in _buildNodeOutbound, which
    // knows the front outbound and must not lose either layer.
  }

  Map<String, dynamic> _shadowTlsOutbound(
    ProxyNode node,
    String tag, {
    String? detour,
  }) {
    return <String, dynamic>{
      'type': 'shadowtls',
      'tag': tag,
      'server': node.server,
      'server_port': node.port,
      'version': node.optionInt('shadowTlsVersion') ?? 3,
      if ((node.optionString('shadowTlsPassword') ?? '').isNotEmpty)
        'password': node.optionString('shadowTlsPassword'),
      if (detour != null) 'detour': detour,
      'tls': <String, dynamic>{
        'enabled': true,
        'server_name': node.optionString('shadowTlsHost'),
        'utls': <String, dynamic>{
          'enabled': true,
          'fingerprint': node.optionString('fingerprint') ?? 'chrome',
        },
      },
    };
  }

  /// One shared shadowtls outbound per node carrying shadow-tls
  /// plugin options (plain, unchained context). Outbound form per
  /// official docs: server/port of the ShadowTLS server, version,
  /// password, tls.server_name = the handshake (masquerade) host.
  List<Map<String, dynamic>> _shadowTlsOutbounds() {
    return <Map<String, dynamic>>[
      for (final MapEntry<ProxyNode, String> entry in _shadowTlsTags.entries)
        _shadowTlsOutbound(entry.key, entry.value),
    ];
  }

  /// Front-node tag for a chained node, or null when unset, the
  /// front node is unknown/WireGuard, or the chain would cycle
  /// (cycle members after the first hop are dropped so the config
  /// always starts).
  String? _detourTagFor(ProxyNode node) {
    final String? frontId = detourByNodeId[node.id];
    if (frontId == null || frontId == node.id) return null;
    final Set<String> seen = <String>{node.id};
    String? cursor = frontId;
    while (cursor != null) {
      if (!seen.add(cursor)) {
        _warn('detour_cycle', '节点「${node.name}」的前置链路存在环路，该节点已隔离（不会绕过前置直连）',
            node.id);
        return null;
      }
      cursor = detourByNodeId[cursor];
    }
    final ProxyNode? front =
        nodes.where((ProxyNode n) => n.id == frontId).firstOrNull;
    if (front == null || front.protocol == ProxyProtocol.wireguard) {
      _warn('detour_front_missing',
          '节点「${node.name}」的前置节点不存在或为 WireGuard，该节点已隔离（不会绕过前置直连）', node.id);
      return null;
    }
    return _nodeTags[front];
  }

  /// WireGuard nodes as sing-box endpoints (1.11+ format), routable
  /// by the same tag pools reference.
  List<Map<String, dynamic>> _endpoints() {
    return nodes
        .where((n) =>
            n.protocol == ProxyProtocol.wireguard && !n.isTailscaleEndpoint)
        .map((node) {
      final local = node.options['localAddress'];
      final reserved = node.options['reserved'];
      return <String, dynamic>{
        'type': 'wireguard',
        'tag': _nodeTags[node],
        'mtu': node.optionInt('mtu') ?? 1408,
        'address': local is List
            ? local.map((e) => e.toString()).toList()
            : <String>['172.16.0.2/32'],
        'private_key': node.optionString('privateKey') ?? '',
        'peers': <Map<String, dynamic>>[
          <String, dynamic>{
            'address': node.server,
            'port': node.port,
            'public_key': node.optionString('peerPublicKey') ?? '',
            if (node.optionString('preSharedKey') != null)
              'pre_shared_key': node.optionString('preSharedKey'),
            if (reserved is List && reserved.isNotEmpty)
              'reserved':
                  reserved.map((e) => e is num ? e.toInt() : 0).toList(),
          },
        ],
      };
    }).toList();
  }

  void _applyTlsAndTransport(
    Map<String, dynamic> base,
    ProxyNode node, {
    bool forceTls = false,
  }) {
    final tls = _tls(node, force: forceTls);
    if (tls != null) base['tls'] = tls;
    final transport = _transport(node);
    if (transport != null) base['transport'] = transport;
  }

  /// Builds the outbound `tls` object, or null when TLS is off.
  Map<String, dynamic>? _tls(
    ProxyNode node, {
    bool force = false,
    List<String>? defaultAlpn,
  }) {
    final realityKey = node.optionString('realityPublicKey');
    final bool echWanted = node.optionBool('echEnabled') ||
        (node.optionString('echConfig') ?? '').trim().isNotEmpty;
    final enabled =
        force || node.optionBool('tls') || realityKey != null || echWanted;
    if (!enabled) return null;

    // SNI fallback: vmess/vless CDN nodes often carry only the
    // ws/http Host (server is a preferred IP/entry domain);
    // mihomo uses that Host as SNI, and sending the entry host
    // instead gets HTTP 400 from the CDN vhost.
    String? serverName = node.optionString('sni');
    if (serverName == null &&
        (node.protocol == ProxyProtocol.vmess ||
            node.protocol == ProxyProtocol.vless)) {
      final String? host = node.optionString('wsHost') ??
          node.optionString('httpHost') ??
          node.optionString('xhttpHost');
      if (host != null && host.trim().isNotEmpty) {
        serverName = host.split(',').first.trim().split(':').first;
      }
    }
    serverName ??= _isIpLiteral(node.server) ? null : node.server;
    final bool disableSni = node.optionBool('disableSni');
    final tls = <String, dynamic>{
      'enabled': true,
      if (!disableSni && serverName != null && serverName.isNotEmpty)
        'server_name': serverName,
      if (disableSni) 'disable_sni': true,
      // Node-explicit insecure wins; otherwise the global default.
      'insecure': node.options['insecure'] is bool
          ? node.optionBool('insecure')
          : options.tlsSkipVerify,
    };

    final alpn = node.options['alpn'];
    if (alpn is List && alpn.isNotEmpty) {
      tls['alpn'] = _normalizedAlpn(
        node,
        alpn
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toList(),
      );
    } else if (defaultAlpn != null) {
      tls['alpn'] = defaultAlpn;
    } else {
      // No explicit ALPN: uTLS Chrome fingerprint would offer h2
      // and a CDN may negotiate it, breaking ws/httpupgrade
      // (HTTP 400). Pin ALPN to the transport's HTTP version.
      final String transport =
          (node.optionString('transportType') ?? 'tcp').toLowerCase();
      if (transport == 'ws' ||
          transport == 'websocket' ||
          transport == 'httpupgrade') {
        tls['alpn'] = const <String>['http/1.1'];
      } else if (transport == 'grpc' ||
          transport == 'http' ||
          transport == 'h2') {
        tls['alpn'] = const <String>['h2'];
      }
    }

    // uTLS fingerprint: node value, then global default; REALITY
    // requires uTLS, so it falls back to chrome when neither is set.
    String? fingerprint = node.optionString('fingerprint') ??
        (options.tlsFingerprint.trim().isEmpty
            ? (realityKey != null ? 'chrome' : null)
            : options.tlsFingerprint.trim());
    const Set<String> knownFingerprints = <String>{
      'chrome',
      'firefox',
      'edge',
      'safari',
      '360',
      'qq',
      'ios',
      'android',
      'random',
      'randomized',
    };
    if (fingerprint != null &&
        !knownFingerprints.contains(fingerprint.trim().toLowerCase())) {
      fingerprint = realityKey != null ? 'chrome' : null;
    } else if (fingerprint != null) {
      fingerprint = fingerprint.trim().toLowerCase();
    }
    if (fingerprint != null) {
      tls['utls'] = <String, dynamic>{
        'enabled': true,
        'fingerprint': fingerprint,
      };
    }

    // 1.15 form: fragment is a method string
    // (segment/disorder/record); boolean + record_fragment are
    // deprecated. REALITY handshakes are not fragmented.
    if (realityKey == null &&
        const <String>{'segment', 'disorder', 'record'}
            .contains(options.tlsFragment)) {
      tls['fragment'] = options.tlsFragment;
    }
    if (realityKey != null) {
      tls['reality'] = <String, dynamic>{
        'enabled': true,
        'public_key': realityKey,
        'short_id': node.optionString('realityShortId') ?? '',
      };
      // Xray's spiderX probe path has no sing-box equivalent;
      // '/' is the common default and stays silent.
      final String spiderX = (node.optionString('realitySpiderX') ?? '').trim();
      if (spiderX.isNotEmpty && spiderX != '/') {
        _warn(
          'node_reality_spiderx_unsupported',
          '节点「${node.name}」的 REALITY spiderX 探测路径 sing-box 内核不支持，已忽略',
          node.id,
        );
      }
    }
    _applyTlsPinsAndEch(tls, node, isReality: realityKey != null);
    return tls;
  }

  /// Certificate pinning + ECH (sing-box 1.15 TLS fields).
  ///
  /// Pin encoding decides the field: 64-char hex (the form
  /// `openssl -fingerprint` / Clash `fingerprint` uses) is a
  /// whole-certificate SHA-256 -> `certificate_sha256` (base64);
  /// a base64 32-byte value (sing-box
  /// `certificate_public_key_sha256`, Hysteria2 `pinSHA256`) is a
  /// public-key/SPKI pin -> `certificate_public_key_sha256`.
  /// Anything else is dropped with a warning: one malformed pin
  /// would make the kernel reject the whole config.
  void _applyTlsPinsAndEch(
    Map<String, dynamic> tls,
    ProxyNode node, {
    required bool isReality,
  }) {
    final List<String> pins = <String>[
      if ((node.optionString('certPinSha256') ?? '').trim().isNotEmpty)
        node.optionString('certPinSha256')!.trim(),
      if (node.options['certPinSha256List'] is List)
        for (final Object? e in node.options['certPinSha256List'] as List)
          if ('$e'.trim().isNotEmpty) '$e'.trim(),
    ];
    final String? certificate = node.optionString('tlsCertificate');
    if (certificate != null && certificate.trim().isNotEmpty) {
      tls['certificate'] = certificate
          .trim()
          .split('\n')
          .map((String l) => l.trim())
          .where((String l) => l.isNotEmpty)
          .toList();
    }
    if (pins.isNotEmpty) {
      if (isReality) {
        _warn(
          'node_cert_pin_ignored_reality',
          '节点「${node.name}」为 REALITY，证书指纹固定不适用，已忽略',
          node.id,
        );
      } else if (tls.containsKey('certificate')) {
        _warn(
          'node_cert_pin_ignored_certificate',
          '节点「${node.name}」同时带证书与指纹固定，上游二者冲突，已保留证书、忽略指纹',
          node.id,
        );
      } else {
        final List<String> certPins = <String>[];
        final List<String> keyPins = <String>[];
        for (final String pin in pins) {
          final String hex = pin.replaceAll(RegExp(r'[:\s-]'), '');
          if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) {
            final List<int> bytes = <int>[
              for (int i = 0; i < 64; i += 2)
                int.parse(hex.substring(i, i + 2), radix: 16),
            ];
            certPins.add(base64.encode(bytes));
            continue;
          }
          try {
            final List<int> decoded = base64.decode(pin);
            if (decoded.length == 32) {
              keyPins.add(base64.encode(decoded));
              continue;
            }
          } catch (_) {
            // fall through to the invalid-pin warning
          }
          _warn(
            'node_cert_pin_invalid',
            '节点「${node.name}」的证书指纹格式无法识别，已忽略（将按系统信任链校验）',
            node.id,
          );
        }
        if (certPins.isNotEmpty) tls['certificate_sha256'] = certPins;
        if (keyPins.isNotEmpty) {
          tls['certificate_public_key_sha256'] = keyPins;
        }
      }
    }

    final bool echEnabled = node.optionBool('echEnabled');
    final String echConfig = (node.optionString('echConfig') ?? '').trim();
    if (!echEnabled && echConfig.isEmpty) return;
    if (isReality) {
      _warn(
        'node_ech_ignored_reality',
        '节点「${node.name}」为 REALITY，ECH 不适用，已忽略',
        node.id,
      );
      return;
    }
    final Map<String, dynamic> ech = <String, dynamic>{'enabled': true};
    if (echConfig.isNotEmpty) {
      final List<String>? pem = _echConfigPemLines(echConfig);
      if (pem == null) {
        _warn(
          'node_ech_config_invalid',
          '节点「${node.name}」的 ECH 配置无法识别，已忽略 ECH',
          node.id,
        );
        return;
      }
      ech['config'] = pem;
    }
    final String? queryName = node.optionString('echQueryServerName');
    if (queryName != null && queryName.trim().isNotEmpty) {
      ech['query_server_name'] = queryName.trim();
    }
    tls['ech'] = ech;
  }

  /// Normalizes an ECH config to sing-box PEM lines. Accepts a
  /// PEM block as-is, or a bare base64 ECHConfigList (mihomo
  /// `ech-opts.config` form: uint16 length + 0xfe0d version),
  /// which is wrapped in an `ECH CONFIGS` PEM block. Null when
  /// neither shape validates.
  List<String>? _echConfigPemLines(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.contains('BEGIN') && trimmed.toUpperCase().contains('ECH')) {
      return trimmed
          .split('\n')
          .map((String l) => l.trim())
          .where((String l) => l.isNotEmpty)
          .toList();
    }
    try {
      final List<int> bytes =
          base64.decode(trimmed.replaceAll(RegExp(r'\s'), ''));
      if (bytes.length < 4) return null;
      final int declared = (bytes[0] << 8) | bytes[1];
      if (declared != bytes.length - 2) return null;
      if (bytes[2] != 0xfe || bytes[3] != 0x0d) return null;
      final String encoded = base64.encode(bytes);
      return <String>[
        '-----BEGIN ECH CONFIGS-----',
        for (int i = 0; i < encoded.length; i += 64)
          encoded.substring(
              i, i + 64 > encoded.length ? encoded.length : i + 64),
        '-----END ECH CONFIGS-----',
      ];
    } catch (_) {
      return null;
    }
  }

  /// Header map from a node option (`wsHeaders` / `httpHeaders`),
  /// stringified; empty when absent or not a map.
  static Map<String, dynamic> _headersOf(ProxyNode node, String key) {
    final Object? raw = node.options[key];
    if (raw is! Map) return <String, dynamic>{};
    return <String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e in raw.entries)
        if ('${e.key}'.trim().isNotEmpty && '${e.value}'.isNotEmpty)
          '${e.key}': '${e.value}',
    };
  }

  /// ALPN must match the transport: ws/httpupgrade run over
  /// HTTP/1.1, so an `h2` ALPN copied from a Clash subscription
  /// makes the server reject the upgrade with HTTP 400 (mihomo
  /// strips it internally, sing-box does not). grpc/http
  /// transports conversely need `h2`.
  List<String> _normalizedAlpn(ProxyNode node, List<String> alpn) {
    final String transport =
        (node.optionString('transportType') ?? 'tcp').toLowerCase();
    switch (transport) {
      case 'ws':
      case 'websocket':
      case 'httpupgrade':
        final List<String> filtered =
            alpn.where((String e) => e != 'h2' && e != 'h3').toList();
        return filtered.isEmpty ? const <String>['http/1.1'] : filtered;
      case 'grpc':
      case 'http':
      case 'h2':
        return alpn.contains('h2') ? alpn : <String>['h2', ...alpn];
      default:
        return alpn;
    }
  }

  /// Splits Xray-style ws early-data out of a path:
  /// `/ws?ed=2048` -> (`/ws`, 2048). The `ed` query is a
  /// client-side hint, not part of the request path; emitting
  /// it verbatim makes strict servers answer HTTP 400.
  static (String, int?) _splitEarlyData(String rawPath) {
    final int q = rawPath.indexOf('?');
    if (q < 0) return (rawPath.isEmpty ? '/' : rawPath, null);
    final String base = rawPath.substring(0, q);
    final List<String> kept = <String>[];
    int? earlyData;
    for (final String pair in rawPath.substring(q + 1).split('&')) {
      if (pair.isEmpty) continue;
      final int eq = pair.indexOf('=');
      final String key = eq < 0 ? pair : pair.substring(0, eq);
      if (key == 'ed') {
        earlyData = eq < 0 ? null : int.tryParse(pair.substring(eq + 1));
      } else {
        kept.add(pair);
      }
    }
    final String path = base.isEmpty ? '/' : base;
    return (kept.isEmpty ? path : '$path?${kept.join('&')}', earlyData);
  }

  /// Builds the V2Ray `transport` object, or null for plain TCP.
  ///
  /// sing-box 1.15 transports: http / ws / quic / grpc /
  /// httpupgrade. xhttp (Xray splithttp) nodes are excluded
  /// before compile (see [_usableNodes]); unknown preserved
  /// transports have no upstream equivalent: emitting them would
  /// make the kernel reject the whole config, so they compile
  /// without a transport and warn loudly (the node will likely
  /// fail to connect; it never silently becomes direct).
  Map<String, dynamic>? _transport(ProxyNode node) {
    final type = (node.optionString('transportType') ?? 'tcp').toLowerCase();
    switch (type) {
      case 'ws':
      case 'websocket':
        final headers = _headersOf(node, 'wsHeaders');
        final host = node.optionString('wsHost');
        if (host != null &&
            !headers.keys.any((String k) => k.toLowerCase() == 'host')) {
          headers['Host'] = host;
        }
        final (String rawWsPath, int? pathEarlyData) =
            _splitEarlyData(node.optionString('wsPath') ?? '/');
        final String wsPath =
            rawWsPath.startsWith('/') ? rawWsPath : '/$rawWsPath';
        final int? maxEarlyData =
            node.optionInt('wsMaxEarlyData') ?? pathEarlyData;
        final String? earlyDataHeader = node.optionString('wsEarlyDataHeader');
        return <String, dynamic>{
          'type': 'ws',
          'path': wsPath,
          if (headers.isNotEmpty) 'headers': headers,
          if (maxEarlyData != null && maxEarlyData > 0)
            'max_early_data': maxEarlyData,
          if (earlyDataHeader != null && earlyDataHeader.isNotEmpty)
            'early_data_header_name': earlyDataHeader,
        };
      case 'grpc':
        return <String, dynamic>{
          'type': 'grpc',
          'service_name': node.optionString('grpcServiceName') ?? '',
        };
      case 'http':
      case 'h2':
        final Object? hostsRaw = node.options['httpHosts'];
        final List<String> hosts = hostsRaw is List
            ? hostsRaw
                .map((Object? e) => '$e'.trim())
                .where((String e) => e.isNotEmpty)
                .toList()
            : <String>[
                if (node.optionString('httpHost') != null)
                  node.optionString('httpHost')!,
              ];
        final headers = _headersOf(node, 'httpHeaders');
        return <String, dynamic>{
          'type': 'http',
          if (hosts.isNotEmpty) 'host': hosts,
          'path': node.optionString('httpPath') ?? '/',
          if (headers.isNotEmpty) 'headers': headers,
        };
      case 'httpupgrade':
        final headers = _headersOf(node, 'wsHeaders');
        // host field + Host header duplicates get 400 from strict
        // servers; the dedicated host field wins.
        if (node.optionString('wsHost') != null) {
          headers
              .removeWhere((String k, dynamic v) => k.toLowerCase() == 'host');
        }
        return <String, dynamic>{
          'type': 'httpupgrade',
          if (node.optionString('wsHost') != null)
            'host': node.optionString('wsHost'),
          'path': _splitEarlyData(node.optionString('wsPath') ?? '/').$1,
          if (headers.isNotEmpty) 'headers': headers,
        };
      case 'quic':
        return <String, dynamic>{'type': 'quic'};
      case 'xhttp':
      case 'splithttp':
        _warn(
          'node_xhttp_unsupported',
          '节点「${node.name}」使用 xhttp 传输，sing-box 内核不支持，已排除出出口池',
          node.id,
        );
        return null;
      case 'tcp':
      case 'raw':
      case 'none':
      case '':
        return null;
      default:
        _warn(
          'node_transport_unsupported',
          '节点「${node.name}」的传输类型 $type sing-box 内核不支持，已按无传输层编译，该节点大概率无法连接',
          node.id,
        );
        return null;
    }
  }
  // -- DNS --------------------------------------------------------------------

  Map<String, dynamic> _dns() {
    final dns = profile.dns;
    // normalize*: a plain-DNS IP (old presets / hand-edited
    // profile) is not a DoH endpoint; swap in the provider's
    // real DoH host instead of emitting a broken https server.
    final String remoteHost = normalizeDohServerHost(dns.remoteServer);
    final String directHost = normalizeDohServerHost(dns.directServer);
    // sing-box 1.15 refuses to start a DNS server whose address
    // is a domain without an explicit domain_resolver
    // ("missing domain resolver for domain server address") —
    // route.default_domain_resolver does not cover DNS servers.
    // Bootstrap both DoH hostnames through platform local DNS.
    Map<String, dynamic>? dohResolver(String host) => _isIpLiteral(host)
        ? null
        : <String, dynamic>{
            'server': 'dns-local',
            'strategy': _dnsStrategy,
          };
    final servers = <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'https',
        'tag': 'dns-remote',
        'server': remoteHost,
        'path': dns.remotePath,
        if (dohResolver(remoteHost) != null)
          'domain_resolver': dohResolver(remoteHost),
        // Foreign names resolve through the proxy to avoid pollution.
        // No detour when final is direct: sing-box fatals at runtime
        // ("detour to an empty direct outbound makes no sense") even
        // though `sing-box check` accepts it. No detour either when
        // the final pool is empty (it emits no outbound at all):
        // detouring anywhere would resolve foreign names direct
        // (leak); the trailing
        // DNS reject rule below refuses them instead.
        if (!profile.finalDirect && _finalUsable) 'detour': _finalTag,
      },
      <String, dynamic>{
        'type': 'https',
        'tag': 'dns-direct',
        'server': directHost,
        'path': dns.directPath,
        if (dohResolver(directHost) != null)
          'domain_resolver': dohResolver(directHost),
        // No detour: direct is the default, and an explicit detour
        // to the empty direct outbound is a runtime FATAL in
        // sing-box 1.14 (kernel exits immediately on start).
      },
      // Platform local DNS (Android DnsResolver via libbox
      // LocalDNSTransport): bootstrap resolution for outbound
      // server domains. Without it the Go resolver has no
      // /etc/resolv.conf on Android and startup can hang in
      // startOrReloadService before openTun is ever called.
      <String, dynamic>{
        'type': 'local',
        'tag': 'dns-local',
      },
      if (dns.fakeIpEnabled)
        <String, dynamic>{
          'type': 'fakeip',
          'tag': 'dns-fake',
          'inet4_range': dns.fakeIpInet4Range,
          'inet6_range': dns.fakeIpInet6Range,
        },
    ];

    final declaredTags = _declaredRuleSets.map((r) => r.logicalTag).toSet();
    List<String> variantsOf(String logical) => _declaredRuleSets
        .where((r) => r.logicalTag == logical)
        .map((r) => r.tag)
        .toList();
    final rules = <Map<String, dynamic>>[];
    // Private / LAN suffixes always resolve through the platform
    // local resolver: they must never get a FakeIP, be probed
    // against the domestic DoH, or be sent to the proxied remote
    // resolver (a router/NAS name is meaningless there and would
    // leak the LAN naming). First rule, independent of
    // respect-rules and of the final exit, so LAN names still
    // resolve in the fail-closed no-exit state. (.local via the
    // platform resolver is best-effort: Android's DnsResolver is
    // not a full mDNS client, but local is the only resolver that
    // can answer these at all.)
    rules.add(<String, dynamic>{
      'domain_suffix': <String>['local', 'lan', 'home.arpa'],
      'action': 'route',
      'server': 'dns-local',
    });
    // Reverse zones for private / loopback / link-local
    // addresses get the same local treatment: a router's DHCP
    // PTR for a LAN lease is only answerable by the platform
    // resolver, and sending LAN addresses to the domestic or
    // proxied DoH would leak the LAN layout for a name nobody
    // there can resolve. IPv6 unique-local (fc00::/7) is
    // deliberately absent: the default FakeIP v6 range lives
    // inside it, and a synthetic address must not be handed to
    // the system resolver either — ULA PTR falls to the reject
    // below. CGNAT (100.64/10) likewise: carrier/Tailscale
    // reverse names are not the LAN resolver's to answer.
    rules.add(<String, dynamic>{
      'domain_suffix': <String>[
        '10.in-addr.arpa',
        for (int i = 16; i <= 31; i++) '$i.172.in-addr.arpa',
        '168.192.in-addr.arpa',
        '254.169.in-addr.arpa',
        '127.in-addr.arpa',
        // fe80::/10 link-local, nibble-reversed.
        '8.e.f.ip6.arpa',
        '9.e.f.ip6.arpa',
        'a.e.f.ip6.arpa',
        'b.e.f.ip6.arpa',
      ],
      'action': 'route',
      'server': 'dns-local',
    });
    // Every other PTR query is refused in proxy mode. Apps and
    // the system reverse-resolve addresses they already hold
    // (connection peers, scanned hosts) mostly for display;
    // before this rule those queries claimed no FakeIP /
    // fallback slot (both A/AAAA-only) and fell through to
    // dns-remote, so each one rode the exit pool to the foreign
    // DoH — a broken node/DoH then produced a per-address
    // "dns exchange failed for *.in-addr.arpa IN PTR: ...
    // status 400" error flood, and even healthy it spent proxy
    // round-trips on cosmetic names. Routing them to dns-local
    // or dns-direct instead would leak the queried addresses
    // to the ISP / domestic resolver, so refuse: REFUSED is an
    // instant, cacheable "no name" and callers fall back to the
    // address literal. Placed before ads / respect-rules /
    // fallback / FakeIP so no later rule can claim a PTR.
    // no_drop: PTR arrives in bursts, and the default reject
    // turns into silent drop after 50 triggers/30s, which
    // would stall callers on resolver timeouts instead of the
    // fast REFUSED. Direct-final mode keeps normal PTR
    // resolution (nothing is being proxied or hidden there).
    if (!profile.finalDirect) {
      rules.add(<String, dynamic>{
        'query_type': <String>['PTR'],
        'action': 'reject',
        'no_drop': true,
      });
    }
    // geosite-private (LAN / intranet names beyond the suffixes
    // above) gets the same local-resolver treatment, placed
    // before ads-reject, the AAAA guard and every FakeIP /
    // respect-rules rule, and independent of dnsRespectRules.
    // It used to be bundled with geosite-cn into the dns-direct
    // rule below: with respect-rules off, private names fell
    // through to FakeIP / dns-remote (leaking LAN naming and
    // never resolving), and with it on they were probed against
    // the domestic DoH and could be claimed by the ads / AAAA
    // rules first.
    if (declaredTags.contains('geosite-private')) {
      rules.add(<String, dynamic>{
        'rule_set': variantsOf('geosite-private'),
        'action': 'route',
        'server': 'dns-local',
      });
    }
    final directTags = <String>[
      if (declaredTags.contains('geosite-cn')) 'geosite-cn',
    ];

    // Ads: refuse at DNS level too (cheap, stops trackers early).
    final adsTag = _firstDeclared(declaredTags, const [
      'geosite-category-ads-all',
      'geosite-category-ads',
    ]);
    if (adsTag != null) {
      rules.add(<String, dynamic>{
        'rule_set': variantsOf(adsTag),
        'action': 'reject',
      });
    }

    // prefer_ipv4 / ipv4_only must actually keep real AAAA answers
    // away from apps: with only dns.strategy set, CN names still
    // returned real v6 addresses and direct dials died with
    // "network is unreachable" on v4-only Wi-Fi. Route AAAA for
    // direct categories to FakeIP instead — the sniffed domain
    // then reaches the direct outbound, whose domain_resolver
    // applies prefer_ipv4. Without FakeIP, refuse AAAA so apps
    // fall back to A.
    final bool preferV4 =
        _dnsStrategy == 'prefer_ipv4' || _dnsStrategy == 'ipv4_only';
    // A FakeIP AAAA answer is only dialable when IPv6 actually
    // enters the TUN (tunnel mode). In direct mode there is no v6
    // TUN route, so the synthetic address is unreachable; in
    // block mode v6 is rejected at route time. Both must refuse
    // AAAA (apps fall back to A) instead of handing out a fake v6.
    final bool fakeIpAaaa =
        dns.fakeIpEnabled && options.effectiveIpv6Mode == 'tunnel';
    if (options.effectiveIpv6Mode == 'block') {
      // Explicit refusal, not just ipv4_only strategy: an AAAA
      // query hijacked into the kernel gets a definite empty
      // answer instead of depending on strategy filtering, and
      // never reaches FakeIP / dns-remote. Private suffixes
      // above still resolve locally first.
      rules.add(<String, dynamic>{
        'query_type': <String>['AAAA'],
        'action': 'reject',
      });
    } else if (preferV4 && directTags.isNotEmpty) {
      rules.add(<String, dynamic>{
        'rule_set': <String>[
          for (final t in directTags) ...variantsOf(t),
        ],
        'query_type': <String>['AAAA'],
        'action': fakeIpAaaa ? 'route' : 'reject',
        if (fakeIpAaaa) 'server': 'dns-fake',
      });
    }

    // CN names resolve directly for correct CDN answers
    // (private names already routed to dns-local above).
    if (options.dnsRespectRules && directTags.isNotEmpty) {
      rules.add(<String, dynamic>{
        'rule_set': <String>[
          for (final t in directTags) ...variantsOf(t),
        ],
        'action': 'route',
        'server': 'dns-direct',
      });
    }

    // Fallback filter (the Clash `fallback-filter: geoip CN`
    // equivalent, sing-box 1.14+ evaluate + match_response):
    // geosite-cn cannot list every domestic domain (app APIs and
    // CDN hosts on .com/.net slip through). Without this, such a
    // name got a FakeIP (or a foreign-CDN answer via the proxy),
    // geoip-cn could never match the fake/foreign address, and
    // domestic traffic silently went through the proxy. So for
    // names no category claimed, first evaluate the direct
    // resolver's answer: a private or CN address means the name
    // is domestic — hand back the real direct answer and let
    // geoip-cn route it direct even when sniffing fails.
    // Anything else falls through to FakeIP / dns-remote as
    // before. A queries only: an AAAA direct answer would
    // reintroduce unreachable-v6 dials under prefer_ipv4, and
    // the A answer already decides domestic vs foreign.
    // Gated by the explicit fallback-filter switch: off means
    // unclassified names are never probed against the domestic
    // resolver (privacy), at the cost of unlisted domestic names
    // taking FakeIP/proxy like foreign ones.
    final geoipCnVariants = variantsOf('geoip-cn');
    if (options.dnsRespectRules &&
        options.dnsFallbackFilter &&
        geoipCnVariants.isNotEmpty &&
        !profile.finalDirect &&
        _finalUsable) {
      // The probe is speculative classification, not the answer
      // the app waits for: cap it at 2s (per-rule `timeout`,
      // 1.14+, overrides dns.timeout) so a slow domestic DoH
      // cannot serially stall every unclassified name for the
      // full 10s query timeout. On probe timeout the name simply
      // falls through to FakeIP / dns-remote like a foreign one.
      // A user query timeout below the cap still wins.
      final int probeTimeoutSeconds = options.dnsQueryTimeoutSeconds > 0 &&
              options.dnsQueryTimeoutSeconds < 2
          ? options.dnsQueryTimeoutSeconds
          : 2;
      final String probeTimeout = '${probeTimeoutSeconds}s';
      rules.add(<String, dynamic>{
        'query_type': <String>['A'],
        'action': 'evaluate',
        'server': 'dns-direct',
        'timeout': probeTimeout,
      });
      rules.add(<String, dynamic>{
        'match_response': true,
        'ip_is_private': true,
        'action': 'route',
        'server': 'dns-direct',
        'timeout': probeTimeout,
      });
      rules.add(<String, dynamic>{
        'match_response': true,
        'rule_set': geoipCnVariants,
        'action': 'route',
        'server': 'dns-direct',
        'timeout': probeTimeout,
      });
    }

    if (dns.fakeIpEnabled) {
      rules.add(<String, dynamic>{
        // AAAA only in IPv6-tunnel mode (see fakeIpAaaa above);
        // direct/block AAAA was refused or falls through to the
        // real remote answer, never a synthetic v6.
        'query_type': fakeIpAaaa ? <String>['A', 'AAAA'] : <String>['A'],
        'action': 'route',
        'server': 'dns-fake',
      });
    }

    // Fail closed with no exit: CN/private names above still
    // resolve direct (their traffic routes direct), FakeIP
    // A/AAAA never leak, and everything else (incl. HTTPS/SVCB
    // qtypes FakeIP does not claim) is refused instead of being
    // sent to dns-remote without a proxy detour.
    if (_finalRejects) {
      rules.add(<String, dynamic>{'action': 'reject'});
    }

    return <String, dynamic>{
      'servers': servers,
      'rules': rules,
      'final': 'dns-remote',
      'strategy': _dnsStrategy,
      if (options.dnsDisableCache) 'disable_cache': true,
      if (options.dnsDisableExpire) 'disable_expire': true,
      if (options.dnsCacheCapacity >= 1024)
        'cache_capacity': options.dnsCacheCapacity,
      // optimistic conflicts with disable_cache/disable_expire
      // upstream; the disable switches win.
      if (options.dnsOptimisticCache &&
          !options.dnsDisableCache &&
          !options.dnsDisableExpire)
        'optimistic': true,
      if (options.dnsQueryTimeoutSeconds > 0)
        'timeout': '${options.dnsQueryTimeoutSeconds.clamp(1, 60)}s',
      if (options.dnsReverseMapping) 'reverse_mapping': true,
      if (_validEcs(options.dnsEcsSubnet))
        'client_subnet': options.dnsEcsSubnet.trim(),
      // independent_cache was removed in sing-box 1.14 (always on);
      // do not emit it.
    };
  }

  String? _firstDeclared(Set<String> declared, List<String> candidates) {
    for (final c in candidates) {
      if (declared.contains(c)) return c;
    }
    return null;
  }

  // -- inbounds ---------------------------------------------------------------

  /// Fail closed: LAN auth is mandatory, so incomplete
  /// credentials must never degrade into an open LAN proxy —
  /// the LAN inbound is not emitted at all until
  /// username+password are both set, whatever the legacy
  /// lanAuthEnabled flag says.
  bool get _lanAuthIncomplete =>
      options.lanUsername.trim().isEmpty || options.lanPassword.isEmpty;

  bool get _lanEnabled =>
      options.lanShareEnabled &&
      !_lanAuthIncomplete &&
      options.lanPort >= 1 &&
      options.lanPort <= 65535;

  /// LAN sharing on the same port as the local mixed inbound
  /// widens that listener to 0.0.0.0; a different port gets its
  /// own inbound so loopback clients keep working without LAN
  /// auth.
  bool get _lanSharesMixed =>
      _lanEnabled && options.lanPort == profile.mixedPort;

  /// Whether the reserved local/probe users (probe_auth.dart)
  /// are emitted on the mixed inbound. Only on the loopback
  /// listener: when LAN sharing widens the same port, the local
  /// credential must not become a second way past LAN auth (or
  /// a way to pick an exit pool from the LAN), so probe users
  /// and their rules are omitted there and per-pool measurement
  /// is unavailable in that configuration (the network card
  /// says so).
  bool get _probeAuthEnabled => profile.mixedPort > 0 && !_lanSharesMixed;

  /// Users of the loopback proxy inbounds (mixed, plus the
  /// extra SOCKS/HTTP listeners): ordinary local traffic plus
  /// one measurement user per pool and the direct probe. The
  /// passwords are split (probe_auth.dart): [kLocalProxyUsername]
  /// carries the copyable random per-start [localProxyPassword],
  /// every probe user the internal-only [probePassword].
  /// sing-box validates the username+password pair, so an
  /// external app given the copyable credential cannot re-badge
  /// itself as a probe user to force a pool/direct exit. A
  /// non-empty `users` list makes sing-box require auth from
  /// every client of the inbound, so internal clients present
  /// [kLocalProxyUsername] (normal routing, no rule matches it)
  /// and no other app on the device can use a loopback proxy
  /// port — or pick an exit pool — without a credential.
  /// Probe route rules additionally pin the inbound to the
  /// mixed listener, so a probe user on SOCKS/HTTP gains no
  /// pool selection.
  /// Node id -> outbound tag for members of urltest pools:
  /// the nodes node-level expiry补测 may probe individually.
  /// Manual / chain pools never auto-probe, so their members
  /// get no probe user; WireGuard members compile to no node
  /// outbound and are excluded (a probe rule to their tag
  /// would dangle).
  Map<String, String> _nodeProbeTags() {
    final Map<String, String> out = <String, String>{};
    for (final ExitPool pool in profile.pools) {
      if (pool.isChain || pool.selectorType == SelectorType.manual) {
        continue;
      }
      for (final ProxyNode member in _poolMembers(pool)) {
        if (member.protocol == ProxyProtocol.wireguard) continue;
        final String? tag = _nodeTags[member];
        if (tag != null) out.putIfAbsent(member.id, () => tag);
      }
    }
    return out;
  }

  List<Map<String, dynamic>> _mixedUsers() {
    final Set<String> seen = <String>{};
    Map<String, dynamic> user(String username, String password) =>
        <String, dynamic>{
          'username': username,
          'password': password,
        };
    return <Map<String, dynamic>>[
      if (seen.add(kLocalProxyUsername))
        user(kLocalProxyUsername, localProxyPassword),
      if (seen.add(kProbeDirectUsername))
        user(kProbeDirectUsername, probePassword),
      for (final ExitPool pool in profile.pools)
        if (seen.add(probeUsernameForPool(pool.id)))
          user(probeUsernameForPool(pool.id), probePassword),
      // One measurement user per rule-pinned manual exit, so a
      // directed fault probe can measure exactly the node that
      // rule pins (see _policyProbeTag). Pool usernames claim
      // first: a pool id'd `policy-<policyId>` wins the name and
      // that rule simply gets no probe user.
      for (final FlowPolicy policy in profile.policies)
        if (_policyProbeTag(policy) != null &&
            seen.add(probeUsernameForPolicy(policy.id)))
          user(probeUsernameForPolicy(policy.id), probePassword),
      // One measurement user per urltest-pool member node, for
      // node-level expiry补测 (see probeUsernameForNode).
      for (final String nodeId in _nodeProbeTags().keys)
        if (seen.add(probeUsernameForNode(nodeId)))
          user(probeUsernameForNode(nodeId), probePassword),
    ];
  }

  /// Outbound tag a direct-pin rule's probe user routes to:
  /// the pinned node's own outbound (the rule routes straight
  /// there, no selector group), or the chain exit group for a
  /// chained rule whose bound pool is manual-pinned to a real
  /// node. Null otherwise: pool-following rules are measured
  /// through the pool probe user, and DIRECT / REJECT sentinels
  /// never fault-switch. A REJECT-pinned bound pool does not
  /// block a direct pin's probe — the pin is the one exception
  /// to the pool group.
  String? _policyProbeTag(FlowPolicy policy) {
    if (!policy.enabled || policy.action.type != FlowActionType.route) {
      return null;
    }
    if (policy.chainEnabled) {
      final ExitPool? pool = profile.poolById(policy.poolId);
      if (pool == null ||
          pool.selectorType != SelectorType.manual ||
          pool.selectedNodeId == null ||
          pool.selectedNodeId == kDirectMemberId ||
          pool.selectedNodeId == kRejectMemberId) {
        return null;
      }
      final bool chainRequested =
          policy.chainHops.any((ChainHop h) => h.isConcrete);
      final String? chainTag = _policyChainTag(policy);
      if (chainRequested && chainTag == null) return null;
      return chainTag;
    }
    final String? pin = policy.directNodeId;
    if (pin == null || pin == kDirectMemberId || pin == kRejectMemberId) {
      return null;
    }
    return _tagOfId(pin);
  }

  /// Top route rules pinning each probe user to its pool's
  /// outbound, so a measurement request exits via the selected
  /// pool regardless of policy routing for the probe domain.
  /// An empty or REJECT-pinned pool rejects: measuring it must
  /// fail honestly, never fall through to another exit and
  /// report that exit as this pool's. Emitted only together
  /// with the probe users (see [_probeAuthEnabled]).
  List<Map<String, dynamic>> _probeRules() {
    if (!_probeAuthEnabled) return const <Map<String, dynamic>>[];
    final Set<String> seen = <String>{};
    // Usernames already claimed by the direct / pool rules: a
    // rule probe user whose name a pool claimed gets no rule
    // (its probe would measure that pool, not the rule's node).
    final Set<String> claimedUsers = <String>{
      kProbeDirectUsername,
      for (final ExitPool pool in profile.pools) probeUsernameForPool(pool.id),
    };
    return <Map<String, dynamic>>[
      <String, dynamic>{
        'inbound': <String>[kMixedInTag],
        'auth_user': <String>[kProbeDirectUsername],
        'action': 'route',
        'outbound': kDirectTag,
      },
      for (final ExitPool pool in profile.pools)
        // A pool literally id'd `__direct__` would collide with
        // the direct probe username; the direct rule above wins
        // and no second rule for the same auth_user is emitted.
        if (seen.add(pool.id) &&
            probeUsernameForPool(pool.id) != kProbeDirectUsername)
          if (_poolUsable(pool) && !_poolRejects(pool))
            <String, dynamic>{
              'inbound': <String>[kMixedInTag],
              'auth_user': <String>[probeUsernameForPool(pool.id)],
              'action': 'route',
              'outbound': _poolTags[pool.id]!,
            }
          else
            <String, dynamic>{
              'inbound': <String>[kMixedInTag],
              'auth_user': <String>[probeUsernameForPool(pool.id)],
              'action': 'reject',
              'method': 'default',
            },
      // Rule-pinned manual exits: pin each policy probe user to
      // that policy's own outbound, so the directed fault probe
      // exits via exactly the node the rule pins.
      for (final FlowPolicy policy in profile.policies)
        if (_policyProbeTag(policy) case final String tag)
          if (claimedUsers.add(probeUsernameForPolicy(policy.id)))
            <String, dynamic>{
              'inbound': <String>[kMixedInTag],
              'auth_user': <String>[probeUsernameForPolicy(policy.id)],
              'action': 'route',
              'outbound': tag,
            },
      // Node-level expiry补测: pin each member node's probe
      // user to that node's outbound, so an expired member is
      // measured alone instead of re-testing its whole group.
      for (final MapEntry<String, String> e in _nodeProbeTags().entries)
        if (claimedUsers.add(probeUsernameForNode(e.key)))
          <String, dynamic>{
            'inbound': <String>[kMixedInTag],
            'auth_user': <String>[probeUsernameForNode(e.key)],
            'action': 'route',
            'outbound': e.value,
          },
    ];
  }

  List<Map<String, dynamic>> _inbounds() {
    final List<String> perApp = options.effectivePerAppPackages;
    final bool lan = _lanEnabled;
    final bool lanSharesMixed = _lanSharesMixed;
    // LAN users: always exactly the configured credentials.
    // _lanEnabled already requires them complete, so a LAN
    // listener never exists without this user list.
    final List<Map<String, dynamic>> lanUsers = <Map<String, dynamic>>[
      <String, dynamic>{
        'username': options.lanUsername.trim(),
        'password': options.lanPassword,
      },
    ];
    final List<Map<String, dynamic>> localUsers = _mixedUsers();
    final List<Map<String, dynamic>> mixedUsers =
        lanSharesMixed ? lanUsers : localUsers;
    return <Map<String, dynamic>>[
      if (profile.tunEnabled)
        <String, dynamic>{
          'type': 'tun',
          'tag': kTunInTag,
          'address': <String>[
            '172.19.0.1/30',
            if (options.effectiveIpv6Mode != 'direct') 'fdfe:dcba:9876::1/126',
          ],
          'auto_route': true,
          // Kill switch: strict routing forces traffic into the
          // tunnel (and makes DNS hijack effective on Android).
          'strict_route': options.killSwitch,
          // No `stack`: deprecated in 1.15 (sing-tun own stack is
          // the default; gvisor/mixed need with_gvisor tag we do
          // not build). tunStack setting kept for rollback only.
          'mtu': options.effectiveMtu,
          // Per-app proxy; libbox passes these to openTun, which
          // maps them to addAllowed/DisallowedApplication.
          // Include with nothing usable emits the sentinel so
          // openTun refuses to start (fail closed) instead of
          // omitting the restriction and proxying every app.
          if (options.perAppMode == 'include')
            'include_package':
                perApp.isEmpty ? <String>[kPerAppIncludeEmptySentinel] : perApp,
          if (perApp.isNotEmpty && options.perAppMode == 'exclude')
            'exclude_package': perApp,
        },
      if (profile.mixedPort > 0)
        <String, dynamic>{
          'type': 'mixed',
          'tag': kMixedInTag,
          'listen': lanSharesMixed ? '0.0.0.0' : '127.0.0.1',
          'listen_port': profile.mixedPort,
          // Loopback: reserved local/probe users (auth_user
          // measurement). LAN-widened: only the user's LAN
          // credentials, never the local/probe credential.
          'users': mixedUsers,
        },
      if (options.socksInboundPort > 0 &&
          options.socksInboundPort <= 65535 &&
          options.socksInboundPort != profile.mixedPort &&
          !(lan && options.socksInboundPort == options.lanPort) &&
          !(options.clashApiEnabled &&
              options.socksInboundPort == options.clashApiPort))
        <String, dynamic>{
          'type': 'socks',
          'tag': 'socks-in',
          'listen': '127.0.0.1',
          'listen_port': options.socksInboundPort,
          // Same mandatory auth as the mixed inbound: a loopback
          // SOCKS port without users was an open proxy for every
          // app on the device.
          'users': localUsers,
        },
      if (options.httpInboundPort > 0 &&
          options.httpInboundPort <= 65535 &&
          options.httpInboundPort != profile.mixedPort &&
          options.httpInboundPort != options.socksInboundPort &&
          !(lan && options.httpInboundPort == options.lanPort) &&
          !(options.clashApiEnabled &&
              options.httpInboundPort == options.clashApiPort))
        <String, dynamic>{
          'type': 'http',
          'tag': 'http-in',
          'listen': '127.0.0.1',
          'listen_port': options.httpInboundPort,
          // Same mandatory auth as the mixed inbound (see
          // socks-in above).
          'users': localUsers,
        },
      if (lan && !lanSharesMixed)
        <String, dynamic>{
          'type': 'mixed',
          'tag': kLanInTag,
          'listen': '0.0.0.0',
          'listen_port': options.lanPort,
          'users': lanUsers,
        },
    ];
  }

  // -- route ------------------------------------------------------------------

  Map<String, dynamic> _route() {
    final rules = <Map<String, dynamic>>[
      // Protocol sniffing first so domain rules can match IP
      // traffic. WebRTC guard needs STUN detection and the QUIC
      // guard needs QUIC detection, so both force sniffing on
      // even when the sniff switch is off — otherwise their
      // protocol rules could never match and would silently
      // do nothing.
      if (options.sniffEnabled ||
          options.webrtcLeakProtection ||
          profile.blockQuic)
        <String, dynamic>{
          'action': 'sniff',
          if (options.sniffTimeoutMs > 0)
            'timeout': '${options.sniffTimeoutMs.clamp(50, 5000)}ms',
        },
      // Per-pool exit measurement (auth_user probe users) pins
      // above every policy/custom/private rule: the probe domain
      // would otherwise be claimed by whatever category it falls
      // in and the card would report that route's exit as the
      // selected pool's. Only authenticated probe clients on the
      // mixed inbound can match; TUN traffic has no auth_user.
      ..._probeRules(),
      if (options.webrtcLeakProtection)
        <String, dynamic>{
          'protocol': <String>['stun'],
          'action': 'reject',
          'method': 'default',
        },
      if (options.dnsLeakProtection) ...<Map<String, dynamic>>[
        <String, dynamic>{
          'protocol': <String>['dns'],
          'action': 'hijack-dns',
        },
        // Apps with a hard-coded resolver (8.8.8.8 etc.) bypass
        // the TUN DNS address; sniffing may not label their UDP
        // payloads `dns`, so hijack by port as well. Without
        // this their answers are real foreign IPs and domestic
        // names can be sent to the proxy (or leak outright).
        <String, dynamic>{
          'port': <int>[53],
          'action': 'hijack-dns',
        },
        // DNS-over-TLS (Android Private DNS / hard-coded DoT):
        // port 853 cannot be hijacked into the DNS module, and
        // letting it through — direct or via proxy — hands name
        // resolution to a resolver outside the routing policy.
        // Reject before the private-IP direct rule below so a
        // LAN DoT server cannot claim it either; clients fall
        // back to the TUN DNS address. (Hard-coded DoH on 443 is
        // indistinguishable from HTTPS and cannot be blocked
        // generically.)
        <String, dynamic>{
          'port': <int>[853],
          'action': 'reject',
          'method': 'default',
        },
      ],
      // IPv6 block mode: v6 enters TUN (address above) and is
      // rejected here instead of leaking direct or hanging on
      // nodes without v6. DNS strategy is forced ipv4_only below.
      if (options.effectiveIpv6Mode == 'block')
        <String, dynamic>{
          'ip_version': 6,
          'action': 'reject',
          'method': 'default',
        },
      <String, dynamic>{
        'ip_is_private': true,
        'action': 'route',
        'outbound': kDirectTag,
      },
    ];

    final List<FlowPolicy> ordered = <FlowPolicy>[
      for (int i = 0; i < profile.policies.length; i++)
        if (profile.policies[i].enabled) profile.policies[i],
    ];
    // Stable sort by priority (higher first); Dart sort is not
    // stable, so tie-break on the original index.
    final Map<FlowPolicy, int> indexOf = <FlowPolicy, int>{
      for (int i = 0; i < ordered.length; i++) ordered[i]: i,
    };
    ordered.sort((FlowPolicy a, FlowPolicy b) {
      final int byPriority = b.priority.compareTo(a.priority);
      return byPriority != 0 ? byPriority : indexOf[a]!.compareTo(indexOf[b]!);
    });
    // QUIC guard placement: after private (already emitted)
    // and after the ads/private/CN policies, before the first
    // proxy category / the catch-all. Domestic QUIC claimed by
    // CN-direct keeps working; foreign QUIC is rejected so the
    // browser falls back to TCP, where sniffed domains route
    // accurately instead of leaking around the proxy categories.
    bool quicEmitted = false;
    void emitQuicGuard() {
      if (quicEmitted || !profile.blockQuic) return;
      quicEmitted = true;
      rules.add(<String, dynamic>{
        'network': <String>['udp'],
        'port': <int>[443],
        'protocol': <String>['quic'],
        'action': 'reject',
        'method': 'default',
      });
    }

    const Set<String> preQuicPolicies = <String>{
      'policy-ads',
      'policy-private',
      'policy-cn',
    };
    for (final policy in ordered) {
      if (!preQuicPolicies.contains(policy.id)) emitQuicGuard();
      final List<Map<String, dynamic>> policyRules = _policyRules(policy);
      // A class whose only matchers were disabled rule-sets would
      // compile to a match-all rule; drop it instead. A genuinely
      // matcher-less class is the intended catch-all and stays.
      // `invert` alone is not a matcher: an inverted class whose
      // only condition was a disabled set must drop too, not emit
      // an empty inverted rule with kernel-dependent semantics.
      final FlowClass c = policy.flowClass;
      final bool hadMatchers = c.conditionCount > 0;
      final bool hasMatchers = policyRules.any(
        (Map<String, dynamic> rule) => rule.keys.any(
          (String k) =>
              k != 'action' &&
              k != 'outbound' &&
              k != 'method' &&
              k != 'invert',
        ),
      );
      if (hadMatchers && !hasMatchers) continue;
      rules.addAll(policyRules);
    }
    emitQuicGuard();

    // route.final cannot reject; a final group pinned to REJECT
    // — or an empty final pool with no exit at all — becomes a
    // trailing match-all reject rule instead of leaking direct
    // through a non-existent / direct final tag.
    if (_finalRejects) {
      rules.add(<String, dynamic>{
        'action': 'reject',
        'method': 'default',
      });
    }

    return <String, dynamic>{
      'rules': rules,
      'rule_set': _declaredRuleSets.map(_ruleSet).toList(),
      'final': _finalTag,
      // Always resolve the originating process/package: package_name
      // policies need it, and 洞察 attributes every connection to its
      // source app (TUN) / internal user / LAN device from the
      // processInfo the kernel reports. Without find_process the
      // kernel only looks the owner up when a rule needs it, so
      // most connections would read as unidentified.
      'find_process': true,
      'auto_detect_interface': true,
      if (const <String>{'default', 'hybrid', 'fallback'}
          .contains(options.networkStrategy))
        'default_network_strategy': options.networkStrategy,
      // Resolve outbound server domains via platform local DNS
      // by default: direct DoH needs a working default interface
      // first, which is exactly what startup is still
      // establishing. The direct-DoH option trades that bootstrap
      // robustness for encrypted node-domain resolution (see
      // CompileOptions.nodeDomainResolverDirectDoh).
      'default_domain_resolver': <String, dynamic>{
        'server':
            options.nodeDomainResolverDirectDoh ? 'dns-direct' : 'dns-local',
        'strategy': _dnsStrategy,
      },
    };
  }

  /// One policy compiles to one route rule per condition group when
  /// the class logic is OR (any group hits). AND / inverted classes
  /// with several groups compile to one `logical` rule nesting one
  /// sub-rule per group: a flat sing-box default rule does NOT AND
  /// its fields — the kernel ORs the address fields together
  /// (domain/suffix/keyword/regex/ip_cidr/ip_is_private/rule_set),
  /// ORs port with port_range, and only ANDs across those buckets,
  /// so a flat AND policy (suffix + keyword, domain + rule-set…)
  /// was silently widened to OR, and a flat inverted policy
  /// inverted the kernel's grouping instead of the class logic.
  /// Single-group and matcher-less (catch-all) classes stay flat.
  List<Map<String, dynamic>> _policyRules(FlowPolicy policy) {
    final c = policy.flowClass;
    // Matcher fields in a stable order; empty fields dropped.
    final groups = <MapEntry<String, Object>>[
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
      // Policies reference logical tags; expand to every enabled
      // source variant (multi-source merge).
      if (c.ruleSetTags.isNotEmpty)
        MapEntry(
          'rule_set',
          <String>[
            for (final tag in c.ruleSetTags)
              for (final r in _declaredRuleSets)
                if (r.logicalTag == tag) r.tag,
          ],
        ),
    ]..removeWhere(
        (MapEntry<String, Object> e) =>
            e.value is List && (e.value as List).isEmpty,
      );

    Map<String, dynamic> build(List<MapEntry<String, Object>> fields) {
      final rule = <String, dynamic>{
        for (final MapEntry<String, Object> e in fields) e.key: e.value,
      };
      if (c.invert) rule['invert'] = true;
      _applyAction(rule, policy);
      return rule;
    }

    if (groups.length > 1 && (c.logic == FlowLogic.and || c.invert)) {
      // Logical nesting: mode carries the class logic and invert
      // flips the combined result, exactly the model semantics.
      // Sub-rules carry no action of their own (kernel rejects
      // nested actions); the action lives on the outer rule.
      final rule = <String, dynamic>{
        'type': 'logical',
        'mode': c.logic.name,
        'rules': <Map<String, dynamic>>[
          for (final MapEntry<String, Object> e in groups)
            <String, dynamic>{e.key: e.value},
        ],
        if (c.invert) 'invert': true,
      };
      _applyAction(rule, policy);
      return <Map<String, dynamic>>[rule];
    }
    if (groups.length <= 1) {
      return <Map<String, dynamic>>[build(groups)];
    }
    return <Map<String, dynamic>>[
      for (final MapEntry<String, Object> e in groups)
        build(<MapEntry<String, Object>>[e]),
    ];
  }

  /// Fallback exit for [policy] when its pool / chain cannot
  /// carry traffic, as (tag, description); tag null = reject.
  ///
  /// - Explicit direct / explicit pool: that exit, and only
  ///   that exit. A specified pool that is missing, empty or
  ///   REJECT-pinned rejects — it never silently becomes the
  ///   global final or direct.
  /// - Nothing specified （跟随全局兜底， the rule editor's
  ///   default): the global final itself — final-direct routes
  ///   direct, a usable final pool routes there, and an
  ///   empty / REJECT-pinned final rejects.
  ({String? tag, String? poolId, String description}) _fallbackOf(
      FlowPolicy policy) {
    if (policy.fallbackDirect) {
      return (tag: kDirectTag, poolId: null, description: '其指定兜底直连');
    }
    if (policy.fallbackPoolId != null) {
      final ExitPool? fb = profile.poolById(policy.fallbackPoolId);
      if (fb != null && _poolUsable(fb) && !_poolRejects(fb)) {
        return (
          tag: _poolTags[fb.id]!,
          poolId: fb.id,
          description: '其指定兜底池「${fb.name}」'
        );
      }
      return (
        tag: null,
        poolId: null,
        description: '其指定兜底池不存在或不可用（不会改走全局兜底或直连）'
      );
    }
    if (profile.finalDirect) {
      return (tag: kDirectTag, poolId: null, description: '跟随全局兜底直连');
    }
    final ExitPool? finalPool = _finalPool;
    if (finalPool != null &&
        _poolUsable(finalPool) &&
        !_poolRejects(finalPool)) {
      return (
        tag: _poolTags[finalPool.id]!,
        poolId: finalPool.id,
        description: '跟随全局兜底池「${finalPool.name}」'
      );
    }
    return (tag: null, poolId: null, description: '跟随全局兜底，但全局兜底也不可用');
  }

  void _applyAction(Map<String, dynamic> rule, FlowPolicy policy) {
    switch (policy.action.type) {
      case FlowActionType.route:
        final pool = profile.poolById(policy.poolId);
        // Direct single-node pin (the one exit that builds no
        // pool): REJECT pin rejects at the
        // rule even on a chained rule; a non-chained DIRECT pin
        // routes direct and a node pin routes straight to that
        // node's outbound — no pool, no selector group, and it
        // wins over a REJECT-pinned bound pool. On a chained
        // rule a node/DIRECT pin is inert (the chain exit group
        // follows the pool's mode/pin).
        final String? directPin = policy.directNodeId;
        if (directPin == kRejectMemberId) {
          rule['action'] = 'reject';
          rule['method'] = 'default';
          break;
        }
        bool directPinMissing = false;
        if (!policy.chainEnabled && directPin != null) {
          if (directPin == kDirectMemberId) {
            rule['action'] = 'route';
            rule['outbound'] = kDirectTag;
            break;
          }
          final String? pinTag = _tagOfId(directPin);
          if (pinTag != null) {
            rule['action'] = 'route';
            rule['outbound'] = pinTag;
            break;
          }
          // Pinned node deleted / isolated: fall back to the
          // bound pool's group (its mode picks the exit), then
          // the rule/global fallback below — never a dangling
          // tag, never silently direct.
          directPinMissing = true;
          _warn(
            'policy_pin_missing',
            '策略「${policy.name}」直达指定的节点已不存在（可能被订阅更新删除），'
                '${pool != null && _poolUsable(pool) && !_poolRejects(pool) ? '将回退到出口池「${pool.name}」按池模式走' : '绑定池也不可用，将按兜底走，兜底也不可用时将被拒绝（不会直连）'}；请重新指定节点',
            policy.id,
          );
        }
        // Pool group: every rule bound to the pool shares its
        // one selector/urltest outbound. A REJECT-pinned pool
        // rejects its rules (direct pin above already won).
        if (pool != null && _poolRejects(pool)) {
          rule['action'] = 'reject';
          rule['method'] = 'default';
          break;
        }
        final bool poolUsable =
            pool != null && _poolUsable(pool) && _poolHasOutbound(pool);
        final String? chainTag = _policyChainTag(policy);
        // A chosen node/pool front that cannot compile fails closed;
        // explicit-none/inherit never block routing on their own.
        final bool chainRequested =
            policy.chainHops.any((ChainHop h) => h.isConcrete);
        if (poolUsable && (!chainRequested || chainTag != null)) {
          rule['action'] = 'route';
          rule['outbound'] = chainTag ?? _poolTags[pool.id]!;
          break;
        }
        // Pool missing/empty, or its chain front is broken:
        // traffic takes the policy's fallback exactly as
        // configured （指定池 / 指定直连 / 跟随全局兜底）; when
        // that fallback itself cannot carry traffic it rejects
        // — never silently direct, never a different exit.
        final ({
          String? tag,
          String? poolId,
          String description
        }) fallbackResult = _fallbackOf(policy);
        final bool frontBroken = chainRequested && poolUsable;
        // A fallback landing on the very same pool would dial
        // it bare — around the broken front — so that
        // combination rejects instead.
        final bool samePoolBypass = frontBroken &&
            fallbackResult.poolId != null &&
            fallbackResult.poolId == pool.id;
        final String? fallback = samePoolBypass ? null : fallbackResult.tag;
        if (!directPinMissing || frontBroken)
          _warn(
            frontBroken ? 'policy_chain_hop_invalid' : 'policy_pool_empty',
            frontBroken
                ? (fallback == null
                    ? '策略「${policy.name}」的链式跳里有不存在、为空、重复或与出口冲突的选择，'
                        '${samePoolBypass ? '兜底与出口是同一个池，走它会绕过失效前置' : fallbackResult.description}，命中流量将被拒绝（不会直连）'
                    : '策略「${policy.name}」的链式跳不可用，已按${fallbackResult.description}走')
                : (fallback == null
                    ? '策略「${policy.name}」的出口池没有可用节点，'
                        '${fallbackResult.description}，命中流量将被拒绝（不会直连）'
                    : '策略「${policy.name}」的出口池没有可用节点，已按${fallbackResult.description}走'),
            policy.id,
          );
        if (fallback == null) {
          rule['action'] = 'reject';
          rule['method'] = 'default';
        } else {
          rule['action'] = 'route';
          rule['outbound'] = fallback;
        }
        break;
      case FlowActionType.direct:
        rule['action'] = 'route';
        rule['outbound'] = kDirectTag;
        break;
      case FlowActionType.block:
        // Legacy block outbound was removed in sing-box 1.13;
        // the reject action is its replacement.
        rule['action'] = 'reject';
        rule['method'] = policy.action.rejectMethod ?? 'default';
        break;
      case FlowActionType.reject:
        rule['action'] = 'reject';
        rule['method'] = policy.action.rejectMethod ?? 'default';
        break;
      case FlowActionType.dns:
        rule['action'] = 'hijack-dns';
        break;
    }
  }

  /// Whether [ref]'s local path may be handed to the kernel.
  /// With a cache directory wired, only paths inside it count —
  /// an imported profile must not point the kernel at arbitrary
  /// files. Without one (legacy callers) the path is trusted.
  bool _rulesetPathTrusted(RuleSetRef ref) {
    final String? path = ref.path;
    if (path == null || path.isEmpty) return false;
    if (options.rulesetCacheDirectory.isEmpty) return true;
    return isPathInsideDirectory(path, options.rulesetCacheDirectory);
  }

  /// Enabled rule-sets actually declared in the config. A
  /// local-only set whose path is untrusted is omitted entirely
  /// (and policy/DNS references to it expand to nothing) rather
  /// than emitting a path the kernel would read outside the
  /// cache directory.
  List<RuleSetRef> get _declaredRuleSets => profile.ruleSets
      .where(
          (RuleSetRef r) => r.enabled && (r.isRemote || _rulesetPathTrusted(r)))
      .toList();

  /// http_client for a remote rule-set. Proxy detour inline;
  /// direct cannot be an (empty) detour — that is fatal
  /// ("detour to an empty direct outbound") and omitting
  /// http_client is fatal too (implicit default client), so
  /// direct downloads reference a top-level explicit client.
  Map<String, dynamic> _ruleSetHttpClient(RuleSetRef ref) {
    String? detour = ref.downloadDetour;
    if (detour == null) {
      // Default: through the final exit when it is a real proxy
      // exit. Final-direct / empty final downloads direct — a
      // rule-set CDN fetch is bootstrap traffic, but it is
      // warned about, never silent, when an exit was expected.
      if (!profile.finalDirect && _finalUsable) {
        detour = _finalTag;
      } else {
        if (!profile.finalDirect) {
          _warn('ruleset_download_direct', '规则集「${ref.tag}」因默认出口无可用节点将直连下载',
              ref.tag);
        }
        detour = kDirectTag;
      }
    }
    if (detour != kDirectTag && !_isUsableOutboundTag(detour)) {
      // Unknown tag (kernel would refuse to start) or an empty
      // pool with no outbound: say so and use the explicit
      // direct client.
      _warn('ruleset_download_detour_invalid',
          '规则集「${ref.tag}」的下载出口 $detour 不存在或无可用节点，已改直连下载', ref.tag);
      detour = kDirectTag;
    }
    if (detour == kDirectTag) {
      _needsDirectHttpClient = true;
      return <String, dynamic>{'tag': 'ruleset-direct'};
    }
    return <String, dynamic>{'detour': detour};
  }

  bool _isUsableOutboundTag(String tag) {
    if (tag == kDirectTag) return true;
    for (final ExitPool pool in profile.pools) {
      if (_poolTags[pool.id] == tag) {
        return _poolUsable(pool) && !_poolRejects(pool);
      }
    }
    return _nodeTags.values.contains(tag);
  }

  Map<String, dynamic> _ruleSet(RuleSetRef ref) {
    // A locally cached copy (filled by the ruleset updater) wins over
    // the remote reference: the core then starts offline and never
    // blocks on a download. The URL stays on the model for updates.
    // An untrusted path (outside the cache directory) is dropped
    // and the remote form is used instead.
    if (ref.path != null && ref.path!.isNotEmpty && !_rulesetPathTrusted(ref)) {
      _warn('ruleset_path_outside_cache', '规则集「${ref.tag}」的本地路径不在缓存目录内，已丢弃',
          ref.tag);
    }
    if (_rulesetPathTrusted(ref)) {
      return <String, dynamic>{
        'type': 'local',
        'tag': ref.tag,
        'format': ref.format,
        'path': ref.path,
      };
    }
    if (ref.isRemote) {
      return <String, dynamic>{
        'type': 'remote',
        'tag': ref.tag,
        'format': ref.format,
        // Kernel-side refresh goes through the verified CDN mirror
        // (raw.githubusercontent is often unreachable direct); the
        // app updater tries raw first, then mirrors.
        'url': mirrorUrlFor(ref.url!),
        // Download via the proxy exit when one exists: node outbounds
        // do not depend on rule-sets, so no deadlock; falls back to
        // direct when the final is direct / no pool. 1.14+:
        // `download_detour` is deprecated-fatal, use http_client;
        // omitting it entirely is also fatal (implicit default
        // HTTP client), so always emit an explicit detour.
        'http_client': _ruleSetHttpClient(ref),
        if (ref.updateIntervalHours > 0)
          'update_interval': '${ref.updateIntervalHours}h',
      };
    }
    return <String, dynamic>{
      'type': 'local',
      'tag': ref.tag,
      'format': ref.format,
      'path': ref.path ?? '',
    };
  }

  // -- experimental -------------------------------------------------------------

  Map<String, dynamic> _experimental() {
    return <String, dynamic>{
      'cache_file': <String, dynamic>{
        'enabled': options.cacheFileEnabled,
        // Persist fake-IP mappings across runs.
        'store_fakeip': profile.dns.fakeIpEnabled,
        // 1.14+: store_dns replaces deprecated store_rdrc.
        if (options.cacheFileEnabled && options.cacheStoreDns)
          'store_dns': true,
      },
      // Clash API is opt-in (default off): control plane stays the
      // libbox CommandClient; enabling exposes a loopback REST API
      // for external dashboards. Requires the core built with
      // with_clash_api (official docs: not included by default);
      // if the build lacks it the kernel refuses to start, which
      // the crash-recovery rollback surfaces instead of hiding.
      // Precheck: no secret = no Clash API (never an unauthenticated
      // loopback control plane); a port colliding with mixed/LAN/
      // SOCKS/HTTP inbounds is skipped instead of failing bind and
      // triggering crash rollback.
      if (options.clashApiEnabled &&
          options.clashApiSecret.isNotEmpty &&
          options.clashApiPort >= 1 &&
          options.clashApiPort <= 65535 &&
          options.clashApiPort != profile.mixedPort &&
          !(options.lanShareEnabled &&
              options.clashApiPort == options.lanPort) &&
          options.clashApiPort != options.socksInboundPort &&
          options.clashApiPort != options.httpInboundPort)
        'clash_api': <String, dynamic>{
          'external_controller': '127.0.0.1:${options.clashApiPort}',
          'secret': options.clashApiSecret,
          'default_mode': 'rule',
        },
    };
  }

  bool _isIpLiteral(String host) {
    final String h = host.trim().replaceAll(RegExp(r'^\[|\]$'), '');
    return RegExp(r'^(\d{1,3}\.){3}\d{1,3}$').hasMatch(h) ||
        (h.contains(':') && RegExp(r'^[0-9a-fA-F:.]+$').hasMatch(h));
  }

  /// ECS value must be an IP or prefix; anything else is dropped
  /// rather than emitted (upstream would reject the config).
  bool _validEcs(String raw) =>
      raw.trim().isNotEmpty && isValidCidr(raw, allowBareIp: true);
}
