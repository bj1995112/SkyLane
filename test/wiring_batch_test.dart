/// 合流接线 batch: engine validate/warnings wiring, imported
/// rule-set sanitization at import lanes, compiler consumption of
/// headers / cert pin / ECH / xhttp / spiderX, notification
/// permission before first connect, loadNotices dialog, and
/// connect-time rule-set cache repair.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, {Map<String, dynamic>? options, String? uuid}) =>
    ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: uuid ?? 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: options ?? const <String, dynamic>{'tls': true},
    );

RoutingProfile _profile({List<RuleSetRef>? ruleSets}) => RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(
            id: 'pool-proxy', name: 'Proxy', nodeIds: const <String>['n1']),
        ExitPool(id: 'empty', name: 'EmptyPool'),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol',
          name: 'pol',
          flowClass: FlowClass(
            id: 'c',
            name: 'c',
            domainSuffixes: const <String>['example.com'],
            ruleSetTags: <String>[
              for (final RuleSetRef r in ruleSets ?? const <RuleSetRef>[])
                r.tag,
            ],
          ),
          poolId: 'pool-proxy',
        ),
        FlowPolicy(
          id: 'pol-empty',
          name: 'pol-empty',
          flowClass: FlowClass(
            id: 'c-empty',
            name: 'c-empty',
            domainSuffixes: const <String>['empty.example'],
          ),
          poolId: 'empty',
          sharedExit: true,
        ),
      ],
      ruleSets: ruleSets,
      finalPoolId: 'pool-proxy',
    );

