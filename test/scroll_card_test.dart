// Scroll card （滚动卡）: settings model, four scroll modes,
// line-count / show-all, hold-to-pause, reduced motion,
// off-screen stop + resume, history store + sheet, and the
// flat layered fields on CardCustomStyle (global < scope <
// slot, so one card can stop scrolling while the rest keep
// going).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/scroll_card.dart';

List<ScrollInfoLine> _lines(int count) => <ScrollInfoLine>[
      for (int i = 1; i <= count; i++)
        ScrollInfoLine(label: '信息$i', value: 'value-$i'),
    ];

/// Fast settings: dwell 125ms, transition ~75ms.
ScrollCardSettings _fast({
  ScrollCardMode mode = ScrollCardMode.vertical,
  int lines = 2,
  bool showAll = false,
  bool scrollEnabled = true,
  bool expandScroll = false,
}) {
  return ScrollCardSettings(
    mode: mode,
    lines: lines,
    showAll: showAll,
    intervalSeconds: 0.5,
    speed: 4,
    scrollEnabled: scrollEnabled,
    expandScroll: expandScroll,
  );
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required List<ScrollInfoLine> lines,
  ScrollCardSettings? settings,
  bool expanded = false,
  bool paused = false,
  bool reduceMotion = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 320,
              child: ScrollInfoScreen(
                lines: lines,
                settings: settings ?? _fast(),
                expanded: expanded,
                paused: paused,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

/// One dwell + one transition.
Future<void> _step(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 140));
  await tester.pump(const Duration(milliseconds: 120));
}

