import 'dart:async';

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
import '../widgets/card_style_picker.dart';
import '../widgets/card_system.dart';
import '../widgets/status_dot.dart';

/// 洞察 — 一张区块卡：谁在走哪条路（目的地 / 按应用 / 连接）。
/// 套首页卡规矩（一壳一头三问四字段一钮不重复）：默认折叠
/// 只留真实摘要，展开完整内容原样，条目行不套。
/// 结论条、会话去向、流量历史已删（首页与策略页有替代），
/// 只保留订阅额度警告小字。行左侧色条标去向：紫代理、
/// 蓝直连、红拦截、橙 DNS、灰未知。
///
/// 口径：本次会话累计（连接关闭后仍计入排行）、已关闭保留
/// 最近 500 条默认折叠、内核停止即清空不落盘。排序可选
/// 流量 / 时间 / 连接数 / 名称与方向，顺序冻结、重排才刷新。
/// Prefill for 策略 → 新建规则 from an insight detail sheet:
/// exactly one of [domain] / [packageName] is set.
typedef InsightRulePrefill = ({
  String? domain,
  String? packageName,
  String? name
});

/// Which 洞察 tab an external jump (e.g. from 首页 / 策略） opens.
enum InsightsOpenTarget { destinations, apps, connections }

/// External jump request: open [target] with the shared route
/// filter preset to [decision] (null clears the filter). Pair
/// with a bumped `openRequestId` so repeat jumps to the same
/// target re-apply.
typedef InsightsOpenRequest = ({
  InsightsOpenTarget target,
  DecisionKind? decision
});

/// Batch prefill for 策略 → 新建规则 from 洞察 multi-select:
/// every selected destination host (domains and public IPs —
/// IPs ride in [domains] exactly like the single-add prefill,
/// the strategy side classifies them into IP conditions) plus
/// every selected app package. Already-covered entries are
/// filtered out before this is handed over.
typedef InsightRuleBatchPrefill = ({
  List<String> domains,
  List<String> packageNames,
  String? name
});

class InsightsPage extends StatefulWidget {
  const InsightsPage({
    super.key,
    required this.engine,
    this.controller,
    this.onSimulateDomain,
    this.onAddRule,
    this.onAddRules,
    this.openRequest,
    this.openRequestId = 0,
    this.active = true,
  });

  final EngineController engine;

  /// Subscription quota source for the near-expiry /
  /// near-exhaustion warning line (null in tests).
  final AppController? controller;

  /// Jump to 策略 → 链路追踪 with this domain prefilled.
  final ValueChanged<String>? onSimulateDomain;

  /// Jump to 策略 → 新建规则 with domain/app prefilled.
  final ValueChanged<InsightRulePrefill>? onAddRule;

  /// Jump to 策略 → 新建规则 with a multi-select batch prefilled.
  final ValueChanged<InsightRuleBatchPrefill>? onAddRules;

  /// External jump: tab + shared route filter to apply on
  /// init and whenever [openRequestId] (or the request itself)
  /// changes. A steady request never re-applies over the
  /// user's own tab/filter changes.
  final InsightsOpenRequest? openRequest;
  final int openRequestId;

  /// False while another tab is in front (IndexedStack keeps
  /// this page mounted): cards skip their per-notify signature
  /// walks (hits/connections/destinations) until activation.
  final bool active;

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

enum _Detail { destinations, apps, connections }

enum _SortKind { traffic, time, connections, name }

/// 通用筛选：流量区间（会话累计 / 单连接总流量）。
enum _TrafficRange { small, medium, large }

/// 通用筛选：活跃状态。目的地 / 按应用看 liveConnections，
/// 连接看活跃列表 vs 已关闭列表。
enum _ActivityFilter { live, ended }

/// 通用筛选：最近活跃窗口（相对现在；活跃连接视为刚刚活跃）。
enum _RecencyFilter { minute1, minute5, minute30, older }

/// 目的地专属筛选：目的地类型。
enum _DestKindFilter { domain, publicIp, lanIp, internalName }

class _InsightsPageState extends State<InsightsPage> {
  EngineController get engine => widget.engine;

  /// Connected but the kernel has not reported a traffic/status
  /// frame for this session yet: zeros on this page are
  /// "unknown" (stats subscription not delivering), not "no
  /// traffic", and the copy must say so.
  bool get _awaitingTrafficReport =>
      engine.connected && !engine.insights.trafficReported;
  _Detail _detail = _Detail.destinations;
  _SortKind _sort = _SortKind.traffic;
  bool _sortAscending = false;
  bool _closedExpanded = false;

  // One shared search across 目的地/按应用/连接: switching tabs
  // keeps the query instead of each tab remembering its own.
  final TextEditingController _connSearch = TextEditingController();
  String _connQuery = '';
  // Paged caps: expanding grows the list one page at a time
  // instead of rendering hundreds of rows in one frame.
  static const int _destPage = 8;
  static const int _connPage = 10;
  int _destCap = _destPage;
  int _appCap = _destPage;
  int _connCap = _connPage;
  int _closedCap = _connPage;

  /// Shared route filter across 目的地 / 按应用 / 连接： set by
  /// tapping a 会话去向占比 segment (tap again to clear), by an
  /// external [InsightsOpenRequest], or by the connection
  /// filter chips — one value, every tab honours it.
  DecisionKind? _connDecisionFilter;
  String _connProtocolFilter = '';

  // Unified filter panel state (one entry under the tab
  // capsule for all three tabs). Generic group applies to
  // every tab; the per-tab group is remembered per tab so
  // switching away and back keeps that tab's own filters.
  _TrafficRange? _trafficRange;
  _ActivityFilter? _activityFilter;
  _RecencyFilter? _recencyFilter;
  _DestKindFilter? _destKindFilter;
  String? _destSourceAppKey;
  String? _destPoolFilter;
  ConnectionSourceKind? _appSourceKindFilter;
  String? _appPoolFilter;

  /// null = no rule filter; '' = connections with no rule
  /// recorded. Same convention for [_connExitFilter] ('' =
  /// unknown exit).
  String? _connRuleFilter;
  String? _connExitFilter;

  // Per-build snapshot + filter/sort caches: the engine
  // getters rebuild and re-sort their lists on every access,
  // so one build reads each list once and the summary row,
  // tab counts and tab content share the same filtered /
  // sorted results instead of recomputing them.
  int _buildGen = 0;
  int _snapGen = -1;
  List<SessionDestination> _snapDestinations = const <SessionDestination>[];
  List<SessionAppTraffic> _snapApps = const <SessionAppTraffic>[];
  List<ActiveConnection> _snapLive = const <ActiveConnection>[];
  List<ClosedConnection> _snapClosed = const <ClosedConnection>[];
  final Map<String, (String, Object)> _filterCache =
      <String, (String, Object)>{};

  /// Multi-select （目的地 / 按应用 long-press): selections from
  /// both tabs accumulate into one batch. Keys are destination
  /// hosts / app origin keys, so live re-sorts never lose them.
  bool _multiSelect = false;
  final Set<String> _selectedDestHosts = <String>{};
  final Set<String> _selectedAppKeys = <String>{};
  int get _selectedCount => _selectedDestHosts.length + _selectedAppKeys.length;
  bool _connFiltersExpanded = false;

  /// Frozen display order per list scope. Live data updates values
  /// in place but never re-sorts under the user's finger (a row
  /// jumping between touch-down and tap opens the wrong detail);
  /// new rows append, gone rows drop, and the 重排 button re-sorts
  /// on demand.
  final Map<String, List<String>> _stableOrders = <String, List<String>>{};
  final Set<String> _resortScopes = <String>{};

  @override
  void initState() {
    super.initState();
    _applyOpenRequest(widget.openRequest);
  }

  @override
  void didUpdateWidget(InsightsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.openRequestId != oldWidget.openRequestId ||
        widget.openRequest != oldWidget.openRequest) {
      _applyOpenRequest(widget.openRequest);
    }
  }

  /// Applies an external jump: target tab + shared route
  /// filter (a null decision clears it). Multi-select exits so
  /// the jump lands on a clean list. No setState: initState /
  /// didUpdateWidget both precede the build that shows it.
  void _applyOpenRequest(InsightsOpenRequest? request) {
    if (request == null) return;
    // A jump promises the requested rows: unfold the 现在 card
    // (persisted) instead of landing on its folded summary.
    _localNowCollapsed = false;
    widget.controller?.setInsightsNowCollapsed(false);
    _detail = switch (request.target) {
      InsightsOpenTarget.destinations => _Detail.destinations,
      InsightsOpenTarget.apps => _Detail.apps,
      InsightsOpenTarget.connections => _Detail.connections,
    };
    _connDecisionFilter = request.decision;
    // A jump lands on exactly the requested view: stale panel
    // filters from an earlier visit must not hide the rows
    // the jump promised.
    _connProtocolFilter = '';
    _trafficRange = null;
    _activityFilter = null;
    _recencyFilter = null;
    _destKindFilter = null;
    _destSourceAppKey = null;
    _destPoolFilter = null;
    _appSourceKindFilter = null;
    _appPoolFilter = null;
    _connRuleFilter = null;
    _connExitFilter = null;
    _connFiltersExpanded = false;
    _exitMultiSelect();
    _destCap = _destPage;
    _appCap = _destPage;
    _connCap = _connPage;
    _closedCap = _connPage;
  }

  void _exitMultiSelect() {
    _multiSelect = false;
    _selectedDestHosts.clear();
    _selectedAppKeys.clear();
  }

  @override
  void dispose() {
    _connSearch.dispose();
    super.dispose();
  }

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

  /// Every panel filter + search + sort in one string: the
  /// filter/sort cache key and part of the rebuild signature,
  /// so a filter change can never serve a stale cached list.
  String _filterStateKey() => <Object?>[
        _connDecisionFilter,
        _connProtocolFilter,
        _trafficRange,
        _activityFilter,
        _recencyFilter,
        _destKindFilter,
        _destSourceAppKey,
        _destPoolFilter,
        _appSourceKindFilter,
        _appPoolFilter,
        _connRuleFilter,
        _connExitFilter,
        _connQuery,
        _sort,
        _sortAscending,
      ].join('|');

  bool get _genericFilterActive =>
      _connDecisionFilter != null ||
      _connProtocolFilter.isNotEmpty ||
      _trafficRange != null ||
      _activityFilter != null ||
      _recencyFilter != null;

  /// Filters that can hide rows on the current tab (generic +
  /// this tab's own group). Other tabs' remembered filters do
  /// not count here.
  bool get _currentTabFilterActive =>
      _genericFilterActive ||
      switch (_detail) {
        _Detail.destinations => _destKindFilter != null ||
            _destSourceAppKey != null ||
            _destPoolFilter != null,
        _Detail.apps => _appSourceKindFilter != null || _appPoolFilter != null,
        _Detail.connections =>
          _connRuleFilter != null || _connExitFilter != null,
      };

  /// One filter mutation: reset paging and drop multi-select
  /// entries the new filters hide, so 批量加入规则 only ever
  /// contains rows visible under the current filter/search.
  void _applyFilterChange(VoidCallback mutate) {
    setState(() {
      mutate();
      _destCap = _destPage;
      _appCap = _destPage;
      _connCap = _connPage;
      _closedCap = _connPage;
      _pruneSelectionToVisible();
    });
  }

  void _clearAllFilters({bool clearSearch = false}) {
    _applyFilterChange(() {
      _connDecisionFilter = null;
      _connProtocolFilter = '';
      _trafficRange = null;
      _activityFilter = null;
      _recencyFilter = null;
      _destKindFilter = null;
      _destSourceAppKey = null;
      _destPoolFilter = null;
      _appSourceKindFilter = null;
      _appPoolFilter = null;
      _connRuleFilter = null;
      _connExitFilter = null;
      _closedExpanded = false;
      if (clearSearch) {
        _connQuery = '';
        _connSearch.clear();
      }
    });
  }

  /// Drops selected destinations/apps that the current
  /// filter/search no longer shows. "Visible" is the filtered
  /// result set; paging （显示更多/收起） never prunes a pick.
  void _pruneSelectionToVisible() {
    if (_selectedDestHosts.isNotEmpty) {
      final Set<String> visible =
          _filterDestinations(engine.sessionDestinations)
              .map((SessionDestination d) => d.host)
              .toSet();
      _selectedDestHosts.removeWhere((String h) => !visible.contains(h));
    }
    if (_selectedAppKeys.isNotEmpty) {
      final Set<String> visible = _filterApps(engine.sessionAppTraffic)
          .map((SessionAppTraffic a) => a.origin.key)
          .toSet();
      _selectedAppKeys.removeWhere((String k) => !visible.contains(k));
    }
  }

  /// Reads each engine list once per build generation; the
  /// getters rebuild + re-sort on every access, so tab counts,
  /// the filter summary and the tab content must share one
  /// snapshot instead of each paying for its own.
  void _ensureSnapshot() {
    if (_snapGen == _buildGen) return;
    _snapGen = _buildGen;
    _snapDestinations = engine.sessionDestinations;
    _snapApps = engine.sessionAppTraffic;
    _snapLive = engine.activeConnectionList;
    _snapClosed = engine.recentClosedConnections;
  }

  /// Filtered+sorted list cache for one build generation:
  /// the summary row (X/Y) and the tab content ask for the
  /// same list, so it is computed once. A new build (engine
  /// tick or filter change) bumps the generation / state key
  /// and recomputes.
  T _cachedList<T>(String slot, T Function() compute) {
    final String key = '$_buildGen|${_filterStateKey()}';
    final (String, Object)? hit = _filterCache[slot];
    if (hit != null && hit.$1 == key) return hit.$2 as T;
    final T value = compute();
    _filterCache[slot] = (key, value as Object);
    return value;
  }

  // Cheap change signatures so an engine tick only rebuilds the
  // cards whose data actually moved (see _EngineCard).
  /// Byte totals are quantized to 8 KB buckets: a traffic
  /// tick that only moves bytes inside one bucket does not
  /// repaint the card (row figures are rounded for display
  /// anyway), while structural changes — row counts, live
  /// counts, connection counts, identities — always do.
  static int _quantizedBytes(int bytes) => bytes >> 13;

