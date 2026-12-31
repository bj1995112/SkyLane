/// 出口风险检测（多源投票 + 自算纯净度参考分）。
///
/// 来源定版（预置勾选架构，见 [kExitRiskSourcePresets]）：
/// - 默认三家无 key 投票：ipquery.io + iplocate.io +
///   proxycheck.io（无 key 档），设置里预置勾选。第一波同时
///   发出、等齐再合并，不抢跑先到先得；每项信号三态
///   （检出 / 未检出 / 暂时没查到）并带命中比例（如 2/3）。
/// - ipapi.is 免费 key 可选填：勾选并填 key 后作为第四家
///   加入补字段（VPN 服务商/滥用分/主机名等更全）。key 由
///   exit_risk_keys.dart 经 Android Keystore 加密保存，不进
///   设置 JSON、不进备份、不写日志，走 Authorization 头
///   （不进 URL），请求全程 HTTPS 且经所选出口池发出。
/// - 其他可选源本包不接；预置表留扩展位，后续加源只需在
///   预置表登记 + 写解析器，设置勾选与投票自动跟随。
///
/// 诚实口径（与 exit_detail_risk.dart 同一原则）：
/// - 只查官方 JSON API，不抓网页、不用明文 HTTP。
/// - 「未检出」只表示这几家没查到，绝不生成「干净 / 住宅 /
///   安全」结论；等级只说风险高低（风险较低 … 高风险）。
/// - 纯净度是本应用按公开扣分表自算的参考分（扣分明细逐项
///   展示），不是任何一家的官方分；证据不足（给分门槛未过）
///   时不给分，只展示已查到的信号。
/// - 多源分歧明示来源：每项信号列出哪家检出、哪家未检出；
///   主机名 / 运营商 / 类型等文本字段各家不一致时逐家列出，
///   不悄悄挑一个。
/// - 查询只在用户手动点检测时发生，经所选池的探针凭据发出
///   （调用方绑定 [RiskHttpGet]），不在后台自动跑、不自动重试。
///
/// 缓存与冷却：全源答齐的结果按 IP+源集合缓存 3 天
/// （落盘）；部分源失败但已给分的结果只缓存 6 小时，避免把
/// 残缺结果锁 3 天；未给分不缓存。失败的源进入冷却（普通
/// 失败 15 分钟；429 按日配额源 6 小时 / ipquery 20 分钟，
/// 服务端 Retry-After 在上限内优先），冷却期内不重查、不重试，
/// 界面明示冷却中。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'network_info.dart';

/// 预置数据源登记表（勾选架构）：设置页按此表渲染勾选行，
/// 解析器按 id 找规格。新增可选源时在此登记并补解析器即可，
/// 投票/扣分/展示自动跟随；本包只接下面四家。
class ExitRiskSourcePreset {
  const ExitRiskSourcePreset({
    required this.id,
    required this.label,
    required this.description,
    this.defaultEnabled = false,
    this.requiresKey = false,
    this.signupUrl,
    this.freeQuotaNote,
  });

  final String id;
  final String label;

  /// 大白话说明这家能补什么字段。
  final String description;
  final bool defaultEnabled;
  final bool requiresKey;

  /// 免费 key 注册页（设置备注 + 可复制）。
  final String? signupUrl;
  final String? freeQuotaNote;
}

const List<ExitRiskSourcePreset> kExitRiskSourcePresets =
    <ExitRiskSourcePreset>[
  ExitRiskSourcePreset(
    id: 'ipquery',
    label: 'ipquery.io',
    description: '无 key · VPN/代理/Tor/机房/移动 + 风险分',
    defaultEnabled: true,
  ),
  ExitRiskSourcePreset(
    id: 'iplocate',
    label: 'iplocate.io',
    description: '无 key · VPN/代理/Tor/托管/中继/滥用标记',
    defaultEnabled: true,
  ),
  ExitRiskSourcePreset(
    id: 'proxycheck',
    label: 'proxycheck.io',
    description: '无 key（100 次/天）· 类型/VPN 服务商/主机名 + 风险分',
    defaultEnabled: true,
  ),
  ExitRiskSourcePreset(
    id: 'ipapi',
    label: 'ipapi.is',
    description: '免费 key 可选填 · 补 VPN 服务商/滥用分/主机名/爬虫等全字段',
    requiresKey: true,
    signupUrl: 'https://ipapi.is/app/signup',
    freeQuotaNote: '免费账号 1000 次/天，含全部检测字段',
  ),
];

/// 默认勾选的源 id（无 key 三家）。
List<String> get kExitRiskDefaultSourceIds => <String>[
      for (final ExitRiskSourcePreset p in kExitRiskSourcePresets)
        if (p.defaultEnabled) p.id,
    ];

/// 把持久化的勾选名单收敛到预置表内（去重、保预置顺序）；
/// 空/全无效时回默认三家，避免无源可查。
List<String> sanitizeExitRiskSourceIds(Iterable<String>? ids) {
  final Set<String> wanted = ids?.toSet() ?? const <String>{};
  final List<String> out = <String>[
    for (final ExitRiskSourcePreset p in kExitRiskSourcePresets)
      if (wanted.contains(p.id)) p.id,
  ];
  return out.isEmpty ? kExitRiskDefaultSourceIds : out;
}

/// 统一信号字段。所有源都映射到这一套，展示分区固定：
/// 匿名与代理（tor/vpn/proxy/relay）、网络类型
/// （datacenter/mobile）、滥用与声誉（abuser/crawler）。
enum ExitRiskSignal {
  tor,
  vpn,
  proxy,
  relay,
  datacenter,
  mobile,
  abuser,
  crawler,
}

/// 信号三态：检出 / 未检出（有源回答且无人检出）/ 暂时没查到
/// （没有任何源回答这一项）。
enum ExitRiskTriState { hit, notDetected, unknown }

/// 带请求头的 GET（ipapi.is 的 key 走 Authorization 头）。
/// 生产由 network_info 的 proxiedRiskHttpGet 绑定所选池；
/// 测试注入假实现。实现方不得记录 URL（proxycheck 的 key
/// 在 query 里）与请求头。
typedef RiskHttpGet = Future<NetworkHttpResult> Function(
  String url, {
  Duration timeout,
  Map<String, String>? headers,
});

