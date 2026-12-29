import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/probe_auth.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/local_ping.dart';
import 'package:skylane/ui/widgets/local_ping_panel.dart';

LocalPingRequest _request({
  LocalPingProtocol protocol = LocalPingProtocol.tcp,
  LocalPingExit exit = const LocalPingExit.pool('proxy', 'Proxy'),
  String host = 'example.com',
  int port = 443,
  int proxyPort = 7890,
  int count = 4,
  Duration timeout = const Duration(seconds: 2),
  Duration interval = const Duration(milliseconds: 10),
  bool probeAvailable = true,
}) {
  return LocalPingRequest(
    target: LocalPingTarget(host, port),
    protocol: protocol,
    exit: exit,
    proxyPort: proxyPort,
    count: count,
    timeout: timeout,
    interval: interval,
    probeAvailable: probeAvailable,
  );
}

/// 回环假 SOCKS5 服务器：真认证握手、真 CONNECT / UDP
/// ASSOCIATE 回复、真 UDP 中继（DNS 载荷回 DNS 响应），
/// 用来验证自写 SOCKS5 客户端与探针用户名下发。
class _FakeSocksServer {
  ServerSocket? _server;
  RawDatagramSocket? _relay;
  final List<Socket> _sockets = <Socket>[];

  final List<String> usernames = <String>[];
  final List<int> commands = <int>[];
  final List<String> targets = <String>[];

  /// CONNECT 回复的 REP（0 成功）。
  int connectRep = 0;

  /// true 时认证一律拒绝。
  bool rejectAuth = false;

  /// true 时协商回无认证（探针用户传不过去的情形）。
  bool noAuthMethod = false;

  /// CONNECT 回复延迟（取消 / 超时测试用）；null = 永不回复。
  Duration? connectDelay = Duration.zero;

  /// true 时 UDP 中继只收不回。
  bool dropUdp = false;

  int get port => _server!.port;
  int get relayPort => _relay!.port;

  Future<void> start() async {
    _relay = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    _relay!.listen((RawSocketEvent event) {
      if (event != RawSocketEvent.read) return;
      Datagram? dg;
      while ((dg = _relay!.receive()) != null) {
        if (dropUdp) continue;
        final Socks5UdpDatagram decoded = decodeSocks5UdpDatagram(dg!.data);
        final Uint8List payload = Uint8List.fromList(decoded.payload);
        if (payload.length >= 12) {
          // DNS 响应：同 ID、QR=1。
          payload[2] = 0x81;
          payload[3] = 0x80;
        }
        _relay!.send(
          encodeSocks5UdpDatagram(
            host: decoded.host,
            port: decoded.port,
            payload: payload,
          ),
          dg.address,
          dg.port,
        );
      }
    });
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    for (final Socket s in _sockets) {
      s.destroy();
    }
    await _server?.close();
    _relay?.close();
  }

  void _handle(Socket socket) {
    _sockets.add(socket);
    final List<int> buffer = <int>[];
    int stage = 0; // 0 greeting, 1 auth, 2 request, 3 done
    socket.listen(
      (List<int> data) {
        buffer.addAll(data);
        while (true) {
          if (stage == 0) {
            if (buffer.length < 2) return;
            final int nMethods = buffer[1];
            if (buffer.length < 2 + nMethods) return;
            buffer.removeRange(0, 2 + nMethods);
            if (noAuthMethod) {
              socket.add(<int>[0x05, 0x00]);
              stage = 2;
            } else {
              socket.add(<int>[0x05, 0x02]);
              stage = 1;
            }
          } else if (stage == 1) {
            if (buffer.length < 2) return;
            final int userLen = buffer[1];
            if (buffer.length < 2 + userLen + 1) return;
            final int passLen = buffer[2 + userLen];
            if (buffer.length < 2 + userLen + 1 + passLen) return;
            usernames.add(utf8.decode(buffer.sublist(2, 2 + userLen)));
            buffer.removeRange(0, 2 + userLen + 1 + passLen);
            socket.add(<int>[0x01, rejectAuth ? 0x01 : 0x00]);
            stage = 2;
          } else if (stage == 2) {
            if (buffer.length < 4) return;
            final int cmd = buffer[1];
            final int atyp = buffer[3];
            final int? addrLen =
                socks5AddressLength(atyp, buffer.length > 4 ? buffer[4] : null);
            if (addrLen == null || buffer.length < 3 + addrLen + 2) return;
            final List<int> requestBytes = buffer.sublist(0, 3 + addrLen + 2);
            buffer.removeRange(0, 3 + addrLen + 2);
            commands.add(cmd);
            // 借回复解析器读目标地址（同格式）。
            final Socks5Reply parsed = parseSocks5Reply(requestBytes);
            targets.add('${parsed.boundHost}:${parsed.boundPort}');
            stage = 3;
            if (cmd == kSocks5CmdUdpAssociate) {
              socket.add(<int>[
                0x05,
                0x00,
                0x00,
                0x01,
                127,
                0,
                0,
                1,
                (relayPort >> 8) & 0xff,
                relayPort & 0xff,
              ]);
            } else if (connectDelay != null) {
              final int rep = connectRep;
              Timer(connectDelay!, () {
                try {
                  socket.add(<int>[
                    0x05,
                    rep,
                    0x00,
                    0x01,
                    127,
                    0,
                    0,
                    1,
                    0x04,
                    0x38,
                  ]);
                } catch (_) {}
              });
            }
            return;
          } else {
            return;
          }
        }
      },
      onError: (Object _) {},
      onDone: () {},
    );
  }
}

