import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../widgets/common_widgets.dart';
import '../widgets/metric_tile.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 04 洞察 — real traffic totals and the kernel/engine log stream.
/// Per-connection and per-exit breakdowns need kernel connection
/// stats, which the current kernel channel does not report yet;
/// those sections show an honest empty state instead of mock rows.
class InsightsPage extends StatelessWidget {
  const InsightsPage({super.key, required this.engine});

  final EngineController engine;

  static String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  static String _rate(int bps) => '${(bps * 8 / 1e6).toStringAsFixed(2)} Mbps';

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: engine,
      builder: (BuildContext context, Widget? child) {
        final InsightsSnapshot snap = engine.insights;
        return ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.page,
            AppSpacing.page,
            110,
          ),
          children: <Widget>[
            PageHeader(
              number: '04',
              title: '洞察',
              subtitle: '真实流量累计与连接日志',
              trailing: StatusLabel(
                color: engine.connected ? AppColors.success : AppColors.neutral,
                label: engine.connected ? '已连接' : '未连接',
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            if (!snap.hasData) _emptyCard(context),
            if (snap.hasData) ...<Widget>[
              _totalsCard(context, snap),
              const SizedBox(height: AppSpacing.md),
              _sessionCard(context, snap),
            ],
            const SizedBox(height: AppSpacing.md),
            _connectionsCard(context),
            const SizedBox(height: AppSpacing.md),
            _logsCard(context),
          ],
        );
      },
    );
  }

  Widget _emptyCard(BuildContext context) {
    return SectionCard(
      title: '暂无流量数据',
      subtitle: '连接内核并产生流量后，这里会显示真实累计',
      accentColor: AppColors.neutral,
      child: Text(
        engine.kernelAvailable
            ? '到「首页」点连接按钮开始。统计来自内核上报的流量事件，'
                '不会用模拟数据填充。'
            : '当前构建尚未集成 sing-box 内核，连接会明确报错；'
                '内核合并后流量与日志会自动出现在这里。',
        style: AppText.of(context).bodySmall(),
      ),
    );
  }

  Widget _totalsCard(BuildContext context, InsightsSnapshot snap) {
    return SectionCard(
      title: '累计流量',
      subtitle: '跨会话累计（本机持久化）',
      accentColor: AppColors.accent,
      child: ResponsiveGrid(
        minTileWidth: 150,
        maxColumns: 4,
        children: <Widget>[
          MetricTile(
            label: '累计下行',
            value: _bytes(snap.totalDownlinkBytes),
            unit: '',
            detail: '内核事件累计',
            accentColor: AppColors.accent,
            icon: Icons.arrow_downward,
          ),
          MetricTile(
            label: '累计上行',
            value: _bytes(snap.totalUplinkBytes),
            unit: '',
            detail: '内核事件累计',
            accentColor: AppColors.accentMint,
            icon: Icons.arrow_upward,
          ),
          MetricTile(
            label: '当前下行',
            value: _rate(engine.lastTraffic?.downlinkBps ?? 0),
            unit: '',
            detail: engine.connected ? '实时' : '未连接',
            accentColor: AppColors.accentBlue,
            icon: Icons.speed,
          ),
          MetricTile(
            label: '日志条目',
            value: '${snap.logCount}',
            unit: '条',
            detail: '其中错误 ${snap.errorCount} 条',
            accentColor:
                snap.errorCount > 0 ? AppColors.danger : AppColors.accentViolet,
            icon: Icons.receipt_long_outlined,
          ),
        ],
      ),
    );
  }

  Widget _sessionCard(BuildContext context, InsightsSnapshot snap) {
    return SectionCard(
      title: '本次会话',
      subtitle: engine.connected ? '自连接建立起' : '上次会话',
      accentColor: AppColors.accentMint,
      child: Column(
        children: <Widget>[
          InfoRow(
            label: '连接时长',
            value: formatDuration(snap.connectedSeconds),
            monoValue: true,
          ),
          InfoRow(
            label: '下行',
            value: _bytes(snap.sessionDownlinkBytes),
            monoValue: true,
          ),
          InfoRow(
            label: '上行',
            value: _bytes(snap.sessionUplinkBytes),
            monoValue: true,
          ),
          InfoRow(
            label: '当前方案',
            value: engine.profile.name,
          ),
          InfoRow(
            label: '可用节点',
            value: '${engine.nodes.length} 个',
            monoValue: true,
          ),
        ],
      ),
    );
  }

  Widget _connectionsCard(BuildContext context) {
    return SectionCard(
      title: '连接明细',
      subtitle: '逐连接的域名、应用与出口',
      accentColor: AppColors.accentBlue,
      child: Text(
        '当前内核通道尚未上报逐连接统计（需 libbox CommandServer '
        '连接事件）。接入后这里会按连接列出真实明细；在此之前不展示模拟连接。',
        style: AppText.of(context).bodySmall(),
      ),
    );
  }

  Widget _logsCard(BuildContext context) {
    final List<EngineLogEntry> logs = engine.logs.reversed.toList();
    return SectionCard(
      title: '连接日志',
      subtitle: logs.isEmpty ? '暂无日志' : '最近 ${logs.length} 条（新→旧）',
      accentColor: AppColors.accentViolet,
      child: logs.isEmpty
          ? Text(
              '连接、断开、规则集更新与内核消息会记录在这里。',
              style: AppText.of(context).bodySmall(),
            )
          : Column(
              children: <Widget>[
                for (int i = 0; i < logs.length && i < 50; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: StatusDot(
                            color: logs[i].level == 'error'
                                ? AppColors.danger
                                : logs[i].level == 'warn'
                                    ? AppColors.warning
                                    : AppColors.accentMint,
                            size: 6,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          '${logs[i].at.hour.toString().padLeft(2, '0')}:'
                          '${logs[i].at.minute.toString().padLeft(2, '0')}:'
                          '${logs[i].at.second.toString().padLeft(2, '0')}',
                          style: AppText.of(context).mono(
                            size: 11,
                            color: context.palette.textMuted,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            logs[i].message,
                            style: AppText.of(context).bodySmall(
                              logs[i].level == 'error'
                                  ? AppColors.danger
                                  : context.palette.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}