/// 把普通 [NetworkHttpGet]（无头）适配成 [RiskHttpGet]；
/// 带头的请求会被丢弃头——只用于不需要 key 的 A 模式与测试。
RiskHttpGet riskHttpGetFrom(NetworkHttpGet get) => (String url,
        {Duration timeout = const Duration(seconds: 8),
        Map<String, String>? headers}) =>
    get(url, timeout: timeout);

/// 一家数据源对一个 IP 的完整回答（统一字段模型）。
/// 字段为 null = 这家没返回该字段（展示为暂时没查到），
/// 信号为 false = 这家明确未检出，绝不互相冒充。
class ExitRiskSourceAnswer {
  const ExitRiskSourceAnswer({
    required this.sourceId,
    required this.sourceLabel,
    this.errorKind,
    this.statusCode,
    this.signals = const <ExitRiskSignal, bool?>{},
    this.typeLabel,
    this.vpnService,
    this.operatorName,
    this.hostname,
    this.asnLabel,
    this.countryLabel,
    this.providerScore,
    this.providerScoreLabel,
    this.abuserScore,
    this.abuserScoreLabel,
    this.confidenceLabel,
  });

  /// ipquery / iplocate / proxycheck / ipapi
  final String sourceId;
  final String sourceLabel;

  /// timeout / network / tls / parse / cooldown / http / auth；
  /// null = 查到了。
  final String? errorKind;
  final int? statusCode;

  /// 统一信号；缺键或 null = 这家没回答这一项。
  final Map<ExitRiskSignal, bool?> signals;

  /// 这家给的类型标签原文（如 proxycheck 的 VPN / Hosting、
  /// ipapi 的 company.type），原样展示并标注来源。
  final String? typeLabel;

  /// VPN 服务商名（ipapi.is / proxycheck operator 等）。
  final String? vpnService;

  /// 运营商 / 组织名。
  final String? operatorName;

  /// 主机名（PTR / hostname 字段）。
  final String? hostname;

  /// ASN 标签（如 AS15169）。
  final String? asnLabel;

  /// 国家 / 地区标签（这家定位的国家）。
  final String? countryLabel;

  /// 这家自己的风险分（ipquery risk_score / proxycheck risk，
  /// 0-100，越高越险）。非概率，原样展示。
  final num? providerScore;
  final String? providerScoreLabel;

  /// ipapi.is 的 abuser_score 数值部分（原文另存标签）。
  final double? abuserScore;
  final String? abuserScoreLabel;

  /// 这家自带的置信度原文（若有）；没有则由投票置信度补位。
  final String? confidenceLabel;

  bool get ok => errorKind == null;

  int get answeredSignals =>
      signals.values.where((bool? v) => v != null).length;

  Map<String, Object?> toJson() => <String, Object?>{
        'sourceId': sourceId,
        'sourceLabel': sourceLabel,
        'errorKind': errorKind,
        'statusCode': statusCode,
        'signals': <String, Object?>{
          for (final MapEntry<ExitRiskSignal, bool?> e in signals.entries)
            e.key.name: e.value,
        },
        'typeLabel': typeLabel,
        'vpnService': vpnService,
        'operatorName': operatorName,
        'hostname': hostname,
        'asnLabel': asnLabel,
        'countryLabel': countryLabel,
        'providerScore': providerScore,
        'providerScoreLabel': providerScoreLabel,
        'abuserScore': abuserScore,
        'abuserScoreLabel': abuserScoreLabel,
        'confidenceLabel': confidenceLabel,
      };

  static ExitRiskSourceAnswer? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final String? id = raw['sourceId']?.toString();
    if (id == null || id.isEmpty) return null;
    final Map<ExitRiskSignal, bool?> signals = <ExitRiskSignal, bool?>{};
    final Object? rawSignals = raw['signals'];
    if (rawSignals is Map) {
      for (final ExitRiskSignal s in ExitRiskSignal.values) {
        final Object? v = rawSignals[s.name];
        if (v is bool) signals[s] = v;
      }
    }
    String? str(String key) {
      final String? v = raw[key]?.toString().trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    return ExitRiskSourceAnswer(
      sourceId: id,
      sourceLabel: str('sourceLabel') ?? id,
      errorKind: str('errorKind'),
      statusCode: (raw['statusCode'] as num?)?.toInt(),
      signals: signals,
      typeLabel: str('typeLabel'),
      vpnService: str('vpnService'),
      operatorName: str('operatorName'),
      hostname: str('hostname'),
      asnLabel: str('asnLabel'),
      countryLabel: str('countryLabel'),
      providerScore: raw['providerScore'] as num?,
      providerScoreLabel: str('providerScoreLabel'),
      abuserScore: (raw['abuserScore'] as num?)?.toDouble(),
      abuserScoreLabel: str('abuserScoreLabel'),
      confidenceLabel: str('confidenceLabel'),
    );
  }
}

/// 一项信号的多源投票结果。
class ExitRiskVote {
  const ExitRiskVote({
    required this.signal,
    required this.hits,
    required this.answered,
    required this.hitSources,
    required this.missSources,
  });

  final ExitRiskSignal signal;

  /// 检出的源数 / 回答了这一项的源数。
  final int hits;
  final int answered;
  final List<String> hitSources;
  final List<String> missSources;

  ExitRiskTriState get state => answered == 0
      ? ExitRiskTriState.unknown
      : hits > 0
          ? ExitRiskTriState.hit
          : ExitRiskTriState.notDetected;

  /// 命中比例 0..1；无人回答为 null。
  double? get ratio => answered == 0 ? null : hits / answered;

  /// 投票置信度：回答源越多、意见越一致越高。
  /// 高 = ≥2 源且全票一致；中 = ≥2 源但有分歧，或单源检出；
  /// 低 = 只有 1 源未检出；无 = 没人回答。
  String get confidence {
    if (answered == 0) return '无数据';
    if (answered >= 2 && (hits == 0 || hits == answered)) return '高';
    if (answered >= 2 || hits > 0) return '中';
    return '低';
  }

  /// 是否存在分歧（有人检出有人未检出）。
  bool get disagrees => hits > 0 && hits < answered;
}

