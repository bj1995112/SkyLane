// Home animation budget regression (Lane D, #141 batch):
// * the packet river's two lanes share ONE ticker, so river +
//   live-flow together rebuild their painters at most twice
//   per frame (was three: download lane, upload lane, flow);
// * while the home list scrolls, the river and the live-flow
//   particles freeze and only the connection orb keeps
//   animating; both resume with no jump when scrolling ends,
//   and a long scroll does not consume the stopAfter window;
// * shadow / backdrop blur are downgraded (orb centre 24→14,
//   floating nav shadow 30→18, backdrop sigma 18→12) with the
//   same colours and shapes;
// * non-current tab pages sit under TickerMode(enabled:false)
//   and the tab entrance starts after the switch frame, so
//   the first frame only mounts / lays out the incoming page.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_shell.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/widgets/connection_orb.dart';
import 'package:skylane/ui/widgets/traffic_packet_river.dart';

const TrafficFlowCounts _flow = TrafficFlowCounts(
  appTotal: 4,
  proxy: 3,
  direct: 1,
  unknown: 0,
  block: 0,
  dns: 0,
  activeTotal: 4,
  tcp: 3,
  udp: 1,
  otherNetwork: 0,
);

List<TrafficPoint> _points() {
  final DateTime t = DateTime(2026, 12, 31);
  return <TrafficPoint>[
    for (int i = 0; i < 8; i++)
      TrafficPoint(
        at: t.add(Duration(seconds: i * 2)),
        downloadMbps: 10 + i.toDouble(),
        uploadMbps: 2,
      ),
  ];
}

Widget _river({String homeAnimation = 'always'}) {
  return SizedBox(
    height: 96,
    child: TrafficPacketRiver(
      points: _points(),
      downloadBps: 2000000,
      uploadBps: 300000,
      connected: true,
      homeAnimation: homeAnimation,
    ),
  );
}

Widget _flowParticles({String homeAnimation = 'always'}) {
  return SizedBox(
    width: 92,
    height: 54,
    child: TrafficFlowParticles(
      flow: _flow,
      totalBps: 2300000,
      connected: true,
      homeAnimation: homeAnimation,
    ),
  );
}

TrafficPacketRiverPainter _riverPainter(WidgetTester tester) {
  final CustomPaint paint = tester.widget<CustomPaint>(
    find.byWidgetPredicate(
      (Widget w) => w is CustomPaint && w.painter is TrafficPacketRiverPainter,
    ),
  );
  return paint.painter! as TrafficPacketRiverPainter;
}

TrafficFlowParticlesPainter _flowPainter(WidgetTester tester) {
  final CustomPaint paint = tester.widget<CustomPaint>(
    find.byWidgetPredicate(
      (Widget w) =>
          w is CustomPaint && w.painter is TrafficFlowParticlesPainter,
    ),
  );
  return paint.painter! as TrafficFlowParticlesPainter;
}

Future<void> _advance(WidgetTester tester, Duration total) async {
  int remainingMs = total.inMilliseconds;
  while (remainingMs > 0) {
    final int step = remainingMs >= 50 ? 50 : remainingMs;
    await tester.pump(Duration(milliseconds: step));
    remainingMs -= step;
  }
}

/// Pumps until the first scrollable reports it stopped
/// scrolling (ballistic finished), bounded so a stuck scroll
/// fails the test instead of hanging it.
Future<void> _waitScrollEnd(WidgetTester tester) async {
  for (int i = 0; i < 200; i++) {
    final ScrollableState state =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    if (!state.position.isScrollingNotifier.value) return;
    await tester.pump(const Duration(milliseconds: 50));
  }
  fail('scrollable never stopped scrolling');
}

