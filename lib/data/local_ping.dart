/// LocalPing 数据层：到任意目标的 TCP / UDP / ICMP 延迟、抖动、
/// 丢包实测，只做诊断展示。
///
/// 边界（硬性）：结果绝不写进选节点评分、延迟历史或测速账本，
/// 不改变平时选节点逻辑；测不到就诚实标注，不编数字。
///
/// 出口口径复用带宽测速的探针机制（见 core/probe_auth.dart、
/// data/bandwidth_speedtest.dart）：
/// - 指定池 / 直连：经本地混合入站 SOCKS5，带
///   `probe-<poolId>` / `probe-__direct__` 用户，编译器把该
///   用户置顶路由到对应出口池 / 内核直连，所以测的是所选
///   出口，不是目标域名被分流规则命中的路线。凭据唯一入口
///   [resolveInternalProxyCredential]。
/// - 实际路线：普通本地用户经混合入站，按当前分流规则走哪条
///   测哪条（局域网共享占混合端口时解析器自动换局域网凭据）。
///   未连接 / 混合端口关闭时没有「实际路线」可测，退化为本机
///   直连 socket 并在口径说明里明示，不冒充。
/// - 局域网共享占用混合端口时探针用户不下发：选池 / 选内核
///   直连诚实报错，只允许实际路线。
///
/// 三协议真实性：
/// - TCP：SOCKS5 CONNECT 建连耗时（从发出 CONNECT 请求到收到
///   成功回复，含出口侧拨号与域名解析，不含本地 SOCKS 认证）；
///   本机直连时为 socket 建连耗时（域名本机解析不计入）。
/// - UDP：SOCKS5 UDP ASSOCIATE 转发（或本机直连 UDP socket）。
///   目标端口 53 发真实 DNS 查询、123 发真实 NTP 请求，都是
///   会回包的探测；其它端口发通用载荷，多数服务不会回包。
///   UDP 无响应 ≠ 100% 丢包：可能目标根本不回包、被防火墙
///   丢弃或出口不支持 UDP 转发，文案与结果口径都写清。
/// - ICMP：Android 无 raw socket 权限，只能调用系统
///   `/system/bin/ping`。它走直连路线（本应用排除 TUN 时为
///   真实直连），无法经出口池、也不能冒充实际路线，选池 /
///   实际路线时明示不支持；ping 不可用 / 无权限时诚实报错
///   并引导改用 TCP / UDP，绝不假装 ICMP 成功。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../core/probe_auth.dart';

// ---------------------------------------------------------------------------
// 协议 / 出口 / 目标
// ---------------------------------------------------------------------------

enum LocalPingProtocol { tcp, udp, icmp }

extension LocalPingProtocolLabel on LocalPingProtocol {
  String get label => switch (this) {
        LocalPingProtocol.tcp => 'TCP',
        LocalPingProtocol.udp => 'UDP',
        LocalPingProtocol.icmp => 'ICMP',
      };

  /// 目标端口默认值；ICMP 无端口概念返回 0。
  int get defaultPort => switch (this) {
        LocalPingProtocol.tcp => 443,
        LocalPingProtocol.udp => 53,
        LocalPingProtocol.icmp => 0,
      };
}

enum LocalPingExitKind { pool, direct, actualRoute }

/// 一次 LocalPing 要测的出口（与带宽测速同一模型）。
class LocalPingExit {
  const LocalPingExit._(this.kind, this.label, this.poolId);

  /// 指定出口池（经 `probe-<poolId>`）。
  const LocalPingExit.pool(String poolId, String label)
      : this._(LocalPingExitKind.pool, label, poolId);

  /// 直连：已连接时经 `probe-__direct__` 由内核直连，
  /// 未连接时本机直连。
  const LocalPingExit.direct([String label = '直连'])
      : this._(LocalPingExitKind.direct, label, null);

  /// 实际路线：普通本地凭据，按当前分流规则走；未连接时
  /// 退化为本机直连并明示。
  const LocalPingExit.actualRoute([String label = '实际路线'])
      : this._(LocalPingExitKind.actualRoute, label, null);

  final LocalPingExitKind kind;

  /// 展示名（池名 / 直连 / 实际路线）。
  final String label;
  final String? poolId;

  /// 混合入站用户名：池与直连走探针用户，实际路线走普通
  /// 本地用户（局域网模式下解析器自动换局域网凭据）。
  String get probeUsername => switch (kind) {
        LocalPingExitKind.pool => probeUsernameForPool(poolId!),
        LocalPingExitKind.direct => kProbeDirectUsername,
        LocalPingExitKind.actualRoute => kLocalProxyUsername,
      };

  String get key => switch (kind) {
        LocalPingExitKind.pool => 'pool:$poolId',
        LocalPingExitKind.direct => 'direct',
        LocalPingExitKind.actualRoute => 'actual',
      };
}

/// 已校验的目标。ICMP 时 [port] 为 0（无端口概念）。
class LocalPingTarget {
  const LocalPingTarget(this.host, this.port);

  /// 域名或 IP 字面量（IPv6 不带方括号）。
  final String host;
  final int port;

  bool get isIp => InternetAddress.tryParse(host) != null;
  bool get isIpv6 => host.contains(':');

  String get display {
    if (port <= 0) return isIpv6 ? '[$host]' : host;
    return isIpv6 ? '[$host]:$port' : '$host:$port';
  }
}

/// 目标解析结果：[target] 与 [error] 二选一。
class ParsedLocalPingTarget {
  const ParsedLocalPingTarget.ok(this.target) : error = null;
  const ParsedLocalPingTarget.invalid(this.error) : target = null;

  final LocalPingTarget? target;
  final String? error;
}

final RegExp _domainLabel = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$');

bool _isValidHost(String host) {
  if (host.isEmpty || host.length > 253) return false;
  if (InternetAddress.tryParse(host) != null) return true;
  if (host.contains(':')) return false; // 不是合法 IPv6 又带冒号
  final String trimmed =
      host.endsWith('.') ? host.substring(0, host.length - 1) : host;
  if (trimmed.isEmpty) return false;
  for (final String label in trimmed.split('.')) {
    if (label.isEmpty || label.length > 63) return false;
    if (!_domainLabel.hasMatch(label)) return false;
  }
  return true;
}

/// 解析用户输入的目标：接受域名 / IPv4 / IPv6（可带方括号）、
/// 可带 `https://` 前缀与路径（只取主机部分）、可写
/// `host:port` 内联端口（与端口框冲突时以端口框为准）。
/// 端口框留空时用协议默认端口（TCP 443 / UDP 53）。
ParsedLocalPingTarget parseLocalPingTarget({
  required String hostInput,
  String? portInput,
  required LocalPingProtocol protocol,
}) {
  String text = hostInput.trim().toLowerCase();
  if (text.isEmpty) {
    return const ParsedLocalPingTarget.invalid('先填目标域名或 IP');
  }
  text = text.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
  text = text.split('/').first.split('?').first.split('#').first;
  if (text.contains('@')) {
    return const ParsedLocalPingTarget.invalid('目标不要带账号密码');
  }
  if (text.contains(' ') || text.contains('_')) {
    return const ParsedLocalPingTarget.invalid('目标格式不对：填域名或 IP，不要带空格');
  }

  String host = text;
  int? inlinePort;
  if (text.startsWith('[')) {
    final int close = text.indexOf(']');
    if (close < 0) {
      return const ParsedLocalPingTarget.invalid('IPv6 地址方括号不完整');
    }
    host = text.substring(1, close);
    final String rest = text.substring(close + 1);
    if (rest.isNotEmpty) {
      if (!rest.startsWith(':')) {
        return const ParsedLocalPingTarget.invalid('目标格式不对');
      }
      inlinePort = int.tryParse(rest.substring(1));
      if (inlinePort == null) {
        return const ParsedLocalPingTarget.invalid('内联端口不是数字');
      }
    }
  } else if (InternetAddress.tryParse(text) == null &&
      ':'.allMatches(text).length == 1) {
    final int colon = text.lastIndexOf(':');
    final int? parsed = int.tryParse(text.substring(colon + 1));
    if (parsed != null) {
      host = text.substring(0, colon);
      inlinePort = parsed;
    }
  }
  if (host.endsWith('.') && InternetAddress.tryParse(host) == null) {
    host = host.substring(0, host.length - 1);
  }
  if (!_isValidHost(host)) {
    return const ParsedLocalPingTarget.invalid('目标格式不对：填域名或 IP，如 example.com');
  }

  if (protocol == LocalPingProtocol.icmp) {
    return ParsedLocalPingTarget.ok(LocalPingTarget(host, 0));
  }
  final String portText = (portInput ?? '').trim();
  final int? port = portText.isEmpty
      ? (inlinePort ?? protocol.defaultPort)
      : int.tryParse(portText);
  if (port == null || port < 1 || port > 65535) {
    return const ParsedLocalPingTarget.invalid('端口填 1–65535 的数字');
  }
  return ParsedLocalPingTarget.ok(LocalPingTarget(host, port));
}

