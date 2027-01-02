import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'sky_card_template.dart';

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
          flex: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(context.tr(title), style: AppText.of(context).pageTitle()),
              const SizedBox(height: AppSpacing.xs),
              Text(context.tr(subtitle),
                  style: AppText.of(context).bodySmall()),
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[
          const SizedBox(width: AppSpacing.md),
          // Loose flex bounds the trailing slot so a long status
          // capsule can never push the row into overflow at
          // 320px / large text; the title keeps priority.
          // Align pins a narrow trailing to the right edge
          // instead of the flex slot's start.
          Flexible(
            child: Align(
              alignment: Alignment.topRight,
              heightFactor: 1,
              child: trailing!,
            ),
          ),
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
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s5),
      child: Row(
        children: <Widget>[
          Expanded(
              child: Text(context.tr(label),
                  style: AppText.of(context).bodySmall())),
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
                Text(context.tr(title), style: AppText.of(context).body()),
                if (subtitle != null)
                  Text(context.tr(subtitle!),
                      style: AppText.of(context).caption()),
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
        return Semantics(
          button: true,
          selected: isSelected,
          child: Material(
            color: isSelected
                ? AppColors.accent.withValues(alpha: 0.16)
                : context.palette.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: InkWell(
              onTap: () => onSelected(option),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: Container(
                // No alignment: an aligned Container expands to the
                // Wrap's full width, turning every chip into a giant
                // full-row pill (pool sort buttons stacked vertically).
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: isSelected
                        ? AppColors.accent.withValues(alpha: 0.6)
                        : context.palette.border,
                  ),
                ),
                child: ConstrainedBox(
                  // Min 44 touch target, but grow (not clip) when a
                  // long label wraps at large text sizes.
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                      child: Text(
                        context.tr(option),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(context)
                            .bodySmall(
                              isSelected
                                  ? context.palette.textPrimary
                                  : context.palette.textSecondary,
                            )
                            .copyWith(
                              fontWeight: isSelected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                      ),
                    ),
                  ),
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
    final String text = context.tr(label);
    // Long-label policy (shared with SegmentedCapsule): never
    // fold into a tall multi-line pill and never overflow the
    // row — cap the width and ellipsize on one line. The full
    // label stays available to screen readers. TagChip is a
    // passive label, not a tap target, so no 44px minimum.
    return Semantics(
      label: text,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Container(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm, vertical: AppSpacing.s3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: color.withValues(alpha: 0.4)),
            ),
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono
                  ? AppText.of(context)
                      .mono(size: 10.5, color: color, weight: FontWeight.w700)
                  : AppText.of(context)
                      .caption(color)
                      .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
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

/// Transient feedback helper: short confirmation toast.
///
/// Sits [AppSpacing.floatingNavClearance] (82) above the safe-area
/// bottom edge so it clears the floating bottom navigation
/// (70 tall + 10 gap) instead of sliding underneath it. The shell
/// Scaffold uses `extendBody`, so it does not lift snack bars above
/// the bar or the safe area for us — the margin has to carry both.
/// While the keyboard is up the bar is covered anyway and the
/// Scaffold already lifts the toast above the keyboard, so only a
/// small gap is kept then.
///
/// A new toast replaces any visible/queued one immediately
/// (no queue build-up, no duplicate stacking); re-showing the same
/// message simply restarts its 2400ms timer.
void showSkySnackBar(BuildContext context, String message) {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
  final double bottomMargin = keyboardUp
      ? AppSpacing.lg
      : AppSpacing.floatingNavClearance +
          MediaQuery.viewPaddingOf(context).bottom;
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      duration: AppMotion.toast,
      persist: false,
      behavior: SnackBarBehavior.floating,
      margin: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        bottomMargin,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.seg),
      ),
    ),
  );
}

/// Confirmation toast with a real 撤销 action, same floating
/// placement/style as the delete undo bars and a 6-second
/// window so the action is actually reachable.
void showSkyUndoSnackBar(
  BuildContext context,
  String message, {
  required VoidCallback onUndo,
}) {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
  final double bottomMargin = keyboardUp
      ? AppSpacing.lg
      : AppSpacing.floatingNavClearance +
          MediaQuery.viewPaddingOf(context).bottom;
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 6),
      persist: false, // action snackbars persist by default
      behavior: SnackBarBehavior.floating,
      margin: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        bottomMargin,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.seg),
      ),
      action: SnackBarAction(
        label: context.pick('撤销', 'Undo'),
        onPressed: onUndo,
      ),
    ),
  );
}

