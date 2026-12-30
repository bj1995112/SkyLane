/// P0-5/6/7 regression batch:
/// - P0-5 unknown import scope is fail-closed (nodes-only),
///   never the full strategy import;
/// - P0-6 state load tries a complete `.bak.1` before
///   salvaging a damaged main file by dropping sections;
/// - P0-7 backup restore deep-validates nested shapes and
///   the confirmation summary/diff shows policy/pool counts.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/subscription_service.dart';
import 'package:skylane/data/webdav_sync.dart';

import 'temp_dir_cleanup.dart';

const String _clashYaml = '''
proxies:
  - name: HK 01
    type: trojan
    server: hk.example.com
    port: 443
    password: pw-hk
proxy-groups:
  - name: Proxy
    type: select
    proxies: [HK 01]
rules:
  - DOMAIN-SUFFIX,example.com,Proxy
  - MATCH,Proxy
''';

class _FakeFetcher extends SubscriptionFetcher {
  _FakeFetcher(this.body);
  final String body;

  @override
  Future<FetchedSubscription> fetch(
    String url, {
    String? userAgent,
    ImportFormatChoice format = ImportFormatChoice.auto,
    String? proxy,
  }) async =>
      FetchedSubscription(body: body, effectiveFormat: format);
}

StoredState _stateWithProfile({
  required String theme,
  int policies = 1,
  int pools = 1,
}) =>
    StoredState(
      subscriptions: <Subscription>[
        Subscription(id: 's1', name: 'S', url: 'https://example.com/sub'),
      ],
      activeProfile: RoutingProfile(
        id: 'p1',
        name: '方案$theme',
        policies: <FlowPolicy>[
          for (int i = 0; i < policies; i++)
            FlowPolicy(
              id: 'pol-$i',
              name: 'P$i',
              flowClass: FlowClass(id: 'cls-$i', name: 'C$i'),
              poolId: 'pool-0',
            ),
        ],
        pools: <ExitPool>[
          for (int i = 0; i < pools; i++)
            ExitPool(id: 'pool-$i', name: '池$i', includeAll: true),
        ],
      ),
      settings: AppSettings(themeMode: theme),
    );

