import '../app/engine_controller.dart' show OutboundHits;
import 'compiler.dart' show policyOutboundTagLabel;
import 'models.dart';

/// Per-policy hit diagnosis for 策略 → 命中分析.
///
/// Kernel connection events carry the final outbound (selected
/// node) plus the outbound chain final→outward; the engine keys
/// hits by the chain head — the tag the matched route rule pointed
/// at (pool name, `<policy>出口` selector clone, `<policy>二跳`,
/// `direct`). A policy is diagnosed through that head tag (see
/// [policyOutboundTagLabel]). Policies sharing one head cannot be
/// split — they are reported as shared instead of guessing.
/// Reject/DNS policies produce no outbound in connection events, so
/// their hits are honestly marked unverifiable rather than zero.
///
/// A policy whose referenced rule-sets have no usable local copy
/// (not downloaded / not bundled-adopted / disabled / missing) is
/// reported as such instead of zero: the engine drops uncached
/// remote sets at compile time so the kernel can start, which
/// silently removes the policy's rule — the classic "模板启用了却
/// 命中不了" after switching scenes while connected.
enum PolicyDiagnosisKind {
  /// Hits recorded and attributable to this policy alone.
  hit,

  /// Hits recorded on an outbound shared with other policies /
  /// the final fallback; cannot be split per policy.
  sharedHit,

  /// No hits this session.
  zero,

  /// No hits on a shared outbound.
  sharedZero,

  /// Policy disabled (any hits predate disabling / old config).
  disabled,

  /// Hit recording off for every policy on this outbound, so the
  /// engine skipped counting (see EngineController).
  logHitsOff,

  /// Reject/DNS: kernel events carry no outbound to attribute.
  unverifiable,

  /// Every matcher was a rule-set with no usable local copy, so
  /// the policy compiled away entirely this run.
  rulesetUnavailable,
}

class PolicyDiagnosis {
  const PolicyDiagnosis({
    required this.policy,
    required this.kind,
    required this.outboundLabel,
    required this.connections,
    required this.uplinkBytes,
    required this.downlinkBytes,
    required this.sharedWith,
    required this.earlierPolicies,
    this.unavailableRuleSets = const <String>[],
    this.blockQuic = false,
  });

  final FlowPolicy policy;
  final PolicyDiagnosisKind kind;

  /// Route-head tag this policy compiles to ('' when unverifiable).
  final String outboundLabel;
  final int connections;
  final int uplinkBytes;
  final int downlinkBytes;

  /// Other policy names sharing the outbound (plus 兜底 when the
  /// final fallback uses the same outbound).
  final List<String> sharedWith;

  /// Enabled policies ahead of this one in match order — a zero
  /// may mean an earlier policy matched first.
  final int earlierPolicies;

  /// Referenced rule-set tags with no usable local copy (missing,
  /// disabled, or enabled but never downloaded/adopted). Those
  /// matchers are dropped at compile time.
  final List<String> unavailableRuleSets;

  /// Scene QUIC guard on: the system rule sits after the
  /// ads/private/CN policies and before the remaining
  /// categories, so QUIC not claimed earlier is rejected
  /// before it can count for a later policy.
  final bool blockQuic;

  int get totalBytes => uplinkBytes + downlinkBytes;
  bool get hasHits => connections > 0 || totalBytes > 0;
  bool get needsAttention =>
      kind == PolicyDiagnosisKind.zero ||
      kind == PolicyDiagnosisKind.sharedZero ||
      kind == PolicyDiagnosisKind.disabled ||
      kind == PolicyDiagnosisKind.logHitsOff ||
      kind == PolicyDiagnosisKind.rulesetUnavailable ||
      unavailableRuleSets.isNotEmpty;

  String get _unavailableNote => unavailableRuleSets.isEmpty
      ? ''
      : '规则集 ${unavailableRuleSets.join('、')} 无可用本地副本'
          '（未下载/未启用/不存在），编译时已被跳过；'
          '在规则集页更新或重连后自动补齐';

  String get reason {
    final String base = switch (kind) {
      PolicyDiagnosisKind.hit => '本次会话已命中，出口可单独归因',
      PolicyDiagnosisKind.sharedHit =>
        '出口与${sharedWith.join('、')}共用，命中无法拆到单条策略',
      PolicyDiagnosisKind.zero => earlierPolicies > 0
          ? '本次无命中：可能分类条件未覆盖、被靠前 $earlierPolicies 条策略先命中，或还没产生这类流量'
          : '本次无命中：可能分类条件未覆盖，或还没产生这类流量',
      PolicyDiagnosisKind.sharedZero =>
        '共用出口本次无命中（与${sharedWith.join('、')}共用）：可能条件未覆盖或被靠前策略先命中',
      PolicyDiagnosisKind.disabled =>
        hasHits ? '已停用，下方命中为停用前或旧配置流量' : '已停用，不参与匹配',
      PolicyDiagnosisKind.logHitsOff => '已关闭「记录命中」，引擎未统计；开启后重新产生流量再看',
      PolicyDiagnosisKind.unverifiable =>
        '拦截/DNS 在连接事件里不回传出口，无法用命中统计验证；用链路追踪确认',
      PolicyDiagnosisKind.rulesetUnavailable =>
        '这条策略本次没有参与匹配：$_unavailableNote',
    };
    final List<String> notes = <String>[
      if (kind != PolicyDiagnosisKind.rulesetUnavailable &&
          unavailableRuleSets.isNotEmpty)
        _unavailableNote,
      if (blockQuic &&
          (kind == PolicyDiagnosisKind.zero ||
              kind == PolicyDiagnosisKind.sharedZero))
        '本场景开启 QUIC 拦截：系统规则在广告/私有/国内直连之后、'
            '其余分类之前拒绝未被先命中的 UDP/443；若本策略排在其后，'
            'QUIC 流量不计入本策略（应用回退 TCP 后才命中）',
    ];
    return notes.isEmpty ? base : '$base；${notes.join('；')}';
  }
}

