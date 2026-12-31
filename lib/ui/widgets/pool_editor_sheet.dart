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
import '../mock_data.dart' show ExitNode;
import 'node_picker.dart' show NodePickerRow, SpecialNodePickerRow;
import 'pool_card.dart' show poolScopeNote;
import 'probe_url_field.dart';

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

/// Whether saving [edited] over [original] is a rename of a
/// built-in template pool — a preset purpose template
/// （AI池 / 流媒体池 / …) or a template-sourced dedicated pool —
/// rather than an in-place edit. The catch-all （兜底 Proxy)
/// is excluded: it is the final exit, not a template, and
/// renaming it stays an in-place edit. A save that keeps the
/// name (member / mode / pin edits only) is always in place.
bool isBuiltinTemplatePoolRename(ExitPool original, ExitPool edited) =>
    original.id != kReservedFallbackPoolId &&
    (original.isBuiltinTemplatePool || original.isTemplateSourced) &&
    edited.name.trim().isNotEmpty &&
    normalizedPoolName(edited.name) != normalizedPoolName(original.name);

/// Copy-add for a renamed built-in template pool: the
/// original template (live or stashed) and its rule stay
/// exactly as they were, and a new user rule plus its
/// dedicated pool — both carrying the new name, the edited
/// pool definition landing on the dedicated pool — appear
/// together in one profile write, so the rule table and the
/// proxy pool list gain the copy at the same time.
///
/// The new rule copies the conditions of the rule the
/// template belongs to (the dedicated pool's owning rule, a
/// rule still bound straight to the template, or the first
/// rule whose dedicated pool was cloned from it) and sits
/// right after it, like a duplicated rule; with no such rule
/// it starts empty and disabled, never as an enabled
/// catch-all. The copy is a user asset (no template source
/// marking), so scene switches keep it. Returns null when
/// this is not a template rename, when [newPolicyId] is
/// taken, or when the new name collides with a live or
/// stashed （暂存） pool name or a reserved built-in name —
/// callers must then report failure, not success.
({RoutingProfile profile, FlowPolicy policy, ExitPool pool})?
    copyBuiltinTemplatePoolRename({
  required RoutingProfile profile,
  required ExitPool original,
  required ExitPool edited,
  required String newPolicyId,
}) {
  if (!isBuiltinTemplatePoolRename(original, edited)) return null;
  if (profile.policies.any((FlowPolicy p) => p.id == newPolicyId)) {
    return null;
  }
  final String name = edited.name.trim();
  final String? conflict = poolNameConflict(
    name,
    otherPoolNames: <String>[
      for (final ExitPool pool in profile.pools)
        if (pool.id != original.id) pool.name,
      for (final ExitPool pool in profile.preservedBuiltinPools.values)
        if (pool.id != original.id && profile.poolById(pool.id) == null)
          pool.name,
      for (final ExitPool pool in profile.preservedScenePools.values)
        if (pool.id != original.id && profile.poolById(pool.id) == null)
          pool.name,
    ],
  );
  if (conflict != null) return null;

  FlowPolicy? source;
  if (original.originRuleId != null) {
    for (final FlowPolicy policy in profile.policies) {
      if (policy.id == original.originRuleId) source = policy;
    }
  }
  if (source == null) {
    for (final FlowPolicy policy in profile.policies) {
      if (policy.poolId == original.id) {
        source = policy;
        break;
      }
    }
  }
  if (source == null) {
    for (final FlowPolicy policy in profile.policies) {
      final ExitPool? bound = profile.poolOrPreservedById(policy.poolId);
      if (bound != null && bound.originPoolId == original.id) {
        source = policy;
        break;
      }
    }
  }

  final Set<String> takenIds = <String>{
    for (final ExitPool pool in profile.pools) pool.id,
    ...profile.preservedBuiltinPools.keys,
    ...profile.preservedScenePools.keys,
  };
  final String safePolicyId =
      newPolicyId.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-');
  String poolId = 'pool-rule-$safePolicyId';
  int idSuffix = 2;
  while (!takenIds.add(poolId)) {
    poolId = 'pool-rule-$safePolicyId-${idSuffix++}';
  }
  final ExitPool pool =
      edited.copyWithIdentity(id: poolId, name: name).copyWith(
            originRuleId: newPolicyId,
            originPoolId: original.id,
            generatedByRule: true,
            clearSourceSubscriptionId: true,
            clearSourceTemplateId: true,
            // The new rule carries the same name, so rule renames
            // sync onto this pool like any dedicated pool.
            customName: false,
            showOnHome: edited.showOnHome,
          );

  final FlowClass flowClass = source == null
      ? FlowClass(id: 'class-$newPolicyId', name: name)
      : FlowClass.fromJson(source.flowClass.toJson()
        ..['id'] = 'class-$newPolicyId'
        ..['name'] = name);
  final FlowPolicy policy = FlowPolicy(
    id: newPolicyId,
    name: name,
    flowClass: flowClass,
    action: const FlowAction.route(),
    poolId: pool.id,
    selectorType: SelectorType.auto,
    // No source rule = no conditions to copy: start disabled
    // so the empty rule never catches all traffic before the
    // user gives it conditions.
    enabled: source?.enabled ?? false,
    chainHops: <ChainHop>[
      for (final ChainHop hop in source?.chainHops ?? const <ChainHop>[])
        hop.poolId == original.id ? ChainHop.pool(pool.id) : hop,
    ],
    logHits: source?.logHits ?? true,
    fallbackPoolId: source?.fallbackPoolId == original.id
        ? pool.id
        : source?.fallbackPoolId,
    fallbackDirect: source?.fallbackDirect ?? false,
    sharedExit: false,
  );
  final List<FlowPolicy> policies = List<FlowPolicy>.of(profile.policies);
  final int sourceIndex =
      source == null ? -1 : policies.indexWhere((p) => p.id == source!.id);
  policies.insert(
    sourceIndex >= 0 ? sourceIndex + 1 : newPolicyInsertionIndex(policies),
    policy,
  );
  final List<FlowPolicy> renumbered = renumberPolicyPriorities(policies);
  return (
    profile: profile.copyWith(
      policies: renumbered,
      pools: <ExitPool>[...profile.pools, pool],
    ),
    policy: renumbered.firstWhere((FlowPolicy p) => p.id == newPolicyId),
    pool: pool,
  );
}

