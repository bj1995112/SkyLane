/// STUN / NAT 类型检测数据层：真发 UDP binding request 实测，
/// 不做任何展示型假数据。
///
/// 出口选择复用网络卡 / 带宽测速的探针口径（见
/// core/probe_auth.dart 与 data/bandwidth_speedtest.dart 的
/// SpeedtestExitKind 形态）：
/// - 选池：经本地混合入站 SOCKS5 UDP ASSOCIATE，以
///   `probe-<poolId>` 认证，编译器置顶规则把该用户的 UDP
///   路由到所选出口池，测到的就是该池出口的 UDP 映射；
/// - 实际路线：同一 SOCKS5 UDP 通道带普通本地用户
///   `skylane-local`，按当前分流规则走（局域网共享占混合
///   端口时凭据解析器自动换局域网凭据，这也是该模式下唯一
///   可测口径）；
/// - 直连：本机 UDP socket 直发，不经内核。按本工程既有
///   口径，本应用自身流量被排除出 TUN，所以这是真实直连，
///   测的是本地网络（路由器 / 运营商 CGNAT）的 NAT。
///   它与测速的「内核直连」不同：只有本机 socket 能在多个
///   目的地之间复用同一本地端口，映射分类才干净。
///
/// 为什么不用 HTTP 代理：STUN 是 UDP，HTTP 代理走不了；
/// 混合入站同时是 SOCKS5 入站，UDP ASSOCIATE 是唯一能带
/// auth_user 选池的 UDP 通道。凭据一律经
/// [resolveInternalProxyCredential] 解析，不在别处拼密码。
/// 局域网共享占用混合端口时探针用户不下发，选池诚实拒绝，
/// 只允许实际路线（与测速 / 网络卡同一判定，面板负责明示，
/// 本层负责兜底校验）。
///
/// 判定诚实口径（现代 NAT 分类本就模糊，不给假精确结论）：
/// 同一本地 socket 先后向至少两台不同 STUN 服务器发
/// binding request，比较服务器看到的映射地址（
/// XOR-MAPPED-ADDRESS）：
/// - 全部无响应：UDP 不通 / 被拦截（分不清是本地防火墙、
///   运营商、节点不支持 UDP 还是服务器故障，依据里写明）；
/// - 映射地址与本机网卡地址一致（仅直连可判）：开放 /
///   无 NAT；
/// - 两台服务器看到的映射 IP:端口完全一致：锥形类倾向
///   （端点无关映射；全锥 / 受限锥 / 端口受限锥需要过滤
///   行为测试，现代 STUN 服务器普遍不支持 RFC3489 的
///   CHANGE-REQUEST，本工具不假装能区分）；
/// - 映射 IP 一致但端口随目的地变化：对称类倾向；
/// - 映射 IP 也随目的地变化：对称 / 多出口倾向（也可能
///   是 CGNAT 地址池或节点多出口轮换）；
/// - 只有一台服务器响应：只确认 UDP 通、映射已知，
///   类型无法判定。
/// 走池 / 实际路线时多一层不确定性：内核与节点可能为每个
/// 目的地新建 UDP 会话，映射端口随目的地变化未必是 NAT
/// 对称，所以该路线下「对称」只报倾向并注明这一混杂因素；
/// 反之映射完全一致时结论反而更强。本工具只诊断，不自动
/// 改选节点 / 池选择。
///
/// STUN 服务器为公开服务：Google 的 stun.l.google.com /
/// stun1.l.google.com（19302）与 Cloudflare 的
/// stun.cloudflare.com（3478）。请求只含随机事务 ID，
/// 服务器会看到本次出口 IP；面板在开始前明示，用户点
/// 开始即知情。走池时目的地以域名形式交给内核解析，
/// 不在本机先解析（避免把解析留在本地、也让服务器选择
/// 跟随出口侧 DNS）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../core/probe_auth.dart';

/// 数据层展示文案的中英选择：面板按界面语言经
/// [StunRequest.english] / classifyNat 的 english 传入，
/// 默认中文保持既有口径（判定与测试不变）。
String _pick(bool english, String zh, String en) => english ? en : zh;

/// 服务器展示名本地化：默认表里的「（备用）」后缀在英文
/// 界面下换成 (backup)；调用方自带的其他名称原样保留
/// （用户数据，不翻译）。
String _serverLabel(StunServer server, bool english) =>
    english ? server.label.replaceAll('（备用）', ' (backup)') : server.label;

/// 观测错误本地化：本层生成的已知错误在英文下映射；
/// 通道 / 服务器返回的动态原文（OS 错误、error reason
/// 等）原样保留，无法预先翻译。
String _observationError(String error, bool english) {
  if (!english) return error;
  switch (error) {
    case '超时无响应':
      return 'timed out, no response';
    case '超时':
      return 'timed out';
    case '响应报文不合法':
      return 'invalid response packet';
    case '响应缺少映射地址':
      return 'response missing mapped address';
  }
  if (error.startsWith('服务器返回错误 ')) {
    return error
        .replaceFirst('服务器返回错误 ', 'server returned error ')
        .replaceAll('（', ' (')
        .replaceAll('）', ')');
  }
  return error;
}

/// 一台公开 STUN 服务器。来源见库注释；只用 binding
/// request，不带任何账号 / 令牌。
class StunServer {
  const StunServer(this.host, this.port, this.label);

  final String host;
  final int port;

  /// 展示名（含运营方），结果依据里引用。
  final String label;

  String get endpoint => '$host:$port';
}

/// 默认服务器：两家运营方、三个主机，判定至少需要两台
/// 不同目的地有响应；第一台无响应时自动试下一台。
const List<StunServer> kDefaultStunServers = <StunServer>[
  StunServer('stun.l.google.com', 19302, 'Google STUN'),
  StunServer('stun.cloudflare.com', 3478, 'Cloudflare STUN'),
  StunServer('stun1.l.google.com', 19302, 'Google STUN（备用）'),
];

// ---------------------------------------------------------------------------
// 出口 / 请求 / 取消（形态对齐 bandwidth_speedtest 的出口模型）
// ---------------------------------------------------------------------------

enum StunExitKind { pool, direct, actualRoute }

/// 一次检测要测的出口。直连语义见库注释（本机 socket）。
class StunExit {
  const StunExit._(this.kind, this.label, this.poolId);

  /// 指定出口池（经 SOCKS5 UDP + `probe-<poolId>`）。
  const StunExit.pool(String poolId, String label)
      : this._(StunExitKind.pool, label, poolId);

  /// 本机直连（UDP socket 直发，不经内核 / TUN）。
  const StunExit.direct([String label = '直连（本机）'])
      : this._(StunExitKind.direct, label, null);

  /// 实际路线（SOCKS5 UDP + 普通本地用户，按分流规则走）。
  const StunExit.actualRoute([String label = '实际路线'])
      : this._(StunExitKind.actualRoute, label, null);

  final StunExitKind kind;

  /// 展示名（池名 / 直连 / 实际路线）。
  final String label;
  final String? poolId;

  /// 混合入站用户名：池走探针用户，实际路线走普通本地
  /// 用户（局域网模式下解析器自动换局域网凭据）。直连不
  /// 经混合入站，此值不使用。
  String get probeUsername => switch (kind) {
        StunExitKind.pool => probeUsernameForPool(poolId!),
        StunExitKind.direct => kProbeDirectUsername,
        StunExitKind.actualRoute => kLocalProxyUsername,
      };

