/// Scene-switch residue notice （切换场景时旧模板规则怎么处理）.
///
/// Switching scene templates used to leave the old template's
/// rules (and their dedicated pools) behind in the new scene,
/// because rules carry no source marker. The core now stamps
/// template rules/pools ([FlowPolicy.sourceTemplateId] /
/// [FlowPolicy.sourceModified]) and classifies a switch in
/// [SceneSwitchPreview]: untouched old-template rules are
/// cancelled with the switch (dedicated pools stashed),
/// old-template rules the user edited are kept by default and
/// become the user's own rules unless the user picks "cancel
/// with the old template" here, and unmarked rules (user-created
/// or pre-marker stock data) count as user rules and are never
/// cancelled. This file is only the UI half: it renders the
/// core preview counts/names verbatim — never re-derives the
/// classification, which would disagree with the core on stock
/// unmarked rules — and maps the user's pick onto the core
/// [ModifiedRulesChoice] the apply call takes.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../core/presets.dart' show ModifiedRulesChoice, SceneSwitchPreview;

/// What happens to old-template rules the user edited when the
/// scene switches. Default is [keepAsUser]: an edit is the
/// user's own work and must not vanish with the template.
enum ModifiedTemplateRuleChoice {
  /// Keep them; they stop belonging to the old template and
  /// become the user's own rules in the new scene.
  keepAsUser,

  /// Cancel them together with the untouched old-template
  /// rules; the new scene starts clean.
  cancelWithTemplate,
}

/// The core choice this UI pick applies as: keep-as-user maps
/// straight across, cancel-with-template is the core's
/// [ModifiedRulesChoice.discard] (cancelled when the target
/// does not contain the rule, reset to the target's version
/// when it does).
extension ModifiedTemplateRuleChoiceCore on ModifiedTemplateRuleChoice {
  ModifiedRulesChoice get coreChoice => switch (this) {
        ModifiedTemplateRuleChoice.keepAsUser => ModifiedRulesChoice.keepAsUser,
        ModifiedTemplateRuleChoice.cancelWithTemplate =>
          ModifiedRulesChoice.discard,
      };
}

/// Whether a core [SceneSwitchPreview] has old-template residue
/// worth showing the notice for.
extension SceneSwitchPreviewResidue on SceneSwitchPreview {
  bool get hasResidue => cancelled.isNotEmpty || modified.isNotEmpty;
}

/// The residue block shown inside the existing scene preview /
/// mode-switch confirmation — no new entry point. Counts and
/// rule names in plain words; the edited rules get one
/// two-way choice, defaulting to keep-as-user. The parent
/// reads the choice back through [onChoiceChanged] (fired
/// only on change; the initial value is [initialChoice]).
class SceneSwitchResidueNotice extends StatefulWidget {
  const SceneSwitchResidueNotice({
    super.key,
    required this.preview,
    required this.oldSceneName,
    this.userRulesKept = true,
    this.initialChoice = ModifiedTemplateRuleChoice.keepAsUser,
    this.onChoiceChanged,
  });

  /// Core classification for this switch; counts and names
  /// shown are [SceneSwitchPreview.cancelled] /
  /// [SceneSwitchPreview.modified] verbatim.
  final SceneSwitchPreview preview;

  /// Name of the scene being left, for the plain-words copy.
  final String oldSceneName;

  /// Whether rules the user created from scratch survive this
  /// switch (built-in scene merge) or the target applies
  /// exactly as saved (user scene / subscription template).
  /// Only the reassurance line differs.
  final bool userRulesKept;

  final ModifiedTemplateRuleChoice initialChoice;
  final ValueChanged<ModifiedTemplateRuleChoice>? onChoiceChanged;

  @override
  State<SceneSwitchResidueNotice> createState() =>
      _SceneSwitchResidueNoticeState();
}

class _SceneSwitchResidueNoticeState extends State<SceneSwitchResidueNotice> {
  late ModifiedTemplateRuleChoice _choice = widget.initialChoice;

  void _pick(ModifiedTemplateRuleChoice choice) {
    if (choice == _choice) return;
    setState(() => _choice = choice);
    widget.onChoiceChanged?.call(choice);
  }

  String _names(List<FlowPolicy> policies) =>
      policies.map((FlowPolicy p) => '「${p.name}」').join('、');

