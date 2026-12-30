/// Shared probe-URL input: 设置全局测速网址 and 编辑出口池
/// 本池测速网址 are the same field — same preset dropdown
/// (candidates收进输入框右侧), same validation wording. Only
/// the save semantics differ and stay with the host: settings
/// tests-through-exit then saves globally; the pool editor
/// tests through that pool on whole-pool save, empty follows
/// global. Picking a preset only fills the draft.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';

/// Candidate probe URLs. Only https 204 endpoints: the former
/// msftconnecttest preset was written https (the real service
/// is http-only and answers empty over https) and
/// captive.apple answered direct but not through nodes, so
/// both saved fine and then failed every pool sweep. Plain
/// http is also excluded — a middlebox page can fake it.
const List<String> kProbeUrlPresets = <String>[
  'https://www.gstatic.com/generate_204',
  'https://www.google.com/generate_204',
  'https://connectivitycheck.gstatic.com/generate_204',
];

class ProbeUrlField extends StatelessWidget {
  const ProbeUrlField({
    super.key,
    required this.controller,
    required this.fieldKey,
    required this.presetsKey,
    this.label,
    this.hint,
    this.errorText,
    this.enabled = true,
    this.onChanged,
    this.onSubmitted,
    this.onPresetSelected,
  });

  final TextEditingController controller;
  final Key fieldKey;
  final Key presetsKey;
  final String? label;
  final String? hint;
  final String? errorText;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Extra host reaction to a preset pick (clear status etc.);
  /// the field text is already filled when this runs.
  final VoidCallback? onPresetSelected;

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: fieldKey,
      controller: controller,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enabled: enabled,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        hintText: hint,
        prefixIcon: label == null
            ? null
            : Icon(Icons.speed_outlined,
                size: 18, color: context.palette.textMuted),
        errorText: errorText,
        border: const OutlineInputBorder(),
        suffixIcon: PopupMenuButton<String>(
          key: presetsKey,
          tooltip: context.pick('候选网址', 'Preset URLs'),
          icon: const Icon(Icons.arrow_drop_down),
          enabled: enabled,
          onSelected: (String url) {
            controller.text = url;
            onChanged?.call(url);
            onPresetSelected?.call();
          },
          itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
            for (final String url in kProbeUrlPresets)
              PopupMenuItem<String>(
                value: url,
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 24,
                      child: controller.text.trim() == url
                          ? const Icon(Icons.check, size: 18)
                          : null,
                    ),
                    Expanded(child: Text(url)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