/// Shared primary action button: violet -> indigo -> cyan gradient
/// (135deg, [SkyPalette.primaryGradient]), onPrimary label (the
/// paired role, so inside a card whose appearance re-derives the
/// primary the label follows instead of stranding white text on
/// a lightened gradient), 13px corner.
/// Pass `onPressed: null` for the muted disabled state; [expand]
/// stretches it to the available width (drawer/footer actions).
class SkyPrimaryButton extends StatelessWidget {
  const SkyPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
    this.height = 50,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool expand;
  final double height;

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final bool enabled = onPressed != null;
    final BorderRadius radius = BorderRadius.circular(AppRadius.button);
    final Color foreground = enabled ? palette.onPrimary : palette.textMuted;
    // minHeight, not a fixed height: a long label (English /
    // large text / squeezed row) wraps and the button grows
    // instead of ellipsizing the action name.
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: expand ? double.infinity : 0,
        minHeight: height < 44 ? 44 : height,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: enabled ? palette.primaryGradient : null,
          color: enabled ? null : palette.surfaceElevated,
          borderRadius: radius,
          boxShadow: enabled
              ? <BoxShadow>[
                  BoxShadow(
                    color: palette.primarySolid.withValues(alpha: 0.28),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                    spreadRadius: -6,
                  ),
                ]
              : null,
        ),
        child: Material(
          color: AppColors.transparent,
          borderRadius: radius,
          child: InkWell(
            onTap: onPressed,
            borderRadius: radius,
            splashColor: palette.onPrimary.withValues(alpha: 0.18),
            highlightColor: palette.onPrimary.withValues(alpha: 0.08),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Icon(icon, size: 18, color: foreground),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Flexible(
                    child: Text(
                      context.tr(label),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: AppFonts.ui,
                        fontFamilyFallback: AppFonts.uiFallback,
                        fontSize: AppType.title,
                        fontWeight: FontWeight.w700,
                        color: foreground,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 全站共用「更多」按钮（定版：写汉字，不用 ⋯ 图标）：
/// 操作区里收纳其余操作的唯一入口样式——surfaceMuted
/// 胶囊底 + border 描边 + 「更多」文字。高度与卡片
/// 功能区槽高一致（[SkyCardTemplate.railSlotMaxHeight]），
/// 不撑高卡片。两种用法二选一：
///  * 菜单式：传 [itemBuilder] + [onSelected]（PopupMenu）；
///  * 回调式：传 [onPressed]（调用方自己开菜单/抽屉）。
/// [compact] 只给行内空间被挤压的条目行（节点行）：
/// 横向内边距收窄，文字与样式不变。
class SkyMoreActionsButton<T> extends StatelessWidget {
  const SkyMoreActionsButton({
    super.key,
    required this.tooltip,
    this.itemBuilder,
    this.onSelected,
    this.onPressed,
    this.compact = false,
  }) : assert(
          (itemBuilder == null) != (onPressed == null),
          'pass itemBuilder (menu) or onPressed (callback), not both',
        );

  final String tooltip;
  final PopupMenuItemBuilder<T>? itemBuilder;
  final PopupMenuItemSelected<T>? onSelected;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final Widget pill = Container(
      height: SkyCardTemplate.railSlotMaxHeight,
      padding: EdgeInsets.symmetric(
          horizontal: compact ? AppSpacing.sm : AppSpacing.s10),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: palette.border),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          context.pick('更多', 'More'),
          maxLines: 1,
          softWrap: false,
          style: AppText.of(context).caption().copyWith(
                fontWeight: FontWeight.w700,
                color: palette.textSecondary,
              ),
        ),
      ),
    );
    if (itemBuilder != null) {
      return PopupMenuButton<T>(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        constraints:
            const BoxConstraints(minHeight: SkyCardTemplate.railSlotMaxHeight),
        onSelected: onSelected,
        itemBuilder: itemBuilder!,
        child: pill,
      );
    }
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: AppColors.transparent,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: pill,
          ),
        ),
      ),
    );
  }
}

/// Shared empty state: centred icon disc, title, explanation and an
/// optional primary action button ([actionLabel] + [onAction]) that
/// guides the user to the fix (import, connect, create...).
class SkyEmptyState extends StatelessWidget {
  const SkyEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
    this.actionIcon,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData? actionIcon;

  @override
  Widget build(BuildContext context) {
    // Compact: an empty state should explain + offer the next
    // action without eating half the screen in blank space.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: context.palette.surface,
              shape: BoxShape.circle,
              border: Border.all(color: context.palette.border),
            ),
            child: Icon(
              icon,
              size: 26,
              color: context.palette.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            context.tr(title),
            textAlign: TextAlign.center,
            style: AppText.of(context).sectionTitle().copyWith(
                  fontSize: AppType.subtitle,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
            child: Text(
              context.tr(subtitle),
              textAlign: TextAlign.center,
              style: AppText.of(context)
                  .bodySmall()
                  .copyWith(fontSize: AppType.bodyCompact, height: 1.5),
            ),
          ),
          if (actionLabel != null) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            SkyPrimaryButton(
              label: actionLabel!,
              icon: actionIcon,
              onPressed: onAction,
            ),
          ],
        ],
      ),
    );
  }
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
/// Options are translated internally via [SkyL10n.tr]; a trailing
/// count suffix (`订阅 · 3`) keeps its number and translates only
/// the label part, so callers keep passing Chinese keys.
class SegmentedCapsule extends StatelessWidget {
  const SegmentedCapsule({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.segmentHorizontalPadding = AppSpacing.xs,
    this.flexes,
  });

  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelected;

