/// UI view-model types for the SkyLane pages.
///
/// Pages render these shapes; `lib/data/node_view.dart` adapts the
/// real core models into them. There is no mock dataset any more:
/// every value shown comes from the engine or the persisted store,
/// and missing data is labelled as such instead of invented.

/// One selectable egress node (a proxy endpoint, direct, or block).
class ExitNode {
  const ExitNode({
    required this.id,
    required this.name,
    required this.regionCode,
    required this.regionName,
    required this.city,
    required this.protocol,
    required this.latencyMs,
    required this.jitterMs,
    required this.lossPercent,
    required this.score,
    required this.loadPercent,
    required this.uptimePercent,
    required this.downloadMbps,
    required this.uploadMbps,
    required this.exitIp,
    required this.sourceName,
    this.tags = const <String>[],
    this.isInfo = false,
    this.isUnsupported = false,
    this.latencyLabel = '未测速',
  });

  final String id;
  final String name;

  /// ISO-style region code shown in the region badge, e.g. `HK`.
  final String regionCode;
  final String regionName;
  final String city;

  /// Wire protocol label, e.g. `Hysteria2`, `VLESS`, `DIRECT`.
  final String protocol;

  final int latencyMs;

  /// Display wording for the latest measurement: `123 ms` on
  /// success, 超时 / 未连通 on a recorded failure, 未测速 only when
  /// the node was never measured. [latencyMs] alone cannot tell a
  /// failure from never-measured (both are <= 0).
  final String latencyLabel;
  final int jitterMs;
  final double lossPercent;

  /// Composite health score, 0-100.
  final int score;

  final int loadPercent;
  final double uptimePercent;
  final double downloadMbps;
  final double uploadMbps;

  /// Observed egress IP (documentation range in mock data).
  final String exitIp;

  /// Subscription / source this node came from.
  final String sourceName;

  final List<String> tags;

  /// Subscription info pseudo-node （剩余流量/到期/官网…): shown
  /// marked 信息 in node lists, never selectable as an exit.
  final bool isInfo;

  /// xhttp transport the sing-box kernel cannot run: shown marked
  /// 不支持， never selectable / probed / pooled (export still ok).
  final bool isUnsupported;

  bool get isSelectableExit => !isInfo && !isUnsupported;

  bool get isProxy => protocol != 'DIRECT' && protocol != 'BLOCK';

  ExitNode copyWith({
    String? name,
    int? latencyMs,
    int? jitterMs,
    int? score,
    String? sourceName,
    String? latencyLabel,
  }) {
    return ExitNode(
      id: id,
      name: name ?? this.name,
      regionCode: regionCode,
      regionName: regionName,
      city: city,
      protocol: protocol,
      latencyMs: latencyMs ?? this.latencyMs,
      jitterMs: jitterMs ?? this.jitterMs,
      lossPercent: lossPercent,
      score: score ?? this.score,
      loadPercent: loadPercent,
      uptimePercent: uptimePercent,
      downloadMbps: downloadMbps,
      uploadMbps: uploadMbps,
      exitIp: exitIp,
      sourceName: sourceName ?? this.sourceName,
      tags: tags,
      isInfo: isInfo,
      isUnsupported: isUnsupported,
      latencyLabel: latencyLabel ?? this.latencyLabel,
    );
  }
}

/// One point of the traffic time series.
class TrafficSample {
  const TrafficSample({
    required this.label,
    required this.downloadMbps,
    required this.uploadMbps,
  });

  final String label;
  final double downloadMbps;
  final double uploadMbps;
}

/// A purpose-based egress group (AI, streaming, social, ...).
class ExitGroup {
  const ExitGroup({
    required this.id,
    required this.name,
    required this.purpose,
    required this.mode,
    required this.candidateIds,
    required this.selectedExitId,
    required this.ruleCount,
    required this.description,
    this.allCandidateIds = const <String>[],
    this.excludedIds = const <String>[],
    this.policiesEnabled,
    this.regionCode = '',
    this.chainIds = const <String>[],
    this.chainHopCount = 0,
  });

  final String id;
  final String name;
  final String purpose;

  /// Selector behaviour label: 自动最优 / 手动选择 / 故障转移.
  final String mode;

  final List<String> candidateIds;
  final String selectedExitId;
  final int ruleCount;
  final String description;

  /// Candidates before exclusions (for restore UI); falls back to
  /// [candidateIds] when empty.
  final List<String> allCandidateIds;
  final List<String> excludedIds;

