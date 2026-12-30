import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';

/// Scrolls the row carrying [key] to the upper third of its
/// scrollable viewport. Returns false when the row is not built
/// yet (caller expands paging / clears filters, then retries on
/// the next frame). Reduced motion jumps instead of animating.
Future<bool> scrollRowIntoView(
  BuildContext context,
  GlobalKey key,
) async {
  final BuildContext? rowContext = key.currentContext;
  if (rowContext == null) return false;
  await Scrollable.ensureVisible(
    rowContext,
    alignment: 0.33,
    duration: context.reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 350),
    curve: Curves.easeOutCubic,
  );
  return true;
}

/// Locate-current highlight: a foreground outline + glow drawn
/// over the row. Foreground decoration never changes layout, so
/// the row does not jump when the highlight appears or fades.
class LocateGlow extends StatelessWidget {
  const LocateGlow({
    super.key,
    required this.highlighted,
    required this.child,
  });

  final bool highlighted;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Color accent = context.palette.primarySolid;
    return AnimatedContainer(
      duration: context.reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 250),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(
          color: highlighted ? accent : AppColors.transparent,
          width: 2,
        ),
        boxShadow: highlighted
            ? <BoxShadow>[
                BoxShadow(
                  color: accent.withValues(alpha: 0.35),
                  blurRadius: 14,
                  spreadRadius: 1,
                ),
              ]
            : const <BoxShadow>[],
      ),
      child: child,
    );
  }
}

/// Compact summary capsule that opens a filter/sort drawer:
/// `全部 · 延迟评分 ▾`. Non-default state is emphasised so the
/// current view is readable at a glance without the old row of
/// filter capsules.
class SummaryCapsule extends StatelessWidget {
  const SummaryCapsule({
    super.key,
    required this.label,
    required this.emphasised,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool emphasised;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final Color fg = emphasised
        ? context.palette.capsuleSelectedText
        : context.palette.textSecondary;
    return Material(
      color: emphasised
          ? context.palette.capsuleSelected
          : context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          // Bounded so a long label wraps inside the capsule
          // instead of overflowing its row at 320px / 2x text.
          constraints: const BoxConstraints(minHeight: 44, maxWidth: 190),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: emphasised
                  ? context.palette.capsuleSelected
                  : context.palette.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: 15, color: fg),
                const SizedBox(width: AppSpacing.xs),
              ],
              Flexible(
                child: Text(
                  label,
                  style: AppText.of(context)
                      .bodySmall(fg)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Icon(Icons.expand_more, size: 15, color: fg),
            ],
          ),
        ),
      ),
    );
  }
}

/// One selectable row inside a filter/sort drawer. Tapping
/// applies immediately; the drawer stays open so two settings
/// can be changed in one visit.
class DrawerOptionTile extends StatelessWidget {
  const DrawerOptionTile({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? context.palette.primarySolid.withValues(alpha: 0.10)
          : AppColors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      label,
                      style: AppText.of(context).body().copyWith(
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                          ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontSize: AppType.bodyCompact),
                      ),
                  ],
                ),
              ),
              if (selected)
                Icon(
                  Icons.check,
                  size: 18,
                  color: context.palette.primarySolid,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom drawer shell for filter/sort pickers: drag handle,
/// title, scrollable option sections, optional footer note.
Future<void> showFilterDrawer(
  BuildContext context, {
  required String title,
  required List<Widget> Function(BuildContext context) sections,
  String? footerNote,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.cardPadding,
              AppSpacing.s10,
              AppSpacing.cardPadding,
              AppSpacing.xl,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                      color: sheetContext.palette.borderStrong,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  sheetContext.tr(title),
                  style: AppText.of(sheetContext)
                      .pageTitle()
                      .copyWith(fontSize: AppType.metricLarge),
                ),
                const SizedBox(height: AppSpacing.md),
                ...sections(sheetContext),
                if (footerNote != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.star_border_rounded,
                        size: 14,
                        color: sheetContext.palette.textSecondary,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          footerNote,
                          style: AppText.of(sheetContext).caption(),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                Center(
                  child: TextButton(
                    style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: Text(
                      sheetContext.tr('完成'),
                      style: AppText.of(sheetContext)
                          .body(sheetContext.palette.textSecondary),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Section heading inside a filter drawer.
class DrawerSectionLabel extends StatelessWidget {
  const DrawerSectionLabel(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.sm,
        bottom: AppSpacing.xs,
      ),
      child: Text(
        context.tr(label),
        style: AppText.of(context).caption().copyWith(
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}