// ---------------------------------------------------------------------------
// 请求 / 样本 / 统计 / 结果
// ---------------------------------------------------------------------------

class LocalPingRequest {
  const LocalPingRequest({
    required this.target,
    required this.protocol,
    required this.exit,
    required this.proxyPort,
    this.count = 10,
    this.timeout = const Duration(seconds: 2),
    this.interval = const Duration(milliseconds: 500),
    this.probeAvailable = true,
    this.probeUnavailableReason,
  });

  final LocalPingTarget target;
  final LocalPingProtocol protocol;
  final LocalPingExit exit;

  /// 本地混合入站端口；0 = 未连接 / 混合端口关闭，只能本机直连。
  final int proxyPort;

  /// 探测次数（1–50，面板提供 4 / 10 / 20）。
  final int count;

  /// 单次超时：超过即记无响应，不无限等。
  final Duration timeout;

  /// 两次探测间隔。
  final Duration interval;

  /// 探针用户当前是否下发（局域网共享占混合端口时为 false）。
  final bool probeAvailable;
  final String? probeUnavailableReason;

  bool get viaProxy => proxyPort > 0;
}

/// 一次探测的结果。成功时 [rttMs] 非空；失败时 [error] 说明
/// 原因（超时 / 被拒绝 / 不可达…），不填 0 冒充测过。
class LocalPingSample {
  const LocalPingSample({
    required this.index,
    this.rttMs,
    this.error,
    this.detail,
  });

  /// 第几次（1 起）。
  final int index;
  final double? rttMs;
  final String? error;

  /// 附加信息（如 ICMP ttl、time<1ms 的原始口径）。
  final String? detail;

  bool get ok => rttMs != null;
}

/// 统计：只按实际尝试过的次数算（取消时未尝试的不算丢包）。
class LocalPingStats {
  const LocalPingStats({
    required this.sent,
    required this.received,
    this.lossPercent,
    this.avgMs,
    this.minMs,
    this.maxMs,
    this.jitterMs,
    this.mdevMs,
  });

  factory LocalPingStats.fromSamples(List<LocalPingSample> samples) {
    final List<double> rtts = <double>[
      for (final LocalPingSample s in samples)
        if (s.rttMs != null) s.rttMs!,
    ];
    final int sent = samples.length;
    final int received = rtts.length;
    if (received == 0) {
      return LocalPingStats(
        sent: sent,
        received: 0,
        lossPercent: sent == 0 ? null : 100,
      );
    }
    final double avg = rtts.reduce((double a, double b) => a + b) / received;
    double jitterSum = 0;
    for (int i = 1; i < rtts.length; i++) {
      jitterSum += (rtts[i] - rtts[i - 1]).abs();
    }
    double varSum = 0;
    for (final double r in rtts) {
      varSum += (r - avg) * (r - avg);
    }
    return LocalPingStats(
      sent: sent,
      received: received,
      lossPercent: sent == 0 ? null : (sent - received) / sent * 100,
      avgMs: avg,
      minMs: rtts.reduce(min),
      maxMs: rtts.reduce(max),
      // 抖动：相邻成功样本延迟差的平均；成功样本不足 2 个为 null。
      jitterMs: rtts.length < 2 ? null : jitterSum / (rtts.length - 1),
      mdevMs: sqrt(varSum / received),
    );
  }

  final int sent;
  final int received;
  final double? lossPercent;
  final double? avgMs;
  final double? minMs;
  final double? maxMs;
  final double? jitterMs;

  /// 延迟标准差（ping 的 mdev 口径）。
  final double? mdevMs;

  int get lost => sent - received;
}

class LocalPingResult {
  const LocalPingResult({
    required this.startedAt,
    required this.finishedAt,
    required this.target,
    required this.protocol,
    required this.exitLabel,
    required this.exitKind,
    required this.plannedCount,
    required this.samples,
    required this.basisNote,
    this.poolId,
    this.cancelled = false,
    this.resolvedAddress,
    this.warnings = const <String>[],
  });

  final DateTime startedAt;
  final DateTime finishedAt;
  final LocalPingTarget target;
  final LocalPingProtocol protocol;
  final String exitLabel;
  final LocalPingExitKind exitKind;
  final String? poolId;

  /// 原计划次数；取消时 [samples] 少于它，统计只算已尝试的。
  final int plannedCount;
  final List<LocalPingSample> samples;

  /// 这次到底测的哪条路线、什么口径，UI 必须展示。
  final String basisNote;

  final bool cancelled;

  /// 本机直连时实际拨的 IP（域名本机解析结果）；经代理时
  /// 域名在出口侧解析，这里为 null。
  final String? resolvedAddress;

  /// 口径警告（如 UDP 通用载荷无响应不等于丢包）。
  final List<String> warnings;

  LocalPingStats get stats => LocalPingStats.fromSamples(samples);
}

enum LocalPingErrorKind {
  unavailable,
  unsupported,
  invalidTarget,
  network,
  protocol,
}

/// 整轮跑不起来时的失败（单次失败走 [LocalPingSample.error]，
/// 取消走 [LocalPingResult.cancelled] 部分结果，都不抛这里）。
/// [message] 可直接展示，不含凭据。
class LocalPingException implements Exception {
  const LocalPingException(this.kind, this.message);

  final LocalPingErrorKind kind;
  final String message;

  @override
  String toString() => message;
}

/// 取消句柄：UI 点取消 / 页面销毁时调用，传输层关连接 / 杀
/// ping 进程并返回已测到的部分结果（cancelled=true）。
class LocalPingCancelToken {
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
}

// ---------------------------------------------------------------------------
// 校验与口径文案
// ---------------------------------------------------------------------------

/// 跑之前校验出口 / 协议组合是否真能测；不能测抛
/// [LocalPingException] 明示原因，不降级冒充。
void validateLocalPingRequest(LocalPingRequest request) {
  if (request.count < 1 || request.count > 50) {
    throw const LocalPingException(
        LocalPingErrorKind.invalidTarget, '次数填 1–50');
  }
  if (request.timeout < const Duration(milliseconds: 200) ||
      request.timeout > const Duration(seconds: 10)) {
    throw const LocalPingException(
        LocalPingErrorKind.invalidTarget, '单次超时填 0.2–10 秒');
  }
  if (request.protocol != LocalPingProtocol.icmp &&
      (request.target.port < 1 || request.target.port > 65535)) {
    throw const LocalPingException(
        LocalPingErrorKind.invalidTarget, '端口填 1–65535 的数字');
  }
  if (request.protocol == LocalPingProtocol.icmp) {
    if (request.exit.kind == LocalPingExitKind.pool) {
      throw const LocalPingException(LocalPingErrorKind.unsupported,
          'ICMP 不支持经出口池测：系统 ping 只能走直连，无法指定出口池。想测池到目标的延迟请改用 TCP / UDP');
    }
    if (request.exit.kind == LocalPingExitKind.actualRoute) {
      throw const LocalPingException(LocalPingErrorKind.unsupported,
          'ICMP 测不了实际路线：系统 ping 不经分流规则，只能测直连。想测实际路线请改用 TCP / UDP');
    }
    return;
  }
  if (request.exit.kind == LocalPingExitKind.pool && request.proxyPort <= 0) {
    throw const LocalPingException(
        LocalPingErrorKind.unavailable, '未连接或混合端口关闭，无法按出口池测（连上后再测，或测本机直连）');
  }
  // 局域网共享占混合端口时探针用户不下发：即使调用方忘了传
  // probeAvailable=false，这里按运行中配置再兜一层。
  final bool probeIssued = request.probeAvailable &&
      !(request.proxyPort > 0 && lanSharesMixedPort(request.proxyPort));
  if (!probeIssued &&
      request.proxyPort > 0 &&
      request.exit.kind != LocalPingExitKind.actualRoute) {
    throw LocalPingException(
      LocalPingErrorKind.unavailable,
      request.probeUnavailableReason ??
          '局域网共享占用混合端口，探针用户未下发，不可选池 / 内核直连，只能测实际路线',
    );
  }
}

