import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../mock_data.dart';
import 'common_widgets.dart';
import 'status_dot.dart';

/// Region badge: two-letter code in a tinted rounded box. This is
/// SkyLane's own redraw in place of flag artwork (clean-room: no flag
/// assets are copied or bundled).
class RegionBadge extends StatelessWidget {
  const RegionBadge({super.key, required this.code, this.size = 38});

  final String code;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.palette.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: context.palette.borderStrong),
      ),
      child: Text(
        code,
        style: AppText.of(context).mono(
          size: 12,
          color: AppColors.accent,
          weight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// One exit node row: region badge, name/source, protocol tag and the
/// latency / jitter / loss / score readouts. Tappable for selection.
class ExitNodeTile extends StatelessWidget {
  const ExitNodeTile({
    super.key,
    required this.node,
    required this.selected,
    this.onTap,
    this.showScore = true,
  });

  final ExitNode node;
  final bool selected;
  final VoidCallback? onTap;
  final bool showScore;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppColors.accent.withValues(alpha: 0.09)
          : context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.55)
                  : context.palette.border,
            ),
          ),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool wide = constraints.maxWidth >= 560;
              return Row(
                children: <Widget>[
                  RegionBadge(code: node.regionCode),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Flexible(
                              child: Text(
                                node.name,
                                style: AppText.of(context).body().copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            StatusDot(
                              color: AppColors.scoreColor(node.score),
                              size: 7,
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          node.city.isEmpty
                            ? '${node.regionName} · ${node.sourceName}'
                            : '${node.regionName} · ${node.city} · ${node.sourceName}',
                          style: AppText.of(context).caption(),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (node.tags.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 5,
                            runSpacing: 4,
                            children: node.tags
                                .map(
                                  (String tag) => TagChip(
                                    label: tag,
                                    color: tag == '疑似重复'
                                        ? AppColors.warning
                                        : AppColors.neutral,
                                  ),
                                )
                                .toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  TagChip(label: node.protocol, mono: true),
                  const SizedBox(width: AppSpacing.lg),
                  _metric(context,
                    '延迟',
                    node.latencyMs <= 0 ? '-' : '${node.latencyMs}',
                    'ms',
                    AppColors.latencyColor(node.latencyMs),
                  ),
                  if (wide) ...<Widget>[
                    const SizedBox(width: AppSpacing.lg),
                    _metric(context,
                      '抖动',
                      '${node.jitterMs}',
                      'ms',
                      context.palette.textSecondary,
                    ),
                    const SizedBox(width: AppSpacing.lg),
                    _metric(context,
                      '丢包',
                      node.lossPercent.toStringAsFixed(1),
                      '%',
                      AppColors.lossColor(node.lossPercent),
                    ),
                  ],
                  if (showScore) ...<Widget>[
                    const SizedBox(width: AppSpacing.lg),
                    _scoreBadge(context),
                  ],
                  const SizedBox(width: AppSpacing.sm),
                  Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color:
                        selected ? AppColors.accent : context.palette.textMuted,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _metric(BuildContext context, String label, String value, String unit, Color color) {
    return SizedBox(
      width: 58,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Text(label, style: AppText.of(context).caption()),
          const SizedBox(height: 1),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                value,
                style: AppText.of(context).mono(
                  size: 15,
                  color: color,
                  weight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 2),
              Text(unit, style: AppText.of(context).caption()),
            ],
          ),
        ],
      ),
    );
  }

  Widget _scoreBadge(BuildContext context) {
    final Color color = AppColors.scoreColor(node.score);
    return Container(
      width: 46,
      padding: const EdgeInsets.symmetric(vertical: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        children: <Widget>[
          Text(
            '${node.score}',
            style: AppText.of(context).mono(size: 15, color: color, weight: FontWeight.w700),
          ),
          Text('评分', style: AppText.of(context).caption(color)),
        ],
      ),
    );
  }
}
