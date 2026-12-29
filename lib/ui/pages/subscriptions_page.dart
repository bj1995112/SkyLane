import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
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
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/pool_editor_sheet.dart';
import '../widgets/qr_share.dart';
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

/// 代理 — large title with speed-test / search actions and a black
/// circular add button, segmented 订阅·N / 分组·N / 全部·N capsule,
/// subscription cards, purpose groups and the flat node list.
/// Adding goes through a drawer: six dashed cards in a 2x3 grid
/// （链接 / 扫码 / 协议地址 / 网页代理 / 端点 / 局域网）, with 本地文件 /
/// 粘贴配置 kept as secondary entries at the drawer bottom.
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

  /// Per-pool member search text in the expanded pool card.
  final Map<String, String> _poolQuery = <String, String>{};
  final TextEditingController _queryController = TextEditingController();

  String _segment = '订阅';
  String _selectedNodeId = '';
  String _query = '';
  String _sortMode = '延迟评分';

  /// 全部 segment filter capsule: 全部 / 可用 / 收藏.
  String _nodeFilter = '全部';

  /// Node-list paging: subscriptions can carry thousands of
  /// nodes; rendering every row at once janks the tab. Lists
  /// render one page and grow by a page per 显示更多 tap.
  static const int _nodePageSize = 60;
  int _allNodesCap = _nodePageSize;
  final Map<String, int> _groupCaps = <String, int>{};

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

  bool get _lanShareEnabled => widget.controller.settings.lanShareEnabled;
  String get _lanPort => '${widget.controller.settings.lanPort}';
  bool get _lanAuthEnabled => widget.controller.settings.lanAuthEnabled;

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

  /// Group cards expanded inline (pool id / 'ungrouped').
  final Set<String> _expandedGroups = <String>{};
  final Set<String> _updatingIds = <String>{};

  @override
  void initState() {
    super.initState();
    _selectedNodeId = widget.controller.settings.selectedNodeId ?? '';
    _syncFromController();
    widget.controller.addListener(_onControllerChanged);
    widget.engine?.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.engine?.removeListener(_onControllerChanged);
    _queryController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(_syncFromController);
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
            n,
            sourceName: sub.name,
            latency: c.latencyOf(n.id),
          ),
      for (final core.ProxyNode n in c.manualNodes)
        exitNodeOf(
          n,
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
            exitNodeOf(n, sourceName: sub.name, latency: c.latencyOf(n.id)),
      if (c.manualEnabled)
        for (final core.ProxyNode n in c.manualNodes)
          exitNodeOf(n, sourceName: '手动添加', latency: c.latencyOf(n.id)),
    ].where((ExitNode n) => n.isProxy).toList();
    final core.RoutingProfile? profile =
        widget.engine?.profile ?? c.state.activeProfile;
    if (profile != null && profile.pools.isNotEmpty) {
      _groups = <ExitGroup>[
        for (final core.ExitPool pool in profile.pools)
          () {
            // Same membership rules as the compiler / strategy page.
            final List<String> candidateIds = widget.engine != null
                ? widget.engine!
                    .poolMembers(pool)
                    .map((core.ProxyNode n) => n.id)
                    .where((id) => _nodes.any((n) => n.id == id))
                    .toList()
                : (pool.includeAll
                    ? _nodes
                        .where((n) => n.isSelectableExit)
                        .map((n) => n.id)
                        .toList()
                    : pool.nodeIds
                        .where((id) =>
                            _nodes.any((n) => n.id == id && n.isSelectableExit))
                        .toList());
            final String? stored = pool.selectedNodeId ??
                profile.policies
                    .where((pol) => pol.poolId == pool.id)
                    .firstOrNull
                    ?.selectedNodeId ??
                c.state.groupSelections[pool.id];
            final List<String> allIds = widget.engine != null
                ? widget.engine!
                    .poolCandidates(pool)
                    .map((core.ProxyNode n) => n.id)
                    .where((id) => _nodes.any((n) => n.id == id))
                    .toList()
                : candidateIds;
            final List<core.FlowPolicy> bound =
                profile.policies.where((pol) => pol.poolId == pool.id).toList();
            return ExitGroup(
              id: pool.id,
              name: pool.name,
              purpose: '策略出口池',
              mode: _modeLabelOf(pool.selectorType),
              candidateIds: candidateIds,
              selectedExitId: candidateIds.contains(stored)
                  ? stored!
                  : (candidateIds.isEmpty ? '' : candidateIds.first),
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
                : e.value.first.id,
            ruleCount: 0,
            description: '${e.value.length} 个节点',
            regionCode: e.key,
          ),
      ];
    }
    // Default exit is the first real node; a stale selection
    // pointing at an info pseudo-node （剩余流量/到期…) or at a
    // just-disabled subscription is corrected to a visible node.
    final bool selectionUsable = _visibleNodeList
        .any((n) => n.id == _selectedNodeId && n.isSelectableExit);
    if (!selectionUsable) {
      final List<ExitNode> usable =
          _visibleNodeList.where((n) => n.isSelectableExit).toList();
      _selectedNodeId = usable.isEmpty ? '' : usable.first.id;
    }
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

  int _healthyCount(ExitGroup group) {
    return group.candidateIds
        .map(_nodeById)
        .where((ExitNode n) => n.latencyMs > 0 && n.score >= 70)
        .length;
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
      );
      if (!mounted) return;
      showSkySnackBar(
        context,
        '「${source.name}」已更新：${report.previousNodeCount} → '
        '${report.nodeCount} 个节点（旧节点已清除，订阅解析 '
        '${report.parsedNodeCount} 个，全部保留不去重'
        '${report.staleReferencesCleaned > 0 ? '，清理失效引用 ${report.staleReferencesCleaned} 个' : ''}'
        '${report.skippedCount > 0 ? '，跳过 ${report.skippedCount} 个不支持/损坏条目' : ''}）'
        '${_scopeToastSuffix(scope, containsStrategy: report.containsStrategy)}',
      );
      _showWarnings(report.warnings);
    } catch (e) {
      if (mounted) showSkySnackBar(context, e.toString());
    } finally {
      if (mounted) setState(() => _updatingIds.remove(source.id));
    }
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
  }) async {
    if (_speedTesting) return;
    final List<core.ProxyNode> coreNodes = <core.ProxyNode>[
      for (final ExitNode n
          in targets.where((ExitNode n) => n.isSelectableExit))
        if (_coreNodeById(n.id) != null) _coreNodeById(n.id)!,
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
    // Connected: through-proxy urltest delays from the kernel
    // (also covers UDP protocols TCP probing cannot measure).
    // The sweep covers every pool member; we report the subset
    // the user asked for.
    // Disabled sources are not in any pool, so urltest cannot see
    // them; their manual 测速 falls back to TCP probing.
    final bool viaUrltest = !forceTcp && (widget.engine?.connected ?? false);
    final Map<String, ProbeResult> results;
    if (viaUrltest) {
      final Map<String, int?> delays = await widget.engine!.urlTestAll();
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
        '$scopeLabel测速完成：${results.length} 个节点均未连通'
        '${unsupported > 0 ? '（$unsupported 个 UDP 协议不支持 TCP 测速）' : ''}',
      );
    } else {
      showSkySnackBar(
        context,
        '$scopeLabel测速完成：${ok.length}/${results.length} 连通，最快 '
        '${_nodeById(ok.first.key).name} · ${ok.first.value.latencyMs} ms'
        '${failed > 0 ? '，$failed 个未连通' : ''}'
        '${unsupported > 0 ? '，$unsupported 个 UDP 不支持' : ''}'
        '${unmeasured > 0 ? '，$unmeasured 个不在自动池未测' : ''}'
        '${viaUrltest ? '（经代理 urltest 延迟）' : '（TCP 建连延迟）'}',
      );
    }
  }

  Future<void> _speedTestAll() => _speedTestNodes(_usableNodes, scopeLabel: '');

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

  /// Add drawer: six dashed cards (2 columns x 3 rows: 链接 / 扫码 /
  /// 协议地址 / 网页代理 / 端点 / 局域网）, same in the empty and
  /// populated states; 本地文件 / 粘贴配置 stay reachable as secondary
  /// entries at the bottom so no import path is lost.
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
      case 'manual':
        await _startManualProxy();
      case 'endpoint':
        await _startEndpoint();
      case 'lan':
        await _startLanShare();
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
  /// with a toast, never the choice sheet.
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
                  core.CustomImportTemplate? customTemplate}) =>
              _importFromRaw(
            raw,
            sheetContext: sheetContext,
            forceNodesOnly: true,
            format: format,
            customTemplate: customTemplate,
          ),
        );
      },
    );
  }

  Future<void> _startManualProxy() async {
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return const _ManualProxySheet();
      },
    );
    if (result == null || !mounted) return;
    final int? port = int.tryParse(result['port'] ?? '');
    if (port == null || port <= 0 || port > 65535) {
      showSkySnackBar(context, '端口无效');
      return;
    }
    widget.controller.addManualNode(
      manualProxyNode(
        name: result['name'] ?? '',
        protocol: core.ProxyProtocol.fromWire(result['protocol']),
        server: result['server'] ?? '',
        port: port,
        username: result['username'],
        password: result['password'],
      ),
    );
    showSkySnackBar(context, '已添加手动节点，可在「全部」中查看');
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
    if (result['type'] == 'Tailscale') {
      widget.controller.addManualNode(
        tailscaleNode(
          name: result['name'] ?? '',
          authKey: result['authKey'] ?? '',
          hostname: result['hostname'],
        ),
      );
    } else {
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
    }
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
          initialAuthEnabled: _lanAuthEnabled,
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
        final String? picked = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          builder: (BuildContext sheetContext) {
            return _AutoUpdateSheet(selected: source.autoUpdateLabel);
          },
        );
        if (picked == null || !mounted) return;
        widget.controller.setUpdateIntervalHours(
            source.id,
            switch (picked) {
              '每小时' => 1,
              '每 6 小时' => 6,
              '每天' => 24,
              _ => 0,
            });
        showSkySnackBar(context, picked == '关闭' ? '已关闭自动更新' : '自动更新：$picked');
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
                    foregroundColor: AppColors.danger,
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

  bool _wouldCycle(String nodeId, String detourId) {
    String? cursor = detourId;
    final Set<String> seen = <String>{};
    while (cursor != null && seen.add(cursor)) {
      if (cursor == nodeId) return true;
      cursor = _detourByNodeId[cursor];
    }
    return false;
  }

  Future<void> _nodeMenu(ExitNode node) async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final String? detourId = _detourByNodeId[node.id];
        return _SheetScaffold(
          title: node.name,
          subtitle: '${node.regionName} · ${node.protocol} · '
              '${node.sourceName}'
              '${detourId == null ? '' : ' · 经 ${_nodeById(detourId).name} 中转'}',
          cancelLabel: '关闭',
          children: <Widget>[
            if (!node.isUnsupported) ...<Widget>[
              _menuTile(
                sheetContext,
                Icons.alt_route_outlined,
                detourId == null ? '设置上游（链式）' : '更换上游',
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
            _menuTile(sheetContext, Icons.ios_share_outlined, '分享节点', 'share'),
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
      case 'detour':
        await _pickDetour(node);
      case 'share':
        final core.ProxyNode? coreNode = _coreNodeById(node.id);
        if (coreNode == null) {
          showSkySnackBar(context, '节点数据不存在，无法生成分享链接');
          return;
        }
        await showQrShareSheet(
          context,
          title: '分享节点',
          subtitle: node.name,
          data: shareLinkOf(coreNode),
          copyLabel: '复制节点链接',
          copiedMessage: '节点分享链接已复制（含凭据，勿公开传播）',
          warning: '对方扫码或在任意客户端粘贴链接即可导入此节点。'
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
        final String? detour = _detourByNodeId[node.id];
        widget.controller.removeManualNode(node.id);
        widget.controller.setNodeDetour(node.id, null);
        widget.engine?.notifyExternalConfigChange();
        _showActionSnackBar(
          '已删除 ${node.name}',
          actionLabel: '撤销',
          onAction: () {
            widget.controller.restoreManualNodes(snapshot);
            if (detour != null) {
              widget.controller.setNodeDetour(node.id, detour);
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
  }) {
    final Color color = danger ? AppColors.danger : context.palette.textPrimary;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 18, color: color),
      title: Text(label, style: AppText.of(context).body(color)),
      onTap: () => Navigator.of(sheetContext).pop(value),
    );
  }

  /// Chain proxy picker: choose a front (detour) node, or direct.
  /// Candidates that would form a cycle are disabled.
  Future<void> _pickDetour(ExitNode node) async {
    final List<ExitNode> candidates =
        _usableNodes.where((ExitNode n) => n.id != node.id).toList();
    final String? picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _SheetScaffold(
          title: '设置上游',
          subtitle: '流量先经前置节点再到「${node.name}」；'
              '成环的组合不可选，失效时自动降级为直连。',
          children: <Widget>[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.arrow_forward_outlined,
                size: 18,
                color: context.palette.textSecondary,
              ),
              title: Text('直连（不经前置）', style: AppText.of(context).body()),
              trailing: _detourByNodeId[node.id] == null
                  ? Icon(
                      Icons.check,
                      size: 18,
                      color: context.palette.primarySolid,
                    )
                  : null,
              onTap: () => Navigator.of(sheetContext).pop(''),
            ),
            for (final ExitNode candidate in candidates)
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: !_wouldCycle(node.id, candidate.id),
                leading: RegionBadge(code: candidate.regionCode, size: 32),
                title: Text(candidate.name, style: AppText.of(context).body()),
                subtitle: Text(
                  _wouldCycle(node.id, candidate.id)
                      ? '会形成环路，不可选'
                      : '${candidate.regionName} · ${candidate.protocol}',
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
                ),
                trailing: _detourByNodeId[node.id] == candidate.id
                    ? Icon(
                        Icons.check,
                        size: 18,
                        color: context.palette.primarySolid,
                      )
                    : Text(
                        candidate.latencyLabel,
                        style: AppText.of(context).mono(
                          size: 12,
                          color: AppColors.latencyColor(candidate.latencyMs),
                        ),
                      ),
                onTap: () => Navigator.of(sheetContext).pop(candidate.id),
              ),
          ],
        );
      },
    );
    if (picked == null || !mounted) return;
    widget.controller.setNodeDetour(node.id, picked.isEmpty ? null : picked);
    widget.engine?.notifyExternalConfigChange();
    setState(() {});
    showSkySnackBar(
      context,
      picked.isEmpty
          ? '${node.name} 已改为直连（已保存，连接时生效）'
          : '${node.name} 将经 ${_nodeById(picked).name} 中转'
              '（已保存，连接时生效）',
    );
  }

  void _selectNode(ExitNode node) {
    if (node.isInfo) {
      showSkySnackBar(context, '这是订阅信息节点（${node.name}），不能设为出口');
      return;
    }
    if (node.isUnsupported) {
      showSkySnackBar(context, '「${node.name}」是 xhttp 传输，当前内核不支持，已排除出出口池');
      return;
    }
    setState(() => _selectedNodeId = node.id);
    widget.controller.setSelectedNodeId(node.id);
    showSkySnackBar(context, '已选中 ${node.name}（${node.sourceName}）');
  }

  // ------------------------------------------------------------------
  // Group detail / search
  // ------------------------------------------------------------------

  static String _modeLabelOf(core.SelectorType type) => switch (type) {
        core.SelectorType.auto => '自动最优',
        core.SelectorType.smart => '智能选择',
        core.SelectorType.manual => '手动选择',
        core.SelectorType.failover => '故障转移',
        core.SelectorType.loadBalance => '负载均衡',
      };

  static core.SelectorType _selectorOfMode(String mode) => switch (mode) {
        '手动选择' => core.SelectorType.manual,
        '故障转移' => core.SelectorType.failover,
        '负载均衡' => core.SelectorType.loadBalance,
        '智能选择' => core.SelectorType.smart,
        _ => core.SelectorType.auto,
      };

  bool _isPoolGroup(String groupId) =>
      widget.engine?.profile.poolById(groupId) != null;

  /// Pool groups write through to the engine (one truth with the
  /// strategy page + compiled config); the legacy groupSelections
  /// map is kept in sync for the network page. Region groups only
  /// use the legacy map.
  void _writeGroupSelection(String groupId, String mode, String selectedId) {
    if (_isPoolGroup(groupId)) {
      widget.engine!.setPoolSelector(
        groupId,
        selectorType: _selectorOfMode(mode),
        selectedNodeId: selectedId.isEmpty ? null : selectedId,
      );
    }
    if (selectedId.isNotEmpty) {
      widget.controller.setGroupSelection(groupId, selectedId);
    }
  }

  /// Short segment labels, unified with the home page's
  /// 自动 / 智能 / 手动 control.
  static const List<String> _modeSegments = <String>['自动', '智能', '手动'];

  static String _segmentOfMode(String mode) => switch (mode) {
        '自动最优' => '自动',
        '智能选择' => '智能',
        '手动选择' => '手动',
        // 故障转移 / 负载均衡 select no segment; the note under
        // the control names the real mode instead.
        _ => '',
      };

  static String _modeOfSegment(String segment) => switch (segment) {
        '智能' => '智能选择',
        '手动' => '手动选择',
        _ => '自动最优',
      };

  /// Mode a manual pin returns to: the last non-manual mode
  /// remembered for this pool, else 自动.
  String _restoreModeOf(ExitGroup group) {
    final String? wire = widget.controller.poolLastAutoSelector(group.id);
    if (wire == null) return '自动最优';
    return _modeLabelOf(core.SelectorType.fromWire(wire));
  }

  String _restoreLabelOf(ExitGroup group) =>
      '恢复${_segmentOfMode(_restoreModeOf(group)).isEmpty ? _restoreModeOf(group) : _segmentOfMode(_restoreModeOf(group))}';

  void _rememberLastAuto(ExitGroup group) {
    if (group.mode == '手动选择') return;
    widget.controller
        .setPoolLastAutoSelector(group.id, _selectorOfMode(group.mode).name);
  }

  /// Three-segment switch （自动 / 智能 / 手动）, same behaviour
  /// as home: manual pins the currently shown node, auto/smart
  /// hot-reload and trigger a urltest sweep while connected.
  void _switchPoolSegment(ExitGroup group, String segment) {
    final String mode = _modeOfSegment(segment);
    if (group.mode == mode) return;
    if (mode == '手动选择' &&
        (group.candidateIds.isEmpty || group.selectedExitId.isEmpty)) {
      showSkySnackBar(context, '该出口池暂无可用节点，无法切换手动');
      return;
    }
    setState(() => _applyGroupMode(group, mode));
    final bool connected = widget.engine?.connected ?? false;
    showSkySnackBar(
      context,
      switch (mode) {
        '手动选择' =>
          '「${group.name}」已切换为手动 · 固定 ${_nodeById(group.selectedExitId).name}'
              '${connected ? '，配置热重载中' : '，下次连接生效'}',
        '智能选择' =>
          '「${group.name}」已切换为智能选择${connected ? '，配置热重载并测速中' : '，下次连接生效'}',
        _ => '「${group.name}」已恢复自动选择${connected ? '，配置热重载并测速中' : '，下次连接生效'}',
      },
    );
  }

  void _restorePoolAuto(ExitGroup group) {
    final String mode = _restoreModeOf(group);
    setState(() => _applyGroupMode(group, mode));
    final bool connected = widget.engine?.connected ?? false;
    showSkySnackBar(
      context,
      '「${group.name}」已${_restoreLabelOf(group)}'
      '${connected ? '，配置热重载并测速中' : '，下次连接生效'}',
    );
  }

  /// Member list for display: favorites pinned to the top layer,
  /// then the pool's persisted sort mode （名称 / 地区 / 延迟）;
  /// excluded members sink below usable ones. Shared by the
  /// expanded card and the detail drawer so both stay in sync.
  List<ExitNode> _sortedMembers(
    ExitGroup group,
    List<String> ids, {
    String query = '',
  }) {
    final String sortMode = widget.controller.poolSortMode(group.id);
    final String q = query.trim().toLowerCase();
    List<ExitNode> members = ids.map(_nodeById).toList();
    if (q.isNotEmpty) {
      members = members
          .where(
            (ExitNode n) =>
                n.name.toLowerCase().contains(q) ||
                n.regionName.contains(q) ||
                n.protocol.toLowerCase().contains(q) ||
                n.sourceName.contains(q),
          )
          .toList();
    }
    int byMode(ExitNode a, ExitNode b) => switch (sortMode) {
          '名称' => a.name.compareTo(b.name),
          '地区' =>
            '${a.regionName}${a.name}'.compareTo('${b.regionName}${b.name}'),
          _ => (a.latencyMs <= 0 ? 1 << 30 : a.latencyMs)
              .compareTo(b.latencyMs <= 0 ? 1 << 30 : b.latencyMs),
        };
    // Favorite pinning layer: 全局+本池 > 全局 > 仅本池 > 普通.
    int favRank(ExitNode n) =>
        switch (widget.controller.favoriteScopeOf(group.id, n.id)) {
          FavoriteScope.both => 0,
          FavoriteScope.global => 1,
          FavoriteScope.poolOnly => 2,
          FavoriteScope.none => 3,
        };
    members.sort((ExitNode a, ExitNode b) {
      final bool aExcluded = group.excludedIds.contains(a.id);
      final bool bExcluded = group.excludedIds.contains(b.id);
      if (aExcluded != bExcluded) return aExcluded ? 1 : -1;
      final int rank = favRank(a).compareTo(favRank(b));
      if (rank != 0) return rank;
      final int c = byMode(a, b);
      return c != 0 ? c : a.name.compareTo(b.name);
    });
    return members;
  }

  void _applyGroupMode(ExitGroup group, String mode) {
    // Pinning manually remembers the mode to restore to.
    if (mode == '手动选择') _rememberLastAuto(group);
    String selectedId = group.selectedExitId;
    final List<ExitNode> candidates =
        group.candidateIds.map(_nodeById).toList();
    if (mode == '自动最优' || mode == '智能选择' || mode == '负载均衡') {
      candidates.sort((ExitNode a, ExitNode b) => b.score.compareTo(a.score));
      if (candidates.isNotEmpty) selectedId = candidates.first.id;
    } else if (mode == '故障转移') {
      for (final ExitNode candidate in candidates) {
        if (candidate.latencyMs > 0 && candidate.score >= 70) {
          selectedId = candidate.id;
          break;
        }
      }
    }
    final int i = _groups.indexWhere((ExitGroup g) => g.id == group.id);
    if (i >= 0) {
      _groups[i] = group.copyWith(mode: mode, selectedExitId: selectedId);
    }
    _writeGroupSelection(group.id, mode, selectedId);
    // Auto/smart (and the urltest-approximated failover/balance)
    // re-pick immediately while connected instead of waiting for
    // the next urltest interval.
    if (mode != '手动选择' && (widget.engine?.connected ?? false)) {
      unawaited(widget.engine!.urlTestAll());
    }
  }

  /// Note under the three-segment control naming the real mode:
  /// 故障转移 / 负载均衡 have no segment and are urltest
  /// approximations in sing-box; 智能 is urltest with a shorter
  /// interval and wider tolerance.
  String _modeNoteOf(ExitGroup group) {
    final bool connected = widget.engine?.connected ?? false;
    return switch (group.mode) {
      '故障转移' => '当前为故障转移模式（策略页/下方高级选项设置）：内核无原生'
          '故障转移出站，以短间隔 urltest、容差 0 近似；点上方任意模式切换'
          '${connected ? '，连接中将热重载' : ''}',
      '负载均衡' => '当前为负载均衡模式（策略页/下方高级选项设置）：内核无原生'
          '负载均衡出站，以 urltest 最低延迟近似；点上方任意模式切换'
          '${connected ? '，连接中将热重载' : ''}',
      '智能选择' => '智能：urltest 测速间隔减半、容差至少 100ms，'
          '不频繁切换${connected ? '；连接中切换将热重载并测速' : ''}',
      '手动选择' => '手动：固定使用所选节点，可点「${_restoreLabelOf(group)}」'
          '回到之前的自动模式',
      _ => '自动：内核 urltest 选延迟最低的节点'
          '${connected ? '；连接中切换将热重载并测速' : ''}',
    };
  }

  /// 自动 / 智能 / 手动 segmented control (same look as home),
  /// mode note, and a 恢复原模式 shortcut while manual.
  Widget _poolModeControl(ExitGroup group, {VoidCallback? onChanged}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SegmentedCapsule(
          options: _modeSegments,
          selected: _segmentOfMode(group.mode),
          onSelected: (String segment) {
            _switchPoolSegment(group, segment);
            onChanged?.call();
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(_modeNoteOf(group), style: AppText.of(context).caption()),
        if (group.mode == '手动选择') ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _capsuleAction(
            Icons.autorenew_outlined,
            _restoreLabelOf(group),
            () {
              _restorePoolAuto(group);
              onChanged?.call();
            },
          ),
        ],
      ],
    );
  }

  Future<void> _openGroupDetail(String groupId) async {
    String memberQuery = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            final ExitGroup group = _groups.firstWhere(
              (ExitGroup g) => g.id == groupId,
            );
            final bool isPool = _isPoolGroup(groupId);
            final List<String> allIds = group.allCandidateIds.isEmpty
                ? group.candidateIds
                : group.allCandidateIds;
            // Favorites pinned, then the pool's persisted sort —
            // identical to the expanded card.
            final List<ExitNode> members =
                _sortedMembers(group, allIds, query: memberQuery);
            final String q = memberQuery.trim().toLowerCase();
            return _SheetScaffold(
              title: group.name,
              // Headline count matches the expanded member list
              // below (allCandidateIds, excluded included); the
              // usable count is called out separately when it
              // differs, instead of the two silently disagreeing.
              subtitle: '${group.purpose} · ${group.description}'
                  ' · ${allIds.length} 个节点'
                  '${group.candidateIds.length == allIds.length ? '' : ' · ${group.candidateIds.length} 个可用'}'
                  '${group.excludedIds.isEmpty ? '' : ' · 已排除 ${group.excludedIds.length} 个'}',
              cancelLabel: '关闭',
              children: <Widget>[
                Text('选择器', style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.sm),
                _poolModeControl(
                  group,
                  onChanged: () => sheetSetState(() {}),
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: <Widget>[
                    Text('高级：', style: AppText.of(context).caption()),
                    ChoiceChips(
                      options: const <String>['故障转移', '负载均衡'],
                      selected: group.mode,
                      onSelected: (String mode) {
                        setState(() => _applyGroupMode(group, mode));
                        sheetSetState(() {});
                        showSkySnackBar(
                          context,
                          '「${group.name}」已切换为$mode'
                          '（内核以 urltest 近似）',
                        );
                      },
                    ),
                  ],
                ),
                if (isPool && group.policiesEnabled != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text('启用引用策略', style: AppText.of(context).body()),
                            Text(
                              '关闭后引用本组的 ${group.ruleCount} 条策略'
                              '不参与匹配（出口池保留）',
                              style: AppText.of(
                                context,
                              )
                                  .bodySmall()
                                  .copyWith(fontSize: AppType.bodyCompact),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: group.policiesEnabled!,
                        onChanged: (bool v) {
                          widget.engine!.setPoolPoliciesEnabled(groupId, v);
                          sheetSetState(() {});
                        },
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '组内节点 · 健康 ${_healthyCount(group)}'
                        '/${group.candidateIds.length}',
                        style: AppText.of(context).caption(),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _speedTesting
                          ? null
                          : () async {
                              await _speedTestNodes(
                                group.candidateIds.map(_nodeById).toList(),
                                scopeLabel: '本组',
                              );
                              sheetSetState(() {});
                            },
                      icon: const Icon(Icons.bolt_outlined, size: 16),
                      label: Text(
                        _speedTesting ? '测速中 $_speedDone/$_speedTotal' : '测速本组',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  onChanged: (String v) => sheetSetState(() => memberQuery = v),
                  style: AppText.of(context).body(),
                  decoration: skyInputDecoration(
                    context,
                    label: '搜索组内节点',
                    hint: '名称、地区或协议',
                    icon: Icons.search,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                ChoiceChips(
                  options: const <String>['延迟', '名称', '地区'],
                  selected: widget.controller.poolSortMode(group.id),
                  onSelected: (String v) {
                    // Persisted per pool; the expanded card reads
                    // the same value, so neither bounces back.
                    widget.controller.setPoolSortMode(group.id, v);
                    sheetSetState(() {});
                  },
                ),
                const SizedBox(height: AppSpacing.sm),
                if (members.isEmpty)
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.xl),
                    child: Center(
                      child: Text(
                        q.isEmpty ? '组内暂无节点' : '没有匹配的节点',
                        style: AppText.of(context).caption(),
                      ),
                    ),
                  ),
                for (int i = 0; i < members.length; i++) ...<Widget>[
                  _groupMemberRow(
                    group,
                    members[i],
                    isPool: isPool,
                    onChanged: () => sheetSetState(() {}),
                  ),
                  if (i != members.length - 1)
                    const SizedBox(height: AppSpacing.sm),
                ],
              ],
            );
          },
        );
      },
    );
  }

  static String _favoriteScopeLabel(FavoriteScope scope) => switch (scope) {
        FavoriteScope.global => '全局收藏',
        FavoriteScope.poolOnly => '本池收藏',
        FavoriteScope.both => '全局+本池收藏',
        FavoriteScope.none => '',
      };

  /// Favorite scope picker for a pool member: 全局收藏 applies to
  /// every pool + the 全部收藏 filter; 仅本池收藏 pins only here.
  /// Both can be on at once; tapping a row toggles that scope.
  Future<void> _showFavoriteScopeMenu(
    ExitGroup group,
    ExitNode node, {
    required VoidCallback onChanged,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            final bool global = _isFavorite(node.id);
            final bool poolOnly =
                widget.controller.isPoolFavoriteNode(group.id, node.id);
            Widget scopeTile({
              required IconData icon,
              required Color color,
              required String title,
              required String subtitle,
              required bool value,
              required VoidCallback onTap,
            }) {
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(icon, size: 20, color: color),
                title: Text(title, style: AppText.of(context).body()),
                subtitle: Text(
                  subtitle,
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
                ),
                trailing: Icon(
                  value ? Icons.check_circle : Icons.circle_outlined,
                  size: 20,
                  color: value ? color : context.palette.textMuted,
                ),
                onTap: () {
                  onTap();
                  sheetSetState(() {});
                  onChanged();
                },
              );
            }

            return _SheetScaffold(
              title: '收藏作用域',
              subtitle: '${node.name} · 当前：'
                  '${_favoriteScopeLabel(widget.controller.favoriteScopeOf(group.id, node.id)).isEmpty ? '未收藏' : _favoriteScopeLabel(widget.controller.favoriteScopeOf(group.id, node.id))}',
              cancelLabel: '完成',
              children: <Widget>[
                scopeTile(
                  icon: Icons.star,
                  color: AppColors.warning,
                  title: '全局收藏（应用到全部）',
                  subtitle: '金色星标：每个池都置顶，并出现在「全部 → 全局收藏」',
                  value: global,
                  onTap: () {
                    widget.controller.toggleFavoriteNode(node.id);
                    showSkySnackBar(
                      context,
                      _isFavorite(node.id)
                          ? '${node.name} 已全局收藏，全部池置顶'
                          : '${node.name} 已取消全局收藏',
                    );
                  },
                ),
                scopeTile(
                  icon: Icons.star,
                  color: AppColors.accentViolet,
                  title: '仅本池收藏（${group.name}）',
                  subtitle: '紫色星标：只在本池置顶，不影响其他池与全部页',
                  value: poolOnly,
                  onTap: () {
                    widget.controller.togglePoolFavoriteNode(group.id, node.id);
                    showSkySnackBar(
                      context,
                      widget.controller.isPoolFavoriteNode(group.id, node.id)
                          ? '${node.name} 已收藏到本池并置顶'
                          : '${node.name} 已取消本池收藏',
                    );
                  },
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// One member row in the group detail: tap selects (manual),
  /// trailing button excludes/restores the node in the pool.
  Widget _groupMemberRow(
    ExitGroup group,
    ExitNode node, {
    required bool isPool,
    required VoidCallback onChanged,
  }) {
    final bool excluded = group.excludedIds.contains(node.id);
    return Opacity(
      opacity: excluded ? 0.45 : 1,
      child: Row(
        children: <Widget>[
          Expanded(
            child: _nodeRow(
              node,
              selected: !excluded && node.id == group.selectedExitId,
              favoriteScope:
                  widget.controller.favoriteScopeOf(group.id, node.id),
              onFavoriteTap: () => _showFavoriteScopeMenu(
                group,
                node,
                onChanged: onChanged,
              ),
              onTap: excluded
                  ? () => showSkySnackBar(context, '该节点已排除，先恢复再选择')
                  : () {
                      final bool wasAuto = group.mode != '手动选择';
                      if (wasAuto) _rememberLastAuto(group);
                      setState(() {
                        final int gi = _groups.indexWhere(
                          (ExitGroup g) => g.id == group.id,
                        );
                        _groups[gi] = group.copyWith(
                          mode: '手动选择',
                          selectedExitId: node.id,
                        );
                      });
                      _writeGroupSelection(group.id, '手动选择', node.id);
                      onChanged();
                      if (wasAuto) {
                        _showActionSnackBar(
                          '已手动指定 ${node.name}，自动选择暂停',
                          actionLabel: _restoreLabelOf(group),
                          onAction: () {
                            final ExitGroup current = _groups.firstWhere(
                              (ExitGroup g) => g.id == group.id,
                              orElse: () => group,
                            );
                            _restorePoolAuto(current);
                            onChanged();
                          },
                        );
                      }
                    },
            ),
          ),
          if (isPool)
            IconButton(
              tooltip: excluded ? '恢复到本组' : '从本组排除',
              icon: Icon(
                excluded
                    ? Icons.add_circle_outline
                    : Icons.remove_circle_outline,
                size: 20,
              ),
              onPressed: () {
                widget.engine!.setPoolNodeExcluded(
                  group.id,
                  node.id,
                  !excluded,
                );
                onChanged();
                showSkySnackBar(
                  context,
                  excluded
                      ? '${node.name} 已恢复到本组'
                      : '${node.name} 已从本组排除（策略页同步）',
                );
              },
            ),
        ],
      ),
    );
  }

  /// Header search: across subscriptions, groups and nodes.
  Future<void> _openSearch() async {
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _SearchSheet(
          sources: _sources,
          groups: _groups,
          nodes: _usableNodes,
        );
      },
    );
    if (result == null || !mounted) return;
    switch (result['type']) {
      case 'node':
        setState(() {
          _segment = '全部';
          _selectedNodeId = result['id']!;
          _query = '';
          _queryController.clear();
        });
        showSkySnackBar(context, '已选中 ${_nodeById(result['id']!).name}');
      case 'group':
        setState(() => _segment = '分组');
        await _openGroupDetail(result['id']!);
      case 'source':
        setState(() => _segment = '订阅');
    }
  }

  // ------------------------------------------------------------------
  // Layout
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListView(
      // pageBottom clears the floating nav; add the bottom safe
      // inset (the nav sits above it) so the last card is never
      // hidden under the bar on gesture-bar devices.
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        _header(context),
        if (_importFraction != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              Expanded(
                child: LinearProgressIndicator(
                  value: _importFraction,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Flexible(
                child: Text(
                  _importStage,
                  style: AppText.of(context).caption(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.s18),
        SegmentedCapsule(
          options: <String>[
            '订阅 · ${_sources.length}',
            '分组 · ${_groups.length}',
            '全部 · ${_visibleNodes.length}',
          ],
          selected: _segmentLabel(),
          onSelected: (String value) {
            setState(() => _segment = value.split(' ·').first);
          },
        ),
        const SizedBox(height: AppSpacing.md),
        if (_segment == '订阅') ..._subscriptionTab(context),
        if (_segment == '分组') ..._groupsTab(context),
        if (_segment == '全部') ..._allNodesTab(context),
      ],
    );
  }

  String _segmentLabel() {
    switch (_segment) {
      case '分组':
        return '分组 · ${_groups.length}';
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
          // Title shrinks to fit beside the three 44px actions
          // instead of wrapping/overflowing at 320px / 2x text.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              context.tr('代理'),
              maxLines: 1,
              softWrap: false,
              style: AppText.of(
                context,
              ).pageTitle().copyWith(fontSize: AppType.hero, height: 1.15),
            ),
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
          tooltip: context.tr('搜索节点、分组与订阅'),
          onTap: _openSearch,
          child: Icon(
            Icons.search,
            size: 21,
            color: context.palette.textPrimary,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Tooltip(
          message: context.tr('添加订阅'),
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

  Widget _card({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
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
      ),
      child: child,
    );
  }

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
                      child: const Text('清空',
                          style: TextStyle(color: AppColors.danger))),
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
            child: _sourceCard(context, sources[i]),
          ),
        );
      },
    );
  }

  Widget _sourceCard(BuildContext context, SubscriptionSource source) {
    final bool hasQuota = source.totalGb > 0;
    final bool updating = _updatingIds.contains(source.id);
    final ImportScope scope =
        _scopeBySourceId[source.id] ?? ImportScope.nodesOnly;
    return Opacity(
      opacity: source.enabled ? 1 : 0.55,
      child: _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // Two-line header: the name owns the first line (up to
            // two lines, only the status dot + menu beside it) and
            // every chip wraps on the line below, so two chips can
            // no longer squeeze the name down to a stub.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.s6),
                  child: StatusDot(
                    color:
                        source.healthy ? AppColors.success : AppColors.warning,
                    size: 8,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    source.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.of(context).sectionTitle().copyWith(
                          fontSize: AppType.subtitle,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  icon: Icon(
                    Icons.more_vert,
                    size: 20,
                    color: context.palette.textSecondary,
                  ),
                  onSelected: (String action) =>
                      _sourceMenuAction(source, action),
                  itemBuilder: (BuildContext context) =>
                      <PopupMenuEntry<String>>[
                    const PopupMenuItem<String>(
                      value: 'moveTop',
                      child: Text('置顶'),
                    ),
                    const PopupMenuItem<String>(
                      value: 'moveUp',
                      child: Text('上移'),
                    ),
                    const PopupMenuItem<String>(
                      value: 'moveDown',
                      child: Text('下移'),
                    ),
                    // 手动添加 has no URL / auto-update / share link;
                    // only show actions that really apply.
                    if (source.id != 'manual') ...<PopupMenuEntry<String>>[
                      const PopupMenuItem<String>(
                        value: 'rename',
                        child: Text('重命名'),
                      ),
                      const PopupMenuItem<String>(
                        value: 'editUrl',
                        child: Text('编辑订阅地址'),
                      ),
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
                      const PopupMenuItem<String>(
                        value: 'export',
                        child: Text('分享订阅'),
                      ),
                    ],
                    const PopupMenuItem<String>(
                      value: 'delete',
                      child: Text(
                        '删除',
                        style: TextStyle(color: AppColors.danger),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s6),
            Wrap(
              spacing: AppSpacing.s6,
              runSpacing: AppSpacing.s6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (!source.enabled)
                  const TagChip(label: '已停用', color: AppColors.neutral),
                if (source.containsStrategy)
                  const TagChip(label: '含策略', color: AppColors.accentViolet),
                if (source.id != 'manual' &&
                    widget.controller.metaOf(source.id).fetchViaProxy)
                  const TagChip(label: '代理拉取', color: AppColors.accent),
                TagChip(
                  label: source.formatLabel,
                  color: AppColors.accentBlue,
                ),
                _countCapsule(source.nodeCount),
              ],
            ),
            if (source.host.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.s6),
              // Host gets its own line: a long host can no longer
              // eat the format / node-count chips beside it.
              Text(
                source.host,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontSize: AppType.bodyCompact),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            if (hasQuota)
              Row(
                children: <Widget>[
                  Expanded(
                    child: SkyProgressBar(
                      fraction: source.usageFraction,
                      color: source.usageFraction > 0.85
                          ? AppColors.warning
                          : AppColors.accent,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Text(
                    '${source.usedGb.toStringAsFixed(1)} / '
                    '${source.totalGb.toStringAsFixed(0)} GB',
                    style: AppText.of(
                      context,
                    ).mono(size: 12, color: context.palette.textSecondary),
                  ),
                ],
              )
            else
              Text(
                '无流量配额信息',
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontSize: AppType.bodyCompact),
              ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '上次更新 ${source.updatedLabel}'
              '${source.expiresLabel.isEmpty ? '' : ' · ${source.expiresLabel}'}',
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(fontSize: AppType.bodyCompact),
            ),
            const SizedBox(height: AppSpacing.sm),
            // Wrap, not Row: at 320px / large text the switch,
            // label and two actions overflow a single row.
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.sm,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Switch(
                      value: source.enabled,
                      onChanged: (bool value) =>
                          _setSourceEnabled(source, value),
                    ),
                    Text(
                      context.tr(source.enabled ? '已启用' : '已停用'),
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: AppType.bodyCompact),
                    ),
                  ],
                ),
                // Manual speed test / update stay available while
                // disabled; only auto / 全部更新 skip it.
                TextButton.icon(
                  onPressed: _speedTesting
                      ? null
                      : () => _speedTestNodes(
                            _sourceNodes(source),
                            scopeLabel: '「${source.name}」',
                            forceTcp: !source.enabled,
                          ),
                  icon: const Icon(Icons.bolt_outlined, size: 16),
                  label: const Text('测速'),
                ),
                if (source.id != 'manual')
                  TextButton.icon(
                    onPressed: updating ? null : () => _updateSource(source),
                    icon: updating
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 16),
                    label: Text(updating ? '更新中…' : '更新'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // --- 分组 segment ---------------------------------------------------

  List<ExitNode> get _ungroupedNodes {
    final Set<String> grouped = <String>{
      for (final ExitGroup g in _groups) ...g.allCandidateIds,
      for (final ExitGroup g in _groups) ...g.candidateIds,
    };
    return _usableNodes.where((ExitNode n) => !grouped.contains(n.id)).toList();
  }

  List<Widget> _groupsTab(BuildContext context) {
    if (_visibleNodes.isEmpty) {
      return <Widget>[
        _emptyState(
          icon: Icons.folder_off_outlined,
          title: '暂无分组',
          subtitle: '导入订阅后会按用途与地区生成出口分组，'
              '每组可单独选择出口节点。',
          actionLabel: '添加订阅',
          onAction: _openAddSheet,
        ),
      ];
    }
    final List<ExitNode> ungrouped = _ungroupedNodes;
    return <Widget>[
      Row(
        children: <Widget>[
          _capsuleAction(
            Icons.add_circle_outline,
            '新建出口池',
            () => _openPoolEditor(),
            expand: true,
          ),
          const SizedBox(width: AppSpacing.sm),
          _capsuleAction(
            Icons.alt_route_outlined,
            '新建代理链',
            () => _openChainEditor(),
            expand: true,
          ),
          const SizedBox(width: AppSpacing.sm),
          _capsuleAction(
            Icons.public_outlined,
            '按地区生成',
            _regenerateRegionPools,
            expand: true,
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.md),
      if (ungrouped.isNotEmpty) ...<Widget>[
        _ungroupedCard(ungrouped),
        const SizedBox(height: AppSpacing.cardGap),
      ],
      for (int i = 0; i < _groups.length; i++) ...<Widget>[
        _groupCard(_groups[i]),
        if (i != _groups.length - 1) const SizedBox(height: AppSpacing.cardGap),
      ],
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
          // Expanded capsules (3-across group actions) wrap the
          // label to two lines at 320px / 2x text instead of
          // FittedBox-shrinking it back to unreadable; the
          // intrinsic-width variant keeps scale-down so it can
          // never overflow its row.
          child: expand
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(icon, size: 16, color: context.palette.primarySolid),
                    const SizedBox(width: AppSpacing.s5),
                    Flexible(
                      child: Text(
                        context.tr(label),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: AppText.of(context)
                            .bodySmall(context.palette.textPrimary)
                            .copyWith(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ],
                )
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(icon, size: 16, color: context.palette.primarySolid),
                      const SizedBox(width: AppSpacing.s5),
                      Text(
                        context.tr(label),
                        maxLines: 1,
                        style: AppText.of(context)
                            .bodySmall(context.palette.textPrimary)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
    return expand ? Expanded(child: capsule) : capsule;
  }

  static String _modeBadgeOf(String mode) => switch (mode) {
        '手动选择' => 'Manual',
        '故障转移' => 'Failover',
        '负载均衡' => 'Balance',
        _ => 'Auto',
      };

  static Color _modeColorOf(String mode) => switch (mode) {
        '手动选择' => AppColors.neutral,
        '故障转移' => AppColors.warning,
        '负载均衡' => AppColors.accentViolet,
        _ => AppColors.accentBlue,
      };

  Widget _countCapsule(int count) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.s3),
      decoration: BoxDecoration(
        color: AppColors.success.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        context.pick('$count 节点', '$count nodes'),
        style: AppText.of(
          context,
        ).caption(AppColors.success).copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }

  Widget _ungroupedCard(List<ExitNode> nodes) {
    final bool expanded = _expandedGroups.contains('ungrouped');
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            onTap: () => setState(
              () => expanded
                  ? _expandedGroups.remove('ungrouped')
                  : _expandedGroups.add('ungrouped'),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: AppSpacing.iconTile,
                  height: AppSpacing.iconTile,
                  decoration: BoxDecoration(
                    color: context.palette.surfaceMuted,
                    borderRadius: BorderRadius.circular(AppRadius.iconTile),
                  ),
                  child: Icon(
                    Icons.folder_outlined,
                    size: 18,
                    color: context.palette.textSecondary,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '未分组',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(context).sectionTitle().copyWith(
                              fontSize: AppType.subtitle,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.s6),
                      Wrap(
                        spacing: AppSpacing.s6,
                        runSpacing: AppSpacing.s6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[_countCapsule(nodes.length)],
                      ),
                      const SizedBox(height: AppSpacing.s6),
                      Text(
                        '不在任何出口池中的节点',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(
                          context,
                        ).bodySmall().copyWith(fontSize: AppType.bodyCompact),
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
          if (expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            for (int i = 0;
                i <
                    (nodes.length < (_groupCaps['ungrouped'] ?? _nodePageSize)
                        ? nodes.length
                        : (_groupCaps['ungrouped'] ?? _nodePageSize));
                i++) ...<Widget>[
              _nodeRow(
                nodes[i],
                selected: nodes[i].id == _selectedNodeId,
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
              if (i != nodes.length - 1) const SizedBox(height: AppSpacing.sm),
            ],
            _showMoreRow(
              nodes.length < (_groupCaps['ungrouped'] ?? _nodePageSize)
                  ? nodes.length
                  : (_groupCaps['ungrouped'] ?? _nodePageSize),
              nodes.length,
              () => setState(() => _groupCaps['ungrouped'] =
                  (_groupCaps['ungrouped'] ?? _nodePageSize) + _nodePageSize),
            ),
          ],
        ],
      ),
    );
  }

  Widget _groupCard(ExitGroup group) {
    final bool expanded = _expandedGroups.contains(group.id);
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
        if (_nodes.any((ExitNode n) => n.id == id)) _nodeById(id).name,
    ];
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            onTap: () => setState(
              () => expanded
                  ? _expandedGroups.remove(group.id)
                  : _expandedGroups.add(group.id),
            ),
            // Two-line header: name alone on the first line (up to
            // two lines, emoji names included), badges / count /
            // latency wrapping on the line below; only the region
            // badge and the expand arrow sit beside the column.
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                RegionBadge(
                  code: group.regionCode.isEmpty
                      ? (selected?.regionCode ?? '')
                      : group.regionCode,
                  size: AppSpacing.iconTile,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        group.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(
                          context,
                        ).sectionTitle().copyWith(
                              fontSize: AppType.subtitle,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.s6),
                      Wrap(
                        spacing: AppSpacing.s6,
                        runSpacing: AppSpacing.s6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          TagChip(
                            label: group.isChain
                                ? 'Chain'
                                : _modeBadgeOf(group.mode),
                            color: group.isChain
                                ? AppColors.accentViolet
                                : _modeColorOf(group.mode),
                          ),
                          _countCapsule(memberIds.length),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s9,
                                vertical: AppSpacing.xs),
                            decoration: BoxDecoration(
                              color: context.palette.surfaceMuted,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(
                              selected?.latencyLabel ?? '无',
                              style: AppText.of(context).mono(
                                size: 11.5,
                                color:
                                    selected == null || selected.latencyMs <= 0
                                        ? context.palette.textMuted
                                        : AppColors.latencyColor(
                                            selected.latencyMs),
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (group.excludedIds.isNotEmpty)
                            TagChip(
                              label: '已排除 ${group.excludedIds.length}',
                              color: AppColors.warning,
                            ),
                          if (group.policiesEnabled == false)
                            const TagChip(
                              label: '已停用',
                              color: AppColors.neutral,
                            ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.s6),
                      Text(
                        group.isChain
                            ? '代理链 · ${chainNames.isEmpty ? '无' : chainNames.join(' → ')}'
                            : '${group.mode} · 当前 ${selected?.name ?? '无'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(
                          context,
                        ).bodySmall().copyWith(fontSize: AppType.bodyCompact),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  color: context.palette.textMuted,
                ),
              ],
            ),
          ),
          if (expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            if (!group.isChain) ...<Widget>[
              _poolModeControl(group),
              const SizedBox(height: AppSpacing.md),
            ],
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                _capsuleAction(
                  Icons.edit_outlined,
                  group.isChain ? '编辑代理链' : '编辑成员',
                  () => group.isChain
                      ? _openChainEditor(existing: group)
                      : _openPoolEditor(existing: group),
                ),
                _capsuleAction(
                  Icons.tune_outlined,
                  '更多',
                  () => _openGroupDetail(group.id),
                ),
                if (_isPoolGroup(group.id))
                  _capsuleAction(
                    Icons.delete_outline,
                    group.isChain ? '删除代理链' : '删除出口池',
                    () async {
                      final bool? yes = await showDialog<bool>(
                        context: context,
                        builder: (BuildContext c) => AlertDialog(
                          title: Text(
                              '删除${group.isChain ? '代理链' : '出口池'}「${group.name}」？'),
                          content: const Text('被流策略或全局兜底引用的池不能删除，需先改绑。'),
                          actions: <Widget>[
                            TextButton(
                                onPressed: () => Navigator.of(c).pop(false),
                                child: const Text('取消')),
                            TextButton(
                                onPressed: () => Navigator.of(c).pop(true),
                                child: const Text('删除',
                                    style: TextStyle(color: AppColors.danger))),
                          ],
                        ),
                      );
                      if (yes != true || !mounted) return;
                      final core.ExitPool? snapshot =
                          widget.engine!.profile.poolById(group.id);
                      final bool ok = widget.engine!.deletePool(group.id);
                      if (!ok || snapshot == null) {
                        showSkySnackBar(
                            context,
                            ok
                                ? '「${group.name}」已删除'
                                : '删除失败：仍被流策略或全局兜底引用，先到策略页改绑');
                      } else {
                        _showActionSnackBar(
                          '「${group.name}」已删除',
                          actionLabel: '撤销',
                          onAction: () => widget.engine!.upsertPool(snapshot),
                        );
                      }
                    },
                  ),
                if (_isPoolGroup(group.id) && group.policiesEnabled != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text('启用策略', style: AppText.of(context).caption()),
                      Switch(
                        value: group.policiesEnabled!,
                        onChanged: (bool v) =>
                            widget.engine!.setPoolPoliciesEnabled(
                          group.id,
                          v,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            if (memberIds.isEmpty)
              Text('组内暂无节点，点「编辑成员」添加。', style: AppText.of(context).caption())
            else ...<Widget>[
              TextField(
                onChanged: (String v) => setState(() {
                  _poolQuery[group.id] = v;
                  _groupCaps.remove(group.id);
                }),
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(
                  context,
                  label: context.tr('搜索组内节点'),
                  hint: context.tr('名称、地区、协议或订阅'),
                  icon: Icons.search,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: <Widget>[
                  ChoiceChips(
                    options: const <String>['延迟', '名称', '地区'],
                    selected: widget.controller.poolSortMode(group.id),
                    onSelected: (String v) {
                      widget.controller.setPoolSortMode(group.id, v);
                      setState(() {});
                    },
                  ),
                  const Spacer(),
                  Icon(
                    Icons.star_border_rounded,
                    size: 14,
                    color: context.palette.textSecondary,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    context.tr('收藏置顶'),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Builder(
                builder: (BuildContext context) {
                  final List<ExitNode> members = _sortedMembers(
                    group,
                    memberIds,
                    query: _poolQuery[group.id] ?? '',
                  );
                  if (members.isEmpty) {
                    return Text(
                      '没有匹配的节点',
                      style: AppText.of(context).caption(),
                    );
                  }
                  final int cap = _groupCaps[group.id] ?? _nodePageSize;
                  final int shown = members.length < cap ? members.length : cap;
                  return Column(
                    children: <Widget>[
                      for (int i = 0; i < shown; i++) ...<Widget>[
                        _groupMemberRow(
                          group,
                          members[i],
                          isPool: _isPoolGroup(group.id),
                          onChanged: () {},
                        ),
                        if (i != members.length - 1)
                          const SizedBox(height: AppSpacing.sm),
                      ],
                      _showMoreRow(shown, members.length, () {
                        setState(
                            () => _groupCaps[group.id] = cap + _nodePageSize);
                      }),
                    ],
                  );
                },
              ),
            ],
          ],
        ],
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
    final core.ExitPool? oldPool =
        existing == null ? null : widget.engine!.profile.poolById(existing.id);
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
          : _selectorOfMode(existing.mode),
      otherPoolNames: <String>[
        for (final core.ExitPool pool in widget.engine!.profile.pools)
          if (pool.id != oldPool?.id) pool.name,
      ],
    );
    if (result == null || !mounted) return;
    if (result.deleteRequested) {
      final bool ok = widget.engine!.deletePool(oldPool!.id);
      if (ok) {
        _showActionSnackBar(
          '「${oldPool.name}」已删除',
          actionLabel: '撤销',
          onAction: () => widget.engine!.upsertPool(oldPool),
        );
      } else {
        showSkySnackBar(
          context,
          '删除失败：仍被流策略或全局兜底引用，先到策略页改绑',
        );
      }
      return;
    }
    final core.ExitPool pool = result.pool!;
    widget.engine!.upsertPool(pool);
    final int members = widget.engine!.poolMembers(pool).length;
    showSkySnackBar(context, '出口池「${pool.name}」已保存（$members 个成员）');
  }

  Widget _pickRow(ExitNode node, bool picked, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: picked
            ? AppColors.accentViolet.withValues(alpha: 0.10)
            : context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s14, vertical: AppSpacing.s10),
            child: Row(
              children: <Widget>[
                RegionBadge(code: node.regionCode, size: AppSpacing.iconTile),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        node.name,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(
                          context,
                        ).body().copyWith(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        '${node.protocol} · ${node.regionName}',
                        style: AppText.of(
                          context,
                        ).bodySmall().copyWith(fontSize: AppType.bodyCompact),
                      ),
                    ],
                  ),
                ),
                if (picked)
                  const Icon(
                    Icons.check_circle,
                    size: 20,
                    color: AppColors.accentBlue,
                  ),
              ],
            ),
          ),
        ),
      ),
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
                            _nodeById(hops[i]).name,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.of(context).body(),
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
                Text('点选添加一跳', style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.sm),
                for (final ExitNode node in _usableNodes)
                  _pickRow(node, hops.contains(node.id), () {
                    sheetSetState(
                      () => hops.contains(node.id)
                          ? hops.remove(node.id)
                          : hops.add(node.id),
                    );
                  }),
                const SizedBox(height: AppSpacing.md),
                _GradientButton(
                  label: '保存代理链',
                  onTap: hops.length < 2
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
    widget.engine!.upsertPool(
      core.ExitPool(
        id: existing?.id ?? 'chain-${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        nodeIds: List<String>.of(hops),
        selectorType: core.SelectorType.manual,
        selectedNodeId: hops.last,
        chainNodeIds: List<String>.of(hops),
      ),
    );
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

  List<Widget> _allNodesTab(BuildContext context) {
    final List<ExitNode> nodes = _filteredNodes;
    return <Widget>[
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
      const SizedBox(height: AppSpacing.md),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // Filters wrap inside their Expanded slot at 320px /
          // 2x text instead of overflowing the row; the sort
          // capsule keeps its place on the right.
          Expanded(
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final String filter in const <String>['全部', '可用', '收藏'])
                  _FilterCapsule(
                    label: filter,
                    selected: _nodeFilter == filter,
                    onTap: () => setState(() {
                      _nodeFilter = filter;
                      _allNodesCap = _nodePageSize;
                    }),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          // Sort stays one compact capsule on the filter row
          // (speed test lives on the header bolt button).
          PopupMenuButton<String>(
            tooltip: context.tr('排序方式'),
            initialValue: _sortMode,
            onSelected: (String value) => setState(() {
              _sortMode = value;
              _allNodesCap = _nodePageSize;
            }),
            itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
              for (final String mode in const <String>['延迟评分', '延迟', '名称'])
                PopupMenuItem<String>(
                  value: mode,
                  child: Row(
                    children: <Widget>[
                      Expanded(child: Text(context.tr(mode))),
                      if (mode == _sortMode)
                        Icon(
                          Icons.check,
                          size: 17,
                          color: context.palette.primarySolid,
                        ),
                    ],
                  ),
                ),
            ],
            child: Container(
              // Bounded so the Flexible label can ellipsize and
              // the filter Wrap always keeps usable width.
              constraints: const BoxConstraints(minHeight: 44, maxWidth: 180),
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md, vertical: AppSpacing.sm),
              decoration: BoxDecoration(
                color: context.palette.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: context.palette.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.swap_vert,
                    size: 15,
                    color: context.palette.textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: Text(
                      context.tr(_sortMode),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.of(context)
                          .bodySmall(context.palette.textSecondary)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Icon(
                    Icons.expand_more,
                    size: 15,
                    color: context.palette.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.md),
      if (_visibleNodes.isEmpty)
        _emptyState(
          icon: Icons.travel_explore_outlined,
          title: '暂无节点',
          subtitle: '添加并启用订阅后，全部节点会列在这里。',
          actionLabel: '添加订阅',
          onAction: _openAddSheet,
        )
      else if (nodes.isEmpty && _query.trim().isNotEmpty)
        _emptyState(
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
        )
      else if (nodes.isEmpty && _nodeFilter == '收藏')
        _emptyState(
          icon: Icons.star_border,
          title: '还没有全局收藏',
          subtitle: '点节点左上角星标或长按选择「全局收藏」，会在全部池置顶并出现在这里；'
              '仅本池收藏只在对应池内置顶，不出现在这里。',
          actionLabel: '查看全部节点',
          onAction: () => setState(() {
            _nodeFilter = '全部';
            _allNodesCap = _nodePageSize;
          }),
        )
      else if (nodes.isEmpty && _nodeFilter == '可用')
        _emptyState(
          icon: Icons.bolt_outlined,
          title: '暂无可用节点',
          subtitle: '测速后有延迟数据的节点会出现在这里。',
          actionLabel: _speedTesting ? '测速中…' : '立即测速',
          onAction: _speedTesting ? null : _speedTestAll,
        )
      else ...<Widget>[
        for (int i = 0;
            i < (nodes.length < _allNodesCap ? nodes.length : _allNodesCap);
            i++) ...<Widget>[
          _nodeRow(
            nodes[i],
            selected: nodes[i].id == _selectedNodeId,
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
          if (i != nodes.length - 1) const SizedBox(height: AppSpacing.sm),
        ],
        _showMoreRow(
          nodes.length < _allNodesCap ? nodes.length : _allNodesCap,
          nodes.length,
          () => setState(() => _allNodesCap += _nodePageSize),
        ),
      ],
    ];
  }

  /// Flat node row (~64 high): flag badge, bold name, protocol
  /// full name in grey, mono latency capsule, light-violet when
  /// selected. Long-press opens upstream-chain / speed / share.
  Widget _nodeRow(
    ExitNode node, {
    required bool selected,
    required VoidCallback onTap,
    FavoriteScope? favoriteScope,
    VoidCallback? onFavoriteTap,
  }) {
    final String? detourId = _detourByNodeId[node.id];
    // Info pseudo-nodes are marked, dimmed and not selectable /
    // long-pressable (no speed test, share or detour for them).
    final Widget row = Semantics(
      button: node.isSelectableExit,
      selected: selected && node.isSelectableExit,
      child: Material(
        color: selected && node.isSelectableExit
            ? AppColors.accentViolet.withValues(alpha: 0.10)
            : context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: InkWell(
          onTap: node.isInfo
              ? () => showSkySnackBar(context, '这是订阅信息节点（${node.name}），不能设为出口')
              : node.isUnsupported
                  ? () => showSkySnackBar(
                      context, '「${node.name}」是 xhttp 传输，当前内核不支持，已排除出出口池')
                  : onTap,
          onLongPress: node.isInfo ? null : () => _nodeMenu(node),
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s14, vertical: AppSpacing.s10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              border: Border.all(
                color: selected
                    ? AppColors.accentViolet.withValues(alpha: 0.45)
                    : context.palette.border,
              ),
            ),
            child: Row(
              children: <Widget>[
                RegionBadge(code: node.regionCode, size: AppSpacing.iconTile),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      // Name owns its line (up to two lines); the
                      // info badge no longer squeezes it from the
                      // side, it wraps with the protocol line below.
                      Text(
                        node.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(context).body().copyWith(
                              fontSize: AppType.title,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Wrap(
                        spacing: AppSpacing.s6,
                        runSpacing: AppSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          // Scope label next to the protocol; the
                          // star itself sits at the card's top-left
                          // corner so it never squeezes the name.
                          if (!node.isInfo &&
                              favoriteScope != null &&
                              favoriteScope != FavoriteScope.none)
                            TagChip(
                              label: _favoriteScopeLabel(favoriteScope),
                              color: favoriteScope == FavoriteScope.poolOnly
                                  ? AppColors.accentViolet
                                  : AppColors.warning,
                            ),
                          if (node.isInfo || node.isUnsupported)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s6,
                                vertical: AppSpacing.s1,
                              ),
                              decoration: BoxDecoration(
                                color:
                                    AppColors.warning.withValues(alpha: 0.14),
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                                border: Border.all(
                                  color:
                                      AppColors.warning.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Text(
                                context.tr(node.isInfo ? '信息' : 'xhttp 不支持'),
                                style: TextStyle(
                                  color: AppColors.warning,
                                  fontSize: AppType.label,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          Text(
                            node.isInfo
                                ? context.tr('订阅信息 · 不是可用出口')
                                : node.isUnsupported
                                    ? context.tr('xhttp 传输 · 内核不支持 · 已排除出出口池')
                                    : '${node.protocol}'
                                        '${detourId == null ? '' : ' · 经 ${_nodeById(detourId).name} 中转'}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.of(
                              context,
                            )
                                .bodySmall()
                                .copyWith(fontSize: AppType.bodyCompact),
                          ),
                          // Latency capsule rides the protocol
                          // line so the ⋯ button on the right
                          // never squeezes the node name.
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s9,
                                vertical: AppSpacing.xs),
                            decoration: BoxDecoration(
                              color: context.palette.surfaceMuted,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(
                              node.isInfo
                                  ? context.tr('信息')
                                  : node.latencyLabel,
                              style: AppText.of(context).mono(
                                size: 11.5,
                                color: node.isInfo || node.latencyMs <= 0
                                    ? context.palette.textMuted
                                    : context.palette.textPrimary,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (!node.isInfo)
                  IconButton(
                    tooltip: context.tr('节点操作'),
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.more_vert,
                      size: 20,
                      color: context.palette.textMuted,
                    ),
                    onPressed: () => _nodeMenu(node),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (node.isInfo || node.isUnsupported) {
      return Opacity(opacity: 0.62, child: row);
    }
    if (favoriteScope == null) return row;
    // Star badge pinned to the card's top-left corner (overlay,
    // so it never squeezes the name): gold = 全局收藏， violet =
    // 仅本池收藏， gold with a violet dot = both, outline = none.
    final Color starColor = switch (favoriteScope) {
      FavoriteScope.poolOnly => AppColors.accentViolet,
      FavoriteScope.global || FavoriteScope.both => AppColors.warning,
      FavoriteScope.none => context.palette.textMuted,
    };
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        row,
        Positioned(
          // 44px hit area; the visible 24px badge stays pinned
          // to the card's top-left corner (centred in the target
          // offset so its corner position is unchanged).
          left: -16,
          top: -16,
          child: Tooltip(
            message: favoriteScope == FavoriteScope.none
                ? context.tr('收藏（选作用域）')
                : '${context.tr(_favoriteScopeLabel(favoriteScope))} · '
                    '${context.pick('点按改作用域', 'tap to change scope')}',
            child: Semantics(
              button: true,
              label: context.tr('收藏（选作用域）'),
              child: Material(
                color: AppColors.transparent,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onFavoriteTap,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Material(
                        color: context.palette.surface,
                        shape: CircleBorder(
                          side: BorderSide(color: context.palette.border),
                        ),
                        elevation: 1,
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Stack(
                            alignment: Alignment.center,
                            children: <Widget>[
                              Icon(
                                favoriteScope == FavoriteScope.none
                                    ? Icons.star_border
                                    : Icons.star,
                                size: 15,
                                color: starColor,
                              ),
                              if (favoriteScope == FavoriteScope.both)
                                Positioned(
                                  right: 2,
                                  bottom: 2,
                                  child: Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: AppColors.accentViolet,
                                      shape: BoxShape.circle,
                                    ),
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
            ),
          ),
        ),
      ],
    );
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
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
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

/// Filter capsule （全部 / 可用 / 收藏）: black when selected.
class _FilterCapsule extends StatelessWidget {
  const _FilterCapsule({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? context.palette.capsuleSelected
            : context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            // No alignment: inside the filter Wrap an aligned
            // Container stretches to the full row width and the
            // capsules stack as giant vertical pills.
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(
                color: selected
                    ? context.palette.capsuleSelected
                    : context.palette.border,
              ),
            ),
            child: Text(
              context.tr(label),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppText.of(context)
                  .bodySmall(
                    selected
                        ? context.palette.capsuleSelectedText
                        : context.palette.textSecondary,
                  )
                  .copyWith(fontWeight: FontWeight.w600),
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

/// Add drawer: six dashed cards in a 2-column x 3-row grid
/// （链接 / 扫码 / 协议地址 / 网页代理 / 端点 / 局域网）, shown the same
/// whether or not any subscription exists yet. 本地文件 / 粘贴配置 are
/// kept as secondary entries at the bottom. Pops with the chosen
/// action name.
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
        '网页代理',
        '手动填写节点信息',
        'manual',
        AppColors.accentMint,
      ),
      const _AddEntry(
        Icons.output_outlined,
        '端点网络',
        'WireGuard / Tailscale',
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
      title: '添加订阅',
      subtitle: '支持主流订阅格式，节点全部保留（不去重）；'
          '带策略的订阅导入前会询问范围。',
      children: <Widget>[
        for (int row = 0; row < 3; row++) ...<Widget>[
          Row(
            children: <Widget>[
              for (int col = 0; col < 2; col++) ...<Widget>[
                Expanded(child: _dashedCard(context, cards[row * 2 + col])),
                if (col == 0) const SizedBox(width: AppSpacing.md),
              ],
            ],
          ),
          if (row != 2) const SizedBox(height: AppSpacing.md),
        ],
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            for (int i = 0; i < secondary.length; i++) ...<Widget>[
              Expanded(child: _secondaryEntry(context, secondary[i])),
              if (i == 0) const SizedBox(width: AppSpacing.md),
            ],
          ],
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(
                    context,
                  ).body().copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  context.tr(entry.subtitle),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
            child: SizedBox(
              height: 54,
              child: Center(child: _buttonLabel(label)),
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
        child: SizedBox(height: 54, child: Center(child: _buttonLabel(label))),
      ),
    );
  }
}

Widget _buttonLabel(String label) {
  return Text(
    label,
    style: const TextStyle(
      color: AppColors.white,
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
            child: Row(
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
                style: AppText.of(context).bodySmall(AppColors.danger),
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
              Chip(
                label: Text(
                  '${regionNameOf(e.key)} ${e.value.length}',
                  style: const TextStyle(fontSize: AppType.labelLarge),
                ),
                visualDensity: VisualDensity.compact,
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
          ? '粘贴分享链接或协议地址内容，可一行一条批量导入'
          : '剪贴板内容已自动填入，确认后导入',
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
          Text(_error!, style: AppText.of(context).bodySmall(AppColors.danger)),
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

/// Auto-update cadence picker.
class _AutoUpdateSheet extends StatefulWidget {
  const _AutoUpdateSheet({required this.selected});

  final String selected;

  @override
  State<_AutoUpdateSheet> createState() => _AutoUpdateSheetState();
}

class _AutoUpdateSheetState extends State<_AutoUpdateSheet> {
  late String _selected = widget.selected;

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '自动更新',
      subtitle: '按间隔自动拉取订阅，沿用上次的导入方式，不再弹窗询问。',
      children: <Widget>[
        ChoiceChips(
          options: const <String>['关闭', '每小时', '每 6 小时', '每天'],
          selected: _selected,
          onSelected: (String value) => setState(() => _selected = value),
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
  });

  final List<SubscriptionSource> sources;
  final List<ExitGroup> groups;
  final List<ExitNode> nodes;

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
                    hint: '节点、分组或订阅名称',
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
                              _sectionLabel(context, '分组'),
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
                              for (final ExitNode n in nodes)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: RegionBadge(
                                    code: n.regionCode,
                                    size: 32,
                                  ),
                                  title: Text(n.name),
                                  subtitle: Text(
                                    '${n.regionName} · ${n.protocol} · '
                                    '${n.sourceName}',
                                  ),
                                  trailing: Text(
                                    n.latencyLabel,
                                    style: AppText.of(context).mono(
                                      size: 12,
                                      color: AppColors.latencyColor(
                                        n.latencyMs,
                                      ),
                                    ),
                                  ),
                                  onTap: () => Navigator.of(context).pop(
                                    <String, String>{
                                      'type': 'node',
                                      'id': n.id,
                                    },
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

/// 网页代理 sheet: manual socks/http node form.
class _ManualProxySheet extends StatefulWidget {
  const _ManualProxySheet();

  @override
  State<_ManualProxySheet> createState() => _ManualProxySheetState();
}

class _ManualProxySheetState extends State<_ManualProxySheet> {
  String _protocol = 'socks';
  final TextEditingController _name = TextEditingController();
  final TextEditingController _server = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '1080');
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _server.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_server.text.trim().isEmpty || _port.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写服务器地址与端口');
      return;
    }
    Navigator.of(context).pop(<String, String>{
      'protocol': _protocol,
      'name': _name.text.trim(),
      'server': _server.text.trim(),
      'port': _port.text.trim(),
      'username': _username.text.trim(),
      'password': _password.text,
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '网页代理',
      subtitle: '手动添加一个 socks 或 http 代理节点',
      children: <Widget>[
        ChoiceChips(
          options: const <String>['socks', 'http'],
          selected: _protocol,
          onSelected: (String value) => setState(() => _protocol = value),
        ),
        const SizedBox(height: AppSpacing.lg),
        _sheetField(
          context,
          controller: _name,
          label: '名称（可选）',
          hint: '例如：办公室跳板',
          icon: Icons.label_outline,
        ),
        _sheetField(
          context,
          controller: _server,
          label: '服务器地址',
          hint: 'host.example.net',
          icon: Icons.dns_outlined,
        ),
        _sheetField(
          context,
          controller: _port,
          label: '端口',
          hint: '1080',
          icon: Icons.numbers_outlined,
          keyboardType: TextInputType.number,
        ),
        _sheetField(
          context,
          controller: _username,
          label: '用户名（可选）',
          icon: Icons.person_outline,
        ),
        _sheetField(
          context,
          controller: _password,
          label: '密码（可选）',
          icon: Icons.lock_outline,
          obscure: true,
        ),
        _GradientButton(label: '添加节点', onTap: _submit),
      ],
    );
  }
}

/// 端点网络 sheet: WireGuard / Tailscale endpoint form.
class _EndpointSheet extends StatefulWidget {
  const _EndpointSheet();

  @override
  State<_EndpointSheet> createState() => _EndpointSheetState();
}

class _EndpointSheetState extends State<_EndpointSheet> {
  String _type = 'WireGuard';
  final TextEditingController _name = TextEditingController();
  final TextEditingController _endpoint = TextEditingController();
  final TextEditingController _publicKey = TextEditingController();
  final TextEditingController _privateKey = TextEditingController();
  final TextEditingController _allowedIps = TextEditingController(
    text: '0.0.0.0/0, ::/0',
  );
  final TextEditingController _authKey = TextEditingController();
  final TextEditingController _hostname = TextEditingController();

  bool get _isWireGuard => _type == 'WireGuard';

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _publicKey.dispose();
    _privateKey.dispose();
    _allowedIps.dispose();
    _authKey.dispose();
    _hostname.dispose();
    super.dispose();
  }

  void _submit() {
    if (_isWireGuard &&
        (_endpoint.text.trim().isEmpty ||
            _publicKey.text.trim().isEmpty ||
            _privateKey.text.trim().isEmpty)) {
      showSkySnackBar(context, '请填写对端地址与密钥');
      return;
    }
    if (!_isWireGuard && _authKey.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写 auth key');
      return;
    }
    Navigator.of(context).pop(<String, String>{
      'type': _type,
      'name': _name.text.trim(),
      'endpoint': _endpoint.text.trim(),
      'publicKey': _publicKey.text.trim(),
      'privateKey': _privateKey.text.trim(),
      'allowedIps': _allowedIps.text.trim(),
      'authKey': _authKey.text.trim(),
      'hostname': _hostname.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '端点网络',
      subtitle: '添加 WireGuard 或 Tailscale 端点作为出口',
      children: <Widget>[
        ChoiceChips(
          options: const <String>['WireGuard', 'Tailscale'],
          selected: _type,
          onSelected: (String value) => setState(() => _type = value),
        ),
        const SizedBox(height: AppSpacing.lg),
        _sheetField(
          context,
          controller: _name,
          label: '名称（可选）',
          hint: '例如：家里 NAS',
          icon: Icons.label_outline,
        ),
        if (_isWireGuard) ...<Widget>[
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
        ] else ...<Widget>[
          _sheetField(
            context,
            controller: _authKey,
            label: 'Auth key',
            hint: 'tskey-auth-...',
            icon: Icons.key_outlined,
            obscure: true,
          ),
          _sheetField(
            context,
            controller: _hostname,
            label: '主机名（可选）',
            hint: 'skylane-phone',
            icon: Icons.phone_android_outlined,
          ),
        ],
        _GradientButton(label: '添加端点', onTap: _submit),
      ],
    );
  }
}

/// 局域网共享 sheet: enable switch, port and auth credentials.
class _LanShareSheet extends StatefulWidget {
  const _LanShareSheet({
    required this.initialEnabled,
    required this.initialPort,
    required this.initialAuthEnabled,
  });

  final bool initialEnabled;
  final String initialPort;
  final bool initialAuthEnabled;

  @override
  State<_LanShareSheet> createState() => _LanShareSheetState();
}

class _LanShareSheetState extends State<_LanShareSheet> {
  late bool _enabled = widget.initialEnabled;
  late bool _authEnabled = widget.initialAuthEnabled;
  late final TextEditingController _port = TextEditingController(
    text: widget.initialPort,
  );
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();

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
    if (_enabled &&
        _authEnabled &&
        (_username.text.trim().isEmpty || _password.text.isEmpty)) {
      showSkySnackBar(context, '开启鉴权时请填写用户名与密码');
      return;
    }
    Navigator.of(context).pop(<String, Object>{
      'enabled': _enabled,
      'port': _port.text.trim().isEmpty ? '7890' : _port.text.trim(),
      'auth': _authEnabled,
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
          subtitle: '监听局域网地址，其他设备可连接本机代理端口',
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
          SwitchRow(
            title: '连接鉴权',
            subtitle: '要求局域网设备使用用户名与密码连接',
            icon: Icons.lock_outline,
            value: _authEnabled,
            onChanged: (bool value) => setState(() => _authEnabled = value),
          ),
          if (_authEnabled) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _sheetField(
              context,
              controller: _username,
              label: '用户名',
              icon: Icons.person_outline,
            ),
            _sheetField(
              context,
              controller: _password,
              label: '密码',
              icon: Icons.lock_outline,
              obscure: true,
            ),
          ],
        ],
        const SizedBox(height: AppSpacing.md),
        _GradientButton(label: '保存', onTap: _submit),
      ],
    );
  }
}
