// Regression: 首页流量与会话卡速率折线出现巨大向下尖刺并冲出卡片。
//
// Root cause chain: libbox StatusMessage uplink/downlink are signed
// per-second diffs; on kernel restart / counter reset the diff goes
// hugely negative. Dart trusted it verbatim, so the sample entered
// trafficHistory as a large negative Mbps and the sparkline painter
// (maxValue from positives only, no clamp, no clip) mapped it to a
// y far below the card, drawing through everything underneath.
//
// These tests pin the defences: samples are sanitised at ingestion
// and the painter geometry can never leave its box.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/widgets/traffic_sparkline.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TrafficPoint sanitises negative / non-finite rates to 0', () {
    final TrafficPoint p = TrafficPoint(
      at: DateTime(2026, 12, 29),
      downloadMbps: -512.5,
      uploadMbps: double.nan,
    );
    expect(p.downloadMbps, 0);
    expect(p.uploadMbps, 0);

    final TrafficPoint q = TrafficPoint(
      at: DateTime(2026, 12, 29),
      downloadMbps: double.infinity,
      uploadMbps: 12.5,
    );
    expect(q.downloadMbps, 0);
    expect(q.uploadMbps, 12.5);
  });

  test('counter-reset negative bps never enters traffic history', () {
    DateTime now = DateTime(2026, 12, 29, 12);
    final EngineController engine = EngineController(
      store: MemoryEngineStateStore(),
      clock: () => now,
    );
    addTearDown(engine.dispose);
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));

    void feed(int upBps, int downBps, int upTotal, int downTotal) {
      engine.debugIngestKernelEvent(KernelTrafficEvent(TrafficStats(
        uplinkBytes: upTotal,
        downlinkBytes: downTotal,
        uplinkBps: upBps,
        downlinkBps: downBps,
      )));
      // Sampling cadence is 2 s by default; step past it so every
      // event lands in the history.
      now = now.add(const Duration(seconds: 3));
    }

    feed(125000, 1250000, 1000000, 10000000); // 1 / 10 Mbps
    // Kernel restart: totals reset, libbox diff goes hugely negative.
    feed(-900000000, -4500000000, 1000, 2000);
    feed(250000, 2500000, 500000, 5000000); // 2 / 20 Mbps

    expect(engine.trafficHistory, hasLength(3));
    for (final TrafficPoint p in engine.trafficHistory) {
      expect(p.downloadMbps, greaterThanOrEqualTo(0));
      expect(p.uploadMbps, greaterThanOrEqualTo(0));
      expect(p.downloadMbps.isFinite, isTrue);
      expect(p.uploadMbps.isFinite, isTrue);
    }
    expect(engine.trafficHistory[1].downloadMbps, 0);
    expect(engine.trafficHistory[1].uploadMbps, 0);
    expect(engine.trafficHistory[2].downloadMbps, closeTo(20, 0.001));
  });

  test('sparkline offsets stay inside the box for hostile samples', () {
    final DateTime t = DateTime(2026, 12, 29, 12);
    TrafficPoint point(double down, double up, int i) => TrafficPoint(
          at: t.add(Duration(seconds: i)),
          downloadMbps: down,
          uploadMbps: up,
        );
    const Size size = Size(320, 68);
    final List<TrafficPoint> points = <TrafficPoint>[
      point(10, 1, 0),
      point(-4500, -900, 1), // counter-reset spike from the screenshot
      point(20, 2, 2),
      point(double.nan, double.infinity, 3),
      point(0, 0, 4),
    ];
    for (final bool download in <bool>[true, false]) {
      final List<Offset> offsets =
          trafficSparklineOffsets(points, size, download: download);
      expect(offsets, hasLength(points.length));
      for (final Offset o in offsets) {
        expect(o.dx, inInclusiveRange(0, size.width));
        expect(o.dy, inInclusiveRange(0, size.height));
        expect(o.dx.isFinite && o.dy.isFinite, isTrue);
      }
      // The negative spike sits on the baseline, not below the card.
      expect(offsets[1].dy, greaterThan(offsets[2].dy));
    }
    // Degenerate inputs draw nothing instead of dividing by zero.
    expect(
        trafficSparklineOffsets(const <TrafficPoint>[], size, download: true),
        isEmpty);
    expect(
        trafficSparklineOffsets(<TrafficPoint>[point(5, 5, 0)], size,
            download: true),
        isEmpty);
    expect(trafficSparklineOffsets(points, Size.zero, download: true), isEmpty);
  });
}
