import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' as core;
import '../../data/app_controller.dart';
import '../../data/node_probe.dart';
import '../mock_data.dart';
import 'common_widgets.dart';
import 'exit_node_tile.dart';
import 'locate_current.dart';

/// Selector mode label shown on pool cards / in the shared panel:
/// 自动最优 / 智能选择 / 手动选择 / 故障转移 / 负载均衡.
String poolModeLabelOf(core.SelectorType type) => switch (type) {
      core.SelectorType.auto => '自动最优',
      core.SelectorType.smart => '智能选择',
      core.SelectorType.manual => '手动选择',
      core.SelectorType.failover => '故障转移',
      core.SelectorType.loadBalance => '负载均衡',
    };

core.SelectorType poolSelectorOfMode(String mode) => switch (mode) {
      '手动选择' => core.SelectorType.manual,
      '故障转移' => core.SelectorType.failover,
      '负载均衡' => core.SelectorType.loadBalance,
      '智能选择' => core.SelectorType.smart,
      _ => core.SelectorType.auto,
    };

/// Speed-test one pool's members and report like the proxy page:
/// connected sweeps go through the kernel urltest for THIS pool
/// only ([poolId]; other pools keep their exit), manual / chain
/// pool members absent from the result are unmeasured, never a
/// fake timeout; disconnected falls back to TCP connect probes.
/// Results land in the shared latency store either way.
Future<void> runPoolSpeedTest(
  BuildContext context, {
  required AppController controller,
  required EngineController? engine,
  required List<ExitNode> targets,
  required String scopeLabel,
  String? poolId,
  void Function(int done, int total)? onProgress,
}) async {
  final Map<String, core.ProxyNode> coreById = <String, core.ProxyNode>{
    for (final core.ProxyNode n in controller.allNodes) n.id: n,
  };
  final List<core.ProxyNode> coreNodes = <core.ProxyNode>[
    for (final ExitNode n in targets.where((ExitNode n) => n.isSelectableExit))
      if (coreById[n.id] != null) coreById[n.id]!,
  ];
  if (coreNodes.isEmpty) {
    showSkySnackBar(context, '暂无可测速的节点，先添加订阅吧');
    return;
  }
  onProgress?.call(0, coreNodes.length);
  final bool viaUrltest = engine?.connected ?? false;
  final Map<String, ProbeResult> results;
  if (viaUrltest) {
    final Map<String, int?> delays = poolId != null
        ? await engine!.urlTestPools(<String>{poolId})
        : await engine!
            .urlTestForNodes(coreNodes.map((core.ProxyNode n) => n.id).toSet());
    results = <String, ProbeResult>{
      for (final core.ProxyNode n in coreNodes)
        if (delays.containsKey(n.id))
          n.id: delays[n.id] == null
              ? const ProbeResult(error: '经代理测速超时')
              : ProbeResult(latencyMs: delays[n.id]),
    };
    onProgress?.call(coreNodes.length, coreNodes.length);
  } else {
    results = await probeNodes(coreNodes, onProgress: onProgress);
  }
  controller.recordProbeResults(
    results,
    source: viaUrltest ? 'urltest' : 'tcp',
  );
  if (!context.mounted) return;
  final Map<String, String> nameById = <String, String>{
    for (final ExitNode n in targets) n.id: n.name,
  };
  final List<MapEntry<String, ProbeResult>> ok = results.entries
      .where((MapEntry<String, ProbeResult> e) => e.value.ok)
      .toList()
    ..sort((a, b) => a.value.latencyMs!.compareTo(b.value.latencyMs!));
  final int unsupported =
      results.values.where((ProbeResult r) => r.unsupported).length;
  final int failed = results.length - ok.length - unsupported;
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
      '$scopeLabel测速完成：可测的 ${results.length - unsupported} 个均未连通'
      '${unsupported > 0 ? '（$unsupported 个 UDP 协议未连接时测不了，连接后经代理测）' : ''}',
    );
  } else {
    showSkySnackBar(
      context,
      '$scopeLabel测速完成：${ok.length}/${results.length - unsupported} 连通，最快 '
      '${nameById[ok.first.key] ?? ok.first.key} · ${ok.first.value.latencyMs} ms'
      '${failed > 0 ? '，$failed 个未连通' : ''}'
      '${unsupported > 0 ? '，$unsupported 个 UDP 协议未连接时测不了，连接后经代理测' : ''}'
      '${unmeasured > 0 ? '，$unmeasured 个不在自动池未测' : ''}'
      '${viaUrltest ? '（经代理 urltest 延迟）' : '（未连接 TCP 建连延迟）'}',
    );
  }
}

