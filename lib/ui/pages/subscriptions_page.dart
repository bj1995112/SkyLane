import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/chain_hops.dart';
import '../../core/models.dart' as core;
import '../../core/parsers.dart';
import '../../data/app_controller.dart';
import '../../data/node_probe.dart';
import '../../data/node_view.dart';
import '../../data/share_link.dart';
import '../../data/qr_scanner.dart';
import '../../platform/kernel_channel.dart';
import '../../data/subscription_service.dart';
import '../mock_data.dart';
import '../widgets/card_style_picker.dart';
import '../widgets/card_system.dart';
import '../widgets/chain_hops_editor.dart';
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/locate_current.dart';
import '../widgets/node_detail_sheet.dart';
import '../widgets/node_picker.dart';
import '../widgets/pool_card.dart';
import '../widgets/pool_editor_sheet.dart';
import '../widgets/pool_expansion_panel.dart';
import '../widgets/proxy_card_standard.dart';
import '../widgets/probe_url_diff_dialog.dart';
import '../widgets/qr_share.dart';
import '../widgets/selfbuilt_node_editor.dart';
import '../widgets/status_dot.dart';
import 'qr_scan_page.dart';

/// What to bring in when a subscription also carries strategy data.
enum ImportScope {
  /// Import nodes only, keep the local strategy (recommended).
  nodesOnly,

  /// Import nodes plus the subscription's groups as exit pools,
  /// keeping local policies.
  nodesAndPools,

  /// Import nodes plus the subscription's strategy groups and rules.
  nodesAndStrategy,

  /// Import nodes plus the subscription's routing template
  /// (template-style subscriptions).
  nodesAndTemplate,
}

/// Signature of everything the proxy page actually renders,
/// used to short-circuit controller/engine notifications that
/// change none of it — above all kernel traffic frames, which
/// notify the engine about once a second while connected and
/// used to re-sync and rebuild this whole page every time
/// even though no traffic number is shown here. Controller
/// mutations (subscriptions, nodes, favorites, settings,
/// profile writes) move [stateRevision]; latency landings
/// move [latencyRevision]; engine profile edits replace the
/// profile object ([profileIdentity]); kernel re-picks move
/// a pool's current node/basis; probe rounds move the timing
/// stamps. [minuteBucket] lets relative probe-timing text
/// refresh at most once a minute instead of per traffic
/// frame. Anything not in here is not rendered by this page.
@visibleForTesting
int proxyPageSyncSignature({
  required int stateRevision,
  required int latencyRevision,
  required int profileIdentity,
  required bool connected,
  required String? primaryPoolId,
  required Iterable<Object?> poolCurrents,
  required Iterable<Object?> poolTimings,
  required int minuteBucket,
}) =>
    Object.hash(
      stateRevision,
      latencyRevision,
      profileIdentity,
      connected,
      primaryPoolId,
      Object.hashAll(poolCurrents),
      Object.hashAll(poolTimings),
      minuteBucket,
    );

/// Share-link schemes that count as ONE node link for the
/// link <-> self-built-form conversion. http/https are excluded on
/// purpose: a single http(s) URL in the protocol-address entry has
/// always meant a subscription URL to fetch, and hijacking it into
/// an http-proxy form would break that. (An http/socks 网页代理
/// node is created from the 自建节点 form instead.)
const Set<String> _singleShareLinkSchemes = <String>{
  'ss',
  'vmess',
  'vless',
  'trojan',
  'hysteria2',
  'hy2',
  'hysteria',
  'tuic',
  'anytls',
  'socks5',
  'socks',
};

/// Parses [raw] as exactly one share link (reusing the parsers'
/// [parseShareLink]) for the 协议地址 -> 自建节点表单 conversion:
/// the parsed node pre-fills the self-built editor so the user
/// check / rename it before saving, instead of it landing
/// in manualNodes unseen.
/// Returns null for anything that is not a single recognised link
/// (multi-line batch, config payload, subscription URL, forced
/// non-link format, unparseable link) — those keep the existing
/// batch import flow and its error reporting.
core.ProxyNode? singleShareLinkNodeForSelfBuilt(
  String raw, {
  core.ImportFormatChoice format = core.ImportFormatChoice.auto,
}) {
  if (format != core.ImportFormatChoice.auto &&
      format != core.ImportFormatChoice.shareLinks) {
    return null;
  }
  final List<String> lines = raw
      .split(RegExp(r'\r?\n'))
      .map((String l) => l.trim())
      .where((String l) => l.isNotEmpty)
      .toList();
  if (lines.length != 1) return null;
  final String link = lines.single;
  final int schemeEnd = link.indexOf('://');
  if (schemeEnd <= 0) return null;
  final String scheme = link.substring(0, schemeEnd).toLowerCase();
  if (!_singleShareLinkSchemes.contains(scheme)) return null;
  try {
    return parseShareLink(link);
  } catch (_) {
    // Malformed single link: fall through to the batch importer,
    // which reports the parse error in its usual wording. The
    // link itself (credentials) is never logged or toasted here.
    return null;
  }
}

/// 代理 — large title with speed-test / search actions and a black
/// circular add button, segmented 订阅·N / 出口·N / 全部·N capsule,
/// subscription cards, exit cards （专属 / 共用 / 单一） and the flat
/// node list (ungrouped nodes are a filter on 全部， not a card).
/// Adding imports goes through the + drawer: six dashed cards in
/// a 2x3 grid （链接 / 扫码 / 协议地址 / 自建节点 / 端点 / 局域网）
/// plus 本地文件 / 粘贴配置 as secondary entries — import only.
/// Exit creation （新建出口池 / 新建代理链 / 按地区生成） lives on
/// the 出口 tab itself: the + 新建出口 button at the right end of
/// the filter row (and in the empty-exit state).
/// Importing a
/// subscription that also carries strategy data asks for the import
/// scope in a sheet stacked over the import sheet.
class SubscriptionsPage extends StatefulWidget {
  const SubscriptionsPage({
    super.key,
    required this.controller,
    required this.askImportScope,
    required this.onAskImportScopeChanged,
    this.engine,
    this.qrScanner = const MobileQrScanner(),
    this.active = true,
  });

  final AppController controller;

  /// When present, pool groups read/write the engine's exit pools
  /// (selector type + picked node) so this page, the strategy page
  /// and the compiled config share one truth.
  final EngineController? engine;
  final QrScanner qrScanner;

  /// When false, the import-scope sheet is skipped and the last
  /// chosen scope is reused (settings switch).
  final bool askImportScope;
  final ValueChanged<bool> onAskImportScopeChanged;

  /// False while another tab is in front (the shell keeps this
  /// page mounted in an IndexedStack). Engine/controller
  /// notifications then defer the (node-list-wide) re-sync to
  /// activation instead of rebuilding behind the home tab on
  /// every traffic/log notify while connected.
  final bool active;

  @override
  State<SubscriptionsPage> createState() => _SubscriptionsPageState();
}

class _SubscriptionsPageState extends State<SubscriptionsPage> {
  // Real data, synced from AppController (see _syncFromController).
  List<SubscriptionSource> _sources = <SubscriptionSource>[];
  List<ExitGroup> _groups = <ExitGroup>[];
  List<ExitNode> _nodes = <ExitNode>[];

  /// Nodes of enabled sources only, built by source id during
  /// sync (never filtered by source *name*: two subscriptions may
  /// share a name, and disabling one must not hide the other).
  List<ExitNode> _visibleNodeList = <ExitNode>[];

  /// Disabled subscriptions sink into a collapsed section at the
  /// bottom of the 订阅 tab; this expands it.
  bool _disabledExpanded = false;

  final TextEditingController _queryController = TextEditingController();

  String _segment = '订阅';
  String _query = '';

  /// Current exit per pool id, resolved by the engine's one
  /// resolver during sync — the same source the home card and
  /// power subtitle read, so highlights never disagree.
  Map<String, CurrentExit> _currentByPoolId = <String, CurrentExit>{};
  String? _primaryPoolId;

  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  String? _highlightId;
  Timer? _highlightTimer;

  GlobalKey _rowKey(String scope, String nodeId) =>
      _rowKeys.putIfAbsent('$scope:$nodeId', () => GlobalKey());

  CurrentExit? get _primaryCurrent =>
      _primaryPoolId == null ? null : _currentByPoolId[_primaryPoolId];

  String? get _primaryCurrentNodeId => _primaryCurrent?.node?.id;

  /// Other pools (not the default) whose current node is
  /// [nodeId], for the small chip on the 全部 row.
  List<String> _otherPoolNamesOf(String nodeId) => <String>[
        for (final core.ExitPool pool
            in widget.engine?.profile.pools ?? const <core.ExitPool>[])
          if (pool.id != _primaryPoolId &&
              _currentByPoolId[pool.id]?.node?.id == nodeId)
            pool.name,
      ];
  String _sortMode = '延迟评分';

  /// 全部 segment filter: 全部 / 可用 / 收藏 / 未分组
  /// （未分组 = 不在任何出口池中的节点， formerly its own card
  /// on the 出口 tab).
  String _nodeFilter = '全部';

  /// Node-list paging: subscriptions can carry thousands of
  /// nodes; rendering every row at once janks the tab. Lists
  /// render one page and grow by a page per 显示更多 tap.
  static const int _nodePageSize = 60;
  int _allNodesCap = _nodePageSize;

