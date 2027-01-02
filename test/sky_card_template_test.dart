// SkyCardTemplate 流式卡唯一规则 (2027-01-02):
// 先排右侧开关（调色板/展开右上锚点、第一行
// 等高，其余开关从展开正下方右列向下，默认序
// 主开关→收藏→拖拽→状态→其余开关→主操作→
// 附加→移出；调色板/展开/历史/更多是锚点、
// 不在序列内），再排左侧文字（标题→
// 属性→滚动屏/摘要→展开内容，左到右排到距
// 开关一个中文字符换行，开关不随文字变动；
// 属性与标题文字左对齐、满排换行仍左对齐）。
// 文字结束后剩余开关下方从右往左续排（序列
// 第一个先占最右、依次往左），满排下一行继续
// 右往左；超宽（宽过卡内宽减一字再减至少一字
// 文字）不进右列、改续排先占最右，后续窄开关
// 回右列，不收进更多；只有 hiddenControls
// 主动取消才进「更多」单。历史与更多同在最后
// 一行、中间不放开关（续排在它们上方排完），
// 历史左下、更多汉字最右下。按钮只保留文字
// （编辑纯文字参与流式），调色板/展开/收藏/
// 拖拽图标保留。展开折叠同一套规则。滚动屏/
// 摘要防御四事实、
// 状态只说一次不变。旧 railGap/gap 已废弃，
// 一字距按当前文字字号算。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'package:skylane/ui/widgets/proxy_card_standard.dart';

Widget _box(String key, double width, double height) => Container(
      key: ValueKey<String>(key),
      width: width,
      height: height,
      color: Colors.blueGrey,
    );

