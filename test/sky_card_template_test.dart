// SkyCardTemplate 滚动卡三区规则 (2027-01-02):
// 上区：标题靠左，调色板图标+展开靠右上、
// 第一行等高（标题单行矮于锚点时在锚点高内
// 居中；长标题换行不截断，锚点先收缩保标题
// 最小宽）；属性与卡内容左边缘对齐满宽排，
// 顶边距标题文字底边 6dp 且不压 leading（取
// 标题底边与 leading 底边较低者再加 6），排满
// 才换行、换行后仍左对齐，没有属性不占位。
// 中区：滚动屏整宽（x=0、宽=卡内宽），不被
// 任何开关挤窄；展开内容整宽在中区下方。
// 长信息行所有模式换行全文不省略，expandScroll
// 也一样（展开仍滚设定行数，但行内不裁切）。
// 下区：历史左下、开关/按钮横排、更多汉字
// 最右下，同一行；开关按序列（主开关→收藏→
// 拖拽→状态→其余开关→主操作→附加→移出）
// 从右往左填，序列第一个紧挨更多，填不下到
// 上方行继续右往左、满排再上一行，不收进
// 「更多」；超宽开关独占上方行、不挤历史/
// 更多。只有 hiddenControls 主动取消展示的
// 控件才进「更多」单；无隐藏项、无原
// moreAction 时不留「更多」。按钮只保留文字，
// 调色板/展开/收藏/拖拽图标保留。展开时下区
// 沉到展开内容下方，位置集合与顺序不变。
// controlOrder[0] 最靠右（紧挨更多），未列出
// 的按默认序跟在后面。滚动屏/摘要防御四事实、
// 状态只说一次不变。旧 gap/railGap 已废弃忽略。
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
double _bottom(WidgetTester tester, String key) =>
    tester.getBottomLeft(find.byKey(ValueKey<String>(key))).dy;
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
  group('SkyCardTemplate three-zone layout', () {
    testWidgets(
        'anchors top-right, attribute full-width under title, '
        'screen full width, bottom row history left, switches '
        'right-to-left, more bottom-right', (WidgetTester tester) async {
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
      // 属性与卡左边缘对齐，顶边距标题文字底边
      // 6dp，满宽排满才换行：a/b 同行排到右缘，
      // c 换行仍左对齐，不被下区开关挤窄（上区没有
      // 开关列），也不按展开胶囊底边定位。
      final Finder attr =
          find.byKey(const ValueKey<String>('sky-card-attribute-row'));
      expect(attr, findsOneWidget);
      expect(tester.getTopLeft(attr).dx, 0);
      expect(tester.getSize(attr).width, 400);
      expect(_dx(tester, 'attr-a'), 0);
      expect(
          _dy(tester, 'attr-a'),
          closeTo(
              tester.getBottomLeft(find.text('香港池')).dy + AppSpacing.s6, 0.5));
      expect(_dy(tester, 'attr-b'), _dy(tester, 'attr-a'));
      expect(_right(tester, 'attr-b'), 180 + 6 + 180);
      expect(_dy(tester, 'attr-c'), greaterThan(_dy(tester, 'attr-a')));
      expect(_dx(tester, 'attr-c'), 0);
      // 中区滚动屏整宽：x=0、宽=卡内宽，在属性下方。
      expect(_screen, findsOneWidget);
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(tester.getTopLeft(_screen).dy,
          _bottom(tester, 'attr-c') + AppSpacing.sm);
      expect(find.textContaining('香港 01'), findsOneWidget);
      expect(find.textContaining('45节点'), findsOneWidget);
      // 下区同一行：历史左下、更多汉字最右下，开关
      // 按序列主开关→收藏→拖拽→状态→主操作→移出
      // 从右往左填，主开关紧挨更多、依次往左，
      // 行间控件距定版 8，全部同行居中。
      expect(_dx(tester, 'sky-card-history'), 0);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      const List<String> sequence = <String>[
        'main-switch',
        'fav',
        'drag',
        'status',
        'primary',
        'remove',
      ];
      for (int i = 0; i < sequence.length; i++) {
        expect(
            _centerY(tester, sequence[i]), _centerY(tester, 'sky-card-history'),
            reason: sequence[i]);
        expect(_centerY(tester, sequence[i]), _centerY(tester, 'more'),
            reason: sequence[i]);
        if (i + 1 < sequence.length) {
          expect(
              _dx(tester, sequence[i + 1]), lessThan(_dx(tester, sequence[i])),
              reason: sequence[i + 1]);
          expect(_gapBetween(tester, sequence[i + 1], sequence[i]),
              closeTo(SkyCardTemplate.controlSpacing, 0.5),
              reason: sequence[i + 1]);
        }
      }
      // 下区在中区下方（间距定版 10，按行高最高
      // 的主操作量），下区底边即卡底。
      expect(_dy(tester, 'primary'),
          tester.getBottomLeft(_screen).dy + SkyCardTemplate.actionBarTopGap);
      expect(_bottom(tester, 'primary'),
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
      // 中区整宽在标题行下方；下区同一行状态→主操作
      // 从右往左（状态紧挨右缘、主操作在其左），
      // 无隐藏项无原 more 不留「更多」。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(tester.getTopLeft(_screen).dy, 32 + AppSpacing.sm);
      expect(_right(tester, 'status'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'primary', 'status'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'status'));
      expect(_dy(tester, 'primary'),
          greaterThan(tester.getBottomLeft(_screen).dy));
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
      // 标题在锚点高内居中（第一行等高），中区整宽
      // 紧随上区下（锚点高 28 + 间距 8），无属性
      // 占位、无下区控件不挂下区键。
      expect(tester.getTopLeft(find.text('香港池')).dy,
          closeTo((28 - 15 * 1.25) / 2, 1));
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(tester.getTopLeft(_screen).dy, 28 + AppSpacing.sm);
      expect(_bar, findsNothing);
    });

    testWidgets(
        'attribute left aligns with card edge beside leading, '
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
      // 属性左边缘 = 卡内容左边缘（与滚动屏同左
      // 线），满宽排：三个 100 宽芯片同行，第四个
      // 换行后仍左对齐卡边；一行标题时顶边被
      // 32 图标底边下推到 38，下区主开关不挤窄。
      final double titleDx = tester.getTopLeft(find.text('东京池')).dx;
      expect(titleDx, 32 + AppSpacing.md);
      expect(_dx(tester, 'attr-a'), 0);
      expect(_dy(tester, 'attr-a'), AppSpacing.iconTile + AppSpacing.s6);
      expect(_dy(tester, 'attr-b'), _dy(tester, 'attr-a'));
      expect(_dy(tester, 'attr-c'), _dy(tester, 'attr-a'));
      expect(_right(tester, 'attr-c'), 100 * 3 + 6 * 2);
      expect(_dy(tester, 'attr-d'), greaterThan(_dy(tester, 'attr-a')));
      expect(_dx(tester, 'attr-d'), 0);
      // 主开关在下区最右一行，中区整宽在属性下方。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_dy(tester, 'main-switch'),
          greaterThan(tester.getBottomLeft(_screen).dy));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'attribute top is max(title, leading) bottom + 6dp, '
        'left aligned to card edge, anchors avoided',
        (WidgetTester tester) async {
      // 同一标题/属性，leading 从无到色条高、图标高、
      // 超高四种：属性顶边恒为标题底边与 leading
      // 底边较低者 +6（色条 22 不增高、图标 32
      // 下推到 38），左边缘恒为卡边 0；属性与展开
      // 胶囊同高区间时不重叠（宽度避开锚点）。
      for (final double? leadingHeight in <double?>[null, 22, 32, 64]) {
        await _pump(
          tester,
          SkyCardTemplate(
            title: '局域网直连',
            leading: leadingHeight == null
                ? null
                : _box('leading', 4, leadingHeight),
            attributeRow: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                _box('attr-a', 60, 20),
                _box('attr-b', 300, 20),
              ],
            ),
            summary: const <Widget>[Text('命中 456 次')],
            palette: _box('palette', 24, 20),
            expanded: false,
            onExpansionChanged: (_) {},
          ),
        );
        final double titleBottom = tester.getBottomLeft(find.text('局域网直连')).dy;
        final double expectedTop = (titleBottom > (leadingHeight ?? 0)
                ? titleBottom
                : (leadingHeight ?? 0)) +
            AppSpacing.s6;
        expect(_dy(tester, 'attr-a'), closeTo(expectedTop, 0.5),
            reason: 'leadingHeight=$leadingHeight');
        expect(_dx(tester, 'attr-a'), 0,
            reason: 'leadingHeight=$leadingHeight');
        // 属性行不压展开胶囊：同高区间时右缘在胶囊
        // 左缘之前，换行后仍左对齐。
        final Rect capsule = tester.getRect(_capsule);
        final Rect attrA =
            tester.getRect(find.byKey(const ValueKey<String>('attr-a')));
        final Rect attrB =
            tester.getRect(find.byKey(const ValueKey<String>('attr-b')));
        if (attrA.top < capsule.bottom) {
          expect(attrA.right, lessThanOrEqualTo(capsule.left));
          expect(attrB.right, lessThanOrEqualTo(capsule.left));
        }
        expect(tester.takeException(), isNull,
            reason: 'leadingHeight=$leadingHeight');
      }
    });

    testWidgets(
        'attribute: two-line title and status dot do not push, '
        'anchor height interval avoids anchors by width',
        (WidgetTester tester) async {
      // 两行标题 + 32 图标：标题底边已低于图标，
      // 属性顶边 = 标题底边 +6，不再下推、左对齐卡边。
      const String longTitle = '日本专线01|BGP|流媒体专线节点';
      await _pump(
        tester,
        SkyCardTemplate(
          title: longTitle,
          leading: _box('flag', 32, 32),
          attributeRow: _box('attr-a', 80, 20),
          summary: const <Widget>[Text('协议 Hysteria2')],
          expanded: false,
          onExpansionChanged: (_) {},
        ),
        width: 330,
      );
      final double titleBottom = tester.getBottomLeft(find.text(longTitle)).dy;
      expect(titleBottom, greaterThan(AppSpacing.iconTile));
      expect(_dy(tester, 'attr-a'), closeTo(titleBottom + AppSpacing.s6, 0.5));
      expect(_dx(tester, 'attr-a'), 0);

      // 订阅状态点 8x14：底边高于标题底边，属性
      // 顶边仍是标题底边 +6，不增高。
      await _pump(
        tester,
        SkyCardTemplate(
          title: '订阅A',
          leading: _box('dot', 8, 14),
          attributeRow: _box('attr-a', 80, 20),
          summary: const <Widget>[Text('节点 45 个')],
        ),
      );
      expect(
          _dy(tester, 'attr-a'),
          closeTo(
              tester.getBottomLeft(find.text('订阅A')).dy + AppSpacing.s6, 0.5));
      expect(_dx(tester, 'attr-a'), 0);

      // 矮标题 + 展开锚点：属性顶边进入锚点高
      // 区间时宽度避开锚点，右缘不压胶囊。
      await _pump(
        tester,
        SkyCardTemplate(
          title: '短',
          titleWidget: _box('title-row', 60, 10),
          attributeRow: _box('attr-a', 400, 20),
          summary: const <Widget>[Text('成员 45节点')],
          expanded: false,
          onExpansionChanged: (_) {},
        ),
      );
      final Rect capsule = tester.getRect(_capsule);
      final Rect attr = tester.getRect(
          find.byKey(const ValueKey<String>('sky-card-attribute-row')));
      expect(attr.top, lessThan(capsule.bottom));
      expect(attr.left, 0);
      expect(
          attr.right,
          lessThanOrEqualTo(
              capsule.left - SkyCardTemplate.controlSpacing + 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'bottom switches keep x and order while long title '
        'wraps, screen stays full width', (WidgetTester tester) async {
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
      // 短标题：下区主开关最右、主操作在其左同行，
      // 中区整宽不被开关挤窄。
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'primary', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'main-switch'));
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      final double mainShortDx = _dx(tester, 'main-switch');
      final double primaryShortDx = _dx(tester, 'primary');
      final double mainShortDy = _dy(tester, 'main-switch');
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
      // 下区横向位置与顺序不随标题换行变动（只随
      // 上区变高整体下移），中区仍整宽。
      expect(_dx(tester, 'main-switch'), mainShortDx);
      expect(_dx(tester, 'primary'), primaryShortDx);
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'main-switch'));
      expect(_dy(tester, 'main-switch'), greaterThan(mainShortDy));
      expect(_dy(tester, 'main-switch'),
          greaterThan(tester.getBottomLeft(_screen).dy));
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'bottom row fills right-to-left beside history/more, '
        'overflow continues on the row above', (WidgetTester tester) async {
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
      // 下区最后一行先留历史（左）与更多（右），
      // 开关按序列从右往左填：主开关紧挨更多，
      // 收藏/拖拽依次往左；填不下的状态/主操作/
      // 移出到上方行继续右往左（状态占最右）。
      expect(_dx(tester, 'sky-card-history'), 0);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'fav')));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_gapBetween(tester, 'fav', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'drag', 'fav'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      for (final String key in <String>['main-switch', 'fav', 'drag']) {
        expect(_centerY(tester, key), _centerY(tester, 'more'), reason: key);
        expect(_centerY(tester, key), _centerY(tester, 'sky-card-history'),
            reason: key);
      }
      // 上方行：状态最右贴卡缘，主操作/移出依次往左，
      // 整行在最后一行上方、行距定版 10。
      expect(_right(tester, 'status'), closeTo(360, 0.5));
      expect(_dx(tester, 'remove'), lessThan(_dx(tester, 'primary')));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'status')));
      expect(_gapBetween(tester, 'primary', 'status'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'status'));
      expect(_dy(tester, 'status'), lessThan(_dy(tester, 'main-switch')));
      expect(_bottom(tester, 'status') + SkyCardTemplate.layerRowGap,
          _dy(tester, 'sky-card-history'));
      // 最后一行底边（历史最高）即卡底，更多最右下。
      expect(_bottom(tester, 'sky-card-history'),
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
        'super-wide switch takes its own row above the '
        'history/more row, later narrow continues above it',
        (WidgetTester tester) async {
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
          // 主操作 380 宽过下区最后一行可用宽（卡内宽
          // 400 减更多与间距），独占上方一行右对齐、
          // 不挤更多；其后的移出是窄开关，塞不进超宽
          // 行则再上一行继续右往左，不进「更多」。
          primaryAction: _box('primary', 380, 20),
          removeAction: _box('remove', 60, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      // 中区整宽不被超宽开关挤窄。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      // 下区自上而下：移出行→超宽主操作行→更多行，
      // 行距定版 10；移出/主操作都右对齐贴卡缘。
      expect(_dy(tester, 'remove'),
          tester.getBottomLeft(_screen).dy + SkyCardTemplate.actionBarTopGap);
      expect(_right(tester, 'remove'), closeTo(400, 0.5));
      expect(_w(tester, 'primary'), 380);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'),
          _bottom(tester, 'remove') + SkyCardTemplate.layerRowGap);
      // 更多汉字最右下、不在开关序列内：最后一行在
      // 超宽行下方最右，卡底即更多底边。
      expect(_dy(tester, 'more'),
          _bottom(tester, 'primary') + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_bottom(tester, 'more'),
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(tester.takeException(), isNull);
    });

    testWidgets('expanded: child full width, bottom zone sinks below it',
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
      // 中区与展开内容整宽，展开内容在中区下方；
      // 下区沉到展开内容下方同一行：主开关紧挨
      // 更多、主操作在其左，更多汉字最右下。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'),
          tester.getBottomLeft(_screen).dy + SkyCardTemplate.layerRowGap);
      expect(_dy(tester, 'main-switch'),
          _bottom(tester, 'child') + SkyCardTemplate.actionBarTopGap);
      expect(_centerY(tester, 'primary'), _centerY(tester, 'main-switch'));
      expect(_centerY(tester, 'more'), _centerY(tester, 'main-switch'));
      expect(_gapBetween(tester, 'main-switch', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_bottom(tester, 'more'),
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(find.text('收起'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'edit is text-only in the bottom row, drag icon after '
        'main switch with favorite close by', (WidgetTester tester) async {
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
          // 编辑无论主操作还是附加：下区只保留文字「编辑」。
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
      // 中区整宽不被开关挤窄。下区同一行按序列
      // 主开关→收藏→拖拽→编辑（主操作）→测速
      // （附加）→移除从右往左，主开关紧挨更多，
      // 更多汉字最右下；编辑不藏更多。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      const List<String> sequence = <String>[
        'main-switch',
        'fav',
        'drag',
        'edit',
        'speed',
        'remove',
      ];
      for (int i = 0; i < sequence.length; i++) {
        expect(_centerY(tester, sequence[i]), _centerY(tester, 'more'),
            reason: sequence[i]);
        expect(_dy(tester, sequence[i]),
            greaterThan(tester.getBottomLeft(_screen).dy),
            reason: sequence[i]);
        if (i + 1 < sequence.length) {
          expect(
              _dx(tester, sequence[i + 1]), lessThan(_dx(tester, sequence[i])),
              reason: sequence[i + 1]);
          expect(_gapBetween(tester, sequence[i + 1], sequence[i]),
              closeTo(SkyCardTemplate.controlSpacing, 0.5),
              reason: sequence[i + 1]);
        }
      }
      await tester.tap(find.byKey(const ValueKey<String>('edit')));
      await tester.pump();
      expect(editTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('edit text-only and drag icon share bottom row with more',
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
      // 下区同一行从右往左：更多汉字最右下，主开关
      // 紧挨更多，收藏/拖拽/编辑依次往左；拖拽图标
      // 保留、编辑纯文字。
      expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(find.text('编辑'), findsOneWidget);
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'drag'), _centerY(tester, 'edit'));
      expect(_centerY(tester, 'more'), _centerY(tester, 'edit'));
      expect(_dx(tester, 'edit'), lessThan(_dx(tester, 'drag')));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'fav')));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_gapBetween(tester, 'edit', 'drag'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'drag', 'fav'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('SkyCardTemplate scroll screen', () {
    const List<ScrollInfoLine> lines = <ScrollInfoLine>[
      ScrollInfoLine(label: '当前', value: '香港 01'),
      ScrollInfoLine(label: '成员', value: '45节点'),
      ScrollInfoLine(label: '延迟', value: '38 ms'),
    ];

    testWidgets('infoLines priority, folded lines, expanded all, bottom sinks',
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
      // 折叠：下区主操作紧挨更多同一行，在中区下方。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(_gapBetween(tester, 'primary', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      final double moreRight = _right(tester, 'more');
      final double primaryDx = _dx(tester, 'primary');
      final double primaryDy = _dy(tester, 'primary');

      await tester.tap(_capsule);
      await tester.pump();
      // 展开默认全显不滚，展开内容整宽在中区下方；
      // 下区沉到展开内容下方，横向位置集合与顺序
      // 不变（主操作仍紧挨更多、更多仍最右下）。
      expect(find.textContaining('38 ms'), findsOneWidget);
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(
          _dy(tester, 'child'), greaterThan(tester.getBottomLeft(_screen).dy));
      expect(_right(tester, 'more'), moreRight);
      expect(_dx(tester, 'primary'), primaryDx);
      expect(_gapBetween(tester, 'primary', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      expect(_dy(tester, 'primary'), greaterThan(primaryDy));
      expect(_dy(tester, 'primary'),
          _bottom(tester, 'child') + SkyCardTemplate.actionBarTopGap);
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
        'long info line wraps in full in every mode; '
        'expandScroll also wraps, never ellipsis', (WidgetTester tester) async {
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

      // expandScroll 开（展开仍滚设定 2 行）：长行
      // 照样换行全文不省略，但屏高固定为设定 2 行、
      // 不随换行撑高，长行续行滚入前成员不露。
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
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(tester.getRect(longText()).height, greaterThan(30));
      expect(find.textContaining('45节点'), findsNothing);
      expect(tester.getSize(_screen).height, lessThan(expandedHeight));
      expect(tester.takeException(), isNull);

      // 折叠滚动（设定 1 行）：露出的长行同样换行
      // 全文，不单行省略裁掉后半截。
      await _pump(
        tester,
        const SkyCardTemplate(
          title: '出口池',
          infoLines: longLines,
          scrollSettings: ScrollCardSettings(lines: 1),
          expanded: false,
        ),
      );
      text = tester.widget<Text>(longText());
      expect(text.maxLines, isNull);
      expect(text.softWrap, isTrue);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(tester.getRect(longText()).height, greaterThan(30));
      expect(find.textContaining('45节点'), findsNothing);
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

  group('SkyCardTemplate bottom zone and more', () {
    testWidgets('one switch only: no more; two side by side, no more',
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
      // 下区同一行主开关→收藏从右往左：主开关占
      // 最右、收藏在其左，无更多。
      expect(find.byKey(const ValueKey<String>('fav')), findsOneWidget);
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_right(tester, 'main-switch'), closeTo(400, 0.5));
      expect(_centerY(tester, 'fav'), _centerY(tester, 'main-switch'));
      expect(_gapBetween(tester, 'fav', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(find.text('更多'), findsNothing);

      // 一个开关 + 次要操作（moreAction）：同一行
      // 主开关紧挨更多，更多汉字最右下。
      await _pump(
        tester,
        SkyCardTemplate(
          title: '单开关加更多',
          mainSwitch: _box('main-switch', 44, 20),
          moreAction: _box('more', 40, 20),
        ),
      );
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'main-switch'), _centerY(tester, 'more'));
    });

    testWidgets(
        'narrow card: switches wrap to the row above, none '
        'hidden into more, all tappable on card', (WidgetTester tester) async {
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
      // 220 宽下区从右往左满排：最后一行主开关占
      // 最右、收藏/拖拽依次往左；填不下的状态/
      // 主操作/移出到上方行继续右往左（状态最右）；
      // 不自备「更多」，收藏在卡上直接可点。
      expect(find.byKey(const ValueKey<String>('sky-card-more-button')),
          findsNothing);
      expect(find.text('更多'), findsNothing);
      expect(_right(tester, 'main-switch'), closeTo(220, 0.5));
      expect(_dx(tester, 'drag'), lessThan(_dx(tester, 'fav')));
      expect(_dx(tester, 'fav'), lessThan(_dx(tester, 'main-switch')));
      expect(_gapBetween(tester, 'fav', 'main-switch'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'drag'), _centerY(tester, 'main-switch'));
      expect(_dy(tester, 'status'), lessThan(_dy(tester, 'main-switch')));
      expect(_bottom(tester, 'status') + SkyCardTemplate.layerRowGap,
          _dy(tester, 'main-switch'));
      expect(_right(tester, 'status'), closeTo(220, 0.5));
      expect(_dx(tester, 'remove'), lessThan(_dx(tester, 'primary')));
      expect(_dx(tester, 'primary'), lessThan(_dx(tester, 'status')));
      expect(_centerY(tester, 'remove'), _centerY(tester, 'status'));
      expect(_bottom(tester, 'main-switch'),
          tester.getSize(find.byType(SkyCardTemplate)).height);
      await tester.tap(find.byKey(const ValueKey<String>('fav')));
      await tester.pump();
      expect(favTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'original more menu works wide and narrow; narrow '
        'wraps above instead of hiding into a sheet',
        (WidgetTester tester) async {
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
      // 宽卡下区同一行：收藏紧挨更多、主操作在其左，
      // 更多汉字最右下。
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'fav', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'fav'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'primary'), _centerY(tester, 'more'));
      await tester.tap(find.byKey(const ValueKey<String>('more')));
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsOneWidget);
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      expect(selected, 'rename');

      await _pump(tester, card(90), width: 220);
      // 窄卡：收藏仍在最后一行紧挨更多，主操作填
      // 不下到上方行右对齐；点更多直达原菜单，
      // 不开收纳单。
      expect(find.byKey(const ValueKey<String>('fav')), findsOneWidget);
      expect(_centerY(tester, 'fav'), _centerY(tester, 'more'));
      expect(_gapBetween(tester, 'fav', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_dy(tester, 'primary'), lessThan(_dy(tester, 'fav')));
      expect(_right(tester, 'primary'), closeTo(220, 0.5));
      expect(_bottom(tester, 'primary') + SkyCardTemplate.layerRowGap,
          _dy(tester, 'more'));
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
        'wide primary takes row above the more row; '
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
      // 超宽主操作独占上方行、缩放至卡内宽右对齐，
      // 更多在最后一行最右下、行距定版 10。
      expect(find.byKey(const ValueKey<String>('primary')), findsOneWidget);
      expect(
          tester.getRect(find.byKey(const ValueKey<String>('primary'))).width,
          closeTo(220, 0.5));
      expect(_dx(tester, 'primary'), closeTo(0, 0.5));
      expect(_right(tester, 'primary'), closeTo(220, 0.5));
      expect(_dy(tester, 'more'),
          _bottom(tester, 'primary') + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'more'), closeTo(220, 0.5));
      expect(_bottom(tester, 'more'),
          tester.getSize(find.byType(SkyCardTemplate)).height);

      await _pump(
        tester,
        SkyCardTemplate(
          title: '宽开关',
          mainSwitch: _box('main-switch', 300, 20),
        ),
        width: 220,
      );
      expect(find.byKey(const ValueKey<String>('main-switch')), findsOneWidget);
      expect(
          tester
              .getRect(find.byKey(const ValueKey<String>('main-switch')))
              .width,
          closeTo(220, 0.5));
      expect(_right(tester, 'main-switch'), closeTo(220, 0.5));
      expect(_bottom(tester, 'main-switch'),
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(find.text('更多'), findsNothing);
    });

    testWidgets('controlOrder: first entry rightmost beside more',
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
      // 未列出的 mainSwitch 按默认序跟在后面。下区
      // 同一行从右往左：controlOrder[0] favorite
      // 最靠右紧挨更多，primary/mainSwitch 依次
      // 往左，更多汉字最右下。
      expect(_right(tester, 'more'), closeTo(400, 0.5));
      expect(_gapBetween(tester, 'fav', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'primary', 'fav'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_gapBetween(tester, 'main-switch', 'primary'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'fav'), _centerY(tester, 'more'));
      expect(_centerY(tester, 'main-switch'), _centerY(tester, 'more'));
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
      // 只留更多：下区最后一行最右下，在中区下方。
      final Finder moreButton =
          find.byKey(const ValueKey<String>('sky-card-more-button'));
      expect(moreButton, findsOneWidget);
      expect(tester.getTopRight(moreButton).dx, closeTo(400, 0.5));
      expect(tester.getTopLeft(moreButton).dy,
          greaterThan(tester.getBottomLeft(_screen).dy));
      expect(tester.getBottomLeft(moreButton).dy,
          tester.getSize(find.byType(SkyCardTemplate)).height);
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
      // 历史左下与主操作同一行，主操作贴右缘。
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_centerY(tester, 'primary'), tester.getCenter(history).dy);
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
    testWidgets('no actions: no bottom-zone key, title fills the width',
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

    testWidgets('one action only: title full width, action bottom row',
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
      // 主操作在下区、不挤窄上区标题：标题整宽，
      // 主操作在标题下方一行贴右缘，卡高随之长。
      expect(_w(tester, 'title-row'), 400);
      expect(_dy(tester, 'title-row'), 0);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'), 30 + SkyCardTemplate.actionBarTopGap);
      expect(_bottom(tester, 'primary'),
          tester.getSize(find.byType(SkyCardTemplate)).height);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 60);
    });

    testWidgets('gap parameter deprecated: anchor position ignores it',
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
      // 调色板恒贴右上、与标题同第一行。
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
      // 中区整宽；收藏在下区紧挨更多同一行，更多
      // 汉字最右下，不用 ⋯ 图标。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 360);
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_gapBetween(tester, 'star', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'star'), _centerY(tester, 'more'));
      expect(
          _dy(tester, 'star'), greaterThan(tester.getBottomLeft(_screen).dy));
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
      // 窄卡下区仍同一行：收藏紧挨更多、更多最右下，
      // 中区整宽。
      expect(tester.getSize(_screen).width, 220);
      expect(_right(tester, 'more'), closeTo(220, 0.5));
      expect(_gapBetween(tester, 'star', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(_centerY(tester, 'star'), _centerY(tester, 'more'));
      expect(tester.takeException(), isNull);

      await _pump(tester, nodeCard(), width: 180);
      nameSize = tester.getSize(find.text(longName));
      expect(nameSize.width, greaterThanOrEqualTo(60));
      expect(tester.getTopRight(_capsule).dx, closeTo(180, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'expand capsule same size with narrow and wide leading '
        '(browse vs pool-edit node card)', (WidgetTester tester) async {
      // 同一节点卡浏览态 leading 只有国旗 32，编辑态
      // 旧勾选列让 leading 变宽；锚点封顶随之变小，
      // 但展开胶囊/调色板尺寸必须一致（同一套模板、
      // 跨页大小一致），不能被等分 Flexible 挤小。
      Widget nodeCard(double leadingWidth) => SkyCardTemplate(
            title: '日本专线01|BGP|流媒体',
            leading: _box('flag', leadingWidth, 32),
            summary: const <Widget>[Text('延迟 246 ms')],
            palette: _box('palette', 28, 28),
            expanded: false,
            onExpansionChanged: (_) {},
          );

      await _pump(tester, nodeCard(32), width: 330);
      final Size browseCapsule = tester.getRect(_capsule).size;
      final Size browsePalette =
          tester.getRect(find.byKey(const ValueKey<String>('palette'))).size;
      expect(browseCapsule.height,
          closeTo(SkyCardTemplate.expandCapsuleHeight, 0.5));

      await _pump(tester, nodeCard(84), width: 330);
      expect(tester.getRect(_capsule).size, browseCapsule);
      expect(tester.getRect(find.byKey(const ValueKey<String>('palette'))).size,
          browsePalette);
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
      // 下区同一行：连接紧挨更多、更多汉字最右下，
      // 两者同行居中，连接在中区下方。
      expect(_right(tester, 'more'), closeTo(360, 0.5));
      expect(_gapBetween(tester, 'connect', 'more'),
          closeTo(SkyCardTemplate.controlSpacing, 0.5));
      expect(button.right, closeTo(360 - 40 - 8, 0.5));
      expect(_centerY(tester, 'connect'), _centerY(tester, 'more'));
      expect(button.top, greaterThan(tester.getBottomLeft(_screen).dy));
      expect(label.top, greaterThan(button.top));
      expect(label.bottom, lessThan(button.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('expanded child full width, bottom sinks, fold toggles',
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
      // 展开内容整宽在中区下方，下区沉到展开内容
      // 下方：主操作贴右缘、行距定版 10。
      expect(tester.getTopLeft(_screen).dx, 0);
      expect(tester.getSize(_screen).width, 400);
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(_dy(tester, 'child'),
          tester.getBottomLeft(_screen).dy + SkyCardTemplate.layerRowGap);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
      expect(_dy(tester, 'primary'),
          _bottom(tester, 'child') + SkyCardTemplate.actionBarTopGap);
      expect(find.text('收起'), findsOneWidget);
      final double primaryDy = _dy(tester, 'primary');
      final double primaryDx = _dx(tester, 'primary');

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(find.text('展开'), findsOneWidget);
      // 折叠：下区回到中区下方，横向位置集合不变。
      expect(_dy(tester, 'primary'), lessThan(primaryDy));
      expect(_dy(tester, 'primary'),
          tester.getBottomLeft(_screen).dy + SkyCardTemplate.actionBarTopGap);
      expect(_dx(tester, 'primary'), primaryDx);
      expect(_right(tester, 'primary'), closeTo(400, 0.5));

      await tester.tap(_capsule);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsOneWidget);
      expect(_dy(tester, 'primary'), primaryDy);
      expect(_dx(tester, 'primary'), primaryDx);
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
  group('card text sizes from style', () {
    testWidgets('标题/属性字号 reach template title and attribute row',
        (WidgetTester tester) async {
      final ResolvedCardStyle style = CardStyleConfig.factory
          .withPatch(
            const CardStylePatch(
              custom: CardCustomStyle(titleFontSize: 24, subtitleFontSize: 18),
            ),
          )
          .resolve();
      await _pump(
        tester,
        SkyCard(
          style: style,
          collapsedSummary: const SizedBox.shrink(),
          child: const SkyCardTemplate(
            title: '流量走向',
            attributeRow: Text('共用', style: TextStyle(fontSize: 11)),
            summary: <Widget>[Text('已连接')],
          ),
        ),
      );
      final Text title = tester.widget<Text>(find.text('流量走向'));
      expect(title.style!.fontSize, 24, reason: '模板标题读样式标题字号，不再固定 15');
      // 属性行整行按 18/12.5 缩放：11 号字渲染宽明显大于原宽。
      expect(tester.getSize(find.text('共用')).width, greaterThan(11 * 2 * 1.3),
          reason: '属性字号等比缩放属性行');
      expect(tester.takeException(), isNull);
    });
  });
  group('railGap deprecated', () {
    test('resolved railGap is constant, picker has no slider field', () {
      // 三区布局下 railGap 不再可调：各层传入值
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
