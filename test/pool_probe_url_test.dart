/// Per-pool probe URL （每池测速网址） restored: ExitPool.urltestUrl
/// (empty/null follows the global AppSettings.probeUrl, pool wins),
/// compiler/validate/parsers/presets inheritance, the save-time
/// real-request check, and template-record overwrite sync.
/// Per-pool interval/tolerance stay deleted (global per mode).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart' hide kDefaultProbeUrl;
import 'package:skylane/data/probe_url_check.dart';

import 'temp_dir_cleanup.dart';

const String globalUrl = 'https://global.example.com/generate_204';
const String poolUrl = 'https://pool.example.com/generate_204';

ProxyNode node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.trojan,
      server: 'example.com',
      port: 443,
      password: 'secret',
      region: 'HK',
    );

RoutingProfile profileWith(ExitPool pool, {List<FlowPolicy>? policies}) =>
    RoutingProfile(
      id: 'p1',
      name: 'test',
      pools: <ExitPool>[pool],
      policies: policies ?? <FlowPolicy>[],
      finalPoolId: pool.id,
    );

Map<String, dynamic> outboundOf(Map<String, dynamic> config, String tag) =>
    (config['outbounds'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((o) => o['tag'] == tag);

void main() {
  final List<ProxyNode> nodes = <ProxyNode>[node('a', '香港 01')];

  group('model', () {
    test('empty/blank normalises to null (follow global), trimmed kept', () {
      expect(ExitPool(id: 'p', name: 'x').urltestUrl, isNull);
      expect(ExitPool(id: 'p', name: 'x', urltestUrl: '').urltestUrl, isNull);
      expect(ExitPool(id: 'p', name: 'x', urltestUrl: '  ').urltestUrl, isNull);
      expect(
        ExitPool(id: 'p', name: 'x', urltestUrl: '  $poolUrl ').urltestUrl,
        poolUrl,
      );
    });

    test('JSON round-trip; omitted when following global', () {
      final ExitPool pool =
          ExitPool(id: 'p', name: 'x', includeAll: true, urltestUrl: poolUrl);
      final ExitPool back = ExitPool.fromJson(
          jsonDecode(jsonEncode(pool.toJson())) as Map<String, dynamic>);
      expect(back.urltestUrl, poolUrl);
      final ExitPool follow = ExitPool(id: 'p', name: 'x', includeAll: true);
      expect(follow.toJson().containsKey('urltestUrl'), isFalse);
      expect(ExitPool.fromJson(follow.toJson()).urltestUrl, isNull);
    });

    test('copyWith sets and clears （清空跟随全局）', () {
      final ExitPool pool = ExitPool(id: 'p', name: 'x', urltestUrl: poolUrl);
      expect(pool.copyWith(urltestUrl: globalUrl).urltestUrl, globalUrl);
      expect(pool.copyWith(clearUrltestUrl: true).urltestUrl, isNull);
      expect(pool.copyWith(urltestUrl: '').urltestUrl, isNull);
      // Untouched copyWith keeps it.
      expect(pool.copyWith(name: 'y').urltestUrl, poolUrl);
    });

    test('effective URL: pool wins, empty follows global, invalid falls back',
        () {
      final ExitPool own = ExitPool(id: 'p', name: 'x', urltestUrl: poolUrl);
      expect(own.effectiveUrltestUrl(globalUrl), poolUrl);
      final ExitPool follow = ExitPool(id: 'p', name: 'x');
      expect(follow.effectiveUrltestUrl(globalUrl), globalUrl);
      final ExitPool bad =
          ExitPool(id: 'p', name: 'x', urltestUrl: 'not a url');
      expect(bad.effectiveUrltestUrl(globalUrl), globalUrl);
      expect(
        follow.effectiveUrltestUrl('bad', fallback: kDefaultProbeUrl),
        kDefaultProbeUrl,
      );
      expect(ExitPool.isValidProbeUrl('https://example.com/204'), isTrue);
      expect(ExitPool.isValidProbeUrl('ftp://example.com'), isFalse);
      expect(ExitPool.isValidProbeUrl(''), isFalse);
      expect(ExitPool.isValidProbeUrl(null), isFalse);
    });
  });

  group('compiler', () {
    ExitPool poolOf(SelectorType mode, {String? url}) => ExitPool(
          id: 'p',
          name: '池',
          includeAll: true,
          selectorType: mode,
          urltestUrl: url,
        );

    test('pool URL wins in every urltest mode; interval/tolerance global', () {
      for (final SelectorType mode in <SelectorType>[
        SelectorType.auto,
        SelectorType.smart,
        SelectorType.failover,
        SelectorType.loadBalance,
      ]) {
        final Map<String, dynamic> out = outboundOf(
          compileConfig(
            profileWith(poolOf(mode, url: poolUrl)),
            nodes,
            options: const CompileOptions(
              probeUrl: globalUrl,
              urltestIntervalMinutes: 5,
              urltestToleranceMs: 33,
            ),
          ),
          '池',
        );
        expect(out['type'], 'urltest', reason: '$mode');
        expect(out['url'], poolUrl, reason: '$mode');
      }
      // Auto interval/tolerance still read the global mode tuning.
      final Map<String, dynamic> auto = outboundOf(
        compileConfig(
          profileWith(poolOf(SelectorType.auto, url: poolUrl)),
          nodes,
          options: const CompileOptions(
            probeUrl: globalUrl,
            urltestIntervalMinutes: 5,
            urltestToleranceMs: 33,
          ),
        ),
        '池',
      );
      expect(auto['interval'], '5m');
      expect(auto['tolerance'], 33);
    });

    test('empty pool URL follows the global one', () {
      final Map<String, dynamic> out = outboundOf(
        compileConfig(
          profileWith(poolOf(SelectorType.auto)),
          nodes,
          options: const CompileOptions(probeUrl: globalUrl),
        ),
        '池',
      );
      expect(out['url'], globalUrl);
    });

    test('invalid pool URL falls back to global and validate warns', () {
      final ExitPool pool = poolOf(SelectorType.auto, url: 'not a url');
      final Map<String, dynamic> out = outboundOf(
        compileConfig(profileWith(pool), nodes,
            options: const CompileOptions(probeUrl: globalUrl)),
        '池',
      );
      expect(out['url'], globalUrl);
      final List<CompileIssue> issues = validateCompileInputs(
        profileWith(pool),
        nodes,
        options: const CompileOptions(probeUrl: globalUrl),
      );
      final CompileIssue issue =
          issues.firstWhere((i) => i.code == 'pool_probe_url_invalid');
      expect(issue.subjectId, 'p');
      expect(issue.message, contains('改用全局测速网址'));
      // A valid pool URL produces no such warning, even when the
      // global one is malformed (pool wins over the fallback).
      final List<CompileIssue> okIssues = validateCompileInputs(
        profileWith(poolOf(SelectorType.auto, url: poolUrl)),
        nodes,
        options: const CompileOptions(probeUrl: 'not a url'),
      );
      expect(okIssues.any((i) => i.code == 'pool_probe_url_invalid'), isFalse);
      final Map<String, dynamic> rescued = outboundOf(
        compileConfig(
          profileWith(poolOf(SelectorType.auto, url: poolUrl)),
          nodes,
          options: const CompileOptions(probeUrl: 'not a url'),
        ),
        '池',
      );
      expect(rescued['url'], poolUrl);
    });

    test('migrated clone pool inherits the pool URL', () {
      final ExitPool pool = ExitPool(
        id: 'p',
        name: '池',
        includeAll: true,
        selectorType: SelectorType.manual,
        selectedNodeId: 'a',
        urltestUrl: poolUrl,
      );
      final FlowPolicy policy = FlowPolicy(
        id: 'pol',
        name: '策略',
        flowClass: FlowClass(id: 'fc', name: '全部'),
        poolId: 'p',
        selectorType: SelectorType.smart,
      );
      final Map<String, dynamic> config = compileConfig(
        migrateProfileSimpleGroups(
            profileWith(pool, policies: <FlowPolicy>[policy])),
        nodes,
        options: const CompileOptions(probeUrl: globalUrl),
      );
      final Map<String, dynamic> clone = outboundOf(config, '策略');
      expect(clone['type'], 'urltest');
      expect(clone['url'], poolUrl);
    });
  });

  group('parsers', () {
    test('clash group url becomes pool urltestUrl; interval/tolerance ignored',
        () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw
proxy-groups:
  - name: Proxy
    type: url-test
    url: $poolUrl
    interval: 60
    tolerance: 20
    proxies: [HK 01]
  - name: Plain
    type: select
    proxies: [HK 01]
rules:
  - MATCH,Proxy
''');
      final ImportOutcome outcome =
          applyImportMode(parsed, ImportMode.nodesAndPolicies);
      final ExitPool proxy =
          outcome.profile.pools.firstWhere((p) => p.name == 'Proxy');
      expect(proxy.urltestUrl, poolUrl);
      expect(proxy.toJson().containsKey('urltestIntervalSeconds'), isFalse);
      expect(proxy.toJson().containsKey('urltestToleranceMs'), isFalse);
      final ExitPool plain =
          outcome.profile.pools.firstWhere((p) => p.name == 'Plain');
      expect(plain.urltestUrl, isNull);
    });

    test('sing-box urltest url becomes pool urltestUrl', () {
      final ParseResult parsed = parseSubscription('''
{
  "outbounds": [
    {"type": "urltest", "tag": "Proxy", "outbounds": ["HK 01"],
     "url": "$poolUrl", "interval": "1m", "tolerance": 20},
    {"type": "trojan", "tag": "HK 01", "server": "hk.example.com",
     "server_port": 443, "password": "pw",
     "tls": {"enabled": true, "server_name": "hk.example.com"}},
    {"type": "direct", "tag": "direct"}
  ],
  "route": {"final": "Proxy"}
}
''');
      final ImportOutcome outcome =
          applyImportMode(parsed, ImportMode.nodesAndPolicies);
      final ExitPool proxy =
          outcome.profile.pools.firstWhere((p) => p.name == 'Proxy');
      expect(proxy.urltestUrl, poolUrl);
      expect(proxy.selectorType, SelectorType.auto);
    });

    test('nodes+pools import carries the URL into the local profile', () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw
proxy-groups:
  - name: Proxy
    type: url-test
    url: $poolUrl
    proxies: [HK 01]
rules:
  - MATCH,Proxy
''');
      final ImportOutcome outcome = applyImportMode(
        parsed,
        ImportMode.nodesAndPools,
        presetProfile: minimalProfile(),
        sourceSubscriptionId: 'sub1',
      );
      // minimalProfile already has a built-in 'Proxy' pool, so
      // the imported group lands suffixed; find it by source.
      final ExitPool proxy = outcome.profile.pools
          .firstWhere((p) => p.sourceSubscriptionId == 'sub1');
      expect(proxy.urltestUrl, poolUrl);
      // Re-import from the same subscription replaces in place
      // and the provider URL still lands on the kept pool id.
      final ImportOutcome again = applyImportMode(
        parsed,
        ImportMode.nodesAndPools,
        presetProfile: outcome.profile,
        sourceSubscriptionId: 'sub1',
      );
      final List<ExitPool> proxies = again.profile.pools
          .where((p) => p.sourceSubscriptionId == 'sub1')
          .toList();
      expect(proxies, hasLength(1));
      expect(proxies.single.id, proxy.id);
      expect(proxies.single.urltestUrl, poolUrl);
    });
  });

  group('presets', () {
    test('inheritPoolMembership carries the URL; customized check sees it', () {
      final ExitPool source = ExitPool(
        id: kFallbackPoolId,
        name: 'Proxy',
        includeAll: true,
        urltestUrl: poolUrl,
      );
      final ExitPool inherited =
          inheritPoolMembership(source, id: kAiPoolId, name: 'AI池');
      expect(inherited.urltestUrl, poolUrl);
      // A built-in pool differing only by its own URL counts as
      // customized, so scene switches stash it instead of
      // dropping the edit.
      final ExitPool builtin = builtinPoolById(kAiPoolId)!;
      expect(isCustomizedBuiltinPool(builtin), isFalse);
      expect(
        isCustomizedBuiltinPool(builtin.copyWith(urltestUrl: poolUrl)),
        isTrue,
      );
    });
  });

  group('save-time reachability check (real request)', () {
    late HttpServer server;
    late String base;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((HttpRequest request) {
        request.response.statusCode = switch (request.uri.path) {
          '/ok' => 204,
          '/redirect' => 302,
          _ => 500,
        };
        if (request.uri.path == '/redirect') {
          request.response.headers.set(HttpHeaders.locationHeader, '/ok');
        }
        request.response.close();
      });
    });

    tearDown(() => server.close(force: true));

    test('204 and redirect-to-204 are reachable; 500 is not', () async {
      expect((await checkProbeUrlReachable('$base/ok')).ok, isTrue);
      expect((await checkProbeUrlReachable('$base/redirect')).ok, isTrue);
      final ProbeUrlCheckResult bad = await checkProbeUrlReachable('$base/bad');
      expect(bad.ok, isFalse);
      expect(bad.error, 'HTTP 500');
    });

    test('malformed URL and dead port fail with a reason', () async {
      final ProbeUrlCheckResult malformed =
          await checkProbeUrlReachable('not a url');
      expect(malformed.ok, isFalse);
      expect(malformed.error, contains('格式不对'));
      // Bind then release a port so nothing listens there.
      final HttpServer dead =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final int deadPort = dead.port;
      await dead.close();
      final ProbeUrlCheckResult refused = await checkProbeUrlReachable(
        'http://127.0.0.1:$deadPort/generate_204',
        timeout: const Duration(seconds: 3),
      );
      expect(refused.ok, isFalse);
      expect(refused.error, isNotNull);
    });
  });

  group('template overwrite sync', () {
    test('overwrite mirrors into template profile, base untouched', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-probe-url-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      c.updateSettings((AppSettings s) => s.probeUrl = globalUrl);
      final RoutingProfile imported = profileWith(
        ExitPool(id: 'pool-proxy', name: 'Proxy', urltestUrl: poolUrl),
      );
      c.replaceState(StoredState(
        settings: c.settings,
        activeProfile: imported.clone(),
        subscriptionTemplates: <SubscriptionTemplate>[
          SubscriptionTemplate(
            id: 'sub-template-sub1',
            subscriptionId: 'sub1',
            name: '机场',
            profile: imported.clone(),
            baseProfile: imported.clone(),
          ),
        ],
      ));
      final int rewritten =
          c.syncProbeUrlOverwriteToTemplates(<String>{'pool-proxy'});
      expect(rewritten, 1);
      final SubscriptionTemplate template = c.subscriptionTemplates.single;
      expect(template.profile.pools.single.urltestUrl, globalUrl);
      // Merge base stays the provider payload: the overwrite
      // reads as a user edit on the next three-way merge.
      expect(template.baseProfile!.pools.single.urltestUrl, poolUrl);
      // Idempotent: already-global pools are not rewritten.
      expect(c.syncProbeUrlOverwriteToTemplates(<String>{'pool-proxy'}), 0);
      expect(c.syncProbeUrlOverwriteToTemplates(const <String>{}), 0);
    });
  });
}
