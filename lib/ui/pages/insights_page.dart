import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../widgets/common_widgets.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 洞察 — 流量总览、决策分布、热门目的地、按策略流量与最近连接。
///
/// Honesty rules: lifetime/session totals and the recent-rate bars
/// come from real kernel traffic events; the decision donut counts
/// enabled policies by action (labelled as such, not traffic share).
/// Per-destination, per-policy traffic and per-connection rows need
/// kernel connection stats the channel does not report yet, so those
/// sections show an explicit empty state instead of invented rows.
/// There is also no per-day history store yet, so 7天/30天 cannot
/// chart daily bars — the page says that rather than fabricating.
class InsightsPage extends StatefulWidget {
  const InsightsPage({super.key, required this.engine});

  final EngineController engine;

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

enum _Range { today, week, month }

class _InsightsPageState extends State<InsightsPage> {
  EngineController get engine => widget.engine;
  _Range _range = _Range.today;

  static const Map<_Range, String> _rangeLabels = <_Range, String>{
    _Range.today: '今日',
    _Range.week: '7 天',
    _Range.month: '30 天',
  };

  DateTime get _rangeStart {
    final DateTime now = DateTime.now();
    return switch (_range) {
      _Range.today => DateTime(now.year, now.month, now.day),
      _Range.week => now.subtract(const Duration(days: 7)),
      _Range.month => now.subtract(const Duration(days: 30)),
    };
  }

  List<EngineLogEntry> get _rangeLogs => engine.logs
      .where((EngineLogEntry e) => !e.at.isBefore(_rangeStart))
      .toList();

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
            _header(context),
            const SizedBox(height: AppSpacing.lg),
            SegmentedCapsule(
              options:
                  _Range.values.map((_Range r) => _rangeLabels[r]!).toList(),
              selected: _rangeLabels[_range]!,
              onSelected: (String label) => setState(() {
                _range = _Range.values
                    .firstWhere((_Range r) => _rangeLabels[r] == label);
              }),
            ),
            const SizedBox(height: AppSpacing.cardGap),
            _overviewCard(context, snap),
            const SizedBox(height: AppSpacing.cardGap),
            _decisionCard(context),
            const SizedBox(height: AppSpacing.cardGap),
            _destinationsCard(context),
            const SizedBox(height: AppSpacing.cardGap),
            _byPolicyCard(context),
            const SizedBox(height: AppSpacing.cardGap),
            _recentConnectionsCard(context),
            const SizedBox(height: AppSpacing.cardGap),
            _logsCard(context),
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('洞察', style: AppText.of(context).pageTitle()),
              const SizedBox(height: 2),
              Text(
                '流量、去向与连接记录',
                style: AppText.of(context).bodySmall(),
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
                color: engine.connected ? AppColors.success : AppColors.neutral,
                size: 7,
              ),
              const SizedBox(width: 6),
              Text(
                engine.connected ? '已连接' : '未连接',
                style: AppText.of(context).caption(
                  context.palette.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Traffic overview: real totals + recent-rate bars
  // ------------------------------------------------------------------
  Widget _overviewCard(BuildContext context, InsightsSnapshot snap) {
    final int total = snap.totalDownlinkBytes + snap.totalUplinkBytes;
    final int sessionTotal =
        snap.sessionDownlinkBytes + snap.sessionUplinkBytes;
    final List<EngineLogEntry> rangeLogs = _rangeLogs;
    final int rangeErrors =
        rangeLogs.where((EngineLogEntry e) => e.level == 'error').length;
    return SectionCard(
      title: '流量总览',
      subtitle: snap.hasData ? '累计总量为本机持久化的真实计数' : '连接并产生流量后，这里会显示真实累计',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                _bytes(total),
                style: AppText.of(context).numeric(size: 30),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text('累计总流量', style: AppText.of(context).caption()),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _splitBar(context, snap),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              _legendDot(context, AppColors.accent,
                  '下载 ${_bytes(snap.totalDownlinkBytes)}'),
              const SizedBox(width: AppSpacing.lg),
              _legendDot(context, AppColors.accentMint,
                  '上传 ${_bytes(snap.totalUplinkBytes)}'),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _barChartArea(context),
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: context.palette.border),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: _miniStat(
                  context,
                  label: engine.connected ? '本次会话' : '上次会话',
                  value: _bytes(sessionTotal),
                  detail: '时长 ${formatDuration(snap.connectedSeconds)}',
                ),
              ),
              Expanded(
                child: _miniStat(
                  context,
                  label: '${_rangeLabels[_range]}事件',
                  value: '${rangeLogs.length} 条',
                  detail: '其中错误 $rangeErrors 条',
                ),
              ),
              Expanded(
                child: _miniStat(
                  context,
                  label: '当前方案',
                  value: engine.profile.name,
                  detail: '${engine.nodes.length} 个可用节点',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _splitBar(BuildContext context, InsightsSnapshot snap) {
    final int total = snap.totalDownlinkBytes + snap.totalUplinkBytes;
    final double downRatio = total == 0 ? 0.5 : snap.totalDownlinkBytes / total;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: Row(
        children: <Widget>[
          Expanded(
            flex: math.max(1, (downRatio * 1000).round()),
            child: Container(
              height: 8,
              color:
                  total == 0 ? context.palette.surfaceMuted : AppColors.accent,
            ),
          ),
          Expanded(
            flex: math.max(1, ((1 - downRatio) * 1000).round()),
            child: Container(
              height: 8,
              color: total == 0
                  ? context.palette.surfaceMuted
                  : AppColors.accentMint,
            ),
          ),
        ],
      ),
    );
  }

  Widget _legendDot(BuildContext context, Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: AppText.of(context).caption()),
      ],
    );
  }

