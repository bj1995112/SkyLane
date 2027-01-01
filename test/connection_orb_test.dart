/// Connection-orb styles: five built-in clockwise styles
/// (rainbow particles recommended, improved glass cloud, deep
/// space, earth route, minimal breathing), custom colour /
/// speed / particles, centre label only, three-line node
/// information below the orb with five independent switches,
/// and full wiring into 显示与省电 restore-recommended
/// (diff + apply + undo).
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/pages/settings_page.dart';
import 'package:skylane/ui/widgets/connection_orb.dart';

Future<void> _pumpSettings(
  WidgetTester tester,
  AppController controller,
  EngineController engine,
) async {
  tester.view.physicalSize = const Size(390, 12000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SkyL10n(
      language: 'zh-Hans',
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SettingsPage(engine: engine, controller: controller),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final Finder finder = find.byKey(ValueKey<String>(key));
  expect(finder, findsOneWidget, reason: key);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('connection orb settings persistence', () {
    test('recommended defaults are rainbow particles at 1x', () {
      final AppSettings s = AppSettings();
      expect(s.connectionOrbStyle, ConnectionOrbStyles.rainbowParticles);
      expect(s.connectionOrbColor, 0xFF5B4BDB);
      expect(s.connectionOrbSpeedPercent, 100);
      expect(s.connectionOrbParticles, isTrue);
      expect(s.connectionOrbShowNodeName, isTrue);
      expect(s.connectionOrbShowPoolMode, isTrue);
      expect(s.connectionOrbShowLatency, isTrue);
      expect(s.connectionOrbShowProtocolRegion, isTrue);
      expect(s.connectionOrbShowProbeTime, isTrue);
      expect(connectionOrbDuration(100), const Duration(seconds: 6));
      expect(connectionOrbDuration(200), const Duration(seconds: 3));
      expect(connectionOrbDuration(50), const Duration(seconds: 12));
    });

    test('custom values round-trip; invalid values normalize', () {
      final AppSettings custom = AppSettings(
        connectionOrbStyle: ConnectionOrbStyles.glassCloud,
        connectionOrbColor: 0xFF0D9488,
        connectionOrbSpeedPercent: 150,
        connectionOrbParticles: false,
        connectionOrbShowNodeName: false,
        connectionOrbShowPoolMode: false,
        connectionOrbShowLatency: false,
        connectionOrbShowProtocolRegion: false,
        connectionOrbShowProbeTime: false,
      );
      final AppSettings back = AppSettings.fromJson(custom.toJson());
      expect(back.connectionOrbStyle, ConnectionOrbStyles.glassCloud);
      expect(back.connectionOrbColor, 0xFF0D9488);
      expect(back.connectionOrbSpeedPercent, 150);
      expect(back.connectionOrbParticles, isFalse);
      expect(back.connectionOrbShowNodeName, isFalse);
      expect(back.connectionOrbShowPoolMode, isFalse);
      expect(back.connectionOrbShowLatency, isFalse);
      expect(back.connectionOrbShowProtocolRegion, isFalse);
      expect(back.connectionOrbShowProbeTime, isFalse);

      final AppSettings invalid = AppSettings.fromJson(<String, dynamic>{
        'connectionOrbStyle': 'unknown-style',
        'connectionOrbColor': 0x00112233,
        'connectionOrbSpeedPercent': 999,
        'connectionOrbParticles': false,
      });
      expect(invalid.connectionOrbStyle, ConnectionOrbStyles.rainbowParticles);
      expect(invalid.connectionOrbColor, 0xFF112233);
      expect(invalid.connectionOrbSpeedPercent, 200);
      expect(invalid.connectionOrbParticles, isFalse);

      final AppSettings old = AppSettings.fromJson(<String, dynamic>{});
      expect(old.connectionOrbStyle, ConnectionOrbStyles.rainbowParticles);
      expect(old.connectionOrbParticles, isTrue);
      expect(old.connectionOrbShowNodeName, isTrue);
      expect(old.connectionOrbShowPoolMode, isTrue);
      expect(old.connectionOrbShowLatency, isTrue);
      expect(old.connectionOrbShowProtocolRegion, isTrue);
      expect(old.connectionOrbShowProbeTime, isTrue);
    });
  });

  testWidgets('all five styles render with only the centre state label',
      (tester) async {
    for (final String style in ConnectionOrbStyles.values) {
      await tester.pumpWidget(
        SkyL10n(
          language: 'zh-Hans',
          child: MaterialApp(
            theme: AppTheme.light(),
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: ConnectionOrbPreview(
                  style: style,
                  seedColor: const Color(0xFF5B4BDB),
                  speedPercent: 100,
                  particlesEnabled: true,
                  label: '已连接',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(ValueKey<String>('connection-orb-$style')),
        findsOneWidget,
        reason: style,
      );
      expect(find.text('已连接'), findsOneWidget, reason: style);
      // No power/cloud/signal icon in the centre of any style.
      expect(find.byType(Icon), findsNothing, reason: style);
      expect(tester.takeException(), isNull, reason: style);
    }
  });

  testWidgets('node information is three lines and hides parts independently',
      (tester) async {
    Future<void> pumpInfo({
      bool nodeName = true,
      bool poolMode = true,
      bool latency = true,
      bool protocolRegion = true,
      bool probeTime = true,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Center(
              child: ConnectionOrbNodeInfo(
                showNodeName: nodeName,
                showPoolMode: poolMode,
                showLatency: latency,
                showProtocolRegion: protocolRegion,
                showProbeTime: probeTime,
                nodeName: '香港01 · 专线',
                latencyLabel: '66ms',
                latencyColor: Colors.green,
                poolModeLabel: 'Proxy池 · 自动',
                protocolRegionLabel: 'VLESS · 中国香港',
                probeTimeLabel: '20:56 已测速 · 下次测速 21:11',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pumpInfo();
    expect(find.text('香港01 · 专线'), findsOneWidget);
    expect(find.text('66ms'), findsOneWidget);
    expect(find.text('Proxy池 · 自动 · VLESS · 中国香港'), findsOneWidget);
    expect(find.text('20:56 已测速 · 下次测速 21:11'), findsOneWidget);
    for (int line = 1; line <= 3; line++) {
      expect(
        find.byKey(ValueKey<String>('connection-orb-node-info-line-$line')),
        findsOneWidget,
      );
    }

    await pumpInfo(nodeName: false, protocolRegion: false);
    expect(find.text('香港01 · 专线'), findsNothing);
    expect(find.text('66ms'), findsOneWidget);
    expect(find.text('Proxy池 · 自动'), findsOneWidget);
    expect(find.textContaining('VLESS'), findsNothing);

    await pumpInfo(
      nodeName: false,
      poolMode: false,
      latency: false,
      protocolRegion: false,
      probeTime: false,
    );
    expect(
      find.byKey(const ValueKey<String>('connection-orb-node-info')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('long node information wraps centred instead of truncating',
      (tester) async {
    Future<void> pumpInfo({
      required double textScale,
      required String nodeName,
      required String poolModeLabel,
      required String protocolRegionLabel,
      required String probeTimeLabel,
    }) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(AppSpacing.page),
              child: Center(
                child: ConnectionOrbNodeInfo(
                  showNodeName: true,
                  showPoolMode: true,
                  showLatency: true,
                  showProtocolRegion: true,
                  showProbeTime: true,
                  nodeName: nodeName,
                  latencyLabel: '66ms',
                  latencyColor: Colors.green,
                  poolModeLabel: poolModeLabel,
                  protocolRegionLabel: protocolRegionLabel,
                  probeTimeLabel: probeTimeLabel,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    bool exceeded(String text) {
      final RenderParagraph paragraph =
          tester.renderObject<RenderParagraph>(find.text(text).first);
      return paragraph.didExceedMaxLines;
    }

    void expectTwoLineCap(List<String> lines) {
      for (final String line in lines) {
        final Text text = tester.widget<Text>(find.text(line));
        expect(text.maxLines, 2, reason: line);
        expect(text.textAlign, TextAlign.center, reason: line);
      }
      expect(find.text('66ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    // 320px at 1.3x: the real long name and both joined lines
    // render in full across two centred lines.
    await pumpInfo(
      textScale: 1.3,
      nodeName: '日本高速02|BGP|流媒体专线',
      poolModeLabel: 'Proxy池 · 自动',
      protocolRegionLabel: 'VLESS · 日本东京',
      probeTimeLabel: '20:56 已测速 · 下次测速 21:11',
    );
    const List<String> zhLines = <String>[
      '日本高速02|BGP|流媒体专线',
      'Proxy池 · 自动 · VLESS · 日本东京',
      '20:56 已测速 · 下次测速 21:11',
    ];
    expectTwoLineCap(zhLines);
    for (final String line in zhLines) {
      expect(exceeded(line), isFalse, reason: line);
    }

    // 2x text on the narrow screen: no overflow crash, latency
    // stays beside the name; the two-line cap still applies.
    await pumpInfo(
      textScale: 2,
      nodeName: '日本高速02|BGP|流媒体专线',
      poolModeLabel: 'Proxy池 · 自动',
      protocolRegionLabel: 'VLESS · 日本东京',
      probeTimeLabel: '20:56 已测速 · 下次测速 21:11',
    );
    expectTwoLineCap(zhLines);

    // English wording at 320px renders in full too.
    await pumpInfo(
      textScale: 1,
      nodeName: 'Japan-02 BGP Streaming',
      poolModeLabel: 'Proxy pool · Auto',
      protocolRegionLabel: 'VLESS · Tokyo, Japan',
      probeTimeLabel: '20:56 tested · next test 21:11',
    );
    const List<String> enLines = <String>[
      'Japan-02 BGP Streaming',
      'Proxy pool · Auto · VLESS · Tokyo, Japan',
      '20:56 tested · next test 21:11',
    ];
    expectTwoLineCap(enLines);
    for (final String line in enLines) {
      expect(exceeded(line), isFalse, reason: line);
    }
  });

  testWidgets('settings editor picks style, colour, speed, particles and info',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await _pumpSettings(tester, controller, engine);

    await tester.tap(find.text('显示与省电').first);
    await tester.pump();
    await _tapKey(tester, 'probe-row-连接圆环样式');
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.byKey(const ValueKey<String>('connection-orb-preview')),
      findsOneWidget,
    );
    for (final String label in const <String>[
      '彩虹粒子 · 推荐',
      '玻璃云球',
      '深空粒子',
      '地球航线',
      '极简呼吸',
      '自定义颜色',
      '自定义速度',
      '连接圆环粒子',
      '圆环节点信息',
      '节点名',
      '池名和模式',
      '延迟',
      '协议和地区',
      '测速时间',
      '节点名称',
      '66ms',
      '兜底池 · 自动 · VLESS · 中国香港',
      '20:56 已测速 · 下次测速 21:11',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    await _tapKey(
        tester, 'connection-orb-style-${ConnectionOrbStyles.glassCloud}');
    expect(
        controller.settings.connectionOrbStyle, ConnectionOrbStyles.glassCloud);
    expect(
      find.byKey(const ValueKey<String>(
          'connection-orb-${ConnectionOrbStyles.glassCloud}')),
      findsOneWidget,
    );

    await _tapKey(tester, 'connection-orb-color-#0D9488');
    expect(controller.settings.connectionOrbColor, 0xFF0D9488);

    await _tapKey(tester, 'connection-orb-speed-150');
    expect(controller.settings.connectionOrbSpeedPercent, 150);

    final Finder slider =
        find.byKey(const ValueKey<String>('connection-orb-speed-slider'));
    await tester.ensureVisible(slider);
    await tester.pump();
    await tester.drag(slider, const Offset(36, 0));
    await tester.pump();
    expect(controller.settings.connectionOrbSpeedPercent, greaterThan(150));

    await _tapKey(tester, 'connection-orb-particles');
    expect(controller.settings.connectionOrbParticles, isFalse);

    await _tapKey(tester, 'connection-orb-show-node-name');
    expect(controller.settings.connectionOrbShowNodeName, isFalse);
    expect(find.text('节点名称'), findsNothing);
    await _tapKey(tester, 'connection-orb-show-pool-mode');
    expect(controller.settings.connectionOrbShowPoolMode, isFalse);
    expect(find.text('VLESS · 中国香港'), findsOneWidget);
    await _tapKey(tester, 'connection-orb-show-latency');
    expect(controller.settings.connectionOrbShowLatency, isFalse);
    expect(find.text('66ms'), findsNothing);
    await _tapKey(tester, 'connection-orb-show-protocol-region');
    expect(controller.settings.connectionOrbShowProtocolRegion, isFalse);
    expect(find.textContaining('VLESS'), findsNothing);
    await _tapKey(tester, 'connection-orb-show-probe-time');
    expect(controller.settings.connectionOrbShowProbeTime, isFalse);
    expect(find.textContaining('已测速'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('orb node information follows current exit, mode and latency',
      (tester) async {
    final AppController controller = AppController();
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    ProxyNode node(String id, String name, String region) => ProxyNode(
          id: id,
          name: name,
          protocol: ProxyProtocol.vless,
          server: '$id.example.com',
          port: 443,
          uuid: '00000000-0000-0000-0000-00000000000$id',
          region: region,
        );
    final List<ProxyNode> nodes = <ProxyNode>[
      node('1', '香港01 · 专线', 'HK'),
      node('2', '日本01', 'JP'),
    ];
    // Nodes live in the app data layer (as in the real app):
    // a kernel group report writes latencies back through the
    // app controller, whose notify syncs engine nodes from
    // visibleNodes — engine-only nodes would be wiped there.
    controller.state.manualNodes.addAll(nodes);
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 90, error: null),
        '2': (ms: 60, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.connection]);
    controller.setHomeConnectionCollapsed(false);
    controller.settings.connectProbeEnabled = false;
    engine.setNodes(nodes);
    engine.debugIngestKernelEvent(
      const KernelStateEvent(KernelState.running, null),
    );
    // Probe timing cites the node+URL ledger, not the latency
    // store: seed it through the real entry — a kernel urltest
    // group report for the fallback pool, stamped now.
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      KernelGroup(
        tag: '兜底池',
        type: 'urltest',
        selected: '日本01',
        items: <KernelGroupItem>[
          KernelGroupItem(
            tag: '香港01 · 专线',
            type: 'vless',
            urlTestDelayMs: 90,
            urlTestTimeSec: nowSec,
          ),
          KernelGroupItem(
            tag: '日本01',
            type: 'vless',
            urlTestDelayMs: 60,
            urlTestTimeSec: nowSec,
          ),
        ],
      ),
    ]));

    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SkyL10n(
        language: 'zh-Hans',
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge(<Listenable>[engine, controller]),
              builder: (BuildContext context, Widget? child) {
                final ExitPool? pool = engine.primaryPool;
                final ProxyNode? current =
                    pool == null ? null : engine.currentExitOf(pool).node;
                ExitNode view(ProxyNode n) => exitNodeOf(
                      n,
                      sourceName: '测试订阅',
                      latency: controller.latencyOf(n.id),
                    );
                return DashboardPage(
                  engine: engine,
                  controller: controller,
                  exits: <ExitNode>[for (final ProxyNode n in nodes) view(n)],
                  selectedExit: current == null ? null : view(current),
                  onToggleConnection: () async {},
                  onExitSelected: (_) {},
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    Finder orbInfo(Finder matching) => find.descendant(
          of: find.byKey(const ValueKey<String>('connection-orb-node-info')),
          matching: matching,
        );
    // Auto: predicted fastest node, pool/mode/protocol/region and
    // the real probe ledger line all come from the current exit.
    expect(orbInfo(find.text('日本01')), findsOneWidget);
    expect(orbInfo(find.text('60ms')), findsOneWidget);
    expect(orbInfo(find.textContaining('兜底池 · 自动 · VLESS')), findsOneWidget);
    expect(orbInfo(find.textContaining('已测速 · 下次测速')), findsOneWidget);

    // Manual pin switch: node, latency, mode and probe wording
    // move together without rebuilding the page by hand.
    engine.setPoolSelector(
      'pool-proxy',
      selectorType: SelectorType.manual,
      selectedNodeId: '1',
    );
    await tester.pump(const Duration(milliseconds: 1200));
    expect(orbInfo(find.text('香港01 · 专线')), findsOneWidget);
    expect(orbInfo(find.text('90ms')), findsOneWidget);
    expect(orbInfo(find.textContaining('兜底池 · 手动 · VLESS · 中国香港')),
        findsOneWidget);
    expect(orbInfo(find.textContaining('手动固定')), findsOneWidget);

    // Smart mode + a fresh latency record: the orb follows the
    // new current exit and its new measured latency/probe time.
    engine.setPoolSelector('pool-proxy', selectorType: SelectorType.smart);
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 20, error: null),
        '2': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    engine.setNodes(nodes);
    // Connected: the kernel group report is the truth for the
    // current exit, so the smart switch lands via a fresh
    // report selecting the now-fastest node.
    final int nowSec2 = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      KernelGroup(
        tag: '兜底池',
        type: 'urltest',
        selected: '香港01 · 专线',
        items: <KernelGroupItem>[
          KernelGroupItem(
            tag: '香港01 · 专线',
            type: 'vless',
            urlTestDelayMs: 20,
            urlTestTimeSec: nowSec2,
          ),
          KernelGroupItem(
            tag: '日本01',
            type: 'vless',
            urlTestDelayMs: 180,
            urlTestTimeSec: nowSec2,
          ),
        ],
      ),
    ]));
    await tester.pump(const Duration(milliseconds: 1200));
    expect(orbInfo(find.text('香港01 · 专线')), findsOneWidget);
    expect(orbInfo(find.text('20ms')), findsOneWidget);
    expect(orbInfo(find.textContaining('兜底池 · 智能 · VLESS · 中国香港')),
        findsOneWidget);
    expect(orbInfo(find.textContaining('已测速 · 下次测速')), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Drain the hot-reload watchdog timers armed by mode switches.
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('display restore-recommended diffs, applies and undoes orb',
      (tester) async {
    final AppController controller = AppController();
    final AppSettings s = controller.settings
      ..connectionOrbStyle = ConnectionOrbStyles.deepSpace
      ..connectionOrbColor = 0xFF0D9488
      ..connectionOrbSpeedPercent = 175
      ..connectionOrbParticles = false
      ..connectionOrbShowNodeName = false
      ..connectionOrbShowPoolMode = false
      ..connectionOrbShowLatency = false
      ..connectionOrbShowProtocolRegion = false
      ..connectionOrbShowProbeTime = false;
    final EngineController engine =
        EngineController(app: controller, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    await _pumpSettings(tester, controller, engine);

    await _tapKey(tester, 'recommended-显示与省电');
    await tester.pumpAndSettle();
    expect(find.textContaining('连接圆环样式：深空粒子 → 彩虹粒子'), findsOneWidget);
    expect(find.textContaining('连接圆环颜色：#0D9488 → #5B4BDB'), findsOneWidget);
    expect(find.textContaining('连接圆环速度：1.75× → 1×'), findsOneWidget);
    expect(find.textContaining('连接圆环粒子：关 → 开'), findsOneWidget);
    expect(find.textContaining('圆环节点名：关 → 开'), findsOneWidget);
    expect(find.textContaining('圆环池名和模式：关 → 开'), findsOneWidget);
    expect(find.textContaining('圆环延迟：关 → 开'), findsOneWidget);
    expect(find.textContaining('圆环协议和地区：关 → 开'), findsOneWidget);
    expect(find.textContaining('圆环测速时间：关 → 开'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('recommended-confirm')));
    await tester.pump();
    expect(s.connectionOrbStyle, ConnectionOrbStyles.rainbowParticles);
    expect(s.connectionOrbColor, 0xFF5B4BDB);
    expect(s.connectionOrbSpeedPercent, 100);
    expect(s.connectionOrbParticles, isTrue);
    expect(s.connectionOrbShowNodeName, isTrue);
    expect(s.connectionOrbShowPoolMode, isTrue);
    expect(s.connectionOrbShowLatency, isTrue);
    expect(s.connectionOrbShowProtocolRegion, isTrue);
    expect(s.connectionOrbShowProbeTime, isTrue);

    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(s.connectionOrbStyle, ConnectionOrbStyles.deepSpace);
    expect(s.connectionOrbColor, 0xFF0D9488);
    expect(s.connectionOrbSpeedPercent, 175);
    expect(s.connectionOrbParticles, isFalse);
    expect(s.connectionOrbShowNodeName, isFalse);
    expect(s.connectionOrbShowPoolMode, isFalse);
    expect(s.connectionOrbShowLatency, isFalse);
    expect(s.connectionOrbShowProtocolRegion, isFalse);
    expect(s.connectionOrbShowProbeTime, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
}