/// 一条扣分明细（points 为负数或 0）。
class ExitRiskDeduction {
  const ExitRiskDeduction({
    required this.label,
    required this.points,
    required this.detail,
  });

  final String label;
  final int points;
  final String detail;

  Map<String, Object?> toJson() => <String, Object?>{
        'label': label,
        'points': points,
        'detail': detail,
      };

  static ExitRiskDeduction? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final String? label = raw['label']?.toString();
    if (label == null || label.isEmpty) return null;
    return ExitRiskDeduction(
      label: label,
      points: (raw['points'] as num?)?.toInt() ?? 0,
      detail: raw['detail']?.toString() ?? '',
    );
  }
}

/// 一次检测的完整报告。
class ExitRiskReport {
  const ExitRiskReport({
    required this.ip,
    required this.sources,
    required this.votes,
    required this.deductions,
    required this.fetchedAt,
    this.score,
    this.scoreBlockedReason,
    this.fromCache = false,
    this.configuredSourceIds = const <String>[],
  });

  final String ip;
  final List<ExitRiskSourceAnswer> sources;
  final Map<ExitRiskSignal, ExitRiskVote> votes;
  final List<ExitRiskDeduction> deductions;
  final DateTime fetchedAt;

  /// 自算纯净度参考分 0..100；null = 证据不足不给分
  /// （原因见 [scoreBlockedReason]）。
  final int? score;
  final String? scoreBlockedReason;
  final bool fromCache;

  /// 本轮勾选了的源（默认无 key 三家，ipapi 勾选后加入）。
  final List<String> configuredSourceIds;

  int get answeredSources =>
      sources.where((ExitRiskSourceAnswer s) => s.ok).length;

  bool get allAnswered =>
      configuredSourceIds.isNotEmpty &&
      answeredSources >= configuredSourceIds.length;

  /// 等级（只说风险高低，不说干净）。无分时 null。
  String? get grade {
    final int? s = score;
    if (s == null) return null;
    if (s >= 85) return '风险较低';
    if (s >= 70) return '轻度风险';
    if (s >= 50) return '中度风险';
    if (s >= 30) return '较高风险';
    return '高风险';
  }

  /// 统一类型标签：由投票信号推导，只描述检出项；
  /// 什么都没检出时说「未检出匿名/机房标记」，不冒充住宅/干净。
  String get derivedTypeLabel {
    bool hit(ExitRiskSignal s) => votes[s]?.state == ExitRiskTriState.hit;
    final List<String> parts = <String>[
      if (hit(ExitRiskSignal.tor)) 'Tor 出口',
      if (hit(ExitRiskSignal.vpn)) 'VPN',
      if (hit(ExitRiskSignal.proxy)) '代理',
      if (hit(ExitRiskSignal.relay)) '隐私中继',
      if (hit(ExitRiskSignal.datacenter)) '机房/托管',
      if (hit(ExitRiskSignal.mobile)) '移动网络',
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    final bool anyAnswered = votes.values
        .any((ExitRiskVote v) => v.state != ExitRiskTriState.unknown);
    return anyAnswered ? '未检出匿名/机房标记' : '暂时没查到';
  }

  /// 某文本字段各家的取值（去重保序，带来源），分歧时全列。
  List<({String source, String value})> fieldValues(
    String? Function(ExitRiskSourceAnswer) pick,
  ) {
    final List<({String source, String value})> out =
        <({String source, String value})>[];
    final Set<String> seen = <String>{};
    for (final ExitRiskSourceAnswer s in sources) {
      final String? v = pick(s)?.trim();
      if (v == null || v.isEmpty) continue;
      if (seen.add('${s.sourceId}|$v')) {
        out.add((source: s.sourceLabel, value: v));
      }
    }
    return out;
  }

  ExitRiskReport copyWith({bool? fromCache}) => ExitRiskReport(
        ip: ip,
        sources: sources,
        votes: votes,
        deductions: deductions,
        fetchedAt: fetchedAt,
        score: score,
        scoreBlockedReason: scoreBlockedReason,
        fromCache: fromCache ?? this.fromCache,
        configuredSourceIds: configuredSourceIds,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'ip': ip,
        'sources': sources.map((ExitRiskSourceAnswer s) => s.toJson()).toList(),
        'deductions':
            deductions.map((ExitRiskDeduction d) => d.toJson()).toList(),
        'fetchedAt': fetchedAt.toIso8601String(),
        'score': score,
        'scoreBlockedReason': scoreBlockedReason,
        'configuredSourceIds': configuredSourceIds,
      };

  static ExitRiskReport? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final String? ip = raw['ip']?.toString();
    final DateTime? at = DateTime.tryParse(raw['fetchedAt']?.toString() ?? '');
    if (ip == null || ip.isEmpty || at == null) return null;
    final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
      if (raw['sources'] is List)
        for (final Object? s in raw['sources'] as List)
          if (ExitRiskSourceAnswer.fromJson(s) case final a?) a,
    ];
    final List<ExitRiskDeduction> deductions = <ExitRiskDeduction>[
      if (raw['deductions'] is List)
        for (final Object? d in raw['deductions'] as List)
          if (ExitRiskDeduction.fromJson(d) case final v?) v,
    ];
    return ExitRiskReport(
      ip: ip,
      sources: sources,
      votes: voteSignals(sources),
      deductions: deductions,
      fetchedAt: at,
      score: (raw['score'] as num?)?.toInt(),
      scoreBlockedReason: raw['scoreBlockedReason']?.toString(),
      configuredSourceIds: raw['configuredSourceIds'] is List
          ? (raw['configuredSourceIds'] as List)
              .map((Object? v) => v.toString())
              .toList()
          : const <String>[],
    );
  }
}

/// 多源投票：每项信号统计检出/回答与来源名单。
Map<ExitRiskSignal, ExitRiskVote> voteSignals(
  List<ExitRiskSourceAnswer> sources,
) {
  return <ExitRiskSignal, ExitRiskVote>{
    for (final ExitRiskSignal signal in ExitRiskSignal.values)
      signal: () {
        final List<String> hit = <String>[];
        final List<String> miss = <String>[];
        for (final ExitRiskSourceAnswer s in sources) {
          if (!s.ok) continue;
          final bool? v = s.signals[signal];
          if (v == null) continue;
          (v ? hit : miss).add(s.sourceLabel);
        }
        return ExitRiskVote(
          signal: signal,
          hits: hit.length,
          answered: hit.length + miss.length,
          hitSources: hit,
          missSources: miss,
        );
      }(),
  };
}

