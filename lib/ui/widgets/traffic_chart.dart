import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../mock_data.dart';

/// Realtime throughput chart: download (cyan, area-filled) and upload
/// (mint) series drawn with a [CustomPainter]. No chart package needed.
class TrafficChart extends StatelessWidget {
  const TrafficChart({
    super.key,
    required this.samples,
    this.height = 168,
    this.dimmed = false,
  });

  final List<TrafficSample> samples;
  final double height;

  /// Rendered muted while disconnected.
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final TrafficSample last = samples.isEmpty
        ? const TrafficSample(
            label: '-',
            downloadMbps: 0,
            uploadMbps: 0,
          )
        : samples.last;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // Wrap (not a squeezed Row): at narrow width / large
        // text the unit caption drops to its own line instead
        // of overflowing the legend values.
        Wrap(
          spacing: AppSpacing.lg,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            _legendItem(
              context,
              AppColors.accent,
              '下载',
              dimmed ? '0.0' : last.downloadMbps.toStringAsFixed(1),
            ),
            _legendItem(
              context,
              context.palette.success,
              '上传',
              dimmed ? '0.0' : last.uploadMbps.toStringAsFixed(1),
            ),
            Text('Mbps · 近 24 分钟', style: AppText.of(context).caption()),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        SizedBox(
          height: height,
          width: double.infinity,
          child: CustomPaint(
            painter: _TrafficPainter(
                samples: samples, dimmed: dimmed, palette: context.palette),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Flexible(
              child: Text(
                samples.isEmpty ? '' : samples.first.label,
                style: AppText.of(context)
                    .mono(size: 10.5, color: context.palette.textMuted),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              'now',
              style: AppText.of(context)
                  .mono(size: 10.5, color: context.palette.textMuted),
            ),
          ],
        ),
      ],
    );
  }

  Widget _legendItem(
      BuildContext context, Color color, String label, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 14,
          height: 3,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(label, style: AppText.of(context).caption()),
        const SizedBox(width: AppSpacing.sm),
        Text(
          value,
          style: AppText.of(context)
              .mono(size: 14, color: color, weight: FontWeight.w700),
        ),
      ],
    );
  }
}

class _TrafficPainter extends CustomPainter {
  const _TrafficPainter(
      {required this.samples, required this.dimmed, required this.palette});

  final List<TrafficSample> samples;
  final bool dimmed;
  final SkyPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2 || size.isEmpty) return;

    double maxValue = 0;
    for (final TrafficSample sample in samples) {
      maxValue = math.max(maxValue, sample.downloadMbps);
      maxValue = math.max(maxValue, sample.uploadMbps);
    }
    if (maxValue <= 0) maxValue = 1;
    maxValue *= 1.15;

    // Horizontal grid lines.
    final Paint gridPaint = Paint()
      ..color = palette.border.withValues(alpha: 0.55)
      ..strokeWidth = 1;
    for (int i = 0; i <= 3; i++) {
      final double y = size.height * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    Offset pointFor(int index, double value) {
      final double x = size.width * index / (samples.length - 1);
      final double y = size.height - (value / maxValue) * size.height;
      return Offset(x, y);
    }

    Path linePath(double Function(TrafficSample) pick) {
      final Path path = Path();
      for (int i = 0; i < samples.length; i++) {
        final Offset point = pointFor(i, pick(samples[i]));
        if (i == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          // Light smoothing via quadratic segments through midpoints.
          final Offset prev = pointFor(i - 1, pick(samples[i - 1]));
          final Offset mid = Offset(
            (prev.dx + point.dx) / 2,
            (prev.dy + point.dy) / 2,
          );
          path.quadraticBezierTo(prev.dx, prev.dy, mid.dx, mid.dy);
          if (i == samples.length - 1) {
            path.lineTo(point.dx, point.dy);
          }
        }
      }
      return path;
    }

    final double alphaScale = dimmed ? 0.35 : 1.0;

    // Download area fill.
    final Path downloadLine = linePath((TrafficSample s) => s.downloadMbps);
    final Path downloadArea = Path.from(downloadLine)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      downloadArea,
      Paint()
        ..color = AppColors.accent.withValues(alpha: 0.14 * alphaScale)
        ..style = PaintingStyle.fill,
    );

    void strokeSeries(
      double Function(TrafficSample) pick,
      Color color,
      double width,
    ) {
      canvas.drawPath(
        linePath(pick),
        Paint()
          ..color = color.withValues(alpha: alphaScale)
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      final Offset lastPoint = pointFor(samples.length - 1, pick(samples.last));
      canvas.drawCircle(
        lastPoint,
        3.5,
        Paint()..color = color.withValues(alpha: alphaScale),
      );
      canvas.drawCircle(
        lastPoint,
        3.5,
        Paint()
          ..color = palette.background
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    strokeSeries(
      (TrafficSample s) => s.uploadMbps,
      palette.success,
      1.8,
    );
    strokeSeries(
      (TrafficSample s) => s.downloadMbps,
      AppColors.accent,
      2.2,
    );
  }

  @override
  bool shouldRepaint(covariant _TrafficPainter oldDelegate) {
    return oldDelegate.samples != samples ||
        oldDelegate.dimmed != dimmed ||
        oldDelegate.palette != palette;
  }
}
