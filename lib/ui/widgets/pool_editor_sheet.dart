/// Unified exit-pool editor shared by 代理 → 分组 and 策略 → 出口池.
///
/// One sheet, one data model ([ExitPool]) for both entry points:
/// name, selector mode （自动 / 智能 / 手动 / 故障转移 / 负载均衡） and
/// membership as one checked set over the full node list, in
/// the unified [NodeTemplate] edit mode — the same template
/// as 全部节点 browse, plus checkboxes and conditions.
///
/// The last membership action decides what saving stores (see
/// [_PoolEditorSheetState]): filter conditions with
/// 「自动加入新节点」 on save the conditions so future matching
/// nodes join automatically; switch off or any manual check
/// saves exactly the checked set; an untouched membership
/// preserves the stored definition verbatim. There is no
/// hidden dynamic ∪ picks − exclusions layer in the editor
/// anymore: a node's checkbox is its membership, full stop.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../core/models.dart';
import '../../data/node_view.dart'
    show latencyScore, protocolLabelOf, regionNameOf;
import 'common_widgets.dart';
import '../mock_data.dart' show ExitNode;
import 'node_template.dart';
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
  final String safePolicyId = newPolicyId.replaceAll(
    RegExp(r'[^A-Za-z0-9_-]+'),
    '-',
  );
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
      : FlowClass.fromJson(
          source.flowClass.toJson()
            ..['id'] = 'class-$newPolicyId'
            ..['name'] = name,
        );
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
      impacts.add(
        '规则「${policy.name}」链式代理中指向该池的一跳'
        '将删除这一跳（不再经该池拨号）',
      );
    }
    policies.add(
      FlowPolicy(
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
      ),
    );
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

/// Selector modes offered by the editor, in display order —
/// the same order as the expanded pool card's shared
/// [PoolModeSegmentsControl] （自动 / 智能 / 手动 / 故障转移 /
/// 负载均衡）: same entry, different pages, one control.
const List<(SelectorType, String, String)> poolSelectorModes =
    <(SelectorType, String, String)>[
  (SelectorType.auto, '自动', '定期测速，自动选延迟最低的，容差内不频繁切换'),
  (SelectorType.smart, '智能', '测速选延迟最低，容差内不频繁切换；内核不做评分，评分只供界面预计'),
  (SelectorType.manual, '手动', '手动固定，不定期测速；故障切换开启时，确认故障才换同池可用节点'),
  // sing-box has no ordered-failover or load-balancing outbound:
  // both compile to urltest (frequent probing). Say so plainly
  // instead of promising first-healthy ordering / connection
  // spreading the kernel does not do.
  (
    SelectorType.failover,
    '故障转移',
    '按故障转移间隔测速选延迟最低、容差 0（urltest 近似，非按顺序转移、不粘住第一个）',
  ),
  (
    SelectorType.loadBalance,
    '负载均衡',
    '按负载均衡间隔测速选延迟最低（urltest 近似，内核无真负载均衡，不分摊连接）',
  ),
];

String poolSelectorLabel(SelectorType type) => poolSelectorModes
    .firstWhere((m) => m.$1 == type, orElse: () => poolSelectorModes[0])
    .$2;

/// Real-request probe-URL check run before saving a pool with
/// its own URL: ok, or an error reason. Callers pass the
/// engine's through-exit checker (injectable in tests); with
/// no tester the sheet fails closed rather than testing direct.
typedef PoolProbeUrlTester = Future<({bool ok, String? error})> Function(
  String url,
);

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

