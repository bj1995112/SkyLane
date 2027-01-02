// Layout-audit regression probes: 320px + 2x text + English.
// Covers the insights four-cell status strip reflow, the header
// status capsule, flag-badge anti-squeeze, SegmentedCapsule /
// TagChip long labels, and floating-nav bottom clearance.
// All data is fake.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/insights_page.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'package:skylane/ui/widgets/exit_node_tile.dart';
import 'package:skylane/ui/widgets/metric_tile.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/section_card.dart';
import 'package:skylane/ui/widgets/traffic_chart.dart';

Widget _probe(Widget child, {double bottomInset = 0}) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(320, 900),
        textScaler: const TextScaler.linear(2),
        viewPadding: EdgeInsets.only(bottom: bottomInset),
        padding: EdgeInsets.only(bottom: bottomInset),
      ),
      child: SkyL10n(
        language: 'en',
        child: Scaffold(body: child),
      ),
    ),
  );
}

void _setView(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

bool _exceeded(WidgetTester tester, String text) {
  final RenderParagraph paragraph =
      tester.renderObject<RenderParagraph>(find.text(text).first);
  return paragraph.didExceedMaxLines;
}

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  testWidgets('insights EN 320px 2x: capsule stacks, conclusion wraps',
      (WidgetTester tester) async {
    _setView(tester);
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(_probe(
      InsightsPage(engine: engine),
      bottomInset: 34,
    ));
    await tester.pump(const Duration(milliseconds: 400));
    // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
    if (find
        .byKey(const ValueKey<String>('insights-now-summary'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);

    // Header capsule drops below the title, full label intact.
    expect(find.text('Insights'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Disconnected')).dy,
      greaterThan(tester.getTopLeft(find.text('Insights')).dy),
    );
    expect(_exceeded(tester, 'Disconnected'), isFalse);
    // Capsule container fits the page width; the label wraps
    // at normal size (no FittedBox shrinking).
    expect(
      tester
          .getSize(find.ancestor(
            of: find.text('Disconnected'),
            matching: find.byType(Container),
          ))
          .width,
      lessThanOrEqualTo(288),
    );

    // Conclusion strip deleted: one card, search + sort row
    // must not overflow at 320px/2x.
    expect(find.text('Right now'), findsNothing);
    expect(find.textContaining('By traffic'), findsOneWidget);

    // Bottom padding clears floating nav + safe-area inset.
    final ListView list = tester.widget<ListView>(find.byType(ListView));
    final EdgeInsets padding = list.padding!.resolve(TextDirection.ltr);
    expect(padding.bottom, AppSpacing.pageBottom + 34);

    // Scroll through the rest of the page without overflow.
    await tester.drag(find.byType(ListView), const Offset(0, -700));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -700));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('insights populated rows EN 320px 2x: no overflow',
      (WidgetTester tester) async {
    _setView(tester);
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    final String poolName = engine.profile.pools.first.name;
    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        KernelConnectionEvent(
          type: 0,
          id: 'long-1',
          uplinkDelta: 123456789,
          downlinkDelta: 987654321,
          outbound: poolName,
          outboundType: 'selector',
          rule: 'a-very-long-rule-name-that-keeps-going',
          domain: 'a-very-long-destination-hostname.example.com',
          destination: '203.0.113.10:443',
          network: 'tcp',
          processInfo: const KernelProcessInfo(
            packageNames: <String>['com.example.verylongpackagename'],
            appNames: <String>['A Very Long Application Name'],
            processPath: '/data/app/com.example.verylongpackagename/base.apk',
          ),
        ),
      ]),
    );
    await tester.pumpWidget(_probe(InsightsPage(engine: engine)));
    await tester.pump(const Duration(milliseconds: 400));
    // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
    if (find
        .byKey(const ValueKey<String>('insights-now-summary'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    for (final String tab in <String>[
      'By app',
      'Connections',
      'Destinations'
    ]) {
      final Finder tabFinder = find.textContaining(tab).first;
      await tester.ensureVisible(tabFinder);
      await tester.tap(tabFinder);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull, reason: tab);
    }
  });

  testWidgets('subscriptions empty EN 320px 2x: no overflow, clearance',
      (WidgetTester tester) async {
    _setView(tester);
    final AppController app = AppController();
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(_probe(
      SubscriptionsPage(
        controller: app,
        engine: engine,
        askImportScope: true,
        onAskImportScopeChanged: (_) {},
      ),
      bottomInset: 34,
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('No subscriptions yet'), findsOneWidget);
    expect(find.text('Add subscription'), findsWidgets);
    // Lazy slivers now (CustomScrollView + SliverPadding), not
    // one eager ListView; the bottom clearance contract is
    // unchanged.
    final SliverPadding sliverPadding =
        tester.widget<SliverPadding>(find.byType(SliverPadding).first);
    expect(sliverPadding.padding.resolve(TextDirection.ltr).bottom,
        AppSpacing.pageBottom + 34);
    // Segmented control keeps >=44 height with long EN labels.
    expect(tester.getSize(find.byType(SegmentedCapsule)).height,
        greaterThanOrEqualTo(44));
  });

  testWidgets('region badge keeps square size under squeeze and 2x text',
      (WidgetTester tester) async {
    _setView(tester);
    await tester.pumpWidget(_probe(
      const Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'A very long fake node name that wants all the width',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                RegionBadge(code: 'HK'),
                RegionBadge(code: 'JP', size: 48),
                RegionBadge(code: '--'),
              ],
            ),
            SizedBox(
              width: 100,
              child: Row(
                children: <Widget>[
                  Expanded(child: Text('squeeze')),
                  RegionBadge(code: 'US'),
                ],
              ),
            ),
          ],
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    final List<Size> sizes = <Size>[
      for (final Finder f in find
          .byType(RegionBadge)
          .evaluate()
          .map((Element e) => find.byWidget(e.widget)))
        tester.getSize(f),
    ];
    expect(sizes[0], const Size(32, 32));
    expect(sizes[1], const Size(48, 48));
    expect(sizes[2], const Size(32, 32));
    expect(sizes[3], const Size(32, 32));
  });

  testWidgets('segmented capsule long labels wrap, equal 44+ heights',
      (WidgetTester tester) async {
    _setView(tester);
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: SegmentedCapsule(
          options: const <String>[
            'Destinations 123',
            'Connections 45',
            'Closed 678',
          ],
          selected: 'Destinations 123',
          onSelected: (_) {},
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    final List<double> heights = <double>[
      for (final String label in <String>[
        'Destinations 123',
        'Connections 45',
        'Closed 678',
      ])
        tester
            .getSize(find.ancestor(
              of: find.text(label),
              matching: find.byType(InkWell),
            ))
            .height,
    ];
    for (final double h in heights) {
      expect(h, greaterThanOrEqualTo(44));
      expect(h, heights.first);
    }
  });

  testWidgets('tag chip long label ellipsizes within cap, semantics full',
      (WidgetTester tester) async {
    _setView(tester);
    const String long = 'A very long fake protocol tag label here';
    await tester.pumpWidget(_probe(
      const Padding(
        padding: EdgeInsets.all(16),
        child: Wrap(
          children: <Widget>[TagChip(label: long)],
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(TagChip)).width, lessThanOrEqualTo(200));
    expect(_exceeded(tester, long), isTrue);
    expect(find.bySemanticsLabel(long), findsOneWidget);
  });

  testWidgets('choice chips and metric tile wrap at full size, never clip',
      (WidgetTester tester) async {
    _setView(tester);
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ChoiceChips(
              options: const <String>['A very long fake choice label'],
              selected: 'A very long fake choice label',
              onSelected: (_) {},
            ),
            const SizedBox(height: 16),
            const SizedBox(
              width: 140,
              child: MetricTile(
                label: 'Availability',
                value: '12345.6',
                unit: 'Mbps',
                detail: 'fake detail line',
              ),
            ),
          ],
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(
      tester
          .getSize(find.ancestor(
            of: find.text('A very long fake choice label'),
            matching: find.byType(InkWell),
          ))
          .height,
      greaterThanOrEqualTo(44),
    );
    expect(_exceeded(tester, '12345.6'), isFalse);
    // No FittedBox shrink anywhere in the tile: the value wraps
    // at its normal 22px (x2 text scale) instead.
    expect(
      find.ancestor(of: find.text('12345.6'), matching: find.byType(FittedBox)),
      findsNothing,
    );
    expect(tester.widget<Text>(find.text('12345.6')).maxLines, isNull);
  });

  testWidgets('traffic chart legend wraps at 320px 2x, no overflow',
      (WidgetTester tester) async {
    _setView(tester);
    await tester.pumpWidget(_probe(
      const Padding(
        padding: EdgeInsets.all(16),
        child: TrafficChart(
          samples: <TrafficSample>[
            TrafficSample(
                label: '12:00', downloadMbps: 123.4, uploadMbps: 56.7),
            TrafficSample(
                label: '12:01', downloadMbps: 234.5, uploadMbps: 67.8),
          ],
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('234.5'), findsOneWidget);
    expect(find.text('Mbps · 近 24 分钟'), findsOneWidget);
  });

  testWidgets('node picker row at 320px 2x keeps badge square, no overflow',
      (WidgetTester tester) async {
    _setView(tester);
    const ExitNode node = ExitNode(
      id: 'fake1',
      name: 'Fake Node With A Long Name',
      regionCode: 'HK',
      regionName: 'Hong Kong',
      city: 'Fake City',
      protocol: 'Hysteria2',
      latencyMs: 123,
      jitterMs: 4,
      lossPercent: 0.5,
      score: 88,
      loadPercent: 10,
      uptimePercent: 99,
      downloadMbps: 100,
      uploadMbps: 50,
      exitIp: '192.0.2.1',
      sourceName: 'Fake Source',
      tags: <String>['fake-tag'],
    );
    await tester.pumpWidget(_probe(
      Padding(
        padding: const EdgeInsets.all(16),
        child: NodePickerRow(node: node, selected: true, onTap: () {}),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(RegionBadge)), const Size(32, 32));
  });

  testWidgets('subscriptions with nodes EN 320px 2x: tabs do not overflow',
      (WidgetTester tester) async {
    _setView(tester);
    final AppController app = AppController();
    app.state.subscriptions.add(Subscription(
      id: 'sub1',
      name: 'Fake Subscription',
      url: 'https://example.com/sub',
      nodes: <ProxyNode>[
        for (int i = 0; i < 3; i++)
          ProxyNode(
            id: 'n$i',
            name: 'Fake Node $i With Long Name',
            protocol: ProxyProtocol.vless,
            server: 'fake$i.example.com',
            port: 443,
            uuid: '00000000-0000-4000-8000-000000000001',
            region: 'HK',
            subscriptionId: 'sub1',
          ),
      ],
      lastUpdatedAt: DateTime(2026, 12, 1),
    ));
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await tester.pumpWidget(_probe(
      SubscriptionsPage(
        controller: app,
        engine: engine,
        askImportScope: true,
        onAskImportScopeChanged: (_) {},
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    // All-nodes tab: filter capsules + sort + node rows.
    await tester.scrollUntilVisible(find.textContaining('All ·').first, 100,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.textContaining('All ·').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    // Exits tab: three expanded capsule actions wrap, not shrink.
    await tester.scrollUntilVisible(find.textContaining('Exit ·').first, 100,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.textContaining('Exit ·').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'SectionCard trailing right-anchored in bottom row below '
      'body (three-zone)', (WidgetTester tester) async {
    _setView(tester);
    await tester.pumpWidget(_probe(
      const SectionCard(
        title: 'Now',
        subtitle: 'This session',
        trailing: IconButton(
          key: Key('info-trailing'),
          constraints: BoxConstraints(minWidth: 44, minHeight: 44),
          icon: Icon(Icons.info_outline, size: 19),
          onPressed: null,
        ),
        child: Text('body'),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final Rect card = tester.getRect(find.byType(SectionCard));
    final Rect icon = tester.getRect(find.byKey(const Key('info-trailing')));
    // 滚动卡三区：上区标题，中区滚动屏整宽（副标题
    // 在屏内）+ body 在其下，lone trailing 主操作
    // 进下区同一行、贴右下，不再排右侧开关列与
    // 正文并排。
    final Rect screen = tester
        .getRect(find.byKey(const ValueKey<String>('scroll-info-screen')));
    // 边框 1 + 卡内边距 18：滚动屏占满卡内宽。
    expect(screen.left, closeTo(card.left + 19, 1));
    expect(screen.width, closeTo(card.width - 38, 1));
    expect(tester.getTopLeft(find.text('body')).dy,
        greaterThan(tester.getBottomLeft(find.text('This session')).dy - 1));
    expect(icon.center.dx, greaterThan(card.center.dx));
    expect(icon.top,
        greaterThanOrEqualTo(tester.getBottomLeft(find.text('body')).dy - 1));
    expect(icon.bottom, lessThanOrEqualTo(card.bottom));
    expect(icon.right, lessThanOrEqualTo(card.right - 19 + 0.5));
    expect(icon.right, greaterThan(card.right - 19 - 44));
    expect(icon.height, lessThanOrEqualTo(32 * 1.6));
  });
}
