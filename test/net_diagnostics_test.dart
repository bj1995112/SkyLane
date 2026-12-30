import 'dart:io';

import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/net_diagnostics.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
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

  group('fetchPublicIp multi-source', () {
    test('ipify unreachable direct falls back to GeoJS', () async {
      final List<String> seen = <String>[];
      final PublicIpProbe probe = await fetchPublicIp(
        fetcher: (String url,
            {int proxyPort = 0,
            Duration timeout = const Duration(seconds: 10)}) async {
          seen.add(url);
          if (url == kPublicIpUrl) {
            return const FetchResult(error: '请求超时');
          }
          return const FetchResult(
              statusCode: 200, body: '{"ip":"192.0.2.55"}');
        },
      );
      expect(probe.ip, '192.0.2.55');
      expect(probe.source, 'ipv4.geojs.io');
      expect(seen, <String>[kPublicIpUrl, kPublicIpGeoJsUrl]);
    });

    test('cloudflare trace is last IPv4 fallback, errors kept', () async {
      final PublicIpProbe probe = await fetchPublicIp(
        fetcher: (String url,
            {int proxyPort = 0,
            Duration timeout = const Duration(seconds: 10)}) async {
          if (url == kPublicIpCloudflareTraceUrl) {
            return const FetchResult(
                statusCode: 200, body: 'fl=1\nip=192.0.2.56\nloc=CN\n');
          }
          return const FetchResult(statusCode: 503, body: 'busy');
        },
      );
      expect(probe.ip, '192.0.2.56');
      expect(probe.source, 'cloudflare.com');

      final PublicIpProbe failed = await fetchPublicIp(
        fetcher: (String url,
                {int proxyPort = 0,
                Duration timeout = const Duration(seconds: 10)}) async =>
            const FetchResult(error: '请求超时'),
      );
      expect(failed.ip, isNull);
      expect(failed.error, contains('api.ipify.org'));
      expect(failed.error, contains('ipv4.geojs.io'));
      expect(failed.error, contains('cloudflare.com'));
    });

    test('IPv6 probe rejects IPv4 answers and falls back', () async {
      final List<String> seen = <String>[];
      final PublicIpProbe probe = await fetchPublicIp(
        ipv6: true,
        fetcher: (String url,
            {int proxyPort = 0,
            Duration timeout = const Duration(seconds: 10)}) async {
          seen.add(url);
          if (url == kPublicIp6Url) {
            return const FetchResult(
                statusCode: 200, body: '{"ip":"192.0.2.1"}');
          }
          // Plain-text echo body (icanhazip / ipw / ident.me).
          return const FetchResult(statusCode: 200, body: '2001:db8::7\n');
        },
      );
      expect(probe.ip, '2001:db8::7');
      expect(probe.source, 'ipv6.icanhazip.com');
      expect(seen, <String>[kPublicIp6Url, kPublicIp6IcanhazipUrl]);
      // Five AAAA-only sources, in probe order.
      expect(kPublicIp6Urls, <String>[
        kPublicIp6Url,
        kPublicIp6IcanhazipUrl,
        kPublicIp6IpwUrl,
        kPublicIp6GeoJsUrl,
        kPublicIp6IdentMeUrl,
      ]);
    });

    test('IPv6 api6+icanhazip timeout still lands via 6.ipw.cn', () async {
      // The screenshot case: the old two foreign sources both
      // timed out on the direct baseline. The domestic echo
      // now answers before geojs is even tried.
      final List<String> seen = <String>[];
      final PublicIpProbe probe = await fetchPublicIp(
        ipv6: true,
        fetcher: (String url,
            {int proxyPort = 0,
            Duration timeout = const Duration(seconds: 10)}) async {
          seen.add(url);
          if (url == kPublicIp6IpwUrl) {
            return const FetchResult(statusCode: 200, body: '2001:db8::8');
          }
          return const FetchResult(error: '请求超时');
        },
      );
      expect(probe.ip, '2001:db8::8');
      expect(probe.source, '6.ipw.cn');
      expect(seen, <String>[
        kPublicIp6Url,
        kPublicIp6IcanhazipUrl,
        kPublicIp6IpwUrl,
      ]);
    });

    test('IPv6 timed-out source retries once with longer timeout', () async {
      final List<(String, Duration)> calls = <(String, Duration)>[];
      int api6Calls = 0;
      final PublicIpProbe probe = await fetchPublicIp(
        ipv6: true,
        fetcher: (String url,
            {int proxyPort = 0,
            Duration timeout = const Duration(seconds: 10)}) async {
          calls.add((url, timeout));
          if (url == kPublicIp6Url) {
            api6Calls++;
            return api6Calls == 1
                ? const FetchResult(error: '请求超时')
                : const FetchResult(
                    statusCode: 200, body: '{"ip":"2001:db8::9"}');
          }
          // Fast failures are not retried.
          return const FetchResult(statusCode: 503, body: 'busy');
        },
      );
      expect(probe.ip, '2001:db8::9');
      expect(probe.source, 'api6.ipify.org');
      expect(calls.length, 6);
      expect(calls.first.$2, const Duration(seconds: 6));
      expect(calls.last.$1, kPublicIp6Url);
      expect(calls.last.$2, kPublicIp6RetryTimeout);
      expect(kPublicIp6RetryTimeout, greaterThan(const Duration(seconds: 6)));
    });

    test('IPv6 all sources fail: every source reason is named', () async {
      final List<String> seen = <String>[];
      final PublicIpProbe probe = await fetchPublicIp(
        ipv6: true,
        fetcher: (String url,
            {int proxyPort = 0,
            Duration timeout = const Duration(seconds: 10)}) async {
          seen.add(url);
          return const FetchResult(error: '请求超时');
        },
      );
      expect(probe.ip, isNull);
      // First pass over all five, then one retry of each
      // timed-out source (instant failures leave budget).
      expect(seen.length, 10);
      for (final String source in <String>[
        'api6.ipify.org',
        'ipv6.icanhazip.com',
        '6.ipw.cn',
        'ipv6.geojs.io',
        'v6.ident.me',
      ]) {
        expect(probe.error, contains('$source 请求超时'), reason: source);
      }
      expect(probe.error, contains('重试 1 次仍未测到'));
      // Each source named exactly once despite the retry.
      expect('api6.ipify.org'.allMatches(probe.error!).length, 1);
    });

    test('missing baseline verdict carries the probe reason', () {
      final List<LeakItem> items = leakVerdicts(
        connected: true,
        directIp: null,
        proxyIp: '203.0.113.7',
        directIpError: 'api.ipify.org 请求超时；ipv4.geojs.io 请求超时',
        webrtcProtection: true,
      );
      final LeakItem real =
          items.firstWhere((LeakItem i) => i.title == '真实 IP');
      expect(real.verdict, LeakVerdict.unknown);
      expect(real.detail, contains('直连基线未测到'));
      expect(real.detail, contains('api.ipify.org 请求超时'));
      expect(real.detail, contains('没有基线就不能判定'));
    });
  });

  group('leakVerdicts', () {
    LeakItem byTitle(List<LeakItem> items, String title) =>
        items.firstWhere((LeakItem i) => i.title == title);

    test('shared direction: different from direct is ok, same warns', () {
      // Same口径 as the home badge: 经混合端口出口与直连不同 =
      // 正常，一致 = 疑似泄漏. (This used to be reversed here.)
      final List<LeakItem> healthy = leakVerdicts(
        connected: true,
        directIp: '192.0.2.1',
        proxyIp: '203.0.113.7',
        directDns: '192.0.2.53',
        proxyDns: '198.51.100.9',
        directDnsGeo: 'Shanghai, China',
        proxyDnsGeo: 'Tokyo, Japan',
        directV6: '2001:db8::5',
        proxyV6: '2001:db8::99',
        webrtcProtection: true,
      );
      expect(byTitle(healthy, '真实 IP').verdict, LeakVerdict.ok);
      expect(byTitle(healthy, '真实 IP').detail, contains('TCP 出口'));
      expect(byTitle(healthy, 'IPv6 泄漏').verdict, LeakVerdict.ok);
      expect(byTitle(healthy, 'WebRTC').verdict, LeakVerdict.ok);
      // EDNS is node-resolver information only: different
      // resolver / region is never a DNS-leak verdict.
      final LeakItem dns = byTitle(healthy, '节点解析器（EDNS）');
      expect(dns.verdict, LeakVerdict.info);
      expect(dns.detail, contains('不是内核 DNS 出口'));
      expect(dns.detail, contains('未据此判定 DNS 泄漏'));
      expect(
        healthy.where((LeakItem i) => i.title.contains('DNS 泄漏')),
        isEmpty,
      );

      final List<LeakItem> same = leakVerdicts(
        connected: true,
        directIp: '203.0.113.7',
        proxyIp: '203.0.113.7',
        directDns: '198.51.100.9',
        proxyDns: '198.51.100.9',
        directV6: '2001:db8::5',
        proxyV6: '2001:db8::5',
        webrtcProtection: false,
      );
      expect(byTitle(same, '真实 IP').verdict, LeakVerdict.warn);
      expect(byTitle(same, '真实 IP').detail, contains('疑似未走代理出口'));
      expect(byTitle(same, 'IPv6 泄漏').verdict, LeakVerdict.warn);
      // Even an identical resolver is only information.
      expect(byTitle(same, '节点解析器（EDNS）').verdict, LeakVerdict.info);
      expect(byTitle(same, 'WebRTC').verdict, LeakVerdict.warn);
    });

    test('expected direct / block are not leaks', () {
      final List<LeakItem> direct = leakVerdicts(
        connected: true,
        expectsDirect: true,
        directIp: '203.0.113.7',
        proxyIp: '203.0.113.7',
        directV6: '2001:db8::5',
        proxyV6: '2001:db8::5',
        webrtcProtection: true,
      );
      expect(byTitle(direct, '真实 IP').verdict, LeakVerdict.ok);
      expect(byTitle(direct, '真实 IP').detail, contains('预计直连 · 非泄漏'));
      expect(byTitle(direct, 'IPv6 泄漏').verdict, LeakVerdict.ok);

      final List<LeakItem> blocked = leakVerdicts(
        connected: true,
        expectsBlock: true,
        directIp: '192.0.2.1',
        proxyIp: null,
        directV6: '2001:db8::5',
        proxyV6: null,
        webrtcProtection: true,
      );
      expect(byTitle(blocked, '真实 IP').verdict, LeakVerdict.ok);
      expect(byTitle(blocked, '真实 IP').detail, contains('预计拦截 · 非泄漏'));
      expect(byTitle(blocked, 'IPv6 泄漏').verdict, LeakVerdict.ok);

      final List<LeakItem> blockFailed = leakVerdicts(
        connected: true,
        expectsBlock: true,
        directIp: '192.0.2.1',
        proxyIp: '203.0.113.7',
        webrtcProtection: true,
      );
      expect(byTitle(blockFailed, '真实 IP').verdict, LeakVerdict.warn);
    });

    test('mixed port unavailable never reads as a match', () {
      final items = leakVerdicts(
        connected: true,
        mixedAvailable: false,
        directIp: '203.0.113.7',
        proxyIp: null,
        directDns: '198.51.100.9',
        proxyDns: null,
        directV6: '2001:db8::5',
        proxyV6: null,
        webrtcProtection: true,
      );
      for (final String title in <String>['真实 IP', 'IPv6 泄漏']) {
        expect(byTitle(items, title).verdict, LeakVerdict.unknown,
            reason: title);
        expect(byTitle(items, title).detail, contains('混合端口'));
      }
      expect(byTitle(items, '节点解析器（EDNS）').verdict, LeakVerdict.info);
    });

    test('missing items are 部分未测到, never ok or warn', () {
      // IPv6 one failed path: unknown, not ok, not warn — a
      // pool without v6 egress is not a leak.
      final List<LeakItem> v6Missing = leakVerdicts(
        connected: true,
        directIp: '192.0.2.1',
        proxyIp: '203.0.113.7',
        directV6: '2001:db8::5',
        proxyV6: null,
        webrtcProtection: true,
      );
      expect(byTitle(v6Missing, 'IPv6 泄漏').verdict, LeakVerdict.unknown);
      expect(byTitle(v6Missing, 'IPv6 泄漏').detail, contains('部分未测到'));

      final List<LeakItem> baselineMissing = leakVerdicts(
        connected: true,
        directIp: null,
        proxyIp: '203.0.113.7',
        webrtcProtection: true,
      );
      expect(byTitle(baselineMissing, '真实 IP').verdict, LeakVerdict.unknown);
      expect(byTitle(baselineMissing, '真实 IP').detail, contains('部分未测到'));
    });

    test('ipv6 direct/block modes are expected states', () {
      final List<LeakItem> directMode = leakVerdicts(
        connected: true,
        ipv6Mode: 'direct',
        directIp: '192.0.2.1',
        proxyIp: '203.0.113.7',
        directV6: '2001:db8::5',
        proxyV6: '2001:db8::5',
        webrtcProtection: true,
      );
      expect(byTitle(directMode, 'IPv6 泄漏').verdict, LeakVerdict.ok);

      final List<LeakItem> blockMode = leakVerdicts(
        connected: true,
        ipv6Mode: 'block',
        directIp: '192.0.2.1',
        proxyIp: '203.0.113.7',
        directV6: '2001:db8::5',
        proxyV6: null,
        webrtcProtection: true,
      );
      expect(byTitle(blockMode, 'IPv6 泄漏').verdict, LeakVerdict.ok);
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
      expect(byTitle(items, '节点解析器（EDNS）').verdict, LeakVerdict.info);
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
      expect(byTitle(items, '节点解析器（EDNS）').verdict, LeakVerdict.info);
      expect(byTitle(items, '节点解析器（EDNS）').detail, contains('未测到'));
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

    // 链路追踪已与匹配模拟合并到策略页唯一入口，工具页只剩
    // 泄漏 / 解锁两页签，默认泄漏。
    expect(find.text('链路追踪'), findsNothing);
    expect(find.text('追踪'), findsNothing);
    expect(find.text('泄漏检测'), findsWidgets);
    expect(find.text('解锁检测'), findsWidgets);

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
    expect(find.text('节点解析器'), findsNWidgets(2));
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
    expect(find.text('节点解析器'), findsNWidgets(2));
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
          directIp: '192.0.2.1',
          proxyIp: '203.0.113.9',
          leakItems: leakVerdicts(
            connected: true,
            directIp: '192.0.2.1',
            proxyIp: '203.0.113.9',
            directDns: '192.0.2.53',
            proxyDns: '198.51.100.9',
            directV6: '2001:db8::5',
            proxyV6: '2001:db8::99',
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
      final DiagCheck leak = checks.firstWhere((DiagCheck c) => c.id == 'leak');
      expect(leak.status, DiagStatus.ok);
      expect(leak.detail, contains('判定范围：TCP 出口'));
      expect(leak.detail, contains('未判定 DNS 泄漏'));
    });

    test('exit equal to direct warns; missing side is unknown', () {
      DiagnoseInput input(String? direct, String? proxy) => DiagnoseInput(
            connected: true,
            kernelAvailable: true,
            nodeCount: 10,
            mixedListening: true,
            mixedPort: 7890,
            domain: 'www.example.com',
            directIp: direct,
            proxyIp: proxy,
          );
      DiagCheck exitOf(DiagnoseInput i) =>
          buildDiagnosis(i).firstWhere((DiagCheck c) => c.id == 'exit');
      expect(
          exitOf(input('203.0.113.9', '203.0.113.9')).status, DiagStatus.warn);
      expect(exitOf(input('192.0.2.1', '203.0.113.9')).status, DiagStatus.ok);
      expect(exitOf(input(null, '203.0.113.9')).status, DiagStatus.unknown);
      expect(exitOf(input('192.0.2.1', null)).detail, contains('部分未测到'));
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
      expect(leak.detail, contains('部分未测到'));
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

  testWidgets(
      'candidate saved in merged trace appears in unlock list, disabled',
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
          body: StrategyPage(
            engine: engine,
            controller: controller,
            initialSubPage: '链路追踪',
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
    await tester.enterText(find.byType(TextField).first, 'openai.com');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.textContaining('存为候选'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('存为候选'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.settings.customProbeDomains, contains('openai.com'));
    expect(controller.settings.customUnlockTargets.single.name, 'openai.com');
    expect(controller.settings.customUnlockTargets.single.enabled, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              DiagnosticsPanel(engine: engine, controller: controller),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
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