/// Pool attributes （名称 / 专属共用说明 / 模式 / 显示在首页 /
/// 测速网址） and the 当前选中 banner stay in this sheet; the
/// member area is the unified [NodeTemplate] in edit mode —
/// filter conditions with removable × tags, the
/// 「自动加入新节点」 switch, search, bulk/group checking, the
/// node list and the floating locate capsule all come from
/// the template, never a second copy here. The attributes
/// scroll above the template instead of riding its header
/// slot: attributes plus an expanded filter panel overflow
/// a phone-height sheet, so the template gets a fixed-height
/// area in the sheet scroll and the save bar stays pinned
/// below it （删除最左 / 取消 / 保存最右， long lists floating).
///
/// Saving reads the template's [NodeMembership]:
///  * dynamic mode （自动加入开 + 条件） stores the conditions
///    and clears [ExitPool.nodeIds] / [ExitPool.excludedNodeIds],
///    so future matching nodes join automatically;
///  * manual mode stores exactly the checked set (unknown
///    ids included, DIRECT / REJECT as the include flags)
///    and clears every dynamic field;
///  * a membership identical to the one the sheet opened
///    with preserves the stored definition verbatim (legacy
///    dynamic ∪ picks − exclusions included) — renaming or
///    changing mode/home/probe never silently rewrites
///    membership. The comparison is against the opening
///    snapshot, so toggling something and toggling it back
///    also preserves.
///
/// Condition mapping: regions are region codes, sources are
/// subscription ids (via `sourceKeyOf`, so same-named
/// subscriptions stay apart), protocols are the labels shown
/// on rows, converted back to [ProxyProtocol.wireName] for
/// storage. A dynamic condition set with no node restriction
/// （只有直连/拦截入池） stores as [ExitPool.includeAll] plus
/// the include flags; a legacy includeAll pool opens with
/// empty conditions + switch on. 显示范围 （可用/收藏/未分组）
/// has no stored pool field, so saving it as a dynamic
/// condition is refused out loud instead of silently
/// broadening the definition; with the switch off it simply
/// checks today's hits like any other condition.
class _PoolEditorSheetState extends State<_PoolEditorSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _urltestUrlController;
  late SelectorType _selector;
  late bool _showOnHome;

  /// [PoolEditorNode]s adapted to the template's [ExitNode]
  /// list, plus the identity maps the template callbacks
  /// need: source id per node (condition identity), source
  /// name per id (chip/group label), protocol wire per label
  /// (storage conversion).
  late final List<ExitNode> _exitNodes;
  late final Map<String, String> _sourceIdByNodeId;
  late final Map<String, String> _sourceNameById;
  late final Map<String, String> _protocolWireByLabel;
  late final Set<String> _visibleIds;

  /// Conditions the template opens with, and the opening
  /// membership snapshot a save is compared against.
  late final NodeFilterConditions _initialConditions;
  late final NodeMembership _initialMembership;
  late NodeMembership _membership;

  /// 当前选中 node id (or the DIRECT / REJECT sentinel).
  /// Kept valid at all times: removing it falls to the first
  /// checked node immediately and visibly, never at save.
  String? _currentNodeId;
  bool _nameDirty = false;
  String? _error;

  /// True while the save-time probe-URL check is in flight:
  /// save/cancel/delete are disabled so the sheet cannot be
  /// popped twice or dismissed mid-check.
  bool _checkingProbeUrl = false;

  bool get _isChain => widget.existing?.isChain ?? false;
  bool get _isNew => widget.existing == null;
  Set<String> get _checked => _membership.checkedIds;
  bool get _includeDirect => _checked.contains(kDirectMemberId);
  bool get _includeReject => _checked.contains(kRejectMemberId);
  bool get _membershipChanged =>
      !_sameMembership(_membership, _initialMembership);

  @override
  void initState() {
    super.initState();
    final ExitPool? old = widget.existing;
    _selector = old?.selectorType ?? widget.initialSelector;
    _showOnHome = old?.showOnHome ?? true;
    _exitNodes = <ExitNode>[
      for (final PoolEditorNode node in widget.nodes) _exitNodeOf(node),
    ];
    _sourceIdByNodeId = <String, String>{
      for (final PoolEditorNode node in widget.nodes)
        node.id: node.sourceId.isEmpty ? kManualSourceId : node.sourceId,
    };
    _sourceNameById = <String, String>{};
    _protocolWireByLabel = <String, String>{
      for (final ProxyProtocol protocol in ProxyProtocol.values)
        protocolLabelOf(protocol): protocol.wireName,
    };
    for (final PoolEditorNode node in widget.nodes) {
      _sourceNameById.putIfAbsent(
        _sourceIdByNodeId[node.id]!,
        () => node.sourceName,
      );
      if (node.protocolWire.isNotEmpty) {
        _protocolWireByLabel[node.protocolLabel] = node.protocolWire;
      }
    }
    _visibleIds = widget.nodes.map((PoolEditorNode n) => n.id).toSet();
    _initialConditions = _conditionsOf(old);
    final bool dynamic = old?.hasDynamicMembership ?? false;
    _initialMembership = NodeMembership(
      mode: dynamic ? NodeMembershipMode.dynamic : NodeMembershipMode.manual,
      checkedIds: Set<String>.unmodifiable(_initialChecked(old)),
      // Manual membership reports empty conditions by
      // contract, even when the template opens showing the
      // 直连/拦截入池 chips of a manual pool.
      conditions: dynamic ? _initialConditions : const NodeFilterConditions(),
      autoJoin: dynamic,
    );
    _membership = _initialMembership;
    _currentNodeId = old?.selectedNodeId;
    _fixCurrent();
    _nameDirty = old != null || widget.initialName.isNotEmpty;
    _nameController = TextEditingController(
      text: old?.name ?? widget.initialName,
    );
    _urltestUrlController = TextEditingController(text: old?.urltestUrl ?? '');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urltestUrlController.dispose();
    super.dispose();
  }

  /// [PoolEditorNode] → the template's [ExitNode]. The
  /// protocol label is what rows show and what the 协议
  /// condition matches, so it must be the label, not the
  /// wire name; latency is parsed back out of its label for
  /// the 可用 scope and latency sorting.
  ExitNode _exitNodeOf(PoolEditorNode node) {
    final int? latencyMs = int.tryParse(
      node.latencyLabel.replaceAll(RegExp(r'[^0-9]'), ''),
    );
    return ExitNode(
      id: node.id,
      name: node.name,
      regionCode: node.regionCode,
      regionName: node.regionName,
      city: '',
      protocol: node.protocolLabel,
      latencyMs: latencyMs ?? 0,
      jitterMs: 0,
      lossPercent: 0,
      score: latencyScore(latencyMs),
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: node.sourceName,
      latencyLabel: node.latencyLabel.isEmpty ? '未测速' : node.latencyLabel,
    );
  }

  ProxyNode _asProxyNode(PoolEditorNode node) => ProxyNode(
        id: node.id,
        name: node.name,
        protocol: ProxyProtocol.fromWire(node.protocolWire),
        server: '',
        port: 0,
        region: node.regionCode == '--' ? null : node.regionCode,
        subscriptionId: node.sourceId == kManualSourceId ? null : node.sourceId,
      );

  /// Stored definition → template conditions. A legacy
  /// includeAll pool (with at most a redundant region
  /// filter, which the compiler's union semantics ignore)
  /// opens with no node condition; the switch still opens
  /// on and an untouched save preserves includeAll.
  NodeFilterConditions _conditionsOf(ExitPool? old) {
    if (old == null) return const NodeFilterConditions();
    final bool legacyAll = old.includeAll && !old.hasDynamicConditions;
    return NodeFilterConditions(
      regions: legacyAll
          ? const <String>{}
          : <String>{for (final String r in old.regionFilter) r.toUpperCase()},
      sources: <String>{...old.sourceSubscriptionIds},
      protocols: <String>{
        for (final String wire in old.protocolFilter)
          _protocolLabelOfWire(wire),
      },
      nameInclude: List<String>.of(old.nameKeywords),
      nameExclude: List<String>.of(old.nameExcludeKeywords),
      excludeMultiplierAbove: old.excludeMultiplierAbove,
      includeDirect: old.includeDirect,
      includeReject: old.includeReject,
    );
  }

  /// Stored protocol wire name → the row label the template
  /// condition matches. An unrecognised stored value stays
  /// as-is so its tag remains visible and removable.
  String _protocolLabelOfWire(String wire) {
    for (final PoolEditorNode node in widget.nodes) {
      if (node.protocolWire == wire && node.protocolLabel.isNotEmpty) {
        return node.protocolLabel;
      }
    }
    final ProxyProtocol protocol = ProxyProtocol.fromWire(wire);
    return protocol == ProxyProtocol.unknown ? wire : protocolLabelOf(protocol);
  }

  String _wireOfProtocolLabel(String label) =>
      _protocolWireByLabel[label] ?? label;

  /// Checked set at open = the pool's current effective
  /// members (dynamic hits ∪ explicit picks − exclusions,
  /// plus the DIRECT / REJECT members), so what is checked
  /// is exactly what the pool contains. Ids of nodes
  /// temporarily missing from the list stay checked
  /// (invisible) so a rename-only or manual save keeps them.
  Set<String> _initialChecked(ExitPool? old) {
    if (old == null) return <String>{...widget.initialPickedIds};
    final Set<String> excluded = old.excludedNodeIds.toSet();
    final Set<String> checked = <String>{};
    for (final PoolEditorNode node in widget.nodes) {
      if (excluded.contains(node.id)) continue;
      if (old.nodeIds.contains(node.id) ||
          poolDynamicMatches(old, _asProxyNode(node))) {
        checked.add(node.id);
      }
    }
    for (final String id in old.nodeIds) {
      if (!_visibleIds.contains(id) && !excluded.contains(id)) {
        checked.add(id);
      }
    }
    if (old.includeDirect) checked.add(kDirectMemberId);
    if (old.includeReject) checked.add(kRejectMemberId);
    return checked;
  }

  bool get _hasLegacyMixedMembership {
    final ExitPool? old = widget.existing;
    return old != null &&
        old.hasDynamicMembership &&
        (old.nodeIds.isNotEmpty || old.excludedNodeIds.isNotEmpty);
  }

  static bool _sameMembership(NodeMembership a, NodeMembership b) =>
      a.mode == b.mode &&
      a.autoJoin == b.autoJoin &&
      a.conditions == b.conditions &&
      a.checkedIds.length == b.checkedIds.length &&
      a.checkedIds.containsAll(b.checkedIds);

  void _onMembershipChanged(NodeMembership membership) {
    setState(() {
      _membership = membership;
      _error = null;
      _fixCurrent();
    });
  }

  /// A new pool the user has not named yet follows the
  /// region condition （日本 / 日本+中国香港）, as before.
  void _onConditionsChanged(NodeFilterConditions conditions) {
    if (_nameDirty) return;
    final List<String> ordered = <String>[
      for (final PoolEditorNode node in widget.nodes)
        if (conditions.regions.contains(node.regionCode)) node.regionCode,
    ];
    final List<String> regions = <String>[
      ...ordered.toSet(),
      ...conditions.regions.where((String r) => !ordered.contains(r)).toList()
        ..sort(),
    ];
    final String generated = regions.map(regionNameOf).join('+');
    if (_nameController.text != generated) {
      setState(() => _nameController.text = generated);
    }
  }

  // ---- 当前选中 -----------------------------------------------

  int get _checkedVisibleCount =>
      widget.nodes.where((n) => _checked.contains(n.id)).length;

  int get _checkedUnknownCount => _checked
      .where(
        (String id) =>
            id != kDirectMemberId &&
            id != kRejectMemberId &&
            !_visibleIds.contains(id),
      )
      .length;

  /// Keep 当前选中 valid: if it was removed, fall to the
  /// first checked node right away (the banner and the row
  /// label show the new one), never guess at save time.
  /// Switching to manual lands the same way.
  void _fixCurrent() {
    if (_isChain) return;
    final String? current = _currentNodeId;
    if (current != null && _checked.contains(current)) return;
    for (final PoolEditorNode node in widget.nodes) {
      if (_checked.contains(node.id)) {
        _currentNodeId = node.id;
        return;
      }
    }
    for (final String id in _checked) {
      if (id != kDirectMemberId && id != kRejectMemberId) {
        _currentNodeId = id;
        return;
      }
    }
    _currentNodeId = _includeDirect
        ? kDirectMemberId
        : _includeReject
            ? kRejectMemberId
            : null;
  }

  String get _currentName {
    final String? current = _currentNodeId;
    if (current == null) return '还没定';
    if (current == kDirectMemberId) return '直连 DIRECT';
    if (current == kRejectMemberId) return '拦截 REJECT';
    for (final PoolEditorNode node in widget.nodes) {
      if (node.id == current) return node.name;
    }
    return '暂未出现的节点';
  }

  // ---- validate / save ---------------------------------------

  /// Why the current name cannot be saved, or null: another
  /// pool already uses it, or it is a built-in pool's
  /// reserved name and this is not that built-in pool itself.
  String? get _nameConflict => poolNameConflict(
        _nameController.text,
        poolId: widget.existing?.id,
        otherPoolNames: widget.otherPoolNames,
      );

  bool get _preserveMembership =>
      widget.existing != null && (_isChain || !_membershipChanged);

  bool get _dynamicSave =>
      !_preserveMembership && _membership.mode == NodeMembershipMode.dynamic;

  String? _validate() {
    if (_nameController.text.trim().isEmpty) return '先给出口池起个名字';
    final String? nameConflict = _nameConflict;
    if (nameConflict != null) return nameConflict;
    final String probeUrl = _urltestUrlController.text.trim();
    if (probeUrl.isNotEmpty && !ExitPool.isValidProbeUrl(probeUrl)) {
      return '本池测速网址格式不对：填 http(s) 开头的完整网址，或清空跟随全局';
    }
    if (_isChain) return null;
    if (_dynamicSave && _membership.conditions.scope != NodeDisplayScope.all) {
      return '「显示范围·${_membership.conditions.scope.label}」存不成自动加入条件：'
          '把显示范围切回「全部」，或关掉「自动加入新节点」按现在勾选的保存';
    }
    if (_checked.isEmpty) {
      // A dynamic definition with no nodes yet is fine: it
      // fills in when a subscription is imported.
      if (_dynamicSave && widget.nodes.isEmpty) return null;
      return _dynamicSave
          ? '按现在的条件一个节点都没勾上：换个条件，或关掉自动加入手动勾选'
          : '至少勾选一个节点（或勾上直连 / 拦截）';
    }
    if (_selector == SelectorType.manual && _currentNodeId == null) {
      return '手动模式还没定当前选中：先勾一个节点，它会自动成为当前选中';
    }
    return null;
  }

  List<String> _orderedCheckedIds() => <String>[
        for (final PoolEditorNode node in widget.nodes)
          if (_checked.contains(node.id)) node.id,
        for (final String id in _checked)
          if (!_visibleIds.contains(id) &&
              id != kDirectMemberId &&
              id != kRejectMemberId)
            id,
      ];

  /// Whether [conditions] restrict nodes at all. A dynamic
  /// set with no node restriction （只有直连/拦截入池） is
  /// stored as includeAll plus the include flags — without
  /// includeAll the compiler would see no dynamic members.
  static bool _matchesAllNodes(NodeFilterConditions conditions) =>
      conditions.scope == NodeDisplayScope.all &&
      conditions.regions.isEmpty &&
      conditions.sources.isEmpty &&
      conditions.protocols.isEmpty &&
      conditions.nameInclude.isEmpty &&
      conditions.nameExclude.isEmpty &&
      conditions.excludeMultiplierAbove == null;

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
        setState(
          () => _error = '本池测速网址测不通，未保存：${result.error ?? '无法连接'}。'
              '改对网址，或清空跟随全局后再保存。',
        );
        return;
      }
    }
    final ExitPool? old = widget.existing;
    // Membership written back, by the template's mode.
    // Unchanged = the stored definition verbatim; dynamic =
    // conditions only; manual = the checked set only.
    final bool preserve = _preserveMembership;
    final bool dynamicSave = _dynamicSave;
    final NodeFilterConditions conditions = _membership.conditions;
    Navigator.of(context).pop(
      PoolEditorResult.save(
        ExitPool(
          id: old?.id ?? 'pool-${DateTime.now().millisecondsSinceEpoch}',
          name: _nameController.text.trim(),
          nodeIds: preserve
              ? List<String>.of(old!.nodeIds)
              : dynamicSave
                  ? const <String>[]
                  : _orderedCheckedIds(),
          regionFilter: preserve
              ? List<String>.of(old!.regionFilter)
              : dynamicSave
                  ? (conditions.regions.toList()..sort())
                  : const <String>[],
          excludedNodeIds: preserve
              ? List<String>.of(old!.excludedNodeIds)
              : const <String>[],
          chainHops:
              _isChain ? List<ChainHop>.of(old!.chainHops) : const <ChainHop>[],
          // The pool's front chain is edited from the pool
          // panel, not here: rebuilding the pool for a member
          // edit / rename must carry it over verbatim instead
          // of silently dropping the chain.
          frontChainHops: old == null
              ? const <ChainHop>[]
              : List<ChainHop>.of(old.frontChainHops),
          sourceSubscriptionIds: preserve
              ? List<String>.of(old!.sourceSubscriptionIds)
              : dynamicSave
                  ? (conditions.sources.toList()..sort())
                  : const <String>[],
          protocolFilter: preserve
              ? List<String>.of(old!.protocolFilter)
              : dynamicSave
                  ? (conditions.protocols.map(_wireOfProtocolLabel).toList()
                    ..sort())
                  : const <String>[],
          nameKeywords: preserve
              ? List<String>.of(old!.nameKeywords)
              : dynamicSave
                  ? List<String>.of(conditions.nameInclude)
                  : const <String>[],
          nameExcludeKeywords: preserve
              ? List<String>.of(old!.nameExcludeKeywords)
              : dynamicSave
                  ? List<String>.of(conditions.nameExclude)
                  : const <String>[],
          excludeMultiplierAbove: preserve
              ? old!.excludeMultiplierAbove
              : dynamicSave
                  ? conditions.excludeMultiplierAbove
                  : null,
          includeAll: preserve
              ? old!.includeAll
              : dynamicSave && _matchesAllNodes(conditions),
          includeDirect: _isChain ? old!.includeDirect : _includeDirect,
          includeReject: _isChain ? old!.includeReject : _includeReject,
          selectorType: _isChain ? old!.selectorType : _selector,
          selectedNodeId: _isChain ? old!.selectedNodeId : _currentNodeId,
          // A built-in pool never carries a subscription
          // source marker (it would let a re-import overwrite
          // the built-in definition); saving one clears any
          // marker a corrupt document stamped on it.
          sourceSubscriptionId: isReservedBuiltinPoolId(old?.id ?? '')
              ? null
              : old?.sourceSubscriptionId,
          originRuleId: old?.originRuleId,
          originPoolId: old?.originPoolId,
          generatedByRule: old?.generatedByRule ?? false,
          urltestUrl: probeUrl,
          showOnHome: _isChain ? (old?.showOnHome ?? true) : _showOnHome,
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
          // follows the rule, not this pool.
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
            style: TextButton.styleFrom(
              foregroundColor: context.palette.danger,
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      Navigator.of(context).pop(const PoolEditorResult.delete());
    }
  }

  // ---- build --------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final Size size = MediaQuery.sizeOf(context);
    final double viewInset = MediaQuery.viewInsetsOf(context).bottom;
    final double maxHeight = size.height * 0.88;
    if (_isChain) {
      // Chain pools only rename / re-probe here: the sheet
      // shrink-wraps, no member area at all.
      return Padding(
        padding: EdgeInsets.only(bottom: viewInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.s18,
                    AppSpacing.s10,
                    AppSpacing.s18,
                    AppSpacing.sm,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[_sheetHeader(), _attributesSection()],
                  ),
                ),
              ),
              _saveBar(floating: false),
            ],
          ),
        ),
      );
    }
    double sheetHeight = maxHeight;
    final double available = size.height - viewInset - AppSpacing.md;
    if (available < sheetHeight) {
      sheetHeight = available < 320 ? 320 : available;
    }
    // The template needs a bounded height and room for its
    // expanded filter panel (360) plus filter bar, mode
    // line, search and bulk chrome (~220, more at large
    // text); below that the panel would overflow instead of
    // the list shrinking. The sheet scroll absorbs any
    // excess over the visible sheet height.
    final double textScale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6).toDouble();
    final double templateHeight = (sheetHeight * 0.82)
        .clamp(600.0 * textScale, 600.0 * textScale + 160)
        .toDouble();
    return Padding(
      padding: EdgeInsets.only(bottom: viewInset),
      child: SizedBox(
        height: sheetHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                key: const ValueKey<String>('pool-editor-scroll'),
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.s18,
                  AppSpacing.s10,
                  AppSpacing.s18,
                  AppSpacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _sheetHeader(),
                    _attributesSection(),
                    const SizedBox(height: AppSpacing.md),
                    SizedBox(
                      height: templateHeight,
                      child: NodeTemplate(
                        nodes: _exitNodes,
                        mode: NodeTemplateMode.edit,
                        currentNodeId: _currentNodeId,
                        // 非手动时只是落位，芯片文案与横幅
                        // 一致，不写「当前选中」误导。
                        currentLabel:
                            _selector == SelectorType.manual ? '当前选中' : '手动落位',
                        setCurrentLabel:
                            _selector == SelectorType.manual ? '设为当前' : '设为落位',
                        initialConditions: _initialConditions,
                        initialCheckedIds: _initialMembership.checkedIds,
                        initialAutoJoin: _initialMembership.autoJoin,
                        onMembershipChanged: _onMembershipChanged,
                        // 已勾选非当前行下区「设为当前/落位」
                        // 按钮改当前/落位（编辑本地状态，
                        // 保存才落盘）；点卡/国旗/标题只
                        // 切换勾选增减成员。
                        onCurrentChanged: (String id) =>
                            setState(() => _currentNodeId = id),
                        onConditionsChanged: _onConditionsChanged,
                        // 来源 condition identity is the
                        // subscription id, so same-named
                        // subscriptions stay apart; the label
                        // is the subscription name.
                        sourceKeyOf: (ExitNode node) =>
                            _sourceIdByNodeId[node.id] ?? kManualSourceId,
                        sourceLabelOf: (String key) =>
                            _sourceNameById[key] ??
                            (key == kManualSourceId ? '手动添加' : '已删除订阅'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _saveBar(floating: widget.nodes.length > 12),
          ],
        ),
      ),
    );
  }

  Widget _sheetHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Center(
          child: Container(
            width: 40,
            height: 5,
            decoration: BoxDecoration(
              color: context.palette.borderStrong,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          _isNew ? '新建出口池' : '编辑出口池',
          style: AppText.of(context).sectionTitle(),
        ),
        if (!_isChain) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _currentBanner(),
        ],
        const SizedBox(height: AppSpacing.md),
      ],
    );
  }

  String get _scopeNote {
    if (widget.draftContext) return '专属出口：只给当前规则用，保存规则后生效。';
    if (_isNew) return '新建共用出口：规则可共用它；以后改它，用它的规则一起变。';
    if (widget.existing!.isDedicatedPool) {
      return '专属出口：只给当前规则用，改这里只影响这条规则。';
    }
    return '共用出口：改这里，用它的规则一起变；若它是默认出口，'
        '未命中规则的流量也走它。想只改一条规则，在规则里改成专属，'
        '会复制一份只给那条规则。';
  }

  /// 出口走向一行大白话：流量从本机经本池到目标，中间那一
  /// 步按模式说准——手动固定用当前选中，自动/智能/故障
  /// 转移/负载均衡是测速选出的节点（当前选中只是切回手动
  /// 时的落位），直连不经代理，拦截不到目标。谁在用这个
  /// 池（共用/专属）由上面的 [_scopeNote] 说，这里不重复。
  String get _flowNote {
    if (_isChain) {
      final List<ChainHop> hops = widget.existing!.chainHops;
      if (hops.isNotEmpty && hops.last.mode == ChainFrontMode.node) {
        for (final PoolEditorNode node in widget.nodes) {
          if (node.id == hops.last.nodeId) {
            return '走向：本机 → 本链逐跳中转（最后一跳 ${node.name}）→ 目标';
          }
        }
      }
      return '走向：本机 → 本链逐跳中转（最后一跳为出口）→ 目标';
    }
    if (_currentNodeId == null) return '走向：本机 → 本池（还没定当前选中）→ 目标';
    if (_selector != SelectorType.manual) {
      return '走向：本机 → 本池按测速选出的节点（手动落位 $_currentName）→ 目标';
    }
    if (_currentNodeId == kDirectMemberId) {
      return '走向：本机 → 直连 DIRECT（不经代理）→ 目标';
    }
    if (_currentNodeId == kRejectMemberId) {
      return '走向：本机 → 拦截 REJECT，命中流量直接拒绝，不去目标';
    }
    return '走向：本机 → 本池当前选中（$_currentName，手动固定）→ 目标';
  }

  /// 属性区：名称/重命名、专属/共用说明、出口走向、模式、
  /// 显示在首页、测速网址说明。成员区在下面由 NodeTemplate
  /// 负责。
  Widget _attributesSection() {
    final String name = _nameController.text.trim();
    final String? nameConflict = name.isEmpty ? null : _nameConflict;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          key: const ValueKey<String>('pool-editor-name'),
          controller: _nameController,
          // In rule context the exclusive pool's name is
          // automatic on clone and kept afterwards — no
          // rename interception, no fake-editable field.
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
            style: AppText.of(context).caption(context.palette.danger),
          ),
        ],
        const SizedBox(height: AppSpacing.xs),
        Text(_scopeNote, style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        Text(
          _flowNote,
          key: const ValueKey<String>('pool-editor-flow'),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.md),
        if (_isChain) ...<Widget>[
          Text('代理链在这里只改名称和测速网址，成员不动。', style: AppText.of(context).bodySmall()),
          const SizedBox(height: AppSpacing.md),
          // 提醒卡：说清链失效时真实走向。模型里没有「兜底
          // 跳过」字段（兜底出口在规则上，不在本池），所以
          // 这里只有说明，没有假开关。
          Container(
            key: const ValueKey<String>('pool-editor-chain-reminder'),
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
            child: Text(
              '提醒：链里任一跳失效（节点没了、重复或 WireGuard），'
              '整条链就停用，流量走兜底或被拦截，不会跳过那一跳硬连。'
              '兜底出口在规则里选，这里没有跳过开关。',
              style: AppText.of(context).caption(),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _probeUrlField(),
        ] else ...<Widget>[
          _modeSection(),
          const SizedBox(height: AppSpacing.md),
          _showOnHomeRow(),
          const SizedBox(height: AppSpacing.md),
          _probeUrlField(),
          if (_hasLegacyMixedMembership) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '这个池原来还有手动指定或排除的节点，现在都按勾选显示。'
              '点筛选条件会只勾命中的；手动改勾选会改成按勾选保存。'
              '不动成员保存，原来的定义原样保留。',
              style: AppText.of(context).caption(),
            ),
          ],
          if (widget.nodes.isEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '还没有可用节点。先导入订阅，再回来勾选；'
              '也可以展开筛选选条件并开「自动加入新节点」，'
              '节点导入后匹配的会自动加入。',
              style: AppText.of(context).bodySmall(),
            ),
          ],
        ],
      ],
    );
  }

  /// 顶部明示当前选中：名字、已勾选数、模式下它算什么。
  Widget _currentBanner() {
    final StringBuffer count = StringBuffer('已勾选 $_checkedVisibleCount 个节点');
    if (_includeDirect) count.write(' + 直连');
    if (_includeReject) count.write(' + 拦截');
    final String note = _currentNodeId == null
        ? '先勾选节点，第一个勾选的会自动成为当前选中。'
        : _selector == SelectorType.manual
            ? '手动模式固定用它。点已勾选节点下区的「设为当前」可改当前选中，点卡只切换勾选；移出它会自动落到第一个勾选的。'
            : '现在按测速自动选，实际出口以测速结果为准；'
                '点已勾选节点下区的「设为落位」可改落位，点卡只切换勾选；切到手动时固定用它。';
    // 非手动模式下这个名字只是切回手动时的落位，不是此刻
    // 在走的出口，标题不能叫「当前选中」误导。
    final String title = _selector == SelectorType.manual
        ? '当前选中：$_currentName · $count'
        : '手动落位：$_currentName · $count';
    return Container(
      key: const ValueKey<String>('pool-editor-current'),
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
        children: <Widget>[
          Text(
            title,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(note, style: AppText.of(context).caption()),
          if (_checkedUnknownCount > 0)
            Text(
              '另有 $_checkedUnknownCount 个暂未出现的节点仍勾选着，保存会保留。',
              style: AppText.of(context).caption(),
            ),
        ],
      ),
    );
  }

  Widget _modeSection() {
    final String modeHint =
        poolSelectorModes.firstWhere((m) => m.$1 == _selector).$3;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('选择模式', style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.sm),
        PoolModeSegmentsControl(
          selected: poolSelectorLabel(_selector),
          onSelected: (String label) => setState(() {
            _selector = poolSelectorModes.firstWhere((m) => m.$2 == label).$1;
            // Switching to manual lands on a valid 当前选中
            // immediately (kept if still checked, else the
            // first checked) and the banner shows it.
            if (_selector == SelectorType.manual) _fixCurrent();
          }),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(modeHint, style: AppText.of(context).caption()),
      ],
    );
  }

  Widget _showOnHomeRow() {
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '显示在首页',
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                '仅控制首页其他路线显示，不影响默认卡。',
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        Switch(
          key: const ValueKey<String>('pool-editor-show-on-home'),
          value: _showOnHome,
          onChanged: (bool value) => setState(() => _showOnHome = value),
        ),
      ],
    );
  }

  /// 本池测速网址 input: empty follows the global probe URL
  /// (shown in the hint), a filled value wins for this pool
  /// only and must pass the save-time real-request check.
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
                    ? '测速这个池时请求这个网址，只管这个池；保存前经本池出口真实请求一次，测不通不保存。'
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

  // ---- save bar -------------------------------------------------

  /// 删除池 leftmost, then 取消, 保存 rightmost. The bar is
  /// pinned below the sheet scroll; long lists get the
  /// floating treatment (surface + shadow) so it reads as
  /// hovering over the list, short lists the plain bar.
  Widget _saveBar({required bool floating}) {
    return Container(
      decoration: floating
          ? BoxDecoration(
              color: context.palette.surface,
              border: Border(top: BorderSide(color: context.palette.border)),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.12),
                  blurRadius: 12,
                  offset: const Offset(0, -4),
                ),
              ],
            )
          : null,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s18,
        AppSpacing.sm,
        AppSpacing.s18,
        AppSpacing.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (_error != null) ...<Widget>[
            Text(
              _error!,
              style: AppText.of(context).bodySmall(context.palette.danger),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Row(
            children: <Widget>[
              if (!_isNew && widget.allowDelete)
                TextButton(
                  key: const ValueKey<String>('pool-editor-delete'),
                  onPressed: _checkingProbeUrl ? null : _confirmDelete,
                  style: TextButton.styleFrom(
                    foregroundColor: context.palette.danger,
                  ),
                  child: const Text('删除池'),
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
    );
  }
}
