import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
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
    required this.connected,
    required this.onConnectedChanged,
    required this.selectedExit,
    required this.onExitSelected,
  });

  final bool connected;
  final ValueChanged<bool> onConnectedChanged;
  final ExitNode selectedExit;
  final ValueChanged<ExitNode> onExitSelected;

  @override
  Widget build(BuildContext context) {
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
    final ExitNode node = selectedExit;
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
                      style: AppText.of(context).numeric(size: 28),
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
                          '${node.regionName} · ${node.city}',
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
                    onChanged: onConnectedChanged,
                  ),
                  Text(
                    connected ? '连接中' : '已断开',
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
                value: connected ? '${node.latencyMs}' : '-',
                unit: 'ms',
                detail: '近 5 分钟均值',
                accentColor: AppColors.latencyColor(node.latencyMs),
                showDot: true,
              ),
              MetricTile(
                label: '下行速率',
                value: connected
                    ? MockData.traffic.last.downloadMbps.toStringAsFixed(1)
                    : '0.0',
                unit: 'Mbps',
                detail: '峰值 ${node.downloadMbps.toStringAsFixed(0)} Mbps',
                accentColor: AppColors.accent,
                icon: Icons.arrow_downward,
              ),
              MetricTile(
                label: '上行速率',
                value: connected
                    ? MockData.traffic.last.uploadMbps.toStringAsFixed(1)
                    : '0.0',
                unit: 'Mbps',
                detail: '峰值 ${node.uploadMbps.toStringAsFixed(0)} Mbps',
                accentColor: AppColors.accentMint,
                icon: Icons.arrow_upward,
              ),
              MetricTile(
                label: '节点负载',
                value: '${node.loadPercent}',
                unit: '%',
                detail: '可用率 ${node.uptimePercent.toStringAsFixed(1)}%',
                accentColor: node.loadPercent > 70
                    ? AppColors.warning
                    : AppColors.accentBlue,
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
      onTap: () => onConnectedChanged(!connected),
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
                color: palette.surface,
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
                  connected ? '已连接' : '未连接',
                  style: AppText.of(context).numeric(size: 22),
                ),
                const SizedBox(height: 2),
                Text(
                  connected
                      ? '${node.name} · ${node.latencyMs} ms'
                      : '点按连接',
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
    final ExitNode node = selectedExit;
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
                  value: '${node.latencyMs} ms',
                  monoValue: true,
                  valueColor: AppColors.latencyColor(node.latencyMs),
                ),
                InfoRow(
                  label: '抖动',
                  value: '${node.jitterMs} ms',
                  monoValue: true,
                ),
                InfoRow(
                  label: '丢包率',
                  value: '${node.lossPercent.toStringAsFixed(1)}%',
                  monoValue: true,
                  valueColor: AppColors.lossColor(node.lossPercent),
                ),
                InfoRow(
                  label: '可用率',
                  value: '${node.uptimePercent.toStringAsFixed(1)}%',
                  monoValue: true,
                ),
                InfoRow(label: '评级', value: _scoreGrade(node.score)),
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
    return SectionCard(
      title: '实时流量',
      subtitle: '全部出口的上下行吞吐',
      accentColor: AppColors.accent,
      child: TrafficChart(samples: MockData.traffic, dimmed: !connected),
    );
  }

  // ------------------------------------------------------------------
  // Network health metrics
  // ------------------------------------------------------------------
  Widget _networkHealthCard(BuildContext context) {
    final ExitNode node = selectedExit;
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
            value: '${node.latencyMs}',
            unit: 'ms',
            detail: 'TCP 握手 + TLS',
            accentColor: AppColors.latencyColor(node.latencyMs),
            icon: Icons.timer_outlined,
          ),
          MetricTile(
            label: '抖动',
            value: '${node.jitterMs}',
            unit: 'ms',
            detail: '延迟标准差',
            accentColor: node.jitterMs < 10
                ? AppColors.success
                : AppColors.warning,
            icon: Icons.show_chart,
          ),
          MetricTile(
            label: '丢包',
            value: node.lossPercent.toStringAsFixed(1),
            unit: '%',
            detail: '近 1000 个探测包',
            accentColor: AppColors.lossColor(node.lossPercent),
            icon: Icons.broken_image_outlined,
          ),
          MetricTile(
            label: '可用率',
            value: node.uptimePercent.toStringAsFixed(1),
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
    final ExitNode node = selectedExit;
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
    final List<ExitNode> nodes = MockData.proxyExitsByScore;
    return SectionCard(
      title: '出口选择',
      subtitle: '按健康评分排序，点击切换当前出口',
      accentColor: AppColors.accentBlue,
      trailing: TagChip(label: '${nodes.length} 个节点', mono: true),
      child: Column(
        children: <Widget>[
          for (int i = 0; i < nodes.length; i++) ...<Widget>[
            ExitNodeTile(
              node: nodes[i],
              selected: nodes[i].id == selectedExit.id,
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