  /// 是否经内核 SOCKS5 UDP 通道（映射分类带会话分配
  /// 混杂因素，见库注释）。
  bool get viaKernel => kind != StunExitKind.direct;
}

/// 一次检测请求。面板组装后交给 [StunNatRunner]。
class StunRequest {
  const StunRequest({
    required this.exit,
    required this.proxyPort,
    this.probeAvailable = true,
    this.probeUnavailableReason,
    this.english = false,
    this.servers = kDefaultStunServers,
    this.perServerTimeout = const Duration(milliseconds: 2500),
  });

  final StunExit exit;

  /// 本地混合入站端口；0 = 未连接 / 混合端口关闭。
  /// 直连不使用此端口。
  final int proxyPort;

  /// 探针用户当前是否下发（局域网共享占混合端口时为
  /// false，与测速同一口径）。
  final bool probeAvailable;
  final String? probeUnavailableReason;

  /// true 时判定依据 / 路线说明 / 错误信息用英文（面板按
  /// 界面语言传）；默认中文。出口展示名由调用方按语言组装。
  final bool english;
  final List<StunServer> servers;

  /// 单台服务器总等待（含重传）。三台全超时约 7.5 秒封顶。
  final Duration perServerTimeout;
}

enum StunErrorKind { cancelled, unavailable, protocol }

/// 检测无法进行（出口不可用 / 已取消）时抛出。UDP 不通、
/// SOCKS 关联被拒等「测到了坏结果」不走这里，而是作为
/// [StunProbeResult] 返回，方便直连 / 走池对比展示。
class StunException implements Exception {
  const StunException(this.kind, this.message);

  final StunErrorKind kind;
  final String message;

  bool get isCancelled => kind == StunErrorKind.cancelled;

  @override
  String toString() => message;
}

/// 取消句柄：面板点取消 / 销毁时调用，传输层关 socket
/// 并以 [StunErrorKind.cancelled] 结束。
class StunCancelToken {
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

  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void throwIfCancelled() {
    if (_cancelled) {
      throw const StunException(StunErrorKind.cancelled, '检测已取消');
    }
  }
}

/// 运行中进度：当前在测哪条出口、哪台服务器。
class StunProgress {
  const StunProgress({
    required this.exitLabel,
    required this.serverLabel,
    required this.serverIndex,
    required this.serverCount,
  });

  final String exitLabel;
  final String serverLabel;
  final int serverIndex;
  final int serverCount;
}

// ---------------------------------------------------------------------------
// STUN 报文编解码（RFC5389 binding，自写）
// ---------------------------------------------------------------------------

const int kStunMagicCookie = 0x2112A442;
const int _typeBindingRequest = 0x0001;
const int _typeBindingSuccess = 0x0101;
const int _typeBindingError = 0x0111;
const int _attrMappedAddress = 0x0001;
const int _attrErrorCode = 0x0009;
const int _attrXorMappedAddress = 0x0020;
const int _attrOtherAddress = 0x802c;

/// 随机 12 字节事务 ID。
Uint8List newStunTransactionId([Random? random]) {
  final Random rng = random ?? Random.secure();
  return Uint8List.fromList(List<int>.generate(12, (_) => rng.nextInt(256)));
}

/// 编码 binding request：20 字节头、无属性。只含随机
/// 事务 ID，不带软件名等可识别信息。
Uint8List buildStunBindingRequest(Uint8List transactionId) {
  if (transactionId.length != 12) {
    throw ArgumentError('事务 ID 必须为 12 字节');
  }
  final Uint8List out = Uint8List(20);
  final ByteData view = ByteData.sublistView(out);
  view.setUint16(0, _typeBindingRequest);
  view.setUint16(2, 0);
  view.setUint32(4, kStunMagicCookie);
  out.setRange(8, 20, transactionId);
  return out;
}

/// 解析出的 binding 响应。地址为文本形式（IPv4 点分 /
/// IPv6 冒号），端口为服务器看到的映射端口。
class StunBindingResponse {
  const StunBindingResponse({
    required this.transactionId,
    this.mappedAddress,
    this.mappedPort,
    this.mappedIsXor = false,
    this.otherAddress,
    this.otherPort,
    this.errorCode,
    this.errorReason,
  });

  final Uint8List transactionId;

  /// 服务器看到的本端映射地址（优先 XOR-MAPPED-ADDRESS，
  /// 缺失时退回 MAPPED-ADDRESS；[mappedIsXor] 标明来源）。
  final String? mappedAddress;
  final int? mappedPort;
  final bool mappedIsXor;

  /// OTHER-ADDRESS（服务器的另一地址），仅作信息展示，
  /// 不据此做过滤行为判定（见库注释）。
  final String? otherAddress;
  final int? otherPort;

  final int? errorCode;
  final String? errorReason;

  bool get isError => errorCode != null;
  bool get hasMapping => mappedAddress != null && mappedPort != null;
  String? get mappedEndpoint =>
      hasMapping ? formatEndpoint(mappedAddress!, mappedPort!) : null;
}

/// `ip:port` / `[ipv6]:port` 展示格式。
String formatEndpoint(String address, int port) =>
    address.contains(':') ? '[$address]:$port' : '$address:$port';

String _formatAddressBytes(Uint8List bytes) {
  if (bytes.length == 4) return bytes.join('.');
  // IPv6：用 dart:io 规范化压缩形式，与网卡地址字符串可比。
  return InternetAddress.fromRawAddress(bytes).address;
}

