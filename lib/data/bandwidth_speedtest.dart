/// 真带宽测速数据层：下载 / 上传 / 延迟 / 抖动，全部实测。
///
/// 出口选择复用网络卡的探针机制（见 core/probe_auth.dart）：请求经
/// 本地混合入站发出并带 `probe-<poolId>` / `probe-__direct__` 用户，
/// 编译器把该用户置顶路由到对应出口池 / 直连，所以测到的就是所选
/// 出口的带宽，而不是测速域名被分流规则命中的那条路线。局域网共享
/// 占用混合端口时探针用户不下发（见 compiler），此时选池 / 选直连
/// 会诚实报错，只允许「实际路线」出口（普通本地凭据，解析器自动
/// 换成局域网凭据）。未连接时只能测本机直连，明示不冒充池出口。
///
/// 测速源（无内置 key / token，不假装任何官方授权）：
/// - 默认 M-Lab NDT7：Measurement Lab 官方允许第三方集成且明确
///   无需 API key（measurementlab.net/develop）。服务器由 Locate
///   API v2 按请求出口就近分配，响应里的短期 access_token 是官方
///   流程的一部分、每次现发，不内置、不落盘、不进历史。代价是
///   M-Lab 会把测量（含出口 IP）收入公开数据集，所以 UI 必须在
///   开始前明示并链接其政策，用户点开始即知情同意；不接受就换
///   自定义源。
/// - 自定义 LibreSpeed 兼容后端：用户填自己的（自建 / 局域网）
///   后端地址，走 garbage.php 下载、empty.php 上传 / 延迟。我们
///   不内置任何志愿者公共服务器列表，避免把流量打到未授权的
///   第三方机器上。
/// Cloudflare speed 端点现需 token 且条款不面向第三方客户端，
/// 故不使用、不内置 token。
///
/// 诚实口径：NDT7 是单条 TCP 连接的测量（官方设计如此，
/// 与多线程测速软件的数字不可直接比，单流受往返时延、丢包
/// 与节点单流限速影响更大）。下载按客户端实际收到的字节算
/// goodput，从首字节开始计时、剔除其后 0.5s 预热，到时长 /
/// 字节上限立即快照收尾，不等服务器关连接（服务器可能不理
/// 客户端关闭、跑满其 10s 上限，旧实现会把多跑的时间与关
/// 连接的死等都算进分母、把下载压低，省流档也会多耗流量）；
/// NDT7 上行按官方口径用服务器测量消息
/// `TCPInfo.BytesReceived` / `TCPInfo.ElapsedTime` 算（服务器
/// 上传测量不带 AppInfo 已收字节，兼容时才退回 AppInfo），
/// 本地 WebSocket 缓冲里没发出去的不算，服务器不回报就不给
/// 上行数字。延迟是服务器 TCP_INFO 的 MinRTT：经出口池测时
/// 是出口节点到测速服务器的往返（不含手机到节点那一段），
/// 直连测时是本机到测速服务器的往返。
/// 某一方向失败而另一方向成功时返回部分结果并标注错误，不
/// 把失败方向填 0 冒充测过。取消不写历史。
///
/// 首页卡接入：`loadLatestSpeedtestResult()` 读最近一次结果
/// 展示，点卡 push `SpeedtestPage(engine: ..., controller: ...)`
/// （lib/ui/pages/speedtest_page.dart）；或直接用
/// [BandwidthSpeedtestRunner] 跑一次并听 [SpeedtestProgress]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../core/local_proxy_client.dart';
import '../core/probe_auth.dart';

/// M-Lab 开发者 / 政策说明页，UI 明示时链接到这里。
const String kMlabDevelopUrl = 'https://www.measurementlab.net/develop/';

/// Locate API v2：按请求出口就近分配 NDT7 服务器（无 key）。
const String kMlabLocateUrl =
    'https://locate.measurementlab.net/v2/nearest/ndt/ndt7';

/// NDT7 WebSocket 子协议（协议规范要求）。
const String kNdt7Subprotocol = 'net.measurementlab.ndt.v7';

/// 历史最多保留条数。
const int kSpeedtestHistoryLimit = 10;

// ---------------------------------------------------------------------------
// 出口 / 源 / 选项
// ---------------------------------------------------------------------------

enum SpeedtestExitKind { pool, direct, actualRoute }

/// 一次测速要测的出口。
class SpeedtestExit {
  const SpeedtestExit._(this.kind, this.label, this.poolId);

  /// 指定出口池（经 `probe-<poolId>`）。
  const SpeedtestExit.pool(String poolId, String label)
      : this._(SpeedtestExitKind.pool, label, poolId);

  /// 直连出口：已连接时经 `probe-__direct__` 由内核直连，
  /// 未连接时本机直连。
  const SpeedtestExit.direct([String label = '直连'])
      : this._(SpeedtestExitKind.direct, label, null);

  /// 实际路线：普通本地凭据，按当前分流规则走（局域网共享占
  /// 混合端口时唯一可测的口径，结果不代表某个池）。
  const SpeedtestExit.actualRoute([String label = '实际路线'])
      : this._(SpeedtestExitKind.actualRoute, label, null);

  final SpeedtestExitKind kind;

  /// 展示名（池名 / 直连 / 实际路线），进历史。
  final String label;
  final String? poolId;

  /// 混合入站用户名：池与直连走探针用户，实际路线走普通本地
  /// 用户（局域网模式下解析器自动换局域网凭据）。
  String get probeUsername => switch (kind) {
        SpeedtestExitKind.pool => probeUsernameForPool(poolId!),
        SpeedtestExitKind.direct => kProbeDirectUsername,
        SpeedtestExitKind.actualRoute => kLocalProxyUsername,
      };
}

enum SpeedtestSourceKind { mlabNdt7, libreSpeedCustom }

/// 测速源配置。
class SpeedtestSource {
  const SpeedtestSource._(this.kind, this.id, this.label, this.baseUrl);

  /// 默认源：M-Lab NDT7（Locate v2 就近分配，无 key）。
  const SpeedtestSource.mlab()
      : this._(SpeedtestSourceKind.mlabNdt7, 'mlab-ndt7', 'M-Lab NDT7', null);

  /// 自定义 LibreSpeed 兼容后端。[baseUrl] 已由
  /// [parseLibreSpeedBaseUrl] 校验 / 归一化（后端目录地址，
  /// 如 `https://speed.example.com/backend/`，填站点根也可以，
  /// 运行时会自动试 `backend/` 子目录）。
  factory SpeedtestSource.libreSpeed(Uri baseUrl) => SpeedtestSource._(
        SpeedtestSourceKind.libreSpeedCustom,
        'librespeed-custom',
        '自定义后端 · ${baseUrl.host}',
        baseUrl,
      );

  final SpeedtestSourceKind kind;
  final String id;
  final String label;
  final Uri? baseUrl;

  bool get isPlainHttp => baseUrl?.scheme == 'http';
}

/// 校验并归一化用户填的 LibreSpeed 后端地址。返回 null 表示
/// 不合法（UI 应提示而不是硬跑）。拒绝带账号密码 / 查询串的
/// 地址，避免把凭据写进历史或日志。
Uri? parseLibreSpeedBaseUrl(String raw) {
  String text = raw.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'https://$text';
  final Uri? uri = Uri.tryParse(text);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  String path = uri.path;
  for (final String suffix in const <String>['garbage.php', 'empty.php']) {
    if (path.endsWith(suffix)) {
      path = path.substring(0, path.length - suffix.length);
      break;
    }
  }
  if (!path.endsWith('/')) path = '$path/';
  return uri.replace(path: path);
}

