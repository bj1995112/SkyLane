import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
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
import '../widgets/qr_share.dart';
import '../widgets/status_dot.dart';
import 'qr_scan_page.dart';

/// What to bring in when a subscription also carries strategy data.
enum ImportScope {
  /// Import nodes only, keep the local strategy (recommended).
  nodesOnly,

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
  final TextEditingController _queryController = TextEditingController();

  String _segment = '订阅';
  String _selectedNodeId = '';
  String _query = '';
  String _sortMode = '延迟评分';

  /// 全部 segment filter capsule: 全部 / 可用 / 收藏.
  String _nodeFilter = '全部';

  Map<String, ImportScope> get _scopeBySourceId =>
      widget.controller.state.scopeBySubscriptionId
          .map((k, v) => MapEntry<String, ImportScope>(k, _scopeFromName(v)));

  static ImportScope _scopeFromName(String name) {
    return switch (name) {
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
        ),
    ];
    _nodes = <ExitNode>[
      for (final core.Subscription sub in c.subscriptions)
        for (final core.ProxyNode n in sub.nodes)
          exitNodeOf(
            n,
            sourceName: sub.name,
            latencyMs: c.latencyOf(n.id)?.latencyMs,
          ),
      for (final core.ProxyNode n in c.manualNodes)
        exitNodeOf(
          n,
          sourceName: '手动添加',
          latencyMs: c.latencyOf(n.id)?.latencyMs,
        ),
    ];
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
                    ? _nodes.where((n) => !n.isInfo).map((n) => n.id).toList()
                    : pool.nodeIds
                        .where(
                            (id) => _nodes.any((n) => n.id == id && !n.isInfo))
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
    // pointing at an info pseudo-node （剩余流量/到期…) is corrected.
    final bool selectionUsable =
        _nodes.any((n) => n.id == _selectedNodeId && !n.isInfo);
    if (!selectionUsable) {
      final List<ExitNode> usable = _nodes.where((n) => !n.isInfo).toList();
      _selectedNodeId = usable.isEmpty ? '' : usable.first.id;
    }
  }

  // ------------------------------------------------------------------
  // Derived data
  // ------------------------------------------------------------------

  Set<String> get _disabledSourceNames => _sources
      .where((SubscriptionSource s) => !s.enabled)
      .map((SubscriptionSource s) => s.name)
      .toSet();

  /// Proxy nodes from enabled sources (the 全部 segment pool).
  List<ExitNode> get _visibleNodes => _nodes
      .where(
        (ExitNode n) =>
            n.isProxy && !_disabledSourceNames.contains(n.sourceName),
      )
      .toList();

  /// Visible nodes that are real exits (info pseudo-nodes excluded):
  /// speed tests, pool/chain/detour candidates and region pools
  /// draw from here; the flat list still shows info nodes marked.
  List<ExitNode> get _usableNodes =>
      _visibleNodes.where((ExitNode n) => !n.isInfo).toList();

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
    // Info pseudo-nodes sink to the bottom of the list.
    list.sort((ExitNode a, ExitNode b) =>
        (a.isInfo ? 1 : 0).compareTo(b.isInfo ? 1 : 0));
    final List<ExitNode> infoNodes =
        list.where((ExitNode n) => n.isInfo).toList();
    list = list.where((ExitNode n) => !n.isInfo).toList();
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
    return <ExitNode>[...list, ...infoNodes];
  }

  int _healthyCount(ExitGroup group) {
    return group.candidateIds
        .map(_nodeById)
        .where((ExitNode n) => n.latencyMs > 0 && n.score >= 70)
        .length;
  }

  int get _duplicateCount =>
      _visibleNodes.where((ExitNode n) => n.tags.contains('疑似重复')).length;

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

  /// Asks the import-scope question when [parsed] really carries
  /// strategy data; otherwise nodes-only without prompting. With
  /// the settings switch off, the remembered last choice (or the
  /// recommended nodes-only) applies silently. Updates never come
  /// through here — they reuse the remembered choice.
  Future<ImportScope?> _resolveScopeFor(
    ParseResult parsed, {
    BuildContext? sheetContext,
    bool templateHint = false,
  }) async {
    if (!parsed.hasRoutingInfo) return ImportScope.nodesOnly;
    if (!widget.askImportScope) {
      final String? remembered = widget.controller.rememberedScope();
      return remembered == null
          ? ImportScope.nodesOnly
          : _scopeFromName(remembered);
    }
    return _showScopeSheet(sheetContext ?? context, isTemplate: templateHint);
  }

  String _scopeSuffix(ImportScope scope) {
    return switch (scope) {
      ImportScope.nodesOnly => '已保留本地策略',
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
                  padding: const EdgeInsets.only(bottom: 8),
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
  }) async {
    final String trimmed = raw.trim();
    try {
      if (looksLikeSubscriptionUrl(trimmed)) {
        final (FetchedSubscription fetched, ParseResult parsed) = await widget
            .controller
            .previewUrl(trimmed, viaProxy: fetchViaProxy);
        if (!mounted) return false;
        if (parsed.nodes.isEmpty) {
          showSkySnackBar(
            context,
            '未解析到节点${parsed.errors.isEmpty ? '' : '：${parsed.errors.first}'}',
          );
          return false;
        }
        final ImportScope? scope = forceNodesOnly
            ? ImportScope.nodesOnly
            : await _resolveScopeFor(
                parsed,
                sheetContext: sheetContext,
                templateHint: _isTemplate(trimmed, isUrl: true) ||
                    _isTemplate(fetched.body, isUrl: false),
              );
        if (scope == null) {
          if (mounted) showSkySnackBar(context, '已取消导入，可修改后重试');
          return false;
        }
        final ImportReport report = widget.controller.commitUrlImport(
          url: trimmed,
          name: name ?? '',
          scope: scope.name,
          fetched: fetched,
          parsed: parsed,
          updateIntervalHours: updateIntervalHours,
          fetchViaProxy: fetchViaProxy,
          rememberChoice: !forceNodesOnly,
        );
        if (!mounted) return true;
        showSkySnackBar(
          context,
          '导入完成：${report.nodeCount} 个节点 · ${report.regionCount} 个地区'
          '${report.duplicatesDropped > 0 ? ' · 去重 ${report.duplicatesDropped}' : ''}'
          '${_scopeToastSuffix(scope, containsStrategy: report.containsStrategy, forcedNodesOnly: forceNodesOnly)}',
        );
        _showWarnings(report.warnings);
        return true;
      }
      final ParseResult parsed = parseSubscription(trimmed);
      if (parsed.nodes.isEmpty) {
        if (mounted) {
          showSkySnackBar(
            context,
            '未识别到协议地址${parsed.errors.isEmpty ? '' : '：${parsed.errors.first}'}',
          );
        }
        return false;
      }
      final ImportScope? scope = forceNodesOnly
          ? ImportScope.nodesOnly
          : await _resolveScopeFor(
              parsed,
              sheetContext: sheetContext,
              templateHint: _isTemplate(trimmed, isUrl: false),
            );
      if (scope == null) {
        if (mounted) showSkySnackBar(context, '已取消导入，可修改后重试');
        return false;
      }
      final ImportReport? report = widget.controller.importFromText(
        trimmed,
        scope: scope.name,
        rememberChoice: !forceNodesOnly,
      );
      if (!mounted) return true;
      if (report == null) {
        showSkySnackBar(context, '导入失败：未解析到节点');
        return false;
      }
      showSkySnackBar(
        context,
        '导入完成：${report.nodeCount} 个节点 · ${report.regionCount} 个地区'
        '${_scopeToastSuffix(scope, containsStrategy: report.containsStrategy, forcedNodesOnly: forceNodesOnly)}',
      );
      _showWarnings(report.warnings);
      return true;
    } catch (e) {
      if (mounted) showSkySnackBar(context, e.toString());
      return false;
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
      );
      if (!mounted) return;
      showSkySnackBar(
        context,
        '「${source.name}」已更新：${report.nodeCount} 个节点'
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
  }) async {
    if (_speedTesting) return;
    final List<core.ProxyNode> coreNodes = <core.ProxyNode>[
      for (final ExitNode n in targets.where((ExitNode n) => !n.isInfo))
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
    final bool viaUrltest = widget.engine?.connected ?? false;
    final Map<String, ProbeResult> results;
    if (viaUrltest) {
      final Map<String, int?> delays = await widget.engine!.urlTestAll();
      // Absent from delays = not in any pool, urltest cannot
      // measure it: leave unrecorded, never fake a failure.
      results = <String, ProbeResult>{
        for (final core.ProxyNode n in coreNodes)
          if (delays.containsKey(n.id))
            n.id: delays[n.id] == null
                ? const ProbeResult(error: '经代理未连通')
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
    widget.controller.recordLatencies(
      <String, int?>{
        for (final MapEntry<String, ProbeResult> e in results.entries)
          e.key: e.value.latencyMs,
      },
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
    if (ok.isEmpty) {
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
          mixedPort: widget.engine?.profile.mixedPort ??
              widget.controller.state.activeProfile?.mixedPort ??
              7890,
          onImport: (
            String name,
            String raw, {
            required int updateIntervalHours,
            required bool fetchViaProxy,
          }) =>
              _importFromRaw(
            raw,
            name: name,
            sheetContext: sheetContext,
            updateIntervalHours: updateIntervalHours,
            fetchViaProxy: fetchViaProxy,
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
          onImport: (String raw) =>
              _importFromRaw(raw, sheetContext: sheetContext),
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
          onImport: (String raw) =>
              _importFromRaw(raw, sheetContext: sheetContext),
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
          onImport: (String raw) => _importFromRaw(
            raw,
            sheetContext: sheetContext,
            forceNodesOnly: true,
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
                '「${source.name}」及其 ${source.nodeCount} 个节点将被移除，'
                '此操作不可撤销。',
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
          for (final core.ProxyNode n in List<core.ProxyNode>.of(
            widget.controller.manualNodes,
          )) {
            widget.controller.removeManualNode(n.id);
          }
        } else {
          widget.controller.deleteSubscription(source.id);
        }
        showSkySnackBar(context, '已删除「${source.name}」');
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
              _isFavorite(node.id) ? '取消收藏' : '收藏节点',
              'favorite',
            ),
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
          _isFavorite(node.id) ? '已收藏 ${node.name}' : '已取消收藏 ${node.name}',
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
        widget.controller.removeManualNode(node.id);
        widget.controller.setNodeDetour(node.id, null);
        showSkySnackBar(context, '已删除 ${node.name}');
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
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
                ),
                trailing: _detourByNodeId[node.id] == candidate.id
                    ? Icon(
                        Icons.check,
                        size: 18,
                        color: context.palette.primarySolid,
                      )
                    : Text(
                        candidate.latencyMs <= 0
                            ? '—'
                            : '${candidate.latencyMs} ms',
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
    setState(() => _selectedNodeId = node.id);
    widget.controller.setSelectedNodeId(node.id);
    showSkySnackBar(context, '已选中 ${node.name}（${node.sourceName}）');
  }

  void _mergeDuplicates() {
    // Import already de-duplicates by endpoint identity; this is a
    // no-op safeguard for legacy data.
    showSkySnackBar(
      context,
      _duplicateCount == 0 ? '没有重复节点（导入时已自动去重）' : '已合并重复节点',
    );
  }

  // ------------------------------------------------------------------
  // Group detail / search
  // ------------------------------------------------------------------

  static const List<String> _selectorModes = <String>[
    '自动最优',
    '智能选择',
    '手动选择',
    '故障转移',
    '负载均衡',
  ];

  static String _modeLabelOf(core.SelectorType type) => switch (type) {
        core.SelectorType.auto => '自动最优',
        core.SelectorType.manual => '手动选择',
        core.SelectorType.failover => '故障转移',
        core.SelectorType.loadBalance => '负载均衡',
      };

  static core.SelectorType _selectorOfMode(String mode) => switch (mode) {
        '手动选择' => core.SelectorType.manual,
        '故障转移' => core.SelectorType.failover,
        '负载均衡' => core.SelectorType.loadBalance,
        // 自动最优 / 智能选择 both compile to urltest.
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

  void _applyGroupMode(ExitGroup group, String mode) {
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
  }

  Future<void> _openGroupDetail(String groupId) async {
    String memberSort = '延迟';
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
            List<ExitNode> members = allIds.map(_nodeById).toList();
            final String q = memberQuery.trim().toLowerCase();
            if (q.isNotEmpty) {
              members = members
                  .where(
                    (ExitNode n) =>
                        n.name.toLowerCase().contains(q) ||
                        n.regionName.contains(q) ||
                        n.protocol.toLowerCase().contains(q),
                  )
                  .toList();
            }
            switch (memberSort) {
              case '名称':
                members.sort((a, b) => a.name.compareTo(b.name));
              case '地区':
                members.sort(
                  (a, b) => '${a.regionName}${a.name}'.compareTo(
                    '${b.regionName}${b.name}',
                  ),
                );
              default:
                members.sort((a, b) {
                  final int la = a.latencyMs <= 0 ? 1 << 30 : a.latencyMs;
                  final int lb = b.latencyMs <= 0 ? 1 << 30 : b.latencyMs;
                  return la.compareTo(lb);
                });
            }
            return _SheetScaffold(
              title: group.name,
              subtitle: '${group.purpose} · ${group.description}'
                  ' · ${group.candidateIds.length} 个可用节点'
                  '${group.excludedIds.isEmpty ? '' : ' · 已排除 ${group.excludedIds.length} 个'}',
              cancelLabel: '关闭',
              children: <Widget>[
                Text('选择器', style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.sm),
                ChoiceChips(
                  options: _selectorModes,
                  selected: group.mode,
                  onSelected: (String mode) {
                    setState(() => _applyGroupMode(group, mode));
                    sheetSetState(() {});
                  },
                ),
                if (group.mode == '智能选择' || group.mode == '负载均衡') ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '内核无原生${group.mode}出站，当前以 urltest '
                    '最低延迟近似（与策略页一致）。',
                    style: AppText.of(context).caption(),
                  ),
                ],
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
                              ).bodySmall().copyWith(fontSize: 13),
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
                  selected: memberSort,
                  onSelected: (String v) => sheetSetState(() => memberSort = v),
                ),
                const SizedBox(height: AppSpacing.sm),
                if (members.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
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
              onTap: excluded
                  ? () => showSkySnackBar(context, '该节点已排除，先恢复再选择')
                  : () {
                      final bool wasAuto = group.mode != '手动选择';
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
                        showSkySnackBar(context, '已手动指定 ${node.name}，自动选择暂停');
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
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        _header(context),
        const SizedBox(height: 18),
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
          child: Text(
            '代理',
            style: AppText.of(
              context,
            ).pageTitle().copyWith(fontSize: 32, height: 1.15),
          ),
        ),
        _headerIconButton(
          context,
          tooltip: '测速全部节点',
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
          tooltip: '搜索节点、分组与订阅',
          onTap: _openSearch,
          child: Icon(
            Icons.search,
            size: 21,
            color: context.palette.textPrimary,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Tooltip(
          message: '添加订阅',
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
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
      child: Column(
        children: <Widget>[
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: context.palette.surface,
              shape: BoxShape.circle,
              border: Border.all(color: context.palette.border),
            ),
            child: Icon(icon, size: 32, color: context.palette.textSecondary),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppText.of(context).sectionTitle().copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
            child: Text(
              subtitle,
              textAlign: TextAlign.center,
              style: AppText.of(
                context,
              ).bodySmall().copyWith(fontSize: 13, height: 1.5),
            ),
          ),
          if (actionLabel != null) ...<Widget>[
            const SizedBox(height: AppSpacing.lg),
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
              '节点会自动去重并按地区归组。',
          actionLabel: '添加订阅',
          onAction: _openAddSheet,
        ),
      ];
    }
    return <Widget>[
      Row(
        children: <Widget>[
          _capsuleAction(Icons.refresh, '全部更新', () async {
            final (int ok, int failed) =
                await widget.controller.updateAllSubscriptions();
            if (mounted) {
              showSkySnackBar(
                  context, '全部更新完成：$ok 成功${failed > 0 ? '，$failed 失败' : ''}');
            }
          }, expand: true),
          const SizedBox(width: AppSpacing.sm),
          _capsuleAction(Icons.delete_outline, '清空全部', () async {
            final bool? yes = await showDialog<bool>(
              context: context,
              builder: (BuildContext c) => AlertDialog(
                title: const Text('清空全部订阅与节点？'),
                content: const Text('所有订阅源与手动节点都会删除，策略模板保留。此操作不可恢复。'),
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
      for (int i = 0; i < _sources.length; i++) ...<Widget>[
        _sourceCard(context, _sources[i]),
        if (i != _sources.length - 1)
          const SizedBox(height: AppSpacing.cardGap),
      ],
    ];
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
            Row(
              children: <Widget>[
                StatusDot(
                  color: source.healthy ? AppColors.success : AppColors.warning,
                  size: 8,
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    source.name,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.of(context).sectionTitle().copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                if (source.containsStrategy) ...<Widget>[
                  const SizedBox(width: AppSpacing.sm),
                  const TagChip(label: '含策略', color: AppColors.accentViolet),
                ],
                if (widget.controller
                    .metaOf(source.id)
                    .fetchViaProxy) ...<Widget>[
                  const SizedBox(width: AppSpacing.sm),
                  const TagChip(label: '代理拉取', color: AppColors.accent),
                ],
                const Spacer(),
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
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
                          ImportScope.nodesAndStrategy => '更新方式：节点和策略',
                          ImportScope.nodesAndTemplate => '更新方式：节点和路由模板',
                        }),
                      ),
                    const PopupMenuItem<String>(
                      value: 'export',
                      child: Text('分享订阅'),
                    ),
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
            const SizedBox(height: 2),
            Text(
              '${source.host} · ${source.formatLabel} · '
              '${source.nodeCount} 个节点',
              overflow: TextOverflow.ellipsis,
              style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
            ),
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
                style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
              ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '上次更新 ${source.updatedLabel}'
              '${source.expiresLabel.isEmpty ? '' : ' · ${source.expiresLabel}'}',
              style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: <Widget>[
                Switch(
                  value: source.enabled,
                  onChanged: (bool value) {
                    widget.controller.setSubscriptionEnabled(source.id, value);
                    showSkySnackBar(
                      context,
                      value
                          ? '「${source.name}」已启用'
                          : '「${source.name}」已停用，其节点暂不参与选择',
                    );
                  },
                ),
                Text(
                  source.enabled ? '已启用' : '已停用',
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
                ),
                const Spacer(),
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
          padding: EdgeInsets.symmetric(
            horizontal: expand ? 6 : 14,
            vertical: 9,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: context.palette.borderStrong),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(icon, size: 16, color: context.palette.primarySolid),
                const SizedBox(width: 5),
                Text(
                  label,
                  maxLines: 1,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textPrimary)
                      .copyWith(
                        fontSize: expand ? 12.5 : null,
                        fontWeight: FontWeight.w600,
                      ),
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.success.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        '$count 节点',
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
              children: <Widget>[
                Container(
                  width: AppSpacing.iconTile,
                  height: AppSpacing.iconTile,
                  decoration: BoxDecoration(
                    color: context.palette.surfaceMuted,
                    borderRadius: BorderRadius.circular(11),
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
                        style: AppText.of(context).sectionTitle().copyWith(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      Text(
                        '不在任何出口池中的节点',
                        style: AppText.of(
                          context,
                        ).bodySmall().copyWith(fontSize: 13),
                      ),
                    ],
                  ),
                ),
                _countCapsule(nodes.length),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  color: context.palette.textMuted,
                ),
              ],
            ),
          ),
          if (expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            for (int i = 0; i < nodes.length; i++) ...<Widget>[
              _nodeRow(
                nodes[i],
                selected: nodes[i].id == _selectedNodeId,
                onTap: () => _selectNode(nodes[i]),
              ),
              if (i != nodes.length - 1) const SizedBox(height: AppSpacing.sm),
            ],
          ],
        ],
      ),
    );
  }

  Widget _groupCard(ExitGroup group) {
    final ExitNode selected = _nodeById(group.selectedExitId);
    final bool expanded = _expandedGroups.contains(group.id);
    final bool isAuto = group.mode != '手动选择';
    final List<String> memberIds = group.allCandidateIds.isEmpty
        ? group.candidateIds
        : group.allCandidateIds;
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
            child: Row(
              children: <Widget>[
                RegionBadge(
                  code: group.regionCode.isEmpty
                      ? selected.regionCode
                      : group.regionCode,
                  size: AppSpacing.iconTile,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              group.name,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.of(
                                context,
                              ).sectionTitle().copyWith(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          TagChip(
                            label: group.isChain
                                ? 'Chain'
                                : _modeBadgeOf(group.mode),
                            color: group.isChain
                                ? AppColors.accentViolet
                                : _modeColorOf(group.mode),
                          ),
                          const SizedBox(width: 6),
                          _countCapsule(group.candidateIds.length),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        group.isChain
                            ? '代理链 · ${group.chainIds.map((id) => _nodeById(id).name).join(' → ')}'
                            : '${group.mode} · 当前 ${selected.name}'
                                '${group.excludedIds.isEmpty ? '' : ' · 已排除 ${group.excludedIds.length}'}'
                                '${group.policiesEnabled == false ? ' · 已停用' : ''}',
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(
                          context,
                        ).bodySmall().copyWith(fontSize: 13),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  selected.latencyMs <= 0 ? '未测速' : '${selected.latencyMs} ms',
                  style: AppText.of(context).mono(
                    size: 12,
                    color: selected.latencyMs <= 0
                        ? context.palette.textMuted
                        : AppColors.latencyColor(selected.latencyMs),
                    weight: FontWeight.w700,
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
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                if (isAuto && !group.isChain)
                  _capsuleAction(Icons.touch_app_outlined, '切换手动', () {
                    setState(() => _applyGroupMode(group, '手动选择'));
                    showSkySnackBar(context, '「${group.name}」已切换为手动选择');
                  }),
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
                      final bool ok = widget.engine!.deletePool(group.id);
                      showSkySnackBar(
                          context,
                          ok
                              ? '「${group.name}」已删除'
                              : '删除失败：仍被流策略或全局兜底引用，先到策略页改绑');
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
              Text('组内暂无节点，点「编辑成员」添加。', style: AppText.of(context).caption()),
            for (int i = 0; i < memberIds.length; i++) ...<Widget>[
              _groupMemberRow(
                group,
                _nodeById(memberIds[i]),
                isPool: _isPoolGroup(group.id),
                onChanged: () {},
              ),
              if (i != memberIds.length - 1)
                const SizedBox(height: AppSpacing.sm),
            ],
          ],
        ],
      ),
    );
  }

  /// Create / edit an exit pool: name, three mode capsules,
  /// member search + multi-select, gradient save.
  Future<void> _openPoolEditor({ExitGroup? existing}) async {
    if (widget.engine == null) {
      showSkySnackBar(context, '引擎未就绪，无法编辑出口池');
      return;
    }
    final core.ExitPool? oldPool =
        existing == null ? null : widget.engine!.profile.poolById(existing.id);
    final TextEditingController nameController = TextEditingController(
      text: existing?.name ?? '',
    );
    String mode = switch (existing?.mode) {
      '手动选择' => '手动',
      '故障转移' => '故障转移',
      _ => '自动',
    };
    // Members only: excluded candidates start unpicked so saving
    // does not silently restore them.
    final Set<String> picked = <String>{
      ...(existing?.candidateIds ?? const <String>[]),
    };
    String query = '';
    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            final List<ExitNode> members = _usableNodes.where((ExitNode n) {
              final String q = query.trim().toLowerCase();
              return q.isEmpty ||
                  n.name.toLowerCase().contains(q) ||
                  n.regionName.contains(q) ||
                  n.protocol.toLowerCase().contains(q);
            }).toList();
            return _SheetScaffold(
              title: existing == null ? '新建出口池' : '编辑出口池',
              subtitle: '选择模式与成员，保存后同步策略页与连接配置。',
              children: <Widget>[
                _sheetField(
                  context,
                  controller: nameController,
                  label: '名称',
                  hint: '如 日本池',
                  icon: Icons.label_outline,
                ),
                Text('选择模式', style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.sm),
                ChoiceChips(
                  options: const <String>['手动', '自动', '故障转移'],
                  selected: mode,
                  onSelected: (String v) => sheetSetState(() => mode = v),
                ),
                const SizedBox(height: AppSpacing.md),
                TextField(
                  onChanged: (String v) => sheetSetState(() => query = v),
                  style: AppText.of(context).body(),
                  decoration: skyInputDecoration(
                    context,
                    label: '搜索成员',
                    hint: '名称、地区或协议',
                    icon: Icons.search,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '已选 ${picked.length} 个成员',
                  style: AppText.of(context).caption(),
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final ExitNode node in members)
                  _pickRow(node, picked.contains(node.id), () {
                    sheetSetState(
                      () => picked.contains(node.id)
                          ? picked.remove(node.id)
                          : picked.add(node.id),
                    );
                  }),
                const SizedBox(height: AppSpacing.md),
                _GradientButton(
                  label: '保存出口池',
                  onTap: picked.isEmpty
                      ? null
                      : () => Navigator.of(sheetContext).pop(true),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved != true || !mounted) return;
    final String name = nameController.text.trim().isEmpty
        ? (existing?.name ?? '新出口池')
        : nameController.text.trim();
    final core.SelectorType selector = switch (mode) {
      '手动' => core.SelectorType.manual,
      '故障转移' => core.SelectorType.failover,
      _ => core.SelectorType.auto,
    };
    widget.engine!.upsertPool(
      core.ExitPool(
        id: oldPool?.id ?? 'pool-${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        nodeIds: picked.toList(),
        // Preserve region/includeAll definition: editing a region
        // pool must not freeze it into a static member table.
        regionFilter: oldPool?.regionFilter ?? const <String>[],
        includeAll: oldPool?.includeAll ?? false,
        chainNodeIds: oldPool?.chainNodeIds ?? const <String>[],
        excludedNodeIds: (existing?.allCandidateIds ?? const <String>[])
            .where((String id) => !picked.contains(id))
            .toList(),
        selectorType: selector,
        selectedNodeId: picked.contains(oldPool?.selectedNodeId)
            ? oldPool!.selectedNodeId
            : picked.first,
      ),
    );
    showSkySnackBar(context, '出口池「$name」已保存（${picked.length} 个成员）');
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
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                        ).bodySmall().copyWith(fontSize: 13),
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
      if (_duplicateCount > 0) ...<Widget>[
        _dedupeHint(context, _duplicateCount),
        const SizedBox(height: AppSpacing.cardGap),
      ],
      TextField(
        controller: _queryController,
        onChanged: (String value) => setState(() => _query = value),
        style: AppText.of(context).body(),
        decoration: skyInputDecoration(
          context,
          label: '搜索节点',
          hint: '名称、地区、协议或订阅',
          icon: Icons.search,
        ).copyWith(
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: '清除搜索',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    _queryController.clear();
                    setState(() => _query = '');
                  },
                ),
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      Row(
        children: <Widget>[
          for (final String filter in const <String>['全部', '可用', '收藏'])
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.sm),
              child: _FilterCapsule(
                label: filter,
                selected: _nodeFilter == filter,
                onTap: () => setState(() => _nodeFilter = filter),
              ),
            ),
          const Spacer(),
          // Sort stays one compact capsule on the filter row
          // (speed test lives on the header bolt button).
          PopupMenuButton<String>(
            tooltip: '排序方式',
            initialValue: _sortMode,
            onSelected: (String value) => setState(() => _sortMode = value),
            itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
              for (final String mode in const <String>['延迟评分', '延迟', '名称'])
                PopupMenuItem<String>(
                  value: mode,
                  child: Row(
                    children: <Widget>[
                      Expanded(child: Text(mode)),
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                  const SizedBox(width: 4),
                  Text(
                    _sortMode,
                    style: AppText.of(context)
                        .bodySmall(context.palette.textSecondary)
                        .copyWith(fontWeight: FontWeight.w600),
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
            setState(() => _query = '');
          },
        )
      else if (nodes.isEmpty && _nodeFilter == '收藏')
        _emptyState(
          icon: Icons.star_border,
          title: '还没有收藏',
          subtitle: '长按节点选择「收藏节点」，方便在这里快速找到常用节点。',
          actionLabel: '查看全部节点',
          onAction: () => setState(() => _nodeFilter = '全部'),
        )
      else if (nodes.isEmpty && _nodeFilter == '可用')
        _emptyState(
          icon: Icons.bolt_outlined,
          title: '暂无可用节点',
          subtitle: '测速后有延迟数据的节点会出现在这里。',
          actionLabel: _speedTesting ? '测速中…' : '立即测速',
          onAction: _speedTesting ? null : _speedTestAll,
        )
      else
        for (int i = 0; i < nodes.length; i++) ...<Widget>[
          _nodeRow(
            nodes[i],
            selected: nodes[i].id == _selectedNodeId,
            onTap: () => _selectNode(nodes[i]),
          ),
          if (i != nodes.length - 1) const SizedBox(height: AppSpacing.sm),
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
  }) {
    final String? detourId = _detourByNodeId[node.id];
    // Info pseudo-nodes are marked, dimmed and not selectable /
    // long-pressable (no speed test, share or detour for them).
    final Widget row = Material(
      color: selected && !node.isInfo
          ? AppColors.accentViolet.withValues(alpha: 0.10)
          : context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: InkWell(
        onTap: node.isInfo
            ? () => showSkySnackBar(context, '这是订阅信息节点（${node.name}），不能设为出口')
            : onTap,
        onLongPress: node.isInfo ? null : () => _nodeMenu(node),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: Container(
          constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            node.name,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.of(context).body().copyWith(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                        if (node.isInfo) ...<Widget>[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.warning.withValues(alpha: 0.14),
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                              border: Border.all(
                                color:
                                    AppColors.warning.withValues(alpha: 0.45),
                              ),
                            ),
                            child: const Text(
                              '信息',
                              style: TextStyle(
                                color: AppColors.warning,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      node.isInfo
                          ? '订阅信息 · 不是可用出口'
                          : '${node.protocol}'
                              '${detourId == null ? '' : ' · 经 ${_nodeById(detourId).name} 中转'}',
                      overflow: TextOverflow.ellipsis,
                      style: AppText.of(
                        context,
                      ).bodySmall().copyWith(fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: context.palette.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                  node.isInfo
                      ? '信息'
                      : (node.latencyMs <= 0 ? '未测速' : '${node.latencyMs} ms'),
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
        ),
      ),
    );
    return node.isInfo ? Opacity(opacity: 0.62, child: row) : row;
  }

  Widget _dedupeHint(BuildContext context, int duplicateCount) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(
            Icons.content_copy_outlined,
            size: 20,
            color: AppColors.warning,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '发现 $duplicateCount 个疑似重复节点',
                  style: AppText.of(
                    context,
                  ).body().copyWith(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '不同订阅中存在同名且出口 IP 相同的节点，'
                  '合并后节点列表更干净。',
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          OutlinedButton(
            onPressed: _mergeDuplicates,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.warning,
              side: BorderSide(color: AppColors.warning.withValues(alpha: 0.6)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
            ),
            child: const Text('一键去重'),
          ),
        ],
      ),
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
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 13),
          child: Text(
            label,
            style: TextStyle(
              color: context.palette.capsuleSelectedText,
              fontSize: 15,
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
    return Material(
      color: selected
          ? context.palette.capsuleSelected
          : context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: selected
                  ? context.palette.capsuleSelected
                  : context.palette.border,
            ),
          ),
          child: Text(
            label,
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
      subtitle: '支持主流订阅格式，自动去重并按地区归组；'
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
      color: Colors.transparent,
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
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(entry.icon, size: 21, color: entry.color),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(
                    context,
                  ).body().copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  entry.subtitle,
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
                  entry.label,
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
                10,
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
                    title,
                    style: AppText.of(
                      context,
                    ).pageTitle().copyWith(fontSize: 22),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle,
                    style: AppText.of(
                      context,
                    ).bodySmall().copyWith(fontSize: 13),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  ...children,
                  const SizedBox(height: AppSpacing.sm),
                  Center(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(
                        cancelLabel,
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
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          decoration: BoxDecoration(
            gradient: context.palette.primaryGradient,
            borderRadius: BorderRadius.circular(16),
          ),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(16),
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
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(height: 54, child: Center(child: _buttonLabel(label))),
      ),
    );
  }
}

Widget _buttonLabel(String label) {
  return Text(
    label,
    style: const TextStyle(
      color: Colors.white,
      fontSize: 15,
      fontWeight: FontWeight.w700,
    ),
  );
}

/// Sheet 1: subscription link form — name, URL, update-interval
/// dropdown, auto-update and fetch-via-proxy switches. Stays open
/// under the import-scope sheet; closes only after a successful
/// import. Interval/proxy choices are persisted with the new
/// subscription (see AppController.commitUrlImport).
class _LinkImportSheet extends StatefulWidget {
  const _LinkImportSheet({required this.onImport, required this.mixedPort});

  /// Returns true when the import completed.
  final Future<bool> Function(
    String name,
    String raw, {
    required int updateIntervalHours,
    required bool fetchViaProxy,
  }) onImport;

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
    setState(() => _busy = true);
    final bool done = await widget.onImport(
      _nameController.text.trim(),
      raw,
      updateIntervalHours: _autoUpdate ? _intervalHours : 0,
      fetchViaProxy: _fetchViaProxy,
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
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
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
          10,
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
              style: AppText.of(context).pageTitle().copyWith(fontSize: 22),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              isUpdate
                  ? '更新这份订阅时要同步的范围。选择会被记住，'
                      '之后更新不再询问，可随时在这里改。'
                  : isTemplate
                      ? '该订阅除了节点信息外，还包含路由模板等路由信息'
                      : '该订阅除了节点信息外，还包含策略组、规则等路由信息',
              style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
            ),
            const SizedBox(height: AppSpacing.xl),
            _GradientButton(
              label: '导入节点（推荐）',
              onTap: () => Navigator.of(context).pop(ImportScope.nodesOnly),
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
  });

  final String initialText;
  final Future<bool> Function(String raw) onImport;

  @override
  State<_ProtocolImportSheet> createState() => _ProtocolImportSheetState();
}

class _ProtocolImportSheetState extends State<_ProtocolImportSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  bool _busy = false;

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
    setState(() => _busy = true);
    final bool done = await widget.onImport(raw);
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
  const _LocalFileImportSheet({required this.onImport});

  final Future<bool> Function(String raw) onImport;

  @override
  State<_LocalFileImportSheet> createState() => _LocalFileImportSheetState();
}

class _LocalFileImportSheetState extends State<_LocalFileImportSheet> {
  final TextEditingController _pathController = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _pickedName;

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
    final bool done = await widget.onImport(content);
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
      subtitle: '选择订阅或配置文件，内容会按订阅格式自动识别导入。',
      children: <Widget>[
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
  const _PasteConfigSheet({required this.initialText, required this.onImport});

  final String initialText;
  final Future<bool> Function(String raw) onImport;

  @override
  State<_PasteConfigSheet> createState() => _PasteConfigSheetState();
}

class _PasteConfigSheetState extends State<_PasteConfigSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  bool _busy = false;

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
    setState(() => _busy = true);
    final bool done = await widget.onImport(raw);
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
              10,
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
                                    n.latencyMs <= 0
                                        ? '—'
                                        : '${n.latencyMs} ms',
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
      padding: const EdgeInsets.only(top: AppSpacing.sm, bottom: 2),
      child: Text(
        label,
        style: AppText.of(
          context,
        ).caption().copyWith(fontSize: 13, fontWeight: FontWeight.w700),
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
