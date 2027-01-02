/// Shared multi-hop chain editor （链式代理多跳） used verbatim by
/// the rule editor （规则前置） and the node upstream sheet
/// （代理页节点菜单设置/更换上游）: one switch, a live path diagram
/// （本机 → 跳1 → 跳2 → … → 出口 → 目标）, and hop cards that each
/// directly choose 「经过池」 or 「指定节点」. There is no per-hop
/// 不用 / 跟随节点自带 / 指定前置 tier: deleting a hop is how a
/// hop is not used, and the exit's own front is one tail switch
/// （带上出口自带前置）. Stored legacy none/inherit hops still
/// parse: trailing inherit maps to the tail switch, none hops
/// drop on the next edit, and a legacy inherit in the middle is
/// shown as-is with a notice instead of being silently rewritten
/// on open. Candidate disabling, preselection and duplicate/cycle
/// guards come from core/chain_hops.dart so both surfaces behave
/// identically; the parent owns persistence and save validation.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/chain_hops.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show NodeLatency;
import '../../data/node_probe.dart' show ProbeResult, probeNode;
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
    this.chainProbeNode,
    this.lastHopIsExit = false,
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

  /// Per-node probe for 「测整条链」; defaults to the real direct
  /// TCP probe. Injectable so tests never dial the network. This
  /// measures each hop's current node on its own — it is not a
  /// through-the-chain measurement and the UI labels it as such.
  final Future<ProbeResult> Function(ProxyNode node)? chainProbeNode;

  /// Proxy-chain pool surface: the hops themselves are the
  /// whole chain and the last hop is the exit, so there is no
  /// separate exit stage, no on/off switch (the chain is the
  /// pool), and no exit-own-front tail switch.
  final bool lastHopIsExit;

  @override
  State<ChainHopsEditor> createState() => _ChainHopsEditorState();
}

class _ChainHopsEditorState extends State<ChainHopsEditor> {
  int? _expandedNodePicker;
  int? _expandedPoolPicker;
  String? _notice;
  bool _testingChain = false;
  Map<int, ProbeResult> _chainProbeResults = <int, ProbeResult>{};
  String? _chainProbeSummary;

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

  List<ChainHop> get _concrete => chainConcreteHops(widget.hops);

  bool get _tailInherit => chainTailInherit(widget.hops);

  bool get _hasLegacyInherit => chainHasLegacyInherit(widget.hops);

  /// Encode the redesigned shape back to stored hops. With no
  /// concrete hop and the tail switch off, one none hop keeps
  /// the chain on with the exit's own front stripped — the same
  /// stored meaning as before.
  List<ChainHop> _encode(List<ChainHop> concrete, bool tailInherit) {
    if (concrete.isEmpty) {
      return <ChainHop>[
        tailInherit ? const ChainHop.inherit() : const ChainHop.none(),
      ];
    }
    return <ChainHop>[
      ...concrete,
      if (tailInherit) const ChainHop.inherit(),
    ];
  }

  /// Every edit goes through here so legacy none/middle-inherit
  /// hops normalize exactly once, on an explicit edit.
  void _emit(List<ChainHop> concrete, {bool? tailInherit}) {
    _chainProbeResults = <int, ProbeResult>{};
    _chainProbeSummary = null;
    widget.onHopsChanged(_encode(concrete, tailInherit ?? _tailInherit));
  }

  List<ProxyNode> get _candidates =>
      chainNodeCandidates(widget.nodes, excludeNodeId: widget.excludeNodeId);

  Set<String> _usedPools({int? except}) => <String>{
        for (int i = 0; i < _concrete.length; i++)
          if (i != except && _concrete[i].poolId != null) _concrete[i].poolId!,
      };

  Set<String> _usedNodes({int? except}) => <String>{
        for (int i = 0; i < _concrete.length; i++)
          if (i != except && _concrete[i].nodeId != null) _concrete[i].nodeId!,
      };

