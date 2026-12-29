/// Compiles a [RoutingProfile] + nodes into a sing-box configuration.
///
/// Target: sing-box 1.15 (bundled core 1.15.0-beta.6) (typed DNS servers, route-rule `action`
/// fields: sniff / hijack-dns / reject / route). Field names follow the
/// official configuration docs (sing-box.sagernet.org). Places where the
/// upstream format is version-sensitive or where SkyLane approximates a
/// feature sing-box does not have natively are marked with comments.
library;

import 'models.dart';
import 'ruleset_sources.dart' show mirrorUrlFor;

/// Well-known outbound tags emitted by the compiler.
const String kDirectTag = 'direct';
const String kTunInTag = 'tun-in';
const String kMixedInTag = 'mixed-in';
const String kLanInTag = 'lan-in';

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
    this.lanAuthEnabled = false,
    this.lanUsername = '',
    this.lanPassword = '',
    this.perAppMode = 'off',
    this.perAppPackages = const <String>[],
    this.verboseCoreLogs = false,
    this.urltestIntervalMinutes = 15,
    this.urltestToleranceMs = 50,
    this.failoverCheckIntervalSeconds = 120,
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
  final bool lanShareEnabled;
  final int lanPort;
  final bool lanAuthEnabled;
  final String lanUsername;
  final String lanPassword;

  /// Per-app proxy: `off` / `include` (only these apps enter TUN) /
  /// `exclude` (these apps bypass TUN). Compiled to the TUN
  /// inbound's `include_package` / `exclude_package`, which libbox
  /// hands to `VpnService.Builder.addAllowed/DisallowedApplication`
  /// in openTun. An empty package list compiles to no restriction.
  final String perAppMode;
  final List<String> perAppPackages;

  /// Allow trace/debug core logs. Off (default) caps the compiled
  /// log level at info: profiles persisted while the compiler
  /// forced debug (or a user once picked Debug) must not flood
  /// the UI log / notifications forever. The settings switch
  /// re-enables verbose levels explicitly.
  final bool verboseCoreLogs;

  /// Auto urltest interval (minutes, clamped 1..60) and switch
  /// tolerance (ms). Smart groups derive from these (half the
  /// interval, tolerance at least 100ms — see [_smartUrltestInterval]
  /// / [_smartUrltestTolerance]) so 智能 genuinely differs from 自动
  /// instead of only relabelling it. Failover/load-balance groups
  /// use [failoverCheckIntervalSeconds] instead (frequent checks
  /// keep traffic off a dead node); failover tolerance stays 0.
  final int urltestIntervalMinutes;
  final int urltestToleranceMs;
  final int failoverCheckIntervalSeconds;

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

  String get _urltestInterval => '${urltestIntervalMinutes.clamp(1, 60)}m';
  int get _urltestTolerance => urltestToleranceMs.clamp(0, 1000).toInt();

  /// Smart （智能） urltest interval: half the auto interval, floored
  /// at 1 minute so a 1–2 minute auto setting cannot spin the kernel
  /// into sub-minute probing. Odd minutes keep their half minute
  /// (15m auto -> 7m30s smart) instead of rounding the cadence away.
  String get _smartUrltestInterval {
    final int halfSeconds = urltestIntervalMinutes.clamp(1, 60) * 30;
    final int seconds = halfSeconds < 60 ? 60 : halfSeconds;
    final int minutes = seconds ~/ 60;
    final int rest = seconds % 60;
    return rest == 0 ? '${minutes}m' : '${minutes}m${rest}s';
  }

  /// Smart switch tolerance: at least 100ms, so probing twice as
  /// often does not flap between near-equal exits. A user tolerance
  /// above 100 (deliberately extra-stable) is kept, never lowered.
  int get _smartUrltestTolerance =>
      _urltestTolerance < 100 ? 100 : _urltestTolerance;
  String get _failoverInterval =>
      '${failoverCheckIntervalSeconds.clamp(10, 3600)}s';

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

  /// De-duplicated, trimmed package names for the active mode.
  List<String> get effectivePerAppPackages {
    if (perAppMode != 'include' && perAppMode != 'exclude') {
      return const <String>[];
    }
    final seen = <String>{};
    return <String>[
      for (final pkg in perAppPackages)
        if (pkg.trim().isNotEmpty && seen.add(pkg.trim())) pkg.trim(),
    ];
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
  List<ProxyNode> nodes,
) {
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
    for (final pool in profile.pools) pool.id: claim(pool.name, pool.id),
  };
  final nodeTags = <String, String>{};
  final tagToNodeId = <String, String>{};
  for (final node in nodes) {
    if (node.protocol == ProxyProtocol.unknown) continue;
    // Info pseudo-nodes （剩余流量/到期/官网…) are not exits: no tag,
    // so urltest sweeps never wait on them either.
    if (node.isInfoNode) continue;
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

/// Compiles [profile] against the currently known [nodes].
///
/// Pure function: same input, same output map (JSON-encodable). Unknown
/// node ids in pools are ignored; a pool that resolves to zero nodes
/// falls back to `direct` so the generated config always starts.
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
  CompileOptions options = const CompileOptions(),
}) {
  final compiler = _Compiler(profile, nodes, detourByNodeId, options);
  return compiler.compile();
}

