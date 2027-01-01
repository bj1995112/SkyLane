import 'dart:async';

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
import 'locate_current.dart';
import 'manual_failover_switch.dart';
import 'node_detail_sheet.dart';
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
/// (members, pre-exclusion candidates, excluded ids, chain
/// hops) instead of hand-rolling a near-copy per page.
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
    !profile.finalDirect && profile.finalPoolId == pool.id;

/// 设为默认出口 is offered only for a stored, non-exclusive
/// pool: a rule's exclusive pool serves that one rule and
/// must never silently become the unmatched-traffic exit.
bool poolCanSetDefaultExit(core.ExitPool pool) =>
    !poolIsRuleExclusivePool(pool);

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
    this.onEditPool,
    this.controller,
    this.engine,
    this.editLabel,
    this.onSpeedTestGroup,
    this.speedTesting = false,
    this.speedLabel,
    this.onGroupUpdated,
    this.onNodeMenu,
    this.detourNameOf,
    this.selectionOverrideId,
    this.onSelectionOverride,
    this.onMemberPinned,
    this.draftPool,
    this.onDraftModeChanged,
    this.onDraftNodeExcludedChanged,
    this.onDraftPoliciesEnabledChanged,
    this.embeddedInStandardCard = false,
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
  final VoidCallback? onEditPool;

  /// Edit capsule label; defaults to 编辑出口池 / 编辑代理链.
  final String? editLabel;

  final AppController? controller;
  final EngineController? engine;

  /// 测速本池 action; capsule hidden when null.
  final VoidCallback? onSpeedTestGroup;
  final bool speedTesting;
  final String? speedLabel;

  /// Local view-model sync for pages keeping their own group list
  /// (region groups have no engine pool to notify through).
  final ValueChanged<ExitGroup>? onGroupUpdated;

  /// Node 「更多」 / long-press menu (proxy page); hidden when null.
  final ValueChanged<ExitNode>? onNodeMenu;

  /// Upstream （链式） node name shown on the protocol line.
  final String? Function(ExitNode node)? detourNameOf;

  /// Rule-designated node picking （规则指定节点）: the exact same
  /// pool panel template — only the write targets differ:
  /// tapping a member reports through [onSelectionOverride]
  /// as a direct single-node pin for the rule (the node itself
  /// becomes the target, no pool is created), while the mode
  /// segment reports through [onDraftModeChanged] into the
  /// caller's exclusive-pool draft. Null = normal pool panel.
  final String? selectionOverrideId;
  final ValueChanged<String>? onSelectionOverride;

  /// Normal-panel member pin notification (home primary pool
  /// syncs its selected exit / closes its sheet). The panel
  /// itself still performs the pin exactly as on 代理分组.
  final ValueChanged<String>? onMemberPinned;

  /// True when this panel is the 内容 section of a standard
  /// pool card (`PoolStandardCard` / `ProxyStandardCard`)
  /// whose head summary already states 当前 / 成员 / 测速 and
  /// whose bottom bar already carries 编辑 / 测速 / 设为默认
  /// 出口 (right-to-left, 「更多」 bottom-right). The panel then
  /// repeats none of it: no current-node banner (the summary
  /// names the current node; 定位当前 stays as a capsule in
  /// the member header), no 健康 recount in the member
  /// header, and no left-aligned edit / speed / set-default
  /// capsule row duplicating the bottom bar. The 启用策略
  /// switch, the one scope note and the member list stay.
  ///
  /// False (default) for standalone panels — picker sheets and
  /// the rule editor, where the banner is the only current
  /// indication and the capsules are the only edit / speed /
  /// set-default entries (right-aligned, same order).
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
  /// reported through [onDraftModeChanged] /
  /// [onSelectionOverride] is a direct pin — the node itself
  /// is the target and no pool is created.
  ///
  /// In the rule editor, 排除 reports to the draft copy
  /// ([draftPool]) instead of any stored pool; cancelling
  /// discards the draft. 启用策略 is not a second truth there:
  /// the caller feeds this rule's own enabled flag through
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
  final void Function(String nodeId, bool excluded)? onDraftNodeExcludedChanged;
  final ValueChanged<bool>? onDraftPoliciesEnabledChanged;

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

  /// Live latencies re-read from the shared store on revision
  /// moves (same as NodePickerList): a sweep landing while the
  /// panel is open shows in place, not at the next reopen.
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
    // Opening the panel auto-locates only when the current node
    // is beyond the first paging page (invisible and not even
    // built): expanding cap + scrolling then is the only way to
    // see it. Within the first page the top banner names the
    // current node and the ◎ button locates on demand, without
    // yanking the whole page away from the mode controls.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final List<String> memberIds = _group.allCandidateIds.isEmpty
          ? _group.candidateIds
          : _group.allCandidateIds;
      final String? nodeId = _currentExit.node?.id;
      if (nodeId == null || memberIds.isEmpty) return;
      final int index =
          _sortedMembers(memberIds).indexWhere((ExitNode n) => n.id == nodeId);
      if (index >= _pageSize) _locateCurrent(memberIds);
    });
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

  /// True in the rule editor: member writes go to the draft copy.
  bool get _isDraft =>
      widget.onDraftNodeExcludedChanged != null ||
      widget.onDraftPoliciesEnabledChanged != null;

  /// True when the mode segment edits a pool draft (rule
  /// editor / 首页规则指定） rather than the stored pool itself.
  bool get _isDraftMode => widget.onDraftModeChanged != null;

  /// Mode a direct manual pin returns to (the draft mode before
  /// the manual segment was tapped in this panel). The
  /// persisted per-pool last-auto preference belongs to the
  /// stored pool and is neither read nor written for a draft.
  String? _draftRestoreMode;

  ExitNode _nodeById(String id) {
    for (final ExitNode node in _liveNodes) {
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
  /// wiring, so selector / exclusion writes go through
  /// upsertPool, which writes the edit back into the stash
  /// without resurrecting the template live. (The engine
  /// setters handle the stash too; this path carries the
  /// panel's whole edited definition.)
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
    if (pool != null && poolIsRuleExclusivePool(pool)) {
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
        poolIsRuleExclusivePool(pool);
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

  void _applyMode(String mode, {String? pinNodeId}) {
    // Chain pools have no selector (last hop is the exit):
    // mode / pin edits are fake operations there.
    if (_group.isChain) return;
    if (mode == '手动选择') {
      if (_isDraftMode) {
        if (_group.mode != '手动选择') _draftRestoreMode = _group.mode;
      } else {
        _rememberLastAuto();
      }
    }
    String selectedId =
        pinNodeId ?? _currentExit.node?.id ?? _group.selectedExitId;
    final List<ExitNode> candidates =
        _group.candidateIds.map(_nodeById).toList();
    // Switching to manual from a direct / reject / unmeasured
    // current has no node to pin yet: pin the first candidate
    // explicitly (the user's mode tap is the choice) instead of
    // saving an empty pin the compiler silently defaults while
    // the UI reports 固定 with no name.
    if (mode == '手动选择' && pinNodeId == null) {
      // A current DIRECT / REJECT exit is a real specification:
      // switching to manual keeps it instead of silently
      // re-pinning to the first proxy candidate.
      final CurrentExit current = _currentExit;
      if (current.isDirect && (_pool?.includeDirect ?? false)) {
        selectedId = core.kDirectMemberId;
      } else if (current.isReject && (_pool?.includeReject ?? false)) {
        selectedId = core.kRejectMemberId;
      } else if (!candidates.any((ExitNode n) => n.id == selectedId) &&
          candidates.isNotEmpty) {
        selectedId = candidates.first.id;
      }
    }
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
          '「${_group.name}」池模式已切换为手动 · 固定 ${_currentExit.node?.name ?? (_group.candidateIds.isEmpty ? '' : _nodeById(_group.candidateIds.first).name)}'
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

  // ------------------------------------------------------------------
  // Members
  // ------------------------------------------------------------------

  /// Current exit from the one engine resolver (manual pin /
  /// kernel / predicted / direct / reject / chain last hop).
  /// Region groups without an engine pool fall back to the
  /// group's stored selection.
  CurrentExit get _currentExit {
    // Rule-designated reuse: the banner / row highlight name the
    // rule's designated node (the save target), while the rest
    // of the panel is the pool's standard template verbatim.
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
            : context.pick('已清除池内搜索并定位当前节点',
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
      title: '池内排序',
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

  /// Member list for display: shared search / favorite pinning /
  /// sort with the rule editor picker; excluded members sink.
  List<ExitNode> _sortedMembers(List<String> ids) {
    return filterSortPickerNodes(
      ids.map(_nodeById).toList(),
      query: _query,
      sortMode: _sortMode,
      favoriteScopeOf: (ExitNode n) =>
          _controller?.favoriteScopeOf(_group.id, n.id) ?? FavoriteScope.none,
      excludedIds: _group.excludedIds.toSet(),
    );
  }

  int get _healthyCount => _group.candidateIds
      .map(_nodeById)
      .where((ExitNode n) => n.latencyMs > 0 && n.score >= 70)
      .length;

  Future<void> _showFavoriteScopeMenu(ExitNode node) async {
    final AppController? controller = _controller;
    if (controller == null) return;
    await showNodeFavoriteScopeMenu(
      context,
      controller: controller,
      poolId: _group.id,
      poolName: _group.name,
      node: node,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    if (mounted) setState(() {});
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
        child: NodePickerRow(
          node: node,
          selected: node.id == _currentExit.node?.id,
          favoriteScope: _controller?.favoriteScopeOf(_group.id, node.id),
          detourName: widget.detourNameOf?.call(node),
          onNodeMenu:
              widget.onNodeMenu == null ? null : () => widget.onNodeMenu!(node),
          onFavoriteTap: () => _showFavoriteScopeMenu(node),
          onDetailTap: _controller == null
              ? null
              : () => showNodeDetailSheet(
                    context,
                    controller: _controller!,
                    node: node,
                    onConfigChanged: () =>
                        widget.engine?.notifyExternalConfigChange(),
                  ),
          // Standard template behaviour first: chain hops
          // are read-only in every scope. Otherwise only
          // the save target differs （规则指定 vs 固定本池）.
          onTap: _group.isChain
              ? () =>
                  showSkySnackBar(context, '这是代理链的跳，点选不能改出口；改顺序或换跳请点「编辑代理链」')
              : widget.onSelectionOverride != null
                  ? excluded
                      ? () => showSkySnackBar(context, '该节点已排除，先恢复再选择')
                      : () => widget.onSelectionOverride!(node.id)
                  : excluded
                      ? () => showSkySnackBar(context, '该节点已排除，先恢复再选择')
                      : () {
                          final bool wasAuto = _group.mode != '手动选择';
                          final String restoreLabel = _restoreLabel;
                          _applyMode('手动选择', pinNodeId: node.id);
                          widget.onMemberPinned?.call(node.id);
                          if (wasAuto) {
                            _showActionSnackBar(
                              '池模式已设为手动 · 固定 ${node.name}（$_scopePhrase）'
                              '${_manualFailoverEnabled ? '（确认故障才切换）' : '（故障也不自动切换）'}',
                              actionLabel: restoreLabel,
                              onAction: _restoreAuto,
                            );
                          }
                        },
          removeAction: widget.isPool &&
                  (widget.engine != null ||
                      widget.onDraftNodeExcludedChanged != null) &&
                  !_group.isChain
              ? Tooltip(
                  message: excluded ? '恢复到本池' : '从本池排除',
                  child: TextButton(
                    onPressed: () {
                      if (_isDraft) {
                        widget.onDraftNodeExcludedChanged
                            ?.call(node.id, !excluded);
                        showSkySnackBar(
                          context,
                          context.pick(
                            excluded
                                ? '${node.name} 已恢复，保存规则后生效'
                                : '${node.name} 已排除，保存规则后生效',
                            excluded
                                ? '${node.name} restored in the own-pool '
                                    'draft; saved in place with the rule'
                                : '${node.name} excluded in the own-pool '
                                    'draft; saved in place with the rule',
                          ),
                        );
                        return;
                      }
                      if (_isStashedTemplate && _pool != null) {
                        final List<String> ids =
                            List<String>.of(_pool!.excludedNodeIds);
                        if (excluded) {
                          ids.remove(node.id);
                        } else if (!ids.contains(node.id)) {
                          ids.add(node.id);
                        }
                        widget.engine!.upsertPool(_pool!.copyWith(
                          excludedNodeIds: ids,
                          clearSelectedNodeId:
                              !excluded && _pool!.selectedNodeId == node.id,
                        ));
                      } else {
                        widget.engine!.setPoolNodeExcluded(
                          _group.id,
                          node.id,
                          !excluded,
                        );
                      }
                      showSkySnackBar(
                        context,
                        excluded
                            ? '${node.name} 已恢复到本池（$_scopePhrase）'
                            : '${node.name} 已从本池排除（$_scopePhrase）',
                      );
                    },
                    child: Text(excluded ? '恢复' : '移出'),
                  ),
                )
              : null,
        ),
      ),
    );
  }

  /// DIRECT / REJECT specification rows for pools offering
  /// those members: tapping pins the sentinel in manual mode
  /// and persists it (compiler routes direct / rejects).
  Widget _specialMemberRows() {
    final core.ExitPool? pool = _pool;
    if (pool == null || pool.isChain) return const SizedBox.shrink();
    if (!pool.includeDirect && !pool.includeReject) {
      return const SizedBox.shrink();
    }
    Widget row(String key, String label, String detail, String memberId) {
      final bool picked = widget.onSelectionOverride != null
          ? widget.selectionOverrideId == memberId
          : pool.selectorType == core.SelectorType.manual &&
              pool.selectedNodeId == memberId;
      return SpecialNodePickerRow(
        rowKey: ValueKey<String>(key),
        label: label,
        detail: detail,
        picked: picked,
        onTap: () {
          if (widget.onSelectionOverride != null) {
            widget.onSelectionOverride!(memberId);
            return;
          }
          _applyMode('手动选择', pinNodeId: memberId);
          widget.onMemberPinned?.call(memberId);
          showSkySnackBar(context,
              '池模式已设为手动 · 固定 $label（$_scopePhrase）${widget.connected ? '，配置热重载中' : '，下次连接生效'}');
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('指定出口', style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        if (pool.includeDirect)
          row('pool-panel-direct', '直连 DIRECT', '手动固定直连，不经代理',
              core.kDirectMemberId),
        if (pool.includeReject)
          row('pool-panel-reject', '拦截 REJECT', '手动固定拦截，命中流量直接拒绝',
              core.kRejectMemberId),
        const SizedBox(height: AppSpacing.sm),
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

  /// Top banner above the member list: current node name +
  /// basis （手动固定 / 内核当前选择 / 预计 …) + protocol/latency,
  /// with the shared ◎ 定位当前 button — the same design as the
  /// rule editor's 手动指定节点 picker, so opening a long pool
  /// never hides which node is current. Direct / reject / empty
  /// pools say so in the banner and the button explains on tap.
  Widget _currentNodeBanner(List<String> memberIds) {
    final CurrentExit current = _currentExit;
    final String? nodeId = current.node?.id;
    ExitNode? node;
    if (nodeId != null && nodeId.isNotEmpty) {
      final ExitNode resolved = _nodeById(nodeId);
      if (resolved.id == nodeId) node = resolved;
    }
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
      locateHint: context.pick(
          '在本池里找到当前生效的节点', 'Find the node currently in effect in this pool'),
      onLocate: () => _locateCurrent(memberIds),
    );
  }

  /// 定位当前 capsule for the embedded panel (no banner):
  /// same locate behaviour, without restating the current
  /// node the card summary already names.
  Widget _locateCapsule(List<String> memberIds) {
    return Material(
      color: context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: () => _locateCurrent(memberIds),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            border: Border.all(color: context.palette.border),
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.my_location_outlined,
                  size: 15, color: context.palette.textSecondary),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  context.pick('定位当前', 'Locate current'),
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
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
    final bool embedded = widget.embeddedInStandardCard;
    final bool showPoliciesSwitch = widget.isPool &&
        (widget.engine != null ||
            widget.onDraftPoliciesEnabledChanged != null) &&
        group.policiesEnabled != null;
    final bool showCapsules = !embedded &&
        (widget.onEditPool != null ||
            widget.onSpeedTestGroup != null ||
            _canSetDefaultExit);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (group.isChain) ...<Widget>[
          Text(
            '代理链 · ${group.chainIds.map((String id) => _nodeById(id).name).join(' → ')}'
            '（最后一跳为出口；下方跳只读，改顺序/换跳点编辑，失效跳会让整条链不可用）',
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
        _specialMemberRows(),
        if (memberIds.isEmpty)
          Text(
            '池内暂无节点，点「$editLabel」添加。',
            style: AppText.of(context).caption(),
          )
        else ...<Widget>[
          // Standalone: current-node banner first (with the
          // one ◎ 定位当前 button). Embedded in a standard
          // card the head summary already names the current
          // node, so no banner repeats it — 定位当前 moves
          // into the member header as a capsule.
          if (!embedded) ...<Widget>[
            _currentNodeBanner(memberIds),
            const SizedBox(height: AppSpacing.sm),
          ],
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                embedded
                    ? context.pick('池内节点', 'Pool members')
                    : context.pick(
                        '池内节点 · 健康 $_healthyCount/${group.candidateIds.length}',
                        'Pool members · healthy $_healthyCount/${group.candidateIds.length}',
                      ),
                style: AppText.of(context).caption(),
              ),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (embedded) _locateCapsule(memberIds),
                  SummaryCapsule(
                    label: '${context.tr(_sortMode)} ★',
                    icon: Icons.swap_vert,
                    emphasised: _sortMode != '延迟',
                    onTap: _openSortDrawer,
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
              label: context.tr('搜索池内节点'),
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