/// 假 UDP socket：沙箱 / CI 可能禁止 UDP send（真机无此限制），
/// 用内存回包验证 SOCKS5 UDP 封装、DNS 回包判定与统计。
/// viaSocks 时按中继语义解封装再封装回包；drop 时只收不回。
class _FakeUdpSocket implements LocalPingUdpSocket {
  _FakeUdpSocket({this.viaSocks = true, this.drop = false});

  final bool viaSocks;
  final bool drop;
  final StreamController<Datagram> _controller =
      StreamController<Datagram>.broadcast();
  final List<List<int>> sent = <List<int>>[];

  @override
  int send(List<int> data, InternetAddress address, int port) {
    sent.add(List<int>.of(data));
    if (drop) return data.length;
    Timer(const Duration(milliseconds: 1), () {
      if (_controller.isClosed) return;
      final List<int> reply;
      if (viaSocks) {
        final Socks5UdpDatagram decoded = decodeSocks5UdpDatagram(data);
        final Uint8List payload = Uint8List.fromList(decoded.payload);
        if (payload.length >= 12) {
          payload[2] = 0x81;
          payload[3] = 0x80;
        }
        reply = encodeSocks5UdpDatagram(
          host: decoded.host,
          port: decoded.port,
          payload: payload,
        );
      } else {
        final Uint8List payload = Uint8List.fromList(data);
        if (payload.length >= 12) {
          payload[2] = 0x81;
          payload[3] = 0x80;
        }
        reply = payload;
      }
      _controller.add(Datagram(Uint8List.fromList(reply), address, port));
    });
    return data.length;
  }

  @override
  Stream<Datagram> get datagrams => _controller.stream;

  @override
  void close() {
    if (!_controller.isClosed) unawaited(_controller.close());
  }
}

LocalPingRunner _udpRunner(_FakeUdpSocket socket) {
  return LocalPingRunner(
    transport: RealLocalPingTransport(
      udpSocketFactory: (InternetAddress _) async => socket,
    ),
  );
}

