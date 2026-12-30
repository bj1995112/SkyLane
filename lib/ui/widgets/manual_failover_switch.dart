import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/app_store.dart';

/// The one global 手动故障切换 switch row, shared verbatim by the
/// surfaces that edit it — 首页出口卡手动区、代理池展开面板手动区、
/// 设置测速区. (规则编辑只显示状态一句，不再放开关；改开关去设置
/// 或出口池面板。) Every surface wires
/// [value] / [onChanged] to the same
/// [AppSettings.manualFailoverEnabled] field, so flipping it
/// anywhere flips it everywhere (same persisted field, default
/// on, old data defaults on).
///
/// Copy is the unified manual-mode wording: manual pins are not
/// probed on a timer and never move for latency; with the switch
/// on, a confirmed fault verifies same-pool candidates and moves
/// the pin to a faster available one (staying put when none is
/// available) and stays manual; with it off, a dead manual node
/// stays pinned. It must not promise the fastest member of the
/// whole pool: only a bounded candidate set is verified.
class ManualFailoverSwitchRow extends StatelessWidget {
  const ManualFailoverSwitchRow({
    super.key,
    required this.value,
    required this.onChanged,
    this.event,
    this.subtitle,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  /// Latest confirmed fault switch for this surface's pin, shown
  /// under the switch so the move is explained where it happened.
  final ManualFailoverEvent? event;

  /// Surface-specific scope line replacing the full explanation
  /// where the manual-mode note is already shown on the same
  /// screen (avoids repeating the same explanation twice).
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final ManualFailoverEvent? latest = event;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          toggled: value,
          label: context.pick('全局手动故障切换', 'Global manual fault switching'),
          child: InkWell(
            key: const ValueKey<String>('manual-failover-switch'),
            onTap: () => onChanged(!value),
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          context.pick(
                              '全局手动故障切换', 'Global manual fault switching'),
                          style: AppText.of(context)
                              .body(context.palette.textPrimary)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          subtitle ??
                              (value
                                  ? context.pick(
                                      '手动固定不定期测速、不因延迟切换；确认故障后'
                                          '在同池候选中验证并切到可用较快节点'
                                          '（无可用则保持），仍为手动',
                                      'Manual pins are not probed on a timer '
                                          'and never move for latency; a '
                                          'confirmed fault verifies same-pool '
                                          'candidates and switches to a faster '
                                          'available one (staying put if none), '
                                          'still manual',
                                    )
                                  : context.pick(
                                      '已关：手动节点确认故障也不自动切换，'
                                          '固定不动直到手动改节点',
                                      'Off: a manual node stays pinned even '
                                          'after a confirmed fault, until you '
                                          'move it yourself',
                                    )),
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Switch(
                    value: value,
                    onChanged: onChanged,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (latest != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            latest.describe(english: context.l10n.isEnglish),
            key: const ValueKey<String>('manual-failover-event'),
            style: AppText.of(context)
                .caption(context.palette.accentCyan)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ],
    );
  }
}

/// Unified manual-mode note shared by the mode descriptions
/// （首页出口卡 / 代理池展开面板 / 池编辑器）: manual = pinned, no
/// periodic probing, no latency switching; a confirmed fault
/// switches only while the global switch is on.
String manualModeNote(BuildContext context, {required bool failoverEnabled}) {
  return failoverEnabled
      ? context.pick(
          '手动：固定所选节点，不定期测速、不因延迟切换；确认故障后'
              '在同池候选中验证并切到可用较快节点（无可用则保持），仍为手动。',
          'Manual: pinned to the chosen node, no periodic probing '
              'and no latency switching; a confirmed fault verifies '
              'same-pool candidates and switches to a faster available '
              'one (staying put if none), still manual.',
        )
      : context.pick(
          '手动：固定所选节点，不定期测速、不因延迟切换；手动故障切换'
              '已关，确认故障也不自动切换。',
          'Manual: pinned to the chosen node, no periodic probing '
              'and no latency switching; manual fault switching is '
              'off, so a confirmed fault does not switch either.',
        );
}
