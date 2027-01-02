import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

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