  String _connSignature() {
    // Each getter rebuilds + re-sorts its list: read each once.
    final List<ActiveConnection> live = engine.activeConnectionList;
    final List<SessionDestination> destinations = engine.sessionDestinations;
    final List<SessionAppTraffic> apps = engine.sessionAppTraffic;
    final int closedCount = engine.recentClosedConnections.length;
    int bytes = 0;
    int hash = 0;
    for (final ActiveConnection c in live) {
      bytes += c.totalBytes;
      hash = Object.hash(
          hash, c.id, c.host, _quantizedBytes(c.totalBytes), c.origin.key);
    }
    int destBytes = 0;
    for (final SessionDestination d in destinations) {
      destBytes += d.totalBytes;
      hash = Object.hash(hash, d.host, _quantizedBytes(d.totalBytes),
          d.liveConnections, d.connections);
    }
    int appBytes = 0;
    for (final SessionAppTraffic a in apps) {
      appBytes += a.totalBytes;
      hash = Object.hash(hash, a.origin.key, _quantizedBytes(a.totalBytes),
          a.liveConnections, a.connections);
    }
    int hitBytes = 0;
    int hitConns = 0;
    for (final OutboundHits h in engine.outboundHits) {
      hitBytes += h.totalBytes;
      hitConns += h.connections;
      hash = Object.hash(
          hash, h.outbound, h.outboundType, _quantizedBytes(h.totalBytes));
    }
    // 已加规则 marks derive from the current profile's policy
    // conditions: a profile edit must repaint even when no
    // traffic moved.
    int profileHash = engine.profile.policies.length;
    for (final FlowPolicy policy in engine.profile.policies) {
      final FlowClass fc = policy.flowClass;
      profileHash = Object.hash(
        profileHash,
        fc.logic,
        fc.invert,
        fc.ipIsPrivate,
        Object.hashAll(fc.domains),
        Object.hashAll(fc.domainSuffixes),
        Object.hashAll(fc.domainKeywords),
        Object.hashAll(fc.domainRegexes),
        Object.hashAll(fc.ipCidrs),
        Object.hashAll(fc.packageNames),
      );
    }
    // Minute bucket: 最近活跃 windows re-evaluate as time
    // passes even when no traffic moves.
    final int minuteBucket =
        DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;
    return '${live.length}|${_quantizedBytes(bytes)}|'
        '${destinations.length}|${_quantizedBytes(destBytes)}|'
        '${apps.length}|${_quantizedBytes(appBytes)}|'
        '$closedCount|$hash|'
        '${_quantizedBytes(hitBytes)}|$hitConns|$profileHash|'
        '${engine.connected}|$_awaitingTrafficReport|$_detail|'
        '$_destCap|$_appCap|$_connCap|$_closedCap|'
        '${_filterStateKey()}|$_closedExpanded|$_connFiltersExpanded|'
        '$_multiSelect|$_selectedCount|$minuteBucket';
  }

