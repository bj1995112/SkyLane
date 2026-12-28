import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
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

enum _Detail { destinations, connections, rules }

class _InsightsPageState extends State<InsightsPage> {
  EngineController get engine => widget.engine;
  _Range _range = _Range.today;
  _Detail _detail = _Detail.destinations;
  DecisionKind? _selectedDecision;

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
            AppSpacing.pageBottom,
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
            // 上部分：可视化（趋势 / 决策环 / 策略条 / 出口环 / 热力）
            _overviewCard(context, snap),
            const SizedBox(height: AppSpacing.cardGap),
            _decisionCard(context),
            const SizedBox(height: AppSpacing.cardGap),
            _byPolicyCard(context),
            const SizedBox(height: AppSpacing.cardGap),
            _exitHeatCard(context),
            const SizedBox(height: AppSpacing.lg),
            // 下部分：明细区（分段切换）
            SegmentedCapsule(
              options: const <String>['目的地', '连接', '规则'],
              selected: switch (_detail) {
                _Detail.destinations => '目的地',
                _Detail.connections => '连接',
                _Detail.rules => '规则',
              },
              onSelected: (String label) => setState(() {
                _detail = switch (label) {
                  '连接' => _Detail.connections,
                  '规则' => _Detail.rules,
                  _ => _Detail.destinations,
                };
              }),
            ),
            const SizedBox(height: AppSpacing.cardGap),
            switch (_detail) {
              _Detail.destinations => _destinationsCard(context),
              _Detail.connections => _recentConnectionsCard(context),
              _Detail.rules => _ruleRankingCard(context),
            },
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
              Text(context.tr('洞察'), style: AppText.of(context).pageTitle()),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                context.tr('流量、去向与连接记录'),
                style: AppText.of(context).bodySmall(),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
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
              const SizedBox(width: AppSpacing.s6),
              Text(
                context.tr(engine.connected ? '已连接' : '未连接'),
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
        const SizedBox(width: AppSpacing.s6),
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
        const SizedBox(height: AppSpacing.xxs),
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
          height: 130,
          width: double.infinity,
          child: CustomPaint(
            painter: _AreaPainter(
              bars: shown
                  .map((TrafficPoint p) => (p.downloadMbps, p.uploadMbps))
                  .toList(),
              palette: context.palette,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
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
          height: 130,
          width: double.infinity,
          child: CustomPaint(
            painter: _AreaPainter(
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
        const SizedBox(height: AppSpacing.xs),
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
      padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.s10, horizontal: AppSpacing.sm),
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
                GestureDetector(
                  onTapDown: (TapDownDetails d) {
                    final Offset c = d.localPosition - const Offset(84, 84);
                    if (c.distance < 34 || c.distance > 84) return;
                    double angle = math.atan2(c.dy, c.dx) + math.pi / 2;
                    if (angle < 0) angle += 2 * math.pi;
                    double acc = 0;
                    for (final DecisionSliceData sl in slices) {
                      if (weightOf(sl) == 0) continue;
                      acc += weightOf(sl) / totalWeight * 2 * math.pi;
                      if (angle <= acc) {
                        setState(() => _selectedDecision =
                            _selectedDecision == sl.kind ? null : sl.kind);
                        break;
                      }
                    }
                  },
                  child: SizedBox(
                    width: 168,
                    height: 168,
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        CustomPaint(
                          size: const Size(168, 168),
                          painter: _DonutPainter(
                            slices: <(String, int, Color)>[
                              for (final DecisionSliceData s in slices)
                                if (weightOf(s) > 0)
                                  (s.label, weightOf(s), colorOf(s.kind)),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 112,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _selectedDecision == null
                                      ? (byBytes
                                          ? _bytes(totalBytes)
                                          : '$totalConnections')
                                      : _bytes(slices
                                          .firstWhere(
                                              (DecisionSliceData x) =>
                                                  x.kind == _selectedDecision,
                                              orElse: () => slices.first)
                                          .bytes),
                                  style: AppText.of(context).numeric(size: 20),
                                  maxLines: 1,
                                ),
                              ),
                              Text(
                                _selectedDecision == null
                                    ? (byBytes ? '会话命中流量' : '条连接')
                                    : slices
                                        .firstWhere(
                                            (DecisionSliceData x) =>
                                                x.kind == _selectedDecision,
                                            orElse: () => slices.first)
                                        .label,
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
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      for (final DecisionSliceData s in slices)
                        GestureDetector(
                          onTap: () => setState(() => _selectedDecision =
                              _selectedDecision == s.kind ? null : s.kind),
                          child: Opacity(
                            opacity: _selectedDecision == null ||
                                    _selectedDecision == s.kind
                                ? 1
                                : 0.4,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppSpacing.s5),
                              child: Row(
                                children: <Widget>[
                                  Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: colorOf(s.kind),
                                      borderRadius:
                                          BorderRadius.circular(AppRadius.tiny),
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  Expanded(
                                    flex: 2,
                                    child: Text(
                                      s.label,
                                      style: AppText.of(context).bodySmall(
                                          context.palette.textPrimary),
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
                  _destinationRow(
                      context,
                      i + 1,
                      shown[i],
                      shown.first,
                      destinations.fold(0,
                          (int a, DestinationTraffic d) => a + d.totalBytes)),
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
    int totalBytes,
  ) {
    final double ratio =
        top.totalBytes == 0 ? 0 : dest.totalBytes / top.totalBytes;
    return InkWell(
      onTap: () => _showDestinationSheet(context, dest),
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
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
                      '${_bytes(dest.totalBytes)}'
                      '${totalBytes > 0 ? ' · ${(dest.totalBytes / totalBytes * 100).toStringAsFixed(0)}%' : ''}',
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
            const SizedBox(height: AppSpacing.s5),
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.s22),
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
                      '事件记录见设置里的日志中心。',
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
    return InkWell(
      onTap: () => _showConnectionSheet(context, conn),
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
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
      ),
    );
  }

  // ------------------------------------------------------------------
  // Connection detail sheet + destination connection list.
  // Fields come from the kernel connection event; source app /
  // process is not reported by libbox, so it is labelled as such
  // instead of guessed.
  // ------------------------------------------------------------------
  void _showConnectionSheet(BuildContext context, ActiveConnection conn) {
    final (String ip, String port) = splitDestination(conn.destination);
    final int seconds =
        DateTime.now().difference(conn.since).inSeconds.clamp(0, 1 << 31);
    String two(int v) => v.toString().padLeft(2, '0');
    final String started = '${conn.since.year}-${two(conn.since.month)}-'
        '${two(conn.since.day)} ${two(conn.since.hour)}:'
        '${two(conn.since.minute)}:${two(conn.since.second)}';
    final List<(String, String)> rows = <(String, String)>[
      ('域名', conn.domain.isEmpty ? '未嗅探到（按 IP 连接）' : conn.domain),
      ('目标 IP', ip.isEmpty ? '未上报' : ip),
      ('端口', port.isEmpty ? '未上报' : port),
      ('协议', conn.network.isEmpty ? '未上报' : conn.network.toUpperCase()),
      (
        '出口',
        conn.outbound.isEmpty
            ? '未知出口'
            : '${conn.outbound}'
                '${conn.outboundType.isEmpty ? '' : '（${conn.outboundType}）'}'
      ),
      ('命中规则', conn.rule.isEmpty ? '未标注（兜底或未上报）' : conn.rule),
      ('下载', _bytes(conn.downlinkBytes)),
      ('上传', _bytes(conn.uplinkBytes)),
      ('合计', _bytes(conn.totalBytes)),
      ('开始时间', started),
      ('持续时长', formatDuration(seconds)),
      ('来源 App', '内核未上报进程信息'),
      ('连接 ID', conn.id.isEmpty ? '未上报' : conn.id),
    ];
    _showSheet(
      context,
      title: '连接详情',
      subtitle: conn.host.isEmpty ? '未知目标' : conn.host,
      children: <Widget>[
        for (final (String label, String value) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 84,
                  child: Text(label, style: AppText.of(context).caption()),
                ),
                Expanded(
                  child: SelectableText(
                    value,
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '活动连接的实时快照，关闭后即移出列表；出口为内核上报的'
          ' outbound 标签（池名或节点名）。',
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.md),
        OutlinedButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(
              text: rows
                  .map(((String, String) r) => '${r.$1}: ${r.$2}')
                  .join('\n'),
            ));
            if (context.mounted) showSkySnackBar(context, '连接详情已复制');
          },
          icon: const Icon(Icons.copy_outlined, size: 18),
          label: const Text('复制详情'),
        ),
      ],
    );
  }

  void _showDestinationSheet(BuildContext context, DestinationTraffic dest) {
    final List<ActiveConnection> conns = engine.activeConnectionList
        .where((ActiveConnection c) => _destinationHost(c) == dest.host)
        .toList()
      ..sort((ActiveConnection a, ActiveConnection b) =>
          b.totalBytes.compareTo(a.totalBytes));
    _showSheet(
      context,
      title: dest.host,
      subtitle: '${conns.length} 条活动连接 · 合计 ${_bytes(dest.totalBytes)}'
          '（↓ ${_bytes(dest.downlinkBytes)} ↑ ${_bytes(dest.uplinkBytes)}）',
      children: <Widget>[
        if (conns.isEmpty)
          Text('这些连接刚刚已关闭。', style: AppText.of(context).bodySmall())
        else
          for (final ActiveConnection conn in conns)
            _connectionRow(context, conn),
        const SizedBox(height: AppSpacing.sm),
        Text('点任意一条查看连接详情。', style: AppText.of(context).caption()),
      ],
    );
  }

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
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: sheetContext.palette.border,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    title,
                    style: AppText.of(sheetContext)
                        .pageTitle()
                        .copyWith(fontSize: AppType.metric),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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

  Widget _emptyRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.s14, horizontal: AppSpacing.sm),
      child: Column(
        children: <Widget>[
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: context.palette.primarySolid.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppRadius.seg),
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
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // 横向条形排行：有命中的按流量降序，行为配色
                // （代理蓝 / 直连绿 / 拦截红）；无命中只汇总一行。
                for (final PolicyTrafficRow row
                    in rows.where((PolicyTrafficRow r) => r.hasHits))
                  _policyBarRow(
                    context,
                    row,
                    rows.where((PolicyTrafficRow r) => r.hasHits).fold(
                        0,
                        (int a, PolicyTrafficRow r) =>
                            a > r.totalBytes ? a : r.totalBytes),
                  ),
                if (rows.any((PolicyTrafficRow r) => !r.hasHits))
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.s6),
                    child: Text(
                      '${rows.where((PolicyTrafficRow r) => !r.hasHits).length} 条策略本次会话无命中'
                      '${rows.any((PolicyTrafficRow r) => r.logHitsOff) ? '（含已关闭记录命中）' : ''}',
                      style: AppText.of(context).caption(),
                    ),
                  ),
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

  Widget _policyBarRow(
      BuildContext context, PolicyTrafficRow row, int maxBytes) {
    final Color color = switch (row.actionType) {
      FlowActionType.route => AppColors.accentBlue,
      FlowActionType.direct => AppColors.accentMint,
      FlowActionType.reject || FlowActionType.block => AppColors.danger,
      FlowActionType.dns => AppColors.warning,
      null => AppColors.neutral,
    };
    final double ratio = maxBytes == 0 ? 0 : row.totalBytes / maxBytes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(AppRadius.tiny)),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(row.title,
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ),
              Text('${_bytes(row.totalBytes)} · ${row.connections} 连接',
                  style: AppText.of(context).mono(size: 12)),
            ],
          ),
          const SizedBox(height: AppSpacing.s5),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              value: ratio.clamp(0.02, 1.0),
              minHeight: 8,
              backgroundColor: context.palette.surfaceMuted,
              color: color,
            ),
          ),
          const SizedBox(height: AppSpacing.s3),
          Text(row.subtitle,
              style: AppText.of(context).caption(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Exit distribution (small donut) + activity heat strip.
  // ------------------------------------------------------------------
  Widget _exitHeatCard(BuildContext context) {
    final List<ExitSliceData> exits = exitSlicesFromHits(engine.outboundHits);
    final int total = exits.fold(0, (int a, ExitSliceData e) => a + e.bytes);
    const List<Color> palette = <Color>[
      AppColors.accentBlue,
      AppColors.accent,
      AppColors.accentMint,
      AppColors.accentViolet,
      AppColors.warning,
      AppColors.neutral,
    ];
    final List<double> heat = _heatValues();
    final double heatMax =
        heat.fold(0.0, (double a, double v) => a > v ? a : v);
    return SectionCard(
      title: '出口分布 · 活跃热力',
      subtitle: '出口为本次会话命中流量 · 热力随上方时间范围',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (total == 0)
            _emptyRow(
              context,
              icon: Icons.donut_small_outlined,
              title: '暂无出口命中',
              detail: engine.connected
                  ? '等待连接事件上报后，这里会按出口画流量占比。'
                  : '连接并产生流量后，这里会按出口画流量占比。',
            )
          else
            Row(
              children: <Widget>[
                SizedBox(
                  width: 104,
                  height: 104,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      CustomPaint(
                        size: const Size(104, 104),
                        painter: _DonutPainter(
                          slices: <(String, int, Color)>[
                            for (int i = 0; i < exits.length; i++)
                              if (exits[i].bytes > 0)
                                (
                                  exits[i].label,
                                  exits[i].bytes,
                                  palette[i % palette.length]
                                ),
                          ],
                        ),
                      ),
                      Text('${exits.length} 个出口',
                          style: AppText.of(context).caption()),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      for (int i = 0; i < exits.length; i++)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.xs),
                          child: Row(
                            children: <Widget>[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: palette[i % palette.length],
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.tiny),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(
                                child: Text(exits[i].label,
                                    style: AppText.of(context)
                                        .bodySmall(context.palette.textPrimary),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                              ),
                              Text(
                                '${_bytes(exits[i].bytes)} · '
                                '${(exits[i].bytes / total * 100).toStringAsFixed(0)}%',
                                style: AppText.of(context).mono(size: 11),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          const SizedBox(height: AppSpacing.md),
          Text(
            _range == _Range.today
                ? '今日活跃热力（按小时采样速率）'
                : '近 ${_range == _Range.week ? 7 : 30} 天活跃热力（按日流量）',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (heatMax == 0)
            Text('暂无采样数据，连接产生流量后这里会亮起来。',
                style: AppText.of(context).bodySmall())
          else
            Row(
              children: <Widget>[
                for (final double v in heat)
                  Expanded(
                    child: Container(
                      height: 22,
                      margin:
                          const EdgeInsets.symmetric(horizontal: AppSpacing.s1),
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(
                            alpha: v == 0 ? 0.08 : 0.15 + 0.85 * v / heatMax),
                        borderRadius: BorderRadius.circular(AppRadius.xxs),
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(_range == _Range.today ? '0 时' : '最早',
                  style: AppText.of(context).caption()),
              Text(_range == _Range.today ? '23 时' : '今天',
                  style: AppText.of(context).caption()),
            ],
          ),
        ],
      ),
    );
  }

  /// Heat values: today = 24 hourly buckets of mean sampled Mbps;
  /// 7/30 天 = per-day total bytes. Real samples only.
  List<double> _heatValues() {
    if (_range != _Range.today) {
      return engine
          .dailyTrafficLastDays(_range == _Range.week ? 7 : 30)
          .map((DailyTraffic d) => d.totalBytes.toDouble())
          .toList();
    }
    final List<double> sums = List<double>.filled(24, 0);
    final List<int> counts = List<int>.filled(24, 0);
    for (final TrafficPoint pt in engine.trafficHistory) {
      if (pt.at.isBefore(_rangeStart)) continue;
      sums[pt.at.hour] += pt.downloadMbps + pt.uploadMbps;
      counts[pt.at.hour]++;
    }
    return <double>[
      for (int h = 0; h < 24; h++) counts[h] == 0 ? 0 : sums[h] / counts[h],
    ];
  }

  // ------------------------------------------------------------------
  // Rule ranking (detail segment): hits aggregated by matched rule.
  // ------------------------------------------------------------------
  Widget _ruleRankingCard(BuildContext context) {
    final List<RuleHitData> rules = ruleRankingFromHits(engine.outboundHits);
    final int maxBytes =
        rules.fold(0, (int a, RuleHitData r) => a > r.bytes ? a : r.bytes);
    return SectionCard(
      title: '命中规则排行',
      subtitle: rules.isEmpty
          ? '本次连接会话 · 按命中规则聚合'
          : '本次连接会话 · 共 ${rules.length} 条规则命中（不随时间范围）',
      child: rules.isEmpty
          ? _emptyRow(
              context,
              icon: Icons.rule_outlined,
              title: '暂无规则命中',
              detail: engine.connected
                  ? '等待连接事件上报；命中后这里会按规则排行。'
                  : '连接并产生流量后，这里会按命中规则排行。',
            )
          : Column(
              children: <Widget>[
                for (int i = 0; i < rules.length && i < 12; i++)
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.s6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            SizedBox(
                              width: 22,
                              child: Text('${i + 1}',
                                  style: AppText.of(context).mono(
                                      size: 13,
                                      color: context.palette.textMuted)),
                            ),
                            Expanded(
                              child: Text(rules[i].rule,
                                  style: AppText.of(context)
                                      .bodySmall(context.palette.textPrimary)
                                      .copyWith(fontWeight: FontWeight.w600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ),
                            Text(
                                '${_bytes(rules[i].bytes)} · ${rules[i].connections} 连接',
                                style: AppText.of(context).mono(size: 12)),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.s5),
                        Padding(
                          padding: const EdgeInsets.only(left: AppSpacing.s22),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            child: LinearProgressIndicator(
                              value: maxBytes == 0
                                  ? 0
                                  : (rules[i].bytes / maxBytes)
                                      .clamp(0.02, 1.0),
                              minHeight: 6,
                              backgroundColor: context.palette.surfaceMuted,
                              color: AppColors.accentViolet,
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

  static String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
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

/// One exit (outbound) slice for the small donut.
class ExitSliceData {
  const ExitSliceData(
      {required this.label, required this.bytes, required this.connections});
  final String label;
  final int bytes;
  final int connections;
}

/// Hits aggregated by outbound, busiest first; beyond the top 5 the
/// rest merge into 其他. Empty outbound reads 未知出口.
List<ExitSliceData> exitSlicesFromHits(List<OutboundHits> hits) {
  final Map<String, (int, int)> acc = <String, (int, int)>{};
  for (final OutboundHits h in hits) {
    final String label = h.outbound.isEmpty ? '未知出口' : h.outbound;
    final (int b, int c) = acc[label] ?? (0, 0);
    acc[label] = (b + h.totalBytes, c + h.connections);
  }
  final List<ExitSliceData> sorted = acc.entries
      .map((MapEntry<String, (int, int)> e) => ExitSliceData(
          label: e.key, bytes: e.value.$1, connections: e.value.$2))
      .where((ExitSliceData e) => e.bytes > 0 || e.connections > 0)
      .toList()
    ..sort((ExitSliceData a, ExitSliceData b) => b.bytes.compareTo(a.bytes));
  if (sorted.length <= 5) return sorted;
  final List<ExitSliceData> rest = sorted.sublist(5);
  return <ExitSliceData>[
    ...sorted.take(5),
    ExitSliceData(
      label: '其他 ${rest.length} 个',
      bytes: rest.fold(0, (int a, ExitSliceData e) => a + e.bytes),
      connections: rest.fold(0, (int a, ExitSliceData e) => a + e.connections),
    ),
  ];
}

/// One matched-rule aggregate.
class RuleHitData {
  const RuleHitData(
      {required this.rule, required this.bytes, required this.connections});
  final String rule;
  final int bytes;
  final int connections;
}

/// Hits aggregated by matched rule, busiest first. Hits with no rule
/// reported group under 未标注规则 rather than being dropped.
List<RuleHitData> ruleRankingFromHits(List<OutboundHits> hits) {
  final Map<String, (int, int)> acc = <String, (int, int)>{};
  for (final OutboundHits h in hits) {
    final String rule = h.rule.trim().isEmpty ? '未标注规则' : h.rule.trim();
    final (int b, int c) = acc[rule] ?? (0, 0);
    acc[rule] = (b + h.totalBytes, c + h.connections);
  }
  return acc.entries
      .map((MapEntry<String, (int, int)> e) =>
          RuleHitData(rule: e.key, bytes: e.value.$1, connections: e.value.$2))
      .where((RuleHitData r) => r.bytes > 0 || r.connections > 0)
      .toList()
    ..sort((RuleHitData a, RuleHitData b) {
      final int byBytes = b.bytes.compareTo(a.bytes);
      return byBytes != 0 ? byBytes : b.connections.compareTo(a.connections);
    });
}

/// Stacked download/upload area chart with a peak marker. Each point
/// is a (download, upload) pair in any unit; scaling is relative to
/// the tallest stack. A single point renders as a flat band.
class _AreaPainter extends CustomPainter {
  const _AreaPainter({required this.bars, required this.palette});

  final List<(double, double)> bars;
  final SkyPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;
    double maxValue = 0.1;
    int peakIndex = 0;
    for (int i = 0; i < bars.length; i++) {
      final double total = bars[i].$1 + bars[i].$2;
      if (total > maxValue) {
        maxValue = total;
        peakIndex = i;
      }
    }
    final Paint grid = Paint()
      ..color = palette.border
      ..strokeWidth = 1;
    for (int i = 0; i <= 2; i++) {
      final double y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    double xOf(int i) =>
        bars.length == 1 ? size.width / 2 : size.width * i / (bars.length - 1);
    double yOf(double v) => size.height - (v / maxValue) * (size.height - 14);

    Path areaPath(double Function(int) valueOf, {double base = 0}) {
      final Path path = Path();
      if (bars.length == 1) {
        path.moveTo(0, yOf(valueOf(0)));
        path.lineTo(size.width, yOf(valueOf(0)));
        path.lineTo(size.width, yOf(base));
        path.lineTo(0, yOf(base));
      } else {
        path.moveTo(xOf(0), yOf(valueOf(0)));
        for (int i = 1; i < bars.length; i++) {
          path.lineTo(xOf(i), yOf(valueOf(i)));
        }
        path.lineTo(xOf(bars.length - 1), yOf(base));
        path.lineTo(xOf(0), yOf(base));
      }
      return path..close();
    }

    // Download area (bottom), upload stacked on top of it.
    canvas.drawPath(
      areaPath((int i) => bars[i].$1),
      Paint()..color = AppColors.accent.withValues(alpha: 0.55),
    );
    canvas.drawPath(
      areaPath((int i) => bars[i].$1 + bars[i].$2),
      Paint()..color = AppColors.accentMint.withValues(alpha: 0.35),
    );
    // Total outline.
    final Path line = Path();
    if (bars.length == 1) {
      line.moveTo(0, yOf(bars[0].$1 + bars[0].$2));
      line.lineTo(size.width, yOf(bars[0].$1 + bars[0].$2));
    } else {
      line.moveTo(xOf(0), yOf(bars[0].$1 + bars[0].$2));
      for (int i = 1; i < bars.length; i++) {
        line.lineTo(xOf(i), yOf(bars[i].$1 + bars[i].$2));
      }
    }
    canvas.drawPath(
      line,
      Paint()
        ..color = AppColors.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    // Peak marker.
    final Offset peak =
        Offset(xOf(peakIndex), yOf(bars[peakIndex].$1 + bars[peakIndex].$2));
    canvas.drawCircle(peak, 5, Paint()..color = AppColors.warning);
    canvas.drawCircle(
      peak,
      5,
      Paint()
        ..color = palette.surface
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant _AreaPainter oldDelegate) =>
      oldDelegate.bars != bars || oldDelegate.palette != palette;
}

/// Splits a kernel destination (`host:port` or `[ipv6]:port`) into
/// (host, port); port is '' when absent or not numeric.
(String, String) splitDestination(String destination) {
  final String dest = destination.trim();
  if (dest.isEmpty) return ('', '');
  if (dest.startsWith('[')) {
    final int end = dest.indexOf(']');
    if (end > 0) {
      final String rest = dest.substring(end + 1);
      final String port =
          rest.startsWith(':') && int.tryParse(rest.substring(1)) != null
              ? rest.substring(1)
              : '';
      return (dest.substring(1, end), port);
    }
    return (dest, '');
  }
  final int colon = dest.lastIndexOf(':');
  if (colon > 0 && int.tryParse(dest.substring(colon + 1)) != null) {
    return (dest.substring(0, colon), dest.substring(colon + 1));
  }
  return (dest, '');
}