  Widget _showMoreRow(int shown, int total, VoidCallback onMore) {
    if (shown >= total) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Center(
        child: TextButton.icon(
          onPressed: onMore,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          ),
          icon: const Icon(Icons.expand_more, size: 18),
          label: Text(context.pick(
            '显示更多（已显示 $shown / $total）',
            'Show more ($shown / $total shown)',
          )),
        ),
      ),
    );
  }

  Map<String, ImportScope> get _scopeBySourceId =>
      widget.controller.state.scopeBySubscriptionId
          .map((k, v) => MapEntry<String, ImportScope>(k, _scopeFromName(v)));

  static ImportScope _scopeFromName(String name) {
    return switch (name) {
      'nodesAndPools' => ImportScope.nodesAndPools,
      'nodesAndStrategy' => ImportScope.nodesAndStrategy,
      'nodesAndTemplate' => ImportScope.nodesAndTemplate,
      _ => ImportScope.nodesOnly,
    };
  }

  /// Chain proxy: node id -> detour (front) node id, persisted in
  /// the data layer and compiled into outbound detours.
  Map<String, String> get _detourByNodeId =>
      widget.controller.state.nodeDetours;

  /// Upstream chain summary for [nodeId] （经 X 中转 / 链式N跳：
  /// A→B 中转）, or null when the node dials direct. Reads the
  /// multi-hop override first, legacy single detour second.
  String? _upstreamSummary(String nodeId) {
    final List<core.ChainHop> hops = widget.controller.nodeChainHopsOf(nodeId);
    if (!hops.any((core.ChainHop h) => h.isConcrete)) return null;
    String label(core.ChainHop h) => chainHopLabel(
          h,
          nodeNameOf: (String? id) =>
              id == null ? null : _coreNodeById(id)?.name,
          poolNameOf: (String? id) =>
              widget.engine?.profile.poolOrPreservedById(id)?.name,
        );
    if (hops.length == 1) return '经 ${label(hops.single)} 中转';
    return '链式${hops.length}跳：${hops.map(label).join('→')} 中转';
  }

  /// Row label for a node's own front （经 X 中转 rendering adds
  /// the 经/中转 around this).
  String? _upstreamNameOf(String nodeId) {
    final String? summary = _upstreamSummary(nodeId);
    if (summary == null) return null;
    return summary.replaceFirst('经 ', '').replaceFirst(RegExp(r' 中转$'), '');
  }

  bool get _lanShareEnabled => widget.controller.settings.lanShareEnabled;
  String get _lanPort => '${widget.controller.settings.lanPort}';

  bool _speedTesting = false;
  int _speedDone = 0;
  int _speedTotal = 0;

  /// Background import progress (large payloads parse/map in an
  /// isolate); null when idle.
  double? _importFraction;
  String _importStage = '';

  void _onImportProgress(double fraction, String stage) {
    if (!mounted) return;
    setState(() {
      _importFraction = fraction >= 1 ? null : fraction.clamp(0, 1);
      _importStage = stage;
    });
  }

  /// Standard cards expanded inline, keyed by
  /// [ProxyCardStandard.foldKey] (subscription / pool /
  /// single / all-nodes container). Legacy in-page choices
  /// (source ids, pool ids, `single-<policyId>`) migrate to
  /// these keys via [ProxyCardStandard.migrateExpandedKeys];
  /// subscription / exit cards start folded, the all-nodes
  /// container starts expanded (it is the segment's list).
  final Set<String> _expandedProxyCards = <String>{
    ProxyCardStandard.foldKey(ProxyCardKind.allNodes),
  };

  bool _cardExpanded(ProxyCardKind kind, [String id = '']) =>
      _expandedProxyCards.contains(ProxyCardStandard.foldKey(kind, id));

  void _toggleCard(ProxyCardKind kind, [String id = '']) {
    final String key = ProxyCardStandard.foldKey(kind, id);
    setState(() => _expandedProxyCards.contains(key)
        ? _expandedProxyCards.remove(key)
        : _expandedProxyCards.add(key));
  }

  /// Shared pools whose 使用本池的规则 fold is open (pool id);
  /// collapsed by default so a shared pool card stays one card
  /// until the user wants the per-rule detach entries.
  final Set<String> _expandedSharedRules = <String>{};

  /// Shared-rule rows expanded inline (policy id); collapsed
  /// to name + route, tap to expand the detach operations.
  final Set<String> _expandedSharedRuleRows = <String>{};

  /// Exit-kind filter on 代理 → 出口： 全部 / 专属 / 共用 / 单一.
  String _exitKindFilter = '全部';

  /// Disabled dedicated pools （规则已关闭的专属池） are hidden
  /// from 代理 → 出口 by default; the 显示已停用 switch at the
  /// top of the tab reveals them so they can be inspected
  /// and deleted.
  bool _showDisabledPools = false;

  /// Disabled dedicated pool ids in the current profile
  /// (owning rule closed / non-route / pinned, nothing live
  /// keeping them active).
  Set<String> get _disabledPoolIds =>
      (widget.engine?.profile ?? widget.controller.state.activeProfile)
          ?.inactiveDedicatedPoolIds ??
      const <String>{};

  /// Single-node exits （单一）: route rules pinned to one node,
  /// shown as their own cards on the 出口 tab.
  List<core.FlowPolicy> get _singlePolicies => <core.FlowPolicy>[
        for (final core.FlowPolicy policy
            in widget.engine?.profile.policies ?? const <core.FlowPolicy>[])
          if (policy.action.type == core.FlowActionType.route &&
              policy.hasDirectPin)
            policy,
      ];

  /// 出口 segment count: the same caliber as the tab's 全部
  /// filter chip (shown pools + single-node exits); disabled
  /// dedicated pools count only while 显示已停用 is on.
  int get _shownExitCount =>
      (_showDisabledPools
          ? _groups.length
          : _groups
              .where((ExitGroup g) => !_disabledPoolIds.contains(g.id))
              .length) +
      _singlePolicies.length;
  final Set<String> _updatingIds = <String>{};

  @override
  void initState() {
    super.initState();
    _lastSyncSignature = _syncSignature();
    _syncFromController();
    widget.controller.addListener(_onControllerChanged);
    widget.engine?.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.engine?.removeListener(_onControllerChanged);
    _highlightTimer?.cancel();
    _scrollController.dispose();
    _queryController.dispose();
    super.dispose();
  }

  bool _dirtyWhileInactive = false;

  /// Last rendered [proxyPageSyncSignature]; a notification
  /// whose signature matches it (traffic frames, log lines,
  /// insights counters — nothing this page renders) skips the
  /// re-sync and the rebuild entirely.
  int? _lastSyncSignature;

  int _syncSignature() {
    final EngineController? engine = widget.engine;
    final core.RoutingProfile? profile =
        engine?.profile ?? widget.controller.state.activeProfile;
    return proxyPageSyncSignature(
      stateRevision: widget.controller.stateRevision,
      latencyRevision: widget.controller.latencyRevision,
      profileIdentity: profile == null ? 0 : identityHashCode(profile),
      connected: engine?.connected ?? false,
      primaryPoolId: engine?.primaryPool?.id,
      poolCurrents: <Object?>[
        if (engine != null && profile != null)
          for (final core.ExitPool pool in profile.pools)
            () {
              final CurrentExit current = engine.currentExitOf(pool);
              return Object.hash(pool.id, current.node?.id, current.basis);
            }(),
      ],
      poolTimings: <Object?>[
        if (engine != null && profile != null)
          for (final core.ExitPool pool in profile.pools)
            () {
              final timing = engine.poolProbeTiming(pool);
              return Object.hash(
                pool.id,
                timing.lastProbeAt?.millisecondsSinceEpoch,
                timing.lastAttemptAt?.millisecondsSinceEpoch,
                timing.lastAttemptAllFailed,
                timing.interval.inSeconds,
              );
            }(),
      ],
      minuteBucket: DateTime.now().millisecondsSinceEpoch ~/ 60000,
    );
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (!widget.active) {
      _dirtyWhileInactive = true;
      return;
    }
    final int signature = _syncSignature();
    if (signature == _lastSyncSignature) return;
    _lastSyncSignature = signature;
    setState(_syncFromController);
  }

  @override
  void didUpdateWidget(covariant SubscriptionsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && _dirtyWhileInactive) {
      _dirtyWhileInactive = false;
      _lastSyncSignature = _syncSignature();
      // Re-sync before the activation build reads the lists.
      _syncFromController();
    }
  }

  /// Rebuilds view lists from persisted real data. Groups are the
  /// active profile's exit pools when present, else region groups.
  void _syncFromController() {
    final AppController c = widget.controller;
    _sources = <SubscriptionSource>[
      for (final core.Subscription sub in c.subscriptions)
        subscriptionSourceOf(sub, c.metaOf(sub.id)),
      if (c.manualNodes.isNotEmpty)
        SubscriptionSource(
          id: 'manual',
          name: '手动添加',
          host: '本地',
          nodeCount: c.manualNodes.length,
          usedGb: 0,
          totalGb: 0,
          updatedLabel: '本地保存',
          healthy: true,
          formatLabel: '手动节点',
          enabled: c.manualEnabled,
        ),
    ];
    _nodes = <ExitNode>[
      for (final core.Subscription sub in c.subscriptions)
        for (final core.ProxyNode n in sub.nodes)
          exitNodeOf(
            c.applyNodeOverride(n),
            sourceName: sub.name,
            latency: c.latencyOf(n.id),
          ),
      for (final core.ProxyNode n in c.manualNodes)
        exitNodeOf(
          c.applyNodeOverride(n),
          sourceName: '手动添加',
          latency: c.latencyOf(n.id),
        ),
    ];
    // Enabled sources only, keyed by subscription id — filtering
    // by display name hid same-named subscriptions together.
    _visibleNodeList = <ExitNode>[
      for (final core.Subscription sub in c.subscriptions)
        if (c.metaOf(sub.id).enabled)
          for (final core.ProxyNode n in sub.nodes)
            if (!c.isNodeHidden(n.id))
              exitNodeOf(c.applyNodeOverride(n),
                  sourceName: sub.name, latency: c.latencyOf(n.id)),
      if (c.manualEnabled)
        for (final core.ProxyNode n in c.manualNodes)
          if (!c.isNodeHidden(n.id))
            exitNodeOf(c.applyNodeOverride(n),
                sourceName: '手动添加', latency: c.latencyOf(n.id)),
    ].where((ExitNode n) => n.isProxy).toList();
    _currentByPoolId = <String, CurrentExit>{};
    // Membership lookups below run per pool member; a linear
    // _nodes.any per id made sync O(pools x nodes^2) on every
    // engine/controller notify.
    final Set<String> nodeIds = <String>{
      for (final ExitNode n in _nodes) n.id,
    };
    final Set<String> selectableIds = <String>{
      for (final ExitNode n in _nodes)
        if (n.isSelectableExit) n.id,
    };
    final core.RoutingProfile? profile =
        widget.engine?.profile ?? c.state.activeProfile;
    if (profile != null && profile.pools.isNotEmpty) {
      // Live exits only. Preset templates stay internal clone
      // sources and never surface as pool cards.
      final List<core.ExitPool> displayPools = profile.pools
          .where((core.ExitPool pool) =>
              !profile.isRetainedPinPool(pool) && !pool.isBuiltinTemplatePool)
          .toList();
      _groups = <ExitGroup>[
        for (final core.ExitPool pool in displayPools)
          () {
            // Same membership rules as the compiler / strategy page.
            final List<String> candidateIds = widget.engine != null
                ? widget.engine!
                    .poolMembers(pool)
                    .map((core.ProxyNode n) => n.id)
                    .where(nodeIds.contains)
                    .toList()
                : (pool.includeAll
                    ? _nodes
                        .where((n) => n.isSelectableExit)
                        .map((n) => n.id)
                        .toList()
                    : pool.nodeIds.where(selectableIds.contains).toList());
            // Current node from the engine resolver (manual pin /
            // kernel / predicted / direct / reject / chain), the
            // same source as home — never the stored pin alone,
            // which froze auto pools on a stale member. A stashed
            // template is not compiled and carries no current
            // exit; its card says 克隆来源 instead.
            final CurrentExit? current = widget.engine?.currentExitOf(pool);
            if (current != null) _currentByPoolId[pool.id] = current;
            // With an engine the resolver is authoritative even
            // when it returns no node (direct / reject / empty):
            // falling back to the stored pin would resurrect a
            // phantom 当前 on the group card.
            final String? stored = current != null
                ? current.node?.id
                : (pool.selectedNodeId ?? c.state.groupSelections[pool.id]);
            final List<String> allIds = widget.engine != null
                ? widget.engine!
                    .poolCandidates(pool)
                    .map((core.ProxyNode n) => n.id)
                    .where(nodeIds.contains)
                    .toList()
                : candidateIds;
            final List<core.FlowPolicy> bound =
                profile.policies.where((pol) => pol.poolId == pool.id).toList();
            return ExitGroup(
              id: pool.id,
              name: pool.name,
              purpose: '策略出口池',
              mode: poolModeLabelOf(pool.selectorType),
              candidateIds: candidateIds,
              // No first-member fallback: when the resolver says
              // direct / reject / none (or the stored pin is no
              // longer a candidate) there is no current node, and
              // inventing candidateIds.first showed a phantom 当前
              // on the card and a phantom selected row in the panel.
              selectedExitId: candidateIds.contains(stored) ? stored! : '',
              ruleCount:
                  profile.policies.where((pol) => pol.poolId == pool.id).length,
              description: pool.regionFilter.isEmpty
                  ? '全部节点'
                  : '地区：${pool.regionFilter.join(' / ')}',
              allCandidateIds: allIds,
              excludedIds: pool.excludedNodeIds
                  .where((id) => allIds.contains(id))
                  .toList(),
              policiesEnabled: bound.isEmpty
                  ? null
                  : bound.any((core.FlowPolicy pol) => pol.enabled),
              regionCode: pool.regionFilter.isNotEmpty
                  ? pool.regionFilter.first
                  : (candidateIds.isEmpty
                      ? ''
                      : _nodes
                          .firstWhere(
                            (ExitNode n) => n.id == candidateIds.first,
                            orElse: () => _nodes.first,
                          )
                          .regionCode),
              chainIds: pool.chainNodeIds,
            );
          }(),
      ];
    } else {
      final Map<String, List<core.ProxyNode>> byRegion = groupNodesByRegion(
        c.visibleNodes,
      );
      _groups = <ExitGroup>[
        for (final MapEntry<String, List<core.ProxyNode>> e in byRegion.entries)
          ExitGroup(
            id: 'region-${e.key}',
            name: '${regionNameOf(e.key)}节点',
            purpose: '按地区归组',
            mode: '自动最优',
            candidateIds: e.value.map((n) => n.id).toList(),
            selectedExitId: e.value.any(
                    (n) => n.id == c.state.groupSelections['region-${e.key}'])
                ? c.state.groupSelections['region-${e.key}']!
                : '',
            ruleCount: 0,
            description: '${e.value.length} 个节点',
            regionCode: e.key,
          ),
      ];
    }
    _primaryPoolId = widget.engine?.primaryPool?.id;
  }

  // ------------------------------------------------------------------
  // Derived data
  // ------------------------------------------------------------------

  /// Proxy nodes from enabled sources (the 全部 segment pool),
  /// built by source id in [_syncFromController].
  List<ExitNode> get _visibleNodes => _visibleNodeList;

  /// Sources in persisted display order (drag / 置顶 / 上移 /
  /// 下移）, 手动添加 included. Display only: node and routing
  /// priority keep following the stored subscription order.
  List<SubscriptionSource> get _orderedSources {
    final Map<String, SubscriptionSource> byId = <String, SubscriptionSource>{
      for (final SubscriptionSource s in _sources) s.id: s,
    };
    return <SubscriptionSource>[
      for (final String id in widget.controller.subscriptionDisplayOrder)
        if (byId[id] != null) byId[id]!,
    ];
  }

  List<SubscriptionSource> get _enabledSources =>
      _orderedSources.where((SubscriptionSource s) => s.enabled).toList();

  /// Disabled sources sink to the collapsed bottom section,
  /// keeping their relative display order.
  List<SubscriptionSource> get _disabledSources =>
      _orderedSources.where((SubscriptionSource s) => !s.enabled).toList();

  /// Persist a new display order from the two sections (enabled
  /// section first, disabled after — matching what is on screen).
  void _persistSourceOrder(
    List<SubscriptionSource> enabled,
    List<SubscriptionSource> disabled,
  ) {
    widget.controller.setSubscriptionDisplayOrder(<String>[
      for (final SubscriptionSource s in enabled) s.id,
      for (final SubscriptionSource s in disabled) s.id,
    ]);
  }

  void _reorderSources(bool disabledSection, int oldIndex, int newIndex) {
    final List<SubscriptionSource> enabled = _enabledSources;
    final List<SubscriptionSource> disabled = _disabledSources;
    final List<SubscriptionSource> section =
        disabledSection ? disabled : enabled;
    // onReorderItem already adjusts newIndex for the removal.
    final SubscriptionSource moved = section.removeAt(oldIndex);
    section.insert(newIndex.clamp(0, section.length), moved);
    _persistSourceOrder(enabled, disabled);
  }

  /// Menu fallback for drag reorder: 置顶 / 上移 / 下移 within the
  /// source's own (enabled/disabled) section.
  void _moveSource(SubscriptionSource source, String action) {
    final List<SubscriptionSource> enabled = _enabledSources;
    final List<SubscriptionSource> disabled = _disabledSources;
    final List<SubscriptionSource> section =
        source.enabled ? enabled : disabled;
    final int i = section.indexWhere((s) => s.id == source.id);
    if (i < 0) return;
    final SubscriptionSource moved = section.removeAt(i);
    switch (action) {
      case 'moveTop':
        section.insert(0, moved);
      case 'moveUp':
        section.insert((i - 1).clamp(0, section.length), moved);
      case 'moveDown':
        section.insert((i + 1).clamp(0, section.length), moved);
    }
    _persistSourceOrder(enabled, disabled);
    showSkySnackBar(
      context,
      switch (action) {
        'moveTop' => '「${source.name}」已置顶',
        'moveUp' => '「${source.name}」已上移',
        _ => '「${source.name}」已下移',
      },
    );
  }

  /// SnackBar with an action （撤销 / 恢复自动）, same floating
  /// placement as [showSkySnackBar] but a longer window so the
  /// action is actually reachable.
  void _showActionSnackBar(
    String message, {
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
    final double bottomMargin = keyboardUp
        ? AppSpacing.lg
        : AppSpacing.floatingNavClearance +
            MediaQuery.viewPaddingOf(context).bottom;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        // Flutter defaults persist=true when an action is present,
        // which would keep this toast on screen forever.
        persist: false,
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          bottomMargin,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.seg),
        ),
        action: SnackBarAction(label: actionLabel, onPressed: onAction),
      ),
    );
  }

  /// Enable/disable one source (real subscription or 手动添加）.
  /// Applies immediately: the engine re-syncs its node list from
  /// the controller and hot-reloads a running kernel, so disabled
  /// nodes stop participating in selection right away. Favorites
  /// and pool references are kept for when it is re-enabled.
  void _setSourceEnabled(SubscriptionSource source, bool enabled) {
    if (source.id == 'manual') {
      widget.controller.setManualEnabled(enabled);
    } else {
      widget.controller.setSubscriptionEnabled(source.id, enabled);
    }
    widget.engine?.notifyExternalConfigChange();
    final bool connected = widget.engine?.connected ?? false;
    _showActionSnackBar(
      enabled
          ? '「${source.name}」已启用${connected ? '，配置热重载中' : ''}'
          : '「${source.name}」已停用，节点不参与选择'
              '${connected ? '，配置热重载中' : ''}；收藏与引用保留，'
              '跳过自动/全部更新',
      actionLabel: '撤销',
      onAction: () {
        if (source.id == 'manual') {
          widget.controller.setManualEnabled(!enabled);
        } else {
          widget.controller.setSubscriptionEnabled(source.id, !enabled);
        }
        widget.engine?.notifyExternalConfigChange();
      },
    );
  }

  /// Nodes belonging to one source card (for per-source 测速，
  /// allowed while disabled).
  List<ExitNode> _sourceNodes(SubscriptionSource source) {
    final AppController c = widget.controller;
    final List<core.ProxyNode> coreNodes = source.id == 'manual'
        ? c.manualNodes
        : <core.ProxyNode>[
            for (final core.Subscription sub in c.subscriptions)
              if (sub.id == source.id) ...sub.nodes,
          ];
    return <ExitNode>[
      for (final core.ProxyNode n in coreNodes)
        exitNodeOf(n, sourceName: source.name, latency: c.latencyOf(n.id)),
    ];
  }

  /// Visible nodes that are real exits (info pseudo-nodes excluded):
  /// speed tests, pool/chain/detour candidates and region pools
  /// draw from here; the flat list still shows info nodes marked.
  List<ExitNode> get _usableNodes =>
      _visibleNodes.where((ExitNode n) => n.isSelectableExit).toList();

  ExitNode _nodeById(String id) {
    for (final ExitNode node in _nodes) {
      if (node.id == id) return node;
    }
    if (_nodes.isNotEmpty) return _nodes.first;
    return const ExitNode(
      id: '',
      name: '暂无节点',
      regionCode: '--',
      regionName: '其他',
      city: '-',
      protocol: 'DIRECT',
      latencyMs: 0,
      jitterMs: 0,
      lossPercent: 0,
      score: 0,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '',
    );
  }

  bool _isFavorite(String nodeId) => widget.controller.isFavoriteNode(nodeId);

  List<ExitNode> get _filteredNodes {
    final String q = _query.trim().toLowerCase();
    List<ExitNode> list = _visibleNodes;
    if (_nodeFilter == '可用') {
      list = list.where((ExitNode n) => n.latencyMs > 0).toList();
    } else if (_nodeFilter == '收藏') {
      list = list.where((ExitNode n) => _isFavorite(n.id)).toList();
    } else if (_nodeFilter == '未分组') {
      final Set<String> ungroupedIds =
          _ungroupedNodes.map((ExitNode n) => n.id).toSet();
      list = list.where((ExitNode n) => ungroupedIds.contains(n.id)).toList();
    }
    if (q.isNotEmpty) {
      list = list
          .where(
            (ExitNode n) =>
                n.name.toLowerCase().contains(q) ||
                n.regionName.contains(q) ||
                n.city.contains(q) ||
                n.protocol.toLowerCase().contains(q) ||
                n.sourceName.contains(q),
          )
          .toList();
    }
    // Unsupported (xhttp) then info pseudo-nodes sink to the bottom.
    final List<ExitNode> unsupportedNodes =
        list.where((ExitNode n) => n.isUnsupported && !n.isInfo).toList();
    final List<ExitNode> infoNodes =
        list.where((ExitNode n) => n.isInfo).toList();
    list = list.where((ExitNode n) => n.isSelectableExit).toList();
    switch (_sortMode) {
      case '延迟':
        list.sort((ExitNode a, ExitNode b) {
          final int la = a.latencyMs <= 0 ? 1 << 30 : a.latencyMs;
          final int lb = b.latencyMs <= 0 ? 1 << 30 : b.latencyMs;
          return la.compareTo(lb);
        });
      case '名称':
        list.sort((ExitNode a, ExitNode b) => a.name.compareTo(b.name));
      default:
        list.sort((ExitNode a, ExitNode b) => b.score.compareTo(a.score));
    }
    return <ExitNode>[...list, ...unsupportedNodes, ...infoNodes];
  }

  // ------------------------------------------------------------------
  // Import / update flows
  // ------------------------------------------------------------------

  /// Template-style subscription hint. Deliberately narrow: a bare
  /// substring match would flip the sheet's second option to
  /// 路由模板 for any payload merely mentioning 模板 (e.g. a node
  /// name) or a URL whose token contains "template".
  bool _isTemplate(String raw, {required bool isUrl}) {
    if (isUrl) {
      return RegExp(
        r'(^|[^a-z])template([^a-z]|$)',
        caseSensitive: false,
      ).hasMatch(raw);
    }
    return RegExp(
      r'^\s*(routing[-_ ]?template|route[-_ ]?template|template|路由模板)\s*[:：]',
      multiLine: true,
      caseSensitive: false,
    ).hasMatch(raw);
  }

  /// Import preview: node count / region spread / policy groups,
  /// three-way scope （只节点 / 节点+出口池 / 节点+完整策略） and
  /// same-name conflict handling （覆盖 / 新建）. Nothing is
  /// committed until the user confirms here. With the settings
  /// switch off, the remembered choice applies silently and a
  /// conflict defaults to 新建. Updates never come through here.
  Future<({ImportScope scope, String? replaceId})?> _resolveImportPreview(
    ParseResult parsed, {
    BuildContext? sheetContext,
    bool templateHint = false,
    String? conflictName,
    String? conflictUrl,
  }) async {
    core.Subscription? conflict;
    for (final core.Subscription sub in widget.controller.subscriptions) {
      if ((conflictUrl != null && sub.url == conflictUrl) ||
          (conflictName != null &&
              conflictName.trim().isNotEmpty &&
              sub.name == conflictName.trim())) {
        conflict = sub;
        break;
      }
    }
    if (!widget.askImportScope) {
      if (!parsed.hasRoutingInfo) {
        return (scope: ImportScope.nodesOnly, replaceId: null);
      }
      final String? remembered = widget.controller.rememberedScope();
      return (
        scope: remembered == null
            ? ImportScope.nodesOnly
            : _scopeFromName(remembered),
        replaceId: null,
      );
    }
    return showModalBottomSheet<({ImportScope scope, String? replaceId})>(
      context: sheetContext ?? context,
      isScrollControlled: true,
      builder: (BuildContext context) {
        return _ImportPreviewSheet(
          parsed: parsed,
          isTemplate: templateHint,
          conflictName: conflict?.name,
          conflictId: conflict?.id,
        );
      },
    );
  }

  String _scopeSuffix(ImportScope scope) {
    return switch (scope) {
      ImportScope.nodesOnly => '已保留本地策略',
      ImportScope.nodesAndPools => '策略组已转为出口池',
      ImportScope.nodesAndStrategy => '策略组与规则已一并合并',
      ImportScope.nodesAndTemplate => '路由模板已应用',
    };
  }

  /// Toast suffix describing what happened to bundled strategy.
  /// Empty when the payload carried none (nothing to explain);
  /// forced nodes-only entries （协议地址） say the groups/rules
  /// were dropped, since no choice sheet was shown.
  String _scopeToastSuffix(
    ImportScope scope, {
    required bool containsStrategy,
    bool forcedNodesOnly = false,
  }) {
    if (!containsStrategy) return '';
    if (forcedNodesOnly) return '，已忽略其中的策略组与规则';
    return '，${_scopeSuffix(scope)}';
  }

  /// Mapping warnings sheet. Deferred a frame: import sheets pop
  /// themselves as soon as the import future completes, and a
  /// warnings sheet pushed synchronously would be the route that
  /// pop removes instead.
  void _showWarnings(List<String> warnings) {
    if (warnings.isEmpty || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (BuildContext sheetContext) {
          return _SheetScaffold(
            title: '导入提示',
            subtitle: '以下内容未能完整映射，已保留其余部分：',
            cancelLabel: '知道了',
            children: <Widget>[
              for (final String w in warnings.take(30))
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Text('· $w', style: AppText.of(context).bodySmall()),
                ),
              if (warnings.length > 30)
                Text(
                  '…共 ${warnings.length} 条',
                  style: AppText.of(context).caption(),
                ),
            ],
          );
        },
      );
    });
  }

  /// Pool ids already pending a probe-URL diff decision before
  /// an import starts, so the post-import prompt only lists
  /// diffs this import produced (the engine detects new pool
  /// ids carrying an own URL differing from the global one).
  Set<String> _pendingProbeDiffIds() => <String>{
        for (final diff in widget.engine?.pendingPoolProbeUrlDiffs ?? const [])
          diff.poolId,
      };

  /// After a subscription import/update: list the pools it
  /// produced whose own probe URL differs from the global one
  /// and let the user overwrite （写全局） or skip （保留池网址）
  /// each one. Detection is the engine's new-pool-ID pending
  /// list — not re-detected here.
  Future<void> _resolveImportProbeUrlDiffs(
    Set<String> pendingBefore,
  ) async {
    final engine = widget.engine;
    if (engine == null || !mounted) return;
    final diffs = engine.pendingPoolProbeUrlDiffs
        .where((diff) => !pendingBefore.contains(diff.poolId))
        .toList();
    if (diffs.isEmpty) return;
    final Set<String> overwritten = await showProbeUrlDiffDialog(
      context,
      diffs: diffs,
      onResolve: engine.resolvePoolProbeUrlDiff,
    );
    if (overwritten.isNotEmpty) {
      // Re-applying the subscription template must not bring
      // the provider URL back over the user's choice.
      widget.controller.syncProbeUrlOverwriteToTemplates(overwritten);
    }
    if (!mounted) return;
    if (overwritten.isNotEmpty) {
      showSkySnackBar(
        context,
        '已把全局测速网址写进 ${overwritten.length} 个池，'
        '其余 ${diffs.length - overwritten.length} 个保留池自己的网址',
      );
    }
  }

  /// Real import: http(s) URL -> fetch + parse + scope prompt +
  /// commit; anything else -> parse as protocol addresses / payload.
  /// Returns false when cancelled/failed so the sheet stays open
  /// with the input intact and nothing committed.
  ///
  /// [forceNodesOnly] is the 协议地址 entry: bundled strategy
  /// groups/rules are dropped without the choice sheet (toast
  /// only), and the forced scope never becomes the remembered
  /// last choice.
  Future<bool> _importFromRaw(
    String raw, {
    String? name,
    BuildContext? sheetContext,
    int updateIntervalHours = 24,
    bool fetchViaProxy = false,
    bool forceNodesOnly = false,
    core.ImportFormatChoice format = core.ImportFormatChoice.auto,
    core.CustomImportTemplate? customTemplate,
  }) async {
    final String trimmed = raw.trim();
    final Set<String> pendingProbeDiffsBefore = _pendingProbeDiffIds();
    try {
      if (looksLikeSubscriptionUrl(trimmed)) {
        final (FetchedSubscription fetched, ParseResult parsed) =
            await widget.controller.previewUrl(
          trimmed,
          viaProxy: fetchViaProxy,
          format: format,
          customTemplate: customTemplate,
          onProgress: _onImportProgress,
        );
        if (!mounted) return false;
        if (parsed.nodes.isEmpty) {
          showSkySnackBar(
            context,
            '未解析到节点${parsed.errors.isEmpty ? '' : '：${parsed.errors.first}'}',
          );
          return false;
        }
        final ({ImportScope scope, String? replaceId})? choice = forceNodesOnly
            ? (scope: ImportScope.nodesOnly, replaceId: null)
            : await _resolveImportPreview(
                parsed,
                sheetContext: sheetContext,
                templateHint: _isTemplate(trimmed, isUrl: true) ||
                    _isTemplate(fetched.body, isUrl: false),
                conflictName: (name != null && name.trim().isNotEmpty)
                    ? name
                    : fetched.profileTitle,
                conflictUrl: trimmed,
              );
        final ImportScope? scope = choice?.scope;
        if (scope == null) {
          if (mounted) showSkySnackBar(context, '已取消导入，可修改后重试');
          return false;
        }
        final ImportReport report =
            await widget.controller.commitUrlImportAsync(
          url: trimmed,
          name: name ?? '',
          scope: scope.name,
          fetched: fetched,
          parsed: parsed,
          updateIntervalHours: updateIntervalHours,
          fetchViaProxy: fetchViaProxy,
          rememberChoice: !forceNodesOnly,
          replaceSubscriptionId: choice?.replaceId,
          onProgress: _onImportProgress,
        );
        if (!mounted) return true;
        showSkySnackBar(
          context,
          '导入完成：${report.nodeCount} 个节点 · ${report.regionCount} 个地区'
          ' · 全部保留（不去重）'
          '${report.skippedCount > 0 ? ' · 跳过 ${report.skippedCount} 个不支持/损坏条目' : ''}'
          '${_scopeToastSuffix(scope, containsStrategy: report.containsStrategy, forcedNodesOnly: forceNodesOnly)}',
        );
        await _resolveImportProbeUrlDiffs(pendingProbeDiffsBefore);
        if (!mounted) return true;
        _showWarnings(report.warnings);
        return true;
      }
      final ParseResult parsed = await parseSubscriptionAsync(
        trimmed,
        format: format,
        customTemplate: customTemplate,
        onProgress: _onImportProgress,
      );
      if (parsed.nodes.isEmpty) {
        if (mounted) {
          showSkySnackBar(
            context,
            '未识别到协议地址${parsed.errors.isEmpty ? '' : '：${parsed.errors.first}'}',
          );
        }
        return false;
      }
      final ({ImportScope scope, String? replaceId})? choice = forceNodesOnly
          ? (scope: ImportScope.nodesOnly, replaceId: null)
          : await _resolveImportPreview(
              parsed,
              sheetContext: sheetContext,
              templateHint: _isTemplate(trimmed, isUrl: false),
            );
      final ImportScope? scope = choice?.scope;
      if (scope == null) {
        if (mounted) showSkySnackBar(context, '已取消导入，可修改后重试');
        return false;
      }
      final ImportReport? report = await widget.controller.importFromTextAsync(
        trimmed,
        scope: scope.name,
        rememberChoice: !forceNodesOnly,
        preParsed: parsed,
        onProgress: _onImportProgress,
      );
      if (!mounted) return true;
      if (report == null) {
        showSkySnackBar(context, '导入失败：未解析到节点');
        return false;
      }
      showSkySnackBar(
        context,
        '导入完成：${report.nodeCount} 个节点 · ${report.regionCount} 个地区'
        ' · 全部保留（不去重）'
        '${_scopeToastSuffix(scope, containsStrategy: report.containsStrategy, forcedNodesOnly: forceNodesOnly)}',
      );
      await _resolveImportProbeUrlDiffs(pendingProbeDiffsBefore);
      if (!mounted) return true;
      _showWarnings(report.warnings);
      return true;
    } catch (e) {
      if (mounted) showSkySnackBar(context, e.toString());
      return false;
    } finally {
      if (mounted && _importFraction != null) {
        setState(() => _importFraction = null);
      }
    }
  }

  Future<void> _updateSource(SubscriptionSource source) async {
    if (_updatingIds.contains(source.id)) return;
    core.Subscription? subscription;
    for (final core.Subscription sub in widget.controller.subscriptions) {
      if (sub.id == source.id) subscription = sub;
    }
    if (subscription == null) {
      showSkySnackBar(context, '手动添加的节点无需更新');
      return;
    }
    setState(() => _updatingIds.add(source.id));
    final Set<String> pendingProbeDiffsBefore = _pendingProbeDiffIds();
    try {
      // Updates never re-ask: the choice remembered at import time
      // (or changed later via the card menu's 更新方式） applies
      // silently, whatever the ask-on-import switch says.
      final ImportScope scope = _scopeFromName(
        widget.controller.rememberedScope(source.id) ?? 'nodesOnly',
      );
      final ImportReport report = await widget.controller.updateSubscription(
        subscription,
        scope: scope.name,
        onProgress: _onImportProgress,
        confirmUpdate: (SubscriptionUpdateDiff diff) =>
            _confirmUpdateDiff(source.name, diff),
      );
      if (!mounted) return;
      if (report.cancelled) {
        showSkySnackBar(context, '已取消更新「${source.name}」，节点未改动');
        return;
      }
      _showActionSnackBar(
        '「${source.name}」已更新：${report.previousNodeCount} → '
        '${report.nodeCount} 个节点'
        '${report.updateDiff == null ? '' : '（${report.updateDiff!.summary}）'}'
        '${report.staleReferencesCleaned > 0 ? '，清理失效引用 ${report.staleReferencesCleaned} 个' : ''}'
        '${report.skippedCount > 0 ? '，跳过 ${report.skippedCount} 个不支持/损坏条目' : ''}'
        '${_scopeToastSuffix(scope, containsStrategy: report.containsStrategy)}',
        actionLabel: '回滚更新',
        onAction: () => _rollbackUpdate(source),
      );
      await _resolveImportProbeUrlDiffs(pendingProbeDiffsBefore);
      if (!mounted) return;
      _showWarnings(report.warnings);
    } catch (e) {
      if (mounted) showSkySnackBar(context, e.toString());
    } finally {
      if (mounted) setState(() => _updatingIds.remove(source.id));
    }
  }

  /// Diff preview before a manual update commits: counts plus
  /// the first names in each bucket. No change at all still
  /// confirms (the update refreshes meta / last-updated).
  Future<bool> _confirmUpdateDiff(
    String sourceName,
    SubscriptionUpdateDiff diff,
  ) async {
    if (!mounted) return false;
    String names(List<core.ProxyNode> nodes) {
      final List<String> shown = nodes.take(8).map((n) => n.name).toList();
      return shown.join('、') +
          (nodes.length > shown.length ? ' 等 ${nodes.length} 个' : '');
    }

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text('更新「$sourceName」？'),
        content: SingleChildScrollView(
          child: Text(
            diff.isEmpty
                ? '节点没有变化（共 ${diff.nextCount} 个），仍更新订阅信息？'
                : <String>[
                    '节点 ${diff.previousCount} → ${diff.nextCount}：${diff.summary}',
                    if (diff.added.isNotEmpty) '新增：${names(diff.added)}',
                    if (diff.removed.isNotEmpty) '移除：${names(diff.removed)}',
                    if (diff.changed.isNotEmpty)
                      '变更：${names(diff.changed.map((c) => c.after).toList())}',
                    if (diff.renamed.isNotEmpty)
                      '重命名：${diff.renamed.take(8).map((c) => '${c.before.name} → ${c.after.name}').join('、')}',
                    '更新后可从订阅菜单回滚到更新前。',
                  ].join('\n\n'),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认更新'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  void _rollbackUpdate(SubscriptionSource source) {
    final bool ok = widget.controller.rollbackSubscriptionUpdate(source.id);
    widget.engine?.notifyExternalConfigChange();
    showSkySnackBar(
      context,
      ok ? '「${source.name}」已回滚到更新前' : '没有可回滚的更新记录',
    );
  }

  // ------------------------------------------------------------------
  // Speed test: real TCP connect probes, persisted per node.
  // ------------------------------------------------------------------

  core.ProxyNode? _coreNodeById(String id) {
    for (final core.ProxyNode n in widget.controller.allNodes) {
      if (n.id == id) return n;
    }
    return null;
  }

  Future<void> _speedTestNodes(
    List<ExitNode> targets, {
    required String scopeLabel,
    bool forceTcp = false,
    String? poolId,
    bool coverAll = false,
  }) async {
    if (_speedTesting) return;
    // De-duplicated by id: the same node listed by two sources
    // is one measurement, and counting it twice made the
    // summary denominator (and 未测 count) larger than the
    // result map could ever fill.
    final Set<String> seenIds = <String>{};
    final List<core.ProxyNode> coreNodes = <core.ProxyNode>[
      for (final ExitNode n
          in targets.where((ExitNode n) => n.isSelectableExit))
        if (seenIds.add(n.id) && _coreNodeById(n.id) != null)
          _coreNodeById(n.id)!,
    ];
    if (coreNodes.isEmpty) {
      showSkySnackBar(context, '暂无可测速的节点，先添加订阅吧');
      return;
    }
    setState(() {
      _speedTesting = true;
      _speedDone = 0;
      _speedTotal = coreNodes.length;
    });
    // Manual / chain pool 本组： explicit manual sweep (borrowed
    // urltest coverage + direct TCP remainder) instead of a
    // kernel sweep of a selector group that never probes.
    final EngineController? engine = widget.engine;
    if (!forceTcp &&
        poolId != null &&
        engine != null &&
        engine.profile.poolById(poolId) != null &&
        !engine.isUrltestPool(poolId)) {
      final PoolProbeSummary summary = await engine.manualProbePool(poolId);
      if (!mounted) return;
      setState(() {
        _speedTesting = false;
        _speedDone = coreNodes.length;
      });
      String? fastestName;
      for (final core.ProxyNode n in coreNodes) {
        if (n.id == summary.fastestNodeId) fastestName = n.name;
      }
      showSkySnackBar(
        context,
        poolProbeSummaryMessage(
          summary,
          poolName: scopeLabel.isEmpty ? '本组' : scopeLabel,
          fastestName: fastestName,
          english: context.l10n.isEnglish,
        ),
      );
      return;
    }
    // Connected: through-proxy urltest delays from the kernel
    // (also covers UDP protocols TCP probing cannot measure).
    // Scope is exact: 本组 sweeps only that pool; a subscription /
    // single node borrows the one pool covering it most. Other
    // pools are never swept (or re-picked) as a side effect.
    // Disabled sources are not in any pool, so urltest cannot see
    // them; their manual 测速 falls back to TCP probing.
    final bool viaUrltest = !forceTcp && (widget.engine?.connected ?? false);
    final Map<String, ProbeResult> results;
    if (viaUrltest) {
      final Map<String, int?> delays = poolId != null
          ? await widget.engine!.urlTestPools(<String>{poolId})
          : await widget.engine!.urlTestForNodes(
              coreNodes.map((core.ProxyNode n) => n.id).toSet(),
              coverAll: coverAll);
      // Absent from delays = not in any auto (urltest) pool —
      // manual/chain pools are selectors the kernel never
      // probes: leave unrecorded, never fake a timeout.
      results = <String, ProbeResult>{
        for (final core.ProxyNode n in coreNodes)
          if (delays.containsKey(n.id))
            n.id: delays[n.id] == null
                ? const ProbeResult(error: '经代理测速超时')
                : ProbeResult(latencyMs: delays[n.id]),
      };
      if (mounted) {
        setState(() => _speedDone = coreNodes.length);
      }
    } else {
      results = await probeNodes(
        coreNodes,
        onProgress: (int done, int total) {
          if (mounted) {
            setState(() {
              _speedDone = done;
              _speedTotal = total;
            });
          }
        },
      );
    }
    // Full results, not just ms: the failure reason （超时 vs
    // 未连通） must reach the shared store, and UDP-unsupported
    // entries must not overwrite a good urltest value.
    widget.controller.recordProbeResults(
      results,
      source: viaUrltest ? 'urltest' : 'tcp',
    );
    if (!mounted) return;
    setState(() => _speedTesting = false);
    final List<MapEntry<String, ProbeResult>> ok = results.entries
        .where((MapEntry<String, ProbeResult> e) => e.value.ok)
        .toList()
      ..sort((a, b) => a.value.latencyMs!.compareTo(b.value.latencyMs!));
    final int unsupported =
        results.values.where((ProbeResult r) => r.unsupported).length;
    final int failed = results.length - ok.length - unsupported;
    // Connected sweep only measures auto-pool members; manual /
    // chain pool nodes are unmeasured, not failed.
    final int unmeasured = coreNodes.length - results.length;
    if (results.isEmpty && unmeasured > 0) {
      showSkySnackBar(
        context,
        '所选节点不在自动出口池中，连接时无法经代理测速；'
        '把池切到自动/智能，或断开连接测 TCP 延迟',
      );
    } else if (ok.isEmpty) {
      showSkySnackBar(
        context,
        '$scopeLabel测速完成：可测的 ${results.length - unsupported} 个${viaUrltest ? '均未测通（超时/无报告）' : '均未连通'}'
        '${unsupported > 0 ? '（$unsupported 个 UDP 协议未连接时测不了，连接后经代理测）' : ''}'
        '${unmeasured > 0 ? '，$unmeasured 个不在自动池未测' : ''}',
      );
    } else {
      showSkySnackBar(
        context,
        '$scopeLabel测速完成：${ok.length}/${results.length - unsupported} 连通，最快 '
        '${_nodeById(ok.first.key).name} · ${ok.first.value.latencyMs} ms'
        '${failed > 0 ? '，$failed 个未连通' : ''}'
        '${unsupported > 0 ? '，$unsupported 个 UDP 协议未连接时测不了，连接后经代理测' : ''}'
        '${unmeasured > 0 ? '，$unmeasured 个不在自动池未测' : ''}'
        '${viaUrltest ? '（经代理 urltest 延迟）' : '（未连接 TCP 建连延迟）'}',
      );
    }
  }

  Future<void> _speedTestAll() =>
      _speedTestNodes(_usableNodes, scopeLabel: '', coverAll: true);

  Future<void> _speedTestNode(ExitNode node) =>
      _speedTestNodes(<ExitNode>[node], scopeLabel: '');

  // ------------------------------------------------------------------
  // Add-entry flows (drawer: six dashed cards + secondary entries)
  // ------------------------------------------------------------------

  Future<void> _startLinkImport() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _LinkImportSheet(
          templates: widget.controller.customImportTemplates,
          onSaveTemplate: widget.controller.saveCustomImportTemplate,
          mixedPort: widget.engine?.profile.mixedPort ??
              widget.controller.state.activeProfile?.mixedPort ??
              7890,
          onImport: (
            String name,
            String raw, {
            required int updateIntervalHours,
            required bool fetchViaProxy,
            required core.ImportFormatChoice format,
            core.CustomImportTemplate? customTemplate,
          }) =>
              _importFromRaw(
            raw,
            name: name,
            sheetContext: sheetContext,
            updateIntervalHours: updateIntervalHours,
            fetchViaProxy: fetchViaProxy,
            format: format,
            customTemplate: customTemplate,
          ),
        );
      },
    );
  }

  /// Add drawer （右上角 +): import only — six dashed cards
  /// (2 columns x 3 rows: 链接 / 扫码 / 协议地址 / 自建节点 /
  /// 端点 / 局域网）, same in the empty and populated states;
  /// 本地文件 / 粘贴配置 stay reachable as secondary entries.
  /// Exit creation is not here any more: it sits on the 出口
  /// tab's filter row (+ 新建出口， see [_openNewExitSheet]).
  Future<void> _openAddSheet() async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _AddSheet(lanShareEnabled: _lanShareEnabled);
      },
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'link':
        await _startLinkImport();
      case 'scan':
        await _startScanImport();
      case 'file':
        await _startLocalFileImport();
      case 'paste':
        await _startPasteConfigImport();
      case 'protocol':
        await _startProtocolImport();
      case 'selfbuilt':
        await _startSelfBuiltNode();
      case 'endpoint':
        await _startEndpoint();
      case 'lan':
        await _startLanShare();
    }
  }

  /// 新建出口 (出口 tab filter row, right end; also the
  /// empty-exit state's button): three creation entries —
  /// 新建出口池 / 新建代理链 / 按地区生成 — in one sheet, then
  /// the same editors the old add-drawer entries opened.
  Future<void> _openNewExitSheet() async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) => const _NewExitSheet(),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'pool':
        await _openPoolEditor();
      case 'chain':
        await _openChainEditor();
      case 'region':
        await _regenerateRegionPools();
    }
  }

  /// 本地文件： read a config/subscription file by path and run it
  /// through the same parse + import-scope flow as pasted content.
  Future<void> _startLocalFileImport() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _LocalFileImportSheet(
          templates: widget.controller.customImportTemplates,
          onSaveTemplate: widget.controller.saveCustomImportTemplate,
          onImport: (String raw,
                  {required core.ImportFormatChoice format,
                  core.CustomImportTemplate? customTemplate}) =>
              _importFromRaw(raw,
                  sheetContext: sheetContext,
                  format: format,
                  customTemplate: customTemplate),
        );
      },
    );
  }

  /// 粘贴配置： multi-line paste (YAML / JSON / base64 payload),
  /// prefilled from the clipboard.
  Future<void> _startPasteConfigImport() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _PasteConfigSheet(
          initialText: data?.text ?? '',
          templates: widget.controller.customImportTemplates,
          onSaveTemplate: widget.controller.saveCustomImportTemplate,
          onImport: (String raw,
                  {required core.ImportFormatChoice format,
                  core.CustomImportTemplate? customTemplate}) =>
              _importFromRaw(raw,
                  sheetContext: sheetContext,
                  format: format,
                  customTemplate: customTemplate),
        );
      },
    );
  }

  /// 扫码导入： camera page (MobileQrScanner) decodes one QR code;
  /// the payload — subscription URL or node share link — goes
  /// through the same [_importFromRaw] flow as a pasted link,
  /// including the import-scope sheet. Choosing 手动粘贴 on the scan
  /// page (or a camera failure there) lands in link import instead.
  Future<void> _startScanImport() async {
    final QrScanOutcome? outcome = await widget.qrScanner.scan(context);
    if (!mounted || outcome == null) return;
    if (outcome.manualPaste) {
      await _startLinkImport();
      return;
    }
    final String scanned = outcome.text?.trim() ?? '';
    if (scanned.isNotEmpty) await _importFromRaw(scanned);
  }

  /// 协议地址导入： prefill from the clipboard, then import.
  /// Nodes only — pasted YAML's strategy groups/rules are dropped
  /// with a toast, never the choice sheet. One single share link
  /// is converted instead: parsed, then opened in the self-built
  /// editor to check before saving (link <-> form); cancelling
  /// returns to this sheet with the link still in place.
  Future<void> _startProtocolImport() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _ProtocolImportSheet(
          initialText: data?.text ?? '',
          templates: widget.controller.customImportTemplates,
          onSaveTemplate: widget.controller.saveCustomImportTemplate,
          onImport: (String raw,
              {required core.ImportFormatChoice format,
              core.CustomImportTemplate? customTemplate}) async {
            final core.ProxyNode? single =
                singleShareLinkNodeForSelfBuilt(raw, format: format);
            if (single != null) {
              return _startSelfBuiltNode(initial: single, fromLink: true);
            }
            return _importFromRaw(
              raw,
              sheetContext: sheetContext,
              forceNodesOnly: true,
              format: format,
              customTemplate: customTemplate,
            );
          },
        );
      },
    );
  }

  /// 自建节点： the one manual-node form (SelfBuiltNodeEditorSheet,
  /// A 路) — every protocol, including the socks/http nodes the old
  /// 网页代理 entry used to create, so that entry is merged into
  /// this one instead of two overlapping manual forms. The result
  /// is saved into manualNodes as a plain ProxyNode; a duplicate
  /// name/id is resolved explicitly (覆盖 / 另存副本 / 返回修改）,
  /// never silently overwritten. [initial] pre-fills the form
  /// (single share link parsed by the protocol-address entry);
  /// returns true when a node was saved.
  Future<bool> _startSelfBuiltNode({
    core.ProxyNode? initial,
    bool fromLink = false,
  }) async {
    core.ProxyNode? formInitial = initial;
    while (true) {
      final core.ProxyNode? result = await SelfBuiltNodeEditorSheet.show(
        context,
        initial: formInitial,
        existingNames: <String>{
          for (final core.ProxyNode n in widget.controller.manualNodes) n.name,
        },
      );
      if (result == null || !mounted) return false;
      final core.ProxyNode candidate = normalizeSelfBuiltManualNode(result);
      final ({core.ProxyNode? node, bool backToForm}) resolution =
          await resolveSelfBuiltManualSave(
        context,
        widget.controller,
        candidate,
      );
      if (!mounted) return false;
      if (resolution.backToForm) {
        formInitial = candidate;
        continue;
      }
      final core.ProxyNode? node = resolution.node;
      if (node == null) return false;
      widget.controller.addManualNode(node);
      widget.engine?.notifyExternalConfigChange();
      showSkySnackBar(
        context,
        fromLink
            ? '已保存自建节点「${node.name}」，可在「全部」中查看'
            : '已添加自建节点「${node.name}」，可在「全部」中查看',
      );
      return true;
    }
  }

  Future<void> _startEndpoint() async {
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return const _EndpointSheet();
      },
    );
    if (result == null || !mounted) return;
    // WireGuard only: Tailscale endpoints are not in the bundled
    // libbox build, so there is deliberately no Tailscale entry
    // here (the sheet says so explicitly instead of creating a
    // dead node).
    final String endpoint = result['endpoint'] ?? '';
    final int colon = endpoint.lastIndexOf(':');
    final String host = colon > 0 ? endpoint.substring(0, colon) : endpoint;
    final int port = colon > 0
        ? int.tryParse(endpoint.substring(colon + 1)) ?? 51820
        : 51820;
    widget.controller.addManualNode(
      wireGuardNode(
        name: result['name'] ?? '',
        server: host,
        port: port,
        privateKey: result['privateKey'] ?? '',
        peerPublicKey: result['publicKey'] ?? '',
      ),
    );
    showSkySnackBar(context, '已添加端点，可在「全部」中查看');
  }

  Future<void> _startLanShare() async {
    final Map<String, Object>? result =
        await showModalBottomSheet<Map<String, Object>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _LanShareSheet(
          initialEnabled: _lanShareEnabled,
          initialPort: _lanPort,
          initialUsername: widget.controller.settings.lanUsername,
          initialPassword: widget.controller.settings.lanPassword,
        );
      },
    );
    if (result == null || !mounted) return;
    widget.controller.setLanShare(
      enabled: result['enabled']! as bool,
      port: int.tryParse(result['port']! as String) ?? 7890,
      authEnabled: result['auth']! as bool,
      username: (result['username'] as String?) ?? '',
      password: (result['password'] as String?) ?? '',
    );
    showSkySnackBar(
      context,
      _lanShareEnabled ? '局域网共享已保存（端口 $_lanPort），连接后生效' : '局域网共享已关闭',
    );
  }

  Future<ImportScope?> _showScopeSheet(
    BuildContext sheetContext, {
    bool isUpdate = false,
    bool isTemplate = false,
  }) {
    return showModalBottomSheet<ImportScope>(
      context: sheetContext,
      isScrollControlled: true,
      builder: (BuildContext context) {
        return _ImportScopeSheet(isUpdate: isUpdate, isTemplate: isTemplate);
      },
    );
  }

  // ------------------------------------------------------------------
  // Subscription card actions
  // ------------------------------------------------------------------

  Future<String?> _editText({
    required String title,
    required String subtitle,
    required String label,
    required String initial,
    TextInputType? keyboardType,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _TextEditSheet(
          title: title,
          subtitle: subtitle,
          label: label,
          initial: initial,
          keyboardType: keyboardType,
        );
      },
    );
  }

  Future<void> _sourceMenuAction(
    SubscriptionSource source,
    String action,
  ) async {
    switch (action) {
      case 'moveTop':
      case 'moveUp':
      case 'moveDown':
        _moveSource(source, action);
      case 'rename':
        final String? name = await _editText(
          title: '重命名订阅',
          subtitle: '只改本地显示名称，不影响订阅内容。',
          label: '订阅名称',
          initial: source.name,
        );
        if (name == null || name.trim().isEmpty || !mounted) return;
        final String newName = name.trim();
        widget.controller.renameSubscription(source.id, newName);
        showSkySnackBar(context, '已重命名为「$newName」');
      case 'editUrl':
        core.Subscription? current;
        for (final core.Subscription sub in widget.controller.subscriptions) {
          if (sub.id == source.id) current = sub;
        }
        final String? url = await _editText(
          title: '编辑订阅地址',
          subtitle: '保存后下次更新将从新地址拉取。',
          label: '订阅地址',
          initial: current?.url ?? '',
          keyboardType: TextInputType.url,
        );
        if (url == null || url.trim().isEmpty || !mounted) return;
        widget.controller.updateSubscriptionUrl(source.id, url.trim());
        showSkySnackBar(context, '订阅地址已更新');
      case 'autoUpdate':
        final int? picked = await showModalBottomSheet<int>(
          context: context,
          isScrollControlled: true,
          builder: (BuildContext sheetContext) {
            return _AutoUpdateSheet(
                intervalHours: source.autoUpdateIntervalHours);
          },
        );
        if (picked == null || !mounted) return;
        widget.controller.setUpdateIntervalHours(source.id, picked);
        showSkySnackBar(
            context,
            picked <= 0
                ? '已关闭自动更新'
                : '自动更新：${autoUpdateIntervalLabel(picked)}');
      case 'scope':
        // Explicit choice sheet instead of a blind toggle: cancel
        // leaves the remembered scope untouched, and a template
        // subscription keeps its 路由模板 option.
        final ImportScope current =
            _scopeBySourceId[source.id] ?? ImportScope.nodesOnly;
        final ImportScope? picked = await _showScopeSheet(
          context,
          isUpdate: true,
          isTemplate: current == ImportScope.nodesAndTemplate,
        );
        if (picked == null || !mounted) return;
        widget.controller.rememberScope(picked.name, source.id);
        showSkySnackBar(
            context,
            switch (picked) {
              ImportScope.nodesOnly => '更新方式：只更新节点，保留本地策略',
              ImportScope.nodesAndPools => '更新方式：节点和出口池一起更新',
              ImportScope.nodesAndStrategy => '更新方式：节点和策略一起更新',
              ImportScope.nodesAndTemplate => '更新方式：节点和路由模板一起更新',
            });
      case 'rollbackUpdate':
        _rollbackUpdate(source);
      case 'export':
        core.Subscription? current;
        for (final core.Subscription sub in widget.controller.subscriptions) {
          if (sub.id == source.id) current = sub;
        }
        final String url = current?.url.trim() ?? '';
        if (url.isEmpty) {
          // 手动添加 has no subscription URL to share.
          showSkySnackBar(context, '手动添加没有订阅链接，可逐个分享节点');
          return;
        }
        await showQrShareSheet(
          context,
          title: '分享订阅',
          subtitle: source.name,
          data: url,
          copyLabel: '复制订阅链接',
          copiedMessage: '订阅链接已复制（含凭据，勿公开传播）',
          warning: '对方扫码或粘贴链接即可导入此订阅。'
              '链接内含订阅凭据，请勿公开传播。',
        );
      case 'delete':
        final bool? confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) {
            return AlertDialog(
              title: const Text('删除订阅'),
              content: Text(
                '「${source.name}」及其 ${source.nodeCount} 个节点将被移除。'
                '删除后可在提示中撤销。',
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  style: TextButton.styleFrom(
                    foregroundColor: context.palette.danger,
                  ),
                  child: const Text('删除'),
                ),
              ],
            );
          },
        );
        if (confirmed != true || !mounted) return;
        if (source.id == 'manual') {
          final List<core.ProxyNode> snapshot =
              List<core.ProxyNode>.of(widget.controller.manualNodes);
          for (final core.ProxyNode n in snapshot) {
            widget.controller.removeManualNode(n.id);
          }
          widget.engine?.notifyExternalConfigChange();
          _showActionSnackBar(
            '已删除「${source.name}」',
            actionLabel: '撤销',
            onAction: () {
              widget.controller.restoreManualNodes(snapshot);
              widget.engine?.notifyExternalConfigChange();
            },
          );
        } else {
          final DeletedSubscriptionSnapshot? snapshot =
              widget.controller.captureSubscriptionDeletion(source.id);
          widget.controller.deleteSubscription(source.id);
          widget.engine?.notifyExternalConfigChange();
          if (snapshot == null) {
            showSkySnackBar(context, '已删除「${source.name}」');
          } else {
            _showActionSnackBar(
              '已删除「${source.name}」',
              actionLabel: '撤销',
              onAction: () {
                widget.controller.restoreDeletedSubscription(snapshot);
                widget.engine?.notifyExternalConfigChange();
              },
            );
          }
        }
    }
  }

  // ------------------------------------------------------------------
  // Node actions (long-press / more menu, chain proxy)
  // ------------------------------------------------------------------

  /// Node detail sheet （长按 / 「更多」菜单「查看节点详情」): server /
  /// port / transport / TLS / latency / source, secrets masked.
  /// Editing lives inside it too — manual nodes edit for real,
  /// subscription nodes get the copy-as-manual path (a direct
  /// edit would be wiped by the next subscription update).
  Future<void> _openNodeDetail(ExitNode node) => showNodeDetailSheet(
        context,
        controller: widget.controller,
        node: node,
        onConfigChanged: () => widget.engine?.notifyExternalConfigChange(),
      );

  /// 「更多」菜单「编辑节点」: same editor as the detail sheet's button,
  /// including the subscription-node block + copy-as-manual path.
  Future<void> _editNode(ExitNode node) async {
    await showNodeEditSheet(
      context,
      controller: widget.controller,
      node: node,
      onConfigChanged: () => widget.engine?.notifyExternalConfigChange(),
    );
  }

  /// Local overlay editor （节点本地覆盖层）: alias / region /
  /// force-usable / hidden, stored beside the subscription so
  /// updates never wipe it.
  Future<void> _editNodeOverride(ExitNode node) async {
    final core.ProxyNode? raw = _coreNodeById(node.id);
    if (raw == null) return;
    final core.NodeOverride? existing =
        widget.controller.nodeOverrideOf(node.id);
    final TextEditingController aliasController =
        TextEditingController(text: existing?.alias ?? '');
    final TextEditingController regionController =
        TextEditingController(text: existing?.region ?? '');
    bool forceUsable = existing?.forceUsable ?? false;
    bool hidden = existing?.hidden ?? false;
    final bool? saved = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) =>
            AlertDialog(
          title: const Text('本地覆盖'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '只改本机显示与归组，订阅更新不会冲掉。原名：${raw.name}',
                  style: AppText.of(context).caption(),
                ),
                const SizedBox(height: AppSpacing.md),
                TextField(
                  key: const ValueKey<String>('node-override-alias'),
                  controller: aliasController,
                  decoration: skyInputDecoration(
                    context,
                    label: '别名',
                    hint: '留空用原名',
                    icon: Icons.label_outline,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  key: const ValueKey<String>('node-override-region'),
                  controller: regionController,
                  decoration: skyInputDecoration(
                    context,
                    label: '地区代码',
                    hint: '如 HK / JP，留空不覆盖',
                    icon: Icons.public_outlined,
                  ),
                ),
                if (raw.isInfoNode)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('信息节点强制可用'),
                    subtitle: const Text('把它当真实出口进池与编译'),
                    value: forceUsable,
                    onChanged: (bool v) =>
                        setDialogState(() => forceUsable = v),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('隐藏节点'),
                  subtitle: const Text('不进池与选择列表，本页仍可取消隐藏'),
                  value: hidden,
                  onChanged: (bool v) => setDialogState(() => hidden = v),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            if (existing != null)
              TextButton(
                onPressed: () {
                  widget.controller.setNodeOverride(node.id, null);
                  widget.engine?.notifyExternalConfigChange();
                  Navigator.of(dialogContext).pop(false);
                  showSkySnackBar(context, '已清除「${raw.name}」的本地覆盖');
                },
                child: const Text('清除覆盖'),
              ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;
    final String alias = aliasController.text.trim();
    final String region = regionController.text.trim().toUpperCase();
    widget.controller.setNodeOverride(
      node.id,
      core.NodeOverride(
        alias: alias.isEmpty ? null : alias,
        region: region.isEmpty ? null : region,
        forceUsable: forceUsable,
        hidden: hidden,
      ),
    );
    widget.engine?.notifyExternalConfigChange();
    showSkySnackBar(context, '已保存「${raw.name}」的本地覆盖');
  }

  Future<void> _nodeMenu(ExitNode node) async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final String? upstream = _upstreamSummary(node.id);
        final bool isManual = widget.controller.manualNodes.any(
          (core.ProxyNode n) => n.id == node.id,
        );
        return _SheetScaffold(
          title: node.name,
          subtitle: '${node.regionName} · ${node.protocol} · '
              '${node.sourceName}'
              '${upstream == null ? '' : ' · $upstream'}',
          cancelLabel: '关闭',
          children: <Widget>[
            _menuTile(
              sheetContext,
              Icons.info_outline,
              '查看节点详情',
              'detail',
              subtitle: '服务器、端口、传输/TLS、延迟与来源；敏感信息打码',
            ),
            _menuTile(
              sheetContext,
              Icons.edit_outlined,
              '编辑节点',
              'edit',
              subtitle: isManual
                  ? '自建/手动节点：用自建表单改参数，保存立即生效'
                  : '订阅节点不能直接改（更新会冲掉），点开可复制为手动节点再编辑',
            ),
            if (!node.isUnsupported) ...<Widget>[
              _menuTile(
                sheetContext,
                Icons.alt_route_outlined,
                upstream == null ? '设置上游（链式）' : '更换上游',
                'detour',
              ),
              _menuTile(sheetContext, Icons.bolt_outlined, '测速此节点', 'speed'),
              _menuTile(
                sheetContext,
                _isFavorite(node.id) ? Icons.star : Icons.star_border,
                _isFavorite(node.id) ? '取消全局收藏' : '全局收藏（全部池置顶）',
                'favorite',
              ),
            ],
            _menuTile(
              sheetContext,
              Icons.tune_outlined,
              '本地覆盖（别名 / 地区 / 隐藏）',
              'override',
              subtitle: '只改本机显示与归组，不改服务器；订阅更新不会冲掉',
            ),
            _menuTile(sheetContext, Icons.ios_share_outlined, '分享节点', 'share'),
            _menuTile(
              sheetContext,
              Icons.palette_outlined,
              '单卡样式',
              'cardStyle',
              subtitle: '只改这一张节点卡的外观与信息样式，恢复默认跟随全局',
            ),
            _menuTile(
              sheetContext,
              Icons.delete_outline,
              '删除节点',
              'delete',
              danger: true,
            ),
          ],
        );
      },
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'detail':
        await _openNodeDetail(node);
      case 'edit':
        await _editNode(node);
      case 'override':
        await _editNodeOverride(node);
      case 'speed':
        await _speedTestNode(node);
      case 'favorite':
        widget.controller.toggleFavoriteNode(node.id);
        showSkySnackBar(
          context,
          _isFavorite(node.id)
              ? '已全局收藏 ${node.name}，全部池置顶'
              : '已取消全局收藏 ${node.name}',
        );
      case 'cardStyle':
        await showCardStyleEditorSheet(
          context,
          scope: CardStyleScope.proxy,
          slotId: 'node.${node.id}',
          slotLabel: node.name,
        );
      case 'detour':
        await _pickDetour(node);
      case 'share':
        final core.ProxyNode? coreNode = _coreNodeById(node.id);
        if (coreNode == null) {
          showSkySnackBar(context, '节点数据不存在，无法生成分享链接');
          return;
        }
        final ShareExport export = shareExportOf(coreNode);
        await showQrShareSheet(
          context,
          title: '分享节点',
          subtitle: node.name,
          data: export.text,
          copyLabel: export.isJsonFallback ? '复制节点 JSON' : '复制节点链接',
          copiedMessage: export.isJsonFallback
              ? '节点 JSON 已复制（含凭据，勿公开传播）'
              : '节点分享链接已复制（含凭据，勿公开传播）',
          warning: export.isJsonFallback
              ? '此节点有标准链接装不下的参数，已改用 SkyLane 节点 JSON 分享，'
                  '在 SkyLane 粘贴即可导入。内含节点凭据，请勿公开传播。'
              : '对方扫码或在任意客户端粘贴链接即可导入此节点。'
                  '链接内含节点凭据，请勿公开传播。',
        );
      case 'delete':
        final bool isManual = widget.controller.manualNodes.any(
          (core.ProxyNode n) => n.id == node.id,
        );
        if (!isManual) {
          showSkySnackBar(context, '订阅节点请通过更新或删除订阅移除');
          return;
        }
        final List<core.ProxyNode> snapshot =
            List<core.ProxyNode>.of(widget.controller.manualNodes);
        final List<core.ChainHop> upstreamHops =
            widget.controller.nodeChainHopsOf(node.id);
        widget.controller.removeManualNode(node.id);
        widget.controller.setNodeChainHops(node.id, const <core.ChainHop>[]);
        widget.engine?.notifyExternalConfigChange();
        _showActionSnackBar(
          '已删除 ${node.name}',
          actionLabel: '撤销',
          onAction: () {
            widget.controller.restoreManualNodes(snapshot);
            if (upstreamHops.isNotEmpty) {
              widget.controller.setNodeChainHops(node.id, upstreamHops);
            }
            widget.engine?.notifyExternalConfigChange();
          },
        );
    }
  }

  Widget _menuTile(
    BuildContext sheetContext,
    IconData icon,
    String label,
    String value, {
    bool danger = false,
    String? subtitle,
  }) {
    final Color color =
        danger ? context.palette.danger : context.palette.textPrimary;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 18, color: color),
      title: Text(label, style: AppText.of(context).body(color)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(fontSize: AppType.bodyCompact),
            ),
      onTap: () => Navigator.of(sheetContext).pop(value),
    );
  }

  /// Node upstream editor: the same shared multi-hop
  /// ChainHopsEditor as the rule editor (one switch, four
  /// choices per hop, delete/reorder), saving through
  /// setNodeChainHops so the compiler dials hop1 → hop2 → …
  /// → this node. Legacy single detours open as one hop.
  Future<void> _pickDetour(ExitNode node) async {
    final EngineController? engine = widget.engine;
    final List<core.ExitPool> pools =
        engine?.profile.pools ?? const <core.ExitPool>[];
    List<core.ProxyNode> membersOf(core.ExitPool pool) =>
        engine?.poolMembers(pool) ?? const <core.ProxyNode>[];
    // Candidates must come from the same node set the compiler
    // receives (enabled sources, overlays applied, hidden nodes
    // out): allNodes also carries disabled-subscription / hidden
    // nodes, and picking one saved an upstream the compiled
    // config could not resolve. Stored-hop labels still resolve
    // against allNodes so a stale hop can be named in the notice.
    final List<core.ProxyNode> allNodes = widget.controller.visibleNodes;
    core.ProxyNode? nodeById(String? id) {
      if (id == null) return null;
      for (final core.ProxyNode n in widget.controller.allNodes) {
        if (n.id == id) return n;
      }
      return null;
    }

    final List<core.ChainHop> stored =
        widget.controller.nodeChainHopsOf(node.id);
    final ({List<core.ChainHop> hops, String? notice}) sanitizedResult =
        sanitizeChainHops(
      stored,
      pools: pools,
      exitPoolId: null,
      membersOf: membersOf,
      nodeById: nodeById,
      nodeCandidates: chainNodeCandidates(allNodes, excludeNodeId: node.id),
      excludeNodeId: node.id,
    );
    bool chainOn = stored.isNotEmpty;
    List<core.ChainHop> hops = sanitizedResult.hops;
    String? error;
    final String? ownFront = _detourByNodeId[node.id] == null
        ? null
        : nodeById(_detourByNodeId[node.id])?.name;
    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            return _SheetScaffold(
              title: '设置上游',
              subtitle: '流量先经各跳再到「${node.name}」；'
                  '同一节点/池不能重复成环，失效的跳保存前会拦下说明。',
              children: <Widget>[
                ChainHopsEditor(
                  enabled: chainOn,
                  onEnabledChanged: (bool v) =>
                      setSheetState(() => chainOn = v),
                  hops: hops,
                  onHopsChanged: (List<core.ChainHop> v) =>
                      setSheetState(() => hops = v),
                  pools: pools,
                  membersOf: membersOf,
                  nodes: allNodes,
                  exitLabel: node.name,
                  excludeNodeId: node.id,
                  selfFrontNames: <String>[
                    if (ownFront != null) ownFront,
                  ],
                  offSubtitle: ownFront == null
                      ? '关：直连拨号到「${node.name}」，不经任何前置。'
                      : '关：直连拨号到「${node.name}」，'
                          '它自带前置（$ownFront）也一并去掉。',
                  onCreatePool: engine == null
                      ? null
                      : (BuildContext ctx) async {
                          final Set<String> taken = <String>{
                            for (final core.ExitPool pool in pools) pool.name,
                            // Stashed pools keep their names too.
                            for (final core.ExitPool pool
                                in engine.profile.preservedBuiltinPools.values)
                              if (engine.profile.poolById(pool.id) == null)
                                pool.name,
                            for (final core.ExitPool pool
                                in engine.profile.preservedScenePools.values)
                              if (engine.profile.poolById(pool.id) == null)
                                pool.name,
                          };
                          String initialName = '前置池';
                          int suffix = 2;
                          while (taken.contains(initialName)) {
                            initialName = '前置池${suffix++}';
                          }
                          final PoolEditorResult? result =
                              await showPoolEditorSheet(
                            ctx,
                            nodes: <PoolEditorNode>[
                              for (final ExitNode n in _usableNodes)
                                PoolEditorNode(
                                  id: n.id,
                                  name: n.name,
                                  regionCode: n.regionCode,
                                  protocolLabel: n.protocol,
                                  sourceName: n.sourceName,
                                  latencyLabel: n.latencyLabel,
                                  sourceId:
                                      _coreNodeById(n.id)?.subscriptionId ??
                                          core.kManualSourceId,
                                  protocolWire:
                                      _coreNodeById(n.id)?.protocol.wireName ??
                                          '',
                                ),
                            ],
                            initialName: initialName,
                            otherPoolNames: taken.toList(),
                            allowDelete: false,
                            globalProbeUrl: engine.globalProbeUrl,
                            probeUrlTester: engine.probeUrlReachable,
                          );
                          if (result == null || result.pool == null) {
                            return null;
                          }
                          engine.upsertPool(result.pool!);
                          return result.pool;
                        },
                  controller: widget.controller,
                  sourceNameOf: (core.ProxyNode n) =>
                      n.subscriptionId == null ? '手动添加' : '订阅节点',
                  latencyOf: (String id) => widget.controller.latencyOf(id),
                  detourNameOf: _upstreamNameOf,
                  initialNotice: sanitizedResult.notice,
                ),
                if (error != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    error!,
                    style: AppText.of(context)
                        .caption()
                        .copyWith(color: context.palette.danger),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: () {
                      if (chainOn) {
                        final String? chainError = chainHopsError(
                          hops,
                          pools: pools,
                          exitPoolId: null,
                          membersOf: membersOf,
                          nodeById: nodeById,
                          nodeCandidates: chainNodeCandidates(allNodes,
                              excludeNodeId: node.id),
                          excludeNodeId: node.id,
                        );
                        if (chainError != null) {
                          setSheetState(() => error = chainError);
                          return;
                        }
                      }
                      Navigator.of(context).pop(true);
                    },
                    child: const Text('保存'),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved != true || !mounted) return;
    widget.controller
        .setNodeChainHops(node.id, chainOn ? hops : const <core.ChainHop>[]);
    widget.engine?.notifyExternalConfigChange();
    setState(() {});
    final String? summary = _upstreamSummary(node.id);
    showSkySnackBar(
      context,
      summary == null
          ? '${node.name} 已改为直连（已保存，连接时生效）'
          : '${node.name} 将$summary（已保存，连接时生效）',
    );
  }

  /// Tapping a node on 全部 (incl. the 未分组 filter) pins it
  /// as the default
  /// pool's manual exit — the same pool the home card governs,
  /// so the highlight, home exit and real traffic agree. A node
  /// outside the default pool asks before joining it; nothing
  /// is fake-highlighted.
  Future<void> _selectNode(ExitNode node) async {
    if (node.isInfo) {
      showSkySnackBar(context, '这是订阅信息节点（${node.name}），不能设为出口');
      return;
    }
    if (node.isUnsupported) {
      showSkySnackBar(
          context, '「${node.name}」${unsupportedNodeDetailLabel(node)}');
      return;
    }
    final EngineController? engine = widget.engine;
    final core.ExitPool? pool = engine?.primaryPool;
    if (engine == null || pool == null) {
      showSkySnackBar(
        context,
        context.pick(
            '暂无默认出口池，无法固定节点', 'No default exit pool to pin this node to'),
      );
      return;
    }
    final bool inPool =
        engine.poolMembers(pool).any((core.ProxyNode n) => n.id == node.id);
    final bool excluded = pool.excludedNodeIds.contains(node.id);
    if (!inPool) {
      final bool? join = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title:
              Text(context.pick('加入默认出口池？', 'Add to the default exit pool?')),
          content: Text(context.pick(
            '「${node.name}」不在默认出口池「${pool.name}」中。'
                '${excluded ? '它目前被排除在该池外。' : ''}'
                '加入并固定为手动出口后，首页与实际流量都会走它。',
            'This node is not in the default pool "${pool.name}". '
                'Adding and pinning it makes home and real traffic use it.',
          )),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(context.tr('取消')),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(context.pick('加入并固定', 'Add and pin')),
            ),
          ],
        ),
      );
      if (join != true || !mounted) return;
      engine.upsertPool(pool.copyWith(
        nodeIds: <String>[
          ...pool.nodeIds,
          if (!pool.nodeIds.contains(node.id)) node.id,
        ],
        excludedNodeIds:
            pool.excludedNodeIds.where((String id) => id != node.id).toList(),
      ));
    }
    engine.setPoolSelector(
      pool.id,
      selectorType: core.SelectorType.manual,
      selectedNodeId: node.id,
    );
    widget.controller.setSelectedNodeId(node.id);
    final int boundRules = engine.profile.policies
        .where((core.FlowPolicy pol) => pol.poolId == pool.id)
        .length;
    showSkySnackBar(
      context,
      context.pick(
        '已固定默认出口为 ${node.name}（兜底池模式：手动；影响共用本池的 $boundRules 条规则）',
        'Default exit pinned to ${node.name} (pool mode: manual; '
            'affects $boundRules rules using this pool)',
      ),
    );
  }

  /// 定位当前 on 全部： resolve the default pool's current node,
  /// clear any search/filter hiding it (and say so), expand
  /// paging, scroll and glow. Direct / reject / empty explain.
  Future<void> _locateCurrentAll() async {
    final CurrentExit? current = _primaryCurrent;
    if (current == null || current.basis == CurrentExitBasis.none) {
      showSkySnackBar(
        context,
        context.pick(
            '默认出口池暂无当前节点（空池或尚未测速）', 'The default pool has no current node yet'),
      );
      return;
    }
    if (current.isDirect || current.isReject) {
      showSkySnackBar(
        context,
        current.isDirect
            ? context.pick('默认出口当前走直连，没有当前节点可定位',
                'The default exit goes direct; no node to locate')
            : context.pick('默认出口当前为拦截，没有当前节点可定位',
                'The default exit rejects traffic; no node to locate'),
      );
      return;
    }
    await _locateNodeInAll(current.node!.id);
  }

  Future<void> _locateNodeInAll(String nodeId) async {
    bool cleared = false;
    if (!_filteredNodes.any((ExitNode n) => n.id == nodeId)) {
      if (_query.isNotEmpty || _nodeFilter != '全部') {
        _query = '';
        _queryController.clear();
        _nodeFilter = '全部';
        cleared = true;
      }
    }
    final List<ExitNode> nodes = _filteredNodes;
    final int index = nodes.indexWhere((ExitNode n) => n.id == nodeId);
    if (index < 0) {
      showSkySnackBar(
        context,
        context.pick(
            '该节点不在全部列表中（订阅已停用或已隐藏）', 'That node is not in the all-nodes list'),
      );
      return;
    }
    setState(() {
      if (_allNodesCap <= index) _allNodesCap = index + 1;
      _highlightId = nodeId;
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightId = null);
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    // Far rows may not be built yet in the page ListView: jump
    // near the estimated offset first, then align precisely.
    if (_rowKey('all', nodeId).currentContext == null &&
        _scrollController.hasClients) {
      final double estimate = (index * (AppSpacing.rowHeight + AppSpacing.sm))
          .clamp(0, _scrollController.position.maxScrollExtent);
      _scrollController.jumpTo(estimate);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    await scrollRowIntoView(context, _rowKey('all', nodeId));
    if (cleared && mounted) {
      showSkySnackBar(
        context,
        context.pick('已清除搜索与筛选并定位当前节点',
            'Cleared search and filters and located the current node'),
      );
    }
  }

  /// Filter/sort drawer for 全部： 显示范围 + 排序， applied
  /// immediately, drawer stays open for a second change.
  void _openAllFilterDrawer() {
    showFilterDrawer(
      context,
      title: '筛选与排序',
      footerNote: context.pick(
        '「收藏」只含全局收藏；仅本池收藏只在对应池内置顶，不出现在这里。'
            '「未分组」是不在任何出口池中的节点。',
        'Favorites here means global favorites only; pool-only '
            'favorites pin inside their pool. Ungrouped means '
            'nodes in no exit pool.',
      ),
      sections: (BuildContext sheetContext) => <Widget>[
        StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            void apply(VoidCallback change) {
              setState(() {
                change();
                _allNodesCap = _nodePageSize;
              });
              sheetSetState(() {});
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const DrawerSectionLabel('显示范围'),
                for (final String filter in const <String>[
                  '全部',
                  '可用',
                  '收藏',
                  '未分组'
                ])
                  DrawerOptionTile(
                    label: context.tr(filter),
                    selected: _nodeFilter == filter,
                    onTap: () => apply(() => _nodeFilter = filter),
                  ),
                const DrawerSectionLabel('排序'),
                for (final String mode in const <String>['延迟评分', '延迟', '名称'])
                  DrawerOptionTile(
                    label: context.tr(mode),
                    selected: _sortMode == mode,
                    onTap: () => apply(() => _sortMode = mode),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Group detail / search
  // ------------------------------------------------------------------

  bool _isPoolGroup(String groupId) =>
      widget.engine?.profile.poolById(groupId) != null;

  /// Header search: across subscriptions, groups and nodes.
  Future<void> _openSearch() async {
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _SearchSheet(
          currentNodeId: _primaryCurrentNodeId,
          sources: _sources,
          groups: _groups,
          nodes: _usableNodes,
          onNodeDetail: _openNodeDetail,
        );
      },
    );
    if (result == null || !mounted) return;
    switch (result['type']) {
      case 'node':
        setState(() {
          _segment = '全部';
          _query = '';
          _queryController.clear();
          _nodeFilter = '全部';
        });
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) await _locateNodeInAll(result['id']!);
      case 'group':
        // No separate detail drawer any more: the shared pool
        // expansion panel is the one editing surface, so search
        // just lands on the 出口 tab with that pool expanded.
        setState(() {
          _segment = '出口';
          _expandedProxyCards.add(
              ProxyCardStandard.foldKey(ProxyCardKind.pool, result['id']!));
          _exitKindFilter = '全部';
          // A searched disabled pool is hidden by default;
          // reveal it or the jump lands on a list without it.
          if (_disabledPoolIds.contains(result['id'])) {
            _showDisabledPools = true;
          }
        });
      case 'source':
        setState(() => _segment = '订阅');
    }
  }

  // ------------------------------------------------------------------
  // Layout
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
    // padding.bottom inside the shell body is the floating
    // nav's top edge (safe area + hover gap + text-scale-grown
    // height; see bottomAboveFloatingNav). The old
    // pageBottom + viewPadding formula read viewPadding, which
    // the Scaffold strips to zero in its body, so at large text
    // sizes / gesture-bar devices the last card ended up under
    // the bar. On 全部 the list also clears the 定位当前 capsule
    // (12 gap + ~51 tall at 2x + 12 breathing) so the last card
    // is fully visible above it at maximum scroll.
    final double navTopOffset = MediaQuery.paddingOf(context).bottom;
    final double listBottomClearance =
        _segment == '全部' ? navTopOffset + 76 : navTopOffset + AppSpacing.lg;
    // Floor: the pre-existing pageBottom + safe-area formula,
    // which is what applies where padding.bottom is only the
    // safe area (wide rail layout / bare embedding).
    final double listBottomFloor =
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom;
    final double listBottomPadding = listBottomClearance > listBottomFloor
        ? listBottomClearance
        : listBottomFloor;
    return Stack(
      children: <Widget>[
        // Lazy slivers, not one eager ListView child list:
        // group cards and node rows build only as they near
        // the viewport, so a profile with dozens of dedicated
        // pools (or thousands of nodes) no longer constructs
        // every card widget on each rebuild.
        CustomScrollView(
          controller: _scrollController,
          slivers: <Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.page,
                AppSpacing.page,
                listBottomPadding,
              ),
              sliver: SliverMainAxisGroup(
                slivers: <Widget>[
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _header(context),
                        if (_importFraction != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          // Stage text gets its own full-width
                          // line under the bar: beside the bar
                          // it was squeezed and capped at two
                          // lines, cutting long stage
                          // descriptions off.
                          LinearProgressIndicator(
                            value: _importFraction,
                            minHeight: 6,
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                          if (_importStage.isNotEmpty) ...<Widget>[
                            const SizedBox(height: AppSpacing.xs),
                            Text(_importStage,
                                style: AppText.of(context).caption()),
                          ],
                        ],
                        const SizedBox(height: AppSpacing.s18),
                        SegmentedCapsule(
                          options: <String>[
                            '订阅 · ${_sources.length}',
                            '出口 · $_shownExitCount',
                            '全部 · ${_visibleNodes.length}',
                          ],
                          selected: _segmentLabel(),
                          onSelected: (String value) {
                            setState(() => _segment = value.split(' ·').first);
                          },
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],
                    ),
                  ),
                  if (_segment == '订阅') ..._subscriptionTabSlivers(context),
                  if (_segment == '出口') ..._exitsTabSlivers(context),
                  if (_segment == '全部') ..._allNodesTabSlivers(context),
                ],
              ),
            ),
          ],
        ),
        // 定位当前 stays reachable deep in the 全部 list; hidden
        // while the keyboard is up. Its bottom edge sits 12px
        // above the floating nav's real top edge at any text
        // scale / safe area (bottomAboveFloatingNav) — the old
        // fixed 82px + viewPadding offset slid under the bar
        // once it grew with large text, leaving only the
        // capsule's top half visible and tappable.
        if (_segment == '全部' && !keyboardUp)
          Positioned(
            right: AppSpacing.page,
            bottom: context.bottomAboveFloatingNav,
            child: Material(
              color: context.palette.capsuleSelected,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              elevation: 3,
              child: InkWell(
                onTap: _locateCurrentAll,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.my_location_outlined,
                        size: 16,
                        color: context.palette.capsuleSelectedText,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        context.tr('定位当前'),
                        style: AppText.of(context)
                            .bodySmall(context.palette.capsuleSelectedText)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  String _segmentLabel() {
    switch (_segment) {
      case '出口':
        return '出口 · $_shownExitCount';
      case '全部':
        return '全部 · ${_visibleNodes.length}';
      default:
        return '订阅 · ${_sources.length}';
    }
  }

  /// Large title, speed-test / search buttons, black circular +.
  Widget _header(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          // Title wraps at normal size beside the three 44px
          // actions instead of FittedBox-shrinking at 320px /
          // 2x text (EN "Proxy" at hero size).
          child: Text(
            context.tr('代理'),
            style: AppText.of(
              context,
            ).pageTitle().copyWith(fontSize: AppType.hero, height: 1.15),
          ),
        ),
        _headerIconButton(
          context,
          tooltip: context.tr('测速全部节点'),
          onTap: _speedTesting ? null : _speedTestAll,
          child: _speedTesting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  Icons.bolt,
                  size: 21,
                  color: context.palette.textPrimary,
                ),
        ),
        const SizedBox(width: AppSpacing.sm),
        _headerIconButton(
          context,
          tooltip:
              context.pick('搜索节点、出口与订阅', 'Search nodes, exits & subscriptions'),
          onTap: _openSearch,
          child: Icon(
            Icons.search,
            size: 21,
            color: context.palette.textPrimary,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Tooltip(
          message: context.tr('添加'),
          child: Material(
            color: context.palette.capsuleSelected,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: _openAddSheet,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Icon(
                  Icons.add,
                  size: 22,
                  color: context.palette.capsuleSelectedText,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _headerIconButton(
    BuildContext context, {
    required String tooltip,
    required VoidCallback? onTap,
    required Widget child,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.seg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.seg),
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.seg),
              border: Border.all(color: context.palette.border),
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  ResolvedCardStyle? _cardStyle(CardStyleScope scope, String slotId) =>
      context.hasCardStyleProvider
          ? context.resolvedCardStyle(scope: scope, slotId: slotId)
          : null;

  /// Centred empty state: icon disc, title, explanation and a
  /// black capsule action button.
  Widget _emptyState({
    required IconData icon,
    required String title,
    required String subtitle,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    // Compact empty state: explain + one practical action,
    // without half a screen of blank space when data is sparse.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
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
            child: Icon(icon, size: 26, color: context.palette.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            context.tr(title),
            textAlign: TextAlign.center,
            style: AppText.of(context).sectionTitle().copyWith(
                  fontSize: AppType.subtitle,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
            child: Text(
              context.tr(subtitle),
              textAlign: TextAlign.center,
              style: AppText.of(
                context,
              )
                  .bodySmall()
                  .copyWith(fontSize: AppType.bodyCompact, height: 1.5),
            ),
          ),
          if (actionLabel != null) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _BlackCapsuleButton(label: actionLabel, onTap: onAction ?? () {}),
          ],
        ],
      ),
    );
  }

  // --- 订阅 segment ---------------------------------------------------

  List<Widget> _subscriptionTabSlivers(BuildContext context) => <Widget>[
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _subscriptionTab(context),
          ),
        ),
      ];

  List<Widget> _subscriptionTab(BuildContext context) {
    if (_sources.isEmpty) {
      return <Widget>[
        _emptyState(
          icon: Icons.cloud_off_outlined,
          title: '还没有订阅',
          subtitle: '通过链接、扫码、本地文件或粘贴配置添加订阅，'
              '节点全部保留（不去重），并按地区归组；更新时清除旧节点，自建节点不受影响。',
          actionLabel: '添加订阅',
          onAction: _openAddSheet,
        ),
      ];
    }
    return <Widget>[
      Row(
        children: <Widget>[
          _capsuleAction(Icons.refresh, '全部更新', () async {
            final (int ok, int failed, int skipped) =
                await widget.controller.updateAllSubscriptions();
            if (mounted) {
              showSkySnackBar(
                  context,
                  '全部更新完成：$ok 成功${failed > 0 ? '，$failed 失败' : ''}'
                  '${skipped > 0 ? '，跳过 $skipped 个已停用' : ''}');
            }
          }, expand: true),
          const SizedBox(width: AppSpacing.sm),
          _capsuleAction(Icons.delete_outline, '清空全部', () async {
            final bool? yes = await showDialog<bool>(
              context: context,
              builder: (BuildContext c) => AlertDialog(
                title: const Text('清空全部订阅与节点？'),
                content: const Text('所有订阅源、手动节点与导入的策略模板都会删除，策略恢复默认场景。此操作不可恢复。'),
                actions: <Widget>[
                  TextButton(
                      onPressed: () => Navigator.of(c).pop(false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.of(c).pop(true),
                      child: Text('清空',
                          style: TextStyle(color: context.palette.danger))),
                ],
              ),
            );
            if (yes == true) {
              widget.controller.clearAllSubscriptionsAndNodes();
              if (mounted) showSkySnackBar(context, '已清空全部订阅与节点');
            }
          }, expand: true),
        ],
      ),
      const SizedBox(height: AppSpacing.cardGap),
      if (_enabledSources.length > 1) ...<Widget>[
        Text(
          '长按卡片拖拽排序（只改显示顺序，不影响路由优先级）；'
          '也可通过卡片菜单置顶 / 上移 / 下移。',
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
      _sourceReorderList(_enabledSources, disabledSection: false),
      if (_disabledSources.isNotEmpty) ...<Widget>[
        const SizedBox(height: AppSpacing.cardGap),
        InkWell(
          onTap: () => setState(() => _disabledExpanded = !_disabledExpanded),
          borderRadius: BorderRadius.circular(AppRadius.card),
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.cardPadding),
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.card),
              border: Border.all(color: context.palette.border),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.pause_circle_outline,
                  size: 18,
                  color: context.palette.textSecondary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '已停用 · ${_disabledSources.length}'
                    '（节点不参与选择，跳过自动/全部更新）',
                    style: AppText.of(context)
                        .bodySmall(context.palette.textSecondary)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Icon(
                  _disabledExpanded ? Icons.expand_less : Icons.expand_more,
                  color: context.palette.textMuted,
                ),
              ],
            ),
          ),
        ),
        if (_disabledExpanded) ...<Widget>[
          const SizedBox(height: AppSpacing.cardGap),
          _sourceReorderList(_disabledSources, disabledSection: true),
        ],
      ],
    ];
  }

  /// Long-press drag reorder for one section (enabled or
  /// disabled); order persists via the controller.
  Widget _sourceReorderList(
    List<SubscriptionSource> sources, {
    required bool disabledSection,
  }) {
    if (sources.isEmpty) return const SizedBox.shrink();
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: sources.length,
      onReorderItem: (int oldIndex, int newIndex) =>
          _reorderSources(disabledSection, oldIndex, newIndex),
      proxyDecorator: (Widget child, int index, Animation<double> anim) {
        return Material(
          color: AppColors.transparent,
          elevation: 6,
          borderRadius: BorderRadius.circular(AppRadius.card),
          child: child,
        );
      },
      itemBuilder: (BuildContext context, int i) {
        return Padding(
          key: ValueKey<String>('source-${sources[i].id}'),
          padding: EdgeInsets.only(
            bottom: i == sources.length - 1 ? 0 : AppSpacing.cardGap,
          ),
          child: ReorderableDelayedDragStartListener(
            index: i,
            child: _sourceCard(
              context,
              sources[i],
              dragHandle: ReorderableDragStartListener(
                index: i,
                child: Tooltip(
                  message: context.pick('拖动排序', 'Drag to reorder'),
                  child: SizedBox(
                    width: 28,
                    height: 44,
                    child: Icon(
                      Icons.drag_handle,
                      size: 20,
                      color: context.palette.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// One subscription as a proxy standard card （一种模板）:
  /// left status dot + full name, 属性行 （含策略 / 格式） and
  /// a folded summary of at most four fields （节点 / 更新）;
  /// palette+展开 on the title row, 拖拽 → 启用主开关 in the
  /// switch layer, and the bottom bar right-to-left: 「更多」
  /// rightmost, then 更新主操作， then 测速 as the extra action
  /// (手动添加's primary is 测速 itself, so no extra copy).
  /// Expanding hides the summary — its 节点 / 更新 fields move
  /// into 信息 instead of being said twice — and 信息 / 内容 /
  /// 操作 run full width below; 操作 only points at the bottom
  /// bar / 「更多」, never repeating a bottom-bar action. The
  /// 「更多」 menu keeps every management entry.
  Widget _sourceCard(
    BuildContext context,
    SubscriptionSource source, {
    Widget? dragHandle,
  }) {
    final bool hasQuota = source.totalGb > 0;
    final bool updating = _updatingIds.contains(source.id);
    final ImportScope scope =
        _scopeBySourceId[source.id] ?? ImportScope.nodesOnly;
    final String slotId =
        ProxyCardStandard.slotId(ProxyCardKind.subscription, source.id);
    final ResolvedCardStyle? style =
        _cardStyle(CardStyleScope.subscription, slotId);
    bool shows(CardInfoField field) =>
        style == null || style.fields.contains(field);
    final bool expanded = _cardExpanded(ProxyCardKind.subscription, source.id);
    final bool badgeOrCustom = style != null &&
        (style.infoStyle == CardInfoStyle.badge ||
            style.infoStyle == CardInfoStyle.custom);
    // 属性行（标题下）：含策略（常显，含/不含都标）/
    // 代理拉取（有才标）/ 格式芯片——属性不进信息样式
    // 字段门控。摘要节点数 / 更新时间按样式字段门控
    // （节点 / 更新时间勾选，简洁/徽标默认不勾则不显，
    // 与展开信息的主机/流量同一逻辑边界，不留死设置）。
    // 默认详细四项齐全：节点数 / 格式 / 含策略 / 更新。
    final Widget attributeChips = Wrap(
      spacing: AppSpacing.s6,
      runSpacing: AppSpacing.s6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        TagChip(
          label: source.containsStrategy ? '含策略' : '不含策略',
          color: source.containsStrategy
              ? AppColors.accentViolet
              : AppColors.neutral,
        ),
        if (source.id != 'manual' &&
            widget.controller.metaOf(source.id).fetchViaProxy)
          const TagChip(label: '代理拉取', color: AppColors.accent),
        TagChip(label: source.formatLabel, color: AppColors.accentBlue),
      ],
    );
    return Opacity(
      opacity: source.enabled ? 1 : 0.55,
      child: ProxyStandardCard(
        kind: ProxyCardKind.subscription,
        slotId: slotId,
        slotLabel: source.name,
        title: source.name,
        leading: Padding(
          padding: const EdgeInsets.only(top: AppSpacing.s6),
          child: StatusDot(
            color: source.healthy
                ? context.palette.success
                : context.palette.warning,
            size: 8,
          ),
        ),
        expanded: expanded,
        onToggle: () => _toggleCard(ProxyCardKind.subscription, source.id),
        // 主开关进摘要下方的开关层（展开正下方），拖拽在它前面；
        // 底部条只剩主操作 + 「更多」。
        mainSwitch: Switch(
          key: ValueKey<String>('source-enabled-${source.id}'),
          value: source.enabled,
          onChanged: (bool value) => _setSourceEnabled(source, value),
        ),
        dragHandle: dragHandle,
        sectionKeyPrefix: 'proxy-section-subscription-${source.id}',
        summaryFieldKeyPrefix: 'proxy-summary-subscription-${source.id}',
        headerExtra: SkyMoreActionsButton<String>(
          key: ValueKey<String>('source-actions-${source.id}'),
          tooltip: '更多操作',
          onSelected: (String action) => _sourceMenuAction(source, action),
          itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
            const PopupMenuItem<String>(value: 'moveTop', child: Text('置顶')),
            const PopupMenuItem<String>(value: 'moveUp', child: Text('上移')),
            const PopupMenuItem<String>(value: 'moveDown', child: Text('下移')),
            // 手动添加 has no URL / auto-update / share link;
            // only show actions that really apply.
            if (source.id != 'manual') ...<PopupMenuEntry<String>>[
              const PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
              const PopupMenuItem<String>(
                  value: 'editUrl', child: Text('编辑订阅地址')),
              PopupMenuItem<String>(
                value: 'autoUpdate',
                child: Text('自动更新：${source.autoUpdateLabel}'),
              ),
              if (source.containsStrategy)
                PopupMenuItem<String>(
                  value: 'scope',
                  child: Text(switch (scope) {
                    ImportScope.nodesOnly => '更新方式：只导入节点',
                    ImportScope.nodesAndPools => '更新方式：节点和出口池',
                    ImportScope.nodesAndStrategy => '更新方式：节点和策略',
                    ImportScope.nodesAndTemplate => '更新方式：节点和路由模板',
                  }),
                ),
              const PopupMenuItem<String>(value: 'export', child: Text('分享订阅')),
              if (widget.controller.subscriptionRollbackOf(source.id) != null)
                const PopupMenuItem<String>(
                    value: 'rollbackUpdate', child: Text('回滚上次更新')),
            ],
            PopupMenuItem<String>(
              value: 'delete',
              child:
                  Text('删除', style: TextStyle(color: context.palette.danger)),
            ),
          ],
        ),
        attributeRow: attributeChips,
        // 摘要硬封四字段（这里两字段）；展开隐藏摘要，
        // 节点 / 更新改在信息段说一次，不与摘要重复。
        summaryFields: expanded
            ? const <ProxySummaryField>[]
            : <ProxySummaryField>[
                if (shows(CardInfoField.node))
                  ProxySummaryField(
                    label: '节点',
                    child: _countCapsule(source.nodeCount),
                  ),
                // 一字段一事：摘要更新只说更新时间，到期
                // 进展开信息单独说，不拼进更新字段。
                if (shows(CardInfoField.updatedAt))
                  ProxySummaryField(
                    label: '更新',
                    value: source.updatedLabel,
                  ),
              ],
        // Rail primary action, folded and expanded alike
        // (never repeated in 操作）. 手动添加 has no update,
        // so its primary action is 测速.
        primaryAction: source.id == 'manual'
            ? ProxyCardPrimaryAction(
                label: _speedTesting ? '测速中' : '测速',
                icon: Icons.bolt_outlined,
                enabled: !_speedTesting,
                busy: _speedTesting,
                onTap: () => _speedTestNodes(
                  _sourceNodes(source),
                  scopeLabel: '「${source.name}」',
                  forceTcp: !source.enabled,
                  coverAll: true,
                ),
              )
            : ProxyCardPrimaryAction(
                label: updating ? '更新中…' : '更新',
                icon: Icons.refresh,
                enabled: !updating,
                busy: updating,
                onTap: () => _updateSource(source),
              ),
        // 测速并入底部条右往左排：更多（最右）→ 更新主操作
        // → 测速附加操作，折叠展开都在，不再只藏在操作段。
        // 手动添加主操作就是测速，不再加一份。测速在停用时
        // 仍可用（手动测速/更新不受停用影响）。
        extraActions: source.id == 'manual'
            ? const <Widget>[]
            : <Widget>[
                OutlinedButton.icon(
                  key: ValueKey<String>('source-speedtest-${source.id}'),
                  onPressed: _speedTesting
                      ? null
                      : () => _speedTestNodes(
                            _sourceNodes(source),
                            scopeLabel: '「${source.name}」',
                            forceTcp: !source.enabled,
                            coverAll: true,
                          ),
                  icon: _speedTesting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt_outlined, size: 16),
                  label: Text(context.pick(_speedTesting ? '测速中' : '测速',
                      _speedTesting ? 'Testing' : 'Speed test')),
                  style: OutlinedButton.styleFrom(
                    minimumSize:
                        const Size(0, SkyCardTemplate.railSlotMaxHeight),
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
        // 属性行已说含策略/代理拉取/格式；展开隐藏摘要后，
        // 信息段接过摘要的节点 / 更新（只说一次），外加摘要
        // 没说的主机（长主机独占一行，不挤芯片）。
        info: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (source.host.isEmpty)
              Text(
                source.id == 'manual'
                    ? context.pick('手动添加的节点没有订阅主机。',
                        'Manual nodes have no subscription host.')
                    : context.pick('暂无主机信息，订阅地址在「更多」里编辑。',
                        'No host info; edit the subscription URL from More.'),
                style: AppText.of(context).caption(),
              )
            else if (badgeOrCustom)
              CardInfoView(style: style, items: <CardInfoItem>[
                CardInfoItem(
                    field: CardInfoField.node,
                    label: context.pick('主机', 'Host'),
                    value: source.host),
              ])
            else if (shows(CardInfoField.node))
              Text(
                source.host,
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontSize: AppType.bodyCompact),
              )
            else
              Text(
                context.pick('主机字段已在卡片样式中隐藏', 'Host hidden by card style'),
                style: AppText.of(context).caption(),
              ),
            if (shows(CardInfoField.node) ||
                shows(CardInfoField.updatedAt)) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.s7,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (shows(CardInfoField.node))
                    _countCapsule(source.nodeCount),
                  if (shows(CardInfoField.updatedAt))
                    Text(
                      context.pick(
                        '更新 ${source.updatedLabel}',
                        'Updated ${source.updatedLabel}',
                      ),
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: AppType.bodyCompact),
                    ),
                  // 到期只在展开信息说一次（摘要不拼），
                  // 与更新同属更新时间字段门控。
                  if (shows(CardInfoField.updatedAt) &&
                      source.expiresLabel.isNotEmpty)
                    Text(
                      source.expiresLabel,
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: AppType.bodyCompact),
                    ),
                ],
              ),
            ],
          ],
        ),
        content: badgeOrCustom
            ? CardInfoView(style: style, items: <CardInfoItem>[
                CardInfoItem(
                  field: CardInfoField.traffic,
                  value: hasQuota
                      ? '${source.usedGb.toStringAsFixed(1)} / '
                          '${source.totalGb.toStringAsFixed(0)} GB'
                      : context.pick('无流量配额信息', 'No quota info'),
                ),
              ])
            : !shows(CardInfoField.traffic)
                ? Text(
                    context.pick(
                        '流量字段已在卡片样式中隐藏', 'Traffic hidden by card style'),
                    style: AppText.of(context).caption())
                : hasQuota
                    ? Row(
                        children: <Widget>[
                          Expanded(
                            child: SkyProgressBar(
                              fraction: source.usageFraction,
                              color: source.usageFraction > 0.85
                                  ? context.palette.warning
                                  : AppColors.accent,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.md),
                          Text(
                            '${source.usedGb.toStringAsFixed(1)} / '
                            '${source.totalGb.toStringAsFixed(0)} GB',
                            style: AppText.of(context).mono(
                                size: 12, color: context.palette.textSecondary),
                          ),
                        ],
                      )
                    : Text(
                        '无流量配额信息',
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontSize: AppType.bodyCompact),
                      ),
        // 操作段只说明去向，不重复底部条：启用主开关在
        // 开关层、更新与测速在底部条右往左排、删除等
        // 管理在「更多」里。
        actions: Text(
          source.id == 'manual'
              ? context.pick('启用开关在开关层，测速是底部条的主操作，删除等管理在「更多」里。',
                  'The enable switch sits in the switch layer, speed test is the bottom bar primary action, and management lives in More.')
              : context.pick('启用开关在开关层，更新与测速在底部条，删除等管理在「更多」里。',
                  'The enable switch sits in the switch layer, update and speed test are in the bottom bar, and management lives in More.'),
          style: AppText.of(context).caption(),
        ),
      ),
    );
  }

  // --- 出口 segment ---------------------------------------------------

  /// Nodes in no exit pool; surfaced as the 未分组 filter on
  /// 全部， not as a card here. Reads every group (hidden
  /// disabled pools included) so their members do not
  /// resurface as ungrouped.

  List<ExitNode> get _ungroupedNodes {
    final Set<String> grouped = <String>{
      for (final ExitGroup g in _groups) ...g.allCandidateIds,
      for (final ExitGroup g in _groups) ...g.candidateIds,
    };
    return _usableNodes.where((ExitNode n) => !grouped.contains(n.id)).toList();
  }

  /// Pool behind a group wherever it lives (live or stashed
  /// template); null for region groups.
  core.ExitPool? _poolOfGroup(ExitGroup group) =>
      widget.engine?.profile.poolOrPreservedById(group.id) ??
      widget.controller.state.activeProfile?.poolOrPreservedById(group.id);

  /// Lazily built group cards: one sliver item per card, so
  /// off-screen pools never construct their card/panel trees.
  Widget _groupCardsSliver(List<ExitGroup> groups) {
    return SliverList.builder(
      itemCount: groups.length,
      itemBuilder: (BuildContext context, int i) => Padding(
        padding: EdgeInsets.only(
          bottom: i == groups.length - 1 ? 0 : AppSpacing.cardGap,
        ),
        child: _groupCard(groups[i]),
      ),
    );
  }

  List<Widget> _exitsTabSlivers(BuildContext context) {
    // Pools stay manageable (incl. deleting a disabled
    // dedicated pool) even with no visible nodes; the empty
    // state is only for a profile with no pools at all.
    if (_visibleNodes.isEmpty && _groups.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: _emptyState(
            icon: Icons.folder_off_outlined,
            title: context.pick('暂无出口', 'No exits yet'),
            subtitle: context.pick(
              '导入订阅后会生成共用出口，规则也会生成专属/单一出口；'
                  '也可以直接新建出口池或代理链。',
              'Importing a subscription creates shared exits and rules '
                  'create dedicated / single exits; or create an exit '
                  'pool or proxy chain directly.',
            ),
            actionLabel: context.pick('新建出口', 'New exit'),
            onAction: _openNewExitSheet,
          ),
        ),
      ];
    }
    bool isDedicated(ExitGroup g) => _poolOfGroup(g)?.isDedicatedPool ?? false;
    final List<core.FlowPolicy> singlePolicies = _singlePolicies;
    // Disabled dedicated pools (owning rule closed) hide by
    // default: closing a rule must not leave its pool sitting
    // in the proxy list. The 显示已停用 switch at the top
    // reveals them for inspection / deletion. Counts follow
    // what is shown.
    final Set<String> disabledPoolIds = _disabledPoolIds;
    final int disabledCount =
        _groups.where((ExitGroup g) => disabledPoolIds.contains(g.id)).length;
    final List<ExitGroup> shownGroups = _showDisabledPools
        ? _groups
        : _groups
            .where((ExitGroup g) => !disabledPoolIds.contains(g.id))
            .toList();
    final int dedicatedCount = shownGroups.where(isDedicated).length;
    final int sharedCount = shownGroups.length - dedicatedCount;
    final List<ExitGroup> visibleGroups = shownGroups.where((ExitGroup g) {
      return switch (_exitKindFilter) {
        '专属' => isDedicated(g),
        '共用' => !isDedicated(g),
        '单一' => false,
        _ => true,
      };
    }).toList();
    final bool showSingle = _exitKindFilter == '全部' || _exitKindFilter == '单一';
    Widget filterChip(String label, int count) => ChoiceChip(
          key: ValueKey<String>('exit-kind-$label'),
          label: Text('$label · $count'),
          selected: _exitKindFilter == label,
          onSelected: (_) => setState(() => _exitKindFilter = label),
        );
    return <Widget>[
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (disabledCount > 0) ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          context.pick('显示已停用', 'Show disabled'),
                          style: AppText.of(context)
                              .bodySmall(context.palette.textPrimary)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          context.pick(
                            '已停用专属池 $disabledCount 个（规则已关闭，默认隐藏；'
                                '打开可查看并删除）',
                            '$disabledCount disabled dedicated pool(s) '
                                '(rule off, hidden by default; '
                                'turn on to view and delete)',
                          ),
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const ValueKey<String>('show-disabled-pools'),
                    value: _showDisabledPools,
                    onChanged: (bool value) =>
                        setState(() => _showDisabledPools = value),
                  ),
                ],
              ),
            ],
            if ((widget.engine?.profile.unusedPools.isNotEmpty ??
                false)) ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      context.pick(
                        '未被使用共用池 ${widget.engine!.profile.unusedPools.length} 个'
                            '（无规则引用，不测速）',
                        '${widget.engine!.profile.unusedPools.length} unused '
                            'shared pool(s) (unreferenced, not probed)',
                      ),
                      style: AppText.of(context).bodySmall(),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey<String>('delete-unused-pools'),
                    onPressed: () {
                      final bool done = widget.engine!.deleteUnusedPools();
                      showSkySnackBar(
                        context,
                        done ? '未被使用池已清理' : '没有可清理的未被使用池',
                      );
                    },
                    child: Text(context.pick('一键删除', 'Delete all')),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            const SizedBox(height: AppSpacing.md),
            // 筛选行：种类筛选可横滚，右侧钉 + 新建出口
            // （点开新建出口池 / 新建代理链 / 按地区生成）。
            Row(
              children: <Widget>[
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        filterChip(
                            '全部', shownGroups.length + singlePolicies.length),
                        const SizedBox(width: AppSpacing.sm),
                        filterChip('专属', dedicatedCount),
                        const SizedBox(width: AppSpacing.sm),
                        filterChip('共用', sharedCount),
                        const SizedBox(width: AppSpacing.sm),
                        filterChip('单一', singlePolicies.length),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton.icon(
                  key: const ValueKey<String>('new-exit-button'),
                  onPressed: _openNewExitSheet,
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(context.pick('新建出口', 'New exit')),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      ),
      if (visibleGroups.isNotEmpty) _groupCardsSliver(visibleGroups),
      if (showSingle && singlePolicies.isNotEmpty) ...<Widget>[
        if (visibleGroups.isNotEmpty)
          const SliverToBoxAdapter(
            child: SizedBox(height: AppSpacing.cardGap),
          ),
        SliverList.builder(
          itemCount: singlePolicies.length,
          itemBuilder: (BuildContext context, int i) => Padding(
            padding: EdgeInsets.only(
              bottom: i == singlePolicies.length - 1 ? 0 : AppSpacing.cardGap,
            ),
            child: _singleExitCard(singlePolicies[i]),
          ),
        ),
      ],
      if (visibleGroups.isEmpty && (!showSingle || singlePolicies.isEmpty))
        SliverToBoxAdapter(
          child: _emptyState(
            icon: Icons.alt_route_outlined,
            title: '暂无$_exitKindFilter出口',
            subtitle: !_showDisabledPools && disabledCount > 0
                ? '有 $disabledCount 个已停用专属池被隐藏，'
                    '打开顶部「显示已停用」开关查看。'
                : shownGroups.isEmpty && singlePolicies.isEmpty
                    ? '点上方「新建出口」新建出口池/代理链，或导入带策略组的订阅。'
                    : '切换筛选查看其他出口。',
            // 真空出口（不是筛选没命中）给新建按钮；
            // 筛选没命中时切换筛选即可，不重复入口。
            actionLabel: shownGroups.isEmpty && singlePolicies.isEmpty
                ? context.pick('新建出口', 'New exit')
                : null,
            onAction: shownGroups.isEmpty && singlePolicies.isEmpty
                ? _openNewExitSheet
                : null,
          ),
        ),
    ];
  }

  Widget _capsuleAction(
    IconData icon,
    String label,
    VoidCallback? onTap, {
    bool expand = false,
  }) {
    final Widget capsule = Material(
      color: context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: expand ? Alignment.center : null,
          padding: EdgeInsets.symmetric(
            horizontal: expand ? AppSpacing.s6 : AppSpacing.s14,
            vertical: AppSpacing.s9,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: context.palette.borderStrong),
          ),
          // Labels wrap at normal size at 320px / 2x text in
          // both variants; neither FittedBox-shrinks nor caps
          // at two lines (EN "New Exit Pool" 3-across).
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 16, color: context.palette.primarySolid),
              const SizedBox(width: AppSpacing.s5),
              Flexible(
                child: Text(
                  context.tr(label),
                  textAlign: TextAlign.center,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textPrimary)
                      .copyWith(
                        fontSize: expand ? 12.5 : null,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return expand ? Expanded(child: capsule) : capsule;
  }

  Widget _countCapsule(int count) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.s3),
      decoration: BoxDecoration(
        color: context.palette.success.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        context.pick('$count 节点', '$count nodes'),
        style: AppText.of(
          context,
        )
            .caption(context.palette.success)
            .copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }

  String _poolTimingLine(ExitGroup group) {
    final core.ExitPool? pool = widget.engine?.profile.poolById(group.id);
    if (pool == null || widget.engine == null) {
      return group.isChain
          ? '按跳顺序拨号 · 不定期测速'
          : group.mode == '手动选择'
              ? '手动固定'
              : '';
    }
    final timing = widget.engine!.poolProbeTiming(pool);
    return poolTimingLine(
      lastProbeAt: timing.lastProbeAt,
      nextProbeAt: timing.nextProbeAt,
      lastAttemptAt: timing.lastAttemptAt,
      lastAttemptAllFailed: timing.lastAttemptAllFailed,
      connected: widget.engine!.connected,
      manual: pool.selectorType == core.SelectorType.manual,
      chain: pool.isChain,
      manualFailoverEnabled: widget.controller.settings.manualFailoverEnabled,
      compact: true,
      probing: _speedTesting,
    );
  }

  /// 规则生成的池 marking: which rule generated / uses this
  /// pool, or null for manually created pools.
  /// Writes [pool] back wherever it lives: a stashed preset
  /// template stays in the stash, a live pool upserts in
  /// place. (upsertPool keeps stashed templates stashed too;
  /// this explicit path also carries showOnHome-only edits.)
  void _writePool(core.ExitPool pool) {
    final EngineController? engine = widget.engine;
    if (engine == null) return;
    if (engine.profile.isPreservedTemplatePool(pool.id)) {
      engine.applyProfile(engine.profile.copyWith(
        preservedBuiltinPools: <String, core.ExitPool>{
          ...engine.profile.preservedBuiltinPools,
          pool.id: pool,
        },
      ));
    } else {
      engine.upsertPool(pool);
    }
  }

  /// 显示在首页 switch for one pool card. showOnHome is a
  /// per-pool attribute (preset / manual / dedicated all
  /// default on), not an AppSettings item, so it does not
  /// join the settings 一键推荐 registry; the home multi-pool
  /// area reads RoutingProfile.homePools.
  Widget _showOnHomeRow(ExitGroup group) {
    final core.ExitPool? pool = _poolOfGroup(group);
    if (pool == null || widget.engine == null) {
      return const SizedBox.shrink();
    }
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.pick('显示在首页', 'Show on home'),
                style: AppText.of(context)
                    .bodySmall(context.palette.textPrimary)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                context.pick(
                  '开：首页多池区展示本池；关：只在代理页管理，不占首页。',
                  'On: shown in the home multi-pool area; '
                      'off: managed here only.',
                ),
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        Switch(
          key: ValueKey<String>('show-on-home-${group.id}'),
          value: pool.showOnHome,
          onChanged: (bool value) {
            _writePool(pool.copyWith(showOnHome: value));
            showSkySnackBar(
              context,
              value ? '「${pool.name}」已显示在首页' : '「${pool.name}」已从首页隐藏（池本身不受影响）',
            );
          },
        ),
      ],
    );
  }

  /// 使用本池的规则 fold inside a shared pool's expanded
  /// card: collapsed by default; expanding lists every rule
  /// bound to this pool with per-rule 剥离专属 / 剥离单一
  /// entries, so one rule can leave the shared pool without
  /// converting the whole pool or touching the other rules.
  Widget _sharedRulesSection(
    ExitGroup group,
    core.ExitPool pool,
    List<core.FlowPolicy> bound,
  ) {
    final bool expanded = _expandedSharedRules.contains(pool.id);
    return Container(
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.seg),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            key: ValueKey<String>('shared-rules-${pool.id}'),
            onTap: () => setState(() => expanded
                ? _expandedSharedRules.remove(pool.id)
                : _expandedSharedRules.add(pool.id)),
            borderRadius: BorderRadius.circular(AppRadius.seg),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.group_outlined,
                    size: 18,
                    color: context.palette.textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '使用本池的规则 · ${bound.length}',
                          style: AppText.of(context)
                              .bodySmall(context.palette.textPrimary)
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          '展开可把某条规则剥离为专属/单一出口，'
                          '其他共用规则不受影响',
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    color: context.palette.textMuted,
                  ),
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: bound.isEmpty
                  ? Text(
                      '暂无规则使用本池；新建规则选共用出口时可选择它。',
                      style: AppText.of(context).caption(),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        for (int i = 0; i < bound.length; i++) ...<Widget>[
                          _sharedRuleRow(group, pool, bound[i]),
                          if (i != bound.length - 1)
                            const SizedBox(height: AppSpacing.sm),
                        ],
                      ],
                    ),
            ),
        ],
      ),
    );
  }

  Widget _sharedRuleRow(
    ExitGroup group,
    core.ExitPool pool,
    core.FlowPolicy policy,
  ) {
    final bool route = policy.action.type == core.FlowActionType.route;
    final bool expanded = _expandedSharedRuleRows.contains(policy.id);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.seg),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            key: ValueKey<String>('shared-rule-toggle-${policy.id}'),
            onTap: () => setState(() => expanded
                ? _expandedSharedRuleRows.remove(policy.id)
                : _expandedSharedRuleRows.add(policy.id)),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '${policy.name}${policy.enabled ? '' : '（已关闭）'}',
                    style: AppText.of(context)
                        .bodySmall(context.palette.textPrimary)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: context.palette.textMuted,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            route ? '共用本池 · 改本池的节点/模式，这条规则一起变' : '非路由规则，仅保留本池引用，不走本池出口',
            style: AppText.of(context).caption(),
          ),
          if (expanded && route) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                KeyedSubtree(
                  key: ValueKey<String>('detach-dedicated-${policy.id}'),
                  child: _capsuleAction(
                    Icons.alt_route_outlined,
                    '剥离专属',
                    () => _detachRuleToDedicated(pool, policy),
                  ),
                ),
                KeyedSubtree(
                  key: ValueKey<String>('detach-single-${policy.id}'),
                  child: _capsuleAction(
                    Icons.push_pin_outlined,
                    '剥离单一',
                    () => _detachRuleToSingle(group, pool, policy),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Detach one rule from a shared pool into its own dedicated
  /// pool: the engine clones this pool for the rule (members /
  /// mode / pin unchanged), the shared pool and its other
  /// rules stay exactly as they were.
  Future<void> _detachRuleToDedicated(
    core.ExitPool pool,
    core.FlowPolicy policy,
  ) async {
    final EngineController? engine = widget.engine;
    if (engine == null) return;
    final bool ok = await _confirmExitConvert(
      '剥离为专属出口？',
      '规则「${policy.name}」将克隆一份共用池「${pool.name}」'
          '成为它的专属出口，成员与模式不变；之后改它不影响'
          '仍共用本池的其他规则。',
      confirmLabel: '剥离专属',
    );
    if (!ok || !mounted) return;
    // Engine detach: clones the shared pool into this rule's
    // own dedicated (editable) pool; shared pool and other
    // rules stay untouched.
    engine.detachPolicyFromSharedPool(policy.id);
    core.FlowPolicy? after;
    for (final core.FlowPolicy p in engine.profile.policies) {
      if (p.id == policy.id) after = p;
    }
    final core.ExitPool? boundPool =
        after == null ? null : engine.profile.poolById(after.poolId);
    final bool done = after != null &&
        !after.sharedExit &&
        !after.hasDirectPin &&
        boundPool != null &&
        boundPool.id != pool.id &&
        boundPool.isDedicatedPool;
    showSkySnackBar(
      context,
      done
          ? '规则「${policy.name}」已剥离为专属出口「${boundPool.name}」，'
              '其他共用规则不受影响'
          : '剥离失败：规则「${policy.name}」仍共用本池，未改动',
    );
  }

  /// Detach one rule from a shared pool into a single pinned
  /// node: the pool's current node when there is one (exit
  /// unchanged), otherwise the user picks from the pool's
  /// candidates. The rule then shows under the 单一 filter,
  /// where it can switch node or convert back.
  Future<void> _detachRuleToSingle(
    ExitGroup group,
    core.ExitPool pool,
    core.FlowPolicy policy,
  ) async {
    final EngineController? engine = widget.engine;
    if (engine == null) return;
    final String? currentId = _currentByPoolId[pool.id]?.node?.id;
    final bool currentUsable =
        currentId != null && group.candidateIds.contains(currentId);
    String? nodeId;
    if (currentUsable) {
      final bool ok = await _confirmExitConvert(
        '剥离为单一节点？',
        '规则「${policy.name}」将固定走当前节点'
            '「${_nodeById(currentId).name}」，不再跟随共用池'
            '「${pool.name}」切换；其他共用规则不受影响。'
            '之后可在「单一」筛选中换节点或改回专属/共用。',
        confirmLabel: '剥离单一',
      );
      if (!ok || !mounted) return;
      nodeId = currentId;
    } else {
      final bool hasCandidate = group.candidateIds
          .map(_nodeById)
          .any((ExitNode n) => n.isSelectableExit);
      if (!hasCandidate) {
        showSkySnackBar(
          context,
          '本池暂无可用节点，无法剥离单一；先给本池加节点再试',
        );
        return;
      }
      nodeId = await _pickSingleNode(group, policy);
      if (nodeId == null || !mounted) return;
    }
    // Engine detach to a single pin, keeping a dedicated
    // clone as the retained (editable) pool for switching back.
    engine.detachPolicyFromSharedPool(policy.id, singleNodeId: nodeId);
    core.FlowPolicy? after;
    for (final core.FlowPolicy p in engine.profile.policies) {
      if (p.id == policy.id) after = p;
    }
    final bool done = after != null &&
        after.hasDirectPin &&
        after.directNodeId == nodeId &&
        !after.sharedExit;
    showSkySnackBar(
      context,
      done
          ? '规则「${policy.name}」已剥离为单一节点'
              '「${_nodeById(nodeId).name}」，其他共用规则不受影响'
          : '剥离失败：规则「${policy.name}」仍共用本池，未改动',
    );
  }

  /// Node picker for 剥离单一 when the shared pool has no
  /// current node to pin: the pool's own candidates, searchable,
  /// same node row template as everywhere else.
  Future<String?> _pickSingleNode(
    ExitGroup group,
    core.FlowPolicy policy,
  ) {
    final List<ExitNode> candidates = group.candidateIds
        .map(_nodeById)
        .where((ExitNode n) => n.isSelectableExit)
        .toList();
    String query = '';
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            final List<ExitNode> filtered = query.isEmpty
                ? candidates
                : candidates
                    .where((ExitNode n) =>
                        n.name.toLowerCase().contains(query) ||
                        n.regionName.contains(query))
                    .toList();
            return _SheetScaffold(
              title: '选择单一节点',
              subtitle: '规则「${policy.name}」将固定走所选节点，'
                  '不再跟随共用池切换；其他共用规则不受影响。',
              children: <Widget>[
                TextField(
                  onChanged: (String value) =>
                      sheetSetState(() => query = value.trim().toLowerCase()),
                  style: AppText.of(context).body(),
                  decoration: skyInputDecoration(
                    context,
                    label: context.tr('搜索节点'),
                    hint: context.pick('节点名称或地区', 'Node name or region'),
                    icon: Icons.search,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                if (filtered.isEmpty)
                  Text(
                    '没有匹配的节点',
                    style: AppText.of(context).caption(),
                  )
                else
                  SizedBox(
                    height: 420,
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (BuildContext context, int i) => Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: NodePickerRow(
                          node: filtered[i],
                          selected: false,
                          detourName: _upstreamNameOf(filtered[i].id),
                          onTap: () =>
                              Navigator.of(sheetContext).pop(filtered[i].id),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Future<bool> _confirmExitConvert(
    String title,
    String body, {
    String confirmLabel = '确认切换',
  }) async {
    return await showDialog<bool>(
          context: context,
          builder: (BuildContext context) => AlertDialog(
            title: Text(title),
            content: Text(body),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(confirmLabel),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _renameDedicated(core.ExitPool pool) async {
    final TextEditingController controller =
        TextEditingController(text: pool.name);
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名专属出口'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '出口名称'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    // The engine rename only checks live pool names; a name
    // held by a stashed template / dedicated pool （暂存保留名）
    // or reserved for a built-in pool must also block here,
    // or a scene switch restoring the stash would land two
    // pools answering to one name.
    final core.RoutingProfile? profile = widget.engine?.profile;
    final String? conflict = profile == null
        ? null
        : core.poolNameConflict(
            name,
            poolId: pool.id,
            otherPoolNames: <String>[
              for (final core.ExitPool p in profile.pools)
                if (p.id != pool.id) p.name,
              for (final core.ExitPool p
                  in profile.preservedBuiltinPools.values)
                if (p.id != pool.id && profile.poolById(p.id) == null) p.name,
              for (final core.ExitPool p in profile.preservedScenePools.values)
                if (p.id != pool.id && profile.poolById(p.id) == null) p.name,
            ],
          );
    if (conflict != null) {
      showSkySnackBar(context, '$conflict，未保存');
      return;
    }
    final bool ok = widget.engine?.renameDedicatedPool(pool.id, name) ?? false;
    showSkySnackBar(context, ok ? '专属出口已重命名' : '名称重复或不合法，未保存');
  }

  /// Deletes a disabled dedicated pool, synchronising rule
  /// bindings in the same write. The confirmation states
  /// every binding impact up front (rule unbound / fallback
  /// follows global / chain hop removed); the rule itself
  /// stays. Returns true when the pool was deleted.
  Future<bool> _deleteInactivePool(core.ExitPool pool) async {
    final EngineController? engine = widget.engine;
    if (engine == null) return false;
    // A retained final-exit reference (final direct, pool kept
    // for switching back) still names this pool: the delete
    // plan does not rewrite the global final, so refuse here
    // instead of leaving a dangling finalPoolId behind.
    if (engine.profile.finalPoolId == pool.id) {
      showSkySnackBar(
        context,
        '删除失败：该池仍是全局兜底保留引用，先到策略页改兜底，未改动',
      );
      return false;
    }
    final plan = inactiveDedicatedPoolDeletePlan(
      profile: engine.profile,
      poolId: pool.id,
    );
    if (plan == null) {
      showSkySnackBar(
        context,
        '删除失败：该池仍被启用规则、全局兜底或暂存场景绑定引用，未改动',
      );
      return false;
    }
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
    if (!confirmed || !mounted) return false;
    // Re-plan against the profile as it stands now: wiring
    // may have changed while the dialog was up, and applying
    // the stale plan would silently drop that change.
    final core.RoutingProfile before = engine.profile;
    final freshPlan = before.finalPoolId == pool.id
        ? null
        : inactiveDedicatedPoolDeletePlan(
            profile: before,
            poolId: pool.id,
          );
    if (freshPlan == null) {
      showSkySnackBar(
        context,
        '删除失败：该池状态已变化（可能已被重新启用或引用），未改动',
      );
      return false;
    }
    engine.applyProfile(freshPlan.profile);
    // Never report success on faith: applyProfile migrates /
    // heals, so confirm the pool and every live reference to
    // it are really gone before saying so.
    final core.RoutingProfile after = engine.profile;
    final bool gone = after.poolById(pool.id) == null &&
        after.policies.every((core.FlowPolicy p) =>
            p.poolId != pool.id &&
            p.fallbackPoolId != pool.id &&
            !p.hopPoolIds.contains(pool.id));
    if (!gone) {
      showSkySnackBar(
        context,
        '删除失败：池「${pool.name}」仍存在或仍被规则引用，请刷新后重试',
      );
      return false;
    }
    _showActionSnackBar(
      '停用池「${pool.name}」已删除，规则绑定已同步解除',
      actionLabel: '撤销',
      // Undo restores the whole pre-delete profile so the
      // pool and its rule binding come back together.
      onAction: () => engine.applyProfile(before),
    );
    return true;
  }

  Widget _exitKindActions(ExitGroup group) {
    final core.ExitPool? pool = _poolOfGroup(group);
    final EngineController? engine = widget.engine;
    if (pool == null || engine == null) return const SizedBox.shrink();
    final List<core.FlowPolicy> bound =
        engine.profile.policiesUsingPool(pool.id);
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        if (pool.isDedicatedPool) ...<Widget>[
          _capsuleAction(
              Icons.edit_outlined, '重命名', () => _renameDedicated(pool)),
          if (engine.profile.isPoolInactive(pool))
            _capsuleAction(
                Icons.delete_outline, '删除停用池', () => _deleteInactivePool(pool)),
          _capsuleAction(Icons.group_outlined, '改共用', () async {
            final bool ok = await _confirmExitConvert(
              '改成共用出口？',
              '当前共用规则：${bound.isEmpty ? '无' : bound.map((p) => p.name).join('、')}。\n改后其他规则可共用它，改节点/模式一起变。',
            );
            if (ok && mounted) {
              final bool done = engine.convertPoolToShared(pool.id);
              showSkySnackBar(
                context,
                done ? '已改成共用出口' : '改共用失败：它已不是专属出口，未改动',
              );
            }
          }),
        ],
        // Shared pools have no whole-pool convert action:
        // rules detach one at a time in 使用本池的规则 below.
        if (engine.profile.isUnusedPool(pool))
          _capsuleAction(Icons.delete_outline, '删除未被使用池', () {
            final bool done = engine.deletePool(pool.id);
            showSkySnackBar(
              context,
              done ? '未被使用池「${pool.name}」已删除' : '删除失败：它又被引用了，未改动',
            );
          }),
      ],
    );
  }

  /// Region identity at the standard head's left, same badge
  /// the pool field set shows in 信息 (empty region = route
  /// icon, never a fake flag).
  Widget _exitLeading(PoolCardFields fields) {
    if (fields.regionCode.isNotEmpty) {
      return RegionBadge(code: fields.regionCode, size: AppSpacing.iconTile);
    }
    return Container(
      width: AppSpacing.iconTile,
      height: AppSpacing.iconTile,
      decoration: BoxDecoration(
        color: fields.modeColor.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(AppRadius.iconTile),
      ),
      child: Icon(Icons.route_outlined, size: 18, color: fields.modeColor),
    );
  }

  /// Folded summary for an exit card （池 / 单一）: at most
  /// four real fields. Pool field归属 is 类型 / 成员 /
  /// 模式 / 测速 — 类型（专属/共用/单一）与模式在标题下
  /// 属性行，摘要说成员 / 测速（常显，不被延迟顶掉），
  /// 外加当前节点（选节点的结果，折叠也要看得见）；
  /// 当前延迟移展开信息，不占摘要。单一卡摘要说
  /// 当前（所属规则）/ 成员 / 延迟 / 测速四字段。
  /// The 当前 label already names the field, so the value
  /// drops its 本池当前 prefix; 成员 is members only.
  List<ProxySummaryField> _exitSummaryFields(PoolCardFields fields,
      {required bool isPool}) {
    String current = fields.currentLabel.trim();
    if (current.startsWith('本池当前')) {
      current = current.substring(4).trimLeft();
    } else if (current.startsWith('当前')) {
      current = current.substring(2).trimLeft();
    }
    final String latency = fields.latencyText.trim();
    final bool hasLatency =
        latency.isNotEmpty && latency != '无' && latency != '—';
    // 摘要四字段硬封：池三字段、单一至多四字段，构造上
    // 就封顶，不靠模板截断（截断会静默丢字段）。
    final List<ProxySummaryField> summary = <ProxySummaryField>[
      ProxySummaryField(label: '当前', value: current),
      ProxySummaryField(label: '成员', value: poolMemberSummaryValue(fields.metaLine)),
      if (!isPool && hasLatency)
        ProxySummaryField(
          label: '延迟',
          child: Text(
            fields.latencyText,
            softWrap: false,
            style: AppText.of(context).mono(
                size: AppType.bodyCompact,
                color: fields.latencyColor,
                weight: FontWeight.w700),
          ),
        ),
      ProxySummaryField(
        label: '测速',
        value: fields.timingLine.isEmpty ? '未测速' : poolTimingSummaryHead(fields.timingLine),
      ),
    ];
    assert(summary.length <= ProxyCardStandard.maxSummaryFields);
    return summary;
  }

  /// One single-node exit as a proxy standard card. 内容 is
  /// the shared pool panel verbatim （选节点复用标准模板）;
  /// 操作 keeps 改专属 / 改共用.
  Widget _singleExitCard(core.FlowPolicy policy) {
    final String keyId = 'single-${policy.id}';
    final bool expanded = _cardExpanded(ProxyCardKind.single, policy.id);
    final String slotId =
        ProxyCardStandard.slotId(ProxyCardKind.single, policy.id);
    final ExitNode? node =
        policy.directNodeId == null ? null : _nodeById(policy.directNodeId!);
    final List<String> allIds = _usableNodes
        .where((ExitNode n) => n.isSelectableExit)
        .map((ExitNode n) => n.id)
        .toList();
    final ExitGroup group = ExitGroup(
      id: keyId,
      name: node?.name ?? policy.directNodeId ?? '单一节点',
      purpose: '单一节点',
      mode: '手动选择',
      candidateIds: allIds,
      selectedExitId: policy.directNodeId ?? '',
      ruleCount: 1,
      description: policy.name,
      allCandidateIds: allIds,
      policiesEnabled: policy.enabled,
      regionCode: node?.regionCode ?? '',
    );
    // Same unified field factory as the pool cards (and the
    // home cards); the standard head titles the card, 信息
    // reuses the field set without repeating the name.
    final PoolCardFields fields = PoolCardFields.forSingle(
      context,
      nodeName: group.name,
      policyName: policy.name,
      policyEnabled: policy.enabled,
      regionCode: group.regionCode,
      latencyText: node?.latencyLabel ?? '无',
      latencyColor: node == null || node.latencyMs <= 0
          ? context.palette.textMuted
          : context.palette.latencyColor(node.latencyMs),
    );
    return Opacity(
      opacity: policy.enabled ? 1 : 0.55,
      child: ProxyStandardCard(
        kind: ProxyCardKind.single,
        slotId: slotId,
        slotLabel: group.name,
        title: fields.name,
        leading: _exitLeading(fields),
        expanded: expanded,
        onToggle: () => _toggleCard(ProxyCardKind.single, policy.id),
        sectionKeyPrefix: 'proxy-section-single-${policy.id}',
        summaryFieldKeyPrefix: 'proxy-summary-single-${policy.id}',
        attributeRow: AttributeBadgeRow(badges: fields.badges),
        summaryFields: _exitSummaryFields(fields, isPool: false),
        // 名实：单一卡测速测的是全部候选节点（选节点要
        // 全部延迟），文案写清，不冒充只测本节点。
        primaryAction: ProxyCardPrimaryAction(
          label: _speedTesting ? '测速中' : '测速全部节点',
          icon: Icons.bolt_outlined,
          enabled: !_speedTesting,
          busy: _speedTesting,
          onTap: () => _speedTestNodes(
            group.candidateIds.map(_nodeById).toList(),
            scopeLabel: '全部节点',
          ),
        ),
        // 属性（单一/手动）在标题下属性行；展开时摘要
        // 字段（当前/成员/延迟/测速）由标准卡移进信息
        // 段顶部，信息段本身无额外事实，不再放兜底句。
        info: const SizedBox.shrink(),
        content: PoolExpansionPanel(
          embeddedInStandardCard: true,
          key: ValueKey<String>('pool-panel-$keyId'),
          group: group,
          nodes: _nodes,
          isPool: false,
          connected: widget.engine?.connected ?? false,
          controller: widget.controller,
          engine: widget.engine!,
          selectionOverrideId: policy.directNodeId,
          onSelectionOverride: (String nodeId) {
            widget.engine?.updatePolicy(policy.id, selectedNodeId: nodeId);
            showSkySnackBar(context, '单一节点已切换');
          },
          onSpeedTestGroup: () => _speedTestNodes(
            group.candidateIds.map(_nodeById).toList(),
            scopeLabel: '全部节点',
          ),
          speedTesting: _speedTesting,
          speedLabel: '测速中 $_speedDone/$_speedTotal',
          onNodeMenu: _nodeMenu,
          detourNameOf: (ExitNode node) => _upstreamNameOf(node.id),
        ),
        actions: Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            _capsuleAction(Icons.alt_route_outlined, '改专属', () {
              widget.engine?.updatePolicy(
                policy.id,
                poolId: policy.poolId,
                clearSelectedNodeId: true,
                sharedExit: false,
              );
              showSkySnackBar(context, '已改成专属出口');
            }),
            _capsuleAction(Icons.group_outlined, '改共用', () async {
              final List<core.ExitPool> shared = <core.ExitPool>[
                for (final core.ExitPool p
                    in widget.engine?.profile.pools ?? const <core.ExitPool>[])
                  if (!p.isDedicatedPool && !p.isBuiltinTemplatePool) p,
              ];
              if (shared.isEmpty) {
                showSkySnackBar(context, '暂无共用出口');
                return;
              }
              final core.ExitPool? picked = await showDialog<core.ExitPool>(
                context: context,
                builder: (BuildContext context) => SimpleDialog(
                  title: const Text('选择共用出口'),
                  children: <Widget>[
                    for (final core.ExitPool p in shared)
                      SimpleDialogOption(
                        onPressed: () => Navigator.of(context).pop(p),
                        child: Text(
                            '${p.name} · 共用 ${widget.engine!.profile.policiesUsingPool(p.id).length} 条规则'),
                      ),
                  ],
                ),
              );
              if (picked == null || !mounted) return;
              widget.engine?.updatePolicy(
                policy.id,
                poolId: picked.id,
                clearSelectedNodeId: true,
                sharedExit: true,
              );
              showSkySnackBar(context, '已改成共用出口');
            }),
          ],
        ),
      ),
    );
  }

  /// One exit pool as a proxy standard card: head (region +
  /// pool name left, palette + fold capsule right), folded
  /// four-field summary with 测速本池 as the one primary
  /// action, expanded 信息 / 内容 / 操作. 内容 is the one
  /// expanded-pool panel shared verbatim with 策略 → 出口池
  /// (same widget, same pool truth, 选节点复用标准模板）;
  /// 操作 keeps 出口类型动作 / 使用本池的规则 / 显示在首页.
  Widget _groupCard(ExitGroup group) {
    final bool expanded = _cardExpanded(ProxyCardKind.pool, group.id);
    final String slotId =
        ProxyCardStandard.slotId(ProxyCardKind.pool, group.id);
    // One count caliber everywhere on this card: the expanded
    // member list (allCandidateIds, excluded nodes included so
    // they can be restored), not the post-exclusion candidateIds.
    final List<String> memberIds = group.allCandidateIds.isEmpty
        ? group.candidateIds
        : group.allCandidateIds;
    // A current node only exists when it is still a usable
    // candidate; with zero usable nodes the old code fell back to
    // the first node in the pool and showed a phantom 当前.
    final bool hasCurrent = group.selectedExitId.isNotEmpty &&
        group.candidateIds.contains(group.selectedExitId);
    final ExitNode? selected =
        hasCurrent ? _nodeById(group.selectedExitId) : null;
    final List<String> chainNames = <String>[
      for (final String id in group.chainIds)
        _nodes.any((ExitNode n) => n.id == id) ? _nodeById(id).name : '失效跳',
    ];
    final bool chainBroken = chainNames.contains('失效跳');
    final core.ExitPool? pool = _poolOfGroup(group);
    final core.RoutingProfile? profile =
        widget.engine?.profile ?? widget.controller.state.activeProfile;
    final bool inactive =
        pool != null && (profile?.isPoolNotCompiled(pool) ?? false);
    final List<core.FlowPolicy> boundPolicies =
        profile?.policiesUsingPool(group.id) ?? const <core.FlowPolicy>[];
    // Unified fields via the one factory — identical field
    // set, wording and caliber to the home default/other pool
    // cards for the same pool. A group with no stored pool
    // (region group) still titles the card with its group
    // name, never a blank.
    final PoolCardFields fields = pool == null
        ? PoolCardFields(
            name: group.name.trim().isEmpty ? '出口池' : group.name,
            modeLabel: group.isChain
                ? '代理链'
                : poolModeBadgeLabel(context, poolSelectorOfMode(group.mode)),
            modeColor: group.isChain
                ? AppColors.accentViolet
                : poolModeColor(context, poolSelectorOfMode(group.mode)),
            currentLabel: group.isChain
                ? (chainBroken
                    ? '代理链不可用（有失效跳）'
                    : chainNames.isEmpty
                        ? '暂无跳'
                        : chainNames.join(' → '))
                : '本池当前 ${selected?.name ?? switch (_currentByPoolId[group.id]?.basis) {
                      CurrentExitBasis.direct => '直连',
                      CurrentExitBasis.reject => '拦截',
                      _ => '无',
                    }}',
            metaLine: '${memberIds.length}节点 · 健康 '
                '${group.candidateIds.map(_nodeById).where((ExitNode n) => n.latencyMs > 0 && n.score >= 70).length}'
                '${group.excludedIds.isEmpty ? '' : ' · 已排除 ${group.excludedIds.length}'}',
            timingLine: inactive ? '规则已关闭 · 不测速' : _poolTimingLine(group),
            regionCode: selected?.regionCode ?? '',
            latencyText: selected?.latencyLabel ?? '无',
            latencyColor: selected == null || selected.latencyMs <= 0
                ? context.palette.textMuted
                : context.palette.latencyColor(selected.latencyMs),
          )
        : PoolCardFields.forPool(
            context,
            pool: pool,
            currentName: group.isChain
                ? (chainBroken
                    ? '代理链不可用（有失效跳）'
                    : chainNames.isEmpty
                        ? '暂无跳'
                        : chainNames.join(' → '))
                : selected?.name ??
                    switch (_currentByPoolId[group.id]?.basis) {
                      CurrentExitBasis.direct => '直连',
                      CurrentExitBasis.reject => '拦截',
                      _ => '无',
                    },
            chainLabel: group.isChain,
            memberCount: memberIds.length,
            healthyCount: group.candidateIds
                .map(_nodeById)
                .where((ExitNode n) => n.latencyMs > 0 && n.score >= 70)
                .length,
            excludedCount: group.excludedIds.length,
            profile: profile,
            currentBasisLabel: selected == null
                ? null
                : _currentByPoolId[group.id]?.basisLabel,
            timingLine: inactive
                ? ((profile?.isUnusedPool(pool) ?? false)
                    ? '未被使用 · 不测速'
                    : '规则已关闭 · 不测速')
                : _poolTimingLine(group),
            regionCode: selected?.regionCode ?? '',
            latencyText: selected?.latencyLabel ?? '无',
            latencyColor: selected == null || selected.latencyMs <= 0
                ? context.palette.textMuted
                : context.palette.latencyColor(selected.latencyMs),
          );
    final bool hasKindActions = pool != null &&
        (pool.isDedicatedPool ||
            (widget.engine?.profile.isUnusedPool(pool) ?? false));
    final bool hasSharedRules =
        pool != null && !pool.isDedicatedPool && widget.engine != null;
    return Opacity(
      opacity: inactive ? 0.55 : 1,
      child: ProxyStandardCard(
        kind: ProxyCardKind.pool,
        slotId: slotId,
        slotLabel: group.name,
        title: fields.name,
        leading: _exitLeading(fields),
        expanded: expanded,
        onToggle: () => _toggleCard(ProxyCardKind.pool, group.id),
        sectionKeyPrefix: 'proxy-section-pool-${group.id}',
        summaryFieldKeyPrefix: 'proxy-summary-pool-${group.id}',
        attributeRow: AttributeBadgeRow(badges: fields.badges),
        summaryFields: _exitSummaryFields(fields, isPool: true),
        primaryAction: ProxyCardPrimaryAction(
          label: _speedTesting ? '测速中' : '测速',
          icon: Icons.bolt_outlined,
          enabled: !_speedTesting,
          busy: _speedTesting,
          onTap: () => _speedTestNodes(
            group.candidateIds.map(_nodeById).toList(),
            scopeLabel: '本组',
            poolId: _isPoolGroup(group.id) ? group.id : null,
          ),
        ),
        extraActions: <Widget>[
          PoolBottomAction(
            icon: Icons.edit_outlined,
            label: group.isChain ? '编辑代理链' : '编辑出口池',
            onTap: () => group.isChain
                ? _openChainEditor(existing: group)
                : _openPoolEditor(existing: group),
          ),
          if (pool != null &&
              profile != null &&
              widget.engine != null &&
              poolCanSetDefaultExit(pool))
            PoolBottomAction(
              icon: poolIsDefaultExit(profile, pool)
                  ? Icons.check_circle_outline
                  : Icons.outlined_flag_outlined,
              label: poolIsDefaultExit(profile, pool) ? '已是默认出口' : '设为默认出口',
              onTap: poolIsDefaultExit(profile, pool)
                  ? null
                  : () => setPoolAsDefaultExit(
                        context,
                        engine: widget.engine!,
                        pool: pool,
                        connected: widget.engine?.connected ?? false,
                      ),
            ),
        ],
        // 属性（兜底/专属·共用/模式）在标题下属性行；
        // 展开时摘要字段（当前/成员/测速）由标准卡移进
        // 信息段顶部，信息段只补当前延迟/详情，状态只
        // 说一次。无延迟无详情时不放兜底句占位。
        info: (fields.latencyText.trim().isNotEmpty &&
                    fields.latencyText.trim() != '无' &&
                    fields.latencyText.trim() != '—') ||
                fields.detailLine.isNotEmpty
            ? PoolCardAttributeBadges(
                fields: fields,
                showTiming: false,
                showLatency: true,
              )
            : const SizedBox.shrink(),
        content: PoolExpansionPanel(
          embeddedInStandardCard: true,
          key: ValueKey<String>('pool-panel-${group.id}'),
          group: group,
          nodes: _nodes,
          isPool: _isPoolGroup(group.id),
          connected: widget.engine?.connected ?? false,
          controller: widget.controller,
          engine: widget.engine!,
          onEditPool: () => group.isChain
              ? _openChainEditor(existing: group)
              : _openPoolEditor(existing: group),
          onSpeedTestGroup: () => _speedTestNodes(
            group.candidateIds.map(_nodeById).toList(),
            scopeLabel: '本组',
            poolId: _isPoolGroup(group.id) ? group.id : null,
          ),
          speedTesting: _speedTesting,
          speedLabel: '测速中 $_speedDone/$_speedTotal',
          onGroupUpdated: (ExitGroup updated) {
            final int i =
                _groups.indexWhere((ExitGroup g) => g.id == updated.id);
            if (i >= 0 && mounted) {
              setState(() => _groups[i] = updated);
            }
          },
          onNodeMenu: _nodeMenu,
          detourNameOf: (ExitNode node) => _upstreamNameOf(node.id),
        ),
        actions: (pool == null && !hasKindActions)
            ? const SizedBox.shrink()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (hasKindActions) ...<Widget>[
                    _exitKindActions(group),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  if (hasSharedRules) ...<Widget>[
                    _sharedRulesSection(group, pool, boundPolicies),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  _showOnHomeRow(group),
                ],
              ),
      ),
    );
  }

  /// Create / edit an exit pool through the unified editor shared
  /// with 策略 → 出口池 (same sheet, same [core.ExitPool] model,
  /// every node individually selectable).
  Future<void> _openPoolEditor({ExitGroup? existing}) async {
    if (widget.engine == null) {
      showSkySnackBar(context, '引擎未就绪，无法编辑出口池');
      return;
    }
    // A stashed preset template edits in place in the stash;
    // resolving only the live list would treat it as a new
    // pool and resurrect it live on save.
    final core.ExitPool? oldPool = existing == null
        ? null
        : widget.engine!.profile.poolOrPreservedById(existing.id);
    final bool oldStashed = oldPool != null &&
        widget.engine!.profile.isPreservedTemplatePool(oldPool.id);
    final PoolEditorResult? result = await showPoolEditorSheet(
      context,
      nodes: <PoolEditorNode>[
        for (final ExitNode n in _usableNodes)
          PoolEditorNode(
            id: n.id,
            name: n.name,
            regionCode: n.regionCode,
            protocolLabel: n.protocol,
            sourceName: n.sourceName,
            latencyLabel: n.latencyLabel,
            sourceId:
                _coreNodeById(n.id)?.subscriptionId ?? core.kManualSourceId,
            protocolWire: _coreNodeById(n.id)?.protocol.wireName ?? '',
          ),
      ],
      existing: oldPool,
      // A region group that is not a stored pool yet becomes a real
      // pool seeded with its current members.
      initialName: oldPool == null ? (existing?.name ?? '') : '',
      initialPickedIds: oldPool == null
          ? (existing?.candidateIds.toSet() ?? const <String>{})
          : const <String>{},
      initialSelector: existing == null
          ? core.SelectorType.auto
          : poolSelectorOfMode(existing.mode),
      otherPoolNames: <String>[
        for (final core.ExitPool pool in widget.engine!.profile.pools)
          if (pool.id != oldPool?.id) pool.name,
        for (final core.ExitPool pool
            in widget.engine!.profile.preservedBuiltinPools.values)
          if (pool.id != oldPool?.id &&
              widget.engine!.profile.poolById(pool.id) == null)
            pool.name,
        // Stashed dedicated pools keep their names too: a
        // rename onto one would collide when its scene returns.
        for (final core.ExitPool pool
            in widget.engine!.profile.preservedScenePools.values)
          if (pool.id != oldPool?.id &&
              widget.engine!.profile.poolById(pool.id) == null)
            pool.name,
      ],
      globalProbeUrl: widget.engine!.globalProbeUrl,
      probeUrlTester: (String url) =>
          widget.engine!.probeUrlReachable(url, poolId: oldPool?.id),
      boundRuleCount: oldPool == null
          ? null
          : widget.engine!.profile.policies
              .where((core.FlowPolicy pol) => pol.poolId == oldPool.id)
              .length,
    );
    if (result == null || !mounted) return;
    if (result.deleteRequested) {
      // A disabled dedicated pool deletes through the plan
      // that synchronises rule bindings (with the impact
      // confirmation); the plain engine delete refuses it
      // because the closed rule still retains the binding.
      if (widget.engine!.profile.isPoolInactive(oldPool!)) {
        await _deleteInactivePool(oldPool);
        return;
      }
      final bool ok = widget.engine!.deletePool(oldPool.id);
      if (ok) {
        _showActionSnackBar(
          '「${oldPool.name}」已删除',
          actionLabel: '撤销',
          // Undo restores a stashed template to the stash, not
          // into the live list.
          onAction: () => oldStashed
              ? widget.engine!.applyProfile(
                  widget.engine!.profile.copyWith(
                    preservedBuiltinPools: <String, core.ExitPool>{
                      ...widget.engine!.profile.preservedBuiltinPools,
                      oldPool.id: oldPool,
                    },
                  ),
                )
              : widget.engine!.upsertPool(oldPool),
        );
      } else {
        showSkySnackBar(
          context,
          '删除失败：仍被流策略或全局兜底引用，先到策略页改绑',
        );
      }
      return;
    }
    // The editor sheet carries showOnHome / customName over
    // from the stored pool; keep the explicit carry as a belt
    // so a hidden pool is never silently re-shown.
    final core.ExitPool pool = oldPool == null
        ? result.pool!
        : result.pool!.copyWith(showOnHome: oldPool.showOnHome);
    // Renaming a built-in template pool directly here copies
    // it: a same-name rule and its dedicated pool are added
    // together and the original template is untouched. A
    // save that keeps the name edits in place below.
    if (oldPool != null && isBuiltinTemplatePoolRename(oldPool, pool)) {
      final copy = copyBuiltinTemplatePoolRename(
        profile: widget.engine!.profile,
        original: oldPool,
        edited: pool,
        newPolicyId: 'pol-${DateTime.now().millisecondsSinceEpoch}',
      );
      if (copy == null) {
        showSkySnackBar(
          context,
          '名称与已有或暂存的出口池重复，未保存，原模板「${oldPool.name}」未改动',
        );
        return;
      }
      widget.engine!.applyProfile(copy.profile);
      showSkySnackBar(
        context,
        '已复制新增规则「${copy.policy.name}」和专属池「${copy.pool.name}」，'
        '原模板「${oldPool.name}」未改动',
      );
      return;
    }
    final int boundRules = widget.engine!.profile.policies
        .where((core.FlowPolicy pol) => pol.poolId == pool.id)
        .length;
    _writePool(pool);
    final int members = widget.engine!.poolMembers(pool).length;
    showSkySnackBar(
      context,
      oldStashed
          ? '共用出口「${pool.name}」已保存（$members 个成员）'
          : '出口池「${pool.name}」已保存（$members 个成员）；成员共享，'
              '成员与池模式共用，影响共用它的 $boundRules 条规则',
    );
  }

  /// Create / edit a proxy chain: ordered hops, tap to append,
  /// compiled as detour-linked cloned outbounds.
  Future<void> _openChainEditor({ExitGroup? existing}) async {
    if (widget.engine == null) {
      showSkySnackBar(context, '引擎未就绪，无法编辑代理链');
      return;
    }
    final TextEditingController nameController = TextEditingController(
      text: existing?.name ?? '',
    );
    final List<String> hops = List<String>.of(existing?.chainIds ?? const []);
    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            // Stored hops are shown as-is: a missing / WireGuard
            // / duplicate hop is named and blocks saving, never
            // silently dropped or skipped (the compiler breaks
            // the whole chain on any invalid hop).
            final Set<String> seenHops = <String>{};
            final List<int> invalidHops = <int>[
              for (int i = 0; i < hops.length; i++)
                if (!seenHops.add(hops[i]) ||
                    _coreNodeById(hops[i]) == null ||
                    !_coreNodeById(hops[i])!.isUsableExit ||
                    _coreNodeById(hops[i])!.protocol ==
                        core.ProxyProtocol.wireguard)
                  i,
            ];
            String hopName(String id) {
              final core.ProxyNode? node = _coreNodeById(id);
              if (node == null) return '失效跳（节点已不存在）';
              if (node.protocol == core.ProxyProtocol.wireguard) {
                return '${node.name}（WireGuard，不能串联）';
              }
              return node.name;
            }

            return _SheetScaffold(
              title: existing == null ? '新建代理链' : '编辑代理链',
              subtitle: '流量按顺序经每一跳转发，最后一跳为出口。',
              children: <Widget>[
                _sheetField(
                  context,
                  controller: nameController,
                  label: '链名',
                  hint: '如 香港中转日本',
                  icon: Icons.alt_route_outlined,
                ),
                Text(
                  '转发顺序（${hops.length} 跳）',
                  style: AppText.of(context).caption(),
                ),
                const SizedBox(height: AppSpacing.sm),
                if (hops.isEmpty)
                  Text('在下方点选节点依次添加。', style: AppText.of(context).caption()),
                for (int i = 0; i < hops.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: Row(
                      children: <Widget>[
                        CircleAvatar(
                          radius: 13,
                          backgroundColor: AppColors.accent.withValues(
                            alpha: 0.15,
                          ),
                          child: Text(
                            '${i + 1}',
                            style: AppText.of(
                              context,
                            ).caption(AppColors.accent),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            hopName(hops[i]),
                            style: AppText.of(context).body(
                                invalidHops.contains(i)
                                    ? context.palette.danger
                                    : null),
                          ),
                        ),
                        IconButton(
                          tooltip: '上移',
                          icon: const Icon(Icons.arrow_upward, size: 17),
                          onPressed: i == 0
                              ? null
                              : () => sheetSetState(() {
                                    final String t = hops[i - 1];
                                    hops[i - 1] = hops[i];
                                    hops[i] = t;
                                  }),
                        ),
                        IconButton(
                          tooltip: '下移',
                          icon: const Icon(Icons.arrow_downward, size: 17),
                          onPressed: i == hops.length - 1
                              ? null
                              : () => sheetSetState(() {
                                    final String t = hops[i + 1];
                                    hops[i + 1] = hops[i];
                                    hops[i] = t;
                                  }),
                        ),
                        IconButton(
                          tooltip: '移除',
                          icon: const Icon(Icons.close, size: 17),
                          onPressed: () =>
                              sheetSetState(() => hops.removeAt(i)),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: AppSpacing.md),
                Text('点选添加一跳（再点一次移除，顺序即跳序）',
                    style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.sm),
                // Same proxy-pool picker template as every other
                // node entrance, in ordered multi-pick mode:
                // search / sort / favorites / latency capsule /
                // 第 N 跳 chips. WireGuard nodes stay excluded.
                NodePickerList(
                  nodes: <ExitNode>[
                    for (final ExitNode node in _usableNodes)
                      if (_coreNodeById(node.id)?.protocol !=
                          core.ProxyProtocol.wireguard)
                        node,
                  ],
                  selectedId: null,
                  selectedOrder: List<String>.of(hops),
                  onToggleSelected: (String nodeId) {
                    sheetSetState(
                      () => hops.contains(nodeId)
                          ? hops.remove(nodeId)
                          : hops.add(nodeId),
                    );
                  },
                  controller: widget.controller,
                  currentTitle: '已选跳序',
                  locateLabel: '定位首跳',
                  bannerSubtitle: hops.isEmpty
                      ? '尚未选跳，在下方点选节点依次添加'
                      : hops.map(hopName).join(' → '),
                  maxHeight: 380,
                ),
                const SizedBox(height: AppSpacing.md),
                _GradientButton(
                  label: '保存代理链',
                  onTap: hops.length < 2 || invalidHops.isNotEmpty
                      ? null
                      : () => Navigator.of(sheetContext).pop(true),
                ),
                if (hops.length < 2)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.sm),
                    child: Text(
                      '至少需要两跳。',
                      style: AppText.of(context).caption(),
                    ),
                  ),
                if (invalidHops.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.sm),
                    child: Text(
                      '第 ${invalidHops.map((int i) => i + 1).join('、')} 跳失效'
                      '（不存在、重复或 WireGuard）：整条链不会跳过失效跳，'
                      '请移除或换跳后再保存；取消则保持原样。',
                      style:
                          AppText.of(context).caption(context.palette.danger),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
    if (saved != true || !mounted) return;
    final String name = nameController.text.trim().isEmpty
        ? (existing?.name ?? '新代理链')
        : nameController.text.trim();
    // Editing an existing chain copies the stored pool and
    // changes only name / hops: rebuilding a fresh ExitPool
    // here dropped originRuleId / originPoolId /
    // generatedByRule and the source-template marker (a
    // rule-dedicated or template chain silently became a plain
    // user pool), plus the owning subscription, probe URL and
    // show-on-home flag that had to be hand-carried. copyWith
    // keeps every marker; the engine diff then marks the pool
    // (and its owning rule) modified if the hops changed.
    final core.ExitPool? oldPool = existing == null
        ? null
        : widget.engine!.profile.poolOrPreservedById(existing.id);
    final core.ExitPool edited = oldPool == null
        ? core.ExitPool(
            id: existing?.id ??
                'chain-${DateTime.now().millisecondsSinceEpoch}',
            name: name,
            nodeIds: List<String>.of(hops),
            selectorType: core.SelectorType.manual,
            selectedNodeId: hops.last,
            chainNodeIds: List<String>.of(hops),
          )
        : oldPool.copyWith(
            name: name,
            nodeIds: List<String>.of(hops),
            selectorType: core.SelectorType.manual,
            selectedNodeId: hops.last,
            chainNodeIds: List<String>.of(hops),
            // A chain rename is a user-chosen name, like a
            // pool-editor rename; keeping the name keeps the
            // stored customName / showOnHome flags.
            customName: core.normalizedPoolName(name) !=
                    core.normalizedPoolName(oldPool.name)
                ? true
                : oldPool.customName,
          );
    // A new / renamed chain must not take a live, stashed
    // （暂存保留名） or reserved built-in pool name.
    if (oldPool == null ||
        core.normalizedPoolName(name) !=
            core.normalizedPoolName(oldPool.name)) {
      final core.RoutingProfile profile = widget.engine!.profile;
      final String? conflict = core.poolNameConflict(
        name,
        poolId: oldPool?.id,
        otherPoolNames: <String>[
          for (final core.ExitPool p in profile.pools)
            if (p.id != oldPool?.id) p.name,
          for (final core.ExitPool p in profile.preservedBuiltinPools.values)
            if (p.id != oldPool?.id && profile.poolById(p.id) == null) p.name,
          for (final core.ExitPool p in profile.preservedScenePools.values)
            if (p.id != oldPool?.id && profile.poolById(p.id) == null) p.name,
        ],
      );
      if (conflict != null) {
        showSkySnackBar(context, '$conflict，未保存');
        return;
      }
    }
    // Same copy-add as the pool editor: renaming a
    // template-sourced chain directly adds a same-name rule
    // and dedicated pool, original untouched; no rename
    // edits in place.
    if (oldPool != null && isBuiltinTemplatePoolRename(oldPool, edited)) {
      final copy = copyBuiltinTemplatePoolRename(
        profile: widget.engine!.profile,
        original: oldPool,
        edited: edited,
        newPolicyId: 'pol-${DateTime.now().millisecondsSinceEpoch}',
      );
      if (copy == null) {
        showSkySnackBar(
          context,
          '名称与已有或暂存的出口池重复，未保存，原模板「${oldPool.name}」未改动',
        );
        return;
      }
      widget.engine!.applyProfile(copy.profile);
      showSkySnackBar(
        context,
        '已复制新增规则「${copy.policy.name}」和专属池「${copy.pool.name}」，'
        '原模板「${oldPool.name}」未改动',
      );
      return;
    }
    widget.engine!.upsertPool(edited);
    showSkySnackBar(context, '代理链「$name」已保存（${hops.length} 跳）');
  }

  /// Regenerate one auto pool per region from current nodes.
  Future<void> _regenerateRegionPools() async {
    if (widget.engine == null) {
      showSkySnackBar(context, '引擎未就绪，无法生成地区池');
      return;
    }
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('按地区重新生成'),
        content: const Text(
          '将按当前节点地区生成/更新地区出口池，'
          '旧的地区生成池会被替换，其他出口池与策略不受影响。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('生成'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final Map<String, List<ExitNode>> byRegion = <String, List<ExitNode>>{};
    for (final ExitNode n in _usableNodes) {
      if (n.regionCode == '--' || n.regionCode.isEmpty) continue;
      byRegion.putIfAbsent(n.regionCode, () => <ExitNode>[]).add(n);
    }
    final Set<String> keep = <String>{};
    byRegion.forEach((String code, List<ExitNode> nodes) {
      final String id = 'region-pool-$code';
      keep.add(id);
      final core.ExitPool? old = widget.engine!.profile.poolById(id);
      widget.engine!.upsertPool(
        core.ExitPool(
          id: id,
          name: '${regionNameOf(code)}池',
          nodeIds: nodes.map((ExitNode n) => n.id).toList(),
          regionFilter: <String>[code],
          selectorType: old?.selectorType ?? core.SelectorType.auto,
          selectedNodeId: old?.selectedNodeId,
          includeDirect: old?.includeDirect ?? false,
          includeReject: old?.includeReject ?? false,
          // Same as the chain editor: regenerating must not drop
          // the owning subscription of an imported pool.
          sourceSubscriptionId: old?.sourceSubscriptionId,
          urltestUrl: old?.urltestUrl,
          showOnHome: old?.showOnHome ?? true,
        ),
      );
    });
    for (final core.ExitPool pool in List<core.ExitPool>.of(
      widget.engine!.profile.pools,
    )) {
      if (pool.id.startsWith('region-pool-') && !keep.contains(pool.id)) {
        widget.engine!.deletePool(pool.id);
      }
    }
    showSkySnackBar(context, '已按地区生成 ${byRegion.length} 个出口池');
  }

  // --- 全部 segment ---------------------------------------------------

  /// 全部节点 as one proxy standard container card （一种
  /// 模板）: left title + 四字段摘要， right rail palette+展开
  /// → 筛选主操作， folded and expanded alike. Expanded it
  /// keeps the lazy sliver node list inside the same shell
  /// decoration, full width under the template head — 信息
  /// (search / hint) / 内容 (node rows) / 操作 (paging) with
  /// the standard titles and gaps. Node rows build only
  /// near the viewport, exactly as before the container.
  List<Widget> _allNodesTabSlivers(BuildContext context) {
    final List<ExitNode> nodes = _filteredNodes;
    final int shown = nodes.length < _allNodesCap ? nodes.length : _allNodesCap;
    final bool expanded = _cardExpanded(ProxyCardKind.allNodes);
    final String slotId = ProxyCardStandard.slotId(ProxyCardKind.allNodes);
    final String currentName = _primaryCurrent?.node?.name ??
        switch (_primaryCurrent?.basis) {
          CurrentExitBasis.direct => '直连',
          CurrentExitBasis.reject => '拦截',
          _ => '无',
        };
    final List<ProxySummaryField> summaryFields = <ProxySummaryField>[
      ProxySummaryField(label: '节点', value: '${_visibleNodes.length} 个'),
      ProxySummaryField(label: '筛选', value: context.tr(_nodeFilter)),
      ProxySummaryField(label: '排序', value: context.tr(_sortMode)),
      ProxySummaryField(label: '当前', value: currentName),
    ];
    if (!expanded) {
      return <Widget>[
        SliverToBoxAdapter(
          child: ProxyStandardCard(
            kind: ProxyCardKind.allNodes,
            slotId: slotId,
            slotLabel: '全部节点',
            title: context.pick('全部节点', 'All nodes'),
            expanded: false,
            onToggle: () => _toggleCard(ProxyCardKind.allNodes),
            sectionKeyPrefix: 'proxy-section-allNodes',
            summaryFieldKeyPrefix: 'proxy-summary-allNodes',
            summaryFields: summaryFields,
            primaryAction: ProxyCardPrimaryAction(
              label: '筛选',
              icon: Icons.swap_vert,
              onTap: _openAllFilterDrawer,
            ),
            // Sections render only expanded (sliver shell
            // below); folded, the summary is the whole card.
            info: const SizedBox.shrink(),
            content: const SizedBox.shrink(),
            actions: const SizedBox.shrink(),
          ),
        ),
      ];
    }
    // List-container inset: narrower than a block card's
    // padding so search + filter capsule and node names keep
    // their pre-container width at large text scales.
    const EdgeInsets sectionPadding =
        EdgeInsets.symmetric(horizontal: AppSpacing.sm);
    Widget sectionBox(int section, Widget child) => SliverToBoxAdapter(
          child: Padding(
            padding: sectionPadding,
            child: ProxyCardSection(
              section: section,
              keyPrefix: 'proxy-section-allNodes',
              child: child,
            ),
          ),
        );
    final BoxDecoration shellDecoration;
    if (context.hasCardStyleProvider) {
      final CardVisualSpec spec = context
          .resolvedCardStyle(scope: CardStyleScope.proxy, slotId: slotId)
          .visual(context.palette);
      shellDecoration = BoxDecoration(
        color: spec.gradient == null ? spec.backgroundColor : null,
        gradient: spec.gradient,
        borderRadius: BorderRadius.circular(spec.cornerRadius),
        border: spec.borderWidth > 0
            ? Border.all(color: spec.borderColor, width: spec.borderWidth)
            : null,
        boxShadow: spec.shadows,
      );
    } else {
      shellDecoration = BoxDecoration(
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
      );
    }
    return <Widget>[
      DecoratedSliver(
        decoration: shellDecoration,
        sliver: SliverMainAxisGroup(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  AppSpacing.cardPadding,
                  AppSpacing.sm,
                  AppSpacing.md,
                ),
                child: ProxyStandardCardHeader(
                  title: context.pick('全部节点', 'All nodes'),
                  expanded: true,
                  onToggle: () => _toggleCard(ProxyCardKind.allNodes),
                  summaryFields: summaryFields,
                  summaryFieldKeyPrefix: 'proxy-summary-allNodes',
                  primaryAction: ProxyCardPrimaryAction(
                    label: '筛选',
                    icon: Icons.swap_vert,
                    onTap: _openAllFilterDrawer,
                  ),
                  gap: context.hasCardStyleProvider
                      ? context
                          .resolvedCardStyle(
                              scope: CardStyleScope.proxy, slotId: slotId)
                          .railGap
                      : null,
                  trailing: context.hasCardStyleProvider
                      ? CardStyleEntryButton(
                          slotId: slotId,
                          slotLabel: '全部节点',
                          scope: CardStyleScope.proxy,
                          compact: true,
                        )
                      : null,
                ),
              ),
            ),
            sectionBox(
              0,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // 展开隐藏卡头摘要：节点/筛选/排序/当前
                  // 四字段移进信息段说一次，不与卡头重复。
                  Wrap(
                    spacing: AppSpacing.md,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: proxySummaryFieldWidgets(
                      context,
                      summaryFields,
                      keyPrefix: 'proxy-section-allNodes-summary',
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  // 筛选/排序在功能区主操作（抽屉含显示范围 /
                  // 排序，当前值在上方信息字段），这里只留搜索。
                  TextField(
                    controller: _queryController,
                    onChanged: (String value) => setState(() {
                      _query = value;
                      _allNodesCap = _nodePageSize;
                    }),
                    style: AppText.of(context).body(),
                    decoration: skyInputDecoration(
                      context,
                      label: context.tr('搜索节点'),
                      hint: context.tr('名称、地区、协议或订阅'),
                      icon: Icons.search,
                    ).copyWith(
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: context.tr('清除搜索'),
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _queryController.clear();
                                setState(() {
                                  _query = '';
                                  _allNodesCap = _nodePageSize;
                                });
                              },
                            ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    context.pick(
                      '点节点行选它做出口；长按或点「更多」看详情（服务器/端口/延迟）并编辑节点。'
                          '手动节点改完真生效，订阅节点需复制为手动节点再改。'
                          '显示 $shown / ${nodes.length} 个节点。',
                      'Tap a row to select the exit; long-press or tap More for details '
                          '(server / port / latency) and editing. Manual nodes '
                          'edit for real; subscription nodes must be copied first. '
                          'Showing $shown / ${nodes.length} nodes.',
                    ),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(height: ProxyCardStandard.sectionGap),
            ),
            const SliverToBoxAdapter(
              child: Padding(
                padding: sectionPadding,
                child: ProxyCardSectionTitle(
                  section: 1,
                  keyPrefix: 'proxy-section-allNodes',
                ),
              ),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(height: ProxyCardStandard.sectionTitleGap),
            ),
            if (_visibleNodes.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: sectionPadding,
                  child: _emptyState(
                    icon: Icons.travel_explore_outlined,
                    title: '暂无节点',
                    subtitle: '添加并启用订阅后，全部节点会列在这里。',
                    actionLabel: '添加订阅',
                    onAction: _openAddSheet,
                  ),
                ),
              )
            else if (nodes.isEmpty && _query.trim().isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: sectionPadding,
                  child: _emptyState(
                    icon: Icons.search_off_outlined,
                    title: '没有匹配的节点',
                    subtitle: '换个关键词试试，或清除搜索查看全部节点。',
                    actionLabel: '清除搜索',
                    onAction: () {
                      _queryController.clear();
                      setState(() {
                        _query = '';
                        _allNodesCap = _nodePageSize;
                      });
                    },
                  ),
                ),
              )
            else if (nodes.isEmpty && _nodeFilter == '收藏')
              SliverToBoxAdapter(
                child: Padding(
                  padding: sectionPadding,
                  child: _emptyState(
                    icon: Icons.star_border,
                    title: '还没有全局收藏',
                    subtitle: '点节点左上角星标或长按选择「全局收藏」，会在全部池置顶并出现在这里；'
                        '仅本池收藏只在对应池内置顶，不出现在这里。',
                    actionLabel: '查看全部节点',
                    onAction: () => setState(() {
                      _nodeFilter = '全部';
                      _allNodesCap = _nodePageSize;
                    }),
                  ),
                ),
              )
            else if (nodes.isEmpty && _nodeFilter == '未分组')
              SliverToBoxAdapter(
                child: Padding(
                  padding: sectionPadding,
                  child: _emptyState(
                    icon: Icons.folder_outlined,
                    title: '暂无未分组节点',
                    subtitle: '所有可用节点都已在某个出口池中；'
                        '不在任何出口池中的节点会出现在这里。',
                    actionLabel: '查看全部节点',
                    onAction: () => setState(() {
                      _nodeFilter = '全部';
                      _allNodesCap = _nodePageSize;
                    }),
                  ),
                ),
              )
            else if (nodes.isEmpty && _nodeFilter == '可用')
              SliverToBoxAdapter(
                child: Padding(
                  padding: sectionPadding,
                  child: _emptyState(
                    icon: Icons.bolt_outlined,
                    title: '暂无可用节点',
                    subtitle: '测速后有延迟数据的节点会出现在这里。',
                    actionLabel: _speedTesting ? '测速中…' : '立即测速',
                    onAction: _speedTesting ? null : _speedTestAll,
                  ),
                ),
              ),
            // Node rows build lazily per viewport; the paging
            // cap still bounds how far 显示更多 has revealed.
            // Entry node cards are unchanged — only the
            // container around them is standardised.
            if (nodes.isNotEmpty)
              // Full-bleed inside the shell: entry node cards
              // keep their exact pre-container width, so a
              // long node name is never squeezed by the
              // container's own padding.
              SliverPadding(
                padding: EdgeInsets.zero,
                sliver: SliverList.builder(
                  itemCount: shown,
                  itemBuilder: (BuildContext context, int i) => Padding(
                    padding: EdgeInsets.only(
                      bottom: i == shown - 1 ? 0 : AppSpacing.sm,
                    ),
                    child: LocateGlow(
                      key: _rowKey('all', nodes[i].id),
                      highlighted: _highlightId == nodes[i].id,
                      child: NodePickerRow(
                        node: nodes[i],
                        detourName: _upstreamNameOf(nodes[i].id),
                        onNodeMenu: () => _nodeMenu(nodes[i]),
                        onDetailTap: () => _openNodeDetail(nodes[i]),
                        selected: nodes[i].id == _primaryCurrentNodeId,
                        otherPoolNames: _otherPoolNamesOf(nodes[i].id),
                        onTap: () => _selectNode(nodes[i]),
                        favoriteScope: _isFavorite(nodes[i].id)
                            ? FavoriteScope.global
                            : FavoriteScope.none,
                        onFavoriteTap: () {
                          widget.controller.toggleFavoriteNode(nodes[i].id);
                          showSkySnackBar(
                            context,
                            _isFavorite(nodes[i].id)
                                ? '已全局收藏 ${nodes[i].name}，全部池置顶'
                                : '已取消全局收藏 ${nodes[i].name}',
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            const SliverToBoxAdapter(
              child: SizedBox(height: ProxyCardStandard.sectionGap),
            ),
            sectionBox(
              2,
              nodes.isEmpty
                  ? Text(
                      context.pick(
                          '暂无可操作节点，添加订阅后可测速与选择出口。', 'No nodes to act on yet.'),
                      style: AppText.of(context).caption(),
                    )
                  : shown < nodes.length
                      ? _showMoreRow(
                          shown,
                          nodes.length,
                          () => setState(() => _allNodesCap += _nodePageSize),
                        )
                      : Text(
                          '已显示全部 ${nodes.length} 个节点',
                          style: AppText.of(context).caption(),
                        ),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(height: AppSpacing.cardPadding),
            ),
          ],
        ),
      ),
    ];
  }
}

/// Black capsule primary button used by empty states.
class _BlackCapsuleButton extends StatelessWidget {
  const _BlackCapsuleButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.palette.capsuleSelected,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s28, vertical: AppSpacing.s13),
          child: Text(
            context.tr(label),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.palette.capsuleSelectedText,
              fontSize: AppType.title,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

class _AddEntry {
  const _AddEntry(
    this.icon,
    this.label,
    this.subtitle,
    this.action,
    this.color,
  );

  final IconData icon;
  final String label;
  final String subtitle;
  final String action;
  final Color color;
}

/// Add drawer （右上角 +): import only — six dashed cards in a
/// 2-column x 3-row grid （链接 / 扫码 / 协议地址 / 自建节点 /
/// 端点 / 局域网）, shown the same whether or not any
/// subscription exists yet, plus 本地文件 / 粘贴配置 as
/// secondary entries. No exit creation here: that lives on
/// the 出口 tab (+ 新建出口）. Pops with the chosen action name.
class _AddSheet extends StatelessWidget {
  const _AddSheet({required this.lanShareEnabled});

  final bool lanShareEnabled;

  @override
  Widget build(BuildContext context) {
    final List<_AddEntry> cards = <_AddEntry>[
      const _AddEntry(
        Icons.link,
        '链接订阅',
        '粘贴订阅 URL',
        'link',
        AppColors.accentBlue,
      ),
      const _AddEntry(
        Icons.qr_code_scanner,
        '扫码导入',
        '扫描二维码添加',
        'scan',
        AppColors.accent,
      ),
      const _AddEntry(
        Icons.key_outlined,
        '协议地址导入',
        '批量粘贴分享链接',
        'protocol',
        AppColors.accentViolet,
      ),
      const _AddEntry(
        Icons.add_circle_outline,
        '自建节点',
        '手动填写，含网页代理',
        'selfbuilt',
        AppColors.accentMint,
      ),
      const _AddEntry(
        Icons.output_outlined,
        '端点网络',
        'WireGuard',
        'endpoint',
        AppColors.accentBlue,
      ),
      _AddEntry(
        Icons.wifi,
        lanShareEnabled ? '局域网共享 · 开' : '局域网共享',
        lanShareEnabled ? '已开启，点按调整' : '让局域网设备共用代理',
        'lan',
        AppColors.accent,
      ),
    ];
    const List<_AddEntry> secondary = <_AddEntry>[
      _AddEntry(
        Icons.folder_open_outlined,
        '本地文件',
        '从文件导入配置',
        'file',
        AppColors.accentMint,
      ),
      _AddEntry(
        Icons.content_paste_outlined,
        '粘贴配置',
        '粘贴完整配置内容',
        'paste',
        AppColors.accentViolet,
      ),
    ];
    return _SheetScaffold(
      title: '添加',
      subtitle: '支持主流订阅格式，节点全部保留（不去重）；'
          '带策略的订阅导入前会询问范围。'
          '自建节点手动填写各协议参数（含 socks/http 网页代理），'
          '保存到「手动添加」。新建出口在「代理 → 出口」筛选行右侧。',
      children: <Widget>[
        for (int row = 0; row < 3; row++) ...<Widget>[
          // IntrinsicHeight + stretch: when a label/subtitle
          // wraps (EN / 2x) both cards in the row grow
          // together instead of truncating to one line.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int col = 0; col < 2; col++) ...<Widget>[
                  Expanded(child: _dashedCard(context, cards[row * 2 + col])),
                  if (col == 0) const SizedBox(width: AppSpacing.md),
                ],
              ],
            ),
          ),
          if (row != 2) const SizedBox(height: AppSpacing.md),
        ],
        const SizedBox(height: AppSpacing.lg),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < secondary.length; i++) ...<Widget>[
                Expanded(child: _secondaryEntry(context, secondary[i])),
                if (i == 0) const SizedBox(width: AppSpacing.md),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _dashedCard(BuildContext context, _AddEntry entry) {
    return Material(
      color: AppColors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.gridTile),
      child: InkWell(
        onTap: () => Navigator.of(context).pop(entry.action),
        borderRadius: BorderRadius.circular(AppRadius.gridTile),
        child: DashedBorderBox(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.md,
              horizontal: AppSpacing.md,
            ),
            child: Column(
              children: <Widget>[
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: entry.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Icon(entry.icon, size: 21, color: entry.color),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  context.tr(entry.label),
                  textAlign: TextAlign.center,
                  style: AppText.of(
                    context,
                  ).body().copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  context.tr(entry.subtitle),
                  textAlign: TextAlign.center,
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Bottom secondary entry （本地文件 / 粘贴配置）: quieter than the
  /// dashed cards, same pop-with-action contract.
  Widget _secondaryEntry(BuildContext context, _AddEntry entry) {
    return Material(
      color: context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.gridTile),
      child: InkWell(
        onTap: () => Navigator.of(context).pop(entry.action),
        borderRadius: BorderRadius.circular(AppRadius.gridTile),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.gridTile),
            border: Border.all(color: context.palette.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(entry.icon, size: 18, color: entry.color),
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Text(
                  context.tr(entry.label),
                  textAlign: TextAlign.center,
                  style: AppText.of(
                    context,
                  ).body().copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 新建出口 sheet, opened from the 出口 tab's filter-row
/// + 新建出口 button (and the empty-exit state): exactly the
/// three creation entries — 新建出口池 / 新建代理链 /
/// 按地区生成 — each with its purpose spelled out. Pops with
/// 'pool' / 'chain' / 'region'.
class _NewExitSheet extends StatelessWidget {
  const _NewExitSheet();

  @override
  Widget build(BuildContext context) {
    const List<_AddEntry> exits = <_AddEntry>[
      _AddEntry(
        Icons.add_circle_outline,
        '新建出口池',
        '一组节点共用一个出口，多条规则可共用；改池一起变',
        'pool',
        AppColors.accent,
      ),
      _AddEntry(
        Icons.alt_route_outlined,
        '新建代理链',
        '流量按顺序经每一跳转发，最后一跳为出口',
        'chain',
        AppColors.accentViolet,
      ),
      _AddEntry(
        Icons.public_outlined,
        '按地区生成',
        '按当前节点地区生成/更新地区出口池',
        'region',
        AppColors.accentBlue,
      ),
    ];
    return _SheetScaffold(
      title: context.pick('新建出口', 'New exit'),
      subtitle: context.pick(
        '出口池是一组节点共用一个出口；代理链按顺序经每一跳转发；'
            '按地区生成会按当前节点地区生成/更新地区出口池。',
        'An exit pool shares one exit across a group of nodes; '
            'a proxy chain forwards hop by hop; generate-by-region '
            'creates or updates region pools from current nodes.',
      ),
      children: <Widget>[
        for (int i = 0; i < exits.length; i++) ...<Widget>[
          _exitEntry(context, exits[i]),
          if (i != exits.length - 1) const SizedBox(height: AppSpacing.sm),
        ],
      ],
    );
  }

  /// One creation entry: full-width row with the purpose
  /// spelled out, pops with the action name.
  Widget _exitEntry(BuildContext context, _AddEntry entry) {
    return Material(
      color: context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.gridTile),
      child: InkWell(
        key: ValueKey<String>('new-exit-${entry.action}'),
        onTap: () => Navigator.of(context).pop(entry.action),
        borderRadius: BorderRadius.circular(AppRadius.gridTile),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.gridTile),
            border: Border.all(color: context.palette.border),
          ),
          child: Row(
            children: <Widget>[
              Icon(entry.icon, size: 20, color: entry.color),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      context.tr(entry.label),
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      context.tr(entry.subtitle),
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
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
}

/// Drag handle shared by the sheets.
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

/// Shared sheet scaffold: handle, title, subtitle, scrollable body,
/// capped at 72% of the screen height.
class _SheetScaffold extends StatelessWidget {
  const _SheetScaffold({
    required this.title,
    required this.subtitle,
    required this.children,
    this.cancelLabel = '取消',
  });

  final String title;
  final String subtitle;
  final List<Widget> children;
  final String cancelLabel;

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final double maxHeight = MediaQuery.of(context).size.height * 0.72;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.cardPadding,
                AppSpacing.s10,
                AppSpacing.cardPadding,
                AppSpacing.xl,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const _SheetHandle(),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    context.tr(title),
                    style: AppText.of(
                      context,
                    ).pageTitle().copyWith(fontSize: AppType.metricLarge),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    context.tr(subtitle),
                    style: AppText.of(
                      context,
                    ).bodySmall().copyWith(fontSize: AppType.bodyCompact),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  ...children,
                  const SizedBox(height: AppSpacing.sm),
                  Center(
                    child: TextButton(
                      style:
                          TextButton.styleFrom(minimumSize: const Size(0, 44)),
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(
                        context.tr(cancelLabel),
                        style: AppText.of(
                          context,
                        ).body(context.palette.textSecondary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Widget _sheetField(
  BuildContext context, {
  required TextEditingController controller,
  required String label,
  String? hint,
  IconData? icon,
  bool obscure = false,
  TextInputType? keyboardType,
  Widget? suffixIcon,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.md),
    child: TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      style: AppText.of(context).mono(size: 13),
      decoration: skyInputDecoration(
        context,
        label: label,
        hint: hint,
        icon: icon,
      ).copyWith(suffixIcon: suffixIcon),
    ),
  );
}

/// Blue-violet -> cyan gradient primary button.
class _GradientButton extends StatelessWidget {
  const _GradientButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.45 : 1,
      child: Material(
        color: AppColors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Ink(
          decoration: BoxDecoration(
            gradient: context.palette.primaryGradient,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 54),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg, vertical: AppSpacing.md),
                child: Center(child: _buttonLabel(context, label)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Solid indigo secondary button.
class _SolidButton extends StatelessWidget {
  const _SolidButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.palette.primarySolid,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg, vertical: AppSpacing.md),
            child: Center(child: _buttonLabel(context, label)),
          ),
        ),
      ),
    );
  }
}

Widget _buttonLabel(BuildContext context, String label) {
  return Text(
    label,
    textAlign: TextAlign.center,
    style: TextStyle(
      // Paired label role: inside a card the primary is
      // re-derived against the card fill, so white would strand.
      color: context.palette.onPrimary,
      fontSize: AppType.title,
      fontWeight: FontWeight.w700,
    ),
  );
}

/// Import format picker: 自动识别 (default) or a forced kernel
/// shape; 自定义模板 reveals the saved-template dropdown plus a
/// 新建/编辑 entry. Forcing a shape corrects mis-detection.
class _ImportFormatPicker extends StatelessWidget {
  const _ImportFormatPicker({
    required this.format,
    required this.onFormatChanged,
    required this.templates,
    required this.template,
    required this.onTemplateChanged,
    required this.onSaveTemplate,
  });

  final core.ImportFormatChoice format;
  final ValueChanged<core.ImportFormatChoice> onFormatChanged;
  final List<core.CustomImportTemplate> templates;
  final core.CustomImportTemplate? template;
  final ValueChanged<core.CustomImportTemplate?> onTemplateChanged;
  final ValueChanged<core.CustomImportTemplate> onSaveTemplate;

  Future<void> _editTemplate(
    BuildContext context,
    core.CustomImportTemplate? existing,
  ) async {
    final core.CustomImportTemplate? saved =
        await showModalBottomSheet<core.CustomImportTemplate>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext context) =>
          _CustomTemplateSheet(existing: existing),
    );
    if (saved == null) return;
    onSaveTemplate(saved);
    onTemplateChanged(saved);
  }

  @override
  Widget build(BuildContext context) {
    final List<core.CustomImportTemplate> allTemplates =
        <core.CustomImportTemplate>[
      ...templates,
      if (template != null && !templates.any((t) => t.id == template!.id))
        template!,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: DropdownButtonFormField<core.ImportFormatChoice>(
            initialValue: format,
            isExpanded: true,
            itemHeight: null,
            decoration: skyInputDecoration(
              context,
              label: '请求格式',
              hint: '默认自动向机场请求 Clash 格式；选 sing-box/Base64 会换对应请求方式，返回不符会自动纠正',
              icon: Icons.data_object_outlined,
            ),
            items: <DropdownMenuItem<core.ImportFormatChoice>>[
              for (final core.ImportFormatChoice f
                  in core.ImportFormatChoice.values)
                DropdownMenuItem<core.ImportFormatChoice>(
                  value: f,
                  child: Text(
                    f == core.ImportFormatChoice.auto ? '自动（推荐）' : f.label,
                  ),
                ),
            ],
            onChanged: (core.ImportFormatChoice? v) {
              if (v != null) onFormatChanged(v);
            },
          ),
        ),
        if (format == core.ImportFormatChoice.custom) ...<Widget>[
          if (allTemplates.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: DropdownButtonFormField<String>(
                initialValue: template?.id,
                isExpanded: true,
                itemHeight: null,
                decoration: skyInputDecoration(
                  context,
                  label: '自定义模板',
                  icon: Icons.tune_outlined,
                ),
                items: <DropdownMenuItem<String>>[
                  for (final core.CustomImportTemplate t in allTemplates)
                    DropdownMenuItem<String>(value: t.id, child: Text(t.name)),
                ],
                onChanged: (String? id) {
                  for (final core.CustomImportTemplate t in allTemplates) {
                    if (t.id == id) onTemplateChanged(t);
                  }
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: <Widget>[
                TextButton.icon(
                  onPressed: () => _editTemplate(context, null),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新建模板'),
                ),
                if (template != null)
                  TextButton.icon(
                    onPressed: () => _editTemplate(context, template),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('编辑模板'),
                  ),
              ],
            ),
          ),
          if (template == null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Text(
                '先新建一个字段映射模板，保存后可反复复用。',
                style: AppText.of(context).bodySmall(context.palette.danger),
              ),
            ),
        ],
      ],
    );
  }
}

/// Custom import template editor: list path + field mapping.
/// Field names may be dot paths (auth.uuid).
class _CustomTemplateSheet extends StatefulWidget {
  const _CustomTemplateSheet({this.existing});

  final core.CustomImportTemplate? existing;

  @override
  State<_CustomTemplateSheet> createState() => _CustomTemplateSheetState();
}

class _CustomTemplateSheetState extends State<_CustomTemplateSheet> {
  late final Map<String, TextEditingController> _fields =
      <String, TextEditingController>{
    'name': TextEditingController(text: widget.existing?.name ?? ''),
    'listPath': TextEditingController(text: widget.existing?.listPath ?? ''),
    'nameField':
        TextEditingController(text: widget.existing?.nameField ?? 'name'),
    'serverField':
        TextEditingController(text: widget.existing?.serverField ?? 'server'),
    'portField':
        TextEditingController(text: widget.existing?.portField ?? 'port'),
    'protocolField':
        TextEditingController(text: widget.existing?.protocolField ?? 'type'),
    'uuidField':
        TextEditingController(text: widget.existing?.uuidField ?? 'uuid'),
    'passwordField': TextEditingController(
        text: widget.existing?.passwordField ?? 'password'),
    'methodField':
        TextEditingController(text: widget.existing?.methodField ?? 'cipher'),
    'usernameField': TextEditingController(
        text: widget.existing?.usernameField ?? 'username'),
  };
  late String _defaultProtocol = widget.existing?.defaultProtocol ?? 'trojan';

  static const List<String> _protocols = <String>[
    'trojan',
    'vless',
    'vmess',
    'shadowsocks',
    'hysteria2',
    'tuic',
    'socks',
    'http',
  ];

  @override
  void dispose() {
    for (final TextEditingController c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _v(String key) => _fields[key]!.text.trim();

  void _submit() {
    if (_v('name').isEmpty ||
        _v('serverField').isEmpty ||
        _v('portField').isEmpty) {
      showSkySnackBar(context, '模板名称、服务器字段、端口字段不能为空');
      return;
    }
    Navigator.of(context).pop(
      core.CustomImportTemplate(
        id: widget.existing?.id ??
            'custom-template-${DateTime.now().millisecondsSinceEpoch}',
        name: _v('name'),
        listPath: _v('listPath'),
        nameField: _v('nameField').isEmpty ? 'name' : _v('nameField'),
        serverField: _v('serverField'),
        portField: _v('portField'),
        protocolField:
            _v('protocolField').isEmpty ? 'type' : _v('protocolField'),
        defaultProtocol: _defaultProtocol,
        uuidField: _v('uuidField').isEmpty ? 'uuid' : _v('uuidField'),
        passwordField:
            _v('passwordField').isEmpty ? 'password' : _v('passwordField'),
        methodField: _v('methodField').isEmpty ? 'cipher' : _v('methodField'),
        usernameField:
            _v('usernameField').isEmpty ? 'username' : _v('usernameField'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget field(String key, String label, String hint) => _sheetField(
          context,
          controller: _fields[key]!,
          label: label,
          hint: hint,
        );
    return _SheetScaffold(
      title: widget.existing == null ? '新建自定义模板' : '编辑自定义模板',
      subtitle: '告诉 SkyLane 节点列表在哪、每条的字段叫什么。'
          '字段名可写点路径，如 auth.uuid。保存后导入时可直接复用。',
      children: <Widget>[
        field('name', '模板名称', '例如：某面板 JSON'),
        field('listPath', '节点列表路径（可空）', '例如 data.servers，空=自动找'),
        field('nameField', '名称字段', 'name'),
        field('serverField', '服务器字段', 'server'),
        field('portField', '端口字段', 'port'),
        field('protocolField', '协议字段', 'type'),
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: DropdownButtonFormField<String>(
            initialValue: _defaultProtocol,
            isExpanded: true,
            itemHeight: null,
            decoration: skyInputDecoration(
              context,
              label: '默认协议（条目没写协议时）',
              icon: Icons.swap_horiz_outlined,
            ),
            items: <DropdownMenuItem<String>>[
              for (final String p in _protocols)
                DropdownMenuItem<String>(value: p, child: Text(p)),
            ],
            onChanged: (String? v) =>
                setState(() => _defaultProtocol = v ?? 'trojan'),
          ),
        ),
        field('uuidField', 'UUID 字段', 'uuid'),
        field('passwordField', '密码字段', 'password'),
        field('methodField', '加密方式字段（SS）', 'cipher'),
        field('usernameField', '用户名段', 'username'),
        _GradientButton(label: '保存模板', onTap: _submit),
      ],
    );
  }
}

/// Import preview: what was parsed (format / node count / region
/// spread / policy groups), three-way scope and same-name
/// conflict handling. Confirm returns the choice; cancel imports
/// nothing.
class _ImportPreviewSheet extends StatefulWidget {
  const _ImportPreviewSheet({
    required this.parsed,
    required this.isTemplate,
    this.conflictName,
    this.conflictId,
  });

  final ParseResult parsed;
  final bool isTemplate;
  final String? conflictName;
  final String? conflictId;

  @override
  State<_ImportPreviewSheet> createState() => _ImportPreviewSheetState();
}

class _ImportPreviewSheetState extends State<_ImportPreviewSheet> {
  ImportScope _scope = ImportScope.nodesOnly;
  bool _overwrite = false;

  @override
  Widget build(BuildContext context) {
    final ParseResult parsed = widget.parsed;
    final Map<String, List<core.ProxyNode>> regions =
        groupNodesByRegion(parsed.nodes);
    final bool hasGroups = parsed.routingSummary.groups.isNotEmpty;
    Widget scopeOption(
      ImportScope scope,
      String label,
      String subtitle, {
      bool enabled = true,
    }) {
      final bool selected = _scope == scope;
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: InkWell(
          onTap: enabled ? () => setState(() => _scope = scope) : null,
          borderRadius: BorderRadius.circular(AppRadius.seg),
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.seg),
              border: Border.all(
                color: selected
                    ? context.palette.primarySolid
                    : context.palette.border,
                width: selected ? 1.6 : 1,
              ),
              color: selected
                  ? context.palette.primarySolid.withValues(alpha: 0.08)
                  : null,
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 20,
                  color: enabled
                      ? context.palette.primarySolid
                      : context.palette.textSecondary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        label,
                        style: AppText.of(context).body().copyWith(
                              fontWeight: FontWeight.w600,
                              color: enabled
                                  ? null
                                  : context.palette.textSecondary,
                            ),
                      ),
                      Text(
                        subtitle,
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontSize: AppType.bodyCompact),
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

    return _SheetScaffold(
      title: '导入预览',
      subtitle: '${formatLabelOf(parsed.format)} · '
          '${parsed.nodes.length} 个节点 · ${regions.length} 个地区'
          '${parsed.errors.isEmpty ? '' : ' · 跳过 ${parsed.errors.length} 条'}',
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final MapEntry<String, List<core.ProxyNode>> e
                in regions.entries)
              // Custom pill, not Material Chip: a long region
              // name + count wraps instead of Chip's built-in
              // single-line ellipsis dropping the count.
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                decoration: BoxDecoration(
                  color: context.palette.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(color: context.palette.border),
                ),
                child: Text(
                  '${regionNameOf(e.key)} ${e.value.length}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: AppType.labelLarge),
                ),
              ),
          ],
        ),
        if (hasGroups) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '策略组 ${parsed.routingSummary.groups.length} 个'
            '${parsed.routingSummary.ruleCount > 0 ? ' · 规则 ${parsed.routingSummary.ruleCount} 条' : ''}',
            style: AppText.of(context).body().copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final ProxyGroupSummary g
              in parsed.routingSummary.groups.take(8))
            Text(
              '· ${g.name}（${g.type} · ${g.memberCount} 个成员）',
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(fontSize: AppType.bodyCompact),
            ),
          if (parsed.routingSummary.groups.length > 8)
            Text(
              '…共 ${parsed.routingSummary.groups.length} 个策略组',
              style: AppText.of(context).caption(),
            ),
        ],
        const SizedBox(height: AppSpacing.lg),
        scopeOption(
          ImportScope.nodesOnly,
          '只导入节点（推荐）',
          '保留本地策略与场景',
        ),
        scopeOption(
          ImportScope.nodesAndPools,
          '节点 + 出口池',
          hasGroups ? '策略组转为出口池，本地策略不动' : '该订阅没有策略组，不可用',
          enabled: hasGroups,
        ),
        scopeOption(
          widget.isTemplate
              ? ImportScope.nodesAndTemplate
              : ImportScope.nodesAndStrategy,
          widget.isTemplate ? '节点 + 完整路由模板' : '节点 + 完整策略',
          parsed.hasRoutingInfo ? '策略组与规则一并映射并应用' : '该订阅没有策略信息，不可用',
          enabled: parsed.hasRoutingInfo,
        ),
        if (widget.conflictId != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '已存在同名/同链接订阅「${widget.conflictName}」',
            style: AppText.of(context).body().copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          ChoiceChips(
            options: const <String>['新建一份', '覆盖已有'],
            selected: _overwrite ? '覆盖已有' : '新建一份',
            onSelected: (String v) => setState(() => _overwrite = v == '覆盖已有'),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        _GradientButton(
          label: '确认导入',
          onTap: () => Navigator.of(context).pop(
            (
              scope: _scope,
              replaceId: _overwrite ? widget.conflictId : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// Sheet 1: subscription link form — name, URL, update-interval
/// dropdown, auto-update and fetch-via-proxy switches. Stays open
/// under the import-scope sheet; closes only after a successful
/// import. Interval/proxy choices are persisted with the new
/// subscription (see AppController.commitUrlImport).
class _LinkImportSheet extends StatefulWidget {
  const _LinkImportSheet({
    required this.onImport,
    required this.mixedPort,
    required this.templates,
    required this.onSaveTemplate,
  });

  /// Returns true when the import completed.
  final Future<bool> Function(
    String name,
    String raw, {
    required int updateIntervalHours,
    required bool fetchViaProxy,
    required core.ImportFormatChoice format,
    core.CustomImportTemplate? customTemplate,
  }) onImport;
  final List<core.CustomImportTemplate> templates;
  final ValueChanged<core.CustomImportTemplate> onSaveTemplate;

  /// Local mixed inbound port used when fetching via proxy.
  final int mixedPort;

  @override
  State<_LinkImportSheet> createState() => _LinkImportSheetState();
}

class _LinkImportSheetState extends State<_LinkImportSheet> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();
  bool _busy = false;
  bool _autoUpdate = true;
  bool _fetchViaProxy = false;
  int _intervalHours = 24;
  core.ImportFormatChoice _format = core.ImportFormatChoice.auto;
  core.CustomImportTemplate? _template;

  static const List<(String, int)> _intervals = <(String, int)>[
    ('每小时', 1),
    ('每 6 小时', 6),
    ('每 12 小时', 12),
    ('每天', 24),
    ('每周', 168),
  ];

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    if (data?.text == null || data!.text!.trim().isEmpty) {
      showSkySnackBar(context, '剪贴板里没有可粘贴的链接');
      return;
    }
    setState(() => _urlController.text = data.text!.trim());
  }

  Future<void> _submit() async {
    final String raw = _urlController.text.trim();
    if (raw.isEmpty) {
      showSkySnackBar(context, '请先粘贴订阅链接');
      return;
    }
    if (_format == core.ImportFormatChoice.custom && _template == null) {
      showSkySnackBar(context, '先新建或选择一个自定义模板');
      return;
    }
    setState(() => _busy = true);
    final bool done = await widget.onImport(
      _nameController.text.trim(),
      raw,
      updateIntervalHours: _autoUpdate ? _intervalHours : 0,
      fetchViaProxy: _fetchViaProxy,
      format: _format,
      customTemplate: _template,
    );
    if (!mounted) return;
    if (done) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
    }
  }

  Widget _switchRow({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: AppText.of(
                    context,
                  ).body().copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  subtitle,
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
                ),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '订阅链接',
      subtitle: '粘贴机场/节点订阅 URL',
      children: <Widget>[
        _sheetField(
          context,
          controller: _nameController,
          label: '名称（可选）',
          hint: '例如：主力订阅',
          icon: Icons.label_outline,
        ),
        _sheetField(
          context,
          controller: _urlController,
          label: '订阅链接',
          hint: 'https://example.net/sub?token=...',
          icon: Icons.link,
          keyboardType: TextInputType.url,
          suffixIcon: IconButton(
            tooltip: '粘贴',
            icon: const Icon(Icons.content_paste_outlined, size: 18),
            onPressed: _paste,
          ),
        ),
        _ImportFormatPicker(
          format: _format,
          onFormatChanged: (core.ImportFormatChoice f) =>
              setState(() => _format = f),
          templates: widget.templates,
          template: _template,
          onTemplateChanged: (core.CustomImportTemplate? t) =>
              setState(() => _template = t),
          onSaveTemplate: widget.onSaveTemplate,
        ),
        _switchRow(
          title: '自动更新',
          subtitle: '按所选间隔自动拉取最新节点',
          value: _autoUpdate,
          onChanged: (bool v) => setState(() => _autoUpdate = v),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: DropdownButtonFormField<int>(
            initialValue: _intervalHours,
            isExpanded: true,
            itemHeight: null,
            decoration: skyInputDecoration(
              context,
              label: '更新间隔',
              icon: Icons.schedule_outlined,
            ),
            items: <DropdownMenuItem<int>>[
              for (final (String label, int hours) in _intervals)
                DropdownMenuItem<int>(value: hours, child: Text(label)),
            ],
            onChanged: _autoUpdate
                ? (int? v) => setState(() => _intervalHours = v ?? 24)
                : null,
          ),
        ),
        _switchRow(
          title: '通过代理拉取',
          subtitle: '经本地混合端口 127.0.0.1:${widget.mixedPort} 拉取，'
              '需先保持连接；之后更新也沿用此方式',
          value: _fetchViaProxy,
          onChanged: (bool v) => setState(() => _fetchViaProxy = v),
        ),
        const SizedBox(height: AppSpacing.md),
        _GradientButton(
          label: _busy ? '导入中…' : '导入',
          onTap: _busy ? null : _submit,
        ),
      ],
    );
  }
}

/// Sheet 2: the subscription also carries strategy data — import
/// nodes only (recommended, gradient) or nodes plus
/// strategy/template (solid), stacked over the import sheet.
/// Also reused by the card menu to change a subscription's
/// remembered update scope ([isUpdate]).
class _ImportScopeSheet extends StatelessWidget {
  const _ImportScopeSheet({required this.isUpdate, required this.isTemplate});

  final bool isUpdate;

  /// Template-style subscription: second option imports the routing
  /// template instead of strategy groups.
  final bool isTemplate;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.cardPadding,
          AppSpacing.s10,
          AppSpacing.cardPadding,
          AppSpacing.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const _SheetHandle(),
            const SizedBox(height: AppSpacing.lg),
            Text(
              isUpdate ? '更新方式' : '检测到策略信息',
              style: AppText.of(context)
                  .pageTitle()
                  .copyWith(fontSize: AppType.metricLarge),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              isUpdate
                  ? '更新这份订阅时要同步的范围。选择会被记住，'
                      '之后更新不再询问，可随时在这里改。'
                  : isTemplate
                      ? '该订阅除了节点信息外，还包含路由模板等路由信息'
                      : '该订阅除了节点信息外，还包含策略组、规则等路由信息',
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(fontSize: AppType.bodyCompact),
            ),
            const SizedBox(height: AppSpacing.xl),
            _GradientButton(
              label: '导入节点（推荐）',
              onTap: () => Navigator.of(context).pop(ImportScope.nodesOnly),
            ),
            const SizedBox(height: AppSpacing.md),
            _SolidButton(
              label: '导入节点和出口池',
              onTap: () => Navigator.of(context).pop(ImportScope.nodesAndPools),
            ),
            const SizedBox(height: AppSpacing.md),
            _SolidButton(
              label: isTemplate ? '导入节点和路由模板' : '导入节点和策略',
              onTap: () => Navigator.of(context).pop(
                isTemplate
                    ? ImportScope.nodesAndTemplate
                    : ImportScope.nodesAndStrategy,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  '取消',
                  style: AppText.of(
                    context,
                  ).body(context.palette.textSecondary),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 协议地址导入 sheet, prefilled from the clipboard.
class _ProtocolImportSheet extends StatefulWidget {
  const _ProtocolImportSheet({
    required this.initialText,
    required this.onImport,
    required this.templates,
    required this.onSaveTemplate,
  });

  final String initialText;
  final Future<bool> Function(
    String raw, {
    required core.ImportFormatChoice format,
    core.CustomImportTemplate? customTemplate,
  }) onImport;
  final List<core.CustomImportTemplate> templates;
  final ValueChanged<core.CustomImportTemplate> onSaveTemplate;

  @override
  State<_ProtocolImportSheet> createState() => _ProtocolImportSheetState();
}

class _ProtocolImportSheetState extends State<_ProtocolImportSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  bool _busy = false;
  core.ImportFormatChoice _format = core.ImportFormatChoice.auto;
  core.CustomImportTemplate? _template;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final String raw = _controller.text.trim();
    if (raw.isEmpty) {
      showSkySnackBar(context, '请先粘贴协议地址');
      return;
    }
    if (_format == core.ImportFormatChoice.custom && _template == null) {
      showSkySnackBar(context, '先新建或选择一个自定义模板');
      return;
    }
    setState(() => _busy = true);
    final bool done = await widget.onImport(
      raw,
      format: _format,
      customTemplate: _template,
    );
    if (!mounted) return;
    if (done) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '协议地址导入',
      subtitle: widget.initialText.trim().isEmpty
          ? '粘贴一条分享链接会先打开自建节点表单核对，确认后再保存；'
              '多条可一行一条批量导入'
          : '剪贴板内容已自动填入；一条分享链接会先进自建节点表单核对，'
              '多条批量导入',
      children: <Widget>[
        _sheetField(
          context,
          controller: _controller,
          label: '协议地址',
          hint: 'ss:// / vmess:// / vless:// ...',
          icon: Icons.content_paste_outlined,
        ),
        _ImportFormatPicker(
          format: _format,
          onFormatChanged: (core.ImportFormatChoice f) =>
              setState(() => _format = f),
          templates: widget.templates,
          template: _template,
          onTemplateChanged: (core.CustomImportTemplate? t) =>
              setState(() => _template = t),
          onSaveTemplate: widget.onSaveTemplate,
        ),
        _GradientButton(
          label: _busy ? '导入中…' : '导入',
          onTap: _busy ? null : _submit,
        ),
      ],
    );
  }
}

/// 本地文件导入：系统文件选择器（SAF）选文件读取后走共享导入
/// 流程；手动路径作为兜底。失败必须在抽屉内可见提示——此前
/// 手填路径在分区存储下读不到共享目录且提示被抽屉遮住，
/// 表现为点「读取并导入」无反应。
class _LocalFileImportSheet extends StatefulWidget {
  const _LocalFileImportSheet({
    required this.onImport,
    required this.templates,
    required this.onSaveTemplate,
  });

  final Future<bool> Function(
    String raw, {
    required core.ImportFormatChoice format,
    core.CustomImportTemplate? customTemplate,
  }) onImport;
  final List<core.CustomImportTemplate> templates;
  final ValueChanged<core.CustomImportTemplate> onSaveTemplate;

  @override
  State<_LocalFileImportSheet> createState() => _LocalFileImportSheetState();
}

class _LocalFileImportSheetState extends State<_LocalFileImportSheet> {
  final TextEditingController _pathController = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _pickedName;
  core.ImportFormatChoice _format = core.ImportFormatChoice.auto;
  core.CustomImportTemplate? _template;

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final picked = await KernelChannel.pickTextFile();
      if (!mounted) return;
      if (picked == null) {
        setState(() => _busy = false);
        return;
      }
      setState(() => _pickedName = picked.name);
      await _importContent(picked.content);
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '读取文件失败：${e.message ?? e.code}。'
            '可换个文件重试，或改用「粘贴配置」。';
      });
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '当前平台不支持文件选择，请填写路径或改用「粘贴配置」。';
      });
    }
  }

  Future<void> _submitPath() async {
    final String path = _pathController.text.trim();
    if (path.isEmpty) {
      setState(() => _error = '请先选择文件，或填写文件路径');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final String content;
    try {
      content = await File(path).readAsString();
    } on FileSystemException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '读取失败：${e.message}。共享目录文件请用上方'
            '「选择文件」，或改用「粘贴配置」。';
      });
      return;
    }
    if (!mounted) return;
    await _importContent(content);
  }

  Future<void> _importContent(String content) async {
    if (content.trim().isEmpty) {
      setState(() {
        _busy = false;
        _error = '文件内容为空';
      });
      return;
    }
    if (_format == core.ImportFormatChoice.custom && _template == null) {
      setState(() {
        _busy = false;
        _error = '先新建或选择一个自定义模板';
      });
      return;
    }
    final bool done = await widget.onImport(
      content,
      format: _format,
      customTemplate: _template,
    );
    if (!mounted) return;
    if (done) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = '导入未完成：内容未能识别为订阅或配置，'
            '确认文件格式后重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '本地文件',
      subtitle: '选择订阅或配置文件，格式默认自动识别，识别错误可强制指定。',
      children: <Widget>[
        _ImportFormatPicker(
          format: _format,
          onFormatChanged: (core.ImportFormatChoice f) =>
              setState(() => _format = f),
          templates: widget.templates,
          template: _template,
          onTemplateChanged: (core.CustomImportTemplate? t) =>
              setState(() => _template = t),
          onSaveTemplate: widget.onSaveTemplate,
        ),
        _GradientButton(
          label: _busy
              ? '导入中…'
              : (_pickedName == null ? '选择文件' : '已选：$_pickedName'),
          onTap: _busy ? null : _pickFile,
        ),
        const SizedBox(height: AppSpacing.md),
        _sheetField(
          context,
          controller: _pathController,
          label: '或填写文件路径',
          hint: '/storage/emulated/0/Download/sub.yaml',
          icon: Icons.folder_open_outlined,
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!,
              style: AppText.of(context).bodySmall(context.palette.danger)),
        ],
        const SizedBox(height: AppSpacing.md),
        _GradientButton(
          label: _busy ? '导入中…' : '读取并导入',
          onTap: _busy ? null : _submitPath,
        ),
      ],
    );
  }
}

/// 粘贴配置： multi-line paste of a full config payload
/// (YAML / JSON / base64), prefilled from the clipboard.
class _PasteConfigSheet extends StatefulWidget {
  const _PasteConfigSheet({
    required this.initialText,
    required this.onImport,
    required this.templates,
    required this.onSaveTemplate,
  });

  final String initialText;
  final Future<bool> Function(
    String raw, {
    required core.ImportFormatChoice format,
    core.CustomImportTemplate? customTemplate,
  }) onImport;
  final List<core.CustomImportTemplate> templates;
  final ValueChanged<core.CustomImportTemplate> onSaveTemplate;

  @override
  State<_PasteConfigSheet> createState() => _PasteConfigSheetState();
}

class _PasteConfigSheetState extends State<_PasteConfigSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  bool _busy = false;
  core.ImportFormatChoice _format = core.ImportFormatChoice.auto;
  core.CustomImportTemplate? _template;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final String raw = _controller.text.trim();
    if (raw.isEmpty) {
      showSkySnackBar(context, '请先粘贴配置内容');
      return;
    }
    if (_format == core.ImportFormatChoice.custom && _template == null) {
      showSkySnackBar(context, '先新建或选择一个自定义模板');
      return;
    }
    setState(() => _busy = true);
    final bool done = await widget.onImport(
      raw,
      format: _format,
      customTemplate: _template,
    );
    if (!mounted) return;
    if (done) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '粘贴配置',
      subtitle: widget.initialText.trim().isEmpty
          ? '粘贴完整的订阅或配置内容，格式会自动识别'
          : '剪贴板内容已自动填入，确认后导入',
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: TextField(
            controller: _controller,
            minLines: 6,
            maxLines: 12,
            style: AppText.of(context).mono(size: 12),
            decoration: skyInputDecoration(
              context,
              label: '配置内容',
              hint: 'proxies: … / { … } / base64 …',
              icon: Icons.content_paste_outlined,
            ),
          ),
        ),
        _ImportFormatPicker(
          format: _format,
          onFormatChanged: (core.ImportFormatChoice f) =>
              setState(() => _format = f),
          templates: widget.templates,
          template: _template,
          onTemplateChanged: (core.CustomImportTemplate? t) =>
              setState(() => _template = t),
          onSaveTemplate: widget.onSaveTemplate,
        ),
        _GradientButton(
          label: _busy ? '导入中…' : '导入',
          onTap: _busy ? null : _submit,
        ),
      ],
    );
  }
}

/// Generic single-field edit sheet (rename, edit URL).
class _TextEditSheet extends StatefulWidget {
  const _TextEditSheet({
    required this.title,
    required this.subtitle,
    required this.label,
    required this.initial,
    this.keyboardType,
  });

  final String title;
  final String subtitle;
  final String label;
  final String initial;
  final TextInputType? keyboardType;

  @override
  State<_TextEditSheet> createState() => _TextEditSheetState();
}

class _TextEditSheetState extends State<_TextEditSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String value = _controller.text.trim();
    if (value.isEmpty) {
      showSkySnackBar(context, '内容不能为空');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: widget.title,
      subtitle: widget.subtitle,
      children: <Widget>[
        _sheetField(
          context,
          controller: _controller,
          label: widget.label,
          keyboardType: widget.keyboardType,
        ),
        _GradientButton(label: '保存', onTap: _submit),
      ],
    );
  }
}

/// Label for an auto-update interval in hours (<= 0 = 关闭）.
String autoUpdateIntervalLabel(int hours) => switch (hours) {
      <= 0 => '关闭',
      1 => '每小时',
      24 => '每天',
      168 => '每周',
      _ => '每 $hours 小时',
    };

/// Auto-update cadence picker. Works in hours end to end: the
/// current interval is always one of the options (even a
/// non-preset provider/import value like 12 or 72), so opening
/// the sheet and saving without touching anything preserves it
/// instead of silently turning auto-update off.
class _AutoUpdateSheet extends StatefulWidget {
  const _AutoUpdateSheet({required this.intervalHours});

  final int intervalHours;

  @override
  State<_AutoUpdateSheet> createState() => _AutoUpdateSheetState();
}

class _AutoUpdateSheetState extends State<_AutoUpdateSheet> {
  late int _selected = widget.intervalHours < 0 ? 0 : widget.intervalHours;

  @override
  Widget build(BuildContext context) {
    final List<int> options = <int>{
      0,
      1,
      6,
      12,
      24,
      168,
      if (widget.intervalHours > 0) widget.intervalHours,
    }.toList()
      ..sort();
    return _SheetScaffold(
      title: '自动更新',
      subtitle: '按间隔自动拉取订阅，沿用上次的导入方式，不再弹窗询问。',
      children: <Widget>[
        ChoiceChips(
          options: <String>[
            for (final int hours in options) autoUpdateIntervalLabel(hours),
          ],
          selected: autoUpdateIntervalLabel(_selected),
          onSelected: (String value) => setState(() => _selected =
              options.firstWhere(
                  (int hours) => autoUpdateIntervalLabel(hours) == value,
                  orElse: () => _selected)),
        ),
        const SizedBox(height: AppSpacing.lg),
        _GradientButton(
          label: '保存',
          onTap: () => Navigator.of(context).pop(_selected),
        ),
      ],
    );
  }
}

/// Cross search over subscriptions, groups and nodes.
class _SearchSheet extends StatefulWidget {
  const _SearchSheet({
    required this.sources,
    required this.groups,
    required this.nodes,
    this.currentNodeId,
    this.onNodeDetail,
  });

  final String? currentNodeId;
  final List<SubscriptionSource> sources;
  final List<ExitGroup> groups;
  final List<ExitNode> nodes;

  /// Long-press detail in search results: detail without locating /
  /// selecting (tapping the row still locates the node).
  final ValueChanged<ExitNode>? onNodeDetail;

  @override
  State<_SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<_SearchSheet> {
  String _query = '';

  bool _matches(String text) =>
      _query.isEmpty || text.toLowerCase().contains(_query.toLowerCase());

  @override
  Widget build(BuildContext context) {
    final List<SubscriptionSource> sources = widget.sources
        .where(
          (SubscriptionSource s) => _matches(s.name) || _matches(s.host),
        )
        .toList();
    final List<ExitGroup> groups = widget.groups
        .where((ExitGroup g) => _matches(g.name) || _matches(g.purpose))
        .toList();
    final List<ExitNode> nodes = widget.nodes
        .where(
          (ExitNode n) =>
              _matches(n.name) ||
              _matches(n.regionName) ||
              _matches(n.protocol) ||
              _matches(n.sourceName),
        )
        .take(30)
        .toList();
    final bool empty = sources.isEmpty && groups.isEmpty && nodes.isEmpty;
    final double bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.72,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.cardPadding,
              AppSpacing.s10,
              AppSpacing.cardPadding,
              AppSpacing.xl,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const _SheetHandle(),
                const SizedBox(height: AppSpacing.lg),
                TextField(
                  autofocus: true,
                  onChanged: (String value) =>
                      setState(() => _query = value.trim()),
                  style: AppText.of(context).body(),
                  decoration: skyInputDecoration(
                    context,
                    label: '搜索',
                    hint: '节点、出口或订阅名称',
                    icon: Icons.search,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Flexible(
                  child: empty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.xl,
                          ),
                          child: Center(
                            child: Text(
                              '没有找到匹配的结果',
                              style: AppText.of(context).bodySmall(),
                            ),
                          ),
                        )
                      : ListView(
                          shrinkWrap: true,
                          children: <Widget>[
                            if (sources.isNotEmpty) ...<Widget>[
                              _sectionLabel(context, '订阅'),
                              for (final SubscriptionSource s in sources)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.cloud_outlined,
                                    size: 18,
                                  ),
                                  title: Text(s.name),
                                  subtitle: Text(
                                    '${s.host} · ${s.nodeCount} 个节点',
                                  ),
                                  onTap: () => Navigator.of(context).pop(
                                    <String, String>{
                                      'type': 'source',
                                      'id': s.id,
                                    },
                                  ),
                                ),
                            ],
                            if (groups.isNotEmpty) ...<Widget>[
                              _sectionLabel(context, '出口'),
                              for (final ExitGroup g in groups)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.folder_outlined,
                                    size: 18,
                                  ),
                                  title: Text(g.name),
                                  subtitle: Text('${g.purpose} · ${g.mode}'),
                                  onTap: () => Navigator.of(context).pop(
                                    <String, String>{
                                      'type': 'group',
                                      'id': g.id,
                                    },
                                  ),
                                ),
                            ],
                            if (nodes.isNotEmpty) ...<Widget>[
                              _sectionLabel(context, '节点'),
                              // Same rich node row template as the
                              // proxy pool; tap locates the node.
                              for (final ExitNode n in nodes)
                                Padding(
                                  padding: const EdgeInsets.only(
                                      bottom: AppSpacing.sm),
                                  child: NodePickerRow(
                                    node: n,
                                    selected: n.id == widget.currentNodeId,
                                    extraDetail:
                                        '${n.regionName} · ${n.sourceName}',
                                    onDetailTap: widget.onNodeDetail == null
                                        ? null
                                        : () => widget.onNodeDetail!(n),
                                    onTap: () => Navigator.of(context).pop(
                                      <String, String>{
                                        'type': 'node',
                                        'id': n.id,
                                      },
                                    ),
                                  ),
                                ),
                            ],
                          ],
                        ),
                ),
                Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      '取消',
                      style: AppText.of(
                        context,
                      ).body(context.palette.textSecondary),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label) {
    return Padding(
      padding:
          const EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.xxs),
      child: Text(
        label,
        style: AppText.of(
          context,
        ).caption().copyWith(
            fontSize: AppType.bodyCompact, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// 端点网络 sheet: WireGuard endpoint form. Tailscale is
/// deliberately absent: the bundled libbox build has no Tailscale
/// endpoint component, and the sheet says so instead of offering
/// an entry that creates a dead node.
class _EndpointSheet extends StatefulWidget {
  const _EndpointSheet();

  @override
  State<_EndpointSheet> createState() => _EndpointSheetState();
}

class _EndpointSheetState extends State<_EndpointSheet> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _endpoint = TextEditingController();
  final TextEditingController _publicKey = TextEditingController();
  final TextEditingController _privateKey = TextEditingController();
  final TextEditingController _allowedIps = TextEditingController(
    text: '0.0.0.0/0, ::/0',
  );

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _publicKey.dispose();
    _privateKey.dispose();
    _allowedIps.dispose();
    super.dispose();
  }

  void _submit() {
    if (_endpoint.text.trim().isEmpty ||
        _publicKey.text.trim().isEmpty ||
        _privateKey.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写对端地址与密钥');
      return;
    }
    Navigator.of(context).pop(<String, String>{
      'type': 'WireGuard',
      'name': _name.text.trim(),
      'endpoint': _endpoint.text.trim(),
      'publicKey': _publicKey.text.trim(),
      'privateKey': _privateKey.text.trim(),
      'allowedIps': _allowedIps.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '端点网络',
      subtitle: '添加 WireGuard 端点作为出口。'
          'Tailscale 端点当前内核构建未包含该组件，暂不支持添加；'
          '已有的 Tailscale 节点会被明确标为不支持并排除出出口池。',
      children: <Widget>[
        _sheetField(
          context,
          controller: _name,
          label: '名称（可选）',
          hint: '例如：家里 NAS',
          icon: Icons.label_outline,
        ),
        _sheetField(
          context,
          controller: _endpoint,
          label: '对端地址',
          hint: 'host.example.net:51820',
          icon: Icons.dns_outlined,
        ),
        _sheetField(
          context,
          controller: _publicKey,
          label: '对端公钥',
          icon: Icons.key_outlined,
        ),
        _sheetField(
          context,
          controller: _privateKey,
          label: '本机私钥',
          icon: Icons.lock_outline,
          obscure: true,
        ),
        _sheetField(
          context,
          controller: _allowedIps,
          label: '允许的 IP 段',
          icon: Icons.alt_route_outlined,
        ),
        _GradientButton(label: '添加端点', onTap: _submit),
      ],
    );
  }
}

/// 局域网共享 sheet: enable switch, port and the mandatory
/// auth credentials (prefilled from settings; there is no
/// unauthenticated LAN mode to switch to).
class _LanShareSheet extends StatefulWidget {
  const _LanShareSheet({
    required this.initialEnabled,
    required this.initialPort,
    required this.initialUsername,
    required this.initialPassword,
  });

  final bool initialEnabled;
  final String initialPort;
  final String initialUsername;
  final String initialPassword;

  @override
  State<_LanShareSheet> createState() => _LanShareSheetState();
}

class _LanShareSheetState extends State<_LanShareSheet> {
  late bool _enabled = widget.initialEnabled;
  late final TextEditingController _port = TextEditingController(
    text: widget.initialPort,
  );
  late final TextEditingController _username =
      TextEditingController(text: widget.initialUsername);
  late final TextEditingController _password =
      TextEditingController(text: widget.initialPassword);

  @override
  void dispose() {
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_enabled && _port.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写共享端口');
      return;
    }
    if (_enabled && (_username.text.trim().isEmpty || _password.text.isEmpty)) {
      showSkySnackBar(context, '局域网共享强制鉴权，请填写用户名与密码');
      return;
    }
    Navigator.of(context).pop(<String, Object>{
      'enabled': _enabled,
      'port': _port.text.trim().isEmpty ? '7890' : _port.text.trim(),
      'auth': true,
      'username': _username.text.trim(),
      'password': _password.text,
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '局域网共享',
      subtitle: '让同一局域网内的其他设备经本机代理上网，保存后热重载连接',
      children: <Widget>[
        SwitchRow(
          title: '开启局域网共享',
          subtitle: '监听局域网地址，其他设备凭用户名密码连接本机代理端口',
          icon: Icons.wifi_outlined,
          value: _enabled,
          onChanged: (bool value) => setState(() => _enabled = value),
        ),
        if (_enabled) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _sheetField(
            context,
            controller: _port,
            label: '共享端口',
            hint: '7890',
            icon: Icons.numbers_outlined,
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: AppSpacing.md),
          _sheetField(
            context,
            controller: _username,
            label: '用户名（强制鉴权）',
            icon: Icons.person_outline,
          ),
          _sheetField(
            context,
            controller: _password,
            label: '密码（强制鉴权）',
            icon: Icons.lock_outline,
            obscure: true,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        _GradientButton(label: '保存', onTap: _submit),
      ],
    );
  }
}