/// 解析 binding 响应。报文不合法 / 事务 ID 不匹配 /
/// 不是 binding success|error 时返回 null（调用方继续
/// 等待或按超时处理，绝不把杂包当结果）。
StunBindingResponse? parseStunBindingResponse(
  List<int> data, {
  Uint8List? expectedTransactionId,
}) {
  if (data.length < 20) return null;
  final Uint8List bytes = data is Uint8List ? data : Uint8List.fromList(data);
  final ByteData view = ByteData.sublistView(bytes);
  final int type = view.getUint16(0);
  if (type != _typeBindingSuccess && type != _typeBindingError) {
    return null;
  }
  if ((type & 0xC000) != 0) return null;
  final int length = view.getUint16(2);
  if (length % 4 != 0 || 20 + length > bytes.length) return null;
  if (view.getUint32(4) != kStunMagicCookie) return null;
  final Uint8List txn = Uint8List.sublistView(bytes, 8, 20);
  if (expectedTransactionId != null) {
    if (expectedTransactionId.length != 12) return null;
    for (int i = 0; i < 12; i++) {
      if (txn[i] != expectedTransactionId[i]) return null;
    }
  }

  String? mappedAddress;
  int? mappedPort;
  bool mappedIsXor = false;
  String? plainAddress;
  int? plainPort;
  String? otherAddress;
  int? otherPort;
  int? errorCode;
  String? errorReason;

  int offset = 20;
  final int end = 20 + length;
  while (offset + 4 <= end) {
    final int attrType = view.getUint16(offset);
    final int attrLength = view.getUint16(offset + 2);
    final int valueStart = offset + 4;
    if (valueStart + attrLength > end) return null;
    final Uint8List value =
        Uint8List.sublistView(bytes, valueStart, valueStart + attrLength);

    (String, int)? decodeAddress({required bool xor}) {
      if (value.length < 4) return null;
      final int family = value[1];
      int port = (value[2] << 8) | value[3];
      if (xor) port ^= (kStunMagicCookie >> 16) & 0xFFFF;
      if (family == 0x01) {
        if (value.length < 8) return null;
        final Uint8List addr = Uint8List.fromList(value.sublist(4, 8));
        if (xor) {
          for (int i = 0; i < 4; i++) {
            addr[i] ^= (kStunMagicCookie >> (24 - 8 * i)) & 0xFF;
          }
        }
        return (_formatAddressBytes(addr), port);
      }
      if (family == 0x02) {
        if (value.length < 20) return null;
        final Uint8List addr = Uint8List.fromList(value.sublist(4, 20));
        if (xor) {
          // IPv6 XOR 掩码 = magic cookie + 事务 ID。
          final Uint8List mask = Uint8List(16)
            ..setRange(0, 4, <int>[
              (kStunMagicCookie >> 24) & 0xFF,
              (kStunMagicCookie >> 16) & 0xFF,
              (kStunMagicCookie >> 8) & 0xFF,
              kStunMagicCookie & 0xFF,
            ])
            ..setRange(4, 16, txn);
          for (int i = 0; i < 16; i++) {
            addr[i] ^= mask[i];
          }
        }
        return (_formatAddressBytes(addr), port);
      }
      return null;
    }

    switch (attrType) {
      case _attrXorMappedAddress:
        final (String, int)? decoded = decodeAddress(xor: true);
        if (decoded != null) {
          mappedAddress = decoded.$1;
          mappedPort = decoded.$2;
          mappedIsXor = true;
        }
      case _attrMappedAddress:
        final (String, int)? decoded = decodeAddress(xor: false);
        if (decoded != null) {
          plainAddress = decoded.$1;
          plainPort = decoded.$2;
        }
      case _attrOtherAddress:
        final (String, int)? decoded = decodeAddress(xor: false);
        if (decoded != null) {
          otherAddress = decoded.$1;
          otherPort = decoded.$2;
        }
      case _attrErrorCode:
        if (value.length >= 4) {
          errorCode = (value[2] & 0x07) * 100 + value[3];
          if (value.length > 4) {
            errorReason = String.fromCharCodes(value.sublist(4)).trim();
          }
        }
      default:
        break; // 未知属性跳过（SOFTWARE / FINGERPRINT 等）。
    }
    offset = valueStart + attrLength + ((4 - attrLength % 4) % 4);
  }

  if (type == _typeBindingError && errorCode == null) {
    errorCode = 0;
  }
  return StunBindingResponse(
    transactionId: Uint8List.fromList(txn),
    mappedAddress: mappedAddress ?? plainAddress,
    mappedPort: mappedPort ?? plainPort,
    mappedIsXor: mappedAddress != null && mappedIsXor,
    otherAddress: otherAddress,
    otherPort: otherPort,
    errorCode: errorCode,
    errorReason: errorReason,
  );
}

/// 编码 binding success 响应（假 transport / 回环测试用；
/// 生产代码只解析不生成）。
Uint8List buildStunBindingSuccess({
  required Uint8List transactionId,
  required String mappedAddress,
  required int mappedPort,
  bool xor = true,
  String? otherAddress,
  int? otherPort,
}) {
  final List<int> attrs = <int>[];
  void addAddressAttr(int type, String address, int port,
      {required bool applyXor}) {
    final InternetAddress parsed = InternetAddress(address);
    final Uint8List raw = Uint8List.fromList(parsed.rawAddress);
    final bool v6 = raw.length == 16;
    int wirePort = port;
    if (applyXor) {
      wirePort ^= (kStunMagicCookie >> 16) & 0xFFFF;
      if (!v6) {
        for (int i = 0; i < 4; i++) {
          raw[i] ^= (kStunMagicCookie >> (24 - 8 * i)) & 0xFF;
        }
      } else {
        final Uint8List mask = Uint8List(16)
          ..setRange(0, 4, <int>[
            (kStunMagicCookie >> 24) & 0xFF,
            (kStunMagicCookie >> 16) & 0xFF,
            (kStunMagicCookie >> 8) & 0xFF,
            kStunMagicCookie & 0xFF,
          ])
          ..setRange(4, 16, transactionId);
        for (int i = 0; i < 16; i++) {
          raw[i] ^= mask[i];
        }
      }
    }
    final int valueLength = 4 + raw.length;
    attrs
      ..add((type >> 8) & 0xFF)
      ..add(type & 0xFF)
      ..add((valueLength >> 8) & 0xFF)
      ..add(valueLength & 0xFF)
      ..add(0)
      ..add(v6 ? 0x02 : 0x01)
      ..add((wirePort >> 8) & 0xFF)
      ..add(wirePort & 0xFF)
      ..addAll(raw);
    while (attrs.length % 4 != 0) {
      attrs.add(0);
    }
  }

  addAddressAttr(
    xor ? _attrXorMappedAddress : _attrMappedAddress,
    mappedAddress,
    mappedPort,
    applyXor: xor,
  );
  if (otherAddress != null && otherPort != null) {
    addAddressAttr(_attrOtherAddress, otherAddress, otherPort, applyXor: false);
  }
  final Uint8List out = Uint8List(20 + attrs.length);
  final ByteData view = ByteData.sublistView(out);
  view.setUint16(0, _typeBindingSuccess);
  view.setUint16(2, attrs.length);
  view.setUint32(4, kStunMagicCookie);
  out.setRange(8, 20, transactionId);
  out.setRange(20, out.length, attrs);
  return out;
}

// ---------------------------------------------------------------------------
// 判定
// ---------------------------------------------------------------------------

enum NatVerdict {
  /// 全部服务器无响应：UDP 不通 / 被拦截。
  udpBlocked,

  /// 映射与本机网卡地址一致：开放 / 无 NAT（仅直连可判）。
  openNoNat,

  /// 映射与目的地无关：锥形类倾向。
  coneLike,

  /// 映射随目的地变化：对称类（或多出口）倾向。
  symmetricLike,

  /// UDP 通、映射已知，但证据不足以分类。
  udpOkUnknown,

  /// 通道本身失败（如 SOCKS 关联被拒），无法判定。
  inconclusive,
}

/// 单台服务器的一次观测。
class StunObservation {
  const StunObservation({
    required this.server,
    this.mappedAddress,
    this.mappedPort,
    this.sourceEndpoint,
    this.rttMs,
    this.attempts = 0,
    this.error,
  });

  final StunServer server;

  /// 服务器看到的映射（无响应 / 错误时为 null）。
  final String? mappedAddress;
  final int? mappedPort;

  /// 响应来源端点（服务器实际 IP:端口，能拿到才填）。
  final String? sourceEndpoint;

  final double? rttMs;

  /// 实际发送次数（含重传）。
  final int attempts;

  /// 本台失败原因（超时 / 错误响应 / 解析失败）。
  final String? error;

  bool get ok => mappedAddress != null && mappedPort != null;
  String? get mappedEndpoint =>
      ok ? formatEndpoint(mappedAddress!, mappedPort!) : null;
}

/// 判定结果：结论 + 依据（依据必须能支撑结论，面板原样
/// 展示，不另编文案）。
class NatClassification {
  const NatClassification(this.verdict, this.basis);

  final NatVerdict verdict;
  final List<String> basis;
}

