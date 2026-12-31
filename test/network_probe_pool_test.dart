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
import 'package:skylane/data/exit_risk.dart';
import 'package:skylane/data/network_info.dart';
import 'package:skylane/data/node_probe.dart';
import 'package:skylane/data/subscription_service.dart';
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
      // Split credentials: copyable local password only on the
      // ordinary user, internal probe password on probe users.
      expect(probePassword, isNot(localProxyPassword));
      for (final dynamic u in m['users'] as List) {
        final Map<dynamic, dynamic> user = u as Map;
        expect(
          user['password'],
          user['username'] == kLocalProxyUsername
              ? localProxyPassword
              : probePassword,
        );
      }
    });

    test('copyable password cannot authenticate as a probe user', () {
      // sing-box validates the username+password pair against
      // the users list; simulate that check on the compiled
      // config: the external (copyable) password must fail for
      // every probe username, the probe password must pass,
      // and vice versa for the ordinary user.
      final Map<String, dynamic> config = compileConfig(profile(), nodes);
      final Map<String, String> users = <String, String>{
        for (final dynamic u in mixed(config)['users'] as List)
          (u as Map)['username'].toString(): u['password'].toString(),
      };
      bool authenticates(String username, String password) =>
          users[username] == password;
      for (final String probeUser in <String>[
        kProbeDirectUsername,
        'probe-pool-proxy',
        'probe-pool-ai',
      ]) {
        expect(authenticates(probeUser, localProxyPassword), isFalse);
        expect(authenticates(probeUser, probePassword), isTrue);
      }
      expect(authenticates(kLocalProxyUsername, localProxyPassword), isTrue);
      expect(authenticates(kLocalProxyUsername, probePassword), isFalse);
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
          final Map<dynamic, dynamic> user = u as Map;
          expect(
            user['password'],
            user['username'] == kLocalProxyUsername
                ? localProxyPassword
                : probePassword,
          );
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

    test('local proxy passwords are random and rotate together', () {
      final String firstLocal = localProxyPassword;
      final String firstProbe = probePassword;
      expect(firstLocal.length, greaterThanOrEqualTo(24));
      expect(firstLocal, isNot('skylane-local-probe'));
      expect(firstProbe, isNot(firstLocal));
      final String rotated = rotateLocalProxyCredentials();
      expect(rotated, isNot(firstLocal));
      expect(localProxyPassword, rotated);
      // Probe password rotates in the same step and stays
      // distinct, so a config compiled after rotation matches
      // internal clients on both user groups.
      expect(probePassword, isNot(firstProbe));
      expect(probePassword, isNot(localProxyPassword));
      final Map<String, dynamic> config = compileConfig(profile(), nodes);
      for (final dynamic u in mixed(config)['users'] as List) {
        final Map<dynamic, dynamic> user = u as Map;
        expect(
          user['password'],
          user['username'] == kLocalProxyUsername
              ? localProxyPassword
              : probePassword,
        );
      }
      // Adopting saved-config passwords (boot/tile start)
      // replaces both; empty adoption is a no-op.
      adoptLocalProxyCredentials(
        localPassword: 'saved-local-pass',
        probePassword: 'saved-probe-pass',
      );
      expect(localProxyPassword, 'saved-local-pass');
      expect(probePassword, 'saved-probe-pass');
      adoptLocalProxyCredentials(localPassword: null, probePassword: '');
      adoptLocalProxyPassword(null);
      adoptLocalProxyPassword('');
      expect(localProxyPassword, 'saved-local-pass');
      expect(probePassword, 'saved-probe-pass');
      debugSetLocalProxyPassword(null);
      debugSetProbePassword(null);
    });

    test('legacy single-credential adopt migrates, then separates', () {
      // Pre-split saved config: only the shared password is
      // known. Adopting must not crash and must keep the probe
      // password consistent with the running legacy kernel
      // (same value), or pool measurement would fail auth
      // until the next reconnect.
      debugSetLocalProxyPassword(null);
      debugSetProbePassword(null);
      adoptLocalProxyPassword('legacy-shared-pass');
      expect(localProxyPassword, 'legacy-shared-pass');
      expect(probePassword, 'legacy-shared-pass');
      // The next app-initiated connect rotates them apart.
      rotateLocalProxyCredentials();
      expect(localProxyPassword, isNot('legacy-shared-pass'));
      expect(probePassword, isNot(localProxyPassword));
      debugSetLocalProxyPassword(null);
      debugSetProbePassword(null);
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
          utf8.encode('probe-pool-ai:$probePassword'),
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
          // Even a caller still passing the copyable password
          // for a probe user (the network card did) gets the
          // internal probe password on the wire.
          applyLocalProxy(
            client,
            port: server.port,
            username: 'probe-pool-ai',
            password: localProxyPassword,
          );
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

  group('unified internal credential resolution', () {
    tearDown(clearRunningMixedAuth);

    test('loopback mode: ordinary vs probe passwords', () {
      registerMixedAuthFromSettings(
        mixedPort: 7890,
        lanShareEnabled: false,
        lanPort: 7891,
        lanUsername: '',
        lanPassword: '',
      );
      final InternalProxyCredential ordinary =
          resolveInternalProxyCredential(port: 7890)!;
      expect(ordinary.username, kLocalProxyUsername);
      expect(ordinary.password, localProxyPassword);
      final InternalProxyCredential probe = resolveInternalProxyCredential(
        port: 7890,
        username: 'probe-pool-ai',
        explicitPassword: localProxyPassword,
      )!;
      expect(probe.username, 'probe-pool-ai');
      expect(probe.password, probePassword);
      // Port off: direct, no credential.
      expect(resolveInternalProxyCredential(port: 0), isNull);
    });

    test('LAN occupying mixed port: every internal user gets LAN', () {
      registerMixedAuthFromSettings(
        mixedPort: 7890,
        lanShareEnabled: true,
        lanPort: 7890,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      expect(lanSharesMixedPort(7890), isTrue);
      // Ordinary traffic (subscription / rule-set / diagnostics
      // / health probe all resolve with the default user) and
      // even a probe request authenticate with the LAN
      // credential instead of 407ing on the reserved users the
      // compiler did not emit there.
      for (final String username in <String>[
        kLocalProxyUsername,
        'probe-pool-ai',
        kProbeDirectUsername,
      ]) {
        final InternalProxyCredential c = resolveInternalProxyCredential(
          port: 7890,
          username: username,
        )!;
        expect(c.username, 'lan-user', reason: username);
        expect(c.password, 'lan-pass', reason: username);
      }
      // A different loopback port (extra SOCKS/HTTP inbound)
      // still uses the reserved credentials.
      final InternalProxyCredential socks =
          resolveInternalProxyCredential(port: 7892)!;
      expect(socks.username, kLocalProxyUsername);
      expect(socks.password, localProxyPassword);
    });

    test('LAN elsewhere or incomplete: loopback credentials stay', () {
      // LAN on its own port does not touch the mixed port.
      registerMixedAuthFromSettings(
        mixedPort: 7890,
        lanShareEnabled: true,
        lanPort: 7891,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      expect(lanSharesMixedPort(7890), isFalse);
      expect(
        resolveInternalProxyCredential(port: 7890)!.password,
        localProxyPassword,
      );
      // Incomplete LAN credentials fail closed in the compiler
      // (no LAN listener, mixed stays loopback), so resolution
      // must not invent a LAN credential for the mixed port.
      registerMixedAuthFromSettings(
        mixedPort: 7890,
        lanShareEnabled: true,
        lanPort: 7890,
        lanUsername: 'lan-user',
        lanPassword: '',
      );
      expect(lanSharesMixedPort(7890), isFalse);
      expect(
        resolveInternalProxyCredential(port: 7890)!.username,
        kLocalProxyUsername,
      );
    });

    test('subscription fetch via proxy presents LAN credential', () async {
      String? seenAuth;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      registerRunningMixedAuth(
        mixedPort: server.port,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      server.listen((HttpRequest req) async {
        seenAuth = req.headers.value('proxy-authorization');
        final String expected =
            'Basic ${base64Encode(utf8.encode('lan-user:lan-pass'))}';
        if (seenAuth != expected) {
          req.response.statusCode = 407;
          req.response.headers
              .set('proxy-authenticate', 'Basic realm="sing-box"');
          await req.response.close();
          return;
        }
        req.response.write('subscription-body');
        await req.response.close();
      });
      final FetchedSubscription fetched = await HttpOverrides.runZoned(
        () => SubscriptionFetcher().fetch(
          'http://example.com/sub',
          proxy: '127.0.0.1:${server.port}',
        ),
        createHttpClient: _RealHttpOverrides().createHttpClient,
      );
      expect(fetched.body, 'subscription-body');
      expect(seenAuth, isNot(contains(localProxyPassword)));
    });

    test('probeMixedPort presents LAN credential under LAN sharing', () async {
      final ServerSocket server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      registerRunningMixedAuth(
        mixedPort: server.port,
        lanUsername: 'lan-user',
        lanPassword: 'lan-pass',
      );
      final List<int> received = <int>[];
      server.listen((Socket socket) {
        socket.listen((List<int> data) {
          received.addAll(data);
          if (received.length == 4 && received[0] == 0x05) {
            socket.add(const <int>[0x05, 0x02]);
          } else if (received.length > 4) {
            socket.add(const <int>[0x01, 0x00]);
          }
        });
      });
      expect(await probeMixedPort(server.port), isTrue);
      final String sent = String.fromCharCodes(received);
      expect(sent, contains('lan-user'));
      expect(sent, contains('lan-pass'));
      expect(sent, isNot(contains(localProxyPassword)));
    });
  });

  group('leak badge verdicts', () {
    NetworkSnapshot snap({
      String exitIp = '203.0.113.9',
      String? country = 'Japan',
      String? dnsResolver = '8.8.8.8',
      String? dnsGeo = 'Tokyo, Japan',
      String? ipv6Exit = '2001:db8::99',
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
      bool expectsBlock = false,
      bool measuredViaPool = true,
      String ipv6Mode = 'tunnel',
    }) =>
        assessExitLeak(
          connected: connected,
          expectsDirect: expectsDirect,
          expectsBlock: expectsBlock,
          measuredViaPool: measuredViaPool,
          snapshot: s,
          ipv6Mode: ipv6Mode,
        );

    test('clean exit: no leak trace, scope named', () {
      final LeakAssessment a = assess(snap());
      expect(a.level, LeakBadgeLevel.ok);
      expect(a.headline, '未见泄漏迹象（所选池 TCP 出口）');
    });

    test('exit equals direct baseline: suspect leak', () {
      final LeakAssessment a = assess(snap(exitIp: '198.51.100.7'));
      expect(a.level, LeakBadgeLevel.suspect);
      expect(a.headline, contains('疑似泄漏'));
      expect(
        a.findings.any((f) => f.strong && f.detail.contains('直连基线一致')),
        isTrue,
      );
    });

    test('expected direct / block are not leaks', () {
      final LeakAssessment direct =
          assess(snap(exitIp: '198.51.100.7'), expectsDirect: true);
      expect(direct.level, LeakBadgeLevel.expectedDirect);
      expect(direct.headline, contains('预计直连'));

      // Block pool measuring nothing is 预计拦截, not a failure.
      final LeakAssessment blocked =
          assess(const NetworkSnapshot(), expectsBlock: true);
      expect(blocked.level, LeakBadgeLevel.expectedBlock);
      expect(blocked.headline, '预计拦截 · 非泄漏');
      // But an exit through a block pool is suspect.
      final LeakAssessment blockFailed = assess(snap(), expectsBlock: true);
      expect(blockFailed.level, LeakBadgeLevel.suspect);
    });

    test('EDNS node resolver is information, never a DNS verdict', () {
      // Resolver equal to direct, and region mismatch: neither
      // is judged — via the pool EDNS sees the node's resolver,
      // not the kernel DNS egress.
      for (final NetworkSnapshot s in <NetworkSnapshot>[
        snap(dnsResolver: '192.168.1.1'),
        snap(dnsGeo: 'Frankfurt, Germany'),
        snap(country: 'JP', dnsGeo: 'Frankfurt, Germany'),
      ]) {
        final LeakAssessment a = assess(s);
        expect(a.level, LeakBadgeLevel.ok);
        expect(
          a.findings.any((f) =>
              f.info &&
              f.detail.contains('节点解析器') &&
              f.detail.contains('未据此判定 DNS 泄漏')),
          isTrue,
        );
        expect(a.findings.any((f) => f.suspect), isFalse);
      }
    });

    test('missing IPv6 / node resolver downgrades to 部分未测到', () {
      final LeakAssessment noV6 = assess(snap(ipv6Exit: null));
      expect(noV6.level, LeakBadgeLevel.partial);
      expect(noV6.headline, contains('部分未测到'));
      expect(noV6.headline, contains('所选池 TCP 出口'));

      final LeakAssessment noDns = assess(snap(dnsResolver: null));
      expect(noDns.level, LeakBadgeLevel.partial);
      expect(noDns.headline, contains('部分未测到'));
    });

    test('IPv6 egress equals baseline: suspect naked v6', () {
      final LeakAssessment a = assess(snap(ipv6Exit: '2001:db8::7'));
      expect(a.headline, contains('疑似泄漏'));
      expect(
        a.findings.any((f) => f.detail.contains('IPv6 裸奔')),
        isTrue,
      );
      // By-design direct IPv6 is expected, not flagged.
      final LeakAssessment direct =
          assess(snap(ipv6Exit: '2001:db8::7'), ipv6Mode: 'direct');
      expect(direct.level, LeakBadgeLevel.ok);
      // Block mode with no v6 egress is expected, not partial.
      final LeakAssessment block =
          assess(snap(ipv6Exit: null), ipv6Mode: 'block');
      expect(block.level, LeakBadgeLevel.ok);
      // V6 via the pool is fine.
      expect(assess(snap(ipv6Exit: '2001:db8::99')).level, LeakBadgeLevel.ok);
    });

    test('pool selection unavailable: scope is 实际路线, not 所选池', () {
      final LeakAssessment a = assessExitLeak(
        connected: true,
        expectsDirect: false,
        poolSelected: false,
        snapshot: snap(),
      );
      expect(a.headline, '未见泄漏迹象（实际路线 TCP 出口）');
    });

    test('mixed port closed: no verdict from a direct measurement', () {
      final LeakAssessment a =
          assess(snap(exitIp: '198.51.100.7'), measuredViaPool: false);
      expect(a.level, LeakBadgeLevel.unknown);
      expect(a.headline, contains('混合端口关闭'));
      expect(a.headline, contains('未作泄漏判定'));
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
      expect(find.text('默认出口 · Proxy'), findsOneWidget);
      // 定版 hero 常驻本池当前节点 + 判定依据。
      expect(find.textContaining('本池当前节点 HK 01（内核当前选择）'), findsOneWidget);
      expect(find.text('所选池实测'), findsOneWidget);

      await tester
          .tap(find.byKey(const ValueKey<String>('network-pool-selector')));
      await tester.pumpAndSettle();
      // 选择抽屉里每池节点+依据（HK 01 与 hero 各一份）。
      expect(find.textContaining('本池当前节点 HK 01（内核当前选择）'), findsNWidgets(2));
      expect(find.textContaining('本池当前节点 JP 01（预计 · 延迟最低）'), findsOneWidget);
      await tester.tap(find.text('AI'));
      await tester.pumpAndSettle();
      expect(measured.last, 'pool-ai');
      expect(find.text('203.0.113.2'), findsOneWidget);
      expect(find.text('AI'), findsOneWidget);
    });

    testWidgets('suspect leak footer shows 疑似泄漏', (tester) async {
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
                riskReportFetcher: (String ip, {bool force = false}) async =>
                    ExitRiskReport(
                  ip: ip,
                  sources: const <ExitRiskSourceAnswer>[],
                  votes: voteSignals(const <ExitRiskSourceAnswer>[]),
                  deductions: const <ExitRiskDeduction>[],
                  fetchedAt: DateTime(2026, 12, 31),
                  scoreBlockedReason: '证据不足',
                  configuredSourceIds: kExitRiskDefaultSourceIds,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      // Hero 标签 + 页脚各一份疑似泄漏。
      expect(find.textContaining('疑似泄漏'), findsNWidgets(2));
      expect(find.text('展开详情'), findsNothing);
    });
  });
}
