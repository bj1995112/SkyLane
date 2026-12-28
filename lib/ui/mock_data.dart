/// Structurally realistic mock data for the SkyLane UI layer.
///
/// Types are defined here, in the UI layer, on purpose: pages must not
/// depend on `lib/core/` while the engine is built in parallel. When the
/// engine lands, these shapes are the contract the real data should be
/// adapted into (or the pages re-pointed at core models with the same
/// fields). All values are invented; exit IPs use the RFC 5737
/// documentation range 203.0.113.0/24.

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

  bool get isProxy => protocol != 'DIRECT' && protocol != 'BLOCK';

  ExitNode copyWith({
    String? name,
    int? latencyMs,
    int? jitterMs,
    int? score,
    String? sourceName,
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

  /// Ordered hop node ids when this group is a proxy chain.
  final List<String> chainIds;

  bool get isChain => chainIds.isNotEmpty;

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
    );
  }

  double get usageFraction =>
      totalGb <= 0 ? 0 : (usedGb / totalGb).clamp(0.0, 1.0).toDouble();
}

/// One live connection row for the insights table.
class ConnectionRecord {
  const ConnectionRecord({
    required this.host,
    required this.appName,
    required this.ruleName,
    required this.exitName,
    required this.protocol,
    required this.uploadKb,
    required this.downloadKb,
    required this.durationSec,
  });

  final String host;
  final String appName;
  final String ruleName;
  final String exitName;
  final String protocol;
  final double uploadKb;
  final double downloadKb;
  final int durationSec;
}

/// A preset routing scheme in the strategy module.
class StrategyPreset {
  const StrategyPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.layerSummary,
    required this.updatedLabel,
    required this.recommended,
  });

  final String id;
  final String name;
  final String description;

  /// One-line summary of how the four layers are wired in this preset.
  final String layerSummary;
  final String updatedLabel;
  final bool recommended;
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

/// One row of the traffic ranking.
class TrafficRank {
  const TrafficRank({
    required this.name,
    required this.category,
    required this.gigabytes,
    required this.sharePercent,
  });

  final String name;
  final String category;
  final double gigabytes;
  final double sharePercent;
}

/// Share of total traffic carried by one exit.
class ExitShare {
  const ExitShare({required this.exitName, required this.sharePercent});

  final String exitName;
  final double sharePercent;
}

/// All mock datasets, grouped for the pages.
class MockData {
  const MockData._();

