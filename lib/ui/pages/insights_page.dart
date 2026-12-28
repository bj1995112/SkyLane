import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../data/daily_traffic.dart';
import '../widgets/common_widgets.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 洞察 — 流量总览、决策分布、热门目的地、按策略流量与最近连接。
///
/// Honesty rules / 口径:
/// * 流量总览随上方时间范围走：今日 = 今日按日桶，7/30 天 =
///   持久化按日桶之和（真实累计增量，零填充；按日统计上线之前
///   的日子读作 0，不倒推）。累计总量只作次级标注。
/// * 决策分布、按策略流量来自内核连接事件的出口命中聚合
///   （[EngineController.outboundHits]），热门目的地与最近连接
///   来自当前活动连接（[EngineController.activeConnectionList]）。
///   两者都是「本次连接会话」口径：内核停止即清空、没有历史
///   持久化，因此不随时间范围变化，卡片上明确标注；无数据时
///   显示空状态，绝不用策略条数冒充流量占比。
/// * 出口命中只能定位到出口（池名 / `<策略>二跳` / direct），
///   多条策略共用同一出口时合并成一行并明示无法拆分，不把
///   共用流量硬摊到单条策略头上。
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

  /// Calendar-aligned range start so the headline total, the daily
  /// chart and the log filter all cover the same days: 今日 = today,
  /// 7 天 = today + previous 6 days, 30 天 = today + previous 29.
  DateTime get _rangeStart {
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    return switch (_range) {
      _Range.today => today,
      _Range.week => today.subtract(const Duration(days: 6)),
      _Range.month => today.subtract(const Duration(days: 29)),
    };
  }

  /// (downlink, uplink) bytes inside the selected range, from the
  /// persisted per-day buckets.
  (int, int) _rangeTotals(InsightsSnapshot snap) {
    if (_range == _Range.today) {
      return (snap.todayDownlinkBytes, snap.todayUplinkBytes);
    }
    final List<DailyTraffic> series =
        engine.dailyTrafficLastDays(_range == _Range.week ? 7 : 30);
    int down = 0;
    int up = 0;
    for (final DailyTraffic d in series) {
      down += d.downlinkBytes;
      up += d.uplinkBytes;
    }
    return (down, up);
  }

  List<EngineLogEntry> get _rangeLogs => engine.logs
      .where((EngineLogEntry e) => !e.latestAt.isBefore(_rangeStart))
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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
                size: 8,
              ),
              const SizedBox(width: 6),
              Text(
                engine.connected ? '已连接' : '未连接',
                style: AppText.of(context)
                    .bodySmall(context.palette.textSecondary)
                    .copyWith(fontWeight: FontWeight.w600),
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
    final (int rangeDown, int rangeUp) = _rangeTotals(snap);
    final int rangeTotal = rangeDown + rangeUp;
    final int lifetimeTotal = snap.totalDownlinkBytes + snap.totalUplinkBytes;
    final int sessionTotal =
        snap.sessionDownlinkBytes + snap.sessionUplinkBytes;
    final List<EngineLogEntry> rangeLogs = _rangeLogs;
    final int rangeErrors = rangeLogs
        .where((EngineLogEntry e) =>
            e.level == 'error' && !e.isRoutineConnectionError)
        .length;
    final String rangeName = switch (_range) {
      _Range.today => '今日流量',
      _Range.week => '近 7 天流量',
      _Range.month => '近 30 天流量',
    };
    return SectionCard(
      title: '流量总览',
      subtitle: snap.hasData ? '总量随上方时间范围 · 按日桶真实累计' : '连接并产生流量后，这里会显示真实累计',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                _bytes(rangeTotal),
                style: AppText.of(context).numeric(size: 30),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(rangeName, style: AppText.of(context).caption()),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _splitBar(context, rangeDown, rangeUp),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              _legendDot(context, AppColors.accent, '下载 ${_bytes(rangeDown)}'),
              const SizedBox(width: AppSpacing.lg),
              _legendDot(
                  context, AppColors.accentMint, '上传 ${_bytes(rangeUp)}'),
              const Spacer(),
              Text(
                '累计 ${_bytes(lifetimeTotal)}',
                style: AppText.of(context).caption(),
              ),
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

  Widget _splitBar(BuildContext context, int downlinkBytes, int uplinkBytes) {
    final int total = downlinkBytes + uplinkBytes;
    final double downRatio = total == 0 ? 0.5 : downlinkBytes / total;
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

  /// Today: real recent throughput samples. 7天/30天: stacked
  /// per-day totals from the persisted daily buckets.
  Widget _barChartArea(BuildContext context) {
    if (_range != _Range.today) {
      return _dailyChartArea(context, _range == _Range.week ? 7 : 30);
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
            Expanded(
              child: Text(
                '今日速率采样 · 今日累计 '
                '${_bytes(engine.insights.todayDownlinkBytes + engine.insights.todayUplinkBytes)}',
                style: AppText.of(context).caption(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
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
              bars: shown
                  .map((TrafficPoint p) => (p.downloadMbps, p.uploadMbps))
                  .toList(),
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

  Widget _dailyChartArea(BuildContext context, int days) {
    final List<DailyTraffic> series = engine.dailyTrafficLastDays(days);
    final int rangeTotal =
        series.fold(0, (int sum, DailyTraffic d) => sum + d.totalBytes);
    if (rangeTotal == 0) {
      return _chartEmpty(
        context,
        '近 $days 天暂无流量记录',
        '连接并产生流量后，这里会按天累计上下行画出柱状图；'
            '按日统计上线之前的流量只计入累计总量，不会倒推填充。',
      );
    }
    int peak = 0;
    for (final DailyTraffic d in series) {
      if (d.totalBytes > peak) peak = d.totalBytes;
    }
    String labelOf(String day) {
      final List<String> parts = day.split('-');
      return '${int.parse(parts[1])}/${int.parse(parts[2])}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '近 $days 天按日流量 · 合计 ${_bytes(rangeTotal)}',
                style: AppText.of(context).caption(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text('峰值 ${_bytes(peak)}', style: AppText.of(context).caption()),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 110,
          width: double.infinity,
          child: CustomPaint(
            painter: _BarPainter(
              bars: series
                  .map((DailyTraffic d) => (
                        d.downlinkBytes.toDouble(),
                        d.uplinkBytes.toDouble(),
                      ))
                  .toList(),
              palette: context.palette,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(labelOf(series.first.day),
                style: AppText.of(context).caption()),
            if (days == 30)
              Text(labelOf(series[series.length ~/ 2].day),
                  style: AppText.of(context).caption()),
            Text('今天', style: AppText.of(context).caption()),
          ],
        ),
      ],
    );
  }

  Widget _chartEmpty(BuildContext context, String title, String detail) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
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
  // Decision distribution: this session's outbound hits, weighted by
  // real bytes (falling back to connection count while bytes are 0).
  // Never policy counts.
  // ------------------------------------------------------------------
  Widget _decisionCard(BuildContext context) {
    final List<DecisionSliceData> slices =
        decisionSlicesFromHits(engine.outboundHits);
    final int totalBytes =
        slices.fold(0, (int sum, DecisionSliceData s) => sum + s.bytes);
    final int totalConnections =
        slices.fold(0, (int sum, DecisionSliceData s) => sum + s.connections);
    final bool byBytes = totalBytes > 0;
    int weightOf(DecisionSliceData s) => byBytes ? s.bytes : s.connections;
    final int totalWeight = byBytes ? totalBytes : totalConnections;
    Color colorOf(DecisionKind kind) => switch (kind) {
          DecisionKind.proxy => AppColors.accentBlue,
          DecisionKind.direct => AppColors.accentMint,
          DecisionKind.block => AppColors.danger,
          DecisionKind.dns => AppColors.warning,
          DecisionKind.unknown => AppColors.neutral,
        };

    return SectionCard(
      title: '决策分布',
      subtitle: totalWeight == 0
          ? '本次连接会话 · 按出口命中统计'
          : '本次连接会话 · 按${byBytes ? '流量' : '连接数'}加权（不随时间范围）',
      child: totalWeight == 0
          ? _emptyRow(
              context,
              icon: Icons.pie_chart_outline,
              title: '暂无命中数据',
              detail: engine.connected
                  ? '内核运行中，等待连接事件上报；产生流量后这里会按真实命中画占比。'
                  : '连接并产生流量后，这里会按出口命中画占比；不会用策略条数冒充。',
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
                        painter: _DonutPainter(
                          slices: <(String, int, Color)>[
                            for (final DecisionSliceData s in slices)
                              if (weightOf(s) > 0)
                                (s.label, weightOf(s), colorOf(s.kind)),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 84,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                byBytes
                                    ? _bytes(totalBytes)
                                    : '$totalConnections',
                                style: AppText.of(context).numeric(size: 20),
                                maxLines: 1,
                              ),
                            ),
                            Text(
                              byBytes ? '会话命中流量' : '条连接',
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
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      for (final DecisionSliceData s in slices)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            children: <Widget>[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: colorOf(s.kind),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  s.label,
                                  style: AppText.of(context)
                                      .bodySmall(context.palette.textPrimary),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  '${_bytes(s.bytes)} · ${s.connections} 连接 · '
                                  '${(weightOf(s) / totalWeight * 100).toStringAsFixed(0)}%',
                                  style: AppText.of(context).mono(size: 11),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.right,
                                ),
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
  // Hot destinations: live connections aggregated by host.
  // ------------------------------------------------------------------
  Widget _destinationsCard(BuildContext context) {
    final List<DestinationTraffic> destinations =
        aggregateDestinations(engine.activeConnectionList);
    final List<DestinationTraffic> shown = destinations.take(8).toList();
    return SectionCard(
      title: '热门目的地',
      subtitle: destinations.isEmpty
          ? '当前活动连接按域名聚合'
          : '当前活动连接按域名聚合 · 共 ${destinations.length} 个目的地'
              '（不随时间范围）',
      child: destinations.isEmpty
          ? _emptyRow(
              context,
              icon: Icons.public_outlined,
              title: engine.connected ? '暂无活动连接' : '暂无目的地数据',
              detail: engine.connected
                  ? '产生连接后，这里会按当前活动连接的真实流量排序。'
                  : '连接后，这里会按当前活动连接的真实流量排序；'
                      '连接关闭后即移出，不保留历史。',
            )
          : Column(
              children: <Widget>[
                for (int i = 0; i < shown.length; i++) ...<Widget>[
                  _destinationRow(context, i + 1, shown[i], shown.first),
                  if (i != shown.length - 1)
                    Divider(height: 1, color: context.palette.border),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '仅统计当前活动连接，连接关闭后即移出；'
                  '历史目的地没有持久化，不随上方时间范围变化。',
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
    );
  }

  Widget _destinationRow(
    BuildContext context,
    int rank,
    DestinationTraffic dest,
    DestinationTraffic top,
  ) {
    final double ratio =
        top.totalBytes == 0 ? 0 : dest.totalBytes / top.totalBytes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              SizedBox(
                width: 22,
                child: Text(
                  '$rank',
                  style: AppText.of(context).mono(
                    size: 13,
                    color: context.palette.textMuted,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      dest.host,
                      style: AppText.of(context)
                          .bodySmall(context.palette.textPrimary)
                          .copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${dest.connections} 条活动连接'
                      '${dest.outbounds.isEmpty ? '' : ' · 经 ${dest.outbounds.join('、')}'}',
                      style: AppText.of(context).caption(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Text(
                    _bytes(dest.totalBytes),
                    style: AppText.of(context).mono(size: 13),
                  ),
                  Text(
                    '↓ ${_bytes(dest.downlinkBytes)}'
                    ' ↑ ${_bytes(dest.uplinkBytes)}',
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 5),
          Padding(
            padding: const EdgeInsets.only(left: 22),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: LinearProgressIndicator(
                value: ratio.clamp(0.0, 1.0),
                minHeight: 4,
                backgroundColor: context.palette.surfaceMuted,
                color: AppColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Recent connections: the live set, newest-started first. Closed
  // connections leave the list (the kernel channel keeps no history).
  // ------------------------------------------------------------------
  Widget _recentConnectionsCard(BuildContext context) {
    final List<ActiveConnection> connections =
        List<ActiveConnection>.of(engine.activeConnectionList)
          ..sort((ActiveConnection a, ActiveConnection b) {
            final int bySince = b.since.compareTo(a.since);
            return bySince != 0
                ? bySince
                : b.totalBytes.compareTo(a.totalBytes);
          });
    final List<ActiveConnection> shown = connections.take(10).toList();
    return SectionCard(
      title: '最近连接',
      subtitle: connections.isEmpty
          ? '当前活动连接（新→旧）'
          : '当前活动连接 · 共 ${connections.length} 条，显示最近开始的 '
              '${shown.length} 条（不随时间范围）',
      child: connections.isEmpty
          ? _emptyRow(
              context,
              icon: Icons.cable_outlined,
              title: engine.connected ? '暂无活动连接' : '暂无连接明细',
              detail: engine.connected
                  ? '产生连接后，这里会逐条显示域名、出口与上下行。'
                  : '连接后这里会逐条显示活动连接；已关闭的连接不保留，'
                      '事件记录见下方日志。',
            )
          : Column(
              children: <Widget>[
                for (int i = 0; i < shown.length; i++) ...<Widget>[
                  _connectionRow(context, shown[i]),
                  if (i != shown.length - 1)
                    Divider(height: 1, color: context.palette.border),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '仅当前活动连接，关闭后即移出；不随上方时间范围变化。',
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
    );
  }

  Widget _connectionRow(BuildContext context, ActiveConnection conn) {
    String two(int v) => v.toString().padLeft(2, '0');
    final String started = '${two(conn.since.hour)}:${two(conn.since.minute)}:'
        '${two(conn.since.second)}';
    final String outbound = conn.outbound.isEmpty ? '未知出口' : conn.outbound;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  conn.host.isEmpty ? '未知目标' : conn.host,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textPrimary)
                      .copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  <String>[
                    if (conn.network.isNotEmpty) conn.network.toUpperCase(),
                    '经 $outbound',
                    if (conn.rule.isNotEmpty) conn.rule,
                    '$started 开始',
                  ].join(' · '),
                  style: AppText.of(context).caption(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Text(
                _bytes(conn.totalBytes),
                style: AppText.of(context).mono(size: 13),
              ),
              Text(
                '↓ ${_bytes(conn.downlinkBytes)}'
                ' ↑ ${_bytes(conn.uplinkBytes)}',
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _emptyRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      child: Column(
        children: <Widget>[
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: context.palette.primarySolid.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, size: 22, color: context.palette.primarySolid),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            title,
            style: AppText.of(context)
                .body(context.palette.textPrimary)
                .copyWith(fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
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
  // Traffic by policy: outbound hits mapped back to policies. Shared
  // outbounds stay one merged row (see policyTrafficRows).
  // ------------------------------------------------------------------
  Widget _byPolicyCard(BuildContext context) {
    final List<OutboundHits> hits = engine.outboundHits;
    final List<PolicyTrafficRow> rows = policyTrafficRows(hits, engine.profile);
    final int totalConnections =
        hits.fold(0, (int sum, OutboundHits h) => sum + h.connections);
    return SectionCard(
      title: '按策略流量',
      subtitle: hits.isEmpty
          ? '当前方案「${engine.profile.name}」· 本次会话暂无命中'
          : '本次连接会话 · $totalConnections 条连接命中'
              '（不随时间范围）',
      child: rows.isEmpty
          ? Text(
              '当前方案没有策略。到「策略」页添加后，这里会逐条列出。',
              style: AppText.of(context).bodySmall(),
            )
          : Column(
              children: <Widget>[
                for (int i = 0; i < rows.length; i++) ...<Widget>[
                  _policyTrafficRow(context, rows[i]),
                  if (i != rows.length - 1)
                    Divider(height: 1, color: context.palette.border),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  hits.isEmpty
                      ? (engine.connected
                          ? '等待连接事件上报；命中后按真实字节与连接数显示，'
                              '不做估算。'
                          : '连接并产生流量后按真实命中显示；'
                              '无数据时以「—」标注，不做估算。')
                      : '命中只能定位到出口：多条策略共用同一出口时合并一行，'
                          '不硬拆到单条策略；关闭「记录命中」的策略不计入。',
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
    );
  }

  Widget _policyTrafficRow(BuildContext context, PolicyTrafficRow row) {
    final Color color = switch (row.actionType) {
      FlowActionType.route => AppColors.accentBlue,
      FlowActionType.direct => AppColors.accentMint,
      FlowActionType.reject || FlowActionType.block => AppColors.danger,
      FlowActionType.dns => AppColors.warning,
      null => AppColors.neutral,
    };
    final IconData icon = switch (row.kind) {
      PolicyTrafficKind.policy => Icons.alt_route_outlined,
      PolicyTrafficKind.shared => Icons.call_split_outlined,
      PolicyTrafficKind.unmatched => Icons.help_outline,
      PolicyTrafficKind.zero => Icons.pause_circle_outline,
    };
    final bool dimmed = row.kind == PolicyTrafficKind.zero;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
      child: Row(
        children: <Widget>[
          Container(
            width: AppSpacing.iconTile,
            height: AppSpacing.iconTile,
            decoration: BoxDecoration(
              color: color.withValues(alpha: dimmed ? 0.07 : 0.13),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              icon,
              size: 18,
              color: dimmed ? context.palette.textMuted : color,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  row.title,
                  style: AppText.of(context)
                      .bodySmall(
                        dimmed
                            ? context.palette.textMuted
                            : context.palette.textPrimary,
                      )
                      .copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  row.subtitle,
                  style: AppText.of(context).caption(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (row.hasHits)
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  _bytes(row.totalBytes),
                  style: AppText.of(context).mono(size: 14),
                ),
                Text(
                  '↓ ${_bytes(row.downlinkBytes)}'
                  ' ↑ ${_bytes(row.uplinkBytes)}'
                  ' · ${row.connections} 连接',
                  style: AppText.of(context).caption(),
                ),
              ],
            )
          else
            Text(
              row.logHitsOff ? '未记录' : '—',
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
    final bool routine = entry.isRoutineConnectionError;
    final Color color = routine
        ? context.palette.textMuted
        : switch (entry.level) {
            'error' => AppColors.danger,
            'warn' => AppColors.warning,
            _ => AppColors.accentMint,
          };
    String two(int v) => v.toString().padLeft(2, '0');
    final DateTime at = entry.latestAt;
    final String when = _range == _Range.today
        ? '${two(at.hour)}:${two(at.minute)}:${two(at.second)}'
        : '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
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

  static String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}

/// Stacked download/upload bars. Each bar is a (download, upload)
/// pair in any unit (Mbps samples for today, bytes for daily
/// totals); scaling is relative to the tallest stack.
class _BarPainter extends CustomPainter {
  const _BarPainter({required this.bars, required this.palette});

  final List<(double, double)> bars;
  final SkyPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;
    double maxValue = 0.1;
    for (final (double down, double up) in bars) {
      maxValue = math.max(maxValue, down + up);
    }
    final Paint grid = Paint()
      ..color = palette.border
      ..strokeWidth = 1;
    for (int i = 0; i <= 2; i++) {
      final double y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final double slot = size.width / bars.length;
    final double barWidth = math.min(18, slot * 0.58);
    for (int i = 0; i < bars.length; i++) {
      final (double down, double up) = bars[i];
      final double x = slot * i + (slot - barWidth) / 2;
      final double downH = (down / maxValue) * (size.height - 4);
      final double upH = (up / maxValue) * (size.height - 4);
      if (downH > 0) {
        final RRect downBar = RRect.fromRectAndCorners(
          Rect.fromLTWH(x, size.height - downH, barWidth, downH),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        );
        canvas.drawRRect(downBar, Paint()..color = AppColors.accent);
      }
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
      oldDelegate.bars != bars || oldDelegate.palette != palette;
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

// --------------------------------------------------------------------
// Aggregation helpers (pure, unit-tested in test/insights_wiring_test.dart)
// --------------------------------------------------------------------

/// One destination host aggregated from live connections.
class DestinationTraffic {
  const DestinationTraffic({
    required this.host,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.outbounds,
  });

  final String host;
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;

  /// Distinct non-empty outbounds carrying this host, busiest first
  /// is not tracked — first-seen order from the (bytes-sorted) input.
  final List<String> outbounds;

  int get totalBytes => uplinkBytes + downlinkBytes;
}

/// Groups live connections by host (sniffed domain, else destination
/// with the port stripped) and sorts by total bytes desc, then
/// connection count desc, then host for stability.
List<DestinationTraffic> aggregateDestinations(
  List<ActiveConnection> connections,
) {
  final Map<String, _DestinationAcc> byHost = <String, _DestinationAcc>{};
  for (final ActiveConnection conn in connections) {
    final String host = _destinationHost(conn);
    final _DestinationAcc acc =
        byHost.putIfAbsent(host, () => _DestinationAcc(host));
    acc.connections++;
    acc.uplinkBytes += conn.uplinkBytes;
    acc.downlinkBytes += conn.downlinkBytes;
    if (conn.outbound.isNotEmpty && !acc.outbounds.contains(conn.outbound)) {
      acc.outbounds.add(conn.outbound);
    }
  }
  final List<DestinationTraffic> result = byHost.values
      .map(
        (_DestinationAcc a) => DestinationTraffic(
          host: a.host,
          connections: a.connections,
          uplinkBytes: a.uplinkBytes,
          downlinkBytes: a.downlinkBytes,
          outbounds: List<String>.unmodifiable(a.outbounds),
        ),
      )
      .toList()
    ..sort((DestinationTraffic a, DestinationTraffic b) {
      final int byBytes = b.totalBytes.compareTo(a.totalBytes);
      if (byBytes != 0) return byBytes;
      final int byCount = b.connections.compareTo(a.connections);
      return byCount != 0 ? byCount : a.host.compareTo(b.host);
    });
  return result;
}

class _DestinationAcc {
  _DestinationAcc(this.host);
  final String host;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  final List<String> outbounds = <String>[];
}

String _destinationHost(ActiveConnection conn) {
  if (conn.domain.isNotEmpty) return conn.domain.toLowerCase();
  final String dest = conn.destination.trim();
  if (dest.isEmpty) return '未知目标';
  if (dest.startsWith('[')) {
    final int end = dest.indexOf(']');
    if (end > 0) return dest.substring(1, end);
    return dest;
  }
  final List<String> parts = dest.split(':');
  if (parts.length == 2 && int.tryParse(parts[1]) != null) {
    return parts[0].toLowerCase();
  }
  return dest.toLowerCase();
}

/// Decision bucket for one outbound's hits.
enum DecisionKind { proxy, direct, block, dns, unknown }

class DecisionSliceData {
  const DecisionSliceData({
    required this.kind,
    required this.label,
    required this.bytes,
    required this.connections,
  });

  final DecisionKind kind;
  final String label;
  final int bytes;
  final int connections;
}

/// Buckets outbound hits into 走代理 / 直连 / 拦截 / DNS / 未知出口 by
/// outbound tag + type. Reject / hijack-dns rules carry no outbound
/// in kernel connection events, so they land in 未知出口 rather than
/// being guessed into 拦截/DNS; those buckets only fill when the
/// kernel actually reports such an outbound.
List<DecisionSliceData> decisionSlicesFromHits(List<OutboundHits> hits) {
  const Map<DecisionKind, String> labels = <DecisionKind, String>{
    DecisionKind.proxy: '走代理',
    DecisionKind.direct: '直连',
    DecisionKind.block: '拦截',
    DecisionKind.dns: 'DNS',
    DecisionKind.unknown: '未知出口',
  };
  final Map<DecisionKind, (int, int)> acc = <DecisionKind, (int, int)>{};
  for (final OutboundHits hit in hits) {
    final DecisionKind kind = _decisionKindOf(hit.outbound, hit.outboundType);
    final (int bytes, int conns) = acc[kind] ?? (0, 0);
    acc[kind] = (bytes + hit.totalBytes, conns + hit.connections);
  }
  return <DecisionSliceData>[
    for (final DecisionKind kind in DecisionKind.values)
      if (acc.containsKey(kind) && (acc[kind]!.$1 > 0 || acc[kind]!.$2 > 0))
        DecisionSliceData(
          kind: kind,
          label: labels[kind]!,
          bytes: acc[kind]!.$1,
          connections: acc[kind]!.$2,
        ),
  ];
}

DecisionKind _decisionKindOf(String outbound, String outboundType) {
  final String type = outboundType.trim().toLowerCase();
  final String tag = outbound.trim();
  if (type == 'direct' || tag == 'direct') return DecisionKind.direct;
  if (type == 'block' || type == 'reject' || tag == 'block') {
    return DecisionKind.block;
  }
  if (type == 'dns' || tag == 'dns') return DecisionKind.dns;
  if (tag.isEmpty || tag == '未知出口') return DecisionKind.unknown;
  return DecisionKind.proxy;
}

/// How a [PolicyTrafficRow] was attributed.
enum PolicyTrafficKind {
  /// Unambiguously one policy's traffic.
  policy,

  /// Several policies (and/or the final fallback) share the outbound;
  /// shown merged because hits cannot be split per policy.
  shared,

  /// Outbound matches no policy/pool in the current profile
  /// (a node tag, or traffic from an older config).
  unmatched,

  /// Policy with no hits this session (or hit recording off).
  zero,
}

class PolicyTrafficRow {
  const PolicyTrafficRow({
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    this.actionType,
    this.logHitsOff = false,
  });

  final PolicyTrafficKind kind;
  final String title;
  final String subtitle;
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;
  final FlowActionType? actionType;

  /// Zero row whose policy opted out of hit recording.
  final bool logHitsOff;

  int get totalBytes => uplinkBytes + downlinkBytes;
  bool get hasHits => kind != PolicyTrafficKind.zero;
}

/// Maps per-outbound hits back to policies of [profile].
///
/// Compiler outbound tags are: pool name for route policies,
/// `<policy>二跳` for a policy's second hop, `direct` for direct
/// policies and the direct fallback. A hit group is attributed to a
/// single policy only when that mapping is unambiguous (second-hop
/// tag, sole policy bound to the pool and pool is not the fallback,
/// sole direct policy and fallback is not direct). Otherwise it
/// becomes one shared row naming every policy that could have
/// produced it. Policies with no attributable hits get a zero row
/// (unless already named in a shared row).
List<PolicyTrafficRow> policyTrafficRows(
  List<OutboundHits> hits,
  RoutingProfile profile,
) {
  // Group hits by outbound first (the engine keys by outbound+rule).
  final Map<String, _HitGroup> groups = <String, _HitGroup>{};
  for (final OutboundHits hit in hits) {
    final _HitGroup g =
        groups.putIfAbsent(hit.outbound, () => _HitGroup(hit.outbound));
    g.connections += hit.connections;
    g.uplinkBytes += hit.uplinkBytes;
    g.downlinkBytes += hit.downlinkBytes;
    if (hit.outboundType.isNotEmpty) g.types.add(hit.outboundType);
    if (hit.rule.isNotEmpty) g.rules.add(hit.rule);
  }

  final List<PolicyTrafficRow> rows = <PolicyTrafficRow>[];
  final Set<String> coveredPolicyIds = <String>{};
  // Merge multiple groups attributed to the same policy.
  final Map<String, _HitGroup> byPolicy = <String, _HitGroup>{};
  final Map<String, FlowPolicy> policyById = <String, FlowPolicy>{
    for (final FlowPolicy p in profile.policies) p.id: p,
  };

  void attribute(FlowPolicy policy, _HitGroup g) {
    coveredPolicyIds.add(policy.id);
    final _HitGroup merged =
        byPolicy.putIfAbsent(policy.id, () => _HitGroup(g.outbound));
    merged.connections += g.connections;
    merged.uplinkBytes += g.uplinkBytes;
    merged.downlinkBytes += g.downlinkBytes;
    merged.outbounds.add(g.outbound);
    merged.rules.addAll(g.rules);
  }

  for (final _HitGroup g in groups.values) {
    final String outbound = g.outbound;
    // Second-hop tag names its policy directly.
    FlowPolicy? secondHop;
    for (final FlowPolicy p in profile.policies) {
      if (outbound == '${p.name}二跳') {
        secondHop = p;
        break;
      }
    }
    if (secondHop != null) {
      attribute(secondHop, g);
      continue;
    }
    if (_decisionKindOf(outbound, g.types.firstOrNull ?? '') ==
        DecisionKind.direct) {
      final List<FlowPolicy> directPolicies = profile.policies
          .where((FlowPolicy p) => p.action.type == FlowActionType.direct)
          .toList();
      if (directPolicies.length == 1 && !profile.finalDirect) {
        attribute(directPolicies.single, g);
      } else {
        coveredPolicyIds.addAll(directPolicies.map((FlowPolicy p) => p.id));
        final List<String> names = <String>[
          for (final FlowPolicy p in directPolicies) p.name,
          if (profile.finalDirect) '兜底直连',
        ];
        rows.add(PolicyTrafficRow(
          kind: names.isEmpty
              ? PolicyTrafficKind.unmatched
              : PolicyTrafficKind.shared,
          title: '直连出口',
          subtitle: names.isEmpty
              ? '当前方案无直连策略（可能为旧配置流量）'
              : '由${names.join('、')}共用，无法拆分到单条策略',
          connections: g.connections,
          uplinkBytes: g.uplinkBytes,
          downlinkBytes: g.downlinkBytes,
          actionType: FlowActionType.direct,
        ));
      }
      continue;
    }
    final ExitPool? pool = _poolForOutbound(profile, outbound);
    if (pool != null) {
      final List<FlowPolicy> bound = profile.policies
          .where((FlowPolicy p) =>
              p.action.type == FlowActionType.route && p.poolId == pool.id)
          .toList();
      final bool isFinal =
          !profile.finalDirect && profile.finalPoolId == pool.id;
      if (bound.length == 1 && !isFinal) {
        attribute(bound.single, g);
      } else {
        coveredPolicyIds.addAll(bound.map((FlowPolicy p) => p.id));
        final List<String> names = <String>[
          for (final FlowPolicy p in bound) p.name,
          if (isFinal) '兜底流量',
        ];
        rows.add(PolicyTrafficRow(
          kind: names.isEmpty
              ? PolicyTrafficKind.unmatched
              : PolicyTrafficKind.shared,
          title: '出口「${pool.name}」',
          subtitle: names.isEmpty
              ? '当前方案无策略绑定此出口（可能为旧配置流量）'
              : '由${names.join('、')}共用，无法拆分到单条策略',
          connections: g.connections,
          uplinkBytes: g.uplinkBytes,
          downlinkBytes: g.downlinkBytes,
          actionType: FlowActionType.route,
        ));
      }
      continue;
    }
    rows.add(PolicyTrafficRow(
      kind: PolicyTrafficKind.unmatched,
      title: outbound.isEmpty ? '未知出口' : '出口「$outbound」',
      subtitle: <String>[
        if (g.types.isNotEmpty) g.types.join('/'),
        if (g.rules.isNotEmpty) g.rules.first,
        '未匹配当前策略（节点出口或旧配置）',
      ].join(' · '),
      connections: g.connections,
      uplinkBytes: g.uplinkBytes,
      downlinkBytes: g.downlinkBytes,
    ));
  }

  byPolicy.forEach((String policyId, _HitGroup g) {
    final FlowPolicy policy = policyById[policyId]!;
    final ExitPool? pool = profile.poolById(policy.poolId);
    final String target = switch (policy.action.type) {
      FlowActionType.route => pool?.name ?? '未绑定出口池',
      FlowActionType.direct => '直连',
      FlowActionType.reject || FlowActionType.block => '拦截',
      FlowActionType.dns => 'DNS',
    };
    rows.add(PolicyTrafficRow(
      kind: PolicyTrafficKind.policy,
      title: policy.name,
      subtitle: '${policy.flowClass.name} → $target'
          '${policy.enabled ? '' : ' · 已停用'}'
          '${g.rules.isEmpty ? '' : ' · ${g.rules.first}'}',
      connections: g.connections,
      uplinkBytes: g.uplinkBytes,
      downlinkBytes: g.downlinkBytes,
      actionType: policy.action.type,
    ));
  });

  rows.sort((PolicyTrafficRow a, PolicyTrafficRow b) {
    final int byBytes = b.totalBytes.compareTo(a.totalBytes);
    if (byBytes != 0) return byBytes;
    final int byCount = b.connections.compareTo(a.connections);
    return byCount != 0 ? byCount : a.title.compareTo(b.title);
  });

  // Zero rows for policies nothing was attributed to, in profile
  // order, after the real-traffic rows.
  for (final FlowPolicy policy in profile.policies) {
    if (coveredPolicyIds.contains(policy.id)) continue;
    final ExitPool? pool = profile.poolById(policy.poolId);
    final String target = switch (policy.action.type) {
      FlowActionType.route => pool?.name ?? '未绑定出口池',
      FlowActionType.direct => '直连',
      FlowActionType.reject || FlowActionType.block => '拦截',
      FlowActionType.dns => 'DNS',
    };
    rows.add(PolicyTrafficRow(
      kind: PolicyTrafficKind.zero,
      title: policy.name,
      subtitle: '${policy.flowClass.name} → $target'
          '${policy.enabled ? '' : ' · 已停用'}'
          '${policy.logHits ? ' · 本次会话无命中' : ' · 已关闭记录命中'}',
      connections: 0,
      uplinkBytes: 0,
      downlinkBytes: 0,
      actionType: policy.action.type,
      logHitsOff: !policy.logHits,
    ));
  }
  return rows;
}

class _HitGroup {
  _HitGroup(this.outbound);
  final String outbound;
  int connections = 0;
  int uplinkBytes = 0;
  int downlinkBytes = 0;
  final Set<String> types = <String>{};
  final Set<String> rules = <String>{};
  final Set<String> outbounds = <String>{};
}

/// Pool whose compiler tag is [outbound]. Tags are pool names,
/// de-duplicated with a ` #2`-style suffix when a node/pool already
/// claimed the name, so a suffixed tag still maps back when exactly
/// one pool matches the stripped name.
ExitPool? _poolForOutbound(RoutingProfile profile, String outbound) {
  for (final ExitPool pool in profile.pools) {
    if (pool.name == outbound) return pool;
  }
  final RegExpMatch? match = RegExp(r'^(.*) #\d+$').firstMatch(outbound);
  if (match == null) return null;
  final List<ExitPool> candidates =
      profile.pools.where((ExitPool p) => p.name == match.group(1)).toList();
  return candidates.length == 1 ? candidates.single : null;
}
