import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/chain_hops.dart';
import '../../core/models.dart' as core;
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show AppSettings;
import '../../data/node_probe.dart';
import '../mock_data.dart';
import 'chain_hops_editor.dart';
import 'common_widgets.dart';
import 'node_picker.dart';
import 'pool_card.dart';
import 'pool_editor_sheet.dart' show inactiveDedicatedPoolDeletePlan;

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

/// The one ExitGroup adapter for a stored pool, shared by
/// 代理分组 / 策略出口池 / 首页其他路线 / 规则指定选节点 so
/// every surface feeds [PoolExpansionPanel] the same shape
/// (member counts, excluded ids, chain hops) instead of
/// hand-rolling a near-copy per page. The panel lists no
/// members; counts and the current selection are all it
/// reads from the group.
ExitGroup exitGroupForPool({
  required core.ExitPool pool,
  required List<core.ProxyNode> members,
  required List<core.ProxyNode> candidates,
  required String? selectedNodeId,
  int ruleCount = 0,
  bool? policiesEnabled,
  String purpose = '出口池',
}) {
  final Set<String> excluded = pool.excludedNodeIds.toSet();
  return ExitGroup(
    id: pool.id,
    name: pool.name,
    purpose: purpose,
    mode: poolModeLabelOf(pool.selectorType),
    candidateIds: members.map((core.ProxyNode n) => n.id).toList(),
    selectedExitId: selectedNodeId ?? '',
    ruleCount: ruleCount,
    description: '',
    allCandidateIds: candidates.map((core.ProxyNode n) => n.id).toList(),
    excludedIds: excluded
        .where((String id) => candidates.any((core.ProxyNode n) => n.id == id))
        .toList(),
    policiesEnabled: policiesEnabled,
    chainIds: pool.chainNodeIds,
  );
}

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
  final Set<String> seenIds = <String>{};
  final List<core.ProxyNode> coreNodes = <core.ProxyNode>[
    for (final ExitNode n in targets.where((ExitNode n) => n.isSelectableExit))
      if (seenIds.add(n.id) && coreById[n.id] != null) coreById[n.id]!,
  ];
  if (coreNodes.isEmpty) {
    showSkySnackBar(context, '暂无可测速的节点，先添加订阅吧');
    return;
  }
  onProgress?.call(0, coreNodes.length);
  // Manual / chain pools compile to selectors the kernel never
  // urltests: their 测速本池 is the explicit manual sweep
  // (borrowed urltest coverage + direct TCP for the rest),
  // which works connected instead of refusing.
  if (poolId != null &&
      engine != null &&
      engine.profile.poolById(poolId) != null &&
      !engine.isUrltestPool(poolId)) {
    final PoolProbeSummary summary = await engine.manualProbePool(poolId);
    onProgress?.call(coreNodes.length, coreNodes.length);
    if (!context.mounted) return;
    final Map<String, String> nameById = <String, String>{
      for (final ExitNode n in targets) n.id: n.name,
    };
    showSkySnackBar(
      context,
      poolProbeSummaryMessage(
        summary,
        poolName: scopeLabel,
        fastestName: summary.fastestNodeId == null
            ? null
            : nameById[summary.fastestNodeId],
        english: context.l10n.isEnglish,
      ),
    );
    return;
  }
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
      '$scopeLabel测速完成：可测的 ${results.length - unsupported} 个${viaUrltest ? '均未测通（超时/无报告）' : '均未连通'}'
      '${unsupported > 0 ? '（$unsupported 个 UDP 协议未连接时测不了，连接后经代理测）' : ''}'
      '${unmeasured > 0 ? '，$unmeasured 个不在自动池未测' : ''}',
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

/// Whether [pool] is the profile's default exit pool
/// (`finalPoolId`, not overridden by final-direct): unmatched
/// traffic exits through it, and the home 默认出口 card / orb /
/// network card all name it. One definition for the panel
/// capsule and the standard card's bottom action alike.
bool poolIsDefaultExit(core.RoutingProfile profile, core.ExitPool pool) =>
    profile.isDefaultExitPool(pool.id);

/// 设为默认出口 is offered only for a stored, non-exclusive
/// pool: a rule's exclusive pool serves that one rule and
/// must never silently become the unmatched-traffic exit.
bool poolCanSetDefaultExit(core.ExitPool pool) => !pool.isDedicatedPool;

/// Point the profile's final exit at [pool] and clear
/// final-direct, through [EngineController.applyProfile] —
/// the one profile-write path — so it persists, notifies
/// (home 默认出口 card, connection orb and network-exit card
/// all re-derive from `finalPoolId`) and hot-reloads the
/// kernel while connected. Shared by the panel capsule and
/// the standard card's bottom 设为默认出口 action, so both
/// write and report identically.
void setPoolAsDefaultExit(
  BuildContext context, {
  required EngineController engine,
  required core.ExitPool pool,
  required bool connected,
}) {
  if (poolIsDefaultExit(engine.profile, pool)) return;
  final profile = engine.profile;
  engine.applyProfile(
    profile.copyWith(
      finalPoolId: pool.id,
      finalDirect: false,
      // A stashed template becomes live as the default exit;
      // the live definition supersedes the stash entry.
      pools: profile.poolById(pool.id) == null
          ? <core.ExitPool>[...profile.pools, pool]
          : profile.pools,
      preservedBuiltinPools: <String, core.ExitPool>{
        for (final MapEntry<String, core.ExitPool> e
            in profile.preservedBuiltinPools.entries)
          if (e.key != pool.id) e.key: e.value,
      },
    ),
  );
  if (!context.mounted) return;
  showSkySnackBar(
    context,
    context.pick(
      '已设为默认出口：「${pool.name}」池，未命中规则的流量走它；'
          '首页默认出口、圆环与网络出口卡已同步'
          '${connected ? '，配置热重载中' : '，下次连接生效'}',
      'Default exit is now the "${pool.name}" pool; unmatched '
          'traffic uses it and home / orb / network card follow'
          '${connected ? ', hot-reloading' : ', applies on next connect'}',
    ),
  );
}

/// Pool-save feedback phrase for the member-count change
/// （定版：保存反馈报成员数变化，如 45→12；没变化提示原因）.
/// [beforeIds] is the member id set before the save (null =
/// newly created pool), [afterIds] the set after it, both in
/// the one member caliber (`EngineController.poolMembers`).
/// Same count with a different set says 增减相抵 (members were
/// swapped); the identical set says why nothing moved.
///
/// Membership follows the pool editor's 自动加入新节点 switch
/// in its filter area, and the phrase states the saved side:
/// on ([dynamic] true, `ExitPool.hasDynamicMembership`)
/// saves the filter condition, so future nodes matching it
/// join automatically and the count moves with them; off
/// saves only the currently checked nodes and new nodes
/// never join on their own. [beforeDynamic] names a switch
/// flip when it differs from [dynamic].
String poolSaveMemberPhrase({
  required Set<String>? beforeIds,
  required Set<String> afterIds,
  required bool dynamic,
  bool? beforeDynamic,
}) {
  final String mode = dynamic
      ? '自动加入新节点已开：保存筛选条件，符合条件的新节点以后自动加入'
      : '自动加入新节点已关：只保存当前勾选，新节点不会自动加入';
  final String converted = beforeDynamic == null || beforeDynamic == dynamic
      ? ''
      : dynamic
          ? '已打开自动加入新节点；'
          : '已关闭自动加入新节点；';
  if (beforeIds == null) {
    return '成员 ${afterIds.length} 个（新建）；$mode';
  }
  if (beforeIds.length != afterIds.length) {
    return '成员 ${beforeIds.length}→${afterIds.length} 个；$converted$mode';
  }
  final bool sameSet =
      beforeIds.length == afterIds.length && beforeIds.containsAll(afterIds);
  if (!sameSet) {
    return '成员数未变（${afterIds.length} 个）：增减相抵，成员已更换；'
        '$converted$mode';
  }
  return '成员数未变（${afterIds.length} 个）：本次未增减成员'
      '（只改了名称/模式/测速链接等）；$converted$mode';
}

