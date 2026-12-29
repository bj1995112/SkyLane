/// Engine controller: the single source of truth between the UI and
/// the core engine (models / presets / compiler) + kernel channel.
///
/// Owns:
///  - the active [RoutingProfile] (preset switching, pool selector
///    editing, policy enable/disable) with JSON persistence,
///  - the known [ProxyNode]s (fed by the subscription/data layer via
///    [setNodes]; empty until the user imports something),
///  - the connection lifecycle: compile config → prepareVpn → start,
///    with kernel state / traffic / log events flowing back,
///  - traffic history + totals and the log ring buffer that the
///    dashboard and insights pages render (real data only: no
///    kernel, no numbers),
///  - rule-set updates via [HttpRulesetUpdater].
///
/// Failure honesty: when the native kernel is not merged yet the
/// method channel throws [MissingPluginException]; that surfaces as
/// [KernelState.error] + [lastError] instead of a fake "connected".
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/bundled_rulesets.dart';
import '../core/compiler.dart';
import '../core/custom_ruleset.dart';
import '../core/models.dart';
import '../core/presets.dart';
import '../core/ruleset_recommendation.dart';
import '../core/ruleset_sources.dart';
import '../core/ruleset_updater.dart';
import '../data/app_controller.dart';
import '../data/app_store.dart';
import '../data/daily_traffic.dart';
import '../data/node_probe.dart';
import '../platform/device_state.dart';
import '../platform/kernel_channel.dart';
import 'automation_engine.dart';

// ---------------------------------------------------------------------------
// Persistence
// ---------------------------------------------------------------------------

/// Where the engine state JSON lives. The data layer (route A) can
/// supply its own store; [FileEngineStateStore] is the default.
abstract class EngineStateStore {
  Future<Map<String, dynamic>?> load();
  Future<void> save(Map<String, dynamic> state);

  /// Directory for cached rule-set files.
  String get rulesetDirectory;
}

class FileEngineStateStore implements EngineStateStore {
  FileEngineStateStore(this.directoryPath);

  /// App-private directory (application support dir on device).
  final String directoryPath;

  File get _file => File('$directoryPath/engine_state.json');

  @override
  String get rulesetDirectory => '$directoryPath/rulesets';

  @override
  Future<Map<String, dynamic>?> load() async {
    try {
      if (!await _file.exists()) return null;
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {
      // Corrupt state must never brick startup; fall back to presets.
    }
    return null;
  }

  @override
  Future<void> save(Map<String, dynamic> state) async {
    await Directory(directoryPath).create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(jsonEncode(state), flush: true);
    await temp.rename(_file.path);
  }
}

class MemoryEngineStateStore implements EngineStateStore {
  Map<String, dynamic>? _state;

  @override
  String get rulesetDirectory =>
      '${Directory.systemTemp.path}/skylane-rulesets';

  @override
  Future<Map<String, dynamic>?> load() async => _state;

  @override
  Future<void> save(Map<String, dynamic> state) async {
    _state = state;
  }
}

// ---------------------------------------------------------------------------
// Traffic / logs / insights shapes
// ---------------------------------------------------------------------------

/// One throughput sample for the dashboard chart (Mbps).
class TrafficPoint {
  const TrafficPoint({
    required this.at,
    required this.downloadMbps,
    required this.uploadMbps,
  });

  final DateTime at;
  final double downloadMbps;
  final double uploadMbps;
}

class EngineLogEntry {
  const EngineLogEntry({
    required this.at,
    required this.level,
    required this.message,
    this.count = 1,
    this.lastAt,
  });

  /// First occurrence.
  final DateTime at;
  final String level;
  final String message;

  /// Aggregated occurrences of the same event (same target +
  /// error); repeats merge into one entry instead of flooding
  /// the log / notification sheet.
  final int count;

  /// Most recent occurrence when [count] > 1.
  final DateTime? lastAt;

  DateTime get latestAt => lastAt ?? at;

  /// Kernel (sing-box core) lines carry a [core] / [core-file]
  /// prefix; everything else was logged by the app engine itself.
  bool get isCore =>
      message.startsWith('[core]') || message.startsWith('[core-file]');

  /// Connection events: per-connection dial / outbound lines from
  /// the kernel, plus engine connect/disconnect state changes.
  /// This is the log-center 连接 category (a cross-cutting filter,
  /// most connection events are also kernel lines).
  bool get isConnectionEvent {
    if (isRoutineConnectionError) return true;
    final String m = message.toLowerCase();
    return m.contains('connection: open connection') ||
        m.contains('dial tcp') ||
        m.contains('dial udp') ||
        m.contains('outbound/') ||
        message.contains('已连接') ||
        message.contains('已断开') ||
        message.contains('连接失败') ||
        message.contains('内核启动') ||
        message.contains('内核停止');
  }

  /// Log-center category label: 连接事件 wins over source so a
  /// refused dial reads as a connection event, not generic core.
  String get categoryLabel =>
      isConnectionEvent ? '连接事件' : (isCore ? '内核' : '引擎');

  /// Routine per-connection failures (the peer refused / was
  /// unreachable / timed out). Apps retry these constantly; they
  /// belong in the log, not in notifications or the badge count.
  bool get isRoutineConnectionError {
    if (level != 'error' && level != 'warn') return false;
    final String m = message.toLowerCase();
    if (!m.contains('connection: open connection to') &&
        !m.contains('dial tcp') &&
        !m.contains('dial udp')) {
      return false;
    }
    return m.contains('connection refused') ||
        m.contains('network is unreachable') ||
        m.contains('no route to host') ||
        m.contains('i/o timeout') ||
        m.contains('connection reset by peer') ||
        m.contains('connection timed out');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': at.toIso8601String(),
        'level': level,
        'message': message,
        if (count > 1) 'count': count,
        if (lastAt != null) 'lastAt': lastAt!.toIso8601String(),
      };

  factory EngineLogEntry.fromJson(Map<String, dynamic> json) => EngineLogEntry(
        at: DateTime.tryParse('${json['at']}') ?? DateTime.now(),
        level: '${json['level'] ?? 'info'}',
        message: '${json['message'] ?? ''}',
        count: (json['count'] as num?)?.toInt() ?? 1,
        lastAt: DateTime.tryParse('${json['lastAt'] ?? ''}'),
      );
}

/// Aggregated numbers for the insights page. Everything derives from
/// real kernel traffic events; with no kernel it is all zeros and
/// [hasData] is false so the UI shows an empty state, not fake rows.
class InsightsSnapshot {
  const InsightsSnapshot({
    required this.hasData,
    required this.sessionUplinkBytes,
    required this.sessionDownlinkBytes,
    required this.totalUplinkBytes,
    required this.totalDownlinkBytes,
    required this.todayUplinkBytes,
    required this.todayDownlinkBytes,
    required this.logCount,
    required this.errorCount,
    required this.connectedSince,
  });

  final bool hasData;
  final int sessionUplinkBytes;
  final int sessionDownlinkBytes;

  /// Lifetime totals persisted across runs.
  final int totalUplinkBytes;
  final int totalDownlinkBytes;

  /// Today's per-day bucket (local calendar day).
  final int todayUplinkBytes;
  final int todayDownlinkBytes;
  final int logCount;
  final int errorCount;
  final DateTime? connectedSince;

  int get connectedSeconds => connectedSince == null
      ? 0
      : DateTime.now().difference(connectedSince!).inSeconds;
}

/// Per-outbound hit aggregate from real connection events
/// (CommandConnections): new-connection count + byte deltas.
class OutboundHits {
  const OutboundHits({
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
  });

  final String outbound;
  final String outboundType;
  final String rule;
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;

  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// One live connection aggregated from CommandConnections events:
/// identity (domain/destination/outbound) plus byte totals summed
/// from per-event deltas. Removed when the kernel reports it
/// closed, so the list is the real active set, not history.
class ActiveConnection {
  const ActiveConnection({
    required this.id,
    required this.domain,
    required this.destination,
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.network,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.since,
  });

  final String id;
  final String domain;
  final String destination;
  final String outbound;
  final String outboundType;
  final String rule;
  final String network;
  final int uplinkBytes;
  final int downlinkBytes;
  final DateTime since;

  int get totalBytes => uplinkBytes + downlinkBytes;

  /// Domain when the kernel sniffed one, else the raw destination.
  String get host => domain.isNotEmpty ? domain : destination;
}


/// One destination accumulated over the whole connection session:
/// byte deltas keep counting after individual connections close,
/// so 热门目的地 is a session ranking, not just the live set.
/// Session memory only — cleared when the kernel stops, never
/// persisted (domains are sensitive; no history is kept).
class SessionDestination {
  const SessionDestination({
    required this.host,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.outbounds,
    required this.lastActiveAt,
    required this.liveConnections,
  });

  final String host;

  /// Connections seen this session (new events; an update for an
  /// unseen id counts once, e.g. UI attached mid-session).
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;
  final List<String> outbounds;
  final DateTime lastActiveAt;

  /// Of [connections], how many are still live right now.
  final int liveConnections;

  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// Snapshot of a connection at close time (ring buffer of the most
/// recent ones, session only) so 最近连接 can show what just ended.
class ClosedConnection {
  const ClosedConnection({
    required this.id,
    required this.domain,
    required this.destination,
    required this.outbound,
    required this.outboundType,
    required this.rule,
    required this.network,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.since,
    required this.closedAt,
  });

  final String id;
  final String domain;
  final String destination;
  final String outbound;
  final String outboundType;
  final String rule;
  final String network;
  final int uplinkBytes;
  final int downlinkBytes;
  final DateTime since;
  final DateTime closedAt;

  int get totalBytes => uplinkBytes + downlinkBytes;
  String get host => domain.isNotEmpty ? domain : destination;
}

class _SessionDestinationAcc {
  _SessionDestinationAcc(this.host, this.lastActiveAt);
  final String host;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  final List<String> outbounds = <String>[];
  DateTime lastActiveAt;
  int get totalBytes => uplinkBytes + downlinkBytes;
}

class _ActiveConnectionAcc {
  _ActiveConnectionAcc(this.since);
  final DateTime since;
  String domain = '';
  String destination = '';
  String outbound = '';
  String outboundType = '';
  String rule = '';
  String network = '';
  int uplinkBytes = 0;
  int downlinkBytes = 0;
}

class _HitsAccumulator {
  _HitsAccumulator(this.outbound, this.outboundType, this.rule);
  final String outbound;
  final String outboundType;
  final String rule;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
}

// ---------------------------------------------------------------------------
// Controller
// ---------------------------------------------------------------------------

class EngineController extends ChangeNotifier {
  /// When [app] is provided (the normal wiring), nodes and the active
  /// profile are owned by the data layer ([AppController] /
  /// StoredState) and this controller mirrors them; profile edits
  /// write back through [AppController.setActiveProfile]. The
  /// [store] then only carries engine bookkeeping (traffic totals,
  /// logs). Without [app] everything persists through [store].
  EngineController({
    AppController? app,
    EngineStateStore? store,
    this.startTimeout = const Duration(seconds: 30),
    this.rulesetBudget = const Duration(seconds: 20),
    AssetBytesLoader? bundledAssetLoader,
    DateTime Function()? clock,
    DeviceStateFetcher? deviceStateFetcher,
  })  : _app = app,
        _store = store ?? MemoryEngineStateStore(),
        _clock = clock ?? DateTime.now,
        _deviceStateFetcher = deviceStateFetcher,
        _bundledAssetLoader = bundledAssetLoader ?? _rootBundleLoader {
    _profile = migrateLegacyProfile(
        _app?.state.activeProfile?.clone() ?? defaultProfile());
    if (_app != null) {
      _nodes = List<ProxyNode>.of(_app.visibleNodes);
      _app.addListener(_syncFromApp);
    }
    _subscribeEvents();
  }

  final AppController? _app;
  final EngineStateStore _store;

  /// Injectable clock (per-day traffic buckets, automation windows).
  final DateTime Function() _clock;
  final DeviceStateFetcher? _deviceStateFetcher;

  /// Loads bundled rule-set assets; injectable for tests. Builds
  /// without generated assets throw here and degrade to downloads.
  final AssetBytesLoader _bundledAssetLoader;