  static const List<ExitNode> exits = <ExitNode>[
    ExitNode(
      id: 'hk-01',
      name: '香港 01',
      regionCode: 'HK',
      regionName: '中国香港',
      city: 'Hong Kong',
      protocol: 'Hysteria2',
      latencyMs: 38,
      jitterMs: 3,
      lossPercent: 0.0,
      score: 96,
      loadPercent: 42,
      uptimePercent: 99.9,
      downloadMbps: 186.4,
      uploadMbps: 42.1,
      exitIp: '203.0.113.18',
      sourceName: '主力订阅',
      tags: <String>['低延迟', '流媒体'],
    ),
    ExitNode(
      id: 'jp-01',
      name: '东京 01',
      regionCode: 'JP',
      regionName: '日本',
      city: 'Tokyo',
      protocol: 'VLESS',
      latencyMs: 62,
      jitterMs: 5,
      lossPercent: 0.2,
      score: 93,
      loadPercent: 55,
      uptimePercent: 99.7,
      downloadMbps: 154.8,
      uploadMbps: 38.6,
      exitIp: '203.0.113.44',
      sourceName: '主力订阅',
      tags: <String>['AI 服务', '游戏'],
    ),
    ExitNode(
      id: 'sg-01',
      name: '新加坡 01',
      regionCode: 'SG',
      regionName: '新加坡',
      city: 'Singapore',
      protocol: 'TUIC',
      latencyMs: 71,
      jitterMs: 6,
      lossPercent: 0.4,
      score: 91,
      loadPercent: 48,
      uptimePercent: 99.8,
      downloadMbps: 142.2,
      uploadMbps: 35.9,
      exitIp: '203.0.113.71',
      sourceName: '主力订阅',
      tags: <String>['AI 服务'],
    ),
    ExitNode(
      id: 'tw-01',
      name: '台北 01',
      regionCode: 'TW',
      regionName: '中国台湾',
      city: 'Taipei',
      protocol: 'Trojan',
      latencyMs: 54,
      jitterMs: 7,
      lossPercent: 0.6,
      score: 89,
      loadPercent: 61,
      uptimePercent: 99.5,
      downloadMbps: 121.5,
      uploadMbps: 29.4,
      exitIp: '203.0.113.96',
      sourceName: '备用订阅',
      tags: <String>['流媒体'],
    ),
    ExitNode(
      id: 'kr-01',
      name: '首尔 01',
      regionCode: 'KR',
      regionName: '韩国',
      city: 'Seoul',
      protocol: 'VLESS',
      latencyMs: 83,
      jitterMs: 8,
      lossPercent: 0.8,
      score: 86,
      loadPercent: 39,
      uptimePercent: 99.4,
      downloadMbps: 108.9,
      uploadMbps: 26.7,
      exitIp: '203.0.113.112',
      sourceName: '备用订阅',
      tags: <String>['游戏'],
    ),
    ExitNode(
      id: 'us-01',
      name: '洛杉矶 01',
      regionCode: 'US',
      regionName: '美国',
      city: 'Los Angeles',
      protocol: 'Hysteria2',
      latencyMs: 148,
      jitterMs: 11,
      lossPercent: 0.5,
      score: 84,
      loadPercent: 67,
      uptimePercent: 99.6,
      downloadMbps: 132.7,
      uploadMbps: 31.2,
      exitIp: '203.0.113.130',
      sourceName: '主力订阅',
      tags: <String>['AI 服务', '流媒体'],
    ),
    ExitNode(
      id: 'us-02',
      name: '圣何塞 01',
      regionCode: 'US',
      regionName: '美国',
      city: 'San Jose',
      protocol: 'Shadowsocks',
      latencyMs: 162,
      jitterMs: 14,
      lossPercent: 1.1,
      score: 79,
      loadPercent: 73,
      uptimePercent: 99.1,
      downloadMbps: 96.3,
      uploadMbps: 22.8,
      exitIp: '203.0.113.151',
      sourceName: '备用订阅',
      tags: <String>['开发'],
    ),
    ExitNode(
      id: 'de-01',
      name: '法兰克福 01',
      regionCode: 'DE',
      regionName: '德国',
      city: 'Frankfurt',
      protocol: 'VLESS',
      latencyMs: 196,
      jitterMs: 16,
      lossPercent: 0.9,
      score: 76,
      loadPercent: 34,
      uptimePercent: 99.3,
      downloadMbps: 88.5,
      uploadMbps: 20.4,
      exitIp: '203.0.113.177',
      sourceName: '备用订阅',
      tags: <String>['开发'],
    ),
    ExitNode(
      id: 'gb-01',
      name: '伦敦 01',
      regionCode: 'GB',
      regionName: '英国',
      city: 'London',
      protocol: 'Trojan',
      latencyMs: 214,
      jitterMs: 19,
      lossPercent: 1.6,
      score: 71,
      loadPercent: 58,
      uptimePercent: 98.9,
      downloadMbps: 74.1,
      uploadMbps: 17.9,
      exitIp: '203.0.113.203',
      sourceName: '备用订阅',
      tags: <String>['流媒体'],
    ),
    ExitNode(
      id: 'hk-01-dup',
      name: '香港 01',
      regionCode: 'HK',
      regionName: '中国香港',
      city: 'Hong Kong',
      protocol: 'Hysteria2',
      latencyMs: 41,
      jitterMs: 4,
      lossPercent: 0.1,
      score: 94,
      loadPercent: 45,
      uptimePercent: 99.8,
      downloadMbps: 178.0,
      uploadMbps: 40.5,
      exitIp: '203.0.113.18',
      sourceName: '备用订阅',
      tags: <String>['疑似重复'],
    ),
    ExitNode(
      id: 'direct',
      name: '本地直连',
      regionCode: 'CN',
      regionName: '本地网络',
      city: 'Local',
      protocol: 'DIRECT',
      latencyMs: 9,
      jitterMs: 1,
      lossPercent: 0.0,
      score: 90,
      loadPercent: 12,
      uptimePercent: 100,
      downloadMbps: 240.0,
      uploadMbps: 60.0,
      exitIp: '203.0.113.2',
      sourceName: '内置',
      tags: <String>['国内服务'],
    ),
    ExitNode(
      id: 'block',
      name: '拦截',
      regionCode: '--',
      regionName: '无出口',
      city: '-',
      protocol: 'BLOCK',
      latencyMs: 0,
      jitterMs: 0,
      lossPercent: 0,
      score: 100,
      loadPercent: 0,
      uptimePercent: 100,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '-',
      sourceName: '内置',
      tags: <String>['广告拦截'],
    ),
  ];