void main() {
  group('ScrollCardSettings model', () {
    test('defaults: scrolling on, vertical, two lines', () {
      const ScrollCardSettings s = ScrollCardSettings.defaults;
      expect(s.mode, ScrollCardMode.vertical);
      expect(s.lines, 2);
      expect(s.showAll, isFalse);
      expect(s.scrollEnabled, isTrue);
      expect(s.historyEnabled, isTrue);
      expect(s.expandScroll, isFalse);
      expect(s.screenColorMode, ScrollScreenColorMode.followTheme);
      expect(s.hiddenControls, isEmpty);
      expect(s.controlOrder, isEmpty);
    });

    test('json round-trip keeps every field', () {
      const ScrollCardSettings s = ScrollCardSettings(
        mode: ScrollCardMode.flip,
        lines: 5,
        showAll: true,
        intervalSeconds: 4.5,
        speed: 1.5,
        scrollEnabled: false,
        historyEnabled: false,
        expandScroll: true,
        screenColorMode: ScrollScreenColorMode.custom,
        screenBuiltin: 'grape',
        screenColor: Color(0xFF112233),
        infoTitleColor: Color(0xFF445566),
        infoTitleSize: 15,
        infoContentColor: Color(0xFF778899),
        infoContentSize: 12,
        statusColor: Color(0xFFAA0000),
        statusSize: 14,
        hiddenControls: <String>{'palette', 'drag'},
        controlOrder: <String>['primary', 'more'],
      );
      expect(ScrollCardSettings.fromJson(s.toJson()), s);
      expect(ScrollCardSettings.fromJson(s.toJson()).hashCode, s.hashCode);
    });

    test('fromJson tolerates junk and clamps ranges', () {
      final ScrollCardSettings s =
          ScrollCardSettings.fromJson(<String, dynamic>{
        'mode': 'nope',
        'lines': 0,
        'intervalSeconds': 999,
        'speed': 0,
        'infoTitleSize': 100,
        'hiddenControls': <Object?>['more', 'more', '', 3],
      });
      expect(s.mode, ScrollCardMode.vertical);
      expect(s.lines, 1);
      expect(s.intervalSeconds, 30);
      expect(s.speed, 0.25);
      expect(s.infoTitleSize, 28);
      expect(s.hiddenControls, <String>{'more'});
      expect(s.scrollEnabled, isTrue);
    });

    test('copyWith clears nullable colours back to follow', () {
      const ScrollCardSettings s =
          ScrollCardSettings(screenColor: Color(0xFF000000));
      expect(s.copyWith(screenColor: null).screenColor, isNull);
      expect(s.copyWith().screenColor, const Color(0xFF000000));
    });

    test('at least six built-in palettes with the 定版 ids', () {
      expect(scrollScreenPalettes.length, greaterThanOrEqualTo(6));
      for (final String id in <String>[
        'deepSea',
        'inkGreen',
        'grape',
        'cream',
        'sunset',
        'inkBlack',
      ]) {
        expect(ScrollScreenPalette.byId(id), isNotNull, reason: id);
      }
      expect(ScrollScreenPalette.byId('missing'), isNull);
    });
  });

  group('CardCustomStyle flat scroll fields', () {
    test('empty style assembles the defaults (all cards scroll)', () {
      expect(
          const CardCustomStyle().scrollSettings, ScrollCardSettings.defaults);
      expect(const CardCustomStyle().isEmpty, isTrue);
    });

    test('layered merge: slot stops one card, rest keep settings', () {
      const CardCustomStyle global =
          CardCustomStyle(scrollMode: ScrollCardMode.fade, scrollLines: 3);
      const CardCustomStyle slot = CardCustomStyle(scrollEnabled: false);
      final ScrollCardSettings merged = slot.mergeOver(global).scrollSettings;
      expect(merged.scrollEnabled, isFalse);
      expect(merged.mode, ScrollCardMode.fade);
      expect(merged.lines, 3);
      // The global layer alone still scrolls.
      expect(global.scrollSettings.scrollEnabled, isTrue);
    });

    test('resolved style: global default, slot opt-out', () {
      const CardStyleConfig config = CardStyleConfig(
        global: CardStylePatch(custom: CardCustomStyle(scrollLines: 4)),
        slots: <String, CardStylePatch>{
          'proxy.pool.a':
              CardStylePatch(custom: CardCustomStyle(scrollEnabled: false)),
        },
      );
      final ScrollCardSettings other = config
          .resolve(scope: CardStyleScope.proxy, slotId: 'proxy.pool.b')
          .scrollSettings;
      expect(other.scrollEnabled, isTrue);
      expect(other.lines, 4);
      final ScrollCardSettings stopped = config
          .resolve(scope: CardStyleScope.proxy, slotId: 'proxy.pool.a')
          .scrollSettings;
      expect(stopped.scrollEnabled, isFalse);
      expect(stopped.lines, 4);
    });

    test('json round-trip + diff drops values equal to baseline', () {
      const CardCustomStyle style = CardCustomStyle(
        scrollMode: ScrollCardMode.horizontal,
        scrollLines: 6,
        scrollShowAll: true,
        scrollInterval: 2.5,
        scrollSpeed: 0.5,
        scrollEnabled: false,
        scrollHistoryEnabled: false,
        scrollExpandScroll: true,
        screenColorMode: ScrollScreenColorMode.builtin,
        screenBuiltin: 'inkGreen',
        screenColor: Color(0xFF102030),
        infoTitleColor: Color(0xFF203040),
        infoTitleSize: 16,
        infoContentColor: Color(0xFF304050),
        infoContentSize: 11,
        statusTextColor: Color(0xFFB3261E),
        statusTextSize: 15,
        hiddenControls: <String>['expand', 'palette'],
        controlOrder: <String>['remove', 'primary', 'more'],
      );
      expect(CardCustomStyle.fromJson(style.toJson()), style);
      expect(style.diffAgainst(style).isEmpty, isTrue);
      final CardCustomStyle diff =
          style.diffAgainst(const CardCustomStyle(scrollLines: 6));
      expect(diff.scrollLines, isNull);
      expect(diff.scrollMode, ScrollCardMode.horizontal);
      expect(diff.hiddenControls, <String>['expand', 'palette']);
    });

    test('copyWith clears, sanitized clamps', () {
      const CardCustomStyle style =
          CardCustomStyle(scrollLines: 99, screenColor: Color(0xFF000000));
      expect(style.sanitized().scrollLines, 50);
      expect(style.copyWith(screenColor: null).screenColor, isNull);
      expect(style.copyWith(scrollLines: 3).scrollLines, 3);
    });

    test('materialised template is complete with scroll defaults', () {
      for (final CardAppearance appearance in CardAppearance.values) {
        final CardStylePatch template =
            CardTemplates.of(appearance, SkyPalette.light);
        expect(template.custom!.isComplete, isTrue, reason: appearance.name);
        expect(template.custom!.scrollEnabled, isTrue);
        expect(template.custom!.scrollMode, ScrollCardMode.vertical);
        expect(template.custom!.scrollLines, 2);
        // Untouched materialised copy diffs back to nothing, so
        // saving it never freezes the scroll defaults.
        expect(template.custom!.diffAgainst(template.custom!).isEmpty, isTrue);
      }
      expect(CardTemplates.blank(SkyPalette.light).custom!.isComplete, isTrue);
    });
  });

  group('ScrollInfoScreen modes', () {
    testWidgets('vertical: window slides up one line per step',
        (WidgetTester tester) async {
      await _pumpScreen(tester, lines: _lines(5));
      expect(find.textContaining('value-1'), findsOneWidget);
      expect(find.textContaining('value-2'), findsOneWidget);
      expect(find.textContaining('value-3'), findsNothing);
      await _step(tester);
      expect(find.textContaining('value-1'), findsNothing);
      expect(find.textContaining('value-2'), findsOneWidget);
      expect(find.textContaining('value-3'), findsOneWidget);
      await _dispose(tester);
    });

    testWidgets('fade: cross-fades to the next line',
        (WidgetTester tester) async {
      await _pumpScreen(tester,
          lines: _lines(4), settings: _fast(mode: ScrollCardMode.fade));
      await _step(tester);
      expect(find.textContaining('value-2'), findsOneWidget);
      expect(find.textContaining('value-3'), findsOneWidget);
      expect(find.textContaining('value-1'), findsNothing);
      await _dispose(tester);
    });

    testWidgets('flip: flips a whole page at a time',
        (WidgetTester tester) async {
      await _pumpScreen(tester,
          lines: _lines(6), settings: _fast(mode: ScrollCardMode.flip));
      await _step(tester);
      expect(find.textContaining('value-3'), findsOneWidget);
      expect(find.textContaining('value-4'), findsOneWidget);
      expect(find.textContaining('value-1'), findsNothing);
      await _dispose(tester);
    });

    testWidgets('horizontal: marquees right-to-left, then next lines',
        (WidgetTester tester) async {
      await _pumpScreen(tester,
          lines: _lines(4), settings: _fast(mode: ScrollCardMode.horizontal));
      await tester.pump(const Duration(milliseconds: 50));
      final double x1 = tester.getTopLeft(find.textContaining('value-1')).dx;
      await tester.pump(const Duration(milliseconds: 300));
      final double x2 = tester.getTopLeft(find.textContaining('value-1')).dx;
      expect(x2, lessThan(x1), reason: 'moves leftwards');
      // Finish the cycle: the next pair takes over.
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.textContaining('value-3').evaluate().isNotEmpty) break;
      }
      expect(find.textContaining('value-3'), findsOneWidget);
      await _dispose(tester);
    });

    testWidgets('custom line count grows the card; fewer lines no blank',
        (WidgetTester tester) async {
      await _pumpScreen(tester, lines: _lines(6), settings: _fast(lines: 2));
      final double h2 = tester
          .getSize(find.byKey(const ValueKey<String>('scroll-info-screen')))
          .height;
      await _pumpScreen(tester, lines: _lines(6), settings: _fast(lines: 4));
      final double h4 = tester
          .getSize(find.byKey(const ValueKey<String>('scroll-info-screen')))
          .height;
      expect(h4, greaterThan(h2));
      expect(find.textContaining('value-4'), findsOneWidget);
      // Two lines with room for five: height of two, no blanks,
      // and no scrolling.
      await _pumpScreen(tester, lines: _lines(2), settings: _fast(lines: 5));
      final double hFew = tester
          .getSize(find.byKey(const ValueKey<String>('scroll-info-screen')))
          .height;
      expect(hFew, h2);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('value-1'), findsOneWidget);
      await _dispose(tester);
    });

    testWidgets('showAll and expanded-all render everything statically',
        (WidgetTester tester) async {
      await _pumpScreen(tester,
          lines: _lines(5), settings: _fast(showAll: true));
      for (int i = 1; i <= 5; i++) {
        expect(find.textContaining('value-$i'), findsOneWidget);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('value-1'), findsOneWidget);
      await _pumpScreen(tester, lines: _lines(5), expanded: true);
      for (int i = 1; i <= 5; i++) {
        expect(find.textContaining('value-$i'), findsOneWidget);
      }
      await _dispose(tester);
    });

    testWidgets('expanded with expandScroll keeps scrolling',
        (WidgetTester tester) async {
      await _pumpScreen(tester,
          lines: _lines(5),
          settings: _fast(expandScroll: true),
          expanded: true);
      expect(find.textContaining('value-3'), findsNothing);
      await _step(tester);
      expect(find.textContaining('value-3'), findsOneWidget);
      await _dispose(tester);
    });

    testWidgets(
        'long text wraps in full; screen height fixed at the '
        'configured rows, continuation scrolls in; never ellipsis',
        (WidgetTester tester) async {
      const String longValue = '香港高速专线节点名称很长很长很长很长很长很长'
          '很长很长很长很长很长很长很长很长';
      const List<ScrollInfoLine> lines = <ScrollInfoLine>[
        ScrollInfoLine(label: '当前', value: longValue),
        ScrollInfoLine(label: '成员', value: '45节点'),
        ScrollInfoLine(label: '延迟', value: '38 ms'),
      ];
      Finder longText() => find.byWidgetPredicate((Widget w) =>
          w is Text &&
          (w.textSpan?.toPlainText().contains(longValue) ?? false));
      double screenHeight() => tester
          .getSize(find.byKey(const ValueKey<String>('scroll-info-screen')))
          .height;
      double firstRowHeight() => tester
          .getSize(find.byKey(const ValueKey<String>('scroll-info-line-0')))
          .height;

      // Baseline: short lines, 2 configured rows.
      await _pumpScreen(tester, lines: _lines(3));
      final double shortScreenHeight = screenHeight();

      // 折叠上下滚动：长行换行全文不省略，但屏高固定
      // 为设定 2 行，与短行同高，不再一会儿两行一会儿
      // 三行。长行占满两视觉行，成员还没进来。
      await _pumpScreen(tester, lines: lines);
      Text text = tester.widget<Text>(longText());
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(firstRowHeight(), greaterThan(shortScreenHeight / 2));
      final double foldedScreenHeight = screenHeight();
      expect(foldedScreenHeight, closeTo(shortScreenHeight, 0.01));
      expect(find.textContaining('45节点'), findsNothing);

      // 上滚一视觉行：长行续行留在屏内，成员滚进来，
      // 屏高不变；再滚一行成员/延迟同屏，屏高仍不变。
      await _step(tester);
      expect(screenHeight(), closeTo(foldedScreenHeight, 0.01));
      expect(find.textContaining('45节点'), findsOneWidget);
      await _step(tester);
      expect(screenHeight(), closeTo(foldedScreenHeight, 0.01));
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(find.textContaining('38 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 行数调整不受影响：设定 3 行屏就高一行，
      // 长行两视觉行 + 成员同屏。
      await _pumpScreen(tester, lines: lines, settings: _fast(lines: 3));
      expect(screenHeight(), greaterThan(foldedScreenHeight));
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 淡入/翻页同样固定屏高。
      for (final ScrollCardMode mode in <ScrollCardMode>[
        ScrollCardMode.fade,
        ScrollCardMode.flip,
      ]) {
        await _pumpScreen(tester, lines: lines, settings: _fast(mode: mode));
        expect(screenHeight(), closeTo(foldedScreenHeight, 0.01),
            reason: mode.name);
        await _step(tester);
        expect(screenHeight(), closeTo(foldedScreenHeight, 0.01),
            reason: mode.name);
        expect(tester.takeException(), isNull);
      }

      // 展开全显不滚：换行全文可见，屏随全部内容长高，
      // 其余行也全显。
      await _pumpScreen(tester, lines: lines, expanded: true);
      text = tester.widget<Text>(longText());
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(screenHeight(), greaterThan(foldedScreenHeight));
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(find.textContaining('38 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // expandScroll 开：展开仍滚动口径，屏高与折叠
      // 一致固定，续行滚入后成员才出现。
      await _pumpScreen(tester,
          lines: lines, settings: _fast(expandScroll: true), expanded: true);
      text = tester.widget<Text>(longText());
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(screenHeight(), closeTo(foldedScreenHeight, 0.01));
      expect(find.textContaining('45节点'), findsNothing);
      await _step(tester);
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(screenHeight(), closeTo(foldedScreenHeight, 0.01));
      expect(tester.takeException(), isNull);
      await _dispose(tester);
    });

    testWidgets('scrollEnabled false / paused / reduced motion: static',
        (WidgetTester tester) async {
      await _pumpScreen(tester,
          lines: _lines(5), settings: _fast(scrollEnabled: false));
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('value-1'), findsOneWidget);
      expect(find.textContaining('value-3'), findsNothing);

      await _pumpScreen(tester, lines: _lines(5), paused: true);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('value-3'), findsNothing);

      await _pumpScreen(tester, lines: _lines(5), reduceMotion: true);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('value-1'), findsOneWidget);
      expect(find.textContaining('value-3'), findsNothing);
      await _dispose(tester);
    });

    testWidgets('hold to pause, release to continue',
        (WidgetTester tester) async {
      await _pumpScreen(tester, lines: _lines(5));
      final TestGesture gesture = await tester.startGesture(tester
          .getCenter(find.byKey(const ValueKey<String>('scroll-info-screen'))));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('value-1'), findsOneWidget);
      expect(find.textContaining('value-3'), findsNothing);
      await gesture.up();
      await _step(tester);
      expect(find.textContaining('value-3'), findsOneWidget);
      await _dispose(tester);
    });

    testWidgets('first line change restarts from the current selection',
        (WidgetTester tester) async {
      await _pumpScreen(tester, lines: _lines(5));
      await _step(tester);
      expect(find.textContaining('value-1'), findsNothing);
      final List<ScrollInfoLine> changed = <ScrollInfoLine>[
        const ScrollInfoLine(label: '当前', value: 'value-new'),
        ..._lines(5),
      ];
      await _pumpScreen(tester, lines: changed);
      expect(find.textContaining('value-new'), findsOneWidget);
      await _dispose(tester);
    });

    testWidgets('empty lines render nothing', (WidgetTester tester) async {
      await _pumpScreen(tester, lines: const <ScrollInfoLine>[]);
      expect(
          tester
              .getSize(find.byKey(const ValueKey<String>('scroll-info-screen')))
              .height,
          0);
      await _dispose(tester);
    });
  });

  group('off-screen stop / resume', () {
    testWidgets('below the fold does not scroll; scrolling in resumes',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: controller,
              children: <Widget>[
                const SizedBox(height: 700),
                ScrollInfoScreen(lines: _lines(5), settings: _fast()),
                const SizedBox(height: 700),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      // Built (cache extent) but off-screen: no scrolling.
      expect(
          find.textContaining('value-1', skipOffstage: false), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(
          find.textContaining('value-1', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('value-3', skipOffstage: false), findsNothing);

      // Scroll it into view: scrolling resumes.
      controller.jumpTo(500);
      await tester.pump();
      await _step(tester);
      expect(
          find.textContaining('value-3', skipOffstage: false), findsOneWidget);

      // Back off-screen: stops again where it is.
      controller.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(
          find.textContaining('value-2', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('value-4', skipOffstage: false), findsNothing);

      // And resumes once more on return.
      controller.jumpTo(500);
      await tester.pump();
      await _step(tester);
      expect(
          find.textContaining('value-4', skipOffstage: false), findsOneWidget);
      await _dispose(tester);
    });
  });

  group('history store + sheet', () {
    ScrollCardHistoryEntry entry(String id, String text,
            {String category = ScrollHistoryCategory.currentSwitch}) =>
        ScrollCardHistoryEntry(
            id: id,
            category: category,
            text: text,
            time: DateTime(2027, 1, 2, 12));

    test('keeps newest 50, drops repeats of the newest, persists', () {
      final List<List<ScrollCardHistoryEntry>> persisted =
          <List<ScrollCardHistoryEntry>>[];
      final ScrollCardHistoryStore store = ScrollCardHistoryStore(
          onPersist: (String key, List<ScrollCardHistoryEntry> entries) =>
              persisted.add(entries));
      for (int i = 0; i < 60; i++) {
        expect(store.add('card', entry('$i', '变化$i')), isTrue);
      }
      expect(store.entriesFor('card').length, 50);
      expect(store.entriesFor('card').first.text, '变化59');
      // Same category + text as newest: not a real change.
      expect(store.add('card', entry('x', '变化59')), isFalse);
      expect(store.entriesFor('card').length, 50);
      expect(persisted, isNotEmpty);
      store.clear('card');
      expect(store.hasHistory('card'), isFalse);
      expect(persisted.last, isEmpty);
    });

    test('export / import round-trip', () {
      final ScrollCardHistoryStore store = ScrollCardHistoryStore();
      store.add('a', entry('1', '甲'));
      store.add(
          'b', entry('2', '乙', category: ScrollHistoryCategory.speedTest));
      final ScrollCardHistoryStore restored = ScrollCardHistoryStore()
        ..importJson(store.exportJson());
      expect(restored.entriesFor('a'), store.entriesFor('a'));
      expect(restored.entriesFor('b'), store.entriesFor('b'));
    });

    testWidgets('sheet lists, taps and clears', (WidgetTester tester) async {
      ScrollCardHistoryEntry? tapped;
      bool cleared = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => showScrollCardHistorySheet(
                  context,
                  entries: <ScrollCardHistoryEntry>[
                    entry('1', '当前切换到节点甲'),
                    entry('2', '测速 42 ms',
                        category: ScrollHistoryCategory.speedTest),
                  ],
                  onClear: () => cleared = true,
                  onTapEntry: (ScrollCardHistoryEntry e) => tapped = e,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('当前切换到节点甲'), findsOneWidget);
      expect(find.textContaining('测速'), findsWidgets);
      await tester
          .tap(find.byKey(const ValueKey<String>('scroll-history-entry-1')));
      await tester.pumpAndSettle();
      expect(tapped?.id, '1');
      expect(find.text('当前切换到节点甲'), findsNothing);

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey<String>('scroll-history-clear')));
      await tester.pumpAndSettle();
      expect(cleared, isTrue);
      expect(find.text('暂无历史'), findsOneWidget);
    });
  });

  group('ScrollCardScope + SkyCard hand-down', () {
    testWidgets('of() defaults without a scope, reads the scope with one',
        (WidgetTester tester) async {
      ScrollCardSettings? seen;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(builder: (BuildContext context) {
            seen = ScrollCardScope.of(context);
            return const SizedBox.shrink();
          }),
        ),
      );
      expect(seen, ScrollCardSettings.defaults);

      await tester.pumpWidget(
        MaterialApp(
          home: ScrollCardScope(
            settings: const ScrollCardSettings(scrollEnabled: false),
            child: Builder(builder: (BuildContext context) {
              seen = ScrollCardScope.of(context);
              return const SizedBox.shrink();
            }),
          ),
        ),
      );
      expect(seen!.scrollEnabled, isFalse);
    });

    testWidgets('SkyCard hands down resolved settings to its subtree',
        (WidgetTester tester) async {
      ScrollCardSettings? seen;
      Widget card(CardStyleConfig config, String slotId) => MaterialApp(
            home: Scaffold(
              body: SkyCard(
                style:
                    config.resolve(scope: CardStyleScope.proxy, slotId: slotId),
                title: '出口池',
                child: Builder(builder: (BuildContext context) {
                  seen = ScrollCardScope.of(context);
                  return const Text('body');
                }),
              ),
            ),
          );
      const CardStyleConfig config = CardStyleConfig(
        global: CardStylePatch(custom: CardCustomStyle(scrollLines: 3)),
        slots: <String, CardStylePatch>{
          'proxy.pool.a':
              CardStylePatch(custom: CardCustomStyle(scrollEnabled: false)),
        },
      );
      await tester.pumpWidget(card(config, 'proxy.pool.b'));
      expect(seen!.scrollEnabled, isTrue);
      expect(seen!.lines, 3);
      await tester.pumpWidget(card(config, 'proxy.pool.a'));
      expect(seen!.scrollEnabled, isFalse);
      expect(seen!.lines, 3);
    });
  });
}
