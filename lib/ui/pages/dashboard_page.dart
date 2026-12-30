import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/daily_traffic.dart';
import '../../data/home_cards.dart';
import '../../data/node_probe.dart';
import '../../data/app_store.dart' show NodeLatency;
import '../../data/node_view.dart' show protocolLabelOf, regionNameOf;
import '../../platform/kernel_channel.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/log_center.dart';
import '../widgets/network_card.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';
import '../widgets/traffic_sparkline.dart';
import 'subscriptions_page.dart';

/// 首页 — 连接开关、模式分段、流量与会话、当前出口与网络。
///
/// Everything shown is wired to real state: connection/mode go through
/// [EngineController] (mode = the built-in direct / recommended /
/// global presets, hot-reloaded while running), traffic and session
/// numbers come from kernel traffic events. Where the kernel
/// does not report a metric yet (per-connection count, measured exit
/// IP) the UI says so instead of inventing a number.
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.engine,
    required this.controller,
    required this.exits,
    required this.selectedExit,
    required this.onToggleConnection,
    required this.onExitSelected,
    this.onOpenProxy,
    this.active = true,
  });

  final EngineController engine;

  /// Shared persisted latency store: the proxy page's speed test
  /// writes here, the home route rows read here (and vice versa).
  final AppController controller;

  /// Real imported nodes as exit views (empty before first import).
  final List<ExitNode> exits;
  final ExitNode? selectedExit;
  final Future<void> Function() onToggleConnection;
  final ValueChanged<ExitNode> onExitSelected;

  /// Switches to the proxy tab (shell-provided when wired). The
  /// empty-exit state taps through to it; without it the same
  /// proxy page is pushed as a full page so the entry is never
  /// a dead end.
  final VoidCallback? onOpenProxy;

  /// False while another tab is in front (the shell keeps this
  /// page mounted in an IndexedStack). Pauses the ring pulse and
  /// the 1s session ticker, and defers card rebuilds until the
  /// page is shown again.
  final bool active;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

/// Home-screen routing mode, mapped onto the engine's preset profiles:
/// 直连 = preset-direct, 规则 = preset-daily （日常； any other
/// non-direct/non-global profile also reads as 规则）, 全局 =
/// preset-global.
enum _Mode { direct, rules, global }

