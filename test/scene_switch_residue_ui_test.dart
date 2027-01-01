// Scene-switch residue UI: counts/names come from the core
// SceneSwitchPreview (untouched old-template rules cancelled,
// user-edited ones kept by default with a cancel choice,
// unmarked stock/user rules never residue), the notice widget,
// the choice -> core enum mapping, and the strategy preview
// applying the picked choice for real.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/scene_switch_residue.dart';

FlowPolicy _policy(String id, String name) => FlowPolicy(
      id: id,
      name: name,
      flowClass: FlowClass(id: 'class-$id', name: name),
    );

SceneSwitchPreview _preview({
  List<FlowPolicy> cancelled = const <FlowPolicy>[],
  List<FlowPolicy> modified = const <FlowPolicy>[],
}) =>
    SceneSwitchPreview(
      current: minimalProfile(),
      landed: minimalProfile(),
      cancelled: cancelled,
      modified: modified,
      retainedModified: modified,
      discardedModified: const <FlowPolicy>[],
      retainedUserRules: const <FlowPolicy>[],
      subscriptionRetained: const <FlowPolicy>[],
      subscriptionStashed: const <FlowPolicy>[],
      subscriptionCleared: const <FlowPolicy>[],
      stashedPools: const <ExitPool>[],
      restoredPools: const <ExitPool>[],
      lines: const <String>[],
    );

EngineController _dailyWithEditedAi() {
  final EngineController engine = EngineController(app: AppController());
  engine.selectPreset('preset-daily');
  engine.applyProfile(engine.profile.copyWith(
    policies: <FlowPolicy>[
      for (final FlowPolicy p in engine.profile.policies)
        if (p.id == 'policy-ai') p.copyWith(name: 'AI 服务（我的）') else p,
    ],
  ));
  return engine;
}

