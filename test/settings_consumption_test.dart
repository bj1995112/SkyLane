/// Settings consumption tests: CompileOptions actually reach the
/// sing-box config (stack/MTU/kill-switch/LAN/per-app/TLS/leak
/// guards), urltest group reports land in node latencies, and the
/// update service parses/picks/downloads releases for real.
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/update_service.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(
  String id,
  String name, {
  Map<String, dynamic> options = const <String, dynamic>{'tls': true},
}) =>
    ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: options,
    );

Map<String, dynamic> _inbound(Map<String, dynamic> config, String tag) =>
    (config['inbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((Map<String, dynamic> i) => i['tag'] == tag);

List<Map<String, dynamic>> _rules(Map<String, dynamic> config) =>
    ((config['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Real loopback HTTP for the download test (binding mocks 400).
  setUpAll(() => HttpOverrides.global = null);
  final List<ProxyNode> nodes = <ProxyNode>[_node('hk1', 'HK 01')];

  group('CompileOptions -> config', () {
    test('defaults reproduce the historical hard-coded config', () {
      final Map<String, dynamic> config =
          compileConfig(recommendedProfile(), nodes);
      final Map<String, dynamic> tun = _inbound(config, kTunInTag);
      // 1.15: tun stack field deprecated, not emitted.
      expect(tun.containsKey('stack'), isFalse);
      expect(tun['mtu'], 9000);
      expect(tun['strict_route'], isTrue);
      expect(tun['address'], contains('fdfe:dcba:9876::1/126'));
      expect(tun.containsKey('include_package'), isFalse);
      expect(_inbound(config, kMixedInTag)['listen'], '127.0.0.1');
      expect(_rules(config).first['action'], 'sniff');
      expect(
        _rules(config).any((r) => r['action'] == 'hijack-dns'),
        isTrue,
      );
    });

    test('stack/MTU/kill-switch/per-app include are compiled', () {
      final Map<String, dynamic> config = compileConfig(
        recommendedProfile(),
        nodes,
        options: const CompileOptions(
          tunStack: 'mixed',
          tunMtu: 1400,
          killSwitch: false,
          perAppMode: 'include',
          perAppPackages: <String>['com.example.a', 'com.example.a', ' '],
        ),
      );
      final Map<String, dynamic> tun = _inbound(config, kTunInTag);
      expect(tun.containsKey('stack'), isFalse);
      expect(tun['mtu'], 1400);
      expect(tun['strict_route'], isFalse);
      expect(tun['include_package'], <String>['com.example.a']);
      expect(tun.containsKey('exclude_package'), isFalse);
    });

    test('per-app exclude + invalid stack/MTU are sanitised', () {
      final Map<String, dynamic> config = compileConfig(
        recommendedProfile(),
        nodes,
        options: const CompileOptions(
          tunStack: 'bogus',
          tunMtu: 99999,
          perAppMode: 'exclude',
          perAppPackages: <String>['com.example.b'],
        ),
      );
      final Map<String, dynamic> tun = _inbound(config, kTunInTag);
      expect(tun.containsKey('stack'), isFalse);
      expect(tun['mtu'], 9000);
      expect(tun['exclude_package'], <String>['com.example.b']);
    });

    test('LAN share adds 0.0.0.0 mixed inbound with auth users', () {
      final Map<String, dynamic> config = compileConfig(
        recommendedProfile(),
        nodes,
        options: const CompileOptions(
          lanShareEnabled: true,
          lanPort: 7891,
          lanAuthEnabled: true,
          lanUsername: 'lan',
          lanPassword: 'secret',
        ),
      );
      final Map<String, dynamic> lan = _inbound(config, kLanInTag);
      expect(lan['listen'], '0.0.0.0');
      expect(lan['listen_port'], 7891);
      expect(lan['users'], <Map<String, dynamic>>[
        <String, dynamic>{'username': 'lan', 'password': 'secret'},
      ]);
      // Loopback mixed stays loopback-only on its own port.
      expect(_inbound(config, kMixedInTag)['listen'], '127.0.0.1');
    });

    test('LAN share on the mixed port widens that listener', () {
      final RoutingProfile profile = recommendedProfile();
      final Map<String, dynamic> config = compileConfig(
        profile,
        nodes,
        options: CompileOptions(
          lanShareEnabled: true,
          lanPort: profile.mixedPort,
          lanUsername: 'lan',
          lanPassword: 'secret',
        ),
      );
      expect(_inbound(config, kMixedInTag)['listen'], '0.0.0.0');
      // Widened listener carries only the LAN credentials.
      expect(_inbound(config, kMixedInTag)['users'], <Map<String, dynamic>>[
        <String, dynamic>{'username': 'lan', 'password': 'secret'},
      ]);
      expect(
        (config['inbounds'] as List)
            .any((Object? i) => (i as Map)['tag'] == kLanInTag),
        isFalse,
      );
    });

    test('leak guards: sniff/dns/ipv6/webrtc/dns-respect switches', () {
      // blockQuic off here: QUIC guard forces sniff on (its
      // protocol rule could never match otherwise).
      final Map<String, dynamic> config = compileConfig(
        recommendedProfile().copyWith(blockQuic: false),
        nodes,
        options: const CompileOptions(
          sniffEnabled: false,
          dnsLeakProtection: false,
          ipv6LeakProtection: false,
          dnsRespectRules: false,
        ),
      );
      expect(_rules(config).any((r) => r['action'] == 'sniff'), isFalse);
      expect(
        _rules(config).any((r) => r['action'] == 'hijack-dns'),
        isFalse,
      );
      expect(
        _inbound(config, kTunInTag)['address'],
        isNot(contains('fdfe:dcba:9876::1/126')),
      );
      final List<dynamic> dnsRules =
          (config['dns'] as Map)['rules'] as List<dynamic>;
      expect(
        dnsRules.any((Object? r) => (r as Map)['server'] == 'dns-direct'),
        isFalse,
      );

      final Map<String, dynamic> webrtc = compileConfig(
        recommendedProfile(),
        nodes,
        options: const CompileOptions(
          sniffEnabled: false,
          webrtcLeakProtection: true,
        ),
      );
      // STUN detection forces sniffing back on, then rejects stun.
      expect(_rules(webrtc).first['action'], 'sniff');
      expect(
        _rules(webrtc).any(
          (r) =>
              r['action'] == 'reject' &&
              (r['protocol'] as List).contains('stun'),
        ),
        isTrue,
      );
    });

    test('global TLS defaults apply, node-explicit values win', () {
      final List<ProxyNode> tlsNodes = <ProxyNode>[
        _node('a', 'A'),
        _node('b', 'B', options: const <String, dynamic>{
          'tls': true,
          'insecure': false,
          'fingerprint': 'firefox',
        }),
      ];
      final Map<String, dynamic> config = compileConfig(
        recommendedProfile(),
        tlsNodes,
        options: const CompileOptions(
          tlsSkipVerify: true,
          tlsFingerprint: 'chrome',
        ),
      );
      final List<Map<String, dynamic>> outbounds =
          (config['outbounds'] as List).cast<Map<String, dynamic>>();
      Map<String, dynamic> tlsOf(String tag) =>
          outbounds.firstWhere((o) => o['tag'] == tag)['tls']
              as Map<String, dynamic>;
      expect(tlsOf('A')['insecure'], isTrue);
      expect((tlsOf('A')['utls'] as Map)['fingerprint'], 'chrome');
      expect(tlsOf('B')['insecure'], isFalse);
      expect((tlsOf('B')['utls'] as Map)['fingerprint'], 'firefox');
    });

    test('compileTags matches the tags in the compiled config', () {
      final List<ProxyNode> dupes = <ProxyNode>[
        _node('x1', 'Same'),
        _node('x2', 'Same'),
      ];
      final RoutingProfile profile = recommendedProfile();
      final tags = compileTags(profile, dupes);
      final Map<String, dynamic> config = compileConfig(profile, dupes);
      final Set<String> outboundTags = (config['outbounds'] as List)
          .map((Object? o) => (o as Map)['tag'].toString())
          .toSet();
      expect(tags.nodeTags.values.toSet(), <String>{'Same', 'Same #2'});
      expect(outboundTags, containsAll(tags.nodeTags.values));
      expect(outboundTags, containsAll(tags.poolTags.values));
    });
  });

  group('settings persistence', () {
    test('per-app fields round-trip; old JSON defaults to off', () {
      final AppSettings settings = AppSettings(
        perAppMode: 'exclude',
        perAppPackages: <String>['com.example.a'],
      );
      final AppSettings restored = AppSettings.fromJson(settings.toJson());
      expect(restored.perAppMode, 'exclude');
      expect(restored.perAppPackages, <String>['com.example.a']);

      final AppSettings legacy = AppSettings.fromJson(<String, dynamic>{});
      expect(legacy.perAppMode, 'off');
      expect(legacy.perAppPackages, isEmpty);
    });

    test('node latency source round-trips', () {
      final NodeLatency latency = NodeLatency(latencyMs: 42, source: 'urltest');
      expect(NodeLatency.fromJson(latency.toJson()).source, 'urltest');
      expect(
        NodeLatency.fromJson(<String, dynamic>{'latencyMs': 1}).source,
        'tcp',
      );
    });
  });

  group('urltest group reports', () {
    test('groups event persists through-proxy delays by node id', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-urltest-');
      addTearDown(() => dir.deleteTemp());
      final AppController app = AppController(store: AppStore(directory: dir));
      await app.load();
      app.updateSettings((AppSettings s) {});
      final EngineController engine = EngineController(app: app);
      addTearDown(engine.dispose);
      engine.setNodes(nodes);

      engine.debugIngestKernelEvent(
        const KernelGroupsEvent(<KernelGroup>[
          KernelGroup(
            tag: 'Proxy',
            type: 'urltest',
            selected: 'HK 01',
            items: <KernelGroupItem>[
              KernelGroupItem(
                tag: 'HK 01',
                type: 'vless',
                urlTestDelayMs: 123,
                urlTestTimeSec: 1767000000,
              ),
            ],
          ),
        ]),
      );
      expect(engine.urlTestDelays['hk1'], 123);
      expect(engine.groupSelections['Proxy'], 'HK 01');
      expect(app.latencyOf('hk1')?.latencyMs, 123);
      expect(app.latencyOf('hk1')?.source, 'urltest');
    });
  });

  group('update service', () {
    test('version comparison', () {
      expect(isNewerVersion('v0.2.0', '0.1.0'), isTrue);
      expect(isNewerVersion('v0.1.0', '0.1.0'), isFalse);
      expect(isNewerVersion('v0.1.1-custom.2', '0.1.0'), isTrue);
      expect(isNewerVersion('0.0.9', '0.1.0'), isFalse);
    });

    test('release parsing picks the arm64 release APK', () {
      final UpdateInfo info = parseReleaseJson(<String, dynamic>{
        'tag_name': 'v0.2.0',
        'html_url': 'https://example.com/release',
        'assets': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'skylane-x86_64-debug.apk',
            'browser_download_url': 'https://example.com/x86.apk',
            'size': 10,
          },
          <String, dynamic>{
            'name': 'skylane-arm64-release.apk',
            'browser_download_url': 'https://example.com/arm64.apk',
            'size': 20,
          },
          <String, dynamic>{
            'name': 'notes.txt',
            'browser_download_url': 'https://example.com/notes.txt',
            'size': 1,
          },
        ],
      }, currentVersion: '0.1.0');
      expect(info.isNewer, isTrue);
      expect(info.apk?.name, 'skylane-arm64-release.apk');
      expect(info.apk?.size, 20);
    });

    test('download streams to file and verifies size and SHA-256', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final List<int> payload = List<int>.filled(4096, 7);
      server.listen((HttpRequest request) {
        request.response
          ..statusCode = 200
          ..add(payload)
          ..close();
      });
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-update-');
      addTearDown(() => dir.deleteTemp());
      double? lastFraction;
      final File file = await UpdateService().downloadApk(
        ApkAsset(
          name: 'skylane-arm64-release.apk',
          url: 'http://127.0.0.1:${server.port}/app.apk',
          size: payload.length,
          // Download is fail-closed without a checksum now.
          sha256Digest: sha256.convert(payload).toString(),
        ),
        dir,
        onProgress: (double? fraction, int received) => lastFraction = fraction,
      );
      expect(await file.length(), payload.length);
      expect(lastFraction, 1.0);
      expect(
        await File('${file.path}.part').exists(),
        isFalse,
      );
    });
  });
}
