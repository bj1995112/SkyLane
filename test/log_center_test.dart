/// 日志中心: single log surface (设置 → 日志). Category
/// classification, real clear (all + filtered), badge follows,
/// and the widget filters/search.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/widgets/log_center.dart';

EngineController seeded() {
  final engine = EngineController(store: MemoryEngineStateStore());
  engine.debugIngestKernelEvent(
      const KernelLogEvent('info', '[core] INFO[0001] router: ok', 0));
  engine.debugIngestKernelEvent(const KernelLogEvent(
      'error',
      '[core] ERROR[0002] connection: open connection to '
          'example.com:443 using outbound/vless[HK]: dial tcp: '
          'connect: connection refused',
      0));
  engine.debugIngestKernelEvent(
      const KernelLogEvent('error', '[core] FATAL kernel exploded', 0));
  engine.debugIngestKernelEvent(const KernelLogEvent('info', '已连接 · TUN', 0));
  engine.debugIngestKernelEvent(const KernelLogEvent('warn', '规则集更新失败，将重试', 0));
  return engine;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('categories: core / engine / connection event', () {
    final engine = seeded();
    addTearDown(engine.dispose);
    final byMessage = <String, EngineLogEntry>{
      for (final e in engine.logs) e.message: e,
    };
    expect(byMessage['[core] INFO[0001] router: ok']!.categoryLabel, '内核');
    expect(byMessage['规则集更新失败，将重试']!.categoryLabel, '引擎');
    expect(
      engine.logs
          .firstWhere((e) => e.message.contains('connection refused'))
          .categoryLabel,
      '连接事件',
    );
    expect(byMessage['已连接 · TUN']!.isConnectionEvent, isTrue);
    expect(byMessage['[core] FATAL kernel exploded']!.isCore, isTrue);
  });

  test('clearLogs really deletes; badge follows; filtered clear', () {
    final engine = seeded();
    addTearDown(engine.dispose);
    expect(engine.logs, hasLength(5));
    // Routine refused excluded; FATAL counts.
    expect(engine.importantErrorCount, 1);

    final removed = engine.clearLogs(where: (e) => e.level == 'error');
    expect(removed, 2);
    expect(engine.logs, hasLength(3));
    expect(engine.importantErrorCount, 0);

    expect(engine.clearLogs(), 3);
    expect(engine.logs, isEmpty);
    expect(engine.notifications, isEmpty);
    expect(engine.clearLogs(), 0);
  });

  test('dns exchange failures aggregate across names, split by error',
      () {
    final engine = EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    // Per-address PTR failures against a broken DoH used to
    // land as one entry each (count 1), flooding log + badge.
    for (int i = 1; i <= 3; i++) {
      engine.debugIngestKernelEvent(KernelLogEvent(
          'error',
          '[core] ERROR[000$i] dns exchange failed for '
              '$i.0.0.203.in-addr.arpa IN PTR: unexpected HTTP '
              'response status 400',
          0));
    }
    // Same qtype, different error: separate entry. Different
    // qtype, same error: separate entry.
    engine.debugIngestKernelEvent(const KernelLogEvent(
        'error',
        '[core] ERROR[0010] dns exchange failed for '
            '9.0.0.203.in-addr.arpa IN PTR: context deadline exceeded',
        0));
    engine.debugIngestKernelEvent(const KernelLogEvent(
        'error',
        '[core] ERROR[0011] dns exchange failed for example.com '
            'IN A: unexpected HTTP response status 400',
        0));
    expect(engine.logs, hasLength(3));
    final ptr400 = engine.logs
        .firstWhere((e) => e.message.contains('IN PTR') && e.count == 3);
    // First name kept as the visible example.
    expect(ptr400.message, contains('1.0.0.203.in-addr.arpa'));
    expect(engine.importantErrorCount, 3);
  });

  testWidgets('log center filters by category/level and search',
      (tester) async {
    final engine = seeded();
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: <Widget>[LogCenterBody(engine: engine)],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('router: ok'), findsOneWidget);
    expect(find.textContaining('规则集更新失败'), findsOneWidget);
    expect(find.textContaining('全部 5'), findsOneWidget);

    // Category 连接: only connection events remain.
    await tester.tap(find.text('连接'));
    await tester.pump();
    expect(find.textContaining('connection refused'), findsOneWidget);
    expect(find.textContaining('router: ok'), findsNothing);

    // Back to all, level 错误.
    await tester.tap(find.text('全部'));
    await tester.pump();
    await tester.tap(find.text('错误'));
    await tester.pump();
    expect(find.textContaining('FATAL'), findsOneWidget);
    expect(find.textContaining('已连接'), findsNothing);

    // Search narrows further; no match shows empty state.
    await tester.enterText(find.byType(TextField), '不存在的词');
    await tester.pump();
    expect(find.text('没有匹配的日志'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await tester.pump();
    expect(find.textContaining('router: ok'), findsOneWidget);
  });

  testWidgets('clear button deletes for real after confirm', (tester) async {
    final engine = seeded();
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: <Widget>[LogCenterBody(engine: engine)],
          ),
        ),
      ),
    );
    await tester.pump();
    final Finder clearButton = find.text('清除全部日志').last;
    await tester.ensureVisible(clearButton);
    await tester.pumpAndSettle();
    await tester.tap(clearButton);
    await tester.pumpAndSettle();
    expect(find.text('清除全部日志？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '清除'));
    await tester.pumpAndSettle();
    expect(engine.logs, isEmpty);
    expect(find.text('暂无日志'), findsOneWidget);
  });
}