/// Whether two pool definitions carry the same membership
/// definition (members / dynamic conditions / direct-reject
/// flags / probe URL), ignoring name, mode and pin. Rule
/// contexts use it to tell a pure node pick in the editor
/// (direct pin, no pool created) from a member edit (lands
/// on the rule's dedicated pool).
bool poolDefinitionUnchanged(core.ExitPool a, core.ExitPool b) {
  bool sameList(List<String> x, List<String> y) =>
      x.length == y.length &&
      x.asMap().entries.every((MapEntry<int, String> e) => y[e.key] == e.value);
  return sameList(a.nodeIds, b.nodeIds) &&
      sameList(a.regionFilter, b.regionFilter) &&
      sameList(a.excludedNodeIds, b.excludedNodeIds) &&
      sameList(a.sourceSubscriptionIds, b.sourceSubscriptionIds) &&
      sameList(a.protocolFilter, b.protocolFilter) &&
      sameList(a.nameKeywords, b.nameKeywords) &&
      sameList(a.nameExcludeKeywords, b.nameExcludeKeywords) &&
      a.excludeMultiplierAbove == b.excludeMultiplierAbove &&
      a.includeAll == b.includeAll &&
      a.includeDirect == b.includeDirect &&
      a.includeReject == b.includeReject &&
      a.urltestUrl == b.urltestUrl;
}

/// The one expanded-pool panel shared by 代理 → 分组 and
/// 策略 → 出口池: same mode control （自动 / 智能 / 手动 segmented

/// The one expanded-pool panel shared by 代理 → 分组，
/// 策略 → 出口池， 首页出口池 and the rule editor's pool
/// section: information + operations only （定版：池展开删
/// 节点列表，只留信息，选节点走编辑）. It states the current
/// selection / member count / health / mode / flow, carries
/// the mode control （自动 / 智能 / 手动 / 故障转移 / 负载均衡）,
/// the action capsules （编辑出口池 / 测速本池 / 设为默认出口）,
/// the 引用规则参与匹配 switch and the scope note — and no member
/// list: no search / sort / locate / paging / exclude rows,
/// and no tap-to-pin. Choosing or changing nodes, adding or
/// removing members and excluding nodes all go through
/// 编辑出口池 (the unified NodeTemplate edit mode in the
/// pool editor sheet), which the panel points at instead of
/// listing members. Deleting a pool likewise lives only
/// inside the pool editor sheet, never here.
class PoolExpansionPanel extends StatefulWidget {
  const PoolExpansionPanel({
    super.key,
    required this.group,
    required this.nodes,
    required this.isPool,
    required this.connected,
    this.onEditPool,
    this.controller,
    this.engine,
    this.onSpeedTestGroup,
    this.speedTesting = false,
    this.speedLabel,
    this.onGroupUpdated,
    this.selectionOverrideId,
    this.onSelectionOverride,
    this.draftPool,
    this.onDraftModeChanged,
    this.onDraftPoliciesEnabledChanged,
    this.embeddedInStandardCard = false,
  });

  final ExitGroup group;

  /// Every node the panel may need to resolve (current-node
  /// name / latency and the healthy count). Never listed.
  final List<ExitNode> nodes;

  /// True when [group] is a stored exit pool (engine writes,
  /// enable-policy control); false for region groups.
  final bool isPool;
  final bool connected;

  /// Opens the unified pool editor (or the chain editor on the
  /// proxy page for chain pools) — the one place nodes are
  /// chosen / changed for this pool.
  final VoidCallback? onEditPool;

  final AppController? controller;
  final EngineController? engine;

  /// 测速本池 action; capsule hidden when null.
  final VoidCallback? onSpeedTestGroup;
  final bool speedTesting;
  final String? speedLabel;

  /// Local view-model sync for pages keeping their own group list
  /// (region groups have no engine pool to notify through).
  final ValueChanged<ExitGroup>? onGroupUpdated;

  /// Rule-designated context （规则指定节点）: the information
  /// section names the rule's designated node (the save
  /// target) instead of the pool's current exit, and
  /// 设为默认出口 is never offered. Choosing a different node
  /// goes through [onEditPool] (the editor's manual mode is
  /// the direct single-node pin), never a list here.
  /// [onSelectionOverride] is retained as the marker that
  /// this is that context; the panel itself never calls it.
  final String? selectionOverrideId;
  final ValueChanged<String>? onSelectionOverride;

  /// True when this panel is the 内容 section of a standard
  /// pool card (`PoolStandardCard` / `ProxyStandardCard`)
  /// whose head summary already states 当前 / 成员 / 测速 and
  /// whose bottom bar carries 编辑 / 测速 / 设为默认出口
  /// (folded and expanded alike). The panel then repeats
  /// none of it: no current-node banner, no member/health
  /// recount and no edit / speed / set-default capsule row.
  /// The mode control, the policies switch, the scope note,
  /// the flow line and the edit-entry note stay.
  ///
  /// False (default) for standalone panels — picker sheets
  /// and the rule editor, where the banner is the only
  /// current indication and the capsules are the only edit /
  /// speed / set-default entries (right-aligned, same order).
  final bool embeddedInStandardCard;

  /// Exclusive-pool draft isolation: when [onDraftModeChanged]
  /// is wired (rule editor / 首页规则指定）, the mode segment
  /// edits a *draft copy* of the rule's exclusive pool (or of
  /// the selected template pool before the first clone):
  /// saving the rule writes the draft into the exclusive pool
  /// in place — same id, switching mode never adds a pool —
  /// or clones the template pool once when no exclusive pool
  /// exists yet. The template pool is never written by a rule
  /// save. [group.mode] must then carry the draft mode. The
  /// one exception is designating a single node: a manual pin
  /// (mode segment, or the editor's manual current pick
  /// reported by the caller) is a direct pin — the node
  /// itself is the target and no pool is created.
  ///
  /// 启用策略 is not a second truth in the rule editor: the
  /// caller feeds this rule's own enabled flag through
  /// [ExitGroup.policiesEnabled] and receives toggles through
  /// [onDraftPoliciesEnabledChanged] into that same flag, so
  /// the panel switch and the editor's 启用 switch always
  /// agree and only this rule is affected.
  ///
  /// All null = normal pool panel: the mode segment edits the
  /// pool itself — a template pool (affects only the template
  /// and the fallback exit; cloned exclusive pools do not
  /// follow) or a rule's exclusive pool (affects only that
  /// rule).
  final core.ExitPool? draftPool;
  final void Function(core.SelectorType type, String? selectedNodeId)?
      onDraftModeChanged;
  final ValueChanged<bool>? onDraftPoliciesEnabledChanged;

  @override
  State<PoolExpansionPanel> createState() => _PoolExpansionPanelState();
}

class _PoolExpansionPanelState extends State<PoolExpansionPanel> {
  /// Live latencies re-read from the shared store on revision
  /// moves: a sweep landing while the panel is open updates
  /// the current-node latency / healthy count in place.
  late List<ExitNode> _liveNodes;
  int _seenLatencyRevision = -1;

  void _onControllerChanged() {
    final AppController? controller = widget.controller;
    if (controller == null || !mounted) return;
    if (controller.latencyRevision == _seenLatencyRevision) return;
    _seenLatencyRevision = controller.latencyRevision;
    setState(() {
      _liveNodes = refreshExitNodeLatencies(_liveNodes, controller);
    });
  }