/// The one expanded-pool panel shared by 代理 → 分组 and
/// 策略 → 出口池: same mode control （自动 / 智能 / 手动 segmented
/// + 高级故障转移 / 负载均衡）, same action capsules, same member
/// search / sort / favorite pinning / rich rows / paging, writing
/// through to the same engine pool + controller stores, so both
/// pages always show and edit one truth. Deleting a pool lives
/// only inside the pool editor sheet （编辑出口池）, never here.
class PoolExpansionPanel extends StatefulWidget {
  const PoolExpansionPanel({
    super.key,
    required this.group,
    required this.nodes,
    required this.isPool,
    required this.connected,
    required this.onEditPool,
    this.controller,
    this.engine,
    this.editLabel,
    this.onSpeedTestGroup,
    this.speedTesting = false,
    this.speedLabel,
    this.onGroupUpdated,
    this.onNodeMenu,
    this.detourNameOf,
  });

  final ExitGroup group;

  /// Every node the panel may need to resolve (member lookup).
  final List<ExitNode> nodes;

  /// True when [group] is a stored exit pool (engine writes,
  /// exclude / enable-policy controls); false for region groups.
  final bool isPool;
  final bool connected;

  /// Opens the unified pool editor (or the chain editor on the
  /// proxy page for chain pools).
  final VoidCallback onEditPool;

  /// Edit capsule label; defaults to 编辑出口池 / 编辑代理链.
  final String? editLabel;

  final AppController? controller;
  final EngineController? engine;

  /// 测速本组 action; capsule hidden when null.
  final VoidCallback? onSpeedTestGroup;
  final bool speedTesting;
  final String? speedLabel;

  /// Local view-model sync for pages keeping their own group list
  /// (region groups have no engine pool to notify through).
  final ValueChanged<ExitGroup>? onGroupUpdated;

  /// Node ⋯ / long-press menu (proxy page); hidden when null.
  final ValueChanged<ExitNode>? onNodeMenu;

  /// Upstream （链式） node name shown on the protocol line.
  final String? Function(ExitNode node)? detourNameOf;

  @override
  State<PoolExpansionPanel> createState() => _PoolExpansionPanelState();
}

class _PoolExpansionPanelState extends State<PoolExpansionPanel> {
  static const int _pageSize = 60;
  String _query = '';
  int _cap = _pageSize;
  final TextEditingController _queryController = TextEditingController();
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  String? _highlightId;
  Timer? _highlightTimer;

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  GlobalKey _rowKey(String nodeId) =>
      _rowKeys.putIfAbsent(nodeId, () => GlobalKey());

  /// Sort fallback when no controller is wired (tests / embeds);
  /// with a controller the per-pool persisted mode is the truth.
  String _localSortMode = '延迟';

  ExitGroup get _group => widget.group;
  AppController? get _controller => widget.controller;