/// Deletion plan for a disabled （停用） dedicated pool: its
/// owning rule is disabled / non-route / direct-pinned (or
/// gone) and no live or stashed wiring keeps it active
/// ([RoutingProfile.isPoolInactive]). Such a pool used to be
/// undeletable — the disabled rule's retained binding made
/// the engine refuse — so it sat in the proxy list forever
/// after its rule was closed.
///
/// The plan removes the pool and synchronises every rule
/// reference to it in the same profile write: a bound rule
/// becomes unbound （未绑定出口， its direct pin, if any, is
/// kept), a fallback reference returns to following the
/// global final, and a chain hop naming the pool becomes a
/// no-front hop. [impacts] states each of those effects in
/// plain words for the confirmation dialog — the rule
/// itself is never deleted. Returns null when the pool is
/// not a deletable disabled dedicated pool (still active,
/// shared, the final exit, or referenced by stashed wiring).
({RoutingProfile profile, List<String> impacts})?
    inactiveDedicatedPoolDeletePlan({
  required RoutingProfile profile,
  required String poolId,
}) {
  final ExitPool? pool = profile.poolById(poolId);
  if (pool == null || !pool.isDedicatedPool || !profile.isPoolInactive(pool)) {
    return null;
  }
  final List<String> impacts = <String>[];
  final List<FlowPolicy> policies = <FlowPolicy>[];
  for (final FlowPolicy policy in profile.policies) {
    final bool bound = policy.poolId == poolId;
    final bool fallback = policy.fallbackPoolId == poolId;
    final bool hop = policy.hopPoolIds.contains(poolId);
    if (!bound && !fallback && !hop) {
      policies.add(policy);
      continue;
    }
    if (bound) {
      impacts.add(
        policy.hasDirectPin
            ? '规则「${policy.name}」的单节点指定保留，但其专属池被删除，'
                '之后切回池模式需在规则里重新选出口'
            : '规则「${policy.name}」${policy.enabled ? '' : '（已关闭）'}'
                '将解除与该池的绑定，变为未绑定出口；'
                '重新启用前需在规则里重新选出口',
      );
    }
    if (fallback) {
      impacts.add('规则「${policy.name}」的兜底出口将改为跟随全局兜底');
    }
    if (hop) {
      impacts.add('规则「${policy.name}」链式代理中指向该池的一跳'
          '将改为无前置（直连拨号）');
    }
    policies.add(FlowPolicy(
      id: policy.id,
      name: policy.name,
      flowClass: policy.flowClass,
      action: policy.action,
      poolId: bound ? null : policy.poolId,
      selectorType: bound && !policy.hasDirectPin
          ? SelectorType.auto
          : policy.selectorType,
      selectedNodeId:
          bound && !policy.hasDirectPin ? null : policy.selectedNodeId,
      enabled: policy.enabled,
      priority: policy.priority,
      chainHops: <ChainHop>[
        for (final ChainHop h in policy.chainHops)
          h.poolId == poolId ? const ChainHop.none() : h,
      ],
      logHits: policy.logHits,
      fallbackPoolId: fallback ? null : policy.fallbackPoolId,
      fallbackDirect: fallback ? false : policy.fallbackDirect,
      sourceTemplateId: policy.sourceTemplateId,
      sourceModified: policy.sourceModified,
      sharedExit: bound ? false : policy.sharedExit,
    ));
  }
  if (impacts.isEmpty) {
    impacts.add('没有规则绑定它，删除不影响现有规则');
  }
  return (
    profile: profile.copyWith(
      policies: policies,
      pools: profile.pools.where((ExitPool p) => p.id != poolId).toList(),
      preservedBuiltinPools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedBuiltinPools.entries)
          if (e.key != poolId) e.key: e.value,
      },
      preservedScenePools: <String, ExitPool>{
        for (final MapEntry<String, ExitPool> e
            in profile.preservedScenePools.entries)
          if (e.key != poolId) e.key: e.value,
      },
    ),
    impacts: impacts,
  );
}