class _Compiler {
  _Compiler(
    this.profile,
    List<ProxyNode> nodes,
    this.detourByNodeId,
    this.options,
  ) : nodes = _usableNodes(nodes);

  /// Global settings (stack/MTU/TLS/LAN/per-app/...).
  final CompileOptions options;

  /// Chain proxy: node id -> front node id (outbound `detour`).
  final Map<String, String> detourByNodeId;

  final RoutingProfile profile;
  final List<ProxyNode> nodes;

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

  /// Nodes that compile to outbounds. No de-duplication: repeated
  /// ids / identical endpoints all keep their own outbound (tags
  /// are claimed per node object, see [_nodeTags]).
  static List<ProxyNode> _usableNodes(List<ProxyNode> input) {
    final out = <ProxyNode>[];
    for (final n in input) {
      if (n.protocol == ProxyProtocol.unknown) continue;
      // Info pseudo-nodes never compile to outbounds / pool members
      // (a manual pool pinned to one falls back to its first real
      // member, since the pinned tag is absent from memberTags).
      if (n.isInfoNode) continue;
      out.add(n);
    }
    return out;
  }

  Map<String, dynamic> compile() {
    _assignTags();
    final outbounds = <Map<String, dynamic>>[
      ..._poolOutbounds(),
      ..._chainOutbounds(),
      ..._policyChainOutbounds(),
      ..._policySelectorOutbounds(),
      ...nodes
          .where((n) => n.protocol != ProxyProtocol.wireguard)
          .map(_nodeOutbound),
      ..._shadowTlsOutbounds(),
      <String, dynamic>{
        'type': 'direct',
        'tag': kDirectTag,
        // 1.15 form of the removed `domain_strategy` dial field:
        // domains routed direct resolve with the profile DNS
        // strategy, so prefer_ipv4 really picks v4 instead of
        // dialing an unreachable v6 on v4-only Wi-Fi.
        'domain_resolver': <String, dynamic>{
          'server': 'dns-direct',
          'strategy': profile.dns.strategy,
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
      _poolTags[pool.id] = _claimTag(pool.name, pool.id);
    }
    for (final node in nodes) {
      _nodeTags[node] = _claimTag(node.name, node.id);
    }
  }

  String get _finalTag {
    if (profile.finalDirect) return kDirectTag;
    final pool = profile.poolById(profile.finalPoolId);
    if (pool != null) return _poolTags[pool.id]!;
    if (profile.pools.isNotEmpty) return _poolTags[profile.pools.first.id]!;
    return kDirectTag;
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
    if (pool.includeAll || pool.regionFilter.isNotEmpty) {
      final Set<String> regions =
          pool.regionFilter.map((r) => r.toUpperCase()).toSet();
      for (final ProxyNode node in nodes) {
        final bool byRegion =
            node.region != null && regions.contains(node.region!.toUpperCase());
        if (pool.includeAll || byRegion) add(node);
      }
    }
    return members;
  }

  /// Member outbound tags of [pool], including the DIRECT member
  /// when the pool offers one (Clash select groups). REJECT has
  /// no outbound; it is honoured in [_applyAction] instead.
  List<String> _memberTags(ExitPool pool) => <String>[
        for (final ProxyNode n in _poolMembers(pool)) _nodeTags[n]!,
        if (pool.includeDirect) kDirectTag,
      ];

  bool _poolUsable(ExitPool pool) =>
      _poolMembers(pool).isNotEmpty || pool.includeDirect || pool.includeReject;

  /// True when [pool] is a manual group currently pinned to its
  /// REJECT member: policies routing to it reject instead.
  bool _poolRejects(ExitPool? pool) =>
      pool != null &&
      pool.includeReject &&
      pool.selectorType == SelectorType.manual &&
      pool.selectedNodeId == kRejectMemberId;

  List<Map<String, dynamic>> _poolOutbounds() {
    // A pool outbound uses the pool's own selector only. Policies
    // whose selector differs route via a cloned group (see
    // _policySelectorOutbounds), so one policy never rewrites the
    // shared pool outbound for the others.
    return profile.pools.map((pool) {
      // Proxy chain: the pool is a selector pinned to the last
      // hop's clone (the exit); earlier hops exist only as the
      // detour path of that clone (see _chainOutbounds). The
      // pool's selectorType does not apply to a chain.
      final List<String> chainTags = _chainTags(pool);
      if (chainTags.isNotEmpty) {
        return <String, dynamic>{
          'type': 'selector',
          'tag': _poolTags[pool.id]!,
          'outbounds': <String>[chainTags.last],
          'default': chainTags.last,
          'interrupt_exist_connections': false,
        };
      }

      final List<String> memberTags =
          _memberTags(pool).isEmpty ? <String>[kDirectTag] : _memberTags(pool);
      final selector = pool.selectorType;
      final tag = _poolTags[pool.id]!;

      switch (selector) {
        case SelectorType.manual:
          final selected = pool.selectedNodeId;
          final defaultTag = selected == kDirectMemberId &&
                  memberTags.contains(kDirectTag)
              ? kDirectTag
              : (selected != null && memberTags.contains(_tagOfId(selected)))
                  ? _tagOfId(selected)!
                  : memberTags.first;
          return <String, dynamic>{
            'type': 'selector',
            'tag': tag,
            'outbounds': memberTags,
            'default': defaultTag,
            'interrupt_exist_connections': false,
          };
        case SelectorType.auto:
          return _urltest(tag, memberTags,
              interval: options._urltestInterval,
              tolerance: options._urltestTolerance);
        case SelectorType.smart:
          // 智能真差异化：间隔减半（下限 1 分钟）更快发现变差的
          // 节点，容差至少 100ms 避免在延迟接近的出口间来回跳。
          return _urltest(tag, memberTags,
              interval: options._smartUrltestInterval,
              tolerance: options._smartUrltestTolerance);
        case SelectorType.failover:
          // Approximation: sing-box has no ordered-failover outbound.
          // Frequent probing + zero tolerance keeps traffic on the best
          // node and moves it quickly when that node dies.
          return _urltest(tag, memberTags,
              interval: options._failoverInterval, tolerance: 0);
        case SelectorType.loadBalance:
          // Approximation: sing-box has no load-balancing outbound;
          // urltest is the closest native behaviour. Revisit if the
          // bundled core gains a balancer.
          return _urltest(tag, memberTags,
              interval: options._failoverInterval,
              tolerance: options._urltestTolerance);
      }
    }).toList();
  }

  Map<String, dynamic> _urltest(
    String tag,
    List<String> memberTags, {
    required String interval,
    required int tolerance,
  }) {
    return <String, dynamic>{
      'type': 'urltest',
      'tag': tag,
      'outbounds': memberTags,
      'url': 'https://www.gstatic.com/generate_204',
      'interval': interval,
      'tolerance': tolerance,
      'idle_timeout': '30m',
      'interrupt_exist_connections': false,
    };
  }

  // -- proxy chains -----------------------------------------------------------

  /// Usable hops of a chain pool, in order: duplicates removed
  /// (first occurrence wins), unknown ids and WireGuard nodes
  /// skipped (WireGuard is an endpoint and cannot take a detour
  /// chain). Empty for ordinary pools and for chains whose hops
  /// are all unusable, which then fall back to ordinary pool
  /// behaviour. Membership filters ([ExitPool.excludedNodeIds]
  /// etc.) do not apply: the hop list is explicit, and by
  /// convention [ExitPool.nodeIds] mirrors it.
  List<ProxyNode> _chainHops(ExitPool pool) {
    return _chainHopsCache.putIfAbsent(pool.id, () {
      final Map<String, ProxyNode> byId = <String, ProxyNode>{
        for (final ProxyNode node in nodes) node.id: node,
      };
      final Set<String> seen = <String>{};
      final List<ProxyNode> hops = <ProxyNode>[];
      for (final String id in pool.chainNodeIds) {
        if (!seen.add(id)) continue;
        final ProxyNode? node = byId[id];
        if (node == null || node.protocol == ProxyProtocol.wireguard) {
          continue;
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
  /// (i > 0) detours through hop i-1's clone; the first hop has
  /// no detour. Clones never inherit the global per-node detours
  /// ([detourByNodeId]): those describe the node's own outbound,
  /// and inheriting them here could cycle back into the chain.
  List<Map<String, dynamic>> _chainOutbounds() {
    final List<Map<String, dynamic>> outbounds = <Map<String, dynamic>>[];
    for (final ExitPool pool in profile.pools) {
      final List<ProxyNode> hops = _chainHops(pool);
      if (hops.isEmpty) continue;
      final List<String> tags = _chainTags(pool);
      for (int i = 0; i < hops.length; i++) {
        final Map<String, dynamic> outbound =
            _buildNodeOutbound(hops[i], tags[i]);
        if (i > 0) outbound['detour'] = tags[i - 1];
        outbounds.add(outbound);
      }
    }
    return outbounds;
  }

  /// Per-policy second hop: clones of the policy pool members
  /// detouring through the chain pool, grouped by a selector
  /// tagged `<policy>二跳`. Empty when no policy chains.
  final Map<String, String> _policyChainTags = <String, String>{};

  String? _policyChainTag(FlowPolicy policy) {
    if (policy.action.type != FlowActionType.route ||
        policy.chainPoolId == null ||
        policy.chainPoolId == policy.poolId) {
      return null;
    }
    final ExitPool? pool = profile.poolById(policy.poolId);
    final ExitPool? chain = profile.poolById(policy.chainPoolId);
    if (pool == null || chain == null) return null;
    final List<ProxyNode> members = _poolMembers(pool)
        .where((n) => n.protocol != ProxyProtocol.wireguard)
        .toList();
    if (members.isEmpty) return null;
    return _policyChainTags.putIfAbsent(
        policy.id, () => _claimTag('${policy.name}二跳', '${policy.id}二跳'));
  }

  /// Per-policy selector isolation: when a policy's selector mode
  /// (or manual node) differs from its pool's, it routes via a
  /// cloned group outbound over the same members, so editing one
  /// policy's behaviour never rewrites policies sharing the pool.
  final Map<String, String> _policySelectorTags = <String, String>{};

  String? _policySelectorTag(FlowPolicy policy) {
    if (policy.action.type != FlowActionType.route ||
        policy.chainPoolId != null) {
      return null;
    }
    final ExitPool? pool = profile.poolById(policy.poolId);
    if (pool == null || !_poolUsable(pool)) return null;
    final bool sameMode = policy.selectorType == pool.selectorType &&
        (policy.selectorType != SelectorType.manual ||
            policy.selectedNodeId == null ||
            policy.selectedNodeId == pool.selectedNodeId);
    if (sameMode) return null;
    return _policySelectorTags.putIfAbsent(
        policy.id, () => _claimTag('${policy.name}出口', '${policy.id}出口'));
  }

  List<Map<String, dynamic>> _policySelectorOutbounds() {
    final List<Map<String, dynamic>> outbounds = <Map<String, dynamic>>[];
    for (final FlowPolicy policy in profile.policies) {
      final String? tag = _policySelectorTag(policy);
      if (tag == null) continue;
      final ExitPool pool = profile.poolById(policy.poolId)!;
      final List<String> memberTags =
          _memberTags(pool).isEmpty ? <String>[kDirectTag] : _memberTags(pool);
      switch (policy.selectorType) {
        case SelectorType.manual:
          final String? selected = policy.selectedNodeId;
          outbounds.add(<String, dynamic>{
            'type': 'selector',
            'tag': tag,
            'outbounds': memberTags,
            'default': selected == kDirectMemberId &&
                    memberTags.contains(kDirectTag)
                ? kDirectTag
                : (selected != null && memberTags.contains(_tagOfId(selected)))
                    ? _tagOfId(selected)!
                    : memberTags.first,
            'interrupt_exist_connections': false,
          });
        case SelectorType.auto:
          outbounds.add(_urltest(tag, memberTags,
              interval: options._urltestInterval,
              tolerance: options._urltestTolerance));
        case SelectorType.smart:
          // 与池出口一致的智能差异化（间隔减半、容差至少 100ms）。
          outbounds.add(_urltest(tag, memberTags,
              interval: options._smartUrltestInterval,
              tolerance: options._smartUrltestTolerance));
        case SelectorType.failover:
          outbounds.add(_urltest(tag, memberTags,
              interval: options._failoverInterval, tolerance: 0));
        case SelectorType.loadBalance:
          outbounds.add(_urltest(tag, memberTags,
              interval: options._failoverInterval,
              tolerance: options._urltestTolerance));
      }
    }
    return outbounds;
  }

  List<Map<String, dynamic>> _policyChainOutbounds() {
    final List<Map<String, dynamic>> outbounds = <Map<String, dynamic>>[];
    for (final FlowPolicy policy in profile.policies) {
      final String? tag = _policyChainTag(policy);
      if (tag == null) continue;
      final ExitPool pool = profile.poolById(policy.poolId)!;
      final String chainTag = _poolTags[policy.chainPoolId]!;
      final List<ProxyNode> members = _poolMembers(pool)
          .where((n) => n.protocol != ProxyProtocol.wireguard)
          .toList();
      final List<String> cloneTags = <String>[];
      for (int i = 0; i < members.length; i++) {
        final String cloneTag =
            _claimTag('$tag·${members[i].name}', '$tag·${i + 1}');
        cloneTags.add(cloneTag);
        final Map<String, dynamic> outbound =
            _buildNodeOutbound(members[i], cloneTag);
        outbound['detour'] = chainTag;
        outbounds.add(outbound);
      }
      // Honour a manual pick on the policy: default to that
      // member's clone instead of always the first.
      final int selectedIndex = policy.selectorType == SelectorType.manual
          ? members.indexWhere((n) => n.id == policy.selectedNodeId)
          : -1;
      outbounds.add(<String, dynamic>{
        'type': 'selector',
        'tag': tag,
        'outbounds': cloneTags,
        'default':
            selectedIndex >= 0 ? cloneTags[selectedIndex] : cloneTags.first,
        'interrupt_exist_connections': false,
      });
    }
    return outbounds;
  }

  // -- node outbounds ---------------------------------------------------------

  Map<String, dynamic> _nodeOutbound(ProxyNode node) {
    final Map<String, dynamic> base =
        _buildNodeOutbound(node, _nodeTags[node]!);
    final String? detourTag = _detourTagFor(node);
    if (detourTag != null) base['detour'] = detourTag;
    return base;
  }

  /// A node's outbound under an explicit [tag], without any
  /// detour; callers add `detour` themselves (global chain for
  /// the node's own outbound, previous hop for a chain clone).
  Map<String, dynamic> _buildNodeOutbound(ProxyNode node, String tag) {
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
        _applyTlsAndTransport(base, node);
        break;
      case ProxyProtocol.vless:
        base['uuid'] = node.uuid ?? '';
        final flow = node.optionString('flow');
        if (flow != null) base['flow'] = flow;
        final packetEncoding = node.optionString('packetEncoding');
        if (packetEncoding != null) {
          base['packet_encoding'] = packetEncoding;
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
          base['server_ports'] = serverPorts.map((e) => e.toString()).toList();
          // server_port is ignored by sing-box when server_ports is set.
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
    return base;
  }

  /// Shared dial fields + multiplex, per official Dial Fields /
  /// Multiplex docs. AnyTLS is explicitly incompatible with TCP
  /// Fast Open upstream, so it never gets tcp_fast_open.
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
    if (options.multiplexEnabled && muxProtocols.contains(node.protocol)) {
      final String proto = const <String>{'smux', 'yamux', 'h2mux'}
              .contains(options.multiplexProtocol)
          ? options.multiplexProtocol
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
    // ShadowTLS is a detour layer under an inner outbound (Clash
    // ss plugin shadow-tls), never a standalone exit: route this
    // outbound through its shadowtls companion (see
    // _shadowTlsOutbounds). An explicit chain detour set by the
    // caller afterwards wins.
    final String? stTag = _shadowTlsTag(node);
    if (stTag != null) base['detour'] = stTag;
  }

  String? _shadowTlsTag(ProxyNode node) {
    final String? host = node.optionString('shadowTlsHost');
    if (host == null || host.isEmpty) return null;
    return 'shadowtls-${node.id}';
  }

  /// One shadowtls outbound per node carrying shadow-tls plugin
  /// options. Outbound form per official docs: server/port of the
  /// ShadowTLS server, version, password, tls.server_name = the
  /// handshake (masquerade) host.
  List<Map<String, dynamic>> _shadowTlsOutbounds() {
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final node in nodes) {
      final String? tag = _shadowTlsTag(node);
      if (tag == null || !seen.add(tag)) continue;
      out.add(<String, dynamic>{
        'type': 'shadowtls',
        'tag': tag,
        'server': node.server,
        'server_port': node.port,
        'version': node.optionInt('shadowTlsVersion') ?? 3,
        if ((node.optionString('shadowTlsPassword') ?? '').isNotEmpty)
          'password': node.optionString('shadowTlsPassword'),
        'tls': <String, dynamic>{
          'enabled': true,
          'server_name': node.optionString('shadowTlsHost'),
          'utls': <String, dynamic>{
            'enabled': true,
            'fingerprint': node.optionString('fingerprint') ?? 'chrome',
          },
        },
      });
    }
    return out;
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
      if (!seen.add(cursor)) return null; // cycle
      cursor = detourByNodeId[cursor];
    }
    final ProxyNode? front =
        nodes.where((ProxyNode n) => n.id == frontId).firstOrNull;
    if (front == null || front.protocol == ProxyProtocol.wireguard) {
      return null;
    }
    return _nodeTags[front];
  }

  /// WireGuard nodes as sing-box endpoints (1.11+ format), routable
  /// by the same tag pools reference.
  List<Map<String, dynamic>> _endpoints() {
    return nodes
        .where((n) => n.protocol == ProxyProtocol.wireguard)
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
    final enabled = force || node.optionBool('tls') || realityKey != null;
    if (!enabled) return null;

    final tls = <String, dynamic>{
      'enabled': true,
      'server_name': node.optionString('sni') ?? node.server,
      // Node-explicit insecure wins; otherwise the global default.
      'insecure': node.options['insecure'] is bool
          ? node.optionBool('insecure')
          : options.tlsSkipVerify,
    };

    final alpn = node.options['alpn'];
    if (alpn is List && alpn.isNotEmpty) {
      tls['alpn'] = alpn.map((e) => e.toString()).toList();
    } else if (defaultAlpn != null) {
      tls['alpn'] = defaultAlpn;
    }

    // uTLS fingerprint: node value, then global default; REALITY
    // requires uTLS, so it falls back to chrome when neither is set.
    final fingerprint = node.optionString('fingerprint') ??
        (options.tlsFingerprint.trim().isEmpty
            ? (realityKey != null ? 'chrome' : null)
            : options.tlsFingerprint.trim());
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
    }
    return tls;
  }

  /// Builds the V2Ray `transport` object, or null for plain TCP.
  Map<String, dynamic>? _transport(ProxyNode node) {
    final type = (node.optionString('transportType') ?? 'tcp').toLowerCase();
    switch (type) {
      case 'ws':
      case 'websocket':
        final headers = <String, dynamic>{};
        final host = node.optionString('wsHost');
        if (host != null) headers['Host'] = host;
        return <String, dynamic>{
          'type': 'ws',
          'path': node.optionString('wsPath') ?? '/',
          if (headers.isNotEmpty) 'headers': headers,
        };
      case 'grpc':
        return <String, dynamic>{
          'type': 'grpc',
          'service_name': node.optionString('grpcServiceName') ?? '',
        };
      case 'http':
      case 'h2':
        final host = node.optionString('httpHost');
        return <String, dynamic>{
          'type': 'http',
          if (host != null) 'host': <String>[host],
          'path': node.optionString('httpPath') ?? '/',
        };
      case 'httpupgrade':
        return <String, dynamic>{
          'type': 'httpupgrade',
          if (node.optionString('wsHost') != null)
            'host': node.optionString('wsHost'),
          'path': node.optionString('wsPath') ?? '/',
        };
      case 'quic':
        return <String, dynamic>{'type': 'quic'};
      default:
        return null; // tcp / raw / none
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
    Map<String, dynamic>? dohResolver(String host) =>
        _isIpLiteral(host)
            ? null
            : <String, dynamic>{
                'server': 'dns-local',
                'strategy': dns.strategy,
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
        // though `sing-box check` accepts it.
        if (_finalTag != kDirectTag) 'detour': _finalTag,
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

    final declaredTags = profile.ruleSets
        .where((r) => r.enabled)
        .map((r) => r.logicalTag)
        .toSet();
    List<String> variantsOf(String logical) => profile.ruleSets
        .where((r) => r.enabled && r.logicalTag == logical)
        .map((r) => r.tag)
        .toList();
    final rules = <Map<String, dynamic>>[];
    final directTags = <String>[
      if (declaredTags.contains('geosite-cn')) 'geosite-cn',
      if (declaredTags.contains('geosite-private')) 'geosite-private',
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
        dns.strategy == 'prefer_ipv4' || dns.strategy == 'ipv4_only';
    if (preferV4 && directTags.isNotEmpty) {
      rules.add(<String, dynamic>{
        'rule_set': <String>[
          for (final t in directTags) ...variantsOf(t),
        ],
        'query_type': <String>['AAAA'],
        'action': dns.fakeIpEnabled ? 'route' : 'reject',
        if (dns.fakeIpEnabled) 'server': 'dns-fake',
      });
    }

    // CN + private names resolve directly for correct CDN answers.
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
        _finalTag != kDirectTag) {
      rules.add(<String, dynamic>{
        'query_type': <String>['A'],
        'action': 'evaluate',
        'server': 'dns-direct',
      });
      rules.add(<String, dynamic>{
        'match_response': true,
        'ip_is_private': true,
        'action': 'route',
        'server': 'dns-direct',
      });
      rules.add(<String, dynamic>{
        'match_response': true,
        'rule_set': geoipCnVariants,
        'action': 'route',
        'server': 'dns-direct',
      });
    }

    if (dns.fakeIpEnabled) {
      rules.add(<String, dynamic>{
        'query_type': <String>['A', 'AAAA'],
        'action': 'route',
        'server': 'dns-fake',
      });
    }

    return <String, dynamic>{
      'servers': servers,
      'rules': rules,
      'final': 'dns-remote',
      'strategy':
          options.effectiveIpv6Mode == 'block' ? 'ipv4_only' : dns.strategy,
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

  List<Map<String, dynamic>> _inbounds() {
    final List<String> perApp = options.effectivePerAppPackages;
    // Fail closed: auth on but credentials incomplete must never
    // degrade into an open LAN proxy — the LAN inbound is not
    // emitted at all until username+password are both set.
    final bool lanAuthIncomplete = options.lanAuthEnabled &&
        (options.lanUsername.trim().isEmpty || options.lanPassword.isEmpty);
    final bool lan = options.lanShareEnabled &&
        !lanAuthIncomplete &&
        options.lanPort >= 1 &&
        options.lanPort <= 65535;
    // LAN sharing on the same port as the local mixed inbound
    // widens that listener; a different port gets its own inbound
    // so loopback clients (subscription fetch via proxy, urltest
    // tooling) keep working without LAN auth.
    final bool lanSharesMixed = lan && options.lanPort == profile.mixedPort;
    final List<Map<String, dynamic>> lanUsers = options.lanAuthEnabled &&
            options.lanUsername.trim().isNotEmpty &&
            options.lanPassword.isNotEmpty
        ? <Map<String, dynamic>>[
            <String, dynamic>{
              'username': options.lanUsername.trim(),
              'password': options.lanPassword,
            },
          ]
        : const <Map<String, dynamic>>[];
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
          if (perApp.isNotEmpty && options.perAppMode == 'include')
            'include_package': perApp,
          if (perApp.isNotEmpty && options.perAppMode == 'exclude')
            'exclude_package': perApp,
        },
      if (profile.mixedPort > 0)
        <String, dynamic>{
          'type': 'mixed',
          'tag': kMixedInTag,
          'listen': lanSharesMixed ? '0.0.0.0' : '127.0.0.1',
          'listen_port': profile.mixedPort,
          if (lanSharesMixed && lanUsers.isNotEmpty) 'users': lanUsers,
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
        },
      if (lan && !lanSharesMixed)
        <String, dynamic>{
          'type': 'mixed',
          'tag': kLanInTag,
          'listen': '0.0.0.0',
          'listen_port': options.lanPort,
          if (lanUsers.isNotEmpty) 'users': lanUsers,
        },
    ];
  }

  // -- route ------------------------------------------------------------------

  Map<String, dynamic> _route() {
    final rules = <Map<String, dynamic>>[
      // Protocol sniffing first so domain rules can match IP
      // traffic. WebRTC guard needs STUN detection, so it forces
      // sniffing on even when the sniff switch is off.
      if (options.sniffEnabled || options.webrtcLeakProtection)
        <String, dynamic>{
          'action': 'sniff',
          if (options.sniffTimeoutMs > 0)
            'timeout': '${options.sniffTimeoutMs.clamp(50, 5000)}ms',
        },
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
      // User custom rules: highest priority over every policy.
      for (final rule in profile.customRules)
        if (rule.enabled && rule.value.trim().isNotEmpty) _customRule(rule),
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
    // QUIC guard placement: after private/custom (already emitted)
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
      final FlowClass c = policy.flowClass;
      final bool hadMatchers = c.conditionCount > 0;
      final bool hasMatchers = policyRules.any(
        (Map<String, dynamic> rule) => rule.keys.any(
          (String k) => k != 'action' && k != 'outbound' && k != 'method',
        ),
      );
      if (hadMatchers && !hasMatchers) continue;
      rules.addAll(policyRules);
    }
    emitQuicGuard();

    // route.final cannot reject; a final group pinned to REJECT
    // becomes a trailing match-all reject rule instead.
    if (_poolRejects(profile.poolById(profile.finalPoolId)) &&
        !profile.finalDirect) {
      rules.add(<String, dynamic>{
        'action': 'reject',
        'method': 'default',
      });
    }

    return <String, dynamic>{
      'rules': rules,
      'rule_set':
          profile.ruleSets.where((r) => r.enabled).map(_ruleSet).toList(),
      'final': _finalTag,
      'auto_detect_interface': true,
      if (const <String>{'default', 'hybrid', 'fallback'}
          .contains(options.networkStrategy))
        'default_network_strategy': options.networkStrategy,
      // Resolve outbound server domains via platform local DNS:
      // direct DoH needs a working default interface first, which
      // is exactly what startup is still establishing.
      'default_domain_resolver': <String, dynamic>{
        'server': 'dns-local',
        'strategy': profile.dns.strategy,
      },
    };
  }

  Map<String, dynamic> _customRule(CustomRule rule) {
    var value = rule.value.trim().toLowerCase();
    value = value
        .replaceFirst(RegExp(r'^https?://'), '')
        .split('/')
        .first
        .replaceFirst(RegExp(r'^\*\.'), '');
    // Re-attach CIDR prefix lost by the path split above.
    final raw = rule.value.trim();
    final out = <String, dynamic>{};
    if (rule.isIp) {
      var cidr = raw;
      if (!cidr.contains('/')) {
        cidr = '$cidr/${cidr.contains(':') ? 128 : 32}';
      }
      out['ip_cidr'] = <String>[cidr];
    } else {
      out['domain_suffix'] = <String>[value];
    }
    switch (rule.action) {
      case FlowActionType.direct:
        out['action'] = 'route';
        out['outbound'] = kDirectTag;
        break;
      case FlowActionType.block:
      case FlowActionType.reject:
        out['action'] = 'reject';
        out['method'] = 'default';
        break;
      case FlowActionType.route:
      case FlowActionType.dns:
        out['action'] = 'route';
        out['outbound'] = _finalTag;
        break;
    }
    return out;
  }

  /// One policy compiles to one route rule per condition group when
  /// the class logic is OR (any group hits), or a single combined
  /// rule when AND / inverted / matcher-less (catch-all).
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
              for (final r in profile.ruleSets)
                if (r.enabled && r.logicalTag == tag) r.tag,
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

    if (c.logic == FlowLogic.and || c.invert || groups.length <= 1) {
      return <Map<String, dynamic>>[build(groups)];
    }
    return <Map<String, dynamic>>[
      for (final MapEntry<String, Object> e in groups)
        build(<MapEntry<String, Object>>[e]),
    ];
  }

  String _fallbackTagOf(FlowPolicy policy) {
    if (policy.fallbackDirect) return kDirectTag;
    final ExitPool? fb = profile.poolById(policy.fallbackPoolId);
    if (fb != null && _poolMembers(fb).isNotEmpty) return _poolTags[fb.id]!;
    return _finalTag;
  }

  void _applyAction(Map<String, dynamic> rule, FlowPolicy policy) {
    switch (policy.action.type) {
      case FlowActionType.route:
        final pool = profile.poolById(policy.poolId);
        // Manual group pinned to REJECT (or a policy-level REJECT
        // pick): no reject outbound exists, reject at the rule.
        if (_poolRejects(pool) || policy.selectedNodeId == kRejectMemberId) {
          rule['action'] = 'reject';
          rule['method'] = 'default';
          break;
        }
        rule['action'] = 'route';
        // Per-policy fallback: pool missing/empty routes to this
        // policy's own fallback (direct or another pool), else the
        // global final. Never silently the global value dressed as
        // a per-policy field.
        final bool poolUsable = pool != null && _poolUsable(pool);
        rule['outbound'] = _policyChainTag(policy) ??
            _policySelectorTag(policy) ??
            (poolUsable ? _poolTags[pool.id] : _fallbackTagOf(policy));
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

  /// http_client for a remote rule-set. Proxy detour inline;
  /// direct cannot be an (empty) detour — that is fatal
  /// ("detour to an empty direct outbound") and omitting
  /// http_client is fatal too (implicit default client), so
  /// direct downloads reference a top-level explicit client.
  Map<String, dynamic> _ruleSetHttpClient(RuleSetRef ref) {
    final detour = ref.downloadDetour ?? _finalTag;
    if (detour == kDirectTag) {
      _needsDirectHttpClient = true;
      return <String, dynamic>{'tag': 'ruleset-direct'};
    }
    return <String, dynamic>{'detour': detour};
  }

  Map<String, dynamic> _ruleSet(RuleSetRef ref) {
    // A locally cached copy (filled by the ruleset updater) wins over
    // the remote reference: the core then starts offline and never
    // blocks on a download. The URL stays on the model for updates.
    if (ref.path != null && ref.path!.isNotEmpty) {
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
  bool _validEcs(String raw) {
    final String v = raw.trim();
    if (v.isEmpty) return false;
    final String addr = v.split('/').first;
    final bool v4 = RegExp(r'^(\d{1,3}\.){3}\d{1,3}$').hasMatch(addr);
    final bool v6 =
        addr.contains(':') && RegExp(r'^[0-9a-fA-F:]+$').hasMatch(addr);
    if (!v4 && !v6) return false;
    if (v.contains('/')) {
      final int? bits = int.tryParse(v.split('/').last);
      if (bits == null || bits < 0 || bits > (v4 ? 32 : 128)) {
        return false;
      }
    }
    return true;
  }
}