/// UDP 载荷口径：53 是 DNS 查询、123 是 NTP 请求（都会回包），
/// 其它端口是通用载荷（多数服务不回包）。[english] 为真时返回
/// 英文文案（面板英文界面用），默认中文口径不变。
String localPingUdpPayloadNote(int port, {bool english = false}) =>
    switch (port) {
      53 => english
          ? 'sends a real DNS query and waits for a reply'
          : '发真实 DNS 查询等回包',
      123 => english
          ? 'sends a real NTP request and waits for a reply'
          : '发真实 NTP 请求等回包',
      _ => english
          ? 'sends a generic payload and waits for a reply (most '
              'services do not reply; try DNS on port 53 instead)'
          : '发通用载荷等回包（多数服务不会回包，建议改测 53 的 DNS）',
    };

/// 这次测的路线与口径说明，面板在结果区常驻展示。[english]
/// 为真时返回英文文案，默认中文口径不变；出口池名是用户数据，
/// 原样保留。
String localPingBasisNote(LocalPingRequest request, {bool english = false}) {
  final LocalPingExit exit = request.exit;
  if (request.protocol == LocalPingProtocol.icmp) {
    return english
        ? 'Measured directly with the system ping (a true direct '
            'route when this app is excluded from TUN); does not go '
            'through an exit pool or the routing rules'
        : '系统 ping 直连实测（本应用排除 TUN 时为真实直连）；'
            '不经出口池、不经分流规则';
  }
  final String how = switch (request.protocol) {
    LocalPingProtocol.tcp => english ? 'TCP connect time' : 'TCP 建连耗时',
    LocalPingProtocol.udp => english
        ? 'UDP round-trip time '
            '(${localPingUdpPayloadNote(request.target.port, english: true)})'
        : 'UDP 往返耗时（${localPingUdpPayloadNote(request.target.port)}）',
    LocalPingProtocol.icmp => '',
  };
  if (!request.viaProxy) {
    return english
        ? 'Measured directly on this device: $how (local DNS '
            'resolution not counted; not connected / mixed port off, '
            'so this does not represent any exit pool)'
        : '本机直连实测：$how（域名本机解析不计入；'
            '未连接 / 混合端口关闭，不代表任何出口池）';
  }
  if (english) {
    return switch (exit.kind) {
      LocalPingExitKind.pool =>
        'Measured through the mixed inbound via the selected exit '
            'pool "${exit.label}": $how (includes exit-side dialing '
            'and DNS resolution, excludes local SOCKS authentication)',
      LocalPingExitKind.direct =>
        'Measured via the core direct exit: $how (includes '
            'exit-side dialing and DNS resolution)',
      LocalPingExitKind.actualRoute =>
        'Measured on the actual route: the regular local user goes '
            'through the mixed inbound following the current routing '
            'rules: $how',
    };
  }
  return switch (exit.kind) {
    LocalPingExitKind.pool => '经混合入站指定出口池「${exit.label}」实测：$how'
        '（含出口侧拨号与域名解析，不含本地 SOCKS 认证）',
    LocalPingExitKind.direct => '经内核直连出口实测：$how（含出口侧拨号与域名解析）',
    LocalPingExitKind.actualRoute => '实际路线实测：普通用户经混合入站按当前分流规则走，$how',
  };
}

/// 开测前给面板的协议口径提醒（大白话，防误读结果）。
/// [english] 为真时返回英文文案，默认中文口径不变。
String localPingProtocolNote(LocalPingProtocol protocol, int port,
        {bool english = false}) =>
    switch (protocol) {
      LocalPingProtocol.tcp => english
          ? 'TCP measures connect time: you only get a number when '
              'the connection succeeds; refusals and timeouts are '
              'marked per attempt.'
          : 'TCP 测的是建连耗时：能连上才有数字，'
              '被拒绝 / 超时都会逐次标明。',
      LocalPingProtocol.udp => port == 53 || port == 123
          ? (english
              ? 'No UDP reply does not mean 100% packet loss: the '
                  'target may not reply, a firewall may drop it, or '
                  'the exit may not support UDP forwarding.'
              : 'UDP 无响应不等于 100% 丢包：也可能是目标不回包、'
                  '被防火墙丢弃或出口不支持 UDP 转发。')
          : (english
              ? 'This port sends a generic payload and most services '
                  'will not reply, so no response does not mean packet '
                  'loss; to measure UDP latency, use port 53 (DNS).'
              : '这个端口发的是通用载荷，多数服务不会回包，'
                  '无响应不等于丢包；想测 UDP 延迟建议用 53（DNS）。'),
      LocalPingProtocol.icmp => english
          ? 'ICMP uses the system ping on a direct route and cannot '
              'use an exit pool; if the device does not allow ping, '
              'that is reported and TCP / UDP is suggested instead.'
          : 'ICMP 用系统 ping 直连测，'
              '不能选出口池；设备不允许 ping 时会明示并建议改用 TCP / UDP。',
    };

// ---------------------------------------------------------------------------
// SOCKS5 最小编解码（认证 + CONNECT + UDP ASSOCIATE，自写）
// ---------------------------------------------------------------------------

const int kSocks5CmdConnect = 0x01;
const int kSocks5CmdUdpAssociate = 0x03;

Uint8List encodeSocks5Greeting({required bool withAuth}) => withAuth
    ? Uint8List.fromList(<int>[0x05, 0x02, 0x00, 0x02])
    : Uint8List.fromList(<int>[0x05, 0x01, 0x00]);

Uint8List encodeSocks5AuthRequest(String username, String password) {
  final List<int> user = utf8.encode(username);
  final List<int> pass = utf8.encode(password);
  if (user.isEmpty || user.length > 255 || pass.length > 255) {
    throw ArgumentError('SOCKS5 凭据长度不合法');
  }
  return Uint8List.fromList(<int>[
    0x01,
    user.length,
    ...user,
    pass.length,
    ...pass,
  ]);
}

/// ATYP + 地址：IP 字面量用 0x01/0x04，域名用 0x03 原样
/// 交给出口侧解析（不在本机解析，避免测的不是出口的路线）。
Uint8List encodeSocks5Address(String host) {
  final InternetAddress? ip = InternetAddress.tryParse(host);
  if (ip != null) {
    return Uint8List.fromList(<int>[
      ip.type == InternetAddressType.IPv6 ? 0x04 : 0x01,
      ...ip.rawAddress,
    ]);
  }
  final List<int> name = utf8.encode(host);
  if (name.isEmpty || name.length > 255) {
    throw ArgumentError('SOCKS5 域名长度不合法');
  }
  return Uint8List.fromList(<int>[0x03, name.length, ...name]);
}

Uint8List encodeSocks5Request({
  required int command,
  required String host,
  required int port,
}) {
  if (port < 0 || port > 65535) throw ArgumentError('端口不合法');
  return Uint8List.fromList(<int>[
    0x05,
    command,
    0x00,
    ...encodeSocks5Address(host),
    (port >> 8) & 0xff,
    port & 0xff,
  ]);
}

String socks5ReplyMessage(int rep) => switch (rep) {
      0x00 => '成功',
      0x01 => '出口通用失败',
      0x02 => '规则不允许连接该目标',
      0x03 => '网络不可达',
      0x04 => '主机不可达',
      0x05 => '连接被拒绝',
      0x06 => 'TTL 过期',
      0x07 => '出口不支持该命令',
      0x08 => '出口不支持该地址类型',
      _ => '出口返回未知错误（REP=$rep）',
    };

class Socks5Reply {
  const Socks5Reply({
    required this.rep,
    required this.boundHost,
    required this.boundPort,
  });

  final int rep;
  final String boundHost;
  final int boundPort;

  bool get ok => rep == 0;
  String get message => socks5ReplyMessage(rep);
}

/// 地址部分（ATYP 起）总字节数；域名型需要首字节长度，
/// [firstAddressByte] 未知时返回 null 表示还要再读一字节。
int? socks5AddressLength(int atyp, [int? firstAddressByte]) => switch (atyp) {
      0x01 => 1 + 4,
      0x04 => 1 + 16,
      0x03 => firstAddressByte == null ? null : 1 + 1 + firstAddressByte,
      _ => throw FormatException('SOCKS5 地址类型不支持：$atyp'),
    };