/// 纯判定函数（可单测）。[viaKernel] 时映射端口变化带
/// 内核 / 节点会话分配混杂因素，结论降级为倾向并注明。
/// [localPort] / [localAddresses] 仅直连有意义。
NatClassification classifyNat({
  required List<StunObservation> observations,
  required bool viaKernel,
  int? localPort,
  List<String> localAddresses = const <String>[],
  bool english = false,
}) {
  final List<StunObservation> ok =
      observations.where((StunObservation o) => o.ok).toList();
  final List<String> basis = <String>[];

  if (ok.isEmpty) {
    basis.add(_pick(
        english,
        '${observations.length} 台 STUN 服务器均无响应（每台已重传），UDP 在这条出口上不通或被拦截',
        'None of the ${observations.length} STUN servers responded '
            '(each was retried); UDP does not work on this exit or is blocked'));
    basis.add(viaKernel
        ? _pick(
            english,
            '可能原因：节点不支持 UDP、内核 / 节点拦截 UDP，或出口侧防火墙丢弃；单凭本次结果分不清是哪一种',
            'Possible causes: the node lacks UDP support, the core / node '
                'blocks UDP, or an exit-side firewall drops it; this result '
                'alone cannot tell which')
        : _pick(
            english,
            '可能原因：本地防火墙、路由器或运营商拦截 UDP，或服务器不可达；单凭本次结果分不清是哪一种',
            'Possible causes: a local firewall, router or ISP blocks UDP, '
                'or the servers are unreachable; this result alone cannot '
                'tell which'));
    for (final StunObservation o in observations) {
      if (o.error != null) {
        basis.add('${_serverLabel(o.server, english)}'
            '${english ? ': ' : '：'}${_observationError(o.error!, english)}');
      }
    }
    return NatClassification(NatVerdict.udpBlocked, basis);
  }

  for (final StunObservation o in ok) {
    basis.add(_pick(
        english,
        '${o.server.label}（${o.server.endpoint}）看到的映射 '
            '${o.mappedEndpoint}'
            '${o.rttMs == null ? '' : '，往返 ${o.rttMs!.toStringAsFixed(0)} ms'}',
        '${_serverLabel(o.server, true)} (${o.server.endpoint}) saw '
            'mapping ${o.mappedEndpoint}'
            '${o.rttMs == null ? '' : ', round trip ${o.rttMs!.toStringAsFixed(0)} ms'}'));
  }
  final List<StunObservation> failed =
      observations.where((StunObservation o) => !o.ok).toList();
  for (final StunObservation o in failed) {
    basis.add(_pick(
        english,
        '${o.server.label} 无可用响应（${o.error ?? '超时'}），未计入判定',
        '${_serverLabel(o.server, true)} gave no usable response '
            '(${_observationError(o.error ?? '超时', true)}); excluded '
            'from the verdict'));
  }

  // 开放 / 无 NAT：仅直连且映射地址就是本机网卡地址。
  if (!viaKernel && localAddresses.isNotEmpty) {
    final Set<String> locals = <String>{
      for (final String a in localAddresses)
        if (InternetAddress.tryParse(a) case final InternetAddress parsed)
          parsed.address,
    };
    if (ok.every((StunObservation o) => locals.contains(o.mappedAddress))) {
      basis.add(_pick(
          english,
          '映射地址与本机网卡地址一致，地址没有被 NAT 改写（开放 / 无 NAT）',
          'The mapped address matches a local interface address; the '
              'address was not rewritten by NAT (open / no NAT)'));
      if (localPort != null &&
          ok.every((StunObservation o) => o.mappedPort == localPort)) {
        basis.add(_pick(english, '映射端口与本机发送端口一致（端口也未改写）',
            'The mapped port matches the local sending port (port not rewritten either)'));
      } else if (localPort != null) {
        basis.add(_pick(
            english,
            '映射端口与本机发送端口不同，端口被改写过，'
                '但地址未改写，对入站可达性的影响通常较小',
            'The mapped port differs from the local sending port (port '
                'rewritten), but the address was not, which usually has '
                'little effect on inbound reachability'));
      }
      return NatClassification(NatVerdict.openNoNat, basis);
    }
  }

  if (ok.length < 2) {
    basis.add(_pick(
        english,
        '只有一台服务器有响应：能确认 UDP 通、映射如上，'
            '但没有第二个目的地可比，NAT 类型无法判定',
        'Only one server responded: UDP works and the mapping is as '
            'above, but with no second destination to compare, the NAT '
            'type cannot be determined'));
    return NatClassification(NatVerdict.udpOkUnknown, basis);
  }

  final bool sameEndpoint = ok.every((StunObservation o) =>
      o.mappedAddress == ok.first.mappedAddress &&
      o.mappedPort == ok.first.mappedPort);
  final bool sameAddress = ok
      .every((StunObservation o) => o.mappedAddress == ok.first.mappedAddress);

  if (sameEndpoint) {
    basis.add(_pick(
        english,
        '不同目的地看到的映射 IP:端口完全一致（端点无关映射），属锥形类倾向',
        'Different destinations saw exactly the same mapped IP:port '
            '(endpoint-independent mapping): cone-like'));
    basis.add(_pick(
        english,
        '全锥 / 受限锥 / 端口受限锥的区别在过滤行为，'
            '现代 STUN 服务器普遍不支持该项测试，本工具不强行区分',
        'Full / restricted / port-restricted cone differ in filtering '
            'behaviour, which modern STUN servers generally cannot test; '
            'this tool does not force a distinction'));
    if (viaKernel) {
      basis.add(_pick(
          english,
          '走内核 / 节点时映射仍完全一致，说明该出口的 UDP 映射稳定',
          'The mapping stayed identical via the core / node, so this '
              "exit's UDP mapping is stable"));
    }
    return NatClassification(NatVerdict.coneLike, basis);
  }

  if (sameAddress) {
    basis.add(_pick(
        english,
        '映射 IP 一致但端口随目的地变化（端点相关映射），属对称类倾向',
        'The mapped IP is the same but the port changes per destination '
            '(endpoint-dependent mapping): symmetric-like'));
    if (viaKernel) {
      basis.add(_pick(
          english,
          '注意：内核 / 节点可能为每个目的地新建 UDP 会话，'
              '端口变化也可能来自会话分配，不必然是 NAT 对称',
          'Note: the core / node may open a new UDP session per '
              'destination, so the port change may come from session '
              'allocation rather than symmetric NAT'));
    }
    return NatClassification(NatVerdict.symmetricLike, basis);
  }

  basis.add(_pick(
      english,
      '映射 IP 也随目的地变化，属对称 / 多出口倾向'
          '（也可能是运营商 CGNAT 地址池或节点多出口轮换）',
      'The mapped IP also changes per destination: symmetric / '
          'multi-exit tendency (could also be an ISP CGNAT pool or '
          'rotating node exits)'));
  if (viaKernel) {
    basis.add(_pick(
        english,
        '走池时出口 IP 不稳定还会影响需要固定出口的服务，'
            '但本工具只诊断、不自动改选节点',
        'An unstable exit IP can also break services that need a fixed '
            'exit, but this tool only diagnoses and never changes node '
            'selection automatically'));
  }
  return NatClassification(NatVerdict.symmetricLike, basis);
}

/// 一条出口的完整检测结果。
class StunProbeResult {
  const StunProbeResult({
    required this.exit,
    required this.startedAt,
    required this.finishedAt,
    required this.verdict,
    required this.basis,
    required this.observations,
    required this.routeNote,
    this.localEndpoint,
    this.fatalError,
  });

  final StunExit exit;
  final DateTime startedAt;
  final DateTime finishedAt;
  final NatVerdict verdict;

  /// 判定依据（逐条展示）。
  final List<String> basis;
  final List<StunObservation> observations;