  static Future<List<int>> _rootBundleLoader(String key) async {
    final data = await rootBundle.load(key);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Max wait for the kernel to report running/error after the
  /// start request was accepted; past this the UI gets an explicit
  /// timeout error instead of spinning in "启动中" forever.
  final Duration startTimeout;

  /// Max time connect() spends pre-downloading rule-sets. Downloads
  /// continue in the background past the budget; uncached sets are
  /// skipped for this run (see [_profileForCompile]).
  final Duration rulesetBudget;
  bool _writingToApp = false;

  String _settingsFingerprint = '';

  /// Fingerprint of the settings the compiler/platform consume;
  /// a change hot-reloads a running kernel and re-syncs boot prefs.
  String _computeSettingsFingerprint() {
    final AppSettings? s = _app?.settings;
    if (s == null) return '';
    return jsonEncode(<Object?>[
      s.tunStack,
      s.tunMtu,
      s.killSwitchEnabled,
      s.sniffEnabled,
      s.dnsLeakProtection,
      s.ipv6LeakProtection,
      s.webrtcLeakProtection,
      s.dnsRespectRules,
      s.dnsFallbackFilter,
      // DNS advanced (merged into the DNS settings drawer): these
      // are compiler-consumed, so changing them must hot-reload.
      s.dnsEcsSubnet,
      s.dnsCacheCapacity,
      s.dnsDisableCache,
      s.dnsDisableExpire,
      s.dnsReverseMapping,
      s.dnsOptimisticCache,
      s.dnsQueryTimeoutSeconds,
      s.cacheStoreDns,
      s.tlsSkipVerify,
      s.tlsFingerprint,
      s.lanShareEnabled,
      s.lanPort,
      s.lanAuthEnabled,
      s.lanUsername,
      s.lanPassword,
      s.perAppMode,
      s.perAppPackages,
      s.autoConnectOnBoot,
      s.verboseCoreLogs,
      s.urltestIntervalMinutes,
      s.urltestToleranceMs,
      s.failoverCheckIntervalSeconds,
      s.ipv6Mode,
      // Kernel-advanced fields: every CompileOptions input must be
      // here, otherwise editing it while connected silently waits
      // for the next connect despite the UI saying 热重载.
      s.dnsEcsSubnet,
      s.dnsCacheCapacity,
      s.dnsDisableCache,
      s.dnsDisableExpire,
      s.dnsReverseMapping,
      s.dnsOptimisticCache,
      s.dnsQueryTimeoutSeconds,
      s.cacheFileEnabled,
      s.cacheStoreDns,
      s.clashApiEnabled,
      s.clashApiPort,
      s.clashApiSecret,
      s.multiplexEnabled,
      s.multiplexProtocol,
      s.brutalUpMbps,
      s.brutalDownMbps,
      s.tcpFastOpen,
      s.udpFragment,
      s.connectTimeoutSeconds,
      s.networkStrategy,
      s.sniffTimeoutMs,
      s.tlsFragment,
      s.socksInboundPort,
      s.httpInboundPort,
    ]);
  }

  /// Global settings as compiler options (defaults when no app).
  CompileOptions get compileOptions {
    final AppSettings? s = _app?.settings;
    if (s == null) return const CompileOptions();
    return CompileOptions(
      tunStack: s.tunStack,
      tunMtu: s.tunMtu,
      killSwitch: s.killSwitchEnabled,
      sniffEnabled: s.sniffEnabled,
      dnsLeakProtection: s.dnsLeakProtection,
      ipv6LeakProtection: s.ipv6LeakProtection,
      ipv6Mode: s.ipv6Mode,
      webrtcLeakProtection: s.webrtcLeakProtection,
      dnsRespectRules: s.dnsRespectRules,
      // Tri-state resolved against the active scene: auto is off
      // for privacy, on elsewhere; explicit choice wins. A scene
      // switch reloads via the profile change, so auto follows.
      dnsFallbackFilter: s.resolveDnsFallbackFilter(_profile.id),
      tlsSkipVerify: s.tlsSkipVerify,
      tlsFingerprint: s.tlsFingerprint,
      lanShareEnabled: s.lanShareEnabled,
      lanPort: s.lanPort,
      lanAuthEnabled: s.lanAuthEnabled,
      lanUsername: s.lanUsername,
      lanPassword: s.lanPassword,
      perAppMode: s.perAppMode,
      perAppPackages: List<String>.of(s.perAppPackages),
      verboseCoreLogs: s.verboseCoreLogs,
      urltestIntervalMinutes: s.urltestIntervalMinutes,
      urltestToleranceMs: s.urltestToleranceMs,
      failoverCheckIntervalSeconds: s.failoverCheckIntervalSeconds,
      dnsEcsSubnet: s.dnsEcsSubnet,
      dnsCacheCapacity: s.dnsCacheCapacity,
      dnsDisableCache: s.dnsDisableCache,
      dnsDisableExpire: s.dnsDisableExpire,
      dnsReverseMapping: s.dnsReverseMapping,
      dnsOptimisticCache: s.dnsOptimisticCache,
      dnsQueryTimeoutSeconds: s.dnsQueryTimeoutSeconds,
      cacheFileEnabled: s.cacheFileEnabled,
      cacheStoreDns: s.cacheStoreDns,
      clashApiEnabled: s.clashApiEnabled,
      clashApiPort: s.clashApiPort,
      clashApiSecret: s.clashApiSecret,
      multiplexEnabled: s.multiplexEnabled,
      multiplexProtocol: s.multiplexProtocol,
      brutalUpMbps: s.brutalUpMbps,
      brutalDownMbps: s.brutalDownMbps,
      tcpFastOpen: s.tcpFastOpen,
      udpFragment: s.udpFragment,
      connectTimeoutSeconds: s.connectTimeoutSeconds,
      networkStrategy: s.networkStrategy,
      sniffTimeoutMs: s.sniffTimeoutMs,
      tlsFragment: s.tlsFragment,
      socksInboundPort: s.socksInboundPort,
      httpInboundPort: s.httpInboundPort,
    );
  }

  void _syncPlatformSettings() {
    final AppSettings? s = _app?.settings;
    if (s == null) return;
    unawaited(KernelChannel.syncPlatformSettings(
      autoConnectOnBoot: s.autoConnectOnBoot,
      killSwitchEnabled: s.killSwitchEnabled,
    ));
  }

  void _syncFromApp() {
    if (_writingToApp || _app == null) return;
    _nodes = List<ProxyNode>.of(_app.visibleNodes);
    _syncAutomationRules();
    _restartProbeTimers();
    final String fingerprint = _computeSettingsFingerprint();
    if (fingerprint != _settingsFingerprint) {
      final bool first = _settingsFingerprint.isEmpty;
      _settingsFingerprint = fingerprint;
      _syncPlatformSettings();
      if (!first) _reloadIfRunning();
    }
    final RoutingProfile? incoming = _app.state.activeProfile;
    if (incoming != null &&
        jsonEncode(incoming.toJson()) != jsonEncode(_profile.toJson())) {
      _profile = _mergePresetAdditions(migrateLegacyProfile(incoming.clone()));
      _reloadIfRunning();
    }
    notifyListeners();
  }

  void _writeProfileToApp() {
    if (_app == null) return;
    _writingToApp = true;
    try {
      _app.setActiveProfile(_profile.clone());
    } finally {
      _writingToApp = false;
    }
  }

  // -- profile / nodes -------------------------------------------------------

  late RoutingProfile _profile;
  RoutingProfile get profile => _profile;

  String get activePresetId => _profile.id;

  List<RoutingProfile> get presets => presetProfiles();

  List<ProxyNode> _nodes = <ProxyNode>[];
  List<ProxyNode> get nodes => List<ProxyNode>.unmodifiable(_nodes);

  /// Fed by the subscription/data layer whenever nodes change.
  void setNodes(List<ProxyNode> nodes) {
    _nodes = List<ProxyNode>.of(nodes);
    notifyListeners();
    _persist();
  }

  /// Nodes that actually land in [pool] (same membership rules as the
  /// compiler: explicit ids ∪ region filter ∪ includeAll).
  List<ProxyNode> poolMembers(ExitPool pool) {
    final excluded = pool.excludedNodeIds.toSet();
    return poolCandidates(pool)
        .where((node) => !excluded.contains(node.id))
        .toList();
  }

  /// Members before [ExitPool.excludedNodeIds] is applied; the pool
  /// UI lists these so excluded nodes can be restored.
  List<ProxyNode> poolCandidates(ExitPool pool) {
    bool usable(ProxyNode node) =>
        node.protocol != ProxyProtocol.unknown && !node.isInfoNode;
    final Map<String, ProxyNode> byId = <String, ProxyNode>{
      for (final ProxyNode node in _nodes) node.id: node,
    };
    final List<ProxyNode> out = <ProxyNode>[];
    final Set<String> seen = <String>{};
    // Explicit members first, in pool order (Clash group order is
    // meaningful), then dynamic members — same as the compiler.
    for (final String id in pool.nodeIds) {
      final ProxyNode? node = byId[id];
      if (node != null && usable(node) && seen.add(id)) out.add(node);
    }
    final Set<String> regions =
        pool.regionFilter.map((r) => r.toUpperCase()).toSet();
    for (final ProxyNode node in _nodes) {
      if (!usable(node) || seen.contains(node.id)) continue;
      if (pool.includeAll ||
          (node.region != null &&
              regions.contains(node.region!.toUpperCase()))) {
        seen.add(node.id);
        out.add(node);
      }
    }
    return out;
  }

  /// Exclude / restore one node in [poolId] without touching the
  /// pool's region or explicit membership definition.
  void setPoolNodeExcluded(String poolId, String nodeId, bool excluded) {
    _profile = _profile.copyWith(
      pools: _profile.pools.map((pool) {
        if (pool.id != poolId) return pool;
        final ids = List<String>.of(pool.excludedNodeIds);
        if (excluded) {
          if (!ids.contains(nodeId)) ids.add(nodeId);
        } else {
          ids.remove(nodeId);
        }
        return pool.copyWith(
          excludedNodeIds: ids,
          clearSelectedNodeId: excluded && pool.selectedNodeId == nodeId,
        );
      }).toList(),
    );
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// The selector strategy currently governing [poolId] (first policy
  /// bound to it, matching compiler behaviour).
  FlowPolicy? policyForPool(String poolId) {
    for (final policy in _profile.policies) {
      if (policy.poolId == poolId) return policy;
    }
    return null;
  }

  // -- profile editing ---------------------------------------------------------

  /// Switch the whole four-layer wiring to a preset. User assets
  /// that are not part of the scene template — self-made / region /
  /// imported pools, customized purpose pools, user-created
  /// policies and their pool bindings — merge into the target
  /// built-in scene instead of being dropped; see
  /// [_applySceneProfile].
  RoutingProfile? _snapshot;
  DateTime? _snapshotAt;
  bool get hasSnapshot => _snapshot != null;
  String? get snapshotName => _snapshot?.name;
  DateTime? get snapshotAt => _snapshotAt;

  /// Restores the profile kept before the last preset switch
  /// (the current one becomes the new snapshot, so it toggles).
  void rollbackSnapshot() {
    final RoutingProfile? snap = _snapshot;
    if (snap == null) return;
    _snapshot = _profile;
    _snapshotAt = DateTime.now();
    _profile = snap;
    _log('info', '已回滚到快照方案：${_profile.name}');
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Applies the scene/preset [presetId] immediately. Searches
  /// built-in presets AND user scenes （我的场景） — the dashboard
  /// scene chips pass both kinds through here, and a user-scene id
  /// previously matched nothing, so the tap silently did nothing
  /// while the UI toasted success. Returns whether the profile
  /// actually changed, so callers never claim a switch that did
  /// not happen. Re-selecting the current scene re-applies it
  /// (resetting in-place edits) instead of being swallowed.
  bool selectPreset(String presetId) {
    RoutingProfile? next;
    var isBuiltin = false;
    for (final preset in presetProfiles()) {
      if (preset.id == presetId) {
        next = preset;
        isBuiltin = true;
      }
    }
    if (next == null) {
      for (final scene in userScenarios) {
        if (scene.id == presetId) next = scene.clone();
      }
    }
    if (next == null) {
      _log('warn', '场景切换失败：未找到场景 $presetId');
      return false;
    }
    if (presetId == _profile.id &&
        jsonEncode(next.toJson()) == jsonEncode(_profile.toJson())) {
      return false;
    }
    // Built-in scenes are templates: user pools / custom policies
    // merge in. A user scene is a saved snapshot and applies
    // exactly as saved.
    _applySceneProfile(next, mergeUserAssets: isBuiltin);
    return _profile.id == presetId;
  }

  /// Drops binding references to pools that no longer exist.
  PolicyPoolBinding _sanitizeBinding(
    PolicyPoolBinding binding,
    Set<String> poolIds,
  ) =>
      PolicyPoolBinding(
        poolId: poolIds.contains(binding.poolId) ? binding.poolId : null,
        chainPoolId:
            poolIds.contains(binding.chainPoolId) ? binding.chainPoolId : null,
        fallbackPoolId: poolIds.contains(binding.fallbackPoolId)
            ? binding.fallbackPoolId
            : null,
        fallbackDirect: binding.fallbackDirect,
      );

  /// Applies a scene/preset wiring: snapshot for rollback, custom
  /// rules carry over, cached rule-set copies and user-added
  /// single sets survive.
  ///
  /// With [mergeUserAssets] (built-in scene templates), assets the
  /// template does not own merge into the target instead of being
  /// dropped:
  ///  - every non-built-in pool (self-made / region / chain /
  ///    subscription-imported), plus customized purpose pools the
  ///    target scene does not preset (minimal / global / direct)
  ///    and any pool a preserved binding still references;
  ///    pristine purpose pools are dropped and recreated fresh by
  ///    the next multi-pool scene, so passing through 极简 does not
  ///    accumulate unbound urltest groups;
  ///  - built-in pools present in both wirings keep the user's
  ///    full definition (membership, exclusions, selector, pick),
  ///    and a legacy single-pool wiring splits its `pool-proxy`
  ///    membership into the new purpose pools;
  ///  - a scene policy the user had bound to their own pool (or
  ///    given a chain / fallback pool) keeps that binding, a
  ///    user-pool final exit stays final in non-direct scenes, and
  ///    user-created policies (`pol-*`, incl. custom rule-set
  ///    policies) carry over with their bindings and rule-sets,
  ///    ahead of the scene categories.
  ///
  /// Without it (user scenes), the saved wiring applies exactly;
  /// only the historical selector-pick carry-over by pool id and
  /// the custom-rules / rule-set-cache survival above apply.
  void _applySceneProfile(
    RoutingProfile next, {
    bool mergeUserAssets = false,
  }) {
    // Keep a snapshot so applying a scene is reversible.
    _snapshot = _profile;
    _snapshotAt = DateTime.now();
    final RoutingProfile old = _profile;

    final Map<String, ExitPool> oldPoolsById = <String, ExitPool>{
      for (final ExitPool pool in old.pools) pool.id: pool,
    };
    final Set<String> nextPoolIds =
        next.pools.map((ExitPool pool) => pool.id).toSet();
    final Set<String> nextPolicyIds =
        next.policies.map((FlowPolicy policy) => policy.id).toSet();
    final List<FlowPolicy> preservedPolicies = mergeUserAssets
        ? old.policies
            .where((FlowPolicy policy) =>
                policy.id.startsWith('pol-') &&
                !nextPolicyIds.contains(policy.id))
            .toList()
        : <FlowPolicy>[];
    // Pools a preserved binding still references must survive even
    // when pristine built-ins: a custom policy's pool, and the
    // chain / fallback / final pools the user attached to scene
    // policies (the template itself never sets those).
    final Set<String> referencedPoolIds = <String>{
      for (final FlowPolicy policy in preservedPolicies)
        ...<String?>[policy.poolId, policy.chainPoolId, policy.fallbackPoolId]
            .whereType<String>(),
      if (mergeUserAssets)
        for (final FlowPolicy policy in old.policies)
          ...<String?>[policy.chainPoolId, policy.fallbackPoolId]
              .whereType<String>(),
      if (mergeUserAssets && !old.finalDirect && old.finalPoolId != null)
        old.finalPoolId!,
      if (mergeUserAssets)
        for (final PolicyPoolBinding binding
            in old.preservedPolicyBindings.values)
          ...<String?>[
            binding.poolId,
            binding.chainPoolId,
            binding.fallbackPoolId
          ].whereType<String>(),
      if (mergeUserAssets && old.preservedFinalPoolId != null)
        old.preservedFinalPoolId!,
    };
    final bool oldHasPurposePool = old.pools.any((ExitPool pool) =>
        isBuiltinPoolId(pool.id) && pool.id != kFallbackPoolId);
    final ExitPool? oldFallback = old.poolById(kFallbackPoolId);

    final List<ExitPool> pools = <ExitPool>[];
    for (final ExitPool pool in next.pools) {
      final ExitPool? oldPool = oldPoolsById[pool.id];
      if (oldPool != null && mergeUserAssets) {
        // The user's edited definition wins over the template's.
        pools.add(oldPool);
      } else if (oldPool != null) {
        pools.add(pool.copyWith(
          selectorType: oldPool.selectorType,
          selectedNodeId: oldPool.selectedNodeId,
          clearSelectedNodeId: oldPool.selectedNodeId == null,
        ));
      } else if (mergeUserAssets &&
          isBuiltinPoolId(pool.id) &&
          pool.id != kFallbackPoolId &&
          !oldHasPurposePool &&
          oldFallback != null) {
        // Legacy single-pool wiring: purpose pools inherit the
        // shared pool's membership and pick, so the split does
        // not silently widen a narrowed exit to every node.
        pools.add(
            inheritPoolMembership(oldFallback, id: pool.id, name: pool.name));
      } else {
        pools.add(pool);
      }
    }
    if (mergeUserAssets) {
      for (final ExitPool oldPool in old.pools) {
        if (nextPoolIds.contains(oldPool.id)) continue;
        if (!isBuiltinPoolId(oldPool.id) ||
            isCustomizedBuiltinPool(oldPool) ||
            referencedPoolIds.contains(oldPool.id)) {
          pools.add(oldPool);
        }
      }
    }
    final Set<String> poolIds = pools.map((ExitPool pool) => pool.id).toSet();

    final Map<String, FlowPolicy> carry = <String, FlowPolicy>{};
    final Map<String, FlowPolicy> oldPoliciesById = <String, FlowPolicy>{};
    for (final FlowPolicy policy in old.policies) {
      oldPoliciesById[policy.id] = policy;
      if (policy.poolId != null) {
        carry.putIfAbsent(policy.poolId!, () => policy);
      }
    }
    // The user wiring of one policy: a binding to a user pool,
    // plus any chain / fallback exit (templates set neither).
    PolicyPoolBinding bindingOf(FlowPolicy policy) => PolicyPoolBinding(
          poolId: policy.poolId != null && !isBuiltinPoolId(policy.poolId!)
              ? policy.poolId
              : null,
          chainPoolId: policy.chainPoolId,
          fallbackPoolId: policy.fallbackDirect ? null : policy.fallbackPoolId,
          fallbackDirect: policy.fallbackDirect,
        );
    final List<FlowPolicy> policies = <FlowPolicy>[];
    for (final FlowPolicy policy in next.policies) {
      FlowPolicy out = policy;
      final FlowPolicy? oldPolicy = oldPoliciesById[policy.id];
      if (mergeUserAssets) {
        // Bindings to user pools are user wiring, not scene
        // wiring: they survive the template swap, including via
        // the stash when an intermediate scene had no such
        // policy. A live policy with no user binding wins over a
        // stale stash entry (the user rebound it on purpose).
        final PolicyPoolBinding? binding = oldPolicy != null
            ? bindingOf(oldPolicy)
            : old.preservedPolicyBindings[policy.id];
        if (binding != null) {
          if (binding.poolId != null && poolIds.contains(binding.poolId)) {
            out = out.copyWith(poolId: binding.poolId);
          }
          if (binding.chainPoolId != null &&
              poolIds.contains(binding.chainPoolId)) {
            out = out.copyWith(chainPoolId: binding.chainPoolId);
          }
          if (binding.fallbackDirect) {
            out = out
                .copyWith(clearFallback: true)
                .copyWith(fallbackDirect: true);
          } else if (binding.fallbackPoolId != null &&
              poolIds.contains(binding.fallbackPoolId)) {
            out = out.copyWith(
              fallbackPoolId: binding.fallbackPoolId,
              fallbackDirect: false,
            );
          }
        }
      }
      // Only a manual node pick carries over; the scene's own
      // selector (e.g. 游戏智能） must not be overwritten by
      // whatever the previous scene used for the shared pool.
      // The same policy's own pick wins over another policy that
      // happened to share its pool.
      for (final FlowPolicy? candidate in <FlowPolicy?>[
        oldPolicy,
        out.poolId == null ? null : carry[out.poolId],
      ]) {
        if (candidate != null &&
            candidate.selectorType == SelectorType.manual) {
          out = out.copyWith(
            selectorType: SelectorType.manual,
            selectedNodeId: candidate.selectedNodeId,
            clearSelectedNodeId: candidate.selectedNodeId == null,
          );
          break;
        }
      }
      policies.add(out);
    }

    // Stash the user bindings of policies the target scene does
    // not contain, and carry earlier stash entries forward while
    // their policy is still absent. Entries pointing at pools
    // that did not survive (deleted) are dropped field by field.
    final Map<String, PolicyPoolBinding> stash = <String, PolicyPoolBinding>{};
    if (mergeUserAssets) {
      for (final MapEntry<String, PolicyPoolBinding> entry
          in old.preservedPolicyBindings.entries) {
        if (oldPoliciesById.containsKey(entry.key) ||
            nextPolicyIds.contains(entry.key)) {
          continue;
        }
        stash[entry.key] = entry.value;
      }
      for (final FlowPolicy policy in old.policies) {
        if (nextPolicyIds.contains(policy.id) || policy.id.startsWith('pol-')) {
          continue;
        }
        final PolicyPoolBinding binding = bindingOf(policy);
        if (!binding.isEmpty) stash[policy.id] = binding;
      }
      for (final String key in stash.keys.toList()) {
        final PolicyPoolBinding sanitized =
            _sanitizeBinding(stash[key]!, poolIds);
        if (sanitized.isEmpty) {
          stash.remove(key);
        } else {
          stash[key] = sanitized;
        }
      }
    }

    // A user-pool final exit stays final unless the target scene
    // is final-direct by design （流媒体 / 工作 / 全部直连）; then it
    // is stashed and restored by the next non-direct scene. The
    // pool itself is preserved either way.
    String? finalPoolId = next.finalPoolId;
    String? preservedFinalPoolId;
    if (mergeUserAssets) {
      final String? candidate = (!old.finalDirect &&
              old.finalPoolId != null &&
              !isBuiltinPoolId(old.finalPoolId!))
          ? old.finalPoolId
          : old.preservedFinalPoolId;
      if (candidate != null && poolIds.contains(candidate)) {
        if (next.finalDirect) {
          preservedFinalPoolId = candidate;
        } else {
          finalPoolId = candidate;
        }
      }
    }

    final Set<String> nextTags = next.ruleSets.map((r) => r.tag).toSet();
    final Set<String> preservedTags = <String>{
      for (final FlowPolicy policy in preservedPolicies)
        ...policy.flowClass.ruleSetTags,
    };
    _profile = next.copyWith(
      pools: pools,
      policies: <FlowPolicy>[...preservedPolicies, ...policies],
      // Keep locally cached rule-set copies across preset switches.
      ruleSets: next.ruleSets.map((ref) {
        final sourced = rulesetUrlFor(
          old.rulesetSource,
          ref.tag,
          customTemplate: old.customRulesetTemplate,
        );
        var out = sourced == null ? ref : ref.copyWith(url: sourced);
        for (final oldRef in old.ruleSets) {
          if (oldRef.tag == ref.tag && oldRef.path != null) {
            out = out.copyWith(
              path: oldRef.path,
              version: oldRef.version,
              updatedAt: oldRef.updatedAt,
              sizeBytes: oldRef.sizeBytes,
              lastSource: oldRef.lastSource,
            );
          }
        }
        return out;
      }).toList()
        // User-added single sets survive preset switches too, as
        // do sets a preserved custom policy still references.
        ..addAll(old.ruleSets.where((r) =>
            !nextTags.contains(r.tag) &&
            (r.sourceId == 'custom-single' ||
                preservedTags.contains(r.logicalTag)))),
      finalPoolId: finalPoolId,
      finalDirect: next.finalDirect,
      preservedPolicyBindings:
          mergeUserAssets ? stash : next.preservedPolicyBindings,
      preservedFinalPoolId: preservedFinalPoolId,
      clearPreservedFinalPoolId:
          mergeUserAssets && preservedFinalPoolId == null,
      customRules: old.customRules,
      rulesetSource: old.rulesetSource,
      enabledRulesetSources: old.enabledRulesetSources,
      customRulesetTemplate: old.customRulesetTemplate,
    );
    _log('info', '已切换场景方案：${_profile.name}');
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Edit how [poolId] picks its node: auto (urltest) / manual
  /// (selector with [selectedNodeId]) / failover / loadBalance.
  /// Applies to every policy bound to the pool.
  void setPoolSelector(
    String poolId, {
    required SelectorType selectorType,
    String? selectedNodeId,
  }) {
    _profile = _profile.copyWith(
      pools: _profile.pools
          .map((pool) => pool.id == poolId
              ? pool.copyWith(
                  selectorType: selectorType,
                  selectedNodeId: selectedNodeId,
                  clearSelectedNodeId: selectedNodeId == null,
                )
              : pool)
          .toList(),
      policies: _profile.policies.map((policy) {
        if (policy.poolId != poolId) return policy;
        return policy.copyWith(
          selectorType: selectorType,
          selectedNodeId: selectedNodeId,
          clearSelectedNodeId: selectedNodeId == null,
        );
      }).toList(),
    );
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Enables/disables every policy bound to [poolId] (代理页分组
  /// 开关； the pool itself stays editable while disabled).
  void setPoolPoliciesEnabled(String poolId, bool enabled) {
    _profile = _profile.copyWith(
      policies: _profile.policies
          .map((policy) => policy.poolId == poolId
              ? policy.copyWith(enabled: enabled)
              : policy)
          .toList(),
    );
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// External config inputs changed (e.g. node detours stored in
  /// the data layer): hot-reload the kernel when running.
  void notifyExternalConfigChange() => _reloadIfRunning();

  /// Category-level adjustment: toggles every source variant of the
  /// logical category. Sources that had all their sets checked drop
  /// to the partial state (see [sourceSelection]).
  void setRuleSetEnabled(String tag, bool enabled) {
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) => r.logicalTag == tag ? r.copyWith(enabled: enabled) : r)
          .toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// One-tap recommended plan for the current scene (enabled
  /// policies' sets + 「我的推荐」 pins), computed without applying
  /// so the rule-set page can show the diff on the card.
  RecommendedEnablePlan get recommendedRulesetPlan =>
      planRecommendedEnable(_profile);

  /// Enables exactly the recommended sets for the current scene
  /// and disables the rest. Returns a human summary. Newly enabled
  /// sets without a local copy are fetched in the background
  /// (connect also backfills, so a failed fetch is not fatal).
  String enableRecommendedRuleSets() {
    final RecommendedEnablePlan plan = recommendedRulesetPlan;
    if (plan.isNoop) return plan.summary;
    _profile = applyRecommendedEnable(_profile);
    final String message =
        '已按「${plan.sceneName}」启用推荐规则集：启用 ${plan.toEnable.length} 个、'
        '关闭 ${plan.toDisable.length} 个'
        '${plan.missingTags.isEmpty ? '' : '（${plan.missingTags.length} 个被引用但未添加）'}';
    _log('info', message);
    _persist();
    notifyListeners();
    _reloadIfRunning();
    if (plan.toEnable.isNotEmpty) {
      unawaited(updateRuleSets(force: false));
    }
    return message;
  }

  /// Pins/unpins a set (logical tag) into 「我的推荐」: pinned sets
  /// stay enabled under one-tap recommended enablement in every
  /// scene, even when the scene's policies do not reference them.
  void setRuleSetMyRecommended(String tag, bool pinned) {
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) =>
              r.logicalTag == tag ? r.copyWith(myRecommended: pinned) : r)
          .toList(),
    );
    _persist();
    notifyListeners();
  }

  /// Rule-set diff the scene-switch prompt shows before applying
  /// [presetId]: current profile vs the preset as [selectPreset]
  /// would land it (user-added custom sets carry over, so they do
  /// not show as removed). Returns null for an unknown preset.
  /// Pair with [RulesetProfileDiff.describe] for the dialog body.
  ({RulesetProfileDiff diff, RoutingProfile target})? rulesetDiffForPreset(
      String presetId) {
    RoutingProfile? next;
    for (final preset in presetProfiles()) {
      if (preset.id == presetId) next = preset;
    }
    if (next == null) return null;
    final Set<String> nextTags = next.ruleSets.map((r) => r.tag).toSet();
    final RoutingProfile target = next.copyWith(
      ruleSets: <RuleSetRef>[
        ...next.ruleSets,
        ..._profile.ruleSets.where((r) =>
            r.sourceId == customSingleSourceId && !nextTags.contains(r.tag)),
      ],
    );
    return (diff: diffRuleSets(_profile, target), target: target);
  }

  /// Templates captured from subscription strategy imports,
  /// shown in the strategy template list next to the presets.
  List<SubscriptionTemplate> get subscriptionTemplates =>
      _app?.subscriptionTemplates ?? const <SubscriptionTemplate>[];

  bool templateSourceDeleted(SubscriptionTemplate template) =>
      _app?.templateSourceDeleted(template) ?? false;

  /// Applies a subscription template snapshot (snapshot kept for
  /// rollback, same as importing a template profile).
  void applySubscriptionTemplate(SubscriptionTemplate template) {
    importProfile(template.profile.clone());
  }

  void deleteSubscriptionTemplate(String templateId) {
    _app?.deleteSubscriptionTemplate(templateId);
    notifyListeners();
  }

  /// User-saved scenes （我的场景）, newest first.
  List<RoutingProfile> get userScenarios =>
      _app?.userScenarios ?? const <RoutingProfile>[];

  /// Saves the current wiring as a user scene named [name].
  /// Returns the saved profile (null without the data layer).
  RoutingProfile? saveCurrentAsScenario(String name) {
    final AppController? app = _app;
    if (app == null) return null;
    final String trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final RoutingProfile saved = _profile.clone().copyWith(
          id: 'user-scene-${DateTime.now().microsecondsSinceEpoch}',
          name: trimmed,
          description: '我的场景',
        );
    app.saveUserScenario(saved);
    _log('info', '已保存我的场景：$trimmed');
    notifyListeners();
    return saved;
  }

  /// Applies a saved user scene exactly as saved (no user-asset
  /// merge: the snapshot already contains the pools and policies
  /// it was saved with, and re-applying it resets later edits).
  bool applyUserScenario(RoutingProfile scene) {
    if (scene.id == _profile.id &&
        jsonEncode(scene.toJson()) == jsonEncode(_profile.toJson())) {
      return false;
    }
    _applySceneProfile(scene.clone());
    return _profile.id == scene.id;
  }

  void deleteUserScenario(String scenarioId) {
    _app?.deleteUserScenario(scenarioId);
    notifyListeners();
  }

  /// Imports a template profile, keeping a snapshot for rollback.
  void importProfile(RoutingProfile profile) {
    _snapshot = _profile;
    _snapshotAt = DateTime.now();
    _profile = profile;
    _log('info', '已导入策略模板：${_profile.name}');
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Imports nodes bundled in a template export as manual nodes
  /// (subscription linkage stripped: the source subscription does
  /// not exist on this install). Returns how many were imported.
  int importTemplateNodes(List<ProxyNode> nodes) {
    final AppController? app = _app;
    if (app == null) return 0;
    var count = 0;
    for (final ProxyNode node in nodes) {
      app.addManualNode(ProxyNode(
        id: node.id,
        name: node.name,
        protocol: node.protocol,
        server: node.server,
        port: node.port,
        password: node.password,
        uuid: node.uuid,
        method: node.method,
        region: node.region,
        tags: List<String>.of(node.tags),
        options: Map<String, dynamic>.of(node.options),
      ));
      count++;
    }
    if (count > 0) _log('info', '已随模板导入 $count 个节点');
    return count;
  }

  /// Applies an edited profile wholesale (strategy page editors).
  void applyProfile(RoutingProfile profile) {
    _profile = profile;
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void updatePolicy(
    String policyId, {
    String? name,
    String? poolId,
    SelectorType? selectorType,
    FlowAction? action,
    int? priority,
    List<String>? ruleSetTags,
  }) {
    _profile = _profile.copyWith(
      policies: _profile.policies
          .map((p) => p.id == policyId
              ? p.copyWith(
                  name: name,
                  poolId: poolId,
                  selectorType: selectorType,
                  action: action,
                  priority: priority,
                  flowClass: ruleSetTags == null
                      ? null
                      : p.flowClass.copyWith(ruleSetTags: ruleSetTags),
                )
              : p)
          .toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void deletePolicy(String policyId) {
    _profile = _profile.copyWith(
      policies: _profile.policies.where((p) => p.id != policyId).toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Creates a route policy from a new flow class, bound to the
  /// default pool; inserted before the catch-all.
  void addClassPolicy(String name, List<String> domainSuffixes) {
    addFlowClassPolicy(FlowClass(
      id: 'class-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      domainSuffixes: domainSuffixes,
    ));
  }

  void addFlowClassPolicy(FlowClass flowClass) {
    final String id = 'pol-${DateTime.now().millisecondsSinceEpoch}';
    final policy = FlowPolicy(
      id: id,
      name: flowClass.name,
      flowClass: flowClass,
      poolId: _profile.pools.isEmpty ? null : _profile.pools.first.id,
    );
    final policies = List<FlowPolicy>.of(_profile.policies);
    final int catchAll = policies.lastIndexWhere(
      (p) =>
          p.flowClass.domains.isEmpty &&
          p.flowClass.domainSuffixes.isEmpty &&
          p.flowClass.ruleSetTags.isEmpty,
    );
    if (catchAll >= 0) {
      policies.insert(catchAll, policy);
    } else {
      policies.add(policy);
    }
    _profile = _profile.copyWith(policies: policies);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void updateFlowClass(
    String policyId, {
    String? name,
    List<String>? domainSuffixes,
    FlowClass? flowClass,
  }) {
    _profile = _profile.copyWith(
      policies: _profile.policies.map((p) {
        if (p.id != policyId) return p;
        final FlowClass old = p.flowClass;
        return p.copyWith(
          flowClass: flowClass ??
              old.copyWith(name: name, domainSuffixes: domainSuffixes),
        );
      }).toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void reorderPolicies(List<String> orderedIds) {
    final byId = <String, FlowPolicy>{
      for (final FlowPolicy p in _profile.policies) p.id: p,
    };
    final reordered = <FlowPolicy>[
      for (final String id in orderedIds)
        if (byId[id] != null) byId[id]!,
      for (final FlowPolicy p in _profile.policies)
        if (!orderedIds.contains(p.id)) p,
    ];
    _profile = _profile.copyWith(policies: reordered);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void upsertPool(ExitPool pool) {
    final pools = List<ExitPool>.of(_profile.pools);
    final int index = pools.indexWhere((p) => p.id == pool.id);
    if (index >= 0) {
      pools[index] = pool;
    } else {
      pools.add(pool);
    }
    _profile = _profile.copyWith(pools: pools);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Returns false when a policy still references the pool.
  bool deletePool(String poolId) {
    if (_profile.policies.any((p) =>
        p.poolId == poolId ||
        p.chainPoolId == poolId ||
        p.fallbackPoolId == poolId)) {
      return false;
    }
    if (!_profile.finalDirect && _profile.finalPoolId == poolId) {
      return false;
    }
    _profile = _profile.copyWith(
      pools: _profile.pools.where((p) => p.id != poolId).toList(),
      // Stashed bindings to the deleted pool go with it.
      preservedPolicyBindings: <String, PolicyPoolBinding>{
        for (final MapEntry<String, PolicyPoolBinding> e
            in _profile.preservedPolicyBindings.entries)
          if (!_sanitizeBinding(
                  e.value,
                  _profile.pools
                      .map((ExitPool pool) => pool.id)
                      .where((String id) => id != poolId)
                      .toSet())
              .isEmpty)
            e.key: _sanitizeBinding(
                e.value,
                _profile.pools
                    .map((ExitPool pool) => pool.id)
                    .where((String id) => id != poolId)
                    .toSet()),
      },
      clearPreservedFinalPoolId: _profile.preservedFinalPoolId == poolId,
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
    return true;
  }

  void upsertRuleSet(RuleSetRef ref) {
    final sets = List<RuleSetRef>.of(_profile.ruleSets);
    final int index = sets.indexWhere((r) => r.tag == ref.tag);
    if (index >= 0) {
      sets[index] = ref;
    } else {
      sets.add(ref);
    }
    _profile = _profile.copyWith(ruleSets: sets);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  /// Delete a rule-set. [tag] may be a logical tag: every variant
  /// goes, the tag is unbound from all flow classes, and a policy
  /// auto-created for this set alone (now condition-less) is
  /// removed with it. An exact variant tag (`x@source`) deletes
  /// only that variant and keeps the binding.
  void deleteRuleSet(String tag) {
    if (tag.contains('@')) {
      _profile = _profile.copyWith(
        ruleSets: _profile.ruleSets.where((r) => r.tag != tag).toList(),
      );
    } else {
      final removedNames = <String>{
        for (final r in _profile.ruleSets)
          if (r.logicalTag == tag && r.displayName != null) r.displayName!,
      };
      final policies = <FlowPolicy>[];
      for (final policy in _profile.policies) {
        if (!policy.flowClass.ruleSetTags.contains(tag)) {
          policies.add(policy);
          continue;
        }
        final unbound = policy.copyWith(
          flowClass: policy.flowClass.copyWith(
            ruleSetTags:
                policy.flowClass.ruleSetTags.where((t) => t != tag).toList(),
          ),
        );
        final bool autoCreated = policy.id.startsWith('pol-custom-') ||
            removedNames.contains(policy.name);
        if (autoCreated && unbound.flowClass.isCatchAll) continue;
        policies.add(unbound);
      }
      _profile = _profile.copyWith(
        ruleSets: _profile.ruleSets.where((r) => r.logicalTag != tag).toList(),
        policies: policies,
      );
    }
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  // -- custom rules ------------------------------------------------------------

  void addCustomRule(String value, FlowActionType action) {
    final v = value.trim();
    if (v.isEmpty) return;
    _profile = _profile.copyWith(customRules: <CustomRule>[
      ..._profile.customRules,
      CustomRule(
        id: 'custom-${DateTime.now().millisecondsSinceEpoch}',
        value: v,
        action: action,
      ),
    ]);
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void setCustomRuleEnabled(String id, bool enabled) {
    _profile = _profile.copyWith(
      customRules: _profile.customRules
          .map((r) => r.id == id ? r.copyWith(enabled: enabled) : r)
          .toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void deleteCustomRule(String id) {
    _profile = _profile.copyWith(
      customRules: _profile.customRules.where((r) => r.id != id).toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  // -- rule-set source ---------------------------------------------------------

  /// Logical categories no enabled source publishes. User-added
  /// single sets are excluded: no source publishes them by design,
  /// and flagging them unsupported would be a false alarm.
  List<String> get unsupportedRuleSetTags {
    final logical = <String>{
      for (final r in _profile.ruleSets)
        if (r.sourceId != 'custom-single') r.logicalTag,
    };
    return logical
        .where((tag) => !_profile.enabledRulesetSources.any((source) =>
            sourceSupports(source, tag,
                customTemplate: _profile.customRulesetTemplate)))
        .toList();
  }

  int supportedCountFor(String source) {
    final logical = <String>{
      for (final r in _profile.ruleSets)
        if (r.sourceId != 'custom-single') r.logicalTag,
    };
    return logical
        .where((tag) => sourceSupports(source, tag,
            customTemplate: _profile.customRulesetTemplate))
        .length;
  }

  DateTime? sourceUpdatedAt(String source) {
    DateTime? latest;
    for (final r in _profile.ruleSets.where((r) => r.sourceId == source)) {
      final at = r.updatedAt;
      if (at != null && (latest == null || at.isAfter(latest))) latest = at;
    }
    return latest;
  }

  /// Selection state of one source over its subordinate rule-sets:
  /// [total] categories it publishes, [selected] of them checked.
  /// selected == total is fully on, 0 < selected < total is the
  /// partial state (some categories adjusted individually).
  ({int selected, int total}) sourceSelection(String source) {
    final total = supportedCountFor(source);
    if (!_profile.enabledRulesetSources.contains(source)) {
      return (selected: 0, total: total);
    }
    final selected = <String>{
      for (final r in _profile.ruleSets)
        if (r.sourceId == source &&
            r.enabled &&
            sourceSupports(source, r.logicalTag,
                customTemplate: _profile.customRulesetTemplate))
          r.logicalTag,
    }.length;
    return (selected: selected, total: total);
  }

  /// Rebuild per-source variants from the logical categories.
  /// Per-variant (source x category) check state is preserved, so a
  /// category adjusted individually stays adjusted across rebuilds
  /// and restarts; caches survive when the variant URL is unchanged.
  /// [selectAllSource] checks every subordinate set of that source
  /// (turning a source on selects all of its rules).
  List<RuleSetRef> _rebuildVariants(
    List<RuleSetRef> current,
    List<String> enabledSources, {
    String? customTemplate,
    String? selectAllSource,
  }) {
    final logicalTags = <String>{};
    final logicalEnabled = <String, bool>{};
    final passthrough = <RuleSetRef>[];
    for (final r in current) {
      // User-added single sets (paste-link / recommended) are never
      // rebuilt from a source template — even when their tag looks
      // like a preset category (geosite-xxx), rebuilding would
      // silently replace the user's URL with a source variant or
      // drop the set altogether.
      if (r.sourceId == 'custom-single' ||
          logicalCategoryOf(r.logicalTag) == null) {
        passthrough.add(r);
      } else {
        logicalTags.add(r.logicalTag);
        logicalEnabled[r.logicalTag] =
            (logicalEnabled[r.logicalTag] ?? false) || r.enabled;
      }
    }
    final out = <RuleSetRef>[...passthrough];
    for (final logical in logicalTags) {
      var any = false;
      for (final source in enabledSources) {
        final url =
            rulesetUrlFor(source, logical, customTemplate: customTemplate);
        if (url == null) continue;
        any = true;
        final tag =
            source == RulesetSource.sagernet ? logical : '$logical@$source';
        RuleSetRef? old;
        RuleSetRef? sameTag;
        for (final r in current) {
          if (r.tag == tag && r.url == url) old = r;
          if (r.tag == tag) sameTag = r;
        }
        out.add(RuleSetRef(
          tag: tag,
          url: url,
          path: old?.path,
          version: old?.version,
          updatedAt: old?.updatedAt,
          sizeBytes: old?.sizeBytes,
          lastSource: old?.lastSource,
          // Source switched on: check all its subordinate rules.
          // Otherwise keep this variant's own check state (partial
          // selection); a brand-new variant follows the category.
          enabled: source == selectAllSource
              ? true
              : (sameTag?.enabled ?? logicalEnabled[logical] ?? true),
          sourceId: source,
          displayName: old?.displayName ?? sameTag?.displayName,
          entryCount: old?.entryCount,
          lastError: old?.lastError,
        ));
      }
      if (!any) {
        // No enabled source publishes it: keep the previous variant
        // (flagged unsupported in the UI) but unchecked, so turning
        // a source off sync-cancels all of its subordinate rules.
        out.addAll(current
            .where((r) => r.logicalTag == logical)
            .map((r) => r.copyWith(enabled: false)));
      }
    }
    return out;
  }

  /// Toggle one source independently; several may stay enabled and
  /// their sets merge per category. Turning a source on checks all
  /// of its subordinate rule-sets (also from the partial state);
  /// turning it off sync-cancels them. Categories can afterwards
  /// be adjusted individually, which puts the source into the
  /// partial state. Newly added variants download.
  Future<String> setRulesetSourceEnabled(
    String source,
    bool enabled, {
    String? customTemplate,
  }) async {
    final sources = List<String>.of(_profile.enabledRulesetSources);
    if (enabled && !sources.contains(source)) sources.add(source);
    if (!enabled) sources.remove(source);
    if (sources.isEmpty) return '至少保留一个规则集来源';
    final template = customTemplate ?? _profile.customRulesetTemplate;
    _profile = _profile.copyWith(
      enabledRulesetSources: sources,
      rulesetSource: sources.first,
      customRulesetTemplate: template,
      ruleSets: _rebuildVariants(
        _profile.ruleSets,
        sources,
        customTemplate: template,
        selectAllSource: enabled ? source : null,
      ),
    );
    _persist();
    notifyListeners();
    final selection = sourceSelection(source);
    _log(
        'info',
        '规则集来源 ${RulesetSource.labels[source] ?? source} '
            '${enabled ? '已开启，下属规则已全部勾选（${selection.selected}/${selection.total}）' : '已关闭，下属规则已同步取消'}'
            '（当前 ${sources.length} 个来源）');
    if (enabled) return updateRuleSets(force: false, sourceId: source);
    _reloadIfRunning();
    return '来源已关闭，下属规则已同步取消';
  }

  /// Single-source switch (the source picker's model): exactly
  /// one source stays enabled — [source] — and its subordinate
  /// rule-sets are all checked, other sources' variants are
  /// sync-cancelled by the rebuild. Atomic: disabling the old
  /// source first would trip the at-least-one guard and leave
  /// two sources enabled.
  Future<String> switchRulesetSource(
    String source, {
    String? customTemplate,
  }) async {
    final template = customTemplate ?? _profile.customRulesetTemplate;
    _profile = _profile.copyWith(
      enabledRulesetSources: <String>[source],
      rulesetSource: source,
      customRulesetTemplate: template,
      ruleSets: _rebuildVariants(
        _profile.ruleSets,
        <String>[source],
        customTemplate: template,
        selectAllSource: source,
      ),
    );
    _persist();
    notifyListeners();
    final selection = sourceSelection(source);
    _log(
        'info',
        '规则集来源已切换为 ${RulesetSource.labels[source] ?? source}，'
            '下属规则已全部勾选（${selection.selected}/${selection.total}）');
    return updateRuleSets(force: false, sourceId: source);
  }

  void setPolicyEnabled(String policyId, bool enabled) {
    // Enabling a policy also enables the rule-sets it references
    // (optional preset categories ship disabled together).
    final tags = <String>{
      for (final p in _profile.policies)
        if (p.id == policyId) ...p.flowClass.ruleSetTags,
    };
    _profile = _profile.copyWith(
      policies: _profile.policies
          .map((p) => p.id == policyId ? p.copyWith(enabled: enabled) : p)
          .toList(),
      ruleSets: enabled
          ? _profile.ruleSets
              .map((r) => tags.contains(r.logicalTag) && !r.enabled
                  ? r.copyWith(enabled: true)
                  : r)
              .toList()
          : _profile.ruleSets,
    );
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Replace the profile wholesale (imported strategy, data layer).
  void setProfile(RoutingProfile profile) {
    _profile = profile.clone();
    notifyListeners();
    _persist();
    _reloadIfRunning();
  }

  /// Extract rule-sets bundled in the APK into the cache directory
  /// and adopt them into the profile, so first connect downloads
  /// nothing. Idempotent and cheap (hashes ~0.2 MB); app upgrades
  /// refresh the bundled copies but never overwrite a copy the user
  /// updated manually. No-op on builds without bundled assets.
  Future<void>? _bundledInstallInFlight;

  Future<void> _installBundledRulesets() {
    // Load-time background extraction and connect-time extraction
    // may overlap; share one run instead of racing on temp files.
    return _bundledInstallInFlight ??= _installBundledRulesetsOnce()
        .whenComplete(() => _bundledInstallInFlight = null);
  }

  Future<void> _installBundledRulesetsOnce() async {
    final List<BundledInstallResult> results;
    try {
      results = await installBundledRulesets(
        directoryPath: _store.rulesetDirectory,
        loadAsset: _bundledAssetLoader,
      );
    } catch (e) {
      _log('warn', '内置规则集解压失败，将改为下载：$e');
      return;
    }
    if (results.isEmpty || _disposed) return;
    final byTag = <String, BundledInstallResult>{
      for (final r in results) r.entry.tag: r,
    };
    var changed = 0;
    var fresh = 0;
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets.map((ref) {
        // Multi-source variants are tagged `geosite-cn@sagernet`
        // while the bundled manifest uses the logical tag; match
        // on the logical tag too (the URL check below still
        // ensures only the bundled upstream copy is adopted).
        // Without this, enabling a second source silently lost
        // the bundled CN sets and domestic direct vanished until
        // a download happened to succeed.
        final result = byTag[ref.tag] ?? byTag[ref.logicalTag];
        // Only refs still pointing at the bundled upstream URL adopt
        // it; other sources / custom templates keep their own path.
        if (result == null || !result.usable || ref.url != result.entry.url) {
          return ref;
        }
        if (result.status == BundledInstallStatus.current &&
            ref.path != null &&
            ref.path!.isNotEmpty) {
          return ref;
        }
        changed++;
        if (result.status != BundledInstallStatus.current) fresh++;
        return ref.copyWith(
          path: result.path,
          version: result.entry.sha256,
          updatedAt: result.generatedAt ?? ref.updatedAt,
          sizeBytes: result.entry.sizeBytes,
        );
      }).toList(),
    );
    if (changed > 0) {
      _log('info',
          '内置规则集已就绪（$changed 个${fresh > 0 ? '，新解压 $fresh 个' : ''}），无需下载');
      _persist();
      notifyListeners();
    }
  }

  /// Download enabled remote sets that have no local cache yet
  /// (mirror fallback inside the updater). Bounded by
  /// [rulesetBudget] and parallel inside the updater: a blocked
  /// mirror must never stall connecting. Failures never block
  /// connecting either: [_profileForCompile] drops still-uncached
  /// remote sets so the kernel starts without them.
  Future<void> _ensureRuleSetsCached() async {
    // Bundled copies first: with them installed, the download below
    // only fills gaps (other sources, custom sets) and never blocks.
    await _installBundledRulesets();
    // Adopt cache files already on disk (e.g. a background download
    // from a previous connect finished after the budget expired).
    var adopted = false;
    final adoptedSets = <RuleSetRef>[];
    for (final ref in _profile.ruleSets) {
      if (ref.enabled &&
          ref.isRemote &&
          (ref.path == null || ref.path!.isEmpty)) {
        final cached = File('${_store.rulesetDirectory}/${ref.tag}.srs');
        if (await cached.exists() && await cached.length() > 4) {
          adoptedSets.add(ref.copyWith(path: cached.path));
          adopted = true;
          continue;
        }
      }
      adoptedSets.add(ref);
    }
    if (adopted) {
      _profile = _profile.copyWith(ruleSets: adoptedSets);
      _persist();
    }

    final missing = _profile.ruleSets
        .where((r) =>
            r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty))
        .toList();
    if (missing.isEmpty) return;
    _setStage('下载规则集 0/${missing.length}');
    // Short per-request timeout for the connect path: the primary
    // raw.githubusercontent host is often unreachable direct, and
    // waiting 30s per candidate per set is what made first connect
    // look hung. Mirrors get their chance within the budget.
    // Not connected yet, so this is the direct mirror race: a
    // blocked raw host only costs one hedge delay per set.
    final updater = HttpRulesetUpdater(
      directoryPath: _store.rulesetDirectory,
      timeout: const Duration(seconds: 8),
      hedgeDelay: const Duration(milliseconds: 500),
      maxRounds: 1,
    );
    final download = updater.updateAll(
      missing,
      concurrency: 8,
      onProgress: (done, total, tag) {
        if (_kernelState == KernelState.starting) {
          _setStage('下载规则集 $done/$total');
        }
      },
    );
    // Merge results whenever they land, even past the budget.
    unawaited(download.then((results) {
      final byTag = <String, RuleSetRef>{
        for (final r in results) r.ref.tag: r.ref,
      };
      _profile = _profile.copyWith(
        ruleSets:
            _profile.ruleSets.map((ref) => byTag[ref.tag] ?? ref).toList(),
      );
      final failed = results.where((r) => r.error != null).length;
      if (failed > 0) {
        _log('warn', '$failed 个规则集下载失败，本次连接先跳过它们');
      }
      _persist();
      notifyListeners();
    }).catchError((Object e) {
      _log('warn', '规则集预下载失败，本次连接先跳过远程集：$e');
    }));
    try {
      await download.timeout(rulesetBudget);
    } on TimeoutException {
      _log('warn', '规则集预下载超过 ${rulesetBudget.inSeconds} 秒，先启动内核，未缓存的集后台继续下载');
    }
  }

  /// Profile as compiled: enabled remote sets without a local cache
  /// are disabled for this run so a download failure cannot prevent
  /// the kernel from starting (they retry next connect / update).
  RoutingProfile _profileForCompile() {
    final uncached = _profile.ruleSets.any(
        (r) => r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty));
    if (!uncached) return _profile;
    // Never silently lose domestic direct: if every variant of
    // geosite-cn / geoip-cn is uncached, those policies compile
    // away and CN traffic goes to the proxy with no hint why.
    for (final logical in const <String>['geosite-cn', 'geoip-cn']) {
      final variants = _profile.ruleSets
          .where((r) => r.enabled && r.logicalTag == logical)
          .toList();
      if (variants.isNotEmpty &&
          variants.every(
              (r) => r.isRemote && (r.path == null || r.path!.isEmpty))) {
        _log('warn', '$logical 规则集未缓存，本次连接国内直连不完整；请在策略页更新规则集后重连');
      }
    }
    return _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) =>
              r.enabled && r.isRemote && (r.path == null || r.path!.isEmpty)
                  ? r.copyWith(enabled: false)
                  : r)
          .toList(),
    );
  }

  /// Merge newly-added preset categories/policies into a persisted
  /// recommended profile so existing users gain them without
  /// resetting their edits.
  RoutingProfile _mergePresetAdditions(RoutingProfile profile) {
    if (profile.id != 'preset-recommended') return profile;
    final preset = recommendedProfile();
    final haveTags = profile.ruleSets.map((r) => r.tag).toSet();
    final havePolicies = profile.policies.map((p) => p.id).toSet();
    final newSets =
        preset.ruleSets.where((r) => !haveTags.contains(r.tag)).toList();
    final newPolicies =
        preset.policies.where((p) => !havePolicies.contains(p.id)).toList();
    // New policies bind purpose pools; heal any such pool the
    // persisted profile lacks so the binding never dangles.
    final havePools = profile.pools.map((pool) => pool.id).toSet();
    final referencedPools = <String>{
      for (final policy in <FlowPolicy>[...profile.policies, ...newPolicies])
        if (policy.poolId != null) policy.poolId!,
    };
    final newPools = preset.pools
        .where((pool) =>
            !havePools.contains(pool.id) && referencedPools.contains(pool.id))
        .toList();
    // Refresh tag lists of existing preset policies (new categories
    // joined AI/streaming/social) without touching user choices.
    final presetById = <String, FlowPolicy>{
      for (final p in preset.policies) p.id: p,
    };
    final policies = profile.policies.map((p) {
      final fresh = presetById[p.id];
      if (fresh == null) return p;
      final merged = <String>{
        ...p.flowClass.ruleSetTags,
        ...fresh.flowClass.ruleSetTags,
      }.toList();
      if (merged.length == p.flowClass.ruleSetTags.length) return p;
      return p.copyWith(
        flowClass: p.flowClass.copyWith(ruleSetTags: merged),
      );
    }).toList();
    // Domestic-direct migration for profiles persisted with the
    // old preset order (CN last, mail ports OR): broad proxy
    // categories claimed domestic traffic before 国内直连 ever
    // saw it, and every 993/465 connection was proxied. Move
    // policy-cn to right after policy-private (its new preset
    // slot) when it still sits behind the proxy categories, and
    // switch the preset mail class to AND. Only the untouched
    // preset policies are touched; a user who deliberately
    // reordered CN behind everything gets the new order once —
    // the old order was the bug being fixed.
    final cnAt = policies.indexWhere((p) => p.id == 'policy-cn');
    final privateAt = policies.indexWhere((p) => p.id == 'policy-private');
    if (cnAt >= 0 && privateAt >= 0 && cnAt > privateAt + 1) {
      final cn = policies.removeAt(cnAt);
      policies.insert(privateAt + 1, cn);
    }
    for (var i = 0; i < policies.length; i++) {
      final p = policies[i];
      if (p.id == 'policy-mail' &&
          p.flowClass.logic == FlowLogic.or &&
          p.flowClass.ports.isNotEmpty &&
          p.flowClass.domainSuffixes.isNotEmpty) {
        policies[i] = p.copyWith(
          flowClass: p.flowClass.copyWith(logic: FlowLogic.and),
        );
      }
    }
    if (newSets.isEmpty && newPolicies.isEmpty) {
      return profile.copyWith(
        policies: policies,
        pools: <ExitPool>[...profile.pools, ...newPools],
      );
    }
    // Insert new policies before 国内直连 to keep chain order sane.
    final cnIndex = policies.indexWhere((p) => p.id == 'policy-cn');
    if (cnIndex >= 0) {
      policies.insertAll(cnIndex, newPolicies);
    } else {
      policies.addAll(newPolicies);
    }
    // New sets follow the profile's chosen source.
    final sourcedSets = newSets.map((ref) {
      final url = rulesetUrlFor(
        profile.rulesetSource,
        ref.tag,
        customTemplate: profile.customRulesetTemplate,
      );
      return url == null ? ref : ref.copyWith(url: url);
    }).toList();
    return profile.copyWith(
      policies: policies,
      pools: <ExitPool>[...profile.pools, ...newPools],
      ruleSets: <RuleSetRef>[...profile.ruleSets, ...sourcedSets],
    );
  }

  // -- automation --------------------------------------------------------------

  AutomationEngine? _automation;

  /// The in-app automation runner, created lazily once an enabled
  /// rule exists. Null when there is nothing to execute (which also
  /// keeps idle timers out of tests and first-run UI).
  AutomationEngine? get automation => _automation;

  String _automationRulesJson = '';

  List<AutomationRule> get _automationRules =>
      _app?.settings.automationRules ?? const <AutomationRule>[];

  /// Starts/stops the runner to match the persisted rule set and
  /// re-evaluates immediately after an edit.
  void _syncAutomationRules() {
    if (_app == null || !_loaded) return;
    final String json = jsonEncode(
      _automationRules.map((AutomationRule r) => r.toJson()).toList(),
    );
    final bool changed = json != _automationRulesJson;
    _automationRulesJson = json;
    final bool anyEnabled =
        _automationRules.any((AutomationRule r) => r.enabled);
    if (!anyEnabled) {
      _automation?.stop();
      _automation = null;
      return;
    }
    if (_automation == null) {
      _automation = AutomationEngine(
        rules: () => _automationRules,
        isConnected: () => connected,
        isBusy: () => busy,
        connect: connect,
        disconnect: disconnect,
        log: _log,
        // switchProfile rules ride the existing template channels:
        // built-in/scenario presets via selectPreset, subscription
        // templates via applySubscriptionTemplate (both keep the
        // rollback snapshot). Unknown id = template deleted.
        switchProfile: (String targetId) async {
          if (targetId == _profile.id) return true;
          for (final RoutingProfile preset in presetProfiles()) {
            if (preset.id == targetId) {
              selectPreset(targetId);
              return true;
            }
          }
          for (final RoutingProfile scene in userScenarios) {
            if (scene.id == targetId) {
              applyUserScenario(scene);
              return true;
            }
          }
          for (final SubscriptionTemplate template in subscriptionTemplates) {
            if (template.id == targetId) {
              applySubscriptionTemplate(template);
              return true;
            }
          }
          return false;
        },
        currentProfileId: () => _profile.id,
        onHistory: (AutomationHistoryEntry entry) {
          _app.updateSettings((AppSettings settings) {
            settings.automationHistory.insert(0, entry);
            if (settings.automationHistory.length > 30) {
              settings.automationHistory
                  .removeRange(30, settings.automationHistory.length);
            }
          });
        },
        deviceState: _deviceStateFetcher,
        clock: _clock,
      )..start();
    } else if (changed) {
      _automation!.rulesChanged();
    }
  }

  // -- connection --------------------------------------------------------------

  KernelState _kernelState = KernelState.stopped;
  KernelState get kernelState => _kernelState;
  bool get connected => _kernelState == KernelState.running;
  bool get busy =>
      _kernelState == KernelState.starting ||
      _kernelState == KernelState.stopping;

  String? _lastError;
  String? get lastError => _lastError;

  String _coreVersion = 'unavailable';
  String get coreVersion => _coreVersion;

  /// Null when the kernel is not merged / has not answered yet.
  String? get kernelVersion =>
      _kernelAvailable && _coreVersion != 'unavailable' ? _coreVersion : null;

  /// False until the native side answers; the UI uses this to show
  /// "内核未集成" instead of pretending.
  bool _kernelAvailable = false;
  bool get kernelAvailable => _kernelAvailable;

  DateTime? _connectedSince;
  DateTime? get connectedSince => _connectedSince;

  StreamSubscription<KernelEvent>? _eventSub;

  void _subscribeEvents() {
    try {
      _eventSub = KernelChannel.events.listen(
        _onKernelEvent,
        onError: (Object _) {
          // Event channel missing (kernel not merged): stay silent,
          // connect() reports the error explicitly.
        },
      );
    } catch (_) {
      // Same as above.
    }
  }

  @visibleForTesting
  void debugIngestKernelEvent(KernelEvent event) => _onKernelEvent(event);

  void _onKernelEvent(KernelEvent event) {
    switch (event) {
      case KernelStateEvent(:final state, :final message):
        _kernelState = state;
        _kernelAvailable = true;
        if (state == KernelState.running) {
          _connectedSince ??= DateTime.now();
          _lastError = null;
          _connectStage = null;
          _cancelWatchdog();
          if (_app?.settings.exitProbeTiming == 'onOpen') {
            unawaited(_probeCurrentExit());
          }
        }
        if (state == KernelState.stopped || state == KernelState.error) {
          _connectStage = null;
          _cancelWatchdog();
        }
        if (state == KernelState.stopped) {
          _connectedSince = null;
          _hits.clear();
          _activeConnections.clear();
          _sessionDestinations.clear();
          _sessionDestinationSeenIds.clear();
          _closedConnections.clear();
        }
        if (state == KernelState.error && message != null) {
          _lastError = message;
        }
        if (message != null && message.isNotEmpty) {
          _log(state == KernelState.error ? 'error' : 'info', message);
        }
        if (state == KernelState.stopped) {
          // Flush per-day/lifetime totals before the process can die.
          _persist();
        }
        // Connection-state trigger for automation rules.
        final AutomationEngine? automation = _automation;
        if (automation != null) unawaited(automation.check());
      case KernelTrafficEvent(:final stats):
        _onTraffic(stats);
        // Traffic UI refresh throttle （省电：流量刷新）: totals
        // accumulate on every event inside _onTraffic, listeners
        // only rebuild at the configured cadence.
        if (!_trafficNotifyDue()) return;
      case KernelConnectionsEvent(:final events):
        _onConnectionEvents(events);
      case KernelGroupsEvent(:final groups):
        _onGroups(groups);
      case KernelLogEvent(:final level, :final message, :final epochMs):
        // DEBUG/TRACE core lines stay out of the UI log unless
        // verbose logs are explicitly on: at debug level the core
        // emits hundreds of lines a minute and every one used to
        // rebuild the whole UI (device jank report 2026-12-28).
        if (!_verboseCoreLogs && _isVerboseCoreLine(level, message)) {
          return;
        }
        _log(
          level,
          message,
          at: epochMs > 0 ? DateTime.fromMillisecondsSinceEpoch(epochMs) : null,
        );
        // Batch UI refreshes: log bursts coalesce into one
        // notify per 300 ms instead of one per line.
        _scheduleLogNotify();
        return;
    }
    notifyListeners();
  }

  bool get _verboseCoreLogs => _app?.settings.verboseCoreLogs ?? false;

  static bool _isVerboseCoreLine(String level, String message) {
    if (level == 'debug' || level == 'trace') return true;
    // Older/native paths tag every core line info; the embedded
    // sing-box level marker is authoritative then.
    return message.contains(' DEBUG[') ||
        message.contains(' TRACE[') ||
        message.startsWith('[core] DEBUG') ||
        message.startsWith('[core] TRACE');
  }

  Timer? _logNotifyTimer;

  void _scheduleLogNotify() {
    if (_logNotifyTimer?.isActive ?? false) return;
    _logNotifyTimer = Timer(const Duration(milliseconds: 300), () {
      if (!_disposed) notifyListeners();
    });
  }

  /// Human-readable connect stage for the UI (准备授权 / 下载规则集
  /// x/y / 启动内核). Null when not connecting.
  String? _connectStage;
  String? get connectStage => _connectStage;

  void _setStage(String? stage) {
    _connectStage = stage;
    _rulesetStatus = stage;
    notifyListeners();
  }

  /// Incremented on disconnect/cancel so an in-flight [connect]
  /// aborts at its next await instead of starting after cancel.
  int _connectGeneration = 0;

  Timer? _startWatchdog;

  void _cancelWatchdog() {
    _startWatchdog?.cancel();
    _startWatchdog = null;
  }

  /// After the start request is accepted the kernel must report
  /// running/error via events. Poll getStatus as a fallback (an
  /// event emitted before the sink attached would be dropped) and
  /// fail loudly on timeout: never sit in "启动中" forever.
  void _armStartWatchdog(int generation) {
    _cancelWatchdog();
    final deadline = DateTime.now().add(startTimeout);
    _startWatchdog = Timer.periodic(const Duration(seconds: 2), (timer) {
      if (generation != _connectGeneration ||
          _kernelState != KernelState.starting) {
        timer.cancel();
        return;
      }
      unawaited(() async {
        try {
          final status = await KernelChannel.getStatus()
              .timeout(const Duration(seconds: 3));
          if (generation != _connectGeneration ||
              _kernelState != KernelState.starting) {
            return;
          }
          if (status.state == KernelState.running ||
              status.state == KernelState.error ||
              status.state == KernelState.stopped) {
            _onKernelEvent(KernelStateEvent(
              status.state,
              status.state == KernelState.error ? '内核启动失败（状态轮询）' : null,
            ));
            return;
          }
        } catch (_) {
          // Poll failures are covered by the deadline below.
        }
        if (DateTime.now().isAfter(deadline) &&
            generation == _connectGeneration &&
            _kernelState == KernelState.starting) {
          timer.cancel();
          _kernelState = KernelState.error;
          _connectStage = null;
          _lastError = '内核启动超时（${startTimeout.inSeconds} 秒无响应）：'
              '请到设置 → 日志中心查看，或重启 App 后重试。';
          _log('error', _lastError!);
          notifyListeners();
          unawaited(KernelChannel.stop().catchError((Object _) => false));
        }
      }());
    });
  }

  /// Compile the current profile and hand it to the kernel.
  /// Returns true only when the kernel accepted the start request;
  /// the running state itself arrives via events.
  Future<bool> connect() async {
    if (busy || connected) return connected;
    final needsProxy = !_profile.finalDirect ||
        _profile.policies.any(
          (p) => p.enabled && p.action.type == FlowActionType.route,
        );
    if (needsProxy && _nodes.isEmpty) {
      _kernelState = KernelState.error;
      _lastError = '尚未导入节点：先在代理页添加订阅或节点，再连接。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    }

    final generation = ++_connectGeneration;
    bool cancelled() => generation != _connectGeneration;
    _kernelState = KernelState.starting;
    _lastError = null;
    _setStage('准备 VPN 授权');

    try {
      // VPN permission first: the system dialog must appear
      // immediately, not after minutes of rule-set downloads.
      // prepareVpn waits for the user's decision in the system
      // dialog; on grant this connect() continues automatically
      // (one tap total, like the official client). No short
      // timeout: the user may take a while to decide.
      final prepared = await KernelChannel.prepareVpn();
      if (cancelled()) return false;
      if (!prepared) {
        _kernelState = KernelState.stopped;
        _connectStage = null;
        _lastError = 'VPN 授权已取消，未连接。';
        _log('warn', _lastError!);
        notifyListeners();
        return false;
      }
      await _ensureRuleSetsCached();
      if (cancelled()) return false;
      _setStage('编译配置');
      final config = compileConfig(_profileForCompile(), _nodes,
          detourByNodeId: _app?.state.nodeDetours ?? const <String, String>{},
          options: compileOptions);
      final configJson = jsonEncode(config);
      _setStage('启动内核');
      final accepted = await KernelChannel.start(
        configJson,
        profileName: _profile.name,
      ).timeout(const Duration(seconds: 15));
      if (cancelled()) {
        unawaited(KernelChannel.stop().catchError((Object _) => false));
        return false;
      }
      _kernelAvailable = true;
      if (!accepted) {
        _kernelState = KernelState.error;
        _connectStage = null;
        _lastError = '内核拒绝启动（配置未被接受）';
        _log('error', _lastError!);
        notifyListeners();
        return false;
      }
      _log('info', '内核启动请求已受理（方案：${_profile.name}），等待内核就绪');
      _armStartWatchdog(generation);
      notifyListeners();
      return true;
    } on TimeoutException {
      if (cancelled()) return false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '内核通道响应超时：请重启 App 后重试。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } on MissingPluginException {
      if (cancelled()) return false;
      _kernelAvailable = false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '内核未集成：当前构建不含 sing-box 内核（libbox），'
          '连接功能待内核合并后可用。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } on PlatformException catch (e) {
      if (cancelled()) return false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '内核启动失败：${e.message ?? e.code}';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } catch (e) {
      if (cancelled()) return false;
      _kernelState = KernelState.error;
      _connectStage = null;
      _lastError = '连接失败：$e';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    if (_kernelState == KernelState.stopped) return;
    // Cancel any in-flight connect (pre-download / waiting for the
    // kernel) so tapping again during "启动中" actually stops it.
    _connectGeneration++;
    _cancelWatchdog();
    _connectStage = null;
    _kernelState = KernelState.stopping;
    notifyListeners();
    try {
      await KernelChannel.stop().timeout(const Duration(seconds: 10));
      _kernelState = KernelState.stopped;
      _connectedSince = null;
    } on MissingPluginException {
      _kernelAvailable = false;
      _kernelState = KernelState.stopped;
      _connectedSince = null;
    } on TimeoutException {
      _kernelState = KernelState.error;
      _lastError = '断开超时：内核无响应，请重启 App。';
    } catch (e) {
      _kernelState = KernelState.error;
      _lastError = '断开失败：$e';
    }
    notifyListeners();
  }

  Future<void> toggleConnection() =>
      connected || busy ? disconnect() : connect();

  /// Probe the native side once (core version / availability).
  Future<void> refreshKernelInfo() async {
    try {
      _coreVersion = await KernelChannel.getCoreVersion();
      _kernelAvailable = _coreVersion != 'unavailable';
      final status = await KernelChannel.getStatus();
      _kernelState = status.state;
      if (status.state == KernelState.running) {
        _connectedSince ??=
            DateTime.fromMillisecondsSinceEpoch(status.sinceEpochMs);
      }
    } on MissingPluginException {
      _kernelAvailable = false;
      _coreVersion = 'unavailable';
    } catch (_) {
      _kernelAvailable = false;
    }
    notifyListeners();
  }

  bool _reloadInFlight = false;
  bool _reloadQueued = false;

  /// Hot-reload the running kernel after a profile edit. Coalesced:
  /// a switch made while a reload is still being handed to the
  /// platform queues one more pass with the latest profile instead
  /// of racing a second start the native guard would drop (the
  /// scene then never reached the kernel). Failures land in
  /// [lastError] / logs; success is only claimed once the platform
  /// accepted the config.
  void _reloadIfRunning() {
    if (!connected) return;
    if (_reloadInFlight) {
      _reloadQueued = true;
      return;
    }
    _reloadInFlight = true;
    unawaited(() async {
      try {
        do {
          _reloadQueued = false;
          final String sceneName = _profile.name;
          final configJson = jsonEncode(compileConfig(
              _profileForCompile(), _nodes,
              detourByNodeId:
                  _app?.state.nodeDetours ?? const <String, String>{},
              options: compileOptions));
          final bool accepted =
              await KernelChannel.start(configJson, profileName: sceneName);
          if (accepted) {
            _log('info', '配置已热重载（$sceneName）');
          } else {
            _lastError = '配置热重载未被内核受理（$sceneName）';
            _log('error', _lastError!);
          }
        } while (_reloadQueued && connected);
      } catch (e) {
        _lastError = '配置热重载失败：$e';
        _log('error', _lastError!);
      } finally {
        _reloadInFlight = false;
      }
      notifyListeners();
    }());
  }

  // -- 参数设置：省电测速 / 流量刷新 ------------------------------------------

  Timer? _exitProbeTimer;
  Timer? _allNodesProbeTimer;
  String _probeTimerSignature = '';
  bool _probingCurrentExit = false;
  bool _probingAllNodes = false;
  bool _appForeground = true;
  DateTime? _lastTrafficNotifyAt;
  DateTime? _lastTrafficSampleAt;

  /// App lifecycle feed (app shell): returning to the app probes
  /// the current exit when timing is 打开时； backgrounding switches
  /// traffic sampling to the background cadence.
  void setAppForeground(bool foreground) {
    final bool was = _appForeground;
    _appForeground = foreground;
    if (foreground && !was) {
      _lastTrafficNotifyAt = null;
      if (connected && _app?.settings.exitProbeTiming == 'onOpen') {
        unawaited(_probeCurrentExit());
      }
      notifyListeners();
    }
  }

  bool _trafficNotifyDue() {
    final int seconds =
        (_app?.settings.trafficRefreshSeconds ?? 2).clamp(1, 60).toInt();
    final DateTime now = _clock();
    if (_lastTrafficNotifyAt == null ||
        now.difference(_lastTrafficNotifyAt!) >= Duration(seconds: seconds)) {
      _lastTrafficNotifyAt = now;
      return true;
    }
    return false;
  }

  bool _trafficSampleDue() {
    final AppSettings? s = _app?.settings;
    final int seconds = _appForeground
        ? (s?.trafficRefreshSeconds ?? 2).clamp(1, 60).toInt()
        : (s?.backgroundTrafficStatsSeconds ?? 60).clamp(0, 3600).toInt();
    if (seconds == 0) return false; // 后台停止采样， totals 回前台追平
    final DateTime now = _clock();
    if (_lastTrafficSampleAt == null ||
        now.difference(_lastTrafficSampleAt!) >= Duration(seconds: seconds)) {
      _lastTrafficSampleAt = now;
      return true;
    }
    return false;
  }

  void _restartProbeTimers() {
    final AppSettings? s = _app?.settings;
    final String signature =
        '${s?.exitProbeTiming}|${s?.allNodesProbeIntervalMinutes}';
    if (signature == _probeTimerSignature) return;
    _probeTimerSignature = signature;
    _exitProbeTimer?.cancel();
    _allNodesProbeTimer?.cancel();
    final int? exitSeconds = int.tryParse(s?.exitProbeTiming ?? '');
    if (exitSeconds != null && exitSeconds > 0) {
      _exitProbeTimer = Timer.periodic(
        Duration(seconds: exitSeconds),
        (_) => unawaited(_probeCurrentExit()),
      );
    }
    final int allMinutes = s?.allNodesProbeIntervalMinutes ?? 0;
    if (allMinutes > 0) {
      _allNodesProbeTimer = Timer.periodic(
        Duration(minutes: allMinutes),
        (_) => unawaited(_probeAllNodesScheduled()),
      );
    }
  }

  /// Probes the current exit group only (final pool, else first
  /// pool) through the kernel urltest; no-op when disconnected.
  Future<void> _probeCurrentExit() async {
    if (!connected || _probingCurrentExit || _profile.pools.isEmpty) return;
    _probingCurrentExit = true;
    try {
      final tags = compileTags(_profile, _nodes);
      final String? tag = tags.poolTags[_profile.finalPoolId] ??
          (tags.poolTags.isEmpty ? null : tags.poolTags.values.first);
      if (tag != null) {
        await KernelChannel.urlTestGroup(tag).catchError((Object _) => false);
      }
    } finally {
      _probingCurrentExit = false;
    }
  }

  /// Scheduled all-nodes sweep: through-proxy urltest while
  /// connected, direct TCP probes otherwise; results land in the
  /// shared latency store either way.
  Future<void> _probeAllNodesScheduled() async {
    if (_probingAllNodes || _nodes.isEmpty) return;
    _probingAllNodes = true;
    try {
      if (connected) {
        await urlTestAll();
      } else {
        final List<ProxyNode> targets =
            _nodes.where((n) => !n.isInfoNode).toList();
        final Map<String, ProbeResult> results = await probeNodes(targets);
        _app?.recordProbeResults(results);
      }
    } catch (_) {
      // Scheduled probing must never surface as an app error.
    } finally {
      _probingAllNodes = false;
    }
  }

  // -- urltest delay reporting -------------------------------------------------

  /// Latest through-proxy delays by node id, from libbox group
  /// reports (urltest history). Persisted into node latencies with
  /// source `urltest` whenever a value actually changes.
  final Map<String, int> _urlTestDelays = <String, int>{};
  Map<String, int> get urlTestDelays =>
      Map<String, int>.unmodifiable(_urlTestDelays);

  /// Group tag -> selected member tag, from the same reports.
  final Map<String, String> _groupSelections = <String, String>{};
  Map<String, String> get groupSelections =>
      Map<String, String>.unmodifiable(_groupSelections);

  /// Node id the kernel currently has selected in [pool] (urltest /
  /// selector report), or null when no report has arrived. This is
  /// the real current exit for auto pools — never a TCP-fastest
  /// guess.
  /// The exact config a connect would hand the kernel right now
  /// (same profile-for-compile, nodes, detours and options), for
  /// the match simulator to evaluate rule by rule.
  /// Candidate domains + simulator history, persisted in
  /// settings (strategy page has no direct AppController).
  List<String> get customProbeDomains =>
      _app?.settings.customProbeDomains ?? const <String>[];
  List<String> get simHistory => _app?.settings.simHistory ?? const <String>[];

  void addCustomProbeDomain(String domain) =>
      _app?.updateSettings((AppSettings settings) {
        if (!settings.customProbeDomains.contains(domain)) {
          settings.customProbeDomains.add(domain);
        }
      });

  void removeCustomProbeDomain(String domain) => _app?.updateSettings(
      (AppSettings settings) => settings.customProbeDomains.remove(domain));

  void recordSimHistory(List<String> targets) =>
      _app?.updateSettings((AppSettings settings) {
        for (final String t in targets.reversed) {
          settings.simHistory.remove(t);
          settings.simHistory.insert(0, t);
        }
        if (settings.simHistory.length > 20) {
          settings.simHistory.removeRange(20, settings.simHistory.length);
        }
      });

  void clearSimHistory() => _app
      ?.updateSettings((AppSettings settings) => settings.simHistory.clear());

  Map<String, dynamic> compiledConfigForSimulation() => compileConfig(
        _profileForCompile(),
        _nodes,
        detourByNodeId: _app?.state.nodeDetours ?? const <String, String>{},
        options: compileOptions,
      );

  String? kernelSelectedNodeId(ExitPool pool) {
    final tags = compileTags(_profile, _nodes);
    final String? poolTag = tags.poolTags[pool.id];
    if (poolTag == null) return null;
    final String? selectedTag = _groupSelections[poolTag];
    if (selectedTag == null || selectedTag.isEmpty) return null;
    return tags.tagToNodeId[selectedTag];
  }

  final List<void Function()> _groupsWaiters = <void Function()>[];

  void _onGroups(List<KernelGroup> groups) {
    final tags = compileTags(_profile, _nodes);
    final Map<String, String> nodeIdByTag = tags.tagToNodeId;
    final Map<String, ({int? ms, String? error})> changed =
        <String, ({int? ms, String? error})>{};
    bool selectionChanged = false;
    for (final KernelGroup group in groups) {
      if (group.selected.isNotEmpty &&
          _groupSelections[group.tag] != group.selected) {
        _groupSelections[group.tag] = group.selected;
        selectionChanged = true;
      }
      for (final KernelGroupItem item in group.items) {
        final String? nodeId = nodeIdByTag[item.tag];
        if (nodeId == null || item.urlTestTimeSec <= 0) continue;
        _urlTestTimes[nodeId] = item.urlTestTimeSec;
        final int? delay = item.urlTestDelayMs > 0 ? item.urlTestDelayMs : null;
        if (delay != null && _urlTestDelays[nodeId] != delay) {
          _urlTestDelays[nodeId] = delay;
          changed[nodeId] = (ms: delay, error: null);
        } else if (delay == null) {
          _urlTestDelays.remove(nodeId);
          // Record the failure even when the node never succeeded
          // (otherwise it stays 未测速 forever), but only when the
          // stored record is not already this same failure, so
          // repeated group reports do not spam history.
          final NodeLatency? stored = _app?.latencyOf(nodeId);
          if (stored == null || stored.ok || stored.source != 'urltest') {
            changed[nodeId] = (ms: null, error: '经代理未连通');
          }
        }
      }
    }
    if (changed.isNotEmpty) {
      _app?.recordLatencyOutcomes(changed, source: 'urltest');
    }
    for (final void Function() waiter
        in List<void Function()>.of(_groupsWaiters)) {
      waiter();
    }
    // 打开时测速：出口切换后测一次当前出口 (selection change only,
    // so the probe's own group report cannot loop).
    if (selectionChanged &&
        connected &&
        _app?.settings.exitProbeTiming == 'onOpen') {
      unawaited(_probeCurrentExit());
    }
  }

  /// Triggers a urltest sweep of every pool group and waits for
  /// fresh delay reports. Returns node id -> delay ms (null = no
  /// report within [timeout], i.e. unreachable through the proxy).
  /// With unified delay on, runs a second warm round and reports
  /// that, so every node is measured on the same basis.
  /// Requires a running kernel; returns empty when not connected.
  Future<Map<String, int?>> urlTestAll({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (!connected || _nodes.isEmpty) return const <String, int?>{};
    final bool unified = _app?.settings.unifiedDelayEnabled ?? false;
    Map<String, int?> result = await _urlTestRound(timeout);
    if (unified && connected) {
      result = await _urlTestRound(timeout);
    }
    return result;
  }

  Future<Map<String, int?>> _urlTestRound(Duration timeout) async {
    final tags = compileTags(_profile, _nodes);
    // Only pool members are in a urltest group; nodes outside every
    // pool get no report and must not be recorded as unreachable
    // (that would overwrite good TCP data with a fake failure).
    final Set<String> wanted = <String>{
      for (final ExitPool pool in _profile.pools)
        for (final ProxyNode n in poolMembers(pool))
          if (tags.nodeTags.containsKey(n.id)) n.id,
    };
    final Map<String, int?> results = <String, int?>{
      for (final String id in wanted) id: null,
    };
    // Only reports stamped in/after the trigger second count, so
    // stale history cannot masquerade as a fresh measurement (a
    // same-second stamp is at most a second old, which is fresh
    // enough and avoids waiting out the timeout on fast sweeps).
    final int triggerSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final Set<String> reported = <String>{};
    final Completer<void> done = Completer<void>();
    void check() {
      if (done.isCompleted) return;
      for (final String id in wanted) {
        final int? at = _urlTestTimes[id];
        if (at != null && at >= triggerSec) {
          reported.add(id);
          results[id] = _urlTestDelays[id];
        }
      }
      if (reported.length >= wanted.length) done.complete();
    }

    _groupsWaiters.add(check);
    try {
      for (final String poolTag in tags.poolTags.values) {
        unawaited(KernelChannel.urlTestGroup(poolTag)
            .catchError((Object _) => false));
      }
      check();
      await done.future.timeout(timeout, onTimeout: () {});
    } finally {
      _groupsWaiters.remove(check);
    }
    // Record the round (including failures) as urltest latencies
    // with the reason kept: reported-but-failed is 未连通, no
    // report within the round timeout is 超时 — neither may fall
    // back to 未测速 in the lists.
    _app?.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        for (final MapEntry<String, int?> e in results.entries)
          e.key: (
            ms: e.value,
            error: e.value != null
                ? null
                : reported.contains(e.key)
                    ? '经代理未连通'
                    : '经代理测速超时',
          ),
      },
      source: 'urltest',
    );
    notifyListeners();
    return results;
  }

  /// node id -> urlTestTime (unix seconds) of the last report.
  final Map<String, int> _urlTestTimes = <String, int>{};

  // -- traffic / logs / insights ----------------------------------------------

  static const int _maxTrafficPoints = 60;
  static const int _maxLogEntries = 300;

  final List<TrafficPoint> _trafficHistory = <TrafficPoint>[];
  List<TrafficPoint> get trafficHistory =>
      List<TrafficPoint>.unmodifiable(_trafficHistory);

  TrafficStats? _lastTraffic;
  TrafficStats? get lastTraffic => _lastTraffic;

  double? _cpuPercent;

  /// App-process CPU share of all cores (%), from the native
  /// jiffies sampler riding the traffic stream / system polls.
  /// Null until two native samples exist.
  double? get cpuPercent => _cpuPercent;

  /// Kernel-reported live connection counts (CommandStatus).
  /// Null while not connected or before the first status sample,
  /// so the UI can tell "0 connections" from "not reported".
  int? get connectionsIn => connected ? _lastTraffic?.connectionsIn : null;
  int? get connectionsOut => connected ? _lastTraffic?.connectionsOut : null;

  /// Poll native stats for the system drawer: refreshes CPU even
  /// while the kernel is stopped (no traffic stream then). Only
  /// CPU is adopted; session counters stay event-driven so a
  /// stale post-stop snapshot cannot pollute session totals.
  Future<void> refreshSystemStats() async {
    try {
      final TrafficStats stats = await KernelChannel.getTrafficStats();
      if (stats.cpuPercent != null && stats.cpuPercent != _cpuPercent) {
        _cpuPercent = stats.cpuPercent;
        notifyListeners();
      }
    } catch (_) {
      // No native side (tests / other platforms): CPU stays null
      // and the UI shows it as still sampling, never a fake 0.
    }
  }

  int _totalUplinkBytes = 0;
  int _totalDownlinkBytes = 0;

  /// Per-day buckets (`yyyy-MM-dd` -> totals), persisted with the
  /// engine state; pruned to [dailyTrafficRetentionDays].
  final Map<String, DailyTraffic> _dailyTraffic = <String, DailyTraffic>{};

  Map<String, DailyTraffic> get dailyTraffic =>
      Map<String, DailyTraffic>.unmodifiable(_dailyTraffic);

  /// Last [days] calendar days ending today, zero-filled.
  List<DailyTraffic> dailyTrafficLastDays(int days) =>
      dailyTrafficSeries(_dailyTraffic, days, now: _clock());

  DailyTraffic get todayTraffic =>
      _dailyTraffic[trafficDayKey(_clock())] ??
      DailyTraffic(day: trafficDayKey(_clock()));

  DateTime? _lastTrafficPersistAt;

  final List<EngineLogEntry> _logs = <EngineLogEntry>[];
  List<EngineLogEntry> get logs => List<EngineLogEntry>.unmodifiable(_logs);

  void _onTraffic(TrafficStats stats) {
    final previous = _lastTraffic;
    if (previous != null) {
      // Session counters reset on kernel restart; only accumulate
      // positive deltas into the lifetime and per-day totals.
      final upDelta = stats.uplinkBytes - previous.uplinkBytes;
      final downDelta = stats.downlinkBytes - previous.downlinkBytes;
      if (upDelta > 0 || downDelta > 0) {
        if (upDelta > 0) _totalUplinkBytes += upDelta;
        if (downDelta > 0) _totalDownlinkBytes += downDelta;
        final String day = trafficDayKey(_clock());
        final DailyTraffic bucket = _dailyTraffic.putIfAbsent(
          day,
          () => DailyTraffic(day: day),
        );
        if (upDelta > 0) bucket.uplinkBytes += upDelta;
        if (downDelta > 0) bucket.downlinkBytes += downDelta;
        // Traffic events arrive ~1/s while connected; persist the
        // totals at most every 30 s (plus on stop, see state events).
        final DateTime now = _clock();
        if (_lastTrafficPersistAt == null ||
            now.difference(_lastTrafficPersistAt!) >=
                const Duration(seconds: 30)) {
          _lastTrafficPersistAt = now;
          pruneDailyTraffic(_dailyTraffic, now: now);
          _persist();
        }
      }
    }
    _lastTraffic = stats;
    if (stats.cpuPercent != null) _cpuPercent = stats.cpuPercent;
    if (!_trafficSampleDue()) return;
    _trafficHistory.add(TrafficPoint(
      at: _clock(),
      downloadMbps: stats.downlinkBps * 8 / 1000000,
      uploadMbps: stats.uplinkBps * 8 / 1000000,
    ));
    if (_trafficHistory.length > _maxTrafficPoints) {
      _trafficHistory.removeRange(
        0,
        _trafficHistory.length - _maxTrafficPoints,
      );
    }
  }

  static final RegExp _ansiPattern = RegExp(r'\x1B\[[0-9;]*m|\[[0-9;]+m');

  /// Strip ANSI color escapes core logs carry ([36mINFO[0m ...).
  /// Kotlin strips too; this also cleans entries persisted earlier.
  static String stripAnsi(String message) =>
      message.replaceAll(_ansiPattern, '');

  /// Aggregation key: same level + same event with volatile
  /// parts stripped (core log sequence / connection id /
  /// elapsed), so repeats against the same target with the
  /// same error merge into one counted entry.
  static String _logKey(String level, String message) {
    final String normalized = message
        .replaceAll(RegExp(r'(ERROR|WARN|INFO|DEBUG|TRACE)\[\d+\]'), r'$1')
        .replaceAll(RegExp(r'\[\d+ [\d.]+(ms|s|m)\]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return '$level|$normalized';
  }

  void _log(String level, String message, {DateTime? at}) {
    final DateTime when = at ?? DateTime.now();
    final String clean = stripAnsi(message);
    // Merge repeats (warn/error bursts especially) into the
    // existing entry, bumped to the end so it sorts as latest.
    if (level == 'error' || level == 'warn') {
      final String key = _logKey(level, clean);
      for (int i = _logs.length - 1; i >= 0; i--) {
        final EngineLogEntry e = _logs[i];
        if (_logKey(e.level, e.message) == key) {
          _logs.removeAt(i);
          _logs.add(EngineLogEntry(
            at: e.at,
            level: e.level,
            message: e.message,
            count: e.count + 1,
            lastAt: when,
          ));
          _persistThrottled();
          return;
        }
      }
    }
    _logs.add(EngineLogEntry(
      at: when,
      level: level,
      message: clean,
    ));
    if (_logs.length > _maxLogEntries) {
      _logs.removeRange(0, _logs.length - _maxLogEntries);
    }
    // Persist errors/warnings so a kernel that exits on start
    // leaves its message behind, but throttle: _persist rewrites
    // the whole state file, and error bursts (e.g. unreachable v6
    // dials) used to trigger it per line and jank the UI.
    if (level == 'error' || level == 'warn') _persistThrottled();
  }

  DateTime? _lastLogPersistAt;
  Timer? _logPersistTimer;

  void _persistThrottled() {
    final DateTime now = DateTime.now();
    final DateTime? last = _lastLogPersistAt;
    if (last == null || now.difference(last) >= const Duration(seconds: 5)) {
      _lastLogPersistAt = now;
      _persist();
      return;
    }
    // Flush the tail of the burst once the window opens.
    _logPersistTimer ??= Timer(const Duration(seconds: 5), () {
      _logPersistTimer = null;
      _lastLogPersistAt = DateTime.now();
      if (!_disposed) _persist();
    });
  }

  /// Notifications surface: warnings/errors plus key app events.
  /// Routine core info/debug lines stay in the log page only —
  /// they arrive by the hundred while connected.
  List<EngineLogEntry> get notifications => _logs.where((e) {
        // Routine connection refusals/unreachable stay in the
        // log only; they must not flood notifications.
        if (e.isRoutineConnectionError) return false;
        if (e.level == 'warn' || e.level == 'error') return true;
        return !e.message.startsWith('[core]') &&
            !e.message.startsWith('[core-file]');
      }).toList();

  /// Badge count: distinct important errors only (aggregated,
  /// routine connection failures excluded).
  int get importantErrorCount => _logs
      .where((e) => e.level == 'error' && !e.isRoutineConnectionError)
      .length;

  // -- hit analysis (connection events) ------------------------------------

  final Map<String, _HitsAccumulator> _hits = <String, _HitsAccumulator>{};
  final Map<String, _ActiveConnectionAcc> _activeConnections =
      <String, _ActiveConnectionAcc>{};
  final Map<String, _SessionDestinationAcc> _sessionDestinations =
      <String, _SessionDestinationAcc>{};
  final Map<String, String> _sessionDestinationSeenIds = <String, String>{};
  final List<ClosedConnection> _closedConnections = <ClosedConnection>[];

  /// Session destinations, busiest first. Live counts are derived
  /// from the active set at read time.
  List<SessionDestination> get sessionDestinations {
    final Map<String, int> liveByHost = <String, int>{};
    for (final _ActiveConnectionAcc acc in _activeConnections.values) {
      final String host = _sessionHostOf(acc.domain, acc.destination);
      if (host.isNotEmpty) liveByHost[host] = (liveByHost[host] ?? 0) + 1;
    }
    final list = _sessionDestinations.values
        .map((a) => SessionDestination(
              host: a.host,
              connections: a.connections,
              uplinkBytes: a.uplinkBytes,
              downlinkBytes: a.downlinkBytes,
              outbounds: List<String>.unmodifiable(a.outbounds),
              lastActiveAt: a.lastActiveAt,
              liveConnections: liveByHost[a.host] ?? 0,
            ))
        .toList()
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        if (byBytes != 0) return byBytes;
        final byCount = b.connections.compareTo(a.connections);
        return byCount != 0 ? byCount : a.host.compareTo(b.host);
      });
    return list;
  }

  /// Most recently closed connections first (ring buffer, max 500,
  /// session only — cleared when the kernel stops).
  List<ClosedConnection> get recentClosedConnections =>
      List<ClosedConnection>.unmodifiable(_closedConnections.reversed);

  static String _sessionHostOf(String domain, String destination) {
    if (domain.trim().isNotEmpty) return domain.trim().toLowerCase();
    final String dest = destination.trim();
    if (dest.isEmpty) return '';
    if (dest.startsWith('[')) {
      final int end = dest.indexOf(']');
      return end > 0 ? dest.substring(1, end).toLowerCase() : dest.toLowerCase();
    }
    final List<String> parts = dest.split(':');
    if (parts.length == 2 && int.tryParse(parts[1]) != null) {
      return parts[0].toLowerCase();
    }
    return dest.toLowerCase();
  }

  /// Live connections tracked from CommandConnections events.
  int get activeConnections => _activeConnections.length;

  /// Active connection list, busiest first (total bytes desc,
  /// then oldest first).
  List<ActiveConnection> get activeConnectionList {
    final list = _activeConnections.entries
        .map((e) => ActiveConnection(
              id: e.key,
              domain: e.value.domain,
              destination: e.value.destination,
              outbound: e.value.outbound,
              outboundType: e.value.outboundType,
              rule: e.value.rule,
              network: e.value.network,
              uplinkBytes: e.value.uplinkBytes,
              downlinkBytes: e.value.downlinkBytes,
              since: e.value.since,
            ))
        .toList()
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        return byBytes != 0 ? byBytes : a.since.compareTo(b.since);
      });
    return list;
  }

  /// Hits sorted by traffic desc, then connection count desc.
  List<OutboundHits> get outboundHits {
    final list = _hits.values
        .map((a) => OutboundHits(
              outbound: a.outbound,
              outboundType: a.outboundType,
              rule: a.rule,
              connections: a.connections,
              uplinkBytes: a.uplinkBytes,
              downlinkBytes: a.downlinkBytes,
            ))
        .toList()
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        return byBytes != 0 ? byBytes : b.connections.compareTo(a.connections);
      });
    return list;
  }

  void _onConnectionEvents(List<KernelConnectionEvent> events) {
    for (final event in events) {
      // Active list first: it tracks every live connection even
      // when hit recording is opted out for its policy below.
      // Update events for an unseen id (missed new, e.g. UI
      // attached mid-session) still create the entry.
      if (event.id.isNotEmpty) {
        if (event.isClosed) {
          final _ActiveConnectionAcc? closing =
              _activeConnections.remove(event.id);
          // Snapshot for 最近已关闭 (final deltas included). An
          // unseen id still records what the event itself carries.
          _closedConnections.add(ClosedConnection(
            id: event.id,
            domain: event.domain.isNotEmpty
                ? event.domain
                : (closing?.domain ?? ''),
            destination: event.destination.isNotEmpty
                ? event.destination
                : (closing?.destination ?? ''),
            outbound: event.outbound.isNotEmpty
                ? event.outbound
                : (closing?.outbound ?? ''),
            outboundType: event.outboundType.isNotEmpty
                ? event.outboundType
                : (closing?.outboundType ?? ''),
            rule: event.rule.isNotEmpty ? event.rule : (closing?.rule ?? ''),
            network:
                event.network.isNotEmpty ? event.network : (closing?.network ?? ''),
            uplinkBytes: (closing?.uplinkBytes ?? 0) +
                (event.uplinkDelta > 0 ? event.uplinkDelta : 0),
            downlinkBytes: (closing?.downlinkBytes ?? 0) +
                (event.downlinkDelta > 0 ? event.downlinkDelta : 0),
            since: closing?.since ?? _clock(),
            closedAt: _clock(),
          ));
          while (_closedConnections.length > 500) {
            _closedConnections.removeAt(0);
          }
        } else {
          final acc = _activeConnections.putIfAbsent(
            event.id,
            () => _ActiveConnectionAcc(_clock()),
          );
          if (event.domain.isNotEmpty) acc.domain = event.domain;
          if (event.destination.isNotEmpty) {
            acc.destination = event.destination;
          }
          if (event.outbound.isNotEmpty) acc.outbound = event.outbound;
          if (event.outboundType.isNotEmpty) {
            acc.outboundType = event.outboundType;
          }
          if (event.rule.isNotEmpty) acc.rule = event.rule;
          if (event.network.isNotEmpty) acc.network = event.network;
          if (event.uplinkDelta > 0) acc.uplinkBytes += event.uplinkDelta;
          if (event.downlinkDelta > 0) {
            acc.downlinkBytes += event.downlinkDelta;
          }
          // Bound the map if a closed event is ever missed:
          // evict the oldest entries past the cap.
          while (_activeConnections.length > 1000) {
            String? oldestId;
            DateTime? oldestAt;
            _activeConnections.forEach((id, value) {
              if (oldestAt == null || value.since.isBefore(oldestAt!)) {
                oldestId = id;
                oldestAt = value.since;
              }
            });
            if (oldestId == null) break;
            _activeConnections.remove(oldestId);
          }
        }
      }
      // Session destination accumulation: independent of the
      // per-policy 记录命中 opt-out below (this is the user's own
      // destination ranking, not policy hit statistics).
      {
        String host = _sessionHostOf(event.domain, event.destination);
        if (host.isEmpty && event.isClosed && event.id.isNotEmpty) {
          host = _sessionDestinationSeenIds[event.id] ?? '';
        }
        if (host.isNotEmpty) {
          final _SessionDestinationAcc dest = _sessionDestinations.putIfAbsent(
            host,
            () => _SessionDestinationAcc(host, _clock()),
          );
          if (event.id.isEmpty) {
            dest.connections++;
          } else {
            final String? previousHost = _sessionDestinationSeenIds[event.id];
            if (previousHost == null) {
              dest.connections++;
              _sessionDestinationSeenIds[event.id] = host;
              while (_sessionDestinationSeenIds.length > 5000) {
                _sessionDestinationSeenIds
                    .remove(_sessionDestinationSeenIds.keys.first);
              }
            } else if (previousHost != host) {
              // Domain sniffed after connect: move the connection
              // count to the real host (bytes already counted stay
              // where their deltas landed).
              final _SessionDestinationAcc? prev =
                  _sessionDestinations[previousHost];
              if (prev != null && prev.connections > 0) prev.connections--;
              dest.connections++;
              _sessionDestinationSeenIds[event.id] = host;
            }
          }
          if (event.uplinkDelta > 0) dest.uplinkBytes += event.uplinkDelta;
          if (event.downlinkDelta > 0) {
            dest.downlinkBytes += event.downlinkDelta;
          }
          if (event.outbound.isNotEmpty &&
              !dest.outbounds.contains(event.outbound)) {
            dest.outbounds.add(event.outbound);
          }
          dest.lastActiveAt = _clock();
          // Bound memory: evict the quietest destination past cap.
          while (_sessionDestinations.length > 500) {
            String? quietest;
            int? quietestBytes;
            _sessionDestinations.forEach((String h, _SessionDestinationAcc a) {
              if (h == host) return;
              if (quietestBytes == null || a.totalBytes < quietestBytes!) {
                quietest = h;
                quietestBytes = a.totalBytes;
              }
            });
            if (quietest == null) break;
            _sessionDestinations.remove(quietest);
          }
        }
      }
      final outbound = event.outbound.isEmpty ? '未知出口' : event.outbound;
      // Respect per-policy 记录命中: skip when every policy bound
      // to this outbound (pool name or `<policy>二跳`) opted out.
      final List<FlowPolicy> bound = _profile.policies.where((pol) {
        final ExitPool? pool = _profile.poolById(pol.poolId);
        return outbound == pool?.name || outbound == '${pol.name}二跳';
      }).toList();
      if (bound.isNotEmpty && bound.every((pol) => !pol.logHits)) {
        continue;
      }
      final key = '$outbound\u0000${event.rule}';
      final acc = _hits.putIfAbsent(
        key,
        () => _HitsAccumulator(outbound, event.outboundType, event.rule),
      );
      if (event.isNew) acc.connections++;
      if (event.uplinkDelta > 0) acc.uplinkBytes += event.uplinkDelta;
      if (event.downlinkDelta > 0) {
        acc.downlinkBytes += event.downlinkDelta;
      }
    }
  }

  /// Really delete log entries (the log center is the single
  /// place logs live, so clearing there clears everywhere,
  /// including the notification badge). With [where], only the
  /// matching (filtered) subset is removed. Returns how many
  /// entries were removed.
  int clearLogs({bool Function(EngineLogEntry entry)? where}) {
    final int before = _logs.length;
    if (where == null) {
      _logs.clear();
    } else {
      _logs.removeWhere(where);
    }
    final int removed = before - _logs.length;
    if (removed > 0) {
      _persist();
      notifyListeners();
    }
    return removed;
  }

  /// Plain-text recent log for copy/share from the log center.
  String exportLogs() => _logs
      .map((e) => '${e.latestAt.toIso8601String()} [${e.level}]'
          '${e.count > 1 ? ' (×${e.count})' : ''} ${e.message}')
      .join('\n');

  InsightsSnapshot get insights => InsightsSnapshot(
        hasData: _lastTraffic != null ||
            _totalUplinkBytes > 0 ||
            _totalDownlinkBytes > 0,
        sessionUplinkBytes: _lastTraffic?.uplinkBytes ?? 0,
        sessionDownlinkBytes: _lastTraffic?.downlinkBytes ?? 0,
        totalUplinkBytes: _totalUplinkBytes,
        totalDownlinkBytes: _totalDownlinkBytes,
        todayUplinkBytes: todayTraffic.uplinkBytes,
        todayDownlinkBytes: todayTraffic.downlinkBytes,
        logCount: _logs.length,
        errorCount: importantErrorCount,
        connectedSince: _connectedSince,
      );

  // -- rule-set updates ---------------------------------------------------------

  bool _updatingRuleSets = false;
  bool get updatingRuleSets => _updatingRuleSets;
  bool get rulesetUpdating => _updatingRuleSets;

  String? _rulesetStatus;
  String? get rulesetStatus => _rulesetStatus;

  /// Batch update progress: (done, total, current tag).
  (int, int, String)? _rulesetProgress;
  (int, int, String)? get rulesetProgress => _rulesetProgress;

  DateTime _lastRulesetNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// Progress notifications are throttled: every notify rebuilds
  /// the whole strategy page (rows + cards), so per-chunk/per-set
  /// notifies were the update jank. State fields always update;
  /// only the rebuild signal is coalesced to ~7/s.
  void _notifyRulesetProgress({bool force = false}) {
    final DateTime now = DateTime.now();
    if (!force &&
        now.difference(_lastRulesetNotify) <
            const Duration(milliseconds: 150)) {
      return;
    }
    _lastRulesetNotify = now;
    notifyListeners();
  }

  DateTime? get rulesetsUpdatedAt {
    DateTime? latest;
    for (final ref in _profile.ruleSets) {
      final at = ref.updatedAt;
      if (at != null && (latest == null || at.isAfter(latest))) {
        latest = at;
      }
    }
    return latest;
  }

  /// One-tap rule-set update for the active profile. Downloaded sets
  /// become local refs (path/version/updatedAt recorded) and the
  /// compiler then references the local files.
  List<RulesetUpdateResult> lastRulesetResults = const <RulesetUpdateResult>[];

  /// Returns a user-facing summary message. Failures are recorded
  /// on each set's [RuleSetRef.lastError] (and cleared on success)
  /// so the list can flag broken sets instead of failing silently.
  Future<String> updateRuleSets({
    bool force = false,
    String? sourceId,
  }) async {
    if (_updatingRuleSets) return '规则集正在更新中';
    _updatingRuleSets = true;
    _rulesetStatus = '正在更新规则集…';
    notifyListeners();
    try {
      final targets = _profile.ruleSets
          .where(
              (r) => r.enabled && (sourceId == null || r.sourceId == sourceId))
          .toList();
      final regular =
          targets.where((r) => r.sourceId != 'custom-single').toList();
      final custom =
          targets.where((r) => r.sourceId == 'custom-single').toList();
      final results = <RulesetUpdateResult>[];
      if (regular.isNotEmpty) {
        final updater = _rulesetUpdater();
        var lastProgressBucket = -1;
        final regularResults = await updater.updateAll(
          regular,
          force: force,
          onProgress: (done, total, tag) {
            _rulesetProgress = (done, targets.length, tag);
            _rulesetStatus = '正在更新规则集 $done/${targets.length}（$tag）';
            _notifyRulesetProgress();
          },
          onDownloadProgress: (tag, received, total) {
            // Byte progress, throttled to 16 KB buckets so a fast
            // mirror does not rebuild the page per chunk.
            final bucket = received ~/ (16 * 1024);
            if (bucket == lastProgressBucket) return;
            lastProgressBucket = bucket;
            final size = total == null
                ? _formatByteSize(received)
                : '${_formatByteSize(received)} / ${_formatByteSize(total)}';
            _rulesetStatus = '正在下载规则集 $tag（$size）';
            _notifyRulesetProgress();
          },
        );
        for (final r in regularResults) {
          results.add(RulesetUpdateResult(
            ref: r.error == null
                ? r.ref.copyWith(clearLastError: true)
                : r.ref.copyWith(lastError: _humanizeRulesetError(r.error!)),
            updated: r.updated,
            error: r.error,
          ));
        }
      }
      // User-added sets go through download + inspect so text /
      // source formats are re-validated and entry counts refresh;
      // the plain updater would reject anything that is not .srs.
      for (int i = 0; i < custom.length; i++) {
        final ref = custom[i];
        _rulesetProgress = (regular.length + i, targets.length, ref.tag);
        _rulesetStatus =
            '正在更新规则集 ${regular.length + i}/${targets.length}（${ref.displayName ?? ref.tag}）';
        _notifyRulesetProgress();
        final outcome = await _refreshCustomRef(ref, force: force);
        results.add(RulesetUpdateResult(
          ref: outcome.ref,
          updated: outcome.updated,
          error: outcome.error,
        ));
        _rulesetProgress = (regular.length + i + 1, targets.length, ref.tag);
        _notifyRulesetProgress();
      }
      final byTag = <String, RuleSetRef>{
        for (final r in results) r.ref.tag: r.ref,
      };
      _profile = _profile.copyWith(
        ruleSets:
            _profile.ruleSets.map((ref) => byTag[ref.tag] ?? ref).toList(),
      );
      final updated = results.where((r) => r.updated).length;
      final failed = results.where((r) => r.error != null).length;
      _rulesetStatus = targets.isEmpty
          ? '没有可更新的规则集'
          : failed == 0
              ? '规则集已更新（$updated 个有新版本）'
              : '规则集更新完成：$updated 个更新，$failed 个失败（失败原因已标在列表里）';
      _log(failed == 0 ? 'info' : 'warn', _rulesetStatus!);
      lastRulesetResults = results;
      _persist();
      _reloadIfRunning();
      return _rulesetStatus!;
    } catch (e) {
      _rulesetStatus = '规则集更新失败：${_humanizeRulesetError(e)}';
      _log('error', _rulesetStatus!);
      return _rulesetStatus!;
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
      notifyListeners();
    }
  }

  /// Update one set. [tag] may be a logical tag (the list row id):
  /// the first variant of that category is updated, preferring an
  /// enabled one. Exact tag matches win.
  Future<String> updateRuleSet(String tag) async {
    if (_updatingRuleSets) return '规则集正在更新中';
    RuleSetRef? ref = _profile.ruleSets.where((r) => r.tag == tag).firstOrNull;
    if (ref == null) {
      final variants = _profile.ruleSets
          .where((r) => r.logicalTag == tag)
          .toList()
        ..sort((a, b) => (b.enabled ? 1 : 0) - (a.enabled ? 1 : 0));
      ref = variants.firstOrNull;
    }
    if (ref == null) return '规则集不存在：$tag';
    final String label = ref.displayName ?? ref.logicalTag;
    _updatingRuleSets = true;
    _rulesetStatus = '正在更新 $label…';
    _rulesetProgress = (0, 1, ref.tag);
    notifyListeners();
    try {
      final RuleSetRef after;
      if (ref.sourceId == 'custom-single') {
        final outcome = await _refreshCustomRef(ref, force: true);
        after = outcome.ref;
        _replaceRuleSetRef(after);
        if (outcome.error != null) {
          _rulesetStatus = '$label 更新失败：${outcome.error}';
          _persist();
          return _rulesetStatus!;
        }
      } else {
        final updater = _rulesetUpdater();
        after = (await updater.update(ref, force: true))
            .copyWith(clearLastError: true);
        _replaceRuleSetRef(after);
      }
      _rulesetStatus = '$label 已更新';
      _persist();
      _reloadIfRunning();
      return _rulesetStatus!;
    } catch (e) {
      final String reason = _humanizeRulesetError(e);
      _replaceRuleSetRef(ref.copyWith(lastError: reason));
      _rulesetStatus = '$label 更新失败：$reason';
      _persist();
      return _rulesetStatus!;
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
      notifyListeners();
    }
  }

  void _replaceRuleSetRef(RuleSetRef ref) {
    _profile = _profile.copyWith(
      ruleSets:
          _profile.ruleSets.map((r) => r.tag == ref.tag ? ref : r).toList(),
    );
  }

  // -- custom rule-sets (paste-link / recommended) -----------------------------

  /// Source id for user-added single sets. Deliberately not
  /// 'custom' (that is the URL-template source); [_rebuildVariants]
  /// passes these through untouched.
  static const String customSingleSourceId = 'custom-single';

  /// Add rule-sets from pasted links: each URL is really downloaded
  /// (mirror fallback), inspected/validated, cached on disk, then
  /// bound either to [bindPolicyId]'s flow class or to a new/reused
  /// policy named after the set with disposition [action]
  /// ('proxy' = route via the default pool, 'direct', 'reject').
  /// The returned message has one line per URL: success with entry
  /// count / size, failure with a human-readable reason (also
  /// recorded as lastError when the set already existed).
  Future<({bool ok, String message})> addCustomRuleSets(
    List<String> urls, {
    String action = 'proxy',
    String? bindPolicyId,
    bool joinMyRecommendations = false,
  }) {
    return _addCustomRuleSetItems(
      <({String url, String? name, String? tag})>[
        for (final String url in urls) (url: url, name: null, tag: null),
      ],
      action: action,
      bindPolicyId: bindPolicyId,
      joinMyRecommendations: joinMyRecommendations,
    );
  }

  /// One-tap add of a recommended set, keeping its curated name/tag
  /// and suggested disposition.
  Future<String> addRecommendedRuleset(RecommendedRuleset r) async {
    final String? normalized = _tryNormalizeRulesetUrl(r.url);
    final bool already = _profile.ruleSets.any((ref) =>
        ref.logicalTag == r.tag ||
        (normalized != null &&
            ref.url != null &&
            _tryNormalizeRulesetUrl(ref.url!) == normalized));
    if (already) return '「${r.name}」已添加';
    final result = await _addCustomRuleSetItems(
      <({String url, String? name, String? tag})>[
        (url: r.url, name: r.name, tag: r.tag),
      ],
      action: r.suggestedAction,
    );
    return result.message;
  }

  Future<({bool ok, String message})> _addCustomRuleSetItems(
    List<({String url, String? name, String? tag})> items, {
    String action = 'proxy',
    String? bindPolicyId,
    bool joinMyRecommendations = false,
  }) async {
    if (_updatingRuleSets) {
      return (ok: false, message: '规则集正在更新中，请稍后再试');
    }
    if (bindPolicyId != null &&
        !_profile.policies.any((p) => p.id == bindPolicyId)) {
      return (ok: false, message: '要绑定的分类不存在，请重新选择');
    }
    final lines = <String>[];
    final pending = <({String url, String? name, String? tag})>[];
    final seen = <String>{};
    for (final item in items) {
      final String? normalized = _tryNormalizeRulesetUrl(item.url);
      if (normalized == null) {
        lines.add('✗ ${item.url.trim()}：不是有效的 http(s) 链接');
      } else if (seen.add(normalized)) {
        pending.add((url: normalized, name: item.name, tag: item.tag));
      }
    }
    if (pending.isEmpty) {
      return (
        ok: false,
        message: lines.isEmpty
            ? '没有可添加的链接，请先粘贴规则集地址'
            : <String>['添加失败', ...lines].join('\n'),
      );
    }
    _updatingRuleSets = true;
    _rulesetProgress = (0, pending.length, '');
    _rulesetStatus = '正在添加规则集 0/${pending.length}…';
    notifyListeners();
    int succeeded = 0;
    try {
      for (int i = 0; i < pending.length; i++) {
        final item = pending[i];
        _rulesetProgress = (i, pending.length, item.url);
        _rulesetStatus = '正在下载校验 ${i + 1}/${pending.length}…';
        notifyListeners();
        try {
          // Same URL already added: refresh that set in place
          // instead of inventing a duplicate tag.
          final RuleSetRef? existingByUrl = _profile.ruleSets
              .where((r) =>
                  r.url != null && _tryNormalizeRulesetUrl(r.url!) == item.url)
              .firstOrNull;
          final String name;
          final String tag;
          if (existingByUrl != null &&
              existingByUrl.sourceId == customSingleSourceId) {
            name = item.name ?? existingByUrl.displayName ?? existingByUrl.tag;
            tag = existingByUrl.tag;
          } else if (item.tag != null) {
            name = item.name ?? item.tag!;
            tag = _uniqueRuleSetTag(item.tag!);
          } else {
            final CustomRulesetDraft draft = inferCustomRuleset(
              item.url,
              existingTags: _profile.ruleSets.map((r) => r.tag).toSet(),
            );
            name = item.name ?? draft.name;
            tag = draft.tag;
          }
          // Same display name as another set: suffix it so every
          // custom entry stays independently identifiable (the tag
          // is already de-conflicted the same way).
          final String uniqueName = _uniqueRuleSetName(name, exceptTag: tag);
          final fetched = await _fetchInspectStore(
            url: item.url,
            tag: tag,
            name: uniqueName,
            existing: existingByUrl?.tag == tag ? existingByUrl : null,
          );
          final RuleSetRef storedRef = fetched.ref.copyWith(
            myRecommended: joinMyRecommendations ||
                (existingByUrl?.myRecommended ?? false),
          );
          final sets = List<RuleSetRef>.of(_profile.ruleSets);
          final int index = sets.indexWhere((r) => r.tag == tag);
          if (index >= 0) {
            sets[index] = storedRef;
          } else {
            sets.add(storedRef);
          }
          _profile = _profile.copyWith(ruleSets: sets);
          _bindCustomRuleSet(
            storedRef,
            action: action,
            bindPolicyId: bindPolicyId,
          );
          succeeded++;
          lines.add('✓ $uniqueName：${fetched.detail}');
        } catch (e) {
          final String reason = _humanizeRulesetError(e);
          // Record the failure on the pre-existing set (if any) so
          // the list flags it instead of looking healthy.
          final RuleSetRef? existingByUrl = _profile.ruleSets
              .where((r) =>
                  r.url != null && _tryNormalizeRulesetUrl(r.url!) == item.url)
              .firstOrNull;
          if (existingByUrl != null) {
            _replaceRuleSetRef(existingByUrl.copyWith(lastError: reason));
          }
          lines.add('✗ ${item.name ?? item.url}：$reason');
        }
        _rulesetProgress = (i + 1, pending.length, item.url);
        notifyListeners();
      }
    } finally {
      _updatingRuleSets = false;
      _rulesetProgress = null;
    }
    final int failed = lines.where((l) => l.startsWith('✗')).length;
    final String summary =
        failed == 0 ? '已添加 $succeeded 个规则集' : '添加完成：$succeeded 个成功，$failed 个失败';
    _rulesetStatus = summary;
    _log(failed == 0 ? 'info' : 'warn', summary);
    _persist();
    notifyListeners();
    if (succeeded > 0) _reloadIfRunning();
    return (
      ok: succeeded > 0 && failed == 0,
      message: <String>[summary, ...lines].join('\n'),
    );
  }

  String? _tryNormalizeRulesetUrl(String raw) {
    try {
      final String? normalized = normalizeRulesetUrl(raw.trim());
      if (normalized == null || normalized.isEmpty) return null;
      final Uri? uri = Uri.tryParse(normalized);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return null;
      }
      return normalized;
    } catch (_) {
      return null;
    }
  }

  String _uniqueRuleSetTag(String wanted) {
    final taken = _profile.ruleSets.map((r) => r.tag).toSet();
    if (!taken.contains(wanted)) return wanted;
    for (int i = 2;; i++) {
      final candidate = '$wanted-$i';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  String _uniqueRuleSetName(String wanted, {required String exceptTag}) {
    final taken = <String>{
      for (final r in _profile.ruleSets)
        if (r.tag != exceptTag && r.displayName != null) r.displayName!,
    };
    if (!taken.contains(wanted)) return wanted;
    for (int i = 2;; i++) {
      final candidate = '$wanted（$i）';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  static String _normalizeRulesetAction(String action) {
    switch (action.trim().toLowerCase()) {
      case 'direct':
      case '直连':
        return 'direct';
      case 'reject':
      case 'block':
      case '拦截':
        return 'reject';
      default:
        return 'proxy';
    }
  }

  String? get _defaultPoolId {
    for (final pool in _profile.pools) {
      if (pool.id == kFallbackPoolId) return pool.id;
    }
    final String? finalPoolId = _profile.finalPoolId;
    if (finalPoolId != null && _profile.pools.any((p) => p.id == finalPoolId)) {
      return finalPoolId;
    }
    return _profile.pools.isEmpty ? null : _profile.pools.first.id;
  }

  /// Bind a freshly added set: into [bindPolicyId]'s flow class
  /// when given, else a policy named after the set (reused when one
  /// with the same name/disposition already references it or
  /// exists), inserted after 国内直连 so broad proxy categories do
  /// not claim its traffic first, else before the catch-all.
  void _bindCustomRuleSet(
    RuleSetRef ref, {
    required String action,
    String? bindPolicyId,
  }) {
    final String tag = ref.logicalTag;
    if (bindPolicyId != null) {
      _profile = _profile.copyWith(
        policies: _profile.policies.map((p) {
          if (p.id != bindPolicyId || p.flowClass.ruleSetTags.contains(tag)) {
            return p;
          }
          return p.copyWith(
            flowClass: p.flowClass.copyWith(
              ruleSetTags: <String>[...p.flowClass.ruleSetTags, tag],
            ),
          );
        }).toList(),
      );
      return;
    }
    final String key = _normalizeRulesetAction(action);
    final String name = ref.displayName ?? tag;
    // Re-adding a set that is already bound keeps its binding; an
    // auto-created policy for this set alone follows the newly
    // chosen disposition. Otherwise every custom entry gets its
    // own policy — never merged into a same-named one.
    FlowPolicy? reuse;
    for (final p in _profile.policies) {
      if (p.flowClass.ruleSetTags.contains(tag)) {
        reuse = p;
        break;
      }
    }
    if (reuse != null) {
      final String reuseId = reuse.id;
      final bool autoOwn = reuse.flowClass.ruleSetTags.length == 1 &&
          (reuse.id.startsWith('pol-custom-') || reuse.name == name);
      _profile = _profile.copyWith(
        policies: _profile.policies.map((p) {
          if (p.id != reuseId) return p;
          if (!autoOwn) return p.copyWith(enabled: true);
          return p.copyWith(
            name: name,
            enabled: true,
            action: switch (key) {
              'direct' => const FlowAction.direct(),
              'reject' => const FlowAction.reject(),
              _ => const FlowAction.route(),
            },
            // poolId is ignored for direct/reject actions.
            poolId: key == 'proxy' ? _defaultPoolId : p.poolId,
          );
        }).toList(),
      );
      return;
    }
    final String stamp = DateTime.now().millisecondsSinceEpoch.toString();
    final policy = FlowPolicy(
      id: 'pol-custom-$stamp-${tag.hashCode.abs()}',
      name: name,
      flowClass: FlowClass(
        id: 'class-custom-$stamp-${tag.hashCode.abs()}',
        name: name,
        ruleSetTags: <String>[tag],
      ),
      action: switch (key) {
        'direct' => const FlowAction.direct(),
        'reject' => const FlowAction.reject(),
        _ => const FlowAction.route(),
      },
      poolId: key == 'proxy' ? _defaultPoolId : null,
    );
    final policies = List<FlowPolicy>.of(_profile.policies);
    int insertAt = policies.indexWhere((p) => p.id == 'policy-cn');
    if (insertAt >= 0) {
      insertAt += 1;
    } else {
      final int catchAll =
          policies.lastIndexWhere((p) => p.flowClass.isCatchAll);
      insertAt = catchAll >= 0 ? catchAll : policies.length;
    }
    policies.insert(insertAt, policy);
    _profile = _profile.copyWith(policies: policies);
  }

  /// Download (mirror fallback) → inspect/validate → atomic cache
  /// write. Throws with a human-readable message on any failure;
  /// nothing is persisted by the caller in that case.
  Future<({RuleSetRef ref, String detail})> _fetchInspectStore({
    required String url,
    required String tag,
    required String name,
    RuleSetRef? existing,
  }) async {
    final downloaded = await _downloadRulesetBytes(url);
    final RulesetInspection inspection =
        await inspectRulesetBytesAsync(downloaded.bytes, urlHint: url);
    final List<int> stored = inspection.storedBytes;
    final File target = File('${_store.rulesetDirectory}/$tag.srs');
    await target.parent.create(recursive: true);
    final File temp = File('${target.path}.tmp');
    await temp.writeAsBytes(stored, flush: true);
    await temp.rename(target.path);
    final ref = RuleSetRef(
      tag: tag,
      url: url,
      path: target.path,
      format: inspection.format,
      updateIntervalHours: existing?.updateIntervalHours ?? 168,
      downloadDetour: existing?.downloadDetour,
      version: existing?.version,
      updatedAt: DateTime.now(),
      enabled: true,
      sizeBytes: stored.length,
      lastSource: downloaded.host,
      sourceId: customSingleSourceId,
      displayName: name,
      entryCount: inspection.entryCount,
    );
    final String size = _formatByteSize(stored.length);
    final int? entryCount = inspection.entryCount;
    final String detail = entryCount != null && entryCount > 0
        ? '$entryCount 条 · $size'
        : (inspection.summary.trim().isNotEmpty
            ? inspection.summary.trim()
            : size);
    return (ref: ref, detail: detail);
  }

  /// Refresh one user-added set through the inspect pipeline.
  /// Never throws: the outcome carries the ref to persist (with
  /// lastError set on failure, cleared on success).
  Future<({RuleSetRef ref, bool updated, String? error})> _refreshCustomRef(
    RuleSetRef ref, {
    required bool force,
  }) async {
    final String? url = ref.url;
    if (url == null || url.isEmpty) {
      const String reason = '没有远程地址，无法更新';
      return (
        ref: ref.copyWith(lastError: reason),
        updated: false,
        error: reason
      );
    }
    if (!force && ref.path != null && ref.path!.isNotEmpty) {
      final DateTime? updatedAt = ref.updatedAt;
      final bool fresh = updatedAt != null &&
          ref.updateIntervalHours > 0 &&
          DateTime.now().difference(updatedAt).inHours <
              ref.updateIntervalHours &&
          await File(ref.path!).exists();
      if (fresh) {
        return (
          ref: ref.copyWith(clearLastError: true),
          updated: false,
          error: null
        );
      }
    }
    try {
      final fetched = await _fetchInspectStore(
        url: url,
        tag: ref.tag,
        name: ref.displayName ?? ref.tag,
        existing: ref,
      );
      return (
        ref: fetched.ref.copyWith(enabled: ref.enabled),
        updated: true,
        error: null,
      );
    } catch (e) {
      final String reason = _humanizeRulesetError(e);
      return (
        ref: ref.copyWith(lastError: reason),
        updated: false,
        error: reason
      );
    }
  }

  /// GET racing mirror candidates with retry/backoff (shared with
  /// the preset updater); while connected and the setting is on it
  /// tries the local mixed inbound first, then direct. Reports the
  /// serving host. Throws a human-readable [StateError].
  Future<({List<int> bytes, String host})> _downloadRulesetBytes(
    String url,
  ) async {
    try {
      final result = await downloadBytesRacing(
        url,
        proxyPort: _rulesetProxyPort,
        timeout: const Duration(seconds: 20),
        validate: (bytes) async {
          await inspectRulesetBytesAsync(bytes, urlHint: url);
        },
      );
      return (bytes: result.bytes, host: result.host);
    } on StateError catch (e) {
      throw StateError('下载失败：${e.message}');
    }
  }

  static String _formatByteSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(bytes >= 102400 ? 0 : 1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// Turn download/inspect failures into one human sentence.
  static String _humanizeRulesetError(Object error) {
    if (error is FormatException) {
      final String message = error.message.toString().trim();
      if (message.isNotEmpty) return message;
    }
    if (error is TimeoutException) return '连接超时，请检查网络后重试';
    if (error is SocketException) return '网络连接失败，请检查网络后重试';
    String text = error.toString().trim();
    for (final String prefix in const <String>[
      'StateError: ',
      'Exception: ',
      'HttpException: ',
    ]) {
      if (text.startsWith(prefix)) text = text.substring(prefix.length);
    }
    // Unwrap the updater's aggregate message to the root cause.
    final int aggregate = text.indexOf('所有下载源均失败：');
    if (aggregate >= 0) {
      text = text.substring(aggregate + '所有下载源均失败：'.length).trim();
    }
    final RegExpMatch? http = RegExp(r'HTTP (\d{3})').firstMatch(text);
    if (http != null) {
      final String code = http.group(1)!;
      return switch (code) {
        '404' => '链接不存在（HTTP 404），请确认地址是否正确',
        '403' => '下载被拒绝（HTTP 403），该链接可能需要登录或已失效',
        '401' => '需要登录才能下载（HTTP 401），请换一个公开链接',
        _ => '下载失败（HTTP $code），请稍后重试',
      };
    }
    if (text.contains('SocketException') ||
        text.contains('Failed host lookup') ||
        text.contains('Connection refused') ||
        text.contains('Connection reset') ||
        text.contains('Network is unreachable')) {
      return '网络连接失败，请检查网络后重试';
    }
    if (text.contains('TimeoutException') || text.contains('timed out')) {
      return '连接超时，请检查网络后重试';
    }
    if (text.contains('校验失败') || text.contains('verification')) {
      return '下载到的内容不是有效的规则集，请确认链接指向规则集文件';
    }
    if (text.length > 160) text = '${text.substring(0, 160)}…';
    return text.isEmpty ? '未知错误' : text;
  }

  // -- persistence ---------------------------------------------------------------

  bool _loaded = false;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_app != null && !_app.loaded) {
      await _app.load();
    }
    if (_app != null) _syncFromApp();
    final state = await _store.load();
    if (state != null) {
      try {
        if (_app == null) {
          final profileJson = state['profile'];
          if (profileJson is Map) {
            _profile = RoutingProfile.fromJson(
              profileJson.map((k, v) => MapEntry(k.toString(), v)),
            );
          }
          final nodesJson = state['nodes'];
          if (nodesJson is List) {
            _nodes = nodesJson
                .whereType<Map>()
                .map((e) => ProxyNode.fromJson(
                      e.map((k, v) => MapEntry(k.toString(), v)),
                    ))
                .toList();
          }
        }
        _totalUplinkBytes = (state['totalUplinkBytes'] as num?)?.toInt() ?? 0;
        _totalDownlinkBytes =
            (state['totalDownlinkBytes'] as num?)?.toInt() ?? 0;
        _dailyTraffic
          ..clear()
          ..addAll(dailyTrafficFromJson(state['dailyTraffic']));
        pruneDailyTraffic(_dailyTraffic, now: _clock());
        final logsJson = state['logs'];
        if (logsJson is List) {
          _logs
            ..clear()
            ..addAll(logsJson.whereType<Map>().map(
                  (e) => EngineLogEntry.fromJson(
                    e.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                ));
        }
      } catch (_) {
        // Keep preset defaults on any shape mismatch.
      }
    }
    _profile = _mergePresetAdditions(_profile);
    _profile = _profile.copyWith(
      ruleSets: _rebuildVariants(
        _profile.ruleSets,
        _profile.enabledRulesetSources,
        customTemplate: _profile.customRulesetTemplate,
      ),
    );
    _loaded = true;
    _syncAutomationRules();
    _syncPlatformSettings();
    startAutoMaintenance();
    notifyListeners();
    // Extract bundled rule-sets in the background so the strategy
    // page shows local copies and first connect downloads nothing.
    unawaited(_installBundledRulesets());
  }

  int get rulesetAutoUpdateIntervalHours =>
      _app?.settings.rulesetAutoUpdateIntervalHours ?? 168;
  bool get rulesetAutoUpdateEnabled => _app?.settings.rulesetAutoUpdate ?? true;

  /// 连接时走代理下载规则集 (default on): while connected, rule-set
  /// downloads go through the local mixed inbound first and fall
  /// back to the direct mirror race if that route fails.
  bool get rulesetDownloadViaProxy =>
      _app?.settings.rulesetDownloadViaProxy ?? true;

  int get _rulesetProxyPort =>
      connected && rulesetDownloadViaProxy && _profile.mixedPort > 0
          ? _profile.mixedPort
          : 0;

  HttpRulesetUpdater _rulesetUpdater({Duration? timeout}) => HttpRulesetUpdater(
        directoryPath: _store.rulesetDirectory,
        timeout: timeout ?? const Duration(seconds: 30),
        proxyPort: _rulesetProxyPort,
      );

  void setRulesetAutoUpdate({bool? enabled, int? intervalHours}) {
    _app?.updateSettings((s) {
      if (enabled != null) s.rulesetAutoUpdate = enabled;
      if (intervalHours != null) {
        s.rulesetAutoUpdateIntervalHours = intervalHours;
      }
    });
    notifyListeners();
    if (enabled ?? rulesetAutoUpdateEnabled) {
      unawaited(_maintenanceTick());
    }
  }

  Timer? _maintenanceTimer;

  /// Periodic housekeeping while the app process is alive:
  /// rule-set auto-update when enabled and the newest cached set
  /// is over a day old. Idempotent; safe to call from load().
  void startAutoMaintenance() {
    if (_app == null) return;
    _maintenanceTimer ??= Timer.periodic(const Duration(minutes: 30), (_) {
      unawaited(_maintenanceTick());
    });
    unawaited(_maintenanceTick());
  }

  Future<void> _maintenanceTick() async {
    final AppSettings? s = _app?.settings;
    if (s == null || !s.rulesetAutoUpdate || _updatingRuleSets) return;
    final DateTime? latest = rulesetsUpdatedAt;
    final int intervalHours =
        s.rulesetAutoUpdateIntervalHours.clamp(1, 24 * 30);
    final bool stale = latest == null ||
        _clock().difference(latest) > Duration(hours: intervalHours);
    if (!stale) return;
    // Only refresh sets that already have a local cache copy or
    // when connected: a cold start must not spend its first
    // minutes downloading (connect backfills within its budget).
    final bool anyCached = _profile.ruleSets
        .any((r) => r.enabled && r.path != null && r.path!.isNotEmpty);
    if (!anyCached && !connected) return;
    await updateRuleSets(force: false);
  }

  void _persist() {
    _writeProfileToApp();
    unawaited(_store.save(<String, dynamic>{
      'version': 1,
      'activePresetId': _profile.id,
      if (_app == null) 'profile': _profile.toJson(),
      if (_app == null) 'nodes': _nodes.map((n) => n.toJson()).toList(),
      'totalUplinkBytes': _totalUplinkBytes,
      'totalDownlinkBytes': _totalDownlinkBytes,
      'dailyTraffic': _dailyTraffic.map(
        (String day, DailyTraffic t) =>
            MapEntry<String, dynamic>(day, t.toJson()),
      ),
      'logs': _logs
          .skip(_logs.length > 100 ? _logs.length - 100 : 0)
          .map((e) => e.toJson())
          .toList(),
    }).catchError((Object _) {}));
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _maintenanceTimer?.cancel();
    _exitProbeTimer?.cancel();
    _allNodesProbeTimer?.cancel();
    _logNotifyTimer?.cancel();
    _logPersistTimer?.cancel();
    _automation?.stop();
    _cancelWatchdog();
    _app?.removeListener(_syncFromApp);
    unawaited(_eventSub?.cancel());
    super.dispose();
  }
}
