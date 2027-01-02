import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_system.dart';

SkyControlSpec ctl(SkyCardRole role, String label) =>
    SkyControlSpec(role: role, widget: Text(label));

SkySummarySpec field(String id, [CardInfoField? f]) =>
    SkySummarySpec(id: id, field: f, widget: Text(id));

void main() {
  group('SkyCardArrangement', () {
    test('roles sort regardless of declaration order', () {
      final SkyCardArrangement a = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.rule,
          title: 'r',
          switches: <SkyControlSpec>[
            ctl(SkyCardRole.main, 'main'),
            ctl(SkyCardRole.drag, 'drag'),
            ctl(SkyCardRole.favorite, 'fav'),
          ],
          actions: <SkyControlSpec>[
            ctl(SkyCardRole.primary, 'edit'),
            ctl(SkyCardRole.remove, 'remove'),
            ctl(SkyCardRole.more, 'more'),
          ],
        ),
      );
      expect(
        a.switchLayer.map((SkyControlSpec c) => c.role),
        <SkyCardRole>[
          SkyCardRole.favorite,
          SkyCardRole.drag,
          SkyCardRole.main,
        ],
      );
      expect(
        a.bottom.map((SkyControlSpec c) => c.role),
        <SkyCardRole>[
          SkyCardRole.more,
          SkyCardRole.remove,
          SkyCardRole.primary,
        ],
      );
      expect(a.degradedNoMain, isFalse);
    });

    test('no main switch degrades favorite/drag/status into bottom', () {
      final SkyCardArrangement a = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.node,
          title: 'n',
          switches: <SkyControlSpec>[
            ctl(SkyCardRole.favorite, 'fav'),
            ctl(SkyCardRole.status, 'status'),
          ],
          actions: <SkyControlSpec>[
            ctl(SkyCardRole.more, 'more'),
            ctl(SkyCardRole.remove, 'remove'),
          ],
        ),
      );
      expect(a.switchLayer, isEmpty);
      expect(a.degradedNoMain, isTrue);
      expect(
        a.bottom.map((SkyControlSpec c) => c.role),
        <SkyCardRole>[
          SkyCardRole.more,
          SkyCardRole.remove,
          SkyCardRole.favorite,
          SkyCardRole.status,
        ],
      );
    });

    test('summary dedupes, caps at four, overflow goes to expansion', () {
      final SkyCardArrangement a = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.node,
          title: 'n',
          summary: <SkySummarySpec>[
            field('protocol', CardInfoField.protocol),
            field('protocol', CardInfoField.protocol),
            field('latency', CardInfoField.latency),
            field('source'),
            field('region', CardInfoField.region),
            field('extra'),
            field('traffic', CardInfoField.traffic),
          ],
        ),
      );
      expect(a.summary.map((SkySummarySpec f) => f.id),
          <String>['protocol', 'latency', 'source', 'region']);
      expect(a.summaryOverflow.map((SkySummarySpec f) => f.id),
          <String>['extra', 'traffic']);
    });

    test('more trimmed only when one real action remains', () {
      final SkyCardArrangement one = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.rule,
          title: 'r',
          actions: <SkyControlSpec>[
            ctl(SkyCardRole.primary, 'edit'),
            ctl(SkyCardRole.more, 'more'),
          ],
        ),
      );
      expect(one.trimmedMore, isTrue);
      expect(one.bottom.single.role, SkyCardRole.primary);

      final SkyCardArrangement onlyMore = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.rule,
          title: 'r',
          actions: <SkyControlSpec>[ctl(SkyCardRole.more, 'more')],
        ),
      );
      expect(onlyMore.trimmedMore, isFalse);
      expect(onlyMore.bottom.single.role, SkyCardRole.more);

      // 收藏降级 + 更多：收藏不算真实操作，更多保留。
      final SkyCardArrangement favMore = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.node,
          title: 'n',
          switches: <SkyControlSpec>[ctl(SkyCardRole.favorite, 'fav')],
          actions: <SkyControlSpec>[ctl(SkyCardRole.more, 'more')],
        ),
      );
      expect(favMore.trimmedMore, isFalse);
      expect(favMore.bottom.length, 2);

      // 移出 + 更多：更多仍是入口，不裁。
      final SkyCardArrangement removeMore = SkyCardArrangement.resolve(
        SkyCardSpec(
          kind: CardKind.node,
          title: 'n',
          actions: <SkyControlSpec>[
            ctl(SkyCardRole.remove, 'remove'),
            ctl(SkyCardRole.more, 'more'),
          ],
        ),
      );
      expect(removeMore.trimmedMore, isFalse);
      expect(removeMore.bottom.length, 2);
    });
  });

  testWidgets('spec view renders declared card through template',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: SkyCardSpecView(
            spec: SkyCardSpec(
              kind: CardKind.node,
              title: '日本高速03',
              summary: <SkySummarySpec>[
                SkySummarySpec(id: 'protocol', widget: Text('VLESS')),
              ],
              switches: <SkyControlSpec>[
                SkyControlSpec(
                    role: SkyCardRole.favorite, widget: Icon(Icons.star)),
              ],
              actions: <SkyControlSpec>[
                SkyControlSpec(role: SkyCardRole.more, widget: Text('更多钮')),
                SkyControlSpec(role: SkyCardRole.remove, widget: Text('移出钮')),
              ],
              expanded: false,
            ),
          ),
        ),
      ),
    );
    expect(find.text('日本高速03'), findsOneWidget);
    expect(find.text('VLESS'), findsOneWidget);
    expect(find.byIcon(Icons.star), findsOneWidget);
    // 更多最右：其右边缘在移出右边。
    expect(tester.getTopRight(find.text('更多钮')).dx,
        greaterThan(tester.getTopRight(find.text('移出钮')).dx));
  });
}
