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

import '../core/compiler.dart';
import '../core/models.dart';
import '../core/presets.dart';
import '../core/ruleset_updater.dart';
import '../data/app_controller.dart';
import '../platform/kernel_channel.dart';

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
  });

  final DateTime at;
  final String level;
  final String message;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'at': at.toIso8601String(),
        'level': level,
        'message': message,
      };

  factory EngineLogEntry.fromJson(Map<String, dynamic> json) => EngineLogEntry(
        at: DateTime.tryParse('${json['at']}') ?? DateTime.now(),
        level: '${json['level'] ?? 'info'}',
        message: '${json['message'] ?? ''}',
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
  final int logCount;
  final int errorCount;
  final DateTime? connectedSince;

  int get connectedSeconds => connectedSince == null
      ? 0
      : DateTime.now().difference(connectedSince!).inSeconds;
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
  EngineController({AppController? app, EngineStateStore? store})
      : _app = app,
        _store = store ?? MemoryEngineStateStore() {
    _profile = _app?.state.activeProfile?.clone() ?? recommendedProfile();
    if (_app != null) {
      _nodes = List<ProxyNode>.of(_app.visibleNodes);
      _app.addListener(_syncFromApp);
    }
    _subscribeEvents();
  }

  final AppController? _app;
  final EngineStateStore _store;
  bool _writingToApp = false;

  void _syncFromApp() {
    if (_writingToApp || _app == null) return;
    _nodes = List<ProxyNode>.of(_app.visibleNodes);
    final RoutingProfile? incoming = _app.state.activeProfile;
    if (incoming != null &&
        jsonEncode(incoming.toJson()) != jsonEncode(_profile.toJson())) {
      _profile = incoming.clone();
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
    final ids = pool.nodeIds.toSet();
    return _nodes.where((node) {
      if (node.protocol == ProxyProtocol.unknown) return false;
      if (pool.includeAll || ids.contains(node.id)) return true;
      return node.region != null &&
          pool.regionFilter
              .map((r) => r.toUpperCase())
              .contains(node.region!.toUpperCase());
    }).toList();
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

  /// Switch the whole four-layer wiring to a preset. Pool selector
  /// choices (auto/manual + picked node) carry over by pool id so
  /// flipping presets does not lose the user's exit selection.
  void selectPreset(String presetId) {
    if (presetId == _profile.id) return;
    RoutingProfile? next;
    for (final preset in presetProfiles()) {
      if (preset.id == presetId) next = preset;
    }
    if (next == null) return;

    final carry = <String, FlowPolicy>{};
    for (final policy in _profile.policies) {
      if (policy.poolId != null) {
        carry.putIfAbsent(policy.poolId!, () => policy);
      }
    }
    _profile = next.copyWith(
      pools: next.pools.map((pool) {
        for (final old in _profile.pools) {
          if (old.id == pool.id) {
            return pool.copyWith(
              selectorType: old.selectorType,
              selectedNodeId: old.selectedNodeId,
              clearSelectedNodeId: old.selectedNodeId == null,
            );
          }
        }
        return pool;
      }).toList(),
      policies: next.policies.map((policy) {
        final old = policy.poolId == null ? null : carry[policy.poolId];
        if (old == null) return policy;
        return policy.copyWith(
          selectorType: old.selectorType,
          selectedNodeId: old.selectedNodeId,
          clearSelectedNodeId: old.selectedNodeId == null,
        );
      }).toList(),
      // Keep locally cached rule-set copies across preset switches.
      ruleSets: next.ruleSets.map((ref) {
        for (final old in _profile.ruleSets) {
          if (old.tag == ref.tag && old.path != null) {
            return ref.copyWith(
              path: old.path,
              version: old.version,
              updatedAt: old.updatedAt,
            );
          }
        }
        return ref;
      }).toList(),
    );
    _log('info', '已切换预置方案：${_profile.name}');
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

  void setRuleSetEnabled(String tag, bool enabled) {
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets
          .map((r) => r.tag == tag ? r.copyWith(enabled: enabled) : r)
          .toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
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
  }) {
    _profile = _profile.copyWith(
      policies: _profile.policies
          .map((p) => p.id == policyId
              ? p.copyWith(
                  name: name,
                  poolId: poolId,
                  selectorType: selectorType,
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

  /// Creates a route policy from a new flow class (domain suffixes),
  /// bound to the default pool; inserted before the catch-all.
  void addClassPolicy(String name, List<String> domainSuffixes) {
    final String id = 'pol-${DateTime.now().millisecondsSinceEpoch}';
    final policy = FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(
        id: 'class-$id',
        name: name,
        domainSuffixes: domainSuffixes,
      ),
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
  }) {
    _profile = _profile.copyWith(
      policies: _profile.policies.map((p) {
        if (p.id != policyId) return p;
        final FlowClass old = p.flowClass;
        return p.copyWith(
          flowClass: FlowClass(
            id: old.id,
            name: name ?? old.name,
            domains: old.domains,
            domainSuffixes: domainSuffixes ?? old.domainSuffixes,
            domainKeywords: old.domainKeywords,
            domainRegexes: old.domainRegexes,
            ipCidrs: old.ipCidrs,
            ports: old.ports,
            portRanges: old.portRanges,
            processNames: old.processNames,
            processPaths: old.processPaths,
            packageNames: old.packageNames,
            protocols: old.protocols,
            networks: old.networks,
            ruleSetTags: old.ruleSetTags,
            invert: old.invert,
          ),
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
    if (_profile.policies.any((p) => p.poolId == poolId)) return false;
    _profile = _profile.copyWith(
      pools: _profile.pools.where((p) => p.id != poolId).toList(),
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

  void deleteRuleSet(String tag) {
    _profile = _profile.copyWith(
      ruleSets: _profile.ruleSets.where((r) => r.tag != tag).toList(),
    );
    _persist();
    notifyListeners();
    _reloadIfRunning();
  }

  void setPolicyEnabled(String policyId, bool enabled) {
    _profile = _profile.copyWith(
      policies: _profile.policies
          .map((p) => p.id == policyId ? p.copyWith(enabled: enabled) : p)
          .toList(),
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

  void _onKernelEvent(KernelEvent event) {
    switch (event) {
      case KernelStateEvent(:final state, :final message):
        _kernelState = state;
        _kernelAvailable = true;
        if (state == KernelState.running) {
          _connectedSince ??= DateTime.now();
          _lastError = null;
        }
        if (state == KernelState.stopped) _connectedSince = null;
        if (state == KernelState.error && message != null) {
          _lastError = message;
        }
        if (message != null && message.isNotEmpty) {
          _log(state == KernelState.error ? 'error' : 'info', message);
        }
      case KernelTrafficEvent(:final stats):
        _onTraffic(stats);
      case KernelLogEvent(:final level, :final message, :final epochMs):
        _log(
          level,
          message,
          at: epochMs > 0 ? DateTime.fromMillisecondsSinceEpoch(epochMs) : null,
        );
    }
    notifyListeners();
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

    _kernelState = KernelState.starting;
    _lastError = null;
    notifyListeners();

    try {
      final config = compileConfig(_profile, _nodes);
      final configJson = jsonEncode(config);
      final prepared = await KernelChannel.prepareVpn();
      if (!prepared) {
        _kernelState = KernelState.stopped;
        _lastError = '等待 VPN 授权：请在系统弹窗中允许后再次点按连接。';
        _log('warn', _lastError!);
        notifyListeners();
        return false;
      }
      final accepted =
          await KernelChannel.start(configJson, profileName: _profile.name);
      _kernelAvailable = true;
      if (!accepted) {
        _kernelState = KernelState.error;
        _lastError = '内核拒绝启动（配置未被接受）';
        _log('error', _lastError!);
        notifyListeners();
        return false;
      }
      _log('info', '内核启动请求已受理（方案：${_profile.name}）');
      notifyListeners();
      return true;
    } on MissingPluginException {
      _kernelAvailable = false;
      _kernelState = KernelState.error;
      _lastError = '内核未集成：当前构建不含 sing-box 内核（libbox），'
          '连接功能待内核合并后可用。';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } on PlatformException catch (e) {
      _kernelState = KernelState.error;
      _lastError = '内核启动失败：${e.message ?? e.code}';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    } catch (e) {
      _kernelState = KernelState.error;
      _lastError = '连接失败：$e';
      _log('error', _lastError!);
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    if (_kernelState == KernelState.stopped) return;
    _kernelState = KernelState.stopping;
    notifyListeners();
    try {
      await KernelChannel.stop();
      _kernelState = KernelState.stopped;
      _connectedSince = null;
    } on MissingPluginException {
      _kernelAvailable = false;
      _kernelState = KernelState.stopped;
      _connectedSince = null;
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

  /// Hot-reload the running kernel after a profile edit. Fire and
  /// forget; failures land in [lastError] / logs.
  void _reloadIfRunning() {
    if (!connected) return;
    unawaited(() async {
      try {
        final configJson = jsonEncode(compileConfig(_profile, _nodes));
        await KernelChannel.start(configJson, profileName: _profile.name);
        _log('info', '配置已热重载');
      } catch (e) {
        _lastError = '配置热重载失败：$e';
        _log('error', _lastError!);
      }
      notifyListeners();
    }());
  }

  // -- traffic / logs / insights ----------------------------------------------

  static const int _maxTrafficPoints = 60;
  static const int _maxLogEntries = 300;

  final List<TrafficPoint> _trafficHistory = <TrafficPoint>[];
  List<TrafficPoint> get trafficHistory =>
      List<TrafficPoint>.unmodifiable(_trafficHistory);

  TrafficStats? _lastTraffic;
  TrafficStats? get lastTraffic => _lastTraffic;

  int _totalUplinkBytes = 0;
  int _totalDownlinkBytes = 0;

  final List<EngineLogEntry> _logs = <EngineLogEntry>[];
  List<EngineLogEntry> get logs => List<EngineLogEntry>.unmodifiable(_logs);

  void _onTraffic(TrafficStats stats) {
    final previous = _lastTraffic;
    if (previous != null) {
      // Session counters reset on kernel restart; only accumulate
      // positive deltas into the lifetime totals.
      final upDelta = stats.uplinkBytes - previous.uplinkBytes;
      final downDelta = stats.downlinkBytes - previous.downlinkBytes;
      if (upDelta > 0) _totalUplinkBytes += upDelta;
      if (downDelta > 0) _totalDownlinkBytes += downDelta;
    }
    _lastTraffic = stats;
    _trafficHistory.add(TrafficPoint(
      at: DateTime.now(),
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

  void _log(String level, String message, {DateTime? at}) {
    _logs.add(EngineLogEntry(
      at: at ?? DateTime.now(),
      level: level,
      message: message,
    ));
    if (_logs.length > _maxLogEntries) {
      _logs.removeRange(0, _logs.length - _maxLogEntries);
    }
  }

  InsightsSnapshot get insights => InsightsSnapshot(
        hasData: _lastTraffic != null ||
            _totalUplinkBytes > 0 ||
            _totalDownlinkBytes > 0,
        sessionUplinkBytes: _lastTraffic?.uplinkBytes ?? 0,
        sessionDownlinkBytes: _lastTraffic?.downlinkBytes ?? 0,
        totalUplinkBytes: _totalUplinkBytes,
        totalDownlinkBytes: _totalDownlinkBytes,
        logCount: _logs.length,
        errorCount: _logs.where((e) => e.level == 'error').length,
        connectedSince: _connectedSince,
      );

  // -- rule-set updates ---------------------------------------------------------

  bool _updatingRuleSets = false;
  bool get updatingRuleSets => _updatingRuleSets;
  bool get rulesetUpdating => _updatingRuleSets;

  String? _rulesetStatus;
  String? get rulesetStatus => _rulesetStatus;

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

  /// Returns a user-facing summary message.
  Future<String> updateRuleSets({
    bool force = false,
  }) async {
    if (_updatingRuleSets) return '规则集正在更新中';
    _updatingRuleSets = true;
    _rulesetStatus = '正在更新规则集…';
    notifyListeners();
    try {
      final updater =
          HttpRulesetUpdater(directoryPath: _store.rulesetDirectory);
      final results = await updater.updateAll(
        _profile.ruleSets,
        force: force,
      );
      final byTag = <String, RuleSetRef>{
        for (final r in results) r.ref.tag: r.ref,
      };
      _profile = _profile.copyWith(
        ruleSets:
            _profile.ruleSets.map((ref) => byTag[ref.tag] ?? ref).toList(),
      );
      final updated = results.where((r) => r.updated).length;
      final failed = results.where((r) => r.error != null).length;
      _rulesetStatus = failed == 0
          ? '规则集已更新（$updated 个有新版本）'
          : '规则集更新完成：$updated 个更新，$failed 个失败';
      _log(failed == 0 ? 'info' : 'warn', _rulesetStatus!);
      lastRulesetResults = results;
      _persist();
      _reloadIfRunning();
      return _rulesetStatus!;
    } catch (e) {
      _rulesetStatus = '规则集更新失败：$e';
      _log('error', _rulesetStatus!);
      return _rulesetStatus!;
    } finally {
      _updatingRuleSets = false;
      notifyListeners();
    }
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
    _loaded = true;
    notifyListeners();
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
      'logs': _logs
          .skip(_logs.length > 100 ? _logs.length - 100 : 0)
          .map((e) => e.toJson())
          .toList(),
    }).catchError((Object _) {}));
  }

  @override
  void dispose() {
    _app?.removeListener(_syncFromApp);
    unawaited(_eventSub?.cancel());
    super.dispose();
  }
}
