import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/bandwidth_speedtest.dart';
import 'package:skylane/ui/pages/speedtest_page.dart';
import 'package:skylane/ui/pages/tools_page.dart';

SpeedtestResult _result({
  String exitLabel = '默认出口 · Proxy',
  double? down = 120.5,
  double? up = 40.25,
  List<String> errors = const <String>[],
  double? latency = 42,
  DateTime? at,
  SpeedtestExitKind exitKind = SpeedtestExitKind.pool,
}) {
  final DateTime started = at ?? DateTime(2026, 12, 30, 1, 0);
  return SpeedtestResult(
    startedAt: started,
    finishedAt: started.add(const Duration(seconds: 16)),
    exitLabel: exitLabel,
    exitKind: exitKind,
    poolId: exitKind == SpeedtestExitKind.pool ? 'proxy' : null,
    sourceId: 'mlab-ndt7',
    sourceLabel: 'M-Lab NDT7',
    serverLabel: 'Tokyo, JP · mlab1.example',
    downloadMbps: down,
    uploadMbps: up,
    latencyMs: latency,
    jitterMs: 1.5,
    latencyBasis: 'tcp-rtt',
    bytesDown: 100 * 1024 * 1024,
    bytesUp: 30 * 1024 * 1024,
    partialErrors: errors,
  );
}

/// flutter_test 默认把 HttpClient mock 成 400；回环集成测试要真客户端。
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

class _FakeTransport implements SpeedtestTransport {
  _FakeTransport(this.behaviour);

  final Future<SpeedtestResult> Function(
    SpeedtestRequest request,
    SpeedtestCancelToken token,
    void Function(SpeedtestProgress)? onProgress,
  ) behaviour;
  SpeedtestRequest? lastRequest;

  @override
  Future<SpeedtestResult> run(
    SpeedtestRequest request, {
    required SpeedtestCancelToken cancelToken,
    void Function(SpeedtestProgress progress)? onProgress,
  }) {
    lastRequest = request;
    return behaviour(request, cancelToken, onProgress);
  }
}