  /// Whether policies bound to this pool are enabled; null when no
  /// policy references the group (nothing to toggle).
  final bool? policiesEnabled;

  /// Dominant region code for the flag badge ('' when mixed).
  final String regionCode;

  /// Ordered node-hop ids when this group is a proxy chain
  /// (pool hops carry no node id; see [chainHopCount]).
  final List<String> chainIds;

  /// Total proxy-chain hops (pool + node); 0 = ordinary group.
  final int chainHopCount;

  bool get isChain => chainHopCount > 0 || chainIds.isNotEmpty;

  ExitGroup copyWith({String? mode, String? selectedExitId}) {
    return ExitGroup(
      id: id,
      name: name,
      purpose: purpose,
      mode: mode ?? this.mode,
      candidateIds: candidateIds,
      selectedExitId: selectedExitId ?? this.selectedExitId,
      ruleCount: ruleCount,
      description: description,
      allCandidateIds: allCandidateIds,
      excludedIds: excludedIds,
      policiesEnabled: policiesEnabled,
      regionCode: regionCode,
      chainIds: chainIds,
      chainHopCount: chainHopCount,
    );
  }
}

/// A subscription source feeding nodes into the pool.
class SubscriptionSource {
  const SubscriptionSource({
    required this.id,
    required this.name,
    required this.host,
    required this.nodeCount,
    required this.usedGb,
    required this.totalGb,
    required this.updatedLabel,
    required this.healthy,
    required this.formatLabel,
    this.containsStrategy = false,
    this.enabled = true,
    this.expiresLabel = '',
    this.autoUpdateLabel = '每 6 小时',
    this.autoUpdateIntervalHours = 6,
  });

  final String id;
  final String name;
  final String host;
  final int nodeCount;
  final double usedGb;
  final double totalGb;
  final String updatedLabel;
  final bool healthy;

  /// Detected payload format, e.g. `Clash YAML`, `sing-box JSON`.
  final String formatLabel;

  /// Whether the payload also carries strategy groups / routing rules
  /// beyond nodes. When true, import/update asks the user whether to
  /// bring the strategy along or keep the local one.
  final bool containsStrategy;

  /// Disabled sources keep their nodes out of the pool.
  final bool enabled;

  /// Subscription expiry as reported by the provider header,
  /// e.g. `2027-01-15 到期`; empty when unknown.
  final String expiresLabel;

  /// Auto-update cadence label shown in the source menu.
  final String autoUpdateLabel;

  /// Auto-update interval in hours (<= 0 = off). The picker works
  /// in hours, never by parsing [autoUpdateLabel]: intervals the
  /// import sheet / provider can set （每 12 小时 / 每周 / 任意
  /// provider 值） have no fixed label in the picker, and mapping
  /// an unrecognised label to off silently disabled auto-update
  /// when the user opened the sheet and saved without changes.
  final int autoUpdateIntervalHours;

  SubscriptionSource copyWith({
    String? name,
    String? host,
    int? nodeCount,
    double? usedGb,
    double? totalGb,
    String? updatedLabel,
    bool? healthy,
    bool? enabled,
    String? expiresLabel,
    String? autoUpdateLabel,
    int? autoUpdateIntervalHours,
  }) {
    return SubscriptionSource(
      id: id,
      name: name ?? this.name,
      host: host ?? this.host,
      nodeCount: nodeCount ?? this.nodeCount,
      usedGb: usedGb ?? this.usedGb,
      totalGb: totalGb ?? this.totalGb,
      updatedLabel: updatedLabel ?? this.updatedLabel,
      healthy: healthy ?? this.healthy,
      formatLabel: formatLabel,
      containsStrategy: containsStrategy,
      enabled: enabled ?? this.enabled,
      expiresLabel: expiresLabel ?? this.expiresLabel,
      autoUpdateLabel: autoUpdateLabel ?? this.autoUpdateLabel,
      autoUpdateIntervalHours:
          autoUpdateIntervalHours ?? this.autoUpdateIntervalHours,
    );
  }

  double get usageFraction =>
      totalGb <= 0 ? 0 : (usedGb / totalGb).clamp(0.0, 1.0).toDouble();
}

/// One ordered step of the route chain (first match wins).
class RouteChainStep {
  const RouteChainStep({
    required this.id,
    required this.title,
    required this.detail,
    required this.action,
  });

  final String id;
  final String title;
  final String detail;

  /// Resulting action label, e.g. `走 AI 出口组`, `直连`, `拦截`.
  final String action;
}