({String host, int consumed}) _decodeSocks5Address(
    List<int> bytes, int offset) {
  if (offset >= bytes.length) throw const FormatException('SOCKS5 报文截断');
  final int atyp = bytes[offset];
  switch (atyp) {
    case 0x01:
      if (bytes.length < offset + 5) {
        throw const FormatException('SOCKS5 报文截断');
      }
      return (
        host: bytes.sublist(offset + 1, offset + 5).join('.'),
        consumed: 5,
      );
    case 0x04:
      if (bytes.length < offset + 17) {
        throw const FormatException('SOCKS5 报文截断');
      }
      final InternetAddress addr =
          InternetAddress.fromRawAddress(Uint8List.fromList(
        bytes.sublist(offset + 1, offset + 17),
      ));
      return (host: addr.address, consumed: 17);
    case 0x03:
      if (bytes.length < offset + 2) {
        throw const FormatException('SOCKS5 报文截断');
      }
      final int len = bytes[offset + 1];
      if (bytes.length < offset + 2 + len) {
        throw const FormatException('SOCKS5 报文截断');
      }
      return (
        host: utf8.decode(bytes.sublist(offset + 2, offset + 2 + len)),
        consumed: 2 + len,
      );
    default:
      throw FormatException('SOCKS5 地址类型不支持：$atyp');
  }
}

/// 解析完整 SOCKS5 回复（VER REP RSV ATYP BND.ADDR BND.PORT）。
Socks5Reply parseSocks5Reply(List<int> bytes) {
  if (bytes.length < 4) throw const FormatException('SOCKS5 回复截断');
  if (bytes[0] != 0x05) {
    throw FormatException('不是 SOCKS5 回复（VER=${bytes[0]}）');
  }
  final ({String host, int consumed}) addr = _decodeSocks5Address(bytes, 3);
  final int portOffset = 3 + addr.consumed;
  if (bytes.length < portOffset + 2) {
    throw const FormatException('SOCKS5 回复截断');
  }
  return Socks5Reply(
    rep: bytes[1],
    boundHost: addr.host,
    boundPort: (bytes[portOffset] << 8) | bytes[portOffset + 1],
  );
}

/// UDP 转发报文头：RSV(2) FRAG(1) ATYP DST.ADDR DST.PORT + 载荷。
Uint8List encodeSocks5UdpDatagram({
  required String host,
  required int port,
  required List<int> payload,
}) {
  if (port < 0 || port > 65535) throw ArgumentError('端口不合法');
  return Uint8List.fromList(<int>[
    0x00,
    0x00,
    0x00,
    ...encodeSocks5Address(host),
    (port >> 8) & 0xff,
    port & 0xff,
    ...payload,
  ]);
}

class Socks5UdpDatagram {
  const Socks5UdpDatagram({
    required this.host,
    required this.port,
    required this.payload,
  });

  final String host;
  final int port;
  final Uint8List payload;
}

Socks5UdpDatagram decodeSocks5UdpDatagram(List<int> bytes) {
  if (bytes.length < 4) throw const FormatException('SOCKS5 UDP 报文截断');
  if (bytes[2] != 0) {
    throw const FormatException('SOCKS5 UDP 分片报文不支持');
  }
  final ({String host, int consumed}) addr = _decodeSocks5Address(bytes, 3);
  final int portOffset = 3 + addr.consumed;
  if (bytes.length < portOffset + 2) {
    throw const FormatException('SOCKS5 UDP 报文截断');
  }
  return Socks5UdpDatagram(
    host: addr.host,
    port: (bytes[portOffset] << 8) | bytes[portOffset + 1],
    payload: Uint8List.fromList(bytes.sublist(portOffset + 2)),
  );
}

// ---------------------------------------------------------------------------
// UDP 探测载荷（DNS / NTP / 通用）
// ---------------------------------------------------------------------------

/// 第 [sequence] 次（1 起）UDP 探测的载荷。53 端口发 DNS 查询
/// （问目标域名本身；目标是 IP 时问根域，服务器照样回包）、
/// 123 发 NTP 客户端请求、其它端口发带序号的通用载荷。
Uint8List buildUdpProbePayload({
  required LocalPingTarget target,
  required int sequence,
}) {
  if (target.port == 53) {
    final int id = (0x4c50 + sequence) & 0xffff;
    final String qname = target.isIp ? '.' : target.host;
    return buildDnsQuery(id: id, qname: qname);
  }
  if (target.port == 123) {
    return buildNtpRequest(sequence: sequence);
  }
  return Uint8List.fromList(<int>[
    ...utf8.encode('SKYLANE-PING'),
    (sequence >> 24) & 0xff,
    (sequence >> 16) & 0xff,
    (sequence >> 8) & 0xff,
    sequence & 0xff,
  ]);
}

/// 回包是否对应第 [sequence] 次探测（防串话 / 防迟到包冒充）。
bool isUdpProbeReply({
  required LocalPingTarget target,
  required int sequence,
  required List<int> payload,
}) {
  if (target.port == 53) {
    return isDnsResponse(payload, (0x4c50 + sequence) & 0xffff);
  }
  if (target.port == 123) return isNtpResponse(payload);
  // 通用载荷：对方若原样回显（echo 类服务）按序号认；其它
  // 任何回包也算有响应（我们只测往返，不校验业务内容）。
  return payload.isNotEmpty;
}

Uint8List buildDnsQuery({required int id, required String qname}) {
  final List<int> out = <int>[
    (id >> 8) & 0xff,
    id & 0xff,
    0x01, 0x00, // RD=1
    0x00, 0x01, // QDCOUNT=1
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  ];
  final String name = qname == '.' ? '' : qname;
  if (name.isNotEmpty) {
    for (final String label in name.split('.')) {
      final List<int> bytes = utf8.encode(label);
      out.add(bytes.length);
      out.addAll(bytes);
    }
  }
  out.addAll(<int>[0x00, 0x00, 0x01, 0x00, 0x01]); // 根标签 + A + IN
  return Uint8List.fromList(out);
}

bool isDnsResponse(List<int> payload, int id) {
  if (payload.length < 12) return false;
  final int replyId = (payload[0] << 8) | payload[1];
  final bool isResponse = (payload[2] & 0x80) != 0;
  return replyId == id && isResponse;
}

Uint8List buildNtpRequest({int sequence = 0}) {
  final Uint8List out = Uint8List(48);
  out[0] = 0x1b; // LI=0, VN=3, Mode=3（客户端）
  // Transmit timestamp 塞序号，方便认回包（服务器会原样带回
  // 到 Originate 字段；这里只作标记，不做时钟校准）。
  final int stamp = sequence & 0xffffffff;
  out[40] = (stamp >> 24) & 0xff;
  out[41] = (stamp >> 16) & 0xff;
  out[42] = (stamp >> 8) & 0xff;
  out[43] = stamp & 0xff;
  return out;
}

bool isNtpResponse(List<int> payload) {
  if (payload.length < 48) return false;
  final int mode = payload[0] & 0x07;
  return mode == 4 || mode == 5; // server / broadcast
}

// ---------------------------------------------------------------------------
// ping 输出解析（纯函数，可单测）
// ---------------------------------------------------------------------------

class PingReplyLine {
  const PingReplyLine({
    required this.seq,
    required this.rttMs,
    this.ttl,
    this.lessThanOneMs = false,
  });

  final int seq;
  final double rttMs;
  final int? ttl;

  /// `time<1 ms` 口径：rttMs 记 0.5 近似，detail 里明示。
  final bool lessThanOneMs;
}

final RegExp _pingReplyRe =
    RegExp(r'icmp_seq[= ](\d+).*?time([=<])([\d.]+)\s*ms');
final RegExp _pingTtlRe = RegExp(r'ttl[= ](\d+)', caseSensitive: false);
final RegExp _pingErrorRe = RegExp(
  r'(?:icmp_seq[= ](\d+).*?)?'
  r'(Destination (?:Host |Net )?Unreachable|Time to live exceeded|'
  r'Request timeout|Network is unreachable|Host Unreachable)',
  caseSensitive: false,
);
final RegExp _pingSummaryRe =
    RegExp(r'(\d+) packets transmitted, (\d+)(?: packets)? received');

