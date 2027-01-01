import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import 'sky_card_template.dart';

/// Thin legacy wrapper over the standard card template
/// ([SkyCardTemplate]): hairline shell + left information /
/// right function column. New cards use [SkyCardTemplate]
/// directly inside their own shell; this keeps the existing
/// callers （测速 / 出口风险 / STUN 面板 / 首页空状态） on the
/// same template without changing their API — [trailing] is
/// the card's one primary action, [subtitle] its summary,
/// [accentColor] the accent bar left of the title.
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    this.padding = const EdgeInsets.all(AppSpacing.cardPadding),
    this.accentColor,
  });

  final Widget child;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  /// When set, a short accent bar is drawn left of the title.
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: context.palette.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Padding(
        padding: padding,
        child: SkyCardTemplate(
          title: title ?? '',
          // No title: the content itself is the left
          // information and spreads full width (empty-home
          // card), so no empty title row is rendered.
          titleWidget: title == null ? const SizedBox.shrink() : null,
          summary: <Widget>[
            if (subtitle != null) Text(subtitle!),
          ],
          leading: accentColor == null || title == null
              ? null
              : Container(
                  width: 3,
                  height: 18,
                  margin: const EdgeInsets.only(top: AppSpacing.xxs),
                  decoration: BoxDecoration(
                    color: accentColor,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
          primaryAction: trailing,
          child: child,
        ),
      ),
    );
  }
}
