import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/daily_traffic.dart' show DailyTraffic;
import '../../data/home_cards.dart';
import '../../data/node_probe.dart';
import '../../data/app_store.dart'
    show HomeTrafficCollapsedStyle, ManualFailoverEvent, NodeLatency;
import '../../data/node_view.dart' show protocolLabelOf;
import '../../platform/kernel_channel.dart';
import '../mock_data.dart';
import '../widgets/card_style_picker.dart' show showCardStyleEditorSheet;
import '../widgets/card_system.dart';
import '../widgets/common_widgets.dart';
import '../widgets/connection_orb.dart';
import '../widgets/home_card_style_menu.dart';
import '../widgets/log_center.dart';
import '../widgets/network_card.dart';
import '../widgets/node_detail_sheet.dart';
import '../widgets/node_picker.dart';
import '../widgets/pool_card.dart';
import '../widgets/pool_editor_sheet.dart';
import '../widgets/pool_expansion_panel.dart';
import '../widgets/proxy_card_standard.dart';
import '../widgets/scene_switch_residue.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';
import '../widgets/traffic_packet_river.dart';
import 'insights_page.dart'
    show DecisionKind, InsightsOpenRequest, InsightsOpenTarget;
import 'subscriptions_page.dart';

/// 首页 — 连接开关、模式分段、流量与会话、默认出口与网络。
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
    this.onOpenInsights,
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

  /// Switches to the insights tab at the requested section (and
  /// connection decision filter), wired by the shell. The traffic
  /// card's 实时进出 tiles tap through here: 应用进入 lands on
  /// 按应用， each outbound bucket on 连接 filtered by its
  /// decision. Null (tests / unwired) renders the same counts
  /// without tap affordances instead of dead buttons.
  final ValueChanged<InsightsOpenRequest>? onOpenInsights;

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
    return Object.hashAll(<Object?>[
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
      settings.connectionOrbStyle,
      settings.connectionOrbColor,
      settings.connectionOrbSpeedPercent,
      settings.connectionOrbParticles,
      settings.connectionOrbShowNodeName,
      settings.connectionOrbShowPoolMode,
      settings.connectionOrbShowLatency,
      settings.connectionOrbShowProtocolRegion,
      settings.connectionOrbShowProbeTime,
      Object.hashAll(widget.controller.homeCardIds),
      widget.controller.homeOtherRoutesCollapsed,
      widget.controller.homeTrafficCollapsed,
      widget.controller.homeTrafficCollapsedStyle,
      widget.controller.homeConnectionCollapsed,
      widget.controller.homeExitCollapsed,
      widget.controller.homeNetworkCollapsed,
      _homeCardStyleSignature(),
    ]);
  }

  /// Every home card's fold/expand style choice, so a style
  /// pick (or a recommended reset from Settings) rebuilds the
  /// cards immediately instead of serving the memoised layout.
  int _homeCardStyleSignature() => Object.hashAll(<Object?>[
        for (final String cardId in HomeCards.all) ...<Object?>[
          widget.controller.homeCardCollapsedStyle(cardId),
          widget.controller.homeCardExpandedStyle(cardId),
        ],
        widget.controller.homeTrafficCollapsedStyle,
      ]);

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

  /// Coverage of the last 测速全部 run in this sheet (covered /
  /// total usable nodes). While connected, nodes outside every
  /// auto pool are not swept and keep their stored value; the
  /// sheet names the uncovered remainder instead of letting old
  /// numbers read as this run's results.
  (int, int)? _probeCoverage;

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

  /// Other-route pools expanded in place with the exact proxy
  /// pool template (header + PoolExpansionPanel), not a home
  /// compact variant.
  final Set<String> _expandedRoutePools = <String>{};
  String? _poolSpeedTestingId;
  int _poolSpeedDone = 0;
  int _poolSpeedTotal = 0;

  /// Home card edit mode: drag to reorder, remove, add from the
  /// library. Every change persists immediately via the controller.
  bool _editingCards = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: connectionOrbDuration(
        widget.controller.settings.connectionOrbSpeedPercent,
      ),
      value: 0.16,
    );
    _durationSeconds.value = engine.insights.connectedSeconds;
    _lastStructuralSignature = _structuralSignature();
    engine.addListener(_onEngineChange);
    widget.controller.addListener(_onControllerChange);
    // 首页可见时流量采样提 1 秒（问题4快车道）。
    engine.setDashboardVisible(widget.active);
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
    if (!identical(oldWidget.onOpenInsights, widget.onOpenInsights)) {
      // Cached traffic card closures capture the old callback.
      _cardMemo.remove(HomeCards.trafficSession);
      _scheduleCardTick();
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
      engine.setDashboardVisible(widget.active);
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
    final Duration orbDuration = connectionOrbDuration(
      widget.controller.settings.connectionOrbSpeedPercent,
    );
    if (_pulse.duration != orbDuration) {
      final double phase = _pulse.value;
      final bool wasAnimating = _pulse.isAnimating;
      _pulse
        ..stop()
        ..duration = orbDuration
        ..value = phase;
      if (wasAnimating && widget.active && !_reduceMotion) {
        _pulse.repeat();
      }
    }
    if (_reduceMotion) {
      // System reduced motion wins over the 首页动画 setting:
      // the ring rests at its settled state, no repeating pulse.
      _pulseStopTimer?.cancel();
      if (_pulse.isAnimating) _pulse.stop();
      _pulse.value = 0.16;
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
      _pulse.value = 0.16;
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
        _pulse.value = 0.16;
      }
    }
  }

  @override
  void dispose() {
    engine.setDashboardVisible(false);
    engine.removeListener(_onEngineChange);
    widget.controller.removeListener(_onControllerChange);
    _pulseStopTimer?.cancel();
    _ticker?.cancel();
    _cardTickTimer?.cancel();
    _cardTick.dispose();
    _durationSeconds.dispose();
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
  Widget _isolatedCard(BuildContext context, String id,
      {Widget? dragHandle, Widget? removeAction}) {
    if (dragHandle != null || removeAction != null) {
      // Edit mode: slot controls carry the live reorder
      // index, so never serve the memoised card.
      return RepaintBoundary(
        child: ListenableBuilder(
          listenable: _cardTick,
          builder: (BuildContext context, Widget? child) => _cardById(
              context, id,
              dragHandle: dragHandle, removeAction: removeAction),
        ),
      );
    }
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
    return Object.hashAll(<Object?>[
      theme.brightness,
      theme.colorScheme.primary.toARGB32(),
      MediaQuery.textScalerOf(context).scale(10),
      settings.language,
      settings.themeMode,
      settings.themeId,
      settings.customThemeSeed,
      settings.homeAnimation,
      settings.connectionOrbStyle,
      settings.connectionOrbColor,
      settings.connectionOrbSpeedPercent,
      settings.connectionOrbParticles,
      settings.connectionOrbShowNodeName,
      settings.connectionOrbShowPoolMode,
      settings.connectionOrbShowLatency,
      settings.connectionOrbShowProtocolRegion,
      settings.connectionOrbShowProbeTime,
      identityHashCode(context.cardStyleConfig),
      widget.controller.homeConnectionCollapsed,
      widget.controller.homeExitCollapsed,
      widget.controller.homeNetworkCollapsed,
      _homeCardStyleSignature(),
    ]);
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
        final ExitPool? pool = _primaryPool;
        final timing = pool == null ? null : engine.poolProbeTiming(pool);
        return Object.hashAll(<Object?>[
          common,
          connected,
          _busy,
          engine.kernelState,
          engine.connectStage,
          engine.profile.id,
          engine.profile.name,
          node?.id,
          node?.name,
          node?.protocol,
          node?.regionName,
          node?.city,
          node?.regionCode,
          node == null ? null : _latencyMs[node.id],
          node == null ? null : _latencyFailureLabel(node.id),
          pool?.id,
          pool?.name,
          engine.profile.finalPoolId,
          engine.profile.finalDirect,
          pool?.selectorType,
          pool?.isChain,
          pool == null ? null : engine.currentExitOf(pool).basis,
          timing?.lastProbeAt,
          timing?.nextProbeAt,
          timing?.lastAttemptAt,
          timing?.lastAttemptAllFailed,
          widget.controller.settings.manualFailoverEnabled,
          widget.exits.isEmpty,
          identityHashCode(widget.onToggleConnection),
        ]);
      case HomeCards.exit:
        return Object.hash(common, _exitSignature());
      case HomeCards.trafficSession:
        // Live card, but only when its data actually moved:
        // log/connection notifies tick at up to ~3/s while
        // connected and used to rebuild the whole card every
        // 400 ms tick. Every rendered value is in the hash:
        // current rates + history summary (peak / average /
        // sample count / last sample), session + today bytes,
        // the 实时进出 counts and TCP/UDP split from the same
        // active-connection snapshot the card counts, motion
        // inputs (active tab, reduced motion, callback
        // identity); the duration text has its own
        // ValueListenable inside the cached widget.
        final today = engine.todayTraffic;
        final InsightsSnapshot snap = engine.insights;
        final List<TrafficPoint> history = engine.trafficHistory;
        final TrafficRateSummary rates = summarizeTrafficRates(history);
        final TrafficFlowCounts flow =
            countTrafficFlow(engine.activeConnectionList);
        final TrafficPoint? last = history.isEmpty ? null : history.last;
        return Object.hashAll(<Object?>[
          common,
          connected,
          widget.active,
          widget.controller.homeTrafficCollapsed,
          widget.controller.homeTrafficCollapsedStyle,
          MediaQuery.disableAnimationsOf(context),
          identityHashCode(widget.onOpenInsights),
          identityHashCode(engine.lastTraffic),
          engine.connectionsIn,
          engine.connectionsOut,
          snap.hasData,
          snap.trafficReported,
          snap.sessionUplinkBytes,
          snap.sessionDownlinkBytes,
          today.day,
          today.uplinkBytes,
          today.downlinkBytes,
          rates.sampleCount,
          rates.peakDownloadMbps,
          rates.peakUploadMbps,
          rates.averageDownloadMbps,
          rates.averageUploadMbps,
          last?.at,
          last?.downloadMbps,
          last?.uploadMbps,
          flow.appTotal,
          flow.proxy,
          flow.direct,
          flow.unknown,
          flow.block,
          flow.dns,
          flow.activeTotal,
          flow.tcp,
          flow.udp,
          flow.otherNetwork,
        ]);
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
    // Kernel selection is read for the primary pool always and
    // for every pool while the route rows are expanded; it can
    // change without a profile/exits change, so it is part of
    // the cache key (pools are few).
    final int kernelKey = Object.hashAll(
      engine.profile.pools.map(
        (ExitPool pool) => Object.hash(
          engine.kernelSelectedNodeId(pool),
          engine.poolSelectionChangedAt(pool)?.at,
          engine.poolSelectionChangedAt(pool)?.nodeId,
          engine.poolProbeTiming(pool).lastProbeAt,
          engine.poolProbeTiming(pool).lastAttemptAt,
          engine.poolProbeTiming(pool).lastAttemptAllFailed,
        ),
      ),
    );
    final settings = widget.controller.settings;
    final int key = Object.hash(
      connected,
      _probing,
      Object.hashAll(_expandedRoutePools.toList()..sort()),
      widget.controller.homeOtherRoutesCollapsed,
      _poolSpeedTestingId,
      _poolSpeedDone,
      _poolSpeedTotal,
      // Probe tuning the exit card's mode note reads back.
      Object.hash(
        settings.urltestIntervalMinutes,
        settings.urltestToleranceMs,
        settings.failoverCheckIntervalSeconds,
        settings.smartUrltestIntervalSeconds,
        settings.smartUrltestToleranceMs,
        settings.loadBalanceCheckIntervalSeconds,
        settings.loadBalanceToleranceMs,
        settings.probeUrl,
        settings.connectProbeEnabled,
      ),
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
          policy.selectorType,
          policy.selectedNodeId,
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
          pool.showOnHome,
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

  /// The one style button every home card carries at the same
  /// top-right spot (left of the fold capsule): 折叠样式 /
  /// 展开样式 / 主题（单卡 slot）. Picking a collapsed style
  /// folds the card to preview it; picking an expanded density
  /// unfolds it. Both persist via the controller.
  ///
  /// Buttons show text only （定版）: the entry reads 「调色板」
  /// exactly like the exit-pool card's CardStyleEntryButton
  /// (bold + accent when this card's slot is individually
  /// set), never a palette glyph. The menu below mirrors
  /// HomeCardStyleButton's three sections; it lives here
  /// because that widget still renders the icon child.
  Widget _homeStyleButton(
    BuildContext context, {
    required String cardId,
    required String label,
    required List<HomeCardStyleOption> collapsedOptions,
    required String collapsedId,
    required ValueChanged<String> onCollapsedSelected,
    required ValueChanged<bool> setCollapsed,
  }) {
    final String slotId = HomeCards.slotId(cardId);
    final HomeCardExpandedStyle expandedStyle =
        widget.controller.homeCardExpandedStyle(cardId);
    final bool themeAvailable = context.hasCardStyleProvider;
    final bool overridden =
        themeAvailable && context.cardStyleConfig.hasOverride(slotId: slotId);
    Widget sectionHeader(String zh, String en) => Text(
          context.pick(zh, en),
          style: AppText.of(context).caption().copyWith(
                fontWeight: FontWeight.w700,
                color: context.palette.textSecondary,
              ),
        );
    return PopupMenuButton<String>(
      key: ValueKey<String>('home-$cardId-style-menu'),
      tooltip: context.pick('样式：$label', 'Style: $label'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onSelected: (String picked) {
        if (picked == 'theme') {
          showCardStyleEditorSheet(
            context,
            scope: CardStyleScope.home,
            slotId: slotId,
            slotLabel: label,
          );
        } else if (picked.startsWith('collapsed:')) {
          onCollapsedSelected(picked.substring('collapsed:'.length));
          setCollapsed(true);
        } else if (picked.startsWith('expanded:')) {
          widget.controller.setHomeCardExpandedStyle(
              cardId,
              HomeCardExpandedStyle.fromName(
                  picked.substring('expanded:'.length)));
          setCollapsed(false);
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          enabled: false,
          child: sectionHeader('折叠样式', 'Collapsed style'),
        ),
        for (final HomeCardStyleOption option in collapsedOptions)
          CheckedPopupMenuItem<String>(
            value: 'collapsed:${option.id}',
            checked: option.id == collapsedId,
            child: Text(option.label),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          enabled: false,
          child: sectionHeader('展开样式', 'Expanded style'),
        ),
        for (final HomeCardExpandedStyle option in HomeCardExpandedStyle.values)
          CheckedPopupMenuItem<String>(
            value: 'expanded:${option.name}',
            checked: option == expandedStyle,
            child: Text(homeCardExpandedStyleLabel(context, option)),
          ),
        if (themeAvailable) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'theme',
            child: Text(context.pick('主题', 'Theme')),
          ),
        ],
      ],
      // Fixed slot width + scale-down (same trick as the
      // expand capsule): 「Palette」 at large text scales on
      // a narrow card shrinks instead of overflowing the
      // title row; at normal scale it renders full size.
      child: SizedBox(
        width: 52,
        height: 40,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              context.pick('调色板', 'Palette'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: overridden ? FontWeight.w700 : FontWeight.w500,
                color: overridden
                    ? context.palette.primarySolid
                    : context.palette.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 单行摘要 / 信息小格 options shared by the non-traffic cards.
  List<HomeCardStyleOption> _genericCollapsedOptions(BuildContext context) =>
      <HomeCardStyleOption>[
        for (final HomeCardCollapsedStyle style
            in const <HomeCardCollapsedStyle>[
          HomeCardCollapsedStyle.line,
          HomeCardCollapsedStyle.tiles,
        ])
          HomeCardStyleOption(
            id: style.name,
            label: homeCardCollapsedStyleLabel(context, style),
          ),
      ];

  Widget _connectionCard(BuildContext context,
      {Widget? dragHandle, Widget? removeAction}) {
    final HomeCardCollapsedStyle collapsedStyle =
        widget.controller.homeCardCollapsedStyle(HomeCards.connection);
    final HomeCardExpandedStyle expandedStyle =
        widget.controller.homeCardExpandedStyle(HomeCards.connection);
    final ExitNode? node = widget.selectedExit;
    final int? latency = node == null ? null : _latencyMs[node.id];
    final ResolvedCardStyle style = context.resolvedCardStyle(
        scope: CardStyleScope.home,
        slotId: HomeCards.slotId(HomeCards.connection));
    return SkyCard(
      key: const ValueKey<String>('home-connection-card'),
      style: style,
      ignoreFixedHeight: true,
      // Template owns folding/summary; a non-null
      // collapsedSummary keeps SkyCard off its
      // AnimatedSize path (live summary content
      // mutating during AnimatedSize layout throws).
      collapsedSummary: const SizedBox.shrink(),
      contentPadding: homeCardContentPadding(expandedStyle),
      child: SkyCardTemplate(
        hideSummaryWhenExpanded: true,
        title: context.tr('连接状态'),
        foldKey: const ValueKey<String>('home-connection-fold'),
        summaryWidget:
            _connectionSummary(context, collapsedStyle, node, latency),
        palette: _homeStyleButton(
          context,
          cardId: HomeCards.connection,
          label: context.tr('连接状态'),
          collapsedOptions: <HomeCardStyleOption>[
            for (final HomeCardCollapsedStyle style
                in const <HomeCardCollapsedStyle>[
              HomeCardCollapsedStyle.connectionE,
              HomeCardCollapsedStyle.connectionF,
              HomeCardCollapsedStyle.connectionG,
            ])
              HomeCardStyleOption(
                id: style.name,
                label: homeCardCollapsedStyleLabel(context, style),
              ),
          ],
          collapsedId: collapsedStyle.name,
          onCollapsedSelected: (String id) => widget.controller
              .setHomeCardCollapsedStyle(
                  HomeCards.connection, HomeCardCollapsedStyle.fromName(id)),
          setCollapsed: widget.controller.setHomeConnectionCollapsed,
        ),
        expanded: !widget.controller.homeConnectionCollapsed,
        onExpansionChanged: (bool expanded) =>
            widget.controller.setHomeConnectionCollapsed(!expanded),
        dragHandle: dragHandle,
        // Edit mode (drag/remove slots) hides the
        // connect toggle so reordering can never connect.
        // Expanded, the orb owns connect/disconnect; the slot
        // capsule only shows folded (one entry, said once).
        primaryAction:
            dragHandle == null && widget.controller.homeConnectionCollapsed
                ? _connectionPrimaryAction(context)
                : null,
        removeAction: removeAction,
        child: Column(
          children: <Widget>[
            _powerSection(context),
            SizedBox(height: AppSpacing.md * expandedStyle.gapFactor),
            _modeSegment(context),
          ],
        ),
      ),
    );
  }

  /// The connection card's one primary action capsule
  /// （连接/断开/取消/重试） for the template primary slot.
  Widget _connectionPrimaryAction(BuildContext context) {
    final KernelState state = engine.kernelState;
    final bool busy =
        state == KernelState.starting || state == KernelState.stopping;
    final String actionLabel = switch (state) {
      KernelState.running => context.pick('断开', 'Disconnect'),
      KernelState.starting => context.pick('取消', 'Cancel'),
      KernelState.stopping => context.pick('断开中', 'Disconnecting'),
      KernelState.error => context.pick('重试', 'Retry'),
      _ => context.pick('连接', 'Connect'),
    };
    return FilledButton.tonal(
      key: const ValueKey<String>('home-connection-toggle-capsule'),
      onPressed: busy && state == KernelState.stopping
          ? null
          : () => widget.onToggleConnection(),
      child: Text(actionLabel),
    );
  }

  /// Connection card summary text (E 状态主行 default /
  /// F 节点主行 / G 延迟仪表）: state / mode / current node /
  /// latency (four fields, state said once), node name
  /// wrapping in full. The connect capsule is the slot
  /// primary action, not part of the summary.
  Widget _connectionSummary(
    BuildContext context,
    HomeCardCollapsedStyle style,
    ExitNode? node,
    int? latency,
  ) {
    final KernelState state = engine.kernelState;
    final String latencyText = latency == null
        ? context.pick('延迟未知', 'Latency unknown')
        : '$latency ms';
    final String nodeName =
        node?.name ?? context.pick('未选择节点', 'No node selected');
    final String nodeText = switch (state) {
      KernelState.stopped => node == null
          ? nodeName
          : context.pick('上次节点 · $nodeName', 'Last node · $nodeName'),
      KernelState.starting =>
        context.pick('正在连接 · $nodeName', 'Connecting · $nodeName'),
      KernelState.stopping =>
        context.pick('正在断开 · $nodeName', 'Disconnecting · $nodeName'),
      KernelState.error => (engine.lastError?.trim().isNotEmpty ?? false)
          ? engine.lastError!.trim()
          : nodeName,
      KernelState.running => nodeName,
    };
    final TextStyle nodeStyle = AppText.of(context).bodySmall().copyWith(
          color: state == KernelState.stopped
              ? context.palette.textMuted
              : state == KernelState.error
                  ? context.palette.danger
                  : null,
        );
    final String modeText = context.tr(_modeLabels[_mode]!);
    final Color stateColor = switch (state) {
      KernelState.running => context.palette.success,
      KernelState.error => context.palette.danger,
      KernelState.starting || KernelState.stopping => context.palette.warning,
      KernelState.stopped => context.palette.textMuted,
    };
    final Widget dot = Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(color: stateColor, shape: BoxShape.circle),
    );
    final TextStyle big = AppText.of(context)
        .body()
        .copyWith(fontSize: AppType.bodyStrong, fontWeight: FontWeight.w700);
    final Widget main = switch (style) {
      HomeCardCollapsedStyle.connectionF => Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Container(
              width: 4,
              height: 44,
              decoration: BoxDecoration(
                color: stateColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    state == KernelState.stopped && node != null
                        ? context.pick(
                            '上次节点 · $nodeName', 'Last node · $nodeName')
                        : nodeName,
                    style: big.copyWith(
                      color: state == KernelState.stopped
                          ? context.palette.textMuted
                          : null,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    state == KernelState.error
                        ? nodeText
                        : '${context.tr(_stateLabel)} · $modeText · $latencyText',
                    style: nodeStyle,
                  ),
                ],
              ),
            ),
          ],
        ),
      HomeCardCollapsedStyle.connectionG => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                dot,
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    '${context.tr(_stateLabel)} · $modeText',
                    style: big,
                  ),
                ),
                Text(latencyText, style: big),
              ],
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(nodeText, style: nodeStyle),
            const SizedBox(height: AppSpacing.xs),
            LinearProgressIndicator(
              value: latency == null
                  ? 0
                  : (latency.clamp(0, 300) / 300).toDouble(),
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
              color: stateColor,
              backgroundColor: context.palette.border,
            ),
          ],
        ),
      _ => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                dot,
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    '${context.tr(_stateLabel)} · $modeText',
                    style: big,
                  ),
                ),
                Text(latencyText, style: AppText.of(context).bodySmall()),
              ],
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(nodeText, style: nodeStyle),
          ],
        ),
    };
    return main;
  }

  /// [dragHandle]/[removeAction] are the edit-mode slot
  /// controls; the network card's shell lives in
  /// network_card.dart (no slot params yet), so it keeps
  /// the edit row above the card.
  Widget _cardById(BuildContext context, String id,
          {Widget? dragHandle, Widget? removeAction}) =>
      switch (id) {
        HomeCards.connection => _connectionCard(context,
            dragHandle: dragHandle, removeAction: removeAction),
        HomeCards.trafficSession => _trafficSessionCard(context,
            dragHandle: dragHandle, removeAction: removeAction),
        HomeCards.exit => _exitStackCard(context,
            dragHandle: dragHandle, removeAction: removeAction),
        HomeCards.otherRoutes => _otherRoutesCard(context,
            dragHandle: dragHandle, removeAction: removeAction),
        HomeCards.network => _networkCard(context),
        _ => const SizedBox.shrink(),
      };

  /// Network card with per-pool exit measurement. The selector
  /// defaults to the default exit pool (or direct in a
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
      style: context.resolvedCardStyle(
          scope: CardStyleScope.home,
          slotId: HomeCards.slotId(HomeCards.network)),
      collapsed: widget.controller.homeNetworkCollapsed,
      onExpansionChanged: (bool expanded) =>
          widget.controller.setHomeNetworkCollapsed(!expanded),
      collapsedStyle:
          widget.controller.homeCardCollapsedStyle(HomeCards.network),
      expandedStyle: widget.controller.homeCardExpandedStyle(HomeCards.network),
      styleButton: _homeStyleButton(
        context,
        cardId: HomeCards.network,
        label: context.pick('网络出口', 'Network exit'),
        collapsedOptions: _genericCollapsedOptions(context),
        collapsedId:
            widget.controller.homeCardCollapsedStyle(HomeCards.network).name,
        onCollapsedSelected: (String id) => widget.controller
            .setHomeCardCollapsedStyle(
                HomeCards.network, HomeCardCollapsedStyle.fromName(id)),
        setCollapsed: widget.controller.setHomeNetworkCollapsed,
      ),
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
      exitRiskSources: settings.exitRiskSources,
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
                '${policy.poolId ?? ''}:${policy.chainHops.map((h) => h.encode).join(',')}',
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
      // Traffic exits from the last hop only when the whole
      // chain is usable; a broken chain has no exit.
      final CurrentExit current = engine.currentExitOf(pool);
      return current.node == null
          ? option('代理链不可用（有失效跳）', '')
          : option(current.node!.name, '代理链末跳');
    }
    if (pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kDirectMemberId &&
        pool.includeDirect) {
      return option('直连', '手动固定', expectsDirect: true);
    }
    if (pool.selectorType == SelectorType.manual &&
        pool.selectedNodeId == kRejectMemberId) {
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
    HomeCards.exit: (Icons.route_outlined, '默认出口', '默认出口池的本池当前节点与模式'),
    HomeCards.otherRoutes: (
      Icons.alt_route_outlined,
      '其他路线',
      '默认出口之外的池、规则指定与直连路线',
    ),
    HomeCards.trafficSession: (Icons.show_chart, '流量与会话', '实时速率、会话与今日流量'),
    HomeCards.network: (
      Icons.public_outlined,
      '网络出口',
      '所选出口池的 IPv4 / IPv6 出口与地区',
    ),
  };

  Widget _emptyHome(BuildContext context) {
    return SectionCard(
      title: context.pick('首页卡片已全部移除', 'All home cards removed'),
      subtitle: context.pick(
          '点添加卡片或右上角编辑按钮，从卡片库添加回来。', 'Add cards back from the card library.'),
      trailing: OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 44),
        ),
        onPressed: () => _showCardLibrary(context, const <String>[]),
        child: Text(context.tr('添加卡片')),
      ),
      child: const SizedBox.shrink(),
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
            // Drag handle （图标控件） + remove ride the card
            // template's flow slots (right-side switch area /
            // below-text continuation, never a bottom row);
            // the network card keeps the edit row above an
            // inert card; pool cards carry drag/remove
            // in-template.
            child: cards[i] == HomeCards.network
                ? Column(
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
                            constraints: const BoxConstraints(
                                minWidth: 44, minHeight: 44),
                            icon: const Icon(Icons.close, size: 19),
                            onPressed: () => widget.controller.setHomeCards(
                              cards.where((String c) => c != cards[i]).toList(),
                            ),
                          ),
                        ],
                      ),
                      IgnorePointer(child: _isolatedCard(context, cards[i])),
                    ],
                  )
                : _isolatedCard(
                    context,
                    cards[i],
                    dragHandle: ReorderableDragStartListener(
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
                    removeAction: IconButton(
                      tooltip: '移除${_cardMeta[cards[i]]!.$2}卡片',
                      constraints:
                          const BoxConstraints(minWidth: 44, minHeight: 44),
                      icon: const Icon(Icons.close, size: 19),
                      onPressed: () => widget.controller.setHomeCards(
                        cards.where((String c) => c != cards[i]).toList(),
                      ),
                    ),
                  ),
          ),
        Column(
          key: const ValueKey<String>('home-edit-footer'),
          children: <Widget>[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: () => _showCardLibrary(context, cards),
                child: Text(context.tr('添加卡片')),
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
                    style: TextStyle(
                      // Paired with the danger fill (onError is
                      // re-derived inside cards along with danger).
                      color: Theme.of(context).colorScheme.onError,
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
  /// Real three-line node information below the orb, in the
  /// approved default layout. The five 显示与省电 switches hide
  /// parts independently; data always comes from the primary
  /// pool's current exit, its probe ledger and the shared
  /// latency store — never from the current-exit card's copy.
  ConnectionOrbNodeInfo _orbNodeInfo(BuildContext context) {
    final settings = widget.controller.settings;
    final ExitNode? node = widget.selectedExit;
    final ExitPool? pool = _primaryPool;
    final CurrentExit? current =
        pool == null ? null : engine.currentExitOf(pool);
    final bool measured = node != null && _latencyMs.containsKey(node.id);
    final int? latencyMs = node == null ? null : _latencyMs[node.id];
    final String latencyLabel = node == null
        ? ''
        : !measured
            ? context.tr('未测速')
            : latencyMs == null
                ? (_latencyFailureLabel(node.id) ?? context.tr('未连通'))
                : '${latencyMs}ms';
    final String nodeName = node?.name ??
        switch (current?.basis) {
          CurrentExitBasis.direct => context.tr('直连'),
          CurrentExitBasis.reject => context.tr('拦截'),
          _ => pool?.isChain == true
              ? context.pick('代理链不可用', 'Proxy chain unavailable')
              : context.pick('暂无当前节点', 'No current node'),
        };
    // The orb names the default exit pool explicitly: this
    // pool is `finalPoolId` (re-derived on every engine
    // notify, so 设为默认出口 moves the orb with the home
    // card), unless the scene's default exit is direct.
    final String poolModeLabel = pool == null
        ? ''
        : '${engine.profile.finalDirect ? context.pick('默认出口直连 · ', 'Default direct · ') : engine.profile.finalPoolId == pool.id ? context.pick('默认出口 · ', 'Default exit · ') : ''}'
            '${pool.name.endsWith('池') ? pool.name : context.pick('${pool.name}池', '${pool.name} pool')}'
            ' · ${pool.isChain ? context.pick('代理链', 'Proxy chain') : poolModeBadgeLabel(context, pool.selectorType)}';
    final String regionLabel = node == null
        ? ''
        : node.regionName.isNotEmpty
            ? node.regionName
            : node.city.isNotEmpty
                ? node.city
                : node.regionCode;
    final String protocolRegionLabel = node == null
        ? ''
        : <String>[
            if (node.protocol.isNotEmpty) node.protocol,
            if (regionLabel.isNotEmpty) regionLabel,
          ].join(' · ');
    final String probeTimeLabel = pool == null
        ? ''
        : () {
            // One ledger snapshot (no per-field recompute).
            final timing = engine.poolProbeTiming(pool);
            return poolTimingLine(
              lastProbeAt: timing.lastProbeAt,
              nextProbeAt: timing.nextProbeAt,
              lastAttemptAt: timing.lastAttemptAt,
              lastAttemptAllFailed: timing.lastAttemptAllFailed,
              connected: connected,
              manual: pool.selectorType == SelectorType.manual,
              chain: pool.isChain,
              manualFailoverEnabled: settings.manualFailoverEnabled,
              probing: _probing || _poolSpeedTestingId == pool.id,
            );
          }();
    return ConnectionOrbNodeInfo(
      showNodeName: settings.connectionOrbShowNodeName,
      showPoolMode: settings.connectionOrbShowPoolMode,
      showLatency: settings.connectionOrbShowLatency,
      showProtocolRegion: settings.connectionOrbShowProtocolRegion,
      showProbeTime: settings.connectionOrbShowProbeTime,
      nodeName: nodeName,
      latencyLabel: latencyLabel,
      latencyColor: latencyMs == null
          ? context.palette.textMuted
          : context.palette.latencyColor(latencyMs),
      poolModeLabel: poolModeLabel,
      protocolRegionLabel: protocolRegionLabel,
      probeTimeLabel: probeTimeLabel,
    );
  }

  Widget _powerSection(BuildContext context) {
    final ExitNode? node = widget.selectedExit;
    final ConnectionOrbNodeInfo nodeInfo = _orbNodeInfo(context);
    final bool showNodeInfo = connected && !_busy && !nodeInfo.isEmpty;
    final String subtitle;
    final String semanticsHint;
    if (_busy) {
      subtitle = engine.connectStage ?? '处理中，点按取消';
      semanticsHint = subtitle;
    } else if (connected) {
      subtitle = '点按断开';
      final int? ms = node == null ? null : _latencyMs[node.id];
      semanticsHint = node == null
          ? '点按断开'
          : '${node.name}${ms != null ? ' · ${ms}ms' : ''}，点按断开';
    } else if (widget.exits.isEmpty && _mode != _Mode.direct) {
      subtitle = '尚未导入节点，先到「代理」页添加';
      semanticsHint = subtitle;
    } else {
      subtitle = '点按连接';
      semanticsHint = subtitle;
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
          hint: semanticsHint,
          onTap: () => widget.onToggleConnection(),
          child: ExcludeSemantics(
            child: GestureDetector(
              onTap: () => widget.onToggleConnection(),
              child: RepaintBoundary(
                child: ConnectionOrb(
                  style: widget.controller.settings.connectionOrbStyle,
                  seedColor:
                      Color(widget.controller.settings.connectionOrbColor),
                  particlesEnabled:
                      widget.controller.settings.connectionOrbParticles,
                  active: connected,
                  busy: _busy,
                  // Centre carries only the state label; node
                  // information sits in three lines below the orb.
                  label: context.tr(_stateLabel),
                  animation: _pulse,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (showNodeInfo)
          nodeInfo
        else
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
    // Old-template residue for this mode switch, classified by
    // the core preview (the same counts the strategy page
    // shows): untouched rules the target mode does not contain
    // are cancelled, edited ones are kept as the user's own
    // unless picked otherwise in the confirmation below
    // (default keep), and unmarked stock/user rules count as
    // user rules and stay. One dialog only: the residue block
    // rides in the existing confirmation, and a residue-only
    // switch gets that same dialog.
    final String targetPresetId = _modePresetIds[next]!;
    final residuePreview = engine.previewSceneSwitch(targetPresetId);
    final bool hasResidue = residuePreview?.hasResidue ?? false;
    ModifiedTemplateRuleChoice residueChoice =
        ModifiedTemplateRuleChoice.keepAsUser;
    // Subscription rules/groups: ask retain (remembered
    // preselect) / stash together / clear, in the same
    // confirmation dialog.
    final ({int rules, int pools}) subCounts =
        engine.profile.subscriptionAssetCountsExcluding(null);
    final bool hasSubAssets = subCounts.rules > 0 || subCounts.pools > 0;
    SubscriptionAssetChoice subChoice = engine.subscriptionAssetChoice;
    // Leaving the rules profile discards its in-place edits when the
    // preset is reloaded later; the engine keeps a snapshot, but ask
    // first so nobody loses a tuned profile by tapping a segment.
    final bool customProfile =
        !_modePresetIds.values.contains(engine.profile.id);
    if (((_mode == _Mode.rules || customProfile) &&
            !engine.activeIsUserScene) ||
        hasResidue ||
        hasSubAssets) {
      final bool? ok = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text('切换到${_modeLabels[next]}模式？'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '将载入「${_modeLabels[next]}」预置方案。当前方案「${engine.profile.name}」'
                  '会保留为快照，可在「策略」页回滚。'
                  '${connected ? '连接中切换会自动热重载配置。' : ''}',
                ),
                if (hasResidue) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  SceneSwitchResidueNotice(
                    preview: residuePreview!,
                    oldSceneName: engine.profile.name,
                    onChoiceChanged: (ModifiedTemplateRuleChoice choice) =>
                        residueChoice = choice,
                  ),
                ],
                if (hasSubAssets) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  SubscriptionAssetNotice(
                    ruleCount: subCounts.rules,
                    poolCount: subCounts.pools,
                    initialChoice: subChoice,
                    onChoiceChanged: (SubscriptionAssetChoice choice) =>
                        subChoice = choice,
                  ),
                ],
              ],
            ),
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
    final bool applied = engine.selectPreset(
      targetPresetId,
      modifiedRules: residueChoice.coreChoice,
      subscriptionAssets: hasSubAssets ? subChoice : null,
    );
    if (!mounted) return;
    if (!applied) {
      showSkySnackBar(context, '模式切换失败，请重试');
      return;
    }
    final int undoToken = engine.switchUndoToken;
    showSkyUndoSnackBar(
      context,
      '已切换到${_modeLabels[next]}模式'
      '${connected ? '，配置热重载中' : '，下次连接生效'}',
      onUndo: () => engine.undoLastTemplateSwitch(undoToken),
    );
  }

  // ------------------------------------------------------------------
  // Merged traffic + session card: dark packet-river panel (live
  // download / upload streams) on top, peak / average / session /
  // duration / today / active-connection stats below it, then the
  // 实时进出 section (app connections in -> outbound buckets out,
  // replacing the old last-7-days bars in this position).
  // ------------------------------------------------------------------
  Widget _trafficSessionCard(BuildContext context,
      {Widget? dragHandle, Widget? removeAction}) {
    final TrafficStats? traffic = engine.lastTraffic;
    final List<TrafficPoint> history = engine.trafficHistory;
    final InsightsSnapshot snap = engine.insights;
    final TrafficRateSummary rates = summarizeTrafficRates(history);
    // One snapshot for every live count on the card, so 应用进入,
    // the outbound buckets, 活跃连接 and TCP/UDP always agree.
    final TrafficFlowCounts flow =
        countTrafficFlow(engine.activeConnectionList);
    final int sessionTotal =
        snap.sessionDownlinkBytes + snap.sessionUplinkBytes;
    final int downloadBps = connected ? (traffic?.downlinkBps ?? 0) : 0;
    final int uploadBps = connected ? (traffic?.uplinkBps ?? 0) : 0;
    // 折叠开关在标题旁、样式选择收进右上角（默认收起，展开记住，状态与
    // 样式持久记住，不进设置页）。展开保留现状全貌：河流面板、
    // 统计行、实时进出与全部点按入口原样；折叠只换紧凑样式，
    // 数据同源真实值，本次/今日/活跃入口在紧凑样式里保留。
    final bool collapsed = widget.controller.homeTrafficCollapsed;
    final HomeTrafficCollapsedStyle style =
        widget.controller.homeTrafficCollapsedStyle;
    final HomeCardExpandedStyle expandedStyle =
        widget.controller.homeCardExpandedStyle(HomeCards.trafficSession);
    final String subtitle = connected
        ? context.pick(
            '实时速率 · 自连接建立起累计', 'Live rates · since this connection started')
        : (snap.hasData
            ? context.pick('未连接 · 上次会话数据', 'Disconnected · last session data')
            : context.pick('未连接 · 无实时数据', 'Disconnected · no live data'));
    final ResolvedCardStyle cardStyle = context.resolvedCardStyle(
        scope: CardStyleScope.home,
        slotId: HomeCards.slotId(HomeCards.trafficSession));
    return SkyCard(
      key: const ValueKey<String>('home-traffic-card'),
      style: cardStyle,
      ignoreFixedHeight: true,
      // Template owns folding/summary; a non-null
      // collapsedSummary keeps SkyCard off its
      // AnimatedSize path (live summary content
      // mutating during AnimatedSize layout throws).
      collapsedSummary: const SizedBox.shrink(),
      contentPadding: homeCardContentPadding(expandedStyle),
      // The compact style body （双环 / 四格 / 河流 / 速率） is
      // card content, not summary fields: it renders full
      // width in the text flow below the template head,
      // never squeezed by the right-side switches. Only
      // the status line stays in the summary (said once).
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SkyCardTemplate(
            hideSummaryWhenExpanded: true,
            title: context.tr('流量与会话'),
            foldKey: const ValueKey<String>('home-traffic-collapse-toggle'),
            summaryWidget:
                Text(subtitle, style: AppText.of(context).bodySmall()),
            palette: _homeStyleButton(
              context,
              cardId: HomeCards.trafficSession,
              label: context.tr('流量与会话'),
              collapsedOptions: <HomeCardStyleOption>[
                for (final HomeTrafficCollapsedStyle option
                    in HomeTrafficCollapsedStyle.values)
                  HomeCardStyleOption(
                    id: option.name,
                    // fiveTiles is the legacy stored name for
                    // what is now the four-fact layout; keeping
                    // the enum name keeps old persisted values,
                    // the default and 一键推荐 pointing at it.
                    label: option == HomeTrafficCollapsedStyle.fiveTiles
                        ? context.pick('四格小卡', 'Four tiles')
                        : homeTrafficCollapsedStyleLabel(context, option),
                  ),
              ],
              collapsedId: style.name,
              onCollapsedSelected: (String id) => widget.controller
                  .setHomeTrafficCollapsedStyle(
                      HomeTrafficCollapsedStyle.fromName(id)),
              setCollapsed: widget.controller.setHomeTrafficCollapsed,
            ),
            expanded: !collapsed,
            onExpansionChanged: (bool expanded) =>
                widget.controller.setHomeTrafficCollapsed(!expanded),
            dragHandle: dragHandle,
            removeAction: removeAction,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _riverPanel(
                  context,
                  history: history,
                  rates: rates,
                  downloadBps: downloadBps,
                  uploadBps: uploadBps,
                ),
                SizedBox(height: AppSpacing.md * expandedStyle.gapFactor),
                _trafficStatGrid(
                  context,
                  snap: snap,
                  rates: rates,
                  flow: flow,
                  sessionTotal: sessionTotal,
                ),
                SizedBox(height: AppSpacing.md * expandedStyle.gapFactor),
                _liveFlowSection(
                  context,
                  flow,
                  totalBps: downloadBps + uploadBps,
                ),
              ],
            ),
          ),
          if (collapsed) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _trafficCollapsedBody(
              context,
              style: style,
              history: history,
              snap: snap,
              rates: rates,
              flow: flow,
              sessionTotal: sessionTotal,
              downloadBps: downloadBps,
              uploadBps: uploadBps,
            ),
          ],
        ],
      ),
    );
  }

  /// 折叠紧凑样式分发。全部读与展开全貌同一份真实数据
  /// （速率 / 本次 / 今日 / 活跃连接 / 时长 / 采样峰值平均），
  /// 本次、今日、活跃保留原点按入口。
  Widget _trafficCollapsedBody(
    BuildContext context, {
    required HomeTrafficCollapsedStyle style,
    required List<TrafficPoint> history,
    required InsightsSnapshot snap,
    required TrafficRateSummary rates,
    required TrafficFlowCounts flow,
    required int sessionTotal,
    required int downloadBps,
    required int uploadBps,
  }) {
    final bool waitingReport =
        connected && !snap.trafficReported && sessionTotal == 0;
    final String sessionValue =
        waitingReport ? '—' : _formatBytes(sessionTotal);
    final String todayValue =
        _formatBytes(snap.todayDownlinkBytes + snap.todayUplinkBytes);
    final String activeValue = connected ? '${flow.activeTotal}' : '—';
    return switch (style) {
      HomeTrafficCollapsedStyle.fiveTiles => _trafficFourTiles(
          context,
          sessionValue: sessionValue,
          todayValue: todayValue,
          activeValue: activeValue,
          downloadBps: downloadBps,
          uploadBps: uploadBps,
        ),
      HomeTrafficCollapsedStyle.rateHero => _trafficRateHero(
          context,
          rates: rates,
          sessionValue: sessionValue,
          todayValue: todayValue,
          activeValue: activeValue,
          downloadBps: downloadBps,
          uploadBps: uploadBps,
        ),
      HomeTrafficCollapsedStyle.miniRiver => _trafficMiniRiver(
          context,
          history: history,
          sessionValue: sessionValue,
          todayValue: todayValue,
          activeValue: activeValue,
          downloadBps: downloadBps,
          uploadBps: uploadBps,
        ),
      HomeTrafficCollapsedStyle.dualRings => _trafficDualRings(
          context,
          snap: snap,
          sessionTotal: sessionTotal,
          sessionValue: sessionValue,
          todayValue: todayValue,
          activeValue: activeValue,
          downloadBps: downloadBps,
          uploadBps: uploadBps,
        ),
    };
  }

  VoidCallback? get _openActiveConnections => widget.onOpenInsights == null
      ? null
      : () => widget.onOpenInsights!(
            (target: InsightsOpenTarget.connections, decision: null),
          );

  /// 紧凑样式底部小入口行：本次 / 今日 / 活跃 / 时长，
  /// 窄屏与大字号自动换行，不挤压、不溢出。
  Widget _trafficCollapsedChips(
    BuildContext context, {
    required String sessionValue,
    required String todayValue,
    required String activeValue,
    bool dark = false,
    bool showDuration = true,
  }) {
    Widget chip(String label, String value, {VoidCallback? onTap}) {
      final SkyPalette palette = context.palette;
      final Widget body = Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s10,
          vertical: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: dark
              ? Colors.white.withValues(alpha: 0.13)
              : palette.surfaceMuted,
          border: dark ? null : Border.all(color: palette.border),
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            // 窄屏大字号：标签可省略收缩、数值等比缩小，
            // 小入口行靠等分换行，绝不横向溢出。
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.of(context).caption(
                  dark ? TrafficRiverColors.textMuted : palette.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  maxLines: 1,
                  style: AppText.of(context).numeric(
                    size: 13,
                    color: dark
                        ? TrafficRiverColors.textPrimary
                        : palette.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      if (onTap == null) return body;
      return Semantics(
        button: true,
        label: '$label $value',
        child: ExcludeSemantics(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: body,
            ),
          ),
        ),
      );
    }

    final List<Widget> chips = <Widget>[
      chip(
        context.pick('本次', 'Session'),
        sessionValue,
        onTap: () => _showTrafficDetail(context, initialRange: 0),
      ),
      chip(
        context.pick('今日', 'Today'),
        todayValue,
        onTap: () => _showTrafficDetail(context, initialRange: 1),
      ),
      chip(
        context.pick('活跃连接', 'Active'),
        activeValue,
        onTap: _openActiveConnections,
      ),
      if (showDuration)
        ValueListenableBuilder<int>(
          valueListenable: _durationSeconds,
          builder: (BuildContext context, int seconds, Widget? child) => chip(
            context.pick('连接时长', 'Duration'),
            formatDuration(seconds),
          ),
        ),
    ];
    // Equal division across the full card width (never a
    // left-squeezed shrink-wrap row with empty right side):
    // four chips go 2x2 on a phone and 4-across when wide,
    // three chips stay 3-across until very narrow.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final int columns =
            chips.length == 4 ? (width >= 600 ? 4 : 2) : (width >= 270 ? 3 : 1);
        const double gap = AppSpacing.sm;
        final double chipWidth = (width - gap * (columns - 1)) / columns;
        return Wrap(
          key: const ValueKey<String>('traffic-collapsed-chips'),
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final Widget c in chips) SizedBox(width: chipWidth, child: c),
          ],
        );
      },
    );
  }

  /// 四格小卡（默认折叠摘要，四事实）：速率（↓↑合并一格）/
  /// 本次 / 今日 / 活跃。↓↑明细与 TCP/UDP 在展开统计行，
  /// 折叠格内不塞明细。宽屏一排四格，手机 2+2。
  Widget _trafficFourTiles(
    BuildContext context, {
    required String sessionValue,
    required String todayValue,
    required String activeValue,
    required int downloadBps,
    required int uploadBps,
  }) {
    final SkyPalette palette = context.palette;
    Widget tile({
      required IconData icon,
      required String label,
      required String value,
      required Color accent,
      String? detail,
      VoidCallback? onTap,
    }) {
      final Widget body = Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.s10,
        ),
        decoration: BoxDecoration(
          color: palette.surfaceMuted,
          border: Border.all(color: accent.withValues(alpha: 0.38)),
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(icon, size: 14, color: accent),
                const SizedBox(width: AppSpacing.xxs),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppText.of(context).caption(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxs),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                style: AppText.of(context).numeric(size: 16),
              ),
            ),
            if (detail != null)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  detail,
                  maxLines: 1,
                  style: AppText.of(context).caption(),
                ),
              ),
          ],
        ),
      );
      if (onTap == null) return body;
      return Semantics(
        button: true,
        label: '$label $value${detail == null ? '' : '，$detail'}',
        child: ExcludeSemantics(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              child: body,
            ),
          ),
        ),
      );
    }

    final List<Widget> tiles = <Widget>[
      tile(
        icon: Icons.swap_vert,
        label: context.pick('速率', 'Rate'),
        value: '↓ ${_formatRate(downloadBps)}',
        accent: palette.primarySolid,
        detail: '↑ ${_formatRate(uploadBps)}',
      ),
      tile(
        icon: Icons.data_usage_outlined,
        label: context.pick('本次流量', 'Session'),
        value: sessionValue,
        accent: palette.primarySolid,
        onTap: () => _showTrafficDetail(context, initialRange: 0),
      ),
      tile(
        icon: Icons.today_outlined,
        label: context.pick('今日流量', 'Today'),
        value: todayValue,
        accent: palette.accentCyan,
        onTap: () => _showTrafficDetail(context, initialRange: 1),
      ),
      tile(
        icon: Icons.hub_outlined,
        label: context.pick('活跃连接', 'Active'),
        value: activeValue,
        accent: palette.primarySolid,
        onTap: _openActiveConnections,
      ),
    ];
    return LayoutBuilder(
      key: const ValueKey<String>('traffic-collapsed-four-tiles'),
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final double textScale = MediaQuery.textScalerOf(context).scale(10);
        final int columns = width >= 460 && textScale <= 11.5 ? 4 : 2;
        const double gap = AppSpacing.sm;
        final double tileWidth = (width - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final Widget t in tiles) SizedBox(width: tileWidth, child: t),
          ],
        );
      },
    );
  }

  /// 速率主视觉：下载大速率为主、上传为辅，峰值/平均真实采样，
  /// 底部保留本次 / 今日 / 活跃 / 时长入口。
  Widget _trafficRateHero(
    BuildContext context, {
    required TrafficRateSummary rates,
    required String sessionValue,
    required String todayValue,
    required String activeValue,
    required int downloadBps,
    required int uploadBps,
  }) {
    final SkyPalette palette = context.palette;
    final Widget download = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          context.pick('↓ 下载', '↓ Download'),
          style: AppText.of(context).caption(palette.primarySolid),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            _formatRate(downloadBps),
            maxLines: 1,
            style: AppText.of(context).numeric(size: 34),
          ),
        ),
      ],
    );
    final Widget upload = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        Text(
          context.pick('↑ 上传', '↑ Upload'),
          textAlign: TextAlign.end,
          style: AppText.of(context).caption(palette.accentCyan),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            _formatRate(uploadBps),
            maxLines: 1,
            textAlign: TextAlign.end,
            style: AppText.of(context).numeric(size: 22),
          ),
        ),
      ],
    );
    return Column(
      key: const ValueKey<String>('traffic-collapsed-rate-hero'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool stacked = constraints.maxWidth < 270 ||
                MediaQuery.textScalerOf(context).scale(10) > 13;
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  download,
                  const SizedBox(height: AppSpacing.sm),
                  Align(alignment: Alignment.centerLeft, child: upload),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(child: download),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: upload),
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          !connected
              ? context.pick('未连接 · 无实时速率', 'Disconnected · no live rate')
              : rates.hasSamples
                  ? context.pick(
                      '峰值 ↓ ${_formatRateMbps(rates.peakDownloadMbps)} '
                          '↑ ${_formatRateMbps(rates.peakUploadMbps)} · '
                          '平均 ↓ ${_formatRateMbps(rates.averageDownloadMbps)} '
                          '↑ ${_formatRateMbps(rates.averageUploadMbps)}',
                      'Peak ↓ ${_formatRateMbps(rates.peakDownloadMbps)} '
                          '↑ ${_formatRateMbps(rates.peakUploadMbps)} · '
                          'Average ↓ ${_formatRateMbps(rates.averageDownloadMbps)} '
                          '↑ ${_formatRateMbps(rates.averageUploadMbps)}',
                    )
                  : context.pick(
                      '等待内核流量采样…', 'Waiting for core traffic samples…'),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.md),
        _trafficCollapsedChips(
          context,
          sessionValue: sessionValue,
          todayValue: todayValue,
          activeValue: activeValue,
        ),
      ],
    );
  }

  /// 深色迷你河流：展开版河流面板的紧凑形（真实采样历史与
  /// 速率驱动同一河流），底部深色小入口保留本次/今日/活跃/时长。
  Widget _trafficMiniRiver(
    BuildContext context, {
    required List<TrafficPoint> history,
    required String sessionValue,
    required String todayValue,
    required String activeValue,
    required int downloadBps,
    required int uploadBps,
  }) {
    Widget rate(String label, int bps, Color color, TextAlign align) {
      return Column(
        crossAxisAlignment: align == TextAlign.end
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            textAlign: align,
            style: AppText.of(context).caption(color),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: align == TextAlign.end
                ? Alignment.centerRight
                : Alignment.centerLeft,
            child: Text(
              _formatRate(bps),
              maxLines: 1,
              textAlign: align,
              style: AppText.of(context).numeric(
                size: 20,
                color: TrafficRiverColors.textPrimary,
              ),
            ),
          ),
        ],
      );
    }

    return Container(
      key: const ValueKey<String>('traffic-collapsed-mini-river'),
      decoration: BoxDecoration(
        gradient: const RadialGradient(
          center: Alignment(-0.6, -1),
          radius: 1.35,
          colors: <Color>[Color(0xFF3B2F8F), Color(0xFF17142E)],
          stops: <double>[0, 0.62],
        ),
        borderRadius: BorderRadius.circular(22),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool stacked = constraints.maxWidth < 240 ||
                  MediaQuery.textScalerOf(context).scale(10) > 13;
              final Widget download = rate(
                context.pick('↓下载', '↓ Download'),
                downloadBps,
                TrafficRiverColors.download,
                TextAlign.start,
              );
              final Widget upload = rate(
                context.pick('↑上传', '↑ Upload'),
                uploadBps,
                TrafficRiverColors.upload,
                TextAlign.end,
              );
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    download,
                    const SizedBox(height: AppSpacing.sm),
                    upload,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: download),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: upload),
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.xs),
          Semantics(
            label: context.pick(
              '迷你数据包河流：下载 ${_formatRate(downloadBps)}，'
                  '上传 ${_formatRate(uploadBps)}'
                  '${connected ? '' : '，未连接'}',
              'Mini packet river: download ${_formatRate(downloadBps)}, '
                  'upload ${_formatRate(uploadBps)}'
                  '${connected ? '' : ', disconnected'}',
            ),
            child: ExcludeSemantics(
              child: SizedBox(
                height: 60,
                width: double.infinity,
                child: TrafficPacketRiver(
                  points: history,
                  downloadBps: downloadBps,
                  uploadBps: uploadBps,
                  connected: connected,
                  homeAnimation: widget.controller.settings.homeAnimation,
                  active: widget.active,
                ),
              ),
            ),
          ),
          if (!connected)
            Text(
              context.pick('未连接 · 河流静止', 'Disconnected · river at rest'),
              style: AppText.of(context).caption(TrafficRiverColors.textMuted),
            ),
          const SizedBox(height: AppSpacing.sm),
          _trafficCollapsedChips(
            context,
            sessionValue: sessionValue,
            todayValue: todayValue,
            activeValue: activeValue,
            dark: true,
          ),
        ],
      ),
    );
  }

  /// 双圆环：下载 / 上传两环，环弧 = 各自占本次会话总流量的
  /// 真实占比（无本次数据时为空环，不编造），环下速率与本次字节，
  /// 底部保留本次 / 今日 / 活跃 / 时长入口。
  Widget _trafficDualRings(
    BuildContext context, {
    required InsightsSnapshot snap,
    required int sessionTotal,
    required String sessionValue,
    required String todayValue,
    required String activeValue,
    required int downloadBps,
    required int uploadBps,
  }) {
    final SkyPalette palette = context.palette;
    Widget ring({
      required String label,
      required IconData icon,
      required int bps,
      required int sessionBytes,
      required Color color,
      required double diameter,
    }) {
      final double share = sessionTotal > 0 ? sessionBytes / sessionTotal : 0;
      return Column(
        children: <Widget>[
          SizedBox(
            width: diameter,
            height: diameter,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                CustomPaint(
                  size: Size(diameter, diameter),
                  painter: _TrafficRingPainter(
                    share: share,
                    color: color,
                    trackColor: palette.surfaceMuted,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(icon, size: 20, color: color),
                    Text(
                      sessionTotal > 0 ? '${(share * 100).round()}%' : '—',
                      maxLines: 1,
                      style: AppText.of(context).numeric(size: 15),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AppText.of(context).caption(color),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              _formatRate(bps),
              maxLines: 1,
              style: AppText.of(context).numeric(size: 17),
            ),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              context.pick(
                '本次 ${_formatBytes(sessionBytes)}',
                'Session ${_formatBytes(sessionBytes)}',
              ),
              maxLines: 1,
              style: AppText.of(context).caption(),
            ),
          ),
        ],
      );
    }

    return Column(
      key: const ValueKey<String>('traffic-collapsed-dual-rings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Two equal columns across the full width; each ring
        // grows with its column (centred) instead of sitting
        // at a fixed 96px in the left half.
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final double columnWidth =
                (constraints.maxWidth - AppSpacing.md) / 2;
            final double diameter =
                (columnWidth - AppSpacing.sm).clamp(80.0, 140.0).toDouble();
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: ring(
                    label: context.pick('下载', 'Download'),
                    icon: Icons.arrow_downward,
                    bps: downloadBps,
                    sessionBytes: snap.sessionDownlinkBytes,
                    color: palette.primarySolid,
                    diameter: diameter,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: ring(
                    label: context.pick('上传', 'Upload'),
                    icon: Icons.arrow_upward,
                    bps: uploadBps,
                    sessionBytes: snap.sessionUplinkBytes,
                    color: palette.accentCyan,
                    diameter: diameter,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.md),
        _trafficCollapsedChips(
          context,
          sessionValue: sessionValue,
          todayValue: todayValue,
          activeValue: activeValue,
        ),
      ],
    );
  }

  /// 数据包河流 panel: current download / upload rates over the
  /// two flowing streams (download in, upload out). Connected
  /// keeps the approved dark panel; disconnected switches to the
  /// theme's own muted surface with primary text, so an idle
  /// home page stays in the cream palette instead of showing
  /// two dark navy blocks with washed-out rates.
  Widget _riverPanel(
    BuildContext context, {
    required List<TrafficPoint> history,
    required TrafficRateSummary rates,
    required int downloadBps,
    required int uploadBps,
  }) {
    final Widget downloadRate = _riverRate(
      context,
      icon: Icons.arrow_downward,
      label: context.pick('↓下载', '↓ Download'),
      bps: downloadBps,
      color: TrafficRiverColors.download,
    );
    final Widget uploadRate = _riverRate(
      context,
      icon: Icons.arrow_upward,
      label: context.pick('↑上传', '↑ Upload'),
      bps: uploadBps,
      color: TrafficRiverColors.upload,
    );
    final SkyPalette palette = context.palette;
    return Container(
      key: const ValueKey<String>('traffic-packet-river-panel'),
      decoration: BoxDecoration(
        gradient: connected
            ? const RadialGradient(
                center: Alignment(-0.6, -1),
                radius: 1.35,
                colors: <Color>[Color(0xFF3B2F8F), Color(0xFF17142E)],
                stops: <double>[0, 0.62],
              )
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[palette.surfaceElevated, palette.surfaceMuted],
              ),
        border: connected ? null : Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(22),
      ),
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool stacked = constraints.maxWidth < 270 ||
                  MediaQuery.textScalerOf(context).scale(10) > 13;
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    downloadRate,
                    const SizedBox(height: AppSpacing.sm),
                    uploadRate,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: downloadRate),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: uploadRate),
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          Semantics(
            label: context.pick(
              '数据包河流：下载 ${_formatRate(downloadBps)}，'
                  '上传 ${_formatRate(uploadBps)}'
                  '${connected ? '' : '，未连接'}',
              'Packet river: download ${_formatRate(downloadBps)}, '
                  'upload ${_formatRate(uploadBps)}'
                  '${connected ? '' : ', disconnected'}',
            ),
            child: ExcludeSemantics(
              child: SizedBox(
                height: 96,
                width: double.infinity,
                child: TrafficPacketRiver(
                  points: history,
                  downloadBps: downloadBps,
                  uploadBps: uploadBps,
                  connected: connected,
                  homeAnimation: widget.controller.settings.homeAnimation,
                  active: widget.active,
                ),
              ),
            ),
          ),
          Text(
            !connected
                ? context.pick('未连接 · 河流静止', 'Disconnected · river at rest')
                : rates.hasSamples
                    ? context.pick(
                        '峰值 ${_formatRateMbps(rates.peakDownloadMbps)} · '
                            '平均 ${_formatRateMbps(rates.averageDownloadMbps)}',
                        'Peak ${_formatRateMbps(rates.peakDownloadMbps)} · '
                            'Average ${_formatRateMbps(rates.averageDownloadMbps)}',
                      )
                    : context.pick(
                        '等待内核流量采样…', 'Waiting for core traffic samples…'),
            style: AppText.of(context).caption(
              connected ? TrafficRiverColors.textMuted : palette.textSecondary,
            ),
          ),
          // Keep the full peak / average labels available to
          // assistive tech and tests without breaking the graphic.
          Semantics(
            label: context.pick(
              '峰值速率 ↓ ${_formatRateMbps(rates.peakDownloadMbps)} '
                  '↑ ${_formatRateMbps(rates.peakUploadMbps)}；'
                  '平均速率 ↓ ${_formatRateMbps(rates.averageDownloadMbps)} '
                  '↑ ${_formatRateMbps(rates.averageUploadMbps)}',
              'Peak rate ↓ ${_formatRateMbps(rates.peakDownloadMbps)} '
                  '↑ ${_formatRateMbps(rates.peakUploadMbps)}; '
                  'Average rate ↓ ${_formatRateMbps(rates.averageDownloadMbps)} '
                  '↑ ${_formatRateMbps(rates.averageUploadMbps)}',
            ),
            child: const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _riverRate(
    BuildContext context, {
    required IconData icon,
    required String label,
    required int bps,
    required Color color,
  }) {
    final bool upload = icon == Icons.arrow_upward;
    final SkyPalette palette = context.palette;
    return Column(
      crossAxisAlignment:
          upload ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          textAlign: upload ? TextAlign.end : TextAlign.start,
          // Disconnected the label keeps the stream's identity
          // in the theme's AA accent tones; the rate itself is
          // full-strength primary text, not white washed to
          // 55% over a dark panel.
          style: AppText.of(context).caption(
            connected
                ? TrafficRiverColors.textMuted
                : (upload ? palette.accentCyan : palette.primarySolid),
          ),
        ),
        Text(
          _formatRate(bps),
          textAlign: upload ? TextAlign.end : TextAlign.start,
          style: AppText.of(context).numeric(
            size: 24,
            color: connected
                ? TrafficRiverColors.textPrimary
                : palette.textPrimary,
          ),
        ),
      ],
    );
  }

  /// 本次流量 / 连接时长 / 今日流量 / 活跃连接 (with the
  /// TCP/UDP split) as one plain centred row — no boxes, per
  /// the approved graphic. Narrow screens / large text fall
  /// back to two plain columns so nothing shrinks unreadable.
  Widget _trafficStatGrid(
    BuildContext context, {
    required InsightsSnapshot snap,
    required TrafficRateSummary rates,
    required TrafficFlowCounts flow,
    required int sessionTotal,
  }) {
    final bool waitingReport =
        connected && !snap.trafficReported && sessionTotal == 0;
    final List<Widget> tiles = <Widget>[
      _statTile(
        context,
        tileKey: 'traffic-stat-session',
        label: context.pick('本次流量', 'Session traffic'),
        value: waitingReport ? '—' : _formatBytes(sessionTotal),
        detail: waitingReport
            ? context.pick('等待内核上报', 'Waiting for core report')
            : '↓ ${_formatBytes(snap.sessionDownlinkBytes)} · '
                '↑ ${_formatBytes(snap.sessionUplinkBytes)}',
        // Expanded carries the ↓/↑ detail the folded
        // four-fact summary leaves out.
        showDetail: true,
        onTap: () => _showTrafficDetail(context, initialRange: 0),
      ),
      ValueListenableBuilder<int>(
        valueListenable: _durationSeconds,
        builder: (BuildContext context, int seconds, Widget? child) {
          return _statTile(
            context,
            label: context.pick('连接时长', 'Connected for'),
            value: formatDuration(seconds),
            detail: connected
                ? context.pick('已连接', 'Connected')
                : context.pick('未连接', 'Disconnected'),
          );
        },
      ),
      _statTile(
        context,
        tileKey: 'traffic-stat-today',
        label: context.pick('今日流量', 'Today'),
        value: _formatBytes(
          snap.todayDownlinkBytes + snap.todayUplinkBytes,
        ),
        detail: '↓ ${_formatBytes(snap.todayDownlinkBytes)} · '
            '↑ ${_formatBytes(snap.todayUplinkBytes)}',
        showDetail: true,
        onTap: () => _showTrafficDetail(context, initialRange: 1),
      ),
      _statTile(
        context,
        tileKey: 'traffic-stat-active',
        label: context.pick('活跃连接', 'Active connections'),
        value: connected ? '${flow.activeTotal}' : '—',
        detail: connected
            ? 'TCP ${flow.tcp} · UDP ${flow.udp}'
                '${flow.otherNetwork > 0 ? context.pick(' · 其他 ${flow.otherNetwork}', ' · other ${flow.otherNetwork}') : ''}'
            : context.pick('未连接', 'Disconnected'),
        showDetail: connected,
        onTap: widget.onOpenInsights == null
            ? null
            : () => widget.onOpenInsights!(
                  (target: InsightsOpenTarget.connections, decision: null),
                ),
      ),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final double textScale = MediaQuery.textScalerOf(context).scale(10);
        final int columns = width >= 290 && textScale <= 12.5
            ? 4
            : width >= 180
                ? 2
                : 1;
        if (columns == 4) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final Widget tile in tiles) Expanded(child: tile),
            ],
          );
        }
        const double gap = AppSpacing.sm;
        final double tileWidth = (width - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final Widget tile in tiles)
              SizedBox(width: tileWidth, child: tile),
          ],
        );
      },
    );
  }

  Widget _statTile(
    BuildContext context, {
    required String label,
    required String value,
    required String detail,
    String? tileKey,
    bool showDetail = false,
    VoidCallback? onTap,
  }) {
    // Approved graphic: plain centred label over value, no
    // box / border / chevron. Detail stays in semantics (and
    // in the 流量详细 drawer); only the TCP/UDP split and the
    // waiting-for-report note render, as one small line.
    final Widget tile = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppText.of(context).caption(),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                textAlign: TextAlign.center,
                style: AppText.of(context).numeric(size: 17),
              ),
            ),
            if (showDetail)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  detail,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: AppText.of(context).caption(),
                ),
              ),
          ],
        ),
      ),
    );
    if (onTap == null) {
      return tileKey == null
          ? tile
          : KeyedSubtree(key: ValueKey<String>(tileKey), child: tile);
    }
    return Semantics(
      button: true,
      label: '$label $value，$detail',
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: tileKey == null ? null : ValueKey<String>(tileKey),
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: tile,
          ),
        ),
      ),
    );
  }

  /// 流量详细抽屉: 本次 / 今日 / 近7天 / 近30天 / 近90天,
  /// all from the real per-day buckets (90-day retention) plus
  /// the session counters and lifetime totals. 本次 and 今日
  /// tiles open it at their own range.
  void _showTrafficDetail(BuildContext context, {required int initialRange}) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (BuildContext sheetContext) => _TrafficDetailSheet(
        engine: engine,
        initialRange: initialRange,
        formatBytes: _formatBytes,
      ),
    );
  }

  /// 实时进出, strictly the approved graphic: one gradient
  /// card, 应用进入 and 代理出去 as large numbers in translucent
  /// tiles on the left and right, bidirectional particles in
  /// the middle, and one bottom row — 直连 · 未知 (real
  /// 拦截 / DNS folded into 未知 with a small breakdown) ·
  /// 点数看详细. Every number opens the matching 洞察 detail.
  Widget _liveFlowSection(
    BuildContext context,
    TrafficFlowCounts flow, {
    required int totalBps,
  }) {
    final bool tappable = widget.onOpenInsights != null;
    final SkyPalette palette = context.palette;
    return Container(
      key: const ValueKey<String>('traffic-live-flow-card'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          // Connected keeps the approved dark gradient;
          // disconnected uses the theme's muted surface (same
          // treatment as the river panel above) instead of a darker,
          // desaturated navy that reads as a broken card on
          // the cream canvas.
          colors: connected
              ? const <Color>[Color(0xFF241F4E), Color(0xFF1479A8)]
              : <Color>[palette.surfaceElevated, palette.surfaceMuted],
        ),
        border: connected ? null : Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(26),
      ),
      padding: const EdgeInsets.all(17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick('实时进出', 'Live in / out'),
            style: AppText.of(context).sectionTitle().copyWith(
                  fontSize: AppType.subtitle,
                  fontWeight: FontWeight.w700,
                  color: connected ? Colors.white : palette.textPrimary,
                ),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(child: _flowAppsTile(context, flow)),
              SizedBox(
                width:
                    MediaQuery.textScalerOf(context).scale(10) > 13.5 ? 58 : 92,
                height: 54,
                child: Semantics(
                  label: context.pick(
                    '实时进出粒子流：应用进入 ${flow.appTotal} 条，'
                        '代理 ${flow.proxy}、直连 ${flow.direct}、'
                        '未知 ${flow.unknown}'
                        '${flow.block > 0 ? '、拦截 ${flow.block}' : ''}'
                        '${flow.dns > 0 ? '、DNS ${flow.dns}' : ''}',
                    'Live flow particles: ${flow.appTotal} app connections '
                        'in, ${flow.proxy} proxy, ${flow.direct} direct, '
                        '${flow.unknown} unknown'
                        '${flow.block > 0 ? ', ${flow.block} blocked' : ''}'
                        '${flow.dns > 0 ? ', ${flow.dns} DNS' : ''}',
                  ),
                  child: ExcludeSemantics(
                    child: TrafficFlowParticles(
                      flow: flow,
                      totalBps: totalBps,
                      connected: connected,
                      homeAnimation: widget.controller.settings.homeAnimation,
                      active: widget.active,
                    ),
                  ),
                ),
              ),
              Expanded(child: _flowProxyTile(context, flow)),
            ],
          ),
          const SizedBox(height: 8),
          // Approved graphic bottom line, always one row:
          // 直连 · 未知 · 点数看详细. Real 拦截 / DNS counts
          // fold into the 未知 number with a small breakdown,
          // so they never wrap the card into a second row.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Flexible(
                flex: 3,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: _flowBucketChip(
                      context,
                      kind: DecisionKind.direct,
                      label: context.pick('直连', 'Direct'),
                      count: flow.direct,
                      color: TrafficRiverColors.direct,
                    ),
                  ),
                ),
              ),
              Flexible(
                flex: 5,
                child: Align(
                  alignment: Alignment.center,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _flowBucketChip(
                      context,
                      kind: DecisionKind.unknown,
                      label: context.pick('未知', 'Unknown'),
                      count: flow.unknown + flow.block + flow.dns,
                      color: TrafficRiverColors.unknown,
                      detail: flow.block == 0 && flow.dns == 0
                          ? context.pick('含未上报', 'incl. unreported')
                          : context.pick(
                              '含${flow.block > 0 ? '拦截${flow.block}' : ''}'
                                  '${flow.block > 0 && flow.dns > 0 ? '·' : ''}'
                                  '${flow.dns > 0 ? 'DNS${flow.dns}' : ''}',
                              'incl.${flow.block > 0 ? ' blocked ${flow.block}' : ''}'
                                  '${flow.block > 0 && flow.dns > 0 ? ' ·' : ''}'
                                  '${flow.dns > 0 ? ' DNS ${flow.dns}' : ''}',
                            ),
                    ),
                  ),
                ),
              ),
              Flexible(
                flex: 4,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: tappable
                      ? Text(
                          context.pick('点数看详细 ›', 'Tap a count for detail ›'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: AppText.of(context).caption(
                            connected
                                ? const Color(0xFFD8E6FF)
                                : palette.textSecondary,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
          if (!connected || flow.appTotal == 0) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              !connected
                  ? context.pick(
                      '未连接 · 连接后这里实时显示应用连接的进出。',
                      'Disconnected · live app in / out appears after '
                          'connecting.',
                    )
                  : context.pick(
                      '暂无已识别应用的活跃连接；SkyLane 内部、局域网与'
                          '未识别来源不计入。',
                      'No live identified-app connections; SkyLane-'
                          'internal, LAN and unidentified sources are '
                          'excluded.',
                    ),
              style: AppText.of(context).caption(
                connected ? const Color(0xFFD8E6FF) : palette.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _flowNumberTile(
    BuildContext context, {
    required String label,
    required int count,
    required String keyName,
    required String semanticsLabel,
    required VoidCallback? onTap,
  }) {
    final SkyPalette palette = context.palette;
    final Widget body = Container(
      constraints: const BoxConstraints(minHeight: 82),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      decoration: BoxDecoration(
        // Translucent white on the connected dark card; a
        // plain card surface on the disconnected muted card.
        color:
            connected ? Colors.white.withValues(alpha: 0.13) : palette.surface,
        border: connected ? null : Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.of(context).bodySmall().copyWith(
                  color: connected ? Colors.white : palette.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
          ),
          Text(
            '$count',
            textAlign: TextAlign.center,
            style: AppText.of(context).numeric(
              size: 28,
              color: connected ? Colors.white : palette.textPrimary,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return body;
    return Semantics(
      button: true,
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey<String>(keyName),
            borderRadius: BorderRadius.circular(20),
            onTap: onTap,
            child: body,
          ),
        ),
      ),
    );
  }

  Widget _flowAppsTile(BuildContext context, TrafficFlowCounts flow) {
    final ValueChanged<InsightsOpenRequest>? open = widget.onOpenInsights;
    return _flowNumberTile(
      context,
      label: context.pick('应用进入', 'Apps in'),
      count: flow.appTotal,
      keyName: 'traffic-flow-apps',
      semanticsLabel: context.pick(
        '应用进入 ${flow.appTotal} 条，点击查看按应用',
        'Apps in: ${flow.appTotal}, tap to view by app',
      ),
      onTap: open == null
          ? null
          : () => open((target: InsightsOpenTarget.apps, decision: null)),
    );
  }

  Widget _flowProxyTile(BuildContext context, TrafficFlowCounts flow) {
    final ValueChanged<InsightsOpenRequest>? open = widget.onOpenInsights;
    return _flowNumberTile(
      context,
      label: context.pick('代理出去', 'Proxy out'),
      count: flow.proxy,
      keyName: 'traffic-flow-proxy',
      semanticsLabel: context.pick(
        '代理出去 ${flow.proxy} 条，点击查看对应连接',
        'Proxy out: ${flow.proxy}, tap to view matching connections',
      ),
      onTap: open == null
          ? null
          : () => open((
                target: InsightsOpenTarget.connections,
                decision: DecisionKind.proxy,
              )),
    );
  }

  Widget _flowBucketChip(
    BuildContext context, {
    required DecisionKind kind,
    required String label,
    required int count,
    required Color color,
    String? detail,
  }) {
    final ValueChanged<InsightsOpenRequest>? open = widget.onOpenInsights;
    final SkyPalette palette = context.palette;
    final Widget body = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: 48,
        maxWidth: MediaQuery.sizeOf(context).width - 72,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.of(context).bodySmall().copyWith(
                      color: connected
                          ? const Color(0xFFD8E6FF)
                          : palette.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
            const SizedBox(width: 4),
            Text(
              '$count',
              style: AppText.of(context).numeric(
                size: 16,
                color: connected ? Colors.white : palette.textPrimary,
              ),
            ),
            if (detail != null) ...<Widget>[
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(context).caption(
                    connected ? const Color(0xFFD8E6FF) : palette.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (open == null) return body;
    return Semantics(
      button: true,
      label: context.pick(
        '$label $count 条，点击查看对应连接',
        '$label: $count, tap to view matching connections',
      ),
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey<String>('traffic-flow-${kind.name}'),
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: () => open((
              target: InsightsOpenTarget.connections,
              decision: kind,
            )),
            child: body,
          ),
        ),
      ),
    );
  }

  static String _formatRateMbps(double mbps) =>
      _formatRate((mbps * 1000000 / 8).round());

  // ------------------------------------------------------------------
  // Default exit stacked card + pools
  // ------------------------------------------------------------------
  /// The pool the default-exit card governs — the engine's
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
      CurrentExitBasis.predicted => pool.selectorType == SelectorType.smart
          ? '预计 · 界面评分最高（内核按延迟选）'
          : '预计 · 延迟最低',
      CurrentExitBasis.none => members.isEmpty ? '暂无成员' : '由内核自动选择',
      _ => current.basisLabel,
    };
    return (node: current.node, basis: basis);
  }

  /// Default-exit card: directly the exit-pool standard card
  /// ([_poolStandardCard], the exact card 其他路线 pools and
  /// 代理 → 出口 render — same size, same fields, same
  /// functions), with the 默认出口 badge stating its role.
  /// No home variant: no tiles / home style menu / mode-note
  /// copy of the pool card. Fold state stays the persisted
  /// home-exit fold; drag/remove in home-card edit mode ride
  /// the edit row above the inert card (like the network
  /// card), since PoolStandardCard has no drag slot.
  /// Connection status and the other non-pool home cards are
  /// untouched.
  Widget _exitStackCard(BuildContext context,
      {Widget? dragHandle, Widget? removeAction}) {
    final ExitPool? pool = _primaryPool;
    if (pool == null || widget.exits.isEmpty) {
      // No pool / no nodes anywhere: import guidance, not a
      // pool card with invented fields.
      return _exitCardShell(
        key: const ValueKey<String>('home-exit-card'),
        child: _emptyExit(context, expandable: pool != null),
      );
    }
    return KeyedSubtree(
      key: const ValueKey<String>('home-exit-card'),
      child: KeyedSubtree(
        key: ValueKey<String>('exit-default-pool-${pool.id}'),
        child: _poolStandardCard(
          context,
          pool,
          expanded: !widget.controller.homeExitCollapsed,
          onToggle: () => widget.controller
              .setHomeExitCollapsed(!widget.controller.homeExitCollapsed),
          defaultExit: true,
          removeAction: removeAction,
          dragHandle: dragHandle,
        ),
      ),
    );
  }

  /// The one home exit-card shell: full width, same padding /
  /// radius / border / shadow for the default exit, every
  /// other pool, rule-pinned and direct card — no card is a
  /// smaller variant of another. A resolved card style swaps
  /// the decoration (SkyCard) at the same size; the style is
  /// edited on the exit page, home shows no edit entry.
  Widget _exitCardShell({
    required Key key,
    ResolvedCardStyle? style,
    required Widget child,
  }) {
    if (style != null) {
      return SizedBox(
        width: double.infinity,
        child: SkyCard(
          key: key,
          style: style,
          contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
          child: child,
        ),
      );
    }
    return Container(
      key: key,
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: context.palette.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: child,
    );
  }

  bool get _directRouteInUse =>
      engine.profile.finalDirect ||
      engine.profile.policies.any(
        (FlowPolicy policy) =>
            policy.enabled && policy.action.type == FlowActionType.direct,
      );

  /// Policies whose rule pins one node by hand （规则指定）:
  /// enabled, routing, manual selector with a picked node.
  /// A stale [FlowPolicy.selectedNodeId] left behind by an
  /// auto/smart rule is ignored by the compiler, so it is not
  /// shown here either.
  List<FlowPolicy> get _rulePinnedPolicies => <FlowPolicy>[
        for (final FlowPolicy policy in engine.profile.policies)
          if (policy.enabled &&
              policy.action.type == FlowActionType.route &&
              policy.hasDirectPin)
            policy,
      ];

  /// Other pools, rule-pinned exits and the direct route, one
  /// pool card each. Which pools show is the user's per-pool
  /// 首页展示 choice ([ExitPool.showOnHome], default on —
  /// preset, hand-built and rule-exclusive pools alike):
  /// every pool left on shows here, however many there are,
  /// and a pool switched off never shows. No idle folding and
  /// no exclusive-pool exclusion — the count on screen is
  /// exactly the count the user opted into. The whole section
  /// can be folded from its header row (default collapsed,
  /// persisted); folded, only that row with the pool count
  /// stays. The default exit pool heads the card above and is
  /// not repeated here.
  /// Other routes (below the default exit card, above
  /// network; hidden while empty). Folded it is its own home
  /// card — summary counts within four fields, palette+
  /// expand right, then the one primary action （测速刷新）.
  /// Expanded there is no outer card shell （定版：不要卡中卡
  /// 套层）: a plain section header, then each pool as the
  /// exact proxy-page PoolStandardCard at the same full width
  /// and with the same functions （节点/更多一致）, rule-pinned
  /// and direct rows at that same width. Home-card edit mode
  /// (drag/remove) keeps the shell so cards stay grabbable.
  Widget _otherRoutesCard(BuildContext context,
      {Widget? dragHandle, Widget? removeAction}) {
    final ExitPool? primary = _primaryPool;
    final List<ExitPool> others = <ExitPool>[
      for (final ExitPool pool in engine.profile.pools)
        if (pool.id != primary?.id &&
            pool.showOnHome &&
            !engine.profile.isPoolInactive(pool) &&
            !pool.isBuiltinTemplatePool)
          pool,
    ];
    final List<FlowPolicy> pinned = _rulePinnedPolicies;
    if (others.isEmpty && pinned.isEmpty && !_directRouteInUse) {
      return const SizedBox.shrink();
    }
    final bool onlyPinned = others.isEmpty && !_directRouteInUse;
    final HomeCardCollapsedStyle collapsedStyle =
        widget.controller.homeCardCollapsedStyle(HomeCards.otherRoutes);
    final HomeCardExpandedStyle expandedStyle =
        widget.controller.homeCardExpandedStyle(HomeCards.otherRoutes);
    // At most four facts, one per field, and 直连 is never
    // silently dropped: 专属/共用 breakdown is per-pool
    // badge detail in the expanded list, so the summary
    // counts routes only — pools / pinned / direct.
    final List<(String, String)> summaryFacts = <(String, String)>[
      if (others.isNotEmpty) (context.pick('出口池', 'Pools'), '${others.length}'),
      if (pinned.isNotEmpty)
        (context.pick('规则指定', 'Pinned'), '${pinned.length}'),
      if (_directRouteInUse)
        (
          context.pick('直连', 'Direct'),
          context.pick('在用', 'In use'),
        ),
    ];
    final String summary = <String>[
      if (others.isNotEmpty) '${others.length} 个池',
      if (pinned.isNotEmpty) '规则指定 ${pinned.length}',
      if (_directRouteInUse) '直连',
    ].join(' · ');
    final ResolvedCardStyle cardStyle = context.resolvedCardStyle(
        scope: CardStyleScope.home,
        slotId: HomeCards.slotId(HomeCards.otherRoutes));
    final bool sectionExpanded = !widget.controller.homeOtherRoutesCollapsed;
    if (sectionExpanded && dragHandle == null && removeAction == null) {
      return Column(
        key: const ValueKey<String>('home-other-routes-card'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    context.pick(onlyPinned ? '规则指定路线' : '其他路线',
                        onlyPinned ? 'Rule-pinned routes' : 'Other routes'),
                    style: AppText.of(context).sectionTitle(),
                  ),
                ),
                FilledButton.tonal(
                  key:
                      const ValueKey<String>('home-other-routes-speed-refresh'),
                  onPressed: widget.exits.isEmpty
                      ? null
                      : () => _showSpeedTest(context),
                  child: Text(context.pick('测速刷新', 'Speed refresh')),
                ),
                const SizedBox(width: AppSpacing.sm),
                _homeStyleButton(
                  context,
                  cardId: HomeCards.otherRoutes,
                  label: context.pick('其他路线', 'Other routes'),
                  collapsedOptions: _genericCollapsedOptions(context),
                  collapsedId: collapsedStyle.name,
                  onCollapsedSelected: (String id) => widget.controller
                      .setHomeCardCollapsedStyle(HomeCards.otherRoutes,
                          HomeCardCollapsedStyle.fromName(id)),
                  setCollapsed: widget.controller.setHomeOtherRoutesCollapsed,
                ),
                const SizedBox(width: AppSpacing.sm),
                ProxyFoldCapsule(
                  key: const ValueKey<String>('home-other-routes-fold'),
                  expanded: true,
                  onTap: () =>
                      widget.controller.setHomeOtherRoutesCollapsed(true),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final ExitPool pool in others)
            _poolStandardCard(
              context,
              pool,
              expanded: _expandedRoutePools.contains(pool.id),
              onToggle: () => setState(() =>
                  _expandedRoutePools.contains(pool.id)
                      ? _expandedRoutePools.remove(pool.id)
                      : _expandedRoutePools.add(pool.id)),
              padded: true,
            ),
          for (final FlowPolicy policy in pinned)
            _ruleRouteRow(context, policy),
          if (_directRouteInUse) _directRouteRow(context),
        ],
      );
    }
    return SkyCard(
      key: const ValueKey<String>('home-other-routes-card'),
      style: cardStyle,
      ignoreFixedHeight: true,
      // Template owns folding/summary; a non-null
      // collapsedSummary keeps SkyCard off its
      // AnimatedSize path (live summary content
      // mutating during AnimatedSize layout throws).
      collapsedSummary: const SizedBox.shrink(),
      contentPadding: homeCardContentPadding(expandedStyle),
      child: SkyCardTemplate(
        hideSummaryWhenExpanded: true,
        title: context.pick(onlyPinned ? '规则指定路线' : '其他路线',
            onlyPinned ? 'Rule-pinned routes' : 'Other routes'),
        foldKey: const ValueKey<String>('home-other-routes-fold'),
        summaryWidget: collapsedStyle == HomeCardCollapsedStyle.tiles
            ? HomeCardSummaryTiles(
                key:
                    const ValueKey<String>('home-other-routes-collapsed-tiles'),
                items: summaryFacts,
              )
            : Text(summary, style: AppText.of(context).bodySmall()),
        palette: _homeStyleButton(
          context,
          cardId: HomeCards.otherRoutes,
          label: context.pick('其他路线', 'Other routes'),
          collapsedOptions: _genericCollapsedOptions(context),
          collapsedId: collapsedStyle.name,
          onCollapsedSelected: (String id) => widget.controller
              .setHomeCardCollapsedStyle(
                  HomeCards.otherRoutes, HomeCardCollapsedStyle.fromName(id)),
          setCollapsed: widget.controller.setHomeOtherRoutesCollapsed,
        ),
        expanded: !widget.controller.homeOtherRoutesCollapsed,
        onExpansionChanged: (bool expanded) =>
            widget.controller.setHomeOtherRoutesCollapsed(!expanded),
        dragHandle: dragHandle,
        primaryAction: dragHandle == null
            ? FilledButton.tonal(
                key: const ValueKey<String>('home-other-routes-speed-refresh'),
                onPressed:
                    widget.exits.isEmpty ? null : () => _showSpeedTest(context),
                child: Text(context.pick('测速刷新', 'Speed refresh')),
              )
            : null,
        removeAction: removeAction,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final ExitPool pool in others)
              _poolStandardCard(
                context,
                pool,
                expanded: _expandedRoutePools.contains(pool.id),
                onToggle: () => setState(() =>
                    _expandedRoutePools.contains(pool.id)
                        ? _expandedRoutePools.remove(pool.id)
                        : _expandedRoutePools.add(pool.id)),
                padded: true,
              ),
            for (final FlowPolicy policy in pinned)
              _ruleRouteRow(context, policy),
            if (_directRouteInUse) _directRouteRow(context),
          ],
        ),
      ),
    );
  }

  /// Latency wording + colour for one node, shared by the
  /// route mini-cards: measured value, failure reason, or
  /// 未测速 when never measured.
  ({String text, Color color}) _latencyOf(
    BuildContext context,
    ProxyNode? node,
  ) {
    if (node == null) {
      return (text: '—', color: context.palette.textMuted);
    }
    final Map<String, int?> latencies = _latencyMs;
    if (!latencies.containsKey(node.id)) {
      return (text: '未测速', color: context.palette.textMuted);
    }
    final int? ms = latencies[node.id];
    if (ms == null) {
      return (
        text: _latencyFailureLabel(node.id) ?? '未连通',
        color: context.palette.danger,
      );
    }
    return (text: '$ms ms', color: context.palette.latencyColor(ms));
  }

  /// Rule-pinned / direct route card in the exact pool-card
  /// format （流式卡：与代理出口池卡同宽、同标题大小、同
  /// 属性徽标、同摘要字段口径，不另造变体）: identity tile
  /// + title 左满宽换行，属性紧接标题，摘要（节点 / 延迟）
  /// 左到右满排，detail 整宽在文字流里 — 没有右侧延迟列
  /// 挤窄标题。换节点是文字后下方右对齐的纯文字按钮，
  /// 整卡点按同操作。Colour lives in the icon tile and
  /// badge only.
  Widget _routeTile(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String badge,
    required String nodeLabel,
    required String detail,
    required String latencyText,
    required Color latencyColor,
    VoidCallback? onTap,
    bool badgeAccent = false,
    int detailMaxLines = 2,
    Color? accentColor,
  }) {
    final Color badgeColor = accentColor ??
        (badgeAccent
            ? context.palette.accentCyan
            : context.palette.primarySolid);
    final Widget body = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: AppSpacing.iconTile,
                height: AppSpacing.iconTile,
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(AppRadius.iconTile),
                ),
                child: Icon(icon, size: 18, color: badgeColor),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  title,
                  softWrap: true,
                  overflow: TextOverflow.visible,
                  style: AppText.of(context).sectionTitle().copyWith(
                        fontSize: AppType.subtitle,
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          // 属性左边缘对齐标题文字左边缘（标题在身份块
          // 右侧），换行仍左对齐；不自带居中/右对齐。
          Padding(
            padding: const EdgeInsets.only(
                left: AppSpacing.iconTile + AppSpacing.md),
            child: AttributeBadgeRow(
              badges: <CardBadge>[CardBadge(badge, badgeColor)],
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          // 摘要左到右满排：一字段一事（节点 / 延迟），
          // 状态只说一次；长节点名整宽换行不截断。
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                nodeLabel,
                softWrap: true,
                overflow: TextOverflow.visible,
                style: AppText.of(context).bodySmall(),
              ),
              Text(
                latencyText,
                maxLines: 1,
                softWrap: false,
                style: AppText.of(context).mono(
                  size: AppType.bodyCompact,
                  color: latencyColor,
                  weight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s6),
          Text(
            detail,
            softWrap: true,
            overflow: TextOverflow.visible,
            style: AppText.of(context).caption(),
          ),
          if (onTap != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            // 文字结束后按钮下方右往左续排（只文字）。
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton(
                onPressed: onTap,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(context.pick('换节点', 'Change node')),
              ),
            ),
          ],
        ],
      ),
    );
    final Widget card = _exitCardShell(key: key, child: body);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Semantics(
        button: onTap != null,
        label: '$title，$badge，$nodeLabel，$latencyText，$detail'
            '${onTap == null ? '' : '，点按换节点'}',
        child: onTap == null
            ? card
            : Material(
                color: AppColors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.card),
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(AppRadius.card),
                  child: card,
                ),
              ),
      ),
    );
  }

  Widget _directRouteRow(BuildContext context) {
    return _routeTile(
      context,
      key: const ValueKey<String>('exit-route-direct'),
      icon: Icons.lan_outlined,
      title: '直连',
      badge: engine.profile.finalDirect ? '默认出口' : '本机网络',
      nodeLabel: '本机网络直接出站',
      detail: engine.profile.finalDirect ? '未命中规则的流量走直连' : '命中直连规则的流量走本机网络',
      latencyText: '—',
      latencyColor: context.palette.textMuted,
      accentColor: context.palette.success,
    );
  }

  ExitGroup _poolGroup(ExitPool pool) {
    final List<ProxyNode> members = engine.poolMembers(pool);
    final List<ProxyNode> candidates = engine.poolCandidates(pool);
    final int refCount =
        engine.profile.policies.where((p) => p.poolId == pool.id).length;
    return exitGroupForPool(
      pool: pool,
      members: members,
      candidates: candidates,
      selectedNodeId: engine.currentExitOf(pool).node?.id,
      ruleCount: refCount,
      policiesEnabled: refCount == 0
          ? null
          : engine.profile.policies
              .where((p) => p.poolId == pool.id)
              .any((p) => p.enabled),
      purpose: '首页出口池',
    );
  }

  /// Live references that block deleting [pool]: enabled
  /// rules bound to it, rules using it as fallback / chain
  /// hop pool, the global final （兜底） reference, and
  /// preserved (stashed) bindings. Named explicitly so the
  /// refusal says exactly what to unbind first.
  List<String> _chainPoolReferences(ExitPool pool) {
    final RoutingProfile profile = engine.profile;
    return <String>[
      if (profile.finalPoolId == pool.id) '全局兜底（默认出口）仍指向它，先到策略页改兜底',
      for (final FlowPolicy pol in profile.policies)
        if (pol.enabled && pol.poolId == pool.id) '启用规则「${pol.name}」走它',
      for (final FlowPolicy pol in profile.policies)
        if (pol.fallbackPoolId == pool.id) '规则「${pol.name}」的失败兜底指向它',
      for (final FlowPolicy pol in profile.policies)
        if (pol.hopPoolIds.contains(pool.id)) '规则「${pol.name}」的链跳用它',
      if (profile.preservedReferencedPoolIds.contains(pool.id)) '暂存场景/模板绑定仍引用它',
    ];
  }

  /// 链池删除入口：先查引用，被规则/兜底引用直接拒绝并
  /// 明示引用方；无引用才弹确认，确认后真删并核对池已
  /// 消失。停用专属链池走既有停用池删除计划（同步解除
  /// 关闭规则的绑定，确认里列影响）。
  Future<void> _deleteChainPool(ExitPool pool) async {
    if (engine.profile.isPoolInactive(pool) &&
        inactiveDedicatedPoolDeletePlan(
                profile: engine.profile, poolId: pool.id) !=
            null) {
      final plan = inactiveDedicatedPoolDeletePlan(
          profile: engine.profile, poolId: pool.id)!;
      final bool confirmed = await showDialog<bool>(
            context: context,
            builder: (BuildContext dialogContext) => AlertDialog(
              title: Text('删除停用池「${pool.name}」？'),
              content: Text(
                '${plan.impacts.map((String i) => '· $i').join('\n')}\n'
                '规则本身不删除，当前流量不受影响（规则已关闭或不走该池）。',
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  style: FilledButton.styleFrom(
                    backgroundColor: context.palette.danger,
                  ),
                  child: const Text('删除'),
                ),
              ],
            ),
          ) ??
          false;
      if (!confirmed || !mounted) return;
      engine.applyProfile(plan.profile);
      showSkySnackBar(
        context,
        engine.profile.poolById(pool.id) == null
            ? '停用池「${pool.name}」已删除，规则绑定已同步解除'
            : '删除失败：池「${pool.name}」仍存在或仍被规则引用',
      );
      return;
    }
    final List<String> refs = _chainPoolReferences(pool);
    if (refs.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text('不能删除代理链「${pool.name}」'),
          content: Text(
            '它仍被引用，删除会让引用方无出口，未改动：\n'
            '${refs.map((String r) => '· $r').join('\n')}\n'
            '先解除这些引用，再回来删除。',
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    final bool confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: Text('删除代理链「${pool.name}」？'),
            content: const Text(
              '没有规则或兜底引用它。删除后链的跳序配置一并移除，'
              '节点本身不删除。',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                key: ValueKey<String>('chain-pool-delete-confirm-${pool.id}'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: context.palette.danger,
                ),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    // Re-check references: wiring may have changed while the
    // dialog was up.
    if (_chainPoolReferences(pool).isNotEmpty) {
      showSkySnackBar(context, '删除失败：它刚被引用，未改动');
      return;
    }
    final bool done = engine.deletePool(pool.id);
    final bool gone = engine.profile.poolById(pool.id) == null;
    showSkySnackBar(
      context,
      done && gone ? '代理链「${pool.name}」已删除' : '删除失败：它仍被引用，未改动',
    );
  }

  /// 链池卡展开操作区：失败走向提醒卡 + 兜底跳过开关 +
  /// 删除入口。模型/编译器没有兜底跳过语义（失效跳整链
  /// 断开，不跳过直达出口），所以开关禁用并写清接入点，
  /// 不做假开关：接入需 ExitPool 增加字段（如
  /// chainSkipFailedHop）并由编译器在失效跳处改接下一跳/
  /// 出口、currentExitOf 同步口径后，才能启用此开关。
  Widget _chainPoolOps(ExitPool pool) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          key: ValueKey<String>('chain-pool-reminder-${pool.id}'),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: context.palette.warning.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            border: Border.all(
              color: context.palette.warning.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.info_outline,
                  size: 18, color: context.palette.warning),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '失败走向提醒',
                      style: AppText.of(context)
                          .bodySmall(context.palette.textPrimary)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '走向：本机 → 各跳 → 目标，当前选中是末跳。'
                      '任一跳失败整条链断开，不会跳过失效跳直达出口，'
                      '也没有兜底跳过开关；想要冗余，把这一跳改成池。',
                      style: AppText.of(context).bodySmall(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '兜底跳过',
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '失效跳跳过直达出口：模型/编译器尚无此语义，'
                    '开关禁用不假装生效（接入点见代码注释）。',
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            Switch(
              key: ValueKey<String>('chain-skip-fallback-${pool.id}'),
              value: false,
              onChanged: null,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        // 文字结束后按钮下方右往左续排（只文字）。
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton(
            key: ValueKey<String>('chain-pool-delete-${pool.id}'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              foregroundColor: context.palette.danger,
            ),
            onPressed: () => _deleteChainPool(pool),
            child: const Text('删除代理链'),
          ),
        ),
      ],
    );
  }

  Future<void> _editPool(ExitPool pool) async {
    final Map<String, ExitNode> exitById = <String, ExitNode>{
      for (final ExitNode exit in widget.exits) exit.id: exit,
    };
    final PoolEditorResult? result = await showPoolEditorSheet(
      context,
      nodes: <PoolEditorNode>[
        for (final ProxyNode n in engine.nodes)
          if (n.isUsableExit)
            PoolEditorNode(
              id: n.id,
              name: n.name,
              regionCode: n.region ?? '--',
              protocolLabel: protocolLabelOf(n.protocol),
              sourceName: exitById[n.id]?.sourceName ??
                  (n.subscriptionId == null ? '手动添加' : '订阅节点'),
              latencyLabel: exitById[n.id]?.latencyLabel ?? '未测速',
              sourceId: n.subscriptionId ?? kManualSourceId,
              protocolWire: n.protocol.wireName,
            ),
      ],
      existing: pool,
      otherPoolNames: <String>[
        for (final ExitPool p in engine.profile.pools)
          if (p.id != pool.id) p.name,
        // Stashed template / dedicated pools keep their names
        // （暂存保留名）: a rename onto one would collide when
        // its scene returns.
        for (final ExitPool p in engine.profile.preservedBuiltinPools.values)
          if (p.id != pool.id && engine.profile.poolById(p.id) == null) p.name,
        for (final ExitPool p in engine.profile.preservedScenePools.values)
          if (p.id != pool.id && engine.profile.poolById(p.id) == null) p.name,
      ],
      globalProbeUrl: engine.globalProbeUrl,
      probeUrlTester: (String url) =>
          engine.probeUrlReachable(url, poolId: pool.id),
      boundRuleCount: engine.profile.policies
          .where((FlowPolicy pol) => pol.poolId == pool.id)
          .length,
    );
    if (result == null || !mounted) return;
    if (result.deleteRequested) {
      // A disabled dedicated pool deletes through the plan
      // that synchronises rule bindings, with the impact
      // stated before confirming; the plain engine delete
      // refuses it because the closed rule retains the
      // binding.
      final plan = inactiveDedicatedPoolDeletePlan(
        profile: engine.profile,
        poolId: pool.id,
      );
      if (plan != null) {
        final bool confirmed = await showDialog<bool>(
              context: context,
              builder: (BuildContext dialogContext) => AlertDialog(
                title: Text('删除停用池「${pool.name}」？'),
                content: Text(
                  '${plan.impacts.map((String i) => '· $i').join('\n')}\n'
                  '规则本身不删除，当前流量不受影响（规则已关闭或不走该池）。',
                ),
                actions: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(dialogContext).pop(true),
                    style: FilledButton.styleFrom(
                      backgroundColor: context.palette.danger,
                    ),
                    child: const Text('删除'),
                  ),
                ],
              ),
            ) ??
            false;
        if (!confirmed || !mounted) return;
        engine.applyProfile(plan.profile);
        showSkySnackBar(context, '停用池「${pool.name}」已删除，规则绑定已同步解除');
        return;
      }
      final bool ok = engine.deletePool(pool.id);
      showSkySnackBar(
        context,
        ok ? '「${pool.name}」已删除' : '删除失败：仍被流策略或全局兜底引用，先到策略页改绑',
      );
      return;
    }
    // Renaming a built-in template pool directly here copies
    // it: a same-name rule and its dedicated pool are added
    // together and the original template is untouched. A
    // save that keeps the name edits in place below. The
    // editor carries customName / showOnHome over either way.
    if (isBuiltinTemplatePoolRename(pool, result.pool!)) {
      final copy = copyBuiltinTemplatePoolRename(
        profile: engine.profile,
        original: pool,
        edited: result.pool!,
        newPolicyId: 'pol-${DateTime.now().millisecondsSinceEpoch}',
      );
      if (copy == null) {
        showSkySnackBar(
          context,
          '名称与已有或暂存的出口池重复，未保存，原模板「${pool.name}」未改动',
        );
        return;
      }
      engine.applyProfile(copy.profile);
      showSkySnackBar(
        context,
        '已复制新增规则「${copy.policy.name}」和专属池「${copy.pool.name}」，'
        '原模板「${pool.name}」未改动',
      );
      return;
    }
    final int boundRules = engine.profile.policies
        .where((FlowPolicy pol) => pol.poolId == result.pool!.id)
        .length;
    // 保存反馈报成员数变化（如 45→12）；没变化说原因，并按
    // 自动加入新节点开关状态说明未来成员怎么进。
    final Set<String> beforeIds =
        engine.poolMembers(pool).map((ProxyNode n) => n.id).toSet();
    engine.upsertPool(result.pool!);
    final bool isDefault = !engine.profile.finalDirect &&
        engine.profile.finalPoolId == result.pool!.id;
    final String memberPhrase = poolSaveMemberPhrase(
      beforeIds: beforeIds,
      afterIds:
          engine.poolMembers(result.pool!).map((ProxyNode n) => n.id).toSet(),
      dynamic: result.pool!.hasDynamicMembership,
      beforeDynamic: pool.hasDynamicMembership,
    );
    showSkySnackBar(
      context,
      '出口池「${result.pool!.name}」已保存；$memberPhrase；'
      '成员与池模式共用，影响共用它的 $boundRules 条规则'
      '${isDefault ? '；它正是默认出口池，未命中规则的流量跟着变' : '；不影响默认出口'}',
    );
  }

  Future<void> _speedTestPool(ExitPool pool) async {
    if (_poolSpeedTestingId != null) return;
    final Set<String> memberIds =
        engine.poolMembers(pool).map((ProxyNode n) => n.id).toSet();
    final List<ExitNode> targets = <ExitNode>[
      for (final ExitNode exit in widget.exits)
        if (memberIds.contains(exit.id)) exit,
    ];
    setState(() {
      _poolSpeedTestingId = pool.id;
      _poolSpeedDone = 0;
      _poolSpeedTotal = targets.length;
    });
    await runPoolSpeedTest(
      context,
      controller: widget.controller,
      engine: engine,
      targets: targets,
      scopeLabel: '本池',
      poolId: pool.id,
      onProgress: (int done, int total) {
        if (!mounted) return;
        setState(() {
          _poolSpeedDone = done;
          _poolSpeedTotal = total;
        });
      },
    );
    if (mounted) setState(() => _poolSpeedTestingId = null);
  }

  /// The standard proxy-pool expansion panel for [pool]:
  /// information + operations only, no member list （定版：
  /// 选节点走编辑）. With [onSelectionOverride] （规则指定）
  /// the information names the rule's designated node, the
  /// 池模式 segment reports through [onDraftModeChanged]
  /// (changing the mode clones a dedicated pool for the
  /// rule; the shared pool is not rewritten) and
  /// [onEditPoolOverride] opens the editor as a draft whose
  /// manual current pick is the direct pin. [draftSelector]
  /// is the segment's shown mode.
  Widget _poolPanel(
    ExitPool pool, {
    String? selectionOverrideId,
    ValueChanged<String>? onSelectionOverride,
    SelectorType? draftSelector,
    void Function(SelectorType type, String? selectedNodeId)?
        onDraftModeChanged,
    VoidCallback? onEditPoolOverride,
    bool embeddedInStandardCard = false,
  }) {
    return PoolExpansionPanel(
      embeddedInStandardCard: embeddedInStandardCard,
      key: ValueKey<String>('pool-panel-${pool.id}'),
      group: draftSelector == null
          ? _poolGroup(pool)
          : _poolGroup(pool).copyWith(mode: poolModeLabelOf(draftSelector)),
      nodes: widget.exits,
      isPool: true,
      connected: connected,
      controller: widget.controller,
      engine: engine,
      onEditPool: onEditPoolOverride ?? () => _editPool(pool),
      onSpeedTestGroup: () => _speedTestPool(pool),
      speedTesting: _poolSpeedTestingId == pool.id,
      speedLabel: '测速中 $_poolSpeedDone/$_poolSpeedTotal',
      selectionOverrideId: selectionOverrideId,
      onSelectionOverride: onSelectionOverride,
      onDraftModeChanged: onDraftModeChanged,
    );
  }

  /// 历史条目撤销（当前切换 / 链变化）：链恢复上一组跳；
  /// 手动池恢复上一个固定节点；自动类模式的当前由测速
  /// 决定，不假装能撤销，明说去编辑改。
  void _undoPoolHistory(
    BuildContext context,
    ExitPool pool,
    ScrollHistoryAction action,
  ) {
    if (action.category == '链变化' && action.previousChainIds != null) {
      engine.upsertPool(pool.copyWith(chainNodeIds: action.previousChainIds));
      showSkySnackBar(context, '已撤销链变化，代理链恢复上一组跳');
      return;
    }
    if (action.category == '当前切换') {
      if (pool.selectorType == SelectorType.manual) {
        engine.upsertPool(
          pool.copyWith(
            selectedNodeId: action.previousNodeId,
            clearSelectedNodeId: action.previousNodeId == null,
          ),
        );
        showSkySnackBar(context, '已撤销当前切换，恢复上一个固定节点');
      } else {
        showSkySnackBar(context, '自动类模式的当前由测速决定，不能直接撤销切换；点「编辑」可改模式或固定节点');
      }
    }
  }

  /// One pool as the standard pool card （首页直接复制
  /// 代理 → 出口同一张卡）: pool name 左 + 调色板/展开右，
  /// attribute badges 紧接标题满排，当前 / 成员 / 测速
  /// summary 四事实内，expanded 信息 / 内容 / 操作
  /// （展开只信息、无节点列表）, slot 测速 (primary) with
  /// 编辑 / 设为默认出口文字后下方右往左续排. The 内容
  /// panel is embedded, so it repeats neither the summary
  /// nor the slot actions.
  /// 首页默认出口与其它路线池共用这一个构造，大小功能全
  /// 一样；[defaultExit] 只把兜底徽标换成默认出口（同一事实
  /// 只说一次，final-direct 时说默认直连）。
  Widget _poolStandardCard(
    BuildContext context,
    ExitPool pool, {
    required bool expanded,
    required VoidCallback onToggle,
    bool defaultExit = false,
    bool padded = false,
    Widget? removeAction,
    Widget? dragHandle,
  }) {
    final List<ProxyNode> members = engine.poolMembers(pool);
    final List<ProxyNode> candidates = engine.poolCandidates(pool);
    final CurrentExit current = engine.currentExitOf(pool);
    final ProxyNode? node = current.node;
    final Map<String, ExitNode> exitById = <String, ExitNode>{
      for (final ExitNode exit in widget.exits) exit.id: exit,
    };
    final int healthy = members.where((ProxyNode n) {
      final ExitNode? exit = exitById[n.id];
      return exit != null && exit.latencyMs > 0 && exit.score >= 70;
    }).length;
    final timing = engine.poolProbeTiming(pool);
    final bool speedTesting = _poolSpeedTestingId == pool.id;
    final bool isDefault = poolIsDefaultExit(engine.profile, pool);
    final PoolCardFields fields = PoolCardFields.forPool(
      context,
      pool: pool,
      currentName: pool.isChain
          ? (node == null
              ? '代理链不可用（有失效跳）'
              : pool.chainNodeIds
                  .map((String id) => exitById[id]?.name ?? '失效跳')
                  .join(' → '))
          : node?.name ??
              switch (current.basis) {
                CurrentExitBasis.direct => '直连',
                CurrentExitBasis.reject => '拦截',
                _ => '无',
              },
      chainLabel: pool.isChain,
      memberCount: candidates.length,
      healthyCount: healthy,
      excludedCount: pool.excludedNodeIds.length,
      profile: engine.profile,
      currentBasisLabel: node == null ? null : current.basisLabel,
      timingLine: engine.profile.isUnusedPool(pool)
          ? context.pick('未被使用 · 不测速', 'Unused · not probed')
          : poolTimingLine(
              lastProbeAt: timing.lastProbeAt,
              nextProbeAt: timing.nextProbeAt,
              lastAttemptAt: timing.lastAttemptAt,
              lastAttemptAllFailed: timing.lastAttemptAllFailed,
              connected: connected,
              manual: pool.selectorType == SelectorType.manual,
              chain: pool.isChain,
              manualFailoverEnabled:
                  widget.controller.settings.manualFailoverEnabled,
              compact: true,
              probing: speedTesting,
            ),
      regionCode: node?.region ?? '',
      // Live latency ledger, not the (possibly stale) exit
      // snapshot label: a fresh measurement reaches the card
      // without waiting for the shell to rebuild exits.
      latencyText: node == null
          ? '无'
          : !_latencyMs.containsKey(node.id)
              ? (exitById[node.id]?.latencyLabel ?? '未测速')
              : _latencyMs[node.id] == null
                  ? (_latencyFailureLabel(node.id) ?? '未连通')
                  : '${_latencyMs[node.id]} ms',
      latencyColor: node == null || (_latencyMs[node.id] ?? 0) <= 0
          ? context.palette.textMuted
          : context.palette.latencyColor(_latencyMs[node.id]!),
      // 首页默认出口只换角色标签（兜底→默认出口/默认直连），
      // 判定与组装仍走 PoolAttributes 一处。
      roleWording:
          defaultExit ? PoolRoleWording.defaultExit : PoolRoleWording.fallback,
    );
    final DateTime? probeStamp = timing.lastAttemptAt != null &&
            (timing.lastProbeAt == null ||
                timing.lastAttemptAt!.isAfter(timing.lastProbeAt!))
        ? timing.lastAttemptAt
        : timing.lastProbeAt;
    final Widget card = PoolStandardCard(
      key: padded ? ValueKey<String>('exit-route-pool-${pool.id}') : null,
      kind: ProxyCardKind.pool,
      id: pool.id,
      fields: fields,
      expanded: expanded,
      onToggle: onToggle,
      removeAction: removeAction,
      dragHandle: dragHandle,
      primaryAction: ProxyCardPrimaryAction(
        label: speedTesting ? '测速中' : '测速',
        enabled: !speedTesting,
        busy: speedTesting,
        onTap: () => _speedTestPool(pool),
      ),
      extraActions: <Widget>[
        PoolBottomAction(
          label: '编辑',
          onTap: () => _editPool(pool),
        ),
        if (poolCanSetDefaultExit(pool))
          PoolBottomAction(
            label: isDefault ? '已是默认出口' : '设为默认出口',
            onTap: isDefault
                ? null
                : () => setPoolAsDefaultExit(
                      context,
                      engine: engine,
                      pool: pool,
                      connected: connected,
                    ),
          ),
      ],
      content: _poolPanel(pool, embeddedInStandardCard: true),
      // 走向说明与故障切换事件在面板信息段（同一模板一处，
      // 与代理页共用）；操作段只留链池操作，不重复事件。
      actions: pool.isChain ? _chainPoolOps(pool) : const SizedBox.shrink(),
      // 历史快照：与代理/策略同一口径（成员 =
      // poolMembers），首页卡就是代理出口池卡的复制，
      // 信息行/历史/操作全共用，不另造一套。
      historyMemberIds: <String>[for (final ProxyNode n in members) n.id],
      historyMemberNames: <String, String>{
        for (final ProxyNode n in members) n.id: n.name,
      },
      historyCurrentId: node?.id,
      // 链池历史标签三页同一口径（整链 join，失效跳也
      // 照写），跨页观察不误记当前切换。
      historyCurrentLabel: pool.isChain
          ? pool.chainNodeIds
              .map((String id) => exitById[id]?.name ?? '失效跳')
              .join(' → ')
          : node?.name ??
              switch (current.basis) {
                CurrentExitBasis.direct => '直连',
                CurrentExitBasis.reject => '拦截',
                _ => '无',
              },
      historyChainIds: pool.chainNodeIds,
      historyChainLabel: pool.chainNodeIds
          .map((String id) => exitById[id]?.name ?? '失效跳')
          .join(' → '),
      historyProbeStamp: probeStamp,
      historyProbeAllFailed: timing.lastAttemptAllFailed,
      onHistoryRetest: () => _speedTestPool(pool),
      onHistoryJumpNode: (String nodeId) {
        final ExitNode? exit = exitById[nodeId];
        if (exit == null) {
          showSkySnackBar(context, '该节点已不存在，无法打开详情');
          return;
        }
        showNodeDetailSheet(
          context,
          controller: widget.controller,
          node: exit,
          onConfigChanged: engine.notifyExternalConfigChange,
        );
      },
      onHistoryUndo: (ScrollHistoryAction action) =>
          _undoPoolHistory(context, pool, action),
    );
    if (!padded) return card;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: card,
    );
  }

  /// One rule-pinned exit mini-card: rule name + 规则指定 badge,
  /// the node the rule pins, its latency, and the pool it
  /// routes through. Tap opens the node picker scoped to that
  /// pool and rewrites only this rule's pinned node.
  Widget _ruleRouteRow(BuildContext context, FlowPolicy policy) {
    final String selectedId = policy.selectedNodeId!;
    final ExitPool? pool = engine.profile.poolById(policy.poolId);
    ProxyNode? node;
    for (final ProxyNode candidate in engine.nodes) {
      if (candidate.id == selectedId) node = candidate;
    }
    final bool inPool = pool != null &&
        engine
            .poolMembers(pool)
            .any((ProxyNode member) => member.id == selectedId);
    final String nodeLabel = switch (selectedId) {
      kDirectMemberId => '直连',
      kRejectMemberId => '拦截（REJECT）',
      _ => node?.name ?? '指定节点已失效',
    };
    final ({String text, Color color}) latency = _latencyOf(
      context,
      selectedId == kDirectMemberId || selectedId == kRejectMemberId
          ? null
          : node,
    );
    final ManualFailoverEvent? failoverEvent =
        engine.latestManualFailoverForPolicy(policy.id);
    final String detail = pool == null
        ? '规则的出口池已不存在，点按重新选择'
        : !inPool &&
                selectedId != kDirectMemberId &&
                selectedId != kRejectMemberId
            ? '指定节点不在「${pool.name}」成员中，点按重新选择'
            : '经「${pool.name}」${pool.name.endsWith('池') ? '' : '池'} · 手动固定，不定期测速'
                '${failoverEvent == null ? '' : '\n${failoverEvent.describe(english: context.l10n.isEnglish)}'}';
    return _routeTile(
      context,
      key: ValueKey<String>('exit-route-rule-${policy.id}'),
      icon: Icons.push_pin_outlined,
      title: policy.name,
      badge: '规则指定',
      badgeAccent: true,
      nodeLabel: nodeLabel,
      detail: detail,
      detailMaxLines: failoverEvent == null ? 2 : 3,
      latencyText: latency.text,
      latencyColor: latency.color,
      onTap: pool == null ? null : () => _showRuleNodePicker(context, policy),
    );
  }

  /// DIRECT / REJECT specification row inside a picker sheet:
  /// the shared [SpecialNodePickerRow] template.
  Widget _specialPickerRow({
    required String key,
    required String label,
    required String detail,
    required bool picked,
    required VoidCallback onTap,
  }) {
    return SpecialNodePickerRow(
      rowKey: ValueKey<String>(key),
      label: label,
      detail: detail,
      picked: picked,
      onTap: onTap,
    );
  }

  /// Rule-pinned exit sheet: the corresponding pool's
  /// standard expansion panel (information + operations, no
  /// member list). Choosing a node goes through 编辑出口池
  /// as a draft: the editor's manual current pick is a direct
  /// pin for this policy (no new pool when membership is
  /// unchanged); member edits or a non-manual mode land on
  /// this rule's dedicated pool in place, leaving the
  /// template pool and its other rules untouched. The
  /// 池模式 segment likewise edits the dedicated pool.
  void _showRuleNodePicker(BuildContext context, FlowPolicy policy) {
    final ExitPool? pool = engine.profile.poolById(policy.poolId);
    if (pool == null) return;
    void pick(String nodeId, String label) {
      engine.updatePolicy(policy.id, selectedNodeId: nodeId);
      Navigator.of(context).pop();
      showSkySnackBar(context, '规则「${policy.name}」指定节点已改为 $label');
    }

    _showSheet(
      context,
      title: policy.name,
      subtitle: '规则指定节点：与「代理」页同一出口池面板，只看信息。'
          '选/换节点点「编辑」；改模式只影响这条规则。'
          '原池「${pool.name}」与其他规则不动。',
      children: <Widget>[
        if (pool.isChain) ...<Widget>[
          const _SheetEmpty(
            icon: Icons.link_outlined,
            title: '出口是代理链',
            detail: '链的最后一跳为出口，规则指定单个节点/直连不会生效；'
                '改跳请到「代理」页编辑代理链。下面指定拦截 REJECT 仍会真生效。',
          ),
          if (pool.includeReject)
            _specialPickerRow(
              key: 'rule-picker-reject',
              label: '拦截 REJECT',
              detail: '指定拦截直达固定，命中流量直接拒绝，不建池',
              picked: policy.selectedNodeId == kRejectMemberId,
              onTap: () => pick(kRejectMemberId, '拦截 REJECT'),
            ),
        ] else
          Builder(
            builder: (BuildContext context) {
              ExitPool currentPool = pool;
              SelectorType draftSelector =
                  policy.hasDirectPin ? SelectorType.manual : pool.selectorType;
              return StatefulBuilder(
                builder: (BuildContext context, StateSetter setSheetState) {
                  return _poolPanel(
                    currentPool,
                    selectionOverrideId: policy.selectedNodeId,
                    draftSelector: draftSelector,
                    onDraftModeChanged: (SelectorType type, String? sel) {
                      if (type == SelectorType.manual) {
                        // 指定单个节点： direct pin, no pool.
                        if (sel != null) {
                          final String label = sel == kDirectMemberId
                              ? '直连 DIRECT'
                              : sel == kRejectMemberId
                                  ? '拦截 REJECT'
                                  : engine.nodes
                                      .firstWhere((ProxyNode n) => n.id == sel)
                                      .name;
                          pick(sel, label);
                        }
                        return;
                      }
                      if (type == currentPool.selectorType &&
                          draftSelector != SelectorType.manual) {
                        return;
                      }
                      // 改池模式： edit the rule's dedicated pool
                      // in place (clone the template once only if
                      // this rule does not own one yet); never a
                      // new pool per switch, template untouched.
                      engine.updatePolicy(
                        policy.id,
                        poolId: currentPool.id,
                        clearSelectedNodeId: true,
                      );
                      final FlowPolicy? bound = engine.profile.policies
                          .where((FlowPolicy p) => p.id == policy.id)
                          .firstOrNull;
                      final ExitPool? dedicated =
                          engine.profile.poolById(bound?.poolId);
                      if (dedicated != null) {
                        engine.setPoolSelector(
                          dedicated.id,
                          selectorType: type,
                          selectedNodeId: dedicated.selectedNodeId,
                        );
                        setSheetState(() {
                          currentPool = engine.profile.poolById(dedicated.id) ??
                              dedicated;
                          draftSelector = type;
                        });
                        showSkySnackBar(
                          context,
                          '规则「${policy.name}」专属池已切到'
                          '${poolModeLabelOf(type)}',
                        );
                      }
                    },
                    // Marker only: the panel names the
                    // designated node and offers no list;
                    // choosing goes through the editor below.
                    onSelectionOverride: (_) {},
                    onEditPoolOverride: () async {
                      String labelOf(String nodeId) => nodeId == kDirectMemberId
                          ? '直连 DIRECT'
                          : nodeId == kRejectMemberId
                              ? '拦截 REJECT'
                              : engine.nodes
                                  .firstWhere((ProxyNode n) => n.id == nodeId)
                                  .name;
                      final Map<String, ExitNode> exitById = <String, ExitNode>{
                        for (final ExitNode exit in widget.exits) exit.id: exit,
                      };
                      final PoolEditorResult? result =
                          await showPoolEditorSheet(
                        context,
                        nodes: <PoolEditorNode>[
                          for (final ProxyNode n in engine.nodes)
                            if (n.isUsableExit)
                              PoolEditorNode(
                                id: n.id,
                                name: n.name,
                                regionCode: n.region ?? '--',
                                protocolLabel: protocolLabelOf(n.protocol),
                                sourceName: exitById[n.id]?.sourceName ??
                                    (n.subscriptionId == null
                                        ? '手动添加'
                                        : '订阅节点'),
                                latencyLabel:
                                    exitById[n.id]?.latencyLabel ?? '未测速',
                                sourceId: n.subscriptionId ?? kManualSourceId,
                                protocolWire: n.protocol.wireName,
                              ),
                        ],
                        existing: currentPool.copyWith(
                          selectorType: draftSelector,
                          selectedNodeId: policy.selectedNodeId ??
                              currentPool.selectedNodeId,
                          clearSelectedNodeId: policy.selectedNodeId == null &&
                              currentPool.selectedNodeId == null,
                        ),
                        otherPoolNames: <String>[
                          for (final ExitPool p in engine.profile.pools)
                            if (p.id != currentPool.id) p.name,
                          for (final ExitPool p
                              in engine.profile.preservedBuiltinPools.values)
                            if (p.id != currentPool.id &&
                                engine.profile.poolById(p.id) == null)
                              p.name,
                          for (final ExitPool p
                              in engine.profile.preservedScenePools.values)
                            if (p.id != currentPool.id &&
                                engine.profile.poolById(p.id) == null)
                              p.name,
                        ],
                        allowDelete: false,
                        globalProbeUrl: engine.globalProbeUrl,
                        probeUrlTester: (String url) => engine
                            .probeUrlReachable(url, poolId: currentPool.id),
                        boundRuleCount: engine.profile.policies
                            .where((FlowPolicy pol) =>
                                pol.poolId == currentPool.id)
                            .length,
                        draftContext: true,
                      );
                      if (result?.pool == null || !mounted) return;
                      final ExitPool edited = result!.pool!;
                      final bool definitionUnchanged =
                          poolDefinitionUnchanged(edited, currentPool);
                      if (edited.selectorType == SelectorType.manual &&
                          definitionUnchanged) {
                        // Pure node pick: direct pin, no pool
                        // created or rewritten.
                        final String? pin = edited.selectedNodeId;
                        if (pin != null) pick(pin, labelOf(pin));
                        return;
                      }
                      // Member edits / non-manual mode land on
                      // this rule's dedicated pool in place
                      // (cloned once from the template when the
                      // rule does not own one yet).
                      engine.updatePolicy(
                        policy.id,
                        poolId: currentPool.id,
                        clearSelectedNodeId: true,
                      );
                      final FlowPolicy? bound = engine.profile.policies
                          .where((FlowPolicy p) => p.id == policy.id)
                          .firstOrNull;
                      final ExitPool? dedicated =
                          engine.profile.poolById(bound?.poolId);
                      if (dedicated == null) return;
                      final bool manualPin =
                          edited.selectorType == SelectorType.manual;
                      engine.upsertPool(dedicated.copyWith(
                        nodeIds: edited.nodeIds,
                        regionFilter: edited.regionFilter,
                        excludedNodeIds: edited.excludedNodeIds,
                        sourceSubscriptionIds: edited.sourceSubscriptionIds,
                        protocolFilter: edited.protocolFilter,
                        nameKeywords: edited.nameKeywords,
                        nameExcludeKeywords: edited.nameExcludeKeywords,
                        excludeMultiplierAbove: edited.excludeMultiplierAbove,
                        clearExcludeMultiplierAbove:
                            edited.excludeMultiplierAbove == null,
                        includeAll: edited.includeAll,
                        includeDirect: edited.includeDirect,
                        includeReject: edited.includeReject,
                        // A manual pick keeps the dedicated
                        // pool at its stored mode for switching
                        // back; the pin itself is direct.
                        selectorType: manualPin
                            ? currentPool.selectorType
                            : edited.selectorType,
                        selectedNodeId: manualPin
                            ? currentPool.selectedNodeId
                            : edited.selectedNodeId,
                        clearSelectedNodeId: manualPin
                            ? currentPool.selectedNodeId == null
                            : edited.selectedNodeId == null,
                        urltestUrl: edited.urltestUrl,
                        clearUrltestUrl: edited.urltestUrl == null,
                      ));
                      if (manualPin) {
                        final String? pin = edited.selectedNodeId;
                        if (pin != null) pick(pin, labelOf(pin));
                        return;
                      }
                      setSheetState(() {
                        currentPool =
                            engine.profile.poolById(dedicated.id) ?? dedicated;
                        draftSelector = edited.selectorType;
                      });
                      showSkySnackBar(
                        context,
                        '规则「${policy.name}」专属池已保存'
                        '（${poolModeLabelOf(edited.selectorType)}），'
                        '原池「${pool.name}」与其他规则不动',
                      );
                    },
                  );
                },
              );
            },
          ),
      ],
    );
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
    final Widget content = ConstrainedBox(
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
                  context.tr('到「代理」页添加订阅或手动节点后，这里会显示默认出口。'),
                  style: AppText.of(context).bodySmall(),
                ),
              ],
            ),
          ),
          if (noNodes)
            Icon(
              Icons.chevron_right,
              size: 22,
              color: context.palette.textMuted,
            ),
        ],
      ),
    );
    final Widget row = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          context.tr('默认出口'),
          style: AppText.of(context).sectionTitle(),
        ),
        const SizedBox(height: AppSpacing.sm),
        content,
      ],
    );
    if (!noNodes) return row;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => _openProxy(context),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: row,
      ),
    );
  }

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
            // Same proxy-pool picker template as every other
            // node entrance: search / sort / favorites / banner /
            // rich rows. Latency wording is rebuilt from the
            // live probe overlay so a sweep landing while the
            // sheet is open shows in place （测速中… / failure /
            // value), exactly as the old list did.
            final List<ExitNode> pickerNodes = <ExitNode>[
              for (final ExitNode exit in widget.exits)
                if (!exit.isInfo)
                  exit.copyWith(
                    latencyMs: _latencyMs[exit.id] ?? 0,
                    latencyLabel: !_latencyMs.containsKey(exit.id)
                        ? (_probing ? '测速中…' : '未测速')
                        : _latencyMs[exit.id] == null
                            ? (_latencyFailureLabel(exit.id) ?? '未连通')
                            : '${_latencyMs[exit.id]} ms',
                  ),
            ];
            final ExitPool? primary = _primaryPool;
            final String? currentId =
                primary == null ? null : engine.currentExitOf(primary).node?.id;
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
                          TextButton(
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
                            child: Text(context.tr(_probing ? '测速中…' : '重新测速')),
                          ),
                        ],
                      ),
                      Text(
                        connected
                            ? '经代理 urltest 延迟（与代理页测速同源），点按节点设为默认出口池的固定节点。'
                            : '直连 TCP 握手延迟（与代理页测速同源），点按节点设为默认出口池的固定节点。',
                        style: AppText.of(context).bodySmall(),
                      ),
                      if (_probeCoverage != null)
                        Text(
                          '本轮覆盖 ${_probeCoverage!.$1}/${_probeCoverage!.$2}'
                          '${_probeCoverage!.$1 < _probeCoverage!.$2 ? '，${_probeCoverage!.$2 - _probeCoverage!.$1} 个不在自动池未测（显示上次结果）' : ''}',
                          style: AppText.of(context).caption(),
                        ),
                      const SizedBox(height: AppSpacing.md),
                      NodePickerList(
                        nodes: pickerNodes,
                        selectedId: currentId,
                        controller: widget.controller,
                        poolId: primary?.id,
                        poolName: primary?.name ?? '',
                        currentTitle: context.pick('默认出口', 'Default exit'),
                        locateLabel: context.pick('定位当前', 'Locate current'),
                        maxHeight: 420,
                        onSelected: (String nodeId) {
                          for (final ExitNode exit in widget.exits) {
                            if (exit.id != nodeId) continue;
                            widget.onExitSelected(exit);
                            Navigator.of(context).pop();
                            showSkySnackBar(context, '默认出口已切换为 ${exit.name}');
                            return;
                          }
                        },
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

  Future<void> _runProbes(VoidCallback onProgress) async {
    if (_probing) return;
    _probing = true;
    if (mounted) setState(() {});
    // Info pseudo-nodes are not exits and are never probed.
    // De-duplicated by id so coverage counts measurements, not
    // listings of the same node by two sources.
    final Set<String> seenIds = <String>{};
    final List<ProxyNode> nodes = <ProxyNode>[
      for (final ProxyNode n in engine.nodes)
        if (n.isUsableExit && seenIds.add(n.id)) n,
    ];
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
        _probeCoverage = (
          nodes.where((ProxyNode n) => delays.containsKey(n.id)).length,
          nodes.length,
        );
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
        _probeCoverage = (_probeOverlay.length, nodes.length);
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
    // Counter-reset samples can carry a hugely negative diff;
    // a negative rate is not a measurement, it reads as 0.
    final int bps = bytesPerSecond < 0 ? 0 : bytesPerSecond;
    if (bps < 1024) return '$bps B/s';
    // KB/s only below 100 KB/s: "326.5 KB/s" wrapped in the
    // half-width rate column, "0.31 MB/s" does not.
    if (bps < 100 * 1024) {
      return '${(bps / 1024).toStringAsFixed(1)} KB/s';
    }
    if (bps < 1024 * 1024 * 1024) {
      return '${(bps / 1024 / 1024).toStringAsFixed(2)} MB/s';
    }
    return '${(bps / 1024 / 1024 / 1024).toStringAsFixed(2)} GB/s';
  }
}