  @override
  void initState() {
    super.initState();
    _liveNodes = refreshExitNodeLatencies(widget.nodes, widget.controller);
    _seenLatencyRevision = widget.controller?.latencyRevision ?? -1;
    widget.controller?.addListener(_onControllerChanged);
    // Opening an auto pool with 未测速 members补测s this pool
    // once (debounced in the engine); manual pools never
    // auto-probe — their 测速本池 button is the explicit entry.
    if (widget.isPool) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.engine?.maybeProbePoolOnPickerOpen(_group.id);
      });
    }
  }

  @override
  void didUpdateWidget(PoolExpansionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller?.removeListener(_onControllerChanged);
      widget.controller?.addListener(_onControllerChanged);
      _seenLatencyRevision = widget.controller?.latencyRevision ?? -1;
    }
    if (!identical(widget.nodes, oldWidget.nodes)) {
      _liveNodes = refreshExitNodeLatencies(widget.nodes, widget.controller);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onControllerChanged);
    super.dispose();
  }

  ExitGroup get _group => widget.group;
  AppController? get _controller => widget.controller;

  /// True in the rule editor: the 启用策略 switch writes to
  /// the rule's own enabled flag, not a stored pool.
  bool get _isDraft => widget.onDraftPoliciesEnabledChanged != null;

  /// True when the mode segment edits a pool draft (rule
  /// editor / 首页规则指定） rather than the stored pool itself.
  bool get _isDraftMode => widget.onDraftModeChanged != null;

  /// Mode a direct manual pin returns to (the draft mode before
  /// the manual segment was tapped in this panel). The
  /// persisted per-pool last-auto preference belongs to the
  /// stored pool and is neither read nor written for a draft.
  String? _draftRestoreMode;

  ExitNode? _nodeByIdOrNull(String id) {
    for (final ExitNode node in _liveNodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  String _nodeName(String id) => _nodeByIdOrNull(id)?.name ?? '失效跳';

  // ------------------------------------------------------------------
  // Mode switching (one behaviour on both pages)
  // ------------------------------------------------------------------

  static const List<String> _modeSegments = <String>[
    '自动',
    '智能',
    '手动',
    '故障转移',
    '负载均衡',
  ];

  static String _segmentOfMode(String mode) => switch (mode) {
        '自动最优' => '自动',
        '智能选择' => '智能',
        '手动选择' => '手动',
        '故障转移' => '故障转移',
        '负载均衡' => '负载均衡',
        _ => '自动',
      };

  static String _modeOfSegment(String segment) => switch (segment) {
        '智能' => '智能选择',
        '手动' => '手动选择',
        '故障转移' => '故障转移',
        '负载均衡' => '负载均衡',
        _ => '自动最优',
      };

  /// Mode a manual pin returns to: the last non-manual mode
  /// remembered for this pool, else 自动.
  String get _restoreMode {
    if (_isDraftMode) return _draftRestoreMode ?? '自动最优';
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

  core.ExitPool? get _pool =>
      widget.draftPool ??
      (widget.isPool
          ? widget.engine?.profile.poolOrPreservedById(_group.id)
          : null);

  /// True for a stashed preset template (clone source kept out
  /// of the live pool list and off home): it has no live
  /// wiring, so selector writes go through upsertPool, which
  /// writes the edit back into the stash without resurrecting
  /// the template live.
  bool get _isStashedTemplate =>
      widget.isPool &&
      widget.draftPool == null &&
      (widget.engine?.profile.isPreservedTemplatePool(_group.id) ?? false);

  /// True when this stored pool is the profile's default exit
  /// pool (`finalPoolId`, not overridden by final-direct):
  /// unmatched traffic exits through it, and the home 默认出口
  /// card / orb / network card all name it.
  bool get _isDefaultPool {
    final EngineController? engine = widget.engine;
    final core.ExitPool? pool = _pool;
    if (engine == null || !widget.isPool || pool == null) return false;
    return poolIsDefaultExit(engine.profile, pool);
  }

  /// What editing this pool in place affects, for snackbars.
  /// The default-exit consequence is always spelled out, so
  /// editing a non-default pool never reads as moving the
  /// default exit (and editing the default pool never hides
  /// that unmatched traffic follows it): an exclusive pool
  /// only its owning rule, a non-default template pool only
  /// itself, the default pool itself plus the default exit.
  /// Cloned exclusive pools never follow template edits.
  String get _scopePhrase {
    final core.ExitPool? pool = _pool;
    if (pool != null && pool.isDedicatedPool) {
      return '只影响这条规则';
    }
    if (widget.isPool) {
      if (_isDefaultPool) {
        return '这是默认出口，未命中流量跟着变';
      }
      return '共用它的规则一起变';
    }
    return '影响使用本分组的 ${_group.ruleCount} 条规则';
  }

  /// 设为默认出口 is offered only for a stored, non-exclusive
  /// pool edited in place: a rule's exclusive pool serves
  /// that one rule and must never silently become the
  /// unmatched-traffic exit (the panel says so instead), and
  /// draft / rule-designated panels write to a draft or a
  /// direct pin, never to the profile's final exit.
  bool get _canSetDefaultExit {
    if (!widget.isPool || widget.engine == null) return false;
    if (_isDraft || _isDraftMode || widget.onSelectionOverride != null) {
      return false;
    }
    final core.ExitPool? pool = _pool;
    return pool != null && poolCanSetDefaultExit(pool);
  }

  bool get _isExclusivePool {
    final core.ExitPool? pool = _pool;
    return widget.isPool &&
        widget.engine != null &&
        !_isDraft &&
        !_isDraftMode &&
        widget.onSelectionOverride == null &&
        pool != null &&
        pool.isDedicatedPool;
  }

  /// 设为默认出口 via the shared [setPoolAsDefaultExit]
  /// (same write + report as the standard card's bottom
  /// action).
  void _setAsDefaultExit() {
    final EngineController? engine = widget.engine;
    final core.ExitPool? pool = _pool;
    if (engine == null || pool == null || _isDefaultPool) return;
    setPoolAsDefaultExit(
      context,
      engine: engine,
      pool: pool,
      connected: widget.connected,
    );
    if (mounted) setState(() {});
  }

  /// Current exit from the one engine resolver (manual pin /
  /// kernel / predicted / direct / reject / chain last hop).
  /// Region groups without an engine pool fall back to the
  /// group's stored selection.
  CurrentExit get _currentExit {
    // Rule-designated context: the information section names
    // the rule's designated node (the save target), while the
    // rest of the panel is the pool's standard information.
    if (widget.onSelectionOverride != null) {
      final String? id = widget.selectionOverrideId;
      if (id == core.kDirectMemberId) {
        return const CurrentExit(null, CurrentExitBasis.direct);
      }
      if (id == core.kRejectMemberId) {
        return const CurrentExit(null, CurrentExitBasis.reject);
      }
      for (final core.ProxyNode node
          in _controller?.allNodes ?? const <core.ProxyNode>[]) {
        if (node.id == id) {
          return CurrentExit(node, CurrentExitBasis.manual);
        }
      }
      return const CurrentExit(null, CurrentExitBasis.none);
    }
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

  int get _healthyCount => _group.candidateIds
      .map(_nodeByIdOrNull)
      .whereType<ExitNode>()
      .where((ExitNode n) => n.latencyMs > 0 && n.score >= 70)
      .length;

  void _applyMode(String mode) {
    // Chain pools have no selector (last hop is the exit):
    // mode edits are fake operations there.
    if (_group.isChain) return;
    if (mode == '手动选择') {
      if (_isDraftMode) {
        if (_group.mode != '手动选择') _draftRestoreMode = _group.mode;
      } else {
        _rememberLastAuto();
      }
    }
    // Switching mode never chooses a new node here: manual
    // pins the current exit as-is (changing which node is
    // pinned goes through 编辑出口池）, automatic modes keep
    // the current exit until the next probe round re-picks.
    String selectedId = _currentExit.node?.id ?? _group.selectedExitId;
    final List<String> candidateIds = _group.candidateIds;
    if (mode == '手动选择') {
      // A current DIRECT / REJECT exit is a real specification:
      // switching to manual keeps it instead of silently
      // re-pinning to the first proxy candidate.
      final CurrentExit current = _currentExit;
      if (current.isDirect && (_pool?.includeDirect ?? false)) {
        selectedId = core.kDirectMemberId;
      } else if (current.isReject && (_pool?.includeReject ?? false)) {
        selectedId = core.kRejectMemberId;
      } else if (!candidateIds.contains(selectedId) &&
          candidateIds.isNotEmpty) {
        // No current node to pin yet (unmeasured / empty
        // selection): pin the first candidate explicitly (the
        // user's mode tap is the choice) instead of saving an
        // empty pin the compiler silently defaults while the
        // UI reports 固定 with no name.
        selectedId = candidateIds.first;
      }
    }
    if (_isDraftMode) {
      // Draft mode: report into the caller's exclusive-pool
      // draft only — no engine pool write here. Saving the
      // rule writes the draft into the exclusive pool in
      // place; a manual pin is the direct-pin exception. The
      // parent rebuilds this panel from the updated draft.
      widget.onDraftModeChanged?.call(
        poolSelectorOfMode(mode),
        selectedId.isEmpty ? null : selectedId,
      );
      return;
    }
    if (widget.isPool && widget.engine != null) {
      if (_isStashedTemplate && _pool != null) {
        widget.engine!.upsertPool(_pool!.copyWith(
          selectorType: poolSelectorOfMode(mode),
          selectedNodeId: selectedId.isEmpty ? null : selectedId,
        ));
      } else {
        widget.engine!.setPoolSelector(
          _group.id,
          selectorType: poolSelectorOfMode(mode),
          selectedNodeId: selectedId.isEmpty ? null : selectedId,
        );
      }
    }
    if (selectedId.isNotEmpty) {
      _controller?.setGroupSelection(_group.id, selectedId);
    }
    widget.onGroupUpdated
        ?.call(_group.copyWith(mode: mode, selectedExitId: selectedId));
    // Switching mode does not force a sweep of every pool: the
    // hot-reloaded urltest group probes on its own cycle and the
    // panel keeps showing the most recent results until then
    // (or until the user taps 测速本池）. Forcing urlTestAll here
    // re-picked every other pool's exit as a side effect.
  }

  void _switchSegment(String segment) {
    final String mode = _modeOfSegment(segment);
    if (_group.mode == mode) return;
    if (mode == '手动选择' &&
        _group.candidateIds.isEmpty &&
        !(_pool?.includeDirect ?? false) &&
        !(_pool?.includeReject ?? false)) {
      showSkySnackBar(context, '该出口池暂无可用节点，无法切换手动');
      return;
    }
    _applyMode(mode);
    if (_isDraftMode) {
      showSkySnackBar(
        context,
        mode == '手动选择'
            ? context.pick(
                '已固定单节点',
                'Single node pinned directly: no new pool; the '
                    'rule pool is kept for switching back',
              )
            : context.pick(
                '模式已改为$mode，保存规则后生效',
                'Own-pool draft mode is now $mode; saving the rule '
                    'updates its own pool in place (no new pool), '
                    'the template pool is untouched',
              ),
      );
      return;
    }
    showSkySnackBar(
      context,
      switch (mode) {
        '手动选择' =>
          '「${_group.name}」池模式已切换为手动 · 固定 ${_currentExit.node?.name ?? (_group.candidateIds.isEmpty ? '' : _nodeName(_group.candidateIds.first))}'
              '（$_scopePhrase）'
              '${widget.connected ? '，配置热重载中' : '，下次连接生效'}',
        _ => '「${_group.name}」池模式已切换为$mode'
            '（$_scopePhrase）'
            '${widget.connected ? '，配置热重载中，沿用最近测速结果' : '，下次连接生效'}',
      },
    );
  }

  void _restoreAuto() {
    final String label = _restoreLabel;
    _applyMode(_restoreMode);
    if (_isDraftMode) {
      showSkySnackBar(
        context,
        context.pick(
          '已$label，保存规则后生效',
          'Own-pool draft restored; saving the rule updates its '
              'own pool in place, the template pool is untouched',
        ),
      );
      return;
    }
    showSkySnackBar(
      context,
      '「${_group.name}」池模式已$label'
      '（$_scopePhrase）'
      '${widget.connected ? '，配置热重载中，沿用最近测速结果' : '，下次连接生效'}',
    );
  }

  String get _modeNote {
    final core.SelectorType type = poolSelectorOfMode(_group.mode);
    final core.ExitPool? pool = _pool;
    final timing = pool != null && widget.engine != null
        ? widget.engine!.poolProbeTiming(pool)
        : null;
    final AppSettings? st = _controller?.settings;
    final Duration interval = timing?.interval ??
        switch (type) {
          core.SelectorType.smart => Duration(
              seconds: (st?.smartUrltestIntervalSeconds ?? 450)
                  .clamp(60, 3600)
                  .toInt()),
          core.SelectorType.failover => Duration(
              seconds: (st?.failoverCheckIntervalSeconds ?? 120)
                  .clamp(10, 3600)
                  .toInt()),
          core.SelectorType.loadBalance => Duration(
              seconds: (st?.loadBalanceCheckIntervalSeconds ?? 120)
                  .clamp(10, 3600)
                  .toInt()),
          _ => Duration(
              minutes: (st?.urltestIntervalMinutes ?? 15).clamp(1, 60).toInt()),
        };
    final int tolerance = timing?.toleranceMs ??
        switch (type) {
          core.SelectorType.smart =>
            (st?.smartUrltestToleranceMs ?? 100).clamp(0, 1000).toInt(),
          core.SelectorType.loadBalance =>
            (st?.loadBalanceToleranceMs ?? 50).clamp(0, 1000).toInt(),
          core.SelectorType.failover => 0,
          _ => (st?.urltestToleranceMs ?? 50).clamp(0, 1000).toInt(),
        };
    final String note = poolModeNote(
      context,
      type: type,
      interval: interval,
      toleranceMs: tolerance,
      manualFailoverEnabled: _manualFailoverEnabled,
    );
    // The scope consequence （共用改这里一起变 / 专属只影响
    // 对应规则 / 草稿保存后生效） is stated once, under the
    // action row in build — not again at the end of the mode
    // note (it used to read twice in one expanded panel, and
    // a third time on the strategy page).
    if (type == core.SelectorType.manual) {
      return '$note可点「$_restoreLabel」回到之前的自动模式。';
    }
    return '$note'
        '${widget.connected && !_isDraftMode ? '连接中切换将热重载，沿用最近测速结果。' : ''}';
  }

  /// The one global manual-fault-switching switch (same settings
  /// field as 首页出口卡 / 规则编辑 / 设置测速区）.
  bool get _manualFailoverEnabled =>
      _controller?.settings.manualFailoverEnabled ??
      widget.engine?.manualFailoverEnabled ??
      true;

  /// Five mode segments in one row （一行五档，定版）:
  /// 自动 / 智能 / 手动 / 故障转移 / 负载均衡排一行，段宽按
  /// 标签量测宽度分配（两字档窄、四字档宽）、段内边距收紧
  /// 到 xxs，手机卡内宽下每个标签都整行放得下。Only when
  /// the measured labels truly cannot all stay whole in one
  /// row — narrow screen, large text scale, or long English
  /// labels — does it fall back to 3 + 2 rows instead of
  /// wrapping or ellipsizing a label.
  Widget _modeSegmentsControl() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final String selected = _segmentOfMode(_group.mode);
        final TextStyle labelStyle = AppText.of(context).body().copyWith(
              fontSize: AppType.bodyCompact,
              fontWeight: FontWeight.w600,
            );
        final List<double> labelWidths = <double>[];
        for (final String option in _modeSegments) {
          final TextPainter painter = TextPainter(
            text: TextSpan(text: context.tr(option), style: labelStyle),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          labelWidths.add(painter.width);
          painter.dispose();
        }
        // Track padding (xs both sides) + every label whole
        // plus its xxs segment padding.
        final double oneRowWidth = AppSpacing.xs * 2 +
            labelWidths.fold<double>(
                0, (double sum, double w) => sum + w + AppSpacing.xxs * 2);
        if (constraints.maxWidth >= oneRowWidth) {
          return SegmentedCapsule(
            options: _modeSegments,
            selected: selected,
            onSelected: _switchSegment,
            segmentHorizontalPadding: AppSpacing.xxs,
            flexes: <int>[
              for (final double w in labelWidths) (w + AppSpacing.md).round(),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SegmentedCapsule(
              options: _modeSegments.sublist(0, 3),
              selected: selected,
              onSelected: _switchSegment,
            ),
            const SizedBox(height: AppSpacing.xs),
            SegmentedCapsule(
              options: _modeSegments.sublist(3),
              selected: selected,
              onSelected: _switchSegment,
            ),
          ],
        );
      },
    );
  }

  Widget _modeControl() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          widget.isPool || _isDraftMode
              ? context.pick('池模式', 'Pool mode')
              : context.pick('分组模式', 'Group mode'),
          style: AppText.of(context)
              .caption()
              .copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: AppSpacing.xs),
        _modeSegmentsControl(),
        const SizedBox(height: AppSpacing.sm),
        Text(_modeNote, style: AppText.of(context).caption()),
        if (_group.mode == '手动选择') ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          // 全局开关只留设置页，池卡只显示状态，不在每个
          // 手动池重复放一个全局开关（规则第 7 节）。
          Text(
            context.pick(
              '手动故障切换：${_manualFailoverEnabled ? '已开启' : '已关闭'}'
                  '（全局设置，在设置里改）',
              'Manual fault switching: '
                  '${_manualFailoverEnabled ? 'on' : 'off'} '
                  '(global setting, change it in Settings)',
            ),
            style: AppText.of(context).caption(),
          ),
          if (widget.isPool &&
              widget.engine?.latestManualFailoverForPool(_group.id) !=
                  null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              widget.engine!
                  .latestManualFailoverForPool(_group.id)!
                  .describe(english: context.l10n.isEnglish),
              key: const ValueKey<String>('manual-failover-event'),
              style: AppText.of(context)
                  .caption(context.palette.accentCyan)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          _capsuleAction(
            Icons.autorenew_outlined,
            _restoreLabel,
            _restoreAuto,
          ),
        ],
      ],
    );
  }

  // ------------------------------------------------------------------
  // Pool front chain （出口池链式代理入口，定版：池模式正下方一整行）
  // ------------------------------------------------------------------

  /// The 链式代理 entry shows only for a real stored pool
  /// edited in place: draft panels (rule editor / 首页规则
  /// 指定） write to a draft or a direct pin, so a front chain
  /// saved here would land on the stored pool behind the
  /// draft's back; a chain pool is itself a chain and keeps
  /// its original edit entry instead.
  bool get _showPoolChainEntry =>
      widget.isPool &&
      widget.engine != null &&
      widget.draftPool == null &&
      widget.onDraftModeChanged == null &&
      widget.onDraftPoliciesEnabledChanged == null &&
      widget.onSelectionOverride == null &&
      !_group.isChain &&
      _pool != null;

  /// Live path summary for this pool's front chain, precise
  /// to the node each pool hop currently dials through (the
  /// engine's current-exit resolver, same wording as the
  /// editor's path diagram); a pool that has not picked a
  /// node yet says 待选节点 instead of guessing. The tail
  /// names this pool's own current node the same way.
  String _poolChainPathSummary(
    core.ExitPool pool,
    List<core.ChainHop> hops,
  ) {
    final EngineController? engine = widget.engine;
    String? nodeNameOf(String? id) {
      if (id == null) return null;
      for (final core.ProxyNode node in _controller?.allNodes ??
          engine?.nodes ??
          const <core.ProxyNode>[]) {
        if (node.id == id) return node.name;
      }
      return null;
    }

    String currentNameOf(core.ExitPool hopPool) {
      final CurrentExit current = engine?.currentExitOf(hopPool) ??
          const CurrentExit(null, CurrentExitBasis.none);
      if (current.node != null) return current.node!.name;
      if (current.isDirect) return '直连';
      if (current.isReject) return '拦截';
      return '待选节点';
    }

    final List<String> segments = <String>['本机'];
    int concreteIndex = 0;
    for (final core.ChainHop hop in hops) {
      switch (hop.mode) {
        case core.ChainFrontMode.none:
          break;
        case core.ChainFrontMode.inherit:
          segments.add('出口自带前置（无）');
        case core.ChainFrontMode.node:
          concreteIndex++;
          final String? name = nodeNameOf(hop.nodeId);
          segments.add(
            name == null
                ? '第$concreteIndex跳 · 失效节点（已删除）'
                : '第$concreteIndex跳 · $name（指定节点）',
          );
        case core.ChainFrontMode.pool:
          concreteIndex++;
          final core.ExitPool? hopPool =
              engine?.profile.poolOrPreservedById(hop.poolId);
          if (hopPool == null) {
            segments.add('第$concreteIndex跳 · 失效池（已删除）');
          } else {
            final String current = currentNameOf(hopPool);
            segments.add(
              current == '待选节点'
                  ? '第$concreteIndex跳 · ${hopPool.name} · 待选节点'
                  : '第$concreteIndex跳 · $current（经过池「${hopPool.name}」）',
            );
          }
      }
    }
    if (concreteIndex == 0) segments.add('未添加跳');
    segments.add('出口「${pool.name}」· ${currentNameOf(pool)}');
    segments.add('目标');
    return segments.join(' → ');
  }

  /// Save [hops] as this pool's front chain (empty = off)
  /// through the one pool-write path and report the scope:
  /// a shared pool's chain is followed by every rule
  /// referencing it, a dedicated pool's only by its rule,
  /// the default pool's also by unmatched traffic
  /// ([_scopePhrase] wording, same as mode edits).
  void _savePoolChain(core.ExitPool pool, List<core.ChainHop> hops,
      {List<core.ChainHop>? undoHops}) {
    final EngineController? engine = widget.engine;
    if (engine == null) return;
    final String scope = _scopePhrase;
    engine.upsertPool(pool.copyWith(frontChainHops: hops));
    if (!mounted) return;
    setState(() {});
    if (hops.isEmpty && undoHops != null && undoHops.isNotEmpty) {
      showSkyUndoSnackBar(
        context,
        '「${pool.name}」链式代理已关闭，本池直连拨号（$scope）'
        '${widget.connected ? '，配置热重载中' : '，下次连接生效'}',
        onUndo: () {
          final core.ExitPool? current =
              engine.profile.poolOrPreservedById(pool.id);
          if (current != null) _savePoolChain(current, undoHops);
        },
      );
      return;
    }
    showSkySnackBar(
      context,
      hops.isEmpty
          ? '「${pool.name}」链式代理已关闭，本池直连拨号（$scope）'
              '${widget.connected ? '，配置热重载中' : '，下次连接生效'}'
          : '「${pool.name}」链式代理已保存：'
              '${_poolChainPathSummary(pool, hops)}（$scope）'
              '${widget.connected ? '，配置热重载中' : '，下次连接生效'}',
    );
  }

  /// Chain editor sheet: the same shared [ChainHopsEditor]
  /// as the rule editor, opened with the chain already on
  /// (from the entry switch or 编辑链）. Cancelling saves
  /// nothing — a chain that was off stays off. Saving
  /// validates with [chainHopsError] first and blocks in
  /// place with the reason, exactly like the node upstream
  /// sheet; this pool itself is barred as a hop
  /// ([ChainHopsEditor.exitPoolId]) so it cannot front
  /// itself into a loop.
  Future<void> _openPoolChainEditor(core.ExitPool pool) async {
    final EngineController? engine = widget.engine;
    if (engine == null) return;
    final List<core.ExitPool> pools = engine.profile.pools;
    List<core.ProxyNode> membersOf(core.ExitPool p) => engine.poolMembers(p);
    // Candidates from the same node set the compiler receives
    // (enabled sources, hidden nodes out), like _pickDetour;
    // stored-hop labels still resolve against allNodes so a
    // stale hop can be named in the notice.
    final List<core.ProxyNode> nodes =
        _controller?.visibleNodes ?? engine.nodes;
    core.ProxyNode? nodeById(String? id) {
      if (id == null) return null;
      for (final core.ProxyNode node in _controller?.allNodes ?? engine.nodes) {
        if (node.id == id) return node;
      }
      return null;
    }

    final ({List<core.ChainHop> hops, String? notice}) sanitized =
        sanitizeChainHops(
      pool.frontChainHops,
      pools: pools,
      exitPoolId: pool.id,
      membersOf: membersOf,
      nodeById: nodeById,
      nodeCandidates: chainNodeCandidates(nodes),
    );
    bool chainOn = true;
    List<core.ChainHop> hops = sanitized.hops;
    String? error;
    final String scope = _scopePhrase;
    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.88,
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
                        Text(
                          context.pick(
                            '链式代理 · 「${pool.name}」池',
                            'Chain proxy · "${pool.name}" pool',
                          ),
                          style: AppText.of(context)
                              .pageTitle()
                              .copyWith(fontSize: AppType.metricLarge),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '流量先经各跳再到「${pool.name}」池（$scope）；'
                          '同一节点/池不能重复成环，本池不能当自己的前置，'
                          '失效的跳保存前会拦下说明。',
                          style: AppText.of(context)
                              .bodySmall()
                              .copyWith(fontSize: AppType.bodyCompact),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        ChainHopsEditor(
                          enabled: chainOn,
                          onEnabledChanged: (bool v) =>
                              setSheetState(() => chainOn = v),
                          hops: hops,
                          onHopsChanged: (List<core.ChainHop> v) =>
                              setSheetState(() => hops = v),
                          pools: pools,
                          membersOf: membersOf,
                          nodes: nodes,
                          exitLabel: pool.name,
                          exitPoolId: pool.id,
                          selfFrontNames: const <String>[],
                          offSubtitle: '关：本池直连拨号，不经任何前置跳。',
                          controller: _controller,
                          latencyOf: _controller == null
                              ? null
                              : (String id) => _controller!.latencyOf(id),
                          initialNotice: sanitized.notice,
                          poolCurrentExitNameOf: (core.ExitPool p) =>
                              engine.currentExitOf(p).node?.name,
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
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            TextButton(
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 44),
                              ),
                              onPressed: () => Navigator.of(context).pop(false),
                              child: Text(context.tr('取消')),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            FilledButton(
                              onPressed: () {
                                if (chainOn) {
                                  final String? chainError = chainHopsError(
                                    hops,
                                    pools: pools,
                                    exitPoolId: pool.id,
                                    membersOf: membersOf,
                                    nodeById: nodeById,
                                    nodeCandidates: chainNodeCandidates(nodes),
                                  );
                                  if (chainError != null) {
                                    setSheetState(() => error = chainError);
                                    return;
                                  }
                                }
                                Navigator.of(context).pop(true);
                              },
                              child: Text(context.tr('保存')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    if (saved != true || !mounted) return;
    // Re-read the stored pool: it may have been edited while
    // the sheet was open, and only the chain is ours to write.
    // A pool deleted meanwhile is not resurrected by saving.
    final core.ExitPool? current = engine.profile.poolOrPreservedById(pool.id);
    if (current == null) {
      showSkySnackBar(context, '「${pool.name}」池已被删除，链式代理未保存');
      return;
    }
    _savePoolChain(
      current,
      chainOn ? hops : const <core.ChainHop>[],
    );
  }

  /// The one-row 链式代理 entry under 池模式 （定版）: title +
  /// one-line scope note + switch; when on, the live path
  /// summary and 编辑链 unfold below it. Switching on opens
  /// the editor sheet (cancel keeps it off); switching off
  /// clears the stored hops at once and says so.
  Widget _poolChainEntry() {
    final core.ExitPool pool = _pool!;
    final bool on = pool.frontChainHops.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.pick('链式代理', 'Chain proxy'),
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    context.pick(
                      '开后流量先经各跳再到本池，关时本池直连拨号'
                          '（$_scopePhrase）。',
                      'When on, traffic reaches this pool through '
                          'the hops first; off dials direct.',
                    ),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            Switch(
              key: const ValueKey<String>('pool-panel-front-chain-switch'),
              value: on,
              onChanged: (bool v) {
                if (v) {
                  _openPoolChainEditor(pool);
                } else {
                  _savePoolChain(pool, const <core.ChainHop>[],
                      undoHops: pool.frontChainHops);
                }
              },
            ),
          ],
        ),
        if (on) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            _poolChainPathSummary(pool, pool.frontChainHops),
            key: const ValueKey<String>('pool-panel-front-chain-path'),
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.sm),
          KeyedSubtree(
            key: const ValueKey<String>('pool-panel-front-chain-edit'),
            child: _capsuleAction(
              Icons.account_tree_outlined,
              '编辑链',
              () => _openPoolChainEditor(pool),
            ),
          ),
        ],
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

  /// Current-selection information banner (standalone panels
  /// only; embedded cards state the current node in their
  /// summary): current node name + basis （手动固定 / 内核当前
  /// 选择 / 预计 …) + protocol/latency. Information only —
  /// no locate button and no tap-to-pin; changing the node
  /// goes through 编辑出口池.
  Widget _currentNodeBanner() {
    final CurrentExit current = _currentExit;
    final String? nodeId = current.node?.id;
    final ExitNode? node =
        nodeId == null || nodeId.isEmpty ? null : _nodeByIdOrNull(nodeId);
    final String basis = switch (current.basis) {
      CurrentExitBasis.manual => context.pick('手动固定', 'Manual pin'),
      CurrentExitBasis.kernel => context.pick('内核当前选择', 'Kernel selection'),
      CurrentExitBasis.lastKernel =>
        context.pick('上次内核选择', 'Last kernel selection'),
      CurrentExitBasis.predicted => context.pick('预计', 'Predicted'),
      CurrentExitBasis.direct => context.pick('直连', 'Direct'),
      CurrentExitBasis.reject => context.pick('拦截', 'Reject'),
      CurrentExitBasis.chainLastHop => context.pick('代理链末跳', 'Chain last hop'),
      CurrentExitBasis.none => context.pick('暂无成员', 'No members'),
    };
    return CurrentNodeBanner(
      title: context.pick('本池当前节点', 'This pool\'s current node'),
      node: node,
      emptyText: current.isDirect
          ? context.pick('直连（本池无当前节点）', 'Direct (no current node)')
          : current.isReject
              ? context.pick('拦截（本池无当前节点）', 'Reject (no current node)')
              : context.pick('本池暂无当前节点', 'No current node yet'),
      subtitle: node != null
          ? '$basis · ${node.protocol} · ${node.latencyLabel}'
          : (current.isDirect || current.isReject ? basis : null),
      locateLabel: context.pick('定位当前', 'Locate current'),
      onLocate: null,
    );
  }

  /// 影响范围只在池设置区顶说一次（规则第 7 节）。
  String get _scopeNote {
    if (_isDraft || _isDraftMode) {
      return context.pick('保存规则后生效。', 'Applies when the rule is saved.');
    }
    final core.ExitPool? pool = _pool;
    if (pool == null) {
      return context.pick(
        '编辑成员 / 排除 / 模式会影响使用本分组的 ${_group.ruleCount} 条规则。',
        'Editing members, exclusions or mode affects the '
            '${_group.ruleCount} rules using this group.',
      );
    }
    if (pool.isDedicatedPool) {
      return context.pick(
          '专属出口：只影响对应规则。', 'Dedicated exit: affects only its rule.');
    }
    final int refs = widget.engine?.profile.policiesUsingPool(pool.id).length ??
        _group.ruleCount;
    return context.pick(
      '共用出口：这里的修改会影响引用它的 $refs 条规则。'
          '${_isDefaultPool ? '它还是默认出口，未命中规则的流量也走它。' : ''}',
      'Shared exit: changes here affect the $refs rules using it.'
          '${_isDefaultPool ? ' It is also the default exit.' : ''}',
    );
  }

  /// 实际走向只留一条精确路径：开链时链入口下已有完整路径，
  /// 这里返回 null 不重复；没选出节点写「待选节点」。
  String? get _actualFlowLine {
    final ExitGroup group = _group;
    if (group.isChain) {
      final String hops = group.chainIds.isEmpty
          ? '暂无跳'
          : group.chainIds.map(_nodeName).join(' → ');
      return context.pick(
        '实际走向：本机 → $hops → 目标（最后一跳为出口）',
        'Actual flow: this device → $hops → target (last hop exits)',
      );
    }
    final core.ExitPool? pool = _pool;
    if (pool != null && pool.frontChainHops.isNotEmpty) return null;
    final CurrentExit current = _currentExit;
    final String node = current.node?.name ??
        (current.isDirect
            ? '直连'
            : current.isReject
                ? '拦截'
                : group.candidateIds.isEmpty
                    ? '暂无节点'
                    : '待选节点');
    return context.pick(
      '实际走向：本机 → $node → 目标',
      'Actual flow: this device → $node → target',
    );
  }

  /// 异常排前面：无成员 / 未被使用 / 停用 / 链失效跳，
  /// 正常池不显示、不占高。
  String? get _anomalyLine {
    final ExitGroup group = _group;
    if (group.isChain &&
        group.chainIds.any((String id) => _nodeByIdOrNull(id) == null)) {
      return '代理链有失效跳，整条链不可用；点「编辑」换跳。';
    }
    if (!group.isChain && group.candidateIds.isEmpty) {
      return '池内暂无节点，点「编辑」添加。';
    }
    final core.ExitPool? pool = _pool;
    final profile = widget.engine?.profile;
    if (pool != null && profile != null && !_isDraft && !_isDraftMode) {
      if (profile.isUnusedPool(pool)) {
        return '没有规则引用本池，可在「引用与管理」删除未被使用池。';
      }
      if (profile.isPoolInactive(pool)) {
        return '本池已停用（规则已关闭或已不使用该池），可在「引用与管理」删除停用池。';
      }
    }
    return null;
  }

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

  bool get _showHomeRow =>
      widget.embeddedInStandardCard &&
      widget.isPool &&
      widget.engine != null &&
      widget.draftPool == null &&
      widget.onDraftModeChanged == null &&
      widget.onDraftPoliciesEnabledChanged == null &&
      widget.onSelectionOverride == null &&
      _pool != null;

  Widget _showOnHomeRow() {
    final core.ExitPool pool = _pool!;
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.pick('显示在首页', 'Show on home'),
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                context.pick(
                  '开：在首页其他路线里显示这个池。关：首页不重复显示，'
                      '池和规则都不受影响；默认出口卡不受此开关影响。',
                  'On: shown under other routes on home; off: not '
                      'repeated on home, pool and rules unaffected; '
                      'the default-exit card ignores this switch.',
                ),
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        Switch(
          key: ValueKey<String>('show-on-home-${pool.id}'),
          value: pool.showOnHome,
          onChanged: (bool value) {
            _writePool(pool.copyWith(showOnHome: value));
            if (mounted) setState(() {});
            showSkySnackBar(
              context,
              value
                  ? '「${pool.name}」已显示在首页其他路线'
                  : _isDefaultPool
                      ? '已关闭首页其他路线显示，默认出口卡不受影响'
                      : '已关闭首页显示，池和规则不受影响',
            );
          },
        ),
      ],
    );
  }

  /// 引用本池的规则参与匹配：写清已启用几条 / 部分启用，
  /// 拨动是全部启用/关闭并可撤销（恢复拨动前混合状态）。
  /// 规则编辑草稿里仍是本规则自己的「启用策略」开关。
  Widget _policiesRow() {
    final ExitGroup group = _group;
    if (_isDraft) {
      return Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('启用策略',
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600)),
                Text(
                  '与规则编辑器下方「启用」是同一开关，只作用于本规则',
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
          ),
          Switch(
            key: const ValueKey<String>('pool-panel-policies-enabled'),
            value: group.policiesEnabled!,
            onChanged: (bool v) =>
                widget.onDraftPoliciesEnabledChanged?.call(v),
          ),
        ],
      );
    }
    final List<core.FlowPolicy> bound =
        widget.engine?.profile.policiesUsingPool(group.id) ??
            const <core.FlowPolicy>[];
    final int enabled = bound.where((core.FlowPolicy p) => p.enabled).length;
    final bool partial = enabled > 0 && enabled < bound.length;
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.pick('引用本池的规则参与匹配', 'Rules using this pool match'),
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                bound.isEmpty
                    ? '暂无规则引用本池'
                    : '已启用 $enabled/${bound.length}'
                        '${partial ? ' · 部分启用' : ''}'
                        '；拨动将全部${enabled == bound.length ? '关闭' : '启用'}，'
                        '出口池保留',
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        Switch(
          key: const ValueKey<String>('pool-panel-policies-enabled'),
          value: group.policiesEnabled!,
          onChanged: (bool v) {
            final EngineController engine = widget.engine!;
            final core.RoutingProfile before = engine.profile;
            engine.setPoolPoliciesEnabled(group.id, v);
            if (mounted) setState(() {});
            showSkyUndoSnackBar(
              context,
              v
                  ? '引用「${group.name}」的 ${bound.length} 条规则已全部启用'
                  : '引用「${group.name}」的 ${bound.length} 条规则已全部关闭，不参与匹配（出口池保留）',
              onUndo: () => engine.applyProfile(before),
            );
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ExitGroup group = _group;
    final List<String> memberIds = group.allCandidateIds.isEmpty
        ? group.candidateIds
        : group.allCandidateIds;
    const String editLabel = '编辑';
    final bool embedded = widget.embeddedInStandardCard;
    final bool showPoliciesSwitch = widget.isPool &&
        (widget.engine != null ||
            widget.onDraftPoliciesEnabledChanged != null) &&
        group.policiesEnabled != null;
    final bool showCapsules = !embedded &&
        (widget.onEditPool != null ||
            widget.onSpeedTestGroup != null ||
            _canSetDefaultExit);
    final String? anomaly = _anomalyLine;
    final String? flow = _actualFlowLine;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (anomaly != null) ...<Widget>[
          Text(
            anomaly,
            style: AppText.of(context)
                .caption(context.palette.warning)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        // 影响范围区顶说一次。
        if (widget.isPool) ...<Widget>[
          Text(_scopeNote, style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.md),
        ],
        if (group.isChain) ...<Widget>[
          if (flow != null) ...<Widget>[
            Text(flow, style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xs),
          ],
          Text(
            '任一跳失败，整条链断开，不会自动跳过。',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.md),
        ] else ...<Widget>[
          _modeControl(),
          const SizedBox(height: AppSpacing.md),
          if (_showPoolChainEntry) ...<Widget>[
            _poolChainEntry(),
            const SizedBox(height: AppSpacing.md),
          ],
          if (flow != null) ...<Widget>[
            Text(flow, style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.md),
          ],
        ],
        if (showPoliciesSwitch) ...<Widget>[
          _policiesRow(),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_showHomeRow) ...<Widget>[
          _showOnHomeRow(),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_isExclusivePool) ...<Widget>[
          Text(
            context.pick(
              '专属出口不能设默认出口，去共用出口改。',
              'A rule pool serves only its rule and cannot become '
                  'the default exit; set that on a template pool.',
            ),
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        // Standalone panel capsules (picker sheets / rule
        // editor); embedded cards carry them in the bottom bar.
        if (showCapsules)
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (widget.onEditPool != null)
                  _capsuleAction(
                      Icons.edit_outlined, editLabel, widget.onEditPool),
                if (widget.onSpeedTestGroup != null)
                  _capsuleAction(
                    Icons.bolt_outlined,
                    widget.speedTesting ? (widget.speedLabel ?? '测速中') : '测速本池',
                    widget.speedTesting ? null : widget.onSpeedTestGroup,
                  ),
                if (_canSetDefaultExit)
                  _capsuleAction(
                    _isDefaultPool
                        ? Icons.check_circle_outline
                        : Icons.outlined_flag_outlined,
                    _isDefaultPool ? '已是默认出口' : '设为默认出口',
                    _isDefaultPool ? null : _setAsDefaultExit,
                  ),
              ],
            ),
          ),
        if (!embedded) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _currentNodeBanner(),
          const SizedBox(height: AppSpacing.sm),
          Text(
            memberIds.isEmpty
                ? context.pick('成员 0 个', 'Members: 0')
                : context.pick(
                    '成员 ${memberIds.length} 个 · 健康 $_healthyCount/${group.candidateIds.length}'
                        '${group.excludedIds.isEmpty ? '' : ' · 已排除 ${group.excludedIds.length}'}',
                    'Members: ${memberIds.length} · healthy '
                        '$_healthyCount/${group.candidateIds.length}'
                        '${group.excludedIds.isEmpty ? '' : ' · excluded ${group.excludedIds.length}'}',
                  ),
            style: AppText.of(context).caption(),
          ),
        ],
      ],
    );
  }
}

