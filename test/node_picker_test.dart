// Shared node picker: NodePickerList delegates to the one
// unified NodeTemplate (single mode) — banner header, template
// search / favorite pinning / latency / designated label.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/node_template.dart';

ExitNode _node(String id, String name, String region, int latencyMs) =>
    ExitNode(
      id: id,
      name: name,
      regionCode: region,
      regionName: region == 'JP' ? '日本' : '中国香港',
      city: '',
      protocol: 'Shadowsocks',
      latencyMs: latencyMs,
      jitterMs: 0,
      lossPercent: 0,
      score: 80,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '手动添加',
      latencyLabel: latencyMs <= 0 ? '未测速' : '$latencyMs ms',
    );

void main() {
  testWidgets('search, favorite pinning, latency and selection highlight',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    controller.toggleFavoriteNode('hk1');
    String? picked;
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          // Template node cards are taller (rail column);
          // give the list room so all three rows build.
          body: NodePickerList(
            maxHeight: 900,
            nodes: <ExitNode>[
              _node('jp1', 'JP 01', 'JP', 40),
              _node('hk1', 'HK 01', 'JP', 120),
              _node('jp2', 'JP 02', 'JP', 0),
            ],
            selectedId: 'jp1',
            controller: controller,
            poolId: 'pool-proxy',
            poolName: 'Proxy',
            onSelected: (String id) => picked = id,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Delegated to the unified template in single mode; the
    // banner header names the designated node and its row
    // carries the same label. Locate is the template's ◎
    // capsule, not a second banner button.
    expect(find.byType(NodeTemplate), findsOneWidget);
    expect(
      tester.widget<NodeTemplate>(find.byType(NodeTemplate)).mode,
      NodeTemplateMode.single,
    );
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('当前指定'), findsOneWidget); // banner title
    expect(find.text('当前选中'), findsOneWidget); // designated row label
    expect(find.text('定位已选'), findsNothing);
    expect(find.text('JP 01'), findsNWidgets(2)); // banner + row
    // Favorite pins to the top of its group, above the faster
    // node; latency capsules show.
    expect(
      tester.getTopLeft(find.text('HK 01')).dy,
      lessThan(tester.getTopLeft(find.text('JP 01').last).dy),
    );
    // 收藏只由星标表示，不再叠收藏芯片重复状态。
    expect(find.text('全局收藏'), findsNothing);
    expect(find.byKey(const ValueKey<String>('node-favorite-hk1')),
        findsOneWidget);
    expect(find.byIcon(Icons.star), findsOneWidget);
    // 折叠露 2 行滚动屏：协议 + 延迟（富文本行）。
    expect(
        find.textContaining('延迟  40 ms', findRichText: true), findsOneWidget);
    expect(
        find.textContaining('延迟  120 ms', findRichText: true), findsOneWidget);
    expect(find.textContaining('延迟  未测速', findRichText: true), findsOneWidget);

    // Selected row carries the violet highlight.
    final Finder selectedRow = find.ancestor(
      of: find.text('JP 01').last,
      matching: find.byType(NodePickerRow),
    );
    expect(tester.widget<NodePickerRow>(selectedRow).selected, isTrue);

    // Template search filters by name / region / protocol / source.
    await tester.enterText(
      find.byKey(const ValueKey<String>('node-template-search')),
      'JP 02',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('JP 02'), findsWidgets);
    expect(find.text('HK 01'), findsNothing);

    await tester.tap(find.text('JP 02').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(picked, 'jp2');
  });

  test('filterSortPickerNodes: favorites first, then latency', () {
    final List<ExitNode> sorted = filterSortPickerNodes(
      <ExitNode>[
        _node('a', 'A', 'JP', 30),
        _node('b', 'B', 'JP', 10),
        _node('c', 'C', 'JP', 0),
      ],
      query: '',
      sortMode: '延迟',
      favoriteScopeOf: (ExitNode n) =>
          n.id == 'c' ? FavoriteScope.poolOnly : FavoriteScope.none,
    );
    expect(sorted.map((ExitNode n) => n.id), <String>['c', 'b', 'a']);
  });
}
