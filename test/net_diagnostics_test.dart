import 'dart:io';

import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/net_diagnostics.dart';
import 'package:skylane/ui/widgets/diagnostics_panel.dart';

void main() {
  group('parse helpers', () {
    test('ipify json and plain text', () {
      expect(parseIpifyIp('{"ip":"203.0.113.7"}'), '203.0.113.7');
      expect(parseIpifyIp(' 2001:db8::1 '), '2001:db8::1');
      expect(parseIpifyIp('not an ip'), isNull);
      expect(parseIpifyIp(''), isNull);
    });

    test('edns dns egress', () {
      final parsed = parseEdnsDns(
        '{"dns":{"ip":"198.51.100.9","geo":"Tokyo, Japan"}}',
      );
      expect(parsed?.ip, '198.51.100.9');
      expect(parsed?.geo, 'Tokyo, Japan');
      expect(parseEdnsDns('{"dns":{}}'), isNull);
      expect(parseEdnsDns('garbage'), isNull);
    });
  });

  group('leakVerdicts', () {
    LeakItem byTitle(List<LeakItem> items, String title) =>
        items.firstWhere((LeakItem i) => i.title == title);

    test('connected and consistent paths are ok', () {
      final items = leakVerdicts(
        connected: true,
        directIp: '203.0.113.7',
        proxyIp: '203.0.113.7',
        directDns: '198.51.100.9',
        proxyDns: '198.51.100.9',
        directV6: '203.0.113.7',
        proxyV6: '203.0.113.7',
        webrtcProtection: true,
      );
      expect(byTitle(items, '真实 IP').verdict, LeakVerdict.ok);
      expect(byTitle(items, 'DNS 泄漏').verdict, LeakVerdict.ok);
      expect(byTitle(items, 'IPv6 泄漏').verdict, LeakVerdict.ok);
      expect(byTitle(items, 'WebRTC').verdict, LeakVerdict.ok);
    });

    test('divergent egress warns', () {
      final items = leakVerdicts(
        connected: true,
        directIp: '192.0.2.1',
        proxyIp: '203.0.113.7',
        directDns: '192.0.2.53',
        proxyDns: '198.51.100.9',
        directV6: '2001:db8::5',
        proxyV6: '203.0.113.7',
        webrtcProtection: false,
      );
      expect(byTitle(items, '真实 IP').verdict, LeakVerdict.warn);
      // Different resolver IPs without geo cannot be told apart
      // from a public resolver fleet rotating egress machines.
      expect(byTitle(items, 'DNS 泄漏').verdict, LeakVerdict.unknown);
      expect(byTitle(items, 'IPv6 泄漏').verdict, LeakVerdict.warn);
      expect(byTitle(items, 'WebRTC').verdict, LeakVerdict.warn);
    });

    test('dns egress: geo decides warn vs fleet variance', () {
      List<LeakItem> run(String directGeo, String proxyGeo) => leakVerdicts(
            connected: true,
            directIp: '203.0.113.7',
            proxyIp: '203.0.113.7',
            directDns: '192.0.2.53',
            proxyDns: '198.51.100.9',
            directDnsGeo: directGeo,
            proxyDnsGeo: proxyGeo,
            directV6: '203.0.113.7',
            proxyV6: '203.0.113.7',
            webrtcProtection: true,
          );
      // Same country, different egress IP: Google/AliDNS fleet
      // variance, not a leak verdict either way.
      final sameCountry =
          byTitle(run('Shanghai, China', 'Beijing, China'), 'DNS 泄漏');
      expect(sameCountry.verdict, LeakVerdict.unknown);
      expect(sameCountry.detail, contains('地区一致'));
      expect(sameCountry.detail, contains('192.0.2.53'));
      // Different countries: a real bypass trace.
      final diffCountry =
          byTitle(run('Shanghai, China', 'Tokyo, Japan'), 'DNS 泄漏');
      expect(diffCountry.verdict, LeakVerdict.warn);
      expect(diffCountry.detail, contains('Tokyo, Japan'));
    });

    test('mixed port unavailable never reads as a match', () {
      final items = leakVerdicts(
        connected: true,
        mixedAvailable: false,
        directIp: '203.0.113.7',
        proxyIp: null,
        directDns: '198.51.100.9',
        proxyDns: null,
        directV6: '203.0.113.7',
        proxyV6: null,
        webrtcProtection: true,
      );
      for (final String title in <String>['真实 IP', 'DNS 泄漏', 'IPv6 泄漏']) {
        expect(byTitle(items, title).verdict, LeakVerdict.unknown,
            reason: title);
        expect(byTitle(items, title).detail, contains('混合端口'));
      }
    });

    test('ipv6 one failed path is unknown, not ok', () {
      final items = leakVerdicts(
        connected: true,
        directIp: '203.0.113.7',
        proxyIp: '203.0.113.7',
        directDns: '198.51.100.9',
        proxyDns: '198.51.100.9',
        directV6: null,
        proxyV6: '203.0.113.7',
        webrtcProtection: true,
      );
      expect(byTitle(items, 'IPv6 泄漏').verdict, LeakVerdict.unknown);
    });

    test('edns probe urls are fresh random subdomains', () {
      final RegExp shape =
          RegExp(r'^https://[a-z0-9]{32}\.edns\.ip-api\.com/json$');
      final String a = ednsProbeUrl();
      final String b = ednsProbeUrl();
      expect(a, matches(shape));
      expect(b, matches(shape));
      expect(a, isNot(b));
      // The getter mints a new host per read, so the two paths
      // can never share one cached resolution.
      expect(kEdnsUrl, matches(shape));
      expect(kEdnsUrl, isNot(kEdnsUrl));
      expect(ednsGeoCountry('Frankfurt, Germany'), 'Germany');
      expect(ednsGeoCountry(''), isNull);
      expect(ednsGeoCountry(null), isNull);
    });

    test('disconnected is a baseline, never a leak claim', () {
      final items = leakVerdicts(
        connected: false,
        directIp: '192.0.2.1',
        proxyIp: null,
        directDns: '192.0.2.53',
        proxyDns: null,
        directV6: '2001:db8::5',
        proxyV6: null,
        webrtcProtection: false,
      );
      expect(byTitle(items, '真实 IP').verdict, LeakVerdict.unknown);
      expect(byTitle(items, '真实 IP').detail, contains('基线'));
      expect(byTitle(items, 'DNS 泄漏').verdict, LeakVerdict.unknown);
      expect(byTitle(items, 'IPv6 泄漏').verdict, LeakVerdict.unknown);
    });

    test('failed fetches are unknown, not ok', () {
      final items = leakVerdicts(
        connected: true,
        directIp: null,
        proxyIp: null,
        directDns: null,
        proxyDns: null,
        directV6: null,
        proxyV6: null,
        webrtcProtection: true,
      );
      expect(byTitle(items, '真实 IP').verdict, LeakVerdict.unknown);
      expect(byTitle(items, 'DNS 泄漏').verdict, LeakVerdict.unknown);
      expect(byTitle(items, 'IPv6 泄漏').verdict, LeakVerdict.unknown);
    });
  });

  group('timed probes (injected)', () {
    test('lookup returns addresses and timing', () async {
      final result = await lookupTimed(
        'example.com',
        lookup: (String host) async =>
            <InternetAddress>[InternetAddress('203.0.113.7')],
      );
      expect(result.ok, isTrue);
      expect(result.firstV4, '203.0.113.7');
      expect(result.ms, isNotNull);
    });

    test('lookup failure is an honest error', () async {
      final result = await lookupTimed(
        'nope.invalid',
        lookup: (String host) async =>
            throw const SocketException('Failed host lookup'),
      );
      expect(result.ok, isFalse);
      expect(result.error, isNotNull);
    });

    test('handshake timeout normalised', () async {
      final result = await tcpHandshakeTimed(
        '203.0.113.7',
        443,
        connector: (String host, int port, {Duration? timeout}) async =>
            throw const SocketException('Connection timed out'),
      );
      expect(result.ok, isFalse);
      expect(result.error, '连接超时');
    });
  });

  group('unlockStatusLabel', () {
    test('status mapping stays honest', () {
      expect(
        unlockStatusLabel(const FetchResult(statusCode: 200)),
        contains('可达'),
      );
      // Refusals are plain 不可达 + code: the probe cannot judge
      // region unlocking, so the label must not imply it.
      for (final int code in <int>[403, 451, 500]) {
        final String label = unlockStatusLabel(FetchResult(statusCode: code));
        expect(label, '不可达 · HTTP $code');
        expect(label, isNot(contains('地区')));
        expect(label, isNot(contains('解锁')));
      }
      expect(
        unlockStatusLabel(const FetchResult(error: '请求超时')),
        contains('不可达'),
      );
    });
  });

  testWidgets('diagnostics panel: three tabs switch panels', (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              DiagnosticsPanel(
                engine: engine,
                controller: controller,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Trace is the default panel, mirroring the borrowed form.
    expect(find.text('链路追踪'), findsWidgets);
    // Panel header no longer repeats the tab label.
    expect(find.text('TRACE'), findsNothing);
    expect(find.text('追踪'), findsOneWidget);

    await tester.tap(find.text('泄漏检测').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('尚未检测'), findsOneWidget);
    // Two-path diagram is shown before the first run, with the
    // proxy path honestly marked unmeasured while disconnected.
    expect(find.text('本机两条路径实测'), findsOneWidget);
    expect(find.text('不经混合端口'), findsOneWidget);
    expect(find.text('经本地混合端口'), findsOneWidget);
    // Info rows, not chips: label and value are separate texts
    // (one row per path), so long measured values can wrap.
    expect(find.text('DNS 解析器'), findsNWidgets(2));
    expect(find.text('出口 IP'), findsNWidgets(2));
    expect(find.text('IPv6 出口'), findsNWidgets(2));
    expect(find.text('未测'), findsNWidgets(6));
    expect(find.text('未连接，未测'), findsOneWidget);

    await tester.tap(find.text('解锁检测').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('可达不等于内容解锁'), findsOneWidget);

    // 网络诊断 is no longer a preview-only tab; its entry is
    // the tools-page row straight to the full page.
    expect(find.text('网络诊断'), findsNothing);
    expect(find.text('打开网络诊断'), findsNothing);
  });

  testWidgets('leak diagram info rows do not ellipsise at narrow width',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    // 320dp logical width at 1.3x text: the old capped-width
    // chips ellipsised long values here.
    tester.view.physicalSize = const Size(640, 3200);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: ListView(
              children: <Widget>[
                DiagnosticsPanel(
                  engine: engine,
                  controller: controller,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('泄漏检测').first);
    // Let the AnimatedSwitcher finish so the outgoing trace
    // panel (whose field hint ellipsises by design) is gone.
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('本机两条路径实测'), findsOneWidget);
    expect(find.text('DNS 解析器'), findsNWidgets(2));
    // No text in the leak panel truncates with an ellipsis.
    final Iterable<Text> texts = tester.widgetList<Text>(find.byType(Text));
    expect(
      texts.where((Text t) => t.overflow == TextOverflow.ellipsis),
      isEmpty,
    );
  });

  group('latency stats', () {
    test('avg/min/max/jitter/loss', () {
      final LatencyStats stats =
          computeLatencyStats(<int?>[100, 120, null, 90]);
      expect(stats.avgMs, 103);
      expect(stats.minMs, 90);
      expect(stats.maxMs, 120);
      expect(stats.jitterMs, 20);
      expect(stats.lossPercent, 25);
      expect(stats.label, contains('丢包 25%'));
    });

    test('all failures and empty stay honest', () {
      expect(computeLatencyStats(<int?>[null, null]).avgMs, isNull);
      expect(computeLatencyStats(const <int?>[]).label, '未测');
    });

    test('probeLatency counts failures via injected connector', () async {
      int calls = 0;
      final LatencyStats stats = await probeLatency(
        'example.com',
        443,
        count: 3,
        connector: (String host, int port, {Duration? timeout}) async {
          calls++;
          if (calls == 2) throw const SocketException('Connection refused');
          // Real loopback socket as a stand-in connected socket.
          final ServerSocket server =
              await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
          final Socket socket =
              await Socket.connect(InternetAddress.loopbackIPv4, server.port);
          await server.close();
          return socket;
        },
      );
      expect(stats.samples, 3);
      expect(stats.failures, 1);
    });
  });

  group('buildDiagnosis', () {
    test('problems get定位 and fix entries', () {
      final List<DiagCheck> checks = buildDiagnosis(
        const DiagnoseInput(
          connected: false,
          kernelAvailable: true,
          nodeCount: 0,
          mixedListening: false,
          mixedPort: 7890,
          domain: 'chat.openai.com',
          lookup: TimedLookup(error: '解析超时'),
          latency: LatencyStats(samples: 5, failures: 5),
          ruleOutbound: 'direct',
          ruleCertain: false,
          importantErrors: 2,
          interfaceCount: 3,
        ),
      );
      DiagCheck byId(String id) =>
          checks.firstWhere((DiagCheck c) => c.id == id);
      expect(byId('kernel').fix, DiagFix.connect);
      expect(byId('nodes').status, DiagStatus.fail);
      expect(byId('nodes').fix, DiagFix.importNodes);
      expect(byId('dns').status, DiagStatus.fail);
      expect(byId('rule').status, DiagStatus.warn);
      expect(byId('latency').status, DiagStatus.fail);
      expect(byId('errors').fix, DiagFix.openLogs);
      expect(byId('interfaces').status, DiagStatus.ok);
      final String report = diagnosisReport(checks, header: '报告');
      expect(report, contains('[异常] 可用节点'));
    });

    test('healthy connected diagnosis is ok', () {
      final List<DiagCheck> checks = buildDiagnosis(
        DiagnoseInput(
          connected: true,
          kernelAvailable: true,
          nodeCount: 10,
          mixedListening: true,
          mixedPort: 7890,
          activeConnections: 4,
          domain: 'www.bilibili.com',
          lookup: const TimedLookup(
            addresses: <String>['203.0.113.7'],
            ms: 30,
          ),
          latency: computeLatencyStats(<int?>[40, 45, 42]),
          ruleOutbound: 'direct',
          ruleCertain: true,
          directIp: '203.0.113.9',
          proxyIp: '203.0.113.9',
          leakItems: leakVerdicts(
            connected: true,
            directIp: '203.0.113.9',
            proxyIp: '203.0.113.9',
            directDns: '198.51.100.9',
            proxyDns: '198.51.100.9',
            directV6: '203.0.113.9',
            proxyV6: '203.0.113.9',
            webrtcProtection: true,
          ),
          interfaceCount: 2,
        ),
      );
      expect(
        checks.where((DiagCheck c) => c.status == DiagStatus.fail),
        isEmpty,
      );
      expect(
        checks.firstWhere((DiagCheck c) => c.id == 'exit').status,
        DiagStatus.ok,
      );
    });

    test('leak summary ignores webrtc setting and unknowns', () {
      final List<DiagCheck> checks = buildDiagnosis(
        DiagnoseInput(
          connected: true,
          kernelAvailable: true,
          nodeCount: 10,
          mixedListening: false,
          mixedPort: 0,
          domain: 'www.example.com',
          directIp: '203.0.113.9',
          leakItems: leakVerdicts(
            connected: true,
            mixedAvailable: false,
            directIp: '203.0.113.9',
            directDns: '198.51.100.9',
            directV6: '203.0.113.9',
            webrtcProtection: true,
          ),
        ),
      );
      final DiagCheck leak = checks.firstWhere((DiagCheck c) => c.id == 'leak');
      expect(leak.status, DiagStatus.unknown);
      expect(leak.detail, contains('无法判定'));
    });
  });

  group('unlock target selection', () {
    test('only enabled built-ins and customs run, deduped by url', () {
      final List<UnlockTarget> enabled = enabledUnlockTargets(
        disabledNames: const <String>['Netflix', 'Spotify'],
        custom: const <CustomUnlockTarget>[
          CustomUnlockTarget(name: '我的站', url: 'example.com'),
          CustomUnlockTarget(name: '关掉的', url: 'example.org', enabled: false),
          CustomUnlockTarget(name: '重复', url: 'https://www.youtube.com/'),
          CustomUnlockTarget(name: '坏地址', url: 'not a url'),
        ],
      );
      expect(
        enabled.map((UnlockTarget t) => t.name),
        <String>['YouTube', 'Disney+', 'ChatGPT', '我的站'],
      );
      expect(enabled.last.url, 'https://example.com');
    });

    test('probe domain presets cover domestic/foreign, customs persist', () {
      expect(kProbeDomainPresets['国内'], contains('www.bilibili.com'));
      expect(kProbeDomainPresets['国外'], contains('chat.openai.com'));
      final int total = kProbeDomainPresets.values
          .fold(0, (int a, List<String> g) => a + g.length);
      expect(total, greaterThanOrEqualTo(14));
      expect(normalizeProbeDomain('https://Example.com/path'), 'example.com');
      expect(normalizeProbeDomain('localhost'), isNull);
      final AppSettings settings =
          AppSettings(customProbeDomains: <String>['example.org']);
      expect(AppSettings.fromJson(settings.toJson()).customProbeDomains,
          <String>['example.org']);
      expect(AppSettings.fromJson(<String, dynamic>{}).customProbeDomains,
          isEmpty);
    });

    test('normalizeUnlockUrl validation', () {
      expect(
          normalizeUnlockUrl('example.com/path'), 'https://example.com/path');
      expect(normalizeUnlockUrl('http://example.com'), 'http://example.com');
      expect(normalizeUnlockUrl('localhost'), isNull);
      expect(normalizeUnlockUrl('ftp://example.com'), isNull);
      expect(normalizeUnlockUrl(''), isNull);
    });

    test('expanded catalogue is opt-in, grouped, defaults unchanged', () {
      expect(kUnlockTargets.length, greaterThanOrEqualTo(17));
      for (final String name in <String>[
        'HBO Max',
        'Prime Video',
        'Hulu',
        'Gemini',
        'Claude',
        'TikTok',
        'Instagram',
        'X',
        'Telegram',
        'Google',
      ]) {
        expect(kUnlockTargets.map((UnlockTarget t) => t.name), contains(name));
      }
      // No opt-ins: only the original five run.
      final List<UnlockTarget> defaults = enabledUnlockTargets(
        disabledNames: const <String>[],
        custom: const <CustomUnlockTarget>[],
      );
      expect(defaults.map((UnlockTarget t) => t.name),
          <String>['Netflix', 'YouTube', 'Disney+', 'Spotify', 'ChatGPT']);
      // Opted-in extras join; categories cover every built-in.
      final List<UnlockTarget> withExtras = enabledUnlockTargets(
        disabledNames: const <String>[],
        extraEnabledNames: const <String>['TikTok', 'Claude'],
        custom: const <CustomUnlockTarget>[],
      );
      expect(withExtras.map((UnlockTarget t) => t.name),
          containsAll(<String>['TikTok', 'Claude']));
      expect(kUnlockTargets.every((UnlockTarget t) => t.category.isNotEmpty),
          isTrue);
    });

    test('single registry derives both lists, overlap declared once', () {
      // Derived reachability list: same 18 sites, order, defaults.
      expect(kUnlockTargets.length, 18);
      expect(
        kUnlockTargets.map((UnlockTarget t) => t.name),
        <String>[
          'Netflix',
          'YouTube',
          'Disney+',
          'Spotify',
          'HBO Max',
          'Prime Video',
          'Hulu',
          'ChatGPT',
          'Gemini',
          'Claude',
          'TikTok',
          'Instagram',
          'X',
          'Telegram',
          'Discord',
          'Reddit',
          'Google',
          'GitHub',
        ],
      );
      expect(kUnlockCategories, <String>['流媒体', 'AI', '社交', '通用']);
      // Derived presets: same groups, domains and chip order.
      expect(kProbeDomainPresets.keys, <String>['国内', '国外']);
      expect(kProbeDomainPresets['国内'], <String>[
        'www.bilibili.com',
        'www.baidu.com',
        'www.taobao.com',
        'www.qq.com',
        'www.zhihu.com',
        'music.163.com',
      ]);
      expect(kProbeDomainPresets['国外'], <String>[
        'www.google.com',
        'www.youtube.com',
        'chat.openai.com',
        'github.com',
        'www.wikipedia.org',
        'x.com',
        'www.netflix.com',
        'web.telegram.org',
        'www.example.com',
      ]);
      // No site or probe domain is declared twice.
      expect(kSiteRegistry.map((SiteEntry e) => e.name).toSet().length,
          kSiteRegistry.length);
      final List<String> probeDomains = <String>[
        for (final SiteEntry e in kSiteRegistry)
          if (e.probeDomain != null) e.probeDomain!,
      ];
      expect(probeDomains.toSet().length, probeDomains.length);
      // Overlapping sites resolve to the one entry from either
      // side, including ChatGPT whose hosts differ.
      expect(siteEntryForDomain('chat.openai.com')?.name, 'ChatGPT');
      expect(siteEntryForDomain('chatgpt.com')?.name, 'ChatGPT');
      expect(siteEntryForDomain('www.netflix.com')?.name, 'Netflix');
      expect(siteEntryForDomain('github.com')?.unlockCategory, '通用');
      expect(siteEntryForDomain('unknown.example.org'), isNull);
      expect(isPresetProbeDomain('x.com'), isTrue);
      expect(isPresetProbeDomain('www.disneyplus.com'), isFalse);
    });

    test('custom sites merge across both lists without duplicates', () {
      const List<CustomUnlockTarget> customs = <CustomUnlockTarget>[
        CustomUnlockTarget(name: '我的站', url: 'https://example.org'),
        CustomUnlockTarget(name: '重复预设', url: 'https://www.google.com/'),
      ];
      // Unlock customs surface as candidates; presets never repeat.
      expect(
        mergedCustomProbeDomains(
          customProbeDomains: const <String>[
            'example.org',
            'www.google.com',
            'other.example.net',
          ],
          customUnlockTargets: customs,
        ),
        <String>['example.org', 'other.example.net'],
      );
      // Candidate domains surface as disabled unlock entries;
      // represented / preset / built-in domains are not repeated.
      final List<CustomUnlockTarget> merged = mergedCustomUnlockTargets(
        customUnlockTargets: customs,
        customProbeDomains: const <String>[
          'example.org',
          'www.google.com',
          'www.disneyplus.com',
          'other.example.net',
        ],
      );
      expect(merged.map((CustomUnlockTarget t) => t.name),
          <String>['我的站', '重复预设', 'other.example.net']);
      expect(merged.last.enabled, isFalse);
      // ...so a saved candidate never silently joins a run.
      final List<UnlockTarget> enabled = enabledUnlockTargets(
        disabledNames: const <String>[],
        custom: merged,
      );
      expect(enabled.map((UnlockTarget t) => t.name),
          isNot(contains('other.example.net')));
    });

    test('settings persist unlock switches and customs, old json loads', () {
      final AppSettings settings = AppSettings(
        disabledUnlockTargets: <String>['Netflix'],
        extraEnabledUnlockTargets: <String>['TikTok'],
        customUnlockTargets: <CustomUnlockTarget>[
          const CustomUnlockTarget(name: '我的站', url: 'https://example.com'),
        ],
      );
      final AppSettings restored = AppSettings.fromJson(settings.toJson());
      expect(restored.disabledUnlockTargets, <String>['Netflix']);
      expect(restored.extraEnabledUnlockTargets, <String>['TikTok']);
      expect(restored.customUnlockTargets.single.name, '我的站');
      final AppSettings legacy = AppSettings.fromJson(<String, dynamic>{});
      expect(legacy.disabledUnlockTargets, isEmpty);
      expect(legacy.extraEnabledUnlockTargets, isEmpty);
      expect(legacy.customUnlockTargets, isEmpty);
    });
  });

  testWidgets('unlock panel: switches persist and custom targets add/delete',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    tester.view.physicalSize = const Size(780, 3200);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              DiagnosticsPanel(
                engine: engine,
                controller: controller,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('解锁检测').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Netflix'), findsOneWidget);
    expect(find.textContaining('已开启 5 项'), findsOneWidget);
    // Compact + folded: enabled items listed, the rest hidden
    // behind their category headers (counts still visible).
    expect(find.text('HBO Max'), findsNothing);
    expect(find.text('TikTok'), findsNothing);
    expect(find.text('Google'), findsNothing);
    expect(find.text('已开启 0/6'), findsOneWidget); // 社交
    expect(find.text('已开启 4/7'), findsOneWidget); // 流媒体
    expect(find.byType(Switch), findsNWidgets(5));

    // Expanding 流媒体 reveals its folded items; opting one in
    // persists via extraEnabledUnlockTargets.
    await tester.tap(find.text('展开未开启 3 项').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('HBO Max'), findsOneWidget);
    await tester.tap(find.byType(Switch).at(4)); // HBO Max
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.extraEnabledUnlockTargets, contains('HBO Max'));
    expect(find.textContaining('已开启 6 项'), findsOneWidget);
    await tester.tap(find.byType(Switch).at(4));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('已开启 5 项'), findsOneWidget);

    // Switch Netflix off: persisted as disabled, count drops.
    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.disabledUnlockTargets, contains('Netflix'));
    expect(find.textContaining('已开启 4 项'), findsOneWidget);

    // Add a custom target.
    await tester.enterText(
      find.widgetWithText(TextField, '名称'),
      '我的站',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '网址，如 example.com'),
      'example.com',
    );
    await tester.tap(find.text('添加'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.customUnlockTargets.single.name, '我的站');
    expect(find.textContaining('已开启 5 项'), findsOneWidget);
    // One custom site everywhere: also a probe candidate.
    expect(controller.settings.customProbeDomains, contains('example.com'));

    // Delete it again: both lists drop it, nothing resurfaces.
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.customUnlockTargets, isEmpty);
    expect(
        controller.settings.customProbeDomains, isNot(contains('example.com')));
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
    controller.dispose();
  });

  testWidgets('candidate saved in trace appears in unlock list, disabled',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    tester.view.physicalSize = const Size(780, 3200);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              DiagnosticsPanel(
                engine: engine,
                controller: controller,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Candidates live in the field dropdown, not铺满 chips:
    // nothing listed until the dropdown button is tapped.
    expect(find.text('www.bilibili.com'), findsNothing);
    await tester.tap(find.byTooltip('候选网址'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('国内'), findsOneWidget);
    expect(find.text('www.bilibili.com'), findsOneWidget);
    // Default trace input openai.com is not a preset/custom yet.
    await tester.ensureVisible(find.textContaining('存为候选'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('存为候选'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.customProbeDomains, contains('openai.com'));
    expect(controller.settings.customUnlockTargets.single.name, 'openai.com');
    expect(controller.settings.customUnlockTargets.single.enabled, isFalse);

    await tester.tap(find.text('解锁检测').first);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    // Present under 自定义 but folded (not enabled) and not in
    // the run count; expanding and opting in joins the run.
    expect(find.text('自定义'), findsWidgets);
    expect(find.textContaining('已开启 5 项'), findsOneWidget);
    expect(find.text('openai.com'), findsNothing);
    await tester.tap(find.text('展开未开启 1 项'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('openai.com'), findsOneWidget);

    // Adding the same site by name upgrades the placeholder
    // instead of reporting a duplicate.
    await tester.enterText(find.widgetWithText(TextField, '名称'), 'OpenAI');
    await tester.enterText(
      find.widgetWithText(TextField, '网址，如 example.com'),
      'openai.com',
    );
    await tester.tap(find.text('添加'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.customUnlockTargets.single.name, 'OpenAI');
    expect(controller.settings.customUnlockTargets.single.enabled, isTrue);
    expect(find.textContaining('已开启 6 项'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
    controller.dispose();
  });
}