void main() {
  testWidgets('merged ticker: river + flow rebuild at most 2x per frame',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: <Widget>[_river(), _flowParticles()],
          ),
        ),
      ),
    );
    await _advance(tester, const Duration(milliseconds: 200));
    final double phaseBefore = _riverPainter(tester).downloadPhase;

    // Count dirty rebuilds of the phase widgets themselves
    // (each setState from a ticker): river lanes merged into
    // one _PacketPhase + one for flow = 2 per frame. The old
    // per-lane tickers made it 3 per frame.
    int phaseRebuilds = 0;
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      if (e.widget.runtimeType.toString() == '_PacketPhase') {
        phaseRebuilds++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    const int frames = 10;
    for (int i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    // ignore: avoid_print
    print('_PacketPhase rebuilds over $frames frames: '
        '$phaseRebuilds (river merged 1/frame + flow 1/frame)');
    expect(_riverPainter(tester).downloadPhase, isNot(phaseBefore),
        reason: 'the merged ticker still animates both lanes');
    expect(phaseRebuilds, lessThanOrEqualTo(frames * 2),
        reason: 'one ticker for both river lanes + one for flow; '
            'the old per-lane tickers rebuilt 3x per frame');
    expect(phaseRebuilds, greaterThanOrEqualTo(frames),
        reason: 'the tickers really are firing each frame');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'scrolling freezes river + flow, orb keeps animating, '
      'both resume after scroll end', (WidgetTester tester) async {
    final AnimationController orb = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(seconds: 6),
      value: 0.16,
    )..repeat();
    addTearDown(orb.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              ConnectionOrb(
                style: ConnectionOrbStyles.rainbowParticles,
                seedColor: Colors.blue,
                particlesEnabled: true,
                active: true,
                busy: false,
                label: '已连接',
                animation: orb,
                size: 160,
              ),
              _river(),
              _flowParticles(),
              const SizedBox(height: 2400),
            ],
          ),
        ),
      ),
    );
    await _advance(tester, const Duration(milliseconds: 300));
    final double flowingPhase = _riverPainter(tester).downloadPhase;
    await _advance(tester, const Duration(milliseconds: 200));
    expect(_riverPainter(tester).downloadPhase, isNot(flowingPhase),
        reason: 'sanity: river flows before scrolling');

    // Start scrolling and hold the drag: river + flow must
    // freeze, the orb must not.
    final TestGesture gesture =
        await tester.startGesture(const Offset(400, 520));
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump(const Duration(milliseconds: 32));
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump(const Duration(milliseconds: 32));
    final double frozenRiver = _riverPainter(tester).downloadPhase;
    final double frozenRiverUp = _riverPainter(tester).uploadPhase;
    final double frozenFlow = _flowPainter(tester).phase;
    final double orbDuringScroll = orb.value;
    await _advance(tester, const Duration(milliseconds: 400));
    expect(_riverPainter(tester).downloadPhase, frozenRiver,
        reason: 'download lane frozen while scrolling');
    expect(_riverPainter(tester).uploadPhase, frozenRiverUp,
        reason: 'upload lane frozen while scrolling');
    expect(_flowPainter(tester).phase, frozenFlow,
        reason: 'live-flow particles frozen while scrolling');
    expect(orb.value, isNot(orbDuringScroll),
        reason: 'only the connection orb keeps animating');

    await gesture.up();
    await _waitScrollEnd(tester);
    final double resumedFrom = _riverPainter(tester).downloadPhase;
    final double flowResumedFrom = _flowPainter(tester).phase;
    await _advance(tester, const Duration(milliseconds: 400));
    expect(_riverPainter(tester).downloadPhase, isNot(resumedFrom),
        reason: 'river resumes after scrolling ends');
    expect(_flowPainter(tester).phase, isNot(flowResumedFrom),
        reason: 'live-flow resumes after scrolling ends');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long scroll does not consume the stopAfter window',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              _river(homeAnimation: 'stopAfter'),
              const SizedBox(height: 2400),
            ],
          ),
        ),
      ),
    );
    await _advance(tester, const Duration(milliseconds: 200));
    final TestGesture gesture =
        await tester.startGesture(const Offset(400, 400));
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 32));
    // Scroll (held) for longer than the 8s stopAfter window.
    await _advance(tester, const Duration(seconds: 9));
    await gesture.up();
    await _waitScrollEnd(tester);
    final double phase = _riverPainter(tester).downloadPhase;
    await _advance(tester, const Duration(milliseconds: 500));
    expect(_riverPainter(tester).downloadPhase, isNot(phase),
        reason: 'stopAfter window was paused during the scroll, '
            'so the river still flows after it');
    // …and it still rests once the (re-armed) window elapses.
    await _advance(tester, const Duration(seconds: 9));
    final double rested = _riverPainter(tester).downloadPhase;
    await _advance(tester, const Duration(seconds: 1));
    expect(_riverPainter(tester).downloadPhase, rested,
        reason: 'stopAfter still rests after its window');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('orb centre shadow blur downgraded, rasters isolated',
      (WidgetTester tester) async {
    final AnimationController orb = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(seconds: 6),
      value: 0.16,
    );
    addTearDown(orb.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ConnectionOrb(
            style: ConnectionOrbStyles.rainbowParticles,
            seedColor: Colors.blue,
            particlesEnabled: true,
            active: true,
            busy: false,
            label: '已连接',
            animation: orb,
          ),
        ),
      ),
    );
    await tester.pump();
    final List<double> blurs = <double>[
      for (final Container c
          in tester.widgetList<Container>(find.byType(Container)))
        if (c.decoration is BoxDecoration)
          for (final BoxShadow s
              in (c.decoration! as BoxDecoration).boxShadow ??
                  const <BoxShadow>[])
            s.blurRadius,
    ];
    expect(blurs, contains(14), reason: 'centre shadow blur 24 → 14');
    expect(blurs.where((double b) => b > 14), isEmpty);
    // Painter and centre disc each sit behind their own
    // RepaintBoundary, so a rotating frame repaints neither
    // the disc/shadow nor the page around the orb.
    expect(
      find.ancestor(
        of: find.byType(CustomPaint),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('orb preview stops off-front and under TickerMode',
      (WidgetTester tester) async {
    Widget preview({required bool active, bool tickerEnabled = true}) {
      return MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: TickerMode(
            enabled: tickerEnabled,
            child: ConnectionOrbPreview(
              style: ConnectionOrbStyles.rainbowParticles,
              seedColor: Colors.blue,
              speedPercent: 100,
              particlesEnabled: true,
              label: '已连接',
              active: active,
            ),
          ),
        ),
      );
    }

    // The preview's phase lives on its painter's animation
    // listenable (private painter type, read dynamically).
    double previewPhase() {
      final CustomPaint paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(ConnectionOrbPreview),
          matching: find.byType(CustomPaint),
        ),
      );
      return (paint.painter! as dynamic).animation.value as double;
    }

    await tester.pumpWidget(preview(active: false));
    await _advance(tester, const Duration(milliseconds: 200));
    final double inactivePhase = previewPhase();
    await _advance(tester, const Duration(milliseconds: 400));
    expect(previewPhase(), inactivePhase,
        reason: 'inactive preview phase is frozen');
    expect(tester.binding.hasScheduledFrame, isFalse,
        reason: 'inactive preview schedules no frames');

    await tester.pumpWidget(preview(active: true));
    await _advance(tester, const Duration(milliseconds: 200));
    final double activePhase = previewPhase();
    await _advance(tester, const Duration(milliseconds: 400));
    expect(previewPhase(), isNot(activePhase),
        reason: 'active preview animates');

    await tester.pumpWidget(preview(active: true, tickerEnabled: false));
    await _advance(tester, const Duration(milliseconds: 200));
    final double mutedPhase = previewPhase();
    await _advance(tester, const Duration(milliseconds: 400));
    expect(previewPhase(), mutedPhase,
        reason: 'TickerMode(enabled:false) mutes the preview, '
            'which is how the shell stops off-tab pages');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'shell: off-tab pages ticker-muted, nav blur downgraded, '
      'entrance starts after the switch frame', (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(appController: controller, engine: engine),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    // Switch to the proxy tab: on the switch frame itself the
    // incoming page has only mounted / laid out — its entrance
    // fade is still at 0 and starts on the next frame.
    await tester.tap(find.byIcon(Icons.swap_horiz_outlined));
    await tester.pump();
    final List<double> fadeValues = <double>[
      for (final FadeTransition f in tester.widgetList<FadeTransition>(
        find.descendant(
          of: find.byType(IndexedStack),
          matching: find.byType(FadeTransition),
        ),
      ))
        f.opacity.value,
    ];
    // ignore: avoid_print
    print('entrance fade values on switch frame: $fadeValues');
    expect(fadeValues, contains(0),
        reason: 'entrance has not ticked on the mount frame');
    await tester.pump(const Duration(milliseconds: 600));

    // Back home: the visited proxy page stays mounted but its
    // tickers are muted; home's are enabled.
    await tester.tap(find.byIcon(Icons.home_outlined));
    await tester.pump(const Duration(milliseconds: 600));
    final List<bool> tickerModes = <bool>[
      for (final TickerMode t in tester.widgetList<TickerMode>(
        find.descendant(
          of: find.byType(IndexedStack),
          // Off-tab pages are offstage in the stack; the finder
          // must not skip them or only the current page shows.
          matching: find.byType(TickerMode, skipOffstage: false),
          skipOffstage: false,
        ),
      ))
        t.enabled,
    ];
    // ignore: avoid_print
    print('TickerMode enabled flags in stack: $tickerModes');
    expect(tickerModes, contains(true), reason: 'current page animates');
    expect(tickerModes, contains(false),
        reason: 'off-tab page animations are stopped');

    // Floating nav blur downgrade: backdrop sigma 18 → 12,
    // shadow blur 30 → 18 (no 30-blur shadow left in the shell).
    final BackdropFilter backdrop =
        tester.widget<BackdropFilter>(find.byType(BackdropFilter).first);
    expect(backdrop.filter, ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12));
    final List<double> shadowBlurs = <double>[
      for (final Container c
          in tester.widgetList<Container>(find.byType(Container)))
        if (c.decoration is BoxDecoration)
          for (final BoxShadow s
              in (c.decoration! as BoxDecoration).boxShadow ??
                  const <BoxShadow>[])
            s.blurRadius,
    ];
    expect(shadowBlurs, contains(18), reason: 'nav shadow blur 30 → 18');
    expect(shadowBlurs, isNot(contains(30)));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