Map<String, dynamic> _outbound(CompileResult result, String tag) =>
    (result.config['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((Map<String, dynamic> o) => o['tag'] == tag);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Real loopback HTTP for the rule-set repair test.
  setUpAll(() => HttpOverrides.global = null);
  const MethodChannel channel = MethodChannel('com.skylane.app/kernel');
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  var startCalls = 0;
  var notificationCalls = 0;
  setUp(() {
    startCalls = 0;
    notificationCalls = 0;
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      return switch (call.method) {
        'prepareVpn' => true,
        'requestNotificationPermission' => () {
            notificationCalls++;
            return true;
          }(),
        'start' => () {
            startCalls++;
            return true;
          }(),
        'stop' => true,
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('compiler transport / TLS consumption', () {
    test('ws/http/httpupgrade headers reach the transport', () {
      final CompileResult ws = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'transportType': 'ws',
            'wsPath': '/ws',
            'wsHost': 'cdn.example.com',
            'wsHeaders': <String, String>{'X-Token': 'abc'},
            'wsMaxEarlyData': 2048,
            'wsEarlyDataHeader': 'Sec-WebSocket-Protocol',
          }),
        ],
      );
      final Map<String, dynamic> wsTransport =
          _outbound(ws, 'n1')['transport'] as Map<String, dynamic>;
      expect(wsTransport['headers'],
          <String, dynamic>{'X-Token': 'abc', 'Host': 'cdn.example.com'});
      expect(wsTransport['max_early_data'], 2048);
      expect(wsTransport['early_data_header_name'], 'Sec-WebSocket-Protocol');

      final CompileResult http = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'transportType': 'http',
            'httpPath': '/h2',
            'httpHosts': <String>['a.example.com', 'b.example.com'],
            'httpHeaders': <String, String>{'X-Custom': 'v'},
          }),
        ],
      );
      final Map<String, dynamic> httpTransport =
          _outbound(http, 'n1')['transport'] as Map<String, dynamic>;
      expect(httpTransport['host'], <String>['a.example.com', 'b.example.com']);
      expect(httpTransport['headers'], <String, dynamic>{'X-Custom': 'v'});

      final CompileResult upgrade = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'transportType': 'httpupgrade',
            'wsPath': '/up',
            'wsHost': 'up.example.com',
            'wsHeaders': <String, String>{'X-Up': '1'},
          }),
        ],
      );
      final Map<String, dynamic> upTransport =
          _outbound(upgrade, 'n1')['transport'] as Map<String, dynamic>;
      expect(upTransport['host'], 'up.example.com');
      expect(upTransport['headers'], <String, dynamic>{'X-Up': '1'});
    });

    test('xhttp excluded, unknown transport warns, never fake a transport', () {
      // xhttp: no outbound at all (excluded from pools), warned.
      final CompileResult xhttp = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'transportType': 'xhttp',
            'xhttpPath': '/x',
            'xhttpMode': 'stream-up',
          }),
        ],
      );
      final List<dynamic> outbounds =
          xhttp.config['outbounds'] as List<dynamic>;
      expect(
        outbounds.where((dynamic o) => (o as Map)['tag'] == 'n1'),
        isEmpty,
      );
      expect(xhttp.warnings.map((CompileIssue w) => w.code),
          contains('node_xhttp_unsupported'));
      // Unknown transport: outbound kept, no fake transport, warned.
      final CompileResult kcp = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'transportType': 'kcp',
            'transportRaw': <String, dynamic>{'type': 'kcp'},
          }),
        ],
      );
      expect(_outbound(kcp, 'n1').containsKey('transport'), isFalse);
      expect(kcp.warnings.map((CompileIssue w) => w.code),
          contains('node_transport_unsupported'));
    });

    test('cert pin: hex is whole-cert, base64 is public-key, junk warns', () {
      final String hex = List<String>.filled(32, 'ab').join(':');
      final CompileResult hexResult = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: <String, dynamic>{
            'tls': true,
            'certPinSha256': hex,
          }),
        ],
      );
      final Map<String, dynamic> hexTls =
          _outbound(hexResult, 'n1')['tls'] as Map<String, dynamic>;
      expect(
        hexTls['certificate_sha256'],
        <String>[base64.encode(List<int>.filled(32, 0xab))],
      );
      expect(hexTls.containsKey('certificate_public_key_sha256'), isFalse);

      final String spki = base64.encode(List<int>.filled(32, 0xcd));
      final CompileResult spkiResult = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: <String, dynamic>{
            'tls': true,
            'certPinSha256': spki,
          }),
        ],
      );
      final Map<String, dynamic> spkiTls =
          _outbound(spkiResult, 'n1')['tls'] as Map<String, dynamic>;
      expect(spkiTls['certificate_public_key_sha256'], <String>[spki]);
      expect(spkiTls.containsKey('certificate_sha256'), isFalse);

      final CompileResult junk = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'certPinSha256': 'pin123',
          }),
        ],
      );
      final Map<String, dynamic> junkTls =
          _outbound(junk, 'n1')['tls'] as Map<String, dynamic>;
      expect(junkTls.containsKey('certificate_sha256'), isFalse);
      expect(junkTls.containsKey('certificate_public_key_sha256'), isFalse);
      expect(junk.warnings.map((CompileIssue w) => w.code),
          contains('node_cert_pin_invalid'));
    });

    test('ECH base64 config wraps into PEM; junk warns and drops', () {
      // Framed ECHConfigList: uint16 length + 0xfe0d + body.
      final List<int> body = <int>[0xfe, 0x0d, 0x00, 0x04, 1, 2, 3, 4];
      final List<int> framed = <int>[
        (body.length >> 8) & 0xff,
        body.length & 0xff,
        ...body,
      ];
      final CompileResult result = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: <String, dynamic>{
            'tls': true,
            'echEnabled': true,
            'echConfig': base64.encode(framed),
          }),
        ],
      );
      final Map<String, dynamic> tls =
          _outbound(result, 'n1')['tls'] as Map<String, dynamic>;
      final Map<String, dynamic> ech = tls['ech'] as Map<String, dynamic>;
      expect(ech['enabled'], isTrue);
      expect((ech['config'] as List).first, '-----BEGIN ECH CONFIGS-----');
      expect((ech['config'] as List).last, '-----END ECH CONFIGS-----');

      final CompileResult junk = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[
          _node('n1', options: const <String, dynamic>{
            'tls': true,
            'echConfig': 'not-a-config!!',
          }),
        ],
      );
      final Map<String, dynamic> junkTls =
          _outbound(junk, 'n1')['tls'] as Map<String, dynamic>;
      expect(junkTls.containsKey('ech'), isFalse);
      expect(junk.warnings.map((CompileIssue w) => w.code),
          contains('node_ech_config_invalid'));
    });

    test('reality spiderX warns unless default; no fake field emitted', () {
      Map<String, dynamic> realityOptions(String spiderX) => <String, dynamic>{
            'tls': true,
            'realityPublicKey': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            'realityShortId': 'abcd',
            'realitySpiderX': spiderX,
          };
      final CompileResult custom = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[_node('n1', options: realityOptions('/probe'))],
      );
      final Map<String, dynamic> reality = (_outbound(custom, 'n1')['tls']
          as Map)['reality'] as Map<String, dynamic>;
      expect(reality.containsKey('spider_x'), isFalse);
      expect(custom.warnings.map((CompileIssue w) => w.code),
          contains('node_reality_spiderx_unsupported'));

      final CompileResult plain = compileConfigWithWarnings(
        _profile(),
        <ProxyNode>[_node('n1', options: realityOptions('/'))],
      );
      expect(
        plain.warnings.map((CompileIssue w) => w.code),
        isNot(contains('node_reality_spiderx_unsupported')),
      );
    });
  });

  group('import sanitization lanes', () {
    test('sing-box import drops foreign rule-set path', () {
      final String payload = jsonEncode(<String, dynamic>{
        'outbounds': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'vless',
            'tag': 'node-a',
            'server': 'a.example.com',
            'server_port': 443,
            'uuid': 'bf000d23-0752-40b4-affe-68f7707a9661',
            'tls': <String, dynamic>{'enabled': true},
          },
          <String, dynamic>{
            'type': 'selector',
            'tag': 'Proxy',
            'outbounds': <String>['node-a'],
          },
        ],
        'route': <String, dynamic>{
          'rules': <Map<String, dynamic>>[
            <String, dynamic>{
              'rule_set': <String>['geosite-cn'],
              'outbound': 'Proxy',
            },
          ],
          'rule_set': <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'remote',
              'tag': 'geosite-cn',
              'format': 'binary',
              'url': 'https://example.com/cn.srs',
              'path': '/data/other-device/cn.srs',
            },
          ],
          'final': 'Proxy',
        },
      });
      final ParseResult parsed = parseSubscription(payload);
      final ImportOutcome outcome =
          applyImportMode(parsed, ImportMode.nodesAndPolicies);
      final RuleSetRef ref = outcome.profile.ruleSets
          .firstWhere((RuleSetRef r) => r.tag == 'geosite-cn');
      expect(ref.path, isNull);
      expect(ref.url, 'https://example.com/cn.srs');
      expect(ref.version, isNull);
    });

    test('template import and backup restore drop rule-set paths', () {
      final RoutingProfile hostile = _profile(ruleSets: const <RuleSetRef>[
        RuleSetRef(
          tag: 'geosite-cn',
          url: 'https://example.com/cn.srs',
          path: '/data/other/cn.srs',
          version: 'v9',
        ),
      ]);
      final TemplateImport parsed =
          parseTemplateExport(buildTemplateExport(hostile));
      // Export already strips; a hand-crafted bare profile must too.
      final TemplateImport bare =
          parseTemplateExport(jsonEncode(hostile.toJson()));
      expect(parsed.profile.ruleSets.single.path, isNull);
      expect(bare.profile.ruleSets.single.path, isNull);
      expect(bare.profile.ruleSets.single.version, isNull);

      final AppController app = AppController();
      addTearDown(app.dispose);
      app.replaceState(StoredState(activeProfile: hostile.clone()));
      expect(app.state.activeProfile!.ruleSets.single.path, isNull);
      expect(app.state.activeProfile!.ruleSets.single.version, isNull);
    });
  });

  group('engine wiring', () {
    test('validate error blocks connect; notification asked once', () async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile());
      engine.setNodes(<ProxyNode>[_node('n1', uuid: 'not-a-uuid')]);
      expect(await engine.connect(), isFalse);
      expect(startCalls, 0, reason: 'bad config must not touch kernel');
      expect(engine.lastError, contains('预检未通过'));
      expect(notificationCalls, 1);
      // Second attempt in the same session does not re-ask.
      expect(await engine.connect(), isFalse);
      expect(notificationCalls, 1);
    });

    test('warnings land in state and log; reload error keeps kernel', () async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(_profile());
      engine.setNodes(<ProxyNode>[_node('n1')]);
      expect(await engine.connect(), isTrue);
      expect(startCalls, 1);
      expect(
        engine.lastCompileWarnings.map((CompileIssue w) => w.code),
        contains('empty_exit_pool'),
      );
      expect(
        engine.logs.any((EngineLogEntry e) => e.message.contains('配置警告')),
        isTrue,
      );
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      expect(engine.connected, isTrue);
      // A node edit that breaks validation must not hot-reload.
      engine.setNodes(<ProxyNode>[_node('n1', uuid: 'broken')]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(startCalls, 1);
      expect(engine.connected, isTrue);
      expect(
          engine.lastReloadReceipt.state, ReloadReceiptState.preflightFailed);
    });

    test('connect repairs corrupt rule-set cache before compiling', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-wiring');
      addTearDown(() => dir.deleteTemp());
      var requests = 0;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        requests++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(<String, dynamic>{
          'version': 1,
          'rules': <Map<String, dynamic>>[
            <String, dynamic>{
              'domain_suffix': <String>['example.com'],
            },
          ],
        }));
        await request.response.close();
      });
      final FileEngineStateStore store = FileEngineStateStore(dir.path);
      final Directory rulesetDir = Directory(store.rulesetDirectory);
      await rulesetDir.create(recursive: true);
      final File corrupt = File('${rulesetDir.path}/custom-x.json');
      await corrupt.writeAsString('this is not a rule-set');
      final EngineController engine = EngineController(
        store: store,
        rulesetBudget: const Duration(seconds: 10),
        bundledAssetLoader: (_) async => throw StateError('no assets'),
      );
      addTearDown(engine.dispose);
      engine.setProfile(_profile(ruleSets: <RuleSetRef>[
        RuleSetRef(
          tag: 'custom-x',
          url: 'http://127.0.0.1:${server.port}/custom-x.json',
          path: corrupt.path,
          format: 'source',
        ),
      ]));
      engine.setNodes(<ProxyNode>[_node('n1')]);
      expect(await engine.connect(), isTrue);
      expect(requests, greaterThan(0),
          reason: 'corrupt cache must be re-downloaded');
      final RuleSetRef repaired = engine.profile.ruleSets.single;
      expect(repaired.path, isNotNull);
      expect(await File(repaired.path!).exists(), isTrue);
      expect(await File(repaired.path!).readAsString(), contains('rules'));
    });
  });

  testWidgets('loadNotices dialog shows once', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final AppController app = AppController();
    app.state.loadNotices.add('本地数据已从备份恢复（测试）');
    app.state.settings.autoCheckUpdate = false;
    final EngineController engine =
        EngineController(app: app, store: MemoryEngineStateStore());
    await tester.pumpWidget(
      MaterialApp(home: AppShell(appController: app, engine: engine)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('本地数据提示'), findsOneWidget);
    expect(find.textContaining('本地数据已从备份恢复'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('本地数据提示'), findsNothing);
    // Later controller notifications do not re-show it.
    app.notifyListeners();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('本地数据提示'), findsNothing);
    // Unmount + dispose so shell timers do not leak into invariants.
    await tester.pumpWidget(const SizedBox());
    engine.dispose();
    app.dispose();
  });
}
