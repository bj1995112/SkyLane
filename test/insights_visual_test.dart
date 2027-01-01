import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/ui/pages/insights_page.dart';

OutboundHits hit(String outbound, String rule, int conns, int bytes) =>
    OutboundHits(
      outbound: outbound,
      outboundType: outbound == 'direct' ? 'direct' : 'selector',
      rule: rule,
      connections: conns,
      uplinkBytes: bytes ~/ 4,
      downlinkBytes: bytes - bytes ~/ 4,
    );

void main() {
  group('exitSlicesFromHits', () {
    test('aggregates by outbound, busiest first, merges tail', () {
      final List<ExitSliceData> slices = exitSlicesFromHits(<OutboundHits>[
        hit('池A', 'r1', 2, 1000),
        hit('池A', 'r2', 1, 500),
        hit('direct', '', 3, 300),
        hit('', '', 1, 100),
        hit('池B', '', 1, 200),
        hit('池C', '', 1, 150),
        hit('池D', '', 1, 120),
        hit('池E', '', 1, 110),
      ]);
      expect(slices.first.label, '池A');
      expect(slices.first.bytes, 1500);
      expect(slices.length, 6);
      expect(slices.last.label, startsWith('其他'));
    });

    test('empty hits give empty slices', () {
      expect(exitSlicesFromHits(const <OutboundHits>[]), isEmpty);
    });
  });

  group('ruleRankingFromHits', () {
    test('aggregates by rule, unlabelled grouped not dropped', () {
      final List<RuleHitData> rules = ruleRankingFromHits(<OutboundHits>[
        hit('池A', 'geosite-cn', 2, 1000),
        hit('direct', 'geosite-cn', 1, 500),
        hit('池A', '', 4, 200),
        hit('池B', 'ads', 1, 50),
      ]);
      expect(rules.first.rule, 'geosite-cn');
      expect(rules.first.bytes, 1500);
      expect(rules.map((RuleHitData r) => r.rule), contains('未标注规则'));
    });
  });

  group('splitDestination', () {
    test('ipv4, ipv6, no port', () {
      expect(splitDestination('1.2.3.4:443'), ('1.2.3.4', '443'));
      expect(splitDestination('[2409::1]:80'), ('2409::1', '80'));
      expect(splitDestination('example.com'), ('example.com', ''));
      expect(splitDestination(''), ('', ''));
    });
  });

  testWidgets('destination tap lists connections, tap opens detail',
      (tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    final String poolName = engine.profile.pools.first.name;
    engine.debugIngestKernelEvent(
      KernelConnectionsEvent(<KernelConnectionEvent>[
        KernelConnectionEvent(
          type: 0,
          id: 'c1',
          uplinkDelta: 100,
          downlinkDelta: 900,
          outbound: poolName,
          outboundType: 'selector',
          rule: 'geosite-cn',
          domain: 'video.example.com',
          destination: '1.2.3.4:443',
          network: 'tcp',
        ),
      ]),
    );
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: InsightsPage(engine: engine)),
    ));
    await tester.pump();
    // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
    if (find.byKey(const ValueKey<String>('insights-now-summary'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
      await tester.pump();
    }
    await tester.tap(find.text('video.example.com').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('本次 1 条'), findsOneWidget);
    expect(find.text('加入规则'), findsOneWidget);
    await tester.tap(find.text('video.example.com').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('连接详情'), findsOneWidget);
    await tester.tap(find.text('高级信息').last);
    await tester.pumpAndSettle();
    expect(find.text('1.2.3.4'), findsOneWidget);
    expect(find.text('443'), findsOneWidget);
    expect(find.textContaining('TCP'), findsWidgets);
    // No source fields on the event: labelled 未识别， never guessed.
    expect(find.textContaining('未识别来源（入口与进程信息均未上报）'), findsOneWidget);
  });

  // Detail-sheet bottom actions: 加入规则 / 复制域名 / 链路追踪
  // must read in full — no ellipsis — at phone width, and wrap
  // (not truncate) on a narrow screen with large text. The old
  // theme padding + maxLines:1/ellipsis cut all three labels.
  for (final (String name, Size size, double scaler)
      in <(String, Size, double)>[
    ('360dp normal text', const Size(360, 900), 1.0),
    ('320dp large text', const Size(320, 1000), 1.15),
  ]) {
    testWidgets('detail action labels fully visible: $name', (tester) async {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final String poolName = engine.profile.pools.first.name;
      engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[
          KernelConnectionEvent(
            type: 0,
            id: 'c1',
            uplinkDelta: 100,
            downlinkDelta: 900,
            outbound: poolName,
            outboundType: 'selector',
            rule: 'geosite-cn',
            domain: 'video.example.com',
            destination: '1.2.3.4:443',
            network: 'tcp',
          ),
        ]),
      );
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scaler)),
          child: child!,
        ),
        home: Scaffold(body: InsightsPage(engine: engine)),
      ));
      await tester.pump();
      // 现在卡默认折叠：展开看完整内容（外部跳转已展开时不误折）。
      if (find.byKey(const ValueKey<String>('insights-now-summary'))
          .evaluate()
          .isNotEmpty) {
        await tester.tap(find.byKey(const ValueKey<String>('insights-now-fold')));
        await tester.pump();
      }
      await tester.tap(find.text('video.example.com').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('加入规则'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final List<Size> buttonSizes = <Size>[];
      for (final String label in <String>['加入规则', '复制域名', '链路追踪']) {
        final Finder text = find.text(label);
        expect(text, findsOneWidget, reason: label);
        final Text widget = tester.widget<Text>(text);
        expect(widget.overflow, isNot(TextOverflow.ellipsis), reason: label);
        expect(widget.softWrap, isTrue, reason: label);
        // Rendered paragraph really shows every character:
        // it did not exceed its line cap.
        final RenderParagraph paragraph =
            tester.renderObject<RenderParagraph>(text);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        final Finder button = find.ancestor(
          of: text,
          matching: find.byWidgetPredicate(
              (Widget w) => w is FilledButton || w is OutlinedButton),
        );
        buttonSizes.add(tester.getSize(button));
        // Label paint box stays inside its button: nothing is
        // clipped or obscured by the neighbouring actions.
        final Rect buttonRect = tester.getRect(button);
        final Rect labelRect = tester.getRect(text);
        expect(labelRect.left, greaterThanOrEqualTo(buttonRect.left - 0.5),
            reason: label);
        expect(labelRect.right, lessThanOrEqualTo(buttonRect.right + 0.5),
            reason: label);
        expect(labelRect.top, greaterThanOrEqualTo(buttonRect.top - 0.5),
            reason: label);
        expect(labelRect.bottom, lessThanOrEqualTo(buttonRect.bottom + 0.5),
            reason: label);
      }
      // Equal width and equal height, wrapped or not.
      expect(buttonSizes[1].width, closeTo(buttonSizes[0].width, 0.5));
      expect(buttonSizes[2].width, closeTo(buttonSizes[0].width, 0.5));
      expect(buttonSizes[1].height, closeTo(buttonSizes[0].height, 0.5));
      expect(buttonSizes[2].height, closeTo(buttonSizes[0].height, 0.5));
    });
  }
}
