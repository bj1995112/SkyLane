import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/node_probe.dart';
import '../../data/node_view.dart' show protocolLabelOf;
import '../../data/share_link.dart';
import '../../platform/kernel_channel.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/qr_share.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 首页 — 连接开关、模式分段、实时流量、本次会话、当前出口与快捷入口。
///
/// Everything shown is wired to real state: connection/mode go through
/// [EngineController] (mode = the built-in direct / recommended /
/// global presets, hot-reloaded while running), traffic and session
/// numbers come from kernel traffic events, and the quick actions run
/// real TCP latency probes / a real HTTPS IP lookup. Where the kernel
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

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

/// Home-screen routing mode, mapped onto the engine's preset profiles:
/// 直连 = preset-direct, 规则 = preset-recommended (or any customised
/// profile), 全局 = preset-global.
enum _Mode { direct, rules, global }

class _DashboardPageState extends State<DashboardPage>
    with SingleTickerProviderStateMixin {
  EngineController get engine => widget.engine;
  bool get connected => engine.connected;
  bool get _busy => engine.busy;

  late final AnimationController _pulse;
  Timer? _ticker;

  /// In-flight speed-test results (node id -> ms, null = failed),
  /// overlaid on the shared store until the sweep lands and is
  /// recorded into it. Not a second source of truth: once recorded,
  /// the overlay is cleared and every page reads the same values.
  final Map<String, int?> _probeOverlay = <String, int?>{};
  bool _probing = false;

  /// Latency per node id from the shared persisted store
  /// ([AppController.recordLatencies] / `latencyOf`, written by the
  /// proxy page, this page and kernel urltest reports alike), with
  /// any in-flight sweep overlaid. A present key with a null value
  /// means "measured, failed"; an absent key means 未测速.
  Map<String, int?> get _latencyMs {
    final Map<String, int?> latencies = <String, int?>{};
    for (final ProxyNode node in engine.nodes) {
      final latency = widget.controller.latencyOf(node.id);
      if (latency != null) latencies[node.id] = latency.latencyMs;
    }
    latencies.addAll(_probeOverlay);
    return latencies;
  }

  /// Whether the current-exit stacked card is expanded to show one
  /// route row per exit pool. Collapsed (default) shows only the
  /// current exit row.
  bool _routesExpanded = false;
  String? _lastExitIp;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
    // Session duration ticks once a second while connected; traffic
    // events already rebuild the page for everything else.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && connected) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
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
    _Mode.rules: 'preset-recommended',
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
    return AnimatedBuilder(
      animation: engine,
      builder: (BuildContext context, Widget? child) => ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.page,
          AppSpacing.page,
          AppSpacing.page,
          110,
        ),
        children: <Widget>[
          _topBar(context),
          const SizedBox(height: AppSpacing.lg),
          if (engine.lastError != null && !connected) ...<Widget>[
            _errorBanner(context),
            const SizedBox(height: AppSpacing.cardGap),
          ],
          _powerSection(context),
          const SizedBox(height: AppSpacing.md),
          _modeSegment(context),
          const SizedBox(height: AppSpacing.cardGap),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (constraints.maxWidth >= 760) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(child: _trafficCard(context)),
                    const SizedBox(width: AppSpacing.cardGap),
                    Expanded(child: _sessionCard(context)),
                  ],
                );
              }
              return Column(
                children: <Widget>[
                  _trafficCard(context),
                  const SizedBox(height: AppSpacing.cardGap),
                  _sessionCard(context),
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.cardGap),
          _exitStackCard(context),
          const SizedBox(height: AppSpacing.cardGap),
          _quickActions(context),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Top bar: title + version, status capsule, notification bell
  // ------------------------------------------------------------------
  Widget _topBar(BuildContext context) {
    final int errors = engine.insights.errorCount;
    final String inbound =
        engine.profile.tunEnabled ? 'TUN' : '混合端口 ${engine.profile.mixedPort}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                AppConfig.appName,
                style: AppText.of(
                  context,
                ).pageTitle().copyWith(fontSize: 32, height: 1.15),
              ),
              const SizedBox(height: 2),
              Text(
                '版本 ${AppConfig.versionLabel}'
                '${engine.kernelVersion != null ? ' · 内核 ${engine.kernelVersion}' : ''}',
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                    ? AppColors.success
                    : (_busy
                        ? AppColors.warning
                        : (engine.kernelState == KernelState.error
                            ? AppColors.danger
                            : AppColors.neutral)),
                size: 7,
              ),
              const SizedBox(width: 6),
              Text(
                '$_stateLabel · $inbound',
                style: AppText.of(context).caption(context.palette.textPrimary),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Tooltip(
              message: errors > 0 ? '通知（$errors 条错误）' : '通知',
              child: Material(
                color: context.palette.surface,
                shape: CircleBorder(
                  side: BorderSide(color: context.palette.border),
                ),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => _showNotifications(context),
                  child: const SizedBox(
                    width: 40,
                    height: 40,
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
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.danger,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    errors > 99 ? '99+' : '$errors',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _errorBanner(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.error_outline, size: 18, color: AppColors.danger),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              engine.lastError ?? '',
              style: AppText.of(context).bodySmall(AppColors.danger),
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
          label: connected ? '断开连接' : '连接',
          child: GestureDetector(
            onTap: () => widget.onToggleConnection(),
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (BuildContext context, Widget? child) {
                return SizedBox(
                  width: 216,
                  height: 216,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      CustomPaint(
                        size: const Size(216, 216),
                        painter: _RingPainter(
                          palette: context.palette,
                          active: connected,
                          busy: _busy,
                          pulse: _pulse.value,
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
                                  ? AppColors.success
                                  : (_busy
                                      ? AppColors.warning
                                      : context.palette.textMuted),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _busy
                                  ? (engine.connectStage ?? _stateLabel)
                                  : _stateLabel,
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
                );
              },
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          subtitle,
          style: AppText.of(context).bodySmall(),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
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
    // Leaving the rules profile discards its in-place edits when the
    // preset is reloaded later; the engine keeps a snapshot, but ask
    // first so nobody loses a tuned profile by tapping a segment.
    final bool customProfile =
        !_modePresetIds.values.contains(engine.profile.id);
    if (_mode == _Mode.rules || customProfile) {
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
                minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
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
  // Live traffic card (kernel events)
  // ------------------------------------------------------------------
  Widget _trafficCard(BuildContext context) {
    final TrafficStats? traffic = engine.lastTraffic;
    final List<TrafficPoint> history = engine.trafficHistory;
    return SectionCard(
      title: '实时流量',
      subtitle: connected ? '内核上报的上下行速率' : '未连接 · 无实时数据',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _rateStat(
                  context,
                  icon: Icons.arrow_downward,
                  label: '下载',
                  bps: connected ? (traffic?.downlinkBps ?? 0) : 0,
                  color: AppColors.accent,
                ),
              ),
              Expanded(
                child: _rateStat(
                  context,
                  icon: Icons.arrow_upward,
                  label: '上传',
                  bps: connected ? (traffic?.uplinkBps ?? 0) : 0,
                  color: AppColors.accentMint,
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
                : CustomPaint(
                    painter: _SparklinePainter(
                      points: history,
                      palette: context.palette,
                      dimmed: !connected,
                    ),
                  ),
          ),
          if (history.length >= 2) ...<Widget>[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Text(
                  '近 ${history.length} 个采样点',
                  style: AppText.of(context).caption(),
                ),
                Text('现在', style: AppText.of(context).caption()),
              ],
            ),
          ],
        ],
      ),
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
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(label, style: AppText.of(context).caption()),
              Text(
                _formatRate(bps),
                style: AppText.of(
                  context,
                ).mono(size: 15, weight: FontWeight.w700),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Session card (real accumulated counters)
  // ------------------------------------------------------------------
  Widget _sessionCard(BuildContext context) {
    final InsightsSnapshot snap = engine.insights;
    final int sessionTotal =
        snap.sessionDownlinkBytes + snap.sessionUplinkBytes;
    return SectionCard(
      title: '本次会话',
      subtitle: connected ? '自连接建立起累计' : (snap.hasData ? '上次会话数据' : '尚未连接过'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: _sessionStat(
              context,
              label: '连接时长',
              value: formatDuration(snap.connectedSeconds),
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
              // CommandStatus connectionsIn/Out, reported ~1/s
              // while connected; null = not connected / no
              // sample yet, shown honestly instead of a fake 0.
              value: engine.connectionsIn?.toString() ?? '—',
              detail: engine.connectionsIn == null
                  ? (connected ? '等待上报' : '未连接')
                  : '入 ${engine.connectionsIn} · 出 ${engine.connectionsOut ?? 0}',
            ),
          ),
        ],
      ),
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
        const SizedBox(height: 2),
        Text(
          value,
          style: AppText.of(context).numeric(size: 19),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (detail != null)
          Text(
            detail,
            style: AppText.of(context).caption(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Current exit stacked card + pools
  // ------------------------------------------------------------------
  Widget _exitStackCard(BuildContext context) {
    final ExitNode? node = widget.selectedExit;
    final List<ExitPool> pools = engine.profile.pools;
    final bool expandable = pools.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: AppSpacing.sm),
          child: Row(
            children: <Widget>[
              Text('当前出口', style: AppText.of(context).sectionTitle()),
              if (expandable) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.13),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: AppColors.success.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(
                        Icons.route_outlined,
                        size: 12,
                        color: AppColors.success,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${pools.length} 条路线',
                        style: const TextStyle(
                          color: AppColors.success,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const Spacer(),
              // The exit picker drawer stays one tap away even though
              // tapping the card itself now expands the route list.
              if (node != null)
                TextButton(
                  onPressed: () => _showExitPicker(context),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.accentBlue,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('选择出口'),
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
                  margin: const EdgeInsets.symmetric(horizontal: 18),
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
                  margin: const EdgeInsets.symmetric(horizontal: 9),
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
              padding: const EdgeInsets.only(bottom: 14),
              child: SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (node == null)
                      _emptyExit(context, expandable: expandable)
                    else
                      InkWell(
                        // Tap the card (or its arrow) to expand/collapse
                        // the route list; with no pools there is nothing
                        // to expand, so the tap opens the exit picker.
                        onTap: expandable
                            ? () => setState(
                                  () => _routesExpanded = !_routesExpanded,
                                )
                            : () => _showExitPicker(context),
                        borderRadius: BorderRadius.circular(
                          AppRadius.innerCard,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: AppSpacing.rowHeight,
                          ),
                          child: Row(
                            children: <Widget>[
                              RegionBadge(code: node.regionCode, size: 48),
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
                                            fontSize: 16,
                                          ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${node.protocol} · ${node.regionName}'
                                      '${node.sourceName.isEmpty ? '' : ' · ${node.sourceName}'}',
                                      style: AppText.of(context).bodySmall(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '${node.exitIp}'
                                      '${_latencyLabel(node.id)}',
                                      style: AppText.of(context).mono(
                                        size: 11.5,
                                        color: context.palette.textMuted,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              StatusLabel(
                                color: connected
                                    ? AppColors.success
                                    : AppColors.neutral,
                                label: connected ? '使用中' : '待连接',
                              ),
                              const SizedBox(width: 2),
                              if (expandable)
                                AnimatedRotation(
                                  turns: _routesExpanded ? 0.5 : 0,
                                  duration: const Duration(milliseconds: 200),
                                  child: Icon(
                                    Icons.expand_more,
                                    size: 22,
                                    color: context.palette.textMuted,
                                  ),
                                )
                              else
                                Icon(
                                  Icons.chevron_right,
                                  size: 20,
                                  color: context.palette.textMuted,
                                ),
                            ],
                          ),
                        ),
                      ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeInOut,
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
                                    const Spacer(),
                                    Text(
                                      '点按路线切换该池出口',
                                      style: AppText.of(context).caption(),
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
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  String _latencyLabel(String nodeId) {
    if (!_latencyMs.containsKey(nodeId)) return ' · 未测速';
    final int? ms = _latencyMs[nodeId];
    return ms == null ? ' · 测速超时' : ' · $ms ms';
  }

  Widget _emptyExit(BuildContext context, {required bool expandable}) {
    final Widget row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
      child: Row(
        children: <Widget>[
          Container(
            width: AppSpacing.iconTile,
            height: AppSpacing.iconTile,
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(11),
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
                  '尚未导入节点',
                  style: AppText.of(context)
                      .body(context.palette.textPrimary)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  '到「代理」页添加订阅或手动节点后，这里会显示当前出口。',
                  style: AppText.of(context).bodySmall(),
                ),
              ],
            ),
          ),
          if (expandable)
            AnimatedRotation(
              turns: _routesExpanded ? 0.5 : 0,
              duration: const Duration(milliseconds: 200),
              child: Icon(
                Icons.expand_more,
                size: 22,
                color: context.palette.textMuted,
              ),
            ),
        ],
      ),
    );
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
        SelectorType.failover => '故障转移',
        SelectorType.loadBalance => '负载均衡',
      };

  static Color _selectorColor(SelectorType type) => switch (type) {
        SelectorType.manual => AppColors.neutral,
        SelectorType.auto => AppColors.accentBlue,
        SelectorType.failover => AppColors.warning,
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

  /// One expanded route row per exit pool: indigo bar, blue bold pool
  /// name, selector mode, current node, protocol · member count and a
  /// mono latency (or 未测速) on the right. Tapping opens that pool's
  /// member picker.
  Widget _routeRow(BuildContext context, ExitPool pool) {
    final List<ProxyNode> members = engine.poolMembers(pool);
    final ProxyNode? current = _routeDisplayNode(pool, members);
    final bool isFinal =
        engine.profile.finalPoolId == pool.id && !engine.profile.finalDirect;
    final Color modeColor = _selectorColor(pool.selectorType);

    final String nodeLine;
    if (members.isEmpty) {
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

    final int? ms = current == null ? null : _latencyMs[current.id];
    final bool probed = current != null && _latencyMs.containsKey(current.id);
    final String latencyText = !probed ? '未测速' : (ms == null ? '超时' : '$ms ms');
    final Color latencyColor = !probed
        ? context.palette.textMuted
        : (ms == null ? AppColors.danger : AppColors.latencyColor(ms));

    return InkWell(
      onTap: () => _showPoolMemberPicker(context, pool),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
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
              const SizedBox(width: 10),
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
                                  fontSize: 15,
                                ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: modeColor.withValues(alpha: 0.13),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                          child: Text(
                            _selectorLabel(pool.selectorType),
                            style: TextStyle(
                              color: modeColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (isFinal) ...<Widget>[
                          const SizedBox(width: 6),
                          Text(
                            '默认出口',
                            style: TextStyle(
                              color: AppColors.success,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      nodeLine,
                      style: AppText.of(
                        context,
                      ).bodySmall(context.palette.textPrimary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      protocolLine,
                      style: AppText.of(context).caption(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
          for (final ProxyNode member in members)
            ListTile(
              minTileHeight: AppSpacing.rowHeight,
              contentPadding: EdgeInsets.zero,
              leading: RegionBadge(code: member.region ?? '--', size: 38),
              title: Text(
                member.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${protocolLabelOf(member.protocol)}${_latencyLabel(member.id)}',
              ),
              trailing: manual && member.id == pool.selectedNodeId
                  ? const Icon(
                      Icons.check_circle,
                      color: AppColors.success,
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
          if (manual) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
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
    // onExitSelected also pins pool-proxy (and persists the selected
    // exit), so route through it for that pool to avoid a duplicate
    // hot reload; every other pool writes straight to the engine.
    if (pool.id == 'pool-proxy') {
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

  void _showExitPicker(BuildContext context) {
    _showSheet(
      context,
      title: '选择出口',
      subtitle: '手动固定到默认出口池${connected ? '，连接中将热重载' : ''}',
      children: <Widget>[
        if (widget.exits.isEmpty)
          const _SheetEmpty(
            icon: Icons.public_off_outlined,
            title: '还没有节点',
            detail: '先到「代理」页导入订阅或添加手动节点。',
          )
        else
          for (final ExitNode exit in widget.exits)
            ListTile(
              minTileHeight: AppSpacing.rowHeight,
              contentPadding: EdgeInsets.zero,
              leading: RegionBadge(code: exit.regionCode, size: 38),
              title: Text(
                exit.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${exit.protocol} · ${exit.regionName}${_latencyLabel(exit.id)}',
              ),
              trailing: exit.id == widget.selectedExit?.id
                  ? const Icon(
                      Icons.check_circle,
                      color: AppColors.success,
                      size: 20,
                    )
                  : null,
              onTap: () {
                widget.onExitSelected(exit);
                Navigator.of(context).pop();
                showSkySnackBar(context, '当前出口已切换为 ${exit.name}');
              },
            ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Quick actions (2x2)
  // ------------------------------------------------------------------
  Widget _quickActions(BuildContext context) {
    final ExitNode? node = widget.selectedExit;
    final List<_QuickAction> actions = <_QuickAction>[
      _QuickAction(
        icon: Icons.speed_outlined,
        color: const Color(0xFF2563EB),
        title: '节点测速',
        subtitle: _probing
            ? '测速中…'
            : (widget.exits.isEmpty
                ? '暂无节点'
                : (_latencyMs.isEmpty
                    ? '${widget.exits.length} 个节点 · TCP'
                    : '已测 ${_latencyMs.length} 个节点')),
        onTap: () => _showSpeedTest(context),
      ),
      _QuickAction(
        icon: Icons.travel_explore_outlined,
        color: const Color(0xFF0D9488),
        title: 'IP 检测',
        subtitle: _lastExitIp ?? '查看当前出口 IP',
        onTap: () => _showIpCheck(context),
      ),
      _QuickAction(
        icon: Icons.qr_code_2_outlined,
        color: const Color(0xFF7C3AED),
        title: '分享节点',
        subtitle: node == null ? '先选择节点' : node.name,
        onTap: () => _showShare(context),
      ),
      _QuickAction(
        icon: Icons.receipt_long_outlined,
        color: const Color(0xFFD97706),
        title: '日志',
        subtitle: engine.logs.isEmpty ? '暂无事件' : '${engine.logs.length} 条事件',
        onTap: () => _showLogs(context),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: AppSpacing.sm),
          child: Text('快捷操作', style: AppText.of(context).sectionTitle()),
        ),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: AppSpacing.cardGap,
          crossAxisSpacing: AppSpacing.cardGap,
          childAspectRatio: 2.35,
          children: <Widget>[
            for (final _QuickAction action in actions)
              _quickTile(context, action),
          ],
        ),
      ],
    );
  }

  Widget _quickTile(BuildContext context, _QuickAction action) {
    return Material(
      color: context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.tile),
      child: InkWell(
        onTap: action.onTap,
        borderRadius: BorderRadius.circular(AppRadius.tile),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.tile),
            border: Border.all(color: context.palette.border),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: AppSpacing.iconTile,
                height: AppSpacing.iconTile,
                decoration: BoxDecoration(
                  color: action.color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(action.icon, size: 18, color: action.color),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      action.title,
                      style: AppText.of(context)
                          .body(context.palette.textPrimary)
                          .copyWith(fontWeight: FontWeight.w700),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      action.subtitle,
                      style: AppText.of(context).caption(),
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
                10,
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
                    ).pageTitle().copyWith(fontSize: 21),
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: 2),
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

  void _showNotifications(BuildContext context) {
    // Warn/error + key app events only; routine core info/debug
    // lines live in the log page, not notifications.
    final List<EngineLogEntry> events = engine.notifications.reversed.toList();
    _showSheet(
      context,
      title: '通知',
      subtitle: '连接、规则集与内核的真实事件记录',
      children: <Widget>[
        if (events.isEmpty)
          const _SheetEmpty(
            icon: Icons.notifications_none_outlined,
            title: '暂无通知',
            detail: '连接状态变化、规则集更新与内核消息会出现在这里。',
          )
        else
          for (final EngineLogEntry entry in events.take(50))
            _logRow(context, entry),
      ],
    );
  }

  void _showLogs(BuildContext context) {
    final List<EngineLogEntry> events = engine.logs.reversed.toList();
    _showSheet(
      context,
      title: '日志',
      subtitle: events.isEmpty ? '暂无日志' : '最近 ${events.length} 条（新→旧）',
      children: <Widget>[
        if (events.isEmpty)
          const _SheetEmpty(
            icon: Icons.receipt_long_outlined,
            title: '暂无日志',
            detail: '连接、断开、规则集更新与内核消息会记录在这里。',
          )
        else ...<Widget>[
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: engine.exportLogs()),
                );
                if (context.mounted) {
                  showSkySnackBar(context, '日志已复制');
                }
              },
              icon: const Icon(Icons.copy_outlined, size: 16),
              label: const Text('复制全部'),
            ),
          ),
          for (final EngineLogEntry entry in events.take(100))
            _logRow(context, entry),
        ],
      ],
    );
  }

  Widget _logRow(BuildContext context, EngineLogEntry entry) {
    final bool routine = entry.isRoutineConnectionError;
    final Color color = routine
        ? context.palette.textMuted
        : switch (entry.level) {
            'error' => AppColors.danger,
            'warn' => AppColors.warning,
            _ => AppColors.accentMint,
          };
    String two(int v) => v.toString().padLeft(2, '0');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: StatusDot(color: color, size: 6),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '${two(entry.latestAt.hour)}:${two(entry.latestAt.minute)}:${two(entry.latestAt.second)}',
            style: AppText.of(
              context,
            ).mono(size: 11, color: context.palette.textMuted),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              entry.count > 1
                  ? '${entry.message}（×${entry.count}）'
                  : entry.message,
              style: AppText.of(context).bodySmall(
                entry.level == 'error' && !routine
                    ? AppColors.danger
                    : context.palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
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
        title: '节点测速',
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
                    10,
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
                              '节点测速',
                              style: AppText.of(
                                context,
                              ).pageTitle().copyWith(fontSize: 21),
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
                            label: Text(_probing ? '测速中…' : '重新测速'),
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
                      for (final ExitNode exit in sorted)
                        ListTile(
                          minTileHeight: AppSpacing.rowHeight,
                          contentPadding: EdgeInsets.zero,
                          leading: RegionBadge(code: exit.regionCode, size: 38),
                          title: Text(
                            exit.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${exit.protocol} · ${exit.regionName}',
                          ),
                          trailing: _probeTrailing(context, exit.id),
                          onTap: () {
                            widget.onExitSelected(exit);
                            Navigator.of(context).pop();
                            showSkySnackBar(context, '当前出口已切换为 ${exit.name}');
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
      return Text('超时', style: AppText.of(context).bodySmall(AppColors.danger));
    }
    return Text(
      '$ms ms',
      style: AppText.of(context).mono(
        size: 14,
        color: AppColors.latencyColor(ms),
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
        engine.nodes.where((ProxyNode n) => !n.isInfoNode).toList();
    try {
      if (connected) {
        // Same source as the proxy page while connected: kernel
        // urltest delays, which the engine already records into
        // the shared store.
        final Map<String, int?> delays = await engine.urlTestAll();
        _probeOverlay.addAll(<String, int?>{
          for (final ProxyNode n in nodes)
            if (delays.containsKey(n.id)) n.id: delays[n.id],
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
            _probeOverlay[node.id] = result.latencyMs;
            onProgress();
          }
        }

        await Future.wait<void>(<Future<void>>[
          for (int i = 0; i < 8 && i < nodes.length; i++) worker(),
        ]);
        // Persist into the shared store: the proxy page and the
        // home route rows read the same values from here on.
        widget.controller.recordLatencies(
          Map<String, int?>.of(_probeOverlay),
          source: 'tcp',
        );
        onProgress();
      }
    } finally {
      _probing = false;
      // The shared store now holds these values (urltest recorded
      // by the engine, TCP recorded above); drop the overlay so
      // there is exactly one source of truth.
      _probeOverlay.clear();
      onProgress();
      if (mounted) setState(() {});
    }
  }

  /// Real HTTPS lookup of the current egress IP. With TUN connected
  /// the request leaves through the proxy exit; otherwise it shows
  /// the direct network's IP — the sheet states which.
  void _showIpCheck(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            return _IpCheckSheet(
              connected: connected,
              modeLabel: _modeLabels[_mode]!,
              onResult: (String ip) {
                _lastExitIp = ip;
                if (mounted) setState(() {});
              },
            );
          },
        );
      },
    );
  }

  /// Share the selected node: QR code of its standard protocol
  /// link (qr_flutter) plus the link text for copying, in the
  /// shared share drawer.
  void _showShare(BuildContext context) {
    final ExitNode? exit = widget.selectedExit;
    ProxyNode? node;
    if (exit != null) {
      for (final ProxyNode n in engine.nodes) {
        if (n.id == exit.id) node = n;
      }
    }
    if (node == null) {
      _showSheet(
        context,
        title: '分享节点',
        children: const <Widget>[
          _SheetEmpty(
            icon: Icons.qr_code_2_outlined,
            title: '暂无可分享的节点',
            detail: '先导入节点并选定当前出口，再回来分享。',
          ),
        ],
      );
      return;
    }
    showQrShareSheet(
      context,
      title: '分享节点',
      subtitle: node.name,
      data: shareLinkOf(node),
      copyLabel: '复制节点链接',
      copiedMessage: '节点链接已复制（含凭据，勿公开传播）',
      warning: '对方扫码或在任意客户端粘贴链接即可导入此节点。'
          '链接内含节点凭据，请勿公开传播。',
    );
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
    minimumSize: const Size(0, 50),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.pill),
    ),
    textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
  );
}

class _QuickAction {
  const _QuickAction({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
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
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
      child: Column(
        children: <Widget>[
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: context.palette.surface,
              shape: BoxShape.circle,
              border: Border.all(color: context.palette.border),
            ),
            child: Icon(icon, size: 26, color: context.palette.textMuted),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            title,
            style: AppText.of(context)
                .body(context.palette.textPrimary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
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

/// IP-check sheet: performs a real HTTPS request on open.
class _IpCheckSheet extends StatefulWidget {
  const _IpCheckSheet({
    required this.connected,
    required this.modeLabel,
    required this.onResult,
  });

  final bool connected;
  final String modeLabel;
  final ValueChanged<String> onResult;

  @override
  State<_IpCheckSheet> createState() => _IpCheckSheetState();
}

class _IpCheckSheetState extends State<_IpCheckSheet> {
  bool _loading = true;
  String? _ip;
  String? _source;
  int? _elapsedMs;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    const List<String> endpoints = <String>[
      'https://api.ipify.org?format=json',
      'https://ipinfo.io/json',
    ];
    final Stopwatch watch = Stopwatch()..start();
    Object? lastError;
    for (final String endpoint in endpoints) {
      final HttpClient client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 8);
      try {
        final HttpClientRequest request = await client.getUrl(
          Uri.parse(endpoint),
        );
        request.headers.set(HttpHeaders.userAgentHeader, 'SkyLane');
        final HttpClientResponse response = await request.close().timeout(
              const Duration(seconds: 10),
            );
        final String body = await response.transform(utf8.decoder).join();
        if (response.statusCode != 200) {
          throw HttpException('HTTP ${response.statusCode}');
        }
        final Object? decoded = jsonDecode(body);
        final String? ip = decoded is Map ? decoded['ip']?.toString() : null;
        if (ip == null || ip.isEmpty) {
          throw const FormatException('响应中没有 IP 字段');
        }
        watch.stop();
        if (!mounted) return;
        setState(() {
          _loading = false;
          _ip = ip;
          _source = Uri.parse(endpoint).host;
          _elapsedMs = watch.elapsedMilliseconds;
        });
        widget.onResult(ip);
        return;
      } catch (e) {
        lastError = e;
      } finally {
        client.close(force: true);
      }
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = '检测失败：$lastError';
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.page,
          10,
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
              'IP 检测',
              style: AppText.of(context).pageTitle().copyWith(fontSize: 21),
            ),
            const SizedBox(height: 2),
            Text(
              widget.connected
                  ? '已连接（${widget.modeLabel}模式），请求经当前网络路径发出，'
                      '显示的是实际出口 IP。'
                  : '未连接，显示的是当前直连网络的出口 IP。',
              style: AppText.of(context).bodySmall(),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              _SheetEmpty(
                icon: Icons.cloud_off_outlined,
                title: '没能拿到出口 IP',
                detail: _error!,
              )
            else
              Center(
                child: Column(
                  children: <Widget>[
                    Text(
                      _ip ?? '—',
                      style: AppText.of(
                        context,
                      ).mono(size: 26, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '来源 $_source · 耗时 $_elapsedMs ms',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.lg),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: _blackCapsuleStyle(context),
                onPressed: _loading ? null : _run,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('重新检测'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Concentric rings around the power disc; the outer ring breathes
/// while connected / connecting.
class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.palette,
    required this.active,
    required this.busy,
    required this.pulse,
  });

  final SkyPalette palette;
  final bool active;
  final bool busy;
  final double pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double maxRadius = size.width / 2;
    final double breathe =
        (active || busy) ? (0.5 + 0.5 * math.sin(pulse * 2 * math.pi)) : 0;

    final List<(double, Color, double)> rings = <(double, Color, double)>[
      (
        maxRadius - 2,
        (active ? AppColors.success : palette.borderStrong).withValues(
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
                ? AppColors.warning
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
      final double angle = pulse * 2 * math.pi - math.pi / 2;
      final double r = maxRadius - 18;
      canvas.drawCircle(
        center + Offset(math.cos(angle) * r, math.sin(angle) * r),
        4,
        Paint()..color = busy ? AppColors.warning : palette.primarySolid,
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

/// Download (filled) + upload (line) sparkline from kernel samples.
class _SparklinePainter extends CustomPainter {
  const _SparklinePainter({
    required this.points,
    required this.palette,
    required this.dimmed,
  });

  final List<TrafficPoint> points;
  final SkyPalette palette;
  final bool dimmed;

  @override
  void paint(Canvas canvas, Size size) {
    double maxValue = 0.1;
    for (final TrafficPoint p in points) {
      maxValue = math.max(maxValue, math.max(p.downloadMbps, p.uploadMbps));
    }
    // Baseline grid.
    final Paint grid = Paint()
      ..color = palette.border
      ..strokeWidth = 1;
    for (int i = 0; i <= 2; i++) {
      final double y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    List<Offset> series(double Function(TrafficPoint) pick) {
      return <Offset>[
        for (int i = 0; i < points.length; i++)
          Offset(
            size.width * i / (points.length - 1),
            size.height - (pick(points[i]) / maxValue) * (size.height - 6) - 2,
          ),
      ];
    }

    final double alpha = dimmed ? 0.35 : 1;
    final List<Offset> down = series((TrafficPoint p) => p.downloadMbps);
    final Path downPath = Path()..moveTo(down.first.dx, down.first.dy);
    for (final Offset o in down.skip(1)) {
      downPath.lineTo(o.dx, o.dy);
    }
    final Path fill = Path.from(downPath)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()..color = AppColors.accent.withValues(alpha: 0.16 * alpha),
    );
    canvas.drawPath(
      downPath,
      Paint()
        ..color = AppColors.accent.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );

    final List<Offset> up = series((TrafficPoint p) => p.uploadMbps);
    final Path upPath = Path()..moveTo(up.first.dx, up.first.dy);
    for (final Offset o in up.skip(1)) {
      upPath.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
      upPath,
      Paint()
        ..color = AppColors.accentMint.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.dimmed != dimmed ||
      oldDelegate.palette != palette;
}