Future<void> _pumpSpeedtestPage(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  String language = SkyLanguage.zhHans,
  List<SpeedtestResult> history = const <SpeedtestResult>[],
}) async {
  final AppController controller = AppController();
  final EngineController engine = EngineController(app: controller);
  addTearDown(() {
    engine.dispose();
    controller.dispose();
  });
  final MemorySpeedtestHistoryStore store =
      MemorySpeedtestHistoryStore(history);
  final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
    transport: _FakeTransport((request, _, onProgress) async =>
        _result(exitLabel: request.exit.label)),
    historyStore: store,
  );
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SkyL10n(
      language: language,
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: SpeedtestPage(
            engine: engine,
            controller: controller,
            runner: runner,
            historyStore: store,
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  group('出口探针用户名', () {
    test('池 / 直连 / 实际路线', () {
      expect(const SpeedtestExit.pool('proxy', 'Proxy').probeUsername,
          'probe-proxy');
      expect(const SpeedtestExit.direct().probeUsername, 'probe-__direct__');
      expect(const SpeedtestExit.actualRoute().probeUsername, 'skylane-local');
    });
  });

  group('runner 校验与历史', () {
    test('选池但未连接 / 混合端口关闭：诚实报错，不跑传输层', () async {
      final _FakeTransport transport =
          _FakeTransport((_, __, ___) async => _result());
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        transport: transport,
        historyStore: MemorySpeedtestHistoryStore(),
      );
      await expectLater(
        runner.run(const SpeedtestRequest(
          exit: SpeedtestExit.pool('proxy', 'Proxy'),
          source: SpeedtestSource.mlab(),
          proxyPort: 0,
        )),
        throwsA(isA<SpeedtestException>()
            .having((e) => e.kind, 'kind', SpeedtestErrorKind.unavailable)),
      );
      expect(transport.lastRequest, isNull);
    });

    test('局域网占混合端口：选池与内核直连拒绝，实际路线可测', () async {
      final MemorySpeedtestHistoryStore store = MemorySpeedtestHistoryStore();
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        transport: _FakeTransport(
            (request, _, __) async => _result(exitLabel: request.exit.label)),
        historyStore: store,
      );
      SpeedtestRequest req(SpeedtestExit exit) => SpeedtestRequest(
            exit: exit,
            source: const SpeedtestSource.mlab(),
            proxyPort: 7890,
            probeAvailable: false,
            probeUnavailableReason: '局域网共享占用混合端口',
          );
      await expectLater(
          runner.run(req(const SpeedtestExit.pool('proxy', 'Proxy'))),
          throwsA(isA<SpeedtestException>()));
      await expectLater(runner.run(req(const SpeedtestExit.direct())),
          throwsA(isA<SpeedtestException>()));
      final SpeedtestResult ok =
          await runner.run(req(const SpeedtestExit.actualRoute()));
      expect(ok.exitLabel, '实际路线');
      expect((await store.load()).length, 1);
    });

    test('部分失败仍记录历史并标注，取消不记录', () async {
      final MemorySpeedtestHistoryStore store = MemorySpeedtestHistoryStore();
      final BandwidthSpeedtestRunner partialRunner = BandwidthSpeedtestRunner(
        transport: _FakeTransport((_, __, ___) async =>
            _result(up: null, errors: const <String>['上传：网络错误'])),
        historyStore: store,
      );
      final SpeedtestResult partial = await partialRunner.run(
        const SpeedtestRequest(
          exit: SpeedtestExit.pool('proxy', 'Proxy'),
          source: SpeedtestSource.mlab(),
          proxyPort: 7890,
        ),
      );
      expect(partial.isPartial, isTrue);
      expect(partial.uploadMbps, isNull);
      expect((await store.load()).single.partialErrors, isNotEmpty);

      final BandwidthSpeedtestRunner cancelRunner = BandwidthSpeedtestRunner(
        transport: _FakeTransport((_, token, __) async {
          token.throwIfCancelled();
          return _result();
        }),
        historyStore: store,
      );
      final SpeedtestCancelToken token = SpeedtestCancelToken()..cancel();
      await expectLater(
        cancelRunner.run(
          const SpeedtestRequest(
            exit: SpeedtestExit.direct(),
            source: SpeedtestSource.mlab(),
            proxyPort: 0,
          ),
          cancelToken: token,
        ),
        throwsA(isA<SpeedtestException>()
            .having((e) => e.isCancelled, 'cancelled', isTrue)),
      );
      expect((await store.load()).length, 1);
    });

    test('全无指标不写历史', () async {
      final MemorySpeedtestHistoryStore store = MemorySpeedtestHistoryStore();
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        transport: _FakeTransport((_, __, ___) async => _result(
            down: null,
            up: null,
            latency: null,
            errors: const <String>['下载：超时'])),
        historyStore: store,
      );
      await expectLater(
        runner.run(const SpeedtestRequest(
          exit: SpeedtestExit.direct(),
          source: SpeedtestSource.mlab(),
          proxyPort: 0,
        )),
        throwsA(isA<SpeedtestException>()),
      );
      expect(await store.load(), isEmpty);
    });
  });

  group('历史存储', () {
    test('只保留最近 10 次，新到旧', () async {
      final MemorySpeedtestHistoryStore store = MemorySpeedtestHistoryStore();
      for (int i = 0; i < 12; i++) {
        await store.add(_result(
          exitLabel: '出口$i',
          at: DateTime(2026, 12, 30, 1, i),
        ));
      }
      final List<SpeedtestResult> history = await store.load();
      expect(history.length, kSpeedtestHistoryLimit);
      expect(history.first.exitLabel, '出口11');
      expect(history.last.exitLabel, '出口2');
    });

    test('文件存储往返 + 自定义源地址 + 损坏文件不崩', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('speedtest_history_');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/history.json');
      final FileSpeedtestHistoryStore store = FileSpeedtestHistoryStore(file);
      await store.add(_result());
      await store.saveCustomSourceUrl('https://speed.example.com/backend/');

      final FileSpeedtestHistoryStore reopened =
          FileSpeedtestHistoryStore(file);
      expect((await reopened.load()).single.downloadMbps, 120.5);
      expect(await reopened.loadCustomSourceUrl(),
          'https://speed.example.com/backend/');
      // 历史文件里不该出现任何 token 字样。
      expect(await file.readAsString(), isNot(contains('access_token')));

      await file.writeAsString('{broken json');
      final FileSpeedtestHistoryStore corrupt = FileSpeedtestHistoryStore(file);
      expect(await corrupt.load(), isEmpty);
    });
  });

  group('解析与计算', () {
    test('Locate v2 解析：取 wss NDT7 URL，标签不含 token', () {
      final String body = jsonEncode(<String, Object?>{
        'results': <Object?>[
          <String, Object?>{
            'machine': 'mlab1-tok.example',
            'location': <String, Object?>{'city': 'Tokyo', 'country': 'JP'},
            'urls': <String, Object?>{
              'wss:///ndt/v7/download':
                  'wss://ndt-mlab1.example/ndt/v7/download?access_token=SECRET',
              'wss:///ndt/v7/upload':
                  'wss://ndt-mlab1.example/ndt/v7/upload?access_token=SECRET',
              'ws:///ndt/v7/download':
                  'ws://ndt-mlab1.example/ndt/v7/download?access_token=SECRET',
            },
          },
          <String, Object?>{
            'machine': 'bad.example',
            'urls': <String, Object?>{
              'wss:///ndt/v7/download': 'https://evil.example/ndt/v7/download',
              'wss:///ndt/v7/upload': 'wss://evil.example/other',
            },
          },
        ],
      });
      final List<MlabCandidate> candidates = parseMlabLocate(body);
      expect(candidates.length, 1);
      expect(candidates.single.serverLabel, contains('Tokyo'));
      expect(candidates.single.serverLabel, isNot(contains('SECRET')));
      expect(candidates.single.downloadUrl.scheme, 'wss');
    });

    test('NDT7 测量消息解析', () {
      final Ndt7Measurement? m = parseNdt7Measurement(jsonEncode(
        <String, Object?>{
          'AppInfo': <String, Object?>{
            'ElapsedTime': 5000000,
            'NumBytes': 62500000,
          },
          'TCPInfo': <String, Object?>{
            'MinRTT': 42000,
            'RTT': 45000,
            'RTTVar': 1500,
          },
        },
      ));
      expect(m?.appNumBytes, 62500000);
      expect(m?.minRttUs, 42000);
      // 真机回归：服务器上传测量只带 TCPInfo，没有 AppInfo。
      // 官方上传口径是 BytesReceived / ElapsedTime，只认
      // AppInfo 会丢掉全部回报，上传永远测不出来。
      final Ndt7Measurement? up = parseNdt7Measurement(jsonEncode(
        <String, Object?>{
          'Origin': 'server',
          'Test': 'upload',
          'TCPInfo': <String, Object?>{
            'ElapsedTime': 4000000,
            'BytesReceived': 20000000,
            'MinRTT': 2000,
            'RTT': 3000,
            'RTTVar': 4000,
          },
        },
      ));
      expect(up?.appNumBytes, isNull);
      expect(up?.reportedReceivedBytes, 20000000);
      expect(up?.reportedElapsed, const Duration(seconds: 4));
      expect(parseNdt7Measurement('not json'), isNull);
      expect(parseNdt7Measurement('{"Origin":"server"}'), isNull);
    });

    test('goodput 剔除预热段，抖动为相邻差平均', () {
      // 8s 共 100MB，前 0.5s 只到 1MB（慢启动）。
      final double? mbps = speedtestGoodputMbps(
        totalBytes: 100 * 1000 * 1000,
        elapsed: const Duration(seconds: 8),
        samples: const <SpeedtestByteSample>[
          SpeedtestByteSample(Duration(milliseconds: 500), 1000 * 1000),
        ],
      );
      expect(mbps, closeTo(99 * 8 / 7.5, 0.01));
      expect(
          speedtestGoodputMbps(
              totalBytes: 0, elapsed: const Duration(seconds: 1)),
          isNull);
      expect(speedtestJitterMs(<double>[40, 44, 41]), 3.5);
      expect(speedtestJitterMs(<double>[40]), isNull);
    });

    test('标准档 10 秒对齐 NDT7 官方，省流 3 秒', () {
      expect(SpeedtestOptions.standard.downloadDuration,
          const Duration(seconds: 10));
      expect(SpeedtestOptions.standard.uploadDuration,
          const Duration(seconds: 10));
      expect(
          SpeedtestOptions.saver.downloadDuration, const Duration(seconds: 3));
    });

    test('自定义后端地址校验与归一化', () {
      expect(parseLibreSpeedBaseUrl('speed.example.com/backend')?.toString(),
          'https://speed.example.com/backend/');
      expect(
          parseLibreSpeedBaseUrl(
                  'https://speed.example.com/backend/garbage.php')
              ?.toString(),
          'https://speed.example.com/backend/');
      expect(
          parseLibreSpeedBaseUrl('http://192.168.1.2:8080/')?.scheme, 'http');
      expect(parseLibreSpeedBaseUrl('https://user:pass@speed.example.com/'),
          isNull);
      expect(
          parseLibreSpeedBaseUrl('https://speed.example.com/?token=x'), isNull);
      expect(parseLibreSpeedBaseUrl('ftp://speed.example.com/'), isNull);
      expect(parseLibreSpeedBaseUrl(''), isNull);
    });

    test('结果 JSON 往返', () {
      final SpeedtestResult? back =
          SpeedtestResult.fromJson(_result().toJson());
      expect(back?.downloadMbps, 120.5);
      expect(back?.exitKind, SpeedtestExitKind.pool);
      expect(back?.latencyBasis, 'tcp-rtt');
      expect(SpeedtestResult.fromJson(<String, Object?>{'x': 1}), isNull);
    });
  });

  group('本地真服务器集成（回环）', () {
    setUpAll(() => HttpOverrides.global = _RealHttpOverrides());
    tearDownAll(() => HttpOverrides.global = null);
    const SpeedtestOptions quick = SpeedtestOptions(
      downloadDuration: Duration(seconds: 1),
      uploadDuration: Duration(seconds: 1),
      maxBytesPerDirection: 64 * 1024 * 1024,
    );

    test('LibreSpeed 兼容后端：延迟 + 下载 + 上传全实测', () async {
      int uploaded = 0;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        try {
          if (req.uri.path.endsWith('garbage.php')) {
            req.response.headers.contentType = ContentType.binary;
            final List<int> chunk = List<int>.filled(256 * 1024, 7);
            for (int i = 0; i < 16; i++) {
              req.response.add(chunk);
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await req.response.close();
          } else if (req.method == 'POST') {
            await for (final List<int> chunk in req) {
              uploaded += chunk.length;
            }
            req.response.statusCode = 200;
            await req.response.close();
          } else {
            req.response.statusCode = 200;
            await req.response.close();
          }
        } catch (_) {
          // 客户端到时长上限断开属正常。
        }
      });
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        historyStore: MemorySpeedtestHistoryStore(),
      );
      final SpeedtestResult r = await runner.run(SpeedtestRequest(
        exit: const SpeedtestExit.direct(),
        source: SpeedtestSource.libreSpeed(
            Uri.parse('http://127.0.0.1:${server.port}/backend/')),
        proxyPort: 0,
        options: quick,
      ));
      expect(r.downloadMbps, isNotNull);
      expect(r.downloadMbps!, greaterThan(0));
      expect(r.uploadMbps, isNotNull);
      expect(r.bytesUp, greaterThan(0));
      expect(uploaded, greaterThanOrEqualTo(r.bytesUp));
      expect(r.latencyMs, isNotNull);
      expect(r.latencyBasis, 'http-rtt');
      expect(r.jitterMs, isNotNull);
    });

    test('NDT7：Locate 分配 + WS 下载计数 + 上行只认服务器回报', () async {
      late HttpServer server;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        try {
          if (req.uri.path == '/locate') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, Object?>{
              'results': <Object?>[
                <String, Object?>{
                  'machine': 'mlab-loopback',
                  'location': <String, Object?>{
                    'city': 'Local',
                    'country': 'XX',
                  },
                  'urls': <String, Object?>{
                    'wss:///ndt/v7/download':
                        'ws://127.0.0.1:${server.port}/ndt/v7/download?access_token=t',
                    'wss:///ndt/v7/upload':
                        'ws://127.0.0.1:${server.port}/ndt/v7/upload?access_token=t',
                  },
                },
              ],
            }));
            await req.response.close();
            return;
          }
          final WebSocket ws = await WebSocketTransformer.upgrade(req,
              protocolSelector: (List<String> protocols) =>
                  protocols.contains(kNdt7Subprotocol)
                      ? kNdt7Subprotocol
                      : null);
          if (req.uri.path.endsWith('download')) {
            final Stopwatch watch = Stopwatch()..start();
            final List<int> chunk = List<int>.filled(64 * 1024, 3);
            int sent = 0;
            while (watch.elapsed < const Duration(milliseconds: 1500)) {
              ws.add(chunk);
              sent += chunk.length;
              ws.add(jsonEncode(<String, Object?>{
                'AppInfo': <String, Object?>{
                  'ElapsedTime': watch.elapsedMicroseconds,
                  'NumBytes': sent,
                },
                'TCPInfo': <String, Object?>{
                  'MinRTT': 30000,
                  'RTT': 32000,
                  'RTTVar': 2000,
                },
              }));
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await ws.close();
          } else {
            final Stopwatch watch = Stopwatch()..start();
            int received = 0;
            // 与真 M-Lab 服务器一致：上传测量只回报 TCPInfo
            // （BytesReceived / ElapsedTime），不带 AppInfo。
            final Timer ackTimer =
                Timer.periodic(const Duration(milliseconds: 100), (_) {
              try {
                ws.add(jsonEncode(<String, Object?>{
                  'Origin': 'server',
                  'Test': 'upload',
                  'TCPInfo': <String, Object?>{
                    'ElapsedTime': watch.elapsedMicroseconds,
                    'BytesReceived': received,
                    'MinRTT': 31000,
                    'RTT': 33000,
                    'RTTVar': 2500,
                  },
                }));
              } catch (_) {}
            });
            ws.listen(
                (dynamic message) {
                  if (message is List<int>) received += message.length;
                },
                onDone: () => ackTimer.cancel(),
                onError: (_) {
                  ackTimer.cancel();
                });
          }
        } catch (_) {
          // 客户端取消 / 到上限断开属正常。
        }
      });
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        transport: RealSpeedtestTransport(
          mlabLocateUrl: Uri.parse('http://127.0.0.1:${server.port}/locate'),
        ),
        historyStore: MemorySpeedtestHistoryStore(),
      );
      final SpeedtestResult r = await runner.run(const SpeedtestRequest(
        exit: SpeedtestExit.direct(),
        source: SpeedtestSource.mlab(),
        proxyPort: 0,
        options: quick,
      ));
      expect(r.downloadMbps, isNotNull);
      expect(r.bytesDown, greaterThan(0));
      expect(r.uploadMbps, isNotNull);
      expect(r.bytesUp, greaterThan(0));
      expect(r.latencyMs, closeTo(30, 0.001));
      expect(r.jitterMs, isNotNull);
      expect(r.latencyBasis, 'tcp-rtt');
      expect(r.serverLabel, contains('Local'));
      expect(jsonEncode(r.toJson()), isNot(contains('access_token')));
    });

    test('NDT7 下载到上限快照收尾：服务器不理关闭、首字节迟到也不拖不压低', () async {
      // 真机回归：服务器下载循环不读客户端关闭帧、跑满其
      // 上限才关，旧实现等到关连接才停，8s 档实际跑约
      // 10s 且把首字节前的空等算进分母，下载被压低、省流
      // 档多耗流量。这里服务器首字节迟到 700ms 后以约
      // 3.2 MiB/s 发满 4s 且不理关闭，客户端 1s 档应在
      // 约 1s（自首字节起）快照收尾。
      late HttpServer server;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        try {
          if (req.uri.path == '/locate') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, Object?>{
              'results': <Object?>[
                <String, Object?>{
                  'machine': 'mlab-loopback',
                  'urls': <String, Object?>{
                    'wss:///ndt/v7/download':
                        'ws://127.0.0.1:${server.port}/ndt/v7/download?access_token=t',
                    'wss:///ndt/v7/upload':
                        'ws://127.0.0.1:${server.port}/ndt/v7/upload?access_token=t',
                  },
                },
              ],
            }));
            await req.response.close();
            return;
          }
          final WebSocket ws = await WebSocketTransformer.upgrade(req,
              protocolSelector: (List<String> protocols) =>
                  protocols.contains(kNdt7Subprotocol)
                      ? kNdt7Subprotocol
                      : null);
          if (req.uri.path.endsWith('download')) {
            await Future<void>.delayed(const Duration(milliseconds: 700));
            final List<int> chunk = List<int>.filled(64 * 1024, 3);
            final Stopwatch watch = Stopwatch()..start();
            int sent = 0;
            while (watch.elapsed < const Duration(seconds: 4)) {
              // Pace by elapsed time with catch-up: a fixed
              // 20ms delay drifts badly under CI load and the
              // nominal 3.2 MiB/s collapses, flaking the
              // byte-count assertions below.
              final int target =
                  (watch.elapsedMicroseconds * 3.2 * 1024 * 1024 / 1e6)
                      .floor();
              try {
                while (sent < target) {
                  ws.add(chunk);
                  sent += chunk.length;
                }
              } catch (_) {
                break;
              }
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            try {
              await ws.close();
            } catch (_) {}
          } else {
            final Stopwatch watch = Stopwatch()..start();
            int received = 0;
            final Timer ackTimer =
                Timer.periodic(const Duration(milliseconds: 100), (_) {
              try {
                ws.add(jsonEncode(<String, Object?>{
                  'Origin': 'server',
                  'Test': 'upload',
                  'TCPInfo': <String, Object?>{
                    'ElapsedTime': watch.elapsedMicroseconds,
                    'BytesReceived': received,
                    'MinRTT': 31000,
                    'RTT': 33000,
                    'RTTVar': 2500,
                  },
                }));
              } catch (_) {}
            });
            ws.listen(
                (dynamic message) {
                  if (message is List<int>) received += message.length;
                },
                onDone: () => ackTimer.cancel(),
                onError: (_) {
                  ackTimer.cancel();
                });
          }
        } catch (_) {}
      });
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        transport: RealSpeedtestTransport(
          mlabLocateUrl: Uri.parse('http://127.0.0.1:${server.port}/locate'),
        ),
        historyStore: MemorySpeedtestHistoryStore(),
      );
      final Stopwatch total = Stopwatch()..start();
      final SpeedtestResult r = await runner.run(const SpeedtestRequest(
        exit: SpeedtestExit.direct(),
        source: SpeedtestSource.mlab(),
        proxyPort: 0,
        options: quick,
      ));
      total.stop();
      // 下载约 0.7+1s、上传约 1s；旧实现要等服务器发满
      // 4s 才停下载，总时长与字节数都会明显超。
      expect(total.elapsed, lessThan(const Duration(seconds: 4)));
      expect(r.bytesDown, lessThan(6 * 1024 * 1024));
      expect(r.bytesDown, greaterThan(2 * 1024 * 1024));
      // 约 3.2 MiB/s ≈ 26.8 Mbps；首字节前 700ms 空等若
      // 算进分母会压到约 16 Mbps。
      expect(r.downloadMbps, greaterThan(18));
      expect(r.uploadMbps, isNotNull);
    });

    test('NDT7 上传服务器不回报：人话错误，不暴露异常类型名', () async {
      late HttpServer server;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        try {
          if (req.uri.path == '/locate') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, Object?>{
              'results': <Object?>[
                <String, Object?>{
                  'machine': 'mlab-loopback',
                  'urls': <String, Object?>{
                    'wss:///ndt/v7/download':
                        'ws://127.0.0.1:${server.port}/ndt/v7/download?access_token=t',
                    'wss:///ndt/v7/upload':
                        'ws://127.0.0.1:${server.port}/ndt/v7/upload?access_token=t',
                  },
                },
              ],
            }));
            await req.response.close();
            return;
          }
          final WebSocket ws = await WebSocketTransformer.upgrade(req,
              protocolSelector: (List<String> protocols) =>
                  protocols.contains(kNdt7Subprotocol)
                      ? kNdt7Subprotocol
                      : null);
          if (req.uri.path.endsWith('download')) {
            ws.add(List<int>.filled(64 * 1024, 3));
            await Future<void>.delayed(const Duration(milliseconds: 300));
            await ws.close();
          } else {
            // 收数据但永远不回报测量，模拟服务器异常。
            ws.listen((dynamic _) {});
          }
        } catch (_) {}
      });
      final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
        transport: RealSpeedtestTransport(
          mlabLocateUrl: Uri.parse('http://127.0.0.1:${server.port}/locate'),
        ),
        historyStore: MemorySpeedtestHistoryStore(),
      );
      final SpeedtestResult r = await runner.run(const SpeedtestRequest(
        exit: SpeedtestExit.direct(),
        source: SpeedtestSource.mlab(),
        proxyPort: 0,
        options: SpeedtestOptions(
          downloadDuration: Duration(seconds: 1),
          uploadDuration: Duration(seconds: 2),
          stallTimeout: Duration(seconds: 1),
        ),
      ));
      expect(r.downloadMbps, isNotNull);
      expect(r.uploadMbps, isNull);
      expect(r.partialErrors.single, contains('未回报已收字节'));
      expect(r.partialErrors.single, isNot(contains('String')));
    });

    test('取消能中断进行中的下载', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        try {
          if (req.uri.path.endsWith('garbage.php')) {
            final List<int> chunk = List<int>.filled(64 * 1024, 1);
            for (int i = 0; i < 500; i++) {
              req.response.add(chunk);
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await req.response.close();
          } else {
            req.response.statusCode = 200;
            await req.response.close();
          }
        } catch (_) {}
      });
      final MemorySpeedtestHistoryStore store = MemorySpeedtestHistoryStore();
      final BandwidthSpeedtestRunner runner =
          BandwidthSpeedtestRunner(historyStore: store);
      final SpeedtestCancelToken token = SpeedtestCancelToken();
      final Future<SpeedtestResult> future = runner.run(
        SpeedtestRequest(
          exit: const SpeedtestExit.direct(),
          source: SpeedtestSource.libreSpeed(
              Uri.parse('http://127.0.0.1:${server.port}/backend/')),
          proxyPort: 0,
          options: const SpeedtestOptions(
            downloadDuration: Duration(seconds: 30),
            uploadDuration: Duration(seconds: 1),
          ),
        ),
        cancelToken: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 600));
      token.cancel();
      await expectLater(
        future.timeout(const Duration(seconds: 5)),
        throwsA(isA<SpeedtestException>()
            .having((e) => e.isCancelled, 'cancelled', isTrue)),
      );
      expect(await store.load(), isEmpty);
    });
  });

  testWidgets('测速页：明示耗流量与 M-Lab 数据去向，点开始才测并进历史', (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final MemorySpeedtestHistoryStore store = MemorySpeedtestHistoryStore();
    final BandwidthSpeedtestRunner runner = BandwidthSpeedtestRunner(
      transport: _FakeTransport((request, _, onProgress) async {
        onProgress?.call(const SpeedtestProgress(
          phase: SpeedtestPhase.download,
          downloadMbps: 88,
          bytesDown: 10 * 1024 * 1024,
          serverLabel: 'Tokyo, JP',
        ));
        return _result(
            exitLabel: request.exit.label, exitKind: request.exit.kind);
      }),
      historyStore: store,
    );
    tester.view.physicalSize = const Size(780, 4400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SpeedtestPage(
            engine: engine,
            controller: controller,
            runner: runner,
            historyStore: store,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // 未点开始不测：无结果、无历史。
    expect(find.text('尚未测速'), findsOneWidget);
    expect(find.textContaining('耗流量明示'), findsOneWidget);
    expect(find.textContaining('公开数据集'), findsOneWidget);
    expect(find.text('还没有测速记录'), findsOneWidget);
    // 未连接时只能测本机直连，池选项禁用并说明。
    expect(find.textContaining('未连接，无法按出口池测速'), findsWidgets);

    await tester.tap(find.text('开始测速'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('本次结果'), findsOneWidget);
    // 未连接选的是本机直连：延迟口径必须是本机到服务器，
    // 不能说「出口节点…不含手机到节点」（真机截图文案错）。
    expect(find.textContaining('本机到测速服务器'), findsWidgets);
    expect(find.textContaining('出口节点到测速服务器'), findsNothing);
    expect(find.textContaining('121'), findsWidgets);
    expect((await store.load()).length, 1);
    expect(find.textContaining('M-Lab NDT7'), findsWidgets);
  });

  testWidgets('工具页诊断区有带宽测速入口，信息弹窗写清用途三点', (WidgetTester tester) async {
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
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ToolsPage(engine: engine, controller: controller)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // 工具页全折叠：展开诊断与测速，测速合并入口里选带宽。
    await tester.tap(find.byKey(const ValueKey<String>('tools-group-diag')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('测速'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('测速'));
    await tester.pumpAndSettle();
    expect(find.text('带宽测速'), findsOneWidget);
    await tester.tap(find.text('带宽测速'));
    await tester.pumpAndSettle();
    // 用途三点收进右上角信息弹窗，首屏只留一行摘要。
    expect(find.textContaining('换节点对比、怀疑限速时用'), findsOneWidget);
    expect(find.textContaining('干什么：真跑数据'), findsNothing);
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('干什么：真跑数据'), findsOneWidget);
    expect(find.textContaining('什么时候用'), findsOneWidget);
    expect(find.textContaining('结果怎么看'), findsOneWidget);
  });
  testWidgets('测速页重设计：一屏内选出口→开始→结果，用途收进弹窗', (WidgetTester tester) async {
    await _pumpSpeedtestPage(tester);
    final double exitY = tester.getTopLeft(find.text('测哪个出口')).dy;
    final double startY = tester.getTopLeft(find.text('开始测速')).dy;
    final double resultY = tester.getTopLeft(find.text('尚未测速')).dy;
    expect(exitY, lessThan(startY));
    expect(startY, lessThan(resultY));
    // 结果卡下载 / 上传大数字在首屏内可见。
    expect(tester.getBottomLeft(find.text('下载')).dy, lessThan(844));
    expect(tester.getBottomLeft(find.text('上传')).dy, lessThan(844));
    expect(find.textContaining('耗流量明示'), findsOneWidget);
    expect(find.textContaining('干什么：真跑数据'), findsNothing);
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('这个工具是干什么的'), findsOneWidget);
    expect(find.textContaining('结果怎么看'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('干什么：真跑数据'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测速页 320px 大字号无溢出', (WidgetTester tester) async {
    await _pumpSpeedtestPage(
      tester,
      size: const Size(320, 844),
      textScale: 2,
      history: <SpeedtestResult>[
        _result(
          exitLabel: '默认出口 · 一个名字特别长的出口池用于折行检查',
          errors: const <String>['上传：服务器未回报已收字节，请重试'],
        ),
      ],
    );
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -1200));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('最近测速'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测速页英文界面：标题/出口/开始/用途弹窗全英文', (WidgetTester tester) async {
    await _pumpSpeedtestPage(tester, language: SkyLanguage.english);
    expect(find.text('Bandwidth test'), findsOneWidget);
    expect(find.text('Exit to measure'), findsOneWidget);
    expect(find.text('Start test'), findsOneWidget);
    expect(find.textContaining('Data use'), findsOneWidget);
    expect(find.text('开始测速'), findsNothing);
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('What this tool does'), findsOneWidget);
    expect(find.textContaining('Reading: higher Mbps'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
