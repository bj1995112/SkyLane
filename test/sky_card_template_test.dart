// SkyCardTemplate （定版 2027-01-01): left info, right rail in
// one fixed order （调色板+展开 → 开关星标 → 把手 → 主操作 →
// 移出与 ⋯), absent slots take no space, expanded content is
// full-width below, summary capped at four fields. Also the
// railGap （左右间距 8–32, default 14) style chain and its
// picker slider / live preview / reset.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_style_picker.dart';
import 'package:skylane/ui/widgets/card_system.dart';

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

void main() {
  group('SkyCardTemplate rail order', () {
    testWidgets('palette+expand, status, handle, primary, remove+more',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(
          title: '香港池',
          summary: <Widget>[const Text('自动'), const Text('42 ms')],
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
      // Fixed vertical order down the rail.
      expect(_dy(tester, 'palette'), lessThan(_dy(tester, 'status')));
      expect(_dy(tester, 'status'), lessThan(_dy(tester, 'handle')));
      expect(_dy(tester, 'handle'), lessThan(_dy(tester, 'primary')));
      expect(_dy(tester, 'primary'), lessThan(_dy(tester, 'remove')));
      // 移出与 ⋯ share the last row, remove left of more.
      expect(_dy(tester, 'remove'), _dy(tester, 'more'));
      expect(_dx(tester, 'remove'), lessThan(_dx(tester, 'more')));
      // Rail is right-aligned; info sits left of it.
      for (final String key in <String>[
        'status',
        'handle',
        'primary',
        'more',
      ]) {
        expect(_right(tester, key), closeTo(400, 0.5), reason: key);
      }
      expect(find.text('展开'), findsOneWidget);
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
      expect(_dy(tester, 'summary-row'), greaterThan(_dy(tester, 'title-row')));
      expect(find.text('不应渲染'), findsNothing);
      // Rail order untouched by the extra left-side slots.
      expect(_dy(tester, 'status'), lessThan(_dy(tester, 'primary')));
      expect(_right(tester, 'primary'), closeTo(400, 0.5));
    });
  });

  group('SkyCardTemplate absent slots take no space', () {
    testWidgets('no rail: left info fills the whole width',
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
      expect(find.byKey(const ValueKey<String>('sky-card-expand-capsule')),
          findsNothing);
    });

    testWidgets('one rail slot only: no placeholder rows or gaps',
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
      // Info width = card - gap(14) - rail(72); height is the
      // taller side only (30), absent slots add nothing.
      expect(_w(tester, 'title-row'), 400 - 14 - 72);
      expect(_dy(tester, 'primary'), 0);
      expect(tester.getSize(find.byType(SkyCardTemplate)).height, 30);
    });

    testWidgets('gap clamps to 8..32', (WidgetTester tester) async {
      Future<double> infoWidth(double gap) async {
        await _pump(
          tester,
          SkyCardTemplate(
            title: '间距',
            titleWidget: const SizedBox(
              key: ValueKey<String>('title-row'),
              width: double.infinity,
              height: 20,
              child: ColoredBox(color: Colors.blueGrey),
            ),
            primaryAction: _box('primary', 72, 20),
            gap: gap,
          ),
        );
        return _w(tester, 'title-row');
      }

      expect(await infoWidth(100), 400 - 32 - 72);
      expect(await infoWidth(2), 400 - 8 - 72);
      expect(await infoWidth(double.nan), 400 - 14 - 72);
    });
  });

  group('SkyCardTemplate expanded content', () {
    testWidgets('child is full-width below, rail stays put; fold toggles',
        (WidgetTester tester) async {
      bool expanded = true;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return SkyCardTemplate(
              title: '出口池',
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
      // 整宽： child spans the card, below the rail's bottom.
      expect(_dx(tester, 'child'), 0);
      expect(_w(tester, 'child'), 400);
      expect(
          _dy(tester, 'child'),
          greaterThan(tester
              .getBottomLeft(find.byKey(const ValueKey<String>('primary')))
              .dy));
      expect(find.text('收起'), findsOneWidget);

      await tester
          .tap(find.byKey(const ValueKey<String>('sky-card-expand-capsule')));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsNothing);
      expect(find.text('展开'), findsOneWidget);
      // 功能区不动： palette did not move when folding.
      expect(_dy(tester, 'palette'), paletteDy);

      await tester
          .tap(find.byKey(const ValueKey<String>('sky-card-expand-capsule')));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('child')), findsOneWidget);
      expect(find.text('收起'), findsOneWidget);
    });

    testWidgets('no expanded slot: child shows, no capsule',
        (WidgetTester tester) async {
      await _pump(
        tester,
        SkyCardTemplate(title: '常开', child: _box('child', 10, 30)),
      );
      expect(_w(tester, 'child'), 400);
      expect(find.byKey(const ValueKey<String>('sky-card-expand-capsule')),
          findsNothing);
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