/// 测速时长 / 流量上限。NDT7 服务器本身最长跑约 10s，客户端
/// 上限只会更短；字节上限防止千兆链路一次吃掉上 GB 流量。
class SpeedtestOptions {
  const SpeedtestOptions({
    this.downloadDuration = const Duration(seconds: 10),
    this.uploadDuration = const Duration(seconds: 10),
    this.maxBytesPerDirection = 250 * 1024 * 1024,
    this.connectTimeout = const Duration(seconds: 10),
    this.stallTimeout = const Duration(seconds: 6),
  });

  /// 标准：每方向最长 10s、最多约 250 MB。10s 与 NDT7
  /// 官方客户端 / 服务器的单方向时长一致，慢启动与代理
  /// 爬坡摊得更薄；更短会系统性低估下载（下行爬坡通常
  /// 比上行慢），不是把数字做大，是少扣爬坡段。
  static const SpeedtestOptions standard = SpeedtestOptions();

  /// 省流：每方向最长 3s、最多约 60 MB，到点立即快照停
  /// （不会因服务器不关连接而跑满 10s 多耗流量）。3s 里
  /// 爬坡占比大，结果精度低、通常偏低，只适合粗看。
  static const SpeedtestOptions saver = SpeedtestOptions(
    downloadDuration: Duration(seconds: 3),
    uploadDuration: Duration(seconds: 3),
    maxBytesPerDirection: 60 * 1024 * 1024,
  );

  final Duration downloadDuration;
  final Duration uploadDuration;
  final int maxBytesPerDirection;
  final Duration connectTimeout;

  /// 无字节 / 无服务器回报超过此时长判定卡死并失败，不无限等。
  final Duration stallTimeout;

  /// 给 UI 的流量明示文案（上限口径，实际取决于链路速度）。
  String get trafficHint => '每方向最长 ${downloadDuration.inSeconds} 秒、最多约 '
      '${(maxBytesPerDirection / 1024 / 1024).round()} MB，'
      '上下行合计最多约 ${(maxBytesPerDirection * 2 / 1024 / 1024).round()} MB；'
      '链路越快实际消耗越接近上限，移动流量下请谨慎';
}

/// 一次测速请求。首页卡 / 测速页组装后交给 runner。
class SpeedtestRequest {
  const SpeedtestRequest({
    required this.exit,
    required this.source,
    required this.proxyPort,
    this.probeAvailable = true,
    this.probeUnavailableReason,
    this.options = SpeedtestOptions.standard,
  });

  final SpeedtestExit exit;
  final SpeedtestSource source;

  /// 本地混合入站端口；0 = 未连接 / 混合端口关闭，只能本机直连。
  final int proxyPort;

  /// 探针用户当前是否下发（局域网共享占混合端口时为 false）。
  final bool probeAvailable;
  final String? probeUnavailableReason;
  final SpeedtestOptions options;
}

// ---------------------------------------------------------------------------
// 进度 / 结果 / 错误
// ---------------------------------------------------------------------------

enum SpeedtestPhase { locating, latency, download, upload, done }

/// 运行中进度（节流回调，约每 200ms 一次）。
class SpeedtestProgress {
  const SpeedtestProgress({
    required this.phase,
    this.downloadMbps,
    this.uploadMbps,
    this.latencyMs,
    this.jitterMs,
    this.bytesDown = 0,
    this.bytesUp = 0,
    this.serverLabel,
  });

  final SpeedtestPhase phase;

  /// 当前方向的实时 goodput 估算（最终结果以完成值为准）。
  final double? downloadMbps;
  final double? uploadMbps;
  final double? latencyMs;
  final double? jitterMs;
  final int bytesDown;
  final int bytesUp;

  /// 已分配到的测速服务器（城市 / 主机），不含任何 token。
  final String? serverLabel;
}

/// 一次测速结果（可为部分结果：某方向失败时该方向为 null 且
/// [partialErrors] 说明原因）。
class SpeedtestResult {
  const SpeedtestResult({
    required this.startedAt,
    required this.finishedAt,
    required this.exitLabel,
    required this.exitKind,
    this.poolId,
    required this.sourceId,
    required this.sourceLabel,
    this.serverLabel,
    this.downloadMbps,
    this.uploadMbps,
    this.latencyMs,
    this.jitterMs,
    this.latencyBasis,
    this.bytesDown = 0,
    this.bytesUp = 0,
    this.partialErrors = const <String>[],
  });

  final DateTime startedAt;
  final DateTime finishedAt;
  final String exitLabel;
  final SpeedtestExitKind exitKind;
  final String? poolId;
  final String sourceId;
  final String sourceLabel;

  /// 实际测速服务器（M-Lab 城市 / 机器名或自定义后端主机）。
  final String? serverLabel;
  final double? downloadMbps;
  final double? uploadMbps;
  final double? latencyMs;
  final double? jitterMs;

  /// 延迟口径：`tcp-rtt`（NDT7 服务器 TCP_INFO MinRTT）/
  /// `http-rtt`（自定义后端空请求往返）/ `handshake`（兜底，
  /// 含 TLS 与代理建连，偏大）。UI 应据此标注，不混为一谈。
  final String? latencyBasis;
  final int bytesDown;
  final int bytesUp;
  final List<String> partialErrors;

  bool get isPartial => partialErrors.isNotEmpty;
  bool get hasAnyMetric =>
      downloadMbps != null || uploadMbps != null || latencyMs != null;

  Map<String, Object?> toJson() => <String, Object?>{
        'startedAt': startedAt.toIso8601String(),
        'finishedAt': finishedAt.toIso8601String(),
        'exitLabel': exitLabel,
        'exitKind': exitKind.name,
        'poolId': poolId,
        'sourceId': sourceId,
        'sourceLabel': sourceLabel,
        'serverLabel': serverLabel,
        'downloadMbps': downloadMbps,
        'uploadMbps': uploadMbps,
        'latencyMs': latencyMs,
        'jitterMs': jitterMs,
        'latencyBasis': latencyBasis,
        'bytesDown': bytesDown,
        'bytesUp': bytesUp,
        'partialErrors': partialErrors,
      };

  static SpeedtestResult? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final DateTime? started = DateTime.tryParse('${raw['startedAt'] ?? ''}');
    final DateTime? finished = DateTime.tryParse('${raw['finishedAt'] ?? ''}');
    final String exitLabel = '${raw['exitLabel'] ?? ''}'.trim();
    if (started == null || finished == null || exitLabel.isEmpty) return null;
    double? num_(Object? v) => v is num ? v.toDouble() : null;
    int int_(Object? v) => v is num ? v.toInt() : 0;
    return SpeedtestResult(
      startedAt: started,
      finishedAt: finished,
      exitLabel: exitLabel,
      exitKind: SpeedtestExitKind.values.firstWhere(
        (SpeedtestExitKind k) => k.name == raw['exitKind'],
        orElse: () => SpeedtestExitKind.actualRoute,
      ),
      poolId: raw['poolId'] is String ? raw['poolId'] as String : null,
      sourceId: '${raw['sourceId'] ?? ''}',
      sourceLabel: '${raw['sourceLabel'] ?? ''}',
      serverLabel:
          raw['serverLabel'] is String ? raw['serverLabel'] as String : null,
      downloadMbps: num_(raw['downloadMbps']),
      uploadMbps: num_(raw['uploadMbps']),
      latencyMs: num_(raw['latencyMs']),
      jitterMs: num_(raw['jitterMs']),
      latencyBasis:
          raw['latencyBasis'] is String ? raw['latencyBasis'] as String : null,
      bytesDown: int_(raw['bytesDown']),
      bytesUp: int_(raw['bytesUp']),
      partialErrors: <String>[
        if (raw['partialErrors'] is List)
          for (final Object? e in raw['partialErrors'] as List)
            if (e is String && e.isNotEmpty) e,
      ],
    );
  }
}

enum SpeedtestErrorKind {
  cancelled,
  unavailable,
  noCapacity,
  http,
  network,
  timeout,
  protocol,
  invalidSource,
}

