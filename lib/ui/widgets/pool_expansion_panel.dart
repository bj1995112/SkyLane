import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart' as core;
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show AppSettings;
import '../../data/node_probe.dart';
import '../mock_data.dart';
import 'common_widgets.dart';
import 'manual_failover_switch.dart';
import 'node_picker.dart';
import 'pool_card.dart';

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
bool poolCanSetDefaultExit(core.ExitPool pool) =>
    !pool.isDedicatedPool;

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
/// the 启用策略 switch and the scope note — and no member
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
  /// The mode control, the 启用策略 switch, the scope note,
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

  void _setManualFailoverEnabled(bool value) {
    if (_controller != null) {
      _controller!
          .updateSettings((AppSettings s) => s.manualFailoverEnabled = value);
    } else {
      widget.engine?.setManualFailoverEnabled(value);
    }
    if (mounted) setState(() {});
  }

  /// Five mode segments without label folding: one row only
  /// when it is wide enough for 故障转移 / 负载均衡 to stay on
  /// one line; on phone-width cards (the panel sits inside
  /// two card paddings) it splits 3 + 2 — 自动/智能/手动 over
  /// 故障转移/负载均衡 — each label whole, never wrapped to
  /// two lines inside its segment.
  Widget _modeSegmentsControl() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double textScale =
            MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
        final bool oneRow = constraints.maxWidth >= 440 * textScale;
        final String selected = _segmentOfMode(_group.mode);
        if (oneRow) {
          return SegmentedCapsule(
            options: _modeSegments,
            selected: selected,
            onSelected: _switchSegment,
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
          ManualFailoverSwitchRow(
            subtitle: context.pick(
              '全局开关：改动立即生效，影响所有手动模式的池。',
              'Global switch: applies immediately to every manual-mode pool.',
            ),
            value: _manualFailoverEnabled,
            onChanged: _setManualFailoverEnabled,
            event: widget.isPool
                ? widget.engine?.latestManualFailoverForPool(_group.id)
                : null,
          ),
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

  @override
  Widget build(BuildContext context) {
    final ExitGroup group = _group;
    final List<String> memberIds = group.allCandidateIds.isEmpty
        ? group.candidateIds
        : group.allCandidateIds;
    // Edit entry everywhere: pen icon + 「编辑」 only
    // （定版：去长文案，池/链同一按钮）.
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
    final CurrentExit current = _currentExit;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (group.isChain) ...<Widget>[
          Text(
            '代理链 · ${group.chainIds.map(_nodeName).join(' → ')}'
            '（最后一跳为出口；改顺序/换跳点「$editLabel」，失效跳会让整条链不可用）',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.md),
        ] else ...<Widget>[
          _modeControl(),
          const SizedBox(height: AppSpacing.md),
        ],
        // Standalone panel: edit / speed / set-default capsules
        // hug the right edge in the same order the standard
        // card's bottom bar allocates them. Embedded in a
        // standard card they live in that bottom bar instead
        // and are not repeated here; only the 启用策略 switch
        // stays, right-aligned.
        if (showCapsules || showPoliciesSwitch)
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (!embedded && widget.onEditPool != null)
                  _capsuleAction(
                      Icons.edit_outlined, editLabel, widget.onEditPool),
                if (!embedded && widget.onSpeedTestGroup != null)
                  _capsuleAction(
                    Icons.bolt_outlined,
                    widget.speedTesting ? (widget.speedLabel ?? '测速中') : '测速本池',
                    widget.speedTesting ? null : widget.onSpeedTestGroup,
                  ),
                if (!embedded && _canSetDefaultExit)
                  _capsuleAction(
                    _isDefaultPool
                        ? Icons.check_circle_outline
                        : Icons.outlined_flag_outlined,
                    _isDefaultPool ? '已是默认出口' : '设为默认出口',
                    _isDefaultPool ? null : _setAsDefaultExit,
                  ),
                if (showPoliciesSwitch)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Flexible(
                        child:
                            Text('启用策略', style: AppText.of(context).caption()),
                      ),
                      Switch(
                        key: const ValueKey<String>(
                            'pool-panel-policies-enabled'),
                        value: group.policiesEnabled!,
                        onChanged: (bool v) {
                          if (_isDraft) {
                            widget.onDraftPoliciesEnabledChanged?.call(v);
                          } else {
                            widget.engine!.setPoolPoliciesEnabled(group.id, v);
                          }
                        },
                      ),
                    ],
                  ),
              ],
            ),
          ),
        if (_isExclusivePool) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(
              '专属出口不能设默认出口，去共用出口改。',
              'A rule pool serves only its rule and cannot become '
                  'the default exit; set that on a template pool.',
            ),
            style: AppText.of(context).caption(),
          ),
        ],
        // The one scope note (mode note no longer repeats it):
        // what editing this pool affects, stated once whether
        // the edit entry is a panel capsule or the host card's
        // bottom action.
        if (widget.isPool && !group.isChain) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            _isDraftMode && !_isDraft
                ? context.pick(
                    '保存规则后生效。',
                    'This edits this rule\'s own pool: mode changes '
                        'update it in place (no new pool), the '
                        'template pool is untouched. Pinning one '
                        'node is direct.',
                  )
                : _isDraft
                    ? context.pick(
                        '保存规则后生效。',
                        'Edits stay in this rule\'s own-pool draft: '
                            'saving updates that pool in place '
                            '(switching mode adds no pool); the '
                            'template pool and other rules are '
                            'unaffected. Pinning one node is direct.',
                      )
                    : _pool != null
                        ? poolScopeNote(context, _pool!)
                        : context.pick(
                            '编辑成员 / 排除 / 模式会影响使用本分组的 '
                                '${group.ruleCount} 条规则。',
                            'Editing members, exclusions or mode '
                                'affects the ${group.ruleCount} rules '
                                'using this group.',
                          ),
            style: AppText.of(context).caption(),
          ),
        ],
        if (widget.isPool && group.policiesEnabled != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            _isDraft
                ? context.pick(
                    '「启用策略」与规则编辑器下方「启用」是同一开关，只作用于本规则，其他规则不受影响',
                    'Enable policies is the same switch as Enabled '
                        'in the rule editor, for this rule only; '
                        'other rules are unaffected',
                  )
                : '关闭「启用策略」后，引用本池的 ${group.ruleCount} 条策略'
                    '不参与匹配（出口池保留）',
            style: AppText.of(context).caption(),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        // Information only from here: current selection
        // (standalone), member / health counts (standalone —
        // embedded cards state them in summary + 信息）, the
        // flow line, and where nodes are chosen. No member
        // list in any surface.
        if (!embedded) ...<Widget>[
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
          const SizedBox(height: AppSpacing.xs),
        ],
        if (current.node != null && !group.isChain) ...<Widget>[
          Text(
            context.pick('走向：本机 → 当前选中节点 → 目标',
                'Flow: this device → current node → target'),
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        // Chain pools already state the edit entry in the
        // hop line above; ordinary pools point at the editor
        // as the one place nodes are chosen / changed.
        if (!group.isChain)
          Text(
            memberIds.isEmpty
                ? context.pick(
                    '池内暂无节点，点「$editLabel」添加。',
                    'No nodes in this pool yet; add some via "$editLabel".',
                  )
                : context.pick(
                    '选/换节点、增减成员、排除节点都点「$editLabel」。',
                    'Pick or change nodes, add or remove members '
                        'and exclude nodes via "$editLabel".',
                  ),
            style: AppText.of(context).caption(),
          ),
      ],
    );
  }
}