void main() {
  group('core preview classification shown by the UI', () {
    test('fresh daily -> minimal: untouched rules cancelled, none modified',
        () {
      final EngineController engine = EngineController(app: AppController());
      engine.selectPreset('preset-daily');
      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      expect(preview.hasResidue, isTrue);
      expect(preview.cancelled, isNotEmpty);
      expect(preview.modified, isEmpty,
          reason: 'a fresh template must not read as user-edited: '
              '${preview.modified.map((FlowPolicy p) => p.id)}');
      final Set<String> minimalIds =
          minimalProfile().policies.map((FlowPolicy p) => p.id).toSet();
      for (final FlowPolicy p in preview.cancelled) {
        expect(minimalIds.contains(p.id), isFalse, reason: p.id);
      }
    });

    test('edited old-template rule moves to modified, rest stay cancelled', () {
      final EngineController engine = _dailyWithEditedAi();
      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      expect(
        preview.modified.map((FlowPolicy p) => p.id),
        contains('policy-ai'),
      );
      expect(
        preview.cancelled.map((FlowPolicy p) => p.id),
        isNot(contains('policy-ai')),
      );
      expect(preview.cancelled, isNotEmpty);
    });

    test('dedicated-pool definition edit counts as modified', () {
      final EngineController engine = EngineController(app: AppController());
      engine.selectPreset('preset-daily');
      final FlowPolicy ai = engine.profile.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-ai');
      engine.applyProfile(engine.profile.copyWith(
        pools: <ExitPool>[
          for (final ExitPool pool in engine.profile.pools)
            if (pool.id == ai.poolId)
              pool.copyWith(nodeIds: <String>['node-1'], includeAll: false)
            else
              pool,
        ],
      ));
      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      expect(
        preview.modified.map((FlowPolicy p) => p.id),
        contains('policy-ai'),
      );
    });

    test('unmarked user/stock rules are never old-template residue', () {
      final EngineController engine = EngineController(app: AppController());
      engine.selectPreset('preset-daily');
      // pol-* user rule plus a pre-marker stock rule with a
      // template-shaped id: the core counts both as user rules,
      // so neither may be claimed cancelled/modified (the old
      // UI fallback classification disagreed here).
      engine.applyProfile(engine.profile.copyWith(
        policies: <FlowPolicy>[
          _policy('pol-mine', '我的规则'),
          _policy('policy-foreign', '存量规则'),
          ...engine.profile.policies,
        ],
      ));
      final SceneSwitchPreview preview =
          engine.previewSceneSwitch('preset-minimal')!;
      final List<String> residueIds = <String>[
        ...preview.cancelled.map((FlowPolicy p) => p.id),
        ...preview.modified.map((FlowPolicy p) => p.id),
      ];
      expect(residueIds, isNot(contains('pol-mine')));
      expect(residueIds, isNot(contains('policy-foreign')));
      expect(
        preview.retainedUserRules.map((FlowPolicy p) => p.id),
        containsAll(<String>['pol-mine', 'policy-foreign']),
      );
    });

    test('choice maps onto the core enum', () {
      expect(ModifiedTemplateRuleChoice.keepAsUser.coreChoice,
          ModifiedRulesChoice.keepAsUser);
      expect(ModifiedTemplateRuleChoice.cancelWithTemplate.coreChoice,
          ModifiedRulesChoice.discard);
    });
  });

  testWidgets('notice states counts and defaults to keep-as-user',
      (WidgetTester tester) async {
    ModifiedTemplateRuleChoice? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SceneSwitchResidueNotice(
            preview: _preview(
              cancelled: <FlowPolicy>[
                _policy('policy-a', '流媒体'),
                _policy('policy-b', '游戏'),
              ],
              modified: <FlowPolicy>[_policy('policy-c', 'AI 服务')],
            ),
            oldSceneName: '日常',
            onChoiceChanged: (ModifiedTemplateRuleChoice c) => chosen = c,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey<String>('scene-residue-notice')),
        findsOneWidget);
    expect(find.textContaining('将取消 2 条旧模板规则'), findsOneWidget);
    expect(find.textContaining('有 1 条你改过的旧模板规则'), findsOneWidget);
    expect(find.textContaining('你自己新建的规则不受影响'), findsOneWidget);
    expect(chosen, isNull);
    final Finder keepRow =
        find.byKey(const ValueKey<String>('scene-residue-keep-modified'));
    expect(
      find.descendant(
          of: keepRow, matching: find.byIcon(Icons.radio_button_checked)),
      findsOneWidget,
    );
    await tester.tap(
        find.byKey(const ValueKey<String>('scene-residue-cancel-modified')));
    await tester.pump();
    expect(chosen, ModifiedTemplateRuleChoice.cancelWithTemplate);
    await tester.tap(keepRow);
    await tester.pump();
    expect(chosen, ModifiedTemplateRuleChoice.keepAsUser);
  });

  testWidgets('strategy preview shows residue and cancel choice applies',
      (WidgetTester tester) async {
    final EngineController engine = _dailyWithEditedAi();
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
    final Finder minimalCard =
        find.byKey(const ValueKey<String>('scenario-card-preset-minimal'));
    await tester.ensureVisible(minimalCard);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(
      find.descendant(of: minimalCard, matching: find.text('应用')),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey<String>('scene-residue-notice')),
        findsOneWidget);
    expect(find.textContaining('条旧模板规则'), findsWidgets);
    expect(find.textContaining('AI 服务（我的）'), findsWidgets);
    expect(find.textContaining('保留，变成我的规则'), findsOneWidget);
    expect(find.textContaining('跟旧模板一起取消'), findsOneWidget);
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('scene-residue-cancel-modified')));
    await tester.tap(
        find.byKey(const ValueKey<String>('scene-residue-cancel-modified')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.profile.id, 'preset-daily',
        reason: 'picking a choice must not apply the scene');
    // Applying now really discards the edited rule: the choice
    // reaches selectPreset as ModifiedRulesChoice.discard.
    await tester.tap(find.text('应用「极简」'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(engine.profile.id, 'preset-minimal');
    expect(
      engine.profile.policies.map((FlowPolicy p) => p.id),
      isNot(contains('policy-ai')),
      reason: 'cancel-with-template must drop the edited rule',
    );
  });
}