/// 测速失败（整轮无可用结果时抛出；部分失败走结果的
/// [SpeedtestResult.partialErrors]）。[message] 可直接展示，
/// 不含 URL 查询串 / token / 凭据。
class SpeedtestException implements Exception {
  const SpeedtestException(this.kind, this.message);

  final SpeedtestErrorKind kind;
  final String message;

  bool get isCancelled => kind == SpeedtestErrorKind.cancelled;

  @override
  String toString() => message;
}

/// 取消句柄：UI 点取消 / 页面销毁时调用 [cancel]，传输层会
/// 关连接并以 [SpeedtestErrorKind.cancelled] 结束，不写历史。
class SpeedtestCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final void Function() l in List<void Function()>.of(_listeners)) {
      try {
        l();
      } catch (_) {}
    }
    _listeners.clear();
  }

  /// 注册取消回调（关 socket 等）；已取消则立即执行。
  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void throwIfCancelled() {
    if (_cancelled) {
      throw const SpeedtestException(SpeedtestErrorKind.cancelled, '测速已取消');
    }
  }
}

// ---------------------------------------------------------------------------
// 历史存储（本地最近 10 次）
// ---------------------------------------------------------------------------

/// 历史与自定义源地址的本地存储。文件实现写应用支持目录的
/// JSON（原子 tmp+rename），内存实现供测试 / 兜底。
abstract class SpeedtestHistoryStore {
  /// 最近 [kSpeedtestHistoryLimit] 次，新到旧。
  Future<List<SpeedtestResult>> load();

  /// 记一次结果（自动截断到最近 10 次）并返回最新列表。
  Future<List<SpeedtestResult>> add(SpeedtestResult result);

  Future<void> clear();

  /// 上次填的自定义后端地址（原文），没有则 null。
  Future<String?> loadCustomSourceUrl();
  Future<void> saveCustomSourceUrl(String? url);
}

class MemorySpeedtestHistoryStore implements SpeedtestHistoryStore {
  MemorySpeedtestHistoryStore([List<SpeedtestResult>? seed])
      : _entries = List<SpeedtestResult>.of(seed ?? const <SpeedtestResult>[]);

  List<SpeedtestResult> _entries;
  String? _customSourceUrl;

  @override
  Future<List<SpeedtestResult>> load() async =>
      List<SpeedtestResult>.unmodifiable(_entries);

  @override
  Future<List<SpeedtestResult>> add(SpeedtestResult result) async {
    _entries = <SpeedtestResult>[result, ..._entries]
        .take(kSpeedtestHistoryLimit)
        .toList();
    return load();
  }

  @override
  Future<void> clear() async => _entries = <SpeedtestResult>[];

  @override
  Future<String?> loadCustomSourceUrl() async => _customSourceUrl;

  @override
  Future<void> saveCustomSourceUrl(String? url) async => _customSourceUrl = url;
}

class FileSpeedtestHistoryStore implements SpeedtestHistoryStore {
  FileSpeedtestHistoryStore(this.file);

  final File file;
  List<SpeedtestResult>? _cache;
  String? _customSourceUrl;
  bool _loaded = false;
  Future<void> _writeChain = Future<void>.value();

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    _cache = <SpeedtestResult>[];
    try {
      if (!await file.exists()) return;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final Object? entries = decoded['entries'];
      if (entries is List) {
        _cache = <SpeedtestResult>[
          for (final Object? e in entries)
            if (SpeedtestResult.fromJson(e) case final SpeedtestResult r) r,
        ].take(kSpeedtestHistoryLimit).toList();
      }
      final Object? url = decoded['customSourceUrl'];
      if (url is String && url.isNotEmpty) _customSourceUrl = url;
    } catch (_) {
      // 文件损坏 / IO 错误：从空历史开始，不崩、不编造。
      _cache = <SpeedtestResult>[];
    }
  }

  Future<void> _persist() {
    final Map<String, Object?> snapshot = <String, Object?>{
      'version': 1,
      'customSourceUrl': _customSourceUrl,
      'entries': <Map<String, Object?>>[
        for (final SpeedtestResult r in _cache ?? const <SpeedtestResult>[])
          r.toJson(),
      ],
    };
    _writeChain = _writeChain.then((_) async {
      try {
        final File tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(snapshot), flush: true);
        await tmp.rename(file.path);
      } catch (_) {
        // 落盘失败只影响历史保留，不影响测速结果本身。
      }
    });
    return _writeChain;
  }

  @override
  Future<List<SpeedtestResult>> load() async {
    await _ensureLoaded();
    return List<SpeedtestResult>.unmodifiable(_cache!);
  }

  @override
  Future<List<SpeedtestResult>> add(SpeedtestResult result) async {
    await _ensureLoaded();
    _cache = <SpeedtestResult>[result, ..._cache!]
        .take(kSpeedtestHistoryLimit)
        .toList();
    await _persist();
    return load();
  }

  @override
  Future<void> clear() async {
    await _ensureLoaded();
    _cache = <SpeedtestResult>[];
    await _persist();
  }

  @override
  Future<String?> loadCustomSourceUrl() async {
    await _ensureLoaded();
    return _customSourceUrl;
  }

  @override
  Future<void> saveCustomSourceUrl(String? url) async {
    await _ensureLoaded();
    _customSourceUrl = (url == null || url.trim().isEmpty) ? null : url.trim();
    await _persist();
  }
}

Future<SpeedtestHistoryStore>? _defaultStoreFuture;

/// 进程内共享的默认历史存储（应用支持目录文件；取不到目录
/// 时退回内存，widget 测试不崩）。
Future<SpeedtestHistoryStore> defaultSpeedtestHistoryStore() {
  return _defaultStoreFuture ??= () async {
    try {
      final Directory dir = await getApplicationSupportDirectory();
      return FileSpeedtestHistoryStore(
          File('${dir.path}/speedtest_history.json'));
    } catch (_) {
      return MemorySpeedtestHistoryStore();
    }
  }();
}

/// 首页卡用：最近一次测速结果（没有测过返回 null）。
Future<SpeedtestResult?> loadLatestSpeedtestResult() async {
  final SpeedtestHistoryStore store = await defaultSpeedtestHistoryStore();
  final List<SpeedtestResult> history = await store.load();
  return history.isEmpty ? null : history.first;
}

// ---------------------------------------------------------------------------
// 传输层（可 mock）与 runner
// ---------------------------------------------------------------------------

/// 真正跑测速的传输层。生产实现 [RealSpeedtestTransport]，
/// 测试注入 fake。实现必须：尊重取消、失败抛
/// [SpeedtestException] 或返回部分结果、不把 token / 凭据
/// 放进结果与错误信息。
abstract class SpeedtestTransport {
  Future<SpeedtestResult> run(
    SpeedtestRequest request, {
    required SpeedtestCancelToken cancelToken,
    void Function(SpeedtestProgress progress)? onProgress,
  });
}

/// 测速入口：校验出口可用性 → 跑传输层 → 有可用指标才写
/// 历史（取消 / 全失败不写）。
class BandwidthSpeedtestRunner {
  BandwidthSpeedtestRunner({SpeedtestTransport? transport, this.historyStore})
      : transport = transport ?? RealSpeedtestTransport();

  final SpeedtestTransport transport;

  /// null = 用 [defaultSpeedtestHistoryStore]。
  final SpeedtestHistoryStore? historyStore;

  Future<SpeedtestHistoryStore> _store() async =>
      historyStore ?? await defaultSpeedtestHistoryStore();

  Future<List<SpeedtestResult>> loadHistory() async => (await _store()).load();

  Future<void> clearHistory() async => (await _store()).clear();

