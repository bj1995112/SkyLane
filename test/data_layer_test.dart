import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/parsers.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/qr_scanner.dart';
import 'package:skylane/data/subscription_service.dart';
import 'temp_dir_cleanup.dart';

const String _ssLink =
    'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ=@hk.example.com:8388#HK-01';
const String _trojanLink =
    'trojan://secret@jp.example.com:443?sni=jp.example.com#JP-01';

void main() {
  group('AppStore persistence round-trip', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-test-');
    });

    tearDown(() async {
      await dir.deleteTemp();
    });

    test('empty on first run, then save/load round-trips everything', () async {
      final AppStore store = AppStore(directory: dir);
      final StoredState empty = await store.load();
      expect(empty.subscriptions, isEmpty);

      final ParseResult parsed = parseSubscription('$_ssLink\n$_trojanLink');
      expect(parsed.nodes, hasLength(2));

      final StoredState state = StoredState(
        subscriptions: <Subscription>[
          Subscription(
            id: 'sub-1',
            name: '机场 A',
            url: 'https://example.com/sub',
            nodes: parsed.nodes,
            lastUpdatedAt: DateTime.utc(2026, 12, 28),
            lastImportMode: ImportMode.nodesAndPolicies,
          ),
        ],
        manualNodes: <ProxyNode>[
          manualProxyNode(
            name: '家里 SOCKS',
            protocol: ProxyProtocol.socks,
            server: '192.0.2.1',
            port: 1080,
            username: 'u',
            password: 'p',
          ),
        ],
        metaBySubscriptionId: <String, SubscriptionMeta>{
          'sub-1': SubscriptionMeta(
            usedBytes: 10,
            totalBytes: 100,
            formatLabel: '分享链接',
            containsStrategy: true,
          ),
        },
        scopeBySubscriptionId: <String, String>{
          'sub-1': ImportScopeNames.nodesAndStrategy,
        },
        groupSelections: <String, String>{'ai': 'n1'},
        settings: AppSettings(
          themeMode: 'dark',
          askImportScope: false,
          lastImportScope: ImportScopeNames.nodesAndStrategy,
          scopeChosenOnce: true,
          selectedNodeId: 'n1',
        ),
      );
      await store.save(state);

      final StoredState loaded = await store.load();
      expect(loaded.subscriptions.single.name, '机场 A');
      expect(loaded.subscriptions.single.nodes, hasLength(2));
      expect(
        loaded.subscriptions.single.lastImportMode,
        ImportMode.nodesAndPolicies,
      );
      expect(loaded.manualNodes.single.protocol, ProxyProtocol.socks);
      expect(loaded.manualNodes.single.optionString('username'), 'u');
      expect(loaded.metaBySubscriptionId['sub-1']!.totalBytes, 100);
      expect(
        loaded.scopeBySubscriptionId['sub-1'],
        ImportScopeNames.nodesAndStrategy,
      );
      expect(loaded.groupSelections['ai'], 'n1');
      expect(loaded.settings.themeMode, 'dark');
      expect(loaded.settings.askImportScope, isFalse);
    });

    test('corrupt file falls back to empty and is archived', () async {
      final File file = File('${dir.path}/skylane_state.json');
      await file.writeAsString('{not json');
      final StoredState loaded = await AppStore(directory: dir).load();
      expect(loaded.subscriptions, isEmpty);
      expect(loaded.loadNotices.join(), contains('损坏'));
      // The unreadable original is kept aside, not overwritten.
      final List<FileSystemEntity> archived = dir
          .listSync()
          .where((FileSystemEntity e) => e.path.contains('.corrupt-'))
          .toList();
      expect(archived, hasLength(1));
      expect(await File(archived.single.path).readAsString(), '{not json');
    });
  });

  group('no de-dupe + region grouping', () {
    test('exact duplicate kept, regions grouped', () {
      final ParseResult parsed = parseSubscription(
        '$_ssLink\n$_ssLink\n$_trojanLink',
      );
      final List<ProxyNode> kept = keepAllImportedNodes(parsed.nodes);
      // The exact repeat is kept too; ids are uniquified.
      expect(kept, hasLength(3));
      expect(kept.map((ProxyNode n) => n.id).toSet(), hasLength(3));
      final Map<String, List<ProxyNode>> groups = groupNodesByRegion(kept);
      expect(groups.keys, containsAll(<String>['HK', 'JP']));
    });
  });

  group('AppController import/update/delete', () {
    late Directory dir;
    late HttpServer server;
    late String subUrl;
    String body = '';

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-test-');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      subUrl = 'http://127.0.0.1:${server.port}/sub';
      server.listen((HttpRequest request) {
        expect(
          request.headers.value(HttpHeaders.userAgentHeader),
          contains('SkyLane'),
        );
        request.response.headers.set(
          'subscription-userinfo',
          'upload=100; download=200; total=1000; expire=1893456000',
        );
        request.response.headers.set('profile-title', 'base64:5py65Zy6QQ==');
        request.response.write(body);
        request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.deleteTemp();
    });

    AppController controller() => AppController(
          store: AppStore(directory: dir),
          fetcher: SubscriptionFetcher(
            timeout: const Duration(seconds: 5),
          ),
        );

    test('URL import fetches, parses, persists; update re-fetches', () async {
      body = base64Encode(utf8.encode('$_ssLink\n$_trojanLink'));
      final AppController c = controller();
      await c.load();

      final (FetchedSubscription fetched, ParseResult parsed) =
          await c.previewUrl(subUrl);
      expect(parsed.nodes, hasLength(2));
      expect(parsed.hasRoutingInfo, isFalse);
      expect(fetched.usedBytes, 300);
      expect(fetched.totalBytes, 1000);
      expect(fetched.profileTitle, '机场A');

      final ImportReport report = c.commitUrlImport(
        url: subUrl,
        name: '',
        scope: ImportScopeNames.nodesOnly,
        fetched: fetched,
        parsed: parsed,
      );
      expect(report.nodeCount, 2);
      expect(c.subscriptions.single.name, '机场A');
      expect(c.visibleNodes, hasLength(2));
      await c.flushSaves();

      // Persisted: a fresh controller sees the same data.
      final AppController c2 = controller();
      await c2.load();
      expect(c2.subscriptions.single.nodes, hasLength(2));
      expect(c2.rememberedScope(c2.subscriptions.single.id), 'nodesOnly');

      // Update with a changed payload replaces nodes.
      body = _trojanLink;
      final ImportReport updated = await c2.updateSubscription(
        c2.subscriptions.single,
        scope: ImportScopeNames.nodesOnly,
      );
      expect(updated.nodeCount, 1);
      expect(c2.visibleNodes.single.name, 'JP-01');

      // Disable hides nodes; delete removes everything.
      c2.setSubscriptionEnabled(c2.subscriptions.single.id, false);
      expect(c2.visibleNodes, isEmpty);
      c2.deleteSubscription(c2.subscriptions.single.id);
      expect(c2.subscriptions, isEmpty);
      await c2.flushSaves();
    });

    test('text import + manual/endpoint nodes persist', () async {
      final AppController c = controller();
      await c.load();
      final ImportReport? report = c.importFromText(
        '$_ssLink\nnot-a-link',
        scope: ImportScopeNames.nodesOnly,
      );
      expect(report, isNotNull);
      expect(report!.nodeCount, 1);
      expect(report.warnings, isNotEmpty);

      c.addManualNode(
        wireGuardNode(
          name: 'WG 家里',
          server: 'wg.example.com',
          port: 51820,
          privateKey: 'priv',
          peerPublicKey: 'pub',
        ),
      );
      c.addManualNode(
        tailscaleNode(name: 'TS', authKey: 'tskey-abc', hostname: 'phone'),
      );
      expect(c.manualNodes, hasLength(3));
      await c.flushSaves();

      final AppController c2 = controller();
      await c2.load();
      expect(c2.manualNodes, hasLength(3));
      expect(
        c2.manualNodes
            .firstWhere((n) => n.name == 'TS')
            .optionString('endpointType'),
        'tailscale',
      );
    });

    test('fetch failure surfaces a readable error', () async {
      body = '';
      final AppController c = controller();
      await c.load();
      await expectLater(
        c.previewUrl(subUrl),
        throwsA(isA<SubscriptionFetchException>()),
      );
      await expectLater(
        c.previewUrl('not a url'),
        throwsA(isA<SubscriptionFetchException>()),
      );
    });
  });

  group('qr seam', () {
    test('url detection', () {
      expect(looksLikeSubscriptionUrl('https://a.b/sub?x=1'), isTrue);
      expect(looksLikeSubscriptionUrl(_ssLink), isFalse);
      expect(looksLikeSubscriptionUrl('$_ssLink\n$_trojanLink'), isFalse);
    });
  });
}
