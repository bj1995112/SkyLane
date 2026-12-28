import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

/// Page heading: mono module number, title, subtitle, trailing slot.
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.number,
    required this.title,
    required this.subtitle,
    this.trailing,
  });

  final String number;
  final String title;
  final String subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: AppText.of(context).pageTitle()),
              const SizedBox(height: AppSpacing.xs),
              Text(subtitle, style: AppText.of(context).bodySmall()),
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[
          const SizedBox(width: AppSpacing.md),
          trailing!,
        ],
      ],
    );
  }
}

/// Lays children out in equal-width columns; column count adapts to the
/// available width so cards reflow between phone and desktop widths.
class ResponsiveGrid extends StatelessWidget {
  const ResponsiveGrid({
    super.key,
    required this.children,
    this.minTileWidth = 220,
    this.spacing = AppSpacing.md,
    this.maxColumns = 4,
  });

  final List<Widget> children;
  final double minTileWidth;
  final double spacing;
  final int maxColumns;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        int columns = (width / minTileWidth).floor();
        if (columns < 1) columns = 1;
        if (columns > maxColumns) columns = maxColumns;
        if (columns > children.length) columns = children.length;
        final double tileWidth = (width - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: children
              .map(
                (Widget child) => SizedBox(width: tileWidth, child: child),
              )
              .toList(),
        );
      },
    );
  }
}

/// Two-column key/value row used in detail lists.
class InfoRow extends StatelessWidget {
  const InfoRow({
    super.key,
    required this.label,
    required this.value,
    this.monoValue = false,
    this.valueColor,
  });

  final String label;
  final String value;
  final bool monoValue;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: AppText.of(context).bodySmall())),
          const SizedBox(width: AppSpacing.md),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: monoValue
                  ? AppText.of(context).mono(
                      size: 12.5,
                      color: valueColor ?? context.palette.textPrimary,
                    )
                  : AppText.of(context)
                      .bodySmall(valueColor ?? context.palette.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Title/subtitle row with a trailing switch.
class SwitchRow extends StatelessWidget {
  const SwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 19, color: context.palette.textSecondary),
            const SizedBox(width: AppSpacing.md),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: AppText.of(context).body()),
                if (subtitle != null)
                  Text(subtitle!, style: AppText.of(context).caption()),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// Single-select chip row (selector modes, DNS providers, themes...).
class ChoiceChips extends StatelessWidget {
  const ChoiceChips({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: options.map((String option) {
        final bool isSelected = option == selected;
        return Material(
          color: isSelected
              ? AppColors.accent.withValues(alpha: 0.16)
              : context.palette.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: InkWell(
            onTap: () => onSelected(option),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(
                  color: isSelected
                      ? AppColors.accent.withValues(alpha: 0.6)
                      : context.palette.border,
                ),
              ),
              child: Text(
                option,
                style: AppText.of(context)
                    .bodySmall(
                      isSelected
                          ? context.palette.textPrimary
                          : context.palette.textSecondary,
                    )
                    .copyWith(
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w400,
                    ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// Thin rounded progress bar with an accent fill.
class SkyProgressBar extends StatelessWidget {
  const SkyProgressBar({
    super.key,
    required this.fraction,
    this.color = AppColors.accent,
    this.height = 6,
  });

  /// 0.0 - 1.0
  final double fraction;
  final Color color;
  final double height;

  @override
  Widget build(BuildContext context) {
    final double clamped = fraction.clamp(0.0, 1.0).toDouble();
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: SizedBox(
        height: height,
        child: Stack(
          children: <Widget>[
            Container(color: context.palette.surfaceElevated),
            FractionallySizedBox(
              widthFactor: clamped,
              child: Container(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small pill tag (protocol, category, state...).
class TagChip extends StatelessWidget {
  const TagChip({
    super.key,
    required this.label,
    this.color = AppColors.accent,
    this.mono = false,
  });

  final String label;
  final Color color;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: mono
            ? AppText.of(context)
                .mono(size: 10.5, color: color, weight: FontWeight.w700)
            : AppText.of(context)
                .caption(color)
                .copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Shared input decoration so text fields match the card surfaces.
InputDecoration skyInputDecoration(
  BuildContext context, {
  String? label,
  String? hint,
  IconData? icon,
}) {
  OutlineInputBorder border(Color color) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
      borderSide: BorderSide(color: color),
    );
  }

  return InputDecoration(
    labelText: label,
    hintText: hint,
    prefixIcon: icon == null
        ? null
        : Icon(icon, size: 18, color: context.palette.textMuted),
    filled: true,
    fillColor: context.palette.surfaceMuted,
    labelStyle: AppText.of(context).bodySmall(),
    hintStyle: AppText.of(context).bodySmall(context.palette.textMuted),
    border: border(context.palette.border),
    enabledBorder: border(context.palette.border),
    focusedBorder: border(AppColors.accent),
    disabledBorder: border(context.palette.border),
    contentPadding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.md,
    ),
  );
}

/// Transient feedback helper: short confirmation snackbar.
void showSkySnackBar(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      duration: const Duration(milliseconds: 2400),
    ),
  );
}

/// Formats a duration in seconds as `12:34` or `1:02:03`.
String formatDuration(int totalSeconds) {
  final int hours = totalSeconds ~/ 3600;
  final int minutes = (totalSeconds % 3600) ~/ 60;
  final int seconds = totalSeconds % 60;
  final String mm = minutes.toString().padLeft(2, '0');
  final String ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$mm:$ss';
}

/// Formats a byte count as B / KB / MB / GB.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Formats kilobytes as KB / MB with one decimal.
String formatKb(double kilobytes) {
  if (kilobytes >= 1024) {
    return '${(kilobytes / 1024).toStringAsFixed(1)} MB';
  }
  return '${kilobytes.toStringAsFixed(0)} KB';
}

/// Segmented control with a solid capsule marking the selection
/// (black capsule on the light theme, light capsule on dark).
class SegmentedCapsule extends StatelessWidget {
  const SegmentedCapsule({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: context.palette.capsuleTrack,
        borderRadius: BorderRadius.circular(AppRadius.seg),
      ),
      child: Row(
        children: options.map((String option) {
          final bool isSelected = option == selected;
          return Expanded(
            child: Material(
              color: isSelected
                  ? context.palette.capsuleSelected
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.segButton),
              child: InkWell(
                onTap: () => onSelected(option),
                borderRadius: BorderRadius.circular(AppRadius.segButton),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    option,
                    textAlign: TextAlign.center,
                    style: AppText.of(context)
                        .body(
                      isSelected
                          ? context.palette.capsuleSelectedText
                          : context.palette.textSecondary,
                    )
                        .copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      // Segment counts stay tabular so they do not
                      // shift width when the numbers change.
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// Rounded box with a dashed border (add-entry tiles).
class DashedBorderBox extends StatelessWidget {
  const DashedBorderBox({
    super.key,
    required this.child,
    this.color,
    this.radius = AppRadius.gridTile,
  });

  final Widget child;
  final Color? color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DashedBorderPainter(
        color: color ?? context.palette.borderStrong,
        radius: radius,
      ),
      child: child,
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final RRect rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final Path path = Path()..addRRect(rrect);
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    const double dash = 5;
    const double gap = 4;
    for (final metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double end = (distance + dash).clamp(0, metric.length).toDouble();
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.radius != radius;
  }
}