  Widget _miniStat(
    BuildContext context, {
    required String label,
    required String value,
    required String detail,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: AppText.of(context).caption()),
        const SizedBox(height: 2),
        Text(
          value,
          style: AppText.of(context).numeric(size: 16),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          detail,
          style: AppText.of(context).caption(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  /// Bars are real recent throughput samples (today only). There is
  /// no per-day history yet, so longer ranges get an honest note.
  Widget _barChartArea(BuildContext context) {
    if (_range != _Range.today) {
      return _chartEmpty(
        context,
        '暂无按日流量历史',
        '当前只保存累计总量与实时采样，${_rangeLabels[_range]}的逐日柱状图'
            '要等按日统计接入后才会出现，不会用模拟数据填充。',
      );
    }
    final List<TrafficPoint> points = engine.trafficHistory
        .where((TrafficPoint p) => !p.at.isBefore(_rangeStart))
        .toList();
    if (points.isEmpty) {
      return _chartEmpty(
        context,
        '今日暂无流量采样',
        engine.connected ? '等待内核上报流量事件…' : '连接后，这里会按采样点画出今日的速率柱状图。',
      );
    }
    final List<TrafficPoint> shown =
        points.length > 24 ? points.sublist(points.length - 24) : points;
    double maxMbps = 0.1;
    for (final TrafficPoint p in shown) {
      maxMbps = math.max(maxMbps, p.downloadMbps + p.uploadMbps);
    }
    String two(int v) => v.toString().padLeft(2, '0');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text('今日速率采样（下载+上传）', style: AppText.of(context).caption()),
            const Spacer(),
            Text('峰值 ${maxMbps.toStringAsFixed(1)} Mbps',
                style: AppText.of(context).caption()),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 110,
          width: double.infinity,
          child: CustomPaint(
            painter: _BarPainter(
              points: shown,
              palette: context.palette,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '${two(shown.first.at.hour)}:${two(shown.first.at.minute)}',
              style: AppText.of(context).caption(),
            ),
            Text('现在', style: AppText.of(context).caption()),
          ],
        ),
      ],
    );
  }