PingReplyLine? parsePingReplyLine(String line) {
  final RegExpMatch? match = _pingReplyRe.firstMatch(line);
  if (match == null) return null;
  final int seq = int.parse(match.group(1)!);
  final bool less = match.group(2) == '<';
  final double value = double.parse(match.group(3)!);
  final RegExpMatch? ttl = _pingTtlRe.firstMatch(line);
  return PingReplyLine(
    seq: seq,
    rttMs: less ? value / 2 : value,
    ttl: ttl == null ? null : int.tryParse(ttl.group(1)!),
    lessThanOneMs: less,
  );
}

/// 错误行（不可达 / 超时）：返回 (seq?, 中文原因)，不是错误行
/// 返回 null。seq 缺失时由调用方按顺序推断。
({int? seq, String message})? parsePingErrorLine(String line) {
  if (parsePingReplyLine(line) != null) return null;
  final RegExpMatch? match = _pingErrorRe.firstMatch(line);
  if (match == null) return null;
  final String raw = match.group(2)!.toLowerCase();
  final String message = raw.contains('timeout')
      ? '无响应（超时）'
      : raw.contains('time to live')
          ? 'TTL 过期（路由环路或跳数不足）'
          : '目标不可达（${match.group(2)}）';
  return (
    seq: match.group(1) == null ? null : int.tryParse(match.group(1)!),
    message: message,
  );
}

({int transmitted, int received})? parsePingSummary(String output) {
  final RegExpMatch? match = _pingSummaryRe.firstMatch(output);
  if (match == null) return null;
  return (
    transmitted: int.parse(match.group(1)!),
    received: int.parse(match.group(2)!),
  );
}

/// 把完整 ping 输出解析成逐次样本：seq 归一化（iputils 从 1
/// 起、个别实现从 0 起），缺失的序号记无响应。有汇总行时
/// 尝试次数以 transmitted 为准（进程被杀时不虚报未发的）。
List<LocalPingSample> parsePingOutput(String output, {required int count}) {
  final Map<int, LocalPingSample> bySeq = <int, LocalPingSample>{};
  int? firstSeq;
  for (final String line in const LineSplitter().convert(output)) {
    final PingReplyLine? reply = parsePingReplyLine(line);
    if (reply != null) {
      firstSeq ??= reply.seq;
      bySeq[reply.seq] = LocalPingSample(
        index: reply.seq,
        rttMs: reply.rttMs,
        detail: <String>[
          if (reply.lessThanOneMs) 'time<1 ms（按 0.5 ms 计）',
          if (reply.ttl != null) 'ttl=${reply.ttl}',
        ].join(' · ').ifEmptyNull,
      );
      continue;
    }
    final ({int? seq, String message})? error = parsePingErrorLine(line);
    final int? errorSeq = error?.seq;
    if (error != null && errorSeq != null) {
      firstSeq ??= errorSeq;
      bySeq.putIfAbsent(
        errorSeq,
        () => LocalPingSample(index: errorSeq, error: error.message),
      );
    }
  }
  final int base = (firstSeq == 0) ? 0 : 1;
  final ({int transmitted, int received})? summary = parsePingSummary(output);
  final int attempts = min(count, summary?.transmitted ?? count);
  return <LocalPingSample>[
    for (int i = 1; i <= attempts; i++)
      if (bySeq[base + i - 1] case final LocalPingSample s)
        LocalPingSample(
            index: i, rttMs: s.rttMs, error: s.error, detail: s.detail)
      else
        LocalPingSample(index: i, error: '无响应（超时）'),
  ];
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}

// ---------------------------------------------------------------------------
// 传输层（可 mock）与 runner
// ---------------------------------------------------------------------------

/// 真正跑探测的传输层。生产实现 [RealLocalPingTransport]，
/// 测试注入 fake。实现必须：尊重取消（返回部分结果）、单次
/// 失败记进样本、整轮跑不起来才抛 [LocalPingException]、
/// 不把凭据放进结果与错误信息。
abstract class LocalPingTransport {
  Future<LocalPingResult> run(
    LocalPingRequest request, {
    required LocalPingCancelToken cancelToken,
    void Function(LocalPingSample sample)? onSample,
  });
}

/// LocalPing 入口：校验组合真能测 → 跑传输层。结果只回给
/// 调用方展示，不落盘、不进选节点逻辑。
class LocalPingRunner {
  LocalPingRunner({LocalPingTransport? transport})
      : transport = transport ?? RealLocalPingTransport();

  final LocalPingTransport transport;

  Future<LocalPingResult> run(
    LocalPingRequest request, {
    LocalPingCancelToken? cancelToken,
    void Function(LocalPingSample sample)? onSample,
  }) async {
    validateLocalPingRequest(request);
    return transport.run(
      request,
      cancelToken: cancelToken ?? LocalPingCancelToken(),
      onSample: onSample,
    );
  }
}

/// ping 进程启动器（测试可注入假进程脚本）。
typedef LocalPingProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

class _FatalLocalPingException extends LocalPingException {
  const _FatalLocalPingException(super.kind, super.message);
}

const LocalPingException _cancelledMarker =
    LocalPingException(LocalPingErrorKind.network, '已取消');

/// UDP socket 最小抽象。生产用 [RawDatagramSocket]；测试注入
/// 假 socket（部分 CI / 沙箱环境禁止 UDP send，真机无此限制）。
abstract class LocalPingUdpSocket {
  int send(List<int> data, InternetAddress address, int port);
  Stream<Datagram> get datagrams;
  void close();
}

class _RealUdpSocket implements LocalPingUdpSocket {
  _RealUdpSocket(this._socket) {
    _sub = _socket.listen(
      (RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = _socket.receive()) != null) {
          if (!_controller.isClosed) _controller.add(datagram!);
        }
      },
      onError: (Object _) {
        // ICMP port-unreachable 等异步错误：不冒充回包，
        // 等超时后按无响应记样本。
      },
    );
  }

  final RawDatagramSocket _socket;
  final StreamController<Datagram> _controller =
      StreamController<Datagram>.broadcast();
  late final StreamSubscription<RawSocketEvent> _sub;

  @override
  int send(List<int> data, InternetAddress address, int port) =>
      _socket.send(data, address, port);

  @override
  Stream<Datagram> get datagrams => _controller.stream;

  @override
  void close() {
    unawaited(_sub.cancel());
    if (!_controller.isClosed) unawaited(_controller.close());
    _socket.close();
  }
}

/// UDP socket 工厂（测试注入假 socket）。
typedef LocalPingUdpSocketFactory = Future<LocalPingUdpSocket> Function(
  InternetAddress bindAddress,
);

Future<LocalPingUdpSocket> _bindRealUdpSocket(
    InternetAddress bindAddress) async {
  return _RealUdpSocket(await RawDatagramSocket.bind(bindAddress, 0));
}

/// 真传输：TCP/UDP 经 SOCKS5（或本机直连 socket），ICMP 经
/// 系统 ping。所有 SOCKS 凭据只经 [resolveInternalProxyCredential]。
class RealLocalPingTransport implements LocalPingTransport {
  RealLocalPingTransport({
    LocalPingProcessStarter? processStarter,
    List<String>? pingExecutables,
    LocalPingUdpSocketFactory? udpSocketFactory,
  })  : _processStarter = processStarter ?? Process.start,
        _pingExecutables = pingExecutables,
        _udpSocketFactory = udpSocketFactory ?? _bindRealUdpSocket;

  final LocalPingProcessStarter _processStarter;
  final List<String>? _pingExecutables;
  final LocalPingUdpSocketFactory _udpSocketFactory;

  @override
  Future<LocalPingResult> run(
    LocalPingRequest request, {
    required LocalPingCancelToken cancelToken,
    void Function(LocalPingSample sample)? onSample,
  }) {
    validateLocalPingRequest(request);
    return switch (request.protocol) {
      LocalPingProtocol.tcp => _runTcp(request, cancelToken, onSample),
      LocalPingProtocol.udp => _runUdp(request, cancelToken, onSample),
      LocalPingProtocol.icmp => _runIcmp(request, cancelToken, onSample),
    };
  }

