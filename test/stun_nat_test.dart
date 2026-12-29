import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/probe_auth.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/stun_nat.dart';
import 'package:skylane/ui/widgets/stun_nat_panel.dart';

Uint8List _txn([int seed = 1]) =>
    Uint8List.fromList(List<int>.generate(12, (int i) => seed + i));

StunObservation _obs(
  String host, {
  String? mapped,
  int? port,
  String? error,
}) {
  return StunObservation(
    server: StunServer(host, 3478, host),
    mappedAddress: mapped,
    mappedPort: port,
    rttMs: mapped == null ? null : 20,
    attempts: 1,
    error: error,
  );
}

/// 假会话：按主机名决定映射 / 无响应，可模拟首包丢失。
class _FakeSession implements StunSession {
  _FakeSession(this.handler, {this.localAddressesValue = const <String>[]});

  /// 返回 (映射地址, 映射端口) 或 null（无响应）。
  final (String, int)? Function(String host, int attemptForHost) handler;
  final List<String> localAddressesValue;
  final Map<String, int> attemptsByHost = <String, int>{};
  bool closed = false;

  @override
  int? get localPort => 50000;

  @override
  List<String> get localAddresses => localAddressesValue;

  @override
  Future<StunDatagram?> exchange({
    required String host,
    required int port,
    required Uint8List payload,
    required Duration timeout,
    required bool Function(Uint8List data) accept,
    required StunCancelToken cancelToken,
  }) async {
    final int attempt = (attemptsByHost[host] ?? 0) + 1;
    attemptsByHost[host] = attempt;
    final (String, int)? mapped = handler(host, attempt);
    if (mapped == null) {
      // 模拟等到超时（测试用短超时请求）。
      await Future<void>.delayed(timeout);
      return null;
    }
    final Uint8List response = buildStunBindingSuccess(
      transactionId: Uint8List.sublistView(payload, 8, 20),
      mappedAddress: mapped.$1,
      mappedPort: mapped.$2,
    );
    if (!accept(response)) return null;
    return StunDatagram(response,
        sourceAddress: '198.51.100.1', sourcePort: port);
  }

  @override
  Future<void> close() async => closed = true;
}

class _FakeTransport implements StunTransport {
  _FakeTransport(this.sessionFactory);

  final StunSession Function(StunRequest request) sessionFactory;
  StunRequest? lastRequest;

  @override
  Future<StunSession> open(
      StunRequest request, StunCancelToken cancelToken) async {
    lastRequest = request;
    return sessionFactory(request);
  }
}

const StunRequest _directRequest = StunRequest(
  exit: StunExit.direct(),
  proxyPort: 0,
  perServerTimeout: Duration(milliseconds: 120),
);

