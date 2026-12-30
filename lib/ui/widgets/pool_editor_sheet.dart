/// Unified exit-pool editor shared by 代理 → 分组 and 策略 → 出口池.
///
/// One sheet, one data model ([ExitPool]) for both entry points:
/// name, selector mode （手动 / 自动 / 智能 / 故障转移 / 负载均衡） and
/// membership where **every node can be picked individually**.
///
/// Membership keeps the model's three layers visible instead of
/// flattening them into a static list:
///  * dynamic inclusion — 全部节点 ([ExitPool.includeAll]) or
///    regions ([ExitPool.regionFilter]); future nodes from a
///    subscription update join automatically;
///  * explicit picks ([ExitPool.nodeIds]);
///  * per-node exclusions ([ExitPool.excludedNodeIds]) — unchecking
///    a dynamically included node records an exclusion rather than
///    freezing the whole pool into today's node table.
///
/// A node's checkbox always shows its *effective* membership, so
/// what the user sees is exactly what the compiler will use.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../data/node_view.dart' show regionNameOf;
import 'common_widgets.dart';
import 'exit_node_tile.dart' show RegionBadge;

/// One selectable node row in the pool editor. Callers adapt their
/// own view models (proxy page `ExitNode`, strategy `ProxyNode`)
/// into this shape so both entries render identically.
class PoolEditorNode {
  const PoolEditorNode({
    required this.id,
    required this.name,
    required this.regionCode,
    required this.protocolLabel,
    required this.sourceName,
    this.latencyLabel = '',
    this.sourceId = kManualSourceId,
    this.protocolWire = '',
  });

  final String id;
  final String name;

  /// Upper-case region code (`HK`, `JP`, ...); `--` when unknown.
  final String regionCode;
  final String protocolLabel;

  /// Owning subscription name (or 手动添加）, for 按订阅 grouping.
  final String sourceName;
  final String latencyLabel;

  /// Owning subscription id ([kManualSourceId] for manual
  /// nodes), for the 来源 dynamic condition.
  final String sourceId;

  /// [ProxyProtocol.wireName], for the 协议 dynamic condition.
  final String protocolWire;

  String get regionName => regionNameOf(regionCode == '--' ? null : regionCode);
}

/// Outcome of the editor sheet: either a pool to upsert, or a
/// delete request for [existing] (the caller runs the reference
/// check through the engine and reports the result).
class PoolEditorResult {
  const PoolEditorResult.save(this.pool) : deleteRequested = false;
  const PoolEditorResult.delete()
      : pool = null,
        deleteRequested = true;

  final ExitPool? pool;
  final bool deleteRequested;
}

/// Selector modes offered by the editor, in display order.
const List<(SelectorType, String, String)> poolSelectorModes =
    <(SelectorType, String, String)>[
  (
    SelectorType.manual,
    '手动',
    '固定使用下方指定的节点，不定期测速、不因延迟切换；'
        '确认故障后按全局「手动故障切换」开关切同池最快可用节点，仍为手动'
  ),
  (SelectorType.auto, '自动', '定期测速，选延迟最低的节点'),
  (SelectorType.smart, '智能', '更频繁测速，延迟接近时不频繁切换'),
  // sing-box has no ordered-failover or load-balancing outbound:
  // both compile to urltest (frequent probing). Say so plainly
  // instead of promising first-healthy ordering / connection
  // spreading the kernel does not do.
  (SelectorType.failover, '故障转移', '频繁测速选当前最优，失效时快速切换（urltest 近似，非按顺序转移）'),
  (SelectorType.loadBalance, '负载均衡', '频繁测速选当前最优（urltest 近似，内核无真负载均衡，不分摊连接）'),
];

String poolSelectorLabel(SelectorType type) => poolSelectorModes
    .firstWhere((m) => m.$1 == type, orElse: () => poolSelectorModes[1])
    .$2;

/// Opens the unified pool editor.
///
/// [existing] is the stored pool being edited (null = create).
/// [initialName] / [initialPickedIds] / [initialSelector] seed a
/// creation that is not backed by a stored pool yet (e.g. turning
/// a region group on the proxy page into a real pool).
/// [otherPoolNames] drives the duplicate-name hint.
Future<PoolEditorResult?> showPoolEditorSheet(
  BuildContext context, {
  required List<PoolEditorNode> nodes,
  ExitPool? existing,
  String initialName = '',
  Set<String> initialPickedIds = const <String>{},
  SelectorType initialSelector = SelectorType.auto,
  List<String> otherPoolNames = const <String>[],
  bool allowDelete = true,
}) {
  return showModalBottomSheet<PoolEditorResult>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => _PoolEditorSheet(
      nodes: nodes,
      existing: existing,
      initialName: initialName,
      initialPickedIds: initialPickedIds,
      initialSelector: initialSelector,
      otherPoolNames: otherPoolNames,
      allowDelete: allowDelete,
    ),
  );
}

