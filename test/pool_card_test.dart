import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_card.dart';

/// Pumps one pool card header at [width] with page padding AND
/// the dashboard card's inner padding, the way the 首页
/// _routeRow card actually sits on screen (360dp leaves only
/// 292dp inside the card; omitting cardPadding here used to
/// hide the narrow-card truncation entirely).
Future<void> _pumpPoolCard(
  WidgetTester tester, {
  double width = 360,
  double textScale = 1,
  String language = 'zh-Hans',
  String name = '流媒体池',
  String modeLabel = '自动',
  String? extraBadge,
  String regionCode = 'JP',
  String currentLabel = '当前 🇯🇵 日本高速02|BGP|流媒体',
  String metaLine = '45节点 · 健康40',
  String timingLine = '02:18 已测 · 下次 02:33',
  String latencyText = '122 ms',
  Widget? trailing,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SkyL10n(
      language: language,
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.page),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.cardPadding),
                child: PoolCardHeader(
                  name: name,
                  modeLabel: modeLabel,
                  modeColor: AppColors.accentBlue,
                  extraBadge: extraBadge,
                  regionCode: regionCode,
                  currentLabel: currentLabel,
                  metaLine: metaLine,
                  timingLine: timingLine,
                  latencyText: latencyText,
                  latencyColor: Colors.green,
                  expanded: false,
                  onTap: () {},
                  trailing: trailing,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

bool _exceeded(WidgetTester tester, String text) {
  final RenderParagraph paragraph =
      tester.renderObject<RenderParagraph>(find.textContaining(text).first);
  return paragraph.didExceedMaxLines;
}

/// The approved card elements all stay: flag badge, pool name,
/// mode chip, latency, chevron and the probe-timing line.
void _expectCardElements(
  WidgetTester tester, {
  required String name,
  required String modeLabel,
  required String latencyText,
  required String detailLine,
}) {
  expect(find.text(name), findsOneWidget);
  expect(find.text(modeLabel), findsOneWidget);
  // Latency rides the full-width 成员/测速 line as
  // 当前延迟 X (no right-hand column), same as proxy.
  expect(find.textContaining('当前延迟 $latencyText'), findsOneWidget);
  expect(find.byIcon(Icons.expand_more), findsOneWidget);
  expect(find.textContaining(detailLine), findsOneWidget);
  expect(tester.takeException(), isNull);
}

/// The latency is fully inside the card (never clipped at the
/// right edge, never ellipsized) whatever the badges do.
void _expectLatencyIntact(WidgetTester tester, String latencyText) {
  final Rect card = tester.getRect(find.byType(PoolCardHeader));
  final Rect latency = tester.getRect(find.textContaining('当前延迟 $latencyText'));
  expect(latency.right, lessThanOrEqualTo(card.right + 0.5));
  expect(latency.left, greaterThanOrEqualTo(card.left));
  expect(_exceeded(tester, latencyText), isFalse);
}

void main() {
  testWidgets('pool mode note: numeric, honest, one interval wording',
      (WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(builder: (BuildContext c) {
        ctx = c;
        return const SizedBox();
      }),
    ));
    // 450s reads the same everywhere (settings 7 分 30 秒）.
    expect(poolIntervalLabel(ctx, const Duration(seconds: 450)), '7 分 30 秒');
    expect(
      poolModeNote(ctx,
          type: SelectorType.smart,
          interval: const Duration(seconds: 450),
          toleranceMs: 100,
          manualFailoverEnabled: true),
      contains('智能：每 7 分 30 秒'),
    );
    expect(
      poolModeNote(ctx,
          type: SelectorType.failover,
          interval: const Duration(seconds: 120),
          toleranceMs: 0,
          manualFailoverEnabled: true),
      contains('容差 0'),
    );
    expect(
      poolModeNote(ctx,
          type: SelectorType.loadBalance,
          interval: const Duration(seconds: 120),
          toleranceMs: 50,
          manualFailoverEnabled: true),
      contains('不分摊连接'),
    );
    expect(poolModeShortLabel(SelectorType.smart), '智能');
    // Simple group model: the badge is the bare pool mode,
    // no 默认· prefix implying a per-rule mode layer.
    expect(poolModeBadgeLabel(ctx, SelectorType.smart), '智能');
  });

  testWidgets('PoolCardHeader: real long node name wraps in full at 360',
      (WidgetTester tester) async {
    await _pumpPoolCard(tester);
    // The badge shows 🇯🇵, so the node name does not repeat it;
    // the scope prefix is spelled out: 本池当前, never a bare
    // 当前 that could read as the default exit.
    const String shown = '本池当前 日本高速02|BGP|流媒体';
    expect(find.text(shown), findsOneWidget);
    expect(find.text('🇯🇵'), findsOneWidget);
    final Text current = tester.widget<Text>(find.text(shown));
    expect(current.maxLines, isNull);
    // Rendered in full across two lines, not ellipsized.
    expect(_exceeded(tester, shown), isFalse);
    expect(
      tester.getSize(find.text(shown)).height,
      greaterThan(AppType.bodySmall * 1.4 * 1.5),
    );
    _expectCardElements(
      tester,
      name: '流媒体池',
      modeLabel: '自动',
      latencyText: '122 ms',
      detailLine: '45节点 · 健康40 · 02:18 已测 · 下次 02:33',
    );
  });

  testWidgets('PoolCardHeader: short name keeps the one-line card height',
      (WidgetTester tester) async {
    await _pumpPoolCard(tester);
    final double longHeight =
        tester.getSize(find.byType(PoolCardHeader)).height;
    await _pumpPoolCard(tester, currentLabel: '当前 🇯🇵 日本01');
    expect(find.text('本池当前 日本01'), findsOneWidget);
    expect(_exceeded(tester, '本池当前 日本01'), isFalse);
    final double shortHeight =
        tester.getSize(find.byType(PoolCardHeader)).height;
    // Wrapping is a cap, not a floor: the short card is exactly
    // one current-node line shorter than the wrapped one.
    expect(longHeight - shortHeight, greaterThan(10));
    _expectCardElements(
      tester,
      name: '流媒体池',
      modeLabel: '自动',
      latencyText: '122 ms',
      detailLine: '45节点 · 健康40 · 02:18 已测 · 下次 02:33',
    );
  });

  testWidgets('PoolCardHeader: flag stripping variants',
      (WidgetTester tester) async {
    // No space between flag and name.
    await _pumpPoolCard(tester, currentLabel: '当前 🇯🇵日本高速02|BGP|流媒体');
    expect(find.text('本池当前 日本高速02|BGP|流媒体'), findsOneWidget);
    expect(find.text('🇯🇵'), findsOneWidget);

    // Chain label: only the first hop's flag is de-duplicated,
    // later hops keep theirs (the badge does not show them).
    await _pumpPoolCard(
      tester,
      currentLabel: '🇯🇵 日本01 → 🇺🇸 美国01',
      modeLabel: '代理链',
    );
    expect(find.text('日本01 → 🇺🇸 美国01'), findsOneWidget);

    // Subdivision flag (England) strips as one emoji.
    await _pumpPoolCard(
      tester,
      regionCode: 'GB',
      currentLabel: '当前 \u{1F3F4}\u{E0067}\u{E0062}\u{E0065}'
          '\u{E006E}\u{E0067}\u{E007F} 伦敦01',
    );
    expect(find.text('本池当前 伦敦01'), findsOneWidget);

    // No flag badge: the emoji is the only region cue, keep
    // it — the 本池当前 scope prefix still applies.
    await _pumpPoolCard(tester, regionCode: '');
    expect(find.text('本池当前 🇯🇵 日本高速02|BGP|流媒体'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PoolCardHeader: 320 narrow screen at 1.3x and 2x text',
      (WidgetTester tester) async {
    for (final double scale in <double>[1.3, 2]) {
      await _pumpPoolCard(tester, width: 320, textScale: scale);
      const String shown = '本池当前 日本高速02|BGP|流媒体';
      expect(find.text(shown), findsOneWidget, reason: 'scale $scale');
      expect(
        tester.widget<Text>(find.text(shown)).maxLines,
        isNull,
        reason: 'scale $scale',
      );
      // No overflow crash and every approved element survives;
      // wraps in full, no ellipsis cap.
      _expectCardElements(
        tester,
        name: '流媒体池',
        modeLabel: '自动',
        latencyText: '122 ms',
        detailLine: '45节点 · 健康40 · 02:18 已测 · 下次 02:33',
      );
    }
  });

  testWidgets('PoolCardHeader: English variant wraps in full at 360',
      (WidgetTester tester) async {
    await _pumpPoolCard(
      tester,
      language: 'en',
      name: 'Streaming pool',
      currentLabel: 'Current 🇯🇵 Japan 02|BGP|Media',
      metaLine: '45 nodes · 40 healthy',
      timingLine: '02:18 tested · next 02:33',
    );
    const String shown = 'Pool: Japan 02|BGP|Media';
    expect(find.text(shown), findsOneWidget);
    expect(find.text('🇯🇵'), findsOneWidget);
    expect(_exceeded(tester, shown), isFalse);
    _expectCardElements(
      tester,
      name: 'Streaming pool',
      modeLabel: 'Auto',
      latencyText: '122 ms',
      detailLine: '45 nodes · 40 healthy · 02:18 tested · next 02:33',
    );

    // English on the narrow screen at 1.3x: still no overflow.
    await _pumpPoolCard(
      tester,
      width: 320,
      textScale: 1.3,
      language: 'en',
      name: 'Streaming pool',
      currentLabel: 'Current 🇯🇵 Japan 02|BGP|Media',
      metaLine: '45 nodes · 40 healthy',
      timingLine: '02:18 tested · next 02:33',
    );
    expect(find.text(shown), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PoolCardHeader: home rule-exclusive card at 360 keeps '
      'latency and next-probe time in full', (WidgetTester tester) async {
    // The exact 首页 _routeRow shape: mode badge + 规则专属池
    // extra badge, 健康 with a space, compact timing wording.
    await _pumpPoolCard(
      tester,
      extraBadge: '规则专属池',
      metaLine: '45节点 · 健康 40',
    );
    const String shown = '本池当前 日本高速02|BGP|流媒体';
    const String detail = '45节点 · 健康 40 · 02:18 已测 · 下次 02:33';
    expect(find.text('规则专属池'), findsOneWidget);
    expect(_exceeded(tester, shown), isFalse);
    // 下次 02:33 must not be ellipsized away behind the badges.
    expect(_exceeded(tester, detail), isFalse);
    _expectLatencyIntact(tester, '122 ms');
    // The badges get their own row above the detail line
    // instead of squeezing it from the left.
    expect(
      tester.getRect(find.textContaining(detail)).top,
      greaterThanOrEqualTo(tester.getRect(find.text('规则专属池')).bottom - 0.5),
    );
    _expectCardElements(
      tester,
      name: '流媒体池',
      modeLabel: '自动',
      latencyText: '122 ms',
      detailLine: detail,
    );
  });

  testWidgets(
      'PoolCardHeader: exclusive card 320/360, large text, '
      'zh + en — latency and timing never truncate',
      (WidgetTester tester) async {
    for (final double width in <double>[320, 360]) {
      for (final double scale in <double>[1, 1.3, 2]) {
        await _pumpPoolCard(
          tester,
          width: width,
          textScale: scale,
          extraBadge: '规则专属池',
          metaLine: '45节点 · 健康 40',
        );
        const String detail = '45节点 · 健康 40 · 02:18 已测 · 下次 02:33';
        expect(find.text('规则专属池'), findsOneWidget, reason: 'zh $width @$scale');
        expect(_exceeded(tester, detail), isFalse,
            reason: 'zh detail $width @$scale');
        _expectLatencyIntact(tester, '122 ms');
        expect(tester.takeException(), isNull, reason: 'zh $width @$scale');

        await _pumpPoolCard(
          tester,
          width: width,
          textScale: scale,
          language: 'en',
          name: 'Streaming pool',
          modeLabel: 'Load Balance',
          extraBadge: 'Rule pool',
          currentLabel: 'Current 🇯🇵 Japan 02|BGP|Media',
          metaLine: '45 nodes · 40 healthy',
          timingLine: '02:18 tested · next 02:33',
        );
        const String enDetail =
            '45 nodes · 40 healthy · 02:18 tested · next 02:33';
        expect(find.text('Rule pool'), findsOneWidget,
            reason: 'en $width @$scale');
        expect(_exceeded(tester, enDetail), isFalse,
            reason: 'en detail $width @$scale');
        _expectLatencyIntact(tester, '122 ms');
        expect(tester.takeException(), isNull, reason: 'en $width @$scale');
      }
    }
  });

  testWidgets('PoolCardHeader: badges fixed under the name at any width',
      (WidgetTester tester) async {
    // Even at 412dp badges stay on their own row under the
    // name — placement never depends on width.
    await _pumpPoolCard(
      tester,
      width: 412,
      extraBadge: '规则专属池',
      metaLine: '45节点 · 健康 40',
    );
    final Rect name = tester.getRect(find.text('流媒体池'));
    final Rect badge = tester.getRect(find.text('规则专属池'));
    expect(badge.top, greaterThanOrEqualTo(name.bottom - 0.5));
    expect(
      _exceeded(tester, '45节点 · 健康 40 · 02:18 已测 · 下次 02:33'),
      isFalse,
    );
    _expectLatencyIntact(tester, '122 ms');
    expect(tester.takeException(), isNull);
  });

  testWidgets('PoolCardFields factory: one field set, pool name kept',
      (WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(builder: (BuildContext c) {
        ctx = c;
        return const SizedBox();
      }),
    ));
    // Home and exit page build the same fields from the same
    // pool: name, mode + scope badges, 本池当前, member ·
    // health · excluded meta, timing, latency.
    final PoolCardFields fields = PoolCardFields.forPool(
      ctx,
      pool: ExitPool(
        id: 'p1',
        name: '流媒体池',
        includeAll: true,
        excludedNodeIds: const <String>['n9'],
      ),
      currentName: '日本01',
      memberCount: 45,
      healthyCount: 40,
      excludedCount: 1,
      timingLine: '02:18 已测 · 下次 02:33',
      regionCode: 'JP',
      latencyText: '122 ms',
      latencyColor: Colors.green,
    );
    expect(fields.name, '流媒体池');
    expect(fields.modeLabel, '自动');
    expect(fields.extraBadge, '共用');
    expect(
        fields.badges.map((CardBadge b) => b.label), <String>['共用 · 0条', '自动']);
    expect(fields.currentLabel, '本池当前 日本01');
    expect(fields.metaLine, '45节点 · 健康 40 · 已排除 1');
    expect(fields.timingLine, '02:18 已测 · 下次 02:33');
    // Folded summary: one fact per field — 成员节点数 /
    // 测速一头；健康/已排除/下次 are expanded detail.
    expect(poolMemberSummaryValue(fields.metaLine), '45节点');
    expect(
        poolMemberDetailSegments(fields.metaLine), <String>['健康 40', '已排除 1']);
    expect(poolTimingSummaryHead(fields.timingLine), '02:18 已测');
    expect(poolTimingDetailSegments(fields.timingLine), <String>['下次 02:33']);
    expect(poolTimingSummaryHead('手动固定 · 故障才换'), '手动固定');
    expect(poolTimingDetailSegments('手动固定 · 故障才换'), <String>['故障才换']);
    expect(poolTimingSummaryHead('按跳顺序拨号 · 不定期测速'), '不定期测速');
    expect(poolTimingSummaryHead('08:00 已测 · 测速中'), '测速中');
    expect(poolTimingDetailSegments('08:00 已测 · 测速中'), <String>['08:00 已测']);
    expect(poolTimingSummaryHead('规则已关闭 · 不测速'), '不测速');
    expect(poolTimingSummaryHead(''), '未测速');

    // An empty stored pool name never leaves a nameless card.
    final PoolCardFields unnamed = PoolCardFields.forPool(
      ctx,
      pool: ExitPool(id: 'p2', name: '  ', includeAll: true),
      currentName: '无',
      memberCount: 0,
      healthyCount: 0,
      timingLine: '',
      regionCode: '',
      latencyText: '无',
      latencyColor: Colors.grey,
    );
    expect(unnamed.name, '出口池');

    // Single pinned node: same slots, 手动 + 单一.
    final PoolCardFields single = PoolCardFields.forSingle(
      ctx,
      nodeName: '日本01',
      policyName: '流媒体',
      policyEnabled: true,
      regionCode: 'JP',
      latencyText: '60 ms',
      latencyColor: Colors.green,
    );
    expect(single.name, '日本01');
    expect(single.modeLabel, '手动');
    expect(single.extraBadge, '单一');
    expect(single.badges.map((CardBadge b) => b.label), <String>['单一', '手动']);
    expect(single.currentLabel, '规则「流媒体」固定');
    expect(single.metaLine, '1节点 · 不建池');
    expect(single.timingLine, '手动固定 · 不定期测速');
  });

  testWidgets(
      'PoolCardFields: 成员 meta stays members-only, basis/detail '
      'ride detailLine into 信息 once', (WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(builder: (BuildContext c) {
        ctx = c;
        return const SizedBox();
      }),
    ));
    // Screenshot regression: the folded 成员 field read
    // 成员 45节点 · 健康 0 · 规则「X」生成 · 连接后首次测速 —
    // five facts packed into one summary field.
    final PoolCardFields fields = PoolCardFields.forPool(
      ctx,
      pool: ExitPool(id: 'p3', name: '专属池', includeAll: true),
      currentName: '无',
      memberCount: 45,
      healthyCount: 0,
      currentBasisLabel: '预计',
      currentDetailParts: const <String>['还没有测速结果'],
      timingLine: '连接后首次测速',
      regionCode: '',
      latencyText: '无',
      latencyColor: Colors.grey,
    );
    expect(fields.metaLine, '45节点 · 健康 0');
    expect(fields.detailLine, '预计 · 延迟最低 · 还没有测速结果');

    // Expanded 信息： member detail + timing remainder +
    // detail, each once. The summary head （连接后首次测速，
    // the whole timing line here) is not repeated either
    // way; 健康 rides 信息， not the 成员 summary field.
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Column(
          children: <Widget>[
            PoolCardAttributeBadges(fields: fields),
            PoolCardAttributeBadges(fields: fields, showTiming: false),
          ],
        ),
      ),
    ));
    expect(find.text('测速 连接后首次测速'), findsOneWidget);
    expect(find.text('健康 0'), findsNWidgets(2));
    expect(find.text('预计 · 延迟最低 · 还没有测速结果'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('PoolCardHeader: empty name still titles the card',
      (WidgetTester tester) async {
    await _pumpPoolCard(tester, name: '');
    expect(find.text('出口池'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PoolCardHeader: trailing edit entry never squeezes the '
      'pool name away', (WidgetTester tester) async {
    // Badges always sit under the name; the trailing edit
    // entry cannot squeeze the name either way.
    await _pumpPoolCard(tester, width: 375, extraBadge: '专属');
    Rect name = tester.getRect(find.text('流媒体池'));
    Rect badge = tester.getRect(find.text('专属'));
    expect(badge.top, greaterThanOrEqualTo(name.bottom - 0.5));
    expect(_exceeded(tester, '流媒体池'), isFalse);

    await _pumpPoolCard(
      tester,
      width: 375,
      extraBadge: '专属',
      trailing: const SizedBox(width: 28, height: 44),
    );
    name = tester.getRect(find.text('流媒体池'));
    badge = tester.getRect(find.text('专属'));
    expect(badge.top, greaterThanOrEqualTo(name.bottom - 0.5));
    // Name still rendered in full, latency intact.
    expect(_exceeded(tester, '流媒体池'), isFalse);
    _expectLatencyIntact(tester, '122 ms');
    expect(tester.takeException(), isNull);
  });

  testWidgets('PoolCardHeader: one minimum height on every surface',
      (WidgetTester tester) async {
    // A card with fields hidden / nothing to report keeps
    // the uniform card height instead of collapsing.
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: PoolCardHeader(
            name: '流媒体池',
            modeLabel: '自动',
            modeColor: AppColors.accentBlue,
            currentLabel: '本池当前 日本01',
            latencyText: '122 ms',
            latencyColor: Colors.green,
            expanded: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.getSize(find.byType(PoolCardHeader)).height,
        greaterThanOrEqualTo(64));
    expect(find.text('流媒体池'), findsOneWidget);
  });
}