  static ExitNode exitById(String id) {
    return exits.firstWhere(
      (ExitNode node) => node.id == id,
      orElse: () => exits.first,
    );
  }

  /// Proxy exits sorted by health score, best first (dashboard table).
  static List<ExitNode> get proxyExitsByScore {
    final List<ExitNode> list =
        exits.where((ExitNode node) => node.isProxy).toList();
    list.sort((ExitNode a, ExitNode b) => b.score.compareTo(a.score));
    return list;
  }

  /// 24 samples of recent throughput (Mbps), oldest first.
  static const List<TrafficSample> traffic = <TrafficSample>[
    TrafficSample(label: '-23m', downloadMbps: 12.4, uploadMbps: 3.1),
    TrafficSample(label: '-22m', downloadMbps: 18.9, uploadMbps: 4.2),
    TrafficSample(label: '-21m', downloadMbps: 15.2, uploadMbps: 3.8),
    TrafficSample(label: '-20m', downloadMbps: 26.7, uploadMbps: 5.6),
    TrafficSample(label: '-19m', downloadMbps: 34.1, uploadMbps: 6.9),
    TrafficSample(label: '-18m', downloadMbps: 29.8, uploadMbps: 6.1),
    TrafficSample(label: '-17m', downloadMbps: 41.5, uploadMbps: 8.4),
    TrafficSample(label: '-16m', downloadMbps: 52.3, uploadMbps: 9.7),
    TrafficSample(label: '-15m', downloadMbps: 47.6, uploadMbps: 8.9),
    TrafficSample(label: '-14m', downloadMbps: 63.2, uploadMbps: 11.3),
    TrafficSample(label: '-13m', downloadMbps: 58.4, uploadMbps: 10.6),
    TrafficSample(label: '-12m', downloadMbps: 44.9, uploadMbps: 9.2),
    TrafficSample(label: '-11m', downloadMbps: 71.8, uploadMbps: 12.8),
    TrafficSample(label: '-10m', downloadMbps: 86.5, uploadMbps: 14.1),
    TrafficSample(label: '-9m', downloadMbps: 79.2, uploadMbps: 13.4),
    TrafficSample(label: '-8m', downloadMbps: 92.6, uploadMbps: 15.9),
    TrafficSample(label: '-7m', downloadMbps: 84.3, uploadMbps: 14.7),
    TrafficSample(label: '-6m', downloadMbps: 67.1, uploadMbps: 11.9),
    TrafficSample(label: '-5m', downloadMbps: 74.8, uploadMbps: 12.6),
    TrafficSample(label: '-4m', downloadMbps: 98.4, uploadMbps: 16.8),
    TrafficSample(label: '-3m', downloadMbps: 110.2, uploadMbps: 18.3),
    TrafficSample(label: '-2m', downloadMbps: 103.7, uploadMbps: 17.5),
    TrafficSample(label: '-1m', downloadMbps: 118.9, uploadMbps: 19.6),
    TrafficSample(label: 'now', downloadMbps: 126.4, uploadMbps: 21.2),
  ];

  static const List<ExitGroup> groups = <ExitGroup>[
    ExitGroup(
      id: 'ai',
      name: 'AI 服务',
      purpose: '大模型与 AI 工具',
      mode: '自动最优',
      candidateIds: <String>['jp-01', 'sg-01', 'us-01', 'hk-01'],
      selectedExitId: 'jp-01',
      ruleCount: 128,
      description: '命中 AI 域名集的流量走评分最高的可用出口。',
    ),
    ExitGroup(
      id: 'streaming',
      name: '流媒体',
      purpose: '视频与音乐解锁',
      mode: '手动选择',
      candidateIds: <String>['hk-01', 'tw-01', 'us-01', 'gb-01'],
      selectedExitId: 'hk-01',
      ruleCount: 342,
      description: '按地区解锁需求手动指定出口地区。',
    ),
    ExitGroup(
      id: 'social',
      name: '社交',
      purpose: '社交与即时通讯',
      mode: '自动最优',
      candidateIds: <String>['hk-01', 'jp-01', 'sg-01', 'kr-01'],
      selectedExitId: 'hk-01',
      ruleCount: 96,
      description: '优先低延迟出口，保证消息与图片加载速度。',
    ),
    ExitGroup(
      id: 'dev',
      name: '开发',
      purpose: '代码托管与包仓库',
      mode: '故障转移',
      candidateIds: <String>['us-02', 'de-01', 'jp-01'],
      selectedExitId: 'us-02',
      ruleCount: 214,
      description: '主出口不可用时按顺序切换到下一个。',
    ),
    ExitGroup(
      id: 'gaming',
      name: '游戏',
      purpose: '游戏平台与联机',
      mode: '自动最优',
      candidateIds: <String>['kr-01', 'jp-01', 'hk-01'],
      selectedExitId: 'kr-01',
      ruleCount: 57,
      description: '以抖动和丢包为主要评分维度。',
    ),
    ExitGroup(
      id: 'domestic',
      name: '国内直连',
      purpose: '国内站点与应用',
      mode: '手动选择',
      candidateIds: <String>['direct'],
      selectedExitId: 'direct',
      ruleCount: 1820,
      description: '国内域名与 IP 段不经过代理出口。',
    ),
    ExitGroup(
      id: 'ads',
      name: '广告拦截',
      purpose: '广告与追踪域名',
      mode: '手动选择',
      candidateIds: <String>['block', 'direct'],
      selectedExitId: 'block',
      ruleCount: 9650,
      description: '命中的请求直接拦截，不建立连接。',
    ),
  ];