enum _GroupMode { region, source }

class _PoolEditorSheet extends StatefulWidget {
  const _PoolEditorSheet({
    required this.nodes,
    required this.existing,
    required this.initialName,
    required this.initialPickedIds,
    required this.initialSelector,
    required this.otherPoolNames,
    required this.allowDelete,
  });

  final List<PoolEditorNode> nodes;
  final ExitPool? existing;
  final String initialName;
  final Set<String> initialPickedIds;
  final SelectorType initialSelector;
  final List<String> otherPoolNames;
  final bool allowDelete;

  @override
  State<_PoolEditorSheet> createState() => _PoolEditorSheetState();
}

class _PoolEditorSheetState extends State<_PoolEditorSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _searchController;
  late SelectorType _selector;
  late bool _includeAll;
  late bool _includeDirect;
  late bool _includeReject;
  late final Set<String> _regions;
  late final Set<String> _sources;
  late final Set<String> _protocols;
  late final TextEditingController _nameIncludeController;
  late final TextEditingController _nameExcludeController;
  late final TextEditingController _multiplierController;
  late final TextEditingController _urltestUrlController;
  late final TextEditingController _urltestIntervalController;
  late final TextEditingController _urltestToleranceController;
  late final Set<String> _picked;
  late final Set<String> _excluded;
  String? _manualNodeId;
  bool _nameDirty = false;
  String _query = '';
  _GroupMode _groupMode = _GroupMode.region;
  bool _hideSelected = false;
  String? _error;

  bool get _isChain => widget.existing?.isChain ?? false;
  bool get _isNew => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final ExitPool? old = widget.existing;
    _selector = old?.selectorType ?? widget.initialSelector;
    _includeAll = old?.includeAll ?? false;
    _includeDirect = old?.includeDirect ?? false;
    _includeReject = old?.includeReject ?? false;
    _regions = <String>{
      for (final String r in old?.regionFilter ?? const <String>[])
        r.toUpperCase(),
    };
    _sources = <String>{...?old?.sourceSubscriptionIds};
    _protocols = <String>{...?old?.protocolFilter};
    _nameIncludeController =
        TextEditingController(text: old?.nameKeywords.join(', ') ?? '');
    _nameExcludeController =
        TextEditingController(text: old?.nameExcludeKeywords.join(', ') ?? '');
    _multiplierController = TextEditingController(
      text: old?.excludeMultiplierAbove == null
          ? ''
          : _trimNumber(old!.excludeMultiplierAbove!),
    );
    _urltestUrlController = TextEditingController(text: old?.urltestUrl ?? '');
    _urltestIntervalController = TextEditingController(
      text: old?.urltestIntervalSeconds?.toString() ?? '',
    );
    _urltestToleranceController = TextEditingController(
      text: old?.urltestToleranceMs?.toString() ?? '',
    );
    // Keep ids that are not in the current node list (node
    // temporarily gone after a subscription update, or the caller
    // passed a subset): filtering them out here silently dropped
    // pool members / exclusions on every save, even a rename-only
    // edit. Unknown ids simply do not render as rows; they stay
    // in the saved definition and revive if the node returns.
    _picked = <String>{...(old?.nodeIds ?? widget.initialPickedIds)};
    _excluded = <String>{...(old?.excludedNodeIds ?? const <String>[])};
    _manualNodeId = old?.selectedNodeId;
    _nameDirty = old != null || widget.initialName.isNotEmpty;
    _nameController = TextEditingController(
      text: old?.name ?? widget.initialName,
    );
    if (!_nameDirty) _nameController.text = _generatedName();
    _searchController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _searchController.dispose();
    _nameIncludeController.dispose();
    _nameExcludeController.dispose();
    _multiplierController.dispose();
    _urltestUrlController.dispose();
    _urltestIntervalController.dispose();
    _urltestToleranceController.dispose();
    super.dispose();
  }

  static String _trimNumber(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  static List<String> _splitKeywords(String text) => text
      .split(RegExp(r'[,，]'))
      .map((String k) => k.trim())
      .where((String k) => k.isNotEmpty)
      .toList();

  String _generatedName() {
    if (_includeAll) return '全部节点';
    if (_regions.isEmpty) return '';
    final List<String> ordered =
        _regionCounts().keys.where(_regions.contains).toList();
    return ordered.map(regionNameOf).join('+');
  }

  void _refreshGeneratedName() {
    if (!_nameDirty) _nameController.text = _generatedName();
  }

  Map<String, int> _regionCounts() {
    final Map<String, int> counts = <String, int>{};
    for (final PoolEditorNode n in widget.nodes) {
      if (n.regionCode == '--' || n.regionCode.isEmpty) continue;
      counts[n.regionCode] = (counts[n.regionCode] ?? 0) + 1;
    }
    // Keep stored regions visible even if no current node matches,
    // so editing never silently drops the dynamic definition.
    for (final String r in _regions) {
      counts.putIfAbsent(r, () => 0);
    }
    final List<MapEntry<String, int>> entries = counts.entries.toList()
      ..sort((a, b) {
        final int byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return Map<String, int>.fromEntries(entries);
  }

  /// The dynamic definition currently shown in the editor, as a
  /// probe pool so membership preview uses the exact compiler
  /// matcher ([poolDynamicMatches]).
  ExitPool get _dynamicProbe => ExitPool(
        id: 'pool-editor-probe',
        name: '',
        regionFilter: _regions.toList(),
        sourceSubscriptionIds: _sources.toList(),
        protocolFilter: _protocols.toList(),
        nameKeywords: _splitKeywords(_nameIncludeController.text),
        nameExcludeKeywords: _splitKeywords(_nameExcludeController.text),
        excludeMultiplierAbove:
            double.tryParse(_multiplierController.text.trim()),
        includeAll: _includeAll,
      );

  bool get _hasConditions =>
      _sources.isNotEmpty ||
      _protocols.isNotEmpty ||
      _nameIncludeController.text.trim().isNotEmpty ||
      _nameExcludeController.text.trim().isNotEmpty ||
      _multiplierController.text.trim().isNotEmpty;

  bool _coveredDynamically(PoolEditorNode node) {
    if (!_includeAll && _regions.isEmpty && !_hasConditions) return false;
    return poolDynamicMatches(
      _dynamicProbe,
      ProxyNode(
        id: node.id,
        name: node.name,
        protocol: ProxyProtocol.fromWire(node.protocolWire),
        server: '',
        port: 0,
        region: node.regionCode == '--' ? null : node.regionCode,
        subscriptionId: node.sourceId == kManualSourceId ? null : node.sourceId,
      ),
    );
  }

  /// Effective membership — mirrors the compiler exactly.
  bool _isMember(PoolEditorNode node) =>
      !_excluded.contains(node.id) &&
      (_coveredDynamically(node) || _picked.contains(node.id));

  int get _memberCount => widget.nodes.where(_isMember).length;

  bool get _hasMembershipDefinition =>
      _includeAll ||
      _regions.isNotEmpty ||
      _hasConditions ||
      _picked.isNotEmpty ||
      _includeDirect ||
      _includeReject;

  void _setMember(PoolEditorNode node, bool member) {
    setState(() {
      _error = null;
      if (member) {
        _excluded.remove(node.id);
        if (!_coveredDynamically(node)) _picked.add(node.id);
      } else {
        _picked.remove(node.id);
        if (_coveredDynamically(node)) _excluded.add(node.id);
        if (_manualNodeId == node.id) _manualNodeId = null;
      }
    });
  }

  List<PoolEditorNode> get _filtered {
    final String q = _query.trim().toLowerCase();
    return widget.nodes.where((PoolEditorNode n) {
      if (_hideSelected && _isMember(n)) return false;
      if (q.isEmpty) return true;
      return n.name.toLowerCase().contains(q) ||
          n.regionName.contains(q) ||
          n.regionCode.toLowerCase().contains(q) ||
          n.protocolLabel.toLowerCase().contains(q) ||
          n.sourceName.toLowerCase().contains(q);
    }).toList();
  }

  Map<String, List<PoolEditorNode>> _grouped(List<PoolEditorNode> nodes) {
    final Map<String, List<PoolEditorNode>> groups =
        <String, List<PoolEditorNode>>{};
    for (final PoolEditorNode n in nodes) {
      final String key = _groupMode == _GroupMode.region
          ? '${n.regionName} ${n.regionCode}'
          : n.sourceName;
      groups.putIfAbsent(key, () => <PoolEditorNode>[]).add(n);
    }
    final List<MapEntry<String, List<PoolEditorNode>>> entries =
        groups.entries.toList()
          ..sort((a, b) {
            final int byCount = b.value.length.compareTo(a.value.length);
            return byCount != 0 ? byCount : a.key.compareTo(b.key);
          });
    return Map<String, List<PoolEditorNode>>.fromEntries(entries);
  }

  void _bulk(List<PoolEditorNode> scope, String action) {
    setState(() {
      _error = null;
      for (final PoolEditorNode n in scope) {
        final bool member = _isMember(n);
        final bool target = switch (action) {
          'all' => true,
          'invert' => !member,
          _ => false,
        };
        if (target == member) continue;
        if (target) {
          _excluded.remove(n.id);
          if (!_coveredDynamically(n)) _picked.add(n.id);
        } else {
          _picked.remove(n.id);
          if (_coveredDynamically(n)) _excluded.add(n.id);
          if (_manualNodeId == n.id) _manualNodeId = null;
        }
      }
    });
  }

  String? _validate() {
    if (_nameController.text.trim().isEmpty) return '先给出口池起个名字';
    if (_isChain) return null;
    if (!_hasMembershipDefinition) {
      return '至少勾选一个节点，或选择全部 / 地区动态纳入';
    }
    if (_memberCount == 0 &&
        _picked.isEmpty &&
        !_includeDirect &&
        !_includeReject &&
        widget.nodes.isNotEmpty) {
      return '当前没有可用成员：勾选的节点都被排除了';
    }
    final String multiplier = _multiplierController.text.trim();
    if (multiplier.isNotEmpty &&
        (double.tryParse(multiplier) == null ||
            double.parse(multiplier) <= 0)) {
      return '排除倍率填一个正数，如 2 表示排除 2 倍以上节点';
    }
    final String probeUrl = _urltestUrlController.text.trim();
    if (probeUrl.isNotEmpty) {
      final Uri? uri = Uri.tryParse(probeUrl);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return '测速 URL 需是 http(s):// 开头的完整地址';
      }
    }
    final String interval = _urltestIntervalController.text.trim();
    if (interval.isNotEmpty &&
        (int.tryParse(interval) == null || int.parse(interval) < 60)) {
      return '测速间隔至少 60 秒';
    }
    final String tolerance = _urltestToleranceController.text.trim();
    if (tolerance.isNotEmpty &&
        (int.tryParse(tolerance) == null || int.parse(tolerance) < 0)) {
      return '测速容差填非负毫秒数';
    }
    return null;
  }

  void _save() {
    final String? error = _validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final ExitPool? old = widget.existing;
    final List<PoolEditorNode> members = widget.nodes.where(_isMember).toList();
    final String? selected = _isChain
        ? old!.selectedNodeId
        : (_manualNodeId == kDirectMemberId && _includeDirect) ||
                (_manualNodeId == kRejectMemberId && _includeReject)
            ? _manualNodeId
            : members.any((n) => n.id == _manualNodeId) ||
                    (_manualNodeId != null &&
                        _picked.contains(_manualNodeId) &&
                        !_excluded.contains(_manualNodeId))
                // Second arm: the pinned node is a preserved member
                // missing from the current node list; keep the pin
                // instead of silently re-pinning to the first row.
                ? _manualNodeId
                : (members.isEmpty ? null : members.first.id);
    Navigator.of(context).pop(
      PoolEditorResult.save(
        ExitPool(
          id: old?.id ?? 'pool-${DateTime.now().millisecondsSinceEpoch}',
          name: _nameController.text.trim(),
          // Chain pools keep their ordered hops untouched; the
          // chain editor owns membership for them.
          nodeIds: _isChain ? List<String>.of(old!.nodeIds) : _picked.toList(),
          regionFilter: _regions.toList(),
          excludedNodeIds: _isChain
              ? List<String>.of(old!.excludedNodeIds)
              : _excluded.toList(),
          chainNodeIds:
              _isChain ? List<String>.of(old!.chainNodeIds) : const <String>[],
          sourceSubscriptionIds: _isChain
              ? List<String>.of(old!.sourceSubscriptionIds)
              : _sources.toList(),
          protocolFilter: _isChain
              ? List<String>.of(old!.protocolFilter)
              : _protocols.toList(),
          nameKeywords: _isChain
              ? List<String>.of(old!.nameKeywords)
              : _splitKeywords(_nameIncludeController.text),
          nameExcludeKeywords: _isChain
              ? List<String>.of(old!.nameExcludeKeywords)
              : _splitKeywords(_nameExcludeController.text),
          excludeMultiplierAbove: _isChain
              ? old!.excludeMultiplierAbove
              : double.tryParse(_multiplierController.text.trim()),
          includeAll: _isChain ? old!.includeAll : _includeAll,
          includeDirect: _isChain ? old!.includeDirect : _includeDirect,
          includeReject: _isChain ? old!.includeReject : _includeReject,
          selectorType: _isChain ? old!.selectorType : _selector,
          selectedNodeId: selected,
          sourceSubscriptionId: old?.sourceSubscriptionId,
          urltestUrl: _isChain
              ? old!.urltestUrl
              : (_urltestUrlController.text.trim().isEmpty
                  ? null
                  : _urltestUrlController.text.trim()),
          urltestIntervalSeconds: _isChain
              ? old!.urltestIntervalSeconds
              : int.tryParse(_urltestIntervalController.text.trim()),
          urltestToleranceMs: _isChain
              ? old!.urltestToleranceMs
              : int.tryParse(_urltestToleranceController.text.trim()),
        ),
      ),
    );
  }

  Future<void> _confirmDelete() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除出口池'),
        content: Text('确定删除「${widget.existing!.name}」？被策略引用的池会被拒绝删除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style:
                TextButton.styleFrom(foregroundColor: context.palette.danger),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      Navigator.of(context).pop(const PoolEditorResult.delete());
    }
  }

  @override
  Widget build(BuildContext context) {
    final double sheetHeight = MediaQuery.of(context).size.height * 0.88;
    final List<PoolEditorNode> filtered = _filtered;
    final Map<String, List<PoolEditorNode>> groups = _grouped(filtered);
    // Flatten group headers + node rows for one lazy sliver list.
    final List<Object> entries = <Object>[
      for (final MapEntry<String, List<PoolEditorNode>> g
          in groups.entries) ...<Object>[(g.key, g.value), ...g.value],
    ];
    final String name = _nameController.text.trim();
    final bool duplicateName =
        name.isNotEmpty && widget.otherPoolNames.contains(name);
    final String modeHint =
        poolSelectorModes.firstWhere((m) => m.$1 == _selector).$3;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SizedBox(
        height: sheetHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: CustomScrollView(
                slivers: <Widget>[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                          AppSpacing.s18, AppSpacing.s10, AppSpacing.s18, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Center(
                            child: Container(
                              width: 40,
                              height: 5,
                              decoration: BoxDecoration(
                                color: context.palette.borderStrong,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            _isNew ? '新建出口池' : '编辑出口池',
                            style: AppText.of(context).sectionTitle(),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            '代理与策略共用同一出口池；每个节点都可单独勾选。',
                            style: AppText.of(context).caption(),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          TextField(
                            key: const ValueKey<String>('pool-editor-name'),
                            controller: _nameController,
                            onChanged: (_) => setState(() {
                              _nameDirty = true;
                              _error = null;
                            }),
                            decoration: skyInputDecoration(
                              context,
                              label: '名称',
                              hint: '如 日本池',
                              icon: Icons.label_outline,
                            ),
                          ),
                          if (duplicateName) ...<Widget>[
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              '已有同名出口池，保存后会有两个「$name」',
                              style: AppText.of(context)
                                  .caption(context.palette.warning),
                            ),
                          ],
                          const SizedBox(height: AppSpacing.md),
                          if (_isChain) ...<Widget>[
                            Text(
                              '这是代理链池：跳的顺序在「代理 → 分组 → 编辑代理链」里维护，'
                              '这里只改名称，不动成员。',
                              style: AppText.of(context).bodySmall(),
                            ),
                            const SizedBox(height: AppSpacing.md),
                          ] else ...<Widget>[
                            Text('选择模式', style: AppText.of(context).caption()),
                            const SizedBox(height: AppSpacing.sm),
                            ChoiceChips(
                              options:
                                  poolSelectorModes.map((m) => m.$2).toList(),
                              selected: poolSelectorLabel(_selector),
                              onSelected: (String label) => setState(() {
                                _selector = poolSelectorModes
                                    .firstWhere((m) => m.$2 == label)
                                    .$1;
                              }),
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                                _selector == SelectorType.manual
                                    ? context.pick(
                                        modeHint,
                                        'Pinned to the node chosen below, '
                                        'no periodic probing and no '
                                        'latency switching; a confirmed '
                                        'fault switches per the global '
                                        'manual fault switching switch, '
                                        'still manual',
                                      )
                                    : modeHint,
                                style: AppText.of(context).caption()),
                            const SizedBox(height: AppSpacing.md),
                            Text('动态纳入（新节点自动加入）',
                                style: AppText.of(context).caption()),
                            const SizedBox(height: AppSpacing.sm),
                            Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.sm,
                              children: <Widget>[
                                _dynamicChip(
                                  label: '全部 · ${widget.nodes.length}',
                                  selected: _includeAll,
                                  onTap: () => setState(() {
                                    _includeAll = !_includeAll;
                                    if (_includeAll) _regions.clear();
                                    _error = null;
                                    _refreshGeneratedName();
                                  }),
                                ),
                                for (final MapEntry<String, int> e
                                    in _regionCounts().entries)
                                  _dynamicChip(
                                    label:
                                        '${regionNameOf(e.key)} ${e.key} · ${e.value}',
                                    selected: _regions.contains(e.key),
                                    onTap: () => setState(() {
                                      _includeAll = false;
                                      if (!_regions.remove(e.key)) {
                                        _regions.add(e.key);
                                      }
                                      _error = null;
                                      _refreshGeneratedName();
                                    }),
                                  ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.sm,
                              children: <Widget>[
                                _dynamicChip(
                                  label: '直连 DIRECT',
                                  selected: _includeDirect,
                                  onTap: () => setState(() {
                                    _includeDirect = !_includeDirect;
                                    if (!_includeDirect &&
                                        _manualNodeId == kDirectMemberId) {
                                      _manualNodeId = null;
                                    }
                                    _error = null;
                                  }),
                                ),
                                _dynamicChip(
                                  label: '拦截 REJECT',
                                  selected: _includeReject,
                                  onTap: () => setState(() {
                                    _includeReject = !_includeReject;
                                    if (!_includeReject &&
                                        _manualNodeId == kRejectMemberId) {
                                      _manualNodeId = null;
                                    }
                                    _error = null;
                                  }),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text('动态条件（可选，与地区同时满足）',
                                style: AppText.of(context).caption()),
                            const SizedBox(height: AppSpacing.sm),
                            Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.sm,
                              children: <Widget>[
                                for (final (String, String) src
                                    in _sourceOptions())
                                  _dynamicChip(
                                    label: '来源 · ${src.$2}',
                                    selected: _sources.contains(src.$1),
                                    onTap: () => setState(() {
                                      if (!_sources.remove(src.$1)) {
                                        _sources.add(src.$1);
                                      }
                                      _error = null;
                                    }),
                                  ),
                                for (final (String, String) proto
                                    in _protocolOptions())
                                  _dynamicChip(
                                    label: proto.$2,
                                    selected: _protocols.contains(proto.$1),
                                    onTap: () => setState(() {
                                      if (!_protocols.remove(proto.$1)) {
                                        _protocols.add(proto.$1);
                                      }
                                      _error = null;
                                    }),
                                  ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            _fieldRow(<Widget>[
                              TextField(
                                key: const ValueKey<String>(
                                    'pool-editor-name-include'),
                                controller: _nameIncludeController,
                                onChanged: (_) => setState(() => _error = null),
                                decoration: skyInputDecoration(
                                  context,
                                  label: '名称包含',
                                  hint: '逗号分隔，任一命中',
                                  icon: Icons.text_fields,
                                ),
                              ),
                              TextField(
                                key: const ValueKey<String>(
                                    'pool-editor-name-exclude'),
                                controller: _nameExcludeController,
                                onChanged: (_) => setState(() => _error = null),
                                decoration: skyInputDecoration(
                                  context,
                                  label: '名称排除',
                                  hint: '逗号分隔',
                                  icon: Icons.block_outlined,
                                ),
                              ),
                              TextField(
                                key: const ValueKey<String>(
                                    'pool-editor-multiplier'),
                                controller: _multiplierController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                onChanged: (_) => setState(() => _error = null),
                                decoration: skyInputDecoration(
                                  context,
                                  label: '排除倍率 >',
                                  hint: '如 2',
                                  icon: Icons.close,
                                ),
                              ),
                            ]),
                            if (_selector != SelectorType.manual) ...<Widget>[
                              const SizedBox(height: AppSpacing.md),
                              Text('本池测速（urltest，留空跟随全局）',
                                  style: AppText.of(context).caption()),
                              const SizedBox(height: AppSpacing.sm),
                              TextField(
                                key: const ValueKey<String>(
                                    'pool-editor-urltest-url'),
                                controller: _urltestUrlController,
                                onChanged: (_) => setState(() => _error = null),
                                decoration: skyInputDecoration(
                                  context,
                                  label: '测速 URL',
                                  hint: 'https://www.gstatic.com/generate_204',
                                  icon: Icons.speed_outlined,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.sm),
                              _fieldRow(<Widget>[
                                TextField(
                                  key: const ValueKey<String>(
                                      'pool-editor-urltest-interval'),
                                  controller: _urltestIntervalController,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) =>
                                      setState(() => _error = null),
                                  decoration: skyInputDecoration(
                                    context,
                                    label: '间隔（秒，至少 60）',
                                    hint: '如 300',
                                    icon: Icons.timer_outlined,
                                  ),
                                ),
                                TextField(
                                  key: const ValueKey<String>(
                                      'pool-editor-urltest-tolerance'),
                                  controller: _urltestToleranceController,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) =>
                                      setState(() => _error = null),
                                  decoration: skyInputDecoration(
                                    context,
                                    label: '容差（毫秒）',
                                    hint: '如 50',
                                    icon: Icons.tune_outlined,
                                  ),
                                ),
                              ]),
                            ],
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              '保存后池内 $_memberCount 个节点'
                              '${_picked.isNotEmpty ? '（含 ${_picked.length} 个指定节点）' : ''}'
                              '${_excluded.isNotEmpty ? '，已排除 ${_excluded.length} 个' : ''}。'
                              '取消勾选动态纳入的节点只排除它一个，不冻结整池。',
                              style: AppText.of(context).caption(),
                            ),
                            const SizedBox(height: AppSpacing.md),
                            TextField(
                              key: const ValueKey<String>('pool-editor-search'),
                              controller: _searchController,
                              onChanged: (String v) =>
                                  setState(() => _query = v),
                              decoration: skyInputDecoration(
                                context,
                                label: '搜索节点',
                                hint: '名称、地区、协议或订阅',
                                icon: Icons.search,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.xs,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                ChoiceChips(
                                  options: const <String>['按地区', '按订阅'],
                                  selected: _groupMode == _GroupMode.region
                                      ? '按地区'
                                      : '按订阅',
                                  onSelected: (String v) => setState(() {
                                    _groupMode = v == '按地区'
                                        ? _GroupMode.region
                                        : _GroupMode.source;
                                  }),
                                ),
                                Text(
                                  '已选 $_memberCount/${widget.nodes.length}',
                                  style: AppText.of(context).caption(),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            Wrap(
                              spacing: AppSpacing.sm,
                              children: <Widget>[
                                TextButton(
                                  onPressed: filtered.isEmpty
                                      ? null
                                      : () => _bulk(filtered, 'all'),
                                  child: const Text('全选（当前列表）'),
                                ),
                                TextButton(
                                  onPressed: filtered.isEmpty
                                      ? null
                                      : () => _bulk(filtered, 'invert'),
                                  child: const Text('反选'),
                                ),
                                TextButton(
                                  onPressed: filtered.isEmpty
                                      ? null
                                      : () => _bulk(filtered, 'clear'),
                                  child: const Text('清空（当前列表）'),
                                ),
                                _dynamicChip(
                                  label: '隐藏已选',
                                  selected: _hideSelected,
                                  onTap: () => setState(
                                      () => _hideSelected = !_hideSelected),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!_isChain && widget.nodes.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                            AppSpacing.sm, AppSpacing.s18, AppSpacing.sm),
                        child: Text(
                          '还没有可用节点。先导入订阅，再回来逐个勾选；'
                          '也可以先选「全部」或地区，节点导入后自动加入。',
                          style: AppText.of(context).bodySmall(),
                        ),
                      ),
                    )
                  else if (!_isChain && filtered.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                            AppSpacing.sm, AppSpacing.s18, AppSpacing.sm),
                        child: Text(
                          _hideSelected ? '当前列表里没有未选节点。' : '没有匹配的节点，换个关键词试试。',
                          style: AppText.of(context).bodySmall(),
                        ),
                      ),
                    )
                  else if (!_isChain)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                          AppSpacing.xs, AppSpacing.s18, AppSpacing.sm),
                      sliver: SliverList.builder(
                        itemCount: entries.length,
                        itemBuilder: (BuildContext context, int index) {
                          final Object entry = entries[index];
                          if (entry is (String, List<PoolEditorNode>)) {
                            return _groupHeader(entry.$1, entry.$2);
                          }
                          return _nodeRow(entry as PoolEditorNode);
                        },
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.s18, AppSpacing.sm, AppSpacing.s18, AppSpacing.xl),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (_error != null) ...<Widget>[
                    Text(
                      _error!,
                      style:
                          AppText.of(context).bodySmall(context.palette.danger),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  Row(
                    children: <Widget>[
                      if (!_isNew && widget.allowDelete)
                        TextButton(
                          onPressed: _confirmDelete,
                          style: TextButton.styleFrom(
                            foregroundColor: context.palette.danger,
                          ),
                          child: const Text('删除'),
                        ),
                      const Spacer(),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      SkyPrimaryButton(label: '保存', onPressed: _save),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// (sourceId, sourceName) pairs present in the node list,
  /// plus any stored source with no current nodes (so editing
  /// never silently drops the condition).
  List<(String, String)> _sourceOptions() {
    final Map<String, String> byId = <String, String>{
      for (final String id in _sources)
        id: id == kManualSourceId ? '手动添加' : '已删除订阅',
    };
    for (final PoolEditorNode n in widget.nodes) {
      byId[n.sourceId] = n.sourceName;
    }
    return byId.entries.map((e) => (e.key, e.value)).toList();
  }

  List<(String, String)> _protocolOptions() {
    final Map<String, String> byWire = <String, String>{
      for (final String w in _protocols) w: w,
    };
    for (final PoolEditorNode n in widget.nodes) {
      if (n.protocolWire.isNotEmpty) byWire[n.protocolWire] = n.protocolLabel;
    }
    return byWire.entries.map((e) => (e.key, e.value)).toList();
  }

  /// Side-by-side fields that stack full-width at large text /
  /// narrow width, so input labels never ellipsize inside a
  /// third-width field.
  Widget _fieldRow(List<Widget> fields) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool stacked = MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
            constraints.maxWidth < 340;
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < fields.length; i++) ...<Widget>[
                fields[i],
                if (i != fields.length - 1)
                  const SizedBox(height: AppSpacing.sm),
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (int i = 0; i < fields.length; i++) ...<Widget>[
              Expanded(child: fields[i]),
              if (i != fields.length - 1) const SizedBox(width: AppSpacing.sm),
            ],
          ],
        );
      },
    );
  }

  Widget _dynamicChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected
          ? AppColors.accent.withValues(alpha: 0.16)
          : context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.s7,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.55)
                  : context.palette.border,
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: AppText.of(context)
                .bodySmall(
                  selected
                      ? context.palette.textPrimary
                      : context.palette.textSecondary,
                )
                .copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
          ),
        ),
      ),
    );
  }

  Widget _groupHeader(String title, List<PoolEditorNode> nodes) {
    final int selected = nodes.where(_isMember).length;
    final bool? value =
        selected == 0 ? false : (selected == nodes.length ? true : null);
    return Padding(
      padding:
          const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.xxs),
      child: Row(
        children: <Widget>[
          Checkbox(
            tristate: true,
            value: value,
            visualDensity: VisualDensity.compact,
            onChanged: (_) => _bulk(nodes, value == true ? 'clear' : 'all'),
          ),
          Expanded(
            child: Text(
              title,
              style: AppText.of(context)
                  .body()
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          Flexible(
            child: Text(
              '已选 $selected/${nodes.length}',
              textAlign: TextAlign.right,
              style: AppText.of(context).caption(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _nodeRow(PoolEditorNode node) {
    final bool member = _isMember(node);
    final bool manualPick =
        _selector == SelectorType.manual && member && _manualNodeId == node.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: member
            ? AppColors.accentViolet.withValues(alpha: 0.10)
            : context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: InkWell(
          key: ValueKey<String>('pool-node-${node.id}'),
          onTap: () => _setMember(node, !member),
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s10, vertical: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                Checkbox(
                  value: member,
                  visualDensity: VisualDensity.compact,
                  onChanged: (bool? v) => _setMember(node, v ?? false),
                ),
                RegionBadge(code: node.regionCode, size: AppSpacing.iconTile),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        node.name,
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        '${node.protocolLabel} · ${node.regionName}'
                        ' · ${node.sourceName}'
                        '${node.latencyLabel.isEmpty ? '' : ' · ${node.latencyLabel}'}',
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontSize: AppType.bodyCompact),
                      ),
                    ],
                  ),
                ),
                if (_selector == SelectorType.manual && member)
                  IconButton(
                    tooltip: manualPick ? '当前手动节点' : '设为手动节点',
                    icon: Icon(
                      manualPick
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                      color: manualPick
                          ? AppColors.accentBlue
                          : context.palette.textMuted,
                    ),
                    onPressed: () => setState(() => _manualNodeId = node.id),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