  /// 这条结果实际走的路线说明（防冒充：直连 / 选池 /
  /// 实际路线各写清）。
  final String routeNote;

  /// 直连时的本机发送端点（端口；地址为网卡地址集合的
  /// 概括，拿不到时只给端口）。
  final String? localEndpoint;

  /// 通道级失败（SOCKS 认证 / 关联被拒等），此时
  /// [verdict] 为 [NatVerdict.inconclusive]。
  final String? fatalError;

  bool get udpWorks =>
      verdict != NatVerdict.udpBlocked && verdict != NatVerdict.inconclusive;

  /// 首个成功观测的映射端点（展示用）。
  String? get primaryMappedEndpoint {
    for (final StunObservation o in observations) {
      if (o.ok) return o.mappedEndpoint;
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// 传输层（可注入假实现）
// ---------------------------------------------------------------------------

/// 一次收到的 UDP 数据报。
class StunDatagram {
  const StunDatagram(this.data, {this.sourceAddress, this.sourcePort});

  final Uint8List data;
  final String? sourceAddress;
  final int? sourcePort;

  String? get sourceEndpoint => sourceAddress == null || sourcePort == null
      ? null
      : formatEndpoint(sourceAddress!, sourcePort!);
}

/// 一条已建立的 UDP 通道（直连 socket 或一个 SOCKS5 UDP
/// 关联）。同一会话内多次 [exchange] 必须复用同一本地
/// 端点，否则映射比较无意义。
abstract class StunSession {
  /// 本地发送端口（直连判定端口改写用；经内核时为到
  /// 中继的本地端口，不参与判定）。
  int? get localPort;

  /// 本机网卡地址（仅直连；经内核返回空）。
  List<String> get localAddresses;

  /// 向 [host]:[port] 发送 [payload] 并等待一个被
  /// [accept] 接受的数据报；超时返回 null。杂包（不被
  /// accept 的数据报）忽略并继续等到超时。
  Future<StunDatagram?> exchange({
    required String host,
    required int port,
    required Uint8List payload,
    required Duration timeout,
    required bool Function(Uint8List data) accept,
    required StunCancelToken cancelToken,
  });

  Future<void> close();
}

/// 打开会话的传输层。生产实现 [RealStunTransport]，
/// 测试注入假实现。
abstract class StunTransport {
  /// 按 [request] 的出口打开会话。通道级失败抛
  /// [StunSessionException]（runner 转成 inconclusive
  /// 结果，不冒充 UDP 不通）。
  Future<StunSession> open(StunRequest request, StunCancelToken cancelToken);
}

/// 通道级失败（DNS / SOCKS 认证 / UDP 关联被拒等）。
class StunSessionException implements Exception {
  const StunSessionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 检测入口：校验出口可用性 → 逐台服务器实测（拿到两台
/// 成功观测即停）→ 分类。取消抛 [StunException]。
class StunNatRunner {
  StunNatRunner({StunTransport? transport})
      : transport = transport ?? RealStunTransport();

  final StunTransport transport;

  Future<StunProbeResult> run(
    StunRequest request, {
    StunCancelToken? cancelToken,
    void Function(StunProgress progress)? onProgress,
  }) async {
    _validate(request);
    final StunCancelToken token = cancelToken ?? StunCancelToken();
    token.throwIfCancelled();
    final DateTime startedAt = DateTime.now();
    final String routeNote = _routeNote(request);

    StunSession session;
    try {
      session = await transport.open(request, token);
    } on StunSessionException catch (e) {
      token.throwIfCancelled();
      return StunProbeResult(
        exit: request.exit,
        startedAt: startedAt,
        finishedAt: DateTime.now(),
        verdict: NatVerdict.inconclusive,
        basis: <String>[
          _pick(request.english, 'UDP 通道未能建立：${e.message}',
              'UDP channel could not be established: ${e.message}'),
          _pick(
              request.english,
              '这只能说明这条出口的 UDP 通道不可用（节点不支持 UDP、'
                  '关联被拒或认证失败等），不能据此判定 NAT 类型',
              'This only shows the UDP channel on this exit is unavailable '
                  '(node lacks UDP support, association refused, auth '
                  'failed, etc.); it says nothing about the NAT type'),
        ],
        observations: const <StunObservation>[],
        routeNote: routeNote,
        fatalError: e.message,
      );
    }

    final int? sessionLocalPort = session.localPort;
    final List<String> sessionLocalAddresses = session.localAddresses;
    final List<StunObservation> observations = <StunObservation>[];
    try {
      for (int i = 0; i < request.servers.length; i++) {
        token.throwIfCancelled();
        final int okCount =
            observations.where((StunObservation o) => o.ok).length;
        if (okCount >= 2) break;
        final StunServer server = request.servers[i];
        onProgress?.call(StunProgress(
          exitLabel: request.exit.label,
          serverLabel: _serverLabel(server, request.english),
          serverIndex: i,
          serverCount: request.servers.length,
        ));
        observations.add(await _probeServer(
          session,
          server,
          request.perServerTimeout,
          token,
          request.english,
        ));
      }
    } finally {
      await session.close();
    }
    token.throwIfCancelled();

    final NatClassification classification = classifyNat(
      observations: observations,
      viaKernel: request.exit.viaKernel,
      localPort: sessionLocalPort,
      localAddresses: sessionLocalAddresses,
      english: request.english,
    );
    return StunProbeResult(
      exit: request.exit,
      startedAt: startedAt,
      finishedAt: DateTime.now(),
      verdict: classification.verdict,
      basis: classification.basis,
      observations: observations,
      routeNote: routeNote,
      localEndpoint: request.exit.viaKernel || sessionLocalPort == null
          ? null
          : _pick(request.english, '本机发送端口 $sessionLocalPort',
              'Local sending port $sessionLocalPort'),
    );
  }

  /// 单台服务器：同一事务 ID 重传（0 / 500ms / 1200ms
  /// 节奏，封顶 [timeout]），只认事务 ID 匹配的响应。
  Future<StunObservation> _probeServer(
    StunSession session,
    StunServer server,
    Duration timeout,
    StunCancelToken token,
    bool english,
  ) async {
    final Uint8List txn = newStunTransactionId();
    final Uint8List payload = buildStunBindingRequest(txn);
    final Stopwatch watch = Stopwatch()..start();
    int attempts = 0;
    String? lastError;
    // 重传时刻表（相对开始）；最后一档等到总超时。
    const List<Duration> sendAt = <Duration>[
      Duration.zero,
      Duration(milliseconds: 500),
      Duration(milliseconds: 1200),
    ];
    for (int attempt = 0; attempt < sendAt.length; attempt++) {
      token.throwIfCancelled();
      final Duration elapsed = watch.elapsed;
      if (elapsed >= timeout) break;
      final Duration waitUntil =
          attempt + 1 < sendAt.length ? sendAt[attempt + 1] : timeout;
      Duration slice = waitUntil - elapsed;
      if (slice > timeout - elapsed) slice = timeout - elapsed;
      if (slice <= Duration.zero) slice = timeout - elapsed;
      attempts++;
      final StunDatagram? datagram;
      try {
        datagram = await session.exchange(
          host: server.host,
          port: server.port,
          payload: payload,
          timeout: slice,
          accept: (Uint8List data) =>
              parseStunBindingResponse(data, expectedTransactionId: txn) !=
              null,
          cancelToken: token,
        );
      } on StunSessionException catch (e) {
        // DNS 解析失败 / 发送失败等单台问题：记为本台观测
        // 错误并继续试下一台，不整轮崩掉、也不冒充超时。
        return StunObservation(
          server: server,
          attempts: attempts,
          error: e.message,
        );
      }
      token.throwIfCancelled();
      if (datagram == null) {
        lastError = _pick(english, '超时无响应', 'timed out, no response');
        continue;
      }
      final StunBindingResponse? response = parseStunBindingResponse(
        datagram.data,
        expectedTransactionId: txn,
      );
      if (response == null) {
        lastError = _pick(english, '响应报文不合法', 'invalid response packet');
        continue;
      }
      if (response.isError) {
        return StunObservation(
          server: server,
          sourceEndpoint: datagram.sourceEndpoint,
          attempts: attempts,
          error: _pick(
              english,
              '服务器返回错误 ${response.errorCode}'
                  '${response.errorReason == null || response.errorReason!.isEmpty ? '' : '（${response.errorReason}）'}',
              'server returned error ${response.errorCode}'
                  '${response.errorReason == null || response.errorReason!.isEmpty ? '' : ' (${response.errorReason})'}'),
        );
      }
      if (!response.hasMapping) {
        lastError =
            _pick(english, '响应缺少映射地址', 'response missing mapped address');
        continue;
      }
      return StunObservation(
        server: server,
        mappedAddress: response.mappedAddress,
        mappedPort: response.mappedPort,
        sourceEndpoint: datagram.sourceEndpoint,
        rttMs: watch.elapsedMicroseconds / 1000,
        attempts: attempts,
      );
    }
    return StunObservation(
      server: server,
      attempts: attempts,
      error: lastError ?? _pick(english, '超时无响应', 'timed out, no response'),
    );
  }

  void _validate(StunRequest request) {
    switch (request.exit.kind) {
      case StunExitKind.pool:
        if (request.proxyPort <= 0) {
          throw StunException(
              StunErrorKind.unavailable,
              _pick(
                  request.english,
                  '未连接或混合端口关闭，无法按出口池检测（连上后再测，或测本机直连）',
                  'Not connected or the mixed port is off; cannot measure '
                      'by exit pool (connect first, or measure direct)'));
        }
        if (!request.probeAvailable) {
          throw StunException(
            StunErrorKind.unavailable,
            request.probeUnavailableReason ??
                _pick(
                    request.english,
                    '当前配置下不可选池检测（探针用户未下发），只能测实际路线',
                    'Pool measurement is unavailable in the current setup '
                        '(probe user not provisioned); only the actual '
                        'route can be measured'),
          );
        }
      case StunExitKind.actualRoute:
        if (request.proxyPort <= 0) {
          throw StunException(
              StunErrorKind.unavailable,
              _pick(
                  request.english,
                  '未连接或混合端口关闭，没有实际路线可测（此时本机直连即基线）',
                  'Not connected or the mixed port is off; there is no '
                      'actual route to measure (direct is the baseline '
                      'right now)'));
        }
      case StunExitKind.direct:
        break; // 本机 socket 恒可测。
    }
    if (request.servers.isEmpty) {
      throw StunException(
          StunErrorKind.protocol,
          _pick(
              request.english, '没有可用的 STUN 服务器', 'No STUN servers available'));
    }
  }

  String _routeNote(StunRequest request) => switch (request.exit.kind) {
        StunExitKind.pool => _pick(
            request.english,
            '经本地混合入站 SOCKS5 UDP、以探针用户锁定「${request.exit.label}」出口实测',
            'Measured via local mixed-inbound SOCKS5 UDP with the probe '
                'user pinned to the "${request.exit.label}" exit'),
        StunExitKind.actualRoute => _pick(
            request.english,
            '经本地混合入站 SOCKS5 UDP、按当前分流规则的实际路线实测（不代表某个池）',
            'Measured via local mixed-inbound SOCKS5 UDP on the actual '
                'route from current routing rules (does not represent a '
                'specific pool)'),
        StunExitKind.direct => _pick(
            request.english,
            '本机 UDP socket 直连实测（本应用流量排除出 TUN，不经内核），反映本地网络 NAT',
            'Direct measurement via a local UDP socket (this app is '
                'excluded from the TUN and bypasses the core); reflects '
                'the local network NAT'),
      };
}

// ---------------------------------------------------------------------------
// 生产传输层：直连 socket / SOCKS5 UDP ASSOCIATE
// ---------------------------------------------------------------------------

/// 真传输。直连绑定本机 UDP socket 并在本机解析服务器
/// 域名（优先 IPv4，NAT 判定以 IPv4 为主）；选池 / 实际
/// 路线经混合入站 SOCKS5 UDP ASSOCIATE，目的地以域名
/// 形式交给内核（atyp=3），凭据经
/// [resolveInternalProxyCredential] 解析。
class RealStunTransport implements StunTransport {
  @override
  Future<StunSession> open(
      StunRequest request, StunCancelToken cancelToken) async {
    if (request.exit.kind == StunExitKind.direct) {
      return _DirectStunSession.open(cancelToken, english: request.english);
    }
    return _SocksUdpStunSession.open(request, cancelToken);
  }
}

/// 绑定本机 UDP socket：优先 IPv6 any（Linux / Android
/// 默认双栈，IPv4 目的地也能发），设备不支持 IPv6 时
/// 退回 IPv4。只绑 IPv4 时纯 IPv6 目的地发送会直接抛错。
Future<RawDatagramSocket> _bindUdpSocket() async {
  try {
    return await RawDatagramSocket.bind(InternetAddress.anyIPv6, 0);
  } catch (_) {
    return RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  }
}

/// 本机网卡地址（直连开放判定用）。取不到返回空，判定
/// 自动降级为不报开放，不编造。
Future<List<String>> _localInterfaceAddresses() async {
  try {
    final List<NetworkInterface> interfaces =
        await NetworkInterface.list(includeLoopback: true);
    return <String>[
      for (final NetworkInterface iface in interfaces)
        for (final InternetAddress addr in iface.addresses) addr.address,
    ];
  } catch (_) {
    return const <String>[];
  }
}

/// 基于 [RawDatagramSocket] 的会话基类：单 socket 复用、
/// 杂包过滤、取消关 socket。
abstract class _UdpSocketSession implements StunSession {
  _UdpSocketSession(this._socket, this._localAddresses, {this.english = false})
      : _localPort = _socket.port {
    // 单 socket 只挂一个常驻监听，exchange 之间靠 _pending
    // 分发：同一本地端点复用是映射比较的前提，反复
    // listen/cancel 既不可靠也可能丢包。
    _sub = _socket.listen(
      (RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = _socket.receive()) != null) {
          final _PendingExchange? pending = _pending;
          if (pending == null) continue;
          final StunDatagram? unwrapped = unwrap(datagram!);
          if (unwrapped != null && pending.accept(unwrapped.data)) {
            _finishPending(unwrapped);
          }
        }
      },
      onError: (Object _) => _finishPending(null),
      onDone: () => _finishPending(null),
    );
  }

  final RawDatagramSocket _socket;
  final List<String> _localAddresses;

  /// 通道错误文案语言（随请求传入，默认中文）。
  final bool english;

  /// 绑定时缓存：socket 关闭后读 port 会抛 SocketException，
  /// 而 runner 在关会话后还要用它写结果。
  final int _localPort;
  late final StreamSubscription<RawSocketEvent> _sub;
  _PendingExchange? _pending;
  bool _closed = false;

  @override
  int? get localPort => _localPort;

  @override
  List<String> get localAddresses => _localAddresses;

  /// 把 STUN 报文封装成线路数据报并给出目的地端点；
  /// 目的地无法解析时抛 [StunSessionException]（诚实报错，
  /// 不伪装成超时）。
  Future<({Uint8List wire, InternetAddress address, int port})> wrap(
    String host,
    int port,
    Uint8List payload,
  );

  /// 从线路数据报拆出 STUN 报文与来源；不合法返回 null。
  StunDatagram? unwrap(Datagram datagram);

  void _finishPending(StunDatagram? value) {
    final _PendingExchange? pending = _pending;
    if (pending == null) return;
    _pending = null;
    pending.timer.cancel();
    if (!pending.completer.isCompleted) {
      pending.completer.complete(value);
    }
  }

  @override
  Future<StunDatagram?> exchange({
    required String host,
    required int port,
    required Uint8List payload,
    required Duration timeout,
    required bool Function(Uint8List data) accept,
    required StunCancelToken cancelToken,
  }) async {
    if (_closed) return null;
    final ({Uint8List wire, InternetAddress address, int port}) wrapped =
        await wrap(host, port, payload);
    cancelToken.throwIfCancelled();
    final Completer<StunDatagram?> completer = Completer<StunDatagram?>();
    final Timer timer = Timer(timeout, () => _finishPending(null));
    _pending = _PendingExchange(accept, completer, timer);
    cancelToken.onCancel(() => _finishPending(null));
    try {
      // 发送返回 0（缓冲满等瞬时失败）时等超时由重传兜底，
      // 不误报通道失败；同步抛错（地址族不匹配 / 无权限）
      // 则明确报通道问题，不伪装成服务器无响应。
      _socket.send(wrapped.wire, wrapped.address, wrapped.port);
    } on SocketException catch (e) {
      _finishPending(null);
      throw StunSessionException(_pick(
          english,
          'UDP 发送失败（${e.osError?.message ?? e.message}）',
          'UDP send failed (${e.osError?.message ?? e.message})'));
    }
    return completer.future;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _finishPending(null);
    await _sub.cancel();
    _socket.close();
  }
}

class _PendingExchange {
  const _PendingExchange(this.accept, this.completer, this.timer);

  final bool Function(Uint8List data) accept;
  final Completer<StunDatagram?> completer;
  final Timer timer;
}

class _DirectStunSession extends _UdpSocketSession {
  _DirectStunSession(super.socket, super.localAddresses, {super.english});

  static Future<_DirectStunSession> open(StunCancelToken cancelToken,
      {bool english = false}) async {
    final RawDatagramSocket socket;
    try {
      socket = await _bindUdpSocket();
    } catch (e) {
      throw StunSessionException(_pick(
          english,
          '本机 UDP socket 绑定失败（${e.runtimeType}）',
          'Failed to bind a local UDP socket (${e.runtimeType})'));
    }
    cancelToken.onCancel(() {
      try {
        socket.close();
      } catch (_) {}
    });
    final List<String> addresses = await _localInterfaceAddresses();
    return _DirectStunSession(socket, addresses, english: english);
  }

  @override
  Future<({Uint8List wire, InternetAddress address, int port})> wrap(
    String host,
    int port,
    Uint8List payload,
  ) async {
    final InternetAddress? literal = InternetAddress.tryParse(host);
    if (literal != null) {
      return (wire: payload, address: literal, port: port);
    }
    final List<InternetAddress> resolved;
    try {
      resolved = await InternetAddress.lookup(host);
    } catch (_) {
      throw StunSessionException(_pick(english, 'STUN 服务器域名解析失败：$host',
          'Failed to resolve STUN server host: $host'));
    }
    if (resolved.isEmpty) {
      throw StunSessionException(_pick(english, 'STUN 服务器域名解析无结果：$host',
          'STUN server host resolved to nothing: $host'));
    }
    final InternetAddress chosen = resolved.firstWhere(
      (InternetAddress a) => a.type == InternetAddressType.IPv4,
      orElse: () => resolved.first,
    );
    return (wire: payload, address: chosen, port: port);
  }

  @override
  StunDatagram? unwrap(Datagram datagram) => StunDatagram(
        datagram.data,
        sourceAddress: datagram.address.address,
        sourcePort: datagram.port,
      );
}

/// SOCKS5 UDP ASSOCIATE 会话：TCP 控制连接保持到会话
/// 结束（关闭即终止关联），UDP 数据报带 SOCKS 头
/// （RSV 2B + FRAG 1B + ATYP + 目的地 + 端口）。
class _SocksUdpStunSession extends _UdpSocketSession {
  _SocksUdpStunSession(
    RawDatagramSocket socket,
    this._control,
    this._relayAddress,
    this._relayPort, {
    bool english = false,
  }) : super(socket, const <String>[], english: english);

  final Socket _control;
  final InternetAddress _relayAddress;
  final int _relayPort;

  static Future<_SocksUdpStunSession> open(
    StunRequest request,
    StunCancelToken cancelToken,
  ) async {
    final bool en = request.english;
    final InternalProxyCredential? credential = resolveInternalProxyCredential(
      port: request.proxyPort,
      username: request.exit.probeUsername,
    );
    if (credential == null) {
      throw StunSessionException(_pick(en, '混合端口不可用，无法建立 SOCKS5 UDP 通道',
          'Mixed port unavailable; cannot open a SOCKS5 UDP channel'));
    }
    final Socket control;
    try {
      control = await Socket.connect(
        InternetAddress.loopbackIPv4,
        request.proxyPort,
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      throw StunSessionException(_pick(
          en,
          '连接本地混合入站失败（内核未运行或端口不对）',
          'Failed to connect to the local mixed inbound (core not '
              'running or wrong port)'));
    }
    cancelToken.onCancel(() => control.destroy());
    try {
      final _SocksReader reader = _SocksReader(control, english: en);
      // 问候：只报用户名/密码认证（混合入站恒要求认证）。
      control.add(const <int>[0x05, 0x01, 0x02]);
      await control.flush();
      final Uint8List greeting = await reader.read(2);
      if (greeting[0] != 0x05 || greeting[1] != 0x02) {
        throw StunSessionException(_pick(en, '混合入站未接受 SOCKS5 用户名/密码认证',
            'Mixed inbound did not accept SOCKS5 username/password auth'));
      }
      final List<int> user = credential.username.codeUnits;
      final List<int> pass = credential.password.codeUnits;
      if (user.length > 255 || pass.length > 255) {
        throw StunSessionException(_pick(en, '探针凭据过长，无法走 SOCKS5 认证',
            'Probe credential too long for SOCKS5 auth'));
      }
      control.add(<int>[0x01, user.length, ...user, pass.length, ...pass]);
      await control.flush();
      final Uint8List auth = await reader.read(2);
      if (auth[1] != 0x00) {
        throw StunSessionException(_pick(
            en,
            'SOCKS5 认证被拒（探针用户未下发或凭据已轮换，请重连后再测）',
            'SOCKS5 auth refused (probe user not provisioned or '
                'credential rotated; reconnect and retry)'));
      }
      // UDP ASSOCIATE：客户端 UDP 地址报 0.0.0.0:0，
      // 由内核回中继端点。
      control.add(const <int>[
        0x05,
        0x03,
        0x00,
        0x01,
        0,
        0,
        0,
        0,
        0,
        0,
      ]);
      await control.flush();
      final Uint8List head = await reader.read(4);
      if (head[0] != 0x05) {
        throw StunSessionException(_pick(en, 'SOCKS5 UDP 关联响应不合法',
            'Invalid SOCKS5 UDP association response'));
      }
      if (head[1] != 0x00) {
        throw StunSessionException(_pick(
            en,
            'SOCKS5 UDP 关联被拒（回复码 ${head[1]}；该出口可能不支持 UDP）',
            'SOCKS5 UDP association refused (reply code ${head[1]}; '
                'this exit may not support UDP)'));
      }
      final int atyp = head[3];
      final InternetAddress relayAddress;
      if (atyp == 0x01) {
        final Uint8List raw = await reader.read(4);
        relayAddress = InternetAddress.fromRawAddress(raw);
      } else if (atyp == 0x04) {
        final Uint8List raw = await reader.read(16);
        relayAddress = InternetAddress.fromRawAddress(raw);
      } else if (atyp == 0x03) {
        final Uint8List len = await reader.read(1);
        final Uint8List name = await reader.read(len[0]);
        final String host = String.fromCharCodes(name);
        relayAddress =
            InternetAddress.tryParse(host) ?? InternetAddress.loopbackIPv4;
      } else {
        throw StunSessionException(_pick(en, 'SOCKS5 UDP 中继地址类型不合法',
            'Invalid SOCKS5 UDP relay address type'));
      }
      final Uint8List portBytes = await reader.read(2);
      final int relayPort = (portBytes[0] << 8) | portBytes[1];
      if (relayPort <= 0) {
        throw StunSessionException(
            _pick(en, 'SOCKS5 UDP 中继端口不合法', 'Invalid SOCKS5 UDP relay port'));
      }
      final InternetAddress effectiveRelay =
          relayAddress.address == '0.0.0.0' || relayAddress.address == '::'
              ? InternetAddress.loopbackIPv4
              : relayAddress;
      final RawDatagramSocket udp;
      try {
        udp = await _bindUdpSocket();
      } catch (e) {
        throw StunSessionException(_pick(
            en,
            '本机 UDP socket 绑定失败（${e.runtimeType}）',
            'Failed to bind a local UDP socket (${e.runtimeType})'));
      }
      cancelToken.onCancel(() {
        try {
          udp.close();
        } catch (_) {}
      });
      // 握手完成：暂停读取（控制连接只用来保持关联存活，
      // 关闭它即终止 UDP 关联）。
      reader.pause();
      return _SocksUdpStunSession(udp, control, effectiveRelay, relayPort,
          english: en);
    } catch (e) {
      control.destroy();
      if (e is StunSessionException) rethrow;
      throw StunSessionException(_pick(
          en,
          'SOCKS5 UDP 通道建立失败（${e.runtimeType}）',
          'Failed to open the SOCKS5 UDP channel (${e.runtimeType})'));
    }
  }

  @override
  Future<({Uint8List wire, InternetAddress address, int port})> wrap(
    String host,
    int port,
    Uint8List payload,
  ) async {
    // 目的地以域名交给内核解析（atyp=3）；IP 字面量用
    // 对应 atyp。FRAG=0（不分片）。
    final List<int> header = <int>[0, 0, 0];
    final InternetAddress? literal = InternetAddress.tryParse(host);
    if (literal != null) {
      header.add(literal.type == InternetAddressType.IPv6 ? 0x04 : 0x01);
      header.addAll(literal.rawAddress);
    } else {
      final List<int> name = host.codeUnits;
      if (name.length > 255) {
        throw StunSessionException(
            _pick(english, 'STUN 服务器域名过长', 'STUN server host name too long'));
      }
      header
        ..add(0x03)
        ..add(name.length)
        ..addAll(name);
    }
    header
      ..add((port >> 8) & 0xFF)
      ..add(port & 0xFF);
    final Uint8List wire = Uint8List(header.length + payload.length)
      ..setRange(0, header.length, header)
      ..setRange(header.length, header.length + payload.length, payload);
    return (wire: wire, address: _relayAddress, port: _relayPort);
  }

  @override
  StunDatagram? unwrap(Datagram datagram) {
    final Uint8List data = datagram.data;
    if (data.length < 4) return null;
    if (data[0] != 0 || data[1] != 0 || data[2] != 0) {
      return null; // RSV 非零或分片包：不处理。
    }
    final int atyp = data[3];
    int offset = 4;
    String? sourceAddress;
    if (atyp == 0x01) {
      if (data.length < offset + 4 + 2) return null;
      sourceAddress =
          InternetAddress.fromRawAddress(data.sublist(offset, offset + 4))
              .address;
      offset += 4;
    } else if (atyp == 0x04) {
      if (data.length < offset + 16 + 2) return null;
      sourceAddress =
          InternetAddress.fromRawAddress(data.sublist(offset, offset + 16))
              .address;
      offset += 16;
    } else if (atyp == 0x03) {
      if (data.length < offset + 1) return null;
      final int len = data[offset];
      offset += 1;
      if (data.length < offset + len + 2) return null;
      sourceAddress = String.fromCharCodes(data.sublist(offset, offset + len));
      offset += len;
    } else {
      return null;
    }
    final int sourcePort = (data[offset] << 8) | data[offset + 1];
    offset += 2;
    if (offset >= data.length) return null;
    return StunDatagram(
      Uint8List.sublistView(data, offset),
      sourceAddress: sourceAddress,
      sourcePort: sourcePort,
    );
  }

  @override
  Future<void> close() async {
    await super.close();
    _control.destroy();
  }
}

/// SOCKS 握手阶段的定长读取（带超时，防内核无响应挂死）。
class _SocksReader {
  _SocksReader(Socket socket, {this.english = false}) {
    _sub = socket.listen(
      (Uint8List chunk) {
        _buffer.addAll(chunk);
        _pump();
      },
      onError: (Object e) => _fail(e),
      onDone: () => _fail(StunSessionException(
          _pick(english, '混合入站关闭了连接', 'Mixed inbound closed the connection'))),
    );
  }

  final List<int> _buffer = <int>[];
  final List<({int count, Completer<Uint8List> completer})> _waiters =
      <({int count, Completer<Uint8List> completer})>[];
  late final StreamSubscription<Uint8List> _sub;
  Object? _error;

  /// 握手错误文案语言（随请求传入，默认中文）。
  final bool english;

  void _pump() {
    while (_waiters.isNotEmpty && _buffer.length >= _waiters.first.count) {
      final ({int count, Completer<Uint8List> completer}) waiter =
          _waiters.removeAt(0);
      final Uint8List out =
          Uint8List.fromList(_buffer.sublist(0, waiter.count));
      _buffer.removeRange(0, waiter.count);
      waiter.completer.complete(out);
    }
  }

  void _fail(Object e) {
    _error ??= e;
    for (final ({int count, Completer<Uint8List> completer}) waiter
        in _waiters) {
      if (!waiter.completer.isCompleted) {
        waiter.completer.completeError(_error!);
      }
    }
    _waiters.clear();
  }

  void pause() => _sub.pause();

  Future<Uint8List> read(int count) {
    if (_error != null) return Future<Uint8List>.error(_error!);
    final Completer<Uint8List> completer = Completer<Uint8List>();
    _waiters.add((count: count, completer: completer));
    _pump();
    return completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw StunSessionException(_pick(english,
          '混合入站 SOCKS5 握手超时', 'Mixed inbound SOCKS5 handshake timed out')),
    );
  }
}