  Widget _chartEmpty(BuildContext context, String title, String detail) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
      ),
      child: Column(
        children: <Widget>[
          Icon(Icons.bar_chart_outlined,
              size: 26, color: context.palette.textMuted),
          const SizedBox(height: AppSpacing.sm),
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

  // ------------------------------------------------------------------
  // Decision distribution (enabled-policy counts by action)
  // ------------------------------------------------------------------
  Widget _decisionCard(BuildContext context) {
    final List<FlowPolicy> enabled =
        engine.profile.policies.where((FlowPolicy p) => p.enabled).toList();
    int countOf(Set<FlowActionType> types) =>
        enabled.where((FlowPolicy p) => types.contains(p.action.type)).length;
    final List<(String, int, Color)> slices = <(String, int, Color)>[
      (
        '走代理',
        countOf(<FlowActionType>{FlowActionType.route}),
        AppColors.accentBlue
      ),
      (
        '直连',
        countOf(<FlowActionType>{FlowActionType.direct}),
        AppColors.accentMint
      ),
      (
        '拦截',
        countOf(<FlowActionType>{
          FlowActionType.reject,
          FlowActionType.block,
        }),
        AppColors.danger
      ),
      ('DNS', countOf(<FlowActionType>{FlowActionType.dns}), AppColors.warning),
    ].where(((String, int, Color) s) => s.$2 > 0).toList();
    final int total =
        slices.fold(0, (int sum, (String, int, Color) s) => sum + s.$2);

    return SectionCard(
      title: '决策分布',
      subtitle: '按启用策略的动作条数统计（非流量占比）',
      child: total == 0
          ? Text(
              '当前方案没有启用的策略。到「策略」页启用或添加策略后，'
              '这里会显示动作分布。逐连接的真实决策占比要等内核连接统计接入。',
              style: AppText.of(context).bodySmall(),
            )
          : Row(
              children: <Widget>[
                SizedBox(
                  width: 128,
                  height: 128,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      CustomPaint(
                        size: const Size(128, 128),
                        painter: _DonutPainter(slices: slices),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text('$total',
                              style: AppText.of(context).numeric(size: 24)),
                          Text('条策略', style: AppText.of(context).caption()),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      for (final (String label, int count, Color color)
                          in slices)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            children: <Widget>[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: color,
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(
                                child: Text(label,
                                    style: AppText.of(context).bodySmall(
                                        context.palette.textPrimary)),
                              ),
                              Text(
                                '$count 条 · ${(count / total * 100).toStringAsFixed(0)}%',
                                style: AppText.of(context).mono(size: 12),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  // ------------------------------------------------------------------
  // Sections that need kernel connection stats (honest empty states)
  // ------------------------------------------------------------------
  Widget _destinationsCard(BuildContext context) {
    return SectionCard(
      title: '热门目的地',
      subtitle: '按流量排序的域名与地区',
      child: _emptyRow(
        context,
        icon: Icons.public_outlined,
        title: '暂无目的地数据',
        detail: '当前内核通道未上报逐连接统计，无法统计热门域名。'
            '接入连接事件后这里会按真实流量排序。',
      ),
    );
  }

  Widget _recentConnectionsCard(BuildContext context) {
    return SectionCard(
      title: '最近连接',
      subtitle: '逐连接的域名、应用与出口',
      child: _emptyRow(
        context,
        icon: Icons.cable_outlined,
        title: '暂无连接明细',
        detail: '内核尚未上报逐连接事件，在此之前不展示模拟连接。'
            '连接与断开的事件记录见下方日志。',
      ),
    );
  }

  Widget _emptyRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
  }) {
    return ConstrainedBox(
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
            child: Icon(icon, size: 18, color: context.palette.textMuted),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: AppText.of(context)
                      .body(context.palette.textPrimary)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(detail, style: AppText.of(context).bodySmall()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Traffic by policy: real policy list, traffic column pending
  // ------------------------------------------------------------------
  Widget _byPolicyCard(BuildContext context) {
    final List<FlowPolicy> policies = engine.profile.policies;
    return SectionCard(
      title: '按策略流量',
      subtitle: '当前方案「${engine.profile.name}」的策略清单',
      child: policies.isEmpty
          ? Text(
              '当前方案没有策略。到「策略」页添加后，这里会逐条列出。',
              style: AppText.of(context).bodySmall(),
            )
          : Column(
              children: <Widget>[
                for (int i = 0; i < policies.length; i++) ...<Widget>[
                  _policyRow(context, policies[i]),
                  if (i != policies.length - 1)
                    Divider(height: 1, color: context.palette.border),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '每条策略的实际流量要等内核逐连接统计接入后显示，'
                  '目前以「—」标注，不做估算。',
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
    );
  }

  Widget _policyRow(BuildContext context, FlowPolicy policy) {
    final (String actionLabel, Color color) = switch (policy.action.type) {
      FlowActionType.route => ('代理', AppColors.accentBlue),
      FlowActionType.direct => ('直连', AppColors.accentMint),
      FlowActionType.reject || FlowActionType.block => ('拦截', AppColors.danger),
      FlowActionType.dns => ('DNS', AppColors.warning),
    };
    final ExitPool? pool = engine.profile.poolById(policy.poolId);
    final String target = policy.action.type == FlowActionType.route
        ? (pool?.name ?? '未绑定出口池')
        : actionLabel;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
      child: Row(
        children: <Widget>[
          Container(
            width: AppSpacing.iconTile,
            height: AppSpacing.iconTile,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              policy.enabled
                  ? Icons.alt_route_outlined
                  : Icons.pause_circle_outline,
              size: 18,
              color: policy.enabled ? color : context.palette.textMuted,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  policy.name,
                  style: AppText.of(context)
                      .bodySmall(
                        policy.enabled
                            ? context.palette.textPrimary
                            : context.palette.textMuted,
                      )
                      .copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${policy.flowClass.name} → $target'
                  '${policy.enabled ? '' : ' · 已停用'}',
                  style: AppText.of(context).caption(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Text(
            '—',
            style: AppText.of(context).mono(
              size: 14,
              color: context.palette.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Logs (filtered by the selected range)
  // ------------------------------------------------------------------
  Widget _logsCard(BuildContext context) {
    final List<EngineLogEntry> logs = _rangeLogs.reversed.toList();
    return SectionCard(
      title: '连接日志',
      subtitle: logs.isEmpty
          ? '${_rangeLabels[_range]}暂无日志'
          : '${_rangeLabels[_range]} · 最近 ${logs.length} 条（新→旧）',
      trailing: logs.isEmpty
          ? null
          : IconButton(
              tooltip: '复制全部日志',
              icon: const Icon(Icons.copy_outlined, size: 18),
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: engine.exportLogs()),
                );
                if (context.mounted) {
                  showSkySnackBar(context, '日志已复制');
                }
              },
            ),
      child: logs.isEmpty
          ? Text(
              '连接、断开、规则集更新与内核消息会记录在这里。',
              style: AppText.of(context).bodySmall(),
            )
          : Column(
              children: <Widget>[
                for (final EngineLogEntry entry in logs.take(50))
                  _logRow(context, entry),
              ],
            ),
    );
  }

  Widget _logRow(BuildContext context, EngineLogEntry entry) {
    final Color color = switch (entry.level) {
      'error' => AppColors.danger,
      'warn' => AppColors.warning,
      _ => AppColors.accentMint,
    };
    String two(int v) => v.toString().padLeft(2, '0');
    final String when = _range == _Range.today
        ? '${two(entry.at.hour)}:${two(entry.at.minute)}:${two(entry.at.second)}'
        : '${entry.at.month}/${entry.at.day} ${two(entry.at.hour)}:${two(entry.at.minute)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: StatusDot(color: color, size: 6),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            when,
            style: AppText.of(context).mono(
              size: 11,
              color: context.palette.textMuted,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              entry.message,
              style: AppText.of(context).bodySmall(
                entry.level == 'error'
                    ? AppColors.danger
                    : context.palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}

/// Stacked download/upload bars for recent throughput samples.
class _BarPainter extends CustomPainter {
  const _BarPainter({required this.points, required this.palette});

  final List<TrafficPoint> points;
  final SkyPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    double maxValue = 0.1;
    for (final TrafficPoint p in points) {
      maxValue = math.max(maxValue, p.downloadMbps + p.uploadMbps);
    }
    final Paint grid = Paint()
      ..color = palette.border
      ..strokeWidth = 1;
    for (int i = 0; i <= 2; i++) {
      final double y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final double slot = size.width / points.length;
    final double barWidth = math.min(18, slot * 0.58);
    for (int i = 0; i < points.length; i++) {
      final TrafficPoint p = points[i];
      final double x = slot * i + (slot - barWidth) / 2;
      final double downH = (p.downloadMbps / maxValue) * (size.height - 4);
      final double upH = (p.uploadMbps / maxValue) * (size.height - 4);
      final RRect downBar = RRect.fromRectAndCorners(
        Rect.fromLTWH(x, size.height - downH, barWidth, downH),
        topLeft: const Radius.circular(3),
        topRight: const Radius.circular(3),
      );
      canvas.drawRRect(downBar, Paint()..color = AppColors.accent);
      if (upH > 0) {
        final RRect upBar = RRect.fromRectAndCorners(
          Rect.fromLTWH(x, size.height - downH - upH, barWidth, upH),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        );
        canvas.drawRRect(upBar, Paint()..color = AppColors.accentMint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BarPainter oldDelegate) =>
      oldDelegate.points != points || oldDelegate.palette != palette;
}

/// Donut chart for the decision distribution.
class _DonutPainter extends CustomPainter {
  const _DonutPainter({required this.slices});

  final List<(String, int, Color)> slices;

  @override
  void paint(Canvas canvas, Size size) {
    final int total =
        slices.fold(0, (int sum, (String, int, Color) s) => sum + s.$2);
    if (total == 0) return;
    final Rect rect = Offset.zero & size;
    const double stroke = 20;
    final Rect arcRect = rect.deflate(stroke / 2 + 2);
    double start = -math.pi / 2;
    for (final (String _, int count, Color color) in slices) {
      final double sweep = count / total * 2 * math.pi;
      canvas.drawArc(
        arcRect,
        start + 0.015,
        math.max(0, sweep - 0.03),
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.butt,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) =>
      oldDelegate.slices != slices;
}
