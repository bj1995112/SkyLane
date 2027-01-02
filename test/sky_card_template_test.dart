// SkyCardTemplate 流式卡（experiment/flow-card）：文字优先、
// 开关适应。标题左，调色板+展开右上固定锚点（不参与排序）；
// 属性行紧跟标题；头部行（收藏/拖拽紧贴主开关前）从展开
// 正下方开始，文字没排完时其余开关在右侧列排（文字与开关
// 留一个汉字约 14，gap 参数忽略），文字排完后余下开关整行
// 靠右、放不下换下一行仍靠右；超宽开关不进右列挤文字。
// 折叠与展开同一套排法：没有底部操作条、没有开关层容器、
// 没有展开沉底，展开内容整宽排在文字与开关之后。开关槽
// 等高 32、宽随内容，间距横 8 纵 10；缺项顶上不留空位；
// 默认序主开关→收藏→拖拽→状态→编辑→测速→更新→换节点→
// 常用→其他→移出→更多，「更多」汉字恒最后落最右下。
// 摘要最多四事实、去重、状态只说一次；说明流式/一行一项
// 与开关排序（默认/大小/频率/自定义）在 flow_card_test 与
// 编辑器组守。左右间距滑杆/自适应高度/信息样式四档已退役：
// 旧值不生效、不写回，旧存档迁移见 flow_card_test。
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

/// 旧底部操作条 / 开关层容器已退役：流式排布不再渲染它们。
Finder get _bar => find.byKey(const ValueKey<String>('sky-card-action-bar'));
Finder get _switchLayer =>
    find.byKey(const ValueKey<String>('sky-card-switch-layer'));
void _expectNoBarOrLayer() {
  expect(_bar, findsNothing, reason: '流式卡没有底部操作条');
  expect(_switchLayer, findsNothing, reason: '流式卡没有开关层容器');
}

Finder get _capsule =>
    find.byKey(const ValueKey<String>('sky-card-expand-capsule'));

