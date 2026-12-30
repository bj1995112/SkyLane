/// 洞察批量加入规则：StrategyPage batch prefill (domains + packages)
/// opens 新建规则 as one 任一命中 (OR) rule — domains as suffixes,
/// IPs as ip_cidr /32 or /128, packages as app conditions, deduped,
/// with a generated name; placement/exit stay user-chosen in the
/// editor. The request counter opens each request exactly once,
/// including the first mount (strategy tab never visited), and the
/// old single-value props keep working.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

Future<void> _pump(
  WidgetTester tester,
  EngineController engine, {
  String? domain,
  String? package,
  List<String> domains = const <String>[],
  List<String> packages = const <String>[],
  String? name,
  int requestId = 1,
}) async {
  tester.view.physicalSize = const Size(900, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: StrategyPage(
        engine: engine,
        rulePrefillDomain: domain,
        rulePrefillPackage: package,
        rulePrefillDomains: domains,
        rulePrefillPackages: packages,
        rulePrefillName: name,
        ruleRequestId: requestId,
      ),
    ),
  ));
  await tester.pumpAndSettle(const Duration(milliseconds: 100));
}

/// Condition-row values live in text fields; the same string may
/// also appear in preview/summary text, so count fields only.
Finder _fieldWith(String text) => find.byWidgetPredicate(
      (Widget w) => w is EditableText && w.controller.text == text,
    );

EngineController _engine() {
  final EngineController engine = EngineController(app: AppController());
  engine.selectPreset('preset-full');
  return engine;
}

void main() {
  testWidgets('batch prefill dedupes, normalizes and saves as OR',
      (tester) async {
    final EngineController engine = _engine();
    addTearDown(engine.dispose);
    await _pump(
      tester,
      engine,
      domains: const <String>[
        'Example.COM.',
        'example.com',
        '192.0.2.1',
        '192.0.2.1/32',
        '2001:db8::1',
        '[2001:db8::1]:443',
      ],
      packages: const <String>[
        'com.example.app',
        'com.example.app',
        'com.example.other',
      ],
    );
    expect(find.text('新建规则'), findsOneWidget);
    // Generated name: first destination + total condition count.
    expect(find.text('example.com 等 5 项'), findsOneWidget);
    // Each deduped condition appears exactly once as a row value.
    expect(_fieldWith('example.com'), findsOneWidget);
    expect(_fieldWith('192.0.2.1/32'), findsOneWidget);
    expect(_fieldWith('2001:db8::1/128'), findsOneWidget);
    expect(_fieldWith('com.example.app'), findsOneWidget);
    expect(_fieldWith('com.example.other'), findsOneWidget);
    // Placement and exit are still the user's to pick in the editor.
    expect(find.text('放在哪里'), findsOneWidget);
    expect(find.text('处置方式'), findsOneWidget);
    expect(find.text('任一命中'), findsOneWidget);

    await tester.ensureVisible(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));

    final FlowPolicy saved = engine.profile.policies
        .singleWhere((FlowPolicy p) => p.name == 'example.com 等 5 项');
    expect(saved.flowClass.logic, FlowLogic.or);
    expect(saved.flowClass.domainSuffixes, <String>['example.com']);
    expect(
        saved.flowClass.ipCidrs, <String>['192.0.2.1/32', '2001:db8::1/128']);
    expect(saved.flowClass.packageNames,
        <String>['com.example.app', 'com.example.other']);
  });

  testWidgets('request id opens once; a new id opens the next batch',
      (tester) async {
    final EngineController engine = _engine();
    addTearDown(engine.dispose);
    await _pump(tester, engine,
        domains: const <String>['one.example.com'], requestId: 1);
    expect(find.text('新建规则'), findsOneWidget);

    await tester.ensureVisible(find.text('取消').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('新建规则'), findsNothing);

    // Rebuild with the same request id: no reopen.
    await _pump(tester, engine,
        domains: const <String>['one.example.com'], requestId: 1);
    expect(find.text('新建规则'), findsNothing);

    // A fresh request id opens again, with its own prefill and the
    // caller-provided name winning over the generated one.
    await _pump(tester, engine,
        domains: const <String>['two.example.com', 'three.example.com'],
        name: '第二批',
        requestId: 2);
    expect(find.text('新建规则'), findsOneWidget);
    expect(find.text('第二批'), findsOneWidget);
    expect(find.text('two.example.com'), findsOneWidget);
    expect(find.text('three.example.com'), findsOneWidget);
    expect(find.text('one.example.com'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('old single domain prop still prefills as ip_cidr',
      (tester) async {
    final EngineController engine = _engine();
    addTearDown(engine.dispose);
    await _pump(tester, engine, domain: '203.0.113.9');
    expect(find.text('新建规则'), findsOneWidget);
    expect(find.text('203.0.113.9/32'), findsOneWidget);
    // No caller name: the bare IP becomes the rule name.
    expect(find.text('203.0.113.9'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('old single package prop still prefills', (tester) async {
    final EngineController engine = _engine();
    addTearDown(engine.dispose);
    await _pump(tester, engine, package: 'com.example.single', name: '单应用');
    expect(find.text('新建规则'), findsOneWidget);
    expect(find.text('单应用'), findsOneWidget);
    expect(find.text('com.example.single'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('batch over the editable cap keeps hidden conditions',
      (tester) async {
    final EngineController engine = _engine();
    addTearDown(engine.dispose);
    await _pump(
      tester,
      engine,
      domains: <String>[
        for (int i = 0; i < 101; i++) 'd$i.example.com',
      ],
    );
    expect(find.text('新建规则'), findsOneWidget);
    expect(find.textContaining('共 101 条条件'), findsOneWidget);
    await tester.ensureVisible(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    final FlowPolicy saved = engine.profile.policies
        .singleWhere((FlowPolicy p) => p.name == 'd0.example.com 等 101 个目的地');
    expect(saved.flowClass.logic, FlowLogic.or);
    expect(saved.flowClass.domainSuffixes, hasLength(101));
    expect(saved.flowClass.domainSuffixes.last, 'd100.example.com');
  });
}