void main() {
  group('STUN 报文编解码', () {
    test('binding request 头：类型 / 长度 / magic / 事务 ID', () {
      final Uint8List req = buildStunBindingRequest(_txn(7));
      expect(req.length, 20);
      final ByteData view = ByteData.sublistView(req);
      expect(view.getUint16(0), 0x0001);
      expect(view.getUint16(2), 0);
      expect(view.getUint32(4), 0x2112A442);
      expect(req.sublist(8, 20), _txn(7));
    });

    test('XOR-MAPPED-ADDRESS IPv4 手工报文解析', () {
      // 映射 203.0.113.9:54321，手工 XOR：
      // port ^ 0x2112，addr ^ 0x2112A442。
      const int mappedPort = 54321;
      final List<int> addr = <int>[203, 0, 113, 9];
      const List<int> magic = <int>[0x21, 0x12, 0xA4, 0x42];
      final List<int> xoredAddr = <int>[
        for (int i = 0; i < 4; i++) addr[i] ^ magic[i],
      ];
      final int xoredPort = mappedPort ^ 0x2112;
      final Uint8List packet = Uint8List.fromList(<int>[
        0x01, 0x01, 0x00, 0x0C, // success, length 12
        0x21, 0x12, 0xA4, 0x42,
        ..._txn(3),
        0x00, 0x20, 0x00, 0x08, // XOR-MAPPED, length 8
        0x00, 0x01, (xoredPort >> 8) & 0xFF, xoredPort & 0xFF,
        ...xoredAddr,
      ]);
      final StunBindingResponse? parsed =
          parseStunBindingResponse(packet, expectedTransactionId: _txn(3));
      expect(parsed, isNotNull);
      expect(parsed!.mappedAddress, '203.0.113.9');
      expect(parsed.mappedPort, mappedPort);
      expect(parsed.mappedIsXor, isTrue);
      expect(parsed.mappedEndpoint, '203.0.113.9:54321');
    });

    test('MAPPED-ADDRESS 明文 + OTHER-ADDRESS 解析', () {
      final Uint8List packet = buildStunBindingSuccess(
        transactionId: _txn(5),
        mappedAddress: '192.0.2.44',
        mappedPort: 40000,
        xor: false,
        otherAddress: '192.0.2.45',
        otherPort: 40001,
      );
      final StunBindingResponse? parsed =
          parseStunBindingResponse(packet, expectedTransactionId: _txn(5));
      expect(parsed!.mappedAddress, '192.0.2.44');
      expect(parsed.mappedPort, 40000);
      expect(parsed.mappedIsXor, isFalse);
      expect(parsed.otherAddress, '192.0.2.45');
      expect(parsed.otherPort, 40001);
    });

    test('XOR-MAPPED IPv6 往返', () {
      final Uint8List packet = buildStunBindingSuccess(
        transactionId: _txn(9),
        mappedAddress: '2001:db8::1234',
        mappedPort: 3478,
      );
      final StunBindingResponse? parsed =
          parseStunBindingResponse(packet, expectedTransactionId: _txn(9));
      expect(parsed!.mappedAddress, '2001:db8::1234');
      expect(parsed.mappedPort, 3478);
      expect(parsed.mappedEndpoint, '[2001:db8::1234]:3478');
    });

    test('事务 ID 不匹配 / 截断 / 非 STUN 报文返回 null', () {
      final Uint8List packet = buildStunBindingSuccess(
        transactionId: _txn(1),
        mappedAddress: '192.0.2.1',
        mappedPort: 1234,
      );
      expect(parseStunBindingResponse(packet, expectedTransactionId: _txn(2)),
          isNull);
      expect(parseStunBindingResponse(packet.sublist(0, 10)), isNull);
      expect(
          parseStunBindingResponse(Uint8List.fromList(List<int>.filled(20, 0))),
          isNull);
      // 长度字段谎报（超出实际报文）。
      final Uint8List lying = Uint8List.fromList(packet);
      ByteData.sublistView(lying).setUint16(2, 400);
      expect(parseStunBindingResponse(lying), isNull);
    });

    test('错误响应解析 error code', () {
      final Uint8List packet = Uint8List.fromList(<int>[
        0x01, 0x11, 0x00, 0x08,
        0x21, 0x12, 0xA4, 0x42,
        ..._txn(4),
        0x00, 0x09, 0x00, 0x04, // ERROR-CODE length 4
        0x00, 0x00, 0x04, 0x00, // class 4, number 0 => 400
      ]);
      final StunBindingResponse? parsed =
          parseStunBindingResponse(packet, expectedTransactionId: _txn(4));
      expect(parsed!.isError, isTrue);
      expect(parsed.errorCode, 400);
      expect(parsed.hasMapping, isFalse);
    });
  });

  group('NAT 分类逻辑', () {
    test('全部无响应：UDP 不通，依据写明分不清原因', () {
      final NatClassification c = classifyNat(
        observations: <StunObservation>[
          _obs('a.example', error: '超时无响应'),
          _obs('b.example', error: '超时无响应'),
        ],
        viaKernel: false,
      );
      expect(c.verdict, NatVerdict.udpBlocked);
      expect(c.basis.join(), contains('分不清'));
    });

    test('直连映射等于网卡地址：开放 / 无 NAT', () {
      final NatClassification c = classifyNat(
        observations: <StunObservation>[
          _obs('a.example', mapped: '203.0.113.5', port: 50000),
          _obs('b.example', mapped: '203.0.113.5', port: 50000),
        ],
        viaKernel: false,
        localPort: 50000,
        localAddresses: const <String>['203.0.113.5', '192.168.1.2'],
      );
      expect(c.verdict, NatVerdict.openNoNat);
    });

    test('映射完全一致：锥形类倾向且注明不区分锥形子类', () {
      final NatClassification c = classifyNat(
        observations: <StunObservation>[
          _obs('a.example', mapped: '203.0.113.5', port: 61000),
          _obs('b.example', mapped: '203.0.113.5', port: 61000),
        ],
        viaKernel: false,
        localPort: 50000,
        localAddresses: const <String>['192.168.1.2'],
      );
      expect(c.verdict, NatVerdict.coneLike);
      expect(c.basis.join(), contains('不强行区分'));
    });

    test('同 IP 不同端口：对称类倾向；走池时注明会话分配混杂', () {
      final List<StunObservation> observations = <StunObservation>[
        _obs('a.example', mapped: '203.0.113.5', port: 61000),
        _obs('b.example', mapped: '203.0.113.5', port: 62000),
      ];
      final NatClassification direct =
          classifyNat(observations: observations, viaKernel: false);
      expect(direct.verdict, NatVerdict.symmetricLike);
      final NatClassification viaPool =
          classifyNat(observations: observations, viaKernel: true);
      expect(viaPool.verdict, NatVerdict.symmetricLike);
      expect(viaPool.basis.join(), contains('新建 UDP 会话'));
    });

    test('映射 IP 也变化：对称 / 多出口倾向', () {
      final NatClassification c = classifyNat(
        observations: <StunObservation>[
          _obs('a.example', mapped: '203.0.113.5', port: 61000),
          _obs('b.example', mapped: '203.0.113.6', port: 61000),
        ],
        viaKernel: true,
      );
      expect(c.verdict, NatVerdict.symmetricLike);
      expect(c.basis.join(), contains('多出口'));
    });

    test('只有一台响应：UDP 通但类型无法判定', () {
      final NatClassification c = classifyNat(
        observations: <StunObservation>[
          _obs('a.example', mapped: '203.0.113.5', port: 61000),
          _obs('b.example', error: '超时无响应'),
          _obs('c.example', error: '超时无响应'),
        ],
        viaKernel: false,
      );
      expect(c.verdict, NatVerdict.udpOkUnknown);
    });
  });

  group('runner（假 transport）', () {
    test('选池锥形：两台成功即停，不测第三台', () async {
      final _FakeSession session =
          _FakeSession((String host, int attempt) => ('203.0.113.8', 61000));
      final StunNatRunner runner =
          StunNatRunner(transport: _FakeTransport((_) => session));
      final StunProbeResult result = await runner.run(const StunRequest(
        exit: StunExit.pool('proxy', 'Proxy'),
        proxyPort: 7890,
        perServerTimeout: Duration(milliseconds: 120),
      ));
      expect(result.verdict, NatVerdict.coneLike);
      expect(result.observations.length, 2);
      expect(result.routeNote, contains('锁定'));
      expect(session.closed, isTrue);
    });

    test('全部超时：返回 UDP 不通结果而非抛错', () async {
      final _FakeSession session =
          _FakeSession((String host, int attempt) => null);
      final StunNatRunner runner =
          StunNatRunner(transport: _FakeTransport((_) => session));
      final StunProbeResult result = await runner.run(_directRequest);
      expect(result.verdict, NatVerdict.udpBlocked);
      expect(result.udpWorks, isFalse);
      expect(result.observations.length, kDefaultStunServers.length);
      expect(result.observations.every((StunObservation o) => o.attempts >= 1),
          isTrue);
    });

    test('首包丢失重传后成功', () async {
      final _FakeSession session = _FakeSession(
        (String host, int attempt) =>
            attempt == 1 ? null : ('203.0.113.8', 61000),
      );
      final StunNatRunner runner =
          StunNatRunner(transport: _FakeTransport((_) => session));
      final StunProbeResult result = await runner.run(const StunRequest(
        exit: StunExit.direct(),
        proxyPort: 0,
        // 重传时刻 500ms：总超时要够第二档发出。
        perServerTimeout: Duration(milliseconds: 900),
      ));
      expect(result.verdict, NatVerdict.coneLike);
      expect(result.observations.first.attempts, 2);
    });

    test('出口校验：未连接选池 / 局域网占端口选池诚实拒绝，实际路线可测', () async {
      final _FakeTransport transport = _FakeTransport(
          (_) => _FakeSession((String h, int a) => ('203.0.113.8', 61000)));
      final StunNatRunner runner = StunNatRunner(transport: transport);
      await expectLater(
        runner.run(const StunRequest(
            exit: StunExit.pool('proxy', 'Proxy'), proxyPort: 0)),
        throwsA(isA<StunException>().having(
            (StunException e) => e.kind, 'kind', StunErrorKind.unavailable)),
      );
      await expectLater(
        runner.run(const StunRequest(
          exit: StunExit.pool('proxy', 'Proxy'),
          proxyPort: 7890,
          probeAvailable: false,
          probeUnavailableReason: '局域网共享占用混合端口',
        )),
        throwsA(isA<StunException>()),
      );
      final StunProbeResult ok = await runner.run(const StunRequest(
        exit: StunExit.actualRoute(),
        proxyPort: 7890,
        probeAvailable: false,
        perServerTimeout: Duration(milliseconds: 120),
      ));
      expect(ok.verdict, NatVerdict.coneLike);
      expect(ok.routeNote, contains('实际路线'));
    });

    test('通道建立失败：inconclusive，不冒充 UDP 不通', () async {
      final StunNatRunner runner = StunNatRunner(
        transport: _FakeTransport(
            (_) => throw const StunSessionException('SOCKS5 UDP 关联被拒')),
      );
      final StunProbeResult result = await runner.run(const StunRequest(
        exit: StunExit.pool('proxy', 'Proxy'),
        proxyPort: 7890,
      ));
      expect(result.verdict, NatVerdict.inconclusive);
      expect(result.fatalError, contains('关联被拒'));
    });

    test('取消：抛 cancelled', () async {
      final _FakeSession session =
          _FakeSession((String host, int attempt) => null);
      final StunNatRunner runner =
          StunNatRunner(transport: _FakeTransport((_) => session));
      final StunCancelToken token = StunCancelToken();
      final Future<StunProbeResult> future = runner.run(
        const StunRequest(
          exit: StunExit.direct(),
          proxyPort: 0,
          perServerTimeout: Duration(seconds: 5),
        ),
        cancelToken: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      token.cancel();
      await expectLater(
        future,
        throwsA(isA<StunException>()
            .having((StunException e) => e.isCancelled, 'cancelled', isTrue)),
      );
    });
  });

  /// 当前环境是否允许 UDP 发送（部分沙箱对 UDP send 直接
  /// EPERM）。不允许时全链路回环测试明确 skip 并注明，
  /// 握手 / 会话打开等不发 UDP 的部分仍照常验证；真机与
  /// 正常 CI 上全链路照跑。
  Future<bool> _udpEchoWorks() async {
    final Completer<bool> done = Completer<bool>();
    RawDatagramSocket? server;
    RawDatagramSocket? client;
    StreamSubscription<RawSocketEvent>? serverSub;
    StreamSubscription<RawSocketEvent>? clientSub;
    void finish(bool value) {
      if (!done.isCompleted) done.complete(value);
    }

    await runZonedGuarded<Future<void>>(
      () async {
        server = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
        client = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
        serverSub = server!.listen((RawSocketEvent event) {
          final Datagram? d = server!.receive();
          if (d != null) server!.send(d.data, d.address, d.port);
        }, onError: (Object _) => finish(false));
        clientSub = client!.listen((RawSocketEvent event) {
          if (client!.receive() != null) finish(true);
        }, onError: (Object _) => finish(false));
        client!.send(<int>[1], InternetAddress.loopbackIPv4, server!.port);
      },
      (Object error, StackTrace stack) => finish(false),
    );
    final bool ok = await done.future
        .timeout(const Duration(milliseconds: 800), onTimeout: () => false);
    await serverSub?.cancel();
    await clientSub?.cancel();
    server?.close();
    client?.close();
    return ok;
  }

  group('回环集成（真 socket）', () {
    late RawDatagramSocket stunServer;
    late StreamSubscription<RawSocketEvent> stunSub;

    setUp(() async {
      stunServer =
          await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      stunSub = stunServer.listen((RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = stunServer.receive()) != null) {
          final Uint8List data = datagram!.data;
          if (data.length < 20) continue;
          final Uint8List response = buildStunBindingSuccess(
            transactionId: Uint8List.sublistView(data, 8, 20),
            mappedAddress: datagram.address.address,
            mappedPort: datagram.port,
          );
          stunServer.send(response, datagram.address, datagram.port);
        }
      });
    });

    tearDown(() async {
      await stunSub.cancel();
      stunServer.close();
    });

    test('直连会话可打开：绑定端口并读到网卡地址', () async {
      final StunSession session =
          await RealStunTransport().open(_directRequest, StunCancelToken());
      expect(session.localPort, isNotNull);
      expect(session.localPort, greaterThan(0));
      await session.close();
      // 关闭后再读端口不抛错（runner 关会话后写结果要用）。
      expect(session.localPort, greaterThan(0));
    });

    test('直连真 socket 打回环 STUN：映射为本机端点，判开放', () async {
      if (!await _udpEchoWorks()) {
        markTestSkipped('当前环境禁止 UDP 发送（EPERM），全链路回环待真机/CI 验证');
        return;
      }
      final StunNatRunner runner = StunNatRunner();
      final StunProbeResult result = await runner.run(StunRequest(
        exit: const StunExit.direct(),
        proxyPort: 0,
        servers: <StunServer>[
          StunServer('127.0.0.1', stunServer.port, '回环 STUN A'),
          StunServer('127.0.0.1', stunServer.port, '回环 STUN B'),
        ],
        perServerTimeout: const Duration(seconds: 2),
      ));
      expect(result.observations.every((StunObservation o) => o.ok), isTrue);
      expect(result.primaryMappedEndpoint, startsWith('127.0.0.1:'));
      expect(result.verdict, NatVerdict.openNoNat);
    });

    test('选池经假 SOCKS5 UDP ASSOCIATE：探针认证 + 域名目的地 + 中继往返', () async {
      final bool udpWorks = await _udpEchoWorks();
      debugSetProbePassword('test-probe-pw');
      clearRunningMixedAuth();
      addTearDown(() {
        debugSetProbePassword(null);
        clearRunningMixedAuth();
      });

      // 假 SOCKS5 服务器：TCP 握手 + UDP 中继到回环 STUN。
      final RawDatagramSocket relay =
          await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      InternetAddress? clientAddress;
      int? clientPort;
      final List<String> relayDestinations = <String>[];
      final StreamSubscription<RawSocketEvent> relaySub =
          relay.listen((RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = relay.receive()) != null) {
          final Datagram d = datagram!;
          if (d.port == stunServer.port &&
              d.address.address == '127.0.0.1' &&
              clientAddress != null) {
            // STUN 响应：加 SOCKS UDP 头回给客户端。
            final List<int> header = <int>[
              0,
              0,
              0,
              0x01,
              127,
              0,
              0,
              1,
              (stunServer.port >> 8) & 0xFF,
              stunServer.port & 0xFF,
            ];
            relay.send(
              Uint8List.fromList(<int>[...header, ...d.data]),
              clientAddress!,
              clientPort!,
            );
          } else {
            // 客户端数据报：拆 SOCKS 头，记录目的地，转发 payload。
            clientAddress = d.address;
            clientPort = d.port;
            final Uint8List data = d.data;
            expect(data.sublist(0, 3), <int>[0, 0, 0]);
            final int atyp = data[3];
            int offset = 4;
            String destination;
            if (atyp == 0x03) {
              final int len = data[offset];
              destination = String.fromCharCodes(
                  data.sublist(offset + 1, offset + 1 + len));
              offset += 1 + len;
            } else {
              destination = 'atyp$atyp';
              offset += atyp == 0x01 ? 4 : 16;
            }
            final int destPort = (data[offset] << 8) | data[offset + 1];
            relayDestinations.add('$destination:$destPort');
            relay.send(Uint8List.sublistView(data, offset + 2),
                InternetAddress.loopbackIPv4, stunServer.port);
          }
        }
      });

      String? capturedUsername;
      String? capturedPassword;
      int? capturedCommand;
      final ServerSocket server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final StreamSubscription<Socket> serverSub =
          server.listen((Socket socket) {
        final List<int> buffer = <int>[];
        int stage = 0;
        socket.listen((Uint8List chunk) {
          buffer.addAll(chunk);
          if (stage == 0 && buffer.length >= 3) {
            expect(buffer.sublist(0, 3), <int>[0x05, 0x01, 0x02]);
            buffer.removeRange(0, 3);
            stage = 1;
            socket.add(const <int>[0x05, 0x02]);
          }
          if (stage == 1 && buffer.length >= 2) {
            final int userLength = buffer[1];
            if (buffer.length < 2 + userLength + 1) return;
            final int passLength = buffer[2 + userLength];
            if (buffer.length < 2 + userLength + 1 + passLength) return;
            capturedUsername =
                String.fromCharCodes(buffer.sublist(2, 2 + userLength));
            capturedPassword = String.fromCharCodes(
                buffer.sublist(3 + userLength, 3 + userLength + passLength));
            buffer.removeRange(0, 3 + userLength + passLength);
            stage = 2;
            socket.add(const <int>[0x01, 0x00]);
          }
          if (stage == 2 && buffer.length >= 10) {
            capturedCommand = buffer[1];
            buffer.removeRange(0, 10);
            stage = 3;
            socket.add(<int>[
              0x05,
              0x00,
              0x00,
              0x01,
              127,
              0,
              0,
              1,
              (relay.port >> 8) & 0xFF,
              relay.port & 0xFF,
            ]);
          }
        });
      });
      addTearDown(() async {
        await relaySub.cancel();
        relay.close();
        await serverSub.cancel();
        await server.close();
      });

      final StunNatRunner runner = StunNatRunner();
      final StunProbeResult result = await runner.run(StunRequest(
        exit: const StunExit.pool('proxy', 'Proxy'),
        proxyPort: server.port,
        servers: const <StunServer>[
          StunServer('stun-a.example', 3478, '假 STUN A'),
          StunServer('stun-b.example', 3478, '假 STUN B'),
        ],
        perServerTimeout: Duration(milliseconds: udpWorks ? 2000 : 300),
      ));

      // 握手部分不依赖 UDP 发送，任何环境都必须验证到。
      expect(capturedUsername, 'probe-proxy');
      expect(capturedPassword, 'test-probe-pw');
      expect(capturedCommand, 0x03, reason: 'UDP ASSOCIATE');
      if (!udpWorks) {
        markTestSkipped('当前环境禁止 UDP 发送（EPERM），中继往返待真机/CI 验证');
        return;
      }
      expect(relayDestinations,
          containsAll(<String>['stun-a.example:3478', 'stun-b.example:3478']));
      expect(result.observations.every((StunObservation o) => o.ok), isTrue);
      // 中继单 socket 转发，两台看到同一映射：锥形类倾向。
      expect(result.verdict, NatVerdict.coneLike);
      expect(result.primaryMappedEndpoint, '127.0.0.1:${relay.port}');
    });
  });

  testWidgets('面板：用途说明常驻 + 可展开三点，开始检测出结果，320px/2x 无溢出',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final StunNatRunner runner = StunNatRunner(
      transport: _FakeTransport(
        (_) => _FakeSession(
          (String host, int attempt) => ('203.0.113.5', 50000),
          localAddressesValue: const <String>['203.0.113.5'],
        ),
      ),
    );
    tester.view.physicalSize = const Size(320, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: StunNatPanel(
              engine: engine,
              controller: controller,
              runner: runner,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    // 常驻摘要首次进入即可见。
    expect(find.textContaining('看当前出口的 UDP 通不通'), findsOneWidget);
    expect(find.textContaining('尚未检测'), findsOneWidget);

    // 展开三点说明。
    await tester.tap(find.text('这是干什么的？'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('① 这是干什么的'), findsOneWidget);
    expect(find.textContaining('② 什么时候用它'), findsOneWidget);
    expect(find.textContaining('③ 结果怎么看'), findsOneWidget);
    expect(find.textContaining('直连就不行是本地网络的问题'), findsOneWidget);

    // 开始检测（未连接 → 本机直连）出结果与依据。
    await tester.ensureVisible(find.text('开始检测'));
    await tester.tap(find.text('开始检测'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('开放 / 无 NAT'), findsWidgets);
    expect(find.textContaining('判定依据'), findsOneWidget);
    expect(find.textContaining('203.0.113.5:50000'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('english 数据层：basis / routeNote / 校验错误全英文，判定不变', () async {
    final RegExp cjk = RegExp(r'[\u4e00-\u9fff]');
    final _FakeSession session =
        _FakeSession((String host, int attempt) => ('203.0.113.8', 61000));
    final StunNatRunner runner =
        StunNatRunner(transport: _FakeTransport((_) => session));
    final StunProbeResult result = await runner.run(const StunRequest(
      exit: StunExit.pool('proxy', 'Proxy'),
      proxyPort: 7890,
      english: true,
      perServerTimeout: Duration(milliseconds: 120),
    ));
    expect(result.verdict, NatVerdict.coneLike);
    expect(result.basis.join('\n'), contains('cone-like'));
    expect(result.basis.join('\n'), isNot(matches(cjk)));
    expect(result.routeNote, contains('pinned to the "Proxy" exit'));
    expect(result.routeNote, isNot(matches(cjk)));

    // 全部无响应 + 中文观测错误 + 备用服务器名：英文下也映射干净。
    final NatClassification blocked = classifyNat(
      observations: <StunObservation>[
        const StunObservation(
          server: StunServer('stun1.l.google.com', 19302, 'Google STUN（备用）'),
          error: '超时无响应',
        ),
      ],
      viaKernel: false,
      english: true,
    );
    expect(blocked.verdict, NatVerdict.udpBlocked);
    expect(blocked.basis.join('\n'), contains('Google STUN (backup)'));
    expect(blocked.basis.join('\n'), contains('timed out, no response'));
    expect(blocked.basis.join('\n'), isNot(matches(cjk)));

    await expectLater(
      runner.run(const StunRequest(
        exit: StunExit.pool('proxy', 'Proxy'),
        proxyPort: 0,
        english: true,
      )),
      throwsA(isA<StunException>()
          .having((StunException e) => e.message, 'message',
              contains('Not connected'))
          .having(
              (StunException e) => e.message, 'message', isNot(matches(cjk)))),
    );
  });

  testWidgets('panel in English: guide, exit, button and results fully English',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final StunNatRunner runner = StunNatRunner(
      transport: _FakeTransport(
        (_) => _FakeSession(
          (String host, int attempt) => ('203.0.113.5', 50000),
          localAddressesValue: const <String>['203.0.113.5'],
        ),
      ),
    );
    tester.view.physicalSize = const Size(390, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SkyL10n(
          language: 'en',
          child: Scaffold(
            body: SingleChildScrollView(
              child: StunNatPanel(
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

    // 常驻摘要 / 出口选择 / 按钮 / 未检测提示 / 判定声明。
    expect(find.textContaining('Checks whether UDP works'), findsOneWidget);
    expect(find.text('Exit to measure'), findsOneWidget);
    expect(find.text('Direct (this device)'), findsOneWidget);
    expect(find.textContaining('Local UDP sent directly'), findsOneWidget);
    expect(find.text('Start check'), findsOneWidget);
    expect(find.textContaining('Not tested yet'), findsOneWidget);
    expect(find.textContaining('Verdicts are tendencies'), findsOneWidget);

    // 展开用途说明三点。
    await tester.tap(find.text('What is this for?'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('1. What it does'), findsOneWidget);
    expect(find.text('2. When to use it'), findsOneWidget);
    expect(find.text('3. How to read results'), findsOneWidget);
    expect(find.textContaining('Sends UDP probes to public STUN servers'),
        findsOneWidget);
    expect(find.textContaining('direct failing points to your local network'),
        findsOneWidget);
    expect(find.text('Hide guide'), findsOneWidget);

    // 开始检测（未连接 → 本机直连）：结果 / 依据 / 路线说明全英文。
    await tester.ensureVisible(find.text('Start check'));
    await tester.tap(find.text('Start check'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Open / no NAT'), findsWidgets);
    expect(find.text('Basis'), findsOneWidget);
    expect(find.text('Mapped endpoint'), findsOneWidget);
    expect(find.textContaining('203.0.113.5:50000'), findsWidgets);
    expect(
        find.textContaining('matches a local interface address'), findsWidgets);
    expect(find.textContaining('Direct measurement via a local UDP socket'),
        findsOneWidget);
    expect(find.textContaining('Local sending port 50000'), findsOneWidget);

    // 关键中文残留不存在，且全部可见 Text 无汉字。
    for (final String zh in <String>[
      '开始检测',
      '这是干什么的',
      '判定依据',
      '直连（本机）',
      '尚未检测',
      '测哪个出口',
    ]) {
      expect(find.textContaining(zh), findsNothing, reason: '残留中文：$zh');
    }
    final String allText = tester
        .widgetList<Text>(find.byType(Text))
        .map((Text t) => t.data ?? '')
        .join('\n');
    expect(allText, isNot(matches(RegExp(r'[\u4e00-\u9fff]'))),
        reason: '英文界面仍有中文 Text：\n$allText');
    expect(tester.takeException(), isNull);
  });
}