void main() {
  group('P0-5 unknown import scope is fail-closed', () {
    test('normalize / rememberedScope / rememberScope', () async {
      expect(ImportScopeNames.normalize('nodesAndStrategy'),
          ImportScopeNames.nodesAndStrategy);
      expect(ImportScopeNames.normalize('fullStrategyFromFuture'),
          ImportScopeNames.nodesOnly);
      expect(ImportScopeNames.normalize(null), ImportScopeNames.nodesOnly);
      expect(ImportScopeNames.normalize(''), ImportScopeNames.nodesOnly);

      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p05-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      // Persisted unknown values (corrupt / future build) read
      // back as nodes-only, per-subscription and global alike.
      c.state.scopeBySubscriptionId['s1'] = 'everythingV9';
      c.settings
        ..scopeChosenOnce = true
        ..lastImportScope = 'everythingV9';
      expect(c.rememberedScope('s1'), ImportScopeNames.nodesOnly);
      expect(c.rememberedScope(), ImportScopeNames.nodesOnly);
      // Remembering an unknown scope stores nodes-only.
      c.rememberScope('everythingV9', 's2');
      expect(c.state.scopeBySubscriptionId['s2'], ImportScopeNames.nodesOnly);
      c.rememberScope('everythingV9');
      expect(c.settings.lastImportScope, ImportScopeNames.nodesOnly);
    });

    test('text import with unknown scope keeps local profile', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p05-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      c.setActiveProfile(defaultProfile());
      final String profileId = c.state.activeProfile!.id;
      final int policyCount = c.state.activeProfile!.policies.length;

      final ImportReport? report =
          c.importFromText(_clashYaml, scope: 'everythingV9');
      expect(report, isNotNull);
      expect(report!.nodeCount, 1);
      expect(report.warnings.join(), contains('无法识别'));
      expect(report.warnings.join(), contains('仅节点'));
      // Local strategy untouched, no template captured.
      expect(c.state.activeProfile!.id, profileId);
      expect(c.state.activeProfile!.policies.length, policyCount);
      expect(c.state.subscriptionTemplates, isEmpty);
      expect(c.settings.lastImportScope, ImportScopeNames.nodesOnly);
    });

    test('url import + update with unknown scope keep local profile', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p05-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: _FakeFetcher(_clashYaml),
      );
      await c.load();
      c.setActiveProfile(defaultProfile());
      final String profileId = c.state.activeProfile!.id;

      final ImportReport report = c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: 'everythingV9',
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(_clashYaml),
      );
      expect(report.warnings.join(), contains('无法识别'));
      expect(c.state.activeProfile!.id, profileId);
      expect(c.subscriptions.single.lastImportMode, ImportMode.nodesOnly);
      expect(c.rememberedScope(c.subscriptions.single.id),
          ImportScopeNames.nodesOnly);

      final ImportReport updated = await c.updateSubscription(
        c.subscriptions.single,
        scope: 'everythingV9',
      );
      expect(updated.warnings.join(), contains('无法识别'));
      expect(c.state.activeProfile!.id, profileId);
      expect(c.state.subscriptionTemplates, isEmpty);
      expect(c.subscriptions.single.lastImportMode, ImportMode.nodesOnly);
    });

    test('known strategy scope still imports strategy', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p05-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      c.setActiveProfile(defaultProfile());
      c.commitUrlImport(
        url: 'https://example.com/sub',
        name: 'S',
        scope: ImportScopeNames.nodesAndStrategy,
        fetched: const FetchedSubscription(body: ''),
        parsed: parseSubscription(_clashYaml),
      );
      expect(c.state.subscriptionTemplates, hasLength(1));
      expect(
          c.subscriptions.single.lastImportMode, ImportMode.nodesAndPolicies);
    });
  });

  group('P0-6 complete backup before salvage', () {
    test('damaged main section restores whole from bak.1, no salvage',
        () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p06-');
      addTearDown(() => dir.deleteTemp());
      final AppStore store = AppStore(directory: dir);
      // Two saves: bak.1 = first (complete), main = second.
      await store.save(_stateWithProfile(theme: 'dark'));
      await store.save(_stateWithProfile(theme: 'light'));
      // Break main's settings so the tolerant reader would
      // throw and salvage would drop the whole settings
      // section (theme + everything else in it).
      final File main = File('${dir.path}/skylane_state.json');
      final Map<String, dynamic> doc =
          (jsonDecode(await main.readAsString()) as Map)
              .cast<String, dynamic>();
      (doc['settings'] as Map<String, dynamic>)['customThemeSeed'] = 'oops';
      await main.writeAsString(jsonEncode(doc));

      final StoredState loaded = await AppStore(directory: dir).load();
      // Complete bak.1 wins: dark settings intact, nothing dropped.
      expect(loaded.settings.themeMode, 'dark');
      expect(loaded.salvagedSections, isEmpty);
      expect(loaded.restoredFromBackup, isTrue);
      expect(loaded.loadNotices.join(), contains('完整备份恢复'));
      expect(loaded.activeProfile!.policies, hasLength(1));
    });

    test('shape-damaged main (policies not a list) also prefers bak.1',
        () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p06-');
      addTearDown(() => dir.deleteTemp());
      final AppStore store = AppStore(directory: dir);
      await store.save(_stateWithProfile(theme: 'dark', policies: 3));
      await store.save(_stateWithProfile(theme: 'light', policies: 3));
      final File main = File('${dir.path}/skylane_state.json');
      final Map<String, dynamic> doc =
          (jsonDecode(await main.readAsString()) as Map)
              .cast<String, dynamic>();
      // Tolerant reader would silently read this as 0 policies.
      (doc['activeProfile'] as Map<String, dynamic>)['policies'] = 'oops';
      await main.writeAsString(jsonEncode(doc));

      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.settings.themeMode, 'dark');
      expect(loaded.activeProfile!.policies, hasLength(3));
      expect(loaded.salvagedSections, isEmpty);
    });

    test('salvage still runs when no generation is complete', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p06-');
      addTearDown(() => dir.deleteTemp());
      final File main = File('${dir.path}/skylane_state.json');
      final Map<String, dynamic> doc =
          _stateWithProfile(theme: 'dark').toJson();
      (doc['settings'] as Map<String, dynamic>)['customThemeSeed'] = 'oops';
      await main.writeAsString(jsonEncode(doc));
      // bak.1 exists but is unparseable: salvage main instead.
      await File('${main.path}.bak.1').writeAsString('not json{{{');

      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.subscriptions.single.id, 's1');
      expect(loaded.salvagedSections, contains('settings'));
      expect(loaded.loadNotices.join(), contains('舍弃'));
    });

    test('controller persists the backup-restored state over broken main',
        () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-p06-');
      addTearDown(() => dir.deleteTemp());
      final AppStore store = AppStore(directory: dir);
      await store.save(_stateWithProfile(theme: 'dark'));
      await store.save(_stateWithProfile(theme: 'light'));
      final File main = File('${dir.path}/skylane_state.json');
      final Map<String, dynamic> doc =
          (jsonDecode(await main.readAsString()) as Map)
              .cast<String, dynamic>();
      (doc['settings'] as Map<String, dynamic>)['customThemeSeed'] = 'oops';
      await main.writeAsString(jsonEncode(doc));

      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      await c.flushSaves();
      expect(c.settings.themeMode, 'dark');
      // Main file repaired: a fresh load reads it whole with
      // no recovery notice.
      final StoredState reloaded = await AppStore(directory: dir).load();
      expect(reloaded.settings.themeMode, 'dark');
      expect(reloaded.restoredFromBackup, isFalse);
      expect(reloaded.salvagedSections, isEmpty);
    });
  });

  group('P0-7 backup deep validation + diff summary', () {
    Map<String, dynamic> envelopeOf(StoredState state) =>
        (jsonDecode(buildBackupJson(state)) as Map).cast<String, dynamic>();

    test('nested damage is refused whole, naming the section', () {
      final StoredState base = _stateWithProfile(theme: 'dark', policies: 2);
      base.subscriptions.single.nodes.add(
        ProxyNode(
          id: 'n1',
          name: 'HK',
          protocol: ProxyProtocol.trojan,
          server: 'hk.example.com',
          port: 443,
        ),
      );

      void expectDamaged(
        void Function(Map<String, dynamic> state) mutate,
        String section,
      ) {
        final Map<String, dynamic> doc = envelopeOf(base);
        mutate((doc['state'] as Map).cast<String, dynamic>());
        expect(
          () => parseBackupJson(jsonEncode(doc)),
          throwsA(predicate((Object e) =>
              e is WebDavException &&
              e.toString().contains('损坏') &&
              e.toString().contains(section))),
          reason: section,
        );
      }

      // Each of these used to read back silently empty/default
      // and then overwrite the live section on restore.
      expectDamaged((Map<String, dynamic> s) {
        ((s['subscriptions'] as List).single as Map)['nodes'] = 'oops';
      }, 'subscriptions');
      expectDamaged((Map<String, dynamic> s) {
        final Map node =
            (((s['subscriptions'] as List).single as Map)['nodes'] as List)
                .single as Map;
        node['tags'] = 42;
      }, 'subscriptions');
      expectDamaged((Map<String, dynamic> s) {
        (s['activeProfile'] as Map)['policies'] = <String, dynamic>{};
      }, 'activeProfile');
      expectDamaged((Map<String, dynamic> s) {
        final Map policy =
            ((s['activeProfile'] as Map)['policies'] as List).first as Map;
        policy['flowClass'] = 'oops';
      }, 'activeProfile');
      expectDamaged((Map<String, dynamic> s) {
        final Map pool =
            ((s['activeProfile'] as Map)['pools'] as List).single as Map;
        pool['nodeIds'] = 'n1';
      }, 'activeProfile');
      expectDamaged((Map<String, dynamic> s) {
        (s['activeProfile'] as Map)['dns'] = 'oops';
      }, 'activeProfile');
      expectDamaged((Map<String, dynamic> s) {
        (s['settings'] as Map)['automationRules'] = 'oops';
      }, 'settings');
      expectDamaged((Map<String, dynamic> s) {
        (s['settings'] as Map)['perAppPackages'] = <Object?>[42];
      }, 'settings');
      expectDamaged((Map<String, dynamic> s) {
        s['subscriptionTemplates'] = <Object?>[
          <String, dynamic>{'id': 't1', 'profile': 'oops'},
        ];
      }, 'subscriptionTemplates');
      expectDamaged((Map<String, dynamic> s) {
        s['userScenarios'] = <Object?>[
          <String, dynamic>{
            'id': 'sc1',
            'pools': <Object?>[42],
          },
        ];
      }, 'userScenarios');
      expectDamaged((Map<String, dynamic> s) {
        s['nodeLatencies'] = <String, dynamic>{
          'n1': <String, dynamic>{'history': 'oops'},
        };
      }, 'nodeLatencies');

      // Real toJson output is shape-complete (no false damage):
      // the sample state and a preset-profile state alike.
      expect(damagedStoredStateSections(base.toJson()), isEmpty);
      expect(
        damagedStoredStateSections(
          StoredState(activeProfile: defaultProfile()).toJson(),
        ),
        isEmpty,
      );

      // The undamaged backup still parses whole.
      final StoredState parsed = parseBackupJson(buildBackupJson(base));
      expect(parsed.activeProfile!.policies, hasLength(2));
      expect(parsed.allNodes, hasLength(1));
    });

    test('summary and diff show policy/pool counts and deltas', () {
      final StoredState current =
          _stateWithProfile(theme: 'dark', policies: 5, pools: 3);
      final StoredState restored =
          _stateWithProfile(theme: 'light', policies: 2, pools: 1);
      restored.manualNodes.add(
        ProxyNode(
          id: 'm1',
          name: 'M',
          protocol: ProxyProtocol.socks,
          server: '192.0.2.1',
          port: 1080,
        ),
      );

      expect(backupSummary(restored), contains('2 条策略'));
      expect(backupSummary(restored), contains('1 个出口池'));

      final String diff = backupRestoreDiffSummary(current, restored);
      expect(diff, contains('订阅：本机 1 → 备份 1（0）'));
      expect(diff, contains('手动节点：本机 0 → 备份 1（+1）'));
      expect(diff, contains('当前策略：本机「方案dark」 → 备份「方案light」'));
      expect(diff, contains('策略条数：本机 5 → 备份 2（-3）'));
      expect(diff, contains('出口池：本机 3 → 备份 1（-2）'));
      expect(diff, contains('订阅策略模板：本机 0 → 备份 0（0）'));
      expect(diff, contains('规则模板：本机 0 → 备份 0（0）'));
      expect(diff, contains('自动化规则：本机 0 → 备份 0（0）'));
    });
  });
}
