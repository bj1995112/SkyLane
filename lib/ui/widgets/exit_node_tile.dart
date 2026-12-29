import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../mock_data.dart';
import 'common_widgets.dart';
import 'status_dot.dart';

/// Region badge: flag emoji for a two-letter ISO region code in a
/// tinted rounded box. The flag is rendered by the system emoji font
/// from regional-indicator code points — no flag assets are bundled.
/// Codes that are not two ASCII letters (e.g. `--` for unknown) fall
/// back to showing the code itself.
class RegionBadge extends StatelessWidget {
  const RegionBadge(
      {super.key, required this.code, this.size = AppSpacing.iconTile});

  final String code;
  final double size;

  /// Flag emoji for [code], or null when it is not a two-letter code.
  static String? flagOf(String code) {
    String normalized = code.trim().toUpperCase();
    // UK is not an ISO 3166-1 alpha-2 code (its regional indicators
    // would render Ukraine); map it to GB.
    if (normalized == 'UK') normalized = 'GB';
    if (normalized.length != 2) return null;
    final List<int> units = normalized.codeUnits;
    if (units.any((int u) => u < 0x41 || u > 0x5A)) return null;
    return String.fromCharCodes(
      units.map((int u) => 0x1F1E6 + (u - 0x41)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String? flag = flagOf(code);
    final String label = code.trim().isEmpty ? '—' : code.trim();
    // Anti-squeeze: a hard square SizedBox (never a Flexible
    // child) so neighbouring Expanded text can never crush the
    // badge into a narrow strip, plus noScaling + FittedBox so
    // 2x system text cannot blow the glyph past the box and get
    // clipped into a sliver. The flag is icon-like: its size is
    // tied to the badge, not to the text scale.
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: SizedBox(
          width: size,
          height: size,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.palette.surfaceElevated,
              borderRadius: BorderRadius.circular(AppRadius.iconTile),
              border: Border.all(color: context.palette.borderStrong),
            ),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: flag != null
                    ? Text(
                        flag,
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(fontSize: size * 0.55, height: 1),
                      )
                    : Text(
                        label,
                        textScaler: TextScaler.noScaling,
                        maxLines: 1,
                        style: AppText.of(context).mono(
                          size: size <= 40 ? 12 : 14,
                          color: AppColors.accent,
                          weight: FontWeight.w700,
                        ),
                      ),
              ),
            ),
          ),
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
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: Material(
        color: selected
            ? AppColors.accent.withValues(alpha: 0.09)
            : context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.cardPadding,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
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
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              StatusDot(
                                color: context.palette.scoreColor(node.score),
                                size: 7,
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            node.city.isEmpty
                                ? '${node.regionName} · ${node.sourceName}'
                                : '${node.regionName} · ${node.city} · ${node.sourceName}',
                            style: AppText.of(context)
                                .bodySmall()
                                .copyWith(fontSize: AppType.bodyCompact),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (node.isInfo || node.tags.isNotEmpty) ...<Widget>[
                            const SizedBox(height: AppSpacing.s5),
                            Wrap(
                              spacing: 5,
                              runSpacing: 4,
                              children: <Widget>[
                                if (node.isInfo)
                                  TagChip(
                                    label: '信息',
                                    color: context.palette.warning,
                                  ),
                                ...node.tags.map(
                                  (String tag) => TagChip(
                                    label: tag,
                                    color: tag == '疑似重复'
                                        ? context.palette.warning
                                        : AppColors.neutral,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    // Flexible so a long protocol tag ellipsizes
                    // instead of squeezing the badge / metrics
                    // off a 320px row.
                    Flexible(
                      child: TagChip(label: node.protocol, mono: true),
                    ),
                    const SizedBox(width: AppSpacing.lg),
                    _metric(
                      context,
                      '延迟',
                      node.latencyMs <= 0 ? '-' : '${node.latencyMs}',
                      'ms',
                      context.palette.latencyColor(node.latencyMs),
                    ),
                    if (wide) ...<Widget>[
                      const SizedBox(width: AppSpacing.lg),
                      _metric(
                        context,
                        '抖动',
                        '${node.jitterMs}',
                        'ms',
                        context.palette.textSecondary,
                      ),
                      const SizedBox(width: AppSpacing.lg),
                      _metric(
                        context,
                        '丢包',
                        node.lossPercent.toStringAsFixed(1),
                        '%',
                        context.palette.lossColor(node.lossPercent),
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
                      color: selected
                          ? AppColors.accent
                          : context.palette.textMuted,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _metric(BuildContext context, String label, String value, String unit,
      Color color) {
    return SizedBox(
      width: 58,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Text(label, style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.s1),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Row(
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
                const SizedBox(width: AppSpacing.xxs),
                Text(unit, style: AppText.of(context).caption()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _scoreBadge(BuildContext context) {
    final Color color = context.palette.scoreColor(node.score);
    return Container(
      width: 46,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          children: <Widget>[
            Text(
              '${node.score}',
              style: AppText.of(context)
                  .mono(size: 15, color: color, weight: FontWeight.w700),
            ),
            Text('评分', style: AppText.of(context).caption(color)),
          ],
        ),
      ),
    );
  }
}