/// Selector modes offered by the editor, in display order.
const List<(SelectorType, String, String)> poolSelectorModes =
    <(SelectorType, String, String)>[
  (
    SelectorType.manual,
    '手动',
    '固定使用下方指定的节点，不定期测速、不因延迟切换；'
        '全局「手动故障切换」开时，确认故障后在同池候选中验证并切到可用较快节点'
        '（无可用则保持），仍为手动；关时固定不换'
  ),
  (SelectorType.auto, '自动', '定期测速，选延迟最低的节点'),
  (SelectorType.smart, '智能', '按智能间隔测速选延迟最低，容差内不频繁切换（内核不做评分，评分只用于界面预计）'),
  // sing-box has no ordered-failover or load-balancing outbound:
  // both compile to urltest (frequent probing). Say so plainly
  // instead of promising first-healthy ordering / connection
  // spreading the kernel does not do.
  (
    SelectorType.failover,
    '故障转移',
    '按故障转移间隔测速选延迟最低、容差 0（urltest 近似，非按顺序转移、不粘住第一个）'
  ),
  (
    SelectorType.loadBalance,
    '负载均衡',
    '按负载均衡间隔测速选延迟最低（urltest 近似，内核无真负载均衡，不分摊连接）'
  ),
];

String poolSelectorLabel(SelectorType type) => poolSelectorModes
    .firstWhere((m) => m.$1 == type, orElse: () => poolSelectorModes[1])
    .$2;

/// Real-request probe-URL check run before saving a pool with
/// its own URL: ok, or an error reason. Callers pass the
/// engine's through-exit checker (injectable in tests); with
/// no tester the sheet fails closed rather than testing direct.
typedef PoolProbeUrlTester = Future<({bool ok, String? error})> Function(
    String url);