/// 扣分表（满分 100）。信号扣分按命中比例分档：过半检出扣
/// 全额，少数检出扣一半——单源误报不一票否决，多源一致不打折。
/// VPN/代理/中继是同一类匿名事实，重叠时最高项全额、其余三折，
/// 明细里逐项写清。移动网络不扣分（只是网络类型）。
const Map<ExitRiskSignal, int> kExitRiskSignalPoints = <ExitRiskSignal, int>{
  ExitRiskSignal.tor: 55,
  ExitRiskSignal.abuser: 30,
  ExitRiskSignal.proxy: 30,
  ExitRiskSignal.vpn: 25,
  ExitRiskSignal.relay: 20,
  ExitRiskSignal.datacenter: 15,
  ExitRiskSignal.crawler: 10,
  ExitRiskSignal.mobile: 0,
};

const Map<ExitRiskSignal, String> kExitRiskSignalLabels =
    <ExitRiskSignal, String>{
  ExitRiskSignal.tor: 'Tor 出口',
  ExitRiskSignal.vpn: 'VPN',
  ExitRiskSignal.proxy: '代理',
  ExitRiskSignal.relay: '隐私中继',
  ExitRiskSignal.datacenter: '机房/托管',
  ExitRiskSignal.mobile: '移动网络',
  ExitRiskSignal.abuser: '滥用标记',
  ExitRiskSignal.crawler: '爬虫',
};

/// 给分门槛与自算分。返回 (score, deductions, blockedReason)。
({int? score, List<ExitRiskDeduction> deductions, String? blockedReason})
    scoreExitRisk({
  required List<ExitRiskSourceAnswer> sources,
  required Map<ExitRiskSignal, ExitRiskVote> votes,
  required int configuredCount,
}) {
  final int answered = sources.where((ExitRiskSourceAnswer s) => s.ok).length;
  final int answeredSignals = votes.values
      .where((ExitRiskVote v) => v.state != ExitRiskTriState.unknown)
      .length;
  const List<ExitRiskSignal> core = <ExitRiskSignal>[
    ExitRiskSignal.tor,
    ExitRiskSignal.vpn,
    ExitRiskSignal.proxy,
    ExitRiskSignal.datacenter,
  ];
  final int coreAnswered = core
      .where((ExitRiskSignal s) => votes[s]!.state != ExitRiskTriState.unknown)
      .length;
  // 门槛：至少 2 家答齐（只勾一家时该家答齐且信号
  // ≥5 项也可），且核心四项至少答了 3 项。单源未检出就给
  // 高分等于拿一家之言冒充结论，不给。
  final bool enoughSources = answered >= 2 ||
      (configuredCount == 1 && answered == 1 && answeredSignals >= 5);
  if (!enoughSources || coreAnswered < 3) {
    final String reason = answered == 0
        ? '几家都没查到（可能限流/冷却/网络不通），证据不足不给分'
        : '只有 $answered 家查到、核心项答了 $coreAnswered/4，'
            '证据不足不给分（至少 2 家答齐，或只勾一家时该家信号齐全）';
    return (
      score: null,
      deductions: const <ExitRiskDeduction>[],
      blockedReason: reason,
    );
  }

  final List<ExitRiskDeduction> deductions = <ExitRiskDeduction>[];
  int total = 0;

  int signalPoints(ExitRiskSignal signal) {
    final ExitRiskVote vote = votes[signal]!;
    final int base = kExitRiskSignalPoints[signal]!;
    if (base == 0 || vote.hits == 0) return 0;
    final bool majority = vote.hits * 2 > vote.answered;
    return majority ? base : (base / 2).ceil();
  }

  String voteDetail(ExitRiskSignal signal, {String extra = ''}) {
    final ExitRiskVote vote = votes[signal]!;
    final String ratio = '${vote.hits}/${vote.answered} 家检出';
    final String who =
        vote.hitSources.isEmpty ? '' : '（${vote.hitSources.join('、')}）';
    return '$ratio$who$extra';
  }

  // 匿名组重叠折算：VPN/代理/中继最高项全额、其余三折。
  const List<ExitRiskSignal> anonymizers = <ExitRiskSignal>[
    ExitRiskSignal.vpn,
    ExitRiskSignal.proxy,
    ExitRiskSignal.relay,
  ];
  final Map<ExitRiskSignal, int> rawAnon = <ExitRiskSignal, int>{
    for (final ExitRiskSignal s in anonymizers) s: signalPoints(s),
  };
  final int anonMax = rawAnon.values.fold(0, (int a, int b) => a > b ? a : b);
  bool anonMaxUsed = false;
  for (final ExitRiskSignal signal in <ExitRiskSignal>[
    ExitRiskSignal.tor,
    ExitRiskSignal.vpn,
    ExitRiskSignal.proxy,
    ExitRiskSignal.relay,
    ExitRiskSignal.datacenter,
    ExitRiskSignal.abuser,
    ExitRiskSignal.crawler,
  ]) {
    int points = signalPoints(signal);
    String extra = '';
    if (anonymizers.contains(signal) && points > 0) {
      if (points == anonMax && !anonMaxUsed) {
        anonMaxUsed = true;
      } else {
        points = (points * 0.3).round();
        extra = '，与匿名组最高项重叠按三折';
      }
    }
    if (points > 0) {
      total += points;
      deductions.add(ExitRiskDeduction(
        label: kExitRiskSignalLabels[signal]!,
        points: -points,
        detail: voteDetail(signal, extra: extra),
      ));
    }
  }

  // 各家自己的风险分：只对超过 33 的部分扣，封顶 15，
  // 避免与上面的标记扣分重复计同一件事。
  final List<num> providerScores = <num>[
    for (final ExitRiskSourceAnswer s in sources)
      if (s.ok && s.providerScore != null) s.providerScore!,
  ];
  if (providerScores.isNotEmpty) {
    final double avg =
        providerScores.reduce((num a, num b) => a + b) / providerScores.length;
    if (avg > 33) {
      final int points = (((avg - 33) / 67) * 15).round().clamp(1, 15);
      total += points;
      deductions.add(ExitRiskDeduction(
        label: '各家风险分偏高',
        points: -points,
        detail: '平均 ${avg.toStringAsFixed(0)}/100（33 以下不扣，封顶 -15）',
      ));
    }
  }

  // ipapi.is 滥用分（与滥用标记分开计，封顶 12）。
  final List<double> abuserScores = <double>[
    for (final ExitRiskSourceAnswer s in sources)
      if (s.ok && s.abuserScore != null) s.abuserScore!,
  ];
  if (abuserScores.isNotEmpty) {
    final double top =
        abuserScores.fold(0.0, (double a, double b) => a > b ? a : b);
    final int points = top >= 0.05
        ? 12
        : top >= 0.01
            ? 8
            : top > 0
                ? 3
                : 0;
    if (points > 0) {
      total += points;
      deductions.add(ExitRiskDeduction(
        label: '滥用分',
        points: -points,
        detail: 'ipapi.is abuser_score $top',
      ));
    }
  }

  final int score = (100 - total).clamp(0, 100);
  return (score: score, deductions: deductions, blockedReason: null);
}

