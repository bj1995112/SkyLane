// SkyCardTemplate 定版 + 2027-01-01 晚规矩更新：
// title row holds only the title + palette + expand/
// collapse capsule （留字）; attribute row under the
// title (absent attributes take no space); summary
// full-width under it, capped at four deduped fields;
// expanded content full-width under the summary. Below
// it the middle switch layer (main switch top-right
// under the expand capsule, 收藏/拖拽 immediately before
// it, 状态/其余开关 right-to-left below, at most three
// per row, two items right-anchored not evenly split)
// when the card has a switch,
// then the bottom actions on a fixed three-column grid
// allocated from the bottom-right corner by priority
// （「更多」最右下，其次移出、主操作，再附加/收藏/状态/
// 拖拽； switch-less cards排 their 收藏/状态/拖拽 there
// too), three per row continuing right-to-left on the
// row above, never into 「更多」; two actions take the
// right two cells, never an even split. 「更多」 is
// written as text, never a ⋯ icon. An empty layer renders nothing and
// takes no space. Title never truncates (wraps in the
// width the title controls leave it). Also the railGap
// （标题与调色板/展开间距 8–32, default 14) style chain
// and its picker slider / preview.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'package:skylane/ui/widgets/proxy_card_standard.dart';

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
Finder get _switchLayer =>
    find.byKey(const ValueKey<String>('sky-card-switch-layer'));
Finder get _capsule =>
    find.byKey(const ValueKey<String>('sky-card-expand-capsule'));

