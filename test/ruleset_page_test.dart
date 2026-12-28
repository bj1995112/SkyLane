// Widget test: rule-set page layout — one-tap recommended and
// source picker at the top, recommended catalog collapsed, then
// search/filter and the grouped list. Plus async inspection of a
// large payload (background isolate path).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/custom_ruleset.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

void main() {
  testWidgets('ruleset page: recommended + source on top, catalog collapsed',
      (WidgetTester tester) async {
    final EngineController engine = EngineController(app: AppController());
    tester.view.physicalSize = const Size(780, 3600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StrategyPage(engine: engine, initialSubPage: '规则集'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    final double oneTapY =
        tester.getTopLeft(find.text('一键启用推荐规则集')).dy;
    final double sourceY = tester.getTopLeft(find.text('规则集来源')).dy;
    final double catalogY = tester.getTopLeft(find.text('推荐规则集')).dy;
    expect(oneTapY < sourceY, isTrue, reason: '一键推荐在来源之上');
    expect(sourceY < catalogY, isTrue, reason: '来源在推荐目录之上');
    expect(find.text('单选 · 默认 SagerNet'), findsOneWidget);

    // Catalog collapsed by default: no per-item add buttons yet.
    expect(find.text('添加'), findsOneWidget); // only header button
    await tester.tap(find.text('推荐规则集'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('添加').evaluate().length, greaterThan(1));
  });

  test('inspectRulesetBytesAsync parses a large text list', () async {
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i < 30000; i++) {
      buf.writeln('DOMAIN-SUFFIX,example$i.com');
    }
    final List<int> bytes = utf8.encode(buf.toString());
    expect(bytes.length, greaterThan(256 * 1024));
    final RulesetInspection result = await inspectRulesetBytesAsync(bytes);
    expect(result.format, 'source');
    expect(result.entryCount, 30000);
  });
}