// ---------------------------------------------------------------------------
// 各家 URL 与解析（只走官方 JSON API，全部 HTTPS）
// ---------------------------------------------------------------------------

String _ipPath(String ip) => Uri.encodeComponent(ip);

String exitRiskIpLocateUrl(String ip) =>
    'https://iplocate.io/api/lookup/${_ipPath(ip)}'
    '?include=ip,country,country_code,asn,privacy,hosting,company';

/// proxycheck v2：vpn/asn/risk 一次拿全。定版走无 key 档
/// （100 次/天），不带 key。
String exitRiskProxyCheckUrl(String ip, {String? key}) {
  final String base =
      'https://proxycheck.io/v2/${_ipPath(ip)}?vpn=1&asn=1&risk=1';
  final String k = key?.trim() ?? '';
  return k.isEmpty ? base : '$base&key=${Uri.encodeQueryComponent(k)}';
}

/// ipapi.is：key 走 Authorization 头，不进 URL。
String exitRiskIpApiUrl(String ip) =>
    'https://api.ipapi.is/?q=${Uri.encodeQueryComponent(ip)}&v=1';

bool? _flag(Object? v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  final String t = v?.toString().trim().toLowerCase() ?? '';
  if (t == 'true' || t == '1' || t == 'yes') return true;
  if (t == 'false' || t == '0' || t == 'no') return false;
  return null;
}

num? _num(Object? v) => v is num ? v : num.tryParse(v?.toString().trim() ?? '');

String? _str(Object? v) {
  final String t = v?.toString().trim() ?? '';
  return t.isEmpty ? null : t;
}

Map<dynamic, dynamic> _map(Object? v) =>
    v is Map ? v : const <dynamic, dynamic>{};

bool _sameIpText(String a, String b) {
  if (a == b) return true;
  final InternetAddress? ia = InternetAddress.tryParse(a);
  final InternetAddress? ib = InternetAddress.tryParse(b);
  return ia != null && ib != null && ia.address == ib.address;
}

/// ipquery.io：{ip, isp:{asn,org,isp}, location:{country},
/// risk:{is_mobile,is_vpn,is_tor,is_proxy,is_datacenter,risk_score}}
ExitRiskSourceAnswer? parseExitRiskIpQuery(String body,
    {required String expectedIp}) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _str(decoded['ip']);
    if (ip != null && !_sameIpText(ip, expectedIp)) return null;
    final Map<dynamic, dynamic> risk = _map(decoded['risk']);
    final Map<dynamic, dynamic> isp = _map(decoded['isp']);
    final Map<dynamic, dynamic> location = _map(decoded['location']);
    Object? pick(String key) =>
        risk.containsKey(key) ? risk[key] : decoded[key];
    final ExitRiskSourceAnswer answer = ExitRiskSourceAnswer(
      sourceId: 'ipquery',
      sourceLabel: 'ipquery.io',
      signals: <ExitRiskSignal, bool?>{
        ExitRiskSignal.tor: _flag(pick('is_tor')),
        ExitRiskSignal.vpn: _flag(pick('is_vpn')),
        ExitRiskSignal.proxy: _flag(pick('is_proxy')),
        ExitRiskSignal.datacenter: _flag(pick('is_datacenter')),
        ExitRiskSignal.mobile: _flag(pick('is_mobile')),
      },
      operatorName: _str(isp['isp']) ?? _str(isp['org']),
      asnLabel: _str(isp['asn']),
      countryLabel: _str(location['country']),
      providerScore: _num(pick('risk_score')),
      providerScoreLabel: 'ipquery 风险分',
    );
    return answer.answeredSignals > 0 || answer.providerScore != null
        ? answer
        : null;
  } catch (_) {
    return null;
  }
}

/// iplocate.io：{ip, country, asn:{asn,type,name},
/// privacy:{is_vpn,is_proxy,is_tor,is_hosting,is_icloud_relay,
/// is_abuser}, hosting:{provider}, company:{name,type}}
ExitRiskSourceAnswer? parseExitRiskIpLocate(String body,
    {required String expectedIp}) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _str(decoded['ip']);
    if (ip != null && !_sameIpText(ip, expectedIp)) return null;
    final Map<dynamic, dynamic> privacy = _map(decoded['privacy']);
    final Map<dynamic, dynamic> asn = _map(decoded['asn']);
    final Map<dynamic, dynamic> hosting = _map(decoded['hosting']);
    final Map<dynamic, dynamic> company = _map(decoded['company']);
    final String? asnType = _str(asn['type']);
    final ExitRiskSourceAnswer answer = ExitRiskSourceAnswer(
      sourceId: 'iplocate',
      sourceLabel: 'iplocate.io',
      signals: <ExitRiskSignal, bool?>{
        ExitRiskSignal.tor: _flag(privacy['is_tor']),
        ExitRiskSignal.vpn: _flag(privacy['is_vpn']),
        ExitRiskSignal.proxy: _flag(privacy['is_proxy']),
        ExitRiskSignal.relay: _flag(privacy['is_icloud_relay']),
        ExitRiskSignal.datacenter: _flag(privacy['is_hosting']) ??
            (asnType == null ? null : asnType.toLowerCase() == 'hosting'),
        ExitRiskSignal.abuser: _flag(privacy['is_abuser']),
      },
      typeLabel: asnType == null ? null : 'ASN 类型 $asnType',
      operatorName: _str(company['name']) ??
          _str(hosting['provider']) ??
          _str(asn['name']),
      asnLabel: _str(asn['asn']) == null
          ? null
          : (_str(asn['asn'])!.toUpperCase().startsWith('AS')
              ? _str(asn['asn'])
              : 'AS${_str(asn['asn'])}'),
      countryLabel: _str(decoded['country']),
    );
    return answer.answeredSignals > 0 ? answer : null;
  } catch (_) {
    return null;
  }
}

