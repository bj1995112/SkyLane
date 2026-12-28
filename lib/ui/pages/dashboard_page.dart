import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../platform/kernel_channel.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/metric_tile.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';
import '../widgets/traffic_chart.dart';

/// 01 首页 — connection state, current exit, health score, realtime
/// traffic, network health, forwarding path and the exit picker.
class DashboardPage extends StatelessWidget {
  const DashboardPage({
    super.key,
    required this.engine,
    required this.exits,
    required this.selectedExit,
    required this.onToggleConnection,
    required this.onExitSelected,
  });

  final EngineController engine;

  /// Real imported nodes as exit views (empty before first import).
  final List<ExitNode> exits;
  final ExitNode? selectedExit;
  final Future<void> Function() onToggleConnection;
  final ValueChanged<ExitNode> onExitSelected;

  bool get connected => engine.connected;
  bool get _busy =>
      engine.kernelState == KernelState.starting ||
      engine.kernelState == KernelState.stopping;

  static const ExitNode _placeholder = ExitNode(
    id: '',
    name: '尚未导入节点',
    regionCode: '--',
    regionName: '导入订阅后开始',
    city: '',
    protocol: '-',
    latencyMs: 0,
    jitterMs: 0,
    lossPercent: 0,
    score: 0,
    loadPercent: 0,
    uptimePercent: 0,
    downloadMbps: 0,
    uploadMbps: 0,
    exitIp: '-',
    sourceName: '',
    tags: <String>[],
  );

