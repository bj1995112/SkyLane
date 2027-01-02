// SkyCardTemplate 定版 + 2027-01-01 晚规矩更新 +
// 左右列： left column title + attribute row +
// summary, right column palette + expand/collapse
// capsule （留字） with the switch layer directly
// under it. Title row holds only the title + palette
// + expand; attribute row under the title in the
// left column (absent attributes take no space);
// summary fills the left column avoiding the right
// switches at the fixed gap, capped at four deduped
// fields (summaryWidget whole-block replacement
// same defence: debug asserts + logs, release
// dedupes/truncates); a long summary never pushes
// the switches down (switch top = expand bottom +
// 10). Palette/expand align with the title's first
// line. Expanded content full-width under both
// columns, bottom actions sunk below it; folded,
// the bottom bar hugs the left column's bottom
// (+10) instead of sinking below a taller right
// column (no blank stretch; if the bar row would
// overlap the right layer it right-aligns left of
// it). The right layer under the expand capsule:
// with a main switch it sits top-right, 收藏/拖拽
// immediately before it, 状态/其余开关 right-to-left
// below, at most three per row, two items
// right-anchored not evenly split; without a main
// switch 收藏/拖拽/状态 take that row in that order
// (never the bottom bar), remaining switches below.
// Bottom actions hug the right edge (fixed 8
// spacing, no equal-width cells) allocated from
// the bottom-right corner by priority （「更多」最右下，
// 其次移出、主操作，再附加）, three per row
// continuing right-to-left on the
// row above, never into 「更多」; two actions hug the
// right together, never an even split. Control rows
// use fixed 8 horizontal / 10 vertical spacing; a
// 44-tall button scales into its slot, never squeezed. 「更多」 is
// written as text, never a ⋯ icon. An empty layer renders nothing and
// takes no space. Title never truncates and never
// goes vertical: the title area including leading
// keeps at least ~120 (proportional on very narrow
// cards, right controls shrink first). Also the railGap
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
double _centerY(WidgetTester tester, String key) =>
    tester.getCenter(find.byKey(ValueKey<String>(key))).dy;

/// Painted horizontal gap between two neighbouring
/// controls (left one's right edge to right one's left).
double _gapBetween(WidgetTester tester, String left, String right) =>
    tester.getRect(find.byKey(ValueKey<String>(right))).left -
    tester.getRect(find.byKey(ValueKey<String>(left))).right;
Finder get _bar => find.byKey(const ValueKey<String>('sky-card-action-bar'));
Finder get _switchLayer =>
    find.byKey(const ValueKey<String>('sky-card-switch-layer'));
Finder get _capsule =>
    find.byKey(const ValueKey<String>('sky-card-expand-capsule'));