/// Referenced tags of [policy] with no usable local copy in
/// [profile]: no enabled variant carries a local path. (The engine
/// drops enabled-but-uncached remote sets at compile; a disabled
/// or missing set never reaches the config either.)
List<String> unavailableRuleSetsOf(
  RoutingProfile profile,
  FlowPolicy policy,
) {
  final List<String> out = <String>[];
  for (final String tag in policy.flowClass.ruleSetTags) {
    final bool usable = profile.ruleSets.any((RuleSetRef r) =>
        r.logicalTag == tag &&
        r.enabled &&
        r.path != null &&
        r.path!.isNotEmpty);
    if (!usable && !out.contains(tag)) out.add(tag);
  }
  return out;
}

/// Whether dropping [unavailable] rule-set matchers removes the
/// policy's rule entirely (its only condition group was rule-sets
/// and every referenced set is unavailable).
bool _compilesAway(FlowPolicy policy, List<String> unavailable) {
  final FlowClass c = policy.flowClass;
  return c.ruleSetTags.isNotEmpty &&
      unavailable.length >= c.ruleSetTags.toSet().length &&
      c.conditionCount == 1;
}

List<PolicyDiagnosis> diagnosePolicies(
  RoutingProfile profile,
  List<OutboundHits> hits, {
  List<ProxyNode> nodes = const <ProxyNode>[],
}) {
  final Map<String, (int, int, int)> hitsByOutbound =
      <String, (int, int, int)>{};
  for (final OutboundHits h in hits) {
    final (int c, int u, int d) = hitsByOutbound[h.outbound] ?? (0, 0, 0);
    hitsByOutbound[h.outbound] =
        (c + h.connections, u + h.uplinkBytes, d + h.downlinkBytes);
  }
  final Map<String, List<FlowPolicy>> byOutbound = <String, List<FlowPolicy>>{};
  for (final FlowPolicy policy in profile.policies) {
    final String label = policyOutboundTagLabel(profile, policy, nodes: nodes);
    if (label.isNotEmpty) {
      byOutbound.putIfAbsent(label, () => <FlowPolicy>[]).add(policy);
    }
  }

  // Earlier-policy counts follow compiled match order (priority
  // desc, list position tie-break), not raw list order.
  final List<int> matchOrder = <int>[
    for (int i = 0; i < profile.policies.length; i++) i,
  ]..sort((int a, int b) {
      final int byPriority =
          profile.policies[b].priority.compareTo(profile.policies[a].priority);
      return byPriority != 0 ? byPriority : a.compareTo(b);
    });
  final Map<String, int> earlierById = <String, int>{};
  int earlierEnabled = 0;
  for (final int i in matchOrder) {
    earlierById[profile.policies[i].id] = earlierEnabled;
    if (profile.policies[i].enabled) earlierEnabled++;
  }

  final List<PolicyDiagnosis> result = <PolicyDiagnosis>[];
  for (final FlowPolicy policy in profile.policies) {
    final String label = policyOutboundTagLabel(profile, policy, nodes: nodes);
    final List<FlowPolicy> group =
        label.isEmpty ? const <FlowPolicy>[] : (byOutbound[label] ?? const []);
    final bool finalShares = label.isNotEmpty &&
        ((label == 'direct' && profile.finalDirect) ||
            (!profile.finalDirect &&
                profile.poolById(profile.finalPoolId)?.name == label));
    final List<String> sharedWith = <String>[
      for (final FlowPolicy other in group)
        if (other.id != policy.id) other.name,
      if (finalShares) '兜底',
    ];
    final (int conns, int up, int down) = hitsByOutbound[label] ?? (0, 0, 0);
    final bool shared = sharedWith.isNotEmpty;
    final List<String> unavailable =
        policy.enabled ? unavailableRuleSetsOf(profile, policy) : const [];
    final PolicyDiagnosisKind kind;
    if (!policy.enabled) {
      kind = PolicyDiagnosisKind.disabled;
    } else if (_compilesAway(policy, unavailable)) {
      kind = PolicyDiagnosisKind.rulesetUnavailable;
    } else if (label.isEmpty) {
      kind = PolicyDiagnosisKind.unverifiable;
    } else if (group.isNotEmpty &&
        group.every((FlowPolicy p) => !p.logHits) &&
        conns == 0 &&
        up + down == 0) {
      kind = PolicyDiagnosisKind.logHitsOff;
    } else if (conns > 0 || up + down > 0) {
      kind = shared ? PolicyDiagnosisKind.sharedHit : PolicyDiagnosisKind.hit;
    } else {
      kind = shared ? PolicyDiagnosisKind.sharedZero : PolicyDiagnosisKind.zero;
    }
    result.add(PolicyDiagnosis(
      policy: policy,
      kind: kind,
      outboundLabel: label,
      connections: conns,
      uplinkBytes: up,
      downlinkBytes: down,
      sharedWith: sharedWith,
      earlierPolicies: earlierById[policy.id] ?? 0,
      unavailableRuleSets: unavailable,
      blockQuic: profile.blockQuic,
    ));
  }
  return result;
}
