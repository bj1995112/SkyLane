// Layout audit (shell / dashboard / tools / settings): floating
// nav clearance with a large bottom safe-area inset, >=44px touch
// targets, compact one-tap / empty-state heights, and a
// 320px + 2x text overflow probe.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/pages/tools_page.dart';

const ExitNode _exit = ExitNode(
  id: 'n1',
  name: '节点一',
  regionCode: 'HK',
  regionName: '香港',
  city: '香港',
  protocol: 'VLESS',
  latencyMs: 0,
  jitterMs: 0,
  lossPercent: 0,
  score: 0,
  loadPercent: 0,
  uptimePercent: 0,
  downloadMbps: 0,
  uploadMbps: 0,
  exitIp: '',
  sourceName: '手动添加',
);

Widget _wrap(Widget child, {double bottomInset = 0, double textScale = 1}) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(320, 900),
        textScaler: TextScaler.linear(textScale),
        viewPadding: EdgeInsets.only(bottom: bottomInset),
        padding: EdgeInsets.only(bottom: bottomInset),
      ),
      child: Scaffold(body: child),
    ),
  );
}

DashboardPage _dashboard(AppController app, EngineController engine) {
  return DashboardPage(
    engine: engine,
    controller: app,
    exits: const <ExitNode>[_exit],
    selectedExit: _exit,
    onToggleConnection: () async {},
    onExitSelected: (_) {},
    onOpenProxy: () {},
  );
}