/// proxycheck.io v2：{status, "<ip>":{proxy:"yes/no", type,
/// risk, provider, organisation, hostname, country, asn,
/// operator:{name}}}。type 含 VPN/TOR/SOCKS/Hosting/Wireless
/// 等，据此拆信号；proxy=yes 且 type 不是 VPN/TOR 时记代理。
ExitRiskSourceAnswer? parseExitRiskProxyCheck(String body,
    {required String expectedIp}) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String status = _str(decoded['status'])?.toLowerCase() ?? '';
    if (status == 'error' || status == 'denied') return null;
    Map<dynamic, dynamic>? entry;
    for (final MapEntry<dynamic, dynamic> e in decoded.entries) {
      if (e.value is Map && _sameIpText(e.key.toString(), expectedIp)) {
        entry = e.value as Map;
        break;
      }
    }
    if (entry == null) return null;
    final String type = _str(entry['type']) ?? '';
    final String typeLower = type.toLowerCase();
    final bool? proxyYes = _flag(entry['proxy']);
    final bool isTor = typeLower.contains('tor');
    final bool isVpn = typeLower.contains('vpn');
    final bool isHosting = typeLower.contains('hosting') ||
        typeLower.contains('datacenter') ||
        typeLower.contains('data center');
    final bool isWireless =
        typeLower.contains('wireless') || typeLower.contains('mobile');
    final Map<dynamic, dynamic> operator = _map(entry['operator']);
    final Map<dynamic, dynamic> detections = _map(entry['detections']);
    final ExitRiskSourceAnswer answer = ExitRiskSourceAnswer(
      sourceId: 'proxycheck',
      sourceLabel: 'proxycheck.io',
      signals: <ExitRiskSignal, bool?>{
        ExitRiskSignal.tor: _flag(detections['tor']) ?? isTor,
        ExitRiskSignal.vpn: _flag(detections['vpn']) ?? isVpn,
        ExitRiskSignal.proxy: _flag(detections['proxy']) ??
            (proxyYes == null ? null : proxyYes && !isTor && !isVpn),
        ExitRiskSignal.datacenter: _flag(detections['hosting']) ?? isHosting,
        ExitRiskSignal.mobile: isWireless ? true : null,
        ExitRiskSignal.abuser: _flag(detections['compromised']),
        ExitRiskSignal.crawler: _flag(detections['scraper']),
      },
      typeLabel: type.isEmpty ? null : type,
      vpnService: _str(operator['name']),
      operatorName: _str(entry['provider']) ?? _str(entry['organisation']),
      hostname: _str(entry['hostname']),
      asnLabel: _str(entry['asn']),
      countryLabel: _str(entry['country']),
      providerScore: _num(entry['risk']),
      providerScoreLabel: 'proxycheck 风险分',
    );
    return answer.answeredSignals > 0 || answer.providerScore != null
        ? answer
        : null;
  } catch (_) {
    return null;
  }
}

/// ipapi.is（带 key 全量）：{ip, is_datacenter, is_tor,
/// is_proxy, is_vpn, is_abuser, is_mobile, is_crawler,
/// datacenter:{datacenter}, vpn:{service}, company:{name,type,
/// abuser_score}, asn:{asn,org,type,abuser_score},
/// location:{country}, hostname}
ExitRiskSourceAnswer? parseExitRiskIpApi(String body,
    {required String expectedIp}) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final String? ip = _str(decoded['ip']);
    if (ip != null && !_sameIpText(ip, expectedIp)) return null;
    final Map<dynamic, dynamic> company = _map(decoded['company']);
    final Map<dynamic, dynamic> asn = _map(decoded['asn']);
    final Map<dynamic, dynamic> vpn = _map(decoded['vpn']);
    final Map<dynamic, dynamic> datacenter = _map(decoded['datacenter']);
    final Map<dynamic, dynamic> location = _map(decoded['location']);
    final Map<dynamic, dynamic> egress = _map(decoded['egress_service']);
    final String? abuserRaw =
        _str(company['abuser_score']) ?? _str(asn['abuser_score']);
    final double? abuserScore = abuserRaw == null
        ? null
        : double.tryParse(
            RegExp(r'^[0-9]*\.?[0-9]+').firstMatch(abuserRaw)?.group(0) ?? '');
    final String? companyType = _str(company['type']);
    final ExitRiskSourceAnswer answer = ExitRiskSourceAnswer(
      sourceId: 'ipapi',
      sourceLabel: 'ipapi.is',
      signals: <ExitRiskSignal, bool?>{
        ExitRiskSignal.tor: _flag(decoded['is_tor']),
        ExitRiskSignal.vpn: _flag(decoded['is_vpn']),
        ExitRiskSignal.proxy: _flag(decoded['is_proxy']),
        ExitRiskSignal.relay: _flag(egress['is_relay']) ??
            (_str(egress['name'])?.toLowerCase().contains('relay') == true
                ? true
                : null),
        ExitRiskSignal.datacenter: _flag(decoded['is_datacenter']),
        ExitRiskSignal.mobile: _flag(decoded['is_mobile']),
        ExitRiskSignal.abuser: _flag(decoded['is_abuser']),
        ExitRiskSignal.crawler: _flag(decoded['is_crawler']),
      },
      typeLabel: companyType == null ? null : '公司类型 $companyType',
      vpnService: _str(vpn['service']) ?? _str(egress['name']),
      operatorName: _str(company['name']) ??
          _str(datacenter['datacenter']) ??
          _str(asn['org']),
      hostname: _str(decoded['hostname']),
      asnLabel: _str(asn['asn']) == null
          ? null
          : (_str(asn['asn'])!.toUpperCase().startsWith('AS')
              ? _str(asn['asn'])
              : 'AS${_str(asn['asn'])}'),
      countryLabel: _str(location['country']),
      abuserScore: abuserScore,
      abuserScoreLabel: abuserRaw,
      confidenceLabel: _str(vpn['confidence']) ??
          _str(decoded['confidence']) ??
          _str(company['confidence']),
    );
    return answer.answeredSignals > 0 ? answer : null;
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// 解析器：第一波等齐、缓存、冷却、单飞
// ---------------------------------------------------------------------------

