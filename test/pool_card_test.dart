import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_card.dart';

void main() {
  testWidgets('pool mode note: numeric, honest, one interval wording',
      (WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(builder: (BuildContext c) {
        ctx = c;
        return const SizedBox();
      }),
    ));
    // 450s reads the same everywhere (settings 7 分 30 秒）.
    expect(poolIntervalLabel(ctx, const Duration(seconds: 450)), '7 分 30 秒');
    expect(
      poolModeNote(ctx,
          type: SelectorType.smart,
          interval: const Duration(seconds: 450),
          toleranceMs: 100,
          manualFailoverEnabled: true),
      contains('智能：每 7 分 30 秒'),
    );
    expect(
      poolModeNote(ctx,
          type: SelectorType.failover,
          interval: const Duration(seconds: 120),
          toleranceMs: 0,
          manualFailoverEnabled: true),
      contains('容差 0'),
    );
    expect(
      poolModeNote(ctx,
          type: SelectorType.loadBalance,
          interval: const Duration(seconds: 120),
          toleranceMs: 50,
          manualFailoverEnabled: true),
      contains('不分摊连接'),
    );
    expect(poolModeShortLabel(SelectorType.smart), '智能');
  });

  testWidgets('PoolCardHeader: three lines, long name ellipsizes',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: PoolCardHeader(
          name: '流媒体池超长名称超长名称超长名称',
          modeLabel: '自动',
          modeColor: AppColors.accentBlue,
          regionCode: 'JP',
          currentLabel: '当前 日本专线01|BGP|流媒体超长节点名',
          metaLine: '45节点 · 健康40',
          timingLine: '02:18 已测 · 下次 02:33',
          latencyText: '122 ms',
          latencyColor: Colors.green,
          expanded: false,
          onTap: () {},
        ),
      ),
    ));
    expect(find.text('自动'), findsOneWidget);
    expect(find.textContaining('下次 02:33'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
