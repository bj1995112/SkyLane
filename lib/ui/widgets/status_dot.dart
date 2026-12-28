import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

/// Small coloured state dot with a soft glow (connected / healthy /
/// warning / offline). Optionally paired with a label via [StatusLabel].
class StatusDot extends StatelessWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.size = 9,
    this.glow = true,
  });

  final Color color;
  final double size;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: glow
            ? <BoxShadow>[
                BoxShadow(
                  color: color.withValues(alpha: 0.55),
                  blurRadius: 8,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
    );
  }
}

/// Status dot + text label, e.g. `● 已连接`.
class StatusLabel extends StatelessWidget {
  const StatusLabel({
    super.key,
    required this.color,
    required this.label,
    this.textColor,
  });

  final Color color;
  final String label;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        StatusDot(color: color),
        const SizedBox(width: AppSpacing.sm),
        Text(
          label,
          style: AppText.of(context)
              .bodySmall(textColor ?? context.palette.textPrimary)
              .copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
