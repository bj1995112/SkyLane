/// Extension batch: dynamic pool conditions, global urltest
/// parameters, node local overlay, subscription update diff +
/// rollback, passphrase-encrypted backup + pre-restore snapshot.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart' show ParseResult;
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/backup_crypto.dart';
import 'package:skylane/data/subscription_service.dart';
import 'package:skylane/data/webdav_sync.dart';

import 'temp_dir_cleanup.dart';

ProxyNode node(
  String id,
  String name, {
  ProxyProtocol protocol = ProxyProtocol.trojan,
  String? region,
  String? subscriptionId,
  String server = 'example.com',
  int port = 443,
}) =>
    ProxyNode(
      id: id,
      name: name,
      protocol: protocol,
      server: server,
      port: port,
      password: 'secret',
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
      region: region,
      subscriptionId: subscriptionId,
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
  group('node name multiplier', () {
    test('parses common provider spellings', () {
      expect(nodeNameMultiplier('香港 2x'), 2);
      expect(nodeNameMultiplier('日本 x2.5 专线'), 2.5);
      expect(nodeNameMultiplier('倍率:3 新加坡'), 3);
      expect(nodeNameMultiplier('美国 1.5倍'), 1.5);
      expect(nodeNameMultiplier('[0.5x] 台湾'), 0.5);
      expect(nodeNameMultiplier('香港 01'), isNull);
      expect(nodeNameMultiplier('xhttp 节点'), isNull);
    });
  });

  group('dynamic pool conditions', () {
    final List<ProxyNode> nodes = <ProxyNode>[
      node('a', '香港 01', region: 'HK', subscriptionId: 'sub1'),
      node('b', '香港 2x', region: 'HK', subscriptionId: 'sub1'),
      node('c', '日本 01',
          protocol: ProxyProtocol.vless, region: 'JP', subscriptionId: 'sub2'),
      node('d', '香港 手动', region: 'HK'),
      node('e', '香港 IPLC 3x', region: 'HK', subscriptionId: 'sub1'),
    ];

    test('legacy includeAll / region keep union meaning', () {
      final ExitPool all = ExitPool(
          id: 'p', name: 'all', includeAll: true, regionFilter: <String>['JP']);
      expect(nodes.where((n) => poolDynamicMatches(all, n)).length, 5);
      final ExitPool region =
          ExitPool(id: 'p', name: 'r', regionFilter: <String>['hk']);
      expect(
        nodes.where((n) => poolDynamicMatches(region, n)).map((n) => n.id),
        <String>['a', 'b', 'd', 'e'],
      );
    });

    test('source/protocol/name/region/multiplier intersect', () {
      final ExitPool pool = ExitPool(
        id: 'p',
        name: 'cond',
        regionFilter: <String>['HK'],
        sourceSubscriptionIds: <String>['sub1'],
        protocolFilter: <String>['trojan'],
        nameExcludeKeywords: <String>['iplc'],
        excludeMultiplierAbove: 1,
      );
      expect(
        nodes.where((n) => poolDynamicMatches(pool, n)).map((n) => n.id),
        <String>['a'],
      );
      final ExitPool manual = ExitPool(
        id: 'p',
        name: 'manual',
        sourceSubscriptionIds: <String>[kManualSourceId],
      );
      expect(
        nodes.where((n) => poolDynamicMatches(manual, n)).map((n) => n.id),
        <String>['d'],
      );
      final ExitPool named = ExitPool(
        id: 'p',
        name: 'named',
        nameKeywords: <String>['日本', '手动'],
      );
      expect(
        nodes.where((n) => poolDynamicMatches(named, n)).map((n) => n.id),
        <String>['c', 'd'],
      );
    });

    test('compiler membership follows conditions, explicit picks join', () {
      final ExitPool pool = ExitPool(
        id: 'p',
        name: 'cond池',
        nodeIds: <String>['c'],
        regionFilter: <String>['HK'],
        sourceSubscriptionIds: <String>['sub1'],
        excludeMultiplierAbove: 1,
      );
      final Map<String, dynamic> config =
          compileConfig(profileWith(pool), nodes);
      final Map<String, dynamic> out = outboundOf(config, 'cond池');
      expect(out['outbounds'], <String>['日本 01', '香港 01']);
    });

    test(
        'conditions survive JSON round-trip, pool url restored, '
        'legacy interval/tolerance keys ignored', () {
      final ExitPool pool = ExitPool(
        id: 'p',
        name: 'x',
        sourceSubscriptionIds: <String>['sub1', kManualSourceId],
        protocolFilter: <String>['trojan'],
        nameKeywords: <String>['香港'],
        nameExcludeKeywords: <String>['IPLC'],
        excludeMultiplierAbove: 1.5,
      );
      final ExitPool back = ExitPool.fromJson(
          jsonDecode(jsonEncode(pool.toJson())) as Map<String, dynamic>);
      expect(back.sourceSubscriptionIds, pool.sourceSubscriptionIds);
      expect(back.protocolFilter, pool.protocolFilter);
      expect(back.nameKeywords, pool.nameKeywords);
      expect(back.nameExcludeKeywords, pool.nameExcludeKeywords);
      expect(back.excludeMultiplierAbove, 1.5);
      // Per-pool probe URL is back (empty = follow global, not
      // serialised); per-pool interval/tolerance stay gone:
      // old JSON carrying those keys loads with them ignored.
      expect(pool.urltestUrl, isNull);
      expect(pool.toJson().containsKey('urltestUrl'), isFalse);
      expect(pool.toJson().containsKey('urltestIntervalSeconds'), isFalse);
      expect(pool.toJson().containsKey('urltestToleranceMs'), isFalse);
      final ExitPool legacy = ExitPool.fromJson(<String, dynamic>{
        ...pool.toJson(),
        'urltestUrl': 'https://example.com/generate_204',
        'urltestIntervalSeconds': 300,
        'urltestToleranceMs': 80,
      });
      expect(legacy.id, pool.id);
      expect(legacy.excludeMultiplierAbove, 1.5);
      expect(legacy.urltestUrl, 'https://example.com/generate_204');
      expect(legacy.toJson()['urltestUrl'], 'https://example.com/generate_204');
      expect(legacy.toJson().containsKey('urltestIntervalSeconds'), isFalse);
      expect(legacy.toJson().containsKey('urltestToleranceMs'), isFalse);
      // copyWith clear flags really clear.
      expect(
          pool
              .copyWith(clearExcludeMultiplierAbove: true)
              .excludeMultiplierAbove,
          isNull);
    });
  });

  group('global urltest parameters by mode', () {
    final List<ProxyNode> nodes = <ProxyNode>[node('a', '香港 01', region: 'HK')];

    ExitPool poolOf(SelectorType mode) => ExitPool(
          id: 'p',
          name: '池',
          includeAll: true,
          selectorType: mode,
        );

    test('smart / load-balance use their own interval + tolerance', () {
      const CompileOptions options = CompileOptions(
        smartUrltestIntervalSeconds: 450,
        smartUrltestToleranceMs: 120,
        loadBalanceCheckIntervalSeconds: 90,
        loadBalanceToleranceMs: 20,
        probeUrl: 'https://example.com/probe',
      );
      final Map<String, dynamic> smart = outboundOf(
          compileConfig(profileWith(poolOf(SelectorType.smart)), nodes,
              options: options),
          '池');
      expect(smart['type'], 'urltest');
      expect(smart['url'], 'https://example.com/probe');
      expect(smart['interval'], '7m30s');
      expect(smart['tolerance'], 120);

      final Map<String, dynamic> balanced = outboundOf(
          compileConfig(profileWith(poolOf(SelectorType.loadBalance)), nodes,
              options: options),
          '池');
      expect(balanced['url'], 'https://example.com/probe');
      expect(balanced['interval'], '90s');
      expect(balanced['tolerance'], 20);
    });

    test('invalid probeUrl falls back, values clamp, defaults unchanged', () {
      final Map<String, dynamic> out = outboundOf(
          compileConfig(profileWith(poolOf(SelectorType.smart)), nodes,
              options: const CompileOptions(
                probeUrl: 'not a url',
                smartUrltestIntervalSeconds: 5,
                smartUrltestToleranceMs: 99999,
              )),
          '池');
      expect(out['url'], 'https://www.gstatic.com/generate_204');
      expect(out['interval'], '1m'); // smart floor 60s
      expect(out['tolerance'], 1000);
      final List<CompileIssue> issues = validateCompileInputs(
          profileWith(poolOf(SelectorType.smart)), nodes,
          options: const CompileOptions(probeUrl: 'not a url'));
      expect(issues.any((i) => i.code == 'probe_url_invalid'), isTrue);

      final Map<String, dynamic> plainOut = outboundOf(
          compileConfig(profileWith(poolOf(SelectorType.auto)), nodes), '池');
      expect(plainOut['interval'], '15m');
      expect(plainOut['tolerance'], 50);
      expect(plainOut['url'], 'https://www.gstatic.com/generate_204');
    });

    test('migrated smart clone pool uses the mode tuning', () {
      final ExitPool pool = ExitPool(
        id: 'p',
        name: '池',
        includeAll: true,
        selectorType: SelectorType.manual,
        selectedNodeId: 'a',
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
          options: const CompileOptions(
            smartUrltestIntervalSeconds: 60,
            smartUrltestToleranceMs: 0,
          ));
      final Map<String, dynamic> clone = outboundOf(config, '策略');
      expect(clone['type'], 'urltest');
      expect(clone['interval'], '1m');
      expect(clone['tolerance'], 0);
    });
  });

  group('node local overlay', () {
    test('alias/region/force-usable apply to a copy, stored node intact', () {
      final ProxyNode info = node('i', '剩余流量：100 GB', region: null);
      expect(info.isUsableExit, isFalse);
      const NodeOverride overlay = NodeOverride(
        alias: '我的出口',
        region: 'hk',
        forceUsable: true,
      );
      final ProxyNode applied = overlay.applyTo(info);
      expect(applied.name, '我的出口');
      expect(applied.region, 'HK');
      expect(applied.isUsableExit, isTrue);
      expect(info.name, '剩余流量：100 GB');
      expect(info.forceUsable, isFalse);
      // forceUsable is never serialised into the stored node.
      expect(applied.toJson().containsKey('forceUsable'), isFalse);
      final NodeOverride back = NodeOverride.fromJson(
          jsonDecode(jsonEncode(overlay.toJson())) as Map<String, dynamic>);
      expect(back.alias, '我的出口');
      expect(back.forceUsable, isTrue);
    });

    test('forced info node compiles into pools; hidden leaves visibleNodes',
        () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-ext-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      c.replaceState(StoredState(
        subscriptions: <Subscription>[
          Subscription(
            id: 'sub1',
            name: '机场',
            url: 'https://example.com/sub',
            nodes: <ProxyNode>[
              node('i', '剩余流量：100 GB', subscriptionId: 'sub1'),
              node('a', '香港 01', region: 'HK', subscriptionId: 'sub1'),
              node('b', '日本 01', region: 'JP', subscriptionId: 'sub1'),
            ],
          ),
        ],
      ));
      expect(c.visibleNodes.map((n) => n.id), <String>['a', 'b']);
      c.setNodeOverride('i', const NodeOverride(forceUsable: true));
      c.setNodeOverride('b', const NodeOverride(hidden: true));
      c.setNodeOverride('a', const NodeOverride(alias: '港一'));
      expect(c.visibleNodes.map((n) => n.id), <String>['i', 'a']);
      expect(c.visibleNodes.last.name, '港一');

      final ExitPool pool = ExitPool(id: 'p', name: '池', includeAll: true);
      final Map<String, dynamic> out =
          outboundOf(compileConfig(profileWith(pool), c.visibleNodes), '池');
      expect(out['outbounds'], <String>['剩余流量：100 GB', '港一']);

      // Overlay persists through the store.
      await c.flushSaves();
      final AppController c2 = AppController(store: AppStore(directory: dir));
      await c2.load();
      expect(c2.nodeOverrideOf('i')?.forceUsable, isTrue);
      expect(c2.isNodeHidden('b'), isTrue);
      expect(c2.visibleNodes.map((n) => n.id), <String>['i', 'a']);
    });
  });

  group('subscription update diff', () {
    test('added/removed/renamed/changed/unchanged with duplicates', () {
      final List<ProxyNode> before = <ProxyNode>[
        node('1', '香港 01', server: 'hk.example.com'),
        node('2', '日本 01', server: 'jp.example.com'),
        node('3', '美国 01', server: 'us.example.com'),
        node('4', '新加坡 01', server: 'sg.example.com'),
      ];
      final List<ProxyNode> after = <ProxyNode>[
        node('1', '香港 01', server: 'hk.example.com'),
        node('x', '日本改名', server: 'jp.example.com'),
        node('3', '美国 01', server: 'us2.example.com'),
        node('5', '韩国 01', server: 'kr.example.com'),
      ];
      final SubscriptionUpdateDiff diff = diffSubscriptionNodes(before, after);
      expect(diff.unchangedCount, 1);
      expect(diff.renamed.single.before.name, '日本 01');
      expect(diff.renamed.single.after.name, '日本改名');
      expect(diff.changed.single.after.server, 'us2.example.com');
      expect(diff.added.single.name, '韩国 01');
      expect(diff.removed.single.name, '新加坡 01');
      expect(diff.summary, contains('新增 1'));
    });
  });

  group('subscription update confirm + rollback', () {
    late Directory dir;
    late HttpServer server;
    late String subUrl;
    String body = '';

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-ext-');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      subUrl = 'http://127.0.0.1:${server.port}/sub';
      server.listen((HttpRequest request) {
        request.response.write(body);
        request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.deleteTemp();
    });

    test('cancel at preview changes nothing; confirm then rollback restores',
        () async {
      body = 'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ=@hk.example.com:8388#HK-01';
      final AppController c = AppController(
        store: AppStore(directory: dir),
        fetcher: SubscriptionFetcher(timeout: const Duration(seconds: 5)),
      );
      await c.load();
      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      c.commitUrlImport(
        url: subUrl,
        name: '机场',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      final String subId = c.subscriptions.single.id;
      c.setNodeOverride(c.subscriptions.single.nodes.single.id,
          const NodeOverride(alias: '港一'));

      body = 'trojan://secret@jp.example.com:443?sni=jp.example.com#JP-01';
      SubscriptionUpdateDiff? seen;
      final ImportReport cancelled = await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
        confirmUpdate: (SubscriptionUpdateDiff diff) async {
          seen = diff;
          return false;
        },
      );
      expect(cancelled.cancelled, isTrue);
      expect(seen?.added.single.name, 'JP-01');
      expect(seen?.removed.single.name, 'HK-01');
      expect(c.subscriptions.single.nodes.single.name, 'HK-01');
      expect(c.metaOf(subId).lastError, isNull);
      expect(c.subscriptionRollbackOf(subId), isNull);

      final ImportReport updated = await c.updateSubscription(
        c.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
        confirmUpdate: (_) async => true,
      );
      expect(updated.cancelled, isFalse);
      expect(updated.updateDiff?.summary, contains('新增 1'));
      expect(c.subscriptions.single.nodes.single.name, 'JP-01');
      expect(c.subscriptionRollbackOf(subId), isNotNull);

      expect(c.rollbackSubscriptionUpdate(subId), isTrue);
      expect(c.subscriptions.single.nodes.single.name, 'HK-01');
      // Overlay captured in the snapshot comes back too.
      expect(
        c.nodeOverrideOf(c.subscriptions.single.nodes.single.id)?.alias,
        '港一',
      );
      // Toggle: rolling back again re-applies the update.
      expect(c.rollbackSubscriptionUpdate(subId), isTrue);
      expect(c.subscriptions.single.nodes.single.name, 'JP-01');

      // Rollback snapshot persists across a reload.
      await c.flushSaves();
      final AppController c2 = AppController(store: AppStore(directory: dir));
      await c2.load();
      expect(c2.subscriptionRollbackOf(subId), isNotNull);
      expect(c2.rollbackSubscriptionUpdate(subId), isTrue);
      expect(c2.subscriptions.single.nodes.single.name, 'HK-01');
    });
  });

  group('backup passphrase encryption', () {
    test('chacha20 + pbkdf2 test vectors', () {
      // RFC 8439 A.1 vector #1 keystream block (counter 0).
      final List<int> key = List<int>.generate(32, (i) => i);
      final List<int> nonce = <int>[0, 0, 0, 9, 0, 0, 0, 0x4a, 0, 0, 0, 0];
      final List<int> stream =
          chacha20Xor(key, nonce, 1, List<int>.filled(64, 0));
      expect(
        stream.sublist(0, 16),
        <int>[
          0x10, 0xf1, 0xe7, 0xe4, 0xd1, 0x3b, 0x59, 0x15, //
          0x50, 0x0f, 0xdd, 0x1f, 0xa3, 0x20, 0x71, 0xc4,
        ],
      );
      // PBKDF2-HMAC-SHA256("password", "salt", 1, 32).
      expect(
        pbkdf2HmacSha256(utf8.encode('password'), utf8.encode('salt'), 1, 32)
            .sublist(0, 8),
        <int>[0x12, 0x0f, 0xb6, 0xcf, 0xfc, 0xf8, 0xb3, 0x2c],
      );
    });

    test('round-trip, wrong passphrase and tampering refused', () {
      final StoredState state = StoredState(
        subscriptions: <Subscription>[
          Subscription(
            id: 'sub1',
            name: '机场',
            url: 'https://example.com/sub?token=secret-token',
            nodes: <ProxyNode>[node('a', '香港 01', subscriptionId: 'sub1')],
          ),
        ],
      );
      final String plain = buildBackupJson(state);
      final String encrypted =
          encryptBackupJson(plain, 'correct horse', iterations: 1000);
      expect(isEncryptedBackup(encrypted), isTrue);
      expect(encrypted.contains('secret-token'), isFalse);
      expect(decryptBackupJson(encrypted, 'correct horse'), plain);
      expect(
        parseBackupJson(decryptBackupJson(encrypted, 'correct horse'))
            .subscriptions
            .single
            .name,
        '机场',
      );
      expect(
        () => decryptBackupJson(encrypted, 'wrong'),
        throwsA(isA<WebDavException>()),
      );
      final Map<String, dynamic> tampered =
          jsonDecode(encrypted) as Map<String, dynamic>;
      tampered['ciphertext'] = base64Encode(<int>[1, 2, 3]);
      expect(
        () => decryptBackupJson(jsonEncode(tampered), 'correct horse'),
        throwsA(isA<WebDavException>()),
      );
      // Plain parser refuses encrypted files with a clear reason.
      expect(() => parseBackupJson(encrypted), throwsA(isA<WebDavException>()));
    });

    test('backup export strips local snapshots and secrets', () {
      final StoredState state = StoredState(
        subscriptions: <Subscription>[
          Subscription(id: 'sub1', name: '机场', url: 'https://example.com/s'),
        ],
      );
      state.settings.webdavPassword = 'dav-secret';
      state.preRestoreSnapshot = PreRestoreSnapshot(
        capturedAt: DateTime.now(),
        stateJson: state.toJson(),
      );
      state.subscriptionRollbacks['sub1'] = SubscriptionRollback(
        subscription: state.subscriptions.single,
        capturedAt: DateTime.now(),
      );
      final String json = buildBackupJson(state);
      expect(json.contains('preRestoreSnapshot'), isFalse);
      expect(json.contains('subscriptionRollbacks'), isFalse);
      expect(json.contains('dav-secret'), isFalse);
    });
  });

  group('pre-restore auto snapshot', () {
    test('replaceState snapshots current; rollback toggles', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane-ext-');
      addTearDown(() => dir.deleteTemp());
      final AppController c = AppController(store: AppStore(directory: dir));
      await c.load();
      c.replaceState(StoredState(
        subscriptions: <Subscription>[
          Subscription(id: 'old', name: '旧订阅', url: 'https://example.com/old'),
        ],
      ));
      c.replaceState(StoredState(
        subscriptions: <Subscription>[
          Subscription(id: 'new', name: '新订阅', url: 'https://example.com/new'),
        ],
      ));
      expect(c.subscriptions.single.name, '新订阅');
      expect(c.preRestoreSnapshot, isNotNull);
      expect(c.rollbackPreRestoreSnapshot(), isTrue);
      expect(c.subscriptions.single.name, '旧订阅');
      expect(c.rollbackPreRestoreSnapshot(), isTrue);
      expect(c.subscriptions.single.name, '新订阅');

      // Snapshot survives a reload (persisted in the state file).
      await c.flushSaves();
      final AppController c2 = AppController(store: AppStore(directory: dir));
      await c2.load();
      expect(c2.preRestoreSnapshot, isNotNull);
      expect(c2.rollbackPreRestoreSnapshot(), isTrue);
      expect(c2.subscriptions.single.name, '旧订阅');
      c2.clearPreRestoreSnapshot();
      expect(c2.preRestoreSnapshot, isNull);
      expect(c2.rollbackPreRestoreSnapshot(), isFalse);
    });
  });
}
