import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/compiler.dart' show policyOutboundTagLabel;
import '../../core/models.dart';
import '../../core/presets.dart' show poolDisplayName;
import '../../data/app_controller.dart';
import '../../data/app_store.dart';
import '../../data/daily_traffic.dart';
import '../widgets/common_widgets.dart';
import '../widgets/log_center.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 洞察 — 三层：结论条（状态·占比·错误）/ 现在谁在走哪条路
/// （按应用·目的地·连接，已关闭并入连接状态筛选）/
/// 去向与流量历史（默认折叠摘要，展开看诊断与图表）。
///
/// Design borrowed from peer clients (FlClash / Clash Verge Rev /
/// singboard): active + closed connections in one place with
/// status counts that drill into the matching list, search +
/// filters + sort on connections, detail showing rule + exit,
/// usage ranked by domain. Charts that repeated the same hit
/// data (decision donut / exit donut / heat strip / standalone
/// rule ranking) are merged into the single routing block.
///
/// Honesty rules / 口径:
/// * 流量历史随卡内时间范围走（按日桶真实累计，零填充，不倒推）。
/// * 现在 / 会话去向是「本次连接会话」口径：目的地为会话累计
///   （连接关闭后仍计入排行）、已关闭保留最近 500 条、命中为
///   出口聚合；内核停止即清空、不落盘（域名敏感），不随时间
///   范围变化，卡上明示。无数据显示空状态，绝不用策略条数
///   冒充流量占比。
/// * 出口命中只能定位到出口（池名 / `<策略>二跳` / direct），
///   多条策略共用同一出口时合并一行明示无法拆分。
class InsightsPage extends StatefulWidget {
  const InsightsPage({
    super.key,
    required this.engine,
    this.controller,
    this.onSimulateDomain,
    this.active = true,
  });

  final EngineController engine;

  /// Subscription quota source for the history card's
  /// near-expiry / near-exhaustion warnings (null in tests that
  /// only exercise engine data).
  final AppController? controller;

  /// Jump to 策略 → 匹配模拟 with this domain prefilled.
  final ValueChanged<String>? onSimulateDomain;

  /// False while another tab is in front (IndexedStack keeps
  /// this page mounted): cards skip their per-notify signature
  /// walks (hits/connections/destinations) until activation.
  final bool active;

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

enum _Range { today, week, month }

enum _Detail { destinations, apps, connections }

enum _ConnStatus { all, live, closed }

enum _ConnSort { traffic, duration, recent }

enum _RoutingView { policy, rule }

class _InsightsPageState extends State<InsightsPage> {
  EngineController get engine => widget.engine;

  /// Connected but the kernel has not reported a traffic/status
  /// frame for this session yet: zeros on this page are
  /// "unknown" (stats subscription not delivering), not "no
  /// traffic", and the copy must say so.
  bool get _awaitingTrafficReport =>
      engine.connected && !engine.insights.trafficReported;
  _Range _range = _Range.today;
  _Detail _detail = _Detail.destinations;
  DecisionKind? _selectedDecision;

  // One shared search across 目的地/按应用/连接: switching tabs
  // keeps the query instead of each tab remembering its own.
  final TextEditingController _connSearch = TextEditingController();
  String _connQuery = '';
  // Paged caps: expanding grows the list one page at a time
  // instead of rendering hundreds of rows in one frame.
  static const int _destPage = 8;
  static const int _connPage = 10;
  static const int _rulesPage = 12;
  int _destCap = _destPage;
  int _appCap = _destPage;
  int _connCap = _connPage;
  int _rulesCap = _rulesPage;
  bool _zeroPoliciesExpanded = false;
  int _closedCap = _connPage;
  DecisionKind? _connDecisionFilter;
  String _connProtocolFilter = '';
  _ConnSort _connSort = _ConnSort.traffic;
  _ConnStatus _connStatus = _ConnStatus.live;
  bool _connFiltersExpanded = false;
  _RoutingView _routingView = _RoutingView.policy;
  // Layer 3 defaults collapsed: routing/history are diagnostics,
  // not the first-screen answer. Quota warnings still surface.
  bool _routingExpanded = false;
  bool _historyExpanded = false;

  /// Frozen display order per list scope. Live data updates values
  /// in place but never re-sorts under the user's finger (a row
  /// jumping between touch-down and tap opens the wrong detail);
  /// new rows append, gone rows drop, and the 重排 button re-sorts
  /// on demand.
  final Map<String, List<String>> _stableOrders = <String, List<String>>{};
  final Set<String> _resortScopes = <String>{};

  /// Tapped chart bar (index into the shown series), scoped to the
  /// range it was tapped in.
  int? _selectedBar;
  _Range? _selectedBarRange;

  @override
  void dispose() {
    _connSearch.dispose();
    super.dispose();
  }

  String _rangeLabel(BuildContext context, _Range r) => switch (r) {
        _Range.today => context.pick('今日', 'Today'),
        _Range.week => context.pick('7 天', '7 days'),
        _Range.month => context.pick('30 天', '30 days'),
      };

  List<T> _stabilize<T>(
    String scope,
    List<T> sorted,
    String Function(T) keyOf,
  ) {
    final Map<String, T> byKey = <String, T>{
      for (final T t in sorted) keyOf(t): t,
    };
    List<String> order = _stableOrders[scope] ?? const <String>[];
    if (_resortScopes.remove(scope)) order = const <String>[];
    final Set<String> kept = <String>{
      for (final String k in order)
        if (byKey.containsKey(k)) k,
    };
    final List<String> next = <String>[
      for (final String k in order)
        if (kept.contains(k)) k,
      for (final T t in sorted)
        if (!kept.contains(keyOf(t))) keyOf(t),
    ];
    _stableOrders[scope] = next;
    return <T>[for (final String k in next) byKey[k]!];
  }

  bool _orderStale<T>(String scope, List<T> sorted, String Function(T) keyOf) {
    final List<String> order = _stableOrders[scope] ?? const <String>[];
    final List<String> keys = sorted.map(keyOf).toList();
    if (order.length != keys.length) return true;
    for (int i = 0; i < keys.length; i++) {
      if (order[i] != keys[i]) return true;
    }
    return false;
  }

