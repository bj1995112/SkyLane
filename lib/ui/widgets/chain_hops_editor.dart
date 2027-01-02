/// Shared multi-hop chain editor （链式代理多跳） used verbatim by
/// the rule editor （规则前置） and the node upstream sheet
/// （代理页节点菜单设置/更换上游）: one switch, a path diagram
/// （本机 → 跳1 → 跳2 → … → 出口 → 目标）, and hop cards that each
/// repeat the same choices （不用 / 跟随节点自带 / 指定前置，指定时
/// 每跳明确切换用「池」还是「节点」：选节点走统一全部节点模板
/// 单选，选池走池列表单选）, deletable and reorderable. Candidate disabling,
/// preselection and duplicate/cycle guards come from
/// core/chain_hops.dart so both surfaces behave identically;
/// the parent owns persistence and save validation.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/chain_hops.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show NodeLatency;
import '../../data/node_view.dart';
import '../mock_data.dart' show ExitNode;
import '../pages/settings_page.dart' show skyIosSwitch;
import 'common_widgets.dart';
import 'node_picker.dart';

class ChainHopsEditor extends StatefulWidget {
  const ChainHopsEditor({
    super.key,
    required this.enabled,
    required this.onEnabledChanged,
    required this.hops,
    required this.onHopsChanged,
    required this.pools,
    required this.membersOf,
    required this.nodes,
    required this.exitLabel,
    required this.selfFrontNames,
    this.exitPoolId,
    this.excludeNodeId,
    this.offSubtitle,
    this.onCreatePool,
    this.controller,
    this.sourceNameOf,
    this.latencyOf,
    this.detourNameOf,
    this.poolCurrentExitNameOf,
    this.initialNotice,
  });

  final bool enabled;
  final ValueChanged<bool> onEnabledChanged;
  final List<ChainHop> hops;
  final ValueChanged<List<ChainHop>> onHopsChanged;

  /// Pools that can be picked as a pool hop.
  final List<ExitPool> pools;
  final List<ProxyNode> Function(ExitPool pool) membersOf;

  /// All nodes (names, node-hop candidates).
  final List<ProxyNode> nodes;

  /// Name of the final stage （出口池名 / 节点名） for the diagram.
  final String exitLabel;

  /// Distinct own-front names of the final stage, for the
  /// inherit/override explanations.
  final List<String> selfFrontNames;

  /// Rule exit pool id: that pool cannot also be a hop.
  final String? exitPoolId;

  /// Node whose upstream is being edited: it cannot hop itself.
  final String? excludeNodeId;

  /// What chain-off means on this surface.
  final String? offSubtitle;

  /// Creates a pool through the unified pool editor and returns
  /// it saved; null hides the create guidance button.
  final Future<ExitPool?> Function(BuildContext context)? onCreatePool;

  final AppController? controller;
  final String Function(ProxyNode node)? sourceNameOf;
  final NodeLatency? Function(String nodeId)? latencyOf;

  /// Own-front name per node id, shown on picker rows （经 X 中转）.
  final String? Function(String nodeId)? detourNameOf;

  /// Pool current-exit name for the pool picker rows, from
  /// the engine's current-exit resolver when the caller has
  /// one. Null (or a null/empty answer) falls back to what
  /// the pool definition itself states （手动固定 / 代理链末跳 /
  /// 自动挑选运行时决定） — never a guessed node.
  final String? Function(ExitPool pool)? poolCurrentExitNameOf;

  /// Notice from stale-hop cleanup on open.
  final String? initialNotice;

  @override
  State<ChainHopsEditor> createState() => _ChainHopsEditorState();
}

