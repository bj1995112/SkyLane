/// Shared multi-hop chain editor （链式代理多跳） used verbatim by
/// the rule editor （规则前置） and the node upstream sheet
/// （代理页节点菜单设置/更换上游）: one switch, a path diagram
/// （本机 → 跳1 → 跳2 → … → 出口 → 目标）, and hop cards that each
/// repeat the same four choices （不用 / 跟随节点自带 / 选单个节点 /
/// 选前置池）, deletable and reorderable. Candidate disabling,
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
    setState(() => _expandedPicker = null);
    _replaceHop(index, next);
  }

  Widget _pathChip(String role, String value, {bool muted = false}) {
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
        role == value ? value : '$role · $value',
        style: AppText.of(context).bodySmall(
          muted ? context.palette.textMuted : context.palette.textPrimary,
        ),
      ),
    );
  }

  Widget _pathArrow() => Icon(
        Icons.arrow_forward,
        size: 16,
        color: context.palette.textMuted,
      );

  String _hopLabel(ChainHop hop) => chainHopLabel(
        hop,
        nodeNameOf: (String? id) => _nodeById(id)?.name,
        poolNameOf: (String? id) => _poolById(id)?.name,
      );

  Widget _pathDiagram() {
    final List<Widget> chips = <Widget>[_pathChip('本机', '本机')];
    if (widget.enabled) {
      for (int i = 0; i < widget.hops.length; i++) {
        chips.add(_pathArrow());
        chips.add(_pathChip(
          '跳${i + 1}',
          _hopLabel(widget.hops[i]),
          muted: widget.hops[i].mode == ChainFrontMode.none ||
              (widget.hops[i].mode == ChainFrontMode.inherit &&
                  widget.selfFrontNames.isEmpty),
        ));
      }
      if (widget.hops.isEmpty) {
        chips.add(_pathArrow());
        chips.add(_pathChip('前置', '未添加跳', muted: true));
      }
    } else if (widget.selfFrontNames.isNotEmpty) {
      chips.add(_pathArrow());
      chips.add(_pathChip(
        '前置',
        widget.selfFrontNames.length == 1
            ? '经「${widget.selfFrontNames.first}」中转（自带）'
            : '自带前置（${widget.selfFrontNames.length} 个）',
      ));
    } else {
      chips.add(_pathArrow());
      chips.add(_pathChip('前置', '无', muted: true));
    }
    chips.add(_pathArrow());
    chips.add(_pathChip('出口', widget.exitLabel));
    chips.add(_pathArrow());
    chips.add(_pathChip('目标', '目标'));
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
                  '第 ${index + 1} 跳 · ${_hopLabel(hop)}',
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
                        final List<ChainHop> hops =
                            List<ChainHop>.of(widget.hops);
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
                        final List<ChainHop> hops =
                            List<ChainHop>.of(widget.hops);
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
                icon: Icon(Icons.delete_outline,
                    size: 18, color: context.palette.danger),
              ),
            ],
          ),
          ChoiceChips(
            options: const <String>['不用', '跟随节点自带', '选单个节点', '选前置池'],
            selected: switch (hop.mode) {
              ChainFrontMode.none => '不用',
              ChainFrontMode.inherit => '跟随节点自带',
              ChainFrontMode.node => '选单个节点',
              ChainFrontMode.pool => '选前置池',
            },
            onSelected: (String v) => _onModeSelected(
              index,
              switch (v) {
                '跟随节点自带' => ChainFrontMode.inherit,
                '选单个节点' => ChainFrontMode.node,
                '选前置池' => ChainFrontMode.pool,
                _ => ChainFrontMode.none,
              },
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            switch (hop.mode) {
              ChainFrontMode.none => isLast && widget.selfFrontNames.isNotEmpty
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
            style: AppText.of(context).caption(),
          ),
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
                    onPressed: () => setState(() => _expandedPicker =
                        _expandedPicker == index ? null : index),
                    child: Text(_expandedPicker == index
                        ? context.pick('收起', 'Collapse')
                        : context.pick('更换', 'Change')),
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
                      setState(() =>
                          _notice = '「${_nodeById(id)?.name ?? id}」已在其他跳使用，'
                              '同一节点不能重复成环，已保持原选择。');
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
            _poolDropdown(index, hop),
          ],
        ],
      ),
    );
  }

  Widget _poolDropdown(int index, ChainHop hop) {
    final bool hasUsable = widget.pools
        .any((ExitPool p) => _blockReason(p, except: index) == null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('前置池', style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        DropdownButtonFormField<String>(
          key: ValueKey<String>('chain-hop-pool-$index-${hop.poolId}'),
          initialValue: hop.poolId ?? '',
          isExpanded: true,
          itemHeight: null,
          decoration: skyInputDecoration(context, label: ''),
          items: <DropdownMenuItem<String>>[
            const DropdownMenuItem<String>(
              value: '',
              enabled: false,
              child: Text('（请选择前置池）'),
            ),
            // A stored hop whose pool was deleted stays visible
            // as-is (never auto-reselected); save validation
            // blocks until the user picks a real pool.
            if (hop.poolId != null &&
                hop.poolId!.isNotEmpty &&
                _poolById(hop.poolId) == null)
              DropdownMenuItem<String>(
                value: hop.poolId,
                enabled: false,
                child: Text('失效池（已删除，请重新选择）',
                    style: TextStyle(color: context.palette.danger)),
              ),
            for (final ExitPool pool in widget.pools)
              DropdownMenuItem<String>(
                value: pool.id,
                enabled: _blockReason(pool, except: index) == null,
                child: Text(
                  _blockReason(pool, except: index) == null
                      ? '${pool.name} · ${_selectorLabel(pool.selectorType)}'
                          ' · ${widget.membersOf(pool).length} 个节点'
                      : '${pool.name} · ${_selectorLabel(pool.selectorType)}'
                          ' · ${_blockReason(pool, except: index)}',
                  style: TextStyle(
                    fontSize: AppType.body,
                    color: _blockReason(pool, except: index) == null
                        ? null
                        : context.palette.textMuted,
                  ),
                ),
              ),
          ],
          onChanged: (String? v) {
            if (v != null && v.isNotEmpty) {
              _replaceHop(index, ChainHop.pool(v));
            }
          },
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
            Text(
              '还没有跳：添加一跳，或关闭上面的开关。',
              style: AppText.of(context).bodySmall(),
            ),
        ],
      ],
    );
  }
}
