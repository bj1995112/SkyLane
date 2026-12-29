/// Per-pool exit measurement (auth_user probe users on the mixed
/// inbound) + leak badge verdicts + Dart proxy-auth mechanism.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/local_proxy_client.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/probe_auth.dart';
import 'package:skylane/data/network_info.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/ui/widgets/network_card.dart';

/// Bypasses flutter_test's mock HttpClient.
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  final List<ProxyNode> nodes = <ProxyNode>[
    ProxyNode(
      id: 'hk1',
      name: 'HK 01',
      protocol: ProxyProtocol.vless,
      server: 'hk1.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    ),
    ProxyNode(
      id: 'jp1',
      name: 'JP 01',
      protocol: ProxyProtocol.vless,
      server: 'jp1.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9662',
    ),
  ];

  RoutingProfile profile({int mixedPort = 7890}) => RoutingProfile(
        id: 'p1',
        name: 'test',
        mixedPort: mixedPort,
        finalPoolId: 'pool-proxy',
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(id: 'pool-ai', name: 'AI', nodeIds: <String>['jp1']),
          ExitPool(id: 'pool-empty', name: 'Empty'),
          ExitPool(
            id: 'pool-reject',
            name: 'RejectPool',
            nodeIds: <String>['hk1'],
            includeReject: true,
            selectorType: SelectorType.manual,
            selectedNodeId: kRejectMemberId,
          ),
        ],
      );

  List<Map<String, dynamic>> inbounds(Map<String, dynamic> c) =>
      (c['inbounds'] as List).cast<Map<String, dynamic>>();
  List<Map<String, dynamic>> rules(Map<String, dynamic> c) =>
      ((c['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();
  Map<String, dynamic> mixed(Map<String, dynamic> c) =>
      inbounds(c).firstWhere((i) => i['tag'] == kMixedInTag);
  List<String> usernames(Map<String, dynamic> inbound) =>
      ((inbound['users'] as List?) ?? const <dynamic>[])
          .map((dynamic u) => (u as Map)['username'].toString())
          .toList();

  group('compiler probe users + rules', () {
    test('mixed inbound carries local + per-pool probe users', () {
      final Map<String, dynamic> config = compileConfig(profile(), nodes);
      final Map<String, dynamic> m = mixed(config);
      expect(m['listen'], '127.0.0.1');
      expect(
        usernames(m),
        containsAll(<String>[
          kLocalProxyUsername,
          kProbeDirectUsername,
          'probe-pool-proxy',
          'probe-pool-ai',
          'probe-pool-empty',
          'probe-pool-reject',
        ]),
      );
      for (final dynamic u in m['users'] as List) {
        expect((u as Map)['password'], localProxyPassword);
      }
    });

    test('probe rules pin each pool, empty/reject pools reject', () {
      final Map<String, dynamic> config = compileConfig(profile(), nodes);
      final List<Map<String, dynamic>> rs = rules(config);
      Map<String, dynamic> probeRule(String user) => rs.firstWhere(
            (r) => (r['auth_user'] as List?)?.contains(user) ?? false,
          );
      expect(probeRule('probe-pool-ai')['inbound'], <String>[kMixedInTag]);
      expect(probeRule('probe-pool-ai')['action'], 'route');
      expect(probeRule('probe-pool-ai')['outbound'], 'AI');
      expect(probeRule('probe-pool-proxy')['outbound'], 'Proxy');
      expect(probeRule(kProbeDirectUsername)['outbound'], kDirectTag);
      // Empty / REJECT-pinned pools must fail honestly, never
      // fall through to another exit.
      expect(probeRule('probe-pool-empty')['action'], 'reject');
      expect(probeRule('probe-pool-reject')['action'], 'reject');
      // No rule for the ordinary local user: normal routing.
      expect(
        rs.any((r) =>
            (r['auth_user'] as List?)?.contains(kLocalProxyUsername) ?? false),
        isFalse,
      );
      // Pinned above private-IP direct and every policy rule:
      // only the sniff action may precede them.
      final int firstProbe = rs.indexWhere((r) => r.containsKey('auth_user'));
      final int privateDirect =
          rs.indexWhere((r) => r['ip_is_private'] == true);
      expect(firstProbe, greaterThanOrEqualTo(0));
      expect(firstProbe, lessThan(privateDirect));
      expect(
        rs.take(firstProbe).every((r) => r['action'] == 'sniff'),
        isTrue,
      );
    });

    test('LAN sharing the mixed port omits probe users and rules', () {
      final Map<String, dynamic> config = compileConfig(
        profile(),
        nodes,
        options: const CompileOptions(
          lanShareEnabled: true,
          lanPort: 7890, // == mixedPort
          lanAuthEnabled: true,
          lanUsername: 'lan-user',
          lanPassword: 'lan-pass',
        ),
      );
      final Map<String, dynamic> m = mixed(config);
      expect(m['listen'], '0.0.0.0');
      // Local/probe credential must not bypass LAN auth.
      expect(usernames(m), <String>['lan-user']);
      expect(rules(config).any((r) => r.containsKey('auth_user')), isFalse);
    });

    test('LAN on its own port keeps probe users loopback-only', () {
      final Map<String, dynamic> config = compileConfig(
        profile(),
        nodes,
        options: const CompileOptions(
          lanShareEnabled: true,
          lanPort: 7891,
          lanAuthEnabled: true,
          lanUsername: 'lan-user',
          lanPassword: 'lan-pass',
        ),
      );
      expect(usernames(mixed(config)), contains('probe-pool-ai'));
      final Map<String, dynamic> lan =
          inbounds(config).firstWhere((i) => i['tag'] == kLanInTag);
      expect(usernames(lan), <String>['lan-user']);
    });

    test('SOCKS/HTTP inbounds carry the same mandatory auth', () {
      final Map<String, dynamic> config = compileConfig(
        profile(),
        nodes,
        options: const CompileOptions(
          socksInboundPort: 7892,
          httpInboundPort: 7893,
        ),
      );
      for (final String tag in <String>['socks-in', 'http-in']) {
        final Map<String, dynamic> inbound =
            inbounds(config).firstWhere((i) => i['tag'] == tag);
        expect(inbound['listen'], '127.0.0.1');
        expect(usernames(inbound), contains(kLocalProxyUsername));
        for (final dynamic u in inbound['users'] as List) {
          expect((u as Map)['password'], localProxyPassword);
        }
      }
    });

    test('LAN auth is mandatory even with the legacy flag off', () {
      // Credentials present but flag off: still authenticated,
      // never an open LAN proxy.
      final Map<String, dynamic> config = compileConfig(
        profile(),
        nodes,
        options: const CompileOptions(
          lanShareEnabled: true,
          lanPort: 7891,
          lanAuthEnabled: false,
          lanUsername: 'lan-user',
          lanPassword: 'lan-pass',
        ),
      );
      final Map<String, dynamic> lan =
          inbounds(config).firstWhere((i) => i['tag'] == kLanInTag);
      expect(usernames(lan), <String>['lan-user']);
      // No credentials: fail closed, no LAN listener at all —
      // and the mixed port is not widened either.
      final Map<String, dynamic> open = compileConfig(
        profile(),
        nodes,
        options: const CompileOptions(
          lanShareEnabled: true,
          lanPort: 7890, // == mixedPort
          lanAuthEnabled: false,
        ),
      );
      expect(inbounds(open).any((i) => i['tag'] == kLanInTag), isFalse);
      expect(mixed(open)['listen'], '127.0.0.1');
    });

    test('local proxy password is random and rotates', () {
      final String first = localProxyPassword;
      expect(first.length, greaterThanOrEqualTo(24));
      expect(first, isNot('skylane-local-probe'));
      final String rotated = rotateLocalProxyPassword();
      expect(rotated, isNot(first));
      expect(localProxyPassword, rotated);
      // The compiler embeds the current value, so a config
      // compiled after rotation matches internal clients.
      final Map<String, dynamic> config = compileConfig(profile(), nodes);
      for (final dynamic u in mixed(config)['users'] as List) {
        expect((u as Map)['password'], rotated);
      }
      // Adopting a saved-config password (boot/tile start)
      // replaces it; empty adoption is a no-op.
      adoptLocalProxyPassword('saved-config-pass');
      expect(localProxyPassword, 'saved-config-pass');
      adoptLocalProxyPassword(null);
      adoptLocalProxyPassword('');
      expect(localProxyPassword, 'saved-config-pass');
      debugSetLocalProxyPassword(null);
    });

    test('mixed port off: no probe users, no probe rules', () {
      final Map<String, dynamic> config =
          compileConfig(profile(mixedPort: 0), nodes);
      expect(inbounds(config).any((i) => i['tag'] == kMixedInTag), isFalse);
      expect(rules(config).any((r) => r.containsKey('auth_user')), isFalse);
    });

    test('simulator treats probe rules as definite miss', () async {
      final RoutingProfile p = profile();
      final Map<String, dynamic> config = compileConfig(p, nodes);
      final SimOutcome outcome = await simulateCompiledConfig(
        config,
        p,
        const SimInput(
          domain: 'example.com',
          port: 443,
          network: 'tcp',
          protocol: 'tls',
          resolvedIps: <String>['93.184.216.34'],
        ),
      );
      // Probe rules at the top must not poison certainty.
      expect(
        outcome.unknownBefore.any((s) => s.rule.containsKey('auth_user')),
        isFalse,
      );
      expect(outcome.outboundTag, 'Proxy');
    });
  });

  group('Dart proxy auth mechanism', () {
    test('applyLocalProxy sends Basic credentials to the proxy', () async {
      final List<String?> seen = <String?>[];
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        final String? auth = req.headers.value('proxy-authorization');
        seen.add(auth);
        final String expected = 'Basic ${base64Encode(
          utf8.encode('probe-pool-ai:$localProxyPassword'),
        )}';
        if (auth != expected) {
          req.response.statusCode = 407;
          req.response.headers
              .set('proxy-authenticate', 'Basic realm="sing-box"');
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.write('{"ok":true}');
        await req.response.close();
      });

      // flutter_test installs a mock HttpClient (400 for every
      // request); run with the real implementation for this
      // loopback proxy round-trip.
      await HttpOverrides.runZoned(
        () async {
          final HttpClient client = HttpClient();
          applyLocalProxy(client, port: server.port, username: 'probe-pool-ai');
          try {
            final HttpClientRequest req =
                await client.getUrl(Uri.parse('http://example.com/ip'));
            final HttpClientResponse resp = await req.close();
            final String body = await resp.transform(utf8.decoder).join();
            expect(resp.statusCode, 200);
            expect(body, contains('"ok":true'));
          } finally {
            client.close(force: true);
          }
        },
        createHttpClient: _RealHttpOverrides().createHttpClient,
      );
      expect(seen, hasLength(1));
      expect(seen.single, startsWith('Basic '));
    });

    test('probeMixedPort answers SOCKS5 username/password auth', () async {
      final ServerSocket server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final List<int> received = <int>[];
      server.listen((Socket socket) {
        socket.listen((List<int> data) {
          received.addAll(data);
          if (received.length == 4 && received[0] == 0x05) {
            // Require username/password.
            socket.add(const <int>[0x05, 0x02]);
          } else if (received.length > 4) {
            socket.add(const <int>[0x01, 0x00]);
          }
        });
      });
      expect(await probeMixedPort(server.port), isTrue);
      final String sent = String.fromCharCodes(received);
      expect(sent, contains(kLocalProxyUsername));
      expect(sent, contains(localProxyPassword));
    });
  });

  group('leak badge verdicts', () {
    NetworkSnapshot snap({
      String exitIp = '203.0.113.9',
      String? country = 'Japan',
      String? dnsResolver = '8.8.8.8',
      String? dnsGeo = 'Tokyo, Japan',
      String? ipv6Exit,
      DirectBaseline? baseline = const DirectBaseline(
        ip: '198.51.100.7',
        ipv6: '2001:db8::7',
        dnsResolver: '192.168.1.1',
        dnsGeo: 'Shanghai, China',
      ),
    }) =>
        NetworkSnapshot(
          exit: ExitIpDetail(ip: exitIp, country: country),
          dnsResolver: dnsResolver,
          dnsGeo: dnsGeo,
          ipv6Exit: ipv6Exit,
          baseline: baseline,
        );

    LeakAssessment assess(
      NetworkSnapshot s, {
      bool connected = true,
      bool expectsDirect = false,
      String ipv6Mode = 'tunnel',
    }) =>
        assessExitLeak(
          connected: connected,
          expectsDirect: expectsDirect,
          snapshot: s,
          ipv6Mode: ipv6Mode,
        );

    test('clean exit: no leak trace', () {
      final LeakAssessment a = assess(snap());
      expect(a.level, LeakBadgeLevel.ok);
      expect(a.headline, '未见泄漏迹象');
    });

    test('exit equals direct baseline: suspect leak', () {
      final LeakAssessment a = assess(snap(exitIp: '198.51.100.7'));
      expect(a.level, LeakBadgeLevel.suspect);
      expect(a.headline, '疑似泄漏');
      expect(
        a.findings.any((f) => f.strong && f.detail.contains('直连基线一致')),
        isTrue,
      );
    });

    test('expected direct is not a leak', () {
      final LeakAssessment a =
          assess(snap(exitIp: '198.51.100.7'), expectsDirect: true);
      expect(a.level, LeakBadgeLevel.expectedDirect);
      expect(a.headline, contains('预计直连'));
    });

    test('DNS resolver equals direct: suspect; region mismatch soft', () {
      final LeakAssessment strong = assess(snap(dnsResolver: '192.168.1.1'));
      expect(strong.headline, '疑似泄漏');
      final LeakAssessment soft = assess(snap(dnsGeo: 'Frankfurt, Germany'));
      expect(soft.level, LeakBadgeLevel.suspect);
      expect(soft.headline, '疑似 DNS 地区不一致');
      // ipinfo-style country code still compares by name.
      final LeakAssessment code =
          assess(snap(country: 'JP', dnsGeo: 'Frankfurt, Germany'));
      expect(code.headline, '疑似 DNS 地区不一致');
      final LeakAssessment codeOk = assess(snap(country: 'JP'));
      expect(codeOk.level, LeakBadgeLevel.ok);
    });

    test('IPv6 egress equals baseline: suspect naked v6', () {
      final LeakAssessment a = assess(snap(ipv6Exit: '2001:db8::7'));
      expect(a.headline, '疑似泄漏');
      expect(
        a.findings.any((f) => f.detail.contains('IPv6 裸奔')),
        isTrue,
      );
      // By-design direct IPv6 is expected, not flagged.
      final LeakAssessment direct =
          assess(snap(ipv6Exit: '2001:db8::7'), ipv6Mode: 'direct');
      expect(direct.level, LeakBadgeLevel.ok);
      // V6 via the pool is fine.
      expect(assess(snap(ipv6Exit: '2001:db8::99')).level, LeakBadgeLevel.ok);
    });

    test('missing baseline / disconnected: unknown, honest', () {
      expect(assess(snap(baseline: null)).level, LeakBadgeLevel.unknown);
      expect(assess(snap(), connected: false).headline, contains('基线'));
      expect(
        assess(const NetworkSnapshot()).headline,
        contains('无法判定'),
      );
    });
  });

  group('network card pool selector', () {
    const List<NetworkProbeOption> pools = <NetworkProbeOption>[
      NetworkProbeOption(
        name: '默认出口 · Proxy',
        poolId: 'pool-proxy',
        nodeLabel: 'HK 01',
        basisLabel: '内核当前选择',
        isDefault: true,
      ),
      NetworkProbeOption(
        name: 'AI',
        poolId: 'pool-ai',
        nodeLabel: 'JP 01',
        basisLabel: '预计 · 延迟最低',
      ),
    ];

    testWidgets('defaults to default exit, switching re-measures pool',
        (tester) async {
      final List<String?> measured = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NetworkCard(
                connected: true,
                proxyPort: 7890,
                pools: pools,
                fetcher: (NetworkProbeOption? selected) async {
                  measured.add(selected?.poolId);
                  return NetworkSnapshot(
                    exit: ExitIpDetail(
                      ip: selected?.poolId == 'pool-ai'
                          ? '203.0.113.2'
                          : '203.0.113.1',
                      country: 'Japan',
                    ),
                    dnsResolver: '8.8.8.8',
                    dnsGeo: 'Tokyo, Japan',
                    baseline: const DirectBaseline(
                      ip: '198.51.100.7',
                      dnsResolver: '192.168.1.1',
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(measured, <String?>['pool-proxy']);
      expect(find.text('203.0.113.1'), findsOneWidget);
      expect(find.textContaining('检测出口：默认出口 · Proxy'), findsOneWidget);
      expect(find.textContaining('当前节点 HK 01（内核当前选择）'), findsOneWidget);
      expect(find.text('未见泄漏迹象'), findsOneWidget);

      await tester.tap(find.text('AI'));
      await tester.pump();
      await tester.pump();
      expect(measured.last, 'pool-ai');
      expect(find.text('203.0.113.2'), findsOneWidget);
      expect(find.textContaining('当前节点 JP 01（预计 · 延迟最低）'), findsOneWidget);
    });

    testWidgets('suspect leak badge shows 疑似泄漏', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NetworkCard(
                connected: true,
                proxyPort: 7890,
                pools: pools,
                fetcher: (NetworkProbeOption? selected) async =>
                    const NetworkSnapshot(
                  exit: ExitIpDetail(ip: '198.51.100.7', country: 'China'),
                  baseline: DirectBaseline(ip: '198.51.100.7'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('疑似泄漏'), findsOneWidget);
      await tester.tap(find.text('展开详情'));
      await tester.pump();
      expect(find.textContaining('疑似未走所选出口池'), findsOneWidget);
    });
  });
}