  ExitNode _nodeById(String id) {
    for (final ExitNode node in widget.nodes) {
      if (node.id == id) return node;
    }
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

  String get _sortMode =>
      _controller?.poolSortMode(_group.id) ?? _localSortMode;

  // ------------------------------------------------------------------
  // Mode switching (one behaviour on both pages)
  // ------------------------------------------------------------------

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
  String get _restoreMode {
    final String? wire = _controller?.poolLastAutoSelector(_group.id);
    if (wire == null) return '自动最优';
    return poolModeLabelOf(core.SelectorType.fromWire(wire));
  }

  String get _restoreLabel {
    final String segment = _segmentOfMode(_restoreMode);
    return '恢复${segment.isEmpty ? _restoreMode : segment}';
  }

  void _rememberLastAuto() {
    if (_group.mode == '手动选择') return;
    _controller?.setPoolLastAutoSelector(
        _group.id, poolSelectorOfMode(_group.mode).name);
  }

  void _applyMode(String mode, {String? pinNodeId}) {
    if (mode == '手动选择') _rememberLastAuto();
    String selectedId =
        pinNodeId ?? _currentExit.node?.id ?? _group.selectedExitId;
    final List<ExitNode> candidates =
        _group.candidateIds.map(_nodeById).toList();
    if (pinNodeId == null &&
        (mode == '自动最优' || mode == '智能选择' || mode == '负载均衡')) {
      candidates.sort((ExitNode a, ExitNode b) => b.score.compareTo(a.score));
      if (candidates.isNotEmpty) selectedId = candidates.first.id;
    } else if (pinNodeId == null && mode == '故障转移') {
      for (final ExitNode candidate in candidates) {
        if (candidate.latencyMs > 0 && candidate.score >= 70) {
          selectedId = candidate.id;
          break;
        }
      }
    }
    if (widget.isPool && widget.engine != null) {
      widget.engine!.setPoolSelector(
        _group.id,
        selectorType: poolSelectorOfMode(mode),
        selectedNodeId: selectedId.isEmpty ? null : selectedId,
      );
    }
    if (selectedId.isNotEmpty) {
      _controller?.setGroupSelection(_group.id, selectedId);
    }
    widget.onGroupUpdated
        ?.call(_group.copyWith(mode: mode, selectedExitId: selectedId));
    // Switching mode does not force a sweep of every pool: the
    // hot-reloaded urltest group probes on its own cycle and the
    // panel keeps showing the most recent results until then
    // (or until the user taps 测速本组）. Forcing urlTestAll here
    // re-picked every other pool's exit as a side effect.
  }

  void _switchSegment(String segment) {
    final String mode = _modeOfSegment(segment);
    if (_group.mode == mode) return;
    if (mode == '手动选择' && _group.candidateIds.isEmpty) {
      showSkySnackBar(context, '该出口池暂无可用节点，无法切换手动');
      return;
    }
    _applyMode(mode);
    showSkySnackBar(
      context,
      switch (mode) {
        '手动选择' => '「${_group.name}」已切换为手动 · 固定 ${_currentExit.node?.name ?? ''}'
            '${widget.connected ? '，配置热重载中' : '，下次连接生效'}',
        '智能选择' =>
          '「${_group.name}」已切换为智能选择${widget.connected ? '，配置热重载并测速中' : '，下次连接生效'}',
        _ =>
          '「${_group.name}」已恢复自动选择${widget.connected ? '，配置热重载并测速中' : '，下次连接生效'}',
      },
    );
  }

  void _restoreAuto() {
    final String label = _restoreLabel;
    _applyMode(_restoreMode);
    showSkySnackBar(
      context,
      '「${_group.name}」已$label'
      '${widget.connected ? '，配置热重载并测速中' : '，下次连接生效'}',
    );
  }

  String get _modeNote => switch (_group.mode) {
        '故障转移' => '当前为故障转移模式（下方高级选项设置）：内核无原生'
            '故障转移出站，以短间隔 urltest、容差 0 近似；点上方任意模式切换'
            '${widget.connected ? '，连接中将热重载' : ''}',
        '负载均衡' => '当前为负载均衡模式（下方高级选项设置）：内核无原生'
            '负载均衡出站，以 urltest 最低延迟近似；点上方任意模式切换'
            '${widget.connected ? '，连接中将热重载' : ''}',
        '智能选择' => '智能：urltest 测速间隔减半、容差至少 100ms，'
            '不频繁切换${widget.connected ? '；连接中切换将热重载并测速' : ''}',
        '手动选择' => '手动：固定使用所选节点，可点「$_restoreLabel」'
            '回到之前的自动模式',
        _ => '自动：内核 urltest 选延迟最低的节点'
            '${widget.connected ? '；连接中切换将热重载并测速' : ''}',
      };

  Widget _modeControl() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SegmentedCapsule(
          options: _modeSegments,
          selected: _segmentOfMode(_group.mode),
          onSelected: _switchSegment,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(_modeNote, style: AppText.of(context).caption()),
        if (_group.mode == '手动选择') ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _capsuleAction(
            Icons.autorenew_outlined,
            _restoreLabel,
            _restoreAuto,
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text('高级：', style: AppText.of(context).caption()),
            ChoiceChips(
              options: const <String>['故障转移', '负载均衡'],
              selected: _group.mode,
              onSelected: (String mode) {
                if (_group.mode == mode) return;
                _applyMode(mode);
                showSkySnackBar(
                  context,
                  '「${_group.name}」已切换为$mode（内核以 urltest 近似）',
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Members
  // ------------------------------------------------------------------

  /// Current exit from the one engine resolver (manual pin /
  /// kernel / predicted / direct / reject / chain last hop).
  /// Region groups without an engine pool fall back to the
  /// group's stored selection.
  CurrentExit get _currentExit {
    final core.ExitPool? pool =
        widget.isPool ? widget.engine?.profile.poolById(_group.id) : null;
    if (pool != null && widget.engine != null) {
      return widget.engine!.currentExitOf(pool);
    }
    if (_group.selectedExitId.isEmpty) {
      return const CurrentExit(null, CurrentExitBasis.none);
    }
    for (final core.ProxyNode node
        in _controller?.allNodes ?? const <core.ProxyNode>[]) {
      if (node.id == _group.selectedExitId) {
        return CurrentExit(node, CurrentExitBasis.manual);
      }
    }
    return const CurrentExit(null, CurrentExitBasis.none);
  }

  /// 定位当前： expand paging to the current row, scroll it to
  /// the upper third and glow it. A search that hides the row is
  /// cleared (and said so); direct / reject / empty pools explain
  /// instead of locating a stand-in first row.
  Future<void> _locateCurrent(List<String> memberIds) async {
    final CurrentExit current = _currentExit;
    if (current.isDirect) {
      showSkySnackBar(
        context,
        context.pick('本池当前走直连，没有当前节点可定位',
            'This pool currently goes direct; no node to locate'),
      );
      return;
    }
    if (current.isReject) {
      showSkySnackBar(
        context,
        context.pick('本池当前为拦截，没有当前节点可定位',
            'This pool currently rejects traffic; no node to locate'),
      );
      return;
    }
    final String? nodeId = current.node?.id;
    if (nodeId == null || nodeId.isEmpty) {
      showSkySnackBar(
        context,
        context.pick('本池暂无当前节点（空池或尚未测速）',
            'No current node yet (empty pool or unmeasured)'),
      );
      return;
    }
    bool clearedSearch = false;
    List<ExitNode> members = _sortedMembers(memberIds);
    if (!members.any((ExitNode n) => n.id == nodeId)) {
      if (_query.isNotEmpty) {
        _query = '';
        _queryController.clear();
        clearedSearch = true;
        members = _sortedMembers(memberIds);
      }
    }
    final int index = members.indexWhere((ExitNode n) => n.id == nodeId);
    if (index < 0) {
      showSkySnackBar(
        context,
        context.pick('当前节点不在本池成员列表中',
            'The current node is not in this pool member list'),
      );
      return;
    }
    setState(() {
      if (_cap <= index) _cap = index + 1;
      _highlightId = nodeId;
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightId = null);
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await scrollRowIntoView(context, _rowKey(nodeId));
    if (!mounted) return;
    final bool excluded = _group.excludedIds.contains(nodeId);
    if (clearedSearch || excluded) {
      showSkySnackBar(
        context,
        excluded
            ? context.pick('当前节点已被排除出本池，已定位到它',
                'The current node is excluded from this pool; located it')
            : context.pick('已清除组内搜索并定位当前节点',
                'Cleared the in-pool search and located the current node'),
      );
    }
  }

  /// Sort drawer: 延迟 / 名称 / 地区， applied immediately, drawer
  /// stays open. Favorite pinning is always on (not a switch);
  /// the footer says so instead of the old inline 收藏置顶 text.
  void _openSortDrawer() {
    showFilterDrawer(
      context,
      title: '组内排序',
      footerNote: context.pick(
        '收藏节点始终置顶（全局收藏在仅本池收藏之前），排序只决定同层顺序。',
        'Favorites always stay pinned (global before pool-only); '
            'sort only orders within each layer.',
      ),
      sections: (BuildContext sheetContext) => <Widget>[
        StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final String mode in const <String>['延迟', '名称', '地区'])
                  DrawerOptionTile(
                    label: context.tr(mode),
                    selected: _sortMode == mode,
                    onTap: () {
                      if (_controller != null) {
                        _controller!.setPoolSortMode(_group.id, mode);
                      } else {
                        _localSortMode = mode;
                      }
                      sheetSetState(() {});
                      setState(() {});
                    },
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  /// Member list for display: favorites pinned to the top layer,
  /// then the pool's persisted sort mode （名称 / 地区 / 延迟）;
  /// excluded members sink below usable ones.
  List<ExitNode> _sortedMembers(List<String> ids) {
    final String q = _query.trim().toLowerCase();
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
    int byMode(ExitNode a, ExitNode b) => switch (_sortMode) {
          '名称' => a.name.compareTo(b.name),
          '地区' =>
            '${a.regionName}${a.name}'.compareTo('${b.regionName}${b.name}'),
          _ => (a.latencyMs <= 0 ? 1 << 30 : a.latencyMs)
              .compareTo(b.latencyMs <= 0 ? 1 << 30 : b.latencyMs),
        };
    // Favorite pinning layer: 全局+本池 > 全局 > 仅本池 > 普通.
    int favRank(ExitNode n) =>
        switch (_controller?.favoriteScopeOf(_group.id, n.id) ??
            FavoriteScope.none) {
          FavoriteScope.both => 0,
          FavoriteScope.global => 1,
          FavoriteScope.poolOnly => 2,
          FavoriteScope.none => 3,
        };
    members.sort((ExitNode a, ExitNode b) {
      final bool aExcluded = _group.excludedIds.contains(a.id);
      final bool bExcluded = _group.excludedIds.contains(b.id);
      if (aExcluded != bExcluded) return aExcluded ? 1 : -1;
      final int rank = favRank(a).compareTo(favRank(b));
      if (rank != 0) return rank;
      final int c = byMode(a, b);
      return c != 0 ? c : a.name.compareTo(b.name);
    });
    return members;
  }

  int get _healthyCount => _group.candidateIds
      .map(_nodeById)
      .where((ExitNode n) => n.latencyMs > 0 && n.score >= 70)
      .length;

  static String _favoriteScopeLabel(FavoriteScope scope) => switch (scope) {
        FavoriteScope.global => '全局收藏',
        FavoriteScope.poolOnly => '本池收藏',
        FavoriteScope.both => '全局+本池收藏',
        FavoriteScope.none => '',
      };

  /// Favorite scope picker for a pool member: 全局收藏 applies to
  /// every pool + the 全部收藏 filter; 仅本池收藏 pins only here.
  /// Both can be on at once; tapping a row toggles that scope.
  Future<void> _showFavoriteScopeMenu(ExitNode node) async {
    final AppController? controller = _controller;
    if (controller == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            final bool global = controller.isFavoriteNode(node.id);
            final bool poolOnly =
                controller.isPoolFavoriteNode(_group.id, node.id);
            Widget scopeTile({
              required Color color,
              required String title,
              required String subtitle,
              required bool value,
              required VoidCallback onTap,
            }) {
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.star, size: 20, color: color),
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
                  if (mounted) setState(() {});
                },
              );
            }

            final String scopeLabel = _favoriteScopeLabel(
                controller.favoriteScopeOf(_group.id, node.id));
            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.72,
                ),
                child: SingleChildScrollView(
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
                      Center(
                        child: Container(
                          width: 44,
                          height: 5,
                          decoration: BoxDecoration(
                            color: context.palette.borderStrong,
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Text(
                        context.tr('收藏作用域'),
                        style: AppText.of(context)
                            .pageTitle()
                            .copyWith(fontSize: AppType.metricLarge),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '${node.name} · 当前：'
                        '${scopeLabel.isEmpty ? '未收藏' : scopeLabel}',
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontSize: AppType.bodyCompact),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      scopeTile(
                        color: context.palette.warning,
                        title: '全局收藏（应用到全部）',
                        subtitle: '金色星标：每个池都置顶，并出现在「全部 → 全局收藏」',
                        value: global,
                        onTap: () {
                          controller.toggleFavoriteNode(node.id);
                          showSkySnackBar(
                            context,
                            controller.isFavoriteNode(node.id)
                                ? '${node.name} 已全局收藏，全部池置顶'
                                : '${node.name} 已取消全局收藏',
                          );
                        },
                      ),
                      scopeTile(
                        color: AppColors.accentViolet,
                        title: '仅本池收藏（${_group.name}）',
                        subtitle: '紫色星标：只在本池置顶，不影响其他池与全部页',
                        value: poolOnly,
                        onTap: () {
                          controller.togglePoolFavoriteNode(_group.id, node.id);
                          showSkySnackBar(
                            context,
                            controller.isPoolFavoriteNode(_group.id, node.id)
                                ? '${node.name} 已收藏到本池并置顶'
                                : '${node.name} 已取消本池收藏',
                          );
                        },
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Center(
                        child: TextButton(
                          style: TextButton.styleFrom(
                              minimumSize: const Size(0, 44)),
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(
                            context.tr('完成'),
                            style: AppText.of(context)
                                .body(context.palette.textSecondary),
                          ),
                        ),
                      ),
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

  /// SnackBar with an action （恢复自动）, longer window and
  /// floating placement above the bottom nav, like the proxy page.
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

  /// One member row: tap selects (manual pin), trailing button
  /// excludes/restores the node in the pool.
  Widget _memberRow(ExitNode node) {
    final bool excluded = _group.excludedIds.contains(node.id);
    return Opacity(
      opacity: excluded ? 0.45 : 1,
      child: LocateGlow(
        key: _rowKey(node.id),
        highlighted: _highlightId == node.id,
        child: Row(
          children: <Widget>[
            Expanded(
              child: _nodeRow(
                node,
                selected: node.id == _currentExit.node?.id,
                favoriteScope: _controller?.favoriteScopeOf(_group.id, node.id),
                onFavoriteTap: () => _showFavoriteScopeMenu(node),
                onTap: excluded
                    ? () => showSkySnackBar(context, '该节点已排除，先恢复再选择')
                    : () {
                        final bool wasAuto = _group.mode != '手动选择';
                        final String restoreLabel = _restoreLabel;
                        _applyMode('手动选择', pinNodeId: node.id);
                        if (wasAuto) {
                          _showActionSnackBar(
                            '已手动指定 ${node.name}，自动选择暂停',
                            actionLabel: restoreLabel,
                            onAction: _restoreAuto,
                          );
                        }
                      },
              ),
            ),
            if (widget.isPool && widget.engine != null)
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
                    _group.id,
                    node.id,
                    !excluded,
                  );
                  showSkySnackBar(
                    context,
                    excluded
                        ? '${node.name} 已恢复到本组'
                        : '${node.name} 已从本组排除（两页同步）',
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Rich member row, same look as the proxy page node row: flag
  /// badge, bold two-line name, protocol + latency capsule line,
  /// favorite star pinned to the top-left corner.
  Widget _nodeRow(
    ExitNode node, {
    required bool selected,
    required VoidCallback onTap,
    FavoriteScope? favoriteScope,
    VoidCallback? onFavoriteTap,
  }) {
    final String? detourName = widget.detourNameOf?.call(node);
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
          onLongPress: node.isInfo || widget.onNodeMenu == null
              ? null
              : () => widget.onNodeMenu!(node),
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
                          if (!node.isInfo &&
                              favoriteScope != null &&
                              favoriteScope != FavoriteScope.none)
                            TagChip(
                              label: _favoriteScopeLabel(favoriteScope),
                              color: favoriteScope == FavoriteScope.poolOnly
                                  ? AppColors.accentViolet
                                  : context.palette.warning,
                            ),
                          if (node.isInfo || node.isUnsupported)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s6,
                                vertical: AppSpacing.s1,
                              ),
                              decoration: BoxDecoration(
                                color: context.palette.warning
                                    .withValues(alpha: 0.14),
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                                border: Border.all(
                                  color: context.palette.warning
                                      .withValues(alpha: 0.45),
                                ),
                              ),
                              child: Text(
                                context.tr(node.isInfo ? '信息' : 'xhttp 不支持'),
                                style: TextStyle(
                                  color: context.palette.warning,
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
                                        '${detourName == null ? '' : ' · 经 $detourName 中转'}',
                            style: AppText.of(context)
                                .bodySmall()
                                .copyWith(fontSize: AppType.bodyCompact),
                          ),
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
                if (!node.isInfo && widget.onNodeMenu != null)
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
                    onPressed: () => widget.onNodeMenu!(node),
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
      FavoriteScope.global || FavoriteScope.both => context.palette.warning,
      FavoriteScope.none => context.palette.textMuted,
    };
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        row,
        Positioned(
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

  Widget _capsuleAction(IconData icon, String label, VoidCallback? onTap) {
    return Material(
      color: context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s14,
            vertical: AppSpacing.s9,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: context.palette.borderStrong),
          ),
          // No FittedBox: the label wraps at normal size when
          // the capsule is squeezed (320px / 2x / long EN)
          // instead of shrinking back to unreadable. Callers
          // place this in a Wrap / start-aligned Column, so
          // the Flexible text always has a bounded width.
          child: Row(
            mainAxisSize: MainAxisSize.min,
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
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _showMoreRow(int shown, int total) {
    if (shown >= total) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Center(
        child: TextButton.icon(
          onPressed: () => setState(() => _cap += _pageSize),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          ),
          icon: const Icon(Icons.expand_more, size: 18),
          label: Text(
            context.pick(
              '显示更多（已显示 $shown / $total）',
              'Show more ($shown / $total shown)',
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ExitGroup group = _group;
    final List<String> memberIds = group.allCandidateIds.isEmpty
        ? group.candidateIds
        : group.allCandidateIds;
    final String editLabel =
        widget.editLabel ?? (group.isChain ? '编辑代理链' : '编辑出口池');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (group.isChain) ...<Widget>[
          Text(
            '代理链 · ${group.chainIds.map((String id) => _nodeById(id).name).join(' → ')}'
            '（最后一跳为出口）',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.md),
        ] else ...<Widget>[
          _modeControl(),
          const SizedBox(height: AppSpacing.md),
        ],
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            _capsuleAction(Icons.edit_outlined, editLabel, widget.onEditPool),
            if (widget.onSpeedTestGroup != null)
              _capsuleAction(
                Icons.bolt_outlined,
                widget.speedTesting ? (widget.speedLabel ?? '测速中') : '测速本组',
                widget.speedTesting ? null : widget.onSpeedTestGroup,
              ),
            if (widget.isPool &&
                widget.engine != null &&
                group.policiesEnabled != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Text('启用策略', style: AppText.of(context).caption()),
                  ),
                  Switch(
                    value: group.policiesEnabled!,
                    onChanged: (bool v) =>
                        widget.engine!.setPoolPoliciesEnabled(group.id, v),
                  ),
                ],
              ),
          ],
        ),
        if (widget.isPool && group.policiesEnabled != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '关闭「启用策略」后，引用本池的 ${group.ruleCount} 条策略'
            '不参与匹配（出口池保留）',
            style: AppText.of(context).caption(),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        if (memberIds.isEmpty)
          Text(
            '组内暂无节点，点「$editLabel」添加。',
            style: AppText.of(context).caption(),
          )
        else ...<Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                context.pick(
                  '组内节点 · 健康 $_healthyCount/${group.candidateIds.length}',
                  'Members · healthy $_healthyCount/${group.candidateIds.length}',
                ),
                style: AppText.of(context).caption(),
              ),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  SummaryCapsule(
                    label: '${context.tr(_sortMode)} ★',
                    icon: Icons.swap_vert,
                    emphasised: _sortMode != '延迟',
                    onTap: _openSortDrawer,
                  ),
                  _capsuleAction(
                    Icons.my_location_outlined,
                    '定位当前',
                    () => _locateCurrent(memberIds),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _queryController,
            onChanged: (String v) => setState(() {
              _query = v;
              _cap = _pageSize;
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
          Builder(
            builder: (BuildContext context) {
              final List<ExitNode> members = _sortedMembers(memberIds);
              if (members.isEmpty) {
                return Text(
                  '没有匹配的节点',
                  style: AppText.of(context).caption(),
                );
              }
              final int shown = members.length < _cap ? members.length : _cap;
              return Column(
                children: <Widget>[
                  for (int i = 0; i < shown; i++) ...<Widget>[
                    _memberRow(members[i]),
                    if (i != members.length - 1)
                      const SizedBox(height: AppSpacing.sm),
                  ],
                  _showMoreRow(shown, members.length),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}
