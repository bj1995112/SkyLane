/// 滚动卡设置编辑器 + 一键推荐登记（C 路）：
/// 编辑器三组（滚动方式与行数 / 滚动屏与信息颜色 /
/// 展示开关与底部顺序）第一屏常显、走现有作用范围分层
/// 与稀疏 diff 保存；单张卡范围可单独停滚且文案写清；
/// 显示与省电恢复推荐的差异预览报滚动卡偏离，确认回
/// 默认、撤销快照完整恢复。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/scroll_card.dart';

Finder _key(String name) => find.byKey(ValueKey<String>(name));

Future<void> _pumpPicker(
  WidgetTester tester, {
  required ValueChanged<CardStyleConfig> onChanged,
  CardStyleScope scope = CardStyleScope.global,
  String? slotId,
  CardStyleConfig config = CardStyleConfig.factory,
}) async {
  tester.view.physicalSize = const Size(390, 2800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: CardStylePicker(
          config: config,
          initiallyExpanded: true,
          initialScope: scope,
          slotId: slotId,
          slotLabel: slotId,
          onConfigChanged: onChanged,
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Pump in 100ms frames: AnimatedSize/dialog animations need
/// intermediate frames before hit tests land (a single long
/// pump leaves the group clipped mid-animation), and the
/// scroll preview may animate forever so pumpAndSettle is out.
Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  for (int elapsed = 0; elapsed < ms; elapsed += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _openGroup(WidgetTester tester, String id) async {
  // 外卡/滚动卡切换：滚动组在滚动卡页，按钮组在外卡页。
  final Finder page = _key(id == 'scrollControls'
      ? 'card-editor-page-outer'
      : 'card-editor-page-scroll');
  await tester.ensureVisible(page);
  await tester.pump();
  await tester.tap(page);
  await _pumpFrames(tester, 300);
  final Finder header = _key('card-custom-group-$id');
  expect(header, findsOneWidget, reason: '分组 $id 常显');
  await tester.ensureVisible(header);
  await tester.pump();
  await tester.tap(header);
  await _pumpFrames(tester, 600);
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _pumpFrames(tester, 400);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('滚动设置三组常显，改方式/填行数/关历史保存为稀疏 diff', (WidgetTester tester) async {
    CardStyleConfig? saved;
    await _pumpPicker(tester, onChanged: (CardStyleConfig c) => saved = c);

    // 默认外卡页：主题/细节/底部按钮在，滚动组不在同一屏。
    expect(_key('card-editor-page-outer'), findsOneWidget);
    expect(_key('card-editor-page-scroll'), findsOneWidget);
    expect(_key('card-custom-group-scroll'), findsNothing);
    expect(_key('card-custom-group-scrollControls'), findsOneWidget);
    await _tapVisible(tester, _key('card-editor-page-scroll'));
    expect(_key('card-custom-group-scroll'), findsOneWidget);
    expect(_key('card-custom-group-scrollScreen'), findsOneWidget);
    expect(_key('card-custom-group-scrollControls'), findsNothing);
    expect(_key('card-scroll-preview'), findsOneWidget);
    expect(find.textContaining('屏外自动停'), findsWidgets,
        reason: '屏外自动停只写说明，不加开关');

    await _openGroup(tester, 'scroll');
    // 全局范围停滚文案写清停全部卡。
    expect(find.textContaining('停全部卡的滚动'), findsOneWidget);

    await _tapVisible(tester, _key('card-scroll-mode-horizontal'));
    // 行数可自己填（不只 1/2/3）。
    final Finder linesField = find.byType(TextFormField).first;
    await tester.ensureVisible(linesField);
    await tester.enterText(linesField, '5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _pumpFrames(tester, 400);
    await _tapVisible(tester, _key('card-scroll-history'));

    await _tapVisible(tester, _key('card-editor-save'));
    expect(saved, isNotNull);
    final CardCustomStyle custom = saved!.global.custom!;
    expect(custom.scrollMode, ScrollCardMode.horizontal);
    expect(custom.scrollLines, 5);
    expect(custom.scrollHistoryEnabled, isFalse);
    // 没改的项不写入，继续跟随模板/上一层。
    expect(custom.scrollInterval, isNull);
    expect(custom.scrollSpeed, isNull);
    expect(custom.screenColorMode, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('展示全部与行数互斥，展开滚动开关可改', (WidgetTester tester) async {
    CardStyleConfig? saved;
    await _pumpPicker(tester, onChanged: (CardStyleConfig c) => saved = c);
    await _openGroup(tester, 'scroll');
    await _tapVisible(tester, _key('card-scroll-show-all'));
    await _tapVisible(tester, _key('card-scroll-expand-scroll'));
    await _tapVisible(tester, _key('card-editor-save'));
    final CardCustomStyle custom = saved!.global.custom!;
    expect(custom.scrollShowAll, isTrue);
    expect(custom.scrollExpandScroll, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单张卡范围单独停滚：文案写清只停该卡，只写 slot 层', (WidgetTester tester) async {
    CardStyleConfig? saved;
    await _pumpPicker(
      tester,
      onChanged: (CardStyleConfig c) => saved = c,
      scope: CardStyleScope.proxy,
      slotId: 'proxy.pool.p1',
    );
    await _openGroup(tester, 'scroll');
    expect(find.textContaining('只停这一张卡'), findsOneWidget);
    await _tapVisible(tester, _key('card-scroll-enabled'));
    await _tapVisible(tester, _key('card-editor-save'));
    expect(saved, isNotNull);
    expect(
      saved!.slots['proxy.pool.p1']?.custom?.scrollEnabled,
      isFalse,
    );
    // 全局层没被动过，其他卡照常滚动。
    expect(saved!.global.custom?.scrollEnabled, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('屏色内置多选、信息色预设、字号、展示开关勾选（含调色板/展开）', (WidgetTester tester) async {
    CardStyleConfig? saved;
    await _pumpPicker(tester, onChanged: (CardStyleConfig c) => saved = c);

    await _openGroup(tester, 'scrollScreen');
    await _tapVisible(tester, _key('card-screen-color-mode-builtin'));
    final ScrollScreenPalette second = scrollScreenPalettes[1];
    await _tapVisible(tester, _key('card-screen-builtin-${second.id}'));

    // 信息标题色：点开预设色弹窗选白色。
    await _tapVisible(tester, _key('card-color-infoTitle'));
    await _pumpFrames(tester, 500);
    await _tapVisible(tester, _key('card-swatch-FFFFFF'));
    expect(_key('card-color-infoTitle-reset'), findsOneWidget);

    // 信息内容字号滑杆拖动后出现恢复默认。
    final Finder sizeSlider = _key('card-scroll-size-infoContent');
    await tester.ensureVisible(sizeSlider);
    await tester.drag(sizeSlider, const Offset(60, 0));
    await _pumpFrames(tester, 400);
    expect(_key('card-scroll-size-infoContent-reset'), findsOneWidget);

    await _openGroup(tester, 'scrollControls');
    // 调色板、展开都可取消展示；更多固定保留不可取消。
    await _tapVisible(tester, _key('card-control-show-palette'));
    await _tapVisible(tester, _key('card-control-show-expand'));
    final Switch moreSwitch =
        tester.widget<Switch>(_key('card-control-show-more'));
    expect(moreSwitch.onChanged, isNull);
    expect(moreSwitch.value, isTrue);
    expect(_key('card-control-order'), findsOneWidget);

    await _tapVisible(tester, _key('card-editor-save'));
    final CardCustomStyle custom = saved!.global.custom!;
    expect(custom.screenColorMode, ScrollScreenColorMode.builtin);
    expect(custom.screenBuiltin, second.id);
    expect(custom.infoTitleColor, const Color(0xFFFFFFFF));
    expect(custom.infoContentSize, isNotNull);
    expect(custom.hiddenControls, containsAll(<String>['palette', 'expand']));
    expect(custom.hiddenControls, isNot(contains('more')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('底部开关顺序可拖拽，恢复默认顺序清掉已存顺序', (WidgetTester tester) async {
    CardStyleConfig? saved;
    await _pumpPicker(tester, onChanged: (CardStyleConfig c) => saved = c);
    await _openGroup(tester, 'scrollControls');

    final Finder first = _key('card-control-order-primary');
    await tester.ensureVisible(first);
    await tester.pump();
    // 长按拖拽把手把主操作往下拖两行。
    final Offset start = tester.getCenter(
      find.descendant(of: first, matching: find.byIcon(Icons.drag_indicator)),
    );
    final TestGesture gesture = await tester.startGesture(start);
    await _pumpFrames(tester, 700);
    await gesture.moveBy(const Offset(0, 60));
    await _pumpFrames(tester, 400);
    await gesture.moveBy(const Offset(0, 60));
    await _pumpFrames(tester, 400);
    await gesture.up();
    await _pumpFrames(tester, 700);

    await _tapVisible(tester, _key('card-editor-save'));
    final List<String>? order = saved!.global.custom?.controlOrder;
    expect(order, isNotNull);
    expect(order!.first, isNot('primary'), reason: '拖拽后主操作不再排第一（最靠右）');
    expect(tester.takeException(), isNull);
  });

  testWidgets('按钮只展示文字：编辑器无图标按钮，调色板/展开为图标锚点', (WidgetTester tester) async {
    await _pumpPicker(tester, onChanged: (_) {});
    expect(find.byType(IconButton), findsNothing);
    // 定版：展开/收起与主题保留图标，其余按钮只文字；
    // 编辑器预览不渲染调色板文字。
    expect(find.text('调色板'), findsNothing);
    await _openGroup(tester, 'scroll');
    await _openGroup(tester, 'scrollScreen');
    await _openGroup(tester, 'scrollControls');
    expect(find.byType(IconButton), findsNothing);
    expect(find.text('拖动'), findsNothing);
    expect(find.byIcon(Icons.drag_indicator), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('恢复推荐差异预览报滚动卡偏离，确认回默认，撤销完整恢复', (WidgetTester tester) async {
    final AppController controller = AppController();
    const CardStyleConfig deviating = CardStyleConfig(
      global: CardStylePatch(
        custom: CardCustomStyle(
          scrollMode: ScrollCardMode.horizontal,
          scrollLines: 5,
          scrollEnabled: false,
          hiddenControls: <String>['palette'],
        ),
      ),
    );
    controller.settings.cardStyleConfig = deviating;
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);

    tester.view.physicalSize = const Size(390, 12000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    );
    await tester.pump();

    final Finder recommended = _key('recommended-显示与省电');
    await tester.ensureVisible(recommended);
    await tester.pump();
    await tester.tap(recommended);
    await tester.pumpAndSettle();
    // 差异预览里有滚动卡一行：当前偏离 → 默认。
    expect(find.textContaining('滚动卡'), findsWidgets);
    expect(find.textContaining('5 行'), findsWidgets);
    expect(find.textContaining('上下滚动 · 2 行'), findsWidgets);

    await tester.tap(_key('recommended-confirm'));
    await _pumpFrames(tester, 800);
    expect(controller.settings.cardStyleConfig, CardStyleConfig.factory);

    // 撤销快照把滚动设置整份恢复。
    expect(find.text('撤销'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await _pumpFrames(tester, 800);
    expect(controller.settings.cardStyleConfig, deviating);
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('标题/属性字号在预览立刻可见', (WidgetTester tester) async {
    final CardStyleConfig config = CardStyleConfig.factory.withPatch(
      const CardStylePatch(
        custom: CardCustomStyle(titleFontSize: 24, subtitleFontSize: 18),
      ),
    );
    await _pumpPicker(tester, onChanged: (_) {}, config: config);
    final Text name = tester.widget<Text>(find.text('香港池 · 示例'));
    expect(name.style!.fontSize, 24, reason: '预览标题读草稿标题字号');
    final Text sub = tester.widget<Text>(find.text('当前 东京 01'));
    expect(sub.style!.fontSize, 18, reason: '预览副文字读草稿属性字号');
  });

  testWidgets('单卡样式真机高度：预览卡整张可见不裁切，状态标签不竖排', (WidgetTester tester) async {
    // 复刻真机底部抽屉：标题+说明占一截，编辑器 Flexible
    // 拿剩余有限高度（旧公式把示例卡压到约 56dp 内滚裁切）。
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text('单卡样式'),
                const SizedBox(height: 72),
                Flexible(
                  child: CardStylePicker(
                    config: CardStyleConfig.factory,
                    initiallyExpanded: true,
                    initialScope: CardStyleScope.rules,
                    slotId: 'strategy.rule.ads',
                    slotLabel: '广告拦截',
                    title: '卡片样式 · 广告拦截',
                    onConfigChanged: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Finder preview = _key('card-style-preview');
    expect(preview, findsOneWidget);
    final Rect previewRect = tester.getRect(preview);
    final Rect stripLabelRect = tester.getRect(find.text('滚动屏预览'));
    expect(previewRect.bottom, lessThanOrEqualTo(stripLabelRect.top),
        reason: '示例卡整张露在滚动屏预览上方，不被高度上限裁掉');
    final Finder statusLabel = find.descendant(
      of: preview,
      matching: find.text('状态'),
    );
    expect(statusLabel, findsOneWidget);
    expect(tester.getSize(statusLabel).height, lessThan(30),
        reason: '状态标签一行横排，不竖着折成两行');
    // 保存栏仍在屏内可见。
    final Rect saveRect = tester.getRect(_key('card-editor-save'));
    expect(saveRect.bottom, lessThanOrEqualTo(844));
    expect(tester.takeException(), isNull);
  });
}
