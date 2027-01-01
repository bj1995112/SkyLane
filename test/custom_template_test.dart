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

  test('explicit names reject duplicates and rename syncs active scene', () {
    final EngineController engine = EngineController(app: AppController());
    final RoutingProfile saved = engine.copyCurrentToUserScene(name: '出差专用')!;
    expect(engine.profile.name, '出差专用');
    expect(engine.copyCurrentToUserScene(name: '出差专用'), isNull);
    expect(engine.userScenarios.length, 1);
    expect(engine.profile.id, saved.id);

    final RoutingProfile second = engine.copyCurrentToUserScene(name: '家里')!;
    expect(engine.renameUserScene(second.id, '出差专用'), isNull);
    expect(engine.profile.name, '家里');
    final RoutingProfile renamed = engine.renameUserScene(second.id, '家里专用')!;
    expect(renamed.id, second.id);
    expect(engine.profile.name, '家里专用');
    expect(
      engine.userScenarios
          .firstWhere((RoutingProfile s) => s.id == second.id)
          .name,
      '家里专用',
    );
    expect(engine.activeSceneDirty, isFalse);

    _flipFirstPolicy(engine);
    expect(engine.activeSceneDirty, isTrue);
    expect(engine.renameUserScene(second.id, '家里改名')!.name, '家里改名');
    expect(engine.profile.name, '家里改名');
    expect(engine.activeSceneDirty, isTrue,
        reason: 'renaming must not save or discard wiring edits');

    // Built-in template names themselves are not renameable
    // through the user-scene path.
    expect(engine.renameUserScene('preset-daily', '我的日常'), isNull);
  });

  test('copy preset duplicate name does not switch templates', () {
    final EngineController engine = EngineController(app: AppController());
    engine.copyCurrentToUserScene(name: '隐私 · 我的版');
    final String beforeId = engine.profile.id;
    expect(
      engine.copyPresetToUserScene('preset-privacy', name: '隐私 · 我的版'),
      isNull,
    );
    expect(engine.profile.id, beforeId);
    expect(engine.userScenarios.length, 1);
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
    expect(find.text('复制为规则模板'), findsNothing);
    expect(find.text('更新此模板'), findsNothing);
    await tester.tap(find.text('切换场景'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('自定义模板'), findsOneWidget);
    expect(find.text('复制当前方案并编辑'), findsOneWidget);
    expect(find.text('复制编辑'), findsWidgets);
    expect(find.text('开始自定义'), findsNothing);
    expect(find.text('把当前方案存为规则模板'), findsNothing);
    await tester.tap(find.text('复制当前方案并编辑'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('给规则模板命名'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('scene-name-field')), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey<String>('scene-name-field')), '出差专用');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('复制并编辑'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.activeIsUserScene, isTrue);
    expect(engine.profile.name, '出差专用');
    expect(find.text('出差专用'), findsWidgets);
    expect(engine.userScenarios.length, 1);
    expect(find.text('复制为规则模板'), findsNothing);
    expect(find.text('更新此模板'), findsNothing);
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
    await tester.ensureVisible(find.text('更新此模板').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('更新此模板').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.id, sceneId);
    expect(engine.userScenarios.length, 1);
    expect(engine.activeSceneDirty, isFalse);
    expect(find.textContaining('已修改未保存'), findsNothing);

    // Current custom scene rename syncs the hero immediately.
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-menu')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('重命名模板'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey<String>('scene-name-field')), '家里专用');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('已有同名模板，请换一个名称'), findsNothing);
    await tester.tap(find.text('保存名称'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.name, '家里专用');
    expect(engine.userScenarios.single.name, '家里专用');
    expect(find.text('家里专用'), findsWidgets);

    // Rule Templates row rename rejects a duplicate inline.
    engine.copyCurrentToUserScene(name: '第二场景');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('切换场景'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('切换场景'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final Finder rowRename = find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.text('重命名'),
        )
        .first;
    await tester.scrollUntilVisible(rowRename, 300,
        scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(rowRename);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(rowRename);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.enterText(
        find.byKey(const ValueKey<String>('scene-name-field')), '家里专用');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('已有同名模板，请换一个名称'), findsOneWidget);
    final FilledButton saveButton =
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, '保存名称'));
    expect(saveButton.onPressed, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  });

  testWidgets('template sheet: five built-ins, rule-template area with full',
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
    await tester.tap(find.text('切换场景'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    // 内置区： exactly the five built-in cards (custom card aside),
    // 全局代理 / 全部直连 included, removed templates gone.
    expect(find.text('场景模板'), findsOneWidget);
    for (final String id in <String>[
      'preset-minimal',
      'preset-daily',
      'preset-privacy',
      'preset-global',
      'preset-direct',
    ]) {
      final Finder card = find.byKey(ValueKey<String>('scenario-card-$id'));
      await tester.scrollUntilVisible(card, 200,
          scrollable: find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.byType(Scrollable),
              )
              .at(1));
      expect(card, findsOneWidget, reason: id);
    }
    for (final String gone in <String>[
      'scenario-card-preset-streaming',
      'scenario-card-preset-work',
      'scenario-card-preset-game',
      'scenario-card-preset-recommended',
      'scenario-card-preset-full',
    ]) {
      expect(find.byKey(ValueKey<String>(gone)), findsNothing, reason: gone);
    }

    // 规则模板区： renamed, subscription/general sections merged
    // away, 全功能模板 pre-seeded with source label + copy-edit.
    expect(find.text('规则模板'), findsOneWidget);
    expect(find.text('我的场景'), findsNothing);
    expect(find.text('通用方案'), findsNothing);
    expect(find.text('订阅模板'), findsNothing);
    final Finder fullRow =
        find.byKey(const ValueKey<String>('preset-row-preset-full'));
    await tester.ensureVisible(fullRow);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('全功能模板'), findsOneWidget);
    expect(find.textContaining('预置 ·'), findsOneWidget);
    expect(find.textContaining('条策略全部启用'), findsOneWidget);
    expect(find.textContaining('内置规则集零下载'), findsOneWidget);
    expect(
      find.descendant(of: fullRow, matching: find.text('复制编辑')),
      findsOneWidget,
    );

    // Applying 全功能模板 from the rule-template area works.
    await tester.tap(find.descendant(of: fullRow, matching: find.text('应用')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final Finder confirm = find.textContaining('应用「全功能模板」');
    expect(confirm, findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.id, 'preset-full');
    expect(engine.profile.policies.every((p) => p.enabled), isTrue);
  });
}