void main() {
  tearDown(clearRunningMixedAuth);

  group('统计计算', () {
    test('平均/最低/最高/抖动/丢包', () {
      final LocalPingStats stats = LocalPingStats.fromSamples(
        const <LocalPingSample>[
          LocalPingSample(index: 1, rttMs: 10),
          LocalPingSample(index: 2, rttMs: 20),
          LocalPingSample(index: 3, error: '无响应（超时）'),
          LocalPingSample(index: 4, rttMs: 40),
        ],
      );
      expect(stats.sent, 4);
      expect(stats.received, 3);
      expect(stats.lost, 1);
      expect(stats.lossPercent, 25);
      expect(stats.avgMs, closeTo(70 / 3, 0.001));
      expect(stats.minMs, 10);
      expect(stats.maxMs, 40);
      // 相邻成功样本差：|20-10|、|40-20| 平均 15。
      expect(stats.jitterMs, 15);
      expect(stats.mdevMs, isNotNull);
    });

    test('全失败不编平均值，空样本丢包率为 null', () {
      final LocalPingStats failed = LocalPingStats.fromSamples(
        const <LocalPingSample>[
          LocalPingSample(index: 1, error: 'x'),
          LocalPingSample(index: 2, error: 'x'),
        ],
      );
      expect(failed.lossPercent, 100);
      expect(failed.avgMs, isNull);
      expect(failed.jitterMs, isNull);
      final LocalPingStats empty =
          LocalPingStats.fromSamples(const <LocalPingSample>[]);
      expect(empty.lossPercent, isNull);
    });
  });

  group('目标解析', () {
    test('域名默认端口 / 内联端口 / 端口框优先', () {
      expect(
        parseLocalPingTarget(
                hostInput: 'example.com', protocol: LocalPingProtocol.tcp)
            .target!
            .port,
        443,
      );
      expect(
        parseLocalPingTarget(
                hostInput: 'example.com', protocol: LocalPingProtocol.udp)
            .target!
            .port,
        53,
      );
      final ParsedLocalPingTarget inline = parseLocalPingTarget(
        hostInput: 'https://example.com:8443/path',
        protocol: LocalPingProtocol.tcp,
      );
      expect(inline.target!.host, 'example.com');
      expect(inline.target!.port, 8443);
      expect(
        parseLocalPingTarget(
          hostInput: 'example.com:8443',
          portInput: '443',
          protocol: LocalPingProtocol.tcp,
        ).target!.port,
        443,
      );
    });

    test('IPv6 方括号 / ICMP 无端口 / 非法输入', () {
      final ParsedLocalPingTarget v6 = parseLocalPingTarget(
        hostInput: '[2001:db8::1]:53',
        protocol: LocalPingProtocol.udp,
      );
      expect(v6.target!.host, '2001:db8::1');
      expect(v6.target!.port, 53);
      expect(v6.target!.display, '[2001:db8::1]:53');
      final ParsedLocalPingTarget icmp = parseLocalPingTarget(
        hostInput: 'example.com',
        portInput: '99999',
        protocol: LocalPingProtocol.icmp,
      );
      expect(icmp.target!.port, 0);
      expect(
        parseLocalPingTarget(
                hostInput: 'not a host', protocol: LocalPingProtocol.tcp)
            .error,
        isNotNull,
      );
      expect(
        parseLocalPingTarget(
                hostInput: 'example.com',
                portInput: '0',
                protocol: LocalPingProtocol.tcp)
            .error,
        isNotNull,
      );
      expect(
        parseLocalPingTarget(hostInput: '', protocol: LocalPingProtocol.tcp)
            .error,
        isNotNull,
      );
    });
  });

  group('SOCKS5 编解码', () {
    test('greeting / auth / request 域名与 IP', () {
      expect(encodeSocks5Greeting(withAuth: true), <int>[5, 2, 0, 2]);
      expect(
        encodeSocks5AuthRequest('probe-proxy', 'pw'),
        <int>[1, 11, ...utf8.encode('probe-proxy'), 2, ...utf8.encode('pw')],
      );
      final Uint8List domain = encodeSocks5Request(
          command: kSocks5CmdConnect, host: 'example.com', port: 443);
      expect(domain.sublist(0, 5), <int>[5, 1, 0, 3, 11]);
      expect(domain.sublist(domain.length - 2), <int>[0x01, 0xbb]);
      final Uint8List v4 = encodeSocks5Request(
          command: kSocks5CmdUdpAssociate, host: '0.0.0.0', port: 0);
      expect(v4, <int>[5, 3, 0, 1, 0, 0, 0, 0, 0, 0]);
      final Uint8List v6 = encodeSocks5Address('2001:db8::1');
      expect(v6.length, 17);
      expect(v6[0], 4);
    });

    test('reply 解析与 REP 文案', () {
      final Socks5Reply ok =
          parseSocks5Reply(<int>[5, 0, 0, 1, 127, 0, 0, 1, 0x1e, 0x61]);
      expect(ok.ok, isTrue);
      expect(ok.boundHost, '127.0.0.1');
      expect(ok.boundPort, 7777);
      final Socks5Reply refused =
          parseSocks5Reply(<int>[5, 5, 0, 3, 3, ...utf8.encode('a.b'), 0, 80]);
      expect(refused.ok, isFalse);
      expect(refused.message, '连接被拒绝');
      expect(refused.boundHost, 'a.b');
      expect(() => parseSocks5Reply(<int>[5, 0]), throwsFormatException);
      expect(socks5ReplyMessage(7), contains('不支持该命令'));
    });

    test('UDP 报文编解码往返，分片拒绝', () {
      final Uint8List datagram = encodeSocks5UdpDatagram(
        host: 'example.com',
        port: 53,
        payload: <int>[1, 2, 3],
      );
      final Socks5UdpDatagram decoded = decodeSocks5UdpDatagram(datagram);
      expect(decoded.host, 'example.com');
      expect(decoded.port, 53);
      expect(decoded.payload, <int>[1, 2, 3]);
      final Uint8List frag = Uint8List.fromList(datagram)..[2] = 1;
      expect(() => decodeSocks5UdpDatagram(frag), throwsFormatException);
    });

    test('DNS / NTP 载荷与回包判定', () {
      const LocalPingTarget dns = LocalPingTarget('example.com', 53);
      final Uint8List query = buildUdpProbePayload(target: dns, sequence: 1);
      expect(isDnsResponse(query, (0x4c50 + 1) & 0xffff), isFalse,
          reason: '查询本身不是响应');
      final Uint8List response = Uint8List.fromList(query)..[2] = 0x81;
      expect(
        isUdpProbeReply(target: dns, sequence: 1, payload: response),
        isTrue,
      );
      expect(
        isUdpProbeReply(target: dns, sequence: 2, payload: response),
        isFalse,
        reason: '迟到包不能冒充下一次',
      );
      const LocalPingTarget ntp = LocalPingTarget('pool.example.com', 123);
      final Uint8List ntpReq = buildUdpProbePayload(target: ntp, sequence: 1);
      expect(ntpReq.length, 48);
      expect(isNtpResponse(ntpReq), isFalse);
      final Uint8List ntpResp = Uint8List.fromList(ntpReq)..[0] = 0x24;
      expect(isNtpResponse(ntpResp), isTrue);
    });
  });

  group('ping 输出解析', () {
    test('逐次回复 / 缺失记超时 / 汇总为准', () {
      final List<LocalPingSample> samples = parsePingOutput(
        '''
PING example.com (93.184.216.34) 56(84) bytes of data.
64 bytes from 93.184.216.34: icmp_seq=1 ttl=64 time=12.3 ms
64 bytes from 93.184.216.34: icmp_seq=3 ttl=64 time<1 ms
From 192.168.1.1 icmp_seq=4 Destination Host Unreachable

--- example.com ping statistics ---
4 packets transmitted, 2 received, +1 errors, 50% packet loss
''',
        count: 4,
      );
      expect(samples.length, 4);
      expect(samples[0].rttMs, 12.3);
      expect(samples[0].detail, contains('ttl=64'));
      expect(samples[1].error, contains('无响应'));
      expect(samples[2].rttMs, 0.5);
      expect(samples[2].detail, contains('time<1'));
      expect(samples[3].error, contains('不可达'));
    });

    test('seq 从 0 起的实现也能归一化', () {
      final List<LocalPingSample> samples = parsePingOutput(
        '64 bytes from 1.1.1.1: icmp_seq=0 ttl=64 time=5 ms\n'
        '64 bytes from 1.1.1.1: icmp_seq=1 ttl=64 time=6 ms\n',
        count: 2,
      );
      expect(samples.map((LocalPingSample s) => s.rttMs), <double>[5, 6]);
    });
  });

  group('校验与口径', () {
    test('ICMP 选池 / 实际路线明示不支持', () {
      expect(
        () => validateLocalPingRequest(_request(
          protocol: LocalPingProtocol.icmp,
          port: 0,
        )),
        throwsA(isA<LocalPingException>().having(
            (LocalPingException e) => e.message,
            'message',
            contains('ICMP 不支持经出口池'))),
      );
      expect(
        () => validateLocalPingRequest(_request(
          protocol: LocalPingProtocol.icmp,
          port: 0,
          exit: const LocalPingExit.actualRoute(),
        )),
        throwsA(isA<LocalPingException>().having(
            (LocalPingException e) => e.message,
            'message',
            contains('测不了实际路线'))),
      );
    });

    test('未连接选池报错；LAN 占混合端口时选池报错', () {
      expect(
        () => validateLocalPingRequest(_request(proxyPort: 0)),
        throwsA(isA<LocalPingException>()),
      );
      registerRunningMixedAuth(
        mixedPort: 7890,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      // 即使调用方忘了传 probeAvailable=false 也要拦住。
      expect(
        () => validateLocalPingRequest(_request()),
        throwsA(isA<LocalPingException>().having(
            (LocalPingException e) => e.message, 'message', contains('局域网共享'))),
      );
      // 实际路线在 LAN 模式下允许。
      validateLocalPingRequest(
          _request(exit: const LocalPingExit.actualRoute()));
    });

    test('口径文案区分池 / 直连 / 实际 / 本机', () {
      expect(localPingBasisNote(_request()), contains('指定出口池'));
      expect(
        localPingBasisNote(_request(exit: const LocalPingExit.direct())),
        contains('内核直连'),
      );
      expect(
        localPingBasisNote(_request(exit: const LocalPingExit.actualRoute())),
        contains('实际路线'),
      );
      expect(
        localPingBasisNote(
            _request(exit: const LocalPingExit.direct(), proxyPort: 0)),
        contains('本机直连'),
      );
      expect(
        localPingProtocolNote(LocalPingProtocol.udp, 443),
        contains('不等于丢包'),
      );
    });
  });

  group('真传输（回环假 SOCKS5）', () {
    late _FakeSocksServer server;

    setUp(() async {
      server = _FakeSocksServer();
      await server.start();
    });
    tearDown(() => server.stop());

    test('TCP 经池：探针用户名下发，逐次成功', () async {
      final LocalPingResult result = await LocalPingRunner().run(
        _request(proxyPort: server.port, count: 3),
      );
      expect(result.samples.length, 3);
      expect(result.samples.every((LocalPingSample s) => s.ok), isTrue);
      expect(server.usernames, everyElement('probe-proxy'));
      expect(server.targets, everyElement('example.com:443'));
      expect(result.basisNote, contains('指定出口池'));
      expect(result.stats.lossPercent, 0);
    });

    test('TCP REP 拒绝逐次记样本，不抛整轮', () async {
      server.connectRep = 5;
      final LocalPingResult result = await LocalPingRunner().run(
        _request(proxyPort: server.port, count: 2),
      );
      expect(result.stats.received, 0);
      expect(result.stats.lossPercent, 100);
      expect(result.samples.first.error, '连接被拒绝');
    });

    test('TCP 超时诚实记无响应', () async {
      server.connectDelay = null;
      final LocalPingResult result = await LocalPingRunner().run(
        _request(
          proxyPort: server.port,
          count: 2,
          timeout: const Duration(milliseconds: 300),
        ),
      );
      expect(result.samples.length, 2);
      expect(result.samples.every((LocalPingSample s) => !s.ok), isTrue);
      expect(result.samples.first.error, contains('超时'));
    });

    test('取消返回部分结果，未尝试不算丢包', () async {
      server.connectDelay = const Duration(seconds: 3);
      final LocalPingCancelToken token = LocalPingCancelToken();
      final Future<LocalPingResult> future = LocalPingRunner().run(
        _request(
          proxyPort: server.port,
          count: 10,
          timeout: const Duration(seconds: 5),
        ),
        cancelToken: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      token.cancel();
      final LocalPingResult result = await future;
      expect(result.cancelled, isTrue);
      expect(result.plannedCount, 10);
      expect(result.samples.length, lessThan(10));
      expect(result.stats.sent, result.samples.length);
    });

    test('认证被拒 / 无认证协商整轮中止并明示', () async {
      server.rejectAuth = true;
      await expectLater(
        LocalPingRunner().run(_request(proxyPort: server.port, count: 1)),
        throwsA(isA<LocalPingException>().having(
            (LocalPingException e) => e.message,
            'message',
            contains('凭据被混合入站拒绝'))),
      );
      server.rejectAuth = false;
      server.noAuthMethod = true;
      await expectLater(
        LocalPingRunner().run(_request(proxyPort: server.port, count: 1)),
        throwsA(isA<LocalPingException>().having(
            (LocalPingException e) => e.message,
            'message',
            contains('探针用户无法下发'))),
      );
    });

    test('UDP 经池 DNS 回包成功，用户名为探针用户', () async {
      final _FakeUdpSocket udp = _FakeUdpSocket();
      final LocalPingResult result = await _udpRunner(udp).run(
        _request(
          protocol: LocalPingProtocol.udp,
          port: 53,
          proxyPort: server.port,
          count: 3,
        ),
      );
      expect(result.stats.received, 3);
      expect(server.commands, contains(kSocks5CmdUdpAssociate));
      expect(server.usernames, everyElement('probe-proxy'));
      expect(result.warnings.join(), contains('无响应占比'));
      expect(udp.sent.length, 3);
    });

    test('UDP 无回包记无响应并警告不等于丢包', () async {
      final LocalPingResult result =
          await _udpRunner(_FakeUdpSocket(drop: true)).run(
        _request(
          protocol: LocalPingProtocol.udp,
          port: 443,
          proxyPort: server.port,
          count: 2,
          timeout: const Duration(milliseconds: 300),
        ),
      );
      expect(result.stats.received, 0);
      expect(result.samples.first.error, contains('无响应'));
      expect(result.warnings.join(), contains('通用载荷'));
      expect(result.warnings.join(), contains('不等于丢包'));
    });

    test('LAN 模式实际路线用局域网凭据', () async {
      registerRunningMixedAuth(
        mixedPort: server.port,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      final LocalPingResult result = await LocalPingRunner().run(
        _request(
          exit: const LocalPingExit.actualRoute(),
          proxyPort: server.port,
          count: 1,
          probeAvailable: false,
        ),
      );
      expect(result.stats.received, 1);
      expect(server.usernames, <String>['lan-user']);
    });
  });

  group('真传输（本机直连）', () {
    test('TCP 直连回环成功并明示本机口径', () async {
      final ServerSocket listener =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(listener.close);
      listener.listen((Socket s) => s.destroy());
      final LocalPingResult result = await LocalPingRunner().run(
        _request(
          exit: const LocalPingExit.direct(),
          host: '127.0.0.1',
          port: listener.port,
          proxyPort: 0,
          count: 3,
        ),
      );
      expect(result.stats.received, 3);
      expect(result.resolvedAddress, '127.0.0.1');
      expect(result.basisNote, contains('本机直连'));
    });

    test('TCP 直连被拒绝逐次标明', () async {
      final ServerSocket listener =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final int closedPort = listener.port;
      await listener.close();
      final LocalPingResult result = await LocalPingRunner().run(
        _request(
          exit: const LocalPingExit.direct(),
          host: '127.0.0.1',
          port: closedPort,
          proxyPort: 0,
          count: 2,
        ),
      );
      expect(result.stats.received, 0);
      expect(result.samples.first.error, '连接被拒绝');
    });

    test('UDP 直连回包成功（假 socket，沙箱禁 UDP send）', () async {
      final _FakeUdpSocket udp = _FakeUdpSocket(viaSocks: false);
      final LocalPingResult result = await _udpRunner(udp).run(
        _request(
          protocol: LocalPingProtocol.udp,
          exit: const LocalPingExit.direct(),
          host: '127.0.0.1',
          port: 53,
          proxyPort: 0,
          count: 2,
        ),
      );
      expect(result.stats.received, 2);
      expect(result.basisNote, contains('本机直连'));
    });
  });

  group('ICMP（假 ping 进程）', () {
    LocalPingRunner runnerWithScript(String script) {
      return LocalPingRunner(
        transport: RealLocalPingTransport(
          processStarter: (String exe, List<String> args) =>
              Process.start('/bin/sh', <String>['-c', script]),
        ),
      );
    }

    test('解析逐次输出，缺失记无响应', () async {
      final LocalPingResult result = await runnerWithScript(
        "printf '%s\\n' "
        "'64 bytes from 1.1.1.1: icmp_seq=1 ttl=64 time=10.5 ms' "
        "'64 bytes from 1.1.1.1: icmp_seq=3 ttl=64 time=20.5 ms' "
        "'3 packets transmitted, 2 received, 33% packet loss'",
      ).run(_request(
        protocol: LocalPingProtocol.icmp,
        exit: const LocalPingExit.direct(),
        port: 0,
        proxyPort: 0,
        count: 3,
      ));
      expect(result.samples.length, 3);
      expect(result.stats.received, 2);
      expect(result.samples[1].error, contains('无响应'));
      expect(result.basisNote, contains('系统 ping 直连'));
    });

    test('ping 不可用诚实报错并引导 TCP/UDP', () async {
      final LocalPingRunner runner = LocalPingRunner(
        transport: RealLocalPingTransport(
          processStarter: (String exe, List<String> args) async =>
              throw ProcessException(exe, args, 'not found', 2),
        ),
      );
      await expectLater(
        runner.run(_request(
          protocol: LocalPingProtocol.icmp,
          exit: const LocalPingExit.direct(),
          port: 0,
          proxyPort: 0,
          count: 2,
        )),
        throwsA(isA<LocalPingException>()
            .having((LocalPingException e) => e.kind, 'kind',
                LocalPingErrorKind.unsupported)
            .having((LocalPingException e) => e.message, 'message',
                contains('改用 TCP / UDP'))),
      );
    });

    test('ping 无权限诚实报错，不假装成功', () async {
      await expectLater(
        runnerWithScript(
          "echo 'ping: socket: Operation not permitted' >&2; exit 2",
        ).run(_request(
          protocol: LocalPingProtocol.icmp,
          exit: const LocalPingExit.direct(),
          port: 0,
          proxyPort: 0,
          count: 2,
        )),
        throwsA(isA<LocalPingException>().having(
            (LocalPingException e) => e.message, 'message', contains('无权限'))),
      );
    });

    test('取消杀进程并返回已测部分', () async {
      final LocalPingCancelToken token = LocalPingCancelToken();
      final Future<LocalPingResult> future = runnerWithScript(
        "printf '%s\\n' "
        "'64 bytes from 1.1.1.1: icmp_seq=1 ttl=64 time=9 ms'; sleep 10",
      ).run(
        _request(
          protocol: LocalPingProtocol.icmp,
          exit: const LocalPingExit.direct(),
          port: 0,
          proxyPort: 0,
          count: 10,
        ),
        cancelToken: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      token.cancel();
      final LocalPingResult result =
          await future.timeout(const Duration(seconds: 5));
      expect(result.cancelled, isTrue);
      expect(result.samples.length, 1);
      expect(result.stats.received, 1);
    });
  });

  group('面板', () {
    testWidgets('顶部用途说明常驻摘要，可展开三点；320px 2x 无溢出', (WidgetTester tester) async {
      final AppController controller = AppController();
      final EngineController engine = EngineController(app: controller);
      addTearDown(() {
        engine.dispose();
        controller.dispose();
      });
      tester.view.physicalSize = const Size(640, 4800);
      tester.view.devicePixelRatio = 2.0; // 逻辑宽 320
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: MediaQuery(
                data: MediaQueryData(
                  size: const Size(320, 2400),
                  textScaler: const TextScaler.linear(2),
                ),
                child: LocalPingPanel(engine: engine, controller: controller),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // 首次进入直接看到用途摘要。
      expect(find.text(kLocalPingPurposeSummary), findsOneWidget);
      expect(find.text('开始检测'), findsOneWidget);
      await tester.tap(find.byTooltip('展开用途说明'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('这是干什么的'), findsOneWidget);
      expect(find.textContaining('什么时候用它'), findsOneWidget);
      expect(find.textContaining('结果怎么看'), findsOneWidget);
      expect(find.textContaining('延迟低但丢包高'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点开始逐次出结果并展示统计与口径', (WidgetTester tester) async {
      final AppController controller = AppController();
      final EngineController engine = EngineController(app: controller);
      addTearDown(() {
        engine.dispose();
        controller.dispose();
      });
      final LocalPingRunner runner = LocalPingRunner(
        transport: _FakeTransport((LocalPingRequest request,
            LocalPingCancelToken token,
            void Function(LocalPingSample)? onSample) async {
          final List<LocalPingSample> samples = <LocalPingSample>[
            const LocalPingSample(index: 1, rttMs: 12),
            const LocalPingSample(index: 2, error: '无响应（2.0 秒超时）'),
            const LocalPingSample(index: 3, rttMs: 18),
          ];
          for (final LocalPingSample s in samples) {
            onSample?.call(s);
          }
          return LocalPingResult(
            startedAt: DateTime(2026, 12, 30),
            finishedAt: DateTime(2026, 12, 30),
            target: request.target,
            protocol: request.protocol,
            exitLabel: request.exit.label,
            exitKind: request.exit.kind,
            plannedCount: request.count,
            samples: samples,
            basisNote: localPingBasisNote(request),
          );
        }),
      );
      tester.view.physicalSize = const Size(780, 4400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: LocalPingPanel(
                engine: engine,
                controller: controller,
                runner: runner,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('开始检测'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('平均'), findsOneWidget);
      expect(find.text('抖动'), findsOneWidget);
      expect(find.text('丢包率'), findsOneWidget);
      expect(find.textContaining('成功 2 / 已测 3 次'), findsOneWidget);
      expect(find.textContaining('本机直连实测'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // 英文界面：用途三点 / 按钮 / 状态 / 结果 / 数据层中文消息
    // 映射后全部英文，且渲染文本无中文残留。
    testWidgets('英文界面全英文：用途、结果、警告与样本错误', (WidgetTester tester) async {
      final AppController controller = AppController();
      final EngineController engine = EngineController(app: controller);
      addTearDown(() {
        engine.dispose();
        controller.dispose();
      });
      final LocalPingRunner runner = LocalPingRunner(
        transport: _FakeTransport((LocalPingRequest request,
            LocalPingCancelToken token,
            void Function(LocalPingSample)? onSample) async {
          final List<LocalPingSample> samples = <LocalPingSample>[
            const LocalPingSample(
                index: 1, rttMs: 0.5, detail: 'time<1 ms（按 0.5 ms 计） · ttl=64'),
            const LocalPingSample(index: 2, error: '无响应（2.0 秒超时）'),
            const LocalPingSample(index: 3, error: '连接被拒绝'),
          ];
          for (final LocalPingSample sample in samples) {
            onSample?.call(sample);
          }
          return LocalPingResult(
            startedAt: DateTime(2026, 12, 30),
            finishedAt: DateTime(2026, 12, 30),
            target: request.target,
            protocol: request.protocol,
            exitLabel: request.exit.label,
            exitKind: request.exit.kind,
            plannedCount: request.count,
            samples: samples,
            // 数据层快照是中文，面板须按当前语言重算口径。
            basisNote: localPingBasisNote(request),
            warnings: const <String>[
              'UDP 443 端口发的是通用载荷，多数服务不回包：无响应不等于丢包，建议改测 53（DNS）',
              'UDP 无响应也可能是目标不回包、被防火墙丢弃或出口不支持 UDP 转发，'
                  '丢包率按「无响应占比」理解，不要当成链路真实丢包',
            ],
          );
        }),
      );
      tester.view.physicalSize = const Size(780, 5200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SkyL10n(
          language: SkyLanguage.english,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: LocalPingPanel(
                  engine: engine,
                  controller: controller,
                  runner: runner,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('LocalPing latency check'), findsOneWidget);
      expect(find.text(kLocalPingPurposeSummaryEn), findsOneWidget);
      expect(find.text('Protocol'), findsOneWidget);
      expect(find.text('Target'), findsOneWidget);
      expect(find.text('Exit'), findsOneWidget);
      expect(find.text('Attempts'), findsOneWidget);
      expect(find.text('Timeout each'), findsOneWidget);
      expect(find.text('10 times'), findsOneWidget);
      expect(find.text('2s'), findsOneWidget);
      expect(find.text('Start check'), findsOneWidget);
      expect(find.textContaining('Direct (not connected'), findsOneWidget);
      expect(find.textContaining('does not represent any exit pool'),
          findsOneWidget);
      expect(find.textContaining('TCP measures connect time'), findsOneWidget);
      await tester.tap(find.byTooltip('Show what this does'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('What it does'), findsOneWidget);
      expect(find.textContaining('When to use it'), findsOneWidget);
      expect(find.textContaining('How to read the result'), findsOneWidget);
      expect(find.textContaining('Low latency with high loss'), findsOneWidget);

      await tester.tap(find.text('Start check'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Average'), findsOneWidget);
      expect(find.text('Min'), findsOneWidget);
      expect(find.text('Max'), findsOneWidget);
      expect(find.text('Jitter'), findsOneWidget);
      expect(find.text('Packet loss'), findsOneWidget);
      expect(find.textContaining('1 succeeded / 3 attempted'), findsOneWidget);
      expect(find.textContaining('Measured directly on this device'),
          findsOneWidget);
      expect(find.textContaining('No response (2.0s timeout)'), findsOneWidget);
      expect(find.textContaining('Connection refused'), findsOneWidget);
      expect(find.textContaining('counted as 0.5 ms'), findsOneWidget);
      expect(find.textContaining('generic payload'), findsOneWidget);
      expect(find.textContaining('no-response share'), findsOneWidget);
      // 关键中文残留不存在：全部渲染文本无汉字。
      final String rendered = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text t) => t.data ?? t.textSpan?.toPlainText() ?? '')
          .join('\n');
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(rendered), isFalse,
          reason: rendered);
      expect(tester.takeException(), isNull);
    });

    testWidgets('英文界面错误与不可用出口全英文', (WidgetTester tester) async {
      final AppController controller = AppController();
      final EngineController engine = EngineController(app: controller);
      addTearDown(() {
        engine.dispose();
        controller.dispose();
      });
      tester.view.physicalSize = const Size(780, 4400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SkyL10n(
          language: SkyLanguage.english,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: LocalPingPanel(engine: engine, controller: controller),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // 出口下拉里禁用项带英文 (unavailable)。
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('(unavailable)'), findsWidgets);
      // 点已选的可用项关闭下拉。
      await tester.tap(find.textContaining('Direct (not connected').last);
      await tester.pump(const Duration(milliseconds: 300));
      // 非法目标：数据层中文解析错误映射成英文。
      await tester.enterText(find.byType(TextField).first, 'not a host');
      await tester.tap(find.text('Start check'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.textContaining('Invalid target: enter a domain or IP'),
        findsOneWidget,
      );
      final String rendered = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text t) => t.data ?? t.textSpan?.toPlainText() ?? '')
          .join('\n');
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(rendered), isFalse,
          reason: rendered);
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeTransport implements LocalPingTransport {
  _FakeTransport(this.behaviour);

  final Future<LocalPingResult> Function(
    LocalPingRequest request,
    LocalPingCancelToken token,
    void Function(LocalPingSample)? onSample,
  ) behaviour;

  @override
  Future<LocalPingResult> run(
    LocalPingRequest request, {
    required LocalPingCancelToken cancelToken,
    void Function(LocalPingSample sample)? onSample,
  }) {
    return behaviour(request, cancelToken, onSample);
  }
}