void main() {
  group('SkyCardTemplate F layout', () {
    testWidgets(
        'title row: title+palette+expand only; summary '
        'left column below; bottom three per row right-to-'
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
      // Summary in the left column below the title, fields on
      // one line starting at the left edge.
      expect(_dx(tester, 'summary-a'), 0);
      expect(_dy(tester, 'summary-a'),
          greaterThan(tester.getBottomLeft(_capsule).dy));
      expect(_dy(tester, 'summary-a'), _dy(tester, 'summary-b'));
      // No main switch: 拖拽/状态 do not sink into the
      // bottom bar; they take the right column directly
      // under the expand capsule (dy = expand bottom
      // + 10, order 拖拽 then 状态， tight at the right
      // edge with fixed 8 spacing, no equal cells).
      expect(_switchLayer, findsOneWidget);
      expect(_dy(tester, 'handle'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_dy(tester, 'status'), _dy(tester, 'handle'));
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_dx(tester, 'status') - _right(tester, 'handle'),
          SkyCardTemplate.controlSpacing);
      // Bottom bar: 主操作/移出/更多 one row by priority
      // （更多 > 移出 > 主操作） tight at the right edge,
      // 更多 bottom-right. Folded, the bar hugs the
      // left column: top = summary bottom + 10.
      expect(_bar, findsOneWidget);
      expect(tester.getTopLeft(_bar).dx, 0);
      expect(tester.getSize(_bar).width, 400);
      expect(tester.getTopLeft(_bar).dy, _dy(tester, 'summary-a') + 18 + 10);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dx(tester, 'more') - _right(tester, 'remove'),
          SkyCardTemplate.controlSpacing);
      expect(_dx(tester, 'remove') - _right(tester, 'primary'),
          SkyCardTemplate.controlSpacing);
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'more'));
      expect(
          _centerY(tester, 'remove'), greaterThan(_centerY(tester, 'status')));
      // Bar height = tallest slot (primary 32);
      // total = title 28 + 6 + summary 18 + 10 + bar 32.
      expect(SkyCardTemplate.controlSpacing, 8);
      expect(SkyCardTemplate.layerRowGap, 10);
      expect(tester.getSize(_bar).height, SkyCardTemplate.railSlotMaxHeight);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 94);
      // Palette hugs the expand capsule with the same 8.
      expect(tester.getTopLeft(_capsule).dx - _right(tester, 'palette'),
          SkyCardTemplate.controlSpacing);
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
      // No main switch and no expand capsule: 状态 tops
      // the right column （缺项顶上） at the right edge,
      // and the summary fills the left column avoiding
      // it at the default gap 14 (400 - 14 - 40 = 346).
      expect(_dy(tester, 'status'), 0);
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_dx(tester, 'summary-row'), 0);
      expect(_w(tester, 'summary-row'), 346);
      expect(_dy(tester, 'summary-row'), greaterThan(_dy(tester, 'title-row')));
      expect(find.text('不应渲染'), findsNothing);
      // Bottom bar holds only the primary action, at
      // the right edge, hugging the left column bottom
      // (title area 32 + 6 + summary 18 + 10 = 66).
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), 66);
    });

    testWidgets('three actions hug right, wide action keeps width',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '三操作',
          statusControl: _box('status', 40, 20),
          primaryAction: _box('primary', 200, 32),
          moreAction: _box('more', 24, 20),
        ),
      );
      // No main switch: 状态 tops the right column, not
      // the bottom bar. Bottom priority from the
      // bottom-right: 更多 at the right edge, 主操作 8
      // before it — tight together, not equal cells.
      expect(_dy(tester, 'status'), 0);
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dx(tester, 'more') - _right(tester, 'primary'),
          SkyCardTemplate.controlSpacing);
      expect(
          tester.getRect(find.byKey(const ValueKey<String>('primary'))).width,
          closeTo(200, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'status'), lessThan(_centerY(tester, 'primary')));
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

    testWidgets('one action only: right edge, no placeholders',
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
      // action at the right edge under where the expand
      // capsule would sit. Height = title 30 + gap 10 +
      // slot 20.
      expect(_w(tester, 'title-row'), 400);
      expect(tester.getSize(_bar).width, 400);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), 40);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 60);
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
      expect(_right(tester, 'primary'), closeTo(400, 0.5));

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
    testWidgets('summary over four fields asserts, duplicates assert',
        (WidgetTester tester) async {
      await _pump(
        tester,
        const SkyCardTemplate(
          title: 'x',
          summary: <Widget>[
            Text('a'),
            Text('b'),
            Text('c'),
            Text('d'),
            Text('e'),
          ],
        ),
      );
      expect(tester.takeException(), isAssertionError);
      // Duplicate field text is a repeated fact: also
      // intercepted in debug (release dedupes instead).
      await _pump(
        tester,
        const SkyCardTemplate(
          title: 'x',
          summary: <Widget>[Text('a'), Text('a')],
        ),
      );
      expect(tester.takeException(), isAssertionError);
      await _pump(
        tester,
        const SkyCardTemplate(
          title: 'x',
          summary: <Widget>[Text('a'), Text('b'), Text('c'), Text('d')],
        ),
      );
      expect(find.text('d'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // summaryWidget 整块替换同守四字段：直接排布的
    // 字段超四断言（单子包装穿透），间距件不算
    // 字段，四字段 + 间距正常渲染。release 的去重/
    // 截断结果在摘要防御组里用纯逻辑入口单测。
    testWidgets('summaryWidget over four fields asserts, spacers free',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: 'x',
          summaryWidget: const Wrap(
            children: <Widget>[
              Text('a'),
              Text('b'),
              Text('c'),
              Text('d'),
              Text('e'),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isAssertionError);
      await _pump(
        tester,
        SkyCardTemplate(
          title: 'x',
          summaryWidget: const Opacity(
            opacity: 0.5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('a'),
                Text('b'),
                Text('c'),
                Text('d'),
                Text('e'),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isAssertionError);
      await _pump(
        tester,
        const SkyCardTemplate(
          title: 'x',
          summaryWidget: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('a'),
              SizedBox(height: 4),
              Text('b'),
              SizedBox(height: 4),
              Text('c'),
              SizedBox(height: 4),
              Text('d'),
            ],
          ),
        ),
      );
      expect(find.text('d'), findsOneWidget);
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
    // 44-tall star a page hands in: title 28 + 6 + summary
    // line + 10 + bottom bar 32 = 94, no placeholder rows.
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
      // No main switch on a node card: the star does not
      // sink into the bottom bar; it takes the right
      // column directly under the expand capsule
      // (dy = expand bottom + 10), height as before.
      expect(_switchLayer, findsOneWidget);
      expect(_dy(tester, 'star'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 94);
      // The 44-tall star scales (painted) to the slot
      // height instead of being squeezed; the shared
      // 「更多」 button is slot height and written as
      // text, never a ⋯ icon.
      expect(tester.getRect(find.byKey(const ValueKey<String>('star'))).height,
          closeTo(SkyCardTemplate.railSlotMaxHeight, 0.5));
      expect(tester.getSize(find.byKey(const ValueKey<String>('more'))).height,
          SkyCardTemplate.railSlotMaxHeight);
      expect(find.text('更多'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz), findsNothing);
      // Title row: palette → 展开 at the right edge.
      // Folded bottom bar hugs the left column (summary
      // bottom 52 + 10 = 62); its row would overlap the
      // star (38..70) at the right edge, so 更多
      // right-aligns left of the star with the fixed 8
      // spacing instead of overlapping it or sinking
      // below it and stretching the card.
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      expect(tester.getTopLeft(_bar).dy, 62);
      final Rect starRect =
          tester.getRect(find.byKey(const ValueKey<String>('star')));
      expect(starRect.right, closeTo(360, 0.5));
      expect(starRect.left - _right(tester, 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dy(tester, 'more'), 62);
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Rule-style card: palette+展开 on the title row,
    // drag → main switch in the right column directly
    // under the expand capsule (beside the summary,
    // not below it), 更多 alone in the bottom bar.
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
      // Left column title 28 + 6 + summary 18 = 52;
      // right column capsule 28 + 10 + switch layer 32
      // = 70. Folded, the bottom bar hugs the left
      // column (52 + 10 = 62) instead of sinking below
      // the taller right column: height 62 + 32 = 94,
      // not 70 + 10 + 32 = 112 with blank under the
      // summary. Switch top pinned at expand bottom
      // + 10. Drag hugs the main switch (fixed 8, not
      // an equal cell away).
      expect(find.byKey(const ValueKey<String>('sky-card-switch-layer')),
          findsOneWidget);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 94);
      expect(tester.getTopLeft(_bar).dy, 62);
      expect(_dy(tester, 'switch-slot'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'switch-slot'), closeTo(360, 0.5));
      expect(
          _dx(tester, 'switch-slot') -
              tester.getRect(find.byKey(const ValueKey<String>('drag'))).right,
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'drag'), _centerY(tester, 'switch-slot'));
      // The bar row (62..94) overlaps the switch layer
      // (38..70) vertically, so 更多 right-aligns left
      // of the layer with the fixed 8 spacing, no
      // overlap with the drag handle.
      expect(
          _right(tester, 'more'),
          closeTo(
              tester.getRect(find.byKey(const ValueKey<String>('drag'))).left -
                  SkyCardTemplate.controlSpacing,
              0.5));
      expect(
          tester.getRect(find.byKey(const ValueKey<String>('drag'))).left -
              _right(tester, 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'more'),
          greaterThan(_centerY(tester, 'switch-slot')));
      expect(tester.takeException(), isNull);
    });

    // 长标题： wraps inside the width left of palette+展开，
    // controls stay on the title row at the right edge,
    // summary in the left column below, actions in the bottom bar.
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
      // Palette+展开 align with the title's first line:
      // top edges flush with the title top, not centred
      // on the multi-line title block; right edge,
      // clear of the title text.
      expect(_dy(tester, 'palette'), 0);
      expect(tester.getTopLeft(_capsule).dy, 0);
      expect(_dx(tester, 'palette'), greaterThanOrEqualTo(titleSize.width + 8));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      // Summary in the left column below the title; bar below.
      expect(tester.getTopLeft(find.text('vless · tcp')).dx, 0);
      expect(tester.getTopLeft(find.text('vless · tcp')).dy,
          greaterThan(titleSize.height));
      expect(tester.getTopLeft(_bar).dy,
          tester.getBottomLeft(find.text('vless · tcp')).dy + 10);
      // Star in the right column under the capsule
      // (dy = expand bottom + 10); the folded bar sits
      // below it here, so 更多 keeps the right edge.
      expect(_dy(tester, 'star'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 104);
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate switch layer and three-per-row wrap', () {
    // 收藏/拖拽在主开关前，其余开关跟后；中间层每排
    // 最多三个，溢出右往左往下排，位置在右列展开
    // 正下方、展开内容与底部操作上方。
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
      // Row 1: 收藏 → 拖拽 → 主开关 tight at the right
      // edge, fixed 8 between neighbours.
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'drag', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'fav', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      // Row 2 right-to-left: sw1 under the main switch,
      // then sw2, sw3 tight towards the left.
      expect(_right(tester, 'sw1'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'sw2', 'sw1'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'sw3', 'sw2'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'sw1'), _centerY(tester, 'sw3'));
      // Vertical gap between control rows is fixed 10.
      expect(
          tester.getRect(find.byKey(const ValueKey<String>('sw1'))).top -
              tester
                  .getRect(find.byKey(const ValueKey<String>('main-switch')))
                  .bottom,
          closeTo(SkyCardTemplate.layerRowGap, 0.5));
      // Row 3 right-to-left again: sw4 at the right edge.
      expect(_right(tester, 'sw4'), closeTo(400, 0.5));
      expect(_centerY(tester, 'sw4'), greaterThan(_centerY(tester, 'sw1')));
      // Layer height = 3 rows of 20 + 2 row gaps of 10.
      expect(tester.getSize(_switchLayer).height,
          20 * 3 + SkyCardTemplate.layerRowGap * 2);
      // Bottom untouched by the switches: 主操作 tight
      // before 更多 at the right edge.
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'primary', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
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
      // Bottom row by priority tight at the right:
      // primary, remove, more bottom-right.
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'remove', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'remove'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      // Row above right-to-left tight: e1 right edge,
      // then e2, e3 towards the left.
      expect(_right(tester, 'e1'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'e2', 'e1'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'e3', 'e2'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'e1'), lessThan(_centerY(tester, 'more')));
      // Top row right-to-left: e4 right edge, e5 tight
      // before it (short row stays right-anchored).
      expect(_right(tester, 'e4'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'e5', 'e4'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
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
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'remove', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'remove'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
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
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'remove', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'remove'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_right(tester, 'e1'), closeTo(400, 0.5));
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
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'drag', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'fav', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'fav'), _centerY(tester, 'main-switch'));
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_centerY(tester, 'status'),
          greaterThan(_centerY(tester, 'main-switch')));
      expect(tester.takeException(), isNull);
    });

    // 无主开关：拖拽进右列紧跟展开正下方一排，其余
    // 开关在其下右往左排；折叠时右列层仍在展开
    // 正下方（与摘要并排，不沉到摘要下面），不随
    // 展开内容隐藏。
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
      // No main switch: the drag handle takes the row
      // directly under the expand capsule at the right
      // edge; the remaining switch flows below it,
      // also right-anchored, row gap 10.
      expect(_dy(tester, 'drag'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'drag'), closeTo(400, 0.5));
      expect(_right(tester, 'sw1'), closeTo(400, 0.5));
      expect(_dy(tester, 'sw1'),
          _dy(tester, 'drag') + 20 + SkyCardTemplate.layerRowGap);
      // Right layer beside the summary: the drag row
      // top is above the summary's bottom, not pushed
      // below it.
      expect(_dy(tester, 'drag'),
          lessThan(tester.getBottomLeft(find.text('摘要字段')).dy));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate left/right columns', () {
    // 开关钉在展开正下方（dy = 展开底 + 10），与左列
    // 摘要长短无关；摘要在左列内整宽、与开关保持
    // gap 14，不进开关之间；底部操作沉底（随摘要
    // 变长下移），展开内容整宽在左右列下方且右列
    // 开关不移位。
    testWidgets(
        'switch pinned under expand regardless of summary '
        'length; bottom sunk; expand keeps right column',
        (WidgetTester tester) async {
      Widget card(double summaryHeight,
              {bool expanded = false, ValueChanged<bool>? onChanged}) =>
          SkyCardTemplate(
            title: '订阅卡',
            summaryWidget: Container(
              key: const ValueKey<String>('summary-block'),
              width: double.infinity,
              height: summaryHeight,
              color: Colors.blueGrey,
            ),
            palette: _box('palette', 28, 28),
            expanded: expanded,
            onExpansionChanged: onChanged ?? (_) {},
            favoriteAction: _box('fav', 24, 20),
            dragHandle: _box('drag', 24, 20),
            mainSwitch: _box('main-switch', 44, 20),
            primaryAction: _box('primary', 72, 20),
            moreAction: _box('more', 40, 20),
            child: _box('child', 10, 30),
          );

      await _pump(tester, card(18));
      final double shortSwitchDy = _dy(tester, 'main-switch');
      final double shortMoreDy = _dy(tester, 'more');
      expect(shortSwitchDy,
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      // Summary fills the left column and stops gap 14
      // before the favourite switch; it never sits
      // between the switches.
      expect(_dx(tester, 'summary-block'), 0);
      expect(_right(tester, 'summary-block') + 14,
          closeTo(_dx(tester, 'fav'), 0.5));
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      // Bottom sunk: 更多 bottom is the card bottom.
      expect(
          tester.getBottomLeft(find.byKey(const ValueKey<String>('more'))).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);

      bool expanded = false;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) => card(
            180,
            expanded: expanded,
            onChanged: (bool v) => setState(() => expanded = v),
          ),
        ),
      );
      // Long summary: switch dy unchanged (not sunk
      // below the summary), bottom actions pushed down.
      expect(_dy(tester, 'main-switch'), shortSwitchDy);
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(
          tester
              .getBottomLeft(
                  find.byKey(const ValueKey<String>('summary-block')))
              .dy,
          greaterThan(_dy(tester, 'main-switch') + 20));
      expect(_dy(tester, 'more'), greaterThan(shortMoreDy));
      expect(
          tester.getBottomLeft(find.byKey(const ValueKey<String>('more'))).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);

      // Expanding: content full-width under both
      // columns, right column switches unmoved, bottom
      // still sunk below the content.
      await tester.tap(_capsule);
      await tester.pump();
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(
          _dy(tester, 'child'),
          greaterThan(tester
              .getBottomLeft(
                  find.byKey(const ValueKey<String>('summary-block')))
              .dy));
      expect(_dy(tester, 'main-switch'), shortSwitchDy);
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(
          _dy(tester, 'more'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('child')))
              .dy));
      expect(
          tester.getBottomLeft(find.byKey(const ValueKey<String>('more'))).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(_dy(tester, 'main-switch'), shortSwitchDy);
      expect(tester.takeException(), isNull);
    });

    // 国旗 + 长名不竖排：含 leading 的标题区至少约
    // 120 保底，右侧调色板+展开收缩让位；更窄时按
    // 比例保底（60%），控件继续收缩不溢出。
    testWidgets('flag + long name keeps title area, controls shrink',
        (WidgetTester tester) async {
      const String longName = '香港高速专线节点名称很长很长';
      Widget nodeCard() => SkyCardTemplate(
            title: longName,
            leading: _box('flag', 32, 32),
            summary: const <Widget>[Text('vless · tcp')],
            palette: _box('palette', 28, 28),
            expanded: false,
            onExpansionChanged: (_) {},
            favoriteAction: _box('star', 28, 28),
            moreAction: _box('more', 40, 20),
          );

      await _pump(tester, nodeCard(), width: 220);
      Size nameSize = tester.getSize(find.text(longName));
      // Title area (flag 32 + spacing 12 + name) keeps
      // the 120 floor: name gets ~76, several characters
      // per line instead of one-character vertical text.
      expect(_dx(tester, 'flag'), 0);
      expect(tester.getTopLeft(find.text(longName)).dx, 32 + AppSpacing.md);
      expect(nameSize.width, greaterThanOrEqualTo(70));
      expect(tester.getTopLeft(find.text(longName)).dx + nameSize.width,
          lessThanOrEqualTo(SkyCardTemplate.titleMinWidth + 0.5));
      expect(
          _dx(tester, 'palette') -
              (tester.getTopLeft(find.text(longName)).dx + nameSize.width),
          greaterThanOrEqualTo(14 - 0.5));
      // Palette + expand shrank into the remaining
      // width, still right-aligned with fixed 8 spacing.
      expect(tester.getTopRight(_capsule).dx, closeTo(220, 0.5));
      expect(tester.getTopLeft(_capsule).dx - _right(tester, 'palette'),
          SkyCardTemplate.controlSpacing);
      expect(tester.takeException(), isNull);

      await _pump(tester, nodeCard(), width: 180);
      nameSize = tester.getSize(find.text(longName));
      // Proportional floor (60% of 180 = 108): name
      // still gets ~64 beside the flag, controls shrink
      // further, nothing overflows.
      expect(nameSize.width, greaterThanOrEqualTo(60));
      expect(tester.getTopRight(_capsule).dx, closeTo(180, 0.5));
      expect(
          _dx(tester, 'palette') -
              (tester.getTopLeft(find.text(longName)).dx + nameSize.width),
          greaterThanOrEqualTo(14 - 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate slot scaling', () {
    // Regression (device screenshot): a 44-tall primary
    // button squeezed into the 32 slot clipped its label
    // top/bottom. The slot must scale the whole button.
    testWidgets('44-tall button scales into slot, label unclipped',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '连接状态',
          summary: const <Widget>[Text('未连接')],
          primaryAction: FilledButton(
            key: const ValueKey<String>('connect'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            ),
            onPressed: () {},
            child: const Text('连接'),
          ),
          moreAction: _box('more', 40, 20),
        ),
        width: 360,
      );
      final Rect button =
          tester.getRect(find.byKey(const ValueKey<String>('connect')));
      final Rect label = tester.getRect(find.text('连接'));
      expect(button.height, closeTo(SkyCardTemplate.railSlotMaxHeight, 0.5));
      expect(button.right, lessThan(360));
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_gapBetween(tester, 'connect', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      // Label fully inside the painted button, with
      // breathing room top and bottom (not clipped).
      expect(label.top, greaterThan(button.top));
      expect(label.bottom, lessThan(button.bottom));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate attribute row and summary dedupe', () {
    // 属性行在标题正下方、摘要上方，左列内整宽避开
    // 右列（与调色板保持 gap）；没有属性不渲染
    // 不占位（高度与无属性行时一致）。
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
      // Left-column width, not card width: its right
      // edge keeps the default gap 14 from the palette.
      expect(tester.getSize(attr).width, lessThan(400));
      expect(tester.getTopRight(attr).dx + 14,
          closeTo(_dx(tester, 'palette'), 0.5));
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

  group('SkyCardTemplate 定版右列/折叠底部/摘要防御', () {
    // 无主开关也无其余开关：收藏/拖拽/状态进右列
    // 紧跟展开正下方（dy = 展开底 + 10，顺序收藏、
    // 拖拽、状态，靠右紧贴间距 8），不沉底部；
    // 其余开关在其下右往左排。
    testWidgets(
        'no main switch: fav/drag/status row under expand, '
        'switches below, never bottom', (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '节点卡',
          summary: const <Widget>[Text('摘要字段')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          favoriteAction: _box('fav', 24, 20),
          dragHandle: _box('drag', 24, 20),
          statusControl: _box('status', 40, 20),
          switches: <Widget>[_box('sw1', 44, 20)],
          primaryAction: _box('primary', 72, 32),
          moreAction: _box('more', 40, 20),
        ),
      );
      final double rowDy =
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap;
      expect(_dy(tester, 'fav'), rowDy);
      expect(_dy(tester, 'drag'), rowDy);
      expect(_dy(tester, 'status'), rowDy);
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'fav', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'drag', 'status'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'drag')));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'status')));
      // Remaining switch below the fav/drag/status row.
      expect(_dy(tester, 'sw1'), rowDy + 20 + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'sw1'), closeTo(400, 0.5));
      // Bottom bar holds only primary/more, hugging the
      // left column bottom (28 + 6 + 18 + 10 = 62);
      // card height is the bar bottom, not stretched
      // below the right layer.
      expect(tester.getTopLeft(_bar).dy, 62);
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'status')));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 94);
      expect(tester.takeException(), isNull);
    });

    // 折叠右列高左列短：底部贴左列下方间距 10，
    // 卡高不因右列撑空白（不沉到右列下方再加一排
    // 底部高）；底部行与右列重叠时在右列左侧靠右。
    testWidgets('folded tall right column does not stretch card height',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '订阅卡',
          summary: const <Widget>[Text('摘要字段')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          mainSwitch: _box('main-switch', 44, 20),
          switches: <Widget>[
            _box('sw1', 44, 20),
            _box('sw2', 44, 20),
            _box('sw3', 44, 20),
            _box('sw4', 44, 20),
          ],
          primaryAction: _box('primary', 72, 20),
          moreAction: _box('more', 40, 20),
          child: _box('child', 10, 30),
        ),
      );
      // Right column: capsule 28 + 10 + three switch
      // rows (20*3 + 10*2) = 118. Left column 52.
      // Folded bar top = 52 + 10 = 62, bar bottom 82;
      // card height = right bottom 118, NOT
      // 118 + 10 + 20 = 148.
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(tester.getTopLeft(_bar).dy, 62);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 118);
      // Bar row overlaps the switch layer (widest row
      // 44*3 + 8*2 = 148), so 更多 right-aligns left
      // of it: 400 - 148 - 8 = 244, clear of sw3.
      expect(_right(tester, 'more'), closeTo(244, 0.5));
      expect(_dx(tester, 'sw3') - _right(tester, 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(tester.takeException(), isNull);
    });

    // 展开底部沉底保持：展开内容整宽在左右列下方，
    // 底部在其下卡片最底、「更多」最右下，右列开关
    // dy 不随展开移位。
    testWidgets('expanded bottom stays sunk below full-width content',
        (WidgetTester tester) async {
      bool expanded = false;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) =>
              SkyCardTemplate(
            title: '订阅卡',
            summary: const <Widget>[Text('摘要字段')],
            palette: _box('palette', 28, 28),
            expanded: expanded,
            onExpansionChanged: (bool v) => setState(() => expanded = v),
            mainSwitch: _box('main-switch', 44, 20),
            switches: <Widget>[
              _box('sw1', 44, 20),
              _box('sw2', 44, 20),
              _box('sw3', 44, 20),
              _box('sw4', 44, 20),
            ],
            primaryAction: _box('primary', 72, 20),
            moreAction: _box('more', 40, 20),
            child: _box('child', 10, 30),
          ),
        ),
      );
      final double switchDy = _dy(tester, 'main-switch');
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 118);

      await tester.tap(_capsule);
      await tester.pump();
      // Upper bottom 118 + 10 + child 30 + 10 + bar 20.
      expect(_dy(tester, 'main-switch'), switchDy);
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'), 128);
      expect(tester.getTopLeft(_bar).dy, 168);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(tester.getBottomLeft(_bar).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 188);

      await tester.tap(_capsule);
      await tester.pump();
      expect(_dy(tester, 'main-switch'), switchDy);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 118);
      expect(tester.takeException(), isNull);
    });

    // 标题多行：调色板/展开对齐标题第一行（顶边
    // 齐平），开关 dy = 展开底 + 10 不随标题行数沉。
    testWidgets('multi-line title: palette/expand align first line',
        (WidgetTester tester) async {
      const String longTitle = '香港高速专线 03 | BGP | 流媒体解锁节点';
      await _pump(
        tester,
        SkyCardTemplate(
          title: longTitle,
          summary: const <Widget>[Text('摘要字段')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          mainSwitch: _box('main-switch', 44, 20),
          moreAction: _box('more', 40, 20),
        ),
        width: 360,
      );
      expect(tester.getSize(find.text(longTitle)).height, greaterThan(28));
      expect(tester.getTopLeft(find.text(longTitle)).dy, 0);
      expect(_dy(tester, 'palette'), 0);
      expect(tester.getTopLeft(_capsule).dy, 0);
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'main-switch'), closeTo(360, 0.5));
      expect(tester.takeException(), isNull);
    });

    // 摘要防御纯逻辑（release 生效路径）：超四截断、
    // 重复去重、与开关/星标重复的状态字段丢弃。
    // 调试期 build 另有断言+日志拦截（见上组）。
    test('summary defence truncates, dedupes, drops repeated state', () {
      final List<Widget> truncated =
          SkyCardTemplate.debugDefendSummaryFields(const <Widget>[
        Text('a'),
        Text('b'),
        Text('c'),
        Text('d'),
        Text('e'),
        Text('f'),
      ]);
      expect(truncated.length, SkyCardTemplate.maxSummaryFields);

      final List<Widget> deduped =
          SkyCardTemplate.debugDefendSummaryFields(const <Widget>[
        Text('当前 香港'),
        Text('当前香港'),
        Text('延迟 38 ms'),
        Text('延迟 38 ms'),
      ]);
      expect(deduped.length, 2);

      final List<Widget> stateDropped =
          SkyCardTemplate.debugDefendSummaryFields(
        const <Widget>[Text('已启用'), Text('已收藏'), Text('成员 45')],
        hasSwitch: true,
        hasFavorite: true,
      );
      expect(stateDropped.length, 1);
      // Without the switch/star the same words are the
      // only place the state is said: kept.
      expect(
        SkyCardTemplate.debugDefendSummaryFields(
          const <Widget>[Text('已启用'), Text('已收藏')],
        ).length,
        2,
      );
    });

    // summaryWidget 整块防御：Wrap/Opacity+Column 直接
    // 排布的字段超四/重复时重建容器只留四字段；
    // 自绘单块原样返回。
    testWidgets('summaryWidget defence rebuilds container to four fields',
        (WidgetTester tester) async {
      final Widget defendedWrap = SkyCardTemplate.debugDefendSummaryWidget(
        const Wrap(
          children: <Widget>[
            Text('a'),
            Text('b'),
            Text('a'),
            Text('c'),
            Text('d'),
            Text('e'),
          ],
        ),
      );
      await _pump(tester, defendedWrap);
      expect(find.text('a'), findsOneWidget);
      expect(find.text('d'), findsOneWidget);
      expect(find.text('e'), findsNothing);
      expect(tester.takeException(), isNull);

      final Widget defendedColumn = SkyCardTemplate.debugDefendSummaryWidget(
        const Opacity(
          opacity: 0.5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('a'),
              SizedBox(height: 4),
              Text('b'),
              SizedBox(height: 4),
              Text('c'),
              SizedBox(height: 4),
              Text('d'),
              SizedBox(height: 4),
              Text('e'),
            ],
          ),
        ),
      );
      await _pump(tester, defendedColumn);
      expect(find.text('d'), findsOneWidget);
      expect(find.text('e'), findsNothing);
      expect(tester.takeException(), isNull);

      const Widget selfDrawn = Text('自绘一块');
      expect(
        identical(
            SkyCardTemplate.debugDefendSummaryWidget(selfDrawn), selfDrawn),
        isTrue,
      );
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