  /// Horizontal padding inside each segment. Five-segment
  /// controls （池模式一行五档） tighten this so the longest
  /// label stays whole on phone width.
  final double segmentHorizontalPadding;

  /// Per-segment width weights; null keeps segments equal.
  /// 池模式一行五档 passes label-width weights so 自动/智能/
  /// 手动 take less room than 故障转移/负载均衡 and every
  /// label stays whole inside a phone-width card.
  final List<int>? flexes;

  String _labelOf(BuildContext context, String option) {
    final int sep = option.lastIndexOf(' · ');
    if (sep > 0) {
      final String suffix = option.substring(sep + 3);
      if (int.tryParse(suffix) != null) {
        return '${context.tr(option.substring(0, sep))} · $suffix';
      }
    }
    return context.tr(option);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.xs),
      decoration: BoxDecoration(
        color: context.palette.capsuleTrack,
        borderRadius: BorderRadius.circular(AppRadius.seg),
      ),
      // IntrinsicHeight + stretch keeps every segment the same
      // height when one long label wraps to a second line.
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: options.asMap().entries.map((MapEntry<int, String> entry) {
            final String option = entry.value;
            final bool isSelected = option == selected;
            final String label = _labelOf(context, option);
            return Expanded(
              flex: flexes != null && entry.key < flexes!.length
                  ? flexes![entry.key]
                  : 1,
              child: Semantics(
                button: true,
                selected: isSelected,
                child: Material(
                  color: isSelected
                      ? context.palette.capsuleSelected
                      : AppColors.transparent,
                  borderRadius: BorderRadius.circular(AppRadius.segButton),
                  child: InkWell(
                    onTap: () => onSelected(option),
                    borderRadius: BorderRadius.circular(AppRadius.segButton),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      alignment: Alignment.center,
                      padding: EdgeInsets.symmetric(
                        horizontal: segmentHorizontalPadding,
                        vertical: AppSpacing.sm,
                      ),
                      // Long labels wrap to a second line instead of
                      // ellipsizing away the count suffix (e.g.
                      // "Destinations 123" at 320px / 2x text);
                      // ellipsis only past two lines.
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(context)
                            .body(
                          isSelected
                              ? context.palette.capsuleSelectedText
                              : context.palette.textSecondary,
                        )
                            .copyWith(
                          fontSize: AppType.bodyCompact,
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
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}

/// The one pool-mode selector, shared by the expanded pool
/// card and the pool editor sheet (same entry, different
/// pages — one control, one order): 自动 / 智能 / 手动 /
/// 故障转移 / 负载均衡 in one row, segment widths allocated
/// by measured label width （两字档窄、四字档宽） with tight
/// segment padding so every label stays whole at phone card
/// width. Only when the measured labels truly cannot all
/// stay whole in one row — narrow screen, large text scale,
/// or long English labels — does it fall back to 3 + 2 rows
/// instead of wrapping or ellipsizing a label.
class PoolModeSegmentsControl extends StatelessWidget {
  const PoolModeSegmentsControl({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  static const List<String> options = <String>[
    '自动',
    '智能',
    '手动',
    '故障转移',
    '负载均衡',
  ];

  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextStyle labelStyle = AppText.of(context).body().copyWith(
              fontSize: AppType.bodyCompact,
              fontWeight: FontWeight.w600,
            );
        final List<double> labelWidths = <double>[];
        for (final String option in options) {
          final TextPainter painter = TextPainter(
            text: TextSpan(text: context.tr(option), style: labelStyle),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          labelWidths.add(painter.width);
          painter.dispose();
        }
        // Track padding (xs both sides) + every label whole
        // plus its xxs segment padding.
        final double oneRowWidth = AppSpacing.xs * 2 +
            labelWidths.fold<double>(
                0, (double sum, double w) => sum + w + AppSpacing.xxs * 2);
        if (constraints.maxWidth >= oneRowWidth) {
          return SegmentedCapsule(
            options: options,
            selected: selected,
            onSelected: onSelected,
            segmentHorizontalPadding: AppSpacing.xxs,
            flexes: <int>[
              for (final double w in labelWidths) (w + AppSpacing.md).round(),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SegmentedCapsule(
              options: options.sublist(0, 3),
              selected: selected,
              onSelected: onSelected,
            ),
            const SizedBox(height: AppSpacing.xs),
            SegmentedCapsule(
              options: options.sublist(3),
              selected: selected,
              onSelected: onSelected,
            ),
          ],
        );
      },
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