  Future<SpeedtestResult> run(
    SpeedtestRequest request, {
    SpeedtestCancelToken? cancelToken,
    void Function(SpeedtestProgress progress)? onProgress,
  }) async {
    _validate(request);
    final SpeedtestCancelToken token = cancelToken ?? SpeedtestCancelToken();
    token.throwIfCancelled();
    final SpeedtestResult result = await transport.run(
      request,
      cancelToken: token,
      onProgress: onProgress,
    );
    token.throwIfCancelled();
    if (!result.hasAnyMetric) {
      throw SpeedtestException(
        SpeedtestErrorKind.protocol,
        result.partialErrors.isEmpty
            ? '测速未获得任何可用数据'
            : result.partialErrors.join('；'),
      );
    }
    try {
      await (await _store()).add(result);
    } catch (_) {
      // 历史写失败不推翻已测到的结果。
    }
    onProgress?.call(SpeedtestProgress(
      phase: SpeedtestPhase.done,
      downloadMbps: result.downloadMbps,
      uploadMbps: result.uploadMbps,
      latencyMs: result.latencyMs,
      jitterMs: result.jitterMs,
      bytesDown: result.bytesDown,
      bytesUp: result.bytesUp,
      serverLabel: result.serverLabel,
    ));
    return result;
  }

  void _validate(SpeedtestRequest request) {
    final SpeedtestExit exit = request.exit;
    if (exit.kind == SpeedtestExitKind.pool) {
      if (request.proxyPort <= 0) {
        throw const SpeedtestException(SpeedtestErrorKind.unavailable,
            '未连接或混合端口关闭，无法按出口池测速（连上后再测，或测本机直连）');
      }
      if (!request.probeAvailable) {
        throw SpeedtestException(SpeedtestErrorKind.unavailable,
            request.probeUnavailableReason ?? '当前配置下不可选池测速（探针用户未下发）');
      }
    }
    if (exit.kind == SpeedtestExitKind.direct &&
        request.proxyPort > 0 &&
        !request.probeAvailable) {
      throw SpeedtestException(SpeedtestErrorKind.unavailable,
          request.probeUnavailableReason ?? '当前配置下不可测内核直连出口，只能测实际路线');
    }
    if (request.source.kind == SpeedtestSourceKind.libreSpeedCustom &&
        request.source.baseUrl == null) {
      throw const SpeedtestException(
          SpeedtestErrorKind.invalidSource, '自定义测速源地址不合法');
    }
  }
}

// ---------------------------------------------------------------------------
// 纯计算 / 解析（可单测）
// ---------------------------------------------------------------------------

/// 字节采样点：[elapsed] 时累计 [bytes]。
class SpeedtestByteSample {
  const SpeedtestByteSample(this.elapsed, this.bytes);
  final Duration elapsed;
  final int bytes;
}

/// goodput（Mbps）：总时长超过 2s 时剔除前 0.5s 预热段
/// （慢启动会把结果压低），用预热后首个采样点作起点。
double? speedtestGoodputMbps({
  required int totalBytes,
  required Duration elapsed,
  List<SpeedtestByteSample> samples = const <SpeedtestByteSample>[],
}) {
  if (totalBytes <= 0 || elapsed <= Duration.zero) return null;
  int bytes = totalBytes;
  Duration span = elapsed;
  if (elapsed > const Duration(seconds: 2)) {
    for (final SpeedtestByteSample s in samples) {
      if (s.elapsed >= const Duration(milliseconds: 500) &&
          s.elapsed < elapsed &&
          s.bytes < totalBytes) {
        bytes = totalBytes - s.bytes;
        span = elapsed - s.elapsed;
        break;
      }
    }
  }
  if (bytes <= 0 || span <= Duration.zero) return null;
  return bytes * 8 / (span.inMicroseconds / 1e6) / 1e6;
}

/// 抖动：相邻延迟样本差的平均（ms）。样本不足返回 null。
double? speedtestJitterMs(List<double> samplesMs) {
  if (samplesMs.length < 2) return null;
  double sum = 0;
  for (int i = 1; i < samplesMs.length; i++) {
    sum += (samplesMs[i] - samplesMs[i - 1]).abs();
  }
  return sum / (samplesMs.length - 1);
}

double? _median(List<double> values) {
  if (values.isEmpty) return null;
  final List<double> sorted = List<double>.of(values)..sort();
  final int mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

/// M-Lab Locate v2 分配到的一个候选服务器。URL 含短期
/// access_token，只在内存里用，绝不进结果 / 历史 / 日志。
class MlabCandidate {
  const MlabCandidate({
    required this.downloadUrl,
    required this.uploadUrl,
    required this.serverLabel,
  });

  final Uri downloadUrl;
  final Uri uploadUrl;

  /// 城市 / 国家 / 机器名（无 token）。
  final String serverLabel;
}

/// 解析 Locate v2 响应。只接受 wss 且路径为 NDT7 的 URL，
/// 防止被重定向 / 污染的响应把 token 带去别的服务。
List<MlabCandidate> parseMlabLocate(String body) {
  final Object? decoded = jsonDecode(body);
  if (decoded is! Map) return const <MlabCandidate>[];
  final Object? results = decoded['results'];
  if (results is! List) return const <MlabCandidate>[];
  final List<MlabCandidate> out = <MlabCandidate>[];
  for (final Object? raw in results) {
    if (raw is! Map) continue;
    final Object? urls = raw['urls'];
    if (urls is! Map) continue;
    Uri? pick(String path) {
      for (final MapEntry<dynamic, dynamic> e in urls.entries) {
        final String key = '${e.key}';
        if (!key.endsWith(path)) continue;
        final Uri? uri = Uri.tryParse('${e.value}');
        final bool loopback = uri != null &&
            (uri.host == 'localhost' ||
                uri.host == '127.0.0.1' ||
                uri.host == '::1');
        if (uri != null &&
            (uri.scheme == 'wss' || (uri.scheme == 'ws' && loopback)) &&
            uri.host.isNotEmpty &&
            uri.path == path) {
          return uri;
        }
      }
      return null;
    }

    final Uri? down = pick('/ndt/v7/download');
    final Uri? up = pick('/ndt/v7/upload');
    if (down == null || up == null) continue;
    final Map<dynamic, dynamic> location =
        raw['location'] is Map ? raw['location'] as Map : const {};
    final String city = '${location['city'] ?? ''}'.trim();
    final String country = '${location['country'] ?? ''}'.trim();
    final String machine = '${raw['machine'] ?? down.host}'.trim();
    final String place = <String>[
      if (city.isNotEmpty) city,
      if (country.isNotEmpty) country,
    ].join(', ');
    out.add(MlabCandidate(
      downloadUrl: down,
      uploadUrl: up,
      serverLabel: place.isEmpty ? machine : '$place · $machine',
    ));
  }
  return out;
}

/// NDT7 服务器测量消息里我们用到的字段（微秒 / 字节）。
class Ndt7Measurement {
  const Ndt7Measurement({
    this.appElapsedUs,
    this.appNumBytes,
    this.tcpElapsedUs,
    this.bytesReceived,
    this.minRttUs,
    this.rttUs,
    this.rttVarUs,
  });

  final int? appElapsedUs;
  final int? appNumBytes;

  /// 服务器 TCP_INFO 的已用时长 / 已收字节。NDT7 上传的官方
  /// 口径就是这两个字段：服务器上传测量只回报 TCPInfo，
  /// 不带 AppInfo 已收字节，只认 AppInfo 会把回报全丢掉。
  final int? tcpElapsedUs;
  final int? bytesReceived;
  final int? minRttUs;
  final int? rttUs;
  final int? rttVarUs;

  /// 服务器回报的已收字节（上传方向）：优先官方口径
  /// [bytesReceived]，没有时退回 AppInfo。
  int? get reportedReceivedBytes => bytesReceived ?? appNumBytes;

  /// 与 [reportedReceivedBytes] 对应的服务器已用时长。
  Duration? get reportedElapsed {
    final int? us = bytesReceived != null ? tcpElapsedUs : appElapsedUs;
    return us == null ? null : Duration(microseconds: us);
  }
}

Ndt7Measurement? parseNdt7Measurement(String text) {
  try {
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) return null;
    int? field(Map<dynamic, dynamic> m, String key) {
      final Object? v = m[key];
      return v is num && v > 0 ? v.toInt() : null;
    }

    final Map<dynamic, dynamic> app =
        decoded['AppInfo'] is Map ? decoded['AppInfo'] as Map : const {};
    final Map<dynamic, dynamic> tcp =
        decoded['TCPInfo'] is Map ? decoded['TCPInfo'] as Map : const {};
    final Ndt7Measurement m = Ndt7Measurement(
      appElapsedUs: field(app, 'ElapsedTime'),
      appNumBytes: field(app, 'NumBytes'),
      tcpElapsedUs: field(tcp, 'ElapsedTime'),
      bytesReceived: field(tcp, 'BytesReceived'),
      minRttUs: field(tcp, 'MinRTT'),
      rttUs: field(tcp, 'RTT'),
      rttVarUs: field(tcp, 'RTTVar'),
    );
    if (m.reportedReceivedBytes == null &&
        m.minRttUs == null &&
        m.rttUs == null) {
      return null;
    }
    return m;
  } catch (_) {
    return null;
  }
}