class _ChainHopsEditorState extends State<ChainHopsEditor> {
  int? _expandedPicker;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _notice = widget.initialNotice;
  }

  ProxyNode? _nodeById(String? id) {
    if (id == null) return null;
    for (final ProxyNode node in widget.nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  ExitPool? _poolById(String? id) {
    if (id == null) return null;
    for (final ExitPool pool in widget.pools) {
      if (pool.id == id) return pool;
    }
    return null;
  }

  List<ProxyNode> get _candidates =>
      chainNodeCandidates(widget.nodes, excludeNodeId: widget.excludeNodeId);

  Set<String> _usedPools({int? except}) => <String>{
        for (int i = 0; i < widget.hops.length; i++)
          if (i != except && widget.hops[i].poolId != null)
            widget.hops[i].poolId!,
      };

  Set<String> _usedNodes({int? except}) => <String>{
        for (int i = 0; i < widget.hops.length; i++)
          if (i != except && widget.hops[i].nodeId != null)
            widget.hops[i].nodeId!,
      };

  String? _blockReason(ExitPool pool, {int? except}) => chainPoolBlockReason(
        pool,
        exitPoolId: widget.exitPoolId,
        members: widget.membersOf(pool),
        nodeById: _nodeById,
        usedPoolIds: _usedPools(except: except),
      );

  static String _selectorLabel(SelectorType type) => switch (type) {
        SelectorType.auto => '自动',
        SelectorType.smart => '智能',
        SelectorType.manual => '手动',
        SelectorType.failover => '故障转移',
        SelectorType.loadBalance => '负载均衡',
      };

  void _setHops(List<ChainHop> hops) => widget.onHopsChanged(hops);

  void _replaceHop(int index, ChainHop hop) {
    final List<ChainHop> hops = List<ChainHop>.of(widget.hops);
    hops[index] = hop;
    _setHops(hops);
  }

  ChainHop _defaultHop({required bool first}) => defaultChainHop(
        first: first,
        pools: widget.pools,
        exitPoolId: widget.exitPoolId,
        membersOf: widget.membersOf,
        nodeById: _nodeById,
        nodeCandidates: _candidates,
        usedPoolIds: _usedPools(),
        usedNodeIds: _usedNodes(),
      );

  void _onModeSelected(int index, ChainFrontMode mode) {
    final ChainHop current = widget.hops[index];
    ChainHop next;
    switch (mode) {
      case ChainFrontMode.none:
        next = const ChainHop.none();
      case ChainFrontMode.inherit:
        next = const ChainHop.inherit();
      case ChainFrontMode.node:
        // Preselect the first usable unused candidate; empty id
        // = nothing usable yet (save validation explains).
        String? pick = current.mode == ChainFrontMode.node &&
                _candidates.any((ProxyNode n) => n.id == current.nodeId) &&
                !_usedNodes(except: index).contains(current.nodeId)
            ? current.nodeId
            : null;
        if (pick == null) {
          for (final ProxyNode node in _candidates) {
            if (!_usedNodes(except: index).contains(node.id)) {
              pick = node.id;
              break;
            }
          }
        }
        next = ChainHop.node(pick ?? '');
      case ChainFrontMode.pool:
        final ExitPool? currentPool = _poolById(current.poolId);
        String? pick = current.mode == ChainFrontMode.pool &&
                currentPool != null &&
                _blockReason(currentPool, except: index) == null
            ? current.poolId
            : firstUsableChainPool(
                widget.pools,
                exitPoolId: widget.exitPoolId,
                membersOf: widget.membersOf,
                nodeById: _nodeById,
                usedPoolIds: _usedPools(except: index),
              )?.id;
        next = ChainHop.pool(pick ?? '');
    }
    // Switching a hop to a concrete node opens the unified
    // node template right away; pool mode shows its pool
    // list inline, so nothing stays expanded there.
    setState(
      () => _expandedPicker = mode == ChainFrontMode.node ? index : null,
    );
    _replaceHop(index, next);
  }

  /// 指定前置 from 不用 / 跟随： prefer a usable pool (the
  /// legacy 二跳 shape), else a node; the hop card's 池/节点
  /// toggle then switches kind explicitly.
  void _onConcreteSelected(int index) {
    if (widget.hops[index].isConcrete) return;
    final bool hasPool = firstUsableChainPool(
          widget.pools,
          exitPoolId: widget.exitPoolId,
          membersOf: widget.membersOf,
          nodeById: _nodeById,
          usedPoolIds: _usedPools(except: index),
        ) !=
        null;
    _onModeSelected(index, hasPool ? ChainFrontMode.pool : ChainFrontMode.node);
  }

  Widget _pathChip(String label, {bool muted = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: muted
              ? context.palette.border
              : AppColors.accentViolet.withValues(alpha: 0.45),
        ),
      ),
      child: Text(
        label,
        style: AppText.of(context).bodySmall(
          muted ? context.palette.textMuted : context.palette.textPrimary,
        ),
      ),
    );
  }

  Widget _pathArrow() =>
      Icon(Icons.arrow_forward, size: 16, color: context.palette.textMuted);

  String _hopLabel(ChainHop hop) => chainHopLabel(
        hop,
        nodeNameOf: (String? id) => _nodeById(id)?.name,
        poolNameOf: (String? id) => _poolById(id)?.name,
      );

  /// One hop as the path diagram, hop card title and the
  /// 出口走向 sentence all state it — same words everywhere:
  /// 池「池名」 / 节点「节点名」 / 不用 / 跟随自带.
  String _hopKindLabel(ChainHop hop) => switch (hop.mode) {
        ChainFrontMode.pool => '池「${_hopLabel(hop)}」',
        ChainFrontMode.node => '节点「${_hopLabel(hop)}」',
        ChainFrontMode.none => '不用',
        ChainFrontMode.inherit => '跟随自带',
      };

  /// 出口走向 in one sentence, mirroring the diagram chips
  /// exactly: 本机 → 第1跳（池/节点）→ … → 出口 → 目标. A pool
  /// hop also names that pool's currently selected node, so
  /// the actual dial path is readable without opening the
  /// pool; auto pools say the runtime decides.
  String get _pathSummary {
    final List<String> stages = <String>['本机'];
    if (widget.enabled) {
      if (widget.hops.isEmpty) {
        stages.add('前置（未添加跳）');
      }
      for (int i = 0; i < widget.hops.length; i++) {
        final ChainHop hop = widget.hops[i];
        final ExitPool? pool =
            hop.mode == ChainFrontMode.pool ? _poolById(hop.poolId) : null;
        stages.add(
          pool == null
              ? '第${i + 1}跳（${_hopKindLabel(hop)}）'
              : '第${i + 1}跳（池「${pool.name}」，'
                  '当前选中「${_poolCurrentExitLabel(pool)}」）',
        );
      }
    } else if (widget.selfFrontNames.isNotEmpty) {
      stages.add('前置（自带「${widget.selfFrontNames.join('、')}」）');
    } else {
      stages.add('前置（无）');
    }
    stages.add('出口「${widget.exitLabel}」');
    stages.add('目标');
    return '出口走向：${stages.join(' → ')}';
  }

  Widget _pathDiagram() {
    final List<Widget> chips = <Widget>[_pathChip('本机')];
    if (widget.enabled) {
      for (int i = 0; i < widget.hops.length; i++) {
        chips.add(_pathArrow());
        chips.add(
          _pathChip(
            '第${i + 1}跳（${_hopKindLabel(widget.hops[i])}）',
            muted: widget.hops[i].mode == ChainFrontMode.none ||
                (widget.hops[i].mode == ChainFrontMode.inherit &&
                    widget.selfFrontNames.isEmpty),
          ),
        );
      }
      if (widget.hops.isEmpty) {
        chips.add(_pathArrow());
        chips.add(_pathChip('前置（未添加跳）', muted: true));
      }
    } else if (widget.selfFrontNames.isNotEmpty) {
      chips.add(_pathArrow());
      chips.add(
        _pathChip(
          widget.selfFrontNames.length == 1
              ? '前置（经「${widget.selfFrontNames.first}」中转·自带）'
              : '前置（自带 ${widget.selfFrontNames.length} 个）',
        ),
      );
    } else {
      chips.add(_pathArrow());
      chips.add(_pathChip('前置（无）', muted: true));
    }
    chips.add(_pathArrow());
    chips.add(_pathChip('出口（${widget.exitLabel}）'));
    chips.add(_pathArrow());
    chips.add(_pathChip('目标'));
    return Container(
      key: const ValueKey<String>('front-path-diagram'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: chips,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _pathSummary,
            key: const ValueKey<String>('front-path-summary'),
            style: AppText.of(context).caption(),
          ),
        ],
      ),
    );
  }

  /// The explicit per-hop 池/节点 toggle: 指定前置 is either a
  /// pool (its own mode picks the member) or one node from
  /// the unified all-nodes template. Switching kind keeps
  /// the dedup/cycle guards in [_onModeSelected] (preselect
  /// an unused usable pool/node, never a repeat).
  Widget _hopKindToggle(int index, ChainHop hop) {
    Widget kindButton({
      required String buttonKey,
      required String label,
      required bool selected,
      required ChainFrontMode mode,
    }) {
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          child: Material(
            color: selected
                ? AppColors.accentViolet.withValues(alpha: 0.14)
                : context.palette.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: InkWell(
              key: ValueKey<String>(buttonKey),
              onTap: selected ? null : () => _onModeSelected(index, mode),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: selected
                        ? AppColors.accentViolet.withValues(alpha: 0.55)
                        : context.palette.border,
                  ),
                ),
                child: Text(
                  label,
                  style: AppText.of(context)
                      .bodySmall(
                        selected
                            ? context.palette.textPrimary
                            : context.palette.textSecondary,
                      )
                      .copyWith(
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w400,
                      ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: <Widget>[
        Text(
          context.pick('这一跳用：', 'This hop uses:'),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(width: AppSpacing.sm),
        kindButton(
          buttonKey: 'chain-hop-kind-pool-$index',
          label: context.pick('池', 'Pool'),
          selected: hop.mode == ChainFrontMode.pool,
          mode: ChainFrontMode.pool,
        ),
        const SizedBox(width: AppSpacing.sm),
        kindButton(
          buttonKey: 'chain-hop-kind-node-$index',
          label: context.pick('节点', 'Node'),
          selected: hop.mode == ChainFrontMode.node,
          mode: ChainFrontMode.node,
        ),
      ],
    );
  }

  /// Current-exit wording for a pool picker row. The
  /// caller's engine resolver wins; without one only what
  /// the pool definition itself states is shown （手动固定 /
  /// 代理链末跳 / 直连 / 拦截）, and auto modes say the runtime
  /// decides instead of dressing a guess up as current.
  String _poolCurrentExitLabel(ExitPool pool) {
    final String? resolved = widget.poolCurrentExitNameOf?.call(pool);
    if (resolved != null && resolved.isNotEmpty) return resolved;
    if (pool.isChain) {
      final ProxyNode? last = _nodeById(pool.chainNodeIds.last);
      return last == null ? '暂无可用出口' : '${last.name}（代理链末跳）';
    }
    final List<ProxyNode> members = widget.membersOf(pool);
    if (pool.selectorType == SelectorType.manual) {
      if (pool.selectedNodeId == kDirectMemberId) {
        return pool.includeDirect ? '直连' : '暂无可用出口';
      }
      if (pool.selectedNodeId == kRejectMemberId) return '拦截';
      for (final ProxyNode member in members) {
        if (member.id == pool.selectedNodeId) return member.name;
      }
      if (members.isNotEmpty) return members.first.name;
      return pool.includeDirect ? '直连' : '暂无成员';
    }
    if (members.isEmpty) {
      return pool.includeDirect ? '直连' : '暂无成员';
    }
    return '自动挑选（运行时决定）';
  }

  /// 失败走向提醒卡 for a concrete hop, worded with the same
  /// 池「…」/节点「…」 names as the path diagram and 出口走向
  /// sentence. There is no 兜底跳过 switch in the chain model:
  /// a failed hop breaks the chain, it never skips ahead to
  /// the exit — the card says so instead of implying a
  /// fallback that does not exist. A deleted pool stays as a
  /// stale hop (never auto-reselected, never skipped) and
  /// save validation blocks until it is re-picked.
  Widget _hopReminderCard(int index, ChainHop hop) {
    final ExitPool? pool =
        hop.mode == ChainFrontMode.pool ? _poolById(hop.poolId) : null;
    final String body = switch (hop.mode) {
      ChainFrontMode.pool when pool == null =>
        '第${index + 1}跳存的池已被删除，这一跳保留为失效池，'
            '不会自动改选、也不会跳过这一跳；保存会被拦下，'
            '请重新选池、改选节点或不用。走向仍是：$_pathSummary',
      ChainFrontMode.pool => '第${index + 1}跳用池「${pool!.name}」'
          '（当前选中「${_poolCurrentExitLabel(pool)}」，'
          '模式：${pool.isChain ? '代理链' : _selectorLabel(pool.selectorType)}）：'
          '${pool.selectorType == SelectorType.manual && !pool.isChain ? '手动固定，当前选中节点失败时不会自动换池内其他成员；' : '池内节点失败时按池模式换其他成员；'}'
          '池内全部不可用或池被删除时，这一跳拨号失败、整条链断开，'
          '不会跳过这一跳直达出口「${widget.exitLabel}」，'
          '也没有兜底跳过开关。',
      ChainFrontMode.node => '第${index + 1}跳用节点「${_hopLabel(hop)}」：'
          '该节点失败时没有替补，整条链在这一跳断开，'
          '不会跳过它直达下一跳或出口「${widget.exitLabel}」，'
          '也没有兜底跳过开关；想要冗余，把这一跳改成池。',
      _ => '',
    };
    if (body.isEmpty) return const SizedBox.shrink();
    return Container(
      key: ValueKey<String>('chain-hop-reminder-$index'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.palette.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(
          color: context.palette.warning.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            Icons.info_outline,
            size: 18,
            color: context.palette.warning,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  context.pick('失败走向提醒', 'Failure-path reminder'),
                  style: AppText.of(context).bodySmall().copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(body, style: AppText.of(context).caption()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _hopCard(int index) {
    final ChainHop hop = widget.hops[index];
    final bool isLast = index == widget.hops.length - 1;
    return Container(
      key: ValueKey<String>('chain-hop-$index'),
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '第 ${index + 1} 跳 · ${_hopKindLabel(hop)}',
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                key: ValueKey<String>('chain-hop-up-$index'),
                tooltip: context.pick('上移', 'Move up'),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                onPressed: index == 0
                    ? null
                    : () {
                        final List<ChainHop> hops = List<ChainHop>.of(
                          widget.hops,
                        );
                        final ChainHop moved = hops.removeAt(index);
                        hops.insert(index - 1, moved);
                        setState(() => _expandedPicker = null);
                        _setHops(hops);
                      },
                icon: const Icon(Icons.arrow_upward, size: 18),
              ),
              IconButton(
                key: ValueKey<String>('chain-hop-down-$index'),
                tooltip: context.pick('下移', 'Move down'),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                onPressed: isLast
                    ? null
                    : () {
                        final List<ChainHop> hops = List<ChainHop>.of(
                          widget.hops,
                        );
                        final ChainHop moved = hops.removeAt(index);
                        hops.insert(index + 1, moved);
                        setState(() => _expandedPicker = null);
                        _setHops(hops);
                      },
                icon: const Icon(Icons.arrow_downward, size: 18),
              ),
              IconButton(
                key: ValueKey<String>('chain-hop-delete-$index'),
                tooltip: context.pick('删除这一跳', 'Delete this hop'),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                onPressed: () {
                  final List<ChainHop> hops = List<ChainHop>.of(widget.hops)
                    ..removeAt(index);
                  setState(() => _expandedPicker = null);
                  _setHops(hops);
                },
                icon: Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: context.palette.danger,
                ),
              ),
            ],
          ),
          ChoiceChips(
            options: const <String>['不用', '跟随节点自带', '指定前置'],
            selected: switch (hop.mode) {
              ChainFrontMode.none => '不用',
              ChainFrontMode.inherit => '跟随节点自带',
              ChainFrontMode.node || ChainFrontMode.pool => '指定前置',
            },
            onSelected: (String v) => switch (v) {
              '跟随节点自带' => _onModeSelected(index, ChainFrontMode.inherit),
              '指定前置' => _onConcreteSelected(index),
              _ => _onModeSelected(index, ChainFrontMode.none),
            },
          ),
          if (hop.isConcrete) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _hopKindToggle(index, hop),
          ],
          const SizedBox(height: AppSpacing.xs),
          Text(
              switch (hop.mode) {
                ChainFrontMode.none =>
                  isLast && widget.selfFrontNames.isNotEmpty
                      ? '这一跳不加前置；「${widget.exitLabel}」自带前置'
                          '（${widget.selfFrontNames.join('、')}）不生效，'
                          '直接经上一跳拨号。'
                      : '这一跳不加前置，直接经上一跳（第一跳则本机）拨号下一跳/出口。',
                ChainFrontMode.inherit => isLast
                    ? (widget.selfFrontNames.isEmpty
                        ? '这一跳用「${widget.exitLabel}」自带的前置；'
                            '它没有自带前置，这一跳等于不用。'
                        : '这一跳用「${widget.exitLabel}」自带的前置'
                            '（${widget.selfFrontNames.join('、')}），已经自动生效。')
                    : '这一跳用下一跳节点/池成员自带的前置；没有自带就等于不用。',
                ChainFrontMode.node => index == 0
                    ? '先经选中的单个节点拨号；它自带的前置（如有）照常一起走。'
                    : '经上一跳拨号到选中的单个节点；它自带的前置不叠加，'
                        '要带上就在它前面加一跳「跟随节点自带」。',
                ChainFrontMode.pool => index == 0
                    ? '先经前置池拨号，池内按它自己的模式挑节点，'
                        '成员自带的前置照常。'
                    : '经上一跳拨号到前置池，池内按它自己的模式挑节点；'
                        '成员自带的前置不叠加，要带上就在它前面加一跳'
                        '「跟随节点自带」。',
              },
              style: AppText.of(context).caption()),
          if (hop.isConcrete) _hopReminderCard(index, hop),
          if (hop.mode == ChainFrontMode.node) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            if (_candidates.isEmpty)
              Text(
                '没有可用节点可当前置（WireGuard 节点不能当前置，'
                '不在列表里）。先导入订阅，或改选不用 / 前置池。',
                style: AppText.of(context).bodySmall(),
              )
            else ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _expandedPicker == index
                          ? '全部节点 · ${_candidates.length} 个'
                          : '前置节点：${_nodeById(hop.nodeId)?.name ?? '未选'}'
                              '（全部节点 · ${_candidates.length} 个）',
                      style: AppText.of(context).caption(),
                    ),
                  ),
                  TextButton(
                    key: ValueKey<String>('chain-hop-pick-node-$index'),
                    onPressed: () => setState(
                      () => _expandedPicker =
                          _expandedPicker == index ? null : index,
                    ),
                    child: Text(
                      _expandedPicker == index
                          ? context.pick('收起', 'Collapse')
                          : context.pick('更换', 'Change'),
                    ),
                  ),
                ],
              ),
              if (_expandedPicker == index) ...<Widget>[
                Text(
                  'WireGuard 节点不能当前置，不在列表里；'
                  '行内「经 X 中转」是该节点自己的前置。'
                  '同一节点不能在多跳重复（成环）。',
                  style: AppText.of(context).caption(),
                ),
                const SizedBox(height: AppSpacing.xs),
                NodePickerList(
                  nodes: <ExitNode>[
                    for (final ProxyNode n in _candidates)
                      exitNodeOf(
                        n,
                        sourceName: widget.sourceNameOf?.call(n) ??
                            (n.subscriptionId == null ? '手动添加' : '订阅节点'),
                        latency: widget.latencyOf?.call(n.id),
                      ),
                  ],
                  selectedId: hop.nodeId,
                  controller: widget.controller,
                  currentTitle: context.pick('当前前置节点', 'Current front node'),
                  detourNameOf: (ExitNode n) => widget.detourNameOf?.call(n.id),
                  maxHeight: 280,
                  onSelected: (String id) {
                    if (_usedNodes(except: index).contains(id)) {
                      setState(
                        () => _notice = '「${_nodeById(id)?.name ?? id}」已在其他跳使用，'
                            '同一节点不能重复成环，已保持原选择。',
                      );
                      return;
                    }
                    _replaceHop(index, ChainHop.node(id));
                  },
                ),
              ],
            ],
          ],
          if (hop.mode == ChainFrontMode.pool) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _poolPicker(index, hop),
          ],
        ],
      ),
    );
  }

  /// Pool single-pick list: every pool is one row stating
  /// its current exit, mode and member count; blocked pools
  /// （出口池本身 / 已在其他跳使用 / 空池 / 固定拦截…） stay
  /// visible but disabled with the reason, so dedup and
  /// cycle guards are readable instead of pools silently
  /// disappearing. A stored hop whose pool was deleted stays
  /// visible as-is (never auto-reselected); save validation
  /// blocks until the user picks a real pool.
  Widget _poolPicker(int index, ChainHop hop) {
    final bool hasUsable = widget.pools.any(
      (ExitPool p) => _blockReason(p, except: index) == null,
    );
    final bool stalePool = hop.poolId != null &&
        hop.poolId!.isNotEmpty &&
        _poolById(hop.poolId) == null;
    Widget poolRow({
      required String rowKey,
      required String name,
      required String detail,
      required bool selected,
      required bool enabled,
      VoidCallback? onTap,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: Semantics(
          button: true,
          selected: selected,
          enabled: enabled,
          child: Material(
            color: selected
                ? AppColors.accentViolet.withValues(alpha: 0.10)
                : context.palette.surface,
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            child: InkWell(
              key: ValueKey<String>(rowKey),
              onTap: enabled ? onTap : null,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              child: Container(
                constraints: const BoxConstraints(minHeight: 56),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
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
                    Icon(
                      selected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 20,
                      color: selected
                          ? AppColors.accentViolet
                          : context.palette.textMuted,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            name,
                            softWrap: true,
                            overflow: TextOverflow.visible,
                            style: AppText.of(context).body().copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: enabled
                                      ? null
                                      : context.palette.textMuted,
                                ),
                          ),
                          Text(
                            detail,
                            softWrap: true,
                            overflow: TextOverflow.visible,
                            style: AppText.of(context).bodySmall().copyWith(
                                  fontSize: AppType.bodyCompact,
                                  color: enabled
                                      ? null
                                      : context.palette.textMuted,
                                ),
                          ),
                        ],
                      ),
                    ),
                    if (selected) ...<Widget>[
                      const SizedBox(width: AppSpacing.sm),
                      Text(
                        context.pick('当前前置池', 'Current front pool'),
                        style: AppText.of(context)
                            .caption(AppColors.accentViolet)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          context.pick('选池（单选）', 'Pick a pool (single choice)'),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.xs),
        if (stalePool)
          poolRow(
            rowKey: 'chain-hop-pool-option-$index-stale',
            name: '失效池（已删除，请重新选择）',
            detail: '这一跳存的池已不存在，不会自动改选；从下面选一个真实的池。',
            selected: true,
            enabled: false,
          ),
        for (final ExitPool pool in widget.pools)
          poolRow(
            rowKey: 'chain-hop-pool-option-$index-${pool.id}',
            name: pool.name,
            detail: '当前选中：${_poolCurrentExitLabel(pool)}'
                ' · 模式：${pool.isChain ? '代理链' : _selectorLabel(pool.selectorType)}'
                ' · 成员 ${pool.isChain ? '${pool.chainNodeIds.length} 跳' : '${widget.membersOf(pool).length} 个节点'}'
                '${_blockReason(pool, except: index) == null ? '' : ' · ${_blockReason(pool, except: index)}'}',
            selected: hop.poolId == pool.id,
            enabled: _blockReason(pool, except: index) == null,
            onTap: () => _replaceHop(index, ChainHop.pool(pool.id)),
          ),
        if (!hasUsable) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '现在没有可选的前置池（其他池为空、固定拦截、已在其他跳使用，'
            '或就是当前出口池）。新建一个出口池当前置，建完自动选上，'
            '当前草稿不会丢。',
            style: AppText.of(context).bodySmall(),
          ),
          if (widget.onCreatePool != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: ValueKey<String>('front-create-pool-$index'),
                onPressed: () async {
                  final ExitPool? created = await widget.onCreatePool!(context);
                  if (!mounted || created == null) return;
                  final String? blocked = chainPoolBlockReason(
                    created,
                    exitPoolId: widget.exitPoolId,
                    members: widget.membersOf(created),
                    nodeById: _nodeById,
                    usedPoolIds: _usedPools(except: index),
                  );
                  setState(() {
                    _notice = blocked == null
                        ? '已新建前置池「${created.name}」并选上，保存后生效。'
                        : '已新建「${created.name}」，但它$blocked；'
                            '给它加可用节点后就能选。';
                  });
                  if (blocked == null) {
                    _replaceHop(index, ChainHop.pool(created.id));
                  }
                },
                icon: const Icon(Icons.add, size: 18),
                label: Text(context.pick('新建出口池当前置', 'New pool as front')),
              ),
            ),
          ],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool concrete = widget.hops.any((ChainHop h) => h.isConcrete);
    final bool trailingInherit = widget.hops.isNotEmpty &&
        widget.hops.last.mode == ChainFrontMode.inherit;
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
                    context.pick('链式代理（多跳）', 'Chain proxy (multi-hop)'),
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    widget.enabled
                        ? '开：按下面跳的顺序拨号，本机 → 跳1 → … → 出口。'
                        : (widget.offSubtitle ?? '关：不加链式前置，自带前置（如有）照常生效。'),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            KeyedSubtree(
              key: const ValueKey<String>('chain-hops-switch'),
              child: skyIosSwitch(
                context,
                value: widget.enabled,
                onChanged: (bool v) {
                  widget.onEnabledChanged(v);
                  if (v && widget.hops.isEmpty) {
                    _setHops(<ChainHop>[_defaultHop(first: true)]);
                  }
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _pathDiagram(),
        if (_notice != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            _notice!,
            style: AppText.of(context).bodySmall(context.palette.warning),
          ),
        ],
        if (widget.enabled) ...<Widget>[
          if (concrete &&
              widget.selfFrontNames.isNotEmpty &&
              !trailingInherit) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '「${widget.exitLabel}」自带前置'
              '（${widget.selfFrontNames.join('、')}）在本链不生效，'
              '已被上面的跳覆盖，不会叠加；想带上它，'
              '在最后加一跳「跟随节点自带」。',
              style: AppText.of(context).caption(),
            ),
          ],
          for (int i = 0; i < widget.hops.length; i++) _hopCard(i),
          const SizedBox(height: AppSpacing.sm),
          if (widget.hops.length >= kMaxChainHops)
            Text(
              '最多 $kMaxChainHops 跳；再加只会更慢更容易断。',
              style: AppText.of(context).caption(),
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey<String>('chain-hop-add'),
                onPressed: () {
                  _setHops(<ChainHop>[
                    ...widget.hops,
                    _defaultHop(first: widget.hops.isEmpty),
                  ]);
                },
                icon: const Icon(Icons.add, size: 18),
                label: Text(context.pick('添加一跳', 'Add a hop')),
              ),
            ),
          if (widget.hops.isEmpty)
            Text('还没有跳：添加一跳，或关闭上面的开关。', style: AppText.of(context).bodySmall()),
        ],
      ],
    );
  }
}
