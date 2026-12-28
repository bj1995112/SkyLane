import 'dart:io';

import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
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
      expect(byTitle(items, 'DNS 泄漏').verdict, LeakVerdict.warn);
      expect(byTitle(items, 'IPv6 泄漏').verdict, LeakVerdict.warn);
      expect(byTitle(items, 'WebRTC').verdict, LeakVerdict.warn);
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
      expect(
        unlockStatusLabel(const FetchResult(statusCode: 403)),
        contains('被拒绝'),
      );
      expect(
        unlockStatusLabel(const FetchResult(error: '请求超时')),
        contains('不可达'),
      );
    });
  });

  testWidgets('diagnostics panel: four tabs switch panels', (tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    var networkOpened = false;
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
                onOpenNetwork: () => networkOpened = true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Trace is the default panel, mirroring the borrowed form.
    expect(find.text('链路追踪'), findsWidgets);
    expect(find.text('TRACE'), findsOneWidget);
    expect(find.text('追踪'), findsOneWidget);

    await tester.tap(find.text('泄漏检测').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('LEAK'), findsOneWidget);
    expect(find.textContaining('WebRTC'), findsNothing);

    await tester.tap(find.text('解锁检测').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('UNLOCK'), findsOneWidget);
    expect(find.textContaining('可达不等于内容解锁'), findsOneWidget);

    await tester.tap(find.text('网络诊断').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('DIAGNOSE'), findsOneWidget);
    await tester.tap(find.text('打开网络检测'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(networkOpened, isTrue);
  });
}
