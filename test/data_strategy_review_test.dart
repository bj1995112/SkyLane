/// Data / subscription / strategy review batch: schema gate +
/// migration + rotating backups + salvage/heal notices,
/// transactional import/update with pool source replacement
/// and three-way strategy merge, fetch/parse bounds,
/// credential-safe errors, faithful-or-skip policy mapping,
/// same-name nodes, simulator honesty, field preservation,
/// scenario snapshot durability.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_match.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/share_link.dart';
import 'package:skylane/data/subscription_service.dart';
import 'package:skylane/data/webdav_sync.dart';

String clashYaml({
  String groupName = 'Proxy',
  List<String> rules = const <String>['MATCH,Proxy'],
  String extraProxies = '',
  String extraGroups = '',
}) =>
    '''
proxies:
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw-hk
  - name: JP 01
    type: trojan
    server: jp.example.com
    port: 443
    password: pw-jp
$extraProxies
proxy-groups:
  - name: $groupName
    type: select
    proxies: [HK 01, JP 01]
$extraGroups
rules:
${rules.map((String r) => '  - $r').join('\n')}
''';

class _FakeFetcher extends SubscriptionFetcher {
  _FakeFetcher(this.bodies, {this.onFetch});

  final List<String> bodies;
  final void Function(int call)? onFetch;
  int calls = 0;

  @override
  Future<FetchedSubscription> fetch(
    String url, {
    String? userAgent,
    ImportFormatChoice format = ImportFormatChoice.auto,
    String? proxy,
  }) async {
    final int call = calls++;
    onFetch?.call(call);
    final String body = bodies[call < bodies.length ? call : bodies.length - 1];
    return FetchedSubscription(body: body, effectiveFormat: format);
  }
}

Future<Directory> _tempDir() =>
    Directory.systemTemp.createTemp('skylane-review-');