  @override
  Widget build(BuildContext context) {
    final SceneSwitchPreview residue = widget.preview;
    if (!residue.hasResidue) return const SizedBox.shrink();
    final AppText text = AppText.of(context);
    return Container(
      key: const ValueKey<String>('scene-residue-notice'),
      padding: const EdgeInsets.all(AppSpacing.s14),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick(
              '旧场景「${widget.oldSceneName}」的规则怎么处理',
              'Rules from the old scene "${widget.oldSceneName}"',
            ),
            style: text.bodySmall().copyWith(fontWeight: FontWeight.w700),
          ),
          if (residue.cancelled.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.pick(
                '将取消 ${residue.cancelled.length} 条旧模板规则'
                    '（没改过的）：${_names(residue.cancelled)}。'
                    '它们专属的出口池也会一起收起，不会留在新场景里；切回旧场景时恢复。',
                '${residue.cancelled.length} untouched old-template '
                    'rule(s) will be cancelled: '
                    '${_names(residue.cancelled)}. Their dedicated '
                    'pools are put away too and restored if you '
                    'switch back.',
              ),
              style: text.bodySmall(),
            ),
          ],
          if (residue.modified.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.pick(
                '有 ${residue.modified.length} 条你改过的旧模板规则：'
                    '${_names(residue.modified)}。选下面一种处理方式：',
                '${residue.modified.length} old-template rule(s) you edited: '
                    '${_names(residue.modified)}. Pick what happens '
                    'to them:',
              ),
              style: text.bodySmall(),
            ),
            const SizedBox(height: AppSpacing.xs),
            _choiceRow(
              context,
              keyName: 'scene-residue-keep-modified',
              value: ModifiedTemplateRuleChoice.keepAsUser,
              title: context.pick(
                '保留，变成我的规则（推荐）',
                'Keep as my own rules (recommended)',
              ),
              subtitle: context.pick(
                '切换后继续生效，不再算旧模板的，下次切换也不会被取消。',
                'They keep working after the switch, stop belonging '
                    'to the old template, and survive later switches.',
              ),
            ),
            _choiceRow(
              context,
              keyName: 'scene-residue-cancel-modified',
              value: ModifiedTemplateRuleChoice.cancelWithTemplate,
              title: context.pick(
                '跟旧模板一起取消',
                'Cancel with the old template',
              ),
              subtitle: context.pick(
                '切换后不再生效，新场景干干净净从模板开始。',
                'They stop applying after the switch; the new scene '
                    'starts clean from its template.',
              ),
            ),
          ],
          if (widget.userRulesKept) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.pick(
                '你自己新建的规则不受影响，会继续保留。',
                'Rules you created yourself are unaffected and stay.',
              ),
              style: text.caption(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _choiceRow(
    BuildContext context, {
    required String keyName,
    required ModifiedTemplateRuleChoice value,
    required String title,
    required String subtitle,
  }) {
    final AppText text = AppText.of(context);
    final bool selected = _choice == value;
    return InkWell(
      key: ValueKey<String>(keyName),
      onTap: () => _pick(value),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 20,
              color: selected
                  ? context.palette.primarySolid
                  : context.palette.textMuted,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style:
                        text.bodySmall().copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(subtitle, style: text.caption()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Subscription rules/groups block shown inside the existing
/// template-switch confirmation when the current profile has
/// subscription assets the target template does not own:
/// retain (default preselect, remembered) / stash together,
/// plus a clear button that only arms the clear after a
/// second confirmation reporting the counts — applying the
/// switch is what actually clears, cancelling changes
/// nothing, and re-importing the subscription restores
/// them. Self-built rules are never affected.
class SubscriptionAssetNotice extends StatefulWidget {
  const SubscriptionAssetNotice({
    super.key,
    required this.ruleCount,
    required this.poolCount,
    this.initialChoice = SubscriptionAssetChoice.retain,
    this.onChoiceChanged,
  });

  /// Subscription rules / groups at stake, live + stashed.
  final int ruleCount;
  final int poolCount;

  /// Remembered preselect (retain unless the user last
  /// picked stash); clear is never preselected.
  final SubscriptionAssetChoice initialChoice;
  final ValueChanged<SubscriptionAssetChoice>? onChoiceChanged;

  @override
  State<SubscriptionAssetNotice> createState() =>
      _SubscriptionAssetNoticeState();
}

class _SubscriptionAssetNoticeState extends State<SubscriptionAssetNotice> {
  late SubscriptionAssetChoice _choice =
      widget.initialChoice == SubscriptionAssetChoice.clear
          ? SubscriptionAssetChoice.retain
          : widget.initialChoice;

  void _pick(SubscriptionAssetChoice choice) {
    if (choice == _choice) return;
    setState(() => _choice = choice);
    widget.onChoiceChanged?.call(choice);
  }

  Future<void> _confirmClear() async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        key: const ValueKey<String>('subscription-clear-confirm'),
        title: Text(
          context.pick('清除订阅规则与分组？', 'Clear subscription rules and groups?'),
        ),
        content: Text(
          context.pick(
            '将清除 ${widget.ruleCount} 条订阅规则和 ${widget.poolCount} 个订阅分组'
                '（含已收起的）。点「应用/切换」后才真正清除，取消切换不会有任何变化；'
                '清除后重新导入订阅可以恢复。自建规则不受影响，'
                '被自建规则引用的订阅分组会转成自建池保留。',
            '${widget.ruleCount} subscription rule(s) and '
                '${widget.poolCount} subscription group(s), including '
                'stashed ones, will be cleared. Clearing happens only '
                'when you apply the switch; cancelling changes nothing, '
                'and re-importing the subscription restores them. '
                'Self-built rules are unaffected, and a group a '
                'self-built rule uses becomes a self-built pool.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          TextButton(
            key: const ValueKey<String>('subscription-clear-confirm-ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: context.palette.danger,
            ),
            child: Text(context.pick('清除', 'Clear')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) _pick(SubscriptionAssetChoice.clear);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.ruleCount == 0 && widget.poolCount == 0) {
      return const SizedBox.shrink();
    }
    final AppText text = AppText.of(context);
    return Container(
      key: const ValueKey<String>('subscription-asset-notice'),
      padding: const EdgeInsets.all(AppSpacing.s14),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick('订阅规则与分组怎么处理', 'Subscription rules and groups'),
            style: text.bodySmall().copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.pick(
              '当前有 ${widget.ruleCount} 条订阅规则、${widget.poolCount} 个订阅分组'
                  '（含已收起的）。你自己新建的规则不受影响。',
              'There are ${widget.ruleCount} subscription rule(s) and '
                  '${widget.poolCount} subscription group(s), including '
                  'stashed ones. Rules you created yourself are '
                  'unaffected.',
            ),
            style: text.bodySmall(),
          ),
          const SizedBox(height: AppSpacing.xs),
          _choiceRow(
            context,
            keyName: 'subscription-asset-retain',
            value: SubscriptionAssetChoice.retain,
            title: context.pick(
              '保留订阅规则与分组',
              'Keep subscription rules and groups',
            ),
            subtitle: context.pick(
              '切换后继续生效，仍算订阅的；下次切换还会再问。',
              'They keep working after the switch and stay '
                  'subscription assets.',
            ),
          ),
          _choiceRow(
            context,
            keyName: 'subscription-asset-stash',
            value: SubscriptionAssetChoice.stash,
            title: context.pick('一起收起', 'Put them away together'),
            subtitle: context.pick(
              '暂时收起、不生效也不显示；切回订阅模板时自动恢复。'
                  '被自建规则引用的订阅分组会保留。',
              'Stashed and inactive for now; restored automatically '
                  'when you switch back to the subscription template. '
                  'A group a self-built rule uses stays.',
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (_choice == SubscriptionAssetChoice.clear)
            Text(
              context.pick(
                '已选择清除：应用/切换后清除 ${widget.ruleCount} 条订阅规则和 '
                    '${widget.poolCount} 个订阅分组，取消切换不变。',
                'Clear armed: applying clears ${widget.ruleCount} '
                    'rule(s) and ${widget.poolCount} group(s); '
                    'cancelling changes nothing.',
              ),
              key: const ValueKey<String>('subscription-asset-clear-armed'),
              style: text.bodySmall().copyWith(
                    color: context.palette.danger,
                    fontWeight: FontWeight.w600,
                  ),
            )
          else
            OutlinedButton.icon(
              key: const ValueKey<String>('subscription-asset-clear'),
              onPressed: _confirmClear,
              icon: const Icon(Icons.delete_outline, size: 16),
              label: Text(
                context.pick(
                  '清除订阅规则与分组',
                  'Clear subscription rules and groups',
                ),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: context.palette.danger,
              ),
            ),
        ],
      ),
    );
  }

  Widget _choiceRow(
    BuildContext context, {
    required String keyName,
    required SubscriptionAssetChoice value,
    required String title,
    required String subtitle,
  }) {
    final AppText text = AppText.of(context);
    final bool selected = _choice == value;
    return InkWell(
      key: ValueKey<String>(keyName),
      onTap: () => _pick(value),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 20,
              color: selected
                  ? context.palette.primarySolid
                  : context.palette.textMuted,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: text.bodySmall().copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  Text(subtitle, style: text.caption()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