/// 双圆环折叠样式的单环：弧长 = [share]（占本次会话总流量
/// 的真实占比，0..1），其余为轨道色。
class _TrafficRingPainter extends CustomPainter {
  const _TrafficRingPainter({
    required this.share,
    required this.color,
    required this.trackColor,
  });

  final double share;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double stroke = size.shortestSide * 0.11;
    final Rect rect = Rect.fromLTWH(
      stroke / 2,
      stroke / 2,
      size.width - stroke,
      size.height - stroke,
    );
    final Paint track = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawArc(rect, 0, math.pi * 2, false, track);
    final double clamped = share.clamp(0, 1).toDouble();
    if (clamped <= 0) return;
    final Paint arc = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, -math.pi / 2, math.pi * 2 * clamped, false, arc);
  }

  @override
  bool shouldRepaint(covariant _TrafficRingPainter oldDelegate) =>
      oldDelegate.share != share ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor;
}

/// 流量详细抽屉. Ranges: 0 = 本次会话， 1/7/30/90 = per-day
/// buckets ending today. Totals, daily average and bars all
/// derive from the same real buckets; lifetime 累计 comes from
/// the persisted totals. No subscription-quota claims: this is
/// kernel-global traffic, not airport usage.
class _TrafficDetailSheet extends StatefulWidget {
  const _TrafficDetailSheet({
    required this.engine,
    required this.initialRange,
    required this.formatBytes,
  });

