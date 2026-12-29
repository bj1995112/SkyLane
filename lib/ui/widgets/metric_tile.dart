import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import 'status_dot.dart';

/// Compact metric block: caption label, big tabular value, detail line.
/// Used for latency / jitter / loss / availability style readouts.
class MetricTile extends StatelessWidget {
  const MetricTile({
    super.key,
    required this.label,
    required this.value,
    this.unit,
    this.detail,
    this.accentColor = AppColors.accent,
    this.icon,
    this.showDot = false,
  });

  final String label;
  final String value;
  final String? unit;
  final String? detail;
  final Color accentColor;
  final IconData? icon;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.gridTile),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (showDot) ...<Widget>[
                StatusDot(color: accentColor, size: 7),
                const SizedBox(width: AppSpacing.sm),
              ] else if (icon != null) ...<Widget>[
                Icon(icon, size: 18, color: accentColor),
                const SizedBox(width: AppSpacing.sm),
              ],
              Expanded(
                child: Text(
                  label,
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              // Key numbers are never ellipsized: shrink to fit
              // the tile instead of truncating digits.
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    maxLines: 1,
                    softWrap: false,
                    style: AppText.of(context)
                        .numeric(size: 22, color: accentColor),
                  ),
                ),
              ),
              if (unit != null) ...<Widget>[
                const SizedBox(width: AppSpacing.s3),
                Text(unit!, style: AppText.of(context).caption()),
              ],
            ],
          ),
          if (detail != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xxs),
            Text(
              detail!,
              style: AppText.of(context).caption(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }
}