  int? _poolUsedAt(String poolId, {int? except}) {
    for (int i = 0; i < _concrete.length; i++) {
      if (i != except && _concrete[i].poolId == poolId) return i;
    }
    return null;
  }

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

  void _replaceHop(int index, ChainHop hop) {
    final List<ChainHop> hops = List<ChainHop>.of(_concrete);
    hops[index] = hop;
    _emit(hops);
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

  /// Switch one hop between 经过池 and 指定节点. The first usable
  /// unused candidate is preselected so the hop is never empty,
  /// and its picker opens right away so the preselection is
  /// visible and changeable instead of silently saved.
  void _onKindSelected(int index, ChainFrontMode mode) {
    final ChainHop current = _concrete[index];
    if (current.mode == mode) return;
    final ChainHop next;
    if (mode == ChainFrontMode.node) {
      String? pick;
      for (final ProxyNode node in _candidates) {
        if (!_usedNodes(except: index).contains(node.id)) {
          pick = node.id;
          break;
        }
      }
      next = ChainHop.node(pick ?? '');
    } else {
      final String? pick = firstUsableChainPool(
        widget.pools,
        exitPoolId: widget.exitPoolId,
        membersOf: widget.membersOf,
        nodeById: _nodeById,
        usedPoolIds: _usedPools(except: index),
      )?.id;
      next = ChainHop.pool(pick ?? '');
    }
    setState(() {
      _expandedNodePicker = mode == ChainFrontMode.node ? index : null;
      _expandedPoolPicker = mode == ChainFrontMode.pool ? index : null;
    });
    _replaceHop(index, next);
  }

  void _addHop() {
    if (_concrete.length >= kMaxChainHops) return;
    final ChainHop hop = _defaultHop(first: _concrete.isEmpty);
    if (!hop.isConcrete) {
      setState(() => _notice = '现在没有可用的池或节点能当一跳（池为空/已用完，'
          '节点为 WireGuard 或已用完）。先导入订阅或新建出口池，再添加。');
      return;
    }
    final int index = _concrete.length;
    setState(() {
      _expandedNodePicker = hop.mode == ChainFrontMode.node ? index : null;
      _expandedPoolPicker = hop.mode == ChainFrontMode.pool ? index : null;
      _notice = null;
    });
    _emit(<ChainHop>[..._concrete, hop]);
  }

  void _deleteHop(int index) {
    final List<ChainHop> before = List<ChainHop>.of(_concrete);
    final bool tail = _tailInherit;
    final List<ChainHop> after = List<ChainHop>.of(_concrete)..removeAt(index);
    setState(() {
      _expandedNodePicker = null;
      _expandedPoolPicker = null;
    });
    _emit(after, tailInherit: tail);
    showSkyUndoSnackBar(
      context,
      '已删除第 ${index + 1} 跳',
      onUndo: () {
        if (!mounted) return;
        _emit(before, tailInherit: tail);
      },
    );
  }

  void _moveHop(int from, int to) {
    if (from == to || to < 0 || to >= _concrete.length) return;
    final List<ChainHop> hops = List<ChainHop>.of(_concrete);
    final ChainHop moved = hops.removeAt(from);
    hops.insert(to, moved);
    setState(() {
      _expandedNodePicker = null;
      _expandedPoolPicker = null;
    });
    _emit(hops);
  }

  Widget _pathChip(String label, {bool muted = false, bool danger = false}) {
    final Color border = danger
        ? context.palette.danger.withValues(alpha: 0.65)
        : muted
            ? context.palette.border
            : AppColors.accentViolet.withValues(alpha: 0.45);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        style: AppText.of(context).bodySmall(
          danger
              ? context.palette.danger
              : muted
                  ? context.palette.textMuted
                  : context.palette.textPrimary,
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

  /// Hop card title wording: 经过池「池名」 / 指定节点「节点名」.
  String _hopKindLabel(ChainHop hop) => switch (hop.mode) {
        ChainFrontMode.pool => '经过池「${_hopLabel(hop)}」',
        ChainFrontMode.node => '指定节点「${_hopLabel(hop)}」',
        ChainFrontMode.none || ChainFrontMode.inherit => '自带前置',
      };

  /// The node a pool hop currently dials through, when it is
  /// actually known: the caller's engine resolver (matched back
  /// to a unique member), a chain pool's last hop, or a manual
  /// pin. Auto pools without a resolver answer stay unknown —
  /// the path says 待选节点 instead of guessing.
  ProxyNode? _poolCurrentNode(ExitPool pool) {
    final String? resolved = widget.poolCurrentExitNameOf?.call(pool);
    if (resolved != null && resolved.isNotEmpty) {
      final List<ProxyNode> matches = <ProxyNode>[
        for (final ProxyNode member in widget.membersOf(pool))
          if (member.name == resolved) member,
      ];
      if (matches.length == 1) return matches.single;
      return null;
    }
    if (pool.isChain) {
      return _chainLastNode(pool, <String>{pool.id});
    }
    if (pool.selectorType == SelectorType.manual) {
      for (final ProxyNode member in widget.membersOf(pool)) {
        if (member.id == pool.selectedNodeId) return member;
      }
    }
    return null;
  }

  /// Last-hop node of a proxy-chain pool, following a pool
  /// last hop into that pool's current node (cycle-guarded).
  ProxyNode? _chainLastNode(ExitPool pool, Set<String> visiting) {
    if (pool.chainHops.isEmpty) return null;
    final ChainHop last = pool.chainHops.last;
    if (last.mode == ChainFrontMode.node) return _nodeById(last.nodeId);
    if (last.mode == ChainFrontMode.pool &&
        last.poolId != null &&
        visiting.add(last.poolId!)) {
      final ExitPool? hopPool = _poolById(last.poolId);
      if (hopPool == null) return null;
      if (hopPool.isChain) return _chainLastNode(hopPool, visiting);
      return _poolCurrentNode(hopPool);
    }
    return null;
  }

  /// Current-node name for the path, or null when the pool has
  /// not picked one yet （待选节点）. Direct/reject pins name
  /// themselves.
  String? _poolCurrentName(ExitPool pool) {
    final String? resolved = widget.poolCurrentExitNameOf?.call(pool);
    if (resolved != null && resolved.isNotEmpty) return resolved;
    final ProxyNode? current = _poolCurrentNode(pool);
    if (current != null) return current.name;
    if (pool.selectorType == SelectorType.manual && !pool.isChain) {
      if (pool.selectedNodeId == kDirectMemberId && pool.includeDirect) {
        return '直连';
      }
      if (pool.selectedNodeId == kRejectMemberId) return '拦截';
    }
    return null;
  }

  /// Live path diagram — the only place the whole route is
  /// stated. Pool hops name the node currently dialed through
  /// （第N跳 · 节点名（经过池「池名」）); a pool that has not
  /// picked one says 待选节点. Legacy middle inherit hops keep
  /// a muted marker so the diagram never understates the
  /// stored route.
  Widget _pathDiagram() {
    final List<Widget> chips = <Widget>[_pathChip('本机')];
    void addChip(Widget chip) {
      chips.add(_pathArrow());
      chips.add(chip);
    }

    if (widget.enabled) {
      int concreteIndex = 0;
      bool tailChipShown = false;
      for (int i = 0; i < widget.hops.length; i++) {
        final ChainHop hop = widget.hops[i];
        switch (hop.mode) {
          case ChainFrontMode.none:
            break;
          case ChainFrontMode.inherit:
            final bool trailing =
                widget.hops.skip(i + 1).every((ChainHop h) => !h.isConcrete);
            if (trailing) {
              if (!tailChipShown) {
                tailChipShown = true;
                addChip(_pathChip(
                  widget.selfFrontNames.isEmpty
                      ? '出口自带前置（无）'
                      : '出口自带前置「${widget.selfFrontNames.join('、')}」',
                  muted: widget.selfFrontNames.isEmpty,
                ));
              }
            } else {
              addChip(_pathChip('自带前置（旧）', muted: true));
            }
          case ChainFrontMode.node:
            concreteIndex++;
            final ProxyNode? node = _nodeById(hop.nodeId);
            addChip(_pathChip(
              node == null
                  ? '第$concreteIndex跳 · 失效节点（已删除）'
                  : '第$concreteIndex跳 · ${node.name}（指定节点）',
              danger: node == null,
            ));
          case ChainFrontMode.pool:
            concreteIndex++;
            final ExitPool? pool = _poolById(hop.poolId);
            if (pool == null) {
              addChip(_pathChip(
                '第$concreteIndex跳 · 失效池（已删除）',
                danger: true,
              ));
            } else {
              final String? current = _poolCurrentName(pool);
              addChip(_pathChip(
                current == null
                    ? '第$concreteIndex跳 · ${pool.name} · 待选节点'
                    : '第$concreteIndex跳 · $current（经过池「${pool.name}」）',
                muted: current == null,
              ));
            }
        }
      }
      if (concreteIndex == 0 && !tailChipShown) {
        addChip(_pathChip('未添加跳', muted: true));
      }
    } else if (widget.selfFrontNames.isNotEmpty) {
      addChip(_pathChip(
        widget.selfFrontNames.length == 1
            ? '前置（经「${widget.selfFrontNames.first}」中转·自带）'
            : '前置（自带 ${widget.selfFrontNames.length} 个）',
      ));
    } else {
      addChip(_pathChip('前置（无）', muted: true));
    }
    if (!widget.lastHopIsExit) {
      addChip(_pathChip('出口（${widget.exitLabel}）'));
    }
    addChip(_pathChip('目标'));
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
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: chips,
      ),
    );
  }

  /// The explicit per-hop 池/节点 toggle: 经过池 (its own mode picks the member) or 指定节点
  /// from the unified all-nodes template. Switching kind keeps
  /// the dedup/cycle guards in [_onKindSelected] (preselect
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
              onTap: selected ? null : () => _onKindSelected(index, mode),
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
        kindButton(
          buttonKey: 'chain-hop-kind-pool-$index',
          label: context.pick('经过池', 'Via pool'),
          selected: hop.mode == ChainFrontMode.pool,
          mode: ChainFrontMode.pool,
        ),
        const SizedBox(width: AppSpacing.sm),
        kindButton(
          buttonKey: 'chain-hop-kind-node-$index',
          label: context.pick('指定节点', 'Specific node'),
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
      final ProxyNode? last = _chainLastNode(pool, <String>{pool.id});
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

  /// Current node dialed through this hop, when known. Pool
  /// hops resolve through [_poolCurrentNode]; node hops are
  /// themselves. Null = 待选节点 / stale / direct / reject.
  ProxyNode? _hopCurrentNode(ChainHop hop) => switch (hop.mode) {
        ChainFrontMode.node => _nodeById(hop.nodeId),
        ChainFrontMode.pool => switch (_poolById(hop.poolId)) {
            final ExitPool pool => _poolCurrentNode(pool),
            null => null,
          },
        ChainFrontMode.none || ChainFrontMode.inherit => null,
      };

  /// Latency wording + status for the hop's current node. A
  /// fresh 测整条链 result wins over the stored record.
  ({String label, Color color}) _hopLatency(int index, ChainHop hop) {
    final ProxyNode? node = _hopCurrentNode(hop);
    final ProbeResult? probed = _chainProbeResults[index];
    if (probed != null) {
      return probed.ok
          ? (
              label: '${probed.latencyMs} ms',
              color: context.palette.success,
            )
          : (
              label: probed.failureLabel ?? '未测通',
              color: context.palette.danger,
            );
    }
    if (node == null) {
      final bool stale = (hop.mode == ChainFrontMode.pool &&
              _poolById(hop.poolId) == null) ||
          (hop.mode == ChainFrontMode.node && _nodeById(hop.nodeId) == null);
      return (
        label: stale ? '已失效' : '待选节点',
        color: stale ? context.palette.danger : context.palette.textMuted,
      );
    }
    final NodeLatency? latency = widget.latencyOf?.call(node.id);
    if (latency == null) {
      return (label: '未测速', color: context.palette.textMuted);
    }
    return latency.ok
        ? (label: '${latency.latencyMs} ms', color: context.palette.success)
        : (
            label: latency.failureLabel ?? '未测通',
            color: context.palette.danger,
          );
  }

  /// One small line per hop: what happens when it breaks, and
  /// whether its own front stacks. No reminder card repeating
  /// the pool name / current node / mode the card already shows.
  String _hopFailureLine(int index, ChainHop hop) {
    final String ownFront = index == 0 ? '第1跳自带的前置（如有）会一起走。' : '这一跳自带的前置不叠加。';
    return switch (hop.mode) {
      ChainFrontMode.pool when _poolById(hop.poolId) == null =>
        '这一跳的池已被删除，已原样保留；重新选池或改指定节点，'
            '保存前不会自动跳过。',
      ChainFrontMode.pool => switch (_poolById(hop.poolId)!) {
          final ExitPool pool
              when pool.selectorType == SelectorType.manual && !pool.isChain =>
            '手动固定：当前节点断开不会自动换池内其他成员；'
                '池全不可用时整链断开，不跳过这一跳。$ownFront',
          _ => '池内节点断开会按池模式换其他成员，整链继续；'
              '池全不可用时整链断开，不跳过这一跳。$ownFront',
        },
      ChainFrontMode.node when _nodeById(hop.nodeId) == null =>
        '这一跳的节点已被删除，已原样保留；重新指定节点或改经过池，'
            '保存前不会自动跳过。',
      ChainFrontMode.node => '指定节点断开时没有替补，整链在这一跳断开，'
          '不会自动跳到下一跳。$ownFront',
      ChainFrontMode.none || ChainFrontMode.inherit => '',
    };
  }

  Widget _hopCard(int index) {
    final ChainHop hop = _concrete[index];
    final bool isLast = index == _concrete.length - 1;
    final ({String label, Color color}) latency = _hopLatency(index, hop);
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
              ReorderableDragStartListener(
                index: index,
                child: Tooltip(
                  message: context.pick('拖动排序', 'Drag to reorder'),
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: Icon(
                      Icons.drag_indicator,
                      key: ValueKey<String>('chain-hop-drag-$index'),
                      size: 20,
                      color: context.palette.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '第 ${index + 1} 跳 · ${_hopKindLabel(hop)}',
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: latency.color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                latency.label,
                key: ValueKey<String>('chain-hop-latency-$index'),
                style: AppText.of(context).caption(latency.color),
              ),
              const SizedBox(width: AppSpacing.sm),
              SkyMoreActionsButton<String>(
                key: ValueKey<String>('chain-hop-more-$index'),
                tooltip: context.pick('这一跳的更多操作', 'More hop actions'),
                compact: true,
                onSelected: (String action) => switch (action) {
                  'up' => _moveHop(index, index - 1),
                  'down' => _moveHop(index, index + 1),
                  _ => _deleteHop(index),
                },
                itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                  if (index > 0)
                    PopupMenuItem<String>(
                      key: ValueKey<String>('chain-hop-up-$index'),
                      value: 'up',
                      child: Text(context.pick('上移', 'Move up')),
                    ),
                  if (!isLast)
                    PopupMenuItem<String>(
                      key: ValueKey<String>('chain-hop-down-$index'),
                      value: 'down',
                      child: Text(context.pick('下移', 'Move down')),
                    ),
                  PopupMenuItem<String>(
                    key: ValueKey<String>('chain-hop-delete-$index'),
                    value: 'delete',
                    child: Text(
                      context.pick('删除这一跳', 'Delete this hop'),
                      style: TextStyle(color: context.palette.danger),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _hopKindToggle(index, hop),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _hopFailureLine(index, hop),
            key: ValueKey<String>('chain-hop-failure-$index'),
            style: AppText.of(context).caption(),
          ),
          if (hop.mode == ChainFrontMode.node) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            if (_candidates.isEmpty)
              Text(
                '没有可用节点可指定（WireGuard 节点不能当前置，'
                '不在列表里）。先导入订阅，或改经过池。',
                style: AppText.of(context).bodySmall(),
              )
            else ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _expandedNodePicker == index
                          ? '全部节点 · ${_candidates.length} 个'
                          : '当前节点：${_nodeById(hop.nodeId)?.name ?? '未选'}'
                              '（全部节点 · ${_candidates.length} 个）',
                      style: AppText.of(context).caption(),
                    ),
                  ),
                  TextButton(
                    key: ValueKey<String>('chain-hop-pick-node-$index'),
                    onPressed: () => setState(
                      () => _expandedNodePicker =
                          _expandedNodePicker == index ? null : index,
                    ),
                    child: Text(
                      _expandedNodePicker == index
                          ? context.pick('收起', 'Collapse')
                          : context.pick('更换', 'Change'),
                    ),
                  ),
                ],
              ),
              if (_expandedNodePicker == index) ...<Widget>[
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
                  currentTitle: context.pick('当前节点', 'Current node'),
                  detourNameOf: (ExitNode n) => widget.detourNameOf?.call(n.id),
                  maxHeight: 280,
                  onSelected: (String id) {
                    final int? usedAt = _usedNodes(except: index).contains(id)
                        ? _concrete.indexWhere((ChainHop h) => h.nodeId == id)
                        : null;
                    if (usedAt != null) {
                      setState(
                        () => _notice =
                            '「${_nodeById(id)?.name ?? id}」已在第 ${usedAt + 1} 跳使用，'
                                '同一节点不能重复成环，已保持原选择。',
                      );
                      return;
                    }
                    setState(() => _expandedNodePicker = null);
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

  /// Pool picker, collapsed to the current pool + 更换 by
  /// default (same shape as the node picker). Expanded, every
  /// pool is one row stating its current exit, mode and member
  /// count; blocked pools （出口池本身 / 已在第N跳使用 / 空池 /
  /// 固定拦截…） stay visible but disabled with the reason, so
  /// dedup and cycle guards are readable instead of pools
  /// silently disappearing. A stored hop whose pool was
  /// deleted stays visible as-is (never auto-reselected); save
  /// validation blocks until the user picks a real pool.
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
                        context.pick('当前池', 'Current pool'),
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

    String poolDetail(ExitPool pool) {
      final int? usedAt = _poolUsedAt(pool.id, except: index);
      final String? blocked = usedAt != null
          ? '已在第 ${usedAt + 1} 跳使用，不能重复'
          : _blockReason(pool, except: index);
      return '当前选中：${_poolCurrentExitLabel(pool)}'
          ' · 模式：${pool.isChain ? '代理链' : _selectorLabel(pool.selectorType)}'
          ' · 成员 ${pool.isChain ? '${pool.chainHops.length} 跳' : '${widget.membersOf(pool).length} 个节点'}'
          '${blocked == null ? '' : ' · $blocked'}';
    }

    final ExitPool? currentPool = _poolById(hop.poolId);
    final bool expanded = _expandedPoolPicker == index;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                expanded
                    ? context.pick('选池（单选）', 'Pick a pool (single choice)')
                    : '当前池：${currentPool?.name ?? (stalePool ? '失效池（已删除）' : '未选')}'
                        '${currentPool == null ? '' : ' · 当前选中 ${_poolCurrentName(currentPool) ?? '待选节点'}'}',
                style: AppText.of(context).caption(),
              ),
            ),
            TextButton(
              key: ValueKey<String>('chain-hop-pick-pool-$index'),
              onPressed: () => setState(
                () => _expandedPoolPicker = expanded ? null : index,
              ),
              child: Text(
                expanded
                    ? context.pick('收起', 'Collapse')
                    : context.pick('更换', 'Change'),
              ),
            ),
          ],
        ),
        if (expanded) ...<Widget>[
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
              detail: poolDetail(pool),
              selected: hop.poolId == pool.id,
              enabled: _blockReason(pool, except: index) == null,
              onTap: () {
                setState(() => _expandedPoolPicker = null);
                _replaceHop(index, ChainHop.pool(pool.id));
              },
            ),
          if (!hasUsable) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '现在没有可选的池（其他池为空、固定拦截、已在其他跳使用，'
              '或就是当前出口池）。新建一个出口池，建完自动选上，'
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
                    final ExitPool? created =
                        await widget.onCreatePool!(context);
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
                          ? '已新建池「${created.name}」并选上，保存后生效。'
                          : '已新建「${created.name}」，但它$blocked；'
                              '给它加可用节点后就能选。';
                      if (blocked == null) _expandedPoolPicker = null;
                    });
                    if (blocked == null) {
                      _replaceHop(index, ChainHop.pool(created.id));
                    }
                  },
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(context.pick('新建出口池', 'New exit pool')),
                ),
              ),
            ],
          ],
        ],
      ],
    );
  }

  /// 测整条链: probe each hop's current node one by one and
  /// report per hop. The probe is a direct TCP connect to that
  /// node alone, so the total is an estimate sum — labelled as
  /// such, never dressed up as through-the-chain latency.
  Future<void> _testChain() async {
    if (_testingChain || _concrete.isEmpty) return;
    setState(() {
      _testingChain = true;
      _chainProbeResults = <int, ProbeResult>{};
      _chainProbeSummary = null;
    });
    final Map<int, ProbeResult> results = <int, ProbeResult>{};
    for (int i = 0; i < _concrete.length; i++) {
      final ProxyNode? node = _hopCurrentNode(_concrete[i]);
      final ProbeResult result = node == null
          ? const ProbeResult(error: '待选节点')
          : await (widget.chainProbeNode ?? probeNode)(node);
      results[i] = result;
      if (!mounted) return;
      setState(() => _chainProbeResults = Map<int, ProbeResult>.of(results));
    }
    final List<int> failed = <int>[
      for (int i = 0; i < results.length; i++)
        if (!results[i]!.ok) i,
    ];
    final String summary;
    if (failed.isEmpty) {
      final int total = results.values
          .fold<int>(0, (int sum, ProbeResult r) => sum + (r.latencyMs ?? 0));
      summary = '逐跳直连延迟合计约 $total ms'
          '（每跳单独 TCP 建连估算，不是经整条链的实际延迟）。';
    } else {
      summary = '第 ${failed.map((int i) => i + 1).join('、')} 跳未测通：'
          '${failed.map((int i) => results[i]!.failureLabel ?? '未连通').join('、')}。'
          '这是逐跳直连 TCP 估算，不是经链实测；'
          '池跳换成员后可再测。';
    }
    if (!mounted) return;
    setState(() {
      _testingChain = false;
      _chainProbeSummary = summary;
    });
  }

  Widget _tailSwitch() {
    final bool on = _tailInherit;
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.pick('带上出口自带前置', 'Include exit own front'),
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                widget.selfFrontNames.isEmpty
                    ? '出口没有自带前置，打开也不会多一跳。'
                    : on
                        ? '开：出口自带前置（${widget.selfFrontNames.join('、')}）'
                            '排在各跳之后一起走。'
                        : '关：不带出口自带前置'
                            '（${widget.selfFrontNames.join('、')}），只走上面各跳。',
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        KeyedSubtree(
          key: const ValueKey<String>('chain-tail-inherit-switch'),
          child: skyIosSwitch(
            context,
            value: on,
            onChanged: (bool v) => _emit(_concrete, tailInherit: v),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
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
                    widget.lastHopIsExit
                        ? '按下面跳的顺序拨号，本机 → 跳1 → … → 最后一跳为出口。'
                        : widget.enabled
                            ? '开：按下面跳的顺序拨号，本机 → 跳1 → … → 出口。'
                            : (widget.offSubtitle ?? '关：不加链式前置，自带前置（如有）照常生效。'),
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            if (!widget.lastHopIsExit)
              KeyedSubtree(
                key: const ValueKey<String>('chain-hops-switch'),
                child: skyIosSwitch(
                  context,
                  value: widget.enabled,
                  onChanged: (bool v) {
                    widget.onEnabledChanged(v);
                    if (v && widget.hops.isEmpty) {
                      final ChainHop hop = _defaultHop(first: true);
                      if (hop.isConcrete) {
                        setState(() {
                          _expandedNodePicker =
                              hop.mode == ChainFrontMode.node ? 0 : null;
                          _expandedPoolPicker =
                              hop.mode == ChainFrontMode.pool ? 0 : null;
                        });
                        _emit(<ChainHop>[hop], tailInherit: false);
                      } else {
                        _emit(const <ChainHop>[], tailInherit: false);
                      }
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
          if (_hasLegacyInherit) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '这条旧链中间还带自带前置，路径图里标了「自带前置（旧）」。'
              '不改直接保存会原样保留；只要改动这条链，就会按新规则'
              '去掉中间叠加（第1跳与出口自带前置不受影响）。',
              key: const ValueKey<String>('chain-legacy-inherit-notice'),
              style: AppText.of(context).caption(context.palette.warning),
            ),
          ],
          if (_concrete.isEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _tailInherit
                  ? '还没有跳：添加一跳后直接选经过池或指定节点；'
                      '现在只带出口自带前置。'
                  : '还没有跳：添加一跳后直接选经过池或指定节点；'
                      '现在出口自带前置不生效。',
              style: AppText.of(context).bodySmall(),
            ),
          ] else
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: _concrete.length,
              onReorderItem: _moveHop,
              itemBuilder: (BuildContext context, int index) => KeyedSubtree(
                key: ValueKey<String>(
                    'chain-hop-item-$index-${_concrete[index].encode}'),
                child: _hopCard(index),
              ),
            ),
          if (!widget.lastHopIsExit) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _tailSwitch(),
          ],
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              if (_concrete.length >= kMaxChainHops)
                Text(
                  '最多 $kMaxChainHops 跳；再加只会更慢更容易断。',
                  style: AppText.of(context).caption(),
                )
              else
                OutlinedButton.icon(
                  key: const ValueKey<String>('chain-hop-add'),
                  onPressed: _addHop,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(context.pick('添加一跳', 'Add a hop')),
                ),
              OutlinedButton(
                key: const ValueKey<String>('chain-test-all'),
                onPressed:
                    _testingChain || _concrete.isEmpty ? null : _testChain,
                child: Text(
                  _testingChain
                      ? context.pick('测速中…', 'Testing…')
                      : context.pick('测整条链', 'Test whole chain'),
                ),
              ),
            ],
          ),
          if (_chainProbeSummary != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _chainProbeSummary!,
              key: const ValueKey<String>('chain-test-summary'),
              style: AppText.of(context).caption(),
            ),
          ],
        ],
      ],
    );
  }
}