/// Opens the unified pool editor.
///
/// [existing] is the stored pool being edited (null = create).
/// [initialName] / [initialPickedIds] / [initialSelector] seed a
/// creation that is not backed by a stored pool yet (e.g. turning
/// a region group on the proxy page into a real pool).
/// [otherPoolNames] drives the duplicate-name block: saving
/// under a name another pool (or a built-in pool) already
/// answers to is refused, not merely warned about.
/// [globalProbeUrl] is the current global probe URL shown as
/// the follow-global hint (empty pool URL = follow it).
/// [probeUrlTester] overrides the save-time reachability check.
Future<PoolEditorResult?> showPoolEditorSheet(
  BuildContext context, {
  required List<PoolEditorNode> nodes,
  ExitPool? existing,
  String initialName = '',
  Set<String> initialPickedIds = const <String>{},
  SelectorType initialSelector = SelectorType.auto,
  List<String> otherPoolNames = const <String>[],
  bool allowDelete = true,
  String globalProbeUrl = '',
  PoolProbeUrlTester? probeUrlTester,

  /// Rules currently bound to [existing], as counted by the
  /// caller. Retained for caller compatibility; the scope
  /// wording derives from the pool kind instead (template
  /// pool vs a rule's exclusive pool).
  int? boundRuleCount,

  /// True inside the rule editor: edits land on the rule's
  /// exclusive-pool draft copy; saving the rule writes the
  /// draft into that exclusive pool in place (same id, no new
  /// pool), or clones the selected template pool once when
  /// the rule has no exclusive pool yet. The template pool
  /// and other rules are unaffected, and the exclusive
  /// pool's name is automatic / kept, never renamed here.
  bool draftContext = false,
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
      globalProbeUrl: globalProbeUrl,
      probeUrlTester: probeUrlTester,
      boundRuleCount: boundRuleCount,
      draftContext: draftContext,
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
    required this.globalProbeUrl,
    required this.probeUrlTester,
    required this.boundRuleCount,
    required this.draftContext,
  });

  final List<PoolEditorNode> nodes;
  final ExitPool? existing;
  final String initialName;
  final Set<String> initialPickedIds;
  final SelectorType initialSelector;
  final List<String> otherPoolNames;
  final bool allowDelete;
  final String globalProbeUrl;
  final PoolProbeUrlTester? probeUrlTester;
  final int? boundRuleCount;
  final bool draftContext;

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
  late final Set<String> _picked;
  late final Set<String> _excluded;
  String? _manualNodeId;
  bool _nameDirty = false;
  String _query = '';
  _GroupMode _groupMode = _GroupMode.region;
  bool _hideSelected = false;
  String? _error;

  /// True while the save-time probe-URL check is in flight:
  /// save/cancel/delete are disabled so the sheet cannot be
  /// popped twice or dismissed mid-check.
  bool _checkingProbeUrl = false;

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

  /// Why the current name cannot be saved, or null: another
  /// pool already uses it, or it is a built-in pool's
  /// reserved name (Proxy / AI池 / …) and this is not that
  /// built-in pool itself. Saving is blocked on this — two
  /// pools answering to one name is how an imported `Proxy`
  /// group and the catch-all became indistinguishable.
  String? get _nameConflict => poolNameConflict(
        _nameController.text,
        poolId: widget.existing?.id,
        otherPoolNames: widget.otherPoolNames,
      );

  String? _validate() {
    if (_nameController.text.trim().isEmpty) return '先给出口池起个名字';
    final String? nameConflict = _nameConflict;
    if (nameConflict != null) return nameConflict;
    // Own probe URL: empty follows the global one; a filled
    // value must at least be a well-formed http(s) URL before
    // the save-time reachability check runs.
    final String probeUrl = _urltestUrlController.text.trim();
    if (probeUrl.isNotEmpty && !ExitPool.isValidProbeUrl(probeUrl)) {
      return '本池测速网址格式不对：填 http(s) 开头的完整网址，或清空跟随全局';
    }
    if (_isChain) return null;
    if (_selector == SelectorType.manual &&
        ((_manualNodeId == kDirectMemberId && !_includeDirect) ||
            (_manualNodeId == kRejectMemberId && !_includeReject))) {
      return '已指定直连/拦截但对应成员未纳入：先点亮直连 DIRECT / 拦截 REJECT，或改选节点';
    }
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
    return null;
  }

  Future<void> _save() async {
    if (_checkingProbeUrl) return;
    final String? error = _validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    // 保存前测通: a filled own probe URL must answer a real
    // request before anything is saved; failure keeps the
    // sheet open and says so plainly. Empty = follow global,
    // never checked.
    final String probeUrl = _urltestUrlController.text.trim();
    if (probeUrl.isNotEmpty) {
      setState(() {
        _checkingProbeUrl = true;
        _error = null;
      });
      // No tester = no through-exit path: fail closed instead
      // of a direct request that can pass while every node
      // fails the same URL.
      final PoolProbeUrlTester tester = widget.probeUrlTester ??
          (String _) async => (ok: false, error: '未连接出口，无法经本池测通；先连接再保存');
      ({bool ok, String? error}) result;
      try {
        result = await tester(probeUrl);
      } catch (e) {
        result = (ok: false, error: '$e');
      }
      if (!mounted) return;
      setState(() => _checkingProbeUrl = false);
      if (!result.ok) {
        setState(() => _error = '本池测速网址测不通，未保存：${result.error ?? '无法连接'}。'
            '改对网址，或清空跟随全局后再保存。');
        return;
      }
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
          // A built-in pool never carries a subscription
          // source marker (it would let a re-import overwrite
          // the built-in definition); saving one clears any
          // marker a corrupt document stamped on it.
          sourceSubscriptionId: isReservedBuiltinPoolId(old?.id ?? '')
              ? null
              : old?.sourceSubscriptionId,
          // Rule-generated pools keep their origin marker when
          // edited in place (代理页折叠区靠它分组标注）.
          originRuleId: old?.originRuleId,
          originPoolId: old?.originPoolId,
          generatedByRule: old?.generatedByRule ?? false,
          // Empty normalises to null = follow the global probe
          // URL; chain pools edit it here too (their clones
          // probe it), membership stays with the chain editor.
          urltestUrl: probeUrl,
          // The sheet has no home-visibility switch: an edit
          // must not silently re-show a pool hidden from home.
          showOnHome: old?.showOnHome ?? true,
          // A rename here is a user-chosen name: mark it so a
          // later rule rename does not overwrite it. Keeping
          // the name keeps the stored flag as it was.
          customName: old == null
              ? false
              : normalizedPoolName(_nameController.text) !=
                      normalizedPoolName(old.name)
                  ? true
                  : old.customName,
          // Template provenance survives an in-place edit.
          // In rule-draft context the result only seeds the
          // rule's exclusive-pool draft, whose source marking
          // follows the rule, not this pool — keep dropping
          // it there as before.
          sourceTemplateId: widget.draftContext ? null : old?.sourceTemplateId,
          sourceModified:
              widget.draftContext ? false : (old?.sourceModified ?? false),
        ),
      ),
    );
  }

  Future<void> _confirmDelete() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除出口池'),
        content: Text(
          '确定删除「${widget.existing!.name}」？'
          '停用专属池可删除，规则绑定会同步解除并明示影响；'
          '仍被启用规则或全局兜底引用的池会被拒绝删除。',
        ),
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
    final String? nameConflict = name.isEmpty ? null : _nameConflict;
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
                            widget.draftContext
                                ? '保存规则后生效。'
                                : _isNew
                                    ? '新建共用出口，规则可共用它。'
                                    : poolScopeNote(context, widget.existing!),
                            style: AppText.of(context).caption(),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          TextField(
                            key: const ValueKey<String>('pool-editor-name'),
                            controller: _nameController,
                            // In rule context the exclusive pool's
                            // name is automatic on clone and kept
                            // afterwards — no rename interception
                            // and no fake-editable name field.
                            enabled: !widget.draftContext,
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
                          if (nameConflict != null) ...<Widget>[
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              '$nameConflict，未改名前不能保存',
                              style: AppText.of(context)
                                  .caption(context.palette.danger),
                            ),
                          ],
                          const SizedBox(height: AppSpacing.md),
                          _probeUrlField(),
                          const SizedBox(height: AppSpacing.md),
                          if (_isChain) ...<Widget>[
                            Text(
                              '代理链在这里只改名称和测速网址。',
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
                            if (_includeDirect || _includeReject) ...<Widget>[
                              const SizedBox(height: AppSpacing.sm),
                              Text('指定出口（点选即切手动并保存指定）',
                                  style: AppText.of(context).caption()),
                              const SizedBox(height: AppSpacing.xs),
                              if (_includeDirect)
                                _specialMemberRow(
                                  key: 'pool-editor-direct',
                                  label: '直连 DIRECT',
                                  detail: '手动固定直连，不经代理',
                                  memberId: kDirectMemberId,
                                ),
                              if (_includeReject)
                                _specialMemberRow(
                                  key: 'pool-editor-reject',
                                  label: '拦截 REJECT',
                                  detail: '手动固定拦截，命中流量直接拒绝',
                                  memberId: kRejectMemberId,
                                ),
                            ],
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
                          onPressed: _checkingProbeUrl ? null : _confirmDelete,
                          style: TextButton.styleFrom(
                            foregroundColor: context.palette.danger,
                          ),
                          child: const Text('删除'),
                        ),
                      const Spacer(),
                      TextButton(
                        onPressed: _checkingProbeUrl
                            ? null
                            : () => Navigator.of(context).pop(),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      SkyPrimaryButton(
                        label: _checkingProbeUrl ? '测通中…' : '保存',
                        onPressed: _checkingProbeUrl ? null : _save,
                      ),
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

  /// DIRECT / REJECT as specifiable manual exits: tapping
  /// switches the pool to manual and pins the sentinel, which
  /// _save persists as selectedNodeId (compiler routes direct /
  /// rejects). Without this row the sentinels could only arrive
  /// via import and could never be specified here.
  Widget _specialMemberRow({
    required String key,
    required String label,
    required String detail,
    required String memberId,
  }) {
    final bool picked =
        _selector == SelectorType.manual && _manualNodeId == memberId;
    return SpecialNodePickerRow(
      rowKey: ValueKey<String>(key),
      label: label,
      detail: detail,
      picked: picked,
      onTap: () => setState(() {
        _selector = SelectorType.manual;
        _manualNodeId = memberId;
        _error = null;
      }),
    );
  }

  /// 本池测速网址 input: empty follows the global probe URL
  /// (shown in the hint), a filled value wins for this pool
  /// only and must pass the save-time real-request check.
  /// 清空跟随全局 empties the field back to following global.
  Widget _probeUrlField() {
    final String global = widget.globalProbeUrl.trim();
    final bool hasOwn = _urltestUrlController.text.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ProbeUrlField(
          fieldKey: const ValueKey<String>('pool-editor-urltest-url'),
          presetsKey: const ValueKey<String>('pool-editor-urltest-presets'),
          controller: _urltestUrlController,
          label: '本池测速网址（可选）',
          hint: global.isEmpty ? '留空跟随全局测速网址' : '留空跟随全局：$global',
          enabled: !_checkingProbeUrl,
          onChanged: (_) => setState(() => _error = null),
        ),
        const SizedBox(height: AppSpacing.xs),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                hasOwn
                    ? '只测这个池时请求这个网址，优先于全局；保存前经本池出口真实请求一次，测不通不保存。'
                    : '留空跟随全局测速网址；填了只管这个池，保存前经本池出口真实请求一次测通。',
                style: AppText.of(context).caption(),
              ),
            ),
            if (hasOwn)
              TextButton(
                key: const ValueKey<String>('pool-editor-urltest-clear'),
                onPressed: _checkingProbeUrl
                    ? null
                    : () => setState(() {
                          _urltestUrlController.clear();
                          _error = null;
                        }),
                child: const Text('清空跟随全局'),
              ),
          ],
        ),
      ],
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
    final int? latencyMs =
        int.tryParse(node.latencyLabel.replaceAll(RegExp(r'[^0-9]'), ''));
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: NodePickerRow(
        key: ValueKey<String>('pool-node-${node.id}'),
        node: ExitNode(
          id: node.id,
          name: node.name,
          regionCode: node.regionCode,
          regionName: node.regionName,
          city: '',
          protocol: node.protocolLabel,
          latencyMs: latencyMs ?? 0,
          jitterMs: 0,
          lossPercent: 0,
          score: 0,
          loadPercent: 0,
          uptimePercent: 0,
          downloadMbps: 0,
          uploadMbps: 0,
          exitIp: '',
          sourceName: node.sourceName,
          latencyLabel: node.latencyLabel,
        ),
        selected: member,
        extraDetail: '${node.regionName} · ${node.sourceName}',
        leadingControl: Checkbox(
          value: member,
          visualDensity: VisualDensity.compact,
          onChanged: (bool? v) => _setMember(node, v ?? false),
        ),
        trailingControl: _selector == SelectorType.manual && member
            ? IconButton(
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
              )
            : null,
        onTap: () => _setMember(node, !member),
      ),
    );
  }
}
