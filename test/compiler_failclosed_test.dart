/// Fail-closed compiler / ruleset-security regression tests:
/// empty exit pools reject (never silent direct, foreign DNS
/// never direct), per-app include-empty refuses, config precheck,
/// QUIC sniff forcing, DoT 853 block, ShadowTLS detour survival,
/// rule-set tag/path sanitization, corrupt-cache repair and the
/// download-merge callback.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_sources.dart';
import 'package:skylane/core/ruleset_updater.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(String id, {Map<String, dynamic>? options}) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      options: options,
    );

List<Map<String, dynamic>> _rules(Map<String, dynamic> config) =>
    ((config['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

List<Map<String, dynamic>> _outbounds(Map<String, dynamic> config) =>
    (config['outbounds'] as List).cast<Map<String, dynamic>>();

RoutingProfile _profile({
  List<ExitPool>? pools,
  List<FlowPolicy>? policies,
  String? finalPoolId,
  bool blockQuic = false,
  List<RuleSetRef>? ruleSets,
  List<CustomRule>? customRules,
}) =>
    RoutingProfile(
      id: 'p',
      name: 'p',
      pools: pools ??
          <ExitPool>[
            ExitPool(id: 'empty', name: 'EmptyPool'),
            ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>['n1']),
          ],
      policies: policies ??
          <FlowPolicy>[
            FlowPolicy(
              id: 'pol-empty',
              name: 'empty-pol',
              flowClass: FlowClass(
                id: 'c1',
                name: 'c1',
                domainSuffixes: <String>['empty.example'],
              ),
              poolId: 'empty',
            ),
          ],
      finalPoolId: finalPoolId ?? 'good',
      blockQuic: blockQuic,
      ruleSets: ruleSets,
      customRules: customRules,
    );

void main() {
  group('empty exit pool fails closed', () {
    test('policy to empty pool rejects, warning is structured', () {
      final CompileResult result =
          compileConfigWithWarnings(_profile(), <ProxyNode>[_node('n1')]);
      final Map<String, dynamic> rule =
          _rules(result.config).firstWhere((r) => r['domain_suffix'] != null);
      expect(rule['action'], 'reject');
      expect(rule.containsKey('outbound'), isFalse);
      expect(
        result.warnings.map((w) => w.code),
        containsAll(<String>['empty_exit_pool', 'policy_pool_empty']),
      );
      // Empty pool placeholder is a selector, never urltest:
      // latency sweeps must not measure direct as its exit.
      final Map<String, dynamic> pool =
          _outbounds(result.config).firstWhere((o) => o['tag'] == 'EmptyPool');
      expect(pool['type'], 'selector');
    });

    test('explicit fallback still carries traffic', () {
      final RoutingProfile profile = _profile(policies: <FlowPolicy>[
        FlowPolicy(
          id: 'a',
          name: 'a',
          flowClass: FlowClass(
              id: 'ca', name: 'a', domainSuffixes: <String>['a.example']),
          poolId: 'empty',
          fallbackPoolId: 'good',
        ),
        FlowPolicy(
          id: 'b',
          name: 'b',
          flowClass: FlowClass(
              id: 'cb', name: 'b', domainSuffixes: <String>['b.example']),
          poolId: 'empty',
          fallbackDirect: true,
        ),
      ]);
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('n1')]);
      final Map<String, Object?> bySuffix = <String, Object?>{
        for (final Map<String, dynamic> r in _rules(config))
          if (r['domain_suffix'] is List)
            (r['domain_suffix'] as List).first.toString(): r['outbound'],
      };
      expect(bySuffix['a.example'], 'GoodPool');
      expect(bySuffix['b.example'], 'direct');
    });

    test('empty final pool: match-all reject, foreign DNS refused', () {
      final CompileResult result = compileConfigWithWarnings(
        recommendedProfile(),
        const <ProxyNode>[],
      );
      final List<Map<String, dynamic>> rules = _rules(result.config);
      // Trailing match-all reject (no matcher keys).
      expect(rules.last['action'], 'reject');
      expect(rules.last.containsKey('outbound'), isFalse);
      final Map<String, dynamic> dns =
          result.config['dns'] as Map<String, dynamic>;
      final List<Map<String, dynamic>> servers =
          (dns['servers'] as List).cast<Map<String, dynamic>>();
      final Map<String, dynamic> remote =
          servers.firstWhere((s) => s['tag'] == 'dns-remote');
      expect(remote.containsKey('detour'), isFalse,
          reason: 'foreign DNS must not detour to the empty pool');
      final List<Map<String, dynamic>> dnsRules =
          (dns['rules'] as List).cast<Map<String, dynamic>>();
      expect(dnsRules.last['action'], 'reject');
      // No fallback-filter probing of unclassified names either.
      expect(dnsRules.any((r) => r['action'] == 'evaluate'), isFalse);
      expect(result.warnings.map((w) => w.code), contains('final_pool_empty'));
    });

    test('custom proxy rule rejects with no final exit', () {
      final RoutingProfile profile = _profile(
        finalPoolId: 'empty',
        customRules: <CustomRule>[
          const CustomRule(id: 'r1', value: 'x.example'),
        ],
      );
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('n1')]);
      final Map<String, dynamic> rule = _rules(config).firstWhere(
          (r) => (r['domain_suffix'] as List?)?.contains('x.example') == true);
      expect(rule['action'], 'reject');
    });
  });

  group('per-app include fail closed', () {
    test('include with only invalid packages emits sentinel + error', () {
      const CompileOptions options = CompileOptions(
        perAppMode: 'include',
        perAppPackages: <String>['', '  ', 'not a package', '../x'],
      );
      expect(options.perAppIncludeEmpty, isTrue);
      final Map<String, dynamic> config =
          compileConfig(_profile(), <ProxyNode>[_node('n1')], options: options);
      final Map<String, dynamic> tun = (config['inbounds'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((i) => i['tag'] == kTunInTag);
      expect(tun['include_package'], <String>[kPerAppIncludeEmptySentinel]);
      final List<CompileIssue> issues = validateCompileInputs(
          _profile(), <ProxyNode>[_node('n1')],
          options: options);
      expect(
        issues.any((i) => i.isError && i.code == 'per_app_include_empty'),
        isTrue,
      );
    });

    test('include with a valid package passes through', () {
      const CompileOptions options = CompileOptions(
        perAppMode: 'include',
        perAppPackages: <String>['com.example.app', 'com.example.app'],
      );
      expect(options.effectivePerAppPackages, <String>['com.example.app']);
      expect(options.perAppIncludeEmpty, isFalse);
    });
  });

  group('validateCompileInputs precheck', () {
    test('empty uuid / password, bad CIDR, dangling references', () {
      final RoutingProfile profile = _profile(
        // Bad nodes are chain hops (referenced): unreferenced or
        // isolatable bad nodes are pruned with a warning instead
        // of erroring, covered by structure_batch_test.
        pools: <ExitPool>[
          ExitPool(
            id: 'good',
            name: 'GoodPool',
            nodeIds: <String>['bad-uuid', 'bad-uuid2', 'no-pw'],
            chainNodeIds: <String>['bad-uuid', 'bad-uuid2', 'no-pw'],
          ),
        ],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'pol',
            name: 'pol',
            flowClass: FlowClass(
              id: 'c',
              name: 'c',
              ipCidrs: <String>['999.1.1.0/24', '10.0.0.0/33', '::1/129'],
              ruleSetTags: <String>['geosite-missing'],
            ),
            poolId: 'no-such-pool',
          ),
        ],
        finalPoolId: 'no-such-final',
      );
      final List<ProxyNode> nodes = <ProxyNode>[
        ProxyNode(
          id: 'bad-uuid',
          name: 'bad-uuid',
          protocol: ProxyProtocol.vless,
          server: 'x.example.com',
          port: 443,
          uuid: '',
        ),
        ProxyNode(
          id: 'bad-uuid2',
          name: 'bad-uuid2',
          protocol: ProxyProtocol.vmess,
          server: 'x.example.com',
          port: 443,
          uuid: 'not-a-uuid',
        ),
        ProxyNode(
          id: 'no-pw',
          name: 'no-pw',
          protocol: ProxyProtocol.trojan,
          server: 'x.example.com',
          port: 443,
        ),
      ];
      final List<CompileIssue> issues = validateCompileInputs(profile, nodes);
      final Set<String> errorCodes =
          issues.where((i) => i.isError).map((i) => i.code).toSet();
      expect(
        errorCodes,
        containsAll(<String>{
          'node_uuid_empty',
          'node_uuid_invalid',
          'node_password_empty',
          'policy_cidr_invalid',
          'final_pool_missing',
        }),
      );
      final Set<String> warnCodes =
          issues.where((i) => !i.isError).map((i) => i.code).toSet();
      expect(
        warnCodes,
        containsAll(<String>{'policy_pool_missing', 'policy_ruleset_missing'}),
      );
    });

    test('healthy profile has no errors; CIDR validator edges', () {
      final List<CompileIssue> issues =
          validateCompileInputs(_profile(), <ProxyNode>[_node('n1')]);
      expect(issues.where((i) => i.isError), isEmpty);
      expect(isValidCidr('10.0.0.0/8'), isTrue);
      expect(isValidCidr('::1/128'), isTrue);
      expect(isValidCidr('fe80::1%wlan0/64'), isFalse);
      expect(isValidCidr('1.2.3.4', allowBareIp: true), isTrue);
      expect(isValidCidr('1.2.3.4'), isFalse);
      expect(isValidIpAddress('::ffff:1.2.3.4'), isTrue);
      expect(isValidIpAddress('1:2:3:4:5:6:7:8:9'), isFalse);
    });
  });

  group('QUIC / DoT guards', () {
    test('blockQuic forces sniff even when sniff switch is off', () {
      final Map<String, dynamic> config = compileConfig(
        _profile(blockQuic: true),
        <ProxyNode>[_node('n1')],
        options: const CompileOptions(sniffEnabled: false),
      );
      expect(_rules(config).first['action'], 'sniff');
      expect(
        _rules(config).any((r) =>
            r['action'] == 'reject' &&
            (r['protocol'] as List?)?.contains('quic') == true),
        isTrue,
      );
    });

    test('port 853 rejected before private-IP direct', () {
      final Map<String, dynamic> config =
          compileConfig(_profile(), <ProxyNode>[_node('n1')]);
      final List<Map<String, dynamic>> rules = _rules(config);
      final int dot =
          rules.indexWhere((r) => (r['port'] as List?)?.contains(853) == true);
      final int privateDirect =
          rules.indexWhere((r) => r['ip_is_private'] == true);
      expect(dot, greaterThanOrEqualTo(0));
      expect(rules[dot]['action'], 'reject');
      expect(dot, lessThan(privateDirect));
      // DNS leak protection off removes it with the other guards.
      final Map<String, dynamic> off = compileConfig(
        _profile(),
        <ProxyNode>[_node('n1')],
        options: const CompileOptions(dnsLeakProtection: false),
      );
      expect(
        _rules(off).any((r) => (r['port'] as List?)?.contains(853) == true),
        isFalse,
      );
    });
  });

  group('ShadowTLS detour survival', () {
    ProxyNode ssNode(String id) => ProxyNode(
          id: id,
          name: id,
          protocol: ProxyProtocol.shadowsocks,
          server: '$id.example.com',
          port: 8443,
          password: 'pw',
          method: 'aes-256-gcm',
          options: <String, dynamic>{
            'shadowTlsHost': 'www.microsoft.com',
            'shadowTlsPassword': 'stpw',
            'shadowTlsVersion': 3,
          },
        );

    test('global front detour lands on shadowtls companion', () {
      final Map<String, dynamic> config = compileConfig(
        // ss1 must be a pool member: unreferenced nodes are
        // pruned from the config entirely.
        _profile(
          pools: <ExitPool>[
            ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>['ss1']),
          ],
          policies: <FlowPolicy>[],
        ),
        <ProxyNode>[ssNode('ss1'), _node('n1')],
        detourByNodeId: <String, String>{'ss1': 'n1'},
      );
      final List<Map<String, dynamic>> outbounds = _outbounds(config);
      final Map<String, dynamic> ss =
          outbounds.firstWhere((o) => o['tag'] == 'ss1');
      expect(ss['detour'], 'ss1·shadowtls');
      final Map<String, dynamic> st =
          outbounds.firstWhere((o) => o['tag'] == 'ss1·shadowtls');
      expect(st['type'], 'shadowtls');
      expect(st['detour'], 'n1');
    });

    test('chain hop keeps shadowtls layer', () {
      final RoutingProfile profile = _profile(pools: <ExitPool>[
        ExitPool(
          id: 'chain',
          name: 'ChainPool',
          nodeIds: <String>['n1', 'ss1'],
          chainNodeIds: <String>['n1', 'ss1'],
        ),
      ], finalPoolId: 'chain');
      final Map<String, dynamic> config =
          compileConfig(profile, <ProxyNode>[_node('n1'), ssNode('ss1')]);
      final List<Map<String, dynamic>> outbounds = _outbounds(config);
      final Map<String, dynamic> hop2 =
          outbounds.firstWhere((o) => o['tag'] == 'ChainPool链路2');
      expect(hop2['detour'], 'ChainPool链路2·shadowtls');
      final Map<String, dynamic> st =
          outbounds.firstWhere((o) => o['tag'] == 'ChainPool链路2·shadowtls');
      expect(st['detour'], 'ChainPool链路1');
    });
  });

  group('rule-set tag/path security', () {
    test('tag sanitization blocks traversal, safe tags unchanged', () {
      expect(sanitizeRulesetTagForFile('geosite-cn@metacubex'),
          'geosite-cn@metacubex');
      final String hostile = sanitizeRulesetTagForFile('../../etc/passwd');
      expect(hostile.contains('/'), isFalse);
      expect(hostile.startsWith('.'), isFalse);
      expect(sanitizeRulesetTagForFile('a/b'),
          isNot(sanitizeRulesetTagForFile('a_b')));
      expect(isPathInsideDirectory('/cache/x.srs', '/cache'), isTrue);
      expect(isPathInsideDirectory('/cache/../secret', '/cache'), isFalse);
      expect(isPathInsideDirectory('/cache', '/cache'), isFalse);
    });

    test('compiler drops path outside cache dir, omits local-only set', () {
      final RoutingProfile profile = _profile(ruleSets: <RuleSetRef>[
        const RuleSetRef(
          tag: 'geosite-cn',
          url: 'https://example.com/cn.srs',
          path: '/data/other/secret.srs',
        ),
        const RuleSetRef(tag: 'local-only', path: '/etc/passwd'),
      ]);
      final CompileResult result = compileConfigWithWarnings(
        profile,
        <ProxyNode>[_node('n1')],
        options: const CompileOptions(rulesetCacheDirectory: '/cache'),
      );
      final List<Map<String, dynamic>> sets =
          ((result.config['route'] as Map)['rule_set'] as List)
              .cast<Map<String, dynamic>>();
      expect(sets.map((s) => s['tag']), <String>['geosite-cn']);
      expect(sets.single['type'], 'remote');
      expect(result.warnings.map((w) => w.code),
          contains('ruleset_path_outside_cache'));
    });

    test('imported ref drops path and cache metadata', () {
      const RuleSetRef imported = RuleSetRef(
        tag: 'geosite-cn',
        url: 'https://example.com/cn.srs',
        path: '/data/other/cn.srs',
        version: 'v1',
        sizeBytes: 123,
      );
      final RuleSetRef clean = sanitizeImportedRulesetRef(imported);
      expect(clean.path, isNull);
      expect(clean.version, isNull);
      expect(clean.url, imported.url);
    });
  });

  group('ruleset cache health / repair / merge', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane_rs_test');
    });
    tearDown(() async {
      await dir.deleteTemp();
    });

    test('corrupt cache detected and cleared, outside path untouched',
        () async {
      final LocalRulesetUpdater updater =
          LocalRulesetUpdater(directoryPath: dir.path);
      final File cached = File('${dir.path}/geosite-cn.srs');
      // SRS magic but truncated body: magic-only checks pass this.
      await cached.writeAsBytes(<int>[0x53, 0x52, 0x53, 0x01, 0x00, 0x01]);
      final RuleSetRef ref = RuleSetRef(
        tag: 'geosite-cn',
        url: 'https://example.com/cn.srs',
        path: cached.path,
      );
      final RulesetCacheCheck check = await updater.checkCached(ref);
      expect(check.health, RulesetCacheHealth.corrupt);
      final RuleSetRef cleared = await updater.clearUnusableCache(ref);
      expect(cleared.path, isNull);
      expect(cleared.lastError, isNotNull);
      expect(await cached.exists(), isFalse);

      final File outside = File('${dir.parent.path}/outside_keep.srs');
      await outside.writeAsBytes(<int>[1, 2, 3]);
      addTearDown(() async {
        if (await outside.exists()) await outside.delete();
      });
      final RuleSetRef hostile = RuleSetRef(
        tag: 'x',
        url: 'https://example.com/x.srs',
        path: outside.path,
      );
      expect((await updater.checkCached(hostile)).health,
          RulesetCacheHealth.outsideCacheDir);
      await updater.clearUnusableCache(hostile);
      expect(await outside.exists(), isTrue,
          reason: 'never delete outside the cache directory');
    });

    test('atomicReplace refuses corrupt srs, sanitizes hostile tag', () async {
      final LocalRulesetUpdater updater =
          LocalRulesetUpdater(directoryPath: dir.path);
      await expectLater(
        updater.atomicReplace(
          const RuleSetRef(tag: 'geosite-cn'),
          <int>[0x53, 0x52, 0x53, 0x01, 0x00, 0x01],
        ),
        throwsFormatException,
      );
      final RuleSetRef stored = await updater.atomicReplace(
        const RuleSetRef(tag: '../../evil', format: 'source'),
        utf8.encode(jsonEncode(<String, dynamic>{
          'version': 1,
          'rules': <Map<String, dynamic>>[
            <String, dynamic>{
              'domain_suffix': <String>['example.com'],
            },
          ],
        })),
      );
      expect(isPathInsideDirectory(stored.path!, dir.path), isTrue);
      expect(await File(stored.path!).exists(), isTrue);
    });

    test('updateAll onMerged receives merged refs; merge keeps order',
        () async {
      final HttpRulesetUpdater updater =
          HttpRulesetUpdater(directoryPath: dir.path);
      const List<RuleSetRef> refs = <RuleSetRef>[
        RuleSetRef(tag: 'local-a', path: '/cache/a.srs'),
        RuleSetRef(tag: 'local-b', path: '/cache/b.srs'),
      ];
      List<RuleSetRef>? merged;
      final List<RulesetUpdateResult> results = await updater.updateAll(
        refs,
        onMerged: (results, mergedRefs) => merged = mergedRefs,
      );
      expect(results, hasLength(2));
      expect(merged!.map((r) => r.tag), <String>['local-a', 'local-b']);
      // Results for tags removed mid-download are not resurrected.
      final List<RuleSetRef> afterRemoval = mergeRulesetResults(
        <RuleSetRef>[refs.first],
        <RulesetUpdateResult>[
          const RulesetUpdateResult(
            ref: RuleSetRef(tag: 'local-b', path: '/cache/b2.srs'),
            updated: true,
          ),
        ],
      );
      expect(afterRemoval.map((r) => r.tag), <String>['local-a']);
    });

    test('bundled installer rejects traversal manifest entries', () async {
      final Map<String, dynamic> manifest = <String, dynamic>{
        'generatedAt': '2026-12-29T00:00:00Z',
        'source': 'sagernet',
        'sets': <Map<String, dynamic>>[
          <String, dynamic>{
            'tag': '../../evil',
            'file': '../evil.srs',
            'url': 'https://example.com/evil.srs',
            'size': 5,
            'sha256': 'x',
          },
        ],
      };
      final List<BundledInstallResult> results = await installBundledRulesets(
        directoryPath: dir.path,
        loadAsset: (key) async {
          if (key.endsWith('manifest.json')) {
            return utf8.encode(jsonEncode(manifest));
          }
          throw StateError('must not load traversal asset');
        },
      );
      expect(results.single.status, BundledInstallStatus.failed);
      expect(isPathInsideDirectory(results.single.path, dir.path), isTrue);
    });
  });
}