  static const List<SubscriptionSource> subscriptions = <SubscriptionSource>[
    SubscriptionSource(
      id: 'sub-main',
      name: '主力订阅',
      host: 'sub.example.net',
      nodeCount: 42,
      usedGb: 186.4,
      totalGb: 500,
      updatedLabel: '12 分钟前',
      healthy: true,
      formatLabel: 'Clash YAML',
      containsStrategy: true,
      expiresLabel: '2027-02-01 到期',
    ),
    SubscriptionSource(
      id: 'sub-backup',
      name: '备用订阅',
      host: 'backup.example.org',
      nodeCount: 28,
      usedGb: 64.2,
      totalGb: 200,
      updatedLabel: '3 小时前',
      healthy: true,
      formatLabel: 'sing-box JSON',
      containsStrategy: true,
      expiresLabel: '2027-05-20 到期',
      autoUpdateLabel: '每天',
    ),
    SubscriptionSource(
      id: 'sub-manual',
      name: '手动导入',
      host: '本地链接',
      nodeCount: 5,
      usedGb: 0,
      totalGb: 0,
      updatedLabel: '昨天',
      healthy: false,
      formatLabel: '分享链接',
    ),
  ];

  static const List<ConnectionRecord> connections = <ConnectionRecord>[
    ConnectionRecord(
      host: 'api.openai.com',
      appName: '浏览器',
      ruleName: 'AI 服务',
      exitName: '东京 01',
      protocol: 'TCP',
      uploadKb: 182.4,
      downloadKb: 964.8,
      durationSec: 342,
    ),
    ConnectionRecord(
      host: 'www.youtube.com',
      appName: 'YouTube',
      ruleName: '流媒体',
      exitName: '香港 01',
      protocol: 'UDP',
      uploadKb: 96.2,
      downloadKb: 18432.0,
      durationSec: 918,
    ),
    ConnectionRecord(
      host: 'github.com',
      appName: '终端',
      ruleName: '开发',
      exitName: '圣何塞 01',
      protocol: 'TCP',
      uploadKb: 412.6,
      downloadKb: 3276.8,
      durationSec: 126,
    ),
    ConnectionRecord(
      host: 'api.telegram.org',
      appName: 'Telegram',
      ruleName: '社交',
      exitName: '香港 01',
      protocol: 'TCP',
      uploadKb: 58.9,
      downloadKb: 731.4,
      durationSec: 2405,
    ),
    ConnectionRecord(
      host: 'www.bilibili.com',
      appName: '哔哩哔哩',
      ruleName: '国内直连',
      exitName: '本地直连',
      protocol: 'TCP',
      uploadKb: 124.3,
      downloadKb: 9216.0,
      durationSec: 654,
    ),
    ConnectionRecord(
      host: 'registry.npmjs.org',
      appName: '终端',
      ruleName: '开发',
      exitName: '圣何塞 01',
      protocol: 'TCP',
      uploadKb: 88.1,
      downloadKb: 5120.5,
      durationSec: 89,
    ),
    ConnectionRecord(
      host: 'claude.ai',
      appName: '浏览器',
      ruleName: 'AI 服务',
      exitName: '东京 01',
      protocol: 'TCP',
      uploadKb: 236.7,
      downloadKb: 1204.2,
      durationSec: 517,
    ),
    ConnectionRecord(
      host: 'open.spotify.com',
      appName: 'Spotify',
      ruleName: '流媒体',
      exitName: '香港 01',
      protocol: 'TCP',
      uploadKb: 42.5,
      downloadKb: 2867.3,
      durationSec: 1432,
    ),
    ConnectionRecord(
      host: 'gateway.discord.gg',
      appName: 'Discord',
      ruleName: '社交',
      exitName: '香港 01',
      protocol: 'UDP',
      uploadKb: 318.4,
      downloadKb: 402.9,
      durationSec: 1876,
    ),
    ConnectionRecord(
      host: 'update.googleapis.com',
      appName: '系统服务',
      ruleName: '默认出口',
      exitName: '新加坡 01',
      protocol: 'TCP',
      uploadKb: 64.8,
      downloadKb: 8192.6,
      durationSec: 203,
    ),
  ];

