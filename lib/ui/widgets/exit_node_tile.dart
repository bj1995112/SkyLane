import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../mock_data.dart';
import 'common_widgets.dart';
import 'sky_card_template.dart';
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

/// One exit node row through the one [SkyCardTemplate]
/// （定版 2027-01-01): left the region badge, full
/// never-truncated name and at most four summary fields
/// (region/city/source, tags, protocol + latency / jitter /
/// loss, score); right rail the selected check as status
/// control and the ⋯ detail entry (no ⓘ). Tappable for
/// selection; long-press also opens the detail.
class ExitNodeTile extends StatelessWidget {
  const ExitNodeTile({
    super.key,
    required this.node,
    required this.selected,
    this.onTap,
    this.onDetailTap,
    this.showScore = true,
  });

  final ExitNode node;
  final bool selected;
  final VoidCallback? onTap;

  /// ⋯ detail entry (and long-press): opens the node detail
  /// sheet without selecting, same contract as NodePickerRow.
  /// Hidden when null.
  final VoidCallback? onDetailTap;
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
          onLongPress: onDetailTap,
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
            child: SkyCardTemplate(
              title: node.name,
              titleWidget: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      node.name,
                      softWrap: true,
                      overflow: TextOverflow.visible,
                      style: AppText.of(context).body().copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.s6),
                    child: StatusDot(
                      color: context.palette.scoreColor(node.score),
                      size: 7,
                    ),
                  ),
                ],
              ),
              leading: RegionBadge(code: node.regionCode),
              // Attribute row under the title: 信息 / 标签 /
              // 协议芯片； summary keeps region/source,
              // metrics and score only — nothing twice.
              attributeRow: Wrap(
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
                  TagChip(label: node.protocol, mono: true),
                ],
              ),
              summary: <Widget>[
                // Region / city / source wraps in full: it
                // identifies the node, truncation could cut
                // the source name off.
                Text(
                  node.city.isEmpty
                      ? '${node.regionName} · ${node.sourceName}'
                      : '${node.regionName} · ${node.city} · ${node.sourceName}',
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
                ),
                // Protocol + metrics: jitter / loss join only
                // when the summary column is truly wide, so a
                // phone-width card never squeezes the name.
                LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final bool wide = constraints.maxWidth >= 420;
                    return Wrap(
                      spacing: AppSpacing.lg,
                      runSpacing: AppSpacing.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        _metric(
                          context,
                          '延迟',
                          node.latencyMs <= 0 ? '-' : '${node.latencyMs}',
                          'ms',
                          context.palette.latencyColor(node.latencyMs),
                        ),
                        if (wide) ...<Widget>[
                          _metric(
                            context,
                            '抖动',
                            '${node.jitterMs}',
                            'ms',
                            context.palette.textSecondary,
                          ),
                          _metric(
                            context,
                            '丢包',
                            node.lossPercent.toStringAsFixed(1),
                            '%',
                            context.palette.lossColor(node.lossPercent),
                          ),
                        ],
                      ],
                    );
                  },
                ),
                if (showScore) _scoreBadge(context),
              ],
              statusControl: Icon(
                selected ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 20,
                color: selected ? AppColors.accent : context.palette.textMuted,
              ),
              moreAction: onDetailTap == null
                  ? null
                  : SkyMoreActionsButton<void>(
                      key: ValueKey<String>('node-detail-${node.id}'),
                      tooltip: context.pick('查看节点详情', 'Node details'),
                      onPressed: onDetailTap,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _metric(BuildContext context, String label, String value, String unit,
      Color color) {
    // Min width, not a fixed 58px box with FittedBox shrink: a
    // long value (or 2x system text) grows the column at normal
    // size instead of scaling the digits back down unreadable.
    // Value + unit wrap (unit drops below) when the template's
    // left column is narrower than both at 2x, never overflow.
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 58),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Text(label, style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.s1),
          Wrap(
            spacing: AppSpacing.xxs,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: <Widget>[
              Text(
                value,
                style: AppText.of(context).mono(
                  size: 15,
                  color: color,
                  weight: FontWeight.w700,
                ),
              ),
              Text(unit, style: AppText.of(context).caption()),
            ],
          ),
        ],
      ),
    );
  }

  Widget _scoreBadge(BuildContext context) {
    final Color color = context.palette.scoreColor(node.score);
    // Min width + horizontal padding: the badge grows with the
    // score / text scale instead of FittedBox-shrinking both
    // lines back to unreadable inside a fixed 46px box.
    return Container(
      constraints: const BoxConstraints(minWidth: 46),
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.s5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '${node.score}',
            textAlign: TextAlign.center,
            style: AppText.of(context)
                .mono(size: 15, color: color, weight: FontWeight.w700),
          ),
          Text('评分', style: AppText.of(context).caption(color)),
        ],
      ),
    );
  }
}
