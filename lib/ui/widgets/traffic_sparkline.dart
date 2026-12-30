import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart' show TrafficPoint;

/// Geometry for one series of the dashboard traffic sparkline.
///
/// Every returned offset is guaranteed inside [size]: values are
/// sanitised to finite non-negative rates, the scale comes from
/// the sanitised maximum, and y is clamped to the plot area. A
/// counter-reset sample from the kernel (hugely negative bps)
/// therefore sits on the baseline instead of mapping far below
/// the card — the downward spike that used to be drawn through
/// the rest of the home page. Returns empty for fewer than two
/// points or an empty size (nothing meaningful to draw).
List<Offset> trafficSparklineOffsets(
  List<TrafficPoint> points,
  Size size, {
  required bool download,
}) {
  if (points.length < 2 || size.isEmpty) return const <Offset>[];
  double pick(TrafficPoint p) =>
      TrafficPoint.sanitizeRateMbps(download ? p.downloadMbps : p.uploadMbps);
  double maxValue = 0.1;
  for (final TrafficPoint p in points) {
    maxValue = math.max(
      maxValue,
      math.max(
        TrafficPoint.sanitizeRateMbps(p.downloadMbps),
        TrafficPoint.sanitizeRateMbps(p.uploadMbps),
      ),
    );
  }
  final double plotHeight = math.max(0, size.height - 6);
  return <Offset>[
    for (int i = 0; i < points.length; i++)
      Offset(
        (size.width * i / (points.length - 1)).clamp(0, size.width),
        (size.height - (pick(points[i]) / maxValue) * plotHeight - 2)
            .clamp(2, math.max(2, size.height - 2)),
      ),
  ];
}

/// Download (filled) + upload (line) sparkline from kernel samples,
/// for the home 流量与会话 card.
class TrafficSparklinePainter extends CustomPainter {
  const TrafficSparklinePainter({
    required this.points,
    required this.palette,
    required this.dimmed,
  });

  final List<TrafficPoint> points;
  final SkyPalette palette;
  final bool dimmed;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2 || size.isEmpty) return;
    // Hard clip to the chart box: CustomPaint does not clip by
    // default, so any future out-of-range point must still never
    // paint over the content below the card.
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    try {
      // Baseline grid.
      final Paint grid = Paint()
        ..color = palette.border
        ..strokeWidth = 1;
      for (int i = 0; i <= 2; i++) {
        final double y = size.height * i / 2;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
      }

      final double alpha = dimmed ? 0.35 : 1;
      final List<Offset> down =
          trafficSparklineOffsets(points, size, download: true);
      final Path downPath = Path()..moveTo(down.first.dx, down.first.dy);
      for (final Offset o in down.skip(1)) {
        downPath.lineTo(o.dx, o.dy);
      }
      final Path fill = Path.from(downPath)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(
        fill,
        Paint()..color = AppColors.accent.withValues(alpha: 0.16 * alpha),
      );
      canvas.drawPath(
        downPath,
        Paint()
          ..color = AppColors.accent.withValues(alpha: alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );

      final List<Offset> up =
          trafficSparklineOffsets(points, size, download: false);
      final Path upPath = Path()..moveTo(up.first.dx, up.first.dy);
      for (final Offset o in up.skip(1)) {
        upPath.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(
        upPath,
        Paint()
          ..color = palette.success.withValues(alpha: alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );
    } finally {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant TrafficSparklinePainter oldDelegate) {
    if (oldDelegate.dimmed != dimmed || oldDelegate.palette != palette) {
      return true;
    }
    // The engine hands out a fresh list copy per read, so list
    // identity always differed and the chart repainted on
    // every card rebuild. Points themselves are immutable
    // samples: compare element identity (<= 60 points).
    final List<TrafficPoint> old = oldDelegate.points;
    if (old.length != points.length) return true;
    for (int i = 0; i < points.length; i++) {
      if (!identical(old[i], points[i])) return true;
    }
    return false;
  }
}