String formatSpeedtestMbps(double? mbps) {
  if (mbps == null) return '—';
  if (mbps >= 100) return mbps.toStringAsFixed(0);
  if (mbps >= 10) return mbps.toStringAsFixed(1);
  return mbps.toStringAsFixed(2);
}

String formatSpeedtestBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

// ---------------------------------------------------------------------------
// 生产传输层
// ---------------------------------------------------------------------------

class _DirectionOutcome {
  const _DirectionOutcome({
    this.mbps,
    this.bytes = 0,
    this.minRttMs,
    this.jitterMs,
    this.handshakeMs,
    this.error,
  });

  final double? mbps;
  final int bytes;
  final double? minRttMs;
  final double? jitterMs;
  final double? handshakeMs;
  final String? error;
}

/// 真传输：M-Lab NDT7（WebSocket）/ 自定义 LibreSpeed（HTTP）。
/// 所有请求经 [applyLocalProxy] 按出口探针用户走混合入站；
/// proxyPort 为 0 时直连（仅本机直连 / 实际路线口径）。
class RealSpeedtestTransport implements SpeedtestTransport {
  RealSpeedtestTransport({Uri? mlabLocateUrl})
      : _mlabLocateUrl = mlabLocateUrl ?? Uri.parse(kMlabLocateUrl);

  /// Locate 地址（测试可指向本地回环假服务器；生产恒为官方 v2）。
  final Uri _mlabLocateUrl;

  static const String _userAgent = 'SkyLane/0.1.0 (bandwidth speedtest)';

  HttpClient _client(SpeedtestRequest request) {
    final HttpClient client = HttpClient()
      ..connectionTimeout = request.options.connectTimeout
      ..userAgent = _userAgent;
    applyLocalProxy(
      client,
      port: request.proxyPort,
      username: request.exit.probeUsername,
    );
    return client;
  }

  @override
  Future<SpeedtestResult> run(
    SpeedtestRequest request, {
    required SpeedtestCancelToken cancelToken,
    void Function(SpeedtestProgress progress)? onProgress,
  }) {
    return switch (request.source.kind) {
      SpeedtestSourceKind.mlabNdt7 =>
        _runMlab(request, cancelToken, onProgress),
      SpeedtestSourceKind.libreSpeedCustom =>
        _runLibre(request, cancelToken, onProgress),
    };
  }

  SpeedtestResult _result(
    SpeedtestRequest request, {
    required DateTime startedAt,
    String? serverLabel,
    _DirectionOutcome? down,
    _DirectionOutcome? up,
    double? latencyMs,
    double? jitterMs,
    String? latencyBasis,
    List<String> errors = const <String>[],
  }) {
    return SpeedtestResult(
      startedAt: startedAt,
      finishedAt: DateTime.now(),
      exitLabel: request.exit.label,
      exitKind: request.exit.kind,
      poolId: request.exit.poolId,
      sourceId: request.source.id,
      sourceLabel: request.source.label,
      serverLabel: serverLabel,
      downloadMbps: down?.mbps,
      uploadMbps: up?.mbps,
      latencyMs: latencyMs,
      jitterMs: jitterMs,
      latencyBasis: latencyBasis,
      bytesDown: down?.bytes ?? 0,
      bytesUp: up?.bytes ?? 0,
      partialErrors: errors,
    );
  }

  SpeedtestException _mapError(Object e, String what) {
    if (e is SpeedtestException) return e;
    if (e is TimeoutException) {
      return SpeedtestException(
          SpeedtestErrorKind.timeout, '$what超时（链路太慢或服务器无响应）');
    }
    if (e is HandshakeException) {
      return SpeedtestException(SpeedtestErrorKind.network, '$what TLS 握手失败');
    }
    if (e is SocketException || e is HttpException || e is WebSocketException) {
      return SpeedtestException(
          SpeedtestErrorKind.network, '$what网络错误（出口不可达、被拦截或连接被重置）');
    }
    // 不把异常类型名（如 String）暴露给用户，只给人话和下一步。
    return SpeedtestException(SpeedtestErrorKind.protocol, '$what失败，请重试或换测速源');
  }

  // ---- M-Lab NDT7 -------------------------------------------------------

  Future<List<MlabCandidate>> _locate(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
  ) async {
    final HttpClient client = _client(request);
    token.onCancel(() => client.close(force: true));
    try {
      final HttpClientRequest req = await client.getUrl(_mlabLocateUrl).timeout(
            request.options.connectTimeout,
          );
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final HttpClientResponse resp =
          await req.close().timeout(request.options.connectTimeout);
      final String body = await resp.transform(utf8.decoder).join().timeout(
            request.options.connectTimeout,
          );
      token.throwIfCancelled();
      if (resp.statusCode == 204) {
        throw const SpeedtestException(SpeedtestErrorKind.noCapacity,
            'M-Lab 当前无可用容量或已达每日上限（204），稍后再试或换自定义源');
      }
      if (resp.statusCode != 200) {
        throw SpeedtestException(
            SpeedtestErrorKind.http, 'M-Lab 服务器分配失败（HTTP ${resp.statusCode}）');
      }
      final List<MlabCandidate> candidates = parseMlabLocate(body);
      if (candidates.isEmpty) {
        throw const SpeedtestException(
            SpeedtestErrorKind.protocol, 'M-Lab 未返回可用的 NDT7 服务器');
      }
      return candidates;
    } catch (e) {
      token.throwIfCancelled();
      throw _mapError(e, '分配测速服务器');
    } finally {
      client.close(force: true);
    }
  }

  Future<SpeedtestResult> _runMlab(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    void Function(SpeedtestProgress)? onProgress,
  ) async {
    final DateTime startedAt = DateTime.now();
    onProgress?.call(const SpeedtestProgress(phase: SpeedtestPhase.locating));
    final List<MlabCandidate> candidates = await _locate(request, token);
    SpeedtestException? lastError;
    // Locate 给多个候选作兜底：下载还没测到字节就失败才换下一台，
    // 已经测到一半不换（避免上下行来自不同服务器拼结果）。
    for (final MlabCandidate candidate in candidates.take(3)) {
      token.throwIfCancelled();
      _DirectionOutcome down;
      try {
        down = await _ndt7Download(request, token, candidate, onProgress);
      } on SpeedtestException catch (e) {
        if (e.isCancelled) rethrow;
        lastError = e;
        continue;
      }
      final List<String> errors = <String>[
        if (down.error != null) '下载：${down.error}',
      ];
      _DirectionOutcome? up;
      try {
        up = await _ndt7Upload(request, token, candidate, down, onProgress);
        if (up.error != null) errors.add('上传：${up.error}');
      } on SpeedtestException catch (e) {
        if (e.isCancelled) rethrow;
        errors.add('上传：${e.message}');
      }
      final double? latency = _minOf(<double?>[down.minRttMs, up?.minRttMs]);
      final double? jitter = _median(<double>[
        if (down.jitterMs != null) down.jitterMs!,
        if (up?.jitterMs != null) up!.jitterMs!,
      ]);
      return _result(
        request,
        startedAt: startedAt,
        serverLabel: candidate.serverLabel,
        down: down,
        up: up,
        latencyMs:
            latency ?? _minOf(<double?>[down.handshakeMs, up?.handshakeMs]),
        jitterMs: jitter,
        latencyBasis: latency != null ? 'tcp-rtt' : 'handshake',
        errors: errors,
      );
    }
    throw lastError ??
        const SpeedtestException(
            SpeedtestErrorKind.network, 'M-Lab 候选服务器均连接失败');
  }