  static const List<StrategyPreset> presets = <StrategyPreset>[
    StrategyPreset(
      id: 'preset-balanced',
      name: '均衡分流',
      description: '国内直连、海外按用途分组、广告拦截，适合日常使用。',
      layerSummary: '分类 7 组 · 行为 4 种 · 策略自动 · 出口池 11 节点',
      updatedLabel: '内置 · 随版本更新',
      recommended: true,
    ),
    StrategyPreset(
      id: 'preset-global',
      name: '全局代理',
      description: '除局域网外全部流量走默认出口，排查问题时使用。',
      layerSummary: '分类 1 组 · 行为代理 · 策略手动 · 出口池 11 节点',
      updatedLabel: '内置',
      recommended: false,
    ),
    StrategyPreset(
      id: 'preset-ai-dev',
      name: 'AI 与开发优先',
      description: 'AI 与开发流量固定优质出口，其余均衡分流。',
      layerSummary: '分类 7 组 · 行为 4 种 · 策略故障转移 · 出口池 11 节点',
      updatedLabel: '内置',
      recommended: false,
    ),
    StrategyPreset(
      id: 'preset-minimal',
      name: '极简直连',
      description: '仅拦截广告，其余全部直连。',
      layerSummary: '分类 2 组 · 行为直连/拦截 · 策略手动 · 出口池 2 节点',
      updatedLabel: '内置',
      recommended: false,
    ),
  ];

  static const List<RouteChainStep> routeChain = <RouteChainStep>[
    RouteChainStep(
      id: 'chain-lan',
      title: '局域网与本机',
      detail: '私有地址段与回环流量',
      action: '直连',
    ),
    RouteChainStep(
      id: 'chain-ads',
      title: '广告与追踪',
      detail: '广告规则集命中',
      action: '拦截',
    ),
    RouteChainStep(
      id: 'chain-ai',
      title: 'AI 服务',
      detail: 'AI 域名集命中',
      action: '走 AI 出口组',
    ),
    RouteChainStep(
      id: 'chain-streaming',
      title: '流媒体',
      detail: '流媒体域名集命中',
      action: '走流媒体出口组',
    ),
    RouteChainStep(
      id: 'chain-domestic',
      title: '国内站点',
      detail: '国内域名 / IP 段命中',
      action: '直连',
    ),
    RouteChainStep(
      id: 'chain-final',
      title: '其余流量',
      detail: '未命中以上规则的兜底项',
      action: '走默认出口组',
    ),
  ];

  static const List<TrafficRank> trafficRanking = <TrafficRank>[
    TrafficRank(
      name: 'www.youtube.com',
      category: '流媒体',
      gigabytes: 8.42,
      sharePercent: 31.6,
    ),
    TrafficRank(
      name: 'www.bilibili.com',
      category: '国内直连',
      gigabytes: 5.18,
      sharePercent: 19.4,
    ),
    TrafficRank(
      name: 'update.googleapis.com',
      category: '默认出口',
      gigabytes: 3.64,
      sharePercent: 13.7,
    ),
    TrafficRank(
      name: 'github.com',
      category: '开发',
      gigabytes: 2.91,
      sharePercent: 10.9,
    ),
    TrafficRank(
      name: 'open.spotify.com',
      category: '流媒体',
      gigabytes: 1.87,
      sharePercent: 7.0,
    ),
    TrafficRank(
      name: 'api.openai.com',
      category: 'AI 服务',
      gigabytes: 1.24,
      sharePercent: 4.7,
    ),
  ];

  static const List<ExitShare> exitShares = <ExitShare>[
    ExitShare(exitName: '香港 01', sharePercent: 38.5),
    ExitShare(exitName: '本地直连', sharePercent: 24.2),
    ExitShare(exitName: '东京 01', sharePercent: 16.8),
    ExitShare(exitName: '圣何塞 01', sharePercent: 11.3),
    ExitShare(exitName: '新加坡 01', sharePercent: 6.1),
    ExitShare(exitName: '其他', sharePercent: 3.1),
  ];
}
