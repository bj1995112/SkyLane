// SkyCardTemplate F 版定版： title row holds only the title
// + palette + expand/collapse capsule （留字）; summary
// full-width under the title; every other action （开关/星标
// → 把手 → 主操作 → 移出 → ⋯) moves to a bottom bar split
// into equal-width cells — fewer actions split evenly, no
// actions means no bar and no placeholder. Expanded content
// is full-width under the summary with the bar staying at
// the card bottom. Summary capped at four fields, title
// never truncates (wraps in the width the title controls
// leave it). Also the railGap （标题与调色板/展开间距
// 8–32, default 14) style chain and its picker slider /
// preview.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';

Widget _box(String key, double width, double height) => Container(
      key: ValueKey<String>(key),
      width: width,
      height: height,
      color: Colors.blueGrey,
    );

Future<void> _pump(WidgetTester tester, Widget child,
    {double width = 400}) async {
  tester.view.physicalSize = const Size(900, 3600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

double _dy(WidgetTester tester, String key) =>
    tester.getTopLeft(find.byKey(ValueKey<String>(key))).dy;
double _dx(WidgetTester tester, String key) =>
    tester.getTopLeft(find.byKey(ValueKey<String>(key))).dx;
double _w(WidgetTester tester, String key) =>
    tester.getSize(find.byKey(ValueKey<String>(key))).width;
double _right(WidgetTester tester, String key) =>
    tester.getTopRight(find.byKey(ValueKey<String>(key))).dx;
double _centerX(WidgetTester tester, String key) =>
    tester.getCenter(find.byKey(ValueKey<String>(key))).dx;
double _centerY(WidgetTester tester, String key) =>
    tester.getCenter(find.byKey(ValueKey<String>(key))).dy;
Finder get _bar => find.byKey(const ValueKey<String>('sky-card-action-bar'));
Finder get _capsule =>
    find.byKey(const ValueKey<String>('sky-card-expand-capsule'));

void main() {
  group('SkyCardTemplate F layout', () {
    testWidgets(
        'title row: title+palette+expand only; summary '
        'full-width below; bottom bar equal-width in order',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '香港池',
          summary: <Widget>[
            _box('summary-a', 60, 18),
            _box('summary-b', 60, 18),
          ],
          palette: _box('palette', 24, 24),
          expanded: false,
          onExpansionChanged: (_) {},
          statusControl: _box('status', 40, 20),
          dragHandle: _box('handle', 24, 20),
          primaryAction: _box('primary', 72, 32),
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 24, 20),
        ),
      );
      // Title row: palette then expand capsule, right edge,
      // sharing the title's row; no action up here.
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(400, 0.5));
      expect(
          _centerY(tester, 'palette'), tester.getCenter(find.text('香港池')).dy);
      expect(find.text('展开'), findsOneWidget);
      expect(
          tester.getSize(_capsule).height, SkyCardTemplate.expandCapsuleHeight);
      // Summary full-width below the title row, fields on
      // one line starting at the left edge.
      expect(_dx(tester, 'summary-a'), 0);
      expect(_dy(tester, 'summary-a'),
          greaterThan(tester.getBottomLeft(_capsule).dy));
      expect(_dy(tester, 'summary-a'), _dy(tester, 'summary-b'));
      // Bottom bar below the summary, full width, five
      // equal cells (400/5 = 80) in fixed order, content
      // centred in its cell whatever its natural width.
      expect(_bar, findsOneWidget);
      expect(tester.getTopLeft(_bar).dx, 0);
      expect(tester.getSize(_bar).width, 400);
      expect(tester.getTopLeft(_bar).dy,
          greaterThan(_dy(tester, 'summary-a') + 18));
      const List<String> order = <String>[
        'status',
        'handle',
        'primary',
        'remove',
        'more',
      ];
      for (int i = 0; i < order.length; i++) {
        expect(_centerX(tester, order[i]), closeTo(80.0 * i + 40, 0.5),
            reason: order[i]);
        expect(_centerY(tester, order[i]), _centerY(tester, 'status'),
            reason: order[i]);
      }
      // Bar height is the tallest capped slot (primary 32);
      // total = title 28 + 6 + summary 18 + 8 + bar 32.
      expect(tester.getSize(_bar).height, SkyCardTemplate.railSlotMaxHeight);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 92);
      expect(tester.takeException(), isNull);
    });

    testWidgets('leading/titleWidget/summaryWidget keep the order',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '东京 01',
          summary: const <Widget>[Text('不应渲染')],
          leading: _box('leading', 32, 32),
          titleWidget: _box('title-row', 120, 20),
          summaryWidget: _box('summary-row', 160, 18),
          statusControl: _box('status', 40, 20),
          primaryAction: _box('primary', 72, 32),
        ),
      );
      expect(_dx(tester, 'leading'), 0);
      expect(_dx(tester, 'title-row'), 32 + AppSpacing.md);
      // Summary spans the full card width below the title row.
      expect(_dx(tester, 'summary-row'), 0);
      expect(_w(tester, 'summary-row'), 400);
      expect(_dy(tester, 'summary-row'), greaterThan(_dy(tester, 'title-row')));
      expect(find.text('不应渲染'), findsNothing);
      // Two actions split the bar evenly: centres 100 / 300.
      expect(_centerX(tester, 'status'), closeTo(100, 0.5));
      expect(_centerX(tester, 'primary'), closeTo(300, 0.5));
      expect(_dy(tester, 'status'), greaterThan(_dy(tester, 'summary-row')));
    });

    testWidgets('three actions split evenly, wide action scales to cell',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '三操作',
          statusControl: _box('status', 40, 20),
          // Wider than its 400/3 cell: shrinks to the cell
          // instead of overflowing or wrapping to a new row.
          primaryAction: _box('primary', 200, 32),
          moreAction: _box('more', 24, 20),
        ),
      );
      expect(_centerX(tester, 'status'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'primary'), closeTo(200, 0.5));
      expect(_centerX(tester, 'more'), closeTo(400 * 5 / 6, 0.5));
      // Painted width fits the cell (layout size stays 200
      // under the scale-down fitted box).
      expect(
          tester.getRect(find.byKey(const ValueKey<String>('primary'))).width,
          lessThanOrEqualTo(400 / 3 + 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'status'));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate absent slots take no space', () {
    testWidgets('no actions: no bottom bar, title fills the width',
        (WidgetTester tester) async {
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '只有信息',
          titleWidget: SizedBox(
            key: ValueKey<String>('title-row'),
            width: double.infinity,
            height: 20,
            child: ColoredBox(color: Colors.blueGrey),
          ),
        ),
      );
      expect(_w(tester, 'title-row'), 400);
      expect(_capsule, findsNothing);
      expect(_bar, findsNothing);
      // No bar, no bar gap: height is the title row alone.
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 20);
    });

    testWidgets('palette+expand only: still no bottom bar',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '只有标题行',
          summary: const <Widget>[Text('摘要')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
        ),
      );
      expect(_bar, findsNothing);
      // Title 28 + 6 + summary line; nothing below it.
      expect(tester.getSize(find.byType(SkyCardTemplate)).height,
          tester.getBottomLeft(find.text('摘要')).dy);
    });

    testWidgets('one action only: one full-width cell, no placeholders',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '只有主操作',
          titleWidget: const SizedBox(
            key: ValueKey<String>('title-row'),
            width: double.infinity,
            height: 30,
            child: ColoredBox(color: Colors.blueGrey),
          ),
          primaryAction: _box('primary', 72, 20),
        ),
      );
      // Full-width title row, then the bar: the lone action
      // centred in the single full-width cell.
      // Height = title 30 + bar gap 8 + slot 20.
      expect(_w(tester, 'title-row'), 400);
      expect(tester.getSize(_bar).width, 400);
      expect(_centerX(tester, 'primary'), closeTo(200, 0.5));
      expect(_dy(tester, 'primary'), 38);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 58);
    });

    testWidgets('gap clamps to 8..32', (WidgetTester tester) async {
      // The gap is the minimum title-to-controls distance on
      // the title row, so use a title wide enough that the
      // gap is what binds: title 300 + gap + palette 72.
      Future<double> paletteDx(double gap, {double width = 404}) async {
        await _pump(
          tester,
          SkyCardTemplate(
            title: '间距',
            titleWidget: const SizedBox(
              key: ValueKey<String>('title-row'),
              width: 300,
              height: 20,
              child: ColoredBox(color: Colors.blueGrey),
            ),
            palette: _box('palette', 72, 20),
            gap: gap,
          ),
          width: width,
        );
        return _dx(tester, 'palette');
      }

      // gap 32: 300+32+72 = 404 exactly, palette at 332.
      expect(await paletteDx(100), 332);
      // gap 8: fits with slack, palette right-aligned at 332.
      expect(await paletteDx(2), 332);
      // gap 14 default: 300+14+72 = 386 < 404, right-aligned.
      expect(await paletteDx(double.nan), 332);
      // A gap that cannot fit narrows the title instead of
      // moving the controls: title 380-32-72 = 276 wide,
      // palette stays on the title row at the right edge.
      expect(await paletteDx(32, width: 380), 308);
      expect(_w(tester, 'title-row'), 276);
      expect(_dy(tester, 'palette'), _dy(tester, 'title-row'));
      expect(_right(tester, 'palette'), closeTo(380, 0.5));
    });
  });

  group('SkyCardTemplate expanded content', () {
    testWidgets(
        'child full-width below summary, bar stays at card '
        'bottom; fold toggles', (WidgetTester tester) async {
      bool expanded = true;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return SkyCardTemplate(
              title: '出口池',
              summary: const <Widget>[Text('摘要字段')],
              palette: _box('palette', 24, 24),
              expanded: expanded,
              onExpansionChanged: (bool v) => setState(() => expanded = v),
              primaryAction: _box('primary', 72, 32),
              child: _box('child', 10, 30),
            );
          },
        ),
      );
      final double paletteDy = _dy(tester, 'palette');
      final double paletteDx = _dx(tester, 'palette');
      // 整宽： child spans the card, below the summary; the
      // action bar is below the child, at the card bottom.
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'),
          greaterThan(tester.getBottomLeft(find.text('摘要字段')).dy));
      expect(
          tester.getTopLeft(_bar).dy,
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('child')))
              .dy));
      expect(tester.getBottomLeft(_bar).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(find.text('收起'), findsOneWidget);
      final double expandedBarDy = tester.getTopLeft(_bar).dy;

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(find.text('展开'), findsOneWidget);
      // 标题行不动： palette did not move when folding, and
      // the bar is still the card's bottom row.
      expect(_dy(tester, 'palette'), paletteDy);
      expect(_dx(tester, 'palette'), paletteDx);
      expect(tester.getTopLeft(_bar).dy, lessThan(expandedBarDy));
      expect(tester.getBottomLeft(_bar).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(_centerX(tester, 'primary'), closeTo(200, 0.5));

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsOneWidget);
      expect(find.text('收起'), findsOneWidget);
      expect(tester.getTopLeft(_bar).dy, expandedBarDy);
    });

    testWidgets('no expanded slot: child shows, no capsule, bar below',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '常开',
          primaryAction: _box('primary', 72, 20),
          child: _box('child', 10, 30),
        ),
      );
      expect(_w(tester, 'child'), 400);
      expect(_capsule, findsNothing);
      expect(
          tester.getTopLeft(_bar).dy,
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('child')))
              .dy));
    });
  });

  group('SkyCardTemplate summary cap and title', () {
    testWidgets('summary over four fields asserts',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: 'x',
          summary: List<Widget>.filled(5, const Text('f')),
        ),
      );
      expect(tester.takeException(), isAssertionError);
      await _pump(
        tester,
        SkyCardTemplate(
          title: 'x',
          summary: List<Widget>.filled(4, const Text('f')),
        ),
      );
      expect(find.text('f'), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('title never truncates', (WidgetTester tester) async {
      const String longTitle = '这是一个很长很长的订阅名称不应该被截断掉任何一个字';
      await _pump(
        tester,
        SkyCardTemplate(
          title: longTitle,
          primaryAction: _box('primary', 72, 32),
        ),
        width: 220,
      );
      final Text text = tester.widget<Text>(find.text(longTitle));
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate compact height', () {
    // Node-style card with the real shared buttons and the
    // 44-tall star a page hands in: title 28 + summary line
    // + bottom bar 32 = 92, no placeholder rows anywhere.
    testWidgets('node-style card stays compact, slots in order',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '东京 01',
          summary: const <Widget>[Text('vless · tcp'), Text('42 ms')],
          palette: IconButton(
            key: const ValueKey<String>('palette'),
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            style: IconButton.styleFrom(
              minimumSize: const Size(28, 28),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.palette_outlined, size: 20),
            onPressed: () {},
          ),
          expanded: false,
          onExpansionChanged: (_) {},
          statusControl: const SizedBox(
            key: ValueKey<String>('star'),
            width: 28,
            height: 44,
            child: Center(child: Icon(Icons.star_border, size: 18)),
          ),
          moreAction: SkyMoreActionsButton<void>(
            key: const ValueKey<String>('more'),
            tooltip: '节点操作',
            onPressed: () {},
          ),
        ),
        width: 360,
      );
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 92);
      // The 44-tall star is capped to the slot height; the
      // shared ⋯ button is exactly slot height, 28 circle.
      expect(tester.getSize(find.byKey(const ValueKey<String>('star'))).height,
          SkyCardTemplate.railSlotMaxHeight);
      expect(tester.getSize(find.byKey(const ValueKey<String>('more'))),
          const Size(32, 32));
      // Title row: palette → 展开 at the right edge. Bottom
      // bar: star → ⋯ in two equal cells (centres 90 / 270).
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      expect(_centerX(tester, 'star'), closeTo(90, 0.5));
      expect(_centerX(tester, 'more'), closeTo(270, 0.5));
      expect(_dy(tester, 'star'),
          greaterThan(tester.getBottomLeft(find.text('vless · tcp')).dy));
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Rule-style card: palette+展开 on the title row,
    // switch → drag → ⋯ in three equal bottom cells.
    testWidgets('rule-style card stays compact, slots in order',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '国内直连',
          summary: const <Widget>[Text('→ 直连')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          statusControl: SizedBox(
            key: const ValueKey<String>('switch-slot'),
            width: 44,
            child: Center(child: Switch(value: true, onChanged: (_) {})),
          ),
          dragHandle: const SizedBox(
            key: ValueKey<String>('drag'),
            width: 44,
            height: 44,
            child: Icon(Icons.drag_indicator, size: 22),
          ),
          moreAction: SkyMoreActionsButton<String>(
            key: const ValueKey<String>('more'),
            tooltip: '规则操作',
            onSelected: (_) {},
            itemBuilder: (_) => const <PopupMenuEntry<String>>[],
          ),
        ),
        width: 360,
      );
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 92);
      expect(_centerX(tester, 'switch-slot'), closeTo(60, 0.5));
      expect(_centerX(tester, 'drag'), closeTo(180, 0.5));
      expect(_centerX(tester, 'more'), closeTo(300, 0.5));
      expect(_centerY(tester, 'drag'), _centerY(tester, 'switch-slot'));
      expect(tester.takeException(), isNull);
    });

    // 长标题： wraps inside the width left of palette+展开，
    // controls stay on the title row at the right edge,
    // summary full-width below, actions in the bottom bar.
    testWidgets('long title wraps, title controls stay put',
        (WidgetTester tester) async {
      const String longTitle = '香港高速专线 03 | BGP | 流媒体解锁';
      await _pump(
        tester,
        SkyCardTemplate(
          title: longTitle,
          summary: const <Widget>[Text('vless · tcp'), Text('42 ms')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          statusControl: const SizedBox(
            key: ValueKey<String>('star'),
            width: 28,
            height: 44,
            child: Center(child: Icon(Icons.star_border, size: 18)),
          ),
          moreAction: SkyMoreActionsButton<void>(
            key: const ValueKey<String>('more'),
            tooltip: '节点操作',
            onPressed: () {},
          ),
        ),
        width: 360,
      );
      final Size titleSize = tester.getSize(find.text(longTitle));
      // Title not crushed to a sliver and not truncated: it
      // wraps to two lines in the width beside the controls.
      expect(titleSize.width, greaterThan(200));
      expect(titleSize.height, greaterThan(28));
      expect(tester.getTopLeft(find.text(longTitle)).dy, 0);
      // Palette+展开 still on the title row, right edge,
      // clear of the title text.
      expect(_dy(tester, 'palette'), lessThan(titleSize.height));
      expect(_dx(tester, 'palette'), greaterThanOrEqualTo(titleSize.width + 8));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      // Summary full-width below the title; bar below that.
      expect(tester.getTopLeft(find.text('vless · tcp')).dx, 0);
      expect(tester.getTopLeft(find.text('vless · tcp')).dy,
          greaterThan(titleSize.height));
      expect(tester.getTopLeft(_bar).dy,
          greaterThan(tester.getBottomLeft(find.text('vless · tcp')).dy));
      expect(_centerX(tester, 'star'), closeTo(90, 0.5));
      expect(_centerX(tester, 'more'), closeTo(270, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 102);
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('railGap style chain', () {
    test('patch field: empty/copy/merge/clamp/json/diff/eq/hash', () {
      const CardCustomStyle style = CardCustomStyle(railGap: 20);
      expect(style.isEmpty, isFalse);
      expect(const CardCustomStyle().isEmpty, isTrue);
      expect(style.copyWith(railGap: null).railGap, isNull);
      expect(style.copyWith(railGap: 24).railGap, 24);
      expect(style.mergeOver(const CardCustomStyle(railGap: 28)).railGap, 20);
      expect(const CardCustomStyle().mergeOver(style).railGap, 20);
      expect(const CardCustomStyle(railGap: 100).sanitized().railGap, 32);
      expect(const CardCustomStyle(railGap: 1).sanitized().railGap, 8);
      expect(const CardCustomStyle(railGap: double.nan).sanitized().railGap,
          isNull);
      final CardCustomStyle roundTrip =
          CardCustomStyle.fromJson(style.toJson());
      expect(roundTrip, style);
      expect(roundTrip.hashCode, style.hashCode);
      expect(style.toJson()['railGap'], 20);
      expect(
          CardCustomStyle.fromJson(<String, dynamic>{'railGap': 999}).railGap,
          32);
      // Sparse diff: equal to baseline drops, different keeps.
      expect(
          const CardCustomStyle(railGap: 14)
              .diffAgainst(const CardCustomStyle(railGap: 14))
              .railGap,
          isNull);
      expect(style.diffAgainst(const CardCustomStyle(railGap: 14)).railGap, 20);
      expect(style == const CardCustomStyle(railGap: 21), isFalse);
    });

    test('layers resolve, factory defaults to 14, spec exposes it', () {
      expect(CardStyleConfig.factory.resolve().railGap, 14);
      expect(CardStyleConfig.factory.resolve().visual(SkyPalette.light).railGap,
          14);
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(custom: CardCustomStyle(railGap: 20)),
      );
      config = config.withPatch(
        const CardStylePatch(custom: CardCustomStyle(railGap: 28)),
        scope: CardStyleScope.proxy,
      );
      config = config.withPatch(
        const CardStylePatch(custom: CardCustomStyle(railGap: 10)),
        slotId: 'proxy.pool.a',
      );
      expect(config.resolve().railGap, 20);
      expect(config.resolve(scope: CardStyleScope.proxy).railGap, 28);
      final ResolvedCardStyle slot =
          config.resolve(scope: CardStyleScope.proxy, slotId: 'proxy.pool.a');
      expect(slot.railGap, 10);
      expect(slot.visual(SkyPalette.light).railGap, 10);
      // Config JSON round-trips the field at every layer.
      final CardStyleConfig restored =
          CardStyleConfig.fromJson(config.toJson());
      expect(restored, config);
      expect(restored.resolve(scope: CardStyleScope.proxy).railGap, 28);
    });

    test('every template materialises railGap 14 and stays complete', () {
      for (final CardAppearance appearance in CardAppearance.values) {
        final CardStylePatch template =
            CardTemplates.of(appearance, SkyPalette.light);
        expect(template.custom!.railGap, 14, reason: appearance.name);
        expect(template.custom!.isComplete, isTrue, reason: appearance.name);
      }
      expect(CardTemplates.blank(SkyPalette.light).custom!.railGap, 14);
    });
  });

  group('railGap picker slider', () {
    testWidgets('slider previews live, reset returns 14, save writes diff',
        (WidgetTester tester) async {
      CardStyleConfig config = CardStyleConfig.factory;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return SingleChildScrollView(
              child: CardStylePicker(
                config: config,
                initiallyExpanded: true,
                onConfigChanged: (CardStyleConfig next) =>
                    setState(() => config = next),
              ),
            );
          },
        ),
        width: 700,
      );
      Future<void> tapVisible(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(finder);
        await tester.pump(const Duration(milliseconds: 400));
      }

      double previewGap() => tester
          .widget<SkyCardTemplate>(
              find.byKey(const ValueKey<String>('card-rail-gap-preview')))
          .gap;

      Future<void> dragSliderRight() async {
        final Finder slider =
            find.byKey(const ValueKey<String>('card-rail-gap'));
        await tester.ensureVisible(slider);
        await tester.pump(const Duration(milliseconds: 400));
        final Rect rect = tester.getRect(slider);
        final double thumbX =
            rect.left + rect.width * ((previewGap() - 8) / 24);
        final TestGesture gesture =
            await tester.startGesture(Offset(thumbX, rect.center.dy));
        await gesture.moveBy(const Offset(120, 0));
        await gesture.up();
        await tester.pump();
      }

      await tapVisible(find.byKey(const ValueKey<String>('card-start-custom')));
      await tapVisible(
          find.byKey(const ValueKey<String>('card-custom-group-text')));
      expect(
          find.byKey(const ValueKey<String>('card-rail-gap')), findsOneWidget);
      expect(previewGap(), 14);

      // Drag right: draft + sticky preview follow immediately,
      // nothing emitted before 保存.
      await dragSliderRight();
      expect(previewGap(), greaterThan(14));
      expect(config.resolve().railGap, 14);

      // 恢复默认 14.
      await tapVisible(
          find.byKey(const ValueKey<String>('card-rail-gap-reset')));
      expect(previewGap(), 14);

      // Drag again and save: only railGap is written.
      await dragSliderRight();
      await tapVisible(find.byKey(const ValueKey<String>('card-editor-save')));
      expect(config.resolve().railGap, greaterThan(14));
      expect(config.global.custom!.setKeys, <String>{'railGap'});
      expect(tester.takeException(), isNull);
    });
  });
}