  @override
  Widget build(BuildContext context) {
    // One card only; it listens on its own signature so a
    // traffic tick never repaints the whole page. In
    // multi-select a batch bar floats above the nav.
    return Stack(
      children: <Widget>[
        ListView(
          // pageBottom clears the 70px floating nav + its 10px gap;
          // the nav itself sits above the safe area, so the bottom
          // inset must be added or the last card slides under it on
          // gesture-bar devices.
          padding: EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.page,
            AppSpacing.page,
            AppSpacing.pageBottom +
                MediaQuery.viewPaddingOf(context).bottom +
                (_multiSelect ? 88 : 0),
          ),
          children: <Widget>[
            _header(context),
            _quotaLine(context),
            const SizedBox(height: AppSpacing.lg),
            _EngineCard(
              engine: engine,
              signature: _connSignature,
              active: widget.active,
              builder: _nowCard,
            ),
          ],
        ),
        if (_multiSelect)
          Positioned(
            left: AppSpacing.page,
            right: AppSpacing.page,
            bottom: context.bottomAboveFloatingNav,
            child: _multiSelectBar(context),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // The one card: destinations / apps / connections, counted
  // segments, shared search + sort, colour-coded route rows.
  // ------------------------------------------------------------------
  /// 洞察「现在」区块卡（首页卡规矩：一壳一头、三问四字段、
  /// 一钮、不重复）。同壳标题左、调色板+折叠胶囊右，副标题
  /// 不与摘要重复；默认折叠，摘要只答状态/对象/能做什么，
  /// 四个真实字段（状态 · 目的地 · 按应用 · 活跃连接），
  /// 右端唯一主操作是折叠胶囊本身；展开后完整内容原样
  /// （占比条 / 页签 / 筛选 / 搜索排序 / 条目行，条目卡不套
  /// 本规矩）。折叠状态持久化；外观跟随全局、洞察范围与
  /// 现在卡单卡覆盖走现有卡外观编辑。外部跳转（首页/策略）
  /// 落地即展开，不让跳转扑空。
  bool get _nowCollapsed =>
      widget.controller?.insightsNowCollapsed ?? _localNowCollapsed;
  bool _localNowCollapsed = true;

  void _setNowCollapsed(bool collapsed) {
    setState(() => _localNowCollapsed = collapsed);
    widget.controller?.setInsightsNowCollapsed(collapsed);
  }

  Widget _nowCard(BuildContext context) {
    // One snapshot per build: tab counts stay session totals
    // (never filtered counts) and share the lists the filter
    // summary and tab content read.
    _buildGen++;
    _ensureSnapshot();
    final List<String> options = <String>[
      context.pick('目的地 ${_snapDestinations.length}',
          'Destinations ${_snapDestinations.length}'),
      context.pick('按应用 ${_snapApps.length}', 'By app ${_snapApps.length}'),
      context.pick('连接 ${engine.activeConnections}',
          'Connections ${engine.activeConnections}'),
    ];
    final String status = _awaitingTrafficReport
        ? context.pick('等待上报', 'Awaiting report')
        : context.tr(engine.connected ? '已连接' : '未连接');
    // Folded summary: four real fields only （状态 / 目的地 /
    // 按应用 / 活跃连接）, key names never truncated.
    final Widget summary = Wrap(
      key: const ValueKey<String>('insights-now-summary'),
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      children: <Widget>[
        Text(status, style: AppText.of(context).bodySmall()),
        Text(
          context.pick('目的地 ${_snapDestinations.length}',
              '${_snapDestinations.length} destinations'),
          style: AppText.of(context).bodySmall(),
        ),
        Text(
          context.pick('按应用 ${_snapApps.length}', '${_snapApps.length} apps'),
          style: AppText.of(context).bodySmall(),
        ),
        Text(
          context.pick('活跃连接 ${engine.activeConnections}',
              '${engine.activeConnections} live'),
          style: AppText.of(context).bodySmall(),
        ),
      ],
    );
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // Scope label + 口径说明 live in the expanded body (the
        // header keeps only palette + fold capsule, and the
        // subtitle never duplicates the folded summary).
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                context.pick('本次会话', 'This session'),
                style: AppText.of(context).bodySmall(),
              ),
            ),
            IconButton(
              key: const ValueKey<String>('insights-now-about'),
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              tooltip: context.pick('口径说明', 'About these figures'),
              icon: const Icon(Icons.info_outline, size: 19),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (BuildContext dialogContext) => AlertDialog(
                  title:
                      Text(dialogContext.pick('口径说明', 'About these figures')),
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
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _decisionShareBar(context),
        const SizedBox(height: AppSpacing.md),
        SegmentedCapsule(
          options: options,
          selected: options[_detail.index],
          onSelected: (String label) => setState(() {
            _detail = _Detail.values[options.indexOf(label)];
          }),
        ),
        const SizedBox(height: AppSpacing.sm),
        // The one filter entry for all three tabs, directly
        // under the capsule: collapsed summary (active
        // filters + 显示 X/Y) expanding into the generic
        // group plus this tab's own group.
        _unifiedFilters(context),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Expanded(
              child: _searchField(
                controller: _connSearch,
                query: _connQuery,
                hint: context.pick('搜索域名、应用、出口', 'Search host, app, exit'),
                onChanged: (String v) =>
                    _applyFilterChange(() => _connQuery = v),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            _sortButton(context),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        switch (_detail) {
          _Detail.destinations => _destinationsContent(context),
          _Detail.apps => _appsContent(context),
          _Detail.connections => _connectionsContent(context),
        },
      ],
    );
    if (!context.hasCardStyleProvider) {
      // Plain shell (isolated embeds/tests): same 一头 shape —
      // title left, fold capsule right.
      return Container(
        key: const ValueKey<String>('insights-now-card'),
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.cardPadding),
        decoration: BoxDecoration(
          color: context.palette.surface,
          borderRadius: BorderRadius.circular(AppRadius.card),
          border: Border.all(color: context.palette.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    context.pick('现在', 'Now'),
                    style: AppText.of(context).sectionTitle().copyWith(
                        fontSize: AppType.subtitle,
                        fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton(
                  key: const ValueKey<String>('insights-now-fold'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: () => _setNowCollapsed(!_nowCollapsed),
                  child: Text(_nowCollapsed
                      ? context.pick('展开', 'Expand')
                      : context.pick('收起', 'Collapse')),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_nowCollapsed) summary else body,
          ],
        ),
      );
    }
    return SkyCard(
      key: const ValueKey<String>('insights-now-card'),
      style: context.resolvedCardStyle(
        scope: CardStyleScope.insights,
        slotId: 'insights.now',
      ),
      title: context.pick('现在', 'Now'),
      trailing: CardStyleEntryButton(
        slotId: 'insights.now',
        slotLabel: context.pick('洞察现在卡', 'Insights Now Card'),
        scope: CardStyleScope.insights,
        compact: true,
      ),
      collapsible: true,
      expanded: !_nowCollapsed,
      onExpansionChanged: (bool e) => _setNowCollapsed(!e),
      foldKey: const ValueKey<String>('insights-now-fold'),
      collapsedSummary: summary,
      ignoreFixedHeight: true,
      keepHeaderControlsInline: true,
      contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
      child: body,
    );
  }

  // ------------------------------------------------------------------
  // Route colour + sort helpers (shared by all three tabs).
  // ------------------------------------------------------------------
  Color _kindColor(BuildContext context, DecisionKind kind) => switch (kind) {
        DecisionKind.proxy => AppColors.catViolet,
        DecisionKind.direct => AppColors.catBlue,
        DecisionKind.block => context.palette.danger,
        DecisionKind.dns => context.palette.warning,
        DecisionKind.unknown => AppColors.neutral,
      };

  String _kindLabel(BuildContext context, DecisionKind kind) => switch (kind) {
        DecisionKind.proxy => context.pick('代理', 'Proxy'),
        DecisionKind.direct => context.tr('直连'),
        DecisionKind.block => context.tr('拦截'),
        DecisionKind.dns => 'DNS',
        DecisionKind.unknown => context.pick('未知去向', 'Unknown route'),
      };

  /// One kind when every exit agrees; mixed exits stay honestly
  /// unknown-grey instead of painting the row by its first exit.
  DecisionKind _kindOfOutbounds(List<String> outbounds) {
    if (outbounds.isEmpty) return DecisionKind.unknown;
    final Set<DecisionKind> kinds = <DecisionKind>{
      for (final String o in outbounds) _decisionKindOf(o, ''),
    };
    return kinds.length == 1 ? kinds.single : DecisionKind.unknown;
  }

  // ------------------------------------------------------------------
  // 会话去向占比条： decisionSlicesFromHits(engine.outboundHits)
  // at the card top. Only buckets with real recorded hits show
  // （代理/直连/未知为主；拦截/DNS only when the kernel actually
  // reported such an outbound). Tapping a segment (or its
  // legend) sets the one shared route filter honoured by all
  // three tabs; tapping it again clears.
  // ------------------------------------------------------------------
  /// The one route-filter state behind both the share bar
  /// and the filter panel's 去向 group: tapping either side
  /// updates the other, because both read/write this field.
  void _setDecisionFilter(DecisionKind? kind) =>
      _applyFilterChange(() => _connDecisionFilter = kind);

  void _toggleDecisionFilter(DecisionKind kind) =>
      _setDecisionFilter(_connDecisionFilter == kind ? null : kind);

  /// Route kinds an aggregated row's exits belong to. A mixed
  /// proxy+direct row matches both filters (it really sent
  /// traffic both ways); no exits at all is 未知.
  Set<DecisionKind> _kindsOfOutbounds(List<String> outbounds) =>
      outbounds.isEmpty
          ? <DecisionKind>{DecisionKind.unknown}
          : <DecisionKind>{
              for (final String o in outbounds) _decisionKindOf(o, ''),
            };

  bool _matchesDecisionFilter(List<String> outbounds) =>
      _connDecisionFilter == null ||
      _kindsOfOutbounds(outbounds).contains(_connDecisionFilter);

  Widget _decisionShareBar(BuildContext context) {
    final List<DecisionSliceData> slices =
        decisionSlicesFromHits(engine.outboundHits);
    final int totalBytes =
        slices.fold(0, (int sum, DecisionSliceData s) => sum + s.bytes);
    final int totalConns =
        slices.fold(0, (int sum, DecisionSliceData s) => sum + s.connections);
    // Share by traffic; a session whose recorded hits carry
    // connections but zero bytes (e.g. only 未知出口） shares by
    // connection count instead of rendering an all-zero bar.
    double shareOf(DecisionSliceData s) => totalBytes > 0
        ? s.bytes / totalBytes
        : (totalConns > 0 ? s.connections / totalConns : 0);
    String percentOf(DecisionSliceData s) {
      final double v = shareOf(s) * 100;
      return '${v == 0 || v >= 10 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)}%';
    }

    // Visible legend: percent + traffic. Connection count
    // rides in the semantics label only, keeping the chips
    // short enough to share rows on a phone.
    String sliceLabel(DecisionSliceData s) =>
        '${_kindLabel(context, s.kind)} ${percentOf(s)} · '
        '${formatBytes(s.bytes)}';
    String sliceSemanticsLabel(DecisionSliceData s) => '${sliceLabel(s)} · '
        '${context.pick('${s.connections} 连接', '${s.connections} conns')}';
    return Column(
      key: const ValueKey<String>('insights-decision-share'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                context.pick('会话去向占比', 'Session route share'),
                style: AppText.of(context)
                    .bodySmall(context.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (_connDecisionFilter != null)
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: () => _setDecisionFilter(null),
                child: Text(context.pick('取消筛选', 'Clear filter')),
              ),
          ],
        ),
        Text(
          context.pick(
            '本次会话 · 按已记录命中统计（关闭「记录命中」的策略不计入）；点一段筛选三页签，再点取消。',
            'This session · recorded hits only (policies with hit '
                'recording off are excluded). Tap a segment to filter '
                'all three tabs; tap again to clear.',
          ),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (slices.isEmpty) ...<Widget>[
          Container(
            height: 18,
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick('暂无已记录命中，产生连接后这里显示代理 / 直连等去向占比。',
                'No recorded hits yet; route share appears once connections flow.'),
            style: AppText.of(context).caption(),
          ),
        ] else ...<Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: Row(
              children: <Widget>[
                for (final DecisionSliceData s in slices)
                  Expanded(
                    // Floor the flex so a tiny slice stays a
                    // visible, tappable segment.
                    flex: (shareOf(s) * 1000).round().clamp(48, 1000),
                    child: Semantics(
                      button: true,
                      selected: _connDecisionFilter == s.kind,
                      label: sliceSemanticsLabel(s),
                      onTap: () => _toggleDecisionFilter(s.kind),
                      child: ExcludeSemantics(
                        child: GestureDetector(
                          key:
                              ValueKey<String>('insights-ratio-${s.kind.name}'),
                          onTap: () => _toggleDecisionFilter(s.kind),
                          child: Container(
                            height: 22,
                            decoration: BoxDecoration(
                              color: _kindColor(context, s.kind).withValues(
                                alpha: _connDecisionFilter == null ||
                                        _connDecisionFilter == s.kind
                                    ? 1
                                    : 0.35,
                              ),
                              border: _connDecisionFilter == s.kind
                                  ? Border.all(
                                      color: context.palette.textPrimary,
                                      width: 2,
                                    )
                                  : null,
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
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: <Widget>[
                  for (final DecisionSliceData s in slices)
                    Semantics(
                      button: true,
                      selected: _connDecisionFilter == s.kind,
                      label: sliceSemanticsLabel(s),
                      onTap: () => _toggleDecisionFilter(s.kind),
                      child: ExcludeSemantics(
                        child: Material(
                          color: _connDecisionFilter == s.kind
                              ? _kindColor(context, s.kind)
                                  .withValues(alpha: 0.16)
                              : context.palette.surfaceMuted,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                          child: InkWell(
                            key: ValueKey<String>(
                                'insights-ratio-legend-${s.kind.name}'),
                            onTap: () => _toggleDecisionFilter(s.kind),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            child: Container(
                              constraints: BoxConstraints(
                                minHeight: 44,
                                maxWidth: constraints.maxWidth,
                              ),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.sm,
                                  vertical: AppSpacing.xs),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: _kindColor(context, s.kind),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Flexible(
                                    child: Text(
                                      sliceLabel(s),
                                      style: AppText.of(context)
                                          .caption()
                                          .copyWith(
                                            color: context.palette.textPrimary,
                                            fontWeight:
                                                _connDecisionFilter == s.kind
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                          ),
                                    ),
                                  ),
                                  if (_connDecisionFilter ==
                                      s.kind) ...<Widget>[
                                    const SizedBox(width: AppSpacing.xs),
                                    const Icon(Icons.check, size: 15),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          if (_connDecisionFilter != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.pick(
                '已按「${_kindLabel(context, _connDecisionFilter!)}」筛选目的地 / 按应用 / 连接，再点该段取消。',
                'Filtering destinations / apps / connections by '
                    '"${_kindLabel(context, _connDecisionFilter!)}"; '
                    'tap the segment again to clear.',
              ),
              style: AppText.of(context).caption(),
            ),
          ],
        ],
      ],
    );
  }

  // ------------------------------------------------------------------
  // 已加规则 marking + multi-select eligibility.
  // ------------------------------------------------------------------
  Widget _addedRulePill(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs, vertical: AppSpacing.xxs),
      decoration: BoxDecoration(
        color: context.palette.success.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        context.pick('已加规则', 'In rules'),
        style: AppText.of(context).caption().copyWith(
              color: context.palette.success,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }

  /// Why a destination cannot be batch-added, or null when it
  /// can. Internal / LAN / unidentified targets never become
  /// rules from here.
  String? _destinationUnselectableReason(BuildContext context, String host) {
    final String h = _normalizeHost(host);
    if (h.isEmpty || h == '未知目标') {
      return context.pick(
          '未识别目标，不可加入规则', 'Unidentified target; cannot add a rule');
    }
    if (_isIpHost(h)) {
      return _isPrivateIp(h)
          ? context.pick(
              '局域网/内部地址，不可加入规则', 'LAN/internal address; cannot add a rule')
          : null;
    }
    if (h == 'localhost' ||
        !h.contains('.') ||
        h.endsWith('.local') ||
        h.endsWith('.lan') ||
        h.endsWith('.home') ||
        h.endsWith('.internal') ||
        h.endsWith('.intranet')) {
      return context.pick(
          '内部/局域网名称，不可加入规则', 'Internal/LAN name; cannot add a rule');
    }
    return null;
  }

  /// Why an app row cannot be batch-added, or null when it can.
  String? _appUnselectableReason(
      BuildContext context, ConnectionOrigin origin) {
    return switch (origin.kind) {
      ConnectionSourceKind.app => origin.packageNames.isEmpty
          ? context.pick(
              '未识别包名，不可加入规则', 'No package identified; cannot add a rule')
          : null,
      ConnectionSourceKind.internal => context.pick(
          'SkyLane 内部流量，不可加入规则', 'SkyLane internal; cannot add a rule'),
      ConnectionSourceKind.lanDevice =>
        context.pick('局域网设备，不可加入规则', 'LAN device; cannot add a rule'),
      ConnectionSourceKind.unidentified =>
        context.pick('未识别来源，不可加入规则', 'Unidentified source; cannot add a rule'),
    };
  }

  Widget _multiHint(BuildContext context) {
    if (_multiSelect) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        context.pick('长按目的地或应用可多选，批量加入规则。',
            'Long-press a destination or app to select several and add rules in batch.'),
        style: AppText.of(context).caption(),
      ),
    );
  }

  /// In-list multi-select toolbar: 全选当前可见 (toggle) over
  /// the rows actually shown. Already-added and unselectable
  /// rows are excluded from select-all; an added row can still
  /// be ticked by hand and is then skipped (with a notice) at
  /// batch time.
  Widget _multiSelectToolbar(
    BuildContext context, {
    required int visibleEligible,
    required bool allVisibleSelected,
    required VoidCallback onToggleSelectAllVisible,
  }) {
    if (!_multiSelect) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                context.pick('多选模式 · 已选 $_selectedCount 项',
                    'Multi-select · $_selectedCount selected'),
                style: AppText.of(context)
                    .bodySmall(context.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Flexible(
              child: TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed:
                    visibleEligible == 0 ? null : onToggleSelectAllVisible,
                child: Text(
                  allVisibleSelected
                      ? context.pick('取消全选当前可见', 'Deselect visible')
                      : context.pick('全选当前可见', 'Select visible'),
                  textAlign: TextAlign.center,
                  softWrap: true,
                  maxLines: 2,
                ),
              ),
            ),
          ],
        ),
        Text(
          context.pick(
              '全选不含已加规则与不可选项；已加项手动勾选后批量时会跳过并提示。',
              'Select-all skips in-rules and unselectable rows; '
                  'hand-ticked in-rules rows are skipped with a notice.'),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  /// Floating bottom batch bar (above the floating nav).
  Widget _multiSelectBar(BuildContext context) {
    final bool canBatch = widget.onAddRules != null || widget.onAddRule != null;
    return Material(
      key: const ValueKey<String>('insights-multi-bar'),
      color: context.palette.surface,
      elevation: 6,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: context.palette.border),
        ),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm, vertical: AppSpacing.sm),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    context.pick(
                        '已选 $_selectedCount 项', '$_selectedCount selected'),
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    context.pick('目的地与应用可一起批量加入',
                        'Destinations and apps batch together'),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Flexible(
              child: TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: () => setState(_exitMultiSelect),
                child: Text(
                  context.pick('取消', 'Cancel'),
                  textAlign: TextAlign.center,
                  softWrap: true,
                  maxLines: 2,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Flexible(
              child: FilledButton.icon(
                key: const ValueKey<String>('insights-batch-add'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed:
                    _selectedCount == 0 || !canBatch ? null : _batchAddRules,
                icon: const Icon(Icons.playlist_add_outlined, size: 18),
                label: Text(
                  context.pick('批量加入规则', 'Add rules in batch'),
                  textAlign: TextAlign.center,
                  softWrap: true,
                  maxLines: 2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _enterMultiSelectDestination(
      BuildContext context, SessionDestination dest, _RuleCoverage coverage) {
    final String? reason = _destinationUnselectableReason(context, dest.host);
    setState(() {
      _multiSelect = true;
      // Already-added rows start unselected (no duplicates).
      if (reason == null && !coverage.coversHost(dest.host)) {
        _selectedDestHosts.add(dest.host);
      }
    });
    if (reason != null) showSkySnackBar(context, reason);
  }

  void _toggleDestinationSelection(
      BuildContext context, SessionDestination dest) {
    final String? reason = _destinationUnselectableReason(context, dest.host);
    if (reason != null) {
      showSkySnackBar(context, reason);
      return;
    }
    setState(() {
      if (!_selectedDestHosts.remove(dest.host)) {
        _selectedDestHosts.add(dest.host);
      }
    });
  }

  void _enterMultiSelectApp(
      BuildContext context, SessionAppTraffic app, _RuleCoverage coverage) {
    final String? reason = _appUnselectableReason(context, app.origin);
    setState(() {
      _multiSelect = true;
      if (reason == null && !coverage.coversApp(app.origin.packageNames)) {
        _selectedAppKeys.add(app.origin.key);
      }
    });
    if (reason != null) showSkySnackBar(context, reason);
  }

  void _toggleAppSelection(BuildContext context, SessionAppTraffic app) {
    final String? reason = _appUnselectableReason(context, app.origin);
    if (reason != null) {
      showSkySnackBar(context, reason);
      return;
    }
    setState(() {
      if (!_selectedAppKeys.remove(app.origin.key)) {
        _selectedAppKeys.add(app.origin.key);
      }
    });
  }

  /// Resolves the selection against live session data, drops
  /// already-covered / unselectable / vanished entries (with a
  /// notice), and hands the rest to 策略 as one batch prefill.
  /// IPs ride in `domains`, exactly like the single-add
  /// prefill; the strategy side classifies them.
  void _batchAddRules() {
    // Only rows visible under the current filter/search may
    // enter the batch, even if they were picked before the
    // filter changed.
    _pruneSelectionToVisible();
    final _RuleCoverage coverage = _RuleCoverage(engine.profile);
    final List<String> domains = <String>[];
    final List<String> packageNames = <String>[];
    int skipped = 0;
    int matchedDests = 0;
    int matchedApps = 0;
    String? singleName;
    for (final SessionDestination dest in engine.sessionDestinations) {
      if (!_selectedDestHosts.contains(dest.host)) continue;
      matchedDests++;
      if (_destinationUnselectableReason(context, dest.host) != null ||
          coverage.coversHost(dest.host)) {
        skipped++;
        continue;
      }
      if (!domains.contains(dest.host)) domains.add(dest.host);
      singleName = dest.host;
    }
    for (final SessionAppTraffic app in engine.sessionAppTraffic) {
      if (!_selectedAppKeys.contains(app.origin.key)) continue;
      matchedApps++;
      if (_appUnselectableReason(context, app.origin) != null) {
        skipped++;
        continue;
      }
      for (final String pkg in app.origin.packageNames) {
        if (coverage.coversPackage(pkg)) {
          skipped++;
        } else if (!packageNames.contains(pkg)) {
          packageNames.add(pkg);
        }
      }
      singleName = _originTitle(context, app.origin);
    }
    skipped += (_selectedDestHosts.length - matchedDests) +
        (_selectedAppKeys.length - matchedApps);
    if (domains.isEmpty && packageNames.isEmpty) {
      showSkySnackBar(
        context,
        context.pick('所选内容已在规则中或不可加入，已全部跳过，未重复添加。',
            'Everything selected is already in rules or unselectable; nothing added.'),
      );
      return;
    }
    if (skipped > 0) {
      showSkySnackBar(
        context,
        context.pick('已跳过 $skipped 项已在规则中或不可加入的内容。',
            'Skipped $skipped item(s) already in rules or unselectable.'),
      );
    }
    final int total = domains.length + packageNames.length;
    final String? name = total == 1 ? singleName : null;
    if (widget.onAddRules != null) {
      final InsightRuleBatchPrefill prefill = (
        domains: domains,
        packageNames: packageNames,
        name: name,
      );
      setState(_exitMultiSelect);
      widget.onAddRules!(prefill);
    } else if (total == 1 && widget.onAddRule != null) {
      // Batch callback not wired yet: a one-item batch still
      // goes through the existing single-add path.
      final InsightRulePrefill prefill = (
        domain: domains.firstOrNull,
        packageName: packageNames.firstOrNull,
        name: name,
      );
      setState(_exitMultiSelect);
      widget.onAddRule!(prefill);
    } else {
      showSkySnackBar(
        context,
        context.pick('批量加入规则尚未接通，请先单条加入。',
            'Batch add is not wired up yet; add rules one by one for now.'),
      );
    }
  }

  /// Colour-route row shell: left colour bar + tinted ground, so
  /// proxy / direct / block reads at a glance (彩色去向版）.
  Widget _routeRow({
    required BuildContext context,
    required DecisionKind kind,
    required VoidCallback onTap,
    required Widget child,
    Key? key,
    VoidCallback? onLongPress,
    bool selected = false,
  }) {
    final Color color = _kindColor(context, kind);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Material(
        key: key,
        color: color.withValues(alpha: selected ? 0.16 : 0.07),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border(
                left: BorderSide(color: color, width: 4),
                top: selected
                    ? BorderSide(color: color, width: 1.5)
                    : BorderSide.none,
                right: selected
                    ? BorderSide(color: color, width: 1.5)
                    : BorderSide.none,
                bottom: selected
                    ? BorderSide(color: color, width: 1.5)
                    : BorderSide.none,
              ),
            ),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm, vertical: AppSpacing.s7),
            child: child,
          ),
        ),
      ),
    );
  }

  String _sortLabel(BuildContext context) {
    final String base = switch (_sort) {
      _SortKind.traffic => context.pick('按流量', 'By traffic'),
      _SortKind.time => context.pick('按时间', 'By time'),
      _SortKind.connections => context.pick('按连接数', 'By connections'),
      _SortKind.name => context.pick('按名称', 'By name'),
    };
    return '$base ${_sortAscending ? '↑' : '↓'}';
  }

  /// Comparator honouring kind + direction. Name ascending is
  /// A→Z; the numeric kinds default big/new first (↓).
  int _compareSort({
    required int trafficA,
    required int trafficB,
    required DateTime timeA,
    required DateTime timeB,
    required int connsA,
    required int connsB,
    required String nameA,
    required String nameB,
  }) {
    final int c = switch (_sort) {
      _SortKind.traffic => trafficB.compareTo(trafficA),
      _SortKind.time => timeB.compareTo(timeA),
      _SortKind.connections => connsB.compareTo(connsA),
      _SortKind.name => nameA.toLowerCase().compareTo(nameB.toLowerCase()),
    };
    final int directed =
        _sort == _SortKind.name ? c : (_sortAscending ? -c : c);
    return directed != 0
        ? directed
        : nameA.toLowerCase().compareTo(nameB.toLowerCase());
  }

  void _applySort(_SortKind kind, bool ascending) {
    setState(() {
      _sort = kind;
      _sortAscending = ascending;
      // A new sort re-orders immediately; afterwards the frozen
      // order holds until 重排 (rows never jump under a finger).
      _resortScopes.addAll(<String>['dest', 'apps']);
      _stableOrders.removeWhere(
          (String scope, List<String> _) => scope.startsWith('conn-'));
    });
  }

  Widget _sortButton(BuildContext context) {
    return Semantics(
      button: true,
      label: '${context.pick('排序', 'Sort')}: ${_sortLabel(context)}',
      child: Material(
        color: context.palette.primarySolid,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: () => _showSortSheet(context),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Center(
              widthFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 132),
                child: Text(
                  _sortLabel(context),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(context).caption().copyWith(
                        color: context.palette.onPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showSortSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        Widget option(_SortKind kind, String label, IconData icon) {
          final bool selected = _sort == kind;
          return ListTile(
            minTileHeight: 52,
            leading: Icon(icon,
                color: selected
                    ? sheetContext.palette.primarySolid
                    : sheetContext.palette.textSecondary),
            title: Text(label,
                style: TextStyle(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
            trailing: selected
                ? Icon(Icons.check, color: sheetContext.palette.primarySolid)
                : null,
            onTap: () {
              Navigator.of(sheetContext).pop();
              _applySort(kind, _sortAscending);
            },
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s10,
                AppSpacing.page, AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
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
                const SizedBox(height: AppSpacing.md),
                Text(sheetContext.pick('排序', 'Sort'),
                    style: AppText.of(sheetContext).sectionTitle()),
                const SizedBox(height: AppSpacing.sm),
                option(
                    _SortKind.traffic,
                    sheetContext.pick('按流量', 'By traffic'),
                    Icons.data_usage_outlined),
                option(_SortKind.time, sheetContext.pick('按时间', 'By time'),
                    Icons.schedule_outlined),
                option(
                    _SortKind.connections,
                    sheetContext.pick('按连接数', 'By connections'),
                    Icons.cable_outlined),
                option(_SortKind.name, sheetContext.pick('按名称', 'By name'),
                    Icons.sort_by_alpha_outlined),
                const Divider(),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(sheetContext.pick(
                      '升序（小到大 / 旧到新）', 'Ascending (small / old first)')),
                  value: _sortAscending,
                  onChanged: (bool v) {
                    Navigator.of(sheetContext).pop();
                    _applySort(_sort, v);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context) {
    final Widget titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(context.tr('洞察'), style: AppText.of(context).pageTitle()),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          context.pick('谁在走哪条路', 'Who goes which way'),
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

  /// Quota warnings as one small line under the header (the
  /// history card that used to host them is deleted).
  Widget _quotaLine(BuildContext context) {
    final AppController? controller = widget.controller;
    if (controller == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[engine, controller]),
      builder: (BuildContext context, Widget? child) {
        final List<Widget> warnings = _quotaWarnings(context);
        if (warnings.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: warnings,
        );
      },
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
          parts.add(context.pick('剩余流量 ${formatBytes(remaining)}',
              '${formatBytes(remaining)} left'));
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
        if (policyOutboundTagLabel(profile, p, nodes: engine.nodes) == head ||
            head == '${p.name}二跳' ||
            head == '${p.name}出口')
          p.name,
    ];
    return names.isEmpty ? head : names.join(context.pick('、', ', '));
  }

  // ------------------------------------------------------------------
  // Unified filters: one collapsed summary row under the tab
  // capsule for all three tabs. Generic group （去向 / 流量区间 /
  // 活跃 / 最近活跃 / 协议） applies everywhere; the per-tab group
  // follows the tab （目的地： 类型 + 来源应用 + 出口池；按应用：
  // 来源类型 + 出口池；连接： 规则 + 出口）. The 去向 group and the
  // 会话去向占比条 share _connDecisionFilter, so tapping either
  // side updates the other.
  // ------------------------------------------------------------------
  String _routeFilterLabel(BuildContext context) =>
      switch (_connDecisionFilter) {
        null => context.pick('全部去向', 'All routes'),
        DecisionKind.proxy => context.pick('走代理', 'Proxy'),
        DecisionKind.direct => context.tr('直连'),
        DecisionKind.block => context.tr('拦截'),
        DecisionKind.dns => 'DNS',
        DecisionKind.unknown => context.pick('未知', 'Unknown'),
      };

  String _trafficRangeLabel(BuildContext context, _TrafficRange range) =>
      switch (range) {
        _TrafficRange.small => context.pick('小流量 <100 KB', 'Small <100 KB'),
        _TrafficRange.medium =>
          context.pick('中流量 100 KB–10 MB', 'Medium 100 KB–10 MB'),
        _TrafficRange.large => context.pick('大流量 ≥10 MB', 'Large ≥10 MB'),
      };

  String _activityLabel(BuildContext context, _ActivityFilter activity) =>
      switch (activity) {
        _ActivityFilter.live => context.pick('活跃中', 'Live'),
        _ActivityFilter.ended => context.pick('已结束', 'Ended'),
      };

  String _recencyLabel(BuildContext context, _RecencyFilter recency) =>
      switch (recency) {
        _RecencyFilter.minute1 => context.pick('近1分钟', 'Last 1 min'),
        _RecencyFilter.minute5 => context.pick('近5分钟', 'Last 5 min'),
        _RecencyFilter.minute30 => context.pick('近30分钟', 'Last 30 min'),
        _RecencyFilter.older => context.pick('30分钟前', 'Over 30 min ago'),
      };

  String _destKindLabel(BuildContext context, _DestKindFilter kind) =>
      switch (kind) {
        _DestKindFilter.domain => context.pick('域名', 'Domain'),
        _DestKindFilter.publicIp => context.pick('公网 IP', 'Public IP'),
        _DestKindFilter.lanIp => context.pick('局域网 IP', 'LAN IP'),
        _DestKindFilter.internalName =>
          context.pick('内部/未知名称', 'Internal/unknown name'),
      };

  String _sourceKindLabel(BuildContext context, ConnectionSourceKind kind) =>
      switch (kind) {
        ConnectionSourceKind.app => context.pick('应用', 'App'),
        ConnectionSourceKind.internal =>
          context.pick('SkyLane 内部', 'SkyLane internal'),
        ConnectionSourceKind.lanDevice => context.pick('局域网设备', 'LAN device'),
        ConnectionSourceKind.unidentified =>
          context.pick('未识别', 'Unidentified'),
      };

  String _poolLabel(BuildContext context, String head) =>
      head == 'direct' ? context.tr('直连') : head;

  bool get _hasAnyFilter =>
      _genericFilterActive ||
      _destKindFilter != null ||
      _destSourceAppKey != null ||
      _destPoolFilter != null ||
      _appSourceKindFilter != null ||
      _appPoolFilter != null ||
      _connRuleFilter != null ||
      _connExitFilter != null;

  bool _matchesTrafficRange(int totalBytes) => switch (_trafficRange) {
        null => true,
        _TrafficRange.small => totalBytes < 100 * 1024,
        _TrafficRange.medium =>
          totalBytes >= 100 * 1024 && totalBytes < 10 * 1024 * 1024,
        _TrafficRange.large => totalBytes >= 10 * 1024 * 1024,
      };

  bool _matchesActivity(bool isLive) =>
      _activityFilter == null ||
      (_activityFilter == _ActivityFilter.live) == isLive;

  /// Recency reference: now, or the latest session activity
  /// when that is ahead of the wall clock (clock skew must
  /// not make every row "30分钟前"). One reference across all
  /// three tabs, so a closed connection is judged against
  /// the same "now" as the live rows beside it.
  DateTime _recencyReference() {
    DateTime reference = DateTime.now();
    for (final SessionDestination d in _snapDestinations) {
      if (d.lastActiveAt.isAfter(reference)) reference = d.lastActiveAt;
    }
    for (final SessionAppTraffic a in _snapApps) {
      if (a.lastActiveAt.isAfter(reference)) reference = a.lastActiveAt;
    }
    for (final ClosedConnection c in _snapClosed) {
      if (c.closedAt.isAfter(reference)) reference = c.closedAt;
    }
    return reference;
  }

  bool _matchesRecency(DateTime lastActive, DateTime reference) {
    if (_recencyFilter == null) return true;
    Duration age = reference.difference(lastActive);
    if (age.isNegative) age = Duration.zero;
    return switch (_recencyFilter!) {
      _RecencyFilter.minute1 => age <= const Duration(minutes: 1),
      _RecencyFilter.minute5 => age <= const Duration(minutes: 5),
      _RecencyFilter.minute30 => age <= const Duration(minutes: 30),
      _RecencyFilter.older => age > const Duration(minutes: 30),
    };
  }

  /// Protocol match for the session aggregates, from the
  /// per-protocol connection/byte counters the engine keeps
  /// alongside the totals.
  bool _matchesProtocolCounts({
    required int tcpConnections,
    required int udpConnections,
    required int tcpBytes,
    required int udpBytes,
  }) =>
      switch (_connProtocolFilter) {
        'tcp' => tcpConnections > 0 || tcpBytes > 0,
        'udp' => udpConnections > 0 || udpBytes > 0,
        _ => true,
      };

  bool _matchesPool(
          List<String> routeOutbounds, List<String> outbounds, String? head) =>
      head == null ||
      routeOutbounds.contains(head) ||
      (routeOutbounds.isEmpty && outbounds.contains(head));

  _DestKindFilter _destKindOf(String host) {
    final String h = _normalizeHost(host);
    if (_isIpHost(h)) {
      return _isPrivateIp(h) ? _DestKindFilter.lanIp : _DestKindFilter.publicIp;
    }
    if (h.isEmpty ||
        h == '未知目标' ||
        h == 'localhost' ||
        !h.contains('.') ||
        h.endsWith('.local') ||
        h.endsWith('.lan') ||
        h.endsWith('.home') ||
        h.endsWith('.internal') ||
        h.endsWith('.intranet')) {
      return _DestKindFilter.internalName;
    }
    return _DestKindFilter.domain;
  }

  List<SessionDestination> _filterDestinations(
      List<SessionDestination> destinations) {
    final String query = _connQuery.trim().toLowerCase();
    final DateTime reference = _recencyReference();
    return destinations
        .where((SessionDestination d) =>
            _matchesDecisionFilter(d.outbounds) &&
            _matchesTrafficRange(d.totalBytes) &&
            _matchesActivity(d.liveConnections > 0) &&
            _matchesRecency(d.lastActiveAt, reference) &&
            _matchesProtocolCounts(
              tcpConnections: d.tcpConnections,
              udpConnections: d.udpConnections,
              tcpBytes: d.tcpBytes,
              udpBytes: d.udpBytes,
            ) &&
            (_destKindFilter == null ||
                _destKindOf(d.host) == _destKindFilter) &&
            (_destSourceAppKey == null ||
                d.sourceApps
                    .any((ConnectionOrigin o) => o.key == _destSourceAppKey)) &&
            _matchesPool(d.routeOutbounds, d.outbounds, _destPoolFilter) &&
            (query.isEmpty ||
                d.host.toLowerCase().contains(query) ||
                d.outbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                d.routeOutbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                d.sourceApps.any((ConnectionOrigin o) =>
                    _originMatches(o, query) ||
                    _originTitle(context, o).toLowerCase().contains(query))))
        .toList();
  }

  List<SessionAppTraffic> _filterApps(List<SessionAppTraffic> apps) {
    final String query = _connQuery.trim().toLowerCase();
    final DateTime reference = _recencyReference();
    return apps
        .where((SessionAppTraffic a) =>
            _matchesDecisionFilter(a.outbounds) &&
            _matchesTrafficRange(a.totalBytes) &&
            _matchesActivity(a.liveConnections > 0) &&
            _matchesRecency(a.lastActiveAt, reference) &&
            _matchesProtocolCounts(
              tcpConnections: a.tcpConnections,
              udpConnections: a.udpConnections,
              tcpBytes: a.tcpBytes,
              udpBytes: a.udpBytes,
            ) &&
            (_appSourceKindFilter == null ||
                a.origin.kind == _appSourceKindFilter) &&
            _matchesPool(a.routeOutbounds, a.outbounds, _appPoolFilter) &&
            (query.isEmpty ||
                _originMatches(a.origin, query) ||
                _originTitle(context, a.origin).toLowerCase().contains(query) ||
                a.outbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                a.routeOutbounds
                    .any((String o) => o.toLowerCase().contains(query)) ||
                a.destinations
                    .any((String d) => d.toLowerCase().contains(query))))
        .toList();
  }

  List<ActiveConnection> _filterLive(List<ActiveConnection> connections) {
    final String query = _connQuery.trim().toLowerCase();
    // A live connection is active now, whatever its start
    // time: recency windows include it, 30分钟前 excludes it.
    final DateTime reference = _recencyReference();
    return connections
        .where((ActiveConnection c) =>
            (_connDecisionFilter == null ||
                _decisionKindOf(c.outbound, c.outboundType) ==
                    _connDecisionFilter) &&
            (_connProtocolFilter.isEmpty ||
                c.network.toLowerCase() == _connProtocolFilter) &&
            _matchesTrafficRange(c.totalBytes) &&
            _matchesActivity(true) &&
            _matchesRecency(reference, reference) &&
            (_connRuleFilter == null || c.rule == _connRuleFilter) &&
            (_connExitFilter == null || c.outbound == _connExitFilter) &&
            (query.isEmpty ||
                c.host.toLowerCase().contains(query) ||
                c.domain.toLowerCase().contains(query) ||
                c.destination.toLowerCase().contains(query) ||
                c.outbound.toLowerCase().contains(query) ||
                c.rule.toLowerCase().contains(query) ||
                c.network.toLowerCase().contains(query) ||
                _originMatches(c.origin, query) ||
                _originTitle(context, c.origin).toLowerCase().contains(query)))
        .toList();
  }

  List<ClosedConnection> _filterClosed(List<ClosedConnection> closed) {
    final String query = _connQuery.trim().toLowerCase();
    final DateTime reference = _recencyReference();
    return closed
        .where((ClosedConnection c) =>
            (_connDecisionFilter == null ||
                _decisionKindOf(c.outbound, c.outboundType) ==
                    _connDecisionFilter) &&
            (_connProtocolFilter.isEmpty ||
                c.network.toLowerCase() == _connProtocolFilter) &&
            _matchesTrafficRange(c.totalBytes) &&
            _matchesActivity(false) &&
            _matchesRecency(c.closedAt, reference) &&
            (_connRuleFilter == null || c.rule == _connRuleFilter) &&
            (_connExitFilter == null || c.outbound == _connExitFilter) &&
            (query.isEmpty ||
                c.host.toLowerCase().contains(query) ||
                c.domain.toLowerCase().contains(query) ||
                c.destination.toLowerCase().contains(query) ||
                c.outbound.toLowerCase().contains(query) ||
                c.rule.toLowerCase().contains(query) ||
                _originMatches(c.origin, query) ||
                _originTitle(context, c.origin).toLowerCase().contains(query)))
        .toList();
  }

  /// Filtered + sorted destinations for this build (cached;
  /// the summary X/Y and the tab content share it).
  List<SessionDestination> _visibleDestinations() =>
      _cachedList<List<SessionDestination>>('dest', () {
        final List<SessionDestination> filtered =
            _filterDestinations(_snapDestinations);
        filtered
            .sort((SessionDestination a, SessionDestination b) => _compareSort(
                  trafficA: a.totalBytes,
                  trafficB: b.totalBytes,
                  timeA: a.lastActiveAt,
                  timeB: b.lastActiveAt,
                  connsA: a.connections,
                  connsB: b.connections,
                  nameA: a.host,
                  nameB: b.host,
                ));
        return filtered;
      });

  List<SessionAppTraffic> _visibleApps() =>
      _cachedList<List<SessionAppTraffic>>('apps', () {
        final List<SessionAppTraffic> filtered = _filterApps(_snapApps);
        filtered
            .sort((SessionAppTraffic a, SessionAppTraffic b) => _compareSort(
                  trafficA: a.totalBytes,
                  trafficB: b.totalBytes,
                  timeA: a.lastActiveAt,
                  timeB: b.lastActiveAt,
                  connsA: a.connections,
                  connsB: b.connections,
                  nameA: _originTitle(context, a.origin),
                  nameB: _originTitle(context, b.origin),
                ));
        return filtered;
      });

  List<ActiveConnection> _visibleLive() =>
      _cachedList<List<ActiveConnection>>('live', () {
        final Map<String, int> hostCounts = <String, int>{};
        for (final ActiveConnection c in _snapLive) {
          hostCounts[c.host] = (hostCounts[c.host] ?? 0) + 1;
        }
        final List<ActiveConnection> filtered = _filterLive(_snapLive);
        filtered.sort((ActiveConnection a, ActiveConnection b) => _compareSort(
              trafficA: a.totalBytes,
              trafficB: b.totalBytes,
              timeA: a.since,
              timeB: b.since,
              connsA: hostCounts[a.host] ?? 1,
              connsB: hostCounts[b.host] ?? 1,
              nameA: a.host,
              nameB: b.host,
            ));
        return filtered;
      });

  List<ClosedConnection> _visibleClosed() =>
      _cachedList<List<ClosedConnection>>('closed', () {
        final List<ClosedConnection> filtered = _filterClosed(_snapClosed);
        final Map<String, int> hostCounts = <String, int>{};
        for (final ClosedConnection c in filtered) {
          hostCounts[c.host] = (hostCounts[c.host] ?? 0) + 1;
        }
        filtered.sort((ClosedConnection a, ClosedConnection b) => _compareSort(
              trafficA: a.totalBytes,
              trafficB: b.totalBytes,
              timeA: a.closedAt,
              timeB: b.closedAt,
              connsA: hostCounts[a.host] ?? 1,
              connsB: hostCounts[b.host] ?? 1,
              nameA: a.host,
              nameB: b.host,
            ));
        return filtered;
      });

  /// Empty filtered result with a one-tap way back: clearing
  /// also drops the search text, since that may be what hid
  /// every row.
  Widget _emptyFilterResult(BuildContext context, String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(message, style: AppText.of(context).bodySmall()),
          if (_currentTabFilterActive || _connQuery.trim().isNotEmpty)
            TextButton.icon(
              key: const ValueKey<String>('insights-empty-clear'),
              style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: () => _clearAllFilters(clearSearch: true),
              icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
              label: Text(context.pick('一键清除筛选', 'Clear all filters')),
            ),
        ],
      ),
    );
  }

  Widget _filterGroup(BuildContext context, String title, List<Widget> chips) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title, style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        if (chips.isEmpty)
          Text(context.pick('暂无可选', 'Nothing to pick yet'),
              style: AppText.of(context).caption())
        else
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: chips,
          ),
      ],
    );
  }

  /// Distinct values with counts, busiest first, capped so a
  /// long tail cannot fill the panel; the current selection
  /// is always present so it can be tapped off again.
  List<(String, int)> _countedValues(
    Iterable<String> values, {
    String? selected,
    int cap = 16,
  }) {
    final Map<String, int> counts = <String, int>{};
    for (final String v in values) {
      counts[v] = (counts[v] ?? 0) + 1;
    }
    final List<(String, int)> sorted = counts.entries
        .map((MapEntry<String, int> e) => (e.key, e.value))
        .toList()
      ..sort(((String, int) a, (String, int) b) {
        final int byCount = b.$2.compareTo(a.$2);
        return byCount != 0 ? byCount : a.$1.compareTo(b.$1);
      });
    final List<(String, int)> capped = sorted.take(cap).toList();
    if (selected != null &&
        !capped.any(((String, int) e) => e.$1 == selected)) {
      capped.add((selected, counts[selected] ?? 0));
    }
    return capped;
  }

  /// The unified filter entry: collapsed summary row (active
  /// filters + 显示 X/Y, X = rows passing filter/search on
  /// this tab, Y = this tab's session total) expanding into
  /// the generic group plus this tab's own group.
  Widget _unifiedFilters(BuildContext context) {
    _ensureSnapshot();
    final (int shownCount, int totalCount) = switch (_detail) {
      _Detail.destinations => (
          _visibleDestinations().length,
          _snapDestinations.length
        ),
      _Detail.apps => (_visibleApps().length, _snapApps.length),
      _Detail.connections => (
          _visibleLive().length + _visibleClosed().length,
          _snapLive.length + _snapClosed.length
        ),
    };
    final List<String> summaryParts = <String>[
      _routeFilterLabel(context),
      if (_trafficRange != null) _trafficRangeLabel(context, _trafficRange!),
      if (_activityFilter != null) _activityLabel(context, _activityFilter!),
      if (_recencyFilter != null) _recencyLabel(context, _recencyFilter!),
      if (_connProtocolFilter.isNotEmpty) _connProtocolFilter.toUpperCase(),
      ..._specificSummaryParts(context),
    ];
    final String summaryLabel =
        '${context.pick('筛选', 'Filters')}${context.pick('：', ': ')}'
        '${summaryParts.join(' · ')} · '
        '${context.pick('显示 $shownCount/$totalCount', 'showing $shownCount/$totalCount')}';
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
                key: const ValueKey<String>('insights-filter-summary'),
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
          _filterGroup(context, context.pick('去向', 'Route'), <Widget>[
            _filterChip(context,
                label: context.pick('全部去向', 'All routes'),
                selected: _connDecisionFilter == null,
                onTap: () => _setDecisionFilter(null)),
            _filterChip(context,
                label: context.pick('走代理', 'Proxy'),
                selected: _connDecisionFilter == DecisionKind.proxy,
                onTap: () => _setDecisionFilter(DecisionKind.proxy)),
            _filterChip(context,
                label: context.tr('直连'),
                selected: _connDecisionFilter == DecisionKind.direct,
                onTap: () => _setDecisionFilter(DecisionKind.direct)),
            _filterChip(context,
                label: context.tr('拦截'),
                selected: _connDecisionFilter == DecisionKind.block,
                onTap: () => _setDecisionFilter(DecisionKind.block)),
            // DNS / 未知 are reachable here too, so a filter set
            // from the share bar (or an external jump) can always
            // be switched by hand in the panel.
            _filterChip(context,
                label: 'DNS',
                selected: _connDecisionFilter == DecisionKind.dns,
                onTap: () => _setDecisionFilter(DecisionKind.dns)),
            _filterChip(context,
                label: context.pick('未知去向', 'Unknown route'),
                selected: _connDecisionFilter == DecisionKind.unknown,
                onTap: () => _setDecisionFilter(DecisionKind.unknown)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('流量区间', 'Traffic range'), <Widget>[
            for (final _TrafficRange range in _TrafficRange.values)
              _filterChip(context,
                  label: _trafficRangeLabel(context, range),
                  selected: _trafficRange == range,
                  onTap: () => _applyFilterChange(() =>
                      _trafficRange = _trafficRange == range ? null : range)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('活跃', 'Activity'), <Widget>[
            for (final _ActivityFilter activity in _ActivityFilter.values)
              _filterChip(context,
                  label: _activityLabel(context, activity),
                  selected: _activityFilter == activity,
                  onTap: () => _applyFilterChange(() {
                        _activityFilter =
                            _activityFilter == activity ? null : activity;
                        // 已结束 on 连接 means the closed list:
                        // unfold it so the rows are right there.
                        if (_activityFilter == _ActivityFilter.ended &&
                            _detail == _Detail.connections) {
                          _closedExpanded = true;
                        }
                      })),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(
              context, context.pick('最近活跃', 'Recently active'), <Widget>[
            for (final _RecencyFilter recency in _RecencyFilter.values)
              _filterChip(context,
                  label: _recencyLabel(context, recency),
                  selected: _recencyFilter == recency,
                  onTap: () => _applyFilterChange(() => _recencyFilter =
                      _recencyFilter == recency ? null : recency)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('协议', 'Protocol'), <Widget>[
            _filterChip(context,
                label: 'TCP',
                selected: _connProtocolFilter == 'tcp',
                onTap: () => _applyFilterChange(() => _connProtocolFilter =
                    _connProtocolFilter == 'tcp' ? '' : 'tcp')),
            _filterChip(context,
                label: 'UDP',
                selected: _connProtocolFilter == 'udp',
                onTap: () => _applyFilterChange(() => _connProtocolFilter =
                    _connProtocolFilter == 'udp' ? '' : 'udp')),
          ]),
          const SizedBox(height: AppSpacing.sm),
          const Divider(height: 1),
          const SizedBox(height: AppSpacing.sm),
          ..._specificFilterGroups(context),
          if (_hasAnyFilter) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey<String>('insights-filter-clear'),
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: () => _clearAllFilters(),
                icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
                label: Text(context.pick('清除全部筛选', 'Clear all filters')),
              ),
            ),
          ],
        ],
      ],
    );
  }

  List<String> _specificSummaryParts(BuildContext context) {
    return switch (_detail) {
      _Detail.destinations => <String>[
          if (_destKindFilter != null)
            _destKindLabel(context, _destKindFilter!),
          if (_destSourceAppKey != null) _destSourceAppLabel(context),
          if (_destPoolFilter != null) _poolLabel(context, _destPoolFilter!),
        ],
      _Detail.apps => <String>[
          if (_appSourceKindFilter != null)
            _sourceKindLabel(context, _appSourceKindFilter!),
          if (_appPoolFilter != null) _poolLabel(context, _appPoolFilter!),
        ],
      _Detail.connections => <String>[
          if (_connRuleFilter != null)
            _connRuleFilter!.isEmpty
                ? context.pick('无规则记录', 'No rule recorded')
                : _connRuleFilter!,
          if (_connExitFilter != null)
            _connExitFilter!.isEmpty
                ? context.pick('未知出口', 'Unknown exit')
                : _connExitFilter!,
        ],
    };
  }

  String _destSourceAppLabel(BuildContext context) {
    for (final SessionDestination d in _snapDestinations) {
      for (final ConnectionOrigin o in d.sourceApps) {
        if (o.key == _destSourceAppKey) return _originLabel(context, o);
      }
    }
    return _destSourceAppKey ?? '';
  }

  List<Widget> _specificFilterGroups(BuildContext context) {
    switch (_detail) {
      case _Detail.destinations:
        final Map<String, ConnectionOrigin> origins =
            <String, ConnectionOrigin>{};
        for (final SessionDestination d in _snapDestinations) {
          for (final ConnectionOrigin o in d.sourceApps) {
            origins[o.key] = o;
          }
        }
        return <Widget>[
          _filterGroup(
              context, context.pick('目的地类型', 'Destination type'), <Widget>[
            for (final _DestKindFilter kind in _DestKindFilter.values)
              _filterChip(context,
                  label: _destKindLabel(context, kind),
                  selected: _destKindFilter == kind,
                  onTap: () => _applyFilterChange(() =>
                      _destKindFilter = _destKindFilter == kind ? null : kind)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('来源应用', 'Source app'), <Widget>[
            for (final (String key, int _) in _countedValues(
              _snapDestinations.expand((SessionDestination d) =>
                  d.sourceApps.map((ConnectionOrigin o) => o.key)),
              selected: _destSourceAppKey,
            ))
              _filterChip(context,
                  label: origins[key] == null
                      ? key
                      : _originLabel(context, origins[key]!),
                  selected: _destSourceAppKey == key,
                  onTap: () => _applyFilterChange(() => _destSourceAppKey =
                      _destSourceAppKey == key ? null : key)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('出口池', 'Exit pool'), <Widget>[
            for (final (String head, int _) in _countedValues(
              _snapDestinations
                  .expand((SessionDestination d) => d.routeOutbounds),
              selected: _destPoolFilter,
            ))
              _filterChip(context,
                  label: _poolLabel(context, head),
                  selected: _destPoolFilter == head,
                  onTap: () => _applyFilterChange(() =>
                      _destPoolFilter = _destPoolFilter == head ? null : head)),
          ]),
        ];
      case _Detail.apps:
        return <Widget>[
          _filterGroup(context, context.pick('来源类型', 'Source type'), <Widget>[
            for (final ConnectionSourceKind kind in ConnectionSourceKind.values)
              _filterChip(context,
                  label: _sourceKindLabel(context, kind),
                  selected: _appSourceKindFilter == kind,
                  onTap: () => _applyFilterChange(() => _appSourceKindFilter =
                      _appSourceKindFilter == kind ? null : kind)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('出口池', 'Exit pool'), <Widget>[
            for (final (String head, int _) in _countedValues(
              _snapApps.expand((SessionAppTraffic a) => a.routeOutbounds),
              selected: _appPoolFilter,
            ))
              _filterChip(context,
                  label: _poolLabel(context, head),
                  selected: _appPoolFilter == head,
                  onTap: () => _applyFilterChange(() =>
                      _appPoolFilter = _appPoolFilter == head ? null : head)),
          ]),
        ];
      case _Detail.connections:
        return <Widget>[
          _filterGroup(context, context.pick('规则', 'Rule'), <Widget>[
            for (final (String rule, int _) in _countedValues(
              <String>[
                for (final ActiveConnection c in _snapLive) c.rule,
                for (final ClosedConnection c in _snapClosed) c.rule,
              ],
              selected: _connRuleFilter,
            ))
              _filterChip(context,
                  label: rule.isEmpty
                      ? context.pick('无规则记录', 'No rule recorded')
                      : rule,
                  selected: _connRuleFilter == rule,
                  onTap: () => _applyFilterChange(() =>
                      _connRuleFilter = _connRuleFilter == rule ? null : rule)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _filterGroup(context, context.pick('出口', 'Exit'), <Widget>[
            for (final (String exit, int _) in _countedValues(
              <String>[
                for (final ActiveConnection c in _snapLive) c.outbound,
                for (final ClosedConnection c in _snapClosed) c.outbound,
              ],
              selected: _connExitFilter,
            ))
              _filterChip(context,
                  label: exit.isEmpty
                      ? context.pick('未知出口', 'Unknown exit')
                      : exit,
                  selected: _connExitFilter == exit,
                  onTap: () => _applyFilterChange(() =>
                      _connExitFilter = _connExitFilter == exit ? null : exit)),
          ]),
        ];
    }
  }

  Widget _destinationsContent(BuildContext context) {
    _ensureSnapshot();
    final List<SessionDestination> destinations = _snapDestinations;
    final List<SessionDestination> sorted = _visibleDestinations();
    final bool stale =
        _orderStale('dest', sorted, (SessionDestination d) => d.host);
    final List<SessionDestination> ordered =
        _stabilize('dest', sorted, (SessionDestination d) => d.host);
    final List<SessionDestination> shown = ordered.take(_destCap).toList();
    final int totalBytes =
        destinations.fold(0, (int a, SessionDestination d) => a + d.totalBytes);
    if (destinations.isEmpty) {
      return _emptyRow(
        context,
        icon: Icons.public_outlined,
        title: _awaitingTrafficReport
            ? context.pick('等待内核上报流量', 'Waiting for core traffic report')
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
    final _RuleCoverage coverage = _RuleCoverage(engine.profile);
    final List<SessionDestination> visibleEligible = shown
        .where((SessionDestination d) =>
            _destinationUnselectableReason(context, d.host) == null &&
            !coverage.coversHost(d.host))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _multiHint(context),
        _multiSelectToolbar(
          context,
          visibleEligible: visibleEligible.length,
          allVisibleSelected: visibleEligible.isNotEmpty &&
              visibleEligible.every((SessionDestination d) =>
                  _selectedDestHosts.contains(d.host)),
          onToggleSelectAllVisible: () => setState(() {
            final bool allSelected = visibleEligible.every(
                (SessionDestination d) => _selectedDestHosts.contains(d.host));
            for (final SessionDestination d in visibleEligible) {
              if (allSelected) {
                _selectedDestHosts.remove(d.host);
              } else {
                _selectedDestHosts.add(d.host);
              }
            }
          }),
        ),
        if (ordered.length > 1) _stableOrderRow(context, 'dest', stale),
        if (ordered.isEmpty)
          _emptyFilterResult(
            context,
            context.pick('没有匹配当前筛选/搜索的目的地',
                'No destination matches the current filters/search'),
          )
        else
          for (final SessionDestination d in shown)
            _destinationRow(context, d, totalBytes, coverage),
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

  /// Right-hand metrics for the three insight row kinds. Flexible
  /// + ellipsis so 320dp at 2x text cannot overflow: the left
  /// title keeps the larger share, metrics shrink first.
  Widget _rowMetrics(BuildContext context, String primary, String secondary) {
    return Flexible(
      flex: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Text(
            primary,
            style: AppText.of(context).mono(size: 13),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
          ),
          Text(
            secondary,
            style: AppText.of(context).caption(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
          ),
        ],
      ),
    );
  }

  Widget _destinationRow(
    BuildContext context,
    SessionDestination dest,
    int totalBytes,
    _RuleCoverage coverage,
  ) {
    final DecisionKind kind = _kindOfOutbounds(dest.outbounds);
    final bool added = coverage.coversHost(dest.host);
    final String? unselectable =
        _destinationUnselectableReason(context, dest.host);
    final bool selected = _selectedDestHosts.contains(dest.host);
    String two(int v) => v.toString().padLeft(2, '0');
    return _routeRow(
      context: context,
      kind: kind,
      key: ValueKey<String>('dest-${dest.host}'),
      selected: _multiSelect && selected,
      onTap: () => _multiSelect
          ? _toggleDestinationSelection(context, dest)
          : _showDestinationSheet(context, dest),
      onLongPress: () => _enterMultiSelectDestination(context, dest, coverage),
      child: Row(
        children: <Widget>[
          if (_multiSelect)
            Checkbox(
              key: ValueKey<String>('dest-check-${dest.host}'),
              value: selected,
              onChanged: unselectable != null
                  ? null
                  : (_) => _toggleDestinationSelection(context, dest),
            ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        dest.host,
                        style: AppText.of(context)
                            .bodySmall(context.palette.textPrimary)
                            .copyWith(fontWeight: FontWeight.w700),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (added) ...<Widget>[
                      const SizedBox(width: AppSpacing.xs),
                      _addedRulePill(context),
                    ],
                  ],
                ),
                Text(
                  <String>[
                    _kindLabel(context, kind),
                    if (_multiSelect && unselectable != null) unselectable,
                    if (dest.sourceApps.isNotEmpty)
                      dest.sourceApps
                          .take(2)
                          .map((ConnectionOrigin o) => _originLabel(context, o))
                          .join(context.pick('、', ', ')),
                    if (dest.outbounds.isNotEmpty)
                      context.pick('经 ${dest.outbounds.join('、')}',
                          'via ${dest.outbounds.join(', ')}'),
                  ].join(' · '),
                  style: AppText.of(context).caption(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _rowMetrics(
            context,
            '${formatBytes(dest.totalBytes)}'
            '${totalBytes > 0 ? ' · ${(dest.totalBytes / totalBytes * 100).toStringAsFixed(0)}%' : ''}',
            context.pick(
                '${dest.connections} 连接 · ${two(dest.lastActiveAt.hour)}:${two(dest.lastActiveAt.minute)}',
                '${dest.connections} conns · ${two(dest.lastActiveAt.hour)}:${two(dest.lastActiveAt.minute)}'),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // 按应用: session traffic per source app (plus the SkyLane-
  // internal / LAN-device / 未识别 buckets), each row carrying its
  // exits and policy走向 so "which app sent this where" is one tap.
  // ------------------------------------------------------------------
  Widget _appsContent(BuildContext context) {
    _ensureSnapshot();
    final List<SessionAppTraffic> apps = _snapApps;
    String keyOf(SessionAppTraffic a) => a.origin.key;
    final List<SessionAppTraffic> sorted = _visibleApps();
    final bool stale = _orderStale('apps', sorted, keyOf);
    final List<SessionAppTraffic> ordered = _stabilize('apps', sorted, keyOf);
    final List<SessionAppTraffic> shown = ordered.take(_appCap).toList();
    final int totalBytes =
        apps.fold(0, (int sum, SessionAppTraffic a) => sum + a.totalBytes);
    if (apps.isEmpty) {
      return _emptyRow(
        context,
        icon: Icons.apps_outlined,
        title: _awaitingTrafficReport
            ? context.pick('等待内核上报流量', 'Waiting for core traffic report')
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
    final _RuleCoverage coverage = _RuleCoverage(engine.profile);
    final List<SessionAppTraffic> visibleEligible = shown
        .where((SessionAppTraffic a) =>
            _appUnselectableReason(context, a.origin) == null &&
            !coverage.coversApp(a.origin.packageNames))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _multiHint(context),
        _multiSelectToolbar(
          context,
          visibleEligible: visibleEligible.length,
          allVisibleSelected: visibleEligible.isNotEmpty &&
              visibleEligible.every((SessionAppTraffic a) =>
                  _selectedAppKeys.contains(a.origin.key)),
          onToggleSelectAllVisible: () => setState(() {
            final bool allSelected = visibleEligible.every(
                (SessionAppTraffic a) =>
                    _selectedAppKeys.contains(a.origin.key));
            for (final SessionAppTraffic a in visibleEligible) {
              if (allSelected) {
                _selectedAppKeys.remove(a.origin.key);
              } else {
                _selectedAppKeys.add(a.origin.key);
              }
            }
          }),
        ),
        if (ordered.length > 1) _stableOrderRow(context, 'apps', stale),
        if (ordered.isEmpty)
          _emptyFilterResult(
            context,
            context.pick('没有匹配当前筛选/搜索的来源应用',
                'No source app matches the current filters/search'),
          )
        else
          for (final SessionAppTraffic a in shown)
            _appRow(context, a, totalBytes, coverage),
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
    SessionAppTraffic app,
    int totalBytes,
    _RuleCoverage coverage,
  ) {
    final DecisionKind kind = _kindOfOutbounds(app.outbounds);
    final bool added = coverage.coversApp(app.origin.packageNames);
    final String? unselectable = _appUnselectableReason(context, app.origin);
    final bool selected = _selectedAppKeys.contains(app.origin.key);
    final String policies = app.routeOutbounds
        .map((String head) => _policyNamesForHead(context, head))
        .toSet()
        .join(context.pick('、', ', '));
    String two(int v) => v.toString().padLeft(2, '0');
    return _routeRow(
      context: context,
      kind: kind,
      key: ValueKey<String>('app-${app.origin.key}'),
      selected: _multiSelect && selected,
      onTap: () => _multiSelect
          ? _toggleAppSelection(context, app)
          : _showAppSheet(context, app),
      onLongPress: () => _enterMultiSelectApp(context, app, coverage),
      child: Row(
        children: <Widget>[
          if (_multiSelect)
            Checkbox(
              key: ValueKey<String>('app-check-${app.origin.key}'),
              value: selected,
              onChanged: unselectable != null
                  ? null
                  : (_) => _toggleAppSelection(context, app),
            ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        _originTitle(context, app.origin),
                        style: AppText.of(context)
                            .bodySmall(context.palette.textPrimary)
                            .copyWith(fontWeight: FontWeight.w700),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (added) ...<Widget>[
                      const SizedBox(width: AppSpacing.xs),
                      _addedRulePill(context),
                    ],
                  ],
                ),
                Text(
                  <String>[
                    _kindLabel(context, kind),
                    if (_multiSelect && unselectable != null) unselectable,
                    _originDetail(context, app.origin),
                    if (policies.isNotEmpty)
                      context.pick('策略 $policies', 'policy $policies'),
                    if (app.outbounds.isNotEmpty)
                      context.pick('出口 ${app.outbounds.join('、')}',
                          'exit ${app.outbounds.join(', ')}'),
                  ].join(' · '),
                  style: AppText.of(context).caption(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _rowMetrics(
            context,
            '${formatBytes(app.totalBytes)}'
            '${totalBytes > 0 ? ' · ${(app.totalBytes / totalBytes * 100).toStringAsFixed(0)}%' : ''}',
            context.pick(
                '${app.connections} 连接 · ${two(app.lastActiveAt.hour)}:${two(app.lastActiveAt.minute)}',
                '${app.connections} conns · ${two(app.lastActiveAt.hour)}:${two(app.lastActiveAt.minute)}'),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Unified detail sheet pieces: six core rows, advanced fold
  // (copy-details lives there), three bottom actions.
  // ------------------------------------------------------------------
  String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';

  Widget _kvRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Flexible(
            flex: 2,
            child: Text(label, style: AppText.of(context).caption()),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            flex: 3,
            child: SelectableText(
              value,
              style: AppText.of(context).bodySmall(context.palette.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _advancedSection(
    BuildContext context, {
    required List<(String, String)> rows,
    required String copyText,
  }) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      title: Text(context.pick('高级信息', 'Advanced'),
          style: AppText.of(context)
              .bodySmall(context.palette.textPrimary)
              .copyWith(fontWeight: FontWeight.w700)),
      children: <Widget>[
        for (final (String label, String value) in rows)
          _kvRow(context, label, value),
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: copyText));
              if (context.mounted) {
                showSkySnackBar(
                    context, context.pick('详情已复制', 'Details copied'));
              }
            },
            icon: const Icon(Icons.copy_outlined, size: 18),
            label: Text(context.pick('复制详情', 'Copy details')),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  Widget _detailActions(
    BuildContext context, {
    required InsightRulePrefill? prefill,
    required String? copyText,
    required String copyLabel,
    required String? traceDomain,
  }) {
    // Three equal-width actions whose labels must always read
    // in full. The theme's primary-button padding (24dp each
    // side) plus icon+gap left ~30dp for the label inside a
    // ~104dp third of a 360dp sheet, so 加入规则 / 复制域名 /
    // 链路追踪 ellipsised. These buttons therefore use compact
    // horizontal padding, and the label soft-wraps onto a
    // second line on narrow screens / large text instead of
    // truncating; IntrinsicHeight + stretch keeps all three
    // the same height when one wraps.
    final ButtonStyle compactStyle = ButtonStyle(
      padding: const WidgetStatePropertyAll<EdgeInsets>(
        EdgeInsets.symmetric(
            horizontal: AppSpacing.xs, vertical: AppSpacing.sm),
      ),
      minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 50)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      // Same corner as the filled theme button; the outlined
      // default stadium turns into an oval once a label wraps
      // to two lines and the row grows taller.
      shape: WidgetStatePropertyAll<OutlinedBorder>(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.button),
        ),
      ),
    );
    Widget label(String text) => Text(
          text,
          textAlign: TextAlign.center,
          softWrap: true,
          maxLines: 2,
          overflow: TextOverflow.visible,
        );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: FilledButton.icon(
                style: compactStyle,
                onPressed: widget.onAddRule == null || prefill == null
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        widget.onAddRule!(prefill);
                      },
                icon: const Icon(Icons.playlist_add_outlined, size: 18),
                label: label(context.pick('加入规则', 'Add rule')),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: OutlinedButton.icon(
                style: compactStyle,
                onPressed: copyText == null || copyText.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: copyText));
                        if (context.mounted) {
                          showSkySnackBar(
                              context, context.pick('已复制', 'Copied'));
                        }
                      },
                icon: const Icon(Icons.content_copy_outlined, size: 18),
                label: label(copyLabel),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: OutlinedButton.icon(
                style: compactStyle,
                onPressed: widget.onSimulateDomain == null ||
                        traceDomain == null ||
                        traceDomain.isEmpty
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        widget.onSimulateDomain!(traceDomain);
                      },
                icon: const Icon(Icons.travel_explore_outlined, size: 18),
                label: label(context.pick('链路追踪', 'Trace')),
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
            .map((String head) => _policyNamesForHead(sheetContext, head))
            .toSet()
            .join(pick('、', ', '));
        final List<(String, String)> core = <(String, String)>[
          (
            pick('来源应用', 'Source app'),
            '${_originTitle(sheetContext, current.origin)}'
                '（${_originDetail(sheetContext, current.origin)}）'
          ),
          (
            pick('命中策略', 'Matched policy'),
            policies.isEmpty ? pick('未上报', 'Not reported') : policies
          ),
          (
            pick('出口', 'Exit'),
            current.outbounds.isEmpty
                ? pick('未上报', 'Not reported')
                : current.outbounds.join(pick('、', ', '))
          ),
          (
            pick('流量', 'Traffic'),
            '${formatBytes(current.totalBytes)}'
                '（↓ ${formatBytes(current.downlinkBytes)} ↑ ${formatBytes(current.uplinkBytes)}）'
          ),
          (
            pick('连接数', 'Connections'),
            pick('本次 ${current.connections} 条 · 活跃 ${current.liveConnections}',
                '${current.connections} this session · ${current.liveConnections} live')
          ),
          (pick('最后活跃', 'Last active'), _clock(current.lastActiveAt)),
        ];
        final List<(String, String)> advanced = <(String, String)>[
          if (current.origin.packageNames.isNotEmpty)
            (pick('包名', 'Package'), current.origin.packageNames.join(', ')),
          if (current.origin.sourceAddress.isNotEmpty)
            (pick('来源地址', 'Source address'), current.origin.sourceAddress),
          if (current.destinations.isNotEmpty)
            (
              pick('目的地', 'Destinations'),
              current.destinations.take(10).join(pick('、', ', '))
            ),
        ];
        final String? package = current.origin.packageNames.firstOrNull;
        return (
          title: _originTitle(sheetContext, current.origin),
          subtitle: _originDetail(sheetContext, current.origin),
          kind: _kindOfOutbounds(current.outbounds),
          children: <Widget>[
            for (final (String label, String value) in core)
              _kvRow(sheetContext, label, value),
            if (conns.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                pick('活跃连接', 'Live connections'),
                style: AppText.of(sheetContext)
                    .bodySmall(sheetContext.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: AppSpacing.xs),
              for (final ActiveConnection conn in conns.take(10))
                _connectionRow(sheetContext, conn),
            ],
            _advancedSection(
              sheetContext,
              rows: advanced,
              copyText: <(String, String)>[...core, ...advanced]
                  .map(((String, String) r) => '${r.$1}: ${r.$2}')
                  .join('\n'),
            ),
            _detailActions(
              sheetContext,
              prefill: package == null
                  ? null
                  : (
                      domain: null,
                      packageName: package,
                      name: _originTitle(sheetContext, current.origin),
                    ),
              copyText: package,
              copyLabel: pick('复制包名', 'Copy package'),
              traceDomain: current.destinations.firstOrNull,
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

  Widget _connectionsContent(BuildContext context) {
    _ensureSnapshot();
    final List<ActiveConnection> connections = _snapLive;
    final List<ActiveConnection> filtered = _visibleLive();
    String keyOf(ActiveConnection c) =>
        c.id.isNotEmpty ? c.id : '${c.host}@${c.since}';
    final String scope = 'conn-${_filterStateKey()}';
    final bool stale = _orderStale(scope, filtered, keyOf);
    final List<ActiveConnection> ordered = _stabilize(scope, filtered, keyOf);
    final List<ActiveConnection> shown = ordered.take(_connCap).toList();
    // 通用「活跃」 drives the two halves: 活跃中 hides the
    // closed fold, 已结束 shows only the closed list (unfolded),
    // 全部 keeps live rows first with 已关闭 folded below.
    final bool showLive = _activityFilter != _ActivityFilter.ended;
    final bool showClosed = _activityFilter != _ActivityFilter.live;
    final bool closedOpen =
        _activityFilter == _ActivityFilter.ended || _closedExpanded;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showLive) ...<Widget>[
          if (ordered.length > 1) _stableOrderRow(context, scope, stale),
          if (connections.isEmpty)
            _emptyRow(
              context,
              icon: Icons.cable_outlined,
              title: _awaitingTrafficReport
                  ? context.pick('等待内核上报流量', 'Waiting for core traffic report')
                  : engine.connected
                      ? context.pick('暂无活动连接', 'No live connections')
                      : context.pick('暂无连接明细', 'No connection details'),
              detail: _awaitingTrafficReport
                  ? context.pick('统计订阅未接通：暂不能判断连接明细，不代表没有流量。',
                      'Stats subscription not connected: connection details unknown, not zero traffic.')
                  : context.pick('产生连接后逐条显示；刚关闭的在下方「已关闭」里回看。',
                      'Live rows appear here; just-closed ones are under Closed below.'),
            )
          else if (ordered.isEmpty)
            _emptyFilterResult(
              context,
              context.pick('没有匹配当前筛选/搜索的活动连接',
                  'No live connection matches the filters/search'),
            )
          else
            for (final ActiveConnection c in shown) _connectionRow(context, c),
          _expandRow(
            shown: shown.length,
            total: ordered.length,
            pageSize: _connPage,
            onMore: () => setState(() => _connCap += _connPage),
            onCollapse: () => setState(() => _connCap = _connPage),
          ),
        ],
        if (showClosed) ...<Widget>[
          if (showLive) const SizedBox(height: AppSpacing.sm),
          // 已关闭默认折叠：活跃是第一眼答案，关闭记录点开回看。
          Semantics(
            button: true,
            expanded: closedOpen,
            label: context.pick(
                '已关闭 ${_snapClosed.length}', 'Closed ${_snapClosed.length}'),
            child: Material(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: InkWell(
                onTap: () => setState(() => _closedExpanded = !_closedExpanded),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                  child: Row(
                    children: <Widget>[
                      const Icon(Icons.history_outlined, size: 18),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          context.pick('已关闭 ${_snapClosed.length}',
                              'Closed ${_snapClosed.length}'),
                          style: AppText.of(context)
                              .bodySmall()
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Icon(closedOpen ? Icons.expand_less : Icons.expand_more,
                          size: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (closedOpen) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _closedList(context),
          ],
        ],
      ],
    );
  }

  /// Recently closed (ring buffer, newest first), shown inside
  /// the 连接 tab. Shares the unified search and the whole
  /// filter panel (generic + 规则/出口） with live rows.
  Widget _closedList(BuildContext context) {
    _ensureSnapshot();
    final List<ClosedConnection> closed = _snapClosed;
    final List<ClosedConnection> filtered = _visibleClosed();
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
          _emptyFilterResult(
            context,
            context.pick('没有匹配当前筛选/搜索的已关闭连接',
                'No closed connection matches the filters/search'),
          )
        else
          for (final ClosedConnection c in shown)
            _routeRow(
              context: context,
              kind: _decisionKindOf(c.outbound, c.outboundType),
              key: ValueKey<String>('closed-${c.id}-${c.closedAt}'),
              onTap: () => _showConnectionSheet(
                context,
                ActiveConnection(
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
                  chain: c.chain,
                  origin: c.origin,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          c.host.isEmpty
                              ? context.pick('未知目标', 'Unknown target')
                              : c.host,
                          style: AppText.of(context)
                              .bodySmall(context.palette.textPrimary)
                              .copyWith(fontWeight: FontWeight.w700),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          <String>[
                            _kindLabel(context,
                                _decisionKindOf(c.outbound, c.outboundType)),
                            _originLabel(context, c.origin),
                            context.pick(
                                '经 ${c.outbound.isEmpty ? '未知出口' : c.outbound}',
                                'via ${c.outbound.isEmpty ? 'unknown' : c.outbound}'),
                            if (c.rule.isNotEmpty) c.rule,
                            context.pick(
                                '${two(c.closedAt.hour)}:${two(c.closedAt.minute)} 关闭 · 持续 ${formatDuration(c.closedAt.difference(c.since).inSeconds)}',
                                'closed ${two(c.closedAt.hour)}:${two(c.closedAt.minute)} · ${formatDuration(c.closedAt.difference(c.since).inSeconds)}'),
                          ].join(' · '),
                          style: AppText.of(context).caption(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(formatBytes(c.totalBytes),
                      style: AppText.of(context).mono(size: 13)),
                ],
              ),
            ),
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
    final String started = '${two(conn.since.hour)}:${two(conn.since.minute)}';
    final String outbound =
        conn.outbound.isEmpty ? context.tr('未知出口') : conn.outbound;
    final DecisionKind kind = _decisionKindOf(conn.outbound, conn.outboundType);
    return _routeRow(
      context: context,
      kind: kind,
      key: ValueKey<String>(
          'conn-${conn.id.isNotEmpty ? conn.id : '${conn.host}@${conn.since}'}'),
      onTap: () => _showConnectionSheet(context, conn),
      child: Row(
        children: <Widget>[
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  conn.host.isEmpty
                      ? context.pick('未知目标', 'Unknown target')
                      : conn.host,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textPrimary)
                      .copyWith(fontWeight: FontWeight.w700),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  <String>[
                    _kindLabel(context, kind),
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
          _rowMetrics(
            context,
            formatBytes(conn.totalBytes),
            '↓ ${formatBytes(conn.downlinkBytes)} ↑ ${formatBytes(conn.uplinkBytes)}',
          ),
        ],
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
        String pick(String zh, String en) => sheetContext.pick(zh, en);
        final List<(String, String)> core = <(String, String)>[
          (
            pick('来源应用', 'Source app'),
            '${_originTitle(sheetContext, shown.origin)}'
                '（${_originDetail(sheetContext, shown.origin)}）'
          ),
          (
            pick('命中规则', 'Matched rule'),
            shown.rule.isEmpty
                ? pick('未标注（兜底或未上报）', 'Unlabelled (fallback or unreported)')
                : shown.rule
          ),
          (
            pick('出口', 'Exit'),
            shown.outbound.isEmpty
                ? pick('未知出口', 'Unknown exit')
                : '${shown.outbound}'
                    '${shown.outboundType.isEmpty ? '' : '（${shown.outboundType}）'}'
          ),
          (
            pick('流量', 'Traffic'),
            '${formatBytes(shown.totalBytes)}'
                '（↓ ${formatBytes(shown.downlinkBytes)} ↑ ${formatBytes(shown.uplinkBytes)}）'
          ),
          (
            pick('连接', 'Connection'),
            <String>[
              if (shown.network.isNotEmpty) shown.network.toUpperCase(),
              live != null ? pick('活跃', 'Live') : pick('已关闭', 'Closed'),
            ].join(' · ')
          ),
          (
            pick('时间', 'Time'),
            pick('${_clock(shown.since)} 开始 · 持续 ${formatDuration(seconds)}',
                'since ${_clock(shown.since)} · ${formatDuration(seconds)}')
          ),
        ];
        final List<(String, String)> advanced = <(String, String)>[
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
        final String host = shown.host;
        return (
          title: host.isEmpty ? pick('未知目标', 'Unknown target') : host,
          subtitle: live != null
              ? pick('连接详情 · 实时更新中', 'Connection · updating live')
              : pick('连接详情 · 已关闭快照', 'Connection · closed snapshot'),
          kind: _decisionKindOf(shown.outbound, shown.outboundType),
          children: <Widget>[
            for (final (String label, String value) in core)
              _kvRow(sheetContext, label, value),
            _advancedSection(
              sheetContext,
              rows: advanced,
              copyText: <(String, String)>[...core, ...advanced]
                  .map(((String, String) r) => '${r.$1}: ${r.$2}')
                  .join('\n'),
            ),
            _detailActions(
              sheetContext,
              prefill: host.isEmpty
                  ? null
                  : (domain: host, packageName: null, name: host),
              copyText: host,
              copyLabel: pick('复制域名', 'Copy host'),
              traceDomain: shown.domain.isEmpty ? host : shown.domain,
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
        String pick(String zh, String en) => sheetContext.pick(zh, en);
        // Matched policy comes from route heads, exit from final
        // outbounds — the two lists were once merged, presenting
        // the node as a policy and the pool as an exit.
        final String policies = (current.routeOutbounds.isNotEmpty
                ? current.routeOutbounds
                : current.outbounds)
            .map((String head) => _policyNamesForHead(sheetContext, head))
            .toSet()
            .join(pick('、', ', '));
        final List<(String, String)> core = <(String, String)>[
          (
            pick('来源应用', 'Source app'),
            current.sourceApps.isEmpty
                ? pick('未识别', 'Unidentified')
                : current.sourceApps
                    .map((ConnectionOrigin o) => _originLabel(sheetContext, o))
                    .join(pick('、', ', '))
          ),
          (
            pick('命中策略', 'Matched policy'),
            policies.isEmpty ? pick('未上报', 'Not reported') : policies
          ),
          (
            pick('出口', 'Exit'),
            current.outbounds.isEmpty
                ? pick('未上报', 'Not reported')
                : current.outbounds.join(pick('、', ', '))
          ),
          (
            pick('流量', 'Traffic'),
            '${formatBytes(current.totalBytes)}'
                '（↓ ${formatBytes(current.downlinkBytes)} ↑ ${formatBytes(current.uplinkBytes)}）'
          ),
          (
            pick('连接数', 'Connections'),
            pick('本次 ${current.connections} 条 · 活跃 ${conns.length}',
                '${current.connections} this session · ${conns.length} live')
          ),
          (pick('最后活跃', 'Last active'), _clock(current.lastActiveAt)),
        ];
        return (
          title: dest.host,
          subtitle: pick('目的地详情', 'Destination'),
          kind: _kindOfOutbounds(current.outbounds),
          children: <Widget>[
            for (final (String label, String value) in core)
              _kvRow(sheetContext, label, value),
            const SizedBox(height: AppSpacing.md),
            if (conns.isEmpty)
              Text(
                pick('当前无活动连接（会话累计仍保留）。',
                    'No live connections now (session total kept).'),
                style: AppText.of(sheetContext).bodySmall(),
              )
            else
              for (final ActiveConnection conn in conns)
                _connectionRow(sheetContext, conn),
            if (closed.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                pick('最近已关闭', 'Recently closed'),
                style: AppText.of(sheetContext)
                    .bodySmall(sheetContext.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: AppSpacing.xs),
              for (final ClosedConnection c in closed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '${_clock(c.closedAt)} · '
                          '${_originLabel(sheetContext, c.origin)} · '
                          '${c.outbound.isEmpty ? sheetContext.tr('未知出口') : c.outbound}',
                          style: AppText.of(sheetContext).caption(),
                        ),
                      ),
                      Text(formatBytes(c.totalBytes),
                          style: AppText.of(sheetContext).mono(size: 12)),
                    ],
                  ),
                ),
            ],
            _advancedSection(
              sheetContext,
              rows: <(String, String)>[
                (pick('目的地', 'Destination'), dest.host),
              ],
              copyText: <String>[
                '${pick('目的地', 'Destination')}: ${dest.host}',
                ...core.map(((String, String) r) => '${r.$1}: ${r.$2}'),
              ].join('\n'),
            ),
            _detailActions(
              sheetContext,
              prefill: (domain: dest.host, packageName: null, name: dest.host),
              copyText: dest.host,
              copyLabel: pick('复制域名', 'Copy host'),
              traceDomain: dest.host,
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
    required ({
      String title,
      String? subtitle,
      DecisionKind? kind,
      List<Widget> children
    })
            Function(BuildContext context)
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
              DecisionKind? kind,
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
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              content.title,
                              style: AppText.of(context)
                                  .pageTitle()
                                  .copyWith(fontSize: AppType.metric),
                            ),
                          ),
                          if (content.kind != null) ...<Widget>[
                            const SizedBox(width: AppSpacing.sm),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.sm,
                                  vertical: AppSpacing.xs),
                              decoration: BoxDecoration(
                                color: _kindColor(context, content.kind!)
                                    .withValues(alpha: 0.14),
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                              ),
                              child: Text(
                                _kindLabel(context, content.kind!),
                                style: AppText.of(context).caption().copyWith(
                                      color: _kindColor(context, content.kind!),
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                            ),
                          ],
                        ],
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

  /// Signature checks are throttled: the first engine tick
  /// after a quiet period checks immediately, bursts inside
  /// the window coalesce into one trailing check, so a fast
  /// traffic stream cannot make the card re-walk every list
  /// (and rebuild) on every frame. Combined with the
  /// quantized byte buckets in the signature itself, small
  /// byte-only movements neither check nor repaint often.
  static const int _minCheckIntervalMs = 150;
  final Stopwatch _checkClock = Stopwatch()..start();
  int _lastCheckMs = -_minCheckIntervalMs;
  Timer? _trailingCheck;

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
    // The parent rebuild already paints the latest data, so a
    // pending trailing check is redundant. The throttle clock
    // is deliberately not reset here: the next engine tick
    // still checks immediately.
    _trailingCheck?.cancel();
    _trailingCheck = null;
    _signature = widget.signature();
  }

  void _onEngineChanged() {
    if (!widget.active) return;
    final int elapsed = _checkClock.elapsedMilliseconds;
    final int sinceLast = elapsed - _lastCheckMs;
    if (sinceLast >= _minCheckIntervalMs) {
      _lastCheckMs = elapsed;
      _checkSignature();
      return;
    }
    _trailingCheck ??= Timer(
      Duration(milliseconds: _minCheckIntervalMs - sinceLast),
      () {
        _trailingCheck = null;
        if (!mounted || !widget.active) return;
        _lastCheckMs = _checkClock.elapsedMilliseconds;
        _checkSignature();
      },
    );
  }

  void _checkSignature() {
    final String next = widget.signature();
    if (next == _signature) return;
    _signature = next;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _trailingCheck?.cancel();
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
  RoutingProfile profile, {
  List<ProxyNode> nodes = const <ProxyNode>[],
}) {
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
              policyOutboundTagLabel(profile, p, nodes: nodes) == pool.name)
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

/// Normalizes a host for rule comparison: lower-case, trimmed,
/// no trailing dot, no leading dot / `*.` wildcard marker.
String _normalizeHost(String raw) {
  String h = raw.trim().toLowerCase();
  if (h.startsWith('*.')) h = h.substring(2);
  while (h.startsWith('.')) {
    h = h.substring(1);
  }
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  return h;
}

/// Parses an IPv4/IPv6 literal to bytes, or null when [raw] is
/// not an IP literal. IPv6 `::` compression and an embedded
/// IPv4 tail are supported; zone ids are not.
List<int>? _parseIpBytes(String raw) {
  final String ip = raw.trim().toLowerCase();
  if (ip.isEmpty) return null;
  if (!ip.contains(':')) {
    final List<String> parts = ip.split('.');
    if (parts.length != 4) return null;
    final List<int> bytes = <int>[];
    for (final String part in parts) {
      if (part.isEmpty || part.length > 3) return null;
      final int? v = int.tryParse(part);
      if (v == null || v < 0 || v > 255) return null;
      // Reject non-canonical forms int.tryParse tolerates (+1).
      if (v.toString() != part && !(part.length > 1 && part.startsWith('0'))) {
        return null;
      }
      bytes.add(v);
    }
    return bytes;
  }
  String body = ip;
  List<int> tail = const <int>[];
  final int lastColon = body.lastIndexOf(':');
  final String lastPart = body.substring(lastColon + 1);
  if (lastPart.contains('.')) {
    final List<int>? v4 = _parseIpBytes(lastPart);
    if (v4 == null) return null;
    tail = v4;
    body = body.substring(0, lastColon);
    if (body.endsWith(':')) body = '$body:';
  }
  final List<String> halves = body.split('::');
  if (halves.length > 2) return null;
  List<int>? groupsOf(String part) {
    if (part.isEmpty) return const <int>[];
    final List<int> groups = <int>[];
    for (final String g in part.split(':')) {
      if (g.isEmpty || g.length > 4) return null;
      final int? v = int.tryParse(g, radix: 16);
      if (v == null || v < 0 || v > 0xffff) return null;
      groups.add(v);
    }
    return groups;
  }

  final List<int>? head = groupsOf(halves[0]);
  final List<int>? rest = halves.length == 2 ? groupsOf(halves[1]) : head;
  if (head == null || rest == null) return null;
  final int tailGroups = tail.length ~/ 2;
  final List<int> groups;
  if (halves.length == 2) {
    final int missing = 8 - tailGroups - head.length - rest.length;
    if (missing < 1) return null;
    groups = <int>[...head, ...List<int>.filled(missing, 0), ...rest];
  } else {
    if (head.length + tailGroups != 8) return null;
    groups = head;
  }
  return <int>[
    for (final int g in groups) ...<int>[(g >> 8) & 0xff, g & 0xff],
    ...tail,
  ];
}

bool _isIpHost(String host) => _parseIpBytes(host) != null;

/// Private / loopback / link-local / CGNAT / reserved ranges —
/// the LAN/internal bucket that never becomes a rule from
/// 洞察. Documentation ranges (192.0.2.0/24 etc.) count as
/// public here: they are not the user's LAN.
bool _isPrivateIp(String host) {
  final List<int>? b = _parseIpBytes(host);
  if (b == null) return false;
  if (b.length == 4) {
    if (b[0] == 10 || b[0] == 127 || b[0] == 0) return true;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
    if (b[0] == 192 && b[1] == 168) return true;
    if (b[0] == 169 && b[1] == 254) return true;
    if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return true;
    if (b[0] >= 224) return true; // multicast / reserved
    return false;
  }
  bool allZero(int from, int to) =>
      b.sublist(from, to).every((int v) => v == 0);
  if (allZero(0, 15) && (b[15] == 0 || b[15] == 1)) return true; // :: / ::1
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true; // fe80::/10
  if ((b[0] & 0xfe) == 0xfc) return true; // fc00::/7 unique-local
  if (b[0] == 0xff) return true; // multicast
  // IPv4-mapped ::ffff:a.b.c.d follows the embedded address.
  if (allZero(0, 10) && b[10] == 0xff && b[11] == 0xff) {
    return _isPrivateIp(b.sublist(12).join('.'));
  }
  return false;
}

/// Whether IP literal [host] falls inside [cidr] (`a.b.c.d/n`,
/// `v6/n`, or a bare IP meaning a host route). Unparseable
/// input is false — never guess coverage.
bool _ipInCidr(String host, String cidr) {
  final List<String> parts = cidr.trim().split('/');
  if (parts.length > 2) return false;
  final List<int>? ip = _parseIpBytes(host);
  final List<int>? base = _parseIpBytes(parts[0]);
  if (ip == null || base == null || ip.length != base.length) return false;
  final int maxPrefix = ip.length * 8;
  final int prefix =
      parts.length == 2 ? (int.tryParse(parts[1].trim()) ?? -1) : maxPrefix;
  if (prefix < 0 || prefix > maxPrefix) return false;
  for (int i = 0; i < prefix; i++) {
    final int mask = 0x80 >> (i % 8);
    if ((ip[i ~/ 8] & mask) != (base[i ~/ 8] & mask)) return false;
  }
  return true;
}

/// Deterministic 已加规则 coverage from the current profile's
/// policy conditions. A host/package counts as covered only
/// when a condition unambiguously matches it:
///
/// * exact domains, domain suffixes, keywords and regexes;
/// * IP CIDRs (and `ip_is_private` true/false) for IP hosts;
/// * exact package names.
///
/// Conservative where it cannot be sure: inverted classes,
/// multi-group AND classes (the domain alone does not make
/// the policy match), catch-all classes, rule-sets (contents
/// unknown here), ports/protocols/process names and other
/// non-identifying groups never mark a row. Disabled policies
/// still count — the entry is in the rules either way.
class _RuleCoverage {
  _RuleCoverage(RoutingProfile profile) {
    for (final FlowPolicy policy in profile.policies) {
      final FlowClass fc = policy.flowClass;
      if (fc.invert) continue;
      if (fc.logic == FlowLogic.and && fc.conditionCount > 1) continue;
      if (fc.isCatchAll) continue;
      _domains.addAll(fc.domains.map(_normalizeHost));
      _suffixes.addAll(fc.domainSuffixes.map(_normalizeHost));
      _keywords
          .addAll(fc.domainKeywords.map((String k) => k.trim().toLowerCase()));
      for (final String pattern in fc.domainRegexes) {
        try {
          _regexes.add(RegExp(pattern, caseSensitive: false));
        } on FormatException {
          // An invalid regex matches nothing deterministically.
        }
      }
      _cidrs.addAll(fc.ipCidrs);
      if (fc.ipIsPrivate == true) _privateIpCovered = true;
      if (fc.ipIsPrivate == false) _publicIpCovered = true;
      _packages.addAll(fc.packageNames.map((String p) => p.trim()));
    }
    _domains.remove('');
    _suffixes.remove('');
    _keywords.remove('');
    _packages.remove('');
  }

  final Set<String> _domains = <String>{};
  final Set<String> _suffixes = <String>{};
  final Set<String> _keywords = <String>{};
  final List<RegExp> _regexes = <RegExp>[];
  final List<String> _cidrs = <String>[];
  final Set<String> _packages = <String>{};
  bool _privateIpCovered = false;
  bool _publicIpCovered = false;

  bool coversHost(String rawHost) {
    final String host = _normalizeHost(rawHost);
    if (host.isEmpty) return false;
    if (_isIpHost(host)) {
      if (_cidrs.any((String cidr) => _ipInCidr(host, cidr))) return true;
      return _isPrivateIp(host) ? _privateIpCovered : _publicIpCovered;
    }
    if (_domains.contains(host)) return true;
    for (final String suffix in _suffixes) {
      if (host == suffix || host.endsWith('.$suffix')) return true;
    }
    for (final String keyword in _keywords) {
      if (host.contains(keyword)) return true;
    }
    for (final RegExp regex in _regexes) {
      if (regex.hasMatch(host)) return true;
    }
    return false;
  }

  bool coversPackage(String packageName) =>
      _packages.contains(packageName.trim());

  /// An app row (possibly a shared UID) is 已加 only when
  /// every one of its packages is already covered.
  bool coversApp(List<String> packageNames) =>
      packageNames.isNotEmpty && packageNames.every(coversPackage);
}