void main() {
  group('SkyCardTemplate F layout', () {
    testWidgets(
        'title row: title+palette+expand only; summary '
        'full-width below; bottom three per row right-to-'
        'left, more pinned bottom-right', (WidgetTester tester) async {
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
      // No switch on this card: no switch layer, 状态/把手
      //排 in the bottom actions. Five actions allocated
      // from the bottom-right by priority （更多 > 移出 >
      // 主操作 > 状态 > 把手） on a fixed three-column
      // grid (cells 400/3): bottom row 主操作 left, 移出
      // middle, 更多 right; row above 把手 middle, 状态
      // right, left cell blank.
      expect(find.byKey(const ValueKey<String>('sky-card-switch-layer')),
          findsNothing);
      expect(_bar, findsOneWidget);
      expect(tester.getTopLeft(_bar).dx, 0);
      expect(tester.getSize(_bar).width, 400);
      expect(tester.getTopLeft(_bar).dy,
          greaterThan(_dy(tester, 'summary-a') + 18));
      expect(_centerX(tester, 'primary'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'status'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerX(tester, 'handle'), closeTo(200, 0.5));
      expect(_centerY(tester, 'handle'), _centerY(tester, 'status'));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_centerX(tester, 'remove'), closeTo(200, 0.5));
      expect(_centerX(tester, 'more'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'more'));
      expect(
          _centerY(tester, 'remove'), greaterThan(_centerY(tester, 'status')));
      // Bar height = top row slot 20 + row gap 4 +
      // bottom row tallest capped slot (primary 32) = 56;
      // total = title 28 + 6 + summary 18 + 8 + bar 56.
      expect(tester.getSize(_bar).height,
          SkyCardTemplate.railSlotMaxHeight + SkyCardTemplate.layerRowGap + 20);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 116);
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
      // Two bottom actions right-anchored on the
      // three-column grid: 主操作 right cell, 状态 middle.
      expect(_centerX(tester, 'primary'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerX(tester, 'status'), closeTo(200, 0.5));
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
      // Priority from bottom-right: 更多 right, 主操作
      // middle, 状态 left.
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

    testWidgets('one action only: right cell, no placeholders',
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
      // Full-width title row, then the bar: the lone
      // action in the right cell under where the expand
      // capsule would sit. Height = title 30 + gap 8 +
      // slot 20 (same as the old centred bar).
      expect(_w(tester, 'title-row'), 400);
      expect(tester.getSize(_bar).width, 400);
      expect(_centerX(tester, 'primary'), closeTo(400 * 5 / 6, 0.5));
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
      expect(_centerX(tester, 'primary'), closeTo(400 * 5 / 6, 0.5));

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
          favoriteAction: const SizedBox(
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
      // No main switch on a node card: no switch layer,
      // the star stays in the bottom bar, height as before.
      expect(find.byKey(const ValueKey<String>('sky-card-switch-layer')),
          findsNothing);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 92);
      // The 44-tall star is capped to the slot height; the
      // shared 「更多」 button is slot height and written
      // as text, never a ⋯ icon.
      expect(tester.getSize(find.byKey(const ValueKey<String>('star'))).height,
          SkyCardTemplate.railSlotMaxHeight);
      expect(tester.getSize(find.byKey(const ValueKey<String>('more'))).height,
          SkyCardTemplate.railSlotMaxHeight);
      expect(find.text('更多'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz), findsNothing);
      // Title row: palette → 展开 at the right edge. Bottom:
      // star middle cell, 更多 right (centres 180/300) —
      // two actions right-anchored, not evenly split.
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      expect(_centerX(tester, 'star'), closeTo(180, 0.5));
      expect(_centerX(tester, 'more'), closeTo(300, 0.5));
      expect(_dy(tester, 'star'),
          greaterThan(tester.getBottomLeft(find.text('vless · tcp')).dy));
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Rule-style card: palette+展开 on the title row,
    // drag → main switch in the switch layer below the
    // summary, ⋯ alone in the bottom bar under it.
    testWidgets('rule-style card: drag before main switch layer',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '国内直连',
          summary: const <Widget>[Text('→ 直连')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          mainSwitch: SizedBox(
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
      // Switch layer adds one row over the old one-row
      // bar: 92 + layer gap 8 + slot 32 = 132. Drag sits
      // immediately before the main switch in the right
      // two cells of the three-column layer (not evenly
      // split), 更多 alone bottom-right below.
      expect(find.byKey(const ValueKey<String>('sky-card-switch-layer')),
          findsOneWidget);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 132);
      expect(_centerX(tester, 'drag'), closeTo(180, 0.5));
      expect(_centerX(tester, 'switch-slot'), closeTo(300, 0.5));
      expect(_centerY(tester, 'drag'), _centerY(tester, 'switch-slot'));
      expect(_centerX(tester, 'more'), closeTo(300, 0.5));
      expect(_centerY(tester, 'more'),
          greaterThan(_centerY(tester, 'switch-slot')));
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
          favoriteAction: const SizedBox(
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
      expect(_centerX(tester, 'star'), closeTo(180, 0.5));
      expect(_centerX(tester, 'more'), closeTo(300, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 102);
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate switch layer and three-per-row wrap', () {
    // 收藏/拖拽在主开关前，其余开关跟后；中间层每排
    // 最多三个，溢出右往左往下排，位置在摘要下方
    // （展开正下方）、展开内容与底部操作上方。
    testWidgets('switch layer order, overflow wrap, above child above bar',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '订阅卡',
          expanded: true,
          onExpansionChanged: (_) {},
          favoriteAction: _box('fav', 24, 20),
          dragHandle: _box('drag', 24, 20),
          mainSwitch: _box('main-switch', 44, 20),
          switches: <Widget>[
            _box('sw1', 44, 20),
            _box('sw2', 44, 20),
            _box('sw3', 44, 20),
            _box('sw4', 44, 20),
          ],
          primaryAction: _box('primary', 72, 20),
          moreAction: _box('more', 24, 20),
          child: _box('child', 10, 30),
        ),
      );
      expect(_switchLayer, findsOneWidget);
      // Above the expanded content (expanding never
      // moves it), above the bottom bar.
      expect(
          tester.getBottomLeft(_switchLayer).dy,
          lessThan(tester
              .getTopLeft(find.byKey(const ValueKey<String>('child')))
              .dy));
      expect(tester.getTopLeft(_bar).dy,
          greaterThan(tester.getBottomLeft(_switchLayer).dy));
      // Row 1: 收藏 → 拖拽 → 主开关 (cells 400/3).
      expect(_centerX(tester, 'fav'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'drag'), closeTo(200, 0.5));
      expect(_centerX(tester, 'main-switch'), closeTo(400 * 5 / 6, 0.5));
      // Row 2 right-to-left: sw1 under the main switch,
      // then sw2, sw3 towards the left.
      expect(_centerX(tester, 'sw1'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerX(tester, 'sw2'), closeTo(200, 0.5));
      expect(_centerX(tester, 'sw3'), closeTo(400 / 6, 0.5));
      expect(_centerY(tester, 'sw1'), _centerY(tester, 'sw3'));
      expect(_centerY(tester, 'sw1'),
          greaterThan(_centerY(tester, 'main-switch')));
      // Row 3 right-to-left again: sw4 in the right cell.
      expect(_centerX(tester, 'sw4'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'sw4'), greaterThan(_centerY(tester, 'sw1')));
      // Layer height = 3 rows of 20 + 2 row gaps of 4.
      expect(tester.getSize(_switchLayer).height,
          20 * 3 + SkyCardTemplate.layerRowGap * 2);
      // Bottom untouched by the switches: 主操作 middle
      // cell, 更多 right.
      expect(_centerX(tester, 'primary'), closeTo(200, 0.5));
      expect(_centerX(tester, 'more'), closeTo(400 * 5 / 6, 0.5));
      expect(tester.takeException(), isNull);
    });

    // 底部操作从最右下按优先级右往左分配、每排三个
    // 排满续上一排，不进「更多」菜单：八个操作三排，
    // 更多最右下、其次移出、主操作，菜单不吞操作。
    testWidgets('bottom overflow wraps down, never into more menu',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '多操作卡',
          primaryAction: _box('primary', 72, 20),
          extraActions: <Widget>[
            _box('e1', 40, 20),
            _box('e2', 40, 20),
            _box('e3', 40, 20),
            _box('e4', 40, 20),
            _box('e5', 40, 20),
          ],
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 24, 20),
        ),
      );
      expect(_switchLayer, findsNothing);
      // Bottom row by priority: primary left, remove
      // middle, more bottom-right.
      expect(_centerX(tester, 'primary'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'remove'), closeTo(200, 0.5));
      expect(_centerX(tester, 'more'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      // Row above right-to-left: e1 right, e2 middle,
      // e3 left.
      expect(_centerX(tester, 'e1'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerX(tester, 'e2'), closeTo(200, 0.5));
      expect(_centerX(tester, 'e3'), closeTo(400 / 6, 0.5));
      expect(_centerY(tester, 'e1'), lessThan(_centerY(tester, 'more')));
      // Top row right-to-left: e4 right, e5 middle,
      // left cell blank (short row stays right-anchored).
      expect(_centerX(tester, 'e4'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerX(tester, 'e5'), closeTo(200, 0.5));
      expect(_centerY(tester, 'e4'), lessThan(_centerY(tester, 'e1')));
      expect(tester.getSize(_bar).height,
          20 * 3 + SkyCardTemplate.layerRowGap * 2);
      expect(tester.takeException(), isNull);
    });

    // 优先级边界：主操作+移出+更多一排时移出紧贴更多、
    // 主操作在移出左边；再加一个附加操作时底部排仍是
    // 主操作/移出/更多，附加操作续到上一排最右。
    testWidgets('bottom priority: more, then remove, then primary',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '三操作优先级',
          primaryAction: _box('primary', 72, 20),
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      expect(_centerX(tester, 'primary'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'remove'), closeTo(200, 0.5));
      expect(_centerX(tester, 'more'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));

      await _pump(
        tester,
        SkyCardTemplate(
          title: '四操作优先级',
          primaryAction: _box('primary', 72, 20),
          extraActions: <Widget>[_box('e1', 40, 20)],
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      expect(_centerX(tester, 'primary'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'remove'), closeTo(200, 0.5));
      expect(_centerX(tester, 'more'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerX(tester, 'e1'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'e1'), lessThan(_centerY(tester, 'more')));
      expect(tester.takeException(), isNull);
    });

    // 收藏+拖拽+状态+主开关：第一排收藏/拖拽/主开关
    // （主开关最右、展开正下方），状态续下一排最右。
    testWidgets('switch layer: fav/drag before main, status wraps',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '开关层优先级',
          expanded: false,
          onExpansionChanged: (_) {},
          favoriteAction: _box('fav', 24, 20),
          dragHandle: _box('drag', 24, 20),
          statusControl: _box('status', 40, 20),
          mainSwitch: _box('main-switch', 44, 20),
        ),
      );
      expect(_centerX(tester, 'fav'), closeTo(400 / 6, 0.5));
      expect(_centerX(tester, 'drag'), closeTo(200, 0.5));
      expect(_centerX(tester, 'main-switch'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'fav'), _centerY(tester, 'main-switch'));
      expect(_centerX(tester, 'status'), closeTo(400 * 5 / 6, 0.5));
      expect(_centerY(tester, 'status'),
          greaterThan(_centerY(tester, 'main-switch')));
      expect(tester.takeException(), isNull);
    });

    // 只有其余开关（无主开关）也出开关层；折叠时开关层
    // 仍在摘要下面，不随展开内容隐藏。
    testWidgets('switches without main switch still form the layer',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '折叠卡',
          summary: const <Widget>[Text('摘要字段')],
          expanded: false,
          onExpansionChanged: (_) {},
          dragHandle: _box('drag', 24, 20),
          switches: <Widget>[_box('sw1', 44, 20)],
          child: _box('child', 10, 30),
        ),
      );
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(_switchLayer, findsOneWidget);
      expect(_bar, findsNothing);
      // Right two cells of the three-column layer: drag
      // immediately before the switch, not evenly split.
      expect(_centerX(tester, 'drag'), closeTo(200, 0.5));
      expect(_centerX(tester, 'sw1'), closeTo(400 * 5 / 6, 0.5));
      expect(_dy(tester, 'drag'),
          greaterThan(tester.getBottomLeft(find.text('摘要字段')).dy));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate attribute row and summary dedupe', () {
    // 属性行在标题正下方、摘要上方，整宽；没有属性
    // 不渲染不占位（高度与无属性行时一致）。
    testWidgets('attribute row under title above summary, absent = no space',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '香港池',
          attributeRow: _box('attributes', 120, 22),
          summary: <Widget>[_box('summary-a', 60, 18)],
          palette: _box('palette', 24, 24),
          expanded: false,
          onExpansionChanged: (_) {},
        ),
      );
      final Finder attr =
          find.byKey(const ValueKey<String>('sky-card-attribute-row'));
      expect(attr, findsOneWidget);
      expect(tester.getSize(attr).width, 400);
      expect(_dy(tester, 'attributes'),
          greaterThan(tester.getBottomLeft(find.text('香港池')).dy - 1));
      expect(_dy(tester, 'summary-a'),
          greaterThan(_dy(tester, 'attributes') + 22));
      // Title 28 + 6 + attributes 22 + 4 + summary 18.
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 78);

      await _pump(
        tester,
        SkyCardTemplate(
          title: '香港池',
          summary: <Widget>[_box('summary-a', 60, 18)],
          palette: _box('palette', 24, 24),
          expanded: false,
          onExpansionChanged: (_) {},
        ),
      );
      expect(attr, findsNothing);
      // Title 28 + 6 + summary 18: no placeholder row.
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 52);
      expect(tester.takeException(), isNull);
    });

    // 摘要去重：同标签字段只留第一个，之后才截四字段。
    testWidgets('summary fields dedupe by label before the four cap',
        (WidgetTester tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Builder(builder: (BuildContext c) {
          ctx = c;
          return const SizedBox();
        }),
      ));
      final List<Widget> widgets = proxySummaryFieldWidgets(
        ctx,
        const <ProxySummaryField>[
          ProxySummaryField(label: '当前', value: '香港 01'),
          ProxySummaryField(label: '成员', value: '45节点'),
          ProxySummaryField(label: '当前', value: '重复当前'),
          ProxySummaryField(label: '延迟', value: '38 ms'),
          ProxySummaryField(label: '测速', value: '02:18 已测'),
          ProxySummaryField(label: '第五', value: '不渲染'),
        ],
      );
      expect(widgets.length, 4);
      await _pump(tester, Wrap(children: widgets));
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('重复当前'), findsNothing);
      expect(find.textContaining('不渲染'), findsNothing);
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