class _DashboardPageState extends State<DashboardPage>
    with SingleTickerProviderStateMixin {
  EngineController get engine => widget.engine;
  bool get connected => engine.connected;
  bool get _busy => engine.busy;

  late final AnimationController _pulse;
  Timer? _ticker;
  Timer? _pulseStopTimer;
  bool? _pulseConnected;

  /// Coalesced rebuild tick shared by every per-card
  /// [ListenableBuilder]. Engine/controller notifications are
  /// merged here instead of reaching the cards directly:
  /// structural changes (connection state, profile, exits,
  /// error, theme/language) bump immediately, everything else
  /// (traffic samples, log lines, connection counts) is
  /// throttled to one bump per [_cardTickInterval], and while
  /// the tab is inactive bumps are deferred until it is shown.
  /// Per-card signatures (see [_cardSignature]) then decide
  /// which cards actually rebuild.
  final ValueNotifier<int> _cardTick = ValueNotifier<int>(0);
  Timer? _cardTickTimer;
  static const Duration _cardTickInterval = Duration(milliseconds: 400);

  /// Structural inputs whose change must reach the cards without
  /// throttle delay (connect/disconnect feedback, mode switch,
  /// node import, error banner, theme/language switch).
  int _structuralSignature() {
    final settings = widget.controller.settings;
    return Object.hash(
      connected,
      _busy,
      engine.kernelState,
      engine.connectStage,
      engine.lastError,
      identityHashCode(engine.profile),
      identityHashCode(widget.exits),
      widget.selectedExit?.id,
      settings.language,
      settings.themeMode,
      settings.themeId,
      settings.customThemeSeed,
      settings.homeAnimation,
      Object.hashAll(widget.controller.homeCardIds),
    );
  }

  int? _lastStructuralSignature;

  void _bumpCardTick() {
    _cardTickTimer?.cancel();
    _cardTickTimer = null;
    if (mounted) _cardTick.value++;
  }

  /// Merge one engine/controller notification into the card
  /// tick: immediate for structural changes, throttled
  /// otherwise, deferred while the tab is inactive.
  void _scheduleCardTick() {
    if (!widget.active) return; // deferred; activation bumps
    final int structural = _structuralSignature();
    if (structural != _lastStructuralSignature) {
      _lastStructuralSignature = structural;
      _bumpCardTick();
      return;
    }
    if (_cardTickTimer != null) return; // already coalescing
    _cardTickTimer = Timer(_cardTickInterval, _bumpCardTick);
  }

  /// Session-duration seconds for the 流量与会话 card. The 1 s
  /// ticker writes here only, so ticking rebuilds just the
  /// duration text, never the page.
  final ValueNotifier<int> _durationSeconds = ValueNotifier<int>(0);

  /// Last built widget per card id + the data signature it was
  /// built from. A signature hit returns the cached widget, so
  /// e.g. a traffic event does not rebuild the exit card.
  final Map<String, (int, Widget)> _cardMemo = <String, (int, Widget)>{};

  /// Signature of the page shell (card order + error-banner
  /// presence). The shell only [setState]s when this changes;
  /// everything else updates through the per-card builders.
  int? _shellSignature;

  /// In-flight speed-test results, overlaid on the shared store
  /// until the sweep lands and is recorded into it. Full
  /// [ProbeResult]s so a failure keeps its reason （超时 vs 未连通）.
  /// Not a second source of truth: once recorded, the overlay is
  /// cleared and every page reads the same values.
  final Map<String, ProbeResult> _probeOverlay = <String, ProbeResult>{};
  bool _probing = false;

  /// Cache for [_latencyMs]: building it walks every node, and
  /// it used to be a plain getter called repeatedly inside sort
  /// comparators and per-row builds (O(n) per call). Invalidated
  /// by any engine/controller notification and by probe-overlay
  /// mutations on this page.
  Map<String, int?>? _latencyCache;
  int _latencyGeneration = 0;
  int _latencyCacheGeneration = -1;

  void _invalidateLatency() => _latencyGeneration++;

  /// Latency per node id from the shared persisted store
  /// ([AppController.recordLatencies] / `latencyOf`, written by the
  /// proxy page, this page and kernel urltest reports alike), with
  /// any in-flight sweep overlaid. A present key with a null value
  /// means "measured, failed"; an absent key means 未测速.
  Map<String, int?> get _latencyMs {
    final Map<String, int?>? cached = _latencyCache;
    if (cached != null && _latencyCacheGeneration == _latencyGeneration) {
      return cached;
    }
    final Map<String, int?> latencies = <String, int?>{};
    // widget.exits (info nodes already excluded, stable identity
    // from the shell) instead of engine.nodes, whose getter
    // copies the whole list on every call.
    for (final ExitNode exit in widget.exits) {
      final latency = widget.controller.latencyOf(exit.id);
      if (latency != null) latencies[exit.id] = latency.latencyMs;
    }
    for (final MapEntry<String, ProbeResult> e in _probeOverlay.entries) {
      if (!e.value.unsupported) latencies[e.key] = e.value.latencyMs;
    }
    final Map<String, int?> result = Map<String, int?>.unmodifiable(latencies);
    _latencyCache = result;
    _latencyCacheGeneration = _latencyGeneration;
    return result;
  }

  /// Failure wording for [nodeId]'s latest measurement （超时 /
  /// 未连通 / UDP 不支持）; null when it succeeded or was never
  /// measured. Overlay first, then the shared store.
  String? _latencyFailureLabel(String nodeId) {
    final ProbeResult? overlay = _probeOverlay[nodeId];
    if (overlay != null) return overlay.failureLabel;
    return widget.controller.latencyOf(nodeId)?.failureLabel;
  }

  /// Whether the current-exit stacked card is expanded to show one
  /// route row per exit pool. Collapsed (default) shows only the
  /// current exit row.
  bool _routesExpanded = false;

  /// Manual-mode node list: collapsed shows the first 5 nodes
  /// in-page (no nested scrolling); 展开全部 shows every match.
  bool _manualExpanded = false;

  /// Home card edit mode: drag to reorder, remove, add from the
  /// library. Every change persists immediately via the controller.
  bool _editingCards = false;

  /// Manual-mode node list search on the current-exit card.
  final TextEditingController _exitSearchController = TextEditingController();
  String _exitQuery = '';

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: AppMotion.toast,
    );
    _durationSeconds.value = engine.insights.connectedSeconds;
    _lastStructuralSignature = _structuralSignature();
    engine.addListener(_onEngineChange);
    widget.controller.addListener(_onControllerChange);
    _syncPulse();
    _syncTicker();
  }

  /// Session duration ticks once a second while the tab is in
  /// front; only the duration text listens, so this never
  /// rebuilds the page. Paused entirely on other tabs.
  void _syncTicker() {
    if (!widget.active) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final int seconds = engine.insights.connectedSeconds;
      if (_durationSeconds.value != seconds) {
        _durationSeconds.value = seconds;
      }
    });
  }

  /// Engine/controller notification: invalidate the latency
  /// cache, keep the pulse + duration in sync, and rebuild the
  /// shell only when its structure (card order, error banner)
  /// actually changed. Card contents update through their own
  /// [ListenableBuilder]s.
  /// Engine notification (traffic/log/connection events land
  /// here at kernel cadence): never invalidates the latency
  /// cache — latency writes all go through the controller —
  /// and reaches the cards only via the merged/throttled tick.
  void _onEngineChange() {
    _syncPulse();
    final int seconds = engine.insights.connectedSeconds;
    if (_durationSeconds.value != seconds) {
      _durationSeconds.value = seconds;
    }
    _onExternalChange();
  }

  /// Controller notification: settings, favorites and the shared
  /// latency store live here, so this is the only external
  /// source that invalidates the latency cache.
  void _onControllerChange() {
    _invalidateLatency();
    _syncPulse();
    _onExternalChange();
  }

  void _onExternalChange() {
    if (!mounted) return;
    _scheduleCardTick();
    final int signature = _computeShellSignature();
    if (signature != _shellSignature) {
      setState(() => _shellSignature = signature);
    }
  }

  int _computeShellSignature() => Object.hash(
        Object.hashAll(widget.controller.homeCardIds),
        engine.lastError != null && !connected,
      );

  @override
  void didUpdateWidget(DashboardPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine ||
        oldWidget.controller != widget.controller) {
      oldWidget.engine.removeListener(_onEngineChange);
      oldWidget.controller.removeListener(_onControllerChange);
      engine.addListener(_onEngineChange);
      widget.controller.addListener(_onControllerChange);
      _invalidateLatency();
      _cardMemo.clear();
      _shellSignature = null;
      _lastStructuralSignature = null;
      _syncPulse();
    }
    if (!identical(oldWidget.exits, widget.exits) ||
        oldWidget.selectedExit?.id != widget.selectedExit?.id) {
      // New exit list identity = nodes/latency/source changed in
      // the shell; cached cards keyed on the old list are stale.
      _invalidateLatency();
      _cardMemo.clear();
      _scheduleCardTick();
    }
    if (oldWidget.active != widget.active) {
      _syncPulse();
      _syncTicker();
      if (widget.active) {
        // Catch up on everything deferred while off-tab, and
        // refresh the session duration immediately.
        final int seconds = engine.insights.connectedSeconds;
        if (_durationSeconds.value != seconds) {
          _durationSeconds.value = seconds;
        }
        _lastStructuralSignature = _structuralSignature();
        _bumpCardTick();
      }
    }
  }

  /// 首页动画 setting: `always` (default) repeats forever;
  /// `stopAfter` plays while connecting and for a few seconds
  /// after connecting, then rests so the ring costs no frames.
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      _syncPulse();
    }
  }

  void _syncPulse() {
    if (_reduceMotion) {
      // System reduced motion wins over the 首页动画 setting:
      // the ring rests at its settled state, no repeating pulse.
      _pulseStopTimer?.cancel();
      if (_pulse.isAnimating) _pulse.stop();
      _pulse.value = 0;
      return;
    }
    if (!widget.active) {
      // Off-tab: the ring must not burn frames in the stack.
      _pulseStopTimer?.cancel();
      if (_pulse.isAnimating) _pulse.stop();
      return;
    }
    final bool always = widget.controller.settings.homeAnimation == 'always';
    if (_busy || (always && connected)) {
      _pulseStopTimer?.cancel();
      if (!_pulse.isAnimating) _pulse.repeat();
      _pulseConnected = connected;
      return;
    }
    if (!connected) {
      // Disconnected the painter draws a static ring (no
      // breathe, no orbit dot), so a repeating controller
      // only burned a frame every vsync for nothing — the
      // default 'always' mode did this forever.
      _pulseStopTimer?.cancel();
      if (_pulse.isAnimating) _pulse.stop();
      _pulse.value = 0;
      _pulseConnected = connected;
      return;
    }
    if (connected != _pulseConnected) {
      _pulseConnected = connected;
      _pulseStopTimer?.cancel();
      if (!_pulse.isAnimating) _pulse.repeat();
      if (connected) {
        _pulseStopTimer = Timer(const Duration(seconds: 8), () {
          if (mounted) _pulse.stop();
        });
      } else {
        _pulse.stop();
        _pulse.value = 0;
      }
    }
  }

  @override
  void dispose() {
    engine.removeListener(_onEngineChange);
    widget.controller.removeListener(_onControllerChange);
    _pulseStopTimer?.cancel();
    _ticker?.cancel();
    _cardTickTimer?.cancel();
    _cardTick.dispose();
    _durationSeconds.dispose();
    _exitSearchController.dispose();
    _pulse.dispose();
    super.dispose();
  }

  _Mode get _mode => switch (engine.profile.id) {
        'preset-direct' => _Mode.direct,
        'preset-global' => _Mode.global,
        _ => _Mode.rules,
      };

  static const Map<_Mode, String> _modeLabels = <_Mode, String>{
    _Mode.direct: '直连',
    _Mode.rules: '规则',
    _Mode.global: '全局',
  };

  static const Map<_Mode, String> _modePresetIds = <_Mode, String>{
    _Mode.direct: 'preset-direct',
    _Mode.rules: 'preset-daily',
    _Mode.global: 'preset-global',
  };

  String get _stateLabel => switch (engine.kernelState) {
        KernelState.running => '已连接',
        KernelState.starting => '连接中',
        KernelState.stopping => '断开中',
        KernelState.error => '连接失败',
        KernelState.stopped => '未连接',
      };

  @override
  Widget build(BuildContext context) {
    _shellSignature = _computeShellSignature();
    final List<String> cards = widget.controller.homeCardIds;
    if (_editingCards) return _editList(context, cards);
    // Lazy list: only visible cards are built, one item per card.
    final List<List<String>> items = <List<String>>[
      for (final String id in cards) <String>[id],
    ];
    final bool showError = engine.lastError != null && !connected;
    // Item 0 is the top bar, then the optional error banner,
    // then one item per card, then
    // the empty-home placeholder when every card was removed.
    final int headerCount = showError ? 2 : 1;
    final int itemCount = headerCount + items.length + (cards.isEmpty ? 1 : 0);
    return ListView.builder(
      // pageBottom clears the 70px floating nav + its 10px gap;
      // the safe-area inset stacks under the nav, so it must be
      // added or the last card slides under the capsule on
      // gesture-bar devices.
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      itemCount: itemCount,
      itemBuilder: (BuildContext context, int index) {
        if (index == 0) {
          return Padding(
            key: const ValueKey<String>('home-top-bar'),
            padding: const EdgeInsets.only(bottom: AppSpacing.lg),
            child: _isolatedSection(
              'top-bar',
              (BuildContext context) => _topBar(context),
            ),
          );
        }
        if (showError && index == 1) {
          return Padding(
            key: const ValueKey<String>('home-error'),
            padding: const EdgeInsets.only(bottom: AppSpacing.cardGap),
            child: _isolatedSection(
              'error-banner',
              (BuildContext context) => _errorBanner(context),
            ),
          );
        }
        final int cardIndex = index - headerCount;
        if (cardIndex >= items.length) {
          return KeyedSubtree(
            key: const ValueKey<String>('home-empty'),
            child: _emptyHome(context),
          );
        }
        final List<String> group = items[cardIndex];
        final bool last = cardIndex == items.length - 1;
        return Padding(
          key: ValueKey<String>('home-item-${group.join('-')}'),
          padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.cardGap),
          child: _isolatedCard(context, group.first),
        );
      },
    );
  }

  /// One home card, isolated from the rest of the page: it
  /// listens to engine/controller itself, is repaint-isolated,
  /// and (for cards with a data signature) returns its cached
  /// widget when nothing it displays has changed — so a traffic
  /// event rebuilds the traffic/session cards, not the exit
  /// card's manual node list.
  Widget _isolatedCard(BuildContext context, String id) {
    return _MemoScope(
      // A cached card's tap closures capture the BuildContext it
      // was built with; when this item leaves the tree (scrolled
      // away, card removed, edit mode toggled) that context dies,
      // so drop the memo entry and rebuild fresh next time.
      onDispose: () => _cardMemo.remove(id),
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: _cardTick,
          builder: (BuildContext context, Widget? child) {
            final int? signature = _cardSignature(context, id);
            if (signature != null) {
              final (int, Widget)? hit = _cardMemo[id];
              if (hit != null && hit.$1 == signature) return hit.$2;
              final Widget built = _cardById(context, id);
              _cardMemo[id] = (signature, built);
              return built;
            }
            return _cardById(context, id);
          },
        ),
      ),
    );
  }

  /// Same isolation for the top bar / error banner, keyed by
  /// [memoKey] in the shared memo map.
  Widget _isolatedSection(
    String memoKey,
    Widget Function(BuildContext context) buildSection,
  ) {
    return _MemoScope(
      onDispose: () => _cardMemo.remove(memoKey),
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: _cardTick,
          builder: (BuildContext context, Widget? child) {
            final int signature = memoKey == 'top-bar'
                ? Object.hash(
                    _commonSignature(context),
                    connected,
                    _busy,
                    engine.kernelState,
                    engine.insights.errorCount,
                    engine.profile.tunEnabled,
                    engine.profile.mixedPort,
                    engine.kernelVersion,
                    _editingCards,
                  )
                : Object.hash(
                    _commonSignature(context),
                    engine.lastError,
                    connected,
                  );
            final (int, Widget)? hit = _cardMemo[memoKey];
            if (hit != null && hit.$1 == signature) return hit.$2;
            final Widget built = buildSection(context);
            _cardMemo[memoKey] = (signature, built);
            return built;
          },
        ),
      ),
    );
  }

  /// Theme / locale inputs every card depends on, so a theme or
  /// language switch never serves a stale cached card. An int
  /// version hash, not a concatenated string: signatures are
  /// computed on every (throttled) tick and must stay cheap.
  int _commonSignature(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final settings = widget.controller.settings;
    return Object.hash(
      theme.brightness,
      theme.colorScheme.primary.toARGB32(),
      MediaQuery.textScalerOf(context).scale(10),
      settings.language,
      settings.themeMode,
      settings.themeId,
      settings.customThemeSeed,
      settings.homeAnimation,
    );
  }

  /// Data signature per card: a tick whose signature is
  /// unchanged returns the cached widget instead of rebuilding
  /// (log/connection chatter ticks far more often than any
  /// card's data changes). Every field the card reads must
  /// appear here, or the card would serve stale data.
  int? _cardSignature(BuildContext context, String id) {
    final int common = _commonSignature(context);
    switch (id) {
      case HomeCards.connection:
        final ExitNode? node = widget.selectedExit;
        return Object.hash(
          common,
          connected,
          _busy,
          engine.kernelState,
          engine.connectStage,
          engine.profile.id,
          engine.profile.name,
          node?.id,
          node?.name,
          node == null ? null : _latencyMs[node.id],
          widget.exits.isEmpty,
          identityHashCode(widget.onToggleConnection),
        );
      case HomeCards.exit:
        return Object.hash(common, _exitSignature());
      case HomeCards.trafficSession:
        // Live card, but only when its data actually moved:
        // log/connection notifies tick at up to ~3/s while
        // connected and used to rebuild the whole card (rates,
        // sparkline, today bars) every 400 ms tick. A traffic
        // sample replaces lastTraffic (and appends history /
        // today totals with it), so identity + totals cover
        // every rendered value; the duration text has its own
        // ValueListenable inside the cached widget.
        final today = engine.todayTraffic;
        return Object.hash(
          common,
          connected,
          identityHashCode(engine.lastTraffic),
          engine.connectionsIn,
          engine.connectionsOut,
          today.day,
          today.uplinkBytes,
          today.downlinkBytes,
        );
      case HomeCards.network:
        // Static between exit changes: rebuilding it per tick
        // recomputed every pool's probe option (pool membership
        // + current-exit resolution per pool). Inputs: profile
        // (pools/policies/mixed port), nodes, latency (predicted
        // node labels), kernel selections, LAN/IPv6 settings.
        final settings = widget.controller.settings;
        return Object.hash(
          common,
          connected,
          identityHashCode(engine.profile),
          identityHashCode(widget.exits),
          engine.nodesFingerprint,
          _latencyGeneration,
          widget.selectedExit?.id,
          settings.lanShareEnabled,
          settings.lanPort,
          settings.lanAuthEnabled,
          settings.lanUsername,
          settings.ipv6Mode,
          Object.hashAll(engine.profile.pools
              .map((ExitPool pool) => engine.kernelSelectedNodeId(pool))),
        );
      default:
        return null;
    }
  }

  /// Cached exit-card signature + the input versions it was
  /// computed from. The full hash walks pools and exits, so it
  /// is only recomputed when a version input actually moved:
  /// exit-list identity (nodes/latency/source from the shell),
  /// profile identity, latency generation, kernel selections,
  /// or this page's local state. Traffic ticks hit the cache.
  int? _exitSignatureCache;
  int? _exitSignatureKey;

  /// Everything the current-exit card reads: connection state,
  /// profile + pools, exits, per-node latency identity (a new
  /// [NodeLatency] object is stored on every measurement, so
  /// identity captures value + score + failure wording),
  /// favorites, kernel selection, and this page's local state.
  /// Returned as an int version hash — no full string
  /// concatenation over every node on every tick.
  int _exitSignature() {
    final ExitPool? primary = _primaryPool;
    // Kernel selection is read for the primary pool always and
    // for every pool while the route rows are expanded; it can
    // change without a profile/exits change, so it is part of
    // the cache key (pools are few).
    final int kernelKey = Object.hashAll(
      engine.profile.pools
          .where((ExitPool pool) => _routesExpanded || pool.id == primary?.id)
          .map((ExitPool pool) => engine.kernelSelectedNodeId(pool)),
    );
    final int key = Object.hash(
      connected,
      _probing,
      _routesExpanded,
      _manualExpanded,
      _exitQuery,
      widget.selectedExit?.id,
      identityHashCode(widget.onExitSelected),
      identityHashCode(widget.exits),
      identityHashCode(engine.profile),
      Object.hashAll(engine.profile.policies.map(
        (FlowPolicy policy) => Object.hash(
          policy.id,
          policy.enabled,
          policy.action.type,
          policy.poolId,
          policy.name,
          policy.flowClass.packageNames.length,
        ),
      )),
      engine.profile.finalDirect,
      engine.profile.finalPoolId,
      _latencyGeneration,
      _probeOverlay.length,
      kernelKey,
    );
    final int? cached = _exitSignatureCache;
    if (cached != null && _exitSignatureKey == key) return cached;
    final int signature = Object.hash(
      key,
      Object.hashAll(engine.profile.pools.map(
        (ExitPool pool) => Object.hash(
          pool.id,
          pool.name,
          pool.selectorType,
          pool.selectedNodeId,
          Object.hashAll(pool.nodeIds),
          Object.hashAll(pool.regionFilter),
          Object.hashAll(pool.excludedNodeIds),
          Object.hashAll(pool.chainNodeIds),
          pool.includeAll,
          pool.includeDirect,
          pool.includeReject,
        ),
      )),
      Object.hashAll(widget.exits.map(
        (ExitNode exit) => Object.hash(
          exit.id,
          exit.name,
          exit.regionCode,
          exit.protocol,
          exit.sourceName,
          identityHashCode(widget.controller.latencyOf(exit.id)),
          _probeOverlay[exit.id]?.latencyMs,
          _probeOverlay[exit.id]?.error,
          widget.controller.isFavoriteNode(exit.id),
        ),
      )),
    );
    _exitSignatureCache = signature;
    _exitSignatureKey = key;
    return signature;
  }

  Widget _cardById(BuildContext context, String id) => switch (id) {
        HomeCards.connection => Column(
            children: <Widget>[
              _powerSection(context),
              const SizedBox(height: AppSpacing.md),
              _modeSegment(context),
            ],
          ),
        HomeCards.trafficSession => _trafficSessionCard(context),
        HomeCards.exit => _exitStackCard(context),
        HomeCards.network => _networkCard(context),
        _ => const SizedBox.shrink(),
      };

  /// Network card with per-pool exit measurement. The selector
  /// defaults to the default exit （兜底池， or direct in a
  /// final-direct scene); every other pool is selectable and
  /// measured through its `probe-<poolId>` mixed-inbound user.
  Widget _networkCard(BuildContext context) {
    final settings = widget.controller.settings;
    // Mirror the compiler: probe users are omitted when LAN
    // sharing widens the mixed port (the local credential must
    // not bypass LAN auth), so pool selection is unavailable
    // there and measurement uses the LAN credentials on the
    // actual route instead. LAN auth is mandatory, so
    // incomplete credentials mean no LAN listener at all.
    final bool lanAuthIncomplete =
        settings.lanUsername.trim().isEmpty || settings.lanPassword.isEmpty;
    final bool lanSharesMixed = settings.lanShareEnabled &&
        !lanAuthIncomplete &&
        settings.lanPort >= 1 &&
        settings.lanPort <= 65535 &&
        settings.lanPort == engine.profile.mixedPort &&
        engine.profile.mixedPort > 0;
    return NetworkCard(
      connected: connected,
      proxyPort: connected ? engine.profile.mixedPort : 0,
      pools: _networkProbeOptions(),
      probeAvailable: !lanSharesMixed,
      probeUnavailableReason: lanSharesMixed
          ? context.pick(
              '局域网共享占用混合端口时不可选池检测，显示实际路线出口',
              'Pool selection unavailable while LAN sharing uses the mixed port',
            )
          : null,
      fallbackUsername: lanSharesMixed ? settings.lanUsername.trim() : null,
      fallbackPassword: lanSharesMixed ? settings.lanPassword : null,
      ipv6Mode: settings.ipv6Mode,
      // Kernel selections included: an auto pool switching
      // nodes inside the kernel must re-measure instead of
      // leaving the previous exit IP on screen. Policy
      // bindings included: re-routing a category to another
      // pool changes which exit the probe route takes.
      refreshKey: <String>[
        widget.selectedExit?.id ?? '',
        engine.profile.finalPoolId ?? '',
        '${engine.profile.finalDirect}',
        '${settings.lanShareEnabled}:${settings.lanPort}:'
            '${settings.lanAuthEnabled}:${settings.ipv6Mode}',
        for (final ExitPool pool in engine.profile.pools)
          '${pool.id}:${pool.selectorType.name}:'
              '${pool.selectedNodeId ?? ''}:'
              '${engine.kernelSelectedNodeId(pool) ?? ''}',
        for (final FlowPolicy policy in engine.profile.policies)
          if (policy.enabled)
            '${policy.id}:${policy.action.type.name}:'
                '${policy.poolId ?? ''}:${policy.chainPoolId ?? ''}',
      ].join('|'),
    );
  }

  /// Selector options: default exit first (the final pool is
  /// not repeated), then every other pool.
  List<NetworkProbeOption> _networkProbeOptions() {
    final profile = engine.profile;
    if (profile.pools.isEmpty && !profile.finalDirect) {
      return const <NetworkProbeOption>[];
    }
    final ExitPool? finalPool = profile.finalDirect
        ? null
        : (profile.poolById(profile.finalPoolId) ??
            (profile.pools.isEmpty ? null : profile.pools.first));
    return <NetworkProbeOption>[
      if (profile.finalDirect)
        const NetworkProbeOption(
          name: '默认出口 · 直连',
          nodeLabel: '直连',
          isDefault: true,
          expectsDirect: true,
        )
      else if (finalPool != null)
        _probeOptionOf(finalPool,
            name: '默认出口 · ${finalPool.name}', isDefault: true),
      for (final ExitPool pool in profile.pools)
        if (pool.id != finalPool?.id) _probeOptionOf(pool, name: pool.name),
    ];
  }

  NetworkProbeOption _probeOptionOf(
    ExitPool pool, {
    required String name,
    bool isDefault = false,
  }) {
    NetworkProbeOption option(String node, String basis,
            {bool expectsDirect = false}) =>
        NetworkProbeOption(
          name: name,
          poolId: pool.id,
          nodeLabel: node,
          basisLabel: basis,
          isDefault: isDefault,
          expectsDirect: expectsDirect,
        );
    if (pool.isChain) {
      // Traffic exits from the last usable hop.
      final Map<String, ProxyNode> byId = <String, ProxyNode>{
        for (final ProxyNode node in engine.nodes) node.id: node,
      };
      for (final String id in pool.chainNodeIds.reversed) {
        final ProxyNode? hop = byId[id];
        if (hop != null) return option(hop.name, '代理链末跳');
      }
      return option('暂无可用跳板', '');
    }
    if (pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId &&
        pool.includeDirect) {
      return option('直连', '手动固定', expectsDirect: true);
    }
    if (pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId &&
        pool.includeReject) {
      return option('拦截（REJECT）', '手动固定');
    }
    if (engine.kernelSelectedTag(pool) == 'direct') {
      return option('直连', '内核当前选择', expectsDirect: true);
    }
    final List<ProxyNode> members = engine.poolMembers(pool);
    if (members.isEmpty && !pool.includeDirect) {
      return option('暂无可用节点', '');
    }
    final ({ProxyNode? node, String basis}) current =
        _currentExitOf(pool, members);
    return option(current.node?.name ?? '由内核自动选择', current.basis);
  }

  static const Map<String, (IconData, String, String)> _cardMeta =
      <String, (IconData, String, String)>{
    HomeCards.connection: (
      Icons.power_settings_new,
      '连接状态',
      '连接圆环与直连/规则/全局模式',
    ),
    HomeCards.exit: (Icons.route_outlined, '当前出口', '当前节点、路线与最快节点'),
    HomeCards.trafficSession: (Icons.show_chart, '流量与会话', '实时速率、会话与今日流量'),
    HomeCards.network: (
      Icons.public_outlined,
      '网络出口',
      '所选出口池的 IPv4 / IPv6 出口与地区',
    ),
  };

  Widget _emptyHome(BuildContext context) {
    return SectionCard(
      child: Column(
        children: <Widget>[
          Icon(
            Icons.dashboard_customize_outlined,
            size: 30,
            color: context.palette.textMuted,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '首页卡片已全部移除',
            style: AppText.of(context)
                .body(context.palette.textPrimary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '点下方按钮或右上角编辑按钮，从卡片库添加回来。',
            style: AppText.of(context).bodySmall(),
          ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
            ),
            onPressed: () => _showCardLibrary(context, const <String>[]),
            icon: const Icon(Icons.add, size: 18),
            label: Text(context.tr('添加卡片')),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Card edit mode: reorder / remove / add / reset
  // ------------------------------------------------------------------
  Widget _editList(BuildContext context, List<String> cards) {
    return ReorderableListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      buildDefaultDragHandles: false,
      onReorderItem: (int oldIndex, int newIndex) {
        // Index 0 is the header, the last index the add/reset footer.
        if (oldIndex == 0 || oldIndex > cards.length) return;
        if (newIndex == 0) newIndex = 1;
        if (newIndex > cards.length + 1) newIndex = cards.length + 1;
        final List<String> next = List<String>.of(cards);
        final String moved = next.removeAt(oldIndex - 1);
        // onReorderItem already adjusts newIndex for the removal.
        next.insert((newIndex - 1).clamp(0, next.length), moved);
        widget.controller.setHomeCards(next);
      },
      children: <Widget>[
        Column(
          key: const ValueKey<String>('home-edit-header'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _isolatedSection(
                'top-bar', (BuildContext context) => _topBar(context)),
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.cardPadding),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(
                  color: AppColors.accent.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.edit_outlined, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '编辑首页卡片：拖动排序，点 × 移除，底部添加。改动即时保存。',
                      style: AppText.of(context).bodySmall(),
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _editingCards = false),
                    child: Text(context.tr('完成')),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.cardGap),
          ],
        ),
        for (int i = 0; i < cards.length; i++)
          Padding(
            key: ValueKey<String>('home-card-${cards[i]}'),
            padding: const EdgeInsets.only(bottom: AppSpacing.cardGap),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    ReorderableDragStartListener(
                      index: i + 1,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Icon(
                          Icons.drag_handle,
                          size: 20,
                          color: context.palette.textMuted,
                        ),
                      ),
                    ),
                    Icon(_cardMeta[cards[i]]!.$1, size: 17),
                    const SizedBox(width: AppSpacing.s6),
                    Expanded(
                      child: Text(
                        context.tr(_cardMeta[cards[i]]!.$2),
                        style: AppText.of(context)
                            .body(context.palette.textPrimary)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: '移除${_cardMeta[cards[i]]!.$2}卡片',
                      constraints:
                          const BoxConstraints(minWidth: 44, minHeight: 44),
                      icon: const Icon(Icons.close, size: 19),
                      onPressed: () => widget.controller.setHomeCards(
                        cards.where((String c) => c != cards[i]).toList(),
                      ),
                    ),
                  ],
                ),
                IgnorePointer(child: _isolatedCard(context, cards[i])),
              ],
            ),
          ),
        Column(
          key: const ValueKey<String>('home-edit-footer'),
          children: <Widget>[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: () => _showCardLibrary(context, cards),
                icon: const Icon(Icons.add, size: 18),
                label: Text(context.tr('添加卡片')),
              ),
            ),
            if (widget.controller.homeCardsCustomised)
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: () {
                  widget.controller.resetHomeCards();
                  showSkySnackBar(context, '已恢复默认首页布局');
                },
                child: Text(context.tr('恢复默认布局')),
              ),
          ],
        ),
      ],
    );
  }

  void _showCardLibrary(BuildContext context, List<String> cards) {
    final List<String> available =
        HomeCards.all.where((String id) => !cards.contains(id)).toList();
    _showSheet(
      context,
      title: context.tr('卡片库'),
      subtitle: '点按添加到首页末尾，之后可拖动排序',
      children: <Widget>[
        if (available.isEmpty)
          const _SheetEmpty(
            icon: Icons.dashboard_customize_outlined,
            title: '卡片都在首页上了',
            detail: '移除某张卡片后，它会回到卡片库。',
          )
        else
          for (final String id in available)
            ListTile(
              minTileHeight: AppSpacing.rowHeight,
              contentPadding: EdgeInsets.zero,
              leading: Container(
                width: AppSpacing.iconTile,
                height: AppSpacing.iconTile,
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(AppRadius.iconTile),
                ),
                child:
                    Icon(_cardMeta[id]!.$1, size: 18, color: AppColors.accent),
              ),
              title: Text(context.tr(_cardMeta[id]!.$2)),
              subtitle: Text(_cardMeta[id]!.$3),
              trailing: const Icon(Icons.add_circle_outline),
              onTap: () {
                widget.controller.setHomeCards(<String>[...cards, id]);
                Navigator.of(context).pop();
                showSkySnackBar(context, '已添加「${_cardMeta[id]!.$2}」卡片');
              },
            ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Top bar: title + version, status capsule, notification bell
  // ------------------------------------------------------------------
  Widget _topBar(BuildContext context) {
    final int errors = engine.insights.errorCount;
    final String inbound = engine.profile.tunEnabled
        ? 'TUN'
        : '${context.tr('混合端口')} ${engine.profile.mixedPort}';
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Narrow screens: the status capsule drops the inbound
        // detail (the version line below repeats it) instead of
        // squeezing the title. The capsule only moves to its own
        // row when the measured title + capsule + both buttons
        // really do not fit -- an estimated width/text-scale
        // threshold used to drop it on phones where one row was
        // fine. The app title is never shrunk with a FittedBox --
        // it used to render at ~27px instead of 32px on every
        // <380px phone.
        final TextScaler scaler = MediaQuery.textScalerOf(context);
        final bool narrow = constraints.maxWidth < 380;
        final TextStyle titleStyle = AppText.of(context)
            .pageTitle()
            .copyWith(fontSize: AppType.hero, height: 1.15);
        // Measure the title at its real rendered width (font /
        // text scale vary): the capsule only shares the title
        // row when title + gaps + both 44px buttons + a minimum
        // capsule really fit, otherwise it drops to its own row
        // instead of the title being shrunk to make room.
        final TextPainter titlePainter = TextPainter(
          text: TextSpan(text: AppConfig.appName, style: titleStyle),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final double titleWidth = titlePainter.width;
        titlePainter.dispose();
        // Measure the capsule label the same way, then add its
        // real chrome (padding, status dot, gap, border) so the
        // one-row decision uses actual widths at the current
        // font and text scale instead of a fixed allowance.
        final String capsuleLabel = narrow
            ? context.tr(_stateLabel)
            : '${context.tr(_stateLabel)} · $inbound';
        final TextStyle capsuleStyle =
            AppText.of(context).caption(context.palette.textPrimary);
        final TextPainter capsulePainter = TextPainter(
          text: TextSpan(text: capsuleLabel, style: capsuleStyle),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final double capsuleWidth =
            capsulePainter.width + AppSpacing.s10 * 2 + 7 + AppSpacing.s6 + 2;
        capsulePainter.dispose();
        final bool compact =
            titleWidth + AppSpacing.sm * 3 + capsuleWidth + 44 * 2 >
                constraints.maxWidth;
        // Extreme large text: even title + buttons overflow, so
        // the buttons join the capsule row below the title.
        final bool buttonsBelow =
            titleWidth + AppSpacing.sm * 2 + 44 * 2 > constraints.maxWidth;
        final bool titleOverflows = titleWidth > constraints.maxWidth;
        final Widget title = Text(
          AppConfig.appName,
          maxLines: 1,
          softWrap: false,
          // Only when the title alone is wider than the row
          // (extreme text scale) does it ellipsize instead of
          // overflowing; it is never shrunk to fit.
          overflow: titleOverflows ? TextOverflow.ellipsis : null,
          style: titleStyle,
        );
        final Widget capsule = Container(
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s10, vertical: AppSpacing.s6),
          decoration: BoxDecoration(
            color: context.palette.surface,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: context.palette.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              StatusDot(
                color: connected
                    ? context.palette.success
                    : (_busy
                        ? context.palette.warning
                        : (engine.kernelState == KernelState.error
                            ? context.palette.danger
                            : AppColors.neutral)),
                size: 7,
              ),
              const SizedBox(width: AppSpacing.s6),
              Flexible(
                child: Text(
                  capsuleLabel,
                  style: capsuleStyle,
                ),
              ),
            ],
          ),
        );
        final Widget editButton = Tooltip(
          message: context.tr(_editingCards ? '完成编辑' : '编辑首页卡片'),
          child: Material(
            color: context.palette.surface,
            shape: CircleBorder(
              side: BorderSide(color: context.palette.border),
            ),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => setState(() => _editingCards = !_editingCards),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Icon(
                  _editingCards
                      ? Icons.check
                      : Icons.dashboard_customize_outlined,
                  size: 20,
                ),
              ),
            ),
          ),
        );
        final Widget bell = Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Tooltip(
              message: errors > 0
                  ? context.pick(
                      '日志中心（$errors 条错误）', 'Log Center ($errors errors)')
                  : context.tr('日志中心'),
              child: Material(
                color: context.palette.surface,
                shape: CircleBorder(
                  side: BorderSide(color: context.palette.border),
                ),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => showLogCenter(
                    context,
                    engine: engine,
                    initialLevel: errors > 0 ? '错误' : '全部级别',
                  ),
                  child: const SizedBox(
                    width: 44,
                    height: 44,
                    child: Icon(Icons.notifications_none_outlined, size: 20),
                  ),
                ),
              ),
            ),
            if (errors > 0)
              Positioned(
                right: -2,
                top: -2,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.s5,
                    vertical: AppSpacing.s1,
                  ),
                  decoration: BoxDecoration(
                    color: context.palette.danger,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    errors > 99 ? '99+' : '$errors',
                    style: const TextStyle(
                      color: AppColors.white,
                      fontSize: AppType.micro,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        );
        // Alignment: title (+ version line below) flush left;
        // capsule + edit + bell form one right-aligned group
        // whose right edge matches the cards below. The capsule
        // keeps its intrinsic width (Align inside the Flexible
        // absorbs slack on its left, never stretches it), and
        // group spacing is uniformly AppSpacing.sm.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                if (titleOverflows) Flexible(child: title) else title,
                if (!compact) ...<Widget>[
                  const SizedBox(width: AppSpacing.sm),
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: capsule,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  editButton,
                  const SizedBox(width: AppSpacing.sm),
                  bell,
                ] else if (!buttonsBelow) ...<Widget>[
                  const Spacer(),
                  editButton,
                  const SizedBox(width: AppSpacing.sm),
                  bell,
                ],
              ],
            ),
            if (compact) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              if (buttonsBelow)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: capsule,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    editButton,
                    const SizedBox(width: AppSpacing.sm),
                    bell,
                  ],
                )
              else
                // Capsule alone on row two, left-aligned with
                // the title/version column instead of hanging
                // under the button group.
                Align(
                  alignment: Alignment.centerLeft,
                  child: capsule,
                ),
            ],
            const SizedBox(height: AppSpacing.xxs),
            // Version / kernel / inbound wrap to a second line
            // instead of ellipsizing the kernel version or port
            // away on narrow screens / large text.
            Text(
              '${context.pick('版本', 'Version')} ${AppConfig.versionLabel}'
              '${engine.kernelVersionLabel != null ? ' · ${context.pick('内核', 'Core')} ${engine.kernelVersionLabel}' : ''}'
              // Inbound (TUN / mixed port) already sits in the
              // status capsule; only repeat it here when the
              // narrow capsule drops it.
              '${narrow ? ' · $inbound' : ''}',
              style: AppText.of(context).caption(),
            ),
          ],
        );
      },
    );
  }

  Widget _errorBanner(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: context.palette.danger.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.card),
        border:
            Border.all(color: context.palette.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.error_outline, size: 18, color: context.palette.danger),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              engine.lastError ?? '',
              style: AppText.of(context).bodySmall(context.palette.danger),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Central power button with concentric rings
  // ------------------------------------------------------------------
  Widget _powerSection(BuildContext context) {
    final ExitNode? node = widget.selectedExit;
    final String subtitle;
    if (_busy) {
      subtitle = engine.connectStage ?? '处理中，点按取消';
    } else if (connected) {
      final int? ms = node == null ? null : _latencyMs[node.id];
      subtitle = node == null
          ? '点按断开'
          : '${node.name}${ms != null ? ' · $ms ms' : ''}，点按断开';
    } else if (widget.exits.isEmpty && _mode != _Mode.direct) {
      subtitle = '尚未导入节点，先到「代理」页添加';
    } else {
      subtitle = '点按连接';
    }
    return Column(
      children: <Widget>[
        Semantics(
          button: true,
          toggled: connected,
          label: context.pick(
            connected ? '断开连接' : '连接',
            connected ? 'Disconnect' : 'Connect',
          ),
          hint: subtitle,
          onTap: () => widget.onToggleConnection(),
          child: ExcludeSemantics(
            child: GestureDetector(
              onTap: () => widget.onToggleConnection(),
              child: RepaintBoundary(
                child: SizedBox(
                  width: 216,
                  height: 216,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      // Only the ring repaints per pulse frame
                      // (the painter listens to the controller
                      // directly, no widget rebuild per frame);
                      // the centre disc below (with its blur
                      // shadow) is a static sibling.
                      CustomPaint(
                        size: const Size(216, 216),
                        painter: _RingPainter(
                          palette: context.palette,
                          active: connected,
                          busy: _busy,
                          pulse: _pulse,
                        ),
                      ),
                      Container(
                        width: 142,
                        height: 142,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color.alphaBlend(
                            context.palette.surface,
                            context.palette.backgroundRaised,
                          ),
                          border: Border.all(
                            color: context.palette.borderStrong,
                          ),
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: context.palette.shadowColor,
                              blurRadius: 24,
                              offset: const Offset(0, 10),
                              spreadRadius: -12,
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Icon(
                              Icons.power_settings_new,
                              size: 34,
                              color: connected
                                  ? context.palette.success
                                  : (_busy
                                      ? context.palette.warning
                                      : context.palette.textMuted),
                            ),
                            const SizedBox(height: AppSpacing.s6),
                            Text(
                              _busy
                                  ? (engine.connectStage ??
                                      context.tr(_stateLabel))
                                  : context.tr(_stateLabel),
                              style: AppText.of(context).numeric(size: 20),
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        // Full wrap: the connect stage (rule-set name / progress)
        // must not ellipsize; the disc above keeps the 1-line
        // short state.
        Text(
          subtitle,
          style: AppText.of(context).bodySmall(),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Mode segment: 直连 / 规则 / 全局 (preset profiles, hot reload)
  // ------------------------------------------------------------------
  Widget _modeSegment(BuildContext context) {
    final String hint = switch (_mode) {
      _Mode.direct => '全部直连，仅拦截广告',
      _Mode.rules => '按策略分流：${engine.profile.name}',
      _Mode.global => '除局域网与广告外，全部走代理',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SegmentedCapsule(
          options: _Mode.values.map((_Mode m) => _modeLabels[m]!).toList(),
          selected: _modeLabels[_mode]!,
          onSelected: (String label) {
            final _Mode next = _Mode.values.firstWhere(
              (_Mode m) => _modeLabels[m] == label,
            );
            _switchMode(next);
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '$hint${connected ? ' · 切换后自动热重载' : ''}',
          style: AppText.of(context).caption(),
        ),
      ],
    );
  }

  Future<void> _switchMode(_Mode next) async {
    if (next == _mode) return;
    // Unsaved user-scene edits get the same protection as on
    // the strategy page: update first, switch without saving,
    // or cancel — never silently lose them to a mode tap.
    if (engine.activeSceneDirty) {
      final String? choice = await showDialog<String>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text(context.pick('有未保存的修改', 'Unsaved changes')),
          content: Text(context.pick(
            '规则模板「${engine.profile.name}」有未保存修改。切换模式后这些修改会丢失，先更新此模板再切换吗？',
            'Rule template "${engine.profile.name}" has unsaved changes that switching would lose. Update it first?',
          )),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('cancel'),
              child: Text(context.pick('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('discard'),
              child: Text(context.pick('不保存直接切换', 'Switch without saving')),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('save'),
              child: Text(context.pick('先更新', 'Update first')),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (choice == 'save') {
        engine.updateActiveUserScene();
        if (engine.activeSceneDirty) return;
      } else if (choice != 'discard') {
        return;
      }
    }
    // Leaving the rules profile discards its in-place edits when the
    // preset is reloaded later; the engine keeps a snapshot, but ask
    // first so nobody loses a tuned profile by tapping a segment.
    final bool customProfile =
        !_modePresetIds.values.contains(engine.profile.id);
    if ((_mode == _Mode.rules || customProfile) && !engine.activeIsUserScene) {
      final bool? ok = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text('切换到${_modeLabels[next]}模式？'),
          content: Text(
            '将载入「${_modeLabels[next]}」预置方案。当前方案「${engine.profile.name}」'
            '会保留为快照，可在「策略」页回滚。'
            '${connected ? '连接中切换会自动热重载配置。' : ''}',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: _blackCapsuleStyle(dialogContext).copyWith(
                minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('切换'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    engine.selectPreset(_modePresetIds[next]!);
    if (!mounted) return;
    showSkySnackBar(
      context,
      '已切换到${_modeLabels[next]}模式'
      '${connected ? '，配置热重载中' : '，下次连接生效'}',
    );
  }

  // ------------------------------------------------------------------
  // Merged traffic + session card: live rates + sparkline on top,
  // session duration / bytes / connections below one divider.
  // ------------------------------------------------------------------
  Widget _trafficSessionCard(BuildContext context) {
    final TrafficStats? traffic = engine.lastTraffic;
    final List<TrafficPoint> history = engine.trafficHistory;
    final InsightsSnapshot snap = engine.insights;
    final int sessionTotal =
        snap.sessionDownlinkBytes + snap.sessionUplinkBytes;
    return SectionCard(
      title: context.tr('流量与会话'),
      subtitle: connected
          ? '实时速率 · 自连接建立起累计'
          : (snap.hasData ? '未连接 · 上次会话数据' : '未连接 · 无实时数据'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _rateStat(
                  context,
                  icon: Icons.arrow_downward,
                  label: context.tr('下载'),
                  bps: connected ? (traffic?.downlinkBps ?? 0) : 0,
                  color: AppColors.accent,
                ),
              ),
              Expanded(
                child: _rateStat(
                  context,
                  icon: Icons.arrow_upward,
                  label: context.tr('上传'),
                  bps: connected ? (traffic?.uplinkBps ?? 0) : 0,
                  color: context.palette.success,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: 68,
            width: double.infinity,
            child: history.length < 2
                ? Center(
                    child: Text(
                      connected ? '等待内核流量采样…' : '连接后这里会显示速率折线',
                      style: AppText.of(context).caption(),
                    ),
                  )
                : RepaintBoundary(
                    child: CustomPaint(
                      painter: TrafficSparklinePainter(
                        points: history,
                        palette: context.palette,
                        dimmed: !connected,
                      ),
                    ),
                  ),
          ),
          if (history.length >= 2) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(
                  child: Text(
                    '近 ${history.length} 个采样点',
                    style: AppText.of(context).caption(),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text('现在', style: AppText.of(context).caption()),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: context.palette.border),
          const SizedBox(height: AppSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: ValueListenableBuilder<int>(
                  valueListenable: _durationSeconds,
                  builder: (BuildContext context, int seconds, Widget? child) {
                    return _sessionStat(
                      context,
                      label: '连接时长',
                      value: formatDuration(seconds),
                    );
                  },
                ),
              ),
              Expanded(
                child: _sessionStat(
                  context,
                  label: '会话流量',
                  value: _formatBytes(sessionTotal),
                  detail:
                      '↓ ${_formatBytes(snap.sessionDownlinkBytes)} · ↑ ${_formatBytes(snap.sessionUplinkBytes)}',
                ),
              ),
              Expanded(
                child: _sessionStat(
                  context,
                  label: '连接数',
                  value: engine.connectionsIn?.toString() ?? '—',
                  detail: engine.connectionsIn == null
                      ? (connected ? '等待上报' : '未连接')
                      : '入 ${engine.connectionsIn} · 出 ${engine.connectionsOut ?? 0}',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: context.palette.border),
          const SizedBox(height: AppSpacing.md),
          _todaySection(context, snap),
        ],
      ),
    );
  }

  /// 今日流量 section merged into the traffic/session card:
  /// today's totals + last-7-days mini bars (daily buckets).
  Widget _todaySection(BuildContext context, InsightsSnapshot snap) {
    final List<DailyTraffic> week = engine.dailyTrafficLastDays(7);
    final int maxBytes = week.fold(
      1,
      (int m, DailyTraffic d) => d.totalBytes > m ? d.totalBytes : m,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: _sessionStat(
                context,
                label: context.tr('今日合计'),
                value: _formatBytes(
                  snap.todayDownlinkBytes + snap.todayUplinkBytes,
                ),
              ),
            ),
            Expanded(
              child: _sessionStat(
                context,
                label: context.tr('下载'),
                value: _formatBytes(snap.todayDownlinkBytes),
              ),
            ),
            Expanded(
              child: _sessionStat(
                context,
                label: context.tr('上传'),
                value: _formatBytes(snap.todayUplinkBytes),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            for (final DailyTraffic day in week)
              Expanded(
                child: Column(
                  children: <Widget>[
                    Container(
                      height: 6 + 36 * (day.totalBytes / maxBytes),
                      margin:
                          const EdgeInsets.symmetric(horizontal: AppSpacing.s3),
                      decoration: BoxDecoration(
                        color: day.day == week.last.day
                            ? AppColors.accent
                            : AppColors.accent.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(AppRadius.xxs),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      day.day.substring(8),
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text('近 7 天（柱高为当日总流量）', style: AppText.of(context).caption()),
      ],
    );
  }

  Widget _rateStat(
    BuildContext context, {
    required IconData icon,
    required String label,
    required int bps,
    required Color color,
  }) {
    return Row(
      children: <Widget>[
        Container(
          width: AppSpacing.iconTile,
          height: AppSpacing.iconTile,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.13),
            borderRadius: BorderRadius.circular(AppRadius.iconTile),
          ),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(label, style: AppText.of(context).caption()),
              // No FittedBox: at large text the rate wraps
              // (number / unit) at full size instead of
              // shrinking to unreadable.
              Text(
                _formatRate(bps),
                style: AppText.of(
                  context,
                ).mono(size: 15, weight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sessionStat(
    BuildContext context, {
    required String label,
    required String value,
    String? detail,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xxs),
        // Value and detail wrap at normal size: a FittedBox
        // shrank long durations / byte totals, and the 1-line
        // detail ellipsized the up/down split in a 1/3 column.
        Text(
          value,
          style: AppText.of(context).numeric(size: 19),
        ),
        if (detail != null)
          Text(
            detail,
            style: AppText.of(context).caption(),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Current exit stacked card + pools
  // ------------------------------------------------------------------
  /// The pool the current-exit card governs — the engine's
  /// one definition, shared with the shell and proxy page.
  ExitPool? get _primaryPool => engine.primaryPool;

  /// Node the card reports as current for [pool], plus how that
  /// was determined — straight from the engine resolver so the
  /// card, power subtitle and proxy highlights always agree.
  ({ProxyNode? node, String basis}) _currentExitOf(
    ExitPool pool,
    List<ProxyNode> members,
  ) {
    final CurrentExit current = engine.currentExitOf(pool);
    final String basis = switch (current.basis) {
      CurrentExitBasis.predicted =>
        pool.selectorType == SelectorType.smart ? '预计 · 评分最高' : '预计 · 延迟最低',
      CurrentExitBasis.none => members.isEmpty ? '暂无成员' : '由内核自动选择',
      _ => current.basisLabel,
    };
    return (node: current.node, basis: basis);
  }

  Widget _exitStackCard(BuildContext context) {
    final List<ExitPool> pools = engine.profile.pools;
    final ExitPool? pool = _primaryPool;
    final List<ProxyNode> members =
        pool == null ? const <ProxyNode>[] : engine.poolMembers(pool);
    final ({ProxyNode? node, String basis}) current =
        pool == null ? (node: null, basis: '') : _currentExitOf(pool, members);
    final bool expandable = pools.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(
              left: AppSpacing.xxs, bottom: AppSpacing.sm),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  context.tr('当前出口'),
                  style: AppText.of(context).sectionTitle(),
                ),
              ),
              if (expandable) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.s3,
                  ),
                  decoration: BoxDecoration(
                    color: context.palette.success.withValues(alpha: 0.13),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: context.palette.success.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.route_outlined,
                        size: 12,
                        color: context.palette.success,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        '${pools.length} 条路线',
                        style: TextStyle(
                          color: context.palette.success,
                          fontSize: AppType.labelLarge,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(width: AppSpacing.sm),
              TextButton.icon(
                onPressed:
                    widget.exits.isEmpty ? null : () => _showSpeedTest(context),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.accentBlue,
                  minimumSize: const Size(0, 44),
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.speed_outlined, size: 16),
                label: Text(context.tr(_probing ? '测速中…' : '测速')),
              ),
            ],
          ),
        ),
        Stack(
          children: <Widget>[
            // Stacked-card backdrop layers.
            Positioned.fill(
              child: Transform.translate(
                offset: const Offset(0, 14),
                child: Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.s18),
                  decoration: BoxDecoration(
                    color: context.palette.surfaceMuted,
                    borderRadius: BorderRadius.circular(AppRadius.card),
                    border: Border.all(color: context.palette.border),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Transform.translate(
                offset: const Offset(0, 7),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: AppSpacing.s9),
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      context.palette.surfaceElevated,
                      context.palette.backgroundRaised,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.card),
                    border: Border.all(color: context.palette.border),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s14),
              child: SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (pool == null || widget.exits.isEmpty)
                      _emptyExit(context, expandable: expandable)
                    else ...<Widget>[
                      _exitModeSegment(context, pool),
                      const SizedBox(height: AppSpacing.md),
                      _currentExitInfo(
                        context,
                        pool,
                        members,
                        current.node,
                        current.basis,
                      ),
                      if (pool.selectorType == SelectorType.manual) ...<Widget>[
                        const SizedBox(height: AppSpacing.md),
                        _manualNodeList(context, pool, members, current.node),
                      ],
                    ],
                    AnimatedSize(
                      duration:
                          AppMotion.effective(context, AppMotion.standard),
                      curve: AppMotion.easeInOut,
                      alignment: Alignment.topCenter,
                      child: !expandable || !_routesExpanded
                          ? const SizedBox(width: double.infinity)
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                const SizedBox(height: AppSpacing.md),
                                Divider(
                                  height: 1,
                                  color: context.palette.border,
                                ),
                                const SizedBox(height: AppSpacing.sm),
                                Row(
                                  children: <Widget>[
                                    Text(
                                      '路线',
                                      style: AppText.of(context)
                                          .caption(
                                            context.palette.textSecondary,
                                          )
                                          .copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    const SizedBox(width: AppSpacing.sm),
                                    Expanded(
                                      child: Text(
                                        context.pick('点按路线切换该池出口',
                                            'Tap a route to switch its exit'),
                                        style: AppText.of(context).caption(),
                                        textAlign: TextAlign.right,
                                      ),
                                    ),
                                  ],
                                ),
                                for (int i = 0;
                                    i < pools.length;
                                    i++) ...<Widget>[
                                  if (i > 0)
                                    Divider(
                                      height: 1,
                                      indent: 14,
                                      color: context.palette.border,
                                    ),
                                  _routeRow(context, pools[i]),
                                ],
                                if (_directRouteInUse) ...<Widget>[
                                  Divider(
                                    height: 1,
                                    indent: 14,
                                    color: context.palette.border,
                                  ),
                                  _directRouteRow(context),
                                ],
                              ],
                            ),
                    ),
                    // Manual mode already lists nodes in latency
                    // order; fastest section would duplicate it.
                    if (pool?.selectorType != SelectorType.manual)
                      _fastestNodesSection(context,
                          excludeId: current.node?.id),
                    if (expandable) ...<Widget>[
                      const SizedBox(height: AppSpacing.sm),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => setState(
                            () => _routesExpanded = !_routesExpanded,
                          ),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: AnimatedRotation(
                            turns: _routesExpanded ? 0.5 : 0,
                            duration:
                                AppMotion.effective(context, AppMotion.quick),
                            child: const Icon(Icons.expand_more, size: 18),
                          ),
                          label: Text(
                              context.tr(_routesExpanded ? '收起路线' : '全部路线')),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Fastest measured nodes, merged from the old standalone 延迟
  /// card into the exit card. Tap a row to pin that exit.
  Widget _fastestNodesSection(BuildContext context, {String? excludeId}) {
    final Map<String, int?> latencies = _latencyMs;
    final List<ExitNode> allMeasured =
        widget.exits.where((ExitNode e) => latencies[e.id] != null).toList()
          ..sort(
            (ExitNode a, ExitNode b) =>
                latencies[a.id]!.compareTo(latencies[b.id]!),
          );
    // Current exit already shows above with its latency; the
    // fastest list is for switching, so exclude it.
    final List<ExitNode> measured = allMeasured
        .where((ExitNode e) => e.id != (excludeId ?? widget.selectedExit?.id))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SizedBox(height: AppSpacing.md),
        Divider(height: 1, color: context.palette.border),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Text(
              context.tr('最快节点'),
              style: AppText.of(context)
                  .caption(context.palette.textSecondary)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                measured.isEmpty
                    ? (widget.exits.isEmpty
                        ? context.pick('导入节点后测速，这里显示最快节点。',
                            'Import nodes and test to see the fastest.')
                        : allMeasured.isNotEmpty
                            ? context.pick('当前出口已在最快之列',
                                'Current exit is already among the fastest')
                            : context.pick('还没有测速结果，点右上角「测速」。',
                                'No results yet — tap Test above.'))
                    : context.pick('点按切换到该节点', 'Tap to switch'),
                style: AppText.of(context).caption(),
                textAlign: TextAlign.right,
              ),
            ),
          ],
        ),
        for (final ExitNode exit in measured.take(3))
          InkWell(
            onTap: () => widget.onExitSelected(exit),
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.s3),
                child: Row(
                  children: <Widget>[
                    RegionBadge(code: exit.regionCode, size: 30),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        exit.name,
                        style: AppText.of(context).bodySmall(
                          context.palette.textPrimary,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${latencies[exit.id]} ms',
                      style: AppText.of(context).mono(
                        size: 13,
                        color:
                            context.palette.latencyColor(latencies[exit.id]!),
                        weight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 自动 / 智能 / 手动 segmented control governing the primary
  /// pool. Failover / load-balance pools (set from the strategy
  /// page) show no segment selected and a note naming the real
  /// mode, instead of pretending to be 自动.
  Widget _exitModeSegment(BuildContext context, ExitPool pool) {
    const List<(SelectorType, String)> options = <(SelectorType, String)>[
      (SelectorType.auto, '自动'),
      (SelectorType.smart, '智能'),
      (SelectorType.manual, '手动'),
    ];
    final bool otherMode = !options.any(
      ((SelectorType, String) o) => o.$1 == pool.selectorType,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(AppSpacing.xs),
          decoration: BoxDecoration(
            color: context.palette.capsuleTrack,
            borderRadius: BorderRadius.circular(AppRadius.seg),
          ),
          child: Row(
            children: <Widget>[
              for (final (SelectorType type, String label) in options)
                Expanded(
                  child: Material(
                    color: pool.selectorType == type
                        ? context.palette.capsuleSelected
                        : AppColors.transparent,
                    borderRadius: BorderRadius.circular(AppRadius.segButton),
                    child: InkWell(
                      onTap: () => _switchExitMode(context, pool, type),
                      borderRadius: BorderRadius.circular(AppRadius.segButton),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: Alignment.center,
                        padding:
                            const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                        child: Text(
                          context.tr(label),
                          textAlign: TextAlign.center,
                          style: AppText.of(context)
                              .body(
                                pool.selectorType == type
                                    ? context.palette.capsuleSelectedText
                                    : context.palette.textSecondary,
                              )
                              .copyWith(
                                fontSize: AppType.bodyCompact,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          otherMode
              ? '当前为${_selectorLabel(pool.selectorType)}模式（策略页设置），'
                  '点上方任意模式切换${connected ? '，连接中将热重载' : ''}'
              : switch (pool.selectorType) {
                  SelectorType.auto => '自动：内核 urltest 选延迟最低的节点',
                  SelectorType.smart => '智能：测速间隔减半、容差至少 100ms 不频繁切换，'
                      '按延迟 + 失败率评分展示',
                  SelectorType.manual => '手动：固定使用下方所选节点',
                  _ => '',
                },
          style: AppText.of(context).caption(),
        ),
      ],
    );
  }

  /// Mode switch applies immediately: the engine persists and
  /// hot-reloads while connected. Manual pins the node currently
  /// on display so switching modes never jumps exits; auto/smart
  /// re-pick on the pool's own urltest cycle after the reload.
  void _switchExitMode(
    BuildContext context,
    ExitPool pool,
    SelectorType type,
  ) {
    if (pool.selectorType == type) return;
    final List<ProxyNode> members = engine.poolMembers(pool);
    if (type == SelectorType.manual) {
      final ProxyNode? node = _currentExitOf(pool, members).node ??
          (members.isEmpty ? null : members.first);
      if (node == null) {
        showSkySnackBar(context, '该出口池暂无成员，先到「代理」页添加节点');
        return;
      }
      _selectPoolNode(pool, node);
      showSkySnackBar(
        context,
        '已切换为手动 · 固定 ${node.name}'
        '${connected ? '，配置热重载中' : '，下次连接生效'}',
      );
      return;
    }
    engine.setPoolSelector(pool.id, selectorType: type);
    // No forced sweep on mode switch (see pool panel): recent
    // results stand until the pool's own cycle or a manual 测速.
    showSkySnackBar(
      context,
      type == SelectorType.auto
          ? '已恢复自动选择${connected ? '，配置热重载中' : '，下次连接生效'}'
          : '已切换为智能选择${connected ? '，配置热重载中' : '，下次连接生效'}',
    );
  }

  /// Full current-exit information: node, region, protocol,
  /// latency (+ smart score / failure rate when measured), pool,
  /// mode and scene — plus 恢复自动 when pinned manually.
  Widget _currentExitInfo(
    BuildContext context,
    ExitPool pool,
    List<ProxyNode> members,
    ProxyNode? node,
    String basis,
  ) {
    if (node == null) {
      return Row(
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.seg),
            ),
            child: Icon(
              Icons.hub_outlined,
              size: 22,
              color: context.palette.textMuted,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  members.isEmpty ? '该出口池暂无成员' : '由内核自动选择',
                  style: AppText.of(context)
                      .body(context.palette.textPrimary)
                      .copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: AppType.bodyStrong),
                ),
                Text(
                  members.isEmpty
                      ? '到「代理」页编辑「${pool.name}」的成员后，这里会显示当前出口。'
                      : '还没有测速结果，连接后内核会选出当前节点；也可先点右上角测速。',
                  style: AppText.of(context).bodySmall(),
                ),
              ],
            ),
          ),
        ],
      );
    }
    final NodeLatency? latency = widget.controller.latencyOf(node.id);
    final int? score = latency?.smartScore;
    final double? failureRate = latency?.failureRate;
    final String sourceName = () {
      for (final ExitNode exit in widget.exits) {
        if (exit.id == node.id) return exit.sourceName;
      }
      return '';
    }();
    final Map<String, int?> latencies = _latencyMs;
    final bool measured = latencies.containsKey(node.id);
    final int? latencyMs = latencies[node.id];
    final String latencyLabel = !measured
        ? '未测速'
        : (latencyMs == null
            ? '延迟 ${_latencyFailureLabel(node.id) ?? '未连通'}'
            : '延迟 $latencyMs ms');
    // Two-row layout: row 1 is badge + name/meta at full card
    // width (name wraps to 2 lines, region/protocol, source and
    // server:port each get their own wrapping line); row 2 is a
    // Wrap of chips carrying latency, status, pool, mode, scene
    // and score. Nothing competes for one squeezed line, so a
    // long emoji node name on a 360-wide screen stays readable.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            RegionBadge(code: node.region ?? '--', size: 48),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    node.name,
                    style: AppText.of(context)
                        .body(context.palette.textPrimary)
                        .copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: AppType.bodyStrong),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    '${regionNameOf(node.region)} · '
                    '${protocolLabelOf(node.protocol)}',
                    style: AppText.of(context).bodySmall(),
                  ),
                  if (sourceName.isNotEmpty)
                    Text(
                      '来源 $sourceName',
                      style: AppText.of(context).bodySmall(),
                    ),
                  Text(
                    '${node.server}:${node.port}',
                    style: AppText.of(context).mono(
                      size: 11.5,
                      color: context.palette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final double chipMaxWidth = constraints.maxWidth;
            return Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                _exitInfoChip(
                  context,
                  Icons.speed_outlined,
                  latencyLabel,
                  maxWidth: chipMaxWidth,
                ),
                _exitInfoChip(
                  context,
                  connected
                      ? Icons.check_circle_outline
                      : Icons.schedule_outlined,
                  connected ? '使用中' : '待连接',
                  maxWidth: chipMaxWidth,
                ),
                _exitInfoChip(
                  context,
                  Icons.hub_outlined,
                  '出口池 ${pool.name} · ${members.length} 个成员',
                  maxWidth: chipMaxWidth,
                ),
                _exitInfoChip(
                  context,
                  Icons.tune_outlined,
                  '模式 ${_selectorLabel(pool.selectorType)} · $basis',
                  maxWidth: chipMaxWidth,
                ),
                _exitInfoChip(
                  context,
                  Icons.layers_outlined,
                  '场景 ${engine.profile.name}',
                  maxWidth: chipMaxWidth,
                ),
                if (engine.profile.finalDirect)
                  _exitInfoChip(
                    context,
                    Icons.arrow_forward_outlined,
                    '兜底直连',
                    maxWidth: chipMaxWidth,
                  ),
                if (score != null)
                  _exitInfoChip(
                    context,
                    Icons.auto_awesome_outlined,
                    '智能评分 $score'
                    '${failureRate == null ? '' : ' · 失败率 ${(failureRate * 100).round()}%'}',
                    maxWidth: chipMaxWidth,
                  ),
                if (widget.controller.isFavoriteNode(node.id))
                  _exitInfoChip(
                    context,
                    Icons.star_outline,
                    '收藏节点',
                    maxWidth: chipMaxWidth,
                  ),
              ],
            );
          },
        ),
        if (pool.selectorType == SelectorType.manual) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 44),
              ),
              onPressed: () =>
                  _switchExitMode(context, pool, SelectorType.auto),
              icon: const Icon(Icons.auto_awesome_outlined, size: 17),
              label: Text(context.tr('恢复自动选择')),
            ),
          ),
        ],
      ],
    );
  }

  Widget _exitInfoChip(
    BuildContext context,
    IconData icon,
    String label, {
    required double maxWidth,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s9, vertical: AppSpacing.s5),
        decoration: BoxDecoration(
          color: context.palette.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: context.palette.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 13, color: context.palette.textMuted),
            const SizedBox(width: AppSpacing.s5),
            Flexible(
              // Full wrap within the card width: pool / scene
              // names in a chip must not ellipsize.
              child: Text(
                label,
                style: AppText.of(context)
                    .caption(context.palette.textSecondary)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Manual mode inline node list: search + latency ordering
  /// (favorites first, then measured-fastest, failed / untested
  /// last), tap to pin immediately with hot reload.
  Widget _manualNodeList(
    BuildContext context,
    ExitPool pool,
    List<ProxyNode> members,
    ProxyNode? current,
  ) {
    final Map<String, int?> latencies = _latencyMs;
    final String query = _exitQuery.trim().toLowerCase();
    final List<ProxyNode> visible = members.where((ProxyNode member) {
      if (query.isEmpty) return true;
      return member.name.toLowerCase().contains(query) ||
          regionNameOf(member.region).contains(query) ||
          protocolLabelOf(member.protocol).toLowerCase().contains(query) ||
          member.server.toLowerCase().contains(query);
    }).toList()
      ..sort((ProxyNode a, ProxyNode b) {
        final bool aFav = widget.controller.isFavoriteNode(a.id);
        final bool bFav = widget.controller.isFavoriteNode(b.id);
        if (aFav != bFav) return aFav ? -1 : 1;
        final int? am = latencies[a.id];
        final int? bm = latencies[b.id];
        if (am != null && bm != null) return am.compareTo(bm);
        if (am != null) return -1;
        if (bm != null) return 1;
        // Both failed / untested: failed (measured) before untested.
        final bool aMeasured = latencies.containsKey(a.id);
        final bool bMeasured = latencies.containsKey(b.id);
        if (aMeasured != bMeasured) return aMeasured ? -1 : 1;
        return a.name.compareTo(b.name);
      });
    // In-page expansion instead of a nested scrolling list:
    // collapsed shows the first 5 matches, 展开全部 reveals the
    // rest in the page's own scroll view.
    const int collapsedCount = 5;
    final bool collapsible = visible.length > collapsedCount;
    final List<ProxyNode> shown = _manualExpanded || !collapsible
        ? visible
        : visible.take(collapsedCount).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          controller: _exitSearchController,
          onChanged: (String value) => setState(() {
            _exitQuery = value;
            _manualExpanded = false;
          }),
          decoration: InputDecoration(
            hintText: context.tr('搜索节点 / 地区 / 协议'),
            prefixIcon: const Icon(Icons.search, size: 19),
            suffixIcon: _exitQuery.isEmpty
                ? null
                : IconButton(
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    icon: const Icon(Icons.clear, size: 18),
                    tooltip: context.tr('清除搜索'),
                    onPressed: () {
                      _exitSearchController.clear();
                      setState(() {
                        _exitQuery = '';
                        _manualExpanded = false;
                      });
                    },
                  ),
            isDense: true,
            filled: true,
            fillColor: context.palette.surfaceMuted,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              borderSide: BorderSide(color: context.palette.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              borderSide: BorderSide(color: context.palette.border),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '共 ${visible.length} 个节点 · 按延迟排序，点按固定'
          '${connected ? '并热重载' : ''}'
          '${collapsible && !_manualExpanded ? ' · 先显示前 $collapsedCount 个' : ''}',
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.xs),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Text(
              members.isEmpty ? '该出口池暂无成员节点。' : '没有匹配「$_exitQuery」的节点。',
              style: AppText.of(context).bodySmall(),
            ),
          )
        else ...<Widget>[
          // Own Material so ListTile ink is not hidden by the
          // SectionCard's decorated background. Long expanded
          // lists are virtualized in a bounded builder instead
          // of building every tile into the page scroll view.
          Material(
            type: MaterialType.transparency,
            child: shown.length <= 12
                ? Column(
                    children: <Widget>[
                      for (final ProxyNode member in shown)
                        _manualNodeTile(
                            context, pool, member, current, latencies),
                    ],
                  )
                : SizedBox(
                    height: 448,
                    child: ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (BuildContext context, int index) =>
                          RepaintBoundary(
                        child: _manualNodeTile(
                            context, pool, shown[index], current, latencies),
                      ),
                    ),
                  ),
          ),
          if (collapsible)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () =>
                    setState(() => _manualExpanded = !_manualExpanded),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: AnimatedRotation(
                  turns: _manualExpanded ? 0.5 : 0,
                  duration: AppMotion.effective(context, AppMotion.quick),
                  child: const Icon(Icons.expand_more, size: 18),
                ),
                label: Text(
                  _manualExpanded ? '收起' : '展开全部（共 ${visible.length} 个）',
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _manualNodeTile(
    BuildContext context,
    ExitPool pool,
    ProxyNode member,
    ProxyNode? current,
    Map<String, int?> latencies,
  ) {
    final bool selected = member.id == current?.id;
    final int? score = widget.controller.latencyOf(member.id)?.smartScore;
    final bool measured = latencies.containsKey(member.id);
    final int? latencyMs = latencies[member.id];
    return ListTile(
      minTileHeight: AppSpacing.rowHeight,
      contentPadding: EdgeInsets.zero,
      leading: RegionBadge(code: member.region ?? '--', size: 38),
      title: Row(
        children: <Widget>[
          Flexible(
            child: Text(
              member.name,
              style: selected
                  ? const TextStyle(fontWeight: FontWeight.w700)
                  : null,
            ),
          ),
          if (widget.controller.isFavoriteNode(member.id)) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            Icon(
              Icons.star,
              size: 14,
              color: context.palette.warning,
            ),
          ],
        ],
      ),
      subtitle: Text(
        '${regionNameOf(member.region)} · '
        '${protocolLabelOf(member.protocol)}'
        '${score == null ? '' : ' · 评分 $score'}',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            !measured
                ? '未测速'
                : (latencyMs == null
                    ? (_latencyFailureLabel(member.id) ?? '未连通')
                    : '$latencyMs ms'),
            style: AppText.of(context).mono(
              size: 13,
              color: latencyMs == null
                  ? context.palette.textMuted
                  : context.palette.latencyColor(latencyMs),
              weight: FontWeight.w700,
            ),
          ),
          if (selected) ...<Widget>[
            const SizedBox(width: AppSpacing.s6),
            Icon(
              Icons.check_circle,
              color: context.palette.success,
              size: 20,
            ),
          ],
        ],
      ),
      onTap: selected
          ? null
          : () {
              _selectPoolNode(pool, member);
              showSkySnackBar(
                context,
                '当前出口已固定为 ${member.name}'
                '${connected ? '，配置热重载中' : ''}',
              );
            },
    );
  }

  String _latencyLabel(String nodeId) {
    if (!_latencyMs.containsKey(nodeId)) return ' · 未测速';
    final int? ms = _latencyMs[nodeId];
    return ms == null
        ? ' · ${_latencyFailureLabel(nodeId) ?? '未连通'}'
        : ' · $ms ms';
  }

  void _openProxy(BuildContext context) {
    if (widget.onOpenProxy != null) {
      widget.onOpenProxy!();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext routeContext) => Scaffold(
          appBar: AppBar(
            backgroundColor: routeContext.palette.background,
            foregroundColor: routeContext.palette.textPrimary,
            elevation: 0,
            title: Text(routeContext.tr('代理')),
          ),
          body: SubscriptionsPage(
            controller: widget.controller,
            engine: engine,
            askImportScope: widget.controller.settings.askImportScope,
            onAskImportScopeChanged: widget.controller.setAskImportScope,
          ),
        ),
      ),
    );
  }

  Widget _emptyExit(BuildContext context, {required bool expandable}) {
    final bool noNodes = widget.exits.isEmpty;
    final Widget row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
      child: Row(
        children: <Widget>[
          Container(
            width: AppSpacing.iconTile,
            height: AppSpacing.iconTile,
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.iconTile),
            ),
            child: Icon(
              Icons.public_off_outlined,
              size: 18,
              color: context.palette.textMuted,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  context.tr('尚未导入节点'),
                  style: AppText.of(context)
                      .body(context.palette.textPrimary)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  context.tr('到「代理」页添加订阅或手动节点后，这里会显示当前出口。'),
                  style: AppText.of(context).bodySmall(),
                ),
                if (noNodes) ...<Widget>[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    context.pick('点按去代理页添加 →', 'Tap to add on the Proxy tab →'),
                    style: AppText.of(context)
                        .bodySmall(context.palette.primarySolid)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ],
              ],
            ),
          ),
          if (noNodes)
            Icon(
              Icons.chevron_right,
              size: 22,
              color: context.palette.textMuted,
            )
          else if (expandable)
            AnimatedRotation(
              turns: _routesExpanded ? 0.5 : 0,
              duration: AppMotion.effective(context, AppMotion.quick),
              child: Icon(
                Icons.expand_more,
                size: 22,
                color: context.palette.textMuted,
              ),
            ),
        ],
      ),
    );
    if (noNodes) {
      return Semantics(
        button: true,
        child: InkWell(
          onTap: () => _openProxy(context),
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: row,
        ),
      );
    }
    if (!expandable) return row;
    return InkWell(
      onTap: () => setState(() => _routesExpanded = !_routesExpanded),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: row,
    );
  }

  static String _selectorLabel(SelectorType type) => switch (type) {
        SelectorType.manual => '手动',
        SelectorType.auto => '自动',
        SelectorType.smart => '智能',
        SelectorType.failover => '故障转移',
        SelectorType.loadBalance => '负载均衡',
      };

  static Color _selectorColor(BuildContext context, SelectorType type) =>
      switch (type) {
        SelectorType.manual => AppColors.neutral,
        SelectorType.auto => AppColors.accentBlue,
        SelectorType.smart => AppColors.accentBlue,
        SelectorType.failover => context.palette.warning,
        SelectorType.loadBalance => AppColors.accentViolet,
      };

  /// The node a route row reports for [pool]: the pinned node for a
  /// manual pool, else the kernel-reported selected member for
  /// auto / failover / load-balance pools (null until the kernel
  /// reports — never a TCP-fastest guess).
  ProxyNode? _routeDisplayNode(ExitPool pool, List<ProxyNode> members) {
    if (members.isEmpty) return null;
    if (pool.selectorType == SelectorType.manual) {
      for (final ProxyNode member in members) {
        if (member.id == pool.selectedNodeId) return member;
      }
      return members.first;
    }
    final String? selectedId = engine.kernelSelectedNodeId(pool);
    for (final ProxyNode member in members) {
      if (member.id == selectedId) return member;
    }
    return null;
  }

  /// Which enabled policies route via [pool], for the route
  /// row's usage line: policy names (first three) + app-rule
  /// count. Empty when nothing binds the pool — the row then
  /// says so, instead of the old network-card list silently
  /// omitting idle pools while this list showed them unmarked.
  /// The 默认出口 chip already covers the final pool, so it is
  /// not repeated here.
  String _poolUsageLabel(ExitPool pool) {
    final List<FlowPolicy> bound = <FlowPolicy>[
      for (final FlowPolicy policy in engine.profile.policies)
        if (policy.enabled &&
            policy.action.type == FlowActionType.route &&
            policy.poolId == pool.id)
          policy,
    ];
    if (bound.isEmpty) return '';
    final int appRules = bound.fold<int>(
      0,
      (int sum, FlowPolicy policy) =>
          sum + policy.flowClass.packageNames.length,
    );
    return <String>[
      bound.take(3).map((FlowPolicy policy) => policy.name).join('、') +
          (bound.length > 3 ? ' 等 ${bound.length} 项策略' : ''),
      if (appRules > 0) '含 $appRules 个应用规则',
    ].join(' · ');
  }

  /// Direct pseudo-route is in use when unmatched traffic falls
  /// back to direct or an enabled policy routes direct. Shown
  /// once, at the end of the expanded route list — the network
  /// card used to carry this row in its duplicate pool list.
  bool get _directRouteInUse =>
      engine.profile.finalDirect ||
      engine.profile.policies.any(
        (FlowPolicy policy) =>
            policy.enabled && policy.action.type == FlowActionType.direct,
      );

  String get _directUsageLabel {
    final List<FlowPolicy> direct = <FlowPolicy>[
      for (final FlowPolicy policy in engine.profile.policies)
        if (policy.enabled && policy.action.type == FlowActionType.direct)
          policy,
    ];
    final int appRules = direct.fold<int>(
      0,
      (int sum, FlowPolicy policy) =>
          sum + policy.flowClass.packageNames.length,
    );
    return <String>[
      if (engine.profile.finalDirect) '默认出口（未匹配流量）',
      if (direct.isNotEmpty)
        direct.take(3).map((FlowPolicy policy) => policy.name).join('、') +
            (direct.length > 3 ? ' 等 ${direct.length} 项策略' : ''),
      if (appRules > 0) '含 $appRules 个应用规则',
    ].join(' · ');
  }

  /// Non-tappable 直连 row closing the route list (nothing to
  /// switch: direct has no members to pick).
  Widget _directRouteRow(BuildContext context) {
    final String usage = _directUsageLabel;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(
            vertical: AppSpacing.s6, horizontal: AppSpacing.xxs),
        child: Row(
          children: <Widget>[
            Container(
              width: 4,
              height: 48,
              decoration: BoxDecoration(
                color: context.palette.textMuted,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
            ),
            const SizedBox(width: AppSpacing.s10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Text(
                        '直连',
                        style: AppText.of(context)
                            .body(context.palette.textPrimary)
                            .copyWith(
                              fontWeight: FontWeight.w700,
                              fontSize: AppType.title,
                            ),
                      ),
                      const SizedBox(width: AppSpacing.s6),
                      _routeModeChip(context, '直连', AppColors.neutral),
                      if (engine.profile.finalDirect) ...<Widget>[
                        const SizedBox(width: AppSpacing.s6),
                        Text(
                          '默认出口',
                          style: TextStyle(
                            color: context.palette.success,
                            fontSize: AppType.label,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    '本机网络直接出站 · 不经代理',
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary),
                  ),
                  if (usage.isNotEmpty)
                    Text(
                      usage,
                      style: AppText.of(context).caption(),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _routeModeChip(BuildContext context, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s6,
        vertical: AppSpacing.s1,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: AppType.label,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// One expanded route row per exit pool — the home screen's only
  /// per-pool list (the network card's duplicate read-only list was
  /// removed; its usage / direct / chain facts merged in here):
  /// indigo bar, blue bold pool name, selector mode, current node,
  /// protocol · member count · policy usage and a mono latency
  /// (or 未测速) on the right. Tapping opens that pool's member
  /// picker.
  Widget _routeRow(BuildContext context, ExitPool pool) {
    final List<ProxyNode> members = engine.poolMembers(pool);
    final bool isFinal =
        engine.profile.finalPoolId == pool.id && !engine.profile.finalDirect;
    final Color modeColor = _selectorColor(context, pool.selectorType);
    // Pinned pseudo-members and chain pools have no single current
    // node to report latency for; naming them plainly (as the old
    // network-card list did) beats showing a fallback member.
    final bool pinnedReject = pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId;
    final bool pinnedDirect = pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId;
    ProxyNode? chainLastHop;
    if (pool.isChain) {
      for (final String hopId in pool.chainNodeIds.reversed) {
        for (final ProxyNode member in members) {
          if (member.id == hopId) chainLastHop = member;
        }
        if (chainLastHop != null) break;
      }
    }
    final ProxyNode? current = (pinnedReject || pinnedDirect)
        ? null
        : chainLastHop ?? _routeDisplayNode(pool, members);

    final String nodeLine;
    if (pinnedReject) {
      nodeLine = '拦截（不放行）';
    } else if (pinnedDirect) {
      nodeLine = '直连 · 不经代理';
    } else if (pool.isChain) {
      nodeLine =
          chainLastHop == null ? '暂无可用跳板' : '代理链末跳 · ${chainLastHop.name}';
    } else if (members.isEmpty) {
      nodeLine = '暂无成员节点';
    } else if (pool.selectorType == SelectorType.manual) {
      nodeLine = current!.name;
    } else if (current != null) {
      nodeLine = '当前 · ${current.name}';
    } else {
      nodeLine = '由内核自动选择';
    }

    final String protocolLine;
    if (members.isEmpty) {
      protocolLine = '0 个成员';
    } else {
      final String protocol = current != null
          ? protocolLabelOf(current.protocol)
          : (members.every(
              (ProxyNode m) => m.protocol == members.first.protocol,
            )
              ? protocolLabelOf(members.first.protocol)
              : '多协议');
      protocolLine = '$protocol · ${members.length} 个成员';
    }
    final String usage = _poolUsageLabel(pool);
    final String detailLine = <String>[
      protocolLine,
      if (usage.isNotEmpty) usage else if (!isFinal) '暂无策略使用',
    ].join(' · ');

    final Map<String, int?> latencies = _latencyMs;
    final int? ms = current == null ? null : latencies[current.id];
    final bool probed = current != null && latencies.containsKey(current.id);
    final String latencyText = (pinnedReject || pinnedDirect)
        ? '—'
        : !probed
            ? '未测速'
            : (ms == null
                ? (_latencyFailureLabel(current.id) ?? '未连通')
                : '$ms ms');
    final Color latencyColor = !probed
        ? context.palette.textMuted
        : (ms == null
            ? context.palette.danger
            : context.palette.latencyColor(ms));

    return InkWell(
      onTap: () => _showPoolMemberPicker(context, pool),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.s6, horizontal: AppSpacing.xxs),
          child: Row(
            children: <Widget>[
              Container(
                width: 4,
                height: 48,
                decoration: BoxDecoration(
                  color: AppColors.accentBlue.withValues(
                    alpha: isFinal ? 1 : 0.55,
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
              ),
              const SizedBox(width: AppSpacing.s10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            pool.name,
                            style: AppText.of(context)
                                .body(AppColors.accentBlue)
                                .copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: AppType.title,
                                ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.s6),
                        _routeModeChip(
                          context,
                          pool.isChain
                              ? '代理链'
                              : _selectorLabel(pool.selectorType),
                          modeColor,
                        ),
                        if (isFinal) ...<Widget>[
                          const SizedBox(width: AppSpacing.s6),
                          Text(
                            '默认出口',
                            style: TextStyle(
                              color: context.palette.success,
                              fontSize: AppType.label,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      nodeLine,
                      style: AppText.of(
                        context,
                      ).bodySmall(context.palette.textPrimary),
                    ),
                    Text(
                      detailLine,
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                latencyText,
                style: AppText.of(
                  context,
                ).mono(size: 13, color: latencyColor, weight: FontWeight.w700),
              ),
              Icon(
                Icons.chevron_right,
                size: 18,
                color: context.palette.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Member picker for one pool (route-row tap). Picking a member
  /// pins the pool to it via [EngineController.setPoolSelector]
  /// (hot-reloaded while connected); for the default `pool-proxy`
  /// pool it goes through [DashboardPage.onExitSelected] so the
  /// current-exit row stays in sync. On a non-manual pool the sheet
  /// states plainly that picking a member switches the pool to
  /// manual, and a manual pool can be restored to auto from here.
  void _showPoolMemberPicker(BuildContext context, ExitPool pool) {
    final List<ProxyNode> members = engine.poolMembers(pool);
    final bool manual = pool.selectorType == SelectorType.manual;
    final String modeNote = manual
        ? '手动固定到所选节点'
        : '当前为${_selectorLabel(pool.selectorType)}模式，点按成员将切换为手动并固定该节点';
    _showSheet(
      context,
      title: pool.name,
      subtitle: '$modeNote${connected ? '，连接中将热重载' : ''}',
      children: <Widget>[
        if (members.isEmpty)
          const _SheetEmpty(
            icon: Icons.hub_outlined,
            title: '该池暂无成员',
            detail: '到「代理」页编辑这个出口池的成员后，再回来选择出口。',
          )
        else ...<Widget>[
          SizedBox(
            height: members.length <= 6 ? members.length * 64.0 : 384,
            child: ListView.builder(
              itemCount: members.length,
              itemBuilder: (BuildContext context, int index) {
                final ProxyNode member = members[index];
                return RepaintBoundary(
                  child: ListTile(
                    minTileHeight: AppSpacing.rowHeight,
                    contentPadding: EdgeInsets.zero,
                    leading: RegionBadge(code: member.region ?? '--', size: 38),
                    title: Text(
                      member.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${protocolLabelOf(member.protocol)}${_latencyLabel(member.id)}',
                    ),
                    trailing: manual && member.id == pool.selectedNodeId
                        ? Icon(
                            Icons.check_circle,
                            color: context.palette.success,
                            size: 20,
                          )
                        : null,
                    onTap: () {
                      _selectPoolNode(pool, member);
                      Navigator.of(context).pop();
                      showSkySnackBar(
                        context,
                        manual
                            ? '「${pool.name}」出口已切换为 ${member.name}'
                            : '「${pool.name}」已切换为手动 · ${member.name}',
                      );
                    },
                  ),
                );
              },
            ),
          ),
          // Restore-auto for the primary pool lives on the exit
          // card itself; only other pools get it here, so the
          // same action does not appear twice for one pool.
          if (manual && pool.id != _primaryPool?.id) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: () {
                  engine.setPoolSelector(
                    pool.id,
                    selectorType: SelectorType.auto,
                  );
                  Navigator.of(context).pop();
                  showSkySnackBar(context, '「${pool.name}」已恢复自动选择');
                },
                icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                label: const Text('恢复自动选择（内核选最快）'),
              ),
            ),
          ],
        ],
      ],
    );
  }

  void _selectPoolNode(ExitPool pool, ProxyNode node) {
    // onExitSelected pins the primary pool and persists the
    // selected exit, so route through it for that pool to avoid
    // a duplicate hot reload; other pools write to the engine.
    if (pool.id == _primaryPool?.id) {
      for (final ExitNode exit in widget.exits) {
        if (exit.id == node.id) {
          widget.onExitSelected(exit);
          return;
        }
      }
    }
    engine.setPoolSelector(
      pool.id,
      selectorType: SelectorType.manual,
      selectedNodeId: node.id,
    );
  }

  // ------------------------------------------------------------------
  // Bottom sheets
  // ------------------------------------------------------------------
  void _showSheet(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.72,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.s10,
                AppSpacing.page,
                AppSpacing.xl,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const _SheetHandle(),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    title,
                    style: AppText.of(
                      sheetContext,
                    ).pageTitle().copyWith(fontSize: AppType.metric),
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(subtitle, style: AppText.of(sheetContext).bodySmall()),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  ...children,
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Speed test for every real exit node, same source as the proxy
  /// page: connected = kernel urltest through-proxy delays,
  /// disconnected = direct TCP handshake probes. Results land in
  /// the shared persisted store, so both pages (and the home route
  /// rows) show the same numbers; existing shared results are shown
  /// as-is instead of re-probing on open.
  void _showSpeedTest(BuildContext context) {
    if (widget.exits.isEmpty) {
      _showSheet(
        context,
        title: context.tr('立即测速全部节点'),
        children: const <Widget>[
          _SheetEmpty(
            icon: Icons.speed_outlined,
            title: '暂无节点可测',
            detail: '先到「代理」页导入订阅或添加手动节点。',
          ),
        ],
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            if (!_probing && _latencyMs.isEmpty) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _runProbes(() {
                  if (context.mounted) setSheetState(() {});
                });
              });
            }
            final List<ExitNode> sorted = List<ExitNode>.of(widget.exits)
              ..sort((ExitNode a, ExitNode b) {
                final int? am = _latencyMs[a.id];
                final int? bm = _latencyMs[b.id];
                if (am == null && bm == null) return 0;
                if (am == null) return 1;
                if (bm == null) return -1;
                return am.compareTo(bm);
              });
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.72,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.page,
                    AppSpacing.s10,
                    AppSpacing.page,
                    AppSpacing.xl,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const _SheetHandle(),
                      const SizedBox(height: AppSpacing.lg),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              context.tr('立即测速全部节点'),
                              style: AppText.of(
                                context,
                              ).pageTitle().copyWith(fontSize: AppType.metric),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _probing
                                ? null
                                : () {
                                    setSheetState(() {});
                                    _runProbes(() {
                                      if (context.mounted) {
                                        setSheetState(() {});
                                      }
                                    });
                                  },
                            icon: const Icon(Icons.refresh, size: 16),
                            label: Text(context.tr(_probing ? '测速中…' : '重新测速')),
                          ),
                        ],
                      ),
                      Text(
                        connected
                            ? '经代理 urltest 延迟（与代理页测速同源），点按节点设为当前出口。'
                            : '直连 TCP 握手延迟（与代理页测速同源），点按节点设为当前出口。',
                        style: AppText.of(context).bodySmall(),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      SizedBox(
                        height: sorted.length <= 6 ? sorted.length * 64.0 : 384,
                        child: ListView.builder(
                          itemCount: sorted.length,
                          itemBuilder: (BuildContext context, int index) {
                            final ExitNode exit = sorted[index];
                            return RepaintBoundary(
                              child: ListTile(
                                minTileHeight: AppSpacing.rowHeight,
                                contentPadding: EdgeInsets.zero,
                                leading: RegionBadge(
                                    code: exit.regionCode, size: 38),
                                title: Text(
                                  exit.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${exit.protocol} · ${exit.regionName}',
                                ),
                                trailing: _probeTrailing(context, exit.id),
                                onTap: () {
                                  widget.onExitSelected(exit);
                                  Navigator.of(context).pop();
                                  showSkySnackBar(
                                      context, '当前出口已切换为 ${exit.name}');
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _probeTrailing(BuildContext context, String nodeId) {
    if (!_latencyMs.containsKey(nodeId)) {
      if (!_probing) {
        return Text('未测速', style: AppText.of(context).bodySmall());
      }
      return const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final int? ms = _latencyMs[nodeId];
    if (ms == null) {
      return Text(_latencyFailureLabel(nodeId) ?? '未连通',
          style: AppText.of(context).bodySmall(context.palette.danger));
    }
    return Text(
      '$ms ms',
      style: AppText.of(context).mono(
        size: 14,
        color: context.palette.latencyColor(ms),
        weight: FontWeight.w700,
      ),
    );
  }

  Future<void> _runProbes(VoidCallback onProgress) async {
    if (_probing) return;
    _probing = true;
    if (mounted) setState(() {});
    // Info pseudo-nodes are not exits and are never probed.
    final List<ProxyNode> nodes =
        engine.nodes.where((ProxyNode n) => n.isUsableExit).toList();
    try {
      if (connected) {
        // Same source as the proxy page while connected: kernel
        // urltest delays, which the engine already records into
        // the shared store.
        final Map<String, int?> delays = await engine.urlTestAll();
        _invalidateLatency();
        _probeOverlay.addAll(<String, ProbeResult>{
          for (final ProxyNode n in nodes)
            if (delays.containsKey(n.id))
              n.id: delays[n.id] == null
                  ? const ProbeResult(error: '经代理测速超时')
                  : ProbeResult(latencyMs: delays[n.id]),
        });
        onProgress();
      } else {
        // Bounded-concurrency TCP probes, overlaying each result
        // as it lands so the sheet fills in progressively.
        int index = 0;
        Future<void> worker() async {
          while (index < nodes.length) {
            final ProxyNode node = nodes[index++];
            final ProbeResult result = await probeNode(node);
            _invalidateLatency();
            _probeOverlay[node.id] = result;
            _scheduleCardTick();
            onProgress();
          }
        }

        await Future.wait<void>(<Future<void>>[
          for (int i = 0; i < 8 && i < nodes.length; i++) worker(),
        ]);
        // Persist into the shared store: the proxy page and the
        // home route rows read the same values from here on.
        // Full results: failure reasons survive, UDP-unsupported
        // never overwrites a good urltest value.
        widget.controller.recordProbeResults(
          Map<String, ProbeResult>.of(_probeOverlay),
          source: 'tcp',
        );
        onProgress();
      }
    } finally {
      _probing = false;
      // The shared store now holds these values (urltest recorded
      // by the engine, TCP recorded above); drop the overlay so
      // there is exactly one source of truth.
      _invalidateLatency();
      _probeOverlay.clear();
      onProgress();
      if (mounted) setState(() {});
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  static String _formatRate(int bytesPerSecond) {
    if (bytesPerSecond < 1024) return '$bytesPerSecond B/s';
    if (bytesPerSecond < 1024 * 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(bytesPerSecond / 1024 / 1024).toStringAsFixed(2)} MB/s';
  }
}

/// Drag handle shared by the sheets (same 40x5 pill as the proxy
/// page sheets, instead of the Material default handle).
class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 40,
        height: 5,
        decoration: BoxDecoration(
          color: context.palette.borderStrong.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
      ),
    );
  }
}

/// Black capsule primary button (sheet actions), matching the
/// empty-state black capsule instead of the indigo default.
ButtonStyle _blackCapsuleStyle(BuildContext context) {
  return FilledButton.styleFrom(
    backgroundColor: context.palette.capsuleSelected,
    foregroundColor: context.palette.capsuleSelectedText,
    minimumSize: const Size(0, 44),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.pill),
    ),
    textStyle:
        const TextStyle(fontSize: AppType.title, fontWeight: FontWeight.w700),
  );
}

/// Centred honest empty state for sheets.
class _SheetEmpty extends StatelessWidget {
  const _SheetEmpty({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Column(
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: context.palette.surface,
              shape: BoxShape.circle,
              border: Border.all(color: context.palette.border),
            ),
            child: Icon(icon, size: 22, color: context.palette.textMuted),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            title,
            style: AppText.of(context)
                .body(context.palette.textPrimary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            detail,
            style: AppText.of(context).bodySmall(),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// Concentric rings around the power disc; the outer ring breathes
/// while connected / connecting.
class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.palette,
    required this.active,
    required this.busy,
    required this.pulse,
  }) : super(repaint: pulse);

  final SkyPalette palette;
  final bool active;
  final bool busy;

  /// Pulse phase source; also the repaint listenable, so a
  /// pulse frame repaints this ring without rebuilding any
  /// widget.
  final Animation<double> pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double maxRadius = size.width / 2;
    final double phase = pulse.value;
    final double breathe =
        (active || busy) ? (0.5 + 0.5 * math.sin(phase * 2 * math.pi)) : 0;

    final List<(double, Color, double)> rings = <(double, Color, double)>[
      (
        maxRadius - 2,
        (active ? palette.success : palette.borderStrong).withValues(
          alpha: active ? 0.25 + 0.35 * breathe : 0.22,
        ),
        1.5,
      ),
      (
        maxRadius - 18,
        (active ? palette.primarySolid : palette.borderStrong).withValues(
          alpha: active ? 0.45 : 0.32,
        ),
        2,
      ),
      (
        maxRadius - 34,
        (busy
                ? palette.warning
                : (active ? palette.accentCyan : palette.textMuted))
            .withValues(alpha: (active || busy) ? 0.8 : 0.3),
        2,
      ),
    ];
    for (final (double radius, Color color, double width) in rings) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width,
      );
    }
    // Orbit dot on the middle ring while active.
    if (active || busy) {
      final double angle = phase * 2 * math.pi - math.pi / 2;
      final double r = maxRadius - 18;
      canvas.drawCircle(
        center + Offset(math.cos(angle) * r, math.sin(angle) * r),
        4,
        Paint()..color = busy ? palette.warning : palette.primarySolid,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      oldDelegate.active != active ||
      oldDelegate.busy != busy ||
      oldDelegate.pulse != pulse ||
      oldDelegate.palette != palette;
}

/// Clears a card-memo entry when the card's element leaves the
/// tree, so a cached widget (whose closures capture its build
/// context) is never reused after that context is unmounted.
class _MemoScope extends StatefulWidget {
  const _MemoScope({required this.onDispose, required this.child});

  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_MemoScope> createState() => _MemoScopeState();
}

class _MemoScopeState extends State<_MemoScope> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