/// 「引用与管理」段共用组件（滚动卡规则第 7 节）：同一个池
/// 在首页 / 策略 / 代理展开完全一致，不再三页各拼操作段。
/// 使用本池的规则默认折叠、展开后每行直接剥离专属（不套
/// 第二层折叠）；改共用、删除停用池 / 未被使用池 / 代理链
/// 都在这里。重命名只在「编辑」里一处，这里不重复入口；
/// 代理链失败说明在池设置段一行，这里不放提醒大卡与禁用
/// 假开关。所有写入走引擎真路径，删除/剥离/改共用先确认、
/// 后核对，不假报成功。
class PoolExpandedManagement extends StatefulWidget {
  const PoolExpandedManagement({
    super.key,
    required this.poolId,
    required this.engine,
  });

  final String poolId;
  final EngineController engine;

  @override
  State<PoolExpandedManagement> createState() => _PoolExpandedManagementState();
}

class _PoolExpandedManagementState extends State<PoolExpandedManagement> {
  bool _sharedRulesExpanded = false;

  EngineController get _engine => widget.engine;
  core.ExitPool? get _pool =>
      _engine.profile.poolOrPreservedById(widget.poolId);

  Future<bool> _confirm(
    String title,
    String body, {
    String confirmLabel = '确认切换',
    bool danger = false,
    Key? confirmKey,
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
                key: confirmKey,
                onPressed: () => Navigator.of(context).pop(true),
                style: danger
                    ? FilledButton.styleFrom(
                        backgroundColor: context.palette.danger)
                    : null,
                child: Text(confirmLabel),
              ),
            ],
          ),
        ) ??
        false;
  }

  Widget _action(String label, VoidCallback? onTap, {bool danger = false}) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s14),
        foregroundColor: danger ? context.palette.danger : null,
      ),
      child: Text(context.tr(label)),
    );
  }

  Future<void> _detach(core.ExitPool pool, core.FlowPolicy policy) async {
    final bool ok = await _confirm(
      '剥离为专属出口？',
      '规则「${policy.name}」将克隆一份共用池「${pool.name}」'
          '成为它的专属出口，成员与模式不变；之后改它不影响'
          '仍共用本池的其他规则。',
      confirmLabel: '剥离专属',
    );
    if (!ok || !mounted) return;
    _engine.detachPolicyFromSharedPool(policy.id);
    core.FlowPolicy? after;
    for (final core.FlowPolicy p in _engine.profile.policies) {
      if (p.id == policy.id) after = p;
    }
    final core.ExitPool? boundPool =
        after == null ? null : _engine.profile.poolById(after.poolId);
    final bool done = after != null &&
        !after.sharedExit &&
        !after.hasDirectPin &&
        boundPool != null &&
        boundPool.id != pool.id &&
        boundPool.isDedicatedPool;
    if (mounted) setState(() {});
    showSkySnackBar(
      context,
      done
          ? '规则「${policy.name}」已剥离为专属出口「${boundPool.name}」，'
              '其他共用规则不受影响'
          : '剥离失败：规则「${policy.name}」仍共用本池，未改动',
    );
  }

  Future<bool> _deleteInactive(core.ExitPool pool) async {
    if (_engine.profile.finalPoolId == pool.id) {
      showSkySnackBar(context, '删除失败：该池仍是全局兜底保留引用，先到策略页改兜底，未改动');
      return false;
    }
    final plan = inactiveDedicatedPoolDeletePlan(
      profile: _engine.profile,
      poolId: pool.id,
    );
    if (plan == null) {
      showSkySnackBar(context, '删除失败：该池仍被启用规则、全局兜底或暂存场景绑定引用，未改动');
      return false;
    }
    final bool confirmed = await _confirm(
      '删除停用池「${pool.name}」？',
      '${plan.impacts.map((String i) => '· $i').join('\n')}\n'
          '规则本身不删除，当前流量不受影响（规则已关闭或不走该池）。',
      confirmLabel: '删除',
      danger: true,
    );
    if (!confirmed || !mounted) return false;
    final core.RoutingProfile before = _engine.profile;
    final freshPlan = before.finalPoolId == pool.id
        ? null
        : inactiveDedicatedPoolDeletePlan(profile: before, poolId: pool.id);
    if (freshPlan == null) {
      showSkySnackBar(context, '删除失败：该池状态已变化（可能已被重新启用或引用），未改动');
      return false;
    }
    _engine.applyProfile(freshPlan.profile);
    final core.RoutingProfile after = _engine.profile;
    final bool gone = after.poolById(pool.id) == null &&
        after.policies.every((core.FlowPolicy p) =>
            p.poolId != pool.id &&
            p.fallbackPoolId != pool.id &&
            !p.hopPoolIds.contains(pool.id));
    if (!gone) {
      showSkySnackBar(context, '删除失败：池「${pool.name}」仍存在或仍被规则引用，请刷新后重试');
      return false;
    }
    showSkyUndoSnackBar(
      context,
      '停用池「${pool.name}」已删除，规则绑定已同步解除',
      onUndo: () => _engine.applyProfile(before),
    );
    return true;
  }

  List<String> _chainReferences(core.ExitPool pool) {
    final core.RoutingProfile profile = _engine.profile;
    return <String>[
      if (profile.finalPoolId == pool.id) '全局兜底（默认出口）仍指向它，先到策略页改兜底',
      for (final core.FlowPolicy pol in profile.policies)
        if (pol.enabled && pol.poolId == pool.id) '启用规则「${pol.name}」走它',
      for (final core.FlowPolicy pol in profile.policies)
        if (pol.fallbackPoolId == pool.id) '规则「${pol.name}」的失败兜底指向它',
      for (final core.FlowPolicy pol in profile.policies)
        if (pol.hopPoolIds.contains(pool.id)) '规则「${pol.name}」的链跳用它',
      if (profile.preservedReferencedPoolIds.contains(pool.id)) '暂存场景/模板绑定仍引用它',
    ];
  }

  Future<void> _deleteChain(core.ExitPool pool) async {
    if (_engine.profile.isPoolInactive(pool) &&
        inactiveDedicatedPoolDeletePlan(
                profile: _engine.profile, poolId: pool.id) !=
            null) {
      await _deleteInactive(pool);
      return;
    }
    final List<String> refs = _chainReferences(pool);
    if (refs.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text('不能删除代理链「${pool.name}」'),
          content: Text(
            '它仍被引用，删除会让引用方无出口，未改动：\n'
            '${refs.map((String r) => '· $r').join('\n')}\n'
            '先解除这些引用，再回来删除。',
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    final bool confirmed = await _confirm(
      '删除代理链「${pool.name}」？',
      '没有规则或兜底引用它。删除后链的跳序配置一并移除，节点本身不删除。',
      confirmLabel: '删除',
      danger: true,
      confirmKey: ValueKey<String>('chain-pool-delete-confirm-${pool.id}'),
    );
    if (!confirmed || !mounted) return;
    if (_chainReferences(pool).isNotEmpty) {
      showSkySnackBar(context, '删除失败：它刚被引用，未改动');
      return;
    }
    final bool done = _engine.deletePool(pool.id);
    final bool gone = _engine.profile.poolById(pool.id) == null;
    showSkySnackBar(
      context,
      done && gone ? '代理链「${pool.name}」已删除' : '删除失败：它仍被引用，未改动',
    );
  }

  Widget _sharedRules(core.ExitPool pool, List<core.FlowPolicy> bound) {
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
            onTap: () =>
                setState(() => _sharedRulesExpanded = !_sharedRulesExpanded),
            borderRadius: BorderRadius.circular(AppRadius.seg),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: <Widget>[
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
                          '剥离后该规则复制一份专属池，其他共用规则不受影响',
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _sharedRulesExpanded
                        ? Icons.expand_less
                        : Icons.expand_more,
                    color: context.palette.textMuted,
                  ),
                ],
              ),
            ),
          ),
          if (_sharedRulesExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md, 0, AppSpacing.md, AppSpacing.md),
              child: bound.isEmpty
                  ? Text('暂无规则使用本池；新建规则选共用出口时可选择它。',
                      style: AppText.of(context).caption())
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        for (int i = 0; i < bound.length; i++) ...<Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '${bound[i].name} · '
                                  '${bound[i].enabled ? '已启用' : '已关闭'}'
                                  '${bound[i].action.type == core.FlowActionType.route ? '' : ' · 非路由规则，仅保留引用'}',
                                  style: AppText.of(context)
                                      .bodySmall(context.palette.textPrimary),
                                ),
                              ),
                              if (bound[i].action.type ==
                                  core.FlowActionType.route)
                                KeyedSubtree(
                                  key: ValueKey<String>(
                                      'detach-dedicated-${bound[i].id}'),
                                  child: _action(
                                      '剥离专属', () => _detach(pool, bound[i])),
                                ),
                            ],
                          ),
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

  @override
  Widget build(BuildContext context) {
    final core.ExitPool? pool = _pool;
    if (pool == null) return const SizedBox.shrink();
    final List<core.FlowPolicy> bound =
        _engine.profile.policiesUsingPool(pool.id);
    final bool inactive = _engine.profile.isPoolInactive(pool);
    final bool unused = _engine.profile.isUnusedPool(pool);
    final List<Widget> actions = <Widget>[
      if (pool.isDedicatedPool)
        _action('改共用', () async {
          final bool ok = await _confirm(
            '改成共用出口？',
            '当前共用规则：${bound.isEmpty ? '无' : bound.map((p) => p.name).join('、')}。\n'
                '改后其他规则可共用它，改节点/模式一起变。',
          );
          if (ok && mounted) {
            final bool done = _engine.convertPoolToShared(pool.id);
            if (mounted) setState(() {});
            showSkySnackBar(
              context,
              done ? '已改成共用出口' : '改共用失败：它已不是专属出口，未改动',
            );
          }
        }),
      if (pool.isChain)
        KeyedSubtree(
          key: ValueKey<String>('chain-pool-delete-${pool.id}'),
          child: _action('删除代理链', () => _deleteChain(pool), danger: true),
        )
      else if (inactive && pool.isDedicatedPool)
        _action('删除停用池', () => _deleteInactive(pool), danger: true),
      if (unused && !pool.isChain)
        _action('删除未被使用池', () {
          final bool done = _engine.deletePool(pool.id);
          showSkySnackBar(
            context,
            done ? '未被使用池「${pool.name}」已删除' : '删除失败：它又被引用了，未改动',
          );
        }, danger: true),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (!pool.isDedicatedPool) ...<Widget>[
          _sharedRules(pool, bound),
          if (actions.isNotEmpty) const SizedBox(height: AppSpacing.md),
        ],
        if (actions.isNotEmpty)
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: actions,
            ),
          ),
      ],
    );
  }
}
