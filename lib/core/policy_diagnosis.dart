import '../app/engine_controller.dart' show OutboundHits;
import 'models.dart';

/// Per-policy hit diagnosis for 策略 → 命中分析.
///
/// Kernel connection events only carry the outbound tag, so a
/// policy is diagnosed through the outbound it compiles to
/// (pool name, `<policy>二跳` for chain policies, `direct`).
/// Policies sharing one outbound cannot be split — they are
/// reported as shared instead of guessing. Reject/DNS policies
/// produce no outbound in connection events, so their hits are
/// honestly marked unverifiable rather than zero.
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
  });

  final FlowPolicy policy;
  final PolicyDiagnosisKind kind;

  /// Outbound tag this policy compiles to ('' when unverifiable).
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

  int get totalBytes => uplinkBytes + downlinkBytes;
  bool get hasHits => connections > 0 || totalBytes > 0;
  bool get needsAttention =>
      kind == PolicyDiagnosisKind.zero ||
      kind == PolicyDiagnosisKind.sharedZero ||
      kind == PolicyDiagnosisKind.disabled ||
      kind == PolicyDiagnosisKind.logHitsOff;

  String get reason => switch (kind) {
        PolicyDiagnosisKind.hit => '本次会话已命中，出口可单独归因',
        PolicyDiagnosisKind.sharedHit =>
          '出口与${sharedWith.join('、')}共用，命中无法拆到单条策略',
        PolicyDiagnosisKind.zero => earlierPolicies > 0
            ? '本次无命中：可能分类条件未覆盖、被靠前 $earlierPolicies 条策略先命中，或还没产生这类流量'
            : '本次无命中：可能分类条件未覆盖，或还没产生这类流量',
        PolicyDiagnosisKind.sharedZero =>
          '共用出口本次无命中（与${sharedWith.join('、')}共用）：可能条件未覆盖或被靠前策略先命中',
        PolicyDiagnosisKind.disabled => hasHits
            ? '已停用，下方命中为停用前或旧配置流量'
            : '已停用，不参与匹配',
        PolicyDiagnosisKind.logHitsOff =>
          '已关闭「记录命中」，引擎未统计；开启后重新产生流量再看',
        PolicyDiagnosisKind.unverifiable =>
          '拦截/DNS 在连接事件里不回传出口，无法用命中统计验证；用匹配模拟确认',
      };
}

String _outboundLabelOf(RoutingProfile profile, FlowPolicy policy) {
  return switch (policy.action.type) {
    FlowActionType.route => policy.chainPoolId != null
        ? '${policy.name}二跳'
        : (profile.poolById(policy.poolId)?.name ?? ''),
    FlowActionType.direct => 'direct',
    FlowActionType.reject || FlowActionType.block || FlowActionType.dns => '',
  };
}

List<PolicyDiagnosis> diagnosePolicies(
  RoutingProfile profile,
  List<OutboundHits> hits,
) {
  final Map<String, (int, int, int)> hitsByOutbound =
      <String, (int, int, int)>{};
  for (final OutboundHits h in hits) {
    final (int c, int u, int d) = hitsByOutbound[h.outbound] ?? (0, 0, 0);
    hitsByOutbound[h.outbound] =
        (c + h.connections, u + h.uplinkBytes, d + h.downlinkBytes);
  }
  final Map<String, List<FlowPolicy>> byOutbound =
      <String, List<FlowPolicy>>{};
  for (final FlowPolicy policy in profile.policies) {
    final String label = _outboundLabelOf(profile, policy);
    if (label.isNotEmpty) {
      byOutbound.putIfAbsent(label, () => <FlowPolicy>[]).add(policy);
    }
  }

  final List<PolicyDiagnosis> result = <PolicyDiagnosis>[];
  int earlierEnabled = 0;
  for (final FlowPolicy policy in profile.policies) {
    final String label = _outboundLabelOf(profile, policy);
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
    final (int conns, int up, int down) =
        hitsByOutbound[label] ?? (0, 0, 0);
    final bool shared = sharedWith.isNotEmpty;
    final PolicyDiagnosisKind kind;
    if (!policy.enabled) {
      kind = PolicyDiagnosisKind.disabled;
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
      earlierPolicies: earlierEnabled,
    ));
    if (policy.enabled) earlierEnabled++;
  }
  return result;
}
