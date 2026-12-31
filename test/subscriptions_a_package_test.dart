import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: 'example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

Subscription _sub(String id, String name, List<String> nodeIds) => Subscription(
      id: id,
      name: name,
      url: 'https://example.com/$id',
      updateIntervalHours: 6,
      nodes: <ProxyNode>[for (final String n in nodeIds) _node(n)],
    );

void main() {
  late Directory dir;
  late AppController c;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skylane-a-');
    c = AppController(store: AppStore(directory: dir));
    c.replaceState(
      StoredState(
        subscriptions: <Subscription>[
          _sub('s1', '同名机场', <String>['n1']),
          _sub('s2', '同名机场', <String>['n2']),
        ],
        manualNodes: <ProxyNode>[_node('m1')],
        favoriteNodeIds: <String>['n1'],
      ),
    );
  });

  tearDown(() async {
    await c.flushSaves();
    c.dispose();
    await dir.deleteTemp();
  });

  test('display order sanitises, includes manual, keeps routing order', () {
    expect(c.subscriptionDisplayOrder, <String>['s1', 's2', 'manual']);
    c.setSubscriptionDisplayOrder(<String>['manual', 'gone', 's2']);
    // Unknown dropped, missing appended, stored list untouched.
    expect(c.subscriptionDisplayOrder, <String>['manual', 's2', 's1']);
    expect(
      c.subscriptions.map((Subscription s) => s.id),
      <String>['s1', 's2'],
    );
  });

  test('disabling one same-named subscription keeps the other visible', () {
    c.setSubscriptionEnabled('s1', false);
    expect(
      c.visibleNodes.map((ProxyNode n) => n.id),
      containsAll(<String>['n2', 'm1']),
    );
    expect(c.visibleNodes.map((ProxyNode n) => n.id), isNot(contains('n1')));
    // Favorite reference is retained while disabled.
    expect(c.isFavoriteNode('n1'), isTrue);
    c.setSubscriptionEnabled('s1', true);
    expect(c.visibleNodes.map((ProxyNode n) => n.id), contains('n1'));
  });

  test('manual switch really removes manual nodes from selection', () {
    c.setManualEnabled(false);
    expect(c.manualEnabled, isFalse);
    expect(
      c.visibleNodes.map((ProxyNode n) => n.id),
      isNot(contains('m1')),
    );
    c.setManualEnabled(true);
    expect(c.visibleNodes.map((ProxyNode n) => n.id), contains('m1'));
  });

  test('disabled subscriptions skip auto and 全部更新', () async {
    c.setSubscriptionEnabled('s1', false);
    expect(c.isAutoUpdateDue(c.subscriptions.first), isFalse);
    c.setSubscriptionEnabled('s2', false);
    final (int ok, int failed, int skipped) = await c.updateAllSubscriptions();
    expect((ok, failed, skipped), (0, 0, 2));
  });

  test('pool sort mode and last-auto selector persist per pool', () async {
    expect(c.poolSortMode('p1'), '延迟');
    c.setPoolSortMode('p1', '名称');
    c.setPoolLastAutoSelector('p1', 'smart');
    c.setPoolLastAutoSelector('p1', 'manual'); // never stored
    await c.flushSaves();

    final AppController reloaded =
        AppController(store: AppStore(directory: dir));
    await reloaded.load();
    expect(reloaded.poolSortMode('p1'), '名称');
    expect(reloaded.poolLastAutoSelector('p1'), 'smart');
    reloaded.dispose();
  });

  test('order / manualEnabled round-trip through the store', () async {
    c.setSubscriptionDisplayOrder(<String>['s2', 'manual', 's1']);
    c.setManualEnabled(false);
    await c.flushSaves();

    final StoredState loaded = await AppStore(directory: dir).load();
    expect(loaded.subscriptionOrder, <String>['s2', 'manual', 's1']);
    expect(loaded.manualEnabled, isFalse);
  });

  test('delete subscription undo restores sub, meta and favorites', () {
    c.setSubscriptionEnabled('s1', false);
    final DeletedSubscriptionSnapshot? snap =
        c.captureSubscriptionDeletion('s1');
    expect(snap, isNotNull);
    c.deleteSubscription('s1');
    expect(c.subscriptions.map((Subscription s) => s.id), <String>['s2']);
    expect(c.isFavoriteNode('n1'), isFalse);

    c.restoreDeletedSubscription(snap!);
    expect(
      c.subscriptions.map((Subscription s) => s.id),
      <String>['s1', 's2'],
    );
    expect(c.metaOf('s1').enabled, isFalse);
    expect(c.isFavoriteNode('n1'), isTrue);
  });

  test('pool-only favorite is scoped, global applies everywhere', () async {
    expect(c.favoriteScopeOf('pool1', 'n2'), FavoriteScope.none);
    c.togglePoolFavoriteNode('pool1', 'n2');
    expect(c.favoriteScopeOf('pool1', 'n2'), FavoriteScope.poolOnly);
    expect(c.favoriteScopeOf('pool2', 'n2'), FavoriteScope.none);
    expect(c.isFavoriteNode('n2'), isFalse);
    // n1 starts globally favorited; adding pool scope makes both.
    expect(c.favoriteScopeOf('pool1', 'n1'), FavoriteScope.global);
    c.togglePoolFavoriteNode('pool1', 'n1');
    expect(c.favoriteScopeOf('pool1', 'n1'), FavoriteScope.both);
    await c.flushSaves();
    final StoredState loaded = await AppStore(directory: dir).load();
    expect(
        loaded.poolFavoriteNodeIds['pool1'], containsAll(<String>['n1', 'n2']));
    // Toggling off removes the pool entry entirely.
    c.togglePoolFavoriteNode('pool1', 'n1');
    c.togglePoolFavoriteNode('pool1', 'n2');
    expect(c.state.poolFavoriteNodeIds.containsKey('pool1'), isFalse);
  });

  testWidgets('disabled section collapses; pool card shows 3 segments',
      (WidgetTester tester) async {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);

    // Local controller with state written directly: persisting
    // mutations do real file IO, which never completes inside
    // the fake-async widget-test zone.
    final AppController app = AppController();
    app.state.subscriptions.addAll(<Subscription>[
      _sub('s1', '同名机场', <String>['n1']),
      _sub('s2', '同名机场', <String>['n2']),
    ]);
    app.state.manualNodes.add(_node('m1'));
    app.state.metaBySubscriptionId['s2'] = SubscriptionMeta(enabled: false);
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: <ExitPool>[
        ExitPool(id: 'pool1', name: '主池', nodeIds: <String>['n1']),
      ],
    );
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SubscriptionsPage(
            controller: app,
            engine: engine,
            askImportScope: true,
            onAskImportScopeChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // Disabled subscription sinks into the collapsed section:
    // only the enabled same-named card is visible.
    expect(find.textContaining('已停用 · 1'), findsOneWidget);
    expect(find.text('同名机场'), findsOneWidget);
    await tester.tap(find.textContaining('已停用 · 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('同名机场'), findsNWidgets(2));

    // Pool card expanded area carries the home-style segments.
    await tester.tap(find.textContaining('分组 ·'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('主池'));
    await tester.pump(const Duration(milliseconds: 300));
    // Header chip reads the bare pool mode 自动 (simple group
    // model, no 默认· prefix); the expanded segment also
    // reads 自动 — two in total.
    expect(find.text('自动'), findsNWidgets(2));
    expect(find.text('智能'), findsOneWidget);
    expect(find.text('手动'), findsOneWidget);
    expect(find.textContaining('测速选最快'), findsOneWidget);
    expect(tester.takeException(), isNull);
    engine.dispose();
    app.dispose();
  });
}
