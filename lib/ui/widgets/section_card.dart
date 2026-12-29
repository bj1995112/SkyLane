import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

/// Layered content card: hairline border, slightly raised surface,
/// optional header row (title / subtitle / trailing action).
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (title != null) ...<Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (accentColor != null) ...<Widget>[
                    Container(
                      width: 3,
                      height: 18,
                      margin: const EdgeInsets.only(top: AppSpacing.xxs),
                      decoration: BoxDecoration(
                        color: accentColor,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          title!,
                          style: AppText.of(context).sectionTitle().copyWith(
                              fontSize: AppType.subtitle,
                              fontWeight: FontWeight.w700),
                        ),
                        if (subtitle != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.s3),
                          Text(
                            subtitle!,
                            style: AppText.of(context)
                                .bodySmall()
                                .copyWith(fontSize: AppType.bodyCompact),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // Loose flex bounds the trailing slot (as in
                  // PageHeader) so a wide action can never push
                  // the title column into overflow; title and
                  // subtitle wrap in full, never ellipsize.
                  // Align pins a narrow action (info / refresh /
                  // expand toggle) to the card's right edge
                  // instead of the flex slot's start (mid-card).
                  if (trailing != null)
                    Flexible(
                      child: Align(
                        alignment: Alignment.topRight,
                        heightFactor: 1,
                        child: trailing!,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            child,
          ],
        ),
      ),
    );
  }
}