void main() {
  group('SkyCardTemplate F layout', () {
    testWidgets(
        'title row: title+palette+expand only; head under expand, '
        'rest whole-row right, more bottom-right', (WidgetTester tester) async {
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
      _expectNoBarOrLayer();
      // Title row: palette then expand capsule, right edge,
      // sharing the title's row; no action up here.
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(400, 0.5));
      expect(
          _centerY(tester, 'palette'), tester.getCenter(find.text('香港池')).dy);
      expect(find.text('展开'), findsOneWidget);
      expect(
          tester.getSize(_capsule).height, SkyCardTemplate.expandCapsuleHeight);
      // Summary below the title at the left edge, fields on
      // one line (流式排满）.
      expect(_dx(tester, 'summary-a'), 0);
      expect(_dy(tester, 'summary-a'),
          greaterThan(tester.getBottomLeft(_capsule).dy));
      expect(_dy(tester, 'summary-a'), _dy(tester, 'summary-b'));
      // No main switch: the drag handle is the head row
      // directly under the expand capsule (slot top =
      // expand bottom + 10; the 20-tall box centres in the
      // 32 slot), right-anchored.
      expect(_dy(tester, 'handle'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap + 6);
      expect(_right(tester, 'handle'), closeTo(400, 0.5));
      // Short text: the rest cannot fit the right column
      // beside the text, so they take one whole row below,
      // right-aligned in default order 状态→常用→移出→更多，
      // fixed 8 spacing, 更多 most right-bottom.
      expect(_centerY(tester, 'status'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'more'));
      expect(_dx(tester, 'status'), lessThan(_dx(tester, 'primary')));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'remove')));
      expect(_dx(tester, 'remove'), lessThan(_dx(tester, 'more')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dx(tester, 'primary') - _right(tester, 'status'),
          SkyCardTemplate.controlSpacing);
      expect(_dx(tester, 'more') - _right(tester, 'remove'),
          SkyCardTemplate.controlSpacing);
      expect(_centerY(tester, 'more'), greaterThan(_centerY(tester, 'handle')));
      expect(SkyCardTemplate.controlSpacing, 8);
      expect(SkyCardTemplate.layerRowGap, 10);
      // Title area 28 + 6 + summary 18 = 52; head slot
      // 38..70; whole row 80..112.
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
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
      _expectNoBarOrLayer();
      expect(_dx(tester, 'leading'), 0);
      expect(_dx(tester, 'title-row'), 32 + AppSpacing.md);
      // No anchors: 状态 tops the right column beside the
      // text （缺项顶上）; the text column stops one 汉字
      // (14) before the widest control (primary 72):
      // 400 - 14 - 72 = 314.
      expect(_dy(tester, 'status'), 6); // centred in its 32 slot at top 0
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_dx(tester, 'summary-row'), 0);
      expect(_w(tester, 'summary-row'), 314);
      expect(_dy(tester, 'summary-row'), greaterThan(_dy(tester, 'title-row')));
      expect(find.text('不应渲染'), findsNothing);
      // Text ends at 56, so the primary action no longer
      // fits the right column: whole row below, right edge.
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), 66);
      expect(tester.takeException(), isNull);
    });

    testWidgets('short text: actions whole-row right, wide keeps width',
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
      _expectNoBarOrLayer();
      // One title line of text: nothing fits the right
      // column, and the 200-wide action is too wide for it
      // anyway — all three take one whole row below the
      // text, right-aligned in order, width unshrunk.
      expect(_centerY(tester, 'status'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_dy(tester, 'primary'),
          greaterThan(tester.getBottomLeft(find.text('三操作')).dy));
      expect(_dx(tester, 'status'), lessThan(_dx(tester, 'primary')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dx(tester, 'more') - _right(tester, 'primary'),
          SkyCardTemplate.controlSpacing);
      expect(
          tester.getRect(find.byKey(const ValueKey<String>('primary'))).width,
          closeTo(200, 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate absent slots take no space', () {
    testWidgets('no actions: no bar/layer, title fills the width',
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

    testWidgets('palette+expand only: still no bar/layer',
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
      _expectNoBarOrLayer();
      // Text column stops one 汉字 (14) before the action:
      // 400 - 14 - 72 = 314. The 30-tall text cannot host
      // the 32 slot beside it, so the lone action takes
      // the whole row below at the right edge (slot top
      // 40, box centred at 46). Height = 40 + 32.
      expect(_w(tester, 'title-row'), 314);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), 46);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 72);
    });

    testWidgets('gap parameter ignored: text-control gap fixed one 汉字',
        (WidgetTester tester) async {
      // 左右间距滑杆已退役：gap 传什么都不生效，文字与
      // 开关/锚点恒留一个汉字（约 14）。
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

      // Every legacy value lands identically: palette at
      // the right edge, title unmoved.
      expect(await paletteDx(100), 332);
      expect(await paletteDx(2), 332);
      expect(await paletteDx(double.nan), 332);
      expect(await paletteDx(14), 332);
      // Narrower: the title column is what gives —
      // 380 - 14 - 72 = 294 — and the painted gap between
      // title column and palette is exactly one 汉字.
      expect(await paletteDx(32, width: 380), 308);
      expect(_w(tester, 'title-row'), 294);
      expect(_dx(tester, 'palette') - _right(tester, 'title-row'),
          closeTo(14, 0.5));
      expect(_dy(tester, 'palette'), _dy(tester, 'title-row'));
      expect(_right(tester, 'palette'), closeTo(380, 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate expanded content', () {
    testWidgets(
        'child full-width below text and controls; fold keeps '
        'control position (no sunk bar)', (WidgetTester tester) async {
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
      _expectNoBarOrLayer();
      final double paletteDy = _dy(tester, 'palette');
      final double paletteDx = _dx(tester, 'palette');
      final double primaryDy = _dy(tester, 'primary');
      // 整宽： child spans the card, below the summary and
      // below the flow controls — controls do not sink
      // under the expanded content.
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'),
          greaterThan(tester.getBottomLeft(find.text('摘要字段')).dy));
      expect(
          _dy(tester, 'child'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('primary')))
              .dy));
      expect(find.text('收起'), findsOneWidget);
      final double expandedHeight =
          tester.getSize(find.byType(SkyCardTemplate)).height;

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(find.text('展开'), findsOneWidget);
      // 折叠同一套排法： palette and the control stay put,
      // only the expanded content leaves.
      expect(_dy(tester, 'palette'), paletteDy);
      expect(_dx(tester, 'palette'), paletteDx);
      expect(_dy(tester, 'primary'), primaryDy);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height,
          lessThan(expandedHeight));

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsOneWidget);
      expect(find.text('收起'), findsOneWidget);
      expect(_dy(tester, 'primary'), primaryDy);
      expect(
          tester.getSize(find.byType(SkyCardTemplate)).height, expandedHeight);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no expanded slot: child shows below controls, no capsule',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '常开',
          primaryAction: _box('primary', 72, 20),
          child: _box('child', 10, 30),
        ),
      );
      _expectNoBarOrLayer();
      expect(_w(tester, 'child'), 400);
      expect(_capsule, findsNothing);
      expect(
          _dy(tester, 'child'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('primary')))
              .dy));
      expect(tester.takeException(), isNull);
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
    // 44-tall star a page hands in: head star under the
    // expand capsule, 更多 whole-row below it at the
    // right edge, no placeholder rows and no bottom bar.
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
      _expectNoBarOrLayer();
      // No main switch on a node card: the star is the
      // head row directly under the expand capsule
      // (slot top = expand bottom + 10), scaled to the
      // 32 slot instead of being squeezed.
      expect(_dy(tester, 'star'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(tester.getRect(find.byKey(const ValueKey<String>('star'))).height,
          closeTo(SkyCardTemplate.railSlotMaxHeight, 0.5));
      expect(tester.getRect(find.byKey(const ValueKey<String>('star'))).right,
          closeTo(360, 0.5));
      // The shared 「更多」 button is slot height, written
      // as text (never a ⋯ icon), and — text being short —
      // takes the whole row below the head, most
      // right-bottom. Height: head 38..70, row 80..112.
      expect(tester.getSize(find.byKey(const ValueKey<String>('more'))).height,
          SkyCardTemplate.railSlotMaxHeight);
      expect(find.text('更多'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz), findsNothing);
      expect(_dy(tester, 'more'), 80);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
      // Title row: palette → 展开 at the right edge.
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Rule-style card: palette+展开 on the title row,
    // drag → main switch as the head row directly under
    // the expand capsule (beside the summary, not below
    // it), 更多 whole-row below, most right-bottom.
    testWidgets('rule-style card: drag tight before main switch head row',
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
      _expectNoBarOrLayer();
      // Head row top = expand bottom + 10; drag hugs the
      // main switch (fixed 8, not an equal cell away) and
      // the switch keeps the right edge.
      expect(_dy(tester, 'switch-slot'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'switch-slot'), closeTo(360, 0.5));
      expect(
          _dx(tester, 'switch-slot') -
              tester.getRect(find.byKey(const ValueKey<String>('drag'))).right,
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'drag'), _centerY(tester, 'switch-slot'));
      // Short text: 更多 cannot stay in the right column,
      // so it takes the whole row below the head at the
      // right edge — no bottom bar, no overlap with drag.
      // Height: head 38..70, row 80..112.
      expect(_dy(tester, 'more'), 80);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_centerY(tester, 'more'),
          greaterThan(_centerY(tester, 'switch-slot')));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
      expect(tester.takeException(), isNull);
    });

    // 长标题： wraps inside the text column left of
    // palette+展开 (one 汉字 gap), anchors stay on the
    // title's first line at the right edge, summary below
    // the title, star head row, 更多 whole-row right.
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
      _expectNoBarOrLayer();
      final Size titleSize = tester.getSize(find.text(longTitle));
      // Title not crushed to a sliver and not truncated: it
      // wraps to two lines in the text column.
      expect(titleSize.width, greaterThan(200));
      expect(titleSize.height, greaterThan(28));
      expect(tester.getTopLeft(find.text(longTitle)).dy, 0);
      // Palette+展开 align with the title's first line:
      // top edges flush with the title top, right edge,
      // one 汉字 clear of the text column.
      expect(_dy(tester, 'palette'), 0);
      expect(tester.getTopLeft(_capsule).dy, 0);
      expect(_dx(tester, 'palette') - titleSize.width, closeTo(14, 0.5));
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      // Summary in the text column below the title.
      expect(tester.getTopLeft(find.text('vless · tcp')).dx, 0);
      expect(tester.getTopLeft(find.text('vless · tcp')).dy,
          greaterThan(titleSize.height));
      // Star head row under the capsule; 更多 whole row
      // below it at the right edge. Height 112 as the
      // short-title node card: the taller title is
      // absorbed beside the head row, not stacked.
      expect(_dy(tester, 'star'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_dy(tester, 'more'), 80);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
      expect(find.text('展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate flow order and whole-row wrap', () {
    // 收藏/拖拽紧贴主开关前成头部行，其余开关按默认序
    // 跟后；文字短时整行靠右排（不再每排三个、不进
    // 更多菜单），展开内容在文字与开关之后。
    testWidgets('head order, tail whole-row in order, above child',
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
      _expectNoBarOrLayer();
      // Head row: 收藏 → 拖拽 → 主开关 tight at the right
      // edge under the expand capsule, fixed 8 between.
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'drag', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'fav', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'fav'), _centerY(tester, 'main-switch'));
      // Short text: the tail takes one whole row below the
      // head, left-to-right in default order, right-aligned
      // as a row; 更多 last at the right edge.
      const List<String> tail = <String>[
        'sw1',
        'sw2',
        'sw3',
        'sw4',
        'primary',
        'more',
      ];
      for (int k = 0; k < tail.length; k++) {
        expect(_centerY(tester, tail[k]), _centerY(tester, 'more'),
            reason: tail[k]);
        if (k > 0) {
          expect(_gapBetween(tester, tail[k - 1], tail[k]),
              closeTo(SkyCardTemplate.controlSpacing, 0.5),
              reason: '${tail[k - 1]} -> ${tail[k]}');
        }
      }
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      // Vertical gap head -> row is fixed 10 (slot tops:
      // head 38, row 80; boxes centre in their 32 slots).
      expect(_dy(tester, 'sw1') - _dy(tester, 'main-switch'),
          32 + SkyCardTemplate.layerRowGap);
      // Expanded content below text and controls.
      expect(
          _dy(tester, 'child'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('more')))
              .dy));
      expect(tester.takeException(), isNull);
    });

    // 整行放不下就换下一行、仍靠右，操作不进「更多」
    // 菜单：宽操作两行，更多恒最右下。
    testWidgets('flow overflow wraps whole rows, never into more menu',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '多操作卡',
          primaryAction: _box('primary', 72, 20),
          extraActions: <Widget>[
            _box('e1', 60, 20),
            _box('e2', 60, 20),
            _box('e3', 60, 20),
            _box('e4', 60, 20),
            _box('e5', 60, 20),
          ],
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 24, 20),
        ),
      );
      _expectNoBarOrLayer();
      // Row 1 in order: primary, e1..e4 (72 + 4*68 = 344;
      // e5 would overflow), right-aligned as a row.
      expect(_centerY(tester, 'primary'), _centerY(tester, 'e4'));
      expect(_right(tester, 'e4'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'e3', 'e4'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      // Row 2: e5, remove, more — 更多 most right-bottom,
      // row gap 10 between slots.
      expect(_centerY(tester, 'e5'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'more'));
      expect(_dx(tester, 'e5'), lessThan(_dx(tester, 'remove')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dy(tester, 'more') - _dy(tester, 'e4'),
          32 + SkyCardTemplate.layerRowGap);
      expect(tester.takeException(), isNull);
    });

    // 默认序边界：常用 → 其他 → 移出 → 更多，同一整行
    // 左到右，不再按底部优先级右往左分配。
    testWidgets('default order: primary, extra, remove, more last',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '三操作顺序',
          primaryAction: _box('primary', 72, 20),
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      _expectNoBarOrLayer();
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'remove', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'remove'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));

      await _pump(
        tester,
        SkyCardTemplate(
          title: '四操作顺序',
          primaryAction: _box('primary', 72, 20),
          extraActions: <Widget>[_box('e1', 40, 20)],
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      // The extra action joins the same whole row in
      // order (primary -> extra -> remove -> more), it
      // does not wrap above a priority bottom row.
      expect(_centerY(tester, 'e1'), _centerY(tester, 'more'));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'e1')));
      expect(_dx(tester, 'e1'), lessThan(_dx(tester, 'remove')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'remove', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(tester.takeException(), isNull);
    });

    // 收藏+拖拽+状态+主开关：头部行收藏/拖拽/主开关
    // （主开关最右、展开正下方），状态整行跟后靠右。
    testWidgets('head row: fav/drag before main, status after',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '头部行顺序',
          expanded: false,
          onExpansionChanged: (_) {},
          favoriteAction: _box('fav', 24, 20),
          dragHandle: _box('drag', 24, 20),
          statusControl: _box('status', 40, 20),
          mainSwitch: _box('main-switch', 44, 20),
        ),
      );
      _expectNoBarOrLayer();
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

    // 无主开关：拖拽成头部行紧跟展开正下方，其余开关
    // 整行跟后靠右；折叠时不随展开内容隐藏、也不沉底。
    testWidgets('switches without main switch still flow after head',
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
      _expectNoBarOrLayer();
      // Drag head slot directly under the expand capsule
      // (box centred in its 32 slot); the remaining switch
      // whole-row below it, right-anchored, row gap 10.
      expect(_dy(tester, 'drag'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap + 6);
      expect(_right(tester, 'drag'), closeTo(400, 0.5));
      expect(_right(tester, 'sw1'), closeTo(400, 0.5));
      expect(_dy(tester, 'sw1'),
          _dy(tester, 'drag') + 32 + SkyCardTemplate.layerRowGap);
      // Head beside the summary: its top is above the
      // summary's bottom, not pushed below it.
      expect(_dy(tester, 'drag'),
          lessThan(tester.getBottomLeft(find.text('摘要字段')).dy));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate text column and right-column flow', () {
    // 头部行钉在展开正下方，与文字长短无关；文字短时
    // 其余开关整行靠右，文字长时其余开关在右侧列排满
    // （不沉底、不等文字结束才出现）；展开内容整宽在
    // 文字与开关之后，开关不移位。
    testWidgets(
        'head pinned under expand; short text whole-row, long '
        'text right column; expand keeps controls',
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
      _expectNoBarOrLayer();
      final double shortSwitchDy = _dy(tester, 'main-switch');
      final double shortMoreDy = _dy(tester, 'more');
      // Head slot top = expand bottom + 10 (box centred
      // in its 32 slot).
      expect(shortSwitchDy,
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap + 6);
      // Text column stops one 汉字 (14) before the head
      // row; the summary never sits between switches.
      expect(_dx(tester, 'summary-block'), 0);
      expect(_right(tester, 'summary-block') + 14,
          closeTo(_dx(tester, 'fav'), 0.5));
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      // Short text: primary + more whole-row below the
      // head, 更多 most right-bottom.
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(shortMoreDy, greaterThan(shortSwitchDy));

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
      // Long text: head dy unchanged, and the remaining
      // controls now fit the right column beside the
      // text — primary then more stacked at the right
      // edge, well above the text bottom (no sunk bar
      // waiting at the card bottom).
      expect(_dy(tester, 'main-switch'), shortSwitchDy);
      final double summaryBottom = tester
          .getBottomLeft(find.byKey(const ValueKey<String>('summary-block')))
          .dy;
      expect(summaryBottom, greaterThan(_dy(tester, 'main-switch') + 20));
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dy(tester, 'more'),
          _dy(tester, 'primary') + 32 + SkyCardTemplate.layerRowGap);
      expect(_dy(tester, 'more') + 20, lessThan(summaryBottom));
      final double longMoreDy = _dy(tester, 'more');
      final double longPrimaryDy = _dy(tester, 'primary');

      // Expanding: content full-width below text and
      // controls; controls unmoved, 更多 does not sink
      // below the content.
      await tester.tap(_capsule);
      await tester.pump();
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'), greaterThan(summaryBottom));
      expect(_dy(tester, 'main-switch'), shortSwitchDy);
      expect(_dy(tester, 'primary'), longPrimaryDy);
      expect(_dy(tester, 'more'), longMoreDy);
      expect(_dy(tester, 'more'), lessThan(_dy(tester, 'child')));
      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(_dy(tester, 'main-switch'), shortSwitchDy);
      expect(_dy(tester, 'more'), longMoreDy);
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
      _expectNoBarOrLayer();
      final Rect button =
          tester.getRect(find.byKey(const ValueKey<String>('connect')));
      final Rect label = tester.getRect(find.text('连接'));
      expect(button.height, closeTo(SkyCardTemplate.railSlotMaxHeight, 0.5));
      // The button fits the right column beside the short
      // text (right edge); 更多 then takes the whole row
      // below, also at the right edge — no bottom bar
      // pairing them side by side.
      expect(button.right, closeTo(360, 0.5));
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_dy(tester, 'more'), greaterThan(button.bottom));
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

  group('SkyCardTemplate 流式头部/整行/摘要防御', () {
    // 无主开关：收藏/拖拽成头部行紧跟展开正下方，
    // 状态与其余开关整行跟后靠右（短文字），不沉底部。
    testWidgets(
        'no main switch: fav/drag head row under expand, '
        'status and rest whole-row, never bottom', (WidgetTester tester) async {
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
      _expectNoBarOrLayer();
      final double headDy =
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap + 6;
      expect(_dy(tester, 'fav'), headDy);
      expect(_dy(tester, 'drag'), headDy);
      expect(_gapBetween(tester, 'fav', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'drag')));
      // Status is not in the head row any more: it leads
      // the whole row below (status -> switch -> primary
      // -> more), right-aligned, 更多 most right-bottom.
      expect(_centerY(tester, 'status'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'sw1'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_dx(tester, 'status'), lessThan(_dx(tester, 'sw1')));
      expect(_dx(tester, 'sw1'), lessThan(_dx(tester, 'primary')));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'more')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dy(tester, 'status'), headDy + 32 + SkyCardTemplate.layerRowGap);
      // Head 38..70, whole row 80..112.
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
      expect(tester.takeException(), isNull);
    });

    // 文字短、开关多：头部行后其余开关一整行靠右，
    // 卡高不因旧右列三排撑空白，也没有底部条再加一排。
    testWidgets('short text many switches: one whole row, no stretch',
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
      _expectNoBarOrLayer();
      // Head slot under the capsule (box centred in 32).
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap + 6);
      // Tail in one whole row below the head, in order,
      // 更多 most right-bottom. Head 38..70, row 80..112:
      // not the old three-row right column (118) plus a
      // bottom bar.
      const List<String> tail = <String>[
        'sw1',
        'sw2',
        'sw3',
        'sw4',
        'primary',
        'more',
      ];
      for (final String key in tail) {
        expect(_centerY(tester, key), _centerY(tester, 'more'), reason: key);
      }
      expect(_dx(tester, 'sw1'), lessThan(_dx(tester, 'primary')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
      expect(tester.takeException(), isNull);
    });

    // 展开不沉底：展开内容整宽在文字与开关之后，
    // 开关 dy 不随展开移位，更多仍在展开内容上方最右。
    testWidgets('expanded content below controls, controls unmoved',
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
      _expectNoBarOrLayer();
      final double switchDy = _dy(tester, 'main-switch');
      final double moreDy = _dy(tester, 'more');
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);

      await tester.tap(_capsule);
      await tester.pump();
      // Controls unmoved; child full-width below them
      // (112 + 10), height 112 + 10 + 30.
      expect(_dy(tester, 'main-switch'), switchDy);
      expect(_dy(tester, 'more'), moreDy);
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'), 122);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 152);

      await tester.tap(_capsule);
      await tester.pump();
      expect(_dy(tester, 'main-switch'), switchDy);
      expect(_dy(tester, 'more'), moreDy);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 112);
      expect(tester.takeException(), isNull);
    });

    // 标题多行：调色板/展开对齐标题第一行（顶边
    // 齐平），头部槽顶 = 展开底 + 10 不随标题行数沉。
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
      // Head slot top = expand bottom + 10 regardless of
      // title lines (20-tall box centred in its 32 slot).
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap + 6);
      expect(_right(tester, 'main-switch'), closeTo(360, 0.5));
      _expectNoBarOrLayer();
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

  group('retired railGap / adaptive height fields', () {
    test('railGap-only style is empty, sanitised away, never written', () {
      const CardCustomStyle style = CardCustomStyle(railGap: 20);
      // 左右间距已退役：只写它不算已设置，下次保存消失。
      expect(style.isEmpty, isTrue);
      expect(style.sanitized().railGap, isNull);
      expect(style.toJson(), isEmpty);
      expect(
          CardCustomStyle.fromJson(<String, dynamic>{'railGap': 999}).toJson(),
          isEmpty);
      expect(style.diffAgainst(const CardCustomStyle()).railGap, isNull);
      // 自适应/固定高度同样退役。
      const CardCustomStyle height =
          CardCustomStyle(adaptiveHeight: false, fixedHeight: 140);
      expect(height.isEmpty, isTrue);
      expect(height.sanitized().adaptiveHeight, isNull);
      expect(height.sanitized().fixedHeight, isNull);
      expect(height.toJson(), isEmpty);
      // 解析与视觉规格恒定死：间距一个汉字、高度随内容。
      final ResolvedCardStyle resolved = const CardStyleConfig(
        global: CardStylePatch(
          custom: CardCustomStyle(
              railGap: 28, adaptiveHeight: false, fixedHeight: 140),
        ),
      ).resolve();
      expect(resolved.railGap, CardCustomStyle.defaultRailGap);
      expect(resolved.visual(SkyPalette.light).railGap,
          CardCustomStyle.defaultRailGap);
      expect(resolved.visual(SkyPalette.light).adaptiveHeight, isTrue);
    });

    test('flow fields: empty/copy/merge/json/diff/eq/hash', () {
      const CardCustomStyle style = CardCustomStyle(
        flowSort: FlowControlSort.bySize,
        flowTextLayout: FlowTextLayout.lines,
        flowOrder: <FlowControlRole>[
          FlowControlRole.speed,
          FlowControlRole.edit,
        ],
      );
      expect(style.isEmpty, isFalse);
      expect(style.copyWith(flowSort: null).flowSort, isNull);
      expect(
          style
              .mergeOver(
                  const CardCustomStyle(flowSort: FlowControlSort.custom))
              .flowSort,
          FlowControlSort.bySize);
      expect(const CardCustomStyle().mergeOver(style).flowTextLayout,
          FlowTextLayout.lines);
      final CardCustomStyle roundTrip =
          CardCustomStyle.fromJson(style.toJson());
      expect(roundTrip, style);
      expect(roundTrip.hashCode, style.hashCode);
      expect(style.toJson()['flowSort'], 'bySize');
      expect(style.toJson()['flowTextLayout'], 'lines');
      expect(style.toJson()['flowOrder'], <String>['speed', 'edit']);
      // Sparse diff: equal to baseline drops, different keeps.
      expect(style.diffAgainst(style).isEmpty, isTrue);
      expect(
          style
              .diffAgainst(
                  const CardCustomStyle(flowSort: FlowControlSort.defaultOrder))
              .flowSort,
          FlowControlSort.bySize);
      // Unknown enum names in old/corrupt JSON drop to null.
      final CardCustomStyle junk = CardCustomStyle.fromJson(
          <String, dynamic>{'flowSort': 'nope', 'flowTextLayout': 'x'});
      expect(junk.flowSort, isNull);
      expect(junk.flowTextLayout, isNull);
    });

    test('layers resolve flow fields, factory defaults', () {
      final ResolvedCardStyle factory = CardStyleConfig.factory.resolve();
      expect(factory.flowSort, FlowControlSort.defaultOrder);
      expect(factory.flowTextLayout, FlowTextLayout.flow);
      expect(factory.flowOrder, FlowControlRole.defaultOrder);
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(
            custom: CardCustomStyle(flowSort: FlowControlSort.bySize)),
      );
      config = config.withPatch(
        const CardStylePatch(
            custom: CardCustomStyle(
          flowSort: FlowControlSort.custom,
          flowOrder: <FlowControlRole>[
            FlowControlRole.speed,
            FlowControlRole.edit,
          ],
        )),
        scope: CardStyleScope.proxy,
      );
      config = config.withPatch(
        const CardStylePatch(
            custom: CardCustomStyle(flowTextLayout: FlowTextLayout.lines)),
        slotId: 'proxy.pool.a',
      );
      expect(config.resolve().flowSort, FlowControlSort.bySize);
      expect(config.resolve(scope: CardStyleScope.proxy).flowSort,
          FlowControlSort.custom);
      final ResolvedCardStyle slot =
          config.resolve(scope: CardStyleScope.proxy, slotId: 'proxy.pool.a');
      expect(slot.flowTextLayout, FlowTextLayout.lines);
      expect(slot.flowSort, FlowControlSort.custom); // scope follows down
      // Config JSON round-trips the fields at every layer.
      final CardStyleConfig restored =
          CardStyleConfig.fromJson(config.toJson());
      expect(restored, config);
    });

    test('every template materialises flow defaults, stays complete', () {
      for (final CardAppearance appearance in CardAppearance.values) {
        final CardStylePatch template =
            CardTemplates.of(appearance, SkyPalette.light);
        expect(template.custom!.flowSort, FlowControlSort.defaultOrder,
            reason: appearance.name);
        expect(template.custom!.flowTextLayout, FlowTextLayout.flow,
            reason: appearance.name);
        expect(template.custom!.flowOrder, FlowControlRole.defaultOrder,
            reason: appearance.name);
        expect(template.custom!.railGap, isNull, reason: appearance.name);
        expect(template.custom!.isComplete, isTrue, reason: appearance.name);
      }
      expect(CardTemplates.blank(SkyPalette.light).custom!.flowSort,
          FlowControlSort.defaultOrder);
    });
  });

  group('flow editor first screen', () {
    testWidgets(
        'sort/text chips + preview first screen, no retired '
        'controls; save writes only flow diff', (WidgetTester tester) async {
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

      Finder key(String k) => find.byKey(ValueKey<String>(k));
      // 第一屏常显：不用先点以模板为起点，排序四档与
      // 说明排版两档、流式预览都在；退役控件不存在。
      for (final FlowControlSort v in FlowControlSort.values) {
        expect(key('card-flow-sort-${v.name}'), findsOneWidget, reason: v.name);
      }
      for (final FlowTextLayout v in FlowTextLayout.values) {
        expect(key('card-flow-text-${v.name}'), findsOneWidget, reason: v.name);
      }
      expect(key('card-flow-preview'), findsOneWidget);
      expect(key('card-rail-gap'), findsNothing);
      expect(key('card-adaptive-height'), findsNothing);
      expect(key('card-info-custom'), findsNothing);
      expect(
        tester.getTopLeft(key('card-flow-sort-bySize')).dy,
        lessThan(tester.getTopLeft(key('card-start-custom')).dy),
      );

      // Draft only until 保存.
      await tapVisible(key('card-flow-sort-bySize'));
      await tapVisible(key('card-flow-text-lines'));
      expect(config.resolve().flowSort, FlowControlSort.defaultOrder);
      await tapVisible(key('card-editor-save'));
      expect(config.resolve().flowSort, FlowControlSort.bySize);
      expect(config.resolve().flowTextLayout, FlowTextLayout.lines);
      expect(config.global.custom!.setKeys,
          <String>{'flowSort', 'flowTextLayout'});

      // 自定义：上下移行出现，头部与更多不在可调列表里。
      await tapVisible(key('card-flow-sort-custom'));
      expect(key('card-flow-order-edit'), findsOneWidget);
      expect(key('card-flow-order-up-speed'), findsOneWidget);
      expect(key('card-flow-order-down-speed'), findsOneWidget);
      expect(key('card-flow-order-main'), findsNothing);
      expect(key('card-flow-order-more'), findsNothing);
      // 测速上移到编辑前，保存后顺序生效且头部/更多锁死。
      await tapVisible(key('card-flow-order-up-speed'));
      await tapVisible(key('card-editor-save'));
      expect(config.resolve().flowSort, FlowControlSort.custom);
      final List<FlowControlRole> order = config.resolve().flowOrder;
      expect(order.first, FlowControlRole.main);
      expect(order.last, FlowControlRole.more);
      expect(order.indexOf(FlowControlRole.speed),
          lessThan(order.indexOf(FlowControlRole.edit)));

      // 按频率：清除频率入口出现。
      await tapVisible(key('card-flow-sort-byFrequency'));
      expect(key('card-flow-clear-usage'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
