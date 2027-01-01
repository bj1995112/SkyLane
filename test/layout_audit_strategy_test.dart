// Layout-audit regressions for the strategy page: 320px wide,
// 2x text, English long labels, route-chain title squeezed by
// badges/buttons, and the match-simulator inputs.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/diagnostics_panel.dart';

Widget _wrap(
  Widget child, {
  double width = 320,
  double height = 1200,
  double textScale = 1,
  String language = SkyLanguage.zhHans,
  EdgeInsets viewPadding = EdgeInsets.zero,
}) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: SkyL10n(
      language: language,
      child: MediaQuery(
        data: MediaQueryData(
          size: Size(width, height),
          textScaler: TextScaler.linear(textScale),
          viewPadding: viewPadding,
          padding: viewPadding,
        ),
        child: Scaffold(body: child),
      ),
    ),
  );
}

void _setView(WidgetTester tester, double width, double height) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('EN + 320px + 2x text: Switch Scene does not overflow',
      (WidgetTester tester) async {
    _setView(tester, 320, 1200);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      StrategyPage(engine: engine),
      textScale: 2,
      language: SkyLanguage.english,
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Switch Scene'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // The tap target stays at least 44 tall and inside the card.
    final Finder button = find.ancestor(
      of: find.text('Switch Scene'),
      matching: find.byType(InkWell),
    );
    expect(button, findsWidgets);
    final Size size = tester.getSize(button.first);
    expect(size.height, greaterThanOrEqualTo(44));
    expect(size.width, lessThanOrEqualTo(320));
    // Scrolling the overview at 2x must not overflow either.
    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('rule table (legacy route-chain link): title not squeezed',
      (WidgetTester tester) async {
    _setView(tester, 320, 1600);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      StrategyPage(engine: engine, initialSubPage: '路由链'),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('国内直连'), 200,
        scrollable: find.byType(Scrollable).first);
    final Finder title = find.text('国内直连');
    expect(title, findsOneWidget);
    // Four CJK glyphs at body size need well over the ~32px the
    // old row (badge + two 48px arrow buttons) left for it.
    expect(tester.getSize(title).width, greaterThan(56));
    // The expanded card's operation segment is only the
    // written 「更多」 button (no separate 编辑条件 /
    // 编辑规则 button, no ⋯ icon); 编辑规则 lives in its
    // menu. The button is slot-height, centred in its
    // bottom-bar cell.
    await tester.ensureVisible(title);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(title);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('编辑条件'), findsNothing);
    expect(find.text('编辑规则'), findsNothing);
    final Finder ruleActions = find.byWidgetPredicate((Widget w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('policy-actions-') &&
        !(w.key! as ValueKey<String>).value.startsWith('policy-actions-row-'));
    expect(ruleActions, findsWidgets);
    expect(find.text('更多'), findsWidgets);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(tester.getSize(ruleActions.first).height, 32);
    await tester.ensureVisible(ruleActions.first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(ruleActions.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('编辑规则'), findsOneWidget);
  });

  testWidgets('rule table at 320px + 2x text does not overflow',
      (WidgetTester tester) async {
    _setView(tester, 320, 1600);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      StrategyPage(engine: engine, initialSubPage: '路由链'),
      textScale: 2,
    ));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(find.text('国内直连'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('国内直连'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('match simulator inputs stay one line tall at 320px',
      (WidgetTester tester) async {
    _setView(tester, 320, 1400);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      StrategyPage(engine: engine, initialSubPage: '链路追踪'),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    // Domain field: not stretched by a wrapping hint (was
    // 108px). The test font's square glyphs wrap the prefilled
    // domain to two lines, hence 72 rather than one real line.
    final Size domain = tester.getSize(find.byType(ProbeDomainField));
    expect(domain.height, lessThanOrEqualTo(72));
    // Common test conditions only: domain + real-app picker.
    // Port/protocol/process/Wi-Fi/source fields are the shared
    // policy condition editor folded under 高级条件.
    expect(find.textContaining('勾选才参与测试'), findsOneWidget);
    expect(find.byKey(const ValueKey('trace-check-domain')), findsOneWidget);
    expect(find.byKey(const ValueKey('trace-check-app')), findsOneWidget);
    expect(find.textContaining('真实请求 + 规则判定'), findsWidgets);
    expect(find.textContaining('选择应用（可选'), findsOneWidget);
    expect(find.text('高级条件（端口、网络、嗅探协议 · 已勾选 0 项）'), findsOneWidget);
    final Finder portField = find.byWidgetPredicate(
      (Widget w) => w is TextField && w.decoration?.hintText == '443',
    );
    expect(portField, findsNothing);
    await tester.ensureVisible(find.text('高级条件（端口、网络、嗅探协议 · 已勾选 0 项）'));
    await tester.tap(find.text('高级条件（端口、网络、嗅探协议 · 已勾选 0 项）'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(portField, findsOneWidget);
    expect(find.text('添加高级条件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('链路追踪 lives on tools, not strategy overview', (tester) async {
    _setView(tester, 390, 2400);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(StrategyPage(engine: engine)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.drag(find.byType(ListView).first, const Offset(0, -1600));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('链路追踪'), findsNothing);
    expect(find.text('匹配模拟'), findsNothing);
    // The tools-pushed traceOnly surface retains lookup + app pick.
    await tester.pumpWidget(_wrap(StrategyPage(
        key: const ValueKey('trace'), engine: engine, traceOnly: true)));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('规则集速查：'), findsOneWidget);
    expect(find.textContaining('勾选才参与测试'), findsOneWidget);
    expect(find.textContaining('选择应用（可选'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('traceOnly system back pops to tools, not strategy overview',
      (tester) async {
    _setView(tester, 390, 1600);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: StrategyPage(engine: engine, traceOnly: true),
              ),
            ),
          ),
          child: const Text('工具页入口'),
        ),
      ),
    ));
    await tester.tap(find.text('工具页入口'));
    await tester.pumpAndSettle();
    expect(find.textContaining('规则集速查：'), findsOneWidget);
    // System back: must pop the pushed trace route, revealing
    // the tools entry again — not switch the pushed copy to
    // the 策略 overview in place.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('工具页入口'), findsOneWidget);
    expect(find.text('切换场景'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy 匹配模拟 deep link lands on merged 链路追踪, 320px + 2x',
      (WidgetTester tester) async {
    _setView(tester, 320, 1600);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      StrategyPage(engine: engine, initialSubPage: '匹配模拟'),
      textScale: 2,
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('bottom padding clears the floating nav + safe area',
      (WidgetTester tester) async {
    _setView(tester, 390, 900);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(_wrap(
      StrategyPage(engine: engine),
      width: 390,
      height: 900,
      viewPadding: const EdgeInsets.only(bottom: 48),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    final ListView list = tester.widget<ListView>(find.byType(ListView).first);
    final EdgeInsets padding = list.padding! as EdgeInsets;
    // Floating nav: 70 tall + 10 gap + 48 safe-area inset = 128.
    expect(padding.bottom, greaterThanOrEqualTo(128));
    expect(tester.takeException(), isNull);
  });

  testWidgets('all strategy sub-pages at 320px + 2x do not overflow',
      (WidgetTester tester) async {
    _setView(tester, 320, 1400);
    for (final String page in <String>[
      '出口池',
      '规则集',
      '流分类',
      '流行为',
      '流策略',
      '命中分析',
    ]) {
      final EngineController engine = EngineController(app: AppController());
      await tester.pumpWidget(_wrap(
        StrategyPage(engine: engine, initialSubPage: page),
        height: 1400,
        textScale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull, reason: page);
      await tester.drag(find.byType(ListView).first, const Offset(0, -900));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull, reason: '$page scrolled');
    }
  });

  testWidgets('diagnostics panel at 320px + 2x does not overflow',
      (WidgetTester tester) async {
    _setView(tester, 320, 1400);
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    await tester.pumpWidget(_wrap(
      ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          DiagnosticsPanel(engine: engine, controller: app),
        ],
      ),
      height: 1400,
      textScale: 2,
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull, reason: 'leak');
    await tester.tap(find.text('解锁检测'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull, reason: 'unlock');
    await tester.drag(find.byType(ListView).first, const Offset(0, -900));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull, reason: 'unlock scrolled');
    await tester.drag(find.byType(ListView).first, const Offset(0, 900));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('泄漏检测').first);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull, reason: 'leak');
  });
}