/// 默认静止全显（showAll + 不滚），布局断言确定；
/// 滚动相关用例显式传 scrollSettings 覆盖。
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
          child: SizedBox(
            width: width,
            child: ScrollCardScope(
              settings: const ScrollCardSettings(
                showAll: true,
                scrollEnabled: false,
              ),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
  // 多泵一帧稳定滚动屏首帧。
  await tester.pump();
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
double _gapBetween(WidgetTester tester, String left, String right) =>
    tester.getRect(find.byKey(ValueKey<String>(right))).left -
    tester.getRect(find.byKey(ValueKey<String>(left))).right;
Finder get _bar => find.byKey(const ValueKey<String>('sky-card-action-bar'));
Finder get _capsule =>
    find.byKey(const ValueKey<String>('sky-card-expand-capsule'));
Finder get _screen => find.byKey(const ValueKey<String>('scroll-info-screen'));
Finder get _moreSheet =>
    find.byKey(const ValueKey<String>('sky-card-more-sheet'));

ScrollCardHistoryEntry _entry(String id, String text) => ScrollCardHistoryEntry(
      id: id,
      category: '当前切换',
      text: text,
      time: DateTime(2027, 1, 2, 12),
    );

void main() {
  group('SkyCardTemplate flow layout', () {
    testWidgets(
        'anchors top-right, attribute under title avoiding '
        'switch one char, right column first, remaining '
        'continue below text, history left, more bottom-right',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '香港池',
          attributeRow: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: <Widget>[
              _box('attr-a', 180, 20),
              _box('attr-b', 180, 20),
              _box('attr-c', 180, 20),
            ],
          ),
          summary: const <Widget>[
            Text('当前 香港 01'),
            Text('成员 45节点'),
          ],
          // 调色板高 20、展开胶囊高 28：居中对齐中心同高。
          palette: _box('palette', 24, 20),
          expanded: false,
          onExpansionChanged: (_) {},
          historyEntries: <ScrollCardHistoryEntry>[_entry('1', '切换到香港')],
          favoriteAction: _box('fav', 24, 20),
          dragHandle: _box('drag', 24, 20),
          statusControl: _box('status', 40, 20),
          mainSwitch: _box('main-switch', 44, 20),
          primaryAction: _box('primary', 72, 32),
          removeAction: _box('remove', 40, 20),
          moreAction: _box('more', 24, 20),
        ),
      );
      // 锚点右上、第一行等高；展开保留箭头图标锚点，
      // 历史纯文字无图标。
      expect(_dx(tester, 'palette'), lessThan(tester.getTopLeft(_capsule).dx));
      expect(tester.getTopRight(_capsule).dx, closeTo(400, 0.5));
      expect(tester.getTopLeft(_capsule).dy, 0);
      expect(_dy(tester, 'palette'), 4);
      expect(_centerY(tester, 'palette'), tester.getCenter(_capsule).dy);
      expect(find.text('展开'), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
      expect(find.byIcon(Icons.history), findsNothing);
      expect(tester.getTopLeft(_capsule).dx - _right(tester, 'palette'),
          SkyCardTemplate.controlSpacing);
      // 右列先排：主开关在展开正下方，收藏→拖拽→状态
      // 依次向下，全部右对齐。
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_dy(tester, 'fav'), greaterThan(_dy(tester, 'main-switch')));
      expect(_dy(tester, 'drag'), greaterThan(_dy(tester, 'fav')));
      expect(_dy(tester, 'status'), greaterThan(_dy(tester, 'drag')));
      for (final String key in <String>['fav', 'drag', 'status']) {
        expect(_right(tester, key), closeTo(400, 0.5), reason: key);
      }
      // 属性紧接标题下、左对齐，右缘距主开关一个
      // 中文字符（属性字号 12），排不完换行左对齐。
      final Finder attr =
          find.byKey(const ValueKey<String>('sky-card-attribute-row'));
      expect(attr, findsOneWidget);
      expect(tester.getTopLeft(attr).dx, 0);
      expect(_dx(tester, 'attr-a'), 0);
      expect(tester.getTopRight(attr).dx,
          closeTo(_dx(tester, 'main-switch') - AppType.caption, 0.5));
      expect(_dy(tester, 'attr-a'),
          greaterThanOrEqualTo(tester.getBottomLeft(_capsule).dy));
      expect(_dy(tester, 'attr-b'), greaterThan(_dy(tester, 'attr-a')));
      expect(_dx(tester, 'attr-b'), 0);
      // 滚动屏在属性下方，避开右侧开关不重叠。
      expect(_screen, findsOneWidget);
      expect(tester.getTopLeft(_screen).dy,
          greaterThan(_dy(tester, 'attr-c') + 20));
      expect(tester.getTopRight(_screen).dx,
          lessThanOrEqualTo(_dx(tester, 'status') - 13 + 0.5));
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('45节点'), findsOneWidget);
      // 文字结束后剩余开关从右往左续排：主操作先
      // 占最右、移出在其左；历史/更多最后一行在
      // 续排下方，中间不放开关，历史左、更多右。
      expect(_dy(tester, 'primary'),
          greaterThan(tester.getBottomLeft(_screen).dy));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'remove'));
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'remove', 'primary'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(
          _dy(tester, 'more'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('primary')))
              .dy));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dx(tester, 'sky-card-history'), 0);
      expect(_centerY(tester, 'sky-card-history'), _centerY(tester, 'more'));
      // 历史行底边即卡底，更多最右下。
      expect(
          tester
              .getBottomLeft(
                  find.byKey(const ValueKey<String>('sky-card-history')))
              .dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(_bar, findsOneWidget);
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
          summaryWidget: const Text('摘要整块'),
          statusControl: _box('status', 40, 20),
          primaryAction: _box('primary', 72, 32),
        ),
      );
      expect(_dx(tester, 'leading'), 0);
      expect(_dx(tester, 'title-row'), 32 + AppSpacing.md);
      expect(_screen, findsOneWidget);
      expect(find.textContaining('摘要整块'), findsOneWidget);
      expect(find.text('不应渲染'), findsNothing);
      // 无锚点时开关从卡顶右列向下：状态→主操作，
      // 无隐藏项无原 more 不留「更多」。
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_dy(tester, 'status'), 0);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), greaterThan(_dy(tester, 'status')));
      expect(find.byKey(const ValueKey<String>('sky-card-more-button')),
          findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('attribute absent takes no space', (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '香港池',
          summary: const <Widget>[Text('成员 45节点')],
          palette: _box('palette', 24, 24),
          expanded: false,
          onExpansionChanged: (_) {},
        ),
      );
      expect(find.byKey(const ValueKey<String>('sky-card-attribute-row')),
          findsNothing);
      // 标题在锚点高内居中（第一行等高），滚动屏
      // 紧随标题下，无属性占位、无开关不挂流式键。
      expect(tester.getTopLeft(_screen).dy,
          closeTo((28 - 15 * 1.25) / 2 + 15 * 1.25 + AppSpacing.sm, 1));
      expect(_bar, findsNothing);
    });

    testWidgets(
        'attribute left aligns with title text beside leading, '
        'fills full width and wraps left-aligned', (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '东京池',
          leading: _box('flag', 32, 32),
          attributeRow: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: <Widget>[
              _box('attr-a', 100, 20),
              _box('attr-b', 100, 20),
              _box('attr-c', 100, 20),
              _box('attr-d', 100, 20),
            ],
          ),
          summary: const <Widget>[Text('成员 45节点')],
          mainSwitch: _box('main-switch', 24, 20),
        ),
      );
      // 属性左边缘 = 标题文字左边缘（leading 32+12），
      // 不对齐卡边；属性旁无开关时满排到右缘，
      // 第四个换行后仍左对齐同一左边缘。
      final double titleDx = tester.getTopLeft(find.text('东京池')).dx;
      expect(titleDx, 32 + AppSpacing.md);
      expect(_dx(tester, 'attr-a'), titleDx);
      expect(_dy(tester, 'attr-b'), _dy(tester, 'attr-a'));
      expect(_dy(tester, 'attr-c'), _dy(tester, 'attr-a'));
      expect(_right(tester, 'attr-c'), greaterThan(340));
      expect(_dy(tester, 'attr-d'), greaterThan(_dy(tester, 'attr-a')));
      expect(_dx(tester, 'attr-d'), titleDx);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'switch positions fixed while text wraps one char '
        'from the switch', (WidgetTester tester) async {
      Widget card(String title, List<ScrollInfoLine> lines) => SkyCardTemplate(
            title: title,
            infoLines: lines,
            palette: _box('palette', 24, 24),
            expanded: false,
            onExpansionChanged: (_) {},
            mainSwitch: _box('main-switch', 44, 20),
            primaryAction: _box('primary', 72, 20),
          );
      await _pump(
          tester,
          card('短标题', const <ScrollInfoLine>[
            ScrollInfoLine(label: '当前', value: '香港 01'),
            ScrollInfoLine(label: '成员', value: '45节点'),
            ScrollInfoLine(label: '延迟', value: '38 ms'),
            ScrollInfoLine(label: '流量', value: '1.2 GB'),
          ]));
      final Offset mainShort =
          tester.getTopLeft(find.byKey(const ValueKey<String>('main-switch')));
      final Offset primaryShort =
          tester.getTopLeft(find.byKey(const ValueKey<String>('primary')));
      // 长标题换行不截断，右缘距锚点至少一个标题字号。
      const String longTitle = '香港高速专线节点名称很长很长很长很长很长很长';
      await _pump(
          tester,
          card(longTitle, const <ScrollInfoLine>[
            ScrollInfoLine(label: '当前', value: '香港 01'),
            ScrollInfoLine(label: '成员', value: '45节点'),
            ScrollInfoLine(label: '延迟', value: '38 ms'),
            ScrollInfoLine(label: '流量', value: '1.2 GB'),
          ]));
      final Rect titleRect = tester.getRect(find.text(longTitle));
      expect(titleRect.height, greaterThan(28));
      expect(titleRect.right,
          lessThanOrEqualTo(_dx(tester, 'palette') - AppType.title + 0.5));
      // 开关位置不随文字换行变动。
      expect(
          tester.getTopLeft(find.byKey(const ValueKey<String>('main-switch'))),
          mainShort);
      expect(tester.getTopLeft(find.byKey(const ValueKey<String>('primary'))),
          primaryShort);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'remaining switches continue right-aligned rows, '
        'full row wraps, more bottom-right, history left',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '短',
          historyEntries: <ScrollCardHistoryEntry>[_entry('1', '切换')],
          mainSwitch: _box('main-switch', 60, 20),
          favoriteAction: _box('fav', 60, 20),
          dragHandle: _box('drag', 60, 20),
          statusControl: _box('status', 60, 20),
          primaryAction: _box('primary', 60, 20),
          removeAction: _box('remove', 60, 20),
          moreAction: _box('more', 40, 20),
        ),
        width: 360,
      );
      // 文字短，全部续排且从右往左：首行主开关先
      // 占最右，收藏/拖拽/状态/主操作依次往左，
      // 满排后移出下一行继续占最右；历史/更多
      // 最后一行在续排下方，中间不放开关。
      expect(_right(tester, 'main-switch'), closeTo(360, 0.5));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'status')));
      expect(_dx(tester, 'status'), lessThan(_dx(tester, 'drag')));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'fav')));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'main-switch'));
      expect(_gapBetween(tester, 'fav', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dy(tester, 'remove'), greaterThan(_dy(tester, 'main-switch')));
      expect(_right(tester, 'remove'), closeTo(360, 0.5));
      expect(_dx(tester, 'sky-card-history'), 0);
      expect(
          _dy(tester, 'sky-card-history'), greaterThan(_dy(tester, 'remove')));
      expect(_centerY(tester, 'sky-card-history'), _centerY(tester, 'more'));
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(
          tester
              .getBottomLeft(
                  find.byKey(const ValueKey<String>('sky-card-history')))
              .dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      // 装不下不进「更多」：全部开关都在卡上。
      for (final String key in <String>[
        'main-switch',
        'fav',
        'drag',
        'status',
        'primary',
        'remove',
        'more',
      ]) {
        expect(find.byKey(ValueKey<String>(key)), findsOneWidget, reason: key);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'super-wide switch takes its own row, later narrow '
        'switch returns to right column', (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '出口池',
          infoLines: const <ScrollInfoLine>[
            ScrollInfoLine(label: '当前', value: '香港 01'),
            ScrollInfoLine(label: '成员', value: '45节点'),
            ScrollInfoLine(label: '延迟', value: '38 ms'),
            ScrollInfoLine(label: '流量', value: '1.2 GB'),
            ScrollInfoLine(label: '到期', value: '2027-02-01'),
            ScrollInfoLine(label: '更新', value: '02:18'),
          ],
          palette: _box('palette', 24, 24),
          expanded: false,
          onExpansionChanged: (_) {},
          // 主操作 380 宽过卡内宽 400 减一字距再减
          // 至少一字宽文字（定版第 8 节），不进右列、
          // 改续排先占最右；其后的移出是窄开关，
          // 仍回右列不 latch。
          primaryAction: _box('primary', 380, 20),
          removeAction: _box('remove', 60, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      expect(_right(tester, 'remove'), closeTo(400, 0.5));
      expect(_dy(tester, 'remove'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_w(tester, 'primary'), 380);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'),
          greaterThan(tester.getBottomLeft(_screen).dy));
      // 更多是右下锚点、不在开关序列内：最后一行
      // 在超宽续排下方最右，卡底即更多底边。
      expect(
          _dy(tester, 'more'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('primary')))
              .dy));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(
          tester.getBottomLeft(find.byKey(const ValueKey<String>('more'))).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(tester.takeException(), isNull);
    });

    testWidgets('expanded follows the same flow rule, no sunk bar',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '出口池',
          summary: const <Widget>[Text('成员 45节点')],
          palette: _box('palette', 24, 24),
          expanded: true,
          onExpansionChanged: (_) {},
          mainSwitch: _box('main-switch', 44, 20),
          primaryAction: _box('primary', 72, 20),
          moreAction: _box('more', 40, 20),
          child: _box('child', 10, 120),
        ),
      );
      // 开关从展开正下方右列向下，展开文字避开开关
      // 一个正文字号（14），不另设底部沉底。
      expect(_dy(tester, 'main-switch'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_dy(tester, 'primary'), greaterThan(_dy(tester, 'main-switch')));
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'primary')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_right(tester, 'child'),
          closeTo(_dx(tester, 'primary') - AppType.body, 0.5));
      expect(find.text('收起'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'edit is text-only in the flow, drag icon after main '
        'switch with favorite close by', (WidgetTester tester) async {
      int editTaps = 0;
      await _pump(
        tester,
        SkyCardTemplate(
          title: '规则卡',
          infoLines: const <ScrollInfoLine>[
            ScrollInfoLine(label: '当前', value: '香港 01'),
            ScrollInfoLine(label: '成员', value: '45节点'),
            ScrollInfoLine(label: '延迟', value: '38 ms'),
            ScrollInfoLine(label: '流量', value: '1.2 GB'),
            ScrollInfoLine(label: '到期', value: '2027-02-01'),
            ScrollInfoLine(label: '更新', value: '02:18'),
            ScrollInfoLine(label: '协议', value: 'vless'),
            ScrollInfoLine(label: '传输', value: 'ws'),
            ScrollInfoLine(label: '安全', value: 'tls'),
            ScrollInfoLine(label: '地区', value: '香港'),
            ScrollInfoLine(label: '倍率', value: '1.0'),
            ScrollInfoLine(label: '备注', value: '高速'),
          ],
          palette: _box('palette', 24, 24),
          expanded: false,
          onExpansionChanged: (_) {},
          mainSwitch: _box('main-switch', 44, 20),
          favoriteAction: const Icon(Icons.star, key: ValueKey<String>('fav')),
          dragHandle:
              const Icon(Icons.drag_indicator, key: ValueKey<String>('drag')),
          // 编辑无论主操作还是附加：只保留文字「编辑」。
          primaryAction: FilledButton.icon(
            key: const ValueKey<String>('edit'),
            onPressed: () => editTaps++,
            icon: const Icon(Icons.edit_outlined, size: 16),
            label: const Text('编辑'),
          ),
          extraActions: <Widget>[
            OutlinedButton.icon(
              key: const ValueKey<String>('speed'),
              onPressed: () {},
              icon: const Icon(Icons.bolt_outlined, size: 16),
              label: const Text('测速'),
            ),
          ],
          removeAction: IconButton(
            key: const ValueKey<String>('remove'),
            tooltip: '移除',
            onPressed: () {},
            icon: const Icon(Icons.close, size: 19),
          ),
          moreAction: _box('more', 40, 20),
        ),
      );
      // 普通按钮无图标，收藏/拖拽图标保留。
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(find.byIcon(Icons.bolt_outlined), findsNothing);
      expect(find.byIcon(Icons.close), findsNothing);
      expect(find.byIcon(Icons.star), findsOneWidget);
      expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
      expect(find.text('编辑'), findsOneWidget);
      expect(find.text('测速'), findsOneWidget);
      expect(find.text('移除'), findsOneWidget);
      // 右列顺序：主开关→收藏→拖拽→编辑（主操作）
      // →测速（附加）→移除，更多锚点最后一行最
      // 右下；编辑不沉底、不藏更多，文字避开拖拽
      // 一字距。
      expect(_dy(tester, 'main-switch'), lessThan(_dy(tester, 'fav')));
      expect(_dy(tester, 'fav'), lessThan(_dy(tester, 'drag')));
      expect(_dy(tester, 'drag'), lessThan(_dy(tester, 'edit')));
      expect(_dy(tester, 'edit'), lessThan(_dy(tester, 'speed')));
      expect(_dy(tester, 'speed'), lessThan(_dy(tester, 'remove')));
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'remove')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(tester.getTopRight(_screen).dx,
          lessThanOrEqualTo(_dx(tester, 'drag') - 13 + 0.5));
      await tester.tap(find.byKey(const ValueKey<String>('edit')));
      await tester.pump();
      expect(editTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('edit and drag continue after short text, not sunk',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '短',
          mainSwitch: _box('main-switch', 44, 20),
          favoriteAction: const Icon(Icons.star, key: ValueKey<String>('fav')),
          dragHandle:
              const Icon(Icons.drag_indicator, key: ValueKey<String>('drag')),
          extraActions: <Widget>[
            FilledButton.icon(
              key: const ValueKey<String>('edit'),
              onPressed: () {},
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('编辑'),
            ),
          ],
          moreAction: _box('more', 40, 20),
        ),
      );
      // 文字结束后剩余开关从右往左续排：主开关先
      // 占最右，收藏/拖拽/编辑依次往左同一行；
      // 拖拽图标保留、编辑纯文字，更多锚点在
      // 续排下方最后一行最右下。
      expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(find.text('编辑'), findsOneWidget);
      expect(_centerY(tester, 'drag'), _centerY(tester, 'edit'));
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_dx(tester, 'edit'), lessThan(_dx(tester, 'drag')));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'fav')));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_gapBetween(tester, 'edit', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'edit')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate scroll screen', () {
    const List<ScrollInfoLine> lines = <ScrollInfoLine>[
      ScrollInfoLine(label: '当前', value: '香港 01'),
      ScrollInfoLine(label: '成员', value: '45节点'),
      ScrollInfoLine(label: '延迟', value: '38 ms'),
    ];

    testWidgets('infoLines priority, folded lines, expanded all',
        (WidgetTester tester) async {
      bool expanded = false;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) =>
              SkyCardTemplate(
            title: '出口池',
            summary: const <Widget>[Text('摘要不渲染')],
            infoLines: lines,
            scrollSettings: const ScrollCardSettings(lines: 2),
            expanded: expanded,
            onExpansionChanged: (bool v) => setState(() => expanded = v),
            primaryAction: _box('primary', 72, 20),
            moreAction: _box('more', 40, 20),
            child: _box('child', 10, 30),
          ),
        ),
      );
      // infoLines 优先，折叠显示设定 2 行。
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(find.textContaining('38 ms'), findsNothing);
      expect(find.text('摘要不渲染'), findsNothing);
      final double moreRight = _right(tester, 'more');
      final double primaryDx = _dx(tester, 'primary');
      final double primaryDy = _dy(tester, 'primary');

      await tester.tap(_capsule);
      await tester.pump();
      // 展开默认全显不滚，展开内容在屏下方；展开与
      // 折叠同一套流式规则，主操作右列位置不变，
      // 更多仍最右（文字变长后回右列）。
      expect(find.textContaining('38 ms'), findsOneWidget);
      expect(_w(tester, 'child'), 400);
      expect(
          _dy(tester, 'child'), greaterThan(tester.getBottomLeft(_screen).dy));
      expect(_right(tester, 'more'), moreRight);
      expect(_dx(tester, 'primary'), primaryDx);
      expect(_dy(tester, 'primary'), primaryDy);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('expandScroll: expanded still scrolls lines',
        (WidgetTester tester) async {
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '出口池',
          infoLines: lines,
          scrollSettings: ScrollCardSettings(lines: 2, expandScroll: true),
          expanded: true,
          child: SizedBox(height: 10),
        ),
      );
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('38 ms'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'expanded long info line wraps in full; '
        'expandScroll stays single-line ellipsis', (WidgetTester tester) async {
      const String longValue = '香港高速专线节点名称很长很长很长很长很长很长'
          '很长很长很长很长很长很长很长很长很长很长';
      const List<ScrollInfoLine> longLines = <ScrollInfoLine>[
        ScrollInfoLine(label: '当前', value: longValue),
        ScrollInfoLine(label: '成员', value: '45节点'),
      ];
      Finder longText() => find.byWidgetPredicate((Widget w) =>
          w is Text &&
          (w.textSpan?.toPlainText().contains(longValue) ?? false));

      // 展开全显不滚：长文本换行全文，屏随内容长高。
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '出口池',
          infoLines: longLines,
          scrollSettings: ScrollCardSettings(lines: 2),
          expanded: true,
        ),
      );
      Text text = tester.widget<Text>(longText());
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      final double expandedHeight = tester.getSize(_screen).height;
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // expandScroll 开：仍单行省略、固定屏高。
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '出口池',
          infoLines: longLines,
          scrollSettings: ScrollCardSettings(lines: 2, expandScroll: true),
          expanded: true,
        ),
      );
      text = tester.widget<Text>(longText());
      expect(text.maxLines, 1);
      expect(text.softWrap, isFalse);
      expect(text.overflow, TextOverflow.ellipsis);
      expect(tester.getSize(_screen).height, lessThan(expandedHeight));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('scrollEnabled off: static set lines, no rotation',
        (WidgetTester tester) async {
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '出口池',
          infoLines: lines,
          scrollSettings: ScrollCardSettings(lines: 2, scrollEnabled: false),
          expanded: false,
        ),
      );
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('45节点'), findsOneWidget);
      expect(find.textContaining('38 ms'), findsNothing);
      await tester.pump(const Duration(seconds: 10));
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('38 ms'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('summaryWidget container fields become lines',
        (WidgetTester tester) async {
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '规则卡',
          summaryWidget: Opacity(
            opacity: 0.5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('匹配 3 条'),
                SizedBox(height: 4),
                Text('出口 香港池'),
              ],
            ),
          ),
        ),
      );
      expect(_screen, findsOneWidget);
      expect(find.textContaining('3 条'), findsOneWidget);
      expect(find.textContaining('香港池'), findsOneWidget);
    });

    testWidgets('self-drawn summary block kept as one block',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '首页卡',
          summaryWidget: _box('tiles', 200, 48),
        ),
      );
      // 提取不到文案的自绘块原样保留（一行一块），
      // 键不丢、进块滚动区。
      expect(_screen, findsOneWidget);
      expect(find.byKey(const ValueKey<String>('tiles')), findsOneWidget);
      expect(_w(tester, 'tiles'), 200);
      // summaryWidget 存量键挂中区（转行时不丢）。
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '键卡',
          summaryWidget: Wrap(
            key: ValueKey<String>('summary-key'),
            children: <Widget>[Text('状态 已连接')],
          ),
        ),
      );
      expect(find.byKey(const ValueKey<String>('summary-key')), findsOneWidget);
    });

    testWidgets('non-text summary blocks rotate by lines',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '块卡',
          summary: <Widget>[
            _box('block-a', 60, 18),
            _box('block-b', 60, 18),
            _box('block-c', 60, 18),
          ],
          scrollSettings: const ScrollCardSettings(
            lines: 1,
            intervalSeconds: 1,
          ),
          expanded: false,
        ),
      );
      expect(find.byKey(const ValueKey<String>('block-a')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('block-b')), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey<String>('block-b')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('SkyCardTemplate continuation and more', () {
    testWidgets('one switch only: no more; two shown, no more',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '单开关',
          mainSwitch: _box('main-switch', 44, 20),
        ),
      );
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(find.byKey(const ValueKey<String>('sky-card-more-button')),
          findsNothing);
      expect(find.text('更多'), findsNothing);

      await _pump(
        tester,
        SkyCardTemplate(
          title: '双控件',
          favoriteAction: _box('fav', 24, 20),
          mainSwitch: _box('main-switch', 44, 20),
        ),
      );
      // 主开关→收藏从右往左续排：主开关先占最右、
      // 收藏在其左，无更多。
      expect(find.byKey(const ValueKey<String>('fav')), findsOneWidget);
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'fav', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(find.text('更多'), findsNothing);

      // 一个开关 + 次要操作（moreAction）：开关续排
      // 占最右，更多锚点在其下方最后一行最右下。
      await _pump(
        tester,
        SkyCardTemplate(
          title: '单开关加更多',
          mainSwitch: _box('main-switch', 44, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'main-switch')));
    });

    testWidgets(
        'narrow card: switches wrap to next row, none hidden '
        'into more, all tappable on card', (WidgetTester tester) async {
      int favTaps = 0;
      await _pump(
        tester,
        SkyCardTemplate(
          title: '窄卡',
          favoriteAction: InkWell(
            key: const ValueKey<String>('fav'),
            onTap: () => favTaps++,
            child: const SizedBox(width: 60, height: 20),
          ),
          dragHandle: _box('drag', 60, 20),
          statusControl: _box('status', 60, 20),
          mainSwitch: _box('main-switch', 60, 20),
          primaryAction: _box('primary', 60, 20),
          removeAction: _box('remove', 60, 20),
        ),
        width: 220,
      );
      // 220 宽从右往左满排换行：首行主开关先占
      // 最右、收藏/拖拽依次往左，下一行状态先占
      // 最右、主操作/移出依次往左；不自备「更多」，
      // 收藏在卡上直接可点。
      expect(find.byKey(const ValueKey<String>('sky-card-more-button')),
          findsNothing);
      expect(find.text('更多'), findsNothing);
      expect(_right(tester, 'main-switch'), closeTo(220, 0.5));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'fav')));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_dy(tester, 'status'), greaterThan(_dy(tester, 'main-switch')));
      expect(_right(tester, 'status'), closeTo(220, 0.5));
      expect(_dx(tester, 'remove'), lessThan(_dx(tester, 'primary')));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'status')));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'status'));
      await tester.tap(find.byKey(const ValueKey<String>('fav')));
      await tester.pump();
      expect(favTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'original more menu works wide and narrow; narrow '
        'wraps instead of hiding into a sheet', (WidgetTester tester) async {
      String? selected;
      Widget card(double controlWidth) => SkyCardTemplate(
            title: '节点卡',
            favoriteAction: _box('fav', controlWidth, 20),
            primaryAction: _box('primary', controlWidth, 20),
            moreAction: SkyMoreActionsButton<String>(
              key: const ValueKey<String>('more'),
              tooltip: '节点操作',
              onSelected: (String v) => selected = v,
              itemBuilder: (_) => const <PopupMenuEntry<String>>[
                PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
              ],
            ),
          );
      await _pump(tester, card(40));
      await tester.tap(find.byKey(const ValueKey<String>('more')));
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsOneWidget);
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      expect(selected, 'rename');

      await _pump(tester, card(90), width: 220);
      // 窄卡续排换行，收藏仍在卡上，点更多直达原菜单，
      // 不开收纳单。
      expect(find.byKey(const ValueKey<String>('fav')), findsOneWidget);
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'fav')));
      expect(_right(tester, 'more'), closeTo(220, 0.5));
      await tester.tap(find.byKey(const ValueKey<String>('more')));
      await tester.pumpAndSettle();
      expect(_moreSheet, findsNothing);
      expect(find.text('重命名'), findsOneWidget);
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      expect(selected, 'rename');
    });

    testWidgets(
        'wide primary takes its own row, more below it; '
        'single wide switch scales, no more', (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '大字卡',
          primaryAction: _box('primary', 300, 32),
          moreAction: _box('more', 40, 20),
        ),
        width: 220,
      );
      // 超宽主操作缩放占整行右对齐，更多在其下最右下。
      expect(find.byKey(const ValueKey<String>('primary')), findsOneWidget);
      expect(_right(tester, 'primary'), closeTo(220, 0.5));
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'primary')));
      expect(_right(tester, 'more'), closeTo(220, 0.5));

      await _pump(
        tester,
        SkyCardTemplate(
          title: '宽开关',
          mainSwitch: _box('main-switch', 300, 20),
        ),
        width: 220,
      );
      expect(find.byKey(const ValueKey<String>('main-switch')), findsOneWidget);
      expect(_right(tester, 'main-switch'), closeTo(220, 0.5));
      expect(find.text('更多'), findsNothing);
    });

    testWidgets('controlOrder: first entry first in sequence',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '定序卡',
          controlOrder: const <String>['favorite', 'primary'],
          favoriteAction: _box('fav', 24, 20),
          mainSwitch: _box('main-switch', 44, 20),
          primaryAction: _box('primary', 72, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      // 定序表第一项排序列最前：favorite→primary，
      // 未列出的 mainSwitch 按默认序跟在后面。文字
      // 短全部续排、从右往左：favorite 先占最右，
      // primary/mainSwitch 依次往左；更多锚点在
      // 续排下方最后一行最右下。
      expect(_right(tester, 'fav'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'primary', 'fav'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'primary'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dy(tester, 'more'), greaterThan(_dy(tester, 'fav')));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
    });
  });

  group('SkyCardTemplate hiddenControls and history', () {
    testWidgets(
        'hide palette/expand/switches: only more remains, '
        'sheet still operates', (WidgetTester tester) async {
      bool expanded = false;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) =>
              SkyCardTemplate(
            title: '隐藏卡',
            summary: const <Widget>[Text('成员 45节点')],
            palette: _box('palette', 24, 24),
            expanded: expanded,
            onExpansionChanged: (bool v) => setState(() => expanded = v),
            favoriteAction: _box('fav', 24, 20),
            mainSwitch: _box('main-switch', 44, 20),
            hiddenControls: const <String>{
              'palette',
              'expand',
              'favorite',
              'mainSwitch',
            },
            child: _box('child', 10, 30),
          ),
        ),
      );
      expect(find.byKey(const ValueKey<String>('palette')), findsNothing);
      expect(_capsule, findsNothing);
      expect(find.byKey(const ValueKey<String>('fav')), findsNothing);
      expect(find.byKey(const ValueKey<String>('main-switch')), findsNothing);
      // 只留更多，序列最后最右下。
      final Finder moreButton =
          find.byKey(const ValueKey<String>('sky-card-more-button'));
      expect(moreButton, findsOneWidget);
      expect(tester.getTopRight(moreButton).dx, closeTo(400, 0.5));
      await tester.tap(moreButton);
      await tester.pumpAndSettle();
      expect(_moreSheet, findsOneWidget);
      expect(find.byKey(const ValueKey<String>('palette')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('fav')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('main-switch')), findsOneWidget);
      // 单里展开入口可操作。
      await tester
          .tap(find.byKey(const ValueKey<String>('sky-card-expand-in-more')));
      await tester.pumpAndSettle();
      expect(expanded, isTrue);
      expect(find.byKey(const ValueKey<String>('child')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('history left anchor, sheet entries and clear',
        (WidgetTester tester) async {
      int cleared = 0;
      String? tapped;
      await _pump(
        tester,
        SkyCardTemplate(
          title: '历史卡',
          historyEntries: <ScrollCardHistoryEntry>[
            _entry('1', '切换到香港 01'),
            _entry('2', '测速 38 ms'),
          ],
          onClearHistory: () => cleared++,
          onHistoryTap: (ScrollCardHistoryEntry e) => tapped = e.id,
          primaryAction: _box('primary', 72, 20),
        ),
      );
      final Finder history =
          find.byKey(const ValueKey<String>('sky-card-history'));
      expect(history, findsOneWidget);
      expect(tester.getTopLeft(history).dx, 0);
      expect(find.text('2'), findsOneWidget);
      await tester.tap(history);
      await tester.pumpAndSettle();
      expect(find.text('切换到香港 01'), findsOneWidget);
      expect(find.text('测速 38 ms'), findsOneWidget);
      await tester.tap(find.text('测速 38 ms'));
      await tester.pumpAndSettle();
      expect(tapped, '2');
      // 点条目关单（跳去操作）；重新打开历史再清空。
      await tester.tap(history);
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(cleared, 1);
    });

    testWidgets('no history / history disabled / hidden: no placeholder',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '无历史',
          primaryAction: _box('primary', 72, 20),
        ),
      );
      expect(
          find.byKey(const ValueKey<String>('sky-card-history')), findsNothing);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));

      await _pump(
        tester,
        SkyCardTemplate(
          title: '关历史',
          scrollSettings: const ScrollCardSettings(historyEnabled: false),
          historyEntries: <ScrollCardHistoryEntry>[_entry('1', '切换')],
          primaryAction: _box('primary', 72, 20),
        ),
      );
      expect(
          find.byKey(const ValueKey<String>('sky-card-history')), findsNothing);

      await _pump(
        tester,
        SkyCardTemplate(
          title: '藏历史',
          hiddenControls: const <String>{'history'},
          historyEntries: <ScrollCardHistoryEntry>[_entry('1', '切换到香港')],
          primaryAction: _box('primary', 72, 20),
        ),
      );
      expect(
          find.byKey(const ValueKey<String>('sky-card-history')), findsNothing);
      // 历史进更多单，仍可打开。
      await tester
          .tap(find.byKey(const ValueKey<String>('sky-card-more-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('sky-card-history-in-more')),
          findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey<String>('sky-card-history-in-more')));
      await tester.pumpAndSettle();
      expect(find.text('切换到香港'), findsOneWidget);
    });
  });

  group('SkyCardTemplate absent slots and title', () {
    testWidgets('no actions: no flow key, title fills the width',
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
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 20);
    });

    testWidgets('one action only: continuation right edge',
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
      // 标题避开右列主操作一个副标题字号（18）：
      // 400-72-18=310；主操作在右列与标题同高带。
      expect(_w(tester, 'title-row'), 310);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), 0);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 30);
    });

    testWidgets('gap parameter deprecated: one-char gap ignores it',
        (WidgetTester tester) async {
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

      // 旧 railGap 2/32/100/NaN 都不改变锚点位置：
      // 文字-开关距离定死一个中文字符。
      expect(await paletteDx(100), 332);
      expect(await paletteDx(2), 332);
      expect(await paletteDx(32), 332);
      expect(await paletteDx(double.nan), 332);
      expect(await paletteDx(32, width: 380), 308);
      expect(_dy(tester, 'palette'), _dy(tester, 'title-row'));
      expect(_right(tester, 'palette'), closeTo(380, 0.5));
    });

    testWidgets('long title wraps, anchors stay top-right',
        (WidgetTester tester) async {
      const String longTitle = '香港高速专线 03 | BGP | 流媒体解锁';
      await _pump(
        tester,
        SkyCardTemplate(
          title: longTitle,
          summary: const <Widget>[Text('协议 vless'), Text('延迟 42 ms')],
          palette: _box('palette', 28, 28),
          expanded: false,
          onExpansionChanged: (_) {},
          favoriteAction: _box('star', 28, 28),
          moreAction: SkyMoreActionsButton<void>(
            key: const ValueKey<String>('more'),
            tooltip: '节点操作',
            onPressed: () {},
          ),
        ),
        width: 360,
      );
      final Size titleSize = tester.getSize(find.text(longTitle));
      expect(titleSize.width, greaterThan(200));
      expect(titleSize.height, greaterThan(28));
      expect(tester.getTopLeft(find.text(longTitle)).dy, 0);
      expect(_dy(tester, 'palette'), 0);
      expect(tester.getTopLeft(_capsule).dy, 0);
      expect(tester.getTopRight(_capsule).dx, closeTo(360, 0.5));
      // 收藏在右列（展开正下方），更多文字续排最右下，
      // 不用 ⋯ 图标。
      expect(_right(tester, 'star'), closeTo(360, 0.5));
      expect(_dy(tester, 'star'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(
          _dy(tester, 'more'), greaterThan(tester.getBottomLeft(_screen).dy));
      expect(find.text('更多'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('flag + long name keeps title area, anchors shrink',
        (WidgetTester tester) async {
      const String longName = '香港高速专线节点名称很长很长';
      Widget nodeCard() => SkyCardTemplate(
            title: longName,
            leading: _box('flag', 32, 32),
            summary: const <Widget>[Text('协议 vless')],
            palette: _box('palette', 28, 28),
            expanded: false,
            onExpansionChanged: (_) {},
            favoriteAction: _box('star', 28, 28),
            moreAction: _box('more', 40, 20),
          );

      await _pump(tester, nodeCard(), width: 220);
      Size nameSize = tester.getSize(find.text(longName));
      expect(_dx(tester, 'flag'), 0);
      expect(tester.getTopLeft(find.text(longName)).dx, 32 + AppSpacing.md);
      expect(nameSize.width, greaterThanOrEqualTo(70));
      expect(tester.getTopRight(_capsule).dx, closeTo(220, 0.5));
      expect(tester.takeException(), isNull);

      await _pump(tester, nodeCard(), width: 180);
      nameSize = tester.getSize(find.text(longName));
      expect(nameSize.width, greaterThanOrEqualTo(60));
      expect(tester.getTopRight(_capsule).dx, closeTo(180, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('44-tall button scales into slot, label unclipped',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '连接状态',
          summary: const <Widget>[Text('状态 未连接')],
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
      // 连接→更多右列向下，全部右对齐。
      expect(button.right, closeTo(360, 0.5));
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_dy(tester, 'more'), greaterThan(button.top));
      expect(label.top, greaterThan(button.top));
      expect(label.bottom, lessThan(button.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('expanded child flows, fold toggles, same rule',
        (WidgetTester tester) async {
      bool expanded = true;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return SkyCardTemplate(
              title: '出口池',
              summary: const <Widget>[Text('成员 45节点')],
              palette: _box('palette', 24, 24),
              expanded: expanded,
              onExpansionChanged: (bool v) => setState(() => expanded = v),
              primaryAction: _box('primary', 72, 32),
              child: _box('child', 10, 30),
            );
          },
        ),
      );
      // 展开内容在滚动屏下方；其旁无开关时整宽，
      // 主操作在右列（展开正下方）。
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(
          _dy(tester, 'child'), greaterThan(tester.getBottomLeft(_screen).dy));
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'),
          tester.getBottomLeft(_capsule).dy + SkyCardTemplate.layerRowGap);
      expect(find.text('收起'), findsOneWidget);
      final double primaryDy = _dy(tester, 'primary');

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(find.text('展开'), findsOneWidget);
      // 折叠同一套规则：文字变短后主操作转续排
      // 靠右，不另设沉底特例。
      expect(_dy(tester, 'primary'), greaterThan(primaryDy));
      expect(_dy(tester, 'primary'),
          greaterThan(tester.getBottomLeft(_screen).dy));
      expect(_right(tester, 'primary'), closeTo(400, 0.5));

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsOneWidget);
      expect(_dy(tester, 'primary'), primaryDy);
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

  group('SkyCardTemplate summary defence', () {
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
  group('railGap deprecated', () {
    test('resolved railGap is constant, picker has no slider field', () {
      // 一字距定死后 railGap 不再可调：各层传入值
      // 解析结果恒为默认 14，模板 gap 参数忽略
      // （布局断言见 absent slots 组）。
      expect(CardStyleConfig.factory.resolve().railGap, 14);
      CardStyleConfig config = const CardStyleConfig(
        global: CardStylePatch(custom: CardCustomStyle(railGap: 28)),
      );
      config = config.withPatch(
        const CardStylePatch(custom: CardCustomStyle(railGap: 10)),
        scope: CardStyleScope.proxy,
      );
      expect(config.resolve().railGap, 14);
      expect(config.resolve(scope: CardStyleScope.proxy).railGap, 14);
      expect(
          config
              .resolve(scope: CardStyleScope.proxy)
              .visual(SkyPalette.light)
              .railGap,
          14);
    });
  });
}