  LocalPingResult _result(
    LocalPingRequest request, {
    required DateTime startedAt,
    required List<LocalPingSample> samples,
    required bool cancelled,
    String? resolvedAddress,
    List<String> warnings = const <String>[],
  }) {
    return LocalPingResult(
      startedAt: startedAt,
      finishedAt: DateTime.now(),
      target: request.target,
      protocol: request.protocol,
      exitLabel: request.exit.label,
      exitKind: request.exit.kind,
      poolId: request.exit.poolId,
      plannedCount: request.count,
      samples: List<LocalPingSample>.unmodifiable(samples),
      basisNote: localPingBasisNote(request),
      cancelled: cancelled,
      resolvedAddress: resolvedAddress,
      warnings: warnings,
    );
  }

  List<String> _udpWarnings(LocalPingRequest request) => <String>[
        if (request.target.port != 53 && request.target.port != 123)
          'UDP ${request.target.port} 端口发的是通用载荷，多数服务不回包：'
              '无响应不等于丢包，建议改测 53（DNS）',
        'UDP 无响应也可能是目标不回包、被防火墙丢弃或出口不支持 UDP 转发，'
            '丢包率按「无响应占比」理解，不要当成链路真实丢包',
      ];

  Future<void> _intervalDelay(
    LocalPingRequest request,
    LocalPingCancelToken token,
  ) async {
    if (request.interval <= Duration.zero || token.isCancelled) return;
    final Completer<void> done = Completer<void>();
    final Timer timer = Timer(request.interval, () {
      if (!done.isCompleted) done.complete();
    });
    token.onCancel(() {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    await done.future;
  }

  String _timeoutError(LocalPingRequest request) =>
      '无响应（${(request.timeout.inMilliseconds / 1000).toStringAsFixed(1)} 秒超时）';

  // ---- 本机直连地址解析 --------------------------------------------------

  Future<InternetAddress> _resolveDirect(LocalPingTarget target) async {
    final InternetAddress? literal = InternetAddress.tryParse(target.host);
    if (literal != null) return literal;
    try {
      final List<InternetAddress> addresses =
          await InternetAddress.lookup(target.host)
              .timeout(const Duration(seconds: 5));
      if (addresses.isEmpty) {
        throw const _FatalLocalPingException(
            LocalPingErrorKind.invalidTarget, '域名解析无结果（本机直连口径）');
      }
      // 优先 IPv4，与多数直连行为一致；实际拨的 IP 进结果明示。
      return addresses.firstWhere(
        (InternetAddress a) => a.type == InternetAddressType.IPv4,
        orElse: () => addresses.first,
      );
    } on _FatalLocalPingException {
      rethrow;
    } catch (_) {
      throw const _FatalLocalPingException(
          LocalPingErrorKind.invalidTarget, '域名解析失败（本机直连口径）：检查目标拼写或本机 DNS');
    }
  }

  // ---- SOCKS5 会话 --------------------------------------------------------

  /// 连混合入站、认证、发请求、读回复。请求阶段耗时单独计时
  /// （[requestRttMs]），本地认证不计入。认证 / 协议层问题抛
  /// fatal（整轮中止，不逐次假装失败）；目标侧 REP 错误原样
  /// 返回给调用方记样本；请求阶段超时抛 [TimeoutException]。
  Future<
      ({
        Socket socket,
        _SocketReader reader,
        Socks5Reply reply,
        double requestRttMs
      })> _socksRequest(
    LocalPingRequest request,
    LocalPingCancelToken token, {
    required int command,
    required String host,
    required int port,
  }) async {
    final InternalProxyCredential? credential = resolveInternalProxyCredential(
      port: request.proxyPort,
      username: request.exit.probeUsername,
    );
    if (credential == null) {
      throw const _FatalLocalPingException(
          LocalPingErrorKind.unavailable, '混合端口未开启，无法经代理测');
    }
    final Socket socket;
    try {
      socket = await Socket.connect(
        '127.0.0.1',
        request.proxyPort,
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      throw _FatalLocalPingException(LocalPingErrorKind.unavailable,
          '连不上本地混合入站（127.0.0.1:${request.proxyPort}）：内核可能未运行或端口不对');
    }
    token.onCancel(socket.destroy);
    final _SocketReader reader = _SocketReader(socket);
    try {
      socket.add(encodeSocks5Greeting(withAuth: true));
      final Uint8List greeting = await reader.readExact(2,
          timeout: const Duration(seconds: 5), token: token);
      if (greeting[0] != 0x05 || greeting[1] == 0xff) {
        throw const _FatalLocalPingException(LocalPingErrorKind.protocol,
            '混合入站 SOCKS5 协商失败：探针用户无法下发，已中止（不冒充选池结果）');
      }
      if (greeting[1] == 0x00) {
        // 无需认证 = 探针用户根本没传过去，选池 / 直连口径
        // 不成立，诚实中止而不是测出一条冒充路线。
        throw const _FatalLocalPingException(
            LocalPingErrorKind.protocol, '混合入站未要求认证，探针用户无法下发，选池结果不可信，已中止');
      }
      if (greeting[1] != 0x02) {
        throw _FatalLocalPingException(LocalPingErrorKind.protocol,
            '混合入站 SOCKS5 认证方式不支持（METHOD=${greeting[1]}）');
      }
      socket.add(
          encodeSocks5AuthRequest(credential.username, credential.password));
      final Uint8List auth = await reader.readExact(2,
          timeout: const Duration(seconds: 5), token: token);
      if (auth[1] != 0x00) {
        throw const _FatalLocalPingException(
            LocalPingErrorKind.unavailable, '探针凭据被混合入站拒绝：内核配置可能已变更，重新连接后再测');
      }
      final Stopwatch watch = Stopwatch()..start();
      socket.add(encodeSocks5Request(command: command, host: host, port: port));
      final Uint8List header =
          await reader.readExact(4, timeout: request.timeout, token: token);
      if (header[0] != 0x05) {
        throw const _FatalLocalPingException(
            LocalPingErrorKind.protocol, '混合入站回复不是 SOCKS5');
      }
      final int atyp = header[3];
      final int? addrLen = socks5AddressLength(atyp);
      final List<int> rest;
      if (addrLen == null) {
        final Uint8List lenByte =
            await reader.readExact(1, timeout: request.timeout, token: token);
        final Uint8List tail = await reader.readExact(
          lenByte[0] + 2,
          timeout: request.timeout,
          token: token,
        );
        rest = <int>[lenByte[0], ...tail];
      } else {
        rest = await reader.readExact(
          addrLen - 1 + 2,
          timeout: request.timeout,
          token: token,
        );
      }
      watch.stop();
      final Socks5Reply reply = parseSocks5Reply(<int>[...header, ...rest]);
      return (
        socket: socket,
        reader: reader,
        reply: reply,
        requestRttMs: watch.elapsedMicroseconds / 1000,
      );
    } catch (e) {
      await reader.close();
      socket.destroy();
      rethrow;
    }
  }

  // ---- TCP ----------------------------------------------------------------

  Future<LocalPingResult> _runTcp(
    LocalPingRequest request,
    LocalPingCancelToken token,
    void Function(LocalPingSample)? onSample,
  ) async {
    final DateTime startedAt = DateTime.now();
    final List<LocalPingSample> samples = <LocalPingSample>[];
    InternetAddress? directAddress;
    if (!request.viaProxy) {
      directAddress = await _resolveDirect(request.target);
    }
    for (int i = 1; i <= request.count; i++) {
      if (token.isCancelled) break;
      if (i > 1) await _intervalDelay(request, token);
      if (token.isCancelled) break;
      final LocalPingSample sample = request.viaProxy
          ? await _tcpViaSocks(request, token, i)
          : await _tcpDirect(request, token, i, directAddress!);
      if (token.isCancelled && sample.error == _cancelledMarker.message) {
        break;
      }
      samples.add(sample);
      onSample?.call(sample);
    }
    return _result(
      request,
      startedAt: startedAt,
      samples: samples,
      cancelled: token.isCancelled,
      resolvedAddress: directAddress?.address,
    );
  }

  Future<LocalPingSample> _tcpViaSocks(
    LocalPingRequest request,
    LocalPingCancelToken token,
    int index,
  ) async {
    try {
      final session = await _socksRequest(
        request,
        token,
        command: kSocks5CmdConnect,
        host: request.target.host,
        port: request.target.port,
      );
      await session.reader.close();
      session.socket.destroy();
      if (session.reply.ok) {
        return LocalPingSample(index: index, rttMs: session.requestRttMs);
      }
      return LocalPingSample(
        index: index,
        error: session.reply.message,
        detail: 'SOCKS5 REP=${session.reply.rep}',
      );
    } on _FatalLocalPingException {
      rethrow;
    } on TimeoutException {
      return LocalPingSample(index: index, error: _timeoutError(request));
    } on LocalPingException catch (e) {
      if (token.isCancelled) {
        return LocalPingSample(index: index, error: _cancelledMarker.message);
      }
      return LocalPingSample(index: index, error: e.message);
    } on SocketException {
      if (token.isCancelled) {
        return LocalPingSample(index: index, error: _cancelledMarker.message);
      }
      return LocalPingSample(index: index, error: '连接被重置或出口中断');
    } on FormatException catch (e) {
      throw _FatalLocalPingException(
          LocalPingErrorKind.protocol, '混合入站 SOCKS5 回复异常：${e.message}');
    }
  }

  Future<LocalPingSample> _tcpDirect(
    LocalPingRequest request,
    LocalPingCancelToken token,
    int index,
    InternetAddress address,
  ) async {
    final Stopwatch watch = Stopwatch()..start();
    Socket? socket;
    try {
      final Future<Socket> connecting = Socket.connect(
        address,
        request.target.port,
        timeout: request.timeout,
      );
      // 取消时不等连接超时：先返回，迟到的 socket 立即销毁。
      final Completer<void> cancelled = Completer<void>();
      token.onCancel(() {
        if (!cancelled.isCompleted) cancelled.complete();
      });
      socket = await Future.any<Socket?>(<Future<Socket?>>[
        connecting.then<Socket?>((Socket s) => s),
        cancelled.future.then<Socket?>((_) => null),
      ]);
      watch.stop();
      if (socket == null) {
        connecting.then((Socket s) => s.destroy()).ignore();
        return LocalPingSample(index: index, error: _cancelledMarker.message);
      }
      socket.destroy();
      return LocalPingSample(
          index: index, rttMs: watch.elapsedMicroseconds / 1000);
    } on TimeoutException {
      return LocalPingSample(index: index, error: _timeoutError(request));
    } on SocketException catch (e) {
      if (token.isCancelled) {
        return LocalPingSample(index: index, error: _cancelledMarker.message);
      }
      final int? errno = e.osError?.errorCode;
      final String message = switch (errno) {
        111 || 61 || 10061 => '连接被拒绝',
        110 || 60 || 10060 => _timeoutError(request),
        101 || 51 => '网络不可达',
        113 || 65 => '主机不可达',
        _ => '连接失败（${e.osError?.message ?? 'socket 错误'}）',
      };
      return LocalPingSample(index: index, error: message);
    } finally {
      socket?.destroy();
    }
  }

  // ---- UDP ----------------------------------------------------------------

  Future<LocalPingResult> _runUdp(
    LocalPingRequest request,
    LocalPingCancelToken token,
    void Function(LocalPingSample)? onSample,
  ) async {
    final DateTime startedAt = DateTime.now();
    final List<LocalPingSample> samples = <LocalPingSample>[];

    Socket? controlSocket;
    _SocketReader? controlReader;
    InternetAddress? relayAddress;
    int relayPort = 0;
    InternetAddress? directAddress;

    if (request.viaProxy) {
      final session = await _socksRequest(
        request,
        token,
        command: kSocks5CmdUdpAssociate,
        host: '0.0.0.0',
        port: 0,
      ).catchError((Object e) {
        if (e is TimeoutException) {
          throw const _FatalLocalPingException(LocalPingErrorKind.unavailable,
              'UDP ASSOCIATE 超时：所选出口可能不支持 UDP 转发');
        }
        throw e;
      });
      controlSocket = session.socket;
      controlReader = session.reader;
      if (!session.reply.ok) {
        await controlReader.close();
        controlSocket.destroy();
        throw _FatalLocalPingException(LocalPingErrorKind.unavailable,
            'UDP ASSOCIATE 被拒绝（${session.reply.message}）：所选出口可能不支持 UDP 转发');
      }
      final String bound = session.reply.boundHost;
      relayAddress = (bound == '0.0.0.0' || bound == '::' || bound.isEmpty)
          ? InternetAddress.loopbackIPv4
          : InternetAddress.tryParse(bound) ?? InternetAddress.loopbackIPv4;
      relayPort = session.reply.boundPort;
      if (relayPort <= 0) {
        await controlReader.close();
        controlSocket.destroy();
        throw const _FatalLocalPingException(
            LocalPingErrorKind.protocol, 'UDP ASSOCIATE 未返回中继端口，无法测 UDP');
      }
    } else {
      directAddress = await _resolveDirect(request.target);
    }

    final InternetAddress bindAddress =
        (directAddress?.type == InternetAddressType.IPv6)
            ? InternetAddress.anyIPv6
            : InternetAddress.anyIPv4;
    final LocalPingUdpSocket udp = await _udpSocketFactory(bindAddress);
    token.onCancel(udp.close);
    final _DatagramWaiter waiter = _DatagramWaiter(udp.datagrams);
    try {
      for (int i = 1; i <= request.count; i++) {
        if (token.isCancelled) break;
        if (i > 1) await _intervalDelay(request, token);
        if (token.isCancelled) break;
        final Uint8List payload =
            buildUdpProbePayload(target: request.target, sequence: i);
        final Stopwatch watch = Stopwatch()..start();
        final int sent = request.viaProxy
            ? udp.send(
                encodeSocks5UdpDatagram(
                  host: request.target.host,
                  port: request.target.port,
                  payload: payload,
                ),
                relayAddress!,
                relayPort,
              )
            : udp.send(payload, directAddress!, request.target.port);
        if (sent <= 0) {
          final LocalPingSample sample =
              LocalPingSample(index: i, error: 'UDP 包发送失败');
          samples.add(sample);
          onSample?.call(sample);
          continue;
        }
        final Datagram? reply = await waiter.waitFor(
          (Datagram dg) {
            final List<int> body;
            if (request.viaProxy) {
              try {
                body = decodeSocks5UdpDatagram(dg.data).payload;
              } on FormatException {
                return false;
              }
            } else {
              body = dg.data;
            }
            return isUdpProbeReply(
                target: request.target, sequence: i, payload: body);
          },
          timeout: request.timeout,
          token: token,
        );
        watch.stop();
        if (token.isCancelled) break;
        final LocalPingSample sample = reply == null
            ? LocalPingSample(index: i, error: _timeoutError(request))
            : LocalPingSample(
                index: i, rttMs: watch.elapsedMicroseconds / 1000);
        samples.add(sample);
        onSample?.call(sample);
      }
    } finally {
      await waiter.close();
      udp.close();
      if (controlReader != null) await controlReader.close();
      controlSocket?.destroy();
    }
    return _result(
      request,
      startedAt: startedAt,
      samples: samples,
      cancelled: token.isCancelled,
      resolvedAddress: directAddress?.address,
      warnings: _udpWarnings(request),
    );
  }

  // ---- ICMP ---------------------------------------------------------------

  Future<LocalPingResult> _runIcmp(
    LocalPingRequest request,
    LocalPingCancelToken token,
    void Function(LocalPingSample)? onSample,
  ) async {
    final DateTime startedAt = DateTime.now();
    final bool v6 = request.target.isIpv6;
    final List<String> executables = _pingExecutables ??
        (v6
            ? const <String>[
                '/system/bin/ping6',
                'ping6',
                '/system/bin/ping',
                'ping',
              ]
            : const <String>['/system/bin/ping', 'ping']);
    final int waitSeconds =
        max(1, (request.timeout.inMilliseconds / 1000).ceil());
    final double intervalSeconds =
        max(0.2, request.interval.inMilliseconds / 1000);

    Process? process;
    Object? lastStartError;
    for (final String exe in executables) {
      final List<String> args = <String>[
        if (v6 && !exe.contains('ping6')) '-6',
        '-n',
        '-c',
        '${request.count}',
        '-W',
        '$waitSeconds',
        '-i',
        intervalSeconds.toStringAsFixed(1),
        request.target.host,
      ];
      try {
        process = await _processStarter(exe, args);
        break;
      } catch (e) {
        lastStartError = e;
      }
    }
    if (process == null) {
      throw LocalPingException(
        LocalPingErrorKind.unsupported,
        '本机 ping 不可用（${lastStartError.runtimeType}）：'
        '设备可能不允许调用系统 ping，请改用 TCP / UDP 测',
      );
    }
    final Process ping = process;
    token.onCancel(() => ping.kill());

    final List<LocalPingSample> samples = <LocalPingSample>[];
    final Set<int> emitted = <int>{};
    int? seqBase;
    final StringBuffer stderrBuffer = StringBuffer();
    final StringBuffer stdoutBuffer = StringBuffer();

    void emit(LocalPingSample sample) {
      if (sample.index < 1 ||
          sample.index > request.count ||
          !emitted.add(sample.index)) {
        return;
      }
      samples.add(sample);
      onSample?.call(sample);
    }

    void emitUpTo(int index, LocalPingSample sample) {
      // 缺失的前序序号先记无响应，保持逐次顺序诚实。
      for (int i = 1; i < index; i++) {
        emit(LocalPingSample(index: i, error: '无响应（超时）'));
      }
      emit(sample);
    }

    int indexForSeq(int seq) {
      seqBase ??= seq == 0 ? 0 : 1;
      return seq - seqBase! + 1;
    }

    final Completer<void> outDone = Completer<void>();
    final Completer<void> errDone = Completer<void>();
    final StreamSubscription<String> outSub = ping.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (String line) {
            stdoutBuffer.writeln(line);
            final PingReplyLine? reply = parsePingReplyLine(line);
            if (reply != null) {
              final int index = indexForSeq(reply.seq);
              emitUpTo(
                index,
                LocalPingSample(
                  index: index,
                  rttMs: reply.rttMs,
                  detail: <String>[
                    if (reply.lessThanOneMs) 'time<1 ms（按 0.5 ms 计）',
                    if (reply.ttl != null) 'ttl=${reply.ttl}',
                  ].join(' · ').ifEmptyNull,
                ),
              );
              return;
            }
            final ({int? seq, String message})? error =
                parsePingErrorLine(line);
            if (error?.seq != null) {
              final int index = indexForSeq(error!.seq!);
              emitUpTo(
                  index, LocalPingSample(index: index, error: error.message));
            }
          },
          onError: (Object _) {},
          onDone: () {
            if (!outDone.isCompleted) outDone.complete();
          },
        );
    final StreamSubscription<String> errSub =
        ping.stderr.transform(utf8.decoder).listen(
              (String chunk) {
                if (stderrBuffer.length < 2048) stderrBuffer.write(chunk);
              },
              onError: (Object _) {},
              onDone: () {
                if (!errDone.isCompleted) errDone.complete();
              },
            );

    final Duration watchdog = request.timeout * request.count +
        request.interval * request.count +
        const Duration(seconds: 5);
    int exitCode;
    try {
      exitCode = await ping.exitCode.timeout(watchdog);
    } on TimeoutException {
      ping.kill(ProcessSignal.sigkill);
      exitCode = await ping.exitCode;
    }
    // 进程退出不等于管道数据已送达：等流结束再判定（快速退出
    // 时最后一批行 / stderr 可能还没刷过来）。宽限 500ms，
    // 取消时子进程占着管道也不会无限等。
    await Future.wait<void>(<Future<void>>[
      outDone.future
          .timeout(const Duration(milliseconds: 500), onTimeout: () {}),
      errDone.future
          .timeout(const Duration(milliseconds: 500), onTimeout: () {}),
    ]);
    await outSub.cancel();
    await errSub.cancel();

    final String stderrText = stderrBuffer.toString().trim();
    if (samples.isEmpty && !token.isCancelled) {
      final String combined =
          '${stdoutBuffer.toString()}\n$stderrText'.toLowerCase();
      if (combined.contains('unknown host') ||
          combined.contains('name or service not known') ||
          combined.contains('bad address') ||
          combined.contains('cannot resolve')) {
        throw const LocalPingException(LocalPingErrorKind.invalidTarget,
            '域名解析失败（系统 ping 口径）：检查目标拼写或本机 DNS');
      }
      if (combined.contains('operation not permitted') ||
          combined.contains('permission denied') ||
          combined.contains('socket:')) {
        throw const LocalPingException(LocalPingErrorKind.unsupported,
            '系统 ping 无权限（ICMP socket 被拒）：请改用 TCP / UDP 测');
      }
      throw LocalPingException(
        LocalPingErrorKind.unsupported,
        '系统 ping 未产出可用结果（exit=$exitCode'
        '${stderrText.isEmpty ? '' : '：${_snippet(stderrText)}'}），'
        '请改用 TCP / UDP 测',
      );
    }

    if (!token.isCancelled) {
      // 用完整输出补齐尾部无响应（transmitted 为准，不虚报）。
      final List<LocalPingSample> parsed =
          parsePingOutput(stdoutBuffer.toString(), count: request.count);
      for (final LocalPingSample sample in parsed) {
        emit(sample);
      }
      samples.sort(
          (LocalPingSample a, LocalPingSample b) => a.index.compareTo(b.index));
    }

    return _result(
      request,
      startedAt: startedAt,
      samples: samples,
      cancelled: token.isCancelled,
      warnings: <String>[
        if (exitCode != 0 && samples.any((LocalPingSample s) => s.ok))
          'ping 进程以 exit=$exitCode 结束，结果按已收到的回复统计',
      ],
    );
  }

  String _snippet(String text) {
    final String oneLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return oneLine.length <= 120 ? oneLine : '${oneLine.substring(0, 120)}…';
  }
}

/// 带缓冲的 socket 读端：SOCKS 回复可能分片到达，readExact
/// 凑满才返回；超时 / 取消 / 对端关闭分别抛对应异常。
class _SocketReader {
  _SocketReader(Socket socket) {
    _sub = socket.listen(
      (List<int> data) {
        _buffer.addAll(data);
        _wake();
      },
      onError: (Object e) {
        _error = e;
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
      cancelOnError: true,
    );
  }

  late final StreamSubscription<List<int>> _sub;
  final List<int> _buffer = <int>[];
  Completer<void>? _waiter;
  Object? _error;
  bool _done = false;

  void _wake() {
    final Completer<void>? waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<Uint8List> readExact(
    int count, {
    required Duration timeout,
    required LocalPingCancelToken token,
  }) async {
    final DateTime deadline = DateTime.now().add(timeout);
    token.onCancel(_wake);
    while (_buffer.length < count) {
      if (token.isCancelled) throw _cancelledMarker;
      if (_error != null) throw _error!;
      if (_done) throw const SocketException('连接被对端关闭');
      final Duration remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('SOCKS5 回复超时', timeout);
      }
      final Completer<void> waiter = Completer<void>();
      _waiter = waiter;
      try {
        await waiter.future.timeout(remaining);
      } on TimeoutException {
        throw TimeoutException('SOCKS5 回复超时', timeout);
      } finally {
        if (identical(_waiter, waiter)) _waiter = null;
      }
    }
    final Uint8List out = Uint8List.fromList(_buffer.sublist(0, count));
    _buffer.removeRange(0, count);
    return out;
  }

  Future<void> close() => _sub.cancel();
}

/// UDP 收包等待器：顺序探测，一次只等一个匹配的回包；不匹配
/// 的包（迟到 / 串话）丢弃继续等到超时，超时返回 null。
class _DatagramWaiter {
  _DatagramWaiter(Stream<Datagram> datagrams) {
    _sub = datagrams.listen(
      (Datagram datagram) {
        final bool Function(Datagram)? matcher = _matcher;
        final Completer<Datagram?>? completer = _completer;
        if (matcher != null &&
            completer != null &&
            !completer.isCompleted &&
            matcher(datagram)) {
          completer.complete(datagram);
        }
      },
      onError: (Object _) {},
    );
  }

  late final StreamSubscription<Datagram> _sub;
  bool Function(Datagram)? _matcher;
  Completer<Datagram?>? _completer;

  Future<Datagram?> waitFor(
    bool Function(Datagram) matcher, {
    required Duration timeout,
    required LocalPingCancelToken token,
  }) async {
    final Completer<Datagram?> completer = Completer<Datagram?>();
    _matcher = matcher;
    _completer = completer;
    final Timer timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(null);
    });
    token.onCancel(() {
      timer.cancel();
      if (!completer.isCompleted) completer.complete(null);
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
      _matcher = null;
      _completer = null;
    }
  }

  Future<void> close() => _sub.cancel();
}