class _SourceSpec {
  const _SourceSpec({
    required this.id,
    required this.label,
    required this.url,
    required this.parse,
    this.headers,
    this.dailyQuota = false,
  });

  final String id;
  final String label;
  final String url;
  final ExitRiskSourceAnswer? Function(String body,
      {required String expectedIp}) parse;
  final Map<String, String>? headers;

  /// 日配额源：429 冷却更久（6 小时起）。
  final bool dailyQuota;
}

class ExitRiskResolver {
  ExitRiskResolver({
    this.fullTtl = const Duration(days: 3),
    this.partialTtl = const Duration(hours: 6),
    this.failureCooldown = const Duration(minutes: 15),
    this.timeout = const Duration(seconds: 8),
    DateTime Function()? now,
    File? cacheFile,
    this.useDiskCache = true,
  })  : _now = now ?? DateTime.now,
        _cacheFile = cacheFile;

  final Duration fullTtl;
  final Duration partialTtl;
  final Duration failureCooldown;
  final Duration timeout;
  final DateTime Function() _now;
  final bool useDiskCache;
  File? _cacheFile;
  bool _diskLoaded = false;
  Future<void> _writeChain = Future<void>.value();

  final Map<String, ExitRiskReport> _cache = <String, ExitRiskReport>{};
  final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};
  final Map<String, Future<ExitRiskReport>> _inFlight =
      <String, Future<ExitRiskReport>>{};

  static String cacheKey(String ip, List<String> sourceIds) =>
      '$ip|${(List<String>.of(sourceIds)..sort()).join(',')}';

  /// 按勾选名单建规格（预置顺序）。ipapi 勾选了但没填 key
  /// 时不建规格，由 [check] 补一条 noKey 状态明示，不悄悄
  /// 当没勾选。
  List<_SourceSpec> _specs(
    String ip,
    List<String> enabledSourceIds, {
    String? ipapiKey,
  }) {
    final String ipapi = ipapiKey?.trim() ?? '';
    return <_SourceSpec>[
      for (final String id in enabledSourceIds)
        if (id == 'ipquery')
          _SourceSpec(
            id: 'ipquery',
            label: 'ipquery.io',
            url: ipQueryUrl(ip),
            parse: parseExitRiskIpQuery,
          )
        else if (id == 'iplocate')
          _SourceSpec(
            id: 'iplocate',
            label: 'iplocate.io',
            url: exitRiskIpLocateUrl(ip),
            parse: parseExitRiskIpLocate,
            dailyQuota: true,
          )
        else if (id == 'proxycheck')
          _SourceSpec(
            id: 'proxycheck',
            label: 'proxycheck.io',
            url: exitRiskProxyCheckUrl(ip),
            parse: parseExitRiskProxyCheck,
            dailyQuota: true,
          )
        else if (id == 'ipapi' && ipapi.isNotEmpty)
          _SourceSpec(
            id: 'ipapi',
            label: 'ipapi.is',
            url: exitRiskIpApiUrl(ip),
            parse: parseExitRiskIpApi,
            headers: <String, String>{'Authorization': 'Bearer $ipapi'},
            dailyQuota: true,
          ),
    ];
  }

  /// 检测 [ip]：只查勾选的源（默认无 key 三家；ipapi 勾选
  /// 并填 key 后加入补字段）。勾选了 ipapi 但没填 key 时该家
  /// 明示「已勾选但没填 key」，其余源照常投票。
  Future<ExitRiskReport> check(
    String ip, {
    required List<String> enabledSourceIds,
    required RiskHttpGet get,
    String? ipapiKey,
    bool forceRefresh = false,
  }) async {
    final List<String> ids = sanitizeExitRiskSourceIds(enabledSourceIds);
    final List<_SourceSpec> specs = _specs(ip, ids, ipapiKey: ipapiKey);
    await _ensureDiskLoaded();
    final String key = cacheKey(ip, ids);
    if (!forceRefresh) {
      final ExitRiskReport? hit = _cache[key];
      if (hit != null) {
        final Duration ttl = hit.allAnswered ? fullTtl : partialTtl;
        if (_now().difference(hit.fetchedAt) <= ttl) {
          return hit.copyWith(fromCache: true);
        }
        _cache.remove(key);
      }
    }
    return _inFlight[key] ??= _check(ip, specs, ids, get, key).whenComplete(() {
      _inFlight.remove(key);
    });
  }

  Future<ExitRiskReport> _check(
    String ip,
    List<_SourceSpec> specs,
    List<String> ids,
    RiskHttpGet get,
    String key,
  ) async {
    // 第一波等齐：勾选源同时发出、全部回来（或超时）再合并，
    // 不用先到的一家先下结论。
    final List<ExitRiskSourceAnswer> fetched =
        await Future.wait<ExitRiskSourceAnswer>(<Future<ExitRiskSourceAnswer>>[
      for (final _SourceSpec spec in specs) _fetchOne(ip, spec, get),
    ]);
    final Map<String, ExitRiskSourceAnswer> byId =
        <String, ExitRiskSourceAnswer>{
      for (final ExitRiskSourceAnswer a in fetched) a.sourceId: a,
    };
    // 按勾选顺序组装；勾选了却没规格的（ipapi 没填 key）
    // 补 noKey 状态，不丢这一家。
    final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
      for (final String id in ids)
        byId[id] ??
            ExitRiskSourceAnswer(
              sourceId: id,
              sourceLabel: kExitRiskSourcePresets
                  .firstWhere((ExitRiskSourcePreset p) => p.id == id)
                  .label,
              errorKind: 'noKey',
            ),
    ];
    final Map<ExitRiskSignal, ExitRiskVote> votes = voteSignals(sources);
    final scored = scoreExitRisk(
      sources: sources,
      votes: votes,
      configuredCount: ids.length,
    );
    final ExitRiskReport report = ExitRiskReport(
      ip: ip,
      sources: sources,
      votes: votes,
      deductions: scored.deductions,
      fetchedAt: _now(),
      score: scored.score,
      scoreBlockedReason: scored.blockedReason,
      configuredSourceIds: ids,
    );
    // 只缓存给了分的报告；残缺（有源失败）只存 6 小时。
    if (report.score != null) {
      _cache[key] = report;
    }
    _schedulePersist();
    return report;
  }

  Future<ExitRiskSourceAnswer> _fetchOne(
    String ip,
    _SourceSpec spec,
    RiskHttpGet get,
  ) async {
    final DateTime now = _now();
    final DateTime? until = _cooldownUntil['${spec.id}|$ip'];
    if (until != null && now.isBefore(until)) {
      return ExitRiskSourceAnswer(
        sourceId: spec.id,
        sourceLabel: spec.label,
        errorKind: 'cooldown',
        statusCode: 429,
      );
    }
    NetworkHttpResult result;
    try {
      result = await get(spec.url, timeout: timeout, headers: spec.headers)
          .timeout(timeout);
    } on TimeoutException {
      result = const NetworkHttpResult(errorKind: 'timeout');
    } catch (_) {
      result = const NetworkHttpResult(errorKind: 'network');
    }
    if (!result.isOk) {
      _recordFailure(spec, ip, result);
      return ExitRiskSourceAnswer(
        sourceId: spec.id,
        sourceLabel: spec.label,
        errorKind: result.statusCode == 401 || result.statusCode == 403
            ? 'auth'
            : result.errorKind ?? 'http',
        statusCode: result.statusCode,
      );
    }
    final ExitRiskSourceAnswer? parsed =
        spec.parse(result.body!, expectedIp: ip);
    if (parsed == null) {
      _recordFailure(spec, ip, result);
      return ExitRiskSourceAnswer(
        sourceId: spec.id,
        sourceLabel: spec.label,
        errorKind: 'parse',
        statusCode: result.statusCode,
      );
    }
    return parsed;
  }

  void _recordFailure(_SourceSpec spec, String ip, NetworkHttpResult r) {
    final DateTime now = _now();
    Duration duration;
    if (r.statusCode == 429) {
      // 不重试：日配额源冷却 6 小时，ipquery 20 分钟；
      // Retry-After 在 [1 分钟, 24 小时/2 小时] 内优先。
      duration = spec.dailyQuota
          ? const Duration(hours: 6)
          : const Duration(minutes: 20);
      final Duration? retryAfter = r.retryAfter;
      if (retryAfter != null) {
        final Duration cap = spec.dailyQuota
            ? const Duration(hours: 24)
            : const Duration(hours: 2);
        duration = retryAfter < const Duration(minutes: 1)
            ? const Duration(minutes: 1)
            : retryAfter > cap
                ? cap
                : retryAfter;
      }
    } else {
      duration = failureCooldown;
    }
    _cooldownUntil['${spec.id}|$ip'] = now.add(duration);
  }

  /// 某源对某 IP 的冷却截止（界面明示用）；未冷却为 null。
  DateTime? cooldownUntil(String sourceId, String ip) {
    final DateTime? until = _cooldownUntil['$sourceId|$ip'];
    if (until == null || !_now().isBefore(until)) return null;
    return until;
  }

  void clear() {
    _cache.clear();
    _cooldownUntil.clear();
    _schedulePersist();
  }

  Future<void> flush() => _writeChain;

  Future<void> _ensureDiskLoaded() async {
    if (_diskLoaded || !useDiskCache) return;
    _diskLoaded = true;
    try {
      _cacheFile ??= File(
          '${(await getApplicationSupportDirectory()).path}/exit_risk_cache.json');
      final File file = _cacheFile!;
      if (!await file.exists()) return;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final DateTime now = _now();
      final Object? reports = decoded['reports'];
      if (reports is List) {
        for (final Object? raw in reports) {
          final ExitRiskReport? report = ExitRiskReport.fromJson(raw);
          if (report == null || report.score == null) continue;
          final Duration ttl = report.allAnswered ? fullTtl : partialTtl;
          if (now.difference(report.fetchedAt) > ttl) continue;
          _cache[cacheKey(report.ip, report.configuredSourceIds)] = report;
        }
      }
      final Object? cooldowns = decoded['cooldowns'];
      if (cooldowns is List) {
        for (final Object? raw in cooldowns) {
          if (raw is! Map) continue;
          final String? k = raw['key']?.toString();
          final DateTime? until =
              DateTime.tryParse(raw['until']?.toString() ?? '');
          if (k == null || until == null || !now.isBefore(until)) continue;
          _cooldownUntil[k] = until;
        }
      }
    } catch (_) {
      // 缓存文件损坏/无插件：内存模式继续，不崩。
    }
  }

  void _schedulePersist() {
    if (!useDiskCache) return;
    _writeChain = _writeChain.then((_) async {
      try {
        _cacheFile ??= File(
            '${(await getApplicationSupportDirectory()).path}/exit_risk_cache.json');
        final File file = _cacheFile!;
        final Map<String, Object?> payload = <String, Object?>{
          'version': 1,
          'reports':
              _cache.values.map((ExitRiskReport r) => r.toJson()).toList(),
          'cooldowns': <Map<String, Object?>>[
            for (final MapEntry<String, DateTime> e in _cooldownUntil.entries)
              if (_now().isBefore(e.value))
                <String, Object?>{
                  'key': e.key,
                  'until': e.value.toIso8601String(),
                },
          ],
        };
        final File tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(payload), flush: true);
        await tmp.rename(file.path);
      } catch (_) {
        // 落盘失败只影响下次启动的缓存，不影响本次结果。
      }
    });
  }
}

/// 进程级共享解析器：缓存/冷却跨面板开关保留。
final ExitRiskResolver exitRiskResolver = ExitRiskResolver();
