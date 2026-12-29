import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

/// One entry of the numbered module navigation (`01 仪表盘`, ...).
///
/// Wide layout uses the full row form in the left rail; the narrow
/// bottom bar uses [compact] (icon + label, number as a tiny caption).
class NumberedNavItem extends StatelessWidget {
  const NumberedNavItem({
    super.key,
    required this.number,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  /// Two-digit module number, e.g. `01`.
  final String number;
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return _buildCompact(context);
    }
    return _buildRail(context);
  }

  Widget _buildRail(BuildContext context) {
    final Color foreground =
        selected ? context.palette.textPrimary : context.palette.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xxs,
          ),
          child: Material(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.12)
                : AppColors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.s11,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: selected
                        ? AppColors.accent.withValues(alpha: 0.45)
                        : AppColors.transparent,
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Text(
                      number,
                      style: AppText.of(context).mono(
                        size: 12,
                        color: selected
                            ? AppColors.accent
                            : context.palette.textMuted,
                        weight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Icon(
                      icon,
                      size: 19,
                      color: selected
                          ? AppColors.accent
                          : context.palette.textMuted,
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(
                        label,
                        style: AppText.of(context).body(foreground).copyWith(
                              fontWeight:
                                  selected ? FontWeight.w600 : FontWeight.w400,
                            ),
                      ),
                    ),
                    if (selected)
                      Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: AppColors.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompact(BuildContext context) {
    final Color foreground =
        selected ? AppColors.accent : context.palette.textMuted;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        onTap: onTap,
        child: ExcludeSemantics(
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s14,
                      vertical: AppSpacing.s3,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? AppColors.accent.withValues(alpha: 0.14)
                          : AppColors.transparent,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Icon(icon, size: 20, color: foreground),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: AppType.labelSmall,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected
                          ? context.palette.textPrimary
                          : context.palette.textMuted,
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