double _listBottomPadding(WidgetTester tester) {
  final ListView list = tester.widget<ListView>(find.byType(ListView).first);
  return (list.padding! as EdgeInsets).bottom;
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

  void setView(WidgetTester tester) {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  // Floating nav: 70 tall + 10 bottom gap + safe-area inset, plus a
  // breathing gap so the last row sits fully above the capsule.
  const double navTopFromBottom = 70 + 10 + 34;

  testWidgets('dashboard bottom padding clears nav + safe area',
      (WidgetTester tester) async {
    setView(tester);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    await tester.pumpWidget(_wrap(_dashboard(app, engine), bottomInset: 34));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_listBottomPadding(tester),
        greaterThanOrEqualTo(navTopFromBottom + 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tools bottom padding clears nav + safe area',
      (WidgetTester tester) async {
    setView(tester);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    await tester.pumpWidget(_wrap(
      ToolsPage(engine: engine, controller: app),
      bottomInset: 34,
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_listBottomPadding(tester),
        greaterThanOrEqualTo(navTopFromBottom + 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings (pushed page, no nav) still clears safe area',
      (WidgetTester tester) async {
    setView(tester);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    await tester.pumpWidget(_wrap(
      SettingsPage(engine: engine, controller: app),
      bottomInset: 34,
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_listBottomPadding(tester), greaterThanOrEqualTo(34 + 16));
    // One-tap recommended entry: full width but only 44 tall.
    final Finder all = find.byKey(const ValueKey<String>('recommended-all'));
    expect(all, findsOneWidget);
    expect(tester.getSize(all).height, lessThanOrEqualTo(48));
    expect(tester.getSize(all).height, greaterThanOrEqualTo(44));
    // Folded group header stays compact while keeping a >=44 target.
    final Finder header = find.ancestor(
      of: find.text('测速规则'),
      matching: find.byType(InkWell),
    );
    expect(header, findsWidgets);
    final double headerHeight = tester.getSize(header.first).height;
    expect(headerHeight, greaterThanOrEqualTo(44));
    expect(headerHeight, lessThanOrEqualTo(56));
    expect(tester.takeException(), isNull);
  });

  testWidgets('dashboard exit card: standard pool card, drag handle',
      (WidgetTester tester) async {
    setView(tester);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    app.setHomeExitCollapsed(false);
    app.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        'n1': (ms: 60, error: null),
      },
      source: 'urltest',
    );
    // Seed the engine node last: controller writes sync engine
    // nodes from the (empty) data layer in this harness. The
    // standard pool card resolves its current node from the
    // engine, so the flow line needs a real current node.
    engine.setNodes(<ProxyNode>[
      ProxyNode(
        id: 'n1',
        name: '节点一',
        protocol: ProxyProtocol.vless,
        server: 'n1.example.com',
        port: 443,
        uuid: '00000000-0000-4000-8000-000000000001',
        region: 'HK',
      ),
    ]);
    await tester.pumpWidget(_wrap(_dashboard(app, engine)));
    await tester.pump(const Duration(milliseconds: 300));
    // Home default exit is the standard pool card itself
    // (same as proxy/other routes): no home mode-note copy,
    // one-line flow explanation in the expanded ops area.
    expect(find.byKey(const ValueKey<String>('home-exit-mode-note')),
        findsNothing);
    final Finder flow = find.textContaining('走向：本机 → 当前选中节点 → 目标');
    await tester.scrollUntilVisible(flow, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(flow, findsWidgets);

    // Back to the top and enter card edit mode for the drag handle.
    await tester.drag(find.byType(ListView).first, const Offset(0, 2000));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('编辑首页卡片'));
    await tester.pump(const Duration(milliseconds: 300));
    final Finder handle = find.byType(ReorderableDragStartListener);
    expect(handle, findsWidgets);
    final Size handleSize = tester.getSize(handle.first);
    // F template: the handle keeps its natural 44 size and
    // is scaled (not squeezed) into the 32px slot, so its
    // layout size stays 44 while painting at slot height.
    expect(handleSize.width, greaterThanOrEqualTo(44));
    expect(handleSize.height, 44);
    expect(tester.takeException(), isNull);
  });

  testWidgets('top bar: title/version left, capsule+buttons right group',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    Future<void> pumpAt(double width, {double textScale = 1}) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(body: _dashboard(app, engine)),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    }

    addTearDown(tester.view.reset);
    // Wide: one row, capsule intrinsic width right-aligned
    // against the edit button, bell flush with the page edge.
    await pumpAt(800);
    final double titleLeft = tester.getTopLeft(find.text('SkyLane')).dx;
    expect(titleLeft, AppSpacing.page);
    expect(
      tester.getTopLeft(find.textContaining('版本')).dx,
      titleLeft,
    );
    final Finder capsule = find.ancestor(
      of: find.textContaining('未连接'),
      matching: find.byType(Container),
    );
    final double capsuleRight = tester.getTopRight(capsule.first).dx;
    final double editLeft = tester.getTopLeft(find.byTooltip('编辑首页卡片')).dx;
    expect(editLeft - capsuleRight, AppSpacing.sm);
    expect(
      tester.getTopRight(find.byTooltip('日志中心')).dx,
      800 - AppSpacing.page,
    );
    // Capsule is not stretched across the slack.
    expect(tester.getSize(capsule.first).width, lessThan(300));

    // Phone width: measured title + capsule + buttons fit, so
    // the capsule stays on the title row as part of the right
    // group (it used to drop below on an estimated threshold).
    // Test-font metrics are far wider than the device font, so
    // scale text down to device-like widths for this case.
    await pumpAt(390, textScale: 0.8);
    expect(tester.getTopLeft(find.text('SkyLane')).dx, AppSpacing.page);
    expect(
      (tester.getCenter(capsule.first).dy -
              tester.getCenter(find.text('SkyLane')).dy)
          .abs(),
      lessThan(10),
    );
    expect(
      tester.getTopLeft(find.byTooltip('编辑首页卡片')).dx -
          tester.getTopRight(capsule.first).dx,
      AppSpacing.sm,
    );
    expect(
      tester.getTopRight(find.byTooltip('日志中心')).dx,
      390 - AppSpacing.page,
    );

    // Truly narrow: capsule drops to row two, left-aligned with
    // the title/version column; buttons stay right on row one.
    await pumpAt(360);
    expect(
      tester.getTopLeft(capsule.first).dy,
      greaterThan(tester.getBottomLeft(find.text('SkyLane')).dy - 1),
    );
    expect(tester.getTopLeft(capsule.first).dx, AppSpacing.page);
    expect(
      tester.getTopRight(find.byTooltip('日志中心')).dx,
      360 - AppSpacing.page,
    );
  });

  testWidgets('320px + 2x text: dashboard/tools/settings do not overflow',
      (WidgetTester tester) async {
    setView(tester);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    final Map<String, Widget> pages = <String, Widget>{
      'dashboard': _dashboard(app, engine),
      'tools': ToolsPage(engine: engine, controller: app),
      'settings': SettingsPage(engine: engine, controller: app),
    };
    for (final MapEntry<String, Widget> page in pages.entries) {
      await tester.pumpWidget(_wrap(page.value, bottomInset: 34, textScale: 2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull, reason: page.key);
      for (int i = 0; i < 4; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -700));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull, reason: '${page.key} scroll $i');
      }
    }
  });
}