  double? _minOf(List<double?> values) {
    double? best;
    for (final double? v in values) {
      if (v != null && (best == null || v < best)) best = v;
    }
    return best;
  }

  Future<WebSocket> _connectWs(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    Uri url,
    Stopwatch handshakeWatch,
  ) async {
    final HttpClient client = _client(request);
    token.onCancel(() => client.close(force: true));
    try {
      final WebSocket ws = await WebSocket.connect(
        url.toString(),
        protocols: const <String>[kNdt7Subprotocol],
        customClient: client,
      ).timeout(request.options.connectTimeout);
      handshakeWatch.stop();
      token.onCancel(() => ws.close().ignore());
      return ws;
    } catch (e) {
      client.close(force: true);
      token.throwIfCancelled();
      throw _mapError(e, '连接测速服务器');
    }
  }

  Future<_DirectionOutcome> _ndt7Download(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    MlabCandidate candidate,
    void Function(SpeedtestProgress)? onProgress,
  ) async {
    final SpeedtestOptions options = request.options;
    final Stopwatch handshake = Stopwatch()..start();
    final WebSocket ws =
        await _connectWs(request, token, candidate.downloadUrl, handshake);
    final Stopwatch watch = Stopwatch()..start();
    int bytes = 0;
    // 计时锚点是首字节，不是握手完成：经代理 / 节点时首字节
    // 可迟到数百毫秒，把这段空等算进分母、且让 0.5s 预热窗
    // 大半落在空等里，会系统性压低下载（上行口径在服务器端
    // 计时、无此空等，上下行因此不可比）。
    Duration? firstByteAt;
    Duration lastByteElapsed = Duration.zero;
    bool capped = false;
    DateTime lastByteWallAt = DateTime.now();
    DateTime lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
    final List<SpeedtestByteSample> samples = <SpeedtestByteSample>[];
    final List<double> minRtts = <double>[];
    final List<double> rttVars = <double>[];
    final Completer<void> done = Completer<void>();
    Object? streamError;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final StreamSubscription<dynamic> sub = ws.listen(
      (dynamic message) {
        if (capped) return;
        if (message is List<int>) {
          firstByteAt ??= watch.elapsed;
          final Duration elapsed = watch.elapsed - firstByteAt!;
          bytes += message.length;
          lastByteElapsed = elapsed;
          lastByteWallAt = DateTime.now();
          if (samples.isEmpty ||
              elapsed - samples.last.elapsed >=
                  const Duration(milliseconds: 100)) {
            samples.add(SpeedtestByteSample(elapsed, bytes));
          }
          if (DateTime.now().difference(lastProgressAt) >=
              const Duration(milliseconds: 200)) {
            lastProgressAt = DateTime.now();
            onProgress?.call(SpeedtestProgress(
              phase: SpeedtestPhase.download,
              downloadMbps: speedtestGoodputMbps(
                  totalBytes: bytes, elapsed: elapsed, samples: samples),
              latencyMs: _minOf(minRtts),
              bytesDown: bytes,
              serverLabel: candidate.serverLabel,
            ));
          }
          if (elapsed >= options.downloadDuration ||
              bytes >= options.maxBytesPerDirection) {
            // 到上限立即快照收尾，不等服务器关连接：NDT7
            // 服务器下载循环可能不读客户端的关闭帧、跑满
            // 其 10s 上限才关（真机直连 8s 档实际跑了约
            // 10s 即此因），旧实现把多跑的字节与时间、乃至
            // 关连接握手的死等全算进结果，省流 3s 档也会
            // 因此多耗流量。快照后忽略后续消息。
            capped = true;
            finish();
          }
        } else if (message is String) {
          final Ndt7Measurement? m = parseNdt7Measurement(message);
          if (m?.minRttUs != null) minRtts.add(m!.minRttUs! / 1000);
          if (m?.rttVarUs != null) rttVars.add(m!.rttVarUs! / 1000);
        }
      },
      onError: (Object e) {
        streamError = e;
        finish();
      },
      onDone: finish,
      cancelOnError: true,
    );
    // 兜底上限：首字节迟到 + 时长 + 卡死判定都覆盖后仍未
    // 结束就按已收字节快照，不无限等服务器。
    final Timer capTimer = Timer(
      options.downloadDuration + options.stallTimeout,
      finish,
    );
    final Timer stallTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (DateTime.now().difference(lastByteWallAt) > options.stallTimeout) {
        finish();
      }
    });
    try {
      await done.future.timeout(options.downloadDuration +
          options.stallTimeout +
          const Duration(seconds: 5));
    } on TimeoutException {
      // 下面按已收字节判定；没字节就是失败。
    } finally {
      capTimer.cancel();
      stallTimer.cancel();
      await sub.cancel();
      // 不 await 关闭握手：服务器不理关闭帧时它能拖数秒，
      // 既拖慢整轮测速、旧实现还把这段时间算进下载分母。
      ws.close().ignore();
    }
    watch.stop();
    token.throwIfCancelled();
    if (bytes <= 0) {
      throw _mapError(streamError ?? 'no bytes', '下载测速');
    }
    // 到上限快照的用末字节时刻作终点；服务器提前关连接的
    // 用关连接时刻（相对首字节），中途卡死的死等仍算进
    // 分母、不靠截尾把结果做高。
    final Duration elapsed = capped
        ? lastByteElapsed
        : watch.elapsed - (firstByteAt ?? Duration.zero);
    final bool stalled =
        DateTime.now().difference(lastByteWallAt) > options.stallTimeout &&
            elapsed < options.downloadDuration;
    return _DirectionOutcome(
      mbps: speedtestGoodputMbps(
          totalBytes: bytes, elapsed: elapsed, samples: samples),
      bytes: bytes,
      minRttMs: _minOf(minRtts),
      jitterMs: _median(rttVars),
      handshakeMs: handshake.elapsedMicroseconds / 1000,
      error: stalled ? '中途长时间无数据，结果可能偏低' : null,
    );
  }

  Future<_DirectionOutcome> _ndt7Upload(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    MlabCandidate candidate,
    _DirectionOutcome down,
    void Function(SpeedtestProgress)? onProgress,
  ) async {
    final SpeedtestOptions options = request.options;
    final Stopwatch handshake = Stopwatch()..start();
    final WebSocket ws =
        await _connectWs(request, token, candidate.uploadUrl, handshake);
    final Uint8List payload = _randomPayload(1024 * 1024);
    final Stopwatch watch = Stopwatch()..start();
    int sent = 0;
    int acked = 0;
    Duration ackedElapsed = Duration.zero;
    SpeedtestByteSample? warmupAck;
    DateTime lastAckAt = DateTime.now();
    DateTime lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
    final List<double> minRtts = <double>[];
    final List<double> rttVars = <double>[];
    bool socketClosed = false;
    Object? streamError;
    final StreamSubscription<dynamic> sub = ws.listen(
      (dynamic message) {
        if (message is String) {
          final Ndt7Measurement? m = parseNdt7Measurement(message);
          if (m == null) return;
          if (m.minRttUs != null) minRtts.add(m.minRttUs! / 1000);
          if (m.rttVarUs != null) rttVars.add(m.rttVarUs! / 1000);
          // 官方上传回报在 TCPInfo.BytesReceived，AppInfo 只是
          // 兼容退路；只认 AppInfo 会丢掉全部回报并卡死流控。
          final int? reported = m.reportedReceivedBytes;
          if (reported != null && reported > acked) {
            acked = reported;
            ackedElapsed = m.reportedElapsed ?? watch.elapsed;
            lastAckAt = DateTime.now();
            if (warmupAck == null &&
                ackedElapsed >= const Duration(milliseconds: 500)) {
              warmupAck = SpeedtestByteSample(ackedElapsed, acked);
            }
            if (DateTime.now().difference(lastProgressAt) >=
                const Duration(milliseconds: 200)) {
              lastProgressAt = DateTime.now();
              onProgress?.call(SpeedtestProgress(
                phase: SpeedtestPhase.upload,
                downloadMbps: down.mbps,
                uploadMbps: _uploadMbps(acked, ackedElapsed, warmupAck),
                latencyMs: _minOf(<double?>[down.minRttMs, _minOf(minRtts)]),
                bytesDown: down.bytes,
                bytesUp: acked,
                serverLabel: candidate.serverLabel,
              ));
            }
          }
        }
      },
      onError: (Object e) {
        streamError = e;
        socketClosed = true;
      },
      onDone: () => socketClosed = true,
      cancelOnError: true,
    );
    // Dart WebSocket.add 没有背压：不节流会把数据堆在本地缓冲里，
    // 既爆内存又虚报速度。按服务器回报的已收字节控制在途量。
    const int maxInFlight = 8 * 1024 * 1024;
    int chunkSize = 8 * 1024;
    try {
      while (!socketClosed &&
          !token.isCancelled &&
          watch.elapsed < options.uploadDuration &&
          sent < options.maxBytesPerDirection) {
        if (sent - acked > maxInFlight) {
          if (DateTime.now().difference(lastAckAt) > options.stallTimeout) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
          continue;
        }
        final int size = min(chunkSize, payload.length);
        ws.add(Uint8List.sublistView(payload, 0, size));
        sent += size;
        // 按 NDT7 规范附录缩放：消息大小不超过已发量 1/16 时
        // 才翻倍，上限 1 MiB。无条件每条翻倍会在慢上行上过早
        // 塞出 1 MiB 大消息，服务器迟迟读不完一条。
        if (chunkSize < payload.length && chunkSize <= sent ~/ 16) {
          chunkSize *= 2;
        }
        // 让出事件循环收测量消息，避免发送循环饿死接收。
        await Future<void>.delayed(Duration.zero);
      }
      // 等服务器回报追上已发量（最多 1.5s），最终速度只认回报。
      final DateTime waitUntil =
          DateTime.now().add(const Duration(milliseconds: 1500));
      while (!socketClosed &&
          !token.isCancelled &&
          acked < sent &&
          DateTime.now().isBefore(waitUntil)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    } catch (e) {
      streamError ??= e;
    } finally {
      await sub.cancel();
      // 同下载：不 await 关闭握手，服务器不理关闭帧时不拖整轮。
      ws.close().ignore();
    }
    watch.stop();
    token.throwIfCancelled();
    if (acked <= 0) {
      final Object? error = streamError;
      if (error != null) {
        throw _mapError(error, '上传测速');
      }
      throw SpeedtestException(
        SpeedtestErrorKind.protocol,
        '服务器在时限内未回报已收字节（本地已排队发送约 '
        '${formatSpeedtestBytes(sent)}，不按本地缓冲估算），'
        '请重试或换测速源',
      );
    }
    final bool stalled =
        DateTime.now().difference(lastAckAt) > options.stallTimeout &&
            watch.elapsed < options.uploadDuration;
    return _DirectionOutcome(
      mbps: _uploadMbps(acked, ackedElapsed, warmupAck),
      bytes: acked,
      minRttMs: _minOf(minRtts),
      jitterMs: _median(rttVars),
      handshakeMs: handshake.elapsedMicroseconds / 1000,
      error: stalled ? '中途长时间无服务器回报，结果可能偏低' : null,
    );
  }

  double? _uploadMbps(
      int acked, Duration ackedElapsed, SpeedtestByteSample? warmupAck) {
    if (ackedElapsed > const Duration(seconds: 2) &&
        warmupAck != null &&
        warmupAck.elapsed < ackedElapsed &&
        warmupAck.bytes < acked) {
      return speedtestGoodputMbps(
        totalBytes: acked - warmupAck.bytes,
        elapsed: ackedElapsed - warmupAck.elapsed,
      );
    }
    return speedtestGoodputMbps(totalBytes: acked, elapsed: ackedElapsed);
  }

  // ---- 自定义 LibreSpeed 后端 ------------------------------------------

  Future<SpeedtestResult> _runLibre(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    void Function(SpeedtestProgress)? onProgress,
  ) async {
    final DateTime startedAt = DateTime.now();
    final Uri base = request.source.baseUrl!;
    final HttpClient client = _client(request);
    token.onCancel(() => client.close(force: true));
    try {
      // 延迟阶段同时探明后端目录：填站点根时自动试 backend/。
      onProgress?.call(const SpeedtestProgress(phase: SpeedtestPhase.latency));
      final ({Uri base, List<double> samples}) latency =
          await _libreLatency(request, token, client, base);
      final double latencyMs = latency.samples.reduce(min);
      final double? jitter = speedtestJitterMs(latency.samples);
      onProgress?.call(SpeedtestProgress(
        phase: SpeedtestPhase.download,
        latencyMs: latencyMs,
        jitterMs: jitter,
        serverLabel: base.host,
      ));
      final List<String> errors = <String>[];
      _DirectionOutcome? down;
      try {
        down = await _libreDownload(request, token, client, latency.base,
            latencyMs, jitter, onProgress);
        if (down.error != null) errors.add('下载：${down.error}');
      } on SpeedtestException catch (e) {
        if (e.isCancelled) rethrow;
        errors.add('下载：${e.message}');
      }
      _DirectionOutcome? up;
      try {
        up = await _libreUpload(request, token, client, latency.base, down,
            latencyMs, jitter, onProgress);
        if (up.error != null) errors.add('上传：${up.error}');
      } on SpeedtestException catch (e) {
        if (e.isCancelled) rethrow;
        errors.add('上传：${e.message}');
      }
      if (down == null && up == null) {
        throw SpeedtestException(SpeedtestErrorKind.network, errors.join('；'));
      }
      return _result(
        request,
        startedAt: startedAt,
        serverLabel: base.host,
        down: down,
        up: up,
        latencyMs: latencyMs,
        jitterMs: jitter,
        latencyBasis: 'http-rtt',
        errors: errors,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<({Uri base, List<double> samples})> _libreLatency(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    HttpClient client,
    Uri base,
  ) async {
    final List<Uri> candidates = <Uri>[
      base,
      if (!base.path.endsWith('/backend/')) base.resolve('backend/'),
    ];
    Object? lastError;
    for (final Uri candidate in candidates) {
      final List<double> samples = <double>[];
      for (int i = 0; i < 5; i++) {
        token.throwIfCancelled();
        final Stopwatch watch = Stopwatch()..start();
        try {
          final Uri url = candidate.resolve(
              'empty.php?r=${DateTime.now().microsecondsSinceEpoch}-$i');
          final HttpClientRequest req =
              await client.getUrl(url).timeout(request.options.connectTimeout);
          req.headers
            ..set(HttpHeaders.cacheControlHeader, 'no-cache')
            ..set(HttpHeaders.acceptEncodingHeader, 'identity');
          final HttpClientResponse resp =
              await req.close().timeout(request.options.connectTimeout);
          await resp.drain<void>().timeout(request.options.connectTimeout);
          watch.stop();
          if (resp.statusCode != 200) {
            throw SpeedtestException(
                SpeedtestErrorKind.http, '后端延迟探测返回 HTTP ${resp.statusCode}');
          }
          samples.add(watch.elapsedMicroseconds / 1000);
        } catch (e) {
          token.throwIfCancelled();
          lastError = e;
          break;
        }
      }
      if (samples.length >= 3) {
        // 丢掉第一次（建连 + TLS），其余才是往返口径。
        return (base: candidate, samples: samples.skip(1).toList());
      }
    }
    throw _mapError(
        lastError ?? 'no response', '连接自定义后端（确认地址是 LibreSpeed 后端目录）');
  }

  Future<_DirectionOutcome> _libreDownload(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    HttpClient client,
    Uri base,
    double latencyMs,
    double? jitter,
    void Function(SpeedtestProgress)? onProgress,
  ) async {
    final SpeedtestOptions options = request.options;
    final Stopwatch watch = Stopwatch()..start();
    int bytes = 0;
    // 与 NDT7 下载一致：从首字节计时，建连 / TTFB 的空等
    // 不进分母、也不占预热窗。
    Duration? firstByteAt;
    Duration elapsedNow() {
      final Duration? anchor = firstByteAt;
      return anchor == null ? Duration.zero : watch.elapsed - anchor;
    }

    final List<SpeedtestByteSample> samples = <SpeedtestByteSample>[];
    DateTime lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      while (elapsedNow() < options.downloadDuration &&
          watch.elapsed < options.downloadDuration + options.connectTimeout &&
          bytes < options.maxBytesPerDirection) {
        token.throwIfCancelled();
        final Uri url = base.resolve(
            'garbage.php?ckSize=25&r=${DateTime.now().microsecondsSinceEpoch}');
        final HttpClientRequest req =
            await client.getUrl(url).timeout(options.connectTimeout);
        req.headers
          ..set(HttpHeaders.cacheControlHeader, 'no-cache')
          ..set(HttpHeaders.acceptEncodingHeader, 'identity');
        final HttpClientResponse resp =
            await req.close().timeout(options.connectTimeout);
        if (resp.statusCode != 200) {
          await resp.drain<void>().catchError((Object _) {});
          throw SpeedtestException(
              SpeedtestErrorKind.http, '下载端点返回 HTTP ${resp.statusCode}');
        }
        await for (final List<int> chunk
            in resp.timeout(options.stallTimeout)) {
          firstByteAt ??= watch.elapsed;
          bytes += chunk.length;
          final Duration elapsed = elapsedNow();
          if (samples.isEmpty ||
              elapsed - samples.last.elapsed >=
                  const Duration(milliseconds: 100)) {
            samples.add(SpeedtestByteSample(elapsed, bytes));
          }
          if (DateTime.now().difference(lastProgressAt) >=
              const Duration(milliseconds: 200)) {
            lastProgressAt = DateTime.now();
            onProgress?.call(SpeedtestProgress(
              phase: SpeedtestPhase.download,
              downloadMbps: speedtestGoodputMbps(
                  totalBytes: bytes, elapsed: elapsed, samples: samples),
              latencyMs: latencyMs,
              jitterMs: jitter,
              bytesDown: bytes,
              serverLabel: base.host,
            ));
          }
          if (elapsed >= options.downloadDuration ||
              bytes >= options.maxBytesPerDirection ||
              token.isCancelled) {
            break;
          }
        }
      }
    } catch (e) {
      token.throwIfCancelled();
      if (bytes <= 0) throw _mapError(e, '下载测速');
      return _DirectionOutcome(
        mbps: speedtestGoodputMbps(
            totalBytes: bytes, elapsed: elapsedNow(), samples: samples),
        bytes: bytes,
        error: '中途中断，结果按已收字节计算',
      );
    }
    token.throwIfCancelled();
    if (bytes <= 0) {
      throw const SpeedtestException(SpeedtestErrorKind.protocol, '下载端点未返回数据');
    }
    return _DirectionOutcome(
      mbps: speedtestGoodputMbps(
          totalBytes: bytes, elapsed: elapsedNow(), samples: samples),
      bytes: bytes,
    );
  }

  Future<_DirectionOutcome> _libreUpload(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    HttpClient client,
    Uri base,
    _DirectionOutcome? down,
    double latencyMs,
    double? jitter,
    void Function(SpeedtestProgress)? onProgress,
  ) async {
    final SpeedtestOptions options = request.options;
    final Uint8List payload = _randomPayload(1024 * 1024);
    final Stopwatch watch = Stopwatch()..start();
    int acked = 0;
    final List<SpeedtestByteSample> samples = <SpeedtestByteSample>[];
    DateTime lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      // 只数服务器已完整接收（200）的 POST：本地缓冲不算，
      // 最后一包没发完就不计，结果偏保守但不虚报。
      while (watch.elapsed < options.uploadDuration &&
          acked < options.maxBytesPerDirection) {
        token.throwIfCancelled();
        final Uri url = base
            .resolve('empty.php?r=${DateTime.now().microsecondsSinceEpoch}');
        final HttpClientRequest req =
            await client.postUrl(url).timeout(options.connectTimeout);
        req.headers
          ..set(HttpHeaders.cacheControlHeader, 'no-cache')
          ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
        req.contentLength = payload.length;
        req.add(payload);
        final HttpClientResponse resp = await req
            .close()
            .timeout(options.stallTimeout + const Duration(seconds: 5));
        await resp.drain<void>().timeout(options.connectTimeout);
        if (resp.statusCode != 200) {
          throw SpeedtestException(SpeedtestErrorKind.http,
              '上传端点返回 HTTP ${resp.statusCode}（后端可能限制了 POST 大小）');
        }
        acked += payload.length;
        samples.add(SpeedtestByteSample(watch.elapsed, acked));
        if (DateTime.now().difference(lastProgressAt) >=
            const Duration(milliseconds: 200)) {
          lastProgressAt = DateTime.now();
          onProgress?.call(SpeedtestProgress(
            phase: SpeedtestPhase.upload,
            downloadMbps: down?.mbps,
            uploadMbps: speedtestGoodputMbps(
                totalBytes: acked, elapsed: watch.elapsed, samples: samples),
            latencyMs: latencyMs,
            jitterMs: jitter,
            bytesDown: down?.bytes ?? 0,
            bytesUp: acked,
            serverLabel: base.host,
          ));
        }
      }
    } catch (e) {
      token.throwIfCancelled();
      if (acked <= 0) throw _mapError(e, '上传测速');
      return _DirectionOutcome(
        mbps: speedtestGoodputMbps(
            totalBytes: acked, elapsed: watch.elapsed, samples: samples),
        bytes: acked,
        error: '中途中断，结果按服务器已收字节计算',
      );
    }
    token.throwIfCancelled();
    if (acked <= 0) {
      throw const SpeedtestException(
          SpeedtestErrorKind.protocol, '上传端点未确认接收任何数据');
    }
    return _DirectionOutcome(
      mbps: speedtestGoodputMbps(
          totalBytes: acked, elapsed: watch.elapsed, samples: samples),
      bytes: acked,
    );
  }

  /// 不可压缩的填充数据（xorshift 快速生成，避免全零被中间
  /// 环节压缩虚报）。同一缓冲复用发送。
  Uint8List _randomPayload(int length) {
    final Uint8List out = Uint8List(length);
    int state = Random.secure().nextInt(0x7fffffff) | 1;
    for (int i = 0; i < length; i++) {
      state ^= state << 13;
      state ^= state >> 17;
      state ^= state << 5;
      out[i] = state & 0xff;
    }
    return out;
  }
}

extension on Future<void> {
  void ignore() => catchError((Object _) {});
}