  final EngineController engine;
  final int initialRange;
  final String Function(int) formatBytes;

  @override
  State<_TrafficDetailSheet> createState() => _TrafficDetailSheetState();
}

class _TrafficDetailSheetState extends State<_TrafficDetailSheet> {
  late int _range = widget.initialRange;

  @override
  Widget build(BuildContext context) {
    final InsightsSnapshot snap = widget.engine.insights;
    final List<DailyTraffic> days = _range == 0
        ? const <DailyTraffic>[]
        : widget.engine.dailyTrafficLastDays(_range);
    final int down = _range == 0
        ? snap.sessionDownlinkBytes
        : days.fold<int>(0, (int s, DailyTraffic d) => s + d.downlinkBytes);
    final int up = _range == 0
        ? snap.sessionUplinkBytes
        : days.fold<int>(0, (int s, DailyTraffic d) => s + d.uplinkBytes);
    final int total = down + up;
    final int maxDay = days.fold<int>(
        0, (int m, DailyTraffic d) => d.totalBytes > m ? d.totalBytes : m);
    final List<(int, String)> ranges = <(int, String)>[
      (0, context.pick('本次', 'Session')),
      (1, context.pick('今日', 'Today')),
      (7, context.pick('近7天', '7 days')),
      (30, context.pick('近30天', '30 days')),
      (90, context.pick('近90天', '90 days')),
    ];
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg, AppSpacing.md, AppSpacing.lg, AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const _SheetHandle(),
              const SizedBox(height: AppSpacing.md),
              Text(
                context.pick('流量详细', 'Traffic detail'),
                style: AppText.of(context).sectionTitle(),
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  for (final (int value, String label) in ranges)
                    ChoiceChip(
                      key: ValueKey<String>('traffic-detail-range-$value'),
                      label: Text(label),
                      selected: _range == value,
                      onSelected: (_) => setState(() => _range = value),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                widget.formatBytes(total),
                key: const ValueKey<String>('traffic-detail-total'),
                style: AppText.of(context).numeric(size: 30),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '↓ ${widget.formatBytes(down)} · ↑ ${widget.formatBytes(up)}'
                '${_range > 1 ? context.pick(' · 日均 ${widget.formatBytes(total ~/ _range)}', ' · daily avg ${widget.formatBytes(total ~/ _range)}') : ''}',
                style: AppText.of(context).caption(),
              ),
              if (_range > 0) ...<Widget>[
                const SizedBox(height: AppSpacing.lg),
                SizedBox(
                  height: 88,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      for (final DailyTraffic day in days)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 1),
                            child: Container(
                              height: maxDay == 0
                                  ? 3
                                  : 3 + 85 * day.totalBytes / maxDay,
                              decoration: BoxDecoration(
                                color: day == days.last
                                    ? context.palette.primarySolid
                                    : context.palette.primarySolid
                                        .withValues(alpha: 0.35),
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Text(days.first.day.substring(5),
                        style: AppText.of(context).caption()),
                    Text(
                      context.pick(
                          '今天 ${widget.formatBytes(days.last.totalBytes)}',
                          'Today ${widget.formatBytes(days.last.totalBytes)}'),
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              Divider(height: 1, color: context.palette.border),
              const SizedBox(height: AppSpacing.md),
              Text(
                context.pick(
                  '累计流量 ${widget.formatBytes(snap.totalDownlinkBytes + snap.totalUplinkBytes)}'
                      '（↓ ${widget.formatBytes(snap.totalDownlinkBytes)} · '
                      '↑ ${widget.formatBytes(snap.totalUplinkBytes)}）',
                  'Lifetime ${widget.formatBytes(snap.totalDownlinkBytes + snap.totalUplinkBytes)}'
                      ' (↓ ${widget.formatBytes(snap.totalDownlinkBytes)} · '
                      '↑ ${widget.formatBytes(snap.totalUplinkBytes)})',
                ),
                style: AppText.of(context).body(),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                context.pick(
                  '内核全局流量口径，不是订阅用量；按日数据保留 90 天。',
                  'Kernel-global traffic, not subscription usage; daily data kept 90 days.',
                ),
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
      ),
    );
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
