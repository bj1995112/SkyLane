// Custom template, final design: copy-edit entries adopt the
// copy identity immediately; dirty state is derived from the
// saved snapshot, never page memory.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

void _flipFirstPolicy(EngineController engine) {
  final RoutingProfile p = engine.profile;
  engine.applyProfile(p.copyWith(policies: <FlowPolicy>[
    p.policies.first.copyWith(enabled: !p.policies.first.enabled),
    ...p.policies.skip(1),
  ]));
}

void main() {
  test('copy adopts identity, dirty derives, update keeps id', () {
    final EngineController engine = EngineController(app: AppController());
    final RoutingProfile saved = engine.copyCurrentToUserScene()!;
    expect(engine.profile.id, saved.id);
    expect(engine.profile.name, saved.name);
    expect(engine.activeIsUserScene, isTrue);
    expect(engine.activeSceneDirty, isFalse);
    _flipFirstPolicy(engine);
    expect(engine.activeSceneDirty, isTrue);
    final RoutingProfile updated = engine.updateActiveUserScene()!;
    expect(updated.id, saved.id);
    expect(engine.userScenarios.length, 1);
    expect(engine.activeSceneDirty, isFalse);
    _flipFirstPolicy(engine);
    expect(engine.discardActiveSceneEdits(), isTrue);
    expect(engine.activeSceneDirty, isFalse);
    final RoutingProfile second = engine.copyCurrentToUserScene(name: '第二份')!;
    expect(second.id, isNot(saved.id));
    expect(engine.userScenarios.length, 2);
    expect(engine.profile.id, second.id);
  });

  test('copy preset switches to copy and keeps rollback', () {
    final EngineController engine = EngineController(app: AppController());
    final String beforeId = engine.profile.id;
    final RoutingProfile saved =
        engine.copyPresetToUserScene('preset-privacy')!;
    expect(engine.profile.id, saved.id);
    expect(saved.name, contains('隐私'));
    expect(engine.activeSceneDirty, isFalse);
    expect(engine.hasSnapshot, isTrue);
    engine.rollbackSnapshot();
    expect(engine.profile.id, beforeId);
  });

  testWidgets('copy-edit flow: one tap, banner, update',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: StrategyPage(engine: engine)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('复制为我的场景'), findsOneWidget);
    expect(find.text('更新此场景'), findsNothing);
    await tester.tap(find.text('切换场景'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('自定义模板'), findsOneWidget);
    expect(find.text('复制当前方案并编辑'), findsOneWidget);
    expect(find.text('复制编辑'), findsWidgets);
    expect(find.text('开始自定义'), findsNothing);
    expect(find.text('把当前方案存为我的场景'), findsNothing);
    await tester.tap(find.text('复制当前方案并编辑'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.activeIsUserScene, isTrue);
    expect(engine.userScenarios.length, 1);
    expect(find.text('复制为我的场景'), findsNothing);
    expect(find.text('更新此场景'), findsNothing);
    await tester.scrollUntilVisible(find.byType(Switch).first, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.activeSceneDirty, isTrue);
    for (int i = 0;
        i < 6 && find.textContaining('已修改未保存').evaluate().isEmpty;
        i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, 600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.textContaining('已修改未保存'), findsOneWidget);
    expect(find.text('另存为'), findsOneWidget);
    expect(find.text('放弃修改'), findsOneWidget);
    final String sceneId = engine.profile.id;
    await tester.tap(find.text('更新此场景').first);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.id, sceneId);
    expect(engine.userScenarios.length, 1);
    expect(engine.activeSceneDirty, isFalse);
    expect(find.textContaining('已修改未保存'), findsNothing);
  });
}