  /// Caption + on-demand re-sort for a stabilized list.
  Widget _stableOrderRow(BuildContext context, String scope, bool stale) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            stale
                ? context.pick('顺序已固定 · 排行已变化', 'Order fixed · ranking changed')
                : context.pick('顺序已固定', 'Order fixed'),
            style: AppText.of(context).caption(),
          ),
        ),
        TextButton.icon(
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: () => setState(() => _resortScopes.add(scope)),
          icon: const Icon(Icons.sort, size: 15),
          label: Text(context.pick('重排', 'Re-sort')),
        ),
      ],
    );
  }

  Widget _searchField({
    required TextEditingController controller,
    required String query,
    required String hint,
    required ValueChanged<String> onChanged,
  }) {
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search, size: 19),
        suffixIcon: query.isEmpty
            ? null
            : IconButton(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                tooltip: context.pick('清空搜索', 'Clear search'),
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
      ),
    );
  }

  /// Paged expand row: 显示更多 grows [shown] by one page until
  /// [total] is reached; once past the first page a 收起 action
  /// resets to the first page.
  Widget _expandRow({
    required int shown,
    required int total,
    required int pageSize,
    required VoidCallback onMore,
    required VoidCallback onCollapse,
  }) {
    if (total <= pageSize) return const SizedBox.shrink();
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        if (shown < total)
          TextButton.icon(
            onPressed: onMore,
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            icon: const Icon(Icons.expand_more, size: 16),
            label: Text(context.pick(
              '显示更多（已显示 $shown / $total）',
              'Show more ($shown / $total shown)',
            )),
          ),
        if (shown > pageSize)
          TextButton.icon(
            onPressed: onCollapse,
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            icon: const Icon(Icons.expand_less, size: 16),
            label: Text(context.pick('收起', 'Show less')),
          ),
      ],
    );
  }

  // Cheap change signatures so an engine tick only rebuilds the
  // cards whose data actually moved (see _EngineCard).
  String _overviewSignature() {
    final InsightsSnapshot snap = engine.insights;
    final List<TrafficPoint> history = engine.trafficHistory;
    final TrafficPoint? last = history.isEmpty ? null : history.last;
    int daily = 0;
    for (final DailyTraffic d in engine.dailyTrafficLastDays(30)) {
      daily += d.totalBytes;
    }
    return '$_range|${snap.todayDownlinkBytes}|${snap.todayUplinkBytes}|'
        '${snap.totalDownlinkBytes}|${snap.totalUplinkBytes}|$daily|'
        '${history.length}|${last?.at}|${last?.downloadMbps}|'
        '${engine.connected}|$_selectedBar|$_selectedBarRange|$_historyExpanded';
  }

  String _hitsSignature() {
    int bytes = 0;
    int conns = 0;
    int hash = 0;
    for (final OutboundHits h in engine.outboundHits) {
      bytes += h.totalBytes;
      conns += h.connections;
      hash = Object.hash(hash, h.outbound, h.rule, h.totalBytes);
    }
    return '${engine.outboundHits.length}|$bytes|$conns|$hash|'
        '${identityHashCode(engine.profile)}|${engine.connected}|'
        '$_awaitingTrafficReport|'
        '$_selectedDecision|$_rulesCap|$_zeroPoliciesExpanded|'
        '$_routingView|$_routingExpanded';
  }

  String _connSignature() {
    int bytes = 0;
    int hash = 0;
    for (final ActiveConnection c in engine.activeConnectionList) {
      bytes += c.totalBytes;
      hash = Object.hash(hash, c.id, c.host, c.totalBytes, c.origin.key);
    }
    int destBytes = 0;
    for (final SessionDestination d in engine.sessionDestinations) {
      destBytes += d.totalBytes;
      hash = Object.hash(hash, d.host, d.totalBytes, d.liveConnections);
    }
    int appBytes = 0;
    for (final SessionAppTraffic a in engine.sessionAppTraffic) {
      appBytes += a.totalBytes;
      hash = Object.hash(hash, a.origin.key, a.totalBytes, a.liveConnections);
    }
    return '${engine.activeConnectionList.length}|$bytes|'
        '${engine.sessionDestinations.length}|$destBytes|'
        '${engine.sessionAppTraffic.length}|$appBytes|'
        '${engine.recentClosedConnections.length}|$hash|'
        '${engine.connected}|$_awaitingTrafficReport|$_detail|$_connQuery|'
        '$_destCap|$_appCap|$_connCap|$_closedCap|'
        '$_connDecisionFilter|$_connProtocolFilter|$_connSort|$_connStatus';
  }

  String _statusSignature() {
    final InsightsSnapshot snap = engine.insights;
    final List<OutboundHits> hits = engine.outboundHits;
    int hitBytes = 0;
    int hitConns = 0;
    int hitHash = 0;
    for (final OutboundHits h in hits) {
      hitBytes += h.totalBytes;
      hitConns += h.connections;
      hitHash = Object.hash(hitHash, h.outbound, h.totalBytes);
    }
    return '${engine.connected}|${snap.connectedSeconds ~/ 10}|'
        '${snap.trafficReported}|'
        '${engine.activeConnections}|'
        '${snap.sessionDownlinkBytes + snap.sessionUplinkBytes}|'
        '$hitBytes|$hitConns|$hitHash|'
        '${engine.importantErrorCount}|$_connDecisionFilter|$_detail';
  }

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

  @override
  Widget build(BuildContext context) {
    // Three layers, each listening on its own signature so a
    // traffic tick never repaints the whole page:
    // 1 结论条 2 现在 3 去向/历史（折叠摘要）。
    return ListView(
      // pageBottom clears the 70px floating nav + its 10px gap;
      // the nav itself sits above the safe area, so the bottom
      // inset must be added or the last card slides under it on
      // gesture-bar devices.
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        _header(context),
        const SizedBox(height: AppSpacing.lg),
        _EngineCard(
          engine: engine,
          signature: _statusSignature,
          active: widget.active,
          builder: _statusStrip,
        ),
        const SizedBox(height: AppSpacing.cardGap),
        _EngineCard(
          engine: engine,
          signature: _connSignature,
          active: widget.active,
          builder: _nowCard,
        ),
        const SizedBox(height: AppSpacing.cardGap),
        _EngineCard(
          engine: engine,
          signature: _hitsSignature,
          active: widget.active,
          builder: _routingCard,
        ),
        const SizedBox(height: AppSpacing.cardGap),
        _EngineCard(
          engine: engine,
          signature: _overviewSignature,
          active: widget.active,
          builder: (BuildContext context) =>
              _historyCard(context, engine.insights),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Block 1: status conclusion strip. Facts only, each cell drills
  // into the matching place (peer pattern: dashboard counts open
  // the filtered list; errors open the log center pre-filtered).
  // ------------------------------------------------------------------
  Widget _statusStrip(BuildContext context) {
    final InsightsSnapshot snap = engine.insights;
    final int sessionTotal =
        snap.sessionDownlinkBytes + snap.sessionUplinkBytes;
    final List<OutboundHits> hits = engine.outboundHits;
    final OutboundHits? hottest = hits.isEmpty ? null : hits.first;
    final int errors = engine.importantErrorCount;
    final List<DecisionSliceData> slices = decisionSlicesFromHits(hits);
    final int totalBytes =
        slices.fold(0, (int sum, DecisionSliceData x) => sum + x.bytes);
    final int totalConns =
        slices.fold(0, (int sum, DecisionSliceData x) => sum + x.connections);
    final bool byBytes = totalBytes > 0;
    final int totalWeight = byBytes ? totalBytes : totalConns;
    String labelOf(DecisionKind kind) => switch (kind) {
          DecisionKind.proxy => context.pick('走代理', 'Proxy'),
          DecisionKind.direct => context.tr('直连'),
          DecisionKind.block => context.tr('拦截'),
          DecisionKind.dns => 'DNS',
          DecisionKind.unknown => context.tr('未知出口'),
        };
    Color colorOf(DecisionKind kind) => switch (kind) {
          DecisionKind.proxy => AppColors.accentBlue,
          DecisionKind.direct => context.palette.success,
          DecisionKind.block => context.palette.danger,
          DecisionKind.dns => context.palette.warning,
          DecisionKind.unknown => AppColors.neutral,
        };
    final String headline = engine.connected
        ? _awaitingTrafficReport
            ? context.pick(
                '已连接 ${formatDuration(snap.connectedSeconds)} · 等待内核上报流量 · 活跃 ${engine.activeConnections} 条',
                'Connected ${formatDuration(snap.connectedSeconds)} · waiting for core traffic report · ${engine.activeConnections} live')
            : context.pick(
                '已连接 ${formatDuration(snap.connectedSeconds)} · 本次 ${_bytes(sessionTotal)} · 活跃 ${engine.activeConnections} 条',
                'Connected ${formatDuration(snap.connectedSeconds)} · ${_bytes(sessionTotal)} this session · ${engine.activeConnections} live')
        : context.pick('未连接 · 本次 ${_bytes(sessionTotal)}',
            'Disconnected · ${_bytes(sessionTotal)} this session');
    return SectionCard(
      title: context.pick('现在怎么样', 'Right now'),
      subtitle: engine.connected
          ? context.pick('本次会话', 'This session')
          : context.pick('未连接 · 上次会话口径', 'Disconnected · last session'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                headline,
                style: AppText.of(context)
                    .bodySmall(context.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              Semantics(
                button: true,
                label: context.pick('重要错误 $errors', 'Errors $errors'),
                onTap: () =>
                    showLogCenter(context, engine: engine, initialLevel: '错误'),
                child: ExcludeSemantics(
                  child: InkWell(
                    onTap: () => showLogCenter(context,
                        engine: engine, initialLevel: '错误'),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                      decoration: BoxDecoration(
                        color: errors > 0
                            ? context.palette.danger.withValues(alpha: 0.12)
                            : context.palette.surfaceMuted,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          context.pick('重要错误 $errors', 'Errors $errors'),
                          style: AppText.of(context).caption().copyWith(
                                color: errors > 0
                                    ? context.palette.danger
                                    : context.palette.textSecondary,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          if (totalWeight == 0)
            Text(
              _awaitingTrafficReport
                  ? context.pick('统计订阅未接通 · 等待内核上报，暂不能判断去向（不代表没有流量）',
                      'Stats subscription not connected · waiting for core report; route share unknown (not zero traffic)')
                  : context.pick('暂无去向数据 · 产生流量后显示代理 / 直连占比',
                      'No route data yet · proxy/direct share appears with traffic'),
              style: AppText.of(context).caption(),
            )
          else
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: <Widget>[
                for (final DecisionSliceData slice in slices)
                  Semantics(
                    button: true,
                    selected: _connDecisionFilter == slice.kind &&
                        _detail == _Detail.connections,
                    label:
                        '${labelOf(slice.kind)} ${((byBytes ? slice.bytes : slice.connections) / totalWeight * 100).toStringAsFixed(0)}%',
                    onTap: () => setState(() {
                      _detail = _Detail.connections;
                      _connStatus = _ConnStatus.live;
                      _connDecisionFilter =
                          _connDecisionFilter == slice.kind ? null : slice.kind;
                      _selectedDecision = _connDecisionFilter;
                      _connCap = _connPage;
                    }),
                    child: ExcludeSemantics(
                      child: InkWell(
                        onTap: () => setState(() {
                          _detail = _Detail.connections;
                          _connStatus = _ConnStatus.live;
                          _connDecisionFilter =
                              _connDecisionFilter == slice.kind
                                  ? null
                                  : slice.kind;
                          _selectedDecision = _connDecisionFilter;
                          _connCap = _connPage;
                        }),
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm,
                              vertical: AppSpacing.xs),
                          decoration: BoxDecoration(
                            color: _connDecisionFilter == slice.kind &&
                                    _detail == _Detail.connections
                                ? colorOf(slice.kind).withValues(alpha: 0.16)
                                : context.palette.surfaceMuted,
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                          child: Center(
                            widthFactor: 1,
                            heightFactor: 1,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: colorOf(slice.kind),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Flexible(
                                  child: Text(
                                    '${labelOf(slice.kind)} ${((byBytes ? slice.bytes : slice.connections) / totalWeight * 100).toStringAsFixed(0)}%',
                                    style: AppText.of(context)
                                        .caption()
                                        .copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          if (hottest != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.pick(
                  '最热出口 ${hottest.outbound.isEmpty ? '未知出口' : hottest.outbound} · ${_bytes(hottest.totalBytes)}',
                  'Hottest exit ${hottest.outbound.isEmpty ? 'unknown' : hottest.outbound} · ${_bytes(hottest.totalBytes)}'),
              style: AppText.of(context).caption(),
            ),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Block 2: 现在 — destinations (session cumulative) / live
  // connections / recently closed, one card with counted segments.
  // ------------------------------------------------------------------
  Widget _nowCard(BuildContext context) {
    final List<String> options = <String>[
      context.pick('目的地 ${engine.sessionDestinations.length}',
          'Destinations ${engine.sessionDestinations.length}'),
      context.pick('按应用 ${engine.sessionAppTraffic.length}',
          'By app ${engine.sessionAppTraffic.length}'),
      context.pick('连接 ${engine.activeConnections}',
          'Connections ${engine.activeConnections}'),
    ];
    return SectionCard(
      title: context.pick('现在', 'Now'),
      subtitle: context.pick('本次会话', 'This session'),
      trailing: IconButton(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        tooltip: context.pick('口径说明', 'About these figures'),
        icon: const Icon(Icons.info_outline, size: 19),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: Text(dialogContext.pick('口径说明', 'About these figures')),
            content: Text(dialogContext.pick(
                '本次会话口径：目的地与按应用为会话累计（连接关闭后仍计入）；连接可筛选活跃 / 已关闭，已关闭保留最近 500 条；内核停止即清空，不落盘。',
                'This session: destinations and per-app totals accumulate '
                    'across closed connections; connections filter by '
                    'live/closed (last 500 closed kept); cleared on stop, '
                    'never persisted.')),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(dialogContext.pick('知道了', 'Got it')),
              ),
            ],
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SegmentedCapsule(
            options: options,
            selected: options[_detail.index],
            onSelected: (String label) => setState(() {
              _detail = _Detail.values[options.indexOf(label)];
            }),
          ),
          const SizedBox(height: AppSpacing.md),
          switch (_detail) {
            _Detail.destinations => _destinationsContent(context),
            _Detail.apps => _appsContent(context),
            _Detail.connections => _connectionsContent(context),
          },
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Block 3: 本次会话去向 — decision share bar on top, then
  // by-policy (default) or by-rule ranking. One card replaces the
  // old decision donut + by-policy + exit donut + rule ranking.
  // ------------------------------------------------------------------
  Widget _routingCard(BuildContext context) {
    final List<String> options = <String>[
      context.pick('按策略', 'By policy'),
      context.pick('按规则', 'By rule'),
    ];
    final List<DecisionSliceData> slices =
        decisionSlicesFromHits(engine.outboundHits);
    final int totalBytes =
        slices.fold(0, (int sum, DecisionSliceData x) => sum + x.bytes);
    final int totalConns =
        slices.fold(0, (int sum, DecisionSliceData x) => sum + x.connections);
    final bool byBytes = totalBytes > 0;
    final int totalWeight = byBytes ? totalBytes : totalConns;
    String labelOf(DecisionKind kind) => switch (kind) {
          DecisionKind.proxy => context.pick('走代理', 'Proxy'),
          DecisionKind.direct => context.tr('直连'),
          DecisionKind.block => context.tr('拦截'),
          DecisionKind.dns => 'DNS',
          DecisionKind.unknown => context.tr('未知出口'),
        };
    final String summary = totalWeight == 0
        ? _awaitingTrafficReport
            ? context.pick('等待内核上报', 'Waiting for core report')
            : context.pick('暂无命中数据', 'No hit data yet')
        : slices
            .map((DecisionSliceData x) =>
                '${labelOf(x.kind)} ${((byBytes ? x.bytes : x.connections) / totalWeight * 100).toStringAsFixed(0)}%')
            .join(' · ');
    return SectionCard(
      title: context.pick('本次会话去向', 'Where traffic went'),
      subtitle: summary,
      trailing: _expandToggle(
        context,
        expanded: _routingExpanded,
        onTap: () => setState(() => _routingExpanded = !_routingExpanded),
      ),
      child: !_routingExpanded
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _decisionBar(context),
                const SizedBox(height: AppSpacing.md),
                SegmentedCapsule(
                  options: options,
                  selected: options[_routingView.index],
                  onSelected: (String label) => setState(() {
                    _routingView = _RoutingView.values[options.indexOf(label)];
                  }),
                ),
                const SizedBox(height: AppSpacing.md),
                switch (_routingView) {
                  _RoutingView.policy => _byPolicyContent(context),
                  _RoutingView.rule => _ruleRankingContent(context),
                },
              ],
            ),
    );
  }

  Widget _expandToggle(
    BuildContext context, {
    required bool expanded,
    required VoidCallback onTap,
  }) {
    final String label = expanded
        ? context.pick('收起', 'Collapse')
        : context.pick('展开', 'Expand');
    return Semantics(
      button: true,
      expanded: expanded,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: TextButton.icon(
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: onTap,
          icon:
              Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 18),
          label: Text(label),
        ),
      ),
    );
  }

  /// Decision share as one stacked bar + tappable legend chips
  /// (proxy share at a glance; direct share anomaly is visible
  /// without a donut). Weighted by bytes, falling back to
  /// connection count while bytes are still 0.
  Widget _decisionBar(BuildContext context) {
    final List<DecisionSliceData> slices =
        decisionSlicesFromHits(engine.outboundHits);
    final int totalBytes =
        slices.fold(0, (int sum, DecisionSliceData s) => sum + s.bytes);
    final int totalConnections =
        slices.fold(0, (int sum, DecisionSliceData s) => sum + s.connections);
    final bool byBytes = totalBytes > 0;
    int weightOf(DecisionSliceData s) => byBytes ? s.bytes : s.connections;
    final int totalWeight = byBytes ? totalBytes : totalConnections;
    String labelOf(DecisionKind kind) => switch (kind) {
          DecisionKind.proxy => context.pick('走代理', 'Proxy'),
          DecisionKind.direct => context.tr('直连'),
          DecisionKind.block => context.tr('拦截'),
          DecisionKind.dns => 'DNS',
          DecisionKind.unknown => context.tr('未知出口'),
        };
    Color colorOf(DecisionKind kind) => switch (kind) {
          DecisionKind.proxy => AppColors.accentBlue,
          DecisionKind.direct => context.palette.success,
          DecisionKind.block => context.palette.danger,
          DecisionKind.dns => context.palette.warning,
          DecisionKind.unknown => AppColors.neutral,
        };
    if (totalWeight == 0) {
      return _emptyRow(
        context,
        icon: Icons.alt_route_outlined,
        title: _awaitingTrafficReport
            ? context.pick('等待内核上报', 'Waiting for core report')
            : context.pick('暂无命中数据', 'No hit data yet'),
        detail: _awaitingTrafficReport
            ? context.pick('统计订阅未接通：内核还没上报本次会话数据，暂不能判断去向，不代表没有流量。',
                'Stats subscription not connected: no session data reported yet, so route share is unknown — not zero traffic.')
            : engine.connected
                ? context.pick('内核运行中，等待连接事件上报；产生流量后这里会按真实命中画占比。',
                    'Core running; shares appear from real hits once traffic flows.')
                : context.pick('连接并产生流量后，这里会按出口命中画占比；不会用策略条数冒充。',
                    'Connect and generate traffic; shares come from real exit hits, never policy counts.'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          context.pick(
              '决策占比 · 按${byBytes ? '流量' : '连接数'}加权 · 共 $totalConnections 条连接',
              'Decision share · by ${byBytes ? 'traffic' : 'connections'} · $totalConnections conns'),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.sm),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Row(
            children: <Widget>[
              for (final DecisionSliceData s in slices)
                if (weightOf(s) > 0)
                  Expanded(
                    flex:
                        math.max(1, (weightOf(s) / totalWeight * 1000).round()),
                    child: Semantics(
                      button: true,
                      selected: _selectedDecision == s.kind,
                      label: labelOf(s.kind),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() {
                          _selectedDecision =
                              _selectedDecision == s.kind ? null : s.kind;
                          _detail = _Detail.connections;
                          _connStatus = _ConnStatus.live;
                          _connDecisionFilter = _selectedDecision;
                        }),
                        // 44px tap target; the painted bar stays
                        // 14px, centred in the hit area.
                        child: SizedBox(
                          height: 44,
                          child: Center(
                            child: Container(
                              height: 14,
                              color: colorOf(s.kind).withValues(
                                  alpha: _selectedDecision == null ||
                                          _selectedDecision == s.kind
                                      ? 1
                                      : 0.35),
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
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            for (final DecisionSliceData s in slices)
              Semantics(
                button: true,
                selected: _selectedDecision == s.kind,
                label:
                    '${labelOf(s.kind)} ${(weightOf(s) / totalWeight * 100).toStringAsFixed(0)}% · ${_bytes(s.bytes)}',
                onTap: () => setState(() {
                  _selectedDecision =
                      _selectedDecision == s.kind ? null : s.kind;
                  _detail = _Detail.connections;
                  _connStatus = _ConnStatus.live;
                  _connDecisionFilter = _selectedDecision;
                }),
                child: ExcludeSemantics(
                  child: GestureDetector(
                    key: ValueKey<DecisionKind>(s.kind),
                    onTap: () => setState(() {
                      _selectedDecision =
                          _selectedDecision == s.kind ? null : s.kind;
                      _detail = _Detail.connections;
                      _connStatus = _ConnStatus.live;
                      _connDecisionFilter = _selectedDecision;
                    }),
                    child: Opacity(
                      opacity: _selectedDecision == null ||
                              _selectedDecision == s.kind
                          ? 1
                          : 0.45,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        // No alignment: an aligned Container expands
                        // to the Wrap's full width (giant full-row
                        // pill). Center with factors shrink-wraps.
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                        decoration: BoxDecoration(
                          color: context.palette.surfaceMuted,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: colorOf(s.kind),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Flexible(
                                child: Text(
                                  '${labelOf(s.kind)} ${(weightOf(s) / totalWeight * 100).toStringAsFixed(0)}% · ${_bytes(s.bytes)}',
                                  style: AppText.of(context).caption(),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Block 4: 流量历史 — range lives inside this card (the only
  // block it drives), compact totals + chart + comparison, plus
  // subscription quota warnings only when near a limit.
  // ------------------------------------------------------------------
  Widget _historyCard(BuildContext context, InsightsSnapshot snap) {
    final List<String> rangeOptions = <String>[
      for (final _Range r in _Range.values) _rangeLabel(context, r),
    ];
    final int todayTotal = snap.todayDownlinkBytes + snap.todayUplinkBytes;
    final int weekTotal = engine
        .dailyTrafficLastDays(7)
        .fold(0, (int sum, DailyTraffic d) => sum + d.totalBytes);
    Widget expandedContent(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SegmentedCapsule(
              options: rangeOptions,
              selected: _rangeLabel(context, _range),
              onSelected: (String label) => setState(() {
                _range = _Range.values[rangeOptions.indexOf(label)];
                _selectedBar = null;
                _selectedBarRange = null;
              }),
            ),
            const SizedBox(height: AppSpacing.md),
            _overviewContent(context, snap),
          ],
        );
    Widget body(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // Quota/expiry risk never hides inside the fold.
            ..._quotaWarnings(context),
            if (_historyExpanded) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              expandedContent(context),
            ],
          ],
        );
    final AppController? controller = widget.controller;
    return SectionCard(
      title: context.pick('流量历史', 'Traffic history'),
      subtitle: context.pick(
          '今日 ${_bytes(todayTotal)} · 近 7 天 ${_bytes(weekTotal)}',
          'Today ${_bytes(todayTotal)} · 7 days ${_bytes(weekTotal)}'),
      trailing: _expandToggle(
        context,
        expanded: _historyExpanded,
        onTap: () => setState(() => _historyExpanded = !_historyExpanded),
      ),
      child: controller == null
          ? body(context)
          : ListenableBuilder(
              listenable: controller,
              builder: (BuildContext context, Widget? child) => body(context),
            ),
    );
  }

  Widget _header(BuildContext context) {
    final Widget titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(context.tr('洞察'), style: AppText.of(context).pageTitle()),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          context.tr('流量、去向与连接记录'),
          style: AppText.of(context).bodySmall(),
        ),
      ],
    );
    final Widget statusCapsule = ListenableBuilder(
      listenable: engine,
      builder: (BuildContext context, Widget? child) {
        final String label = context.tr(engine.connected ? '已连接' : '未连接');
        return Semantics(
          label: label,
          child: ExcludeSemantics(
            child: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
              decoration: BoxDecoration(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: context.palette.border),
              ),
              // Label wraps at normal size if it ever exceeds
              // the available width (320px + 2x English): no
              // FittedBox shrinking the status text.
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  StatusDot(
                    color: engine.connected
                        ? context.palette.success
                        : AppColors.neutral,
                    size: 8,
                  ),
                  const SizedBox(width: AppSpacing.s6),
                  Flexible(
                    child: Text(
                      label,
                      style: AppText.of(context)
                          .bodySmall(context.palette.textSecondary)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    // English + 2x text: "Disconnected" capsule beside the title
    // overflowed / crushed the title at 320px. When the effective
    // width is tight the capsule drops below the title at full
    // intrinsic width, so the status meaning is never ellipsized.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double scale = MediaQuery.textScalerOf(context).scale(1);
        if (constraints.maxWidth / scale < 340) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              titleBlock,
              const SizedBox(height: AppSpacing.sm),
              statusCapsule,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(child: titleBlock),
            const SizedBox(width: AppSpacing.md),
            Flexible(child: statusCapsule),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------------
  // Traffic overview: real totals + recent-rate bars
  // ------------------------------------------------------------------
  Widget _overviewContent(BuildContext context, InsightsSnapshot snap) {
    final (int rangeDown, int rangeUp) = _rangeTotals(snap);
    final int rangeTotal = rangeDown + rangeUp;
    final int lifetimeTotal = snap.totalDownlinkBytes + snap.totalUplinkBytes;
    final String rangeName = switch (_range) {
      _Range.today => context.pick('今日流量', 'Today'),
      _Range.week => context.pick('近 7 天流量', 'Last 7 days'),
      _Range.month => context.pick('近 30 天流量', 'Last 30 days'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            Text(
              _bytes(rangeTotal),
              style: AppText.of(context).numeric(size: 30),
            ),
            Text(rangeName, style: AppText.of(context).caption()),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _splitBar(context, rangeDown, rangeUp),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.lg,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            _legendDot(context, AppColors.accent,
                '${context.tr('下载')} ${_bytes(rangeDown)}'),
            _legendDot(context, context.palette.success,
                '${context.tr('上传')} ${_bytes(rangeUp)}'),
            Text(
              context.pick('累计 ${_bytes(lifetimeTotal)}',
                  'Lifetime ${_bytes(lifetimeTotal)}'),
              style: AppText.of(context).caption(),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _barChartArea(context),
        const SizedBox(height: AppSpacing.md),
        _comparisonRow(context),
      ],
    );
  }

  /// Subscription quota / expiry warnings — only when a limit is
  /// actually near (remaining <10%, expires within 7 days, or
  /// already past), with a days-left estimate from the 7-day
  /// daily average. Quiet otherwise; the subscription card owns
  /// the always-on progress bar.
  List<Widget> _quotaWarnings(BuildContext context) {
    final AppController? controller = widget.controller;
    if (controller == null) return const <Widget>[];
    final List<DailyTraffic> week = engine.dailyTrafficLastDays(7);
    final int weekTotal =
        week.fold(0, (int sum, DailyTraffic d) => sum + d.totalBytes);
    final int dailyAvg = weekTotal ~/ 7;
    final DateTime now = DateTime.now();
    final List<Widget> warnings = <Widget>[];
    for (final Subscription sub in controller.subscriptions) {
      final SubscriptionMeta meta = controller.metaOf(sub.id);
      if (!meta.enabled) continue;
      final List<String> parts = <String>[];
      if (meta.totalBytes > 0) {
        final int remaining = meta.totalBytes - meta.usedBytes;
        if (remaining <= 0) {
          parts.add(context.pick('流量已用完', 'quota exhausted'));
        } else if (remaining < meta.totalBytes * 0.1) {
          parts.add(context.pick(
              '剩余流量 ${_bytes(remaining)}', '${_bytes(remaining)} left'));
          if (dailyAvg > 0) {
            parts.add(context.pick('按近 7 天日均约可用 ${remaining ~/ dailyAvg} 天',
                '~${remaining ~/ dailyAvg} days at 7-day average'));
          }
        }
      }
      final DateTime? expires = meta.expiresAt;
      if (expires != null) {
        final int days = expires.difference(now).inDays;
        if (days < 0) {
          parts.add(context.pick('已到期', 'expired'));
        } else if (days <= 7) {
          parts.add(context.pick('$days 天后到期', 'expires in $days days'));
        }
      }
      if (parts.isEmpty) continue;
      warnings.add(Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.warning_amber_outlined,
                size: 16, color: context.palette.warning),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                '${sub.name} · ${parts.join(' · ')}',
                style:
                    AppText.of(context).bodySmall(context.palette.textPrimary),
              ),
            ),
          ],
        ),
      ));
    }
    return warnings;
  }

  /// 今日 vs 昨日 / 近 7 天日均 / 近 30 天峰值日, all from the
  /// persisted daily buckets. Today is a partial day and is
  /// labelled as such; a zero yesterday shows 无记录 instead of
  /// an infinite percentage.
  Widget _comparisonRow(BuildContext context) {
    final List<DailyTraffic> month = engine.dailyTrafficLastDays(30);
    final DailyTraffic today = month.last;
    final DailyTraffic yesterday = month[month.length - 2];
    final int weekTotal = month
        .sublist(month.length - 7)
        .fold(0, (int sum, DailyTraffic d) => sum + d.totalBytes);
    DailyTraffic peak = month.first;
    for (final DailyTraffic d in month) {
      if (d.totalBytes > peak.totalBytes) peak = d;
    }
    String dayLabel(String day) {
      final List<String> parts = day.split('-');
      return context.pick('${int.parse(parts[1])}月${int.parse(parts[2])}日',
          '${parts[1]}/${parts[2]}');
    }

    final String vsYesterday = yesterday.totalBytes == 0
        ? context.pick('昨日无记录', 'No record yesterday')
        : () {
            final double pct = (today.totalBytes - yesterday.totalBytes) /
                yesterday.totalBytes *
                100;
            final String sign = pct >= 0 ? '▲' : '▼';
            return context.pick(
              '昨日 ${_bytes(yesterday.totalBytes)} · $sign${pct.abs().toStringAsFixed(0)}%',
              'Yesterday ${_bytes(yesterday.totalBytes)} · $sign${pct.abs().toStringAsFixed(0)}%',
            );
          }();
    final List<Widget> stats = <Widget>[
      Expanded(
        child: _miniStat(
          context,
          label: context.pick('今日（未满一天）', 'Today (partial)'),
          value: _bytes(today.totalBytes),
          detail: vsYesterday,
        ),
      ),
      Expanded(
        child: _miniStat(
          context,
          label: context.pick('近 7 天日均', '7-day daily avg'),
          value: _bytes(weekTotal ~/ 7),
          detail: context.pick('含今日 · 合计 ${_bytes(weekTotal)}',
              'Incl. today · ${_bytes(weekTotal)} total'),
        ),
      ),
      Expanded(
        child: _miniStat(
          context,
          label: context.pick('峰值日（近 30 天）', 'Peak day (30d)'),
          value: _bytes(peak.totalBytes),
          detail: peak.totalBytes == 0
              ? context.pick('暂无记录', 'No record yet')
              : dayLabel(peak.day),
        ),
      ),
    ];
    // Same reflow rule as the status strip: three columns only
    // when they fit, otherwise 2 + 1 so labels/values are not
    // truncated at 320px / 2x text.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double scale = MediaQuery.textScalerOf(context).scale(1);
        if (constraints.maxWidth / scale >= 300) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: stats,
          );
        }
        return Column(
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[stats[0], stats[1]],
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[stats[2], const Expanded(child: SizedBox())],
            ),
          ],
        );
      },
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
                  : context.palette.success,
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
        Flexible(
          child: Text(label, style: AppText.of(context).caption()),
        ),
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
        Text(
          label,
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.xxs),
        // Wrap at normal size instead of FittedBox-shrinking
        // the byte total / ellipsizing the comparison detail
        // in a third-width column.
        Text(
          value,
          style: AppText.of(context).numeric(size: 16),
        ),
        Text(
          detail,
          style: AppText.of(context).caption(),
        ),
      ],
    );
  }

  /// Today: real recent throughput samples. 7天/30天: stacked
  /// per-day totals from the persisted daily buckets.
  /// Chart with tap-to-inspect: tapping selects the nearest bar
  /// and the caller shows its date/time + up/down detail below.
  Widget _tappableChart(
    BuildContext context,
    List<(double, double)> bars,
  ) {
    final int? selected = _selectedBarRange == _range ? _selectedBar : null;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (TapDownDetails details) {
            if (bars.isEmpty || constraints.maxWidth <= 0) return;
            final double ratio =
                (details.localPosition.dx / constraints.maxWidth)
                    .clamp(0.0, 1.0);
            final int index =
                bars.length == 1 ? 0 : (ratio * (bars.length - 1)).round();
            setState(() {
              _selectedBar = index;
              _selectedBarRange = _range;
            });
          },
          child: SizedBox(
            height: 130,
            width: double.infinity,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _AreaPainter(
                  bars: bars,
                  palette: context.palette,
                  selectedIndex: selected,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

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
        context.pick('今日暂无流量采样', 'No samples today yet'),
        engine.connected
            ? context.pick('等待内核上报流量事件…', 'Waiting for core traffic events…')
            : context.pick('连接后，这里会按采样点画出今日的速率柱状图。',
                'Connect to see today\'s rate samples here.'),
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
                context.pick(
                    '今日速率采样 · 今日累计 '
                        '${_bytes(engine.insights.todayDownlinkBytes + engine.insights.todayUplinkBytes)}',
                    'Today\'s rate samples · '
                        '${_bytes(engine.insights.todayDownlinkBytes + engine.insights.todayUplinkBytes)} today'),
                style: AppText.of(context).caption(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
                context.pick('峰值 ${maxMbps.toStringAsFixed(1)} Mbps',
                    'Peak ${maxMbps.toStringAsFixed(1)} Mbps'),
                style: AppText.of(context).caption()),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _tappableChart(
          context,
          shown
              .map((TrafficPoint p) => (p.downloadMbps, p.uploadMbps))
              .toList(),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          () {
            final int? sel = _selectedBarRange == _range ? _selectedBar : null;
            if (sel == null || sel >= shown.length) {
              return context.pick(
                  '点柱查看该时刻上下行速率', 'Tap a bar for its up/down rate');
            }
            final TrafficPoint p = shown[sel];
            return context.pick(
              '${two(p.at.hour)}:${two(p.at.minute)}:${two(p.at.second)} · '
                  '↓ ${p.downloadMbps.toStringAsFixed(1)} Mbps · '
                  '↑ ${p.uploadMbps.toStringAsFixed(1)} Mbps',
              '${two(p.at.hour)}:${two(p.at.minute)}:${two(p.at.second)} · '
                  '↓ ${p.downloadMbps.toStringAsFixed(1)} Mbps · '
                  '↑ ${p.uploadMbps.toStringAsFixed(1)} Mbps',
            );
          }(),
          style: AppText.of(context)
              .caption()
              .copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: AppSpacing.xs),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '${two(shown.first.at.hour)}:${two(shown.first.at.minute)}',
              style: AppText.of(context).caption(),
            ),
            Text(context.tr('现在'), style: AppText.of(context).caption()),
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
        context.pick('近 $days 天暂无流量记录', 'No traffic in the last $days days'),
        context.pick(
            '连接并产生流量后，这里会按天累计上下行画出柱状图；'
                '按日统计上线之前的流量只计入累计总量，不会倒推填充。',
            'Daily up/down bars appear after connecting; traffic from '
                'before daily tracking only counts toward the lifetime total.'),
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
                context.pick('近 $days 天按日流量 · 合计 ${_bytes(rangeTotal)}',
                    'Daily traffic, last $days days · ${_bytes(rangeTotal)}'),
                style: AppText.of(context).caption(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(context.pick('峰值 ${_bytes(peak)}', 'Peak ${_bytes(peak)}'),
                style: AppText.of(context).caption()),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _tappableChart(
          context,
          series
              .map((DailyTraffic d) => (
                    d.downlinkBytes.toDouble(),
                    d.uplinkBytes.toDouble(),
                  ))
              .toList(),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          () {
            final int? sel = _selectedBarRange == _range ? _selectedBar : null;
            if (sel == null || sel >= series.length) {
              return context.pick(
                  '点柱查看该日上下行', 'Tap a bar for that day\'s up/down');
            }
            final DailyTraffic d = series[sel];
            final List<String> parts = d.day.split('-');
            final String date = context.pick(
                '${int.parse(parts[1])}月${int.parse(parts[2])}日',
                '${parts[1]}/${parts[2]}');
            return context.pick(
              '$date · ↓ ${_bytes(d.downlinkBytes)} · '
                  '↑ ${_bytes(d.uplinkBytes)} · 合计 ${_bytes(d.totalBytes)}',
              '$date · ↓ ${_bytes(d.downlinkBytes)} · '
                  '↑ ${_bytes(d.uplinkBytes)} · ${_bytes(d.totalBytes)} total',
            );
          }(),
          style: AppText.of(context)
              .caption()
              .copyWith(fontWeight: FontWeight.w600),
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
            Text(context.pick('今天', 'Today'),
                style: AppText.of(context).caption()),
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
  // Hot destinations: live connections aggregated by host.
  // ------------------------------------------------------------------

  // ------------------------------------------------------------------
  // Source-app labelling. 口径： TUN 真实应用显示应用名+包名；
  // SkyLane 自身流量（内部/探针用户或自身包名）标「SkyLane 内部」；
  // 局域网共享标设备地址；内核没识别出的按入口区分未识别，绝不猜。
  // ------------------------------------------------------------------
  String _originTitle(BuildContext context, ConnectionOrigin origin) =>
      switch (origin.kind) {
        ConnectionSourceKind.app =>
          origin.appName.isNotEmpty ? origin.appName : origin.packageName,
        ConnectionSourceKind.internal =>
          context.pick('SkyLane 内部', 'SkyLane internal'),
        ConnectionSourceKind.lanDevice => context.pick(
            '局域网设备${origin.sourceHost.isEmpty ? '' : ' ${origin.sourceHost}'}',
            'LAN device${origin.sourceHost.isEmpty ? '' : ' ${origin.sourceHost}'}'),
        ConnectionSourceKind.unidentified => origin.isTun
            ? context.pick('未识别应用', 'Unidentified app')
            : context.pick('未识别来源', 'Unidentified source'),
      };

  /// Second line for an origin: package name for apps, the
  /// internal/LAN user, or why an unidentified row is unidentified.
  String _originDetail(BuildContext context, ConnectionOrigin origin) =>
      switch (origin.kind) {
        ConnectionSourceKind.app => <String>[
            origin.packageName,
            if (origin.packageNames.length > 1)
              context.pick('等 ${origin.packageNames.length} 个包（共享 UID）',
                  '${origin.packageNames.length} packages (shared UID)'),
          ].join(' · '),
        ConnectionSourceKind.internal => context.pick(
            '内部流量${origin.user.isEmpty ? '' : ' · ${origin.user}'}',
            'Internal traffic${origin.user.isEmpty ? '' : ' · ${origin.user}'}'),
        ConnectionSourceKind.lanDevice => context.pick(
            '局域网共享${origin.user.isEmpty ? '' : ' · 用户 ${origin.user}'}',
            'LAN sharing${origin.user.isEmpty ? '' : ' · user ${origin.user}'}'),
        ConnectionSourceKind.unidentified => origin.isTun
            ? context.pick('TUN 入口 · 内核未识别到所属应用',
                'Via TUN · core could not identify the app')
            : origin.inbound.isNotEmpty
                ? context.pick('经 ${origin.inbound} 入口 · 无进程信息',
                    'Via ${origin.inbound} · no process info')
                : context.pick(
                    '入口与进程信息均未上报', 'Inbound and process info not reported'),
      };

  /// One-line 来源 label for connection / destination rows:
  /// 「微信（com.tencent.mm）」, 「SkyLane 内部」, 「局域网设备
  /// 192.168.1.8」, 「未识别应用」.
  String _originLabel(BuildContext context, ConnectionOrigin origin) {
    final String title = _originTitle(context, origin);
    if (origin.kind == ConnectionSourceKind.app &&
        origin.appName.isNotEmpty &&
        origin.packageName.isNotEmpty) {
      return '$title（${origin.packageName}）';
    }
    return title;
  }

  bool _originMatches(ConnectionOrigin origin, String query) =>
      query.isEmpty || origin.searchText.contains(query);

  /// Policy names a route head belongs to （策略走向）: the head is
  /// a pool name / `<policy>出口` / `<policy>二跳` / direct, so map
  /// it back through the compiler tag of every policy; shared
  /// heads name every policy that could have produced them.
  String _policyNamesForHead(BuildContext context, String head) {
    if (head.isEmpty) return context.pick('未知出口', 'Unknown exit');
    final RoutingProfile profile = engine.profile;
    if (head == 'direct') {
      final List<String> names = <String>[
        for (final FlowPolicy p in profile.policies)
          if (p.action.type == FlowActionType.direct) p.name,
        if (profile.finalDirect) context.pick('兜底直连', 'fallback direct'),
      ];
      return names.isEmpty
          ? context.pick('直连', 'Direct')
          : names.join(context.pick('、', ', '));
    }
    final List<String> names = <String>[
      for (final FlowPolicy p in profile.policies)
        if (policyOutboundTagLabel(profile, p) == head ||
            head == '${p.name}二跳' ||
            head == '${p.name}出口')
          p.name,
    ];
    return names.isEmpty ? head : names.join(context.pick('、', ', '));
  }

  Widget _destinationsContent(BuildContext context) {
    final List<SessionDestination> destinations = engine.sessionDestinations;
    final String query = _connQuery.trim().toLowerCase();
    final List<SessionDestination> filtered = query.isEmpty
        ? destinations
        : destinations
            .where((SessionDestination d) =>
                d.host.toLowerCase().contains(query) ||
                d.outbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                d.sourceApps.any((ConnectionOrigin o) =>
                    _originMatches(o, query) ||
                    _originTitle(context, o).toLowerCase().contains(query)))
            .toList();
    final bool stale =
        _orderStale('dest', filtered, (SessionDestination d) => d.host);
    final List<SessionDestination> ordered =
        _stabilize('dest', filtered, (SessionDestination d) => d.host);
    final List<SessionDestination> shown = ordered.take(_destCap).toList();
    final int totalBytes =
        destinations.fold(0, (int a, SessionDestination d) => a + d.totalBytes);
    final SessionDestination? top =
        destinations.isEmpty ? null : destinations.first;
    if (destinations.isEmpty) {
      return _emptyRow(
        context,
        icon: Icons.public_outlined,
        title: _awaitingTrafficReport
            ? context.pick('等待内核上报', 'Waiting for core report')
            : engine.connected
                ? context.pick('暂无活动连接', 'No live connections')
                : context.pick('暂无目的地数据', 'No destination data'),
        detail: _awaitingTrafficReport
            ? context.pick('统计订阅未接通：暂不能判断目的地，不代表没有流量。',
                'Stats subscription not connected: destinations unknown, not zero traffic.')
            : engine.connected
                ? context.pick('产生连接后，这里会按本次会话累计流量排序，连接关闭后仍保留。',
                    'Ranked by this-session cumulative traffic; closed connections still count.')
                : context.pick('连接后，这里会按本次会话累计流量排序；会话结束即清空，不保留历史。',
                    'Ranked by session traffic after connecting; cleared when the session ends.'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _searchField(
          controller: _connSearch,
          query: _connQuery,
          hint: context.pick('搜索应用 / 目的地 / 出口 / 策略',
              'Search app / destination / exit / policy'),
          onChanged: (String v) => setState(() {
            _connQuery = v;
            _destCap = _destPage;
            _appCap = _destPage;
            _connCap = _connPage;
            _closedCap = _connPage;
          }),
        ),
        if (ordered.length > 1) _stableOrderRow(context, 'dest', stale),
        if (ordered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Text(
              context.pick('没有匹配「$_connQuery」的目的地',
                  'No destination matches "$_connQuery"'),
              style: AppText.of(context).bodySmall(),
            ),
          )
        else
          for (int i = 0; i < shown.length; i++) ...<Widget>[
            _destinationRow(context, i + 1, shown[i], top!, totalBytes),
            if (i != shown.length - 1)
              Divider(height: 1, color: context.palette.border),
          ],
        _expandRow(
          shown: shown.length,
          total: ordered.length,
          pageSize: _destPage,
          onMore: () => setState(() => _destCap += _destPage),
          onCollapse: () => setState(() => _destCap = _destPage),
        ),
      ],
    );
  }

  Widget _destinationRow(
    BuildContext context,
    int rank,
    SessionDestination dest,
    SessionDestination top,
    int totalBytes,
  ) {
    final double ratio =
        top.totalBytes == 0 ? 0 : dest.totalBytes / top.totalBytes;
    return InkWell(
      key: ValueKey<String>('dest-${dest.host}'),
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
                        context.pick(
                          '本次 ${dest.connections} 条连接 · 活跃 ${dest.liveConnections}'
                              '${dest.sourceApps.isEmpty ? '' : ' · 来源 ${dest.sourceApps.take(2).map((ConnectionOrigin o) => _originLabel(context, o)).join('、')}${dest.sourceApps.length > 2 ? ' 等 ${dest.sourceApps.length} 个' : ''}'}'
                              '${dest.outbounds.isEmpty ? '' : ' · 经 ${dest.outbounds.join('、')}'}',
                          '${dest.connections} this session · ${dest.liveConnections} live'
                              '${dest.sourceApps.isEmpty ? '' : ' · from ${dest.sourceApps.take(2).map((ConnectionOrigin o) => _originLabel(context, o)).join(', ')}${dest.sourceApps.length > 2 ? ' +${dest.sourceApps.length - 2} more' : ''}'}'
                              '${dest.outbounds.isEmpty ? '' : ' · via ${dest.outbounds.join(', ')}'}',
                        ),
                        style: AppText.of(context).caption(),
                        maxLines: 2,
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
  // 按应用: session traffic per source app (plus the SkyLane-
  // internal / LAN-device / 未识别 buckets), each row carrying its
  // exits and policy走向 so "which app sent this where" is one tap.
  // ------------------------------------------------------------------
  Widget _appsContent(BuildContext context) {
    final List<SessionAppTraffic> apps = engine.sessionAppTraffic;
    final String query = _connQuery.trim().toLowerCase();
    final List<SessionAppTraffic> filtered = query.isEmpty
        ? apps
        : apps
            .where((SessionAppTraffic a) =>
                _originMatches(a.origin, query) ||
                _originTitle(context, a.origin).toLowerCase().contains(query) ||
                a.outbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                a.routeOutbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                a.destinations
                    .any((String d) => d.toLowerCase().contains(query)))
            .toList();
    String keyOf(SessionAppTraffic a) => a.origin.key;
    final bool stale = _orderStale('apps', filtered, keyOf);
    final List<SessionAppTraffic> ordered = _stabilize('apps', filtered, keyOf);
    final List<SessionAppTraffic> shown = ordered.take(_appCap).toList();
    final int totalBytes =
        apps.fold(0, (int sum, SessionAppTraffic a) => sum + a.totalBytes);
    final SessionAppTraffic? top = apps.isEmpty ? null : apps.first;
    if (apps.isEmpty) {
      return _emptyRow(
        context,
        icon: Icons.apps_outlined,
        title: _awaitingTrafficReport
            ? context.pick('等待内核上报', 'Waiting for core report')
            : engine.connected
                ? context.pick('暂无来源应用数据', 'No source-app data yet')
                : context.pick('暂无按应用数据', 'No per-app data'),
        detail: _awaitingTrafficReport
            ? context.pick('统计订阅未接通：暂不能判断来源应用，不代表没有流量。',
                'Stats subscription not connected: source apps unknown, not zero traffic.')
            : context.pick(
                '产生连接后，这里按来源应用累计本次会话流量；SkyLane 内部流量、局域网设备与未识别来源单独成行，不会冒充某个应用。',
                'Session traffic grouped by source app; SkyLane-internal, '
                    'LAN-device and unidentified traffic get their own rows.',
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _searchField(
          controller: _connSearch,
          query: _connQuery,
          hint: context.pick('搜索应用 / 目的地 / 出口 / 策略',
              'Search app / destination / exit / policy'),
          onChanged: (String v) => setState(() {
            _connQuery = v;
            _appCap = _destPage;
            _connCap = _connPage;
            _closedCap = _connPage;
          }),
        ),
        if (ordered.length > 1) _stableOrderRow(context, 'apps', stale),
        if (ordered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Text(
              context.pick('没有匹配「$_connQuery」的来源应用',
                  'No source app matches "$_connQuery"'),
              style: AppText.of(context).bodySmall(),
            ),
          )
        else
          for (int i = 0; i < shown.length; i++) ...<Widget>[
            _appRow(context, i + 1, shown[i], top!, totalBytes),
            if (i != shown.length - 1)
              Divider(height: 1, color: context.palette.border),
          ],
        _expandRow(
          shown: shown.length,
          total: ordered.length,
          pageSize: _destPage,
          onMore: () => setState(() => _appCap += _destPage),
          onCollapse: () => setState(() => _appCap = _destPage),
        ),
      ],
    );
  }

  Widget _appRow(
    BuildContext context,
    int rank,
    SessionAppTraffic app,
    SessionAppTraffic top,
    int totalBytes,
  ) {
    final double ratio =
        top.totalBytes == 0 ? 0 : app.totalBytes / top.totalBytes;
    final String policies = app.routeOutbounds
        .map((String head) => _policyNamesForHead(context, head))
        .toSet()
        .join(context.pick('、', ', '));
    return InkWell(
      key: ValueKey<String>('app-${app.origin.key}'),
      onTap: () => _showAppSheet(context, app),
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
                        _originTitle(context, app.origin),
                        style: AppText.of(context)
                            .bodySmall(context.palette.textPrimary)
                            .copyWith(fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        <String>[
                          _originDetail(context, app.origin),
                          context.pick(
                            '本次 ${app.connections} 条连接 · 活跃 ${app.liveConnections}',
                            '${app.connections} this session · ${app.liveConnections} live',
                          ),
                          if (app.outbounds.isNotEmpty)
                            context.pick('出口 ${app.outbounds.join('、')}',
                                'exit ${app.outbounds.join(', ')}'),
                          if (policies.isNotEmpty)
                            context.pick(
                                '策略走向 $policies', 'via policy $policies'),
                        ].join(' · '),
                        style: AppText.of(context).caption(),
                        maxLines: 3,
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
                      '${_bytes(app.totalBytes)}'
                      '${totalBytes > 0 ? ' · ${(app.totalBytes / totalBytes * 100).toStringAsFixed(0)}%' : ''}',
                      style: AppText.of(context).mono(size: 13),
                    ),
                    Text(
                      '↓ ${_bytes(app.downlinkBytes)}'
                      ' ↑ ${_bytes(app.uplinkBytes)}',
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

  void _showAppSheet(BuildContext context, SessionAppTraffic app) {
    _showSheet(
      context,
      builder: (BuildContext sheetContext) {
        final SessionAppTraffic current = engine.sessionAppTraffic
                .where((SessionAppTraffic a) => a.origin.key == app.origin.key)
                .firstOrNull ??
            app;
        final List<ActiveConnection> conns = engine.activeConnectionList
            .where((ActiveConnection c) => c.origin.key == app.origin.key)
            .toList()
          ..sort((ActiveConnection x, ActiveConnection y) =>
              y.totalBytes.compareTo(x.totalBytes));
        String pick(String zh, String en) => sheetContext.pick(zh, en);
        final String policies = current.routeOutbounds
            .map((String head) =>
                '${_policyNamesForHead(sheetContext, head)}（$head）')
            .toSet()
            .join(pick('、', ', '));
        final List<(String, String)> rows = <(String, String)>[
          (
            pick('来源', 'Source'),
            '${_originTitle(sheetContext, current.origin)}'
                '（${_originDetail(sheetContext, current.origin)}）'
          ),
          if (current.origin.packageNames.isNotEmpty)
            (pick('包名', 'Package'), current.origin.packageNames.join(', ')),
          if (current.origin.sourceAddress.isNotEmpty)
            (pick('来源地址', 'Source address'), current.origin.sourceAddress),
          (
            pick('连接', 'Connections'),
            pick('本次 ${current.connections} 条 · 活跃 ${current.liveConnections}',
                '${current.connections} this session · ${current.liveConnections} live')
          ),
          (pick('下载', 'Download'), _bytes(current.downlinkBytes)),
          (pick('上传', 'Upload'), _bytes(current.uplinkBytes)),
          (pick('合计', 'Total'), _bytes(current.totalBytes)),
          (
            pick('出口', 'Exit'),
            current.outbounds.isEmpty
                ? pick('未上报', 'Not reported')
                : current.outbounds.join(pick('、', ', '))
          ),
          (
            pick('策略走向', 'Policy route'),
            policies.isEmpty ? pick('未上报', 'Not reported') : policies
          ),
          if (current.destinations.isNotEmpty)
            (
              pick('目的地', 'Destinations'),
              current.destinations.take(10).join(pick('、', ', '))
            ),
        ];
        return (
          title: _originTitle(sheetContext, current.origin),
          subtitle: _originDetail(sheetContext, current.origin),
          children: <Widget>[
            for (final (String label, String value) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Flexible(
                      flex: 2,
                      child: Text(label,
                          style: AppText.of(sheetContext).caption()),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      flex: 3,
                      child: SelectableText(
                        value,
                        style: AppText.of(sheetContext)
                            .bodySmall(sheetContext.palette.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            if (conns.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                pick('活跃连接', 'Live connections'),
                style: AppText.of(sheetContext)
                    .bodySmall(sheetContext.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              for (final ActiveConnection conn in conns.take(10))
                _connectionRow(sheetContext, conn),
            ],
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(
                  text: rows
                      .map(((String, String) r) => '${r.$1}: ${r.$2}')
                      .join('\n'),
                ));
                if (sheetContext.mounted) {
                  showSkySnackBar(
                      sheetContext, pick('应用详情已复制', 'App details copied'));
                }
              },
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: Text(pick('复制详情', 'Copy details')),
            ),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------------
  // Recent connections: the live set, newest-started first. Closed
  // connections leave the list (the kernel channel keeps no history).
  // ------------------------------------------------------------------
  Widget _filterChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            // No alignment: an aligned Container expands to the
            // Wrap's full width, turning every filter chip into a
            // giant full-row pill. Center with factors shrink-wraps
            // to the label while keeping the 44dp target.
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
            decoration: BoxDecoration(
              color: selected
                  ? context.palette.primarySolid
                  : context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: AppText.of(context).caption().copyWith(
                      color: selected
                          ? context.palette.onPrimary
                          : context.palette.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Connection filters, collapsed by default: one summary row
  /// (current route / protocol / sort always visible, so an active
  /// filter is never forgotten) that expands into the three chip
  /// groups. Nine always-visible chips used to fill a whole screen
  /// and push the connection list below the fold.
  Widget _connectionFilters(BuildContext context) {
    final String routeLabel = switch (_connDecisionFilter) {
      null => context.pick('全部去向', 'All routes'),
      DecisionKind.proxy => context.pick('走代理', 'Proxy'),
      DecisionKind.direct => context.tr('直连'),
      DecisionKind.block => context.tr('拦截'),
      DecisionKind.dns => 'DNS',
      DecisionKind.unknown => context.pick('未知', 'Unknown'),
    };
    final String sortLabel = switch (_connSort) {
      _ConnSort.traffic => context.pick('按流量', 'By traffic'),
      _ConnSort.duration => context.pick('按时长', 'By duration'),
      _ConnSort.recent => context.pick('按最近', 'Newest'),
    };
    final String statusLabel = switch (_connStatus) {
      _ConnStatus.all => context.pick('全部状态', 'All states'),
      _ConnStatus.live => context.pick('活跃', 'Live'),
      _ConnStatus.closed => context.pick('已关闭', 'Closed'),
    };
    final String summary = <String>[
      statusLabel,
      routeLabel,
      if (_connProtocolFilter.isNotEmpty) _connProtocolFilter.toUpperCase(),
      sortLabel,
    ].join(' · ');
    final String summaryLabel =
        '${context.pick('筛选', 'Filters')}${context.pick('：', ': ')}$summary';
    Widget group(String title, List<Widget> chips) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title, style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: chips,
            ),
          ],
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          button: true,
          expanded: _connFiltersExpanded,
          label: summaryLabel,
          onTap: () =>
              setState(() => _connFiltersExpanded = !_connFiltersExpanded),
          child: ExcludeSemantics(
            child: Material(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: InkWell(
                onTap: () => setState(
                    () => _connFiltersExpanded = !_connFiltersExpanded),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                  child: Row(
                    children: <Widget>[
                      const Icon(Icons.tune_outlined, size: 18),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          summaryLabel,
                          style: AppText.of(context).bodySmall().copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                      Icon(
                        _connFiltersExpanded
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_connFiltersExpanded) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          group(context.pick('状态', 'State'), <Widget>[
            _filterChip(context,
                label: context.pick('全部状态', 'All states'),
                selected: _connStatus == _ConnStatus.all,
                onTap: () => setState(() => _connStatus = _ConnStatus.all)),
            _filterChip(context,
                label: context.pick('活跃', 'Live'),
                selected: _connStatus == _ConnStatus.live,
                onTap: () => setState(() => _connStatus = _ConnStatus.live)),
            _filterChip(context,
                label: context.pick('已关闭', 'Closed'),
                selected: _connStatus == _ConnStatus.closed,
                onTap: () => setState(() => _connStatus = _ConnStatus.closed)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          group(context.pick('去向', 'Route'), <Widget>[
            _filterChip(context,
                label: context.pick('全部去向', 'All routes'),
                selected: _connDecisionFilter == null,
                onTap: () => setState(() => _connDecisionFilter = null)),
            _filterChip(context,
                label: context.pick('走代理', 'Proxy'),
                selected: _connDecisionFilter == DecisionKind.proxy,
                onTap: () =>
                    setState(() => _connDecisionFilter = DecisionKind.proxy)),
            _filterChip(context,
                label: context.tr('直连'),
                selected: _connDecisionFilter == DecisionKind.direct,
                onTap: () =>
                    setState(() => _connDecisionFilter = DecisionKind.direct)),
            _filterChip(context,
                label: context.tr('拦截'),
                selected: _connDecisionFilter == DecisionKind.block,
                onTap: () =>
                    setState(() => _connDecisionFilter = DecisionKind.block)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          group(context.pick('协议', 'Protocol'), <Widget>[
            _filterChip(context,
                label: 'TCP',
                selected: _connProtocolFilter == 'tcp',
                onTap: () => setState(() => _connProtocolFilter =
                    _connProtocolFilter == 'tcp' ? '' : 'tcp')),
            _filterChip(context,
                label: 'UDP',
                selected: _connProtocolFilter == 'udp',
                onTap: () => setState(() => _connProtocolFilter =
                    _connProtocolFilter == 'udp' ? '' : 'udp')),
          ]),
          const SizedBox(height: AppSpacing.sm),
          group(context.pick('排序', 'Sort'), <Widget>[
            _filterChip(context,
                label: context.pick('按流量', 'By traffic'),
                selected: _connSort == _ConnSort.traffic,
                onTap: () => setState(() => _connSort = _ConnSort.traffic)),
            _filterChip(context,
                label: context.pick('按时长', 'By duration'),
                selected: _connSort == _ConnSort.duration,
                onTap: () => setState(() => _connSort = _ConnSort.duration)),
            _filterChip(context,
                label: context.pick('按最近', 'Newest'),
                selected: _connSort == _ConnSort.recent,
                onTap: () => setState(() => _connSort = _ConnSort.recent)),
          ]),
        ],
      ],
    );
  }

  Widget _connectionsContent(BuildContext context) {
    final List<ActiveConnection> connections =
        List<ActiveConnection>.of(engine.activeConnectionList);
    switch (_connSort) {
      case _ConnSort.traffic:
        connections.sort((ActiveConnection x, ActiveConnection y) =>
            y.totalBytes.compareTo(x.totalBytes));
      case _ConnSort.duration:
        connections.sort((ActiveConnection x, ActiveConnection y) =>
            x.since.compareTo(y.since));
      case _ConnSort.recent:
        connections.sort((ActiveConnection x, ActiveConnection y) =>
            y.since.compareTo(x.since));
    }
    final String query = _connQuery.trim().toLowerCase();
    bool matches(ActiveConnection c) {
      if (_connDecisionFilter != null &&
          _decisionKindOf(c.outbound, c.outboundType) != _connDecisionFilter) {
        return false;
      }
      if (_connProtocolFilter.isNotEmpty &&
          c.network.toLowerCase() != _connProtocolFilter) {
        return false;
      }
      return query.isEmpty ||
          c.host.toLowerCase().contains(query) ||
          c.domain.toLowerCase().contains(query) ||
          c.destination.toLowerCase().contains(query) ||
          c.outbound.toLowerCase().contains(query) ||
          c.rule.toLowerCase().contains(query) ||
          c.network.toLowerCase().contains(query) ||
          _originMatches(c.origin, query) ||
          _originTitle(context, c.origin).toLowerCase().contains(query);
    }

    final List<ActiveConnection> filtered = connections.where(matches).toList();
    String keyOf(ActiveConnection c) =>
        c.id.isNotEmpty ? c.id : '${c.host}@${c.since}';
    final String scope =
        'conn-$_connSort-$_connDecisionFilter-$_connProtocolFilter';
    final bool stale = _orderStale(scope, filtered, keyOf);
    final List<ActiveConnection> ordered = _stabilize(scope, filtered, keyOf);
    final List<ActiveConnection> shown = ordered.take(_connCap).toList();
    // Search + filters always render (even with no live rows) so
    // the 状态 filter can still reach 已关闭.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _searchField(
          controller: _connSearch,
          query: _connQuery,
          hint: context.pick('搜索应用 / 目的地 / 出口 / 策略',
              'Search app / destination / exit / policy'),
          onChanged: (String v) => setState(() {
            _connQuery = v;
            _connCap = _connPage;
            _closedCap = _connPage;
          }),
        ),
        const SizedBox(height: AppSpacing.sm),
        _connectionFilters(context),
        if (_connStatus != _ConnStatus.closed) ...<Widget>[
          if (_connStatus == _ConnStatus.all) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(context.pick('活跃', 'Live'),
                style: AppText.of(context)
                    .caption()
                    .copyWith(fontWeight: FontWeight.w700)),
          ],
          if (ordered.length > 1) _stableOrderRow(context, scope, stale),
          if (connections.isEmpty)
            _emptyRow(
              context,
              icon: Icons.cable_outlined,
              title: _awaitingTrafficReport
                  ? context.pick('等待内核上报', 'Waiting for core report')
                  : engine.connected
                      ? context.pick('暂无活动连接', 'No live connections')
                      : context.pick('暂无连接明细', 'No connection details'),
              detail: _awaitingTrafficReport
                  ? context.pick('统计订阅未接通：暂不能判断连接明细，不代表没有流量。',
                      'Stats subscription not connected: connection details unknown, not zero traffic.')
                  : context.pick('产生连接后逐条显示；刚关闭的在筛选「已关闭」里回看。',
                      'Live rows appear here; just-closed ones are under the Closed filter.'),
            )
          else if (ordered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Text(
                context.pick('没有匹配当前搜索/筛选的活动连接',
                    'No live connection matches the search/filters'),
                style: AppText.of(context).bodySmall(),
              ),
            )
          else
            for (int i = 0; i < shown.length; i++) ...<Widget>[
              _connectionRow(context, shown[i]),
              if (i != shown.length - 1)
                Divider(height: 1, color: context.palette.border),
            ],
          _expandRow(
            shown: shown.length,
            total: ordered.length,
            pageSize: _connPage,
            onMore: () => setState(() => _connCap += _connPage),
            onCollapse: () => setState(() => _connCap = _connPage),
          ),
        ],
        if (_connStatus != _ConnStatus.live) ...<Widget>[
          if (_connStatus == _ConnStatus.all) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            Text(context.pick('已关闭', 'Closed'),
                style: AppText.of(context)
                    .caption()
                    .copyWith(fontWeight: FontWeight.w700)),
          ],
          _closedList(context),
        ],
      ],
    );
  }

  /// Recently closed (ring buffer, newest first), shown inside
  /// the 连接 tab under the 状态 filter. Shares the unified
  /// search and the route/protocol filters with live rows.
  Widget _closedList(BuildContext context) {
    final List<ClosedConnection> closed = engine.recentClosedConnections;
    final String query = _connQuery.trim().toLowerCase();
    final List<ClosedConnection> filtered = closed
        .where((ClosedConnection c) =>
            (_connDecisionFilter == null ||
                _decisionKindOf(c.outbound, c.outboundType) ==
                    _connDecisionFilter) &&
            (_connProtocolFilter.isEmpty ||
                c.network.toLowerCase() == _connProtocolFilter) &&
            (query.isEmpty ||
                c.host.toLowerCase().contains(query) ||
                c.domain.toLowerCase().contains(query) ||
                c.destination.toLowerCase().contains(query) ||
                c.outbound.toLowerCase().contains(query) ||
                c.rule.toLowerCase().contains(query) ||
                _originMatches(c.origin, query) ||
                _originTitle(context, c.origin).toLowerCase().contains(query)))
        .toList();
    final List<ClosedConnection> shown = filtered.take(_closedCap).toList();
    if (closed.isEmpty) {
      return _emptyRow(
        context,
        icon: Icons.history_outlined,
        title: context.pick('暂无已关闭连接', 'No closed connections yet'),
        detail: context.pick('连接关闭后保留最近 500 条，可回看它走了哪个出口；内核停止即清空。',
            'Last 500 closed connections stay checkable; cleared when the core stops.'),
      );
    }
    String two(int v) => v.toString().padLeft(2, '0');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Text(
              context.pick('没有匹配当前搜索/筛选的已关闭连接',
                  'No closed connection matches the search/filters'),
              style: AppText.of(context).bodySmall(),
            ),
          )
        else
          for (int i = 0; i < shown.length; i++) ...<Widget>[
            InkWell(
              key: ValueKey<String>(
                  'closed-${shown[i].id}-${shown[i].closedAt}'),
              onTap: () => _showConnectionSheet(
                context,
                ActiveConnection(
                  id: shown[i].id,
                  domain: shown[i].domain,
                  destination: shown[i].destination,
                  outbound: shown[i].outbound,
                  outboundType: shown[i].outboundType,
                  rule: shown[i].rule,
                  network: shown[i].network,
                  uplinkBytes: shown[i].uplinkBytes,
                  downlinkBytes: shown[i].downlinkBytes,
                  since: shown[i].since,
                  chain: shown[i].chain,
                  origin: shown[i].origin,
                ),
              ),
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
                            shown[i].host.isEmpty
                                ? context.pick('未知目标', 'Unknown target')
                                : shown[i].host,
                            style: AppText.of(context)
                                .bodySmall(context.palette.textPrimary)
                                .copyWith(fontWeight: FontWeight.w600),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            <String>[
                              _originLabel(context, shown[i].origin),
                              context.pick(
                                  '经 ${shown[i].outbound.isEmpty ? '未知出口' : shown[i].outbound}',
                                  'via ${shown[i].outbound.isEmpty ? 'unknown' : shown[i].outbound}'),
                              if (shown[i].rule.isNotEmpty) shown[i].rule,
                              context.pick(
                                  '${two(shown[i].closedAt.hour)}:${two(shown[i].closedAt.minute)}:${two(shown[i].closedAt.second)} 关闭 · 持续 ${formatDuration(shown[i].closedAt.difference(shown[i].since).inSeconds)}',
                                  'closed ${two(shown[i].closedAt.hour)}:${two(shown[i].closedAt.minute)}:${two(shown[i].closedAt.second)} · ${formatDuration(shown[i].closedAt.difference(shown[i].since).inSeconds)}'),
                            ].join(' · '),
                            style: AppText.of(context).caption(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Text(_bytes(shown[i].totalBytes),
                        style: AppText.of(context).mono(size: 13)),
                  ],
                ),
              ),
            ),
            if (i != shown.length - 1)
              Divider(height: 1, color: context.palette.border),
          ],
        _expandRow(
          shown: shown.length,
          total: filtered.length,
          pageSize: _connPage,
          onMore: () => setState(() => _closedCap += _connPage),
          onCollapse: () => setState(() => _closedCap = _connPage),
        ),
      ],
    );
  }

  Widget _connectionRow(BuildContext context, ActiveConnection conn) {
    String two(int v) => v.toString().padLeft(2, '0');
    final String started = '${two(conn.since.hour)}:${two(conn.since.minute)}:'
        '${two(conn.since.second)}';
    final String outbound =
        conn.outbound.isEmpty ? context.tr('未知出口') : conn.outbound;
    return InkWell(
      key: ValueKey<String>(
          'conn-${conn.id.isNotEmpty ? conn.id : '${conn.host}@${conn.since}'}'),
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
                    conn.host.isEmpty
                        ? context.pick('未知目标', 'Unknown target')
                        : conn.host,
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    <String>[
                      _originLabel(context, conn.origin),
                      if (conn.network.isNotEmpty) conn.network.toUpperCase(),
                      context.pick('经 $outbound', 'via $outbound'),
                      if (conn.rule.isNotEmpty) conn.rule,
                      context.pick('$started 开始', 'since $started'),
                      if (conn.totalBytes >= 10 * 1024 * 1024)
                        context.pick('大流量', 'heavy'),
                      if (DateTime.now().difference(conn.since).inMinutes >= 30)
                        context.pick('长连接', 'long-lived'),
                    ].join(' · '),
                    style: AppText.of(context).caption(),
                    maxLines: 2,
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
  // Fields come from the kernel connection event, including the
  // source app/process the kernel resolved (find_process); an
  // owner the kernel could not identify stays 未识别， never
  // guessed.
  // ------------------------------------------------------------------
  void _showConnectionSheet(BuildContext context, ActiveConnection conn) {
    // Live sheet: rows re-derive from the engine on every tick.
    // If the connection closes while open, the last snapshot stays
    // visible and is labelled as such instead of freezing silently.
    _showSheet(
      context,
      builder: (BuildContext sheetContext) {
        final ActiveConnection? live = engine.activeConnectionList
            .where((ActiveConnection c) => conn.id.isNotEmpty
                ? c.id == conn.id
                : c.host == conn.host && c.since == conn.since)
            .firstOrNull;
        final ActiveConnection shown = live ?? conn;
        final (String ip, String port) = splitDestination(shown.destination);
        final int seconds =
            DateTime.now().difference(shown.since).inSeconds.clamp(0, 1 << 31);
        String two(int v) => v.toString().padLeft(2, '0');
        final String started = '${shown.since.year}-${two(shown.since.month)}-'
            '${two(shown.since.day)} ${two(shown.since.hour)}:'
            '${two(shown.since.minute)}:${two(shown.since.second)}';
        String pick(String zh, String en) => sheetContext.pick(zh, en);
        final List<(String, String)> rows = <(String, String)>[
          (
            pick('域名', 'Domain'),
            shown.domain.isEmpty
                ? pick('未嗅探到（按 IP 连接）', 'Not sniffed (IP connection)')
                : shown.domain
          ),
          (
            pick('目标 IP', 'Target IP'),
            ip.isEmpty ? pick('未上报', 'Not reported') : ip
          ),
          (
            pick('端口', 'Port'),
            port.isEmpty ? pick('未上报', 'Not reported') : port
          ),
          (
            pick('协议', 'Protocol'),
            shown.network.isEmpty
                ? pick('未上报', 'Not reported')
                : shown.network.toUpperCase()
          ),
          (
            pick('出口', 'Exit'),
            shown.outbound.isEmpty
                ? pick('未知出口', 'Unknown exit')
                : '${shown.outbound}'
                    '${shown.outboundType.isEmpty ? '' : '（${shown.outboundType}）'}'
          ),
          (
            pick('命中规则', 'Matched rule'),
            shown.rule.isEmpty
                ? pick('未标注（兜底或未上报）', 'Unlabelled (fallback or unreported)')
                : shown.rule
          ),
          (pick('下载', 'Download'), _bytes(shown.downlinkBytes)),
          (pick('上传', 'Upload'), _bytes(shown.uplinkBytes)),
          (pick('合计', 'Total'), _bytes(shown.totalBytes)),
          (pick('开始时间', 'Started'), started),
          (pick('持续时长', 'Duration'), formatDuration(seconds)),
          (
            pick('来源应用', 'Source app'),
            '${_originTitle(sheetContext, shown.origin)}'
                '（${_originDetail(sheetContext, shown.origin)}）'
          ),
          if (shown.origin.packageNames.isNotEmpty)
            (pick('包名', 'Package'), shown.origin.packageNames.join(', ')),
          (
            pick('入口', 'Inbound'),
            shown.origin.inbound.isEmpty
                ? pick('未上报', 'Not reported')
                : '${shown.origin.inbound}'
                    '${shown.origin.inboundType.isEmpty ? '' : '（${shown.origin.inboundType}）'}'
          ),
          (
            pick('来源地址', 'Source address'),
            shown.origin.sourceAddress.isEmpty
                ? pick('未上报', 'Not reported')
                : shown.origin.sourceAddress
          ),
          if (shown.origin.user.isNotEmpty)
            (pick('入站用户', 'Inbound user'), shown.origin.user),
          if (shown.origin.processId != 0 ||
              shown.origin.processUserId != 0 ||
              shown.origin.processPath.isNotEmpty)
            (
              pick('进程', 'Process'),
              <String>[
                if (shown.origin.processId != 0)
                  'PID ${shown.origin.processId}',
                if (shown.origin.processUserId != 0)
                  'UID ${shown.origin.processUserId}',
                if (shown.origin.processUserName.isNotEmpty)
                  shown.origin.processUserName,
                if (shown.origin.processPath.isNotEmpty)
                  shown.origin.processPath,
              ].join(' · ')
            ),
          (
            pick('连接 ID', 'Connection ID'),
            shown.id.isEmpty ? pick('未上报', 'Not reported') : shown.id
          ),
        ];
        return (
          title: sheetContext.tr('连接详情'),
          subtitle:
              shown.host.isEmpty ? pick('未知目标', 'Unknown target') : shown.host,
          children: <Widget>[
            Row(
              children: <Widget>[
                StatusDot(
                  color: live != null
                      ? context.palette.success
                      : AppColors.neutral,
                  size: 8,
                ),
                const SizedBox(width: AppSpacing.s6),
                Expanded(
                  child: Text(
                    live != null
                        ? pick('实时更新中', 'Updating live')
                        : pick('连接已关闭，以下为关闭前快照',
                            'Connection closed; snapshot from before it closed'),
                    style: AppText.of(sheetContext).caption().copyWith(
                          fontWeight: FontWeight.w600,
                          color: live != null
                              ? context.palette.success
                              : sheetContext.palette.textSecondary,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            for (final (String label, String value) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    // Flexible label column (was fixed 84px, which
                    // squeezed values at 320px / 2x English).
                    Flexible(
                      flex: 2,
                      child: Text(label,
                          style: AppText.of(sheetContext).caption()),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      flex: 3,
                      child: SelectableText(
                        value,
                        style: AppText.of(sheetContext)
                            .bodySmall(sheetContext.palette.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.md),
            Text(
              pick(
                '出口为内核上报的 outbound 标签（池名或节点名）。',
                'The exit is the outbound tag reported by the core '
                    '(pool or node name).',
              ),
              style: AppText.of(sheetContext).caption(),
            ),
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(
                  text: rows
                      .map(((String, String) r) => '${r.$1}: ${r.$2}')
                      .join('\n'),
                ));
                if (sheetContext.mounted) {
                  showSkySnackBar(sheetContext,
                      pick('连接详情已复制', 'Connection details copied'));
                }
              },
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: Text(pick('复制详情', 'Copy details')),
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: shown.host.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(
                                ClipboardData(text: shown.host));
                            if (sheetContext.mounted) {
                              showSkySnackBar(
                                  sheetContext, pick('域名已复制', 'Host copied'));
                            }
                          },
                    icon: const Icon(Icons.content_copy_outlined, size: 18),
                    label: Text(pick('复制域名', 'Copy host')),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        widget.onSimulateDomain == null || shown.domain.isEmpty
                            ? null
                            : () {
                                Navigator.of(sheetContext).pop();
                                widget.onSimulateDomain!(shown.domain);
                              },
                    icon: const Icon(Icons.travel_explore_outlined, size: 18),
                    label: Text(pick('匹配模拟', 'Simulate')),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  void _showDestinationSheet(BuildContext context, SessionDestination dest) {
    // Live sheet: session totals + live/closed connections for
    // this host recompute per tick.
    _showSheet(
      context,
      builder: (BuildContext sheetContext) {
        final SessionDestination current = engine.sessionDestinations
                .where((SessionDestination d) => d.host == dest.host)
                .firstOrNull ??
            dest;
        final List<ActiveConnection> conns = engine.activeConnectionList
            .where((ActiveConnection c) => _destinationHost(c) == dest.host)
            .toList()
          ..sort((ActiveConnection x, ActiveConnection y) =>
              y.totalBytes.compareTo(x.totalBytes));
        final List<ClosedConnection> closed = engine.recentClosedConnections
            .where((ClosedConnection c) =>
                c.host.toLowerCase() == dest.host ||
                _destinationHost(ActiveConnection(
                      id: c.id,
                      domain: c.domain,
                      destination: c.destination,
                      outbound: c.outbound,
                      outboundType: c.outboundType,
                      rule: c.rule,
                      network: c.network,
                      uplinkBytes: c.uplinkBytes,
                      downlinkBytes: c.downlinkBytes,
                      since: c.since,
                    )) ==
                    dest.host)
            .take(5)
            .toList();
        String two(int v) => v.toString().padLeft(2, '0');
        return (
          title: dest.host,
          subtitle: sheetContext.pick(
            '本次会话 ${current.connections} 条连接 · 合计 ${_bytes(current.totalBytes)}'
                '（↓ ${_bytes(current.downlinkBytes)} ↑ ${_bytes(current.uplinkBytes)}）'
                ' · 活跃 ${conns.length} · 最后活跃 ${two(current.lastActiveAt.hour)}:${two(current.lastActiveAt.minute)}:${two(current.lastActiveAt.second)}',
            '${current.connections} this session · ${_bytes(current.totalBytes)} total'
                ' · ${conns.length} live',
          ),
          children: <Widget>[
            if (current.sourceApps.isNotEmpty)
              Text(
                sheetContext.pick(
                  '来源 ${current.sourceApps.map((ConnectionOrigin o) => _originLabel(sheetContext, o)).join('、')}',
                  'From ${current.sourceApps.map((ConnectionOrigin o) => _originLabel(sheetContext, o)).join(', ')}',
                ),
                style: AppText.of(sheetContext).caption(),
              ),
            if (current.outbounds.isNotEmpty)
              Text(
                sheetContext.pick('经 ${current.outbounds.join('、')}',
                    'via ${current.outbounds.join(', ')}'),
                style: AppText.of(sheetContext).caption(),
              ),
            const SizedBox(height: AppSpacing.sm),
            if (conns.isEmpty)
              Text(
                sheetContext.pick('当前无活动连接（会话累计仍保留）。',
                    'No live connections now (session total kept).'),
                style: AppText.of(sheetContext).bodySmall(),
              )
            else
              for (final ActiveConnection conn in conns)
                _connectionRow(sheetContext, conn),
            if (closed.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                sheetContext.pick('最近已关闭', 'Recently closed'),
                style: AppText.of(sheetContext)
                    .bodySmall(sheetContext.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              for (final ClosedConnection c in closed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '${two(c.closedAt.hour)}:${two(c.closedAt.minute)}:${two(c.closedAt.second)} · '
                          '${_originLabel(sheetContext, c.origin)} · '
                          '${c.outbound.isEmpty ? sheetContext.tr('未知出口') : c.outbound}',
                          style: AppText.of(sheetContext).caption(),
                        ),
                      ),
                      Text(_bytes(c.totalBytes),
                          style: AppText.of(sheetContext).mono(size: 12)),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(
                  text: <String>[
                    '${sheetContext.pick('目的地', 'Destination')}: ${dest.host}',
                    '${sheetContext.pick('来源', 'Source')}: '
                        '${current.sourceApps.isEmpty ? sheetContext.pick('未识别', 'Unidentified') : current.sourceApps.map((ConnectionOrigin o) => '${_originTitle(sheetContext, o)}（${_originDetail(sheetContext, o)}）').join('、')}',
                    '${sheetContext.pick('连接', 'Connections')}: ${current.connections}'
                        '（${sheetContext.pick('活跃', 'live')} ${conns.length}）',
                    '${sheetContext.pick('合计', 'Total')}: ${_bytes(current.totalBytes)}'
                        '（↓ ${_bytes(current.downlinkBytes)} ↑ ${_bytes(current.uplinkBytes)}）',
                    if (current.outbounds.isNotEmpty)
                      '${sheetContext.pick('出口', 'Exit')}: ${current.outbounds.join(', ')}',
                  ].join('\n'),
                ));
                if (sheetContext.mounted) {
                  showSkySnackBar(
                      sheetContext,
                      sheetContext.pick(
                          '目的地详情已复制', 'Destination details copied'));
                }
              },
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: Text(sheetContext.pick('复制详情', 'Copy details')),
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: dest.host));
                      if (sheetContext.mounted) {
                        showSkySnackBar(sheetContext,
                            sheetContext.pick('域名已复制', 'Host copied'));
                      }
                    },
                    icon: const Icon(Icons.content_copy_outlined, size: 18),
                    label: Text(sheetContext.pick('复制域名', 'Copy host')),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: widget.onSimulateDomain == null
                        ? null
                        : () {
                            Navigator.of(sheetContext).pop();
                            widget.onSimulateDomain!(dest.host);
                          },
                    icon: const Icon(Icons.travel_explore_outlined, size: 18),
                    label: Text(sheetContext.pick('匹配模拟', 'Simulate')),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  /// Bottom sheet whose content re-derives from the engine on
  /// every notify (the sheet is its own route, so the page's
  /// rebuilds never reach it without this listener).
  void _showSheet(
    BuildContext context, {
    required ({String title, String? subtitle, List<Widget> children}) Function(
            BuildContext context)
        builder,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return ListenableBuilder(
          listenable: engine,
          builder: (BuildContext context, Widget? child) {
            final ({
              String title,
              String? subtitle,
              List<Widget> children
            }) content = builder(context);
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
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: context.palette.border,
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Text(
                        content.title,
                        style: AppText.of(context)
                            .pageTitle()
                            .copyWith(fontSize: AppType.metric),
                      ),
                      if (content.subtitle != null) ...<Widget>[
                        const SizedBox(height: AppSpacing.xxs),
                        Text(content.subtitle!,
                            style: AppText.of(context).bodySmall()),
                      ],
                      const SizedBox(height: AppSpacing.md),
                      ...content.children,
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

  Widget _emptyRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.md, horizontal: AppSpacing.sm),
      child: Column(
        children: <Widget>[
          Container(
            width: 40,
            height: 40,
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
  Widget _byPolicyContent(BuildContext context) {
    final List<OutboundHits> hits = engine.outboundHits;
    final List<PolicyTrafficRow> rows = policyTrafficRows(hits, engine.profile);
    final List<PolicyTrafficRow> hitRowsSorted =
        rows.where((PolicyTrafficRow r) => r.hasHits).toList();
    final bool stale =
        _orderStale('policy', hitRowsSorted, (PolicyTrafficRow r) => r.title);
    final List<PolicyTrafficRow> hitRows =
        _stabilize('policy', hitRowsSorted, (PolicyTrafficRow r) => r.title);
    final List<PolicyTrafficRow> zeroRows =
        rows.where((PolicyTrafficRow r) => !r.hasHits).toList();
    final int maxHitBytes = hitRows.fold(
        0, (int a, PolicyTrafficRow r) => a > r.totalBytes ? a : r.totalBytes);
    return rows.isEmpty
        ? Text(
            context.pick('当前方案没有策略。到「策略」页添加后，这里会逐条列出。',
                'No policies in this profile yet. Add some on the Strategy page.'),
            style: AppText.of(context).bodySmall(),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // 横向条形排行：有命中的按流量降序，行为配色
              // （代理蓝 / 直连绿 / 拦截红）；无命中只汇总一行。
              if (hitRows.length > 1) _stableOrderRow(context, 'policy', stale),
              for (final PolicyTrafficRow row in hitRows)
                _policyBarRow(context, row, maxHitBytes),
              if (zeroRows.isNotEmpty) ...<Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s6),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          context.pick(
                            '${zeroRows.length} 条策略本次会话无命中'
                                '${zeroRows.any((PolicyTrafficRow r) => r.logHitsOff) ? '（含已关闭记录命中）' : ''}',
                            '${zeroRows.length} policies with no hits this session'
                                '${zeroRows.any((PolicyTrafficRow r) => r.logHitsOff) ? ' (incl. hit-recording off)' : ''}',
                          ),
                          style: AppText.of(context).caption(),
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() =>
                            _zeroPoliciesExpanded = !_zeroPoliciesExpanded),
                        child: Text(_zeroPoliciesExpanded
                            ? context.pick('收起', 'Show less')
                            : context.pick('展开', 'Show')),
                      ),
                    ],
                  ),
                ),
                if (_zeroPoliciesExpanded)
                  for (final PolicyTrafficRow row in zeroRows)
                    _policyBarRow(context, row, maxHitBytes),
              ],
              const SizedBox(height: AppSpacing.sm),
              Text(
                hits.isEmpty
                    ? (engine.connected
                        ? context.pick('等待连接事件上报；命中后按真实字节与连接数显示，不做估算。',
                            'Waiting for connection events; real bytes and counts only, no estimates.')
                        : context.pick('连接并产生流量后按真实命中显示；无数据时以「—」标注，不做估算。',
                            'Real hits appear after connecting; no estimates.'))
                    : context.pick(
                        '命中只能定位到出口：多条策略共用同一出口时合并一行，'
                            '不硬拆到单条策略；关闭「记录命中」的策略不计入。',
                        'Hits locate the exit only: policies sharing an exit '
                            'stay merged, never split by guesswork.'),
                style: AppText.of(context).caption(),
              ),
            ],
          );
  }

  Widget _policyBarRow(
      BuildContext context, PolicyTrafficRow row, int maxBytes) {
    final Color color = switch (row.actionType) {
      FlowActionType.route => AppColors.accentBlue,
      FlowActionType.direct => context.palette.success,
      FlowActionType.reject || FlowActionType.block => context.palette.danger,
      FlowActionType.dns => context.palette.warning,
      null => AppColors.neutral,
    };
    final double ratio = maxBytes == 0 ? 0 : row.totalBytes / maxBytes;
    return Padding(
      key: ValueKey<String>('policy-${row.title}'),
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
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ),
              Text(
                  '${_bytes(row.totalBytes)} · ${row.connections} ${context.pick('连接', 'conns')}',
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
          Text(row.subtitle, style: AppText.of(context).caption()),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Rule ranking (detail segment): hits aggregated by matched rule.
  // ------------------------------------------------------------------
  Widget _ruleRankingContent(BuildContext context) {
    final List<RuleHitData> sorted = ruleRankingFromHits(engine.outboundHits);
    final bool stale = _orderStale('rules', sorted, (RuleHitData r) => r.rule);
    final List<RuleHitData> rules =
        _stabilize('rules', sorted, (RuleHitData r) => r.rule);
    final List<RuleHitData> shown = rules.take(_rulesCap).toList();
    final int maxBytes =
        rules.fold(0, (int a, RuleHitData r) => a > r.bytes ? a : r.bytes);
    return rules.isEmpty
        ? _emptyRow(
            context,
            icon: Icons.rule_outlined,
            title: context.pick('暂无规则命中', 'No rule hits yet'),
            detail: engine.connected
                ? context.pick('等待连接事件上报；命中后这里会按规则排行。',
                    'Waiting for connection events; rules rank here once hit.')
                : context.pick('连接并产生流量后，这里会按命中规则排行。',
                    'Connect and generate traffic to rank matched rules.'),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (rules.length > 1) _stableOrderRow(context, 'rules', stale),
              for (int i = 0; i < shown.length; i++)
                Padding(
                  key: ValueKey<String>('rule-${shown[i].rule}'),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s6),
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
                            child: Text(
                                shown[i].rule == '未标注规则'
                                    ? context.pick('未标注规则', 'Unlabelled rule')
                                    : shown[i].rule,
                                style: AppText.of(context)
                                    .bodySmall(context.palette.textPrimary)
                                    .copyWith(fontWeight: FontWeight.w600),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis),
                          ),
                          Text(
                              '${_bytes(shown[i].bytes)} · ${shown[i].connections} ${context.pick('连接', 'conns')}',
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
                                : (shown[i].bytes / maxBytes).clamp(0.02, 1.0),
                            minHeight: 6,
                            backgroundColor: context.palette.surfaceMuted,
                            color: AppColors.accentViolet,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              _expandRow(
                shown: shown.length,
                total: rules.length,
                pageSize: _rulesPage,
                onMore: () => setState(() => _rulesCap += _rulesPage),
                onCollapse: () => setState(() => _rulesCap = _rulesPage),
              ),
            ],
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

/// One insights card listening to the engine on its own: rebuilds
/// only when [signature] changes, and paints inside a
/// [RepaintBoundary] so neighbouring cards never repaint with it.
/// Parent rebuilds (range/detail/search changes) still flow
/// through normally via didUpdateWidget.
class _EngineCard extends StatefulWidget {
  const _EngineCard({
    required this.engine,
    required this.signature,
    required this.builder,
    this.active = true,
  });

  final EngineController engine;
  final String Function() signature;
  final Widget Function(BuildContext context) builder;

  /// False while the insights tab is offstage: signature
  /// walks are skipped; activation re-snapshots + rebuilds.
  final bool active;

  @override
  State<_EngineCard> createState() => _EngineCardState();
}

class _EngineCardState extends State<_EngineCard> {
  late String _signature;

  @override
  void initState() {
    super.initState();
    // Capture eagerly: a lazy `late` initializer would first run
    // inside _onEngineChanged, snapshot the already-changed
    // signature, and swallow that first change (e.g. the first
    // traffic frame flipping 等待内核上报 to the true-zero copy).
    _signature = widget.signature();
    widget.engine.addListener(_onEngineChanged);
  }

  @override
  void didUpdateWidget(_EngineCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.engine, widget.engine)) {
      oldWidget.engine.removeListener(_onEngineChanged);
      widget.engine.addListener(_onEngineChanged);
    }
    _signature = widget.signature();
  }

  void _onEngineChanged() {
    if (!widget.active) return;
    final String next = widget.signature();
    if (next == _signature) return;
    _signature = next;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.engine.removeListener(_onEngineChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: widget.builder(context));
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
/// Compiler outbound tags (chain heads) are: pool name for route
/// policies, `<policy>出口` for a selector-clone policy,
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
    // Second-hop / selector-clone tags name their policy directly.
    FlowPolicy? secondHop;
    for (final FlowPolicy p in profile.policies) {
      if (outbound == '${p.name}二跳' || outbound == '${p.name}出口') {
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
      // Policies with a selector clone / second hop report under
      // their own head tag, not the pool's, so they are not part
      // of this shared group.
      final List<FlowPolicy> bound = profile.policies
          .where((FlowPolicy p) =>
              p.action.type == FlowActionType.route &&
              p.poolId == pool.id &&
              policyOutboundTagLabel(profile, p) == pool.name)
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
    final String target = switch (policy.action.type) {
      FlowActionType.route => poolDisplayName(profile, policy.poolId),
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
    final String target = switch (policy.action.type) {
      FlowActionType.route => poolDisplayName(profile, policy.poolId),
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
  const _AreaPainter({
    required this.bars,
    required this.palette,
    this.selectedIndex,
  });

  final List<(double, double)> bars;
  final SkyPalette palette;
  final int? selectedIndex;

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
      Paint()..color = palette.success.withValues(alpha: 0.35),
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
    // Selected bar marker (tap-to-inspect).
    final int? sel = selectedIndex;
    if (sel != null && sel >= 0 && sel < bars.length) {
      final double x = xOf(sel);
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = palette.warning.withValues(alpha: 0.7)
          ..strokeWidth = 1.5,
      );
      canvas.drawCircle(
        Offset(x, yOf(bars[sel].$1 + bars[sel].$2)),
        5,
        Paint()..color = palette.warning,
      );
      canvas.drawCircle(
        Offset(x, yOf(bars[sel].$1 + bars[sel].$2)),
        5,
        Paint()
          ..color = palette.surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
    // Peak marker.
    final Offset peak =
        Offset(xOf(peakIndex), yOf(bars[peakIndex].$1 + bars[peakIndex].$2));
    canvas.drawCircle(peak, 5, Paint()..color = palette.warning);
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
      oldDelegate.bars != bars ||
      oldDelegate.palette != palette ||
      oldDelegate.selectedIndex != selectedIndex;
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