  ExitNode get _node => selectedExit ?? _placeholder;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: engine,
      builder: (BuildContext context, Widget? child) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        PageHeader(
          number: '01',
          title: '首页',
          subtitle: '当前连接、出口健康与实时流量一览',
          trailing: StatusLabel(
            color: connected ? AppColors.success : AppColors.neutral,
            label: connected ? '已连接' : '未连接',
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        if (engine.lastError != null && !connected) ...<Widget>[
          _errorBanner(context),
          const SizedBox(height: AppSpacing.md),
        ],
        _connectionCard(context),
        const SizedBox(height: AppSpacing.md),
        ResponsiveGrid(
          minTileWidth: 340,
          maxColumns: 2,
          children: <Widget>[
            _healthScoreCard(context),
            _trafficCard(context),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _networkHealthCard(context),
        const SizedBox(height: AppSpacing.md),
        _forwardingPathCard(context),
        const SizedBox(height: AppSpacing.md),
        _exitPickerCard(context),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Connection card: current exit + master switch
  // ------------------------------------------------------------------
  Widget _connectionCard(BuildContext context) {
    final ExitNode node = _node;
    final Color stateColor =
        connected ? AppColors.success : AppColors.neutral;
    return SectionCard(
      accentColor: stateColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Center(child: _connectionOrb(context, node)),
          const SizedBox(height: AppSpacing.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              RegionBadge(code: node.regionCode, size: 52),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    StatusLabel(
                      color: stateColor,
                      label: connected ? '当前出口 · 已连接' : '当前出口 · 未连接',
                      textColor: context.palette.textSecondary,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      node.name,
                      style: AppText.of(context).numeric(size: 20),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        TagChip(label: node.protocol, mono: true),
                        Text(
                          node.city.isEmpty ? node.regionName : '${node.regionName} · ${node.city}',
                          style: AppText.of(context).bodySmall(),
                        ),
                        Text(
                          '出口 IP ${connected ? node.exitIp : '-'}',
                          style: AppText.of(context).mono(
                            size: 12,
                            color: context.palette.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Column(
                children: <Widget>[
                  Switch(
                    value: connected,
                    // Tapping during 启动中 cancels the attempt.
                    onChanged: (bool value) => onToggleConnection(),
                  ),
                  Text(
                    _busy
                        ? (engine.connectStage ?? '处理中')
                        : (connected ? '连接中' : '已断开'),
                    style: AppText.of(context).caption(
                      connected ? AppColors.success : context.palette.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Divider(height: 1, color: context.palette.border),
          const SizedBox(height: AppSpacing.lg),
          ResponsiveGrid(
            minTileWidth: 150,
            maxColumns: 4,
            children: <Widget>[
              MetricTile(
                label: '延迟',
                value: node.latencyMs > 0 ? '${node.latencyMs}' : '-',
                unit: 'ms',
                detail: node.latencyMs > 0 ? '最近测速' : '尚未测速',
                accentColor: AppColors.latencyColor(node.latencyMs),
                showDot: true,
              ),
              MetricTile(
                label: '下行速率',
                value: ((engine.lastTraffic?.downlinkBps ?? 0) * 8 / 1e6)
                    .toStringAsFixed(1),
                unit: 'Mbps',
                detail: connected ? '内核实时上报' : '未连接',
                accentColor: AppColors.accent,
                icon: Icons.arrow_downward,
              ),
              MetricTile(
                label: '上行速率',
                value: ((engine.lastTraffic?.uplinkBps ?? 0) * 8 / 1e6)
                    .toStringAsFixed(1),
                unit: 'Mbps',
                detail: connected ? '内核实时上报' : '未连接',
                accentColor: AppColors.accentMint,
                icon: Icons.arrow_upward,
              ),
              MetricTile(
                label: '本次流量',
                value: _formatBytes(engine.insights.sessionDownlinkBytes +
                    engine.insights.sessionUplinkBytes),
                unit: '',
                detail: connected
                    ? '已连接 ${formatDuration(engine.insights.connectedSeconds)}'
                    : '累计 ${_formatBytes(engine.insights.totalDownlinkBytes + engine.insights.totalUplinkBytes)}',
                accentColor: AppColors.accentBlue,
                icon: Icons.speed,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 176px connection orb: gradient ring around the current state;
  /// tapping toggles the connection.
  Widget _connectionOrb(BuildContext context, ExitNode node) {
    final SkyPalette palette = context.palette;
    final List<Color> ringColors = connected
        ? <Color>[
            palette.primaryGradientStart,
            palette.primaryGradientMid,
            palette.primaryGradientEnd,
            palette.success,
            palette.primaryGradientStart,
          ]
        : <Color>[
            palette.borderStrong,
            palette.textMuted,
            palette.borderStrong,
          ];
    return GestureDetector(
      onTap: () => onToggleConnection(),
      child: SizedBox(
        width: 176,
        height: 176,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Container(
              width: 176,
              height: 176,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: SweepGradient(colors: ringColors),
              ),
            ),
            Container(
              width: 164,
              height: 164,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // Opaque: palette.surface is translucent in dark mode
                // and would let the ring gradient flood the disc.
                color: Color.alphaBlend(palette.surface, palette.backgroundRaised),
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  connected ? Icons.power_settings_new : Icons.power_off_outlined,
                  size: 30,
                  color: connected ? palette.success : palette.textMuted,
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _busy
                      ? (engine.connectStage ?? '处理中')
                      : (connected
                          ? '已连接'
                          : (engine.kernelState == KernelState.error
                              ? '连接失败'
                              : '未连接')),
                  style: AppText.of(context).numeric(size: 22),
                ),
                const SizedBox(height: 2),
                Text(
                  connected
                      ? (node.latencyMs > 0
                          ? '${node.name} · ${node.latencyMs} ms'
                          : node.name)
                      : (_busy
                          ? '点按取消'
                          : (exits.isEmpty ? '先到代理页导入节点' : '点按连接')),
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Exit health score
  // ------------------------------------------------------------------
  Widget _healthScoreCard(BuildContext context) {
    final ExitNode node = _node;
    final Color color = AppColors.scoreColor(node.score);
    return SectionCard(
      title: '出口健康评分',
      subtitle: '延迟、抖动、丢包与可用率的综合评分',
      accentColor: color,
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 108,
            height: 108,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                SizedBox(
                  width: 108,
                  height: 108,
                  child: CircularProgressIndicator(
                    value: node.score / 100,
                    strokeWidth: 9,
                    backgroundColor: context.palette.surfaceElevated,
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '${node.score}',
                      style: AppText.of(context).numeric(size: 32, color: color),
                    ),
                    Text('/ 100', style: AppText.of(context).caption()),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              children: <Widget>[
                InfoRow(
                  label: '延迟得分',
                  value: node.latencyMs > 0 ? '${node.latencyMs} ms' : '待测速',
                  monoValue: true,
                  valueColor: AppColors.latencyColor(node.latencyMs),
                ),
                InfoRow(
                  label: '抖动',
                  value: node.jitterMs > 0 ? '${node.jitterMs} ms' : '-',
                  monoValue: true,
                ),
                InfoRow(
                  label: '丢包率',
                  value: node.score > 0 ? '${node.lossPercent.toStringAsFixed(1)}%' : '-',
                  monoValue: true,
                  valueColor: AppColors.lossColor(node.lossPercent),
                ),
                InfoRow(
                  label: '可用率',
                  value: node.score > 0 ? '${node.uptimePercent.toStringAsFixed(1)}%' : '-',
                  monoValue: true,
                ),
                InfoRow(label: '评级', value: node.score > 0 ? _scoreGrade(node.score) : '待测速'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _scoreGrade(int score) {
    if (score >= 90) return '优秀';
    if (score >= 75) return '良好';
    if (score >= 55) return '一般';
    return '较差';
  }

  // ------------------------------------------------------------------
  // Realtime traffic
  // ------------------------------------------------------------------
  Widget _trafficCard(BuildContext context) {
    final List<TrafficSample> samples = engine.trafficHistory.isEmpty
        ? List<TrafficSample>.generate(
            12,
            (int i) => TrafficSample(
              label: '$i',
              downloadMbps: 0,
              uploadMbps: 0,
            ),
          )
        : engine.trafficHistory
            .map((TrafficPoint point) => TrafficSample(
                  label: '',
                  downloadMbps: point.downloadMbps,
                  uploadMbps: point.uploadMbps,
                ))
            .toList();
    return SectionCard(
      title: '实时流量',
      subtitle: connected ? '内核上报的上下行吞吐' : '未连接 · 无流量数据',
      accentColor: AppColors.accent,
      child: TrafficChart(samples: samples, dimmed: !connected),
    );
  }

  Widget _errorBanner(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.md),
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

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  // ------------------------------------------------------------------
  // Network health metrics
  // ------------------------------------------------------------------
  Widget _networkHealthCard(BuildContext context) {
    final ExitNode node = _node;
    return SectionCard(
      title: '网络健康度',
      subtitle: '当前出口链路质量（滚动窗口）',
      accentColor: AppColors.accentMint,
      child: ResponsiveGrid(
        minTileWidth: 160,
        maxColumns: 4,
        children: <Widget>[
          MetricTile(
            label: '延迟',
            value: node.latencyMs > 0 ? '${node.latencyMs}' : '-',
            unit: 'ms',
            detail: node.latencyMs > 0 ? '最近测速' : '尚未测速',
            accentColor: AppColors.latencyColor(node.latencyMs),
            icon: Icons.timer_outlined,
          ),
          MetricTile(
            label: '抖动',
            value: node.jitterMs > 0 ? '${node.jitterMs}' : '-',
            unit: 'ms',
            detail: '延迟标准差',
            accentColor: node.jitterMs < 10
                ? AppColors.success
                : AppColors.warning,
            icon: Icons.show_chart,
          ),
          MetricTile(
            label: '丢包',
            value: node.score > 0 ? node.lossPercent.toStringAsFixed(1) : '-',
            unit: '%',
            detail: '近 1000 个探测包',
            accentColor: AppColors.lossColor(node.lossPercent),
            icon: Icons.broken_image_outlined,
          ),
          MetricTile(
            label: '可用率',
            value: node.score > 0 ? node.uptimePercent.toStringAsFixed(1) : '-',
            unit: '%',
            detail: '近 24 小时探测成功率',
            accentColor: AppColors.accentBlue,
            icon: Icons.verified_outlined,
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Forwarding path chain
  // ------------------------------------------------------------------
  Widget _forwardingPathCard(BuildContext context) {
    final ExitNode node = _node;
    final List<_PathStep> steps = <_PathStep>[
      const _PathStep(Icons.phone_android, '本机', '应用流量'),
      const _PathStep(Icons.vpn_lock_outlined, 'TUN 接口', '虚拟网卡接管'),
      const _PathStep(Icons.travel_explore, '域名识别', '嗅探 / Fake-IP'),
      const _PathStep(Icons.alt_route, '路由匹配', '四层策略命中'),
      const _PathStep(Icons.hub_outlined, '出口组', '按用途分组'),
      _PathStep(Icons.public, '当前出口', node.name),
      _PathStep(
        Icons.location_on_outlined,
        '出口 IP',
        connected ? node.exitIp : '未连接',
      ),
    ];
    return SectionCard(
      title: '转发路径',
      subtitle: '一条连接从本机到出口的完整链路',
      accentColor: AppColors.accentViolet,
      trailing: StatusLabel(
        color: connected ? AppColors.success : AppColors.neutral,
        label: connected ? '链路通畅' : '链路未建立',
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (int i = 0; i < steps.length; i++) ...<Widget>[
              _pathNode(context, steps[i], isLast: i == steps.length - 1),
              if (i != steps.length - 1)
                Padding(
                  padding: const EdgeInsets.only(top: 26),
                  child: Icon(
                    Icons.arrow_forward,
                    size: 16,
                    color: connected
                        ? AppColors.accent
                        : context.palette.textMuted,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pathNode(BuildContext context, _PathStep step, {required bool isLast}) {
    final Color color = connected
        ? (isLast ? AppColors.accentMint : AppColors.accent)
        : context.palette.textMuted;
    return SizedBox(
      width: 104,
      child: Column(
        children: <Widget>[
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: color.withValues(alpha: 0.45)),
            ),
            child: Icon(step.icon, size: 24, color: color),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            step.title,
            style: AppText.of(context).bodySmall(context.palette.textPrimary)
                .copyWith(fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 1),
          Text(
            step.detail,
            style: AppText.of(context).caption(),
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Exit picker table (sorted by score)
  // ------------------------------------------------------------------
  Widget _exitPickerCard(BuildContext context) {
    final List<ExitNode> nodes = exits;
    return SectionCard(
      title: '出口选择',
      subtitle: '点击切换当前出口（手动固定到默认出口池）',
      accentColor: AppColors.accentBlue,
      trailing: TagChip(label: '${nodes.length} 个节点', mono: true),
      child: nodes.isEmpty
          ? Text(
              '还没有节点。到「代理」页添加订阅或手动节点后，这里会出现出口列表。',
              style: AppText.of(context).bodySmall(),
            )
          : Column(
        children: <Widget>[
          for (int i = 0; i < nodes.length; i++) ...<Widget>[
            ExitNodeTile(
              node: nodes[i],
              selected: nodes[i].id == selectedExit?.id,
              onTap: () {
                onExitSelected(nodes[i]);
                showSkySnackBar(
                  context,
                  '当前出口已切换为 ${nodes[i].name}',
                );
              },
            ),
            if (i != nodes.length - 1)
              const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ),
    );
  }
}

class _PathStep {
  const _PathStep(this.icon, this.title, this.detail);

  final IconData icon;
  final String title;
  final String detail;
}
