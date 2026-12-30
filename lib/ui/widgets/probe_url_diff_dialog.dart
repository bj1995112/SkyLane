/// Import probe-URL difference list （导入测速网址差异）.
///
/// When a subscription / strategy import produces pools whose
/// own [ExitPool.urltestUrl] differs from the global probe URL,
/// the engine reports them as pending diffs
/// (`EngineController.pendingPoolProbeUrlDiffs`, new-pool-ID
/// set difference). This dialog is the UI half: every differing
/// pool is listed and decided one by one — 覆盖 writes the
/// global URL into the pool, 跳过 keeps the pool's own URL.
/// Nothing is overwritten silently; dismissing the dialog
/// resolves every entry as 跳过 (kept as imported), so no
/// pending entry is left without a surface to decide it.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart' show PoolProbeUrlDiff;
import '../../app/l10n.dart';
import 'common_widgets.dart';

/// Shows the difference list for [diffs] (non-empty) and
/// resolves each entry through [onResolve] — overwrite=true
/// writes the global URL into the pool, false keeps its own.
/// Resolutions are applied when the user confirms with
/// 应用选择； dismissing (or 全部保留） resolves every entry as
/// skip. Returns the
/// pool ids the user chose to overwrite (empty when dismissed
/// or all skipped), so callers can mirror the choice into
/// subscription template records.
Future<Set<String>> showProbeUrlDiffDialog(
  BuildContext context, {
  required List<PoolProbeUrlDiff> diffs,
  required void Function(String poolId, {required bool overwrite}) onResolve,
}) async {
  if (diffs.isEmpty) return const <String>{};
  final Set<String>? overwritten = await showDialog<Set<String>>(
    context: context,
    builder: (BuildContext dialogContext) => _ProbeUrlDiffDialog(diffs: diffs),
  );
  final Set<String> chosen = overwritten ?? const <String>{};
  for (final PoolProbeUrlDiff diff in diffs) {
    onResolve(diff.poolId, overwrite: chosen.contains(diff.poolId));
  }
  return chosen;
}

class _ProbeUrlDiffDialog extends StatefulWidget {
  const _ProbeUrlDiffDialog({required this.diffs});

  final List<PoolProbeUrlDiff> diffs;

  @override
  State<_ProbeUrlDiffDialog> createState() => _ProbeUrlDiffDialogState();
}

class _ProbeUrlDiffDialogState extends State<_ProbeUrlDiffDialog> {
  /// Pool ids chosen for 覆盖； default 跳过 (keep the imported
  /// URL) so confirming without touching anything changes
  /// nothing.
  final Set<String> _overwrite = <String>{};

  @override
  Widget build(BuildContext context) {
    final String globalUrl = widget.diffs.first.globalUrl;
    return AlertDialog(
      title: Text(context.pick(
          '导入的测速网址与全局不同', 'Imported probe URLs differ from global')),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.pick(
                  '这次导入带来的出口池自带测速网址，和全局测速网址不一样。'
                      '逐个选：覆盖 = 把全局网址写进这个池；'
                      '跳过 = 保留池自己的网址，只测这个池时用它。',
                  'Pools from this import carry their own probe URL, '
                      'different from the global one. Decide per pool: '
                      'overwrite writes the global URL into the pool; '
                      'skip keeps the pool URL for that pool only.',
                ),
                style: AppText.of(context).bodySmall(),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '${context.pick('全局测速网址', 'Global probe URL')}：$globalUrl',
                style: AppText.of(context).caption(),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                children: <Widget>[
                  TextButton(
                    key: const ValueKey<String>('probe-diff-overwrite-all'),
                    onPressed: () => setState(() {
                      _overwrite
                        ..clear()
                        ..addAll(widget.diffs.map((d) => d.poolId));
                    }),
                    child: Text(context.pick('全部覆盖', 'Overwrite all')),
                  ),
                  TextButton(
                    key: const ValueKey<String>('probe-diff-skip-all'),
                    onPressed: () => setState(_overwrite.clear),
                    child: Text(context.pick('全部跳过', 'Skip all')),
                  ),
                ],
              ),
              for (final PoolProbeUrlDiff diff in widget.diffs) ...<Widget>[
                const Divider(height: AppSpacing.lg),
                Text(
                  diff.poolName,
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  '${context.pick('池网址', 'Pool URL')}：${diff.poolUrl}',
                  style: AppText.of(context).caption(),
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  children: <Widget>[
                    ChoiceChip(
                      key: ValueKey<String>(
                          'probe-diff-overwrite-${diff.poolId}'),
                      label: Text(context.pick('覆盖（写全局）', 'Overwrite')),
                      selected: _overwrite.contains(diff.poolId),
                      onSelected: (_) =>
                          setState(() => _overwrite.add(diff.poolId)),
                    ),
                    ChoiceChip(
                      key: ValueKey<String>('probe-diff-skip-${diff.poolId}'),
                      label: Text(context.pick('跳过（保留池网址）', 'Skip')),
                      selected: !_overwrite.contains(diff.poolId),
                      onSelected: (_) =>
                          setState(() => _overwrite.remove(diff.poolId)),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          key: const ValueKey<String>('probe-diff-dismiss'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.pick('全部保留', 'Keep all')),
        ),
        SkyPrimaryButton(
          key: const ValueKey<String>('probe-diff-apply'),
          label: context.pick('应用选择', 'Apply'),
          onPressed: () =>
              Navigator.of(context).pop(Set<String>.of(_overwrite)),
        ),
      ],
    );
  }
}