void main() {
  group('1. schema gate, migration, backups, salvage, heal', () {
    test('v0 and v1 documents migrate up the chain', () async {
      final Directory dir = await _tempDir();
      final File file = File('${dir.path}/skylane_state.json');
      await file.writeAsString(jsonEncode(<String, dynamic>{
        'subscriptions': <dynamic>[],
        'settings': <String, dynamic>{'themeMode': 'dark'},
      }));
      StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.migratedFromVersion, 0);
      expect(loaded.loadNotices.join(), contains('迁移'));
      expect(loaded.settings.themeMode, 'dark');
      expect(loaded.toJson()['schemaVersion'], StoredState.schemaVersion);

      await file.writeAsString(jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'subscriptions': <dynamic>[],
        'settings': <String, dynamic>{},
      }));
      loaded = await AppStore(directory: dir).load();
      expect(loaded.migratedFromVersion, 1);
      expect(loaded.importedProfileBases, isEmpty);
    });

    test('future schema is refused untouched and saves are blocked', () async {
      final Directory dir = await _tempDir();
      final File file = File('${dir.path}/skylane_state.json');
      const String future = '{"schemaVersion": 99, "subscriptions": []}';
      await file.writeAsString(future);
      final AppStore store = AppStore(directory: dir);
      final StoredState loaded = await store.load();
      expect(loaded.loadBlockedReason, isNotNull);
      expect(loaded.loadNotices.join(), contains('不会覆盖'));
      await expectLater(store.save(loaded), throwsStateError);
      expect(await file.readAsString(), future);
    });

    test('two rotating backup generations and corrupt-main recovery', () async {
      final Directory dir = await _tempDir();
      final AppStore store = AppStore(directory: dir);
      for (final String theme in <String>['light', 'dark', 'system']) {
        await store.save(StoredState(
          settings: AppSettings(themeMode: theme),
        ));
      }
      final File main = File('${dir.path}/skylane_state.json');
      expect(File('${main.path}.bak.1').existsSync(), isTrue);
      expect(File('${main.path}.bak.2').existsSync(), isTrue);
      // bak.1 = previous generation (dark), bak.2 = light.
      Map<String, dynamic> read(File f) =>
          (jsonDecode(f.readAsStringSync()) as Map).cast<String, dynamic>();
      expect(read(File('${main.path}.bak.1'))['settings']['themeMode'], 'dark');
      expect(
          read(File('${main.path}.bak.2'))['settings']['themeMode'], 'light');
      await main.writeAsString('not json{{{');
      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.settings.themeMode, 'dark');
      expect(loaded.loadNotices.join(), contains('备份恢复'));
    });

    test('salvage drops only the broken section and says so', () async {
      final Directory dir = await _tempDir();
      final File file = File('${dir.path}/skylane_state.json');
      await file.writeAsString(jsonEncode(<String, dynamic>{
        'schemaVersion': StoredState.schemaVersion,
        'subscriptions': <dynamic>[],
        'settings': <String, dynamic>{'themeMode': 'dark'},
        // customThemeSeed as a string breaks AppSettings parsing;
        // settings is last in expendability, so everything before
        // it that exists is dropped first, then settings.
        'activeProfile': <String, dynamic>{'id': 'p', 'name': 'P'},
      }));
      // Make activeProfile itself unparseable: policies not a list
      // of maps is tolerated, so break settings instead and keep
      // a subscription that must survive.
      await file.writeAsString(jsonEncode(<String, dynamic>{
        'schemaVersion': StoredState.schemaVersion,
        'subscriptions': <dynamic>[
          <String, dynamic>{
            'id': 's1',
            'name': 'S',
            'url': 'https://example.com/sub',
            'nodes': <dynamic>[],
          },
        ],
        'settings': <String, dynamic>{'customThemeSeed': 'oops'},
      }));
      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.subscriptions.single.id, 's1');
      expect(loaded.salvagedSections, contains('settings'));
      expect(loaded.loadNotices.join(), contains('舍弃'));
    });

    test('heal over 2000 policies archives the original first', () async {
      final Directory dir = await _tempDir();
      final File file = File('${dir.path}/skylane_state.json');
      final Map<String, dynamic> doc = <String, dynamic>{
        'schemaVersion': StoredState.schemaVersion,
        'subscriptions': <dynamic>[],
        'settings': <String, dynamic>{},
        'activeProfile': <String, dynamic>{
          'id': 'big',
          'name': 'Big',
          'policies': <dynamic>[
            for (int i = 0; i < 2100; i++)
              <String, dynamic>{
                'id': 'pol-$i',
                'name': 'P$i',
                'flowClass': <String, dynamic>{
                  'id': 'cls-$i',
                  'name': 'C$i',
                  'domainSuffixes': <String>['example$i.com'],
                },
                'action': <String, dynamic>{'type': 'direct'},
              },
          ],
          'pools': <dynamic>[],
          'ruleSets': <dynamic>[],
        },
      };
      await file.writeAsString(jsonEncode(doc));
      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.activeProfile!.policies.length, lessThanOrEqualTo(2000));
      expect(loaded.healArchiveName, isNotNull);
      expect(
        File('${dir.path}/${loaded.healArchiveName}').existsSync(),
        isTrue,
      );
      expect(loaded.loadNotices.join(), contains('存档'));
    });

    test('webdav backup schema gate', () {
      expect(
        () => parseBackupJson(jsonEncode(<String, dynamic>{
          'kind': backupKind,
          'version': 1,
          'state': <String, dynamic>{'schemaVersion': 99},
        })),
        throwsA(isA<WebDavException>()),
      );
      final StoredState restored = parseBackupJson(jsonEncode(<String, dynamic>{
        'kind': backupKind,
        'version': 1,
        'state': <String, dynamic>{
          'schemaVersion': 1,
          'subscriptions': <dynamic>[],
          'settings': <String, dynamic>{},
        },
      }));
      expect(restored.subscriptions, isEmpty);
    });
  });

  group('2. transactional import/update', () {
    test('nodes+pools re-import replaces source pools in place', () async {
      final Directory dir = await _tempDir();
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: _FakeFetcher(<String>[clashYaml()]),
      );
      await c.load();
      c.setActiveProfile(defaultProfile());
      final ParseResult parsed = parseSubscription(clashYaml());
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesAndPools,
        fetched: const FetchedSubscription(body: ''),
        parsed: parsed,
      );
      final String subId = c.subscriptions.single.id;
      final int poolsAfterFirst = c.state.activeProfile!.pools.length;
      final ExitPool imported = c.state.activeProfile!.pools
          .firstWhere((ExitPool p) => p.sourceSubscriptionId == subId);
      // Update twice: pool count must not grow.
      await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesAndPools,
      );
      await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesAndPools,
      );
      expect(c.state.activeProfile!.pools.length, poolsAfterFirst);
      final List<ExitPool> sourcePools = c.state.activeProfile!.pools
          .where((ExitPool p) => p.sourceSubscriptionId == subId)
          .toList();
      expect(sourcePools, hasLength(1));
      expect(sourcePools.single.id, imported.id);
      expect(sourcePools.single.nodeIds, hasLength(2));
    });

    test('strategy update three-way merges user edits, snapshots base',
        () async {
      final Directory dir = await _tempDir();
      final String v1 = clashYaml(rules: const <String>[
        'DOMAIN-SUFFIX,example.com,Proxy',
        'DOMAIN-SUFFIX,other.com,DIRECT',
        'MATCH,Proxy',
      ]);
      final String v2 = clashYaml(rules: const <String>[
        'DOMAIN-SUFFIX,example.com,DIRECT',
        'DOMAIN-SUFFIX,other.com,DIRECT',
        'DOMAIN-SUFFIX,new.com,Proxy',
        'MATCH,Proxy',
      ]);
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: _FakeFetcher(<String>[v2]),
      );
      await c.load();
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesAndStrategy,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(v1),
      );
      final String subId = c.subscriptions.single.id;
      expect(c.state.importedProfileBases[subId], isNotNull);
      expect(c.templateOf(subId)!.baseProfile, isNotNull);
      // User edits: rename/disable the first policy, add a pool.
      final RoutingProfile active = c.state.activeProfile!;
      final FlowPolicy first = active.policies.first;
      c.setActiveProfile(active.copyWith(
        policies: <FlowPolicy>[
          first.copyWith(name: '我的规则', enabled: false),
          ...active.policies.skip(1),
        ],
        pools: <ExitPool>[
          ...active.pools,
          ExitPool(id: 'pool-mine', name: '我的池', includeAll: true),
        ],
      ));
      final ImportReport report = await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesAndStrategy,
      );
      final RoutingProfile merged = c.state.activeProfile!;
      final FlowPolicy kept =
          merged.policies.firstWhere((FlowPolicy p) => p.id == first.id);
      expect(kept.name, '我的规则');
      expect(kept.enabled, isFalse);
      expect(
        merged.pools.any((ExitPool p) => p.id == 'pool-mine'),
        isTrue,
      );
      // Provider's new rule arrived.
      expect(
        merged.policies.any(
          (FlowPolicy p) => p.flowClass.domainSuffixes.contains('new.com'),
        ),
        isTrue,
      );
      // Conflict on the first policy was reported, base updated.
      expect(report.warnings.join(), contains('保留你的版本'));
      expect(
        c.state.importedProfileBases[subId]!.policies.any(
          (FlowPolicy p) => p.flowClass.domainSuffixes.contains('new.com'),
        ),
        isTrue,
      );
    });

    test('empty commit throws without mutating state', () async {
      final Directory dir = await _tempDir();
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      final RoutingProfile before = defaultProfile();
      c.setActiveProfile(before);
      expect(
        () => c.commitUrlImport(
          url: 'https://example.com/sub',
          name: 'S',
          scope: ImportScopeNames.nodesAndStrategy,
          fetched: const FetchedSubscription(body: ''),
          parsed: parseSubscription('garbage with no nodes'),
        ),
        throwsA(isA<SubscriptionFetchException>()),
      );
      expect(c.subscriptions, isEmpty);
      expect(identical(c.state.activeProfile, before), isTrue);
      expect(c.state.subscriptionTemplates, isEmpty);
    });

    test('delete during update aborts without resurrecting anything', () async {
      final Directory dir = await _tempDir();
      late AppController c;
      final _FakeFetcher fetcher = _FakeFetcher(
        <String>[clashYaml()],
        onFetch: (int call) {
          // Simulate the user deleting mid-fetch.
          c.deleteSubscription(c.subscriptions.single.id);
        },
      );
      c = AppController(store: AppStore(directory: dir), fetcher: fetcher);
      await c.load();
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesAndStrategy,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(clashYaml()),
      );
      final RoutingProfile? profileAfterDelete = () {
        return null;
      }();
      expect(profileAfterDelete, isNull);
      await expectLater(
        c.updateSubscription(
          c.subscriptions.single,
          scope: ImportScopeNames.nodesAndStrategy,
        ),
        throwsA(isA<SubscriptionFetchException>()),
      );
      expect(c.subscriptions, isEmpty);
      expect(c.state.subscriptionTemplates, isEmpty);
      expect(c.state.metaBySubscriptionId, isEmpty);
      // Active profile fell back at delete time and the aborted
      // update did not reinstall the imported strategy.
      expect(c.state.activeProfile!.id, isNot(startsWith('sub-template-')));
    });

    test('concurrent update of same subscription is rejected, then clears',
        () async {
      final Directory dir = await _tempDir();
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: _FakeFetcher(<String>[clashYaml(), clashYaml()]),
      );
      await c.load();
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesOnly,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(clashYaml()),
      );
      final Future<ImportReport> first = c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
      await expectLater(
        c.updateSubscription(
          c.subscriptions.single,
          scope: ImportScopeNames.nodesOnly,
        ),
        throwsA(isA<SubscriptionFetchException>()),
      );
      await first;
      // Marker cleared: a later update works (not stuck).
      await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
    });
  });

  group('3. fetch and parse bounds', () {
    test('fetch rejects oversized body (declared and streamed)', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) {
        request.response
          ..headers.contentType = ContentType.text
          ..write('x' * 4096)
          ..close();
      });
      final SubscriptionFetcher fetcher = SubscriptionFetcher(maxBytes: 1024);
      await expectLater(
        fetcher.fetch('http://127.0.0.1:${server.port}/sub'),
        throwsA(
          isA<SubscriptionFetchException>()
              .having((e) => e.message, 'message', contains('过大')),
        ),
      );
    });

    test('parse async times out instead of wedging', () async {
      final String big = clashYaml(
        rules: <String>[
          for (int i = 0; i < 4000; i++) 'DOMAIN-SUFFIX,example$i.com,Proxy',
          'MATCH,Proxy',
        ],
      );
      expect(big.length, greaterThan(64 * 1024));
      final ParseResult result = await parseSubscriptionAsync(
        big,
        timeout: const Duration(milliseconds: 1),
      );
      expect(result.nodes, isEmpty);
      expect(result.errors.join(), contains('超时'));
    });

    test('oversized pasted payload is refused before parsing', () {
      final ParseResult result =
          parseSubscription('x' * (maxSubscriptionChars + 1));
      expect(result.nodes, isEmpty);
      expect(result.errors.join(), contains('过大'));
    });
  });

  group('4. credential-safe parse errors', () {
    test('share link errors carry line/protocol/reason, no secret', () {
      const String secret = 'super-secret-password-12345';
      final ParseResult result = parseShareLinks(
        'trojan://$secret@hk.example.com:443#HK\n'
        'vless://@hk.example.com:443#bad\n'
        'ss://not-valid-$secret@hk.example.com:8388#bad2\n',
      );
      expect(result.nodes, hasLength(1));
      final String errors = result.errors.join('\n');
      expect(errors, contains('第 2 行'));
      expect(errors, contains('vless'));
      expect(errors, isNot(contains(secret)));
      expect(errors, isNot(contains('hk.example.com')));
    });

    test('clash node errors carry index/type, no password', () {
      final ParseResult result = parseSubscription('''
proxies:
  - name: Good
    type: trojan
    server: hk.example.com
    port: 443
    password: pw-good
  - name: Bad
    type: trojan
    server: ''
    port: 443
    password: super-secret-pw
''');
      expect(result.nodes, hasLength(1));
      expect(result.errors.join(), contains('第 2 个节点'));
      expect(result.errors.join(), isNot(contains('super-secret-pw')));
    });

    test('sanitize strips urls and key=value secrets', () {
      final String out = sanitizeParseError(
        'failed https://example.com/sub?token=abc123 password=hunter2',
      );
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('hunter2')));
    });
  });

  group('5. faithful-or-skip policy mapping', () {
    ImportOutcome map(String yaml) => applyImportMode(
          parseSubscription(yaml),
          ImportMode.nodesAndPolicies,
        );

    test('unknown target is skipped, never downgraded to direct', () {
      final ImportOutcome outcome = map(clashYaml(rules: const <String>[
        'DOMAIN-SUFFIX,example.com,NoSuchGroup',
        'MATCH,Proxy',
      ]));
      expect(
        outcome.profile.policies.any(
          (FlowPolicy p) => p.flowClass.domainSuffixes.contains('example.com'),
        ),
        isFalse,
      );
      expect(outcome.warnings.join(), contains('未降级为直连'));
      expect(outcome.profile.finalDirect, isFalse);
    });

    test('rules after MATCH are unreachable and ignored', () {
      final ImportOutcome outcome = map(clashYaml(rules: const <String>[
        'MATCH,DIRECT',
        'DOMAIN-SUFFIX,example.com,Proxy',
      ]));
      expect(outcome.profile.finalDirect, isTrue);
      expect(outcome.profile.policies, isEmpty);
      expect(outcome.warnings.join(), contains('不可达'));
    });

    test('MATCH,REJECT-DROP keeps drop method', () {
      final ImportOutcome outcome = map(clashYaml(rules: const <String>[
        'DOMAIN-SUFFIX,example.com,Proxy',
        'MATCH,REJECT-DROP',
      ]));
      final FlowPolicy last = outcome.profile.policies.last;
      expect(last.action.type, FlowActionType.reject);
      expect(last.action.rejectMethod, 'drop');
      expect(last.flowClass.isCatchAll, isTrue);
    });

    test('AND unsatisfiable / OR-list fields skip with warning', () {
      final ImportOutcome outcome = map(clashYaml(rules: const <String>[
        'AND,((DOMAIN,a.example.com),(DOMAIN,b.example.com)),Proxy',
        'AND,((DOMAIN-KEYWORD,foo),(DOMAIN-KEYWORD,bar)),Proxy',
        'AND,((DOMAIN-SUFFIX,example.com),(DST-PORT,443)),Proxy',
        'MATCH,Proxy',
      ]));
      // Only the faithful AND survives.
      expect(outcome.profile.policies, hasLength(1));
      expect(
        outcome.profile.policies.single.flowClass.logic,
        FlowLogic.and,
      );
      expect(outcome.warnings.join(), contains('已跳过'));
    });

    test('unknown group type is skipped, not auto-downgraded', () {
      final ImportOutcome outcome = map(clashYaml(
        rules: const <String>['MATCH,Weird'],
        extraGroups: '''
  - name: Weird
    type: consistent-hashing
    proxies: [HK 01]
''',
      ));
      expect(
        outcome.profile.pools.any((ExitPool p) => p.name == 'Weird'),
        isFalse,
      );
      expect(outcome.warnings.join(), contains('已跳过该组'));
      expect(outcome.profile.finalDirect, isFalse);
    });

    test('sing-box unknown action/field and final reject', () {
      final String json = jsonEncode(<String, dynamic>{
        'outbounds': <dynamic>[
          <String, dynamic>{
            'type': 'trojan',
            'tag': 'HK',
            'server': 'hk.example.com',
            'server_port': 443,
            'password': 'pw',
          },
          <String, dynamic>{
            'type': 'selector',
            'tag': 'Proxy',
            'outbounds': <String>['HK'],
          },
        ],
        'route': <String, dynamic>{
          'rules': <dynamic>[
            <String, dynamic>{
              'domain_suffix': <String>['a.com'],
              'action': 'route-options',
              'outbound': 'Proxy',
            },
            <String, dynamic>{
              'domain_suffix': <String>['b.com'],
              'query_type': <int>[1],
              'outbound': 'Proxy',
            },
            <String, dynamic>{
              'domain_suffix': <String>['c.com'],
              'outbound': 'Missing',
            },
          ],
          'final': 'REJECT',
        },
      });
      final ImportOutcome outcome = applyImportMode(
        parseSubscription(json),
        ImportMode.nodesAndPolicies,
      );
      // Only the final-reject catch-all remains.
      expect(outcome.profile.policies, hasLength(1));
      expect(
        outcome.profile.policies.single.action.type,
        FlowActionType.reject,
      );
      expect(outcome.profile.finalDirect, isFalse);
      expect(outcome.warnings.join(), contains('已跳过'));
    });
  });

  group('6. same-name nodes', () {
    test('same-name distinct nodes all join the pool', () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: HK
    type: trojan
    server: a.example.com
    port: 443
    password: pw-a
  - name: HK
    type: trojan
    server: b.example.com
    port: 443
    password: pw-b
  - name: HK
    type: trojan
    server: a.example.com
    port: 443
    password: pw-c
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK]
rules:
  - MATCH,Proxy
''');
      expect(parsed.nodes, hasLength(3));
      expect(parsed.nodes.map((ProxyNode n) => n.id).toSet(), hasLength(3));
      final ImportOutcome outcome =
          applyImportMode(parsed, ImportMode.nodesAndPolicies);
      final ExitPool pool =
          outcome.profile.pools.firstWhere((ExitPool p) => p.name == 'Proxy');
      expect(pool.nodeIds, hasLength(3));
      expect(pool.nodeIds.toSet(), hasLength(3));
    });
  });

  group('7. simulator honesty', () {
    RoutingProfile profile() => RoutingProfile(
          id: 'p',
          name: 'P',
          pools: <ExitPool>[proxyPool()],
          ruleSets: const <RuleSetRef>[
            RuleSetRef(tag: 'geoip-cn', url: 'https://example.com/cn.srs'),
          ],
          finalPoolId: 'pool-proxy',
        );

    test('FakeIP answers do not decide geoip/private rules', () async {
      final SimOutcome outcome = await simulateCompiledConfig(
        <String, dynamic>{
          'route': <String, dynamic>{
            'rules': <dynamic>[
              <String, dynamic>{
                'ip_is_private': true,
                'outbound': 'direct',
              },
              <String, dynamic>{
                'rule_set': <String>['geoip-cn'],
                'outbound': 'direct',
              },
            ],
            'final': 'pool-proxy',
          },
        },
        profile(),
        const SimInput(
          domain: 'example.com',
          resolvedIps: <String>['198.18.0.5'],
        ),
      );
      expect(outcome.certain, isFalse);
      expect(outcome.hit, isNull);
      expect(outcome.notes.join(), contains('FakeIP'));
      expect(outcome.unknownBefore, isNotEmpty);
    });

    test('unknown matcher field is unknown, not a catch-all hit', () async {
      final SimOutcome outcome = await simulateCompiledConfig(
        <String, dynamic>{
          'route': <String, dynamic>{
            'rules': <dynamic>[
              <String, dynamic>{
                'query_type': <int>[1],
                'outbound': 'direct',
              },
            ],
            'final': 'pool-proxy',
          },
        },
        profile(),
        const SimInput(domain: 'example.com'),
      );
      expect(outcome.hit, isNull);
      expect(outcome.certain, isFalse);
      expect(outcome.steps.single.detail, contains('无法'));
    });

    test('uncached rule-set is reported as such', () async {
      final SimOutcome outcome = await simulateCompiledConfig(
        <String, dynamic>{
          'route': <String, dynamic>{
            'rules': <dynamic>[
              <String, dynamic>{
                'rule_set': <String>['geoip-cn'],
                'outbound': 'direct',
              },
            ],
            'final': 'pool-proxy',
          },
        },
        profile(),
        const SimInput(domain: 'example.com', resolvedIps: <String>[
          '203.0.113.9',
        ]),
      );
      expect(outcome.certain, isFalse);
      expect(outcome.binaryRulesets, contains('geoip-cn'));
      expect(outcome.explain().join(), contains('缓存缺失'));
    });

    test('source rule unknown field is unknown', () {
      final DomainVerdict verdict = matchDomainInSourceRuleset(
        <String, dynamic>{
          'rules': <dynamic>[
            <String, dynamic>{
              'domain_suffix': <String>['example.com'],
              'query_type': <int>[1],
            },
          ],
        },
        'www.example.com',
        'test',
      );
      expect(verdict.verdict, RulesetVerdict.unknown);
    });
  });

  group('8. field preservation', () {
    test('clash dialer-proxy/xhttp/ws headers/cert pin preserved', () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: Front
    type: trojan
    server: front.example.com
    port: 443
    password: pw-front
  - name: X
    type: vless
    server: x.example.com
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
    network: xhttp
    dialer-proxy: Front
    fingerprint: aa:bb:cc
    xhttp-opts:
      path: /xh
      host: cdn.example.com
      mode: stream-up
      headers:
        X-Custom: value1
  - name: W
    type: vless
    server: w.example.com
    port: 443
    uuid: 11111111-2222-3333-4444-555555555556
    network: ws
    ws-opts:
      path: /ws
      headers:
        Host: ws.example.com
        X-Token: abc
''');
      expect(parsed.errors, isEmpty);
      final ProxyNode x =
          parsed.nodes.firstWhere((ProxyNode n) => n.name == 'X');
      expect(x.optionString('dialerProxy'), 'Front');
      expect(x.optionString('transportType'), 'xhttp');
      expect(x.optionString('xhttpMode'), 'stream-up');
      expect((x.options['xhttpHeaders'] as Map)['X-Custom'], 'value1');
      expect(x.optionString('certPinSha256'), 'aa:bb:cc');
      final ProxyNode w =
          parsed.nodes.firstWhere((ProxyNode n) => n.name == 'W');
      expect((w.options['wsHeaders'] as Map)['X-Token'], 'abc');
      expect(w.optionString('wsHost'), 'ws.example.com');
    });

    test('dialer-proxy resolves into a chain detour on import', () async {
      final Directory dir = await _tempDir();
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      final ImportReport? report = c.importFromText(
        '''
proxies:
  - name: Front
    type: trojan
    server: front.example.com
    port: 443
    password: pw-front
  - name: Back
    type: trojan
    server: back.example.com
    port: 443
    password: pw-back
    dialer-proxy: Front
''',
        scope: ImportScopeNames.nodesOnly,
      );
      expect(report, isNotNull);
      final ProxyNode back =
          c.manualNodes.firstWhere((ProxyNode n) => n.name == 'Back');
      final ProxyNode front =
          c.manualNodes.firstWhere((ProxyNode n) => n.name == 'Front');
      expect(c.state.nodeDetours[back.id], front.id);
    });

    test('empty credentials are intercepted, info nodes exempt', () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: NoPw
    type: trojan
    server: a.example.com
    port: 443
  - name: NoUuid
    type: vless
    server: b.example.com
    port: 443
  - name: 剩余流量：100 GB
    type: trojan
    server: c.example.com
    port: 443
  - name: Good
    type: trojan
    server: d.example.com
    port: 443
    password: pw
''');
      expect(
        parsed.nodes.map((ProxyNode n) => n.name),
        containsAll(<String>['剩余流量：100 GB', 'Good']),
      );
      expect(parsed.nodes, hasLength(2));
      expect(parsed.errors.join(), contains('缺少密码'));
      expect(parsed.errors.join(), contains('缺少 UUID'));
    });

    test('reality export round-trips through share link', () {
      final ParseResult parsed = parseSubscription('''
proxies:
  - name: R
    type: vless
    server: r.example.com
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
    tls: true
    servername: www.example.com
    client-fingerprint: chrome
    reality-opts:
      public-key: PUBKEY123
      short-id: ab12
''');
      final ProxyNode node = parsed.nodes.single;
      final String link = shareLinkOf(node);
      expect(link, contains('security=reality'));
      expect(link, contains('pbk=PUBKEY123'));
      expect(link, contains('sid=ab12'));
      final ProxyNode back = parseShareLink(link);
      expect(back.optionString('realityPublicKey'), 'PUBKEY123');
      expect(back.optionString('realityShortId'), 'ab12');
      expect(back.optionString('security'), 'reality');
    });

    test('sing-box detour and cert pin preserved', () {
      final ParseResult parsed = parseSubscription(jsonEncode(<String, dynamic>{
        'outbounds': <dynamic>[
          <String, dynamic>{
            'type': 'trojan',
            'tag': 'T',
            'server': 't.example.com',
            'server_port': 443,
            'password': 'pw',
            'detour': 'Front',
            'tls': <String, dynamic>{
              'enabled': true,
              'server_name': 't.example.com',
              'certificate_public_key_sha256': <String>['pin123'],
            },
          },
        ],
      }));
      final ProxyNode node = parsed.nodes.single;
      expect(node.optionString('dialerProxy'), 'Front');
      expect(node.optionString('certPinSha256'), 'pin123');
    });
  });

  group('9. scenario snapshot durability', () {
    test('durable save is on disk and snapshot is isolated', () async {
      final Directory dir = await _tempDir();
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      final RoutingProfile scene = defaultProfile().copyWith(
        id: 'user-scene-1',
        name: '出差',
      );
      await c.saveUserScenarioDurable(scene);
      final StoredState reloaded = await AppStore(directory: dir).load();
      expect(reloaded.userScenarios.single.name, '出差');
      expect(reloaded.userScenarios.single.id, 'user-scene-1');
      // Mutating the saved object afterwards does not leak into
      // the stored snapshot.
      scene.pools.clear();
      expect(c.userScenarios.single.pools, isNotEmpty);
    });
  });
}
