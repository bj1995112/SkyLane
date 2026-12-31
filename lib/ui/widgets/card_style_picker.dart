import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_system.dart';

/// Collapsible card-style selector + custom editor.
///
/// One picker edits one layer of a [CardStyleConfig]: the scope
/// chosen in its 作用范围 row （全局 / 规则 / 代理 / 订阅）, or a
/// single slot when [slotId] is given （每处覆盖）. Everything is
/// previewed live on a sample [SkyCard] at the top of the
/// expanded body, and every change is emitted through
/// [onConfigChanged] immediately — parents that persist should
/// debounce the write, not the preview.
///
/// Custom editing never starts blank: until the layer carries
/// custom values the editor offers 以模板为起点开始自定义， which
/// copies the selected built-in template's complete values in;
/// sliders and colour rows then edit that copy. Switching
/// template while custom values exist re-seeds from the new
/// template. 恢复模板默认 clears the copy again.
///
/// When [library] / [onLibraryChanged] are supplied, a 我的样式
/// section appears: save the current look under a name, copy the
/// built-in template in, apply / duplicate / delete saved styles.
class CardStylePicker extends StatefulWidget {
  const CardStylePicker({
    super.key,
    required this.config,
    required this.onConfigChanged,
    this.library,
    this.onLibraryChanged,
    this.initialScope = CardStyleScope.global,
    this.slotId,
    this.slotLabel,
    this.initiallyExpanded = false,
    this.title,
  });

  final CardStyleConfig config;
  final ValueChanged<CardStyleConfig> onConfigChanged;
  final CardPresetLibrary? library;
  final ValueChanged<CardPresetLibrary>? onLibraryChanged;

  /// Scope edited first; the user can switch scope inside unless
  /// [slotId] pins the picker to one place.
  final CardStyleScope initialScope;

  /// When set, edits this slot's override instead of a scope.
  final String? slotId;

  /// Display name for [slotId] (e.g. 首页当前出口）.
  final String? slotLabel;

  final bool initiallyExpanded;
  final String? title;

  @override
  State<CardStylePicker> createState() => _CardStylePickerState();
}

class _CardStylePickerState extends State<CardStylePicker> {
  late CardStyleConfig _config;
  CardPresetLibrary? _library;
  late CardStyleScope _scope;
  late bool _expanded;
  bool _customExpanded = true;
  String? _status;

  @override
  void initState() {
    super.initState();
    _config = widget.config;
    _library = widget.library;
    _scope = widget.initialScope;
    _expanded = widget.initiallyExpanded;
  }

  @override
  void didUpdateWidget(CardStylePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Adopt external changes (e.g. a reset elsewhere) without
    // clobbering the draft while the parent echoes our own emits.
    if (widget.config != oldWidget.config && widget.config != _config) {
      _config = widget.config;
    }
    if (widget.library != oldWidget.library && widget.library != _library) {
      _library = widget.library;
    }
  }

  CardStylePatch get _patch =>
      _config.patchFor(scope: _scope, slotId: widget.slotId) ??
      const CardStylePatch();

  ResolvedCardStyle get _resolved =>
      _config.resolve(scope: _scope, slotId: widget.slotId);

  bool get _hasCustom => _patch.custom != null && !_patch.custom!.isEmpty;

  void _emit(CardStyleConfig config) {
    setState(() {
      _config = config;
      _status = null;
    });
    widget.onConfigChanged(config);
  }

  void _emitLibrary(CardPresetLibrary library, String status) {
    setState(() {
      _library = library;
      _status = status;
    });
    widget.onLibraryChanged?.call(library);
  }

  void _updatePatch(CardStylePatch Function(CardStylePatch) update) {
    _emit(_config.updatePatch(update, scope: _scope, slotId: widget.slotId));
  }

  /// Complete custom values currently in effect (template-filled),
  /// which is what every editor control binds to.
  CardCustomStyle _effectiveCustom(BuildContext context) =>
      CardTemplates.materializeResolved(_resolved, context.palette).custom!;

  /// Applies one custom edit, materialising the template copy
  /// first when the layer has no custom values yet — editing
  /// always starts from the template, never from blank.
  void _editCustom(
      BuildContext context, CardCustomStyle Function(CardCustomStyle) edit) {
    final CardCustomStyle base =
        _hasCustom ? _patch.custom! : _effectiveCustom(context);
    _updatePatch((CardStylePatch p) => p.copyWith(custom: edit(base)));
  }

  void _pickAppearance(BuildContext context, CardAppearance appearance) {
    _updatePatch((CardStylePatch p) {
      if (_hasCustom) {
        // Re-seed the custom copy from the newly chosen template.
        return p.copyWith(
          appearance: appearance,
          custom: CardTemplates.of(appearance, context.palette).custom,
        );
      }
      return p.copyWith(appearance: appearance);
    });
  }

  void _startCustom(BuildContext context) {
    final CardCustomStyle seeded = _effectiveCustom(context);
    _updatePatch((CardStylePatch p) => p.copyWith(custom: seeded));
    setState(() => _customExpanded = true);
  }

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final ResolvedCardStyle resolved = _resolved;
    final String targetLabel = widget.slotId != null
        ? (widget.slotLabel ?? widget.slotId!)
        : context.pick(_scope.label, _scope.labelEn);
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          InkWell(
            key: const ValueKey<String>('card-style-picker-header'),
            borderRadius: BorderRadius.circular(AppRadius.card),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.cardPadding),
              child: Row(
                children: <Widget>[
                  Icon(Icons.style_outlined, color: palette.primarySolid),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.title ?? context.pick('卡片样式', 'Card Style'),
                          style: AppText.of(context)
                              .sectionTitle()
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          '$targetLabel · '
                          '${context.pick(resolved.appearance.label, resolved.appearance.labelEn)} · '
                          '${context.pick(resolved.infoStyle.label, resolved.infoStyle.labelEn)}'
                          '${_hasCustom ? context.pick(' · 已自定义', ' · Customised') : ''}',
                          style: AppText.of(context).bodySmall(),
                        ),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: AppMotion.effective(context, AppMotion.quick),
                    child: Icon(Icons.keyboard_arrow_down,
                        color: palette.textSecondary),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: AppMotion.effective(context, AppMotion.standard),
            curve: AppMotion.easeOut,
            alignment: Alignment.topCenter,
            child: _expanded
                ? _body(context, resolved)
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, ResolvedCardStyle resolved) {
    final SkyPalette palette = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.cardPadding, 0,
          AppSpacing.cardPadding, AppSpacing.cardPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Divider(color: palette.border, height: 1),
          const SizedBox(height: AppSpacing.md),
          _preview(context, resolved),
          if (_status != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(_status!,
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(color: palette.success)),
          ],
          if (widget.slotId == null) ...<Widget>[
            _sectionTitle(context, '作用范围', 'Applies To'),
            _scopeRow(context),
            if (_scope != CardStyleScope.global)
              _hint(
                  context,
                  _config.hasOverride(scope: _scope)
                      ? '本范围已单独设置，未设置项跟随全局。'
                      : '本范围暂跟随全局，改动后只影响本范围。'),
          ] else
            _hint(
                context,
                _config.hasOverride(slotId: widget.slotId)
                    ? '此处已单独设置，未设置项跟随作用范围与全局。'
                    : '此处暂跟随作用范围与全局，改动后只影响此处。'),
          _sectionTitle(context, '外观模板', 'Appearance Templates'),
          _appearanceGrid(context, resolved),
          if (_hasCustom) _hint(context, '已自定义：切换模板会以新模板的完整数值重新起步。'),
          _sectionTitle(context, '信息样式', 'Information Style'),
          _infoStyleRow(context, resolved),
          if (resolved.infoStyle == CardInfoStyle.custom) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _fieldChecks(context, resolved),
          ],
          _sectionTitle(context, '卡片高度', 'Card Height'),
          _adaptiveHeightRow(context, resolved),
          _customSection(context, resolved),
          if (_library != null && widget.onLibraryChanged != null)
            _presetSection(context, resolved),
          const SizedBox(height: AppSpacing.lg),
          _resetRow(context),
        ],
      ),
    );
  }

  /// 自适应高度开关（默认开，推荐）：开 = 高度随内容；
  /// 关 = 固定高度布局，每张卡同一高度、内容在卡内滚动。
  Widget _adaptiveHeightRow(BuildContext context, ResolvedCardStyle resolved) {
    final CardCustomStyle c = _effectiveCustom(context);
    final bool adaptive = c.adaptiveHeight ?? true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                context.pick('自适应高度', 'Adaptive Height'),
                style: AppText.of(context).bodySmall(),
              ),
            ),
            Switch(
              key: const ValueKey<String>('card-adaptive-height'),
              value: adaptive,
              onChanged: (bool on) => _editCustom(
                context,
                (CardCustomStyle s) => s.copyWith(adaptiveHeight: on),
              ),
            ),
          ],
        ),
        Text(
          adaptive
              ? context.pick('开：卡片高度随内容增减（推荐）。',
                  'On: card height fits its content (recommended).')
              : context.pick('关：固定高度布局，每张卡同一高度，内容在卡内滚动。',
                  'Off: fixed-height layout, content scrolls inside.'),
          style: AppText.of(context).caption(),
        ),
        if (!adaptive)
          _slider(
            context,
            '固定高度',
            'Fixed Height',
            c.fixedHeight ?? 168,
            96,
            360,
            (double v) => _editCustom(
              context,
              (CardCustomStyle s) => s.copyWith(fixedHeight: v),
            ),
            format: (double v) => '${v.round()}',
          ),
      ],
    );
  }

  Widget _preview(BuildContext context, ResolvedCardStyle resolved) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(context.pick('实时预览', 'Live Preview'),
            style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.sm),
        SkyCard(
          key: const ValueKey<String>('card-style-preview'),
          style: resolved,
          title: context.pick('当前出口', 'Current Exit'),
          subtitle: context.pick(
              '示例卡片，改动立即生效', 'Sample card, changes apply instantly'),
          items: <CardInfoItem>[
            CardInfoItem(
                field: CardInfoField.status,
                value: context.pick('已连接', 'Connected'),
                tone: CardInfoTone.success),
            CardInfoItem(
                field: CardInfoField.route, value: context.pick('代理', 'Proxy')),
            const CardInfoItem(field: CardInfoField.latency, value: '42 ms'),
            const CardInfoItem(
                field: CardInfoField.speed, value: '↓ 18.6 MB/s'),
            const CardInfoItem(field: CardInfoField.traffic, value: '1.2 GB'),
            const CardInfoItem(field: CardInfoField.connections, value: '36'),
            CardInfoItem(
                field: CardInfoField.node,
                value: context.pick('东京 01', 'Tokyo 01')),
            const CardInfoItem(field: CardInfoField.protocol, value: 'VLESS'),
            CardInfoItem(
                field: CardInfoField.region,
                value: context.pick('日本', 'Japan')),
            const CardInfoItem(
                field: CardInfoField.duration, value: '01:24:10'),
            const CardInfoItem(field: CardInfoField.updatedAt, value: '12:30'),
          ],
        ),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String zh, String en) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.lg, bottom: AppSpacing.sm),
      child: Text(context.pick(zh, en),
          style: AppText.of(context)
              .sectionTitle()
              .copyWith(fontSize: AppType.body)),
    );
  }

  Widget _hint(BuildContext context, String zh) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Text(context.pick(zh, zh), style: AppText.of(context).caption()),
    );
  }

  Widget _chip(BuildContext context, String label, bool selected,
      VoidCallback onTap, String keyName) {
    final SkyPalette palette = context.palette;
    return ChoiceChip(
      key: ValueKey<String>(keyName),
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: palette.capsuleSelected,
      labelStyle: TextStyle(
        fontFamily: AppFonts.ui,
        fontFamilyFallback: AppFonts.uiFallback,
        fontSize: AppType.bodyCompact,
        fontWeight: FontWeight.w600,
        color: selected ? palette.capsuleSelectedText : palette.textPrimary,
      ),
      backgroundColor: palette.surfaceMuted,
      side: BorderSide(color: palette.border),
      showCheckmark: false,
    );
  }

  Widget _scopeRow(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        for (final CardStyleScope scope in CardStyleScope.values)
          _chip(
            context,
            context.pick(scope.label, scope.labelEn),
            _scope == scope,
            () => setState(() => _scope = scope),
            'card-scope-${scope.name}',
          ),
      ],
    );
  }

  Widget _appearanceGrid(BuildContext context, ResolvedCardStyle resolved) {
    final SkyPalette palette = context.palette;
    return GridView.count(
      crossAxisCount: 5,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: AppSpacing.sm,
      crossAxisSpacing: AppSpacing.sm,
      childAspectRatio: 0.92,
      children: <Widget>[
        for (final CardAppearance appearance in CardAppearance.values)
          _appearanceTile(
              context, palette, appearance, appearance == resolved.appearance),
      ],
    );
  }

  Widget _appearanceTile(BuildContext context, SkyPalette palette,
      CardAppearance appearance, bool selected) {
    final CardVisualSpec spec = ResolvedCardStyle(
      appearance: appearance,
      infoStyle: CardInfoStyle.detailed,
      fields: const <CardInfoField>[],
      checkedFields: const <CardInfoField>{},
      custom: const CardCustomStyle(),
    ).visual(palette);
    return InkWell(
      key: ValueKey<String>('card-appearance-${appearance.name}'),
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () => _pickAppearance(context, appearance),
      child: Column(
        children: <Widget>[
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: spec.gradient == null ? spec.backgroundColor : null,
                gradient: spec.gradient,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(
                  color: selected
                      ? palette.primarySolid
                      : (spec.borderRainbow
                          ? spec.accentBarColor
                          : spec.borderColor),
                  width: selected ? 2.5 : 1,
                ),
              ),
              child: Stack(
                children: <Widget>[
                  if (spec.showAccentBar)
                    Positioned(
                      left: 0,
                      top: 6,
                      bottom: 6,
                      width: 3,
                      child: ColoredBox(color: spec.accentBarColor),
                    ),
                  Positioned(
                    left: 8,
                    top: 8,
                    right: 8,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Container(
                            height: 5,
                            width: 26,
                            color: spec.titleColor.withValues(alpha: 0.85)),
                        const SizedBox(height: 4),
                        Container(
                            height: 4,
                            width: 18,
                            color: spec.subtitleColor.withValues(alpha: 0.7)),
                      ],
                    ),
                  ),
                  if (selected)
                    Positioned(
                      right: 3,
                      bottom: 3,
                      child: Icon(Icons.check_circle,
                          size: 15, color: palette.primarySolid),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(appearance.label, appearance.labelEn),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.of(context).caption().copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? palette.textPrimary : palette.textSecondary,
                ),
          ),
        ],
      ),
    );
  }

  Widget _infoStyleRow(BuildContext context, ResolvedCardStyle resolved) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        for (final CardInfoStyle style in CardInfoStyle.values)
          _chip(
            context,
            context.pick(style.label, style.labelEn),
            resolved.infoStyle == style,
            () => _updatePatch(
                (CardStylePatch p) => p.copyWith(infoStyle: style)),
            'card-info-${style.name}',
          ),
      ],
    );
  }

  Widget _fieldChecks(BuildContext context, ResolvedCardStyle resolved) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(context.pick('勾选要显示的字段', 'Tick the fields to show'),
            style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            for (final CardInfoField field in CardInfoField.values)
              FilterChip(
                key: ValueKey<String>('card-field-${field.name}'),
                label: Text(context.pick(field.label, field.labelEn)),
                selected: resolved.checkedFields.contains(field),
                onSelected: (bool on) {
                  final Set<CardInfoField> next =
                      Set<CardInfoField>.of(resolved.checkedFields);
                  if (on) {
                    next.add(field);
                  } else {
                    next.remove(field);
                  }
                  _updatePatch((CardStylePatch p) => p.copyWith(
                      infoStyle: CardInfoStyle.custom, fields: next));
                },
              ),
          ],
        ),
      ],
    );
  }

  // ---- custom editor -------------------------------------------------

  Widget _customSection(BuildContext context, ResolvedCardStyle resolved) {
    final SkyPalette palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        InkWell(
          key: const ValueKey<String>('card-custom-header'),
          onTap: () => setState(() => _customExpanded = !_customExpanded),
          child: Padding(
            padding: const EdgeInsets.only(
                top: AppSpacing.lg, bottom: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(context.pick('自定义编辑', 'Customise'),
                      style: AppText.of(context)
                          .sectionTitle()
                          .copyWith(fontSize: AppType.body)),
                ),
                AnimatedRotation(
                  turns: _customExpanded ? 0.5 : 0,
                  duration: AppMotion.effective(context, AppMotion.quick),
                  child: Icon(Icons.keyboard_arrow_down,
                      color: palette.textSecondary),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: AppMotion.effective(context, AppMotion.standard),
          curve: AppMotion.easeOut,
          alignment: Alignment.topCenter,
          child: !_customExpanded
              ? const SizedBox(width: double.infinity)
              : (_hasCustom
                  ? _customEditors(context, resolved)
                  : _startCustomPrompt(context, resolved)),
        ),
      ],
    );
  }

  Widget _startCustomPrompt(BuildContext context, ResolvedCardStyle resolved) {
    final String templateName =
        context.pick(resolved.appearance.label, resolved.appearance.labelEn);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _hint(context,
            '当前完全跟随「$templateName」模板。开始自定义会先把模板的全部数值复制过来，再在副本上改，不会从空白开始。'),
        const SizedBox(height: AppSpacing.md),
        FilledButton.icon(
          key: const ValueKey<String>('card-start-custom'),
          onPressed: () => _startCustom(context),
          icon: const Icon(Icons.copy_all_outlined),
          label: Text(context.pick(
              '以「$templateName」为起点开始自定义', 'Customise from $templateName')),
        ),
      ],
    );
  }

  Widget _customEditors(BuildContext context, ResolvedCardStyle resolved) {
    final CardCustomStyle c = _effectiveCustom(context);
    void edit(CardCustomStyle Function(CardCustomStyle) fn) =>
        _editCustom(context, fn);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _groupTitle(context, '背景', 'Background'),
        _colorRow(
            context,
            '底色',
            'Background Colour',
            c.backgroundColor,
            (Color color) => edit((CardCustomStyle s) => s.copyWith(
                backgroundColor: color,
                gradientStart: null,
                gradientEnd: null))),
        _colorRow(
            context,
            '渐变起色',
            'Gradient Start',
            c.gradientStart,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(gradientStart: color))),
        _colorRow(
            context,
            '渐变止色',
            'Gradient End',
            c.gradientEnd,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(gradientEnd: color))),
        _chipRow<CardGradientDirection>(
          context,
          '渐变方向',
          'Gradient Direction',
          CardGradientDirection.values,
          c.gradientDirection ?? CardGradientDirection.diagonalDown,
          (CardGradientDirection d) => context.pick(d.label, d.labelEn),
          (CardGradientDirection d) =>
              edit((CardCustomStyle s) => s.copyWith(gradientDirection: d)),
          'card-gradient-direction',
        ),
        _slider(
            context,
            '背景透明度',
            'Background Opacity',
            c.backgroundOpacity ?? 1,
            0.2,
            1,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(backgroundOpacity: v)),
            format: (double v) => '${(v * 100).round()}%'),
        _groupTitle(context, '边框与形状', 'Border & Shape'),
        _slider(
            context,
            '圆角',
            'Corner Radius',
            c.cornerRadius ?? 20,
            0,
            40,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(cornerRadius: v)),
            format: (double v) => v.round().toString()),
        _colorRow(
            context,
            '描边颜色',
            'Border Colour',
            c.borderColor,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(borderColor: color))),
        _slider(
            context,
            '描边宽度',
            'Border Width',
            c.borderWidth ?? 1,
            0,
            6,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(borderWidth: v)),
            format: (double v) => v.toStringAsFixed(1)),
        _switchRow(
            context,
            '彩虹描边',
            'Rainbow Border',
            c.borderRainbow ?? false,
            (bool on) =>
                edit((CardCustomStyle s) => s.copyWith(borderRainbow: on))),
        _slider(
            context,
            '阴影',
            'Shadow',
            c.shadowStrength ?? 0.45,
            0,
            1,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(shadowStrength: v)),
            format: (double v) => '${(v * 100).round()}%'),
        _slider(context, '内边距', 'Padding', c.padding ?? 18, 4, 32,
            (double v) => edit((CardCustomStyle s) => s.copyWith(padding: v)),
            format: (double v) => v.round().toString()),
        _slider(context, '毛玻璃模糊', 'Frosted Blur', c.blurSigma ?? 0, 0, 30,
            (double v) => edit((CardCustomStyle s) => s.copyWith(blurSigma: v)),
            format: (double v) => v.round().toString()),
        _switchRow(
            context,
            '星空粒子',
            'Star Particles',
            c.starField ?? false,
            (bool on) =>
                edit((CardCustomStyle s) => s.copyWith(starField: on))),
        _groupTitle(context, '左边条', 'Left Accent Bar'),
        _switchRow(
            context,
            '显示左边条',
            'Show Accent Bar',
            c.showAccentBar ?? false,
            (bool on) =>
                edit((CardCustomStyle s) => s.copyWith(showAccentBar: on))),
        _colorRow(
            context,
            '左边条颜色',
            'Accent Bar Colour',
            c.accentBarColor,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(accentBarColor: color))),
        _slider(
            context,
            '左边条宽度',
            'Accent Bar Width',
            c.accentBarWidth ?? 4,
            0,
            10,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(accentBarWidth: v)),
            format: (double v) => v.toStringAsFixed(1)),
        _groupTitle(context, '文字', 'Text'),
        _colorRow(
            context,
            '标题颜色',
            'Title Colour',
            c.titleColor,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(titleColor: color))),
        _slider(
            context,
            '标题字号',
            'Title Size',
            c.titleFontSize ?? 15,
            11,
            26,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(titleFontSize: v)),
            format: (double v) => v.toStringAsFixed(1)),
        _colorRow(
            context,
            '副文字颜色',
            'Subtitle Colour',
            c.subtitleColor,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(subtitleColor: color))),
        _slider(
            context,
            '副文字字号',
            'Subtitle Size',
            c.subtitleFontSize ?? 12.5,
            9,
            20,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(subtitleFontSize: v)),
            format: (double v) => v.toStringAsFixed(1)),
        _colorRow(
            context,
            '延迟颜色',
            'Latency Colour',
            c.latencyColor,
            (Color color) =>
                edit((CardCustomStyle s) => s.copyWith(latencyColor: color))),
        _slider(
            context,
            '延迟字号',
            'Latency Size',
            c.latencyFontSize ?? 13,
            10,
            24,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(latencyFontSize: v)),
            format: (double v) => v.toStringAsFixed(1)),
        _slider(
            context,
            '整体字号',
            'Overall Font Scale',
            c.fontScale ?? 1,
            0.8,
            1.4,
            (double v) => edit((CardCustomStyle s) => s.copyWith(fontScale: v)),
            format: (double v) => '${(v * 100).round()}%'),
        _slider(
            context,
            '行距',
            'Line Spacing',
            c.lineSpacing ?? 1.35,
            1,
            1.9,
            (double v) =>
                edit((CardCustomStyle s) => s.copyWith(lineSpacing: v)),
            format: (double v) => v.toStringAsFixed(2)),
        _chipRow<CardDensity>(
          context,
          '密度',
          'Density',
          CardDensity.values,
          c.density ?? CardDensity.standard,
          (CardDensity d) => context.pick(d.label, d.labelEn),
          (CardDensity d) =>
              edit((CardCustomStyle s) => s.copyWith(density: d)),
          'card-density',
        ),
        _groupTitle(context, '徽标', 'Badges'),
        _chipRow<CardBadgeShape>(
          context,
          '徽标形状',
          'Badge Shape',
          CardBadgeShape.values,
          c.badgeShape ?? CardBadgeShape.pill,
          (CardBadgeShape s) => context.pick(s.label, s.labelEn),
          (CardBadgeShape s) =>
              edit((CardCustomStyle v) => v.copyWith(badgeShape: s)),
          'card-badge-shape',
        ),
        _colorRow(
            context,
            '徽标底色',
            'Badge Background',
            c.badgeBackgroundColor,
            (Color color) => edit((CardCustomStyle s) =>
                s.copyWith(badgeBackgroundColor: color))),
        _groupTitle(context, '边框动态效果', 'Animated Border'),
        _chipRow<CardBorderEffect>(
          context,
          '效果',
          'Effect',
          CardBorderEffect.values,
          c.borderEffect ?? CardBorderEffect.none,
          (CardBorderEffect e) => context.pick(e.label, e.labelEn),
          (CardBorderEffect e) =>
              edit((CardCustomStyle s) => s.copyWith(borderEffect: e)),
          'card-border-effect',
        ),
        if ((c.borderEffect ?? CardBorderEffect.none) !=
            CardBorderEffect.none) ...<Widget>[
          _slider(
              context,
              '效果速度',
              'Effect Speed',
              c.borderEffectSpeed ?? 1,
              0.25,
              3,
              (double v) =>
                  edit((CardCustomStyle s) => s.copyWith(borderEffectSpeed: v)),
              format: (double v) => '${v.toStringAsFixed(2)}x'),
          _slider(
              context,
              '效果强度',
              'Effect Intensity',
              c.borderEffectIntensity ?? 0.7,
              0,
              1,
              (double v) => edit(
                  (CardCustomStyle s) => s.copyWith(borderEffectIntensity: v)),
              format: (double v) => '${(v * 100).round()}%'),
          _hint(context, '动态效果只重绘边框层，不重建卡片内容；系统开启减少动态效果时自动静止。'),
        ],
        const SizedBox(height: AppSpacing.md),
        OutlinedButton.icon(
          key: const ValueKey<String>('card-clear-custom'),
          onPressed: () =>
              _emit(_config.resetCustom(scope: _scope, slotId: widget.slotId)),
          icon: const Icon(Icons.restart_alt),
          label: Text(
              context.pick('恢复模板默认（清除自定义）', 'Back to Template (Clear Custom)')),
        ),
      ],
    );
  }

  Widget _groupTitle(BuildContext context, String zh, String en) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.lg, bottom: AppSpacing.xs),
      child: Text(context.pick(zh, en),
          style: AppText.of(context)
              .caption()
              .copyWith(fontWeight: FontWeight.w700)),
    );
  }

  Widget _slider(BuildContext context, String zh, String en, double value,
      double min, double max, ValueChanged<double> onChanged,
      {required String Function(double) format}) {
    final double clamped = value.clamp(min, max);
    return Row(
      children: <Widget>[
        SizedBox(
          width: 96,
          child: Text(context.pick(zh, en),
              style: AppText.of(context).bodySmall()),
        ),
        Expanded(
          child: Slider(
            value: clamped,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 48,
          child: Text(format(clamped),
              textAlign: TextAlign.end,
              style: AppText.of(context).mono(size: AppType.caption)),
        ),
      ],
    );
  }

  Widget _switchRow(BuildContext context, String zh, String en, bool value,
      ValueChanged<bool> onChanged) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(context.pick(zh, en),
              style: AppText.of(context).bodySmall()),
        ),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }

  Widget _chipRow<T>(
      BuildContext context,
      String zh,
      String en,
      List<T> values,
      T selected,
      String Function(T) labelOf,
      ValueChanged<T> onPick,
      String keyPrefix) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(context.pick(zh, en),
                  style: AppText.of(context).bodySmall()),
            ),
          ),
          Expanded(
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final T value in values)
                  _chip(context, labelOf(value), value == selected,
                      () => onPick(value), '$keyPrefix-$value'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static const List<Color> _swatches = <Color>[
    Color(0xFFFFFFFF),
    Color(0xFFFFF3DC),
    Color(0xFFF5E7CE),
    Color(0xFFFFE0E6),
    Color(0xFFD9F2E3),
    Color(0xFFD6EBFF),
    Color(0xFFE4DEFF),
    Color(0xFF231B14),
    Color(0xFF0B1026),
    Color(0xFF0D4A6B),
    Color(0xFF0F766E),
    Color(0xFF4F46E5),
    Color(0xFFDB2777),
    Color(0xFFEA580C),
    Color(0xFFD97706),
    Color(0xFF64748B),
  ];

  Widget _colorRow(BuildContext context, String zh, String en, Color? value,
      ValueChanged<Color> onPick) {
    final SkyPalette palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(context.pick(zh, en),
                  style: AppText.of(context).bodySmall()),
            ),
          ),
          Expanded(
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final Color swatch in _swatches)
                  InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    onTap: () => onPick(swatch),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: swatch,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: value == swatch
                              ? palette.primarySolid
                              : palette.borderStrong,
                          width: value == swatch ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 30),
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () async {
                    final Color? picked = await _pickColorDialog(
                        context, value ?? palette.primarySolid);
                    if (picked != null && context.mounted) onPick(picked);
                  },
                  child: Text(context.pick('自定义', 'Custom')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<Color?> _pickColorDialog(BuildContext context, Color initial) {
    double r = initial.r * 255;
    double g = initial.g * 255;
    double b = initial.b * 255;
    final TextEditingController hex = TextEditingController(
        text: initial
            .toARGB32()
            .toRadixString(16)
            .padLeft(8, '0')
            .substring(2)
            .toUpperCase());
    return showDialog<Color>(
      context: context,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) {
            final Color current =
                Color.fromARGB(255, r.round(), g.round(), b.round());
            Widget channel(
                String label, double value, ValueChanged<double> onChanged) {
              return Row(
                children: <Widget>[
                  SizedBox(width: 20, child: Text(label)),
                  Expanded(
                    child: Slider(
                      value: value,
                      min: 0,
                      max: 255,
                      onChanged: (double v) =>
                          setDialogState(() => onChanged(v)),
                    ),
                  ),
                  SizedBox(
                      width: 36,
                      child: Text(value.round().toString(),
                          textAlign: TextAlign.end)),
                ],
              );
            }

            return AlertDialog(
              title: Text(context.pick('自定义颜色', 'Custom Colour')),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    height: 44,
                    decoration: BoxDecoration(
                      color: current,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(color: context.palette.borderStrong),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  channel('R', r, (double v) => r = v),
                  channel('G', g, (double v) => g = v),
                  channel('B', b, (double v) => b = v),
                  TextField(
                    controller: hex,
                    decoration: const InputDecoration(
                        labelText: 'HEX', prefixText: '#'),
                    onSubmitted: (String text) {
                      final int? parsed = int.tryParse(text.trim(), radix: 16);
                      if (parsed == null) return;
                      setDialogState(() {
                        r = ((parsed >> 16) & 0xFF).toDouble();
                        g = ((parsed >> 8) & 0xFF).toDouble();
                        b = (parsed & 0xFF).toDouble();
                      });
                    },
                  ),
                ],
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(context.pick('取消', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(current),
                  child: Text(context.pick('确定', 'OK')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ---- preset library ------------------------------------------------

  Widget _presetSection(BuildContext context, ResolvedCardStyle resolved) {
    final CardPresetLibrary library = _library!;
    final SkyPalette palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _sectionTitle(context, '我的样式', 'My Styles'),
        if (library.presets.isEmpty)
          _hint(context, '还没有保存的样式。保存当前外观，或把内置模板复制进来再改。'),
        for (final CardStylePreset preset in library.presets)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                _presetSwatch(context, preset),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(preset.name,
                          style: AppText.of(context)
                              .body()
                              .copyWith(fontWeight: FontWeight.w600)),
                      if (preset.builtinOrigin != null)
                        Text(
                          context.pick('源自「${preset.builtinOrigin!.label}」模板',
                              'From ${preset.builtinOrigin!.labelEn}'),
                          style: AppText.of(context).caption(),
                        ),
                    ],
                  ),
                ),
                TextButton(
                  key: ValueKey<String>('card-preset-apply-${preset.id}'),
                  onPressed: () {
                    _emit(library.apply(_config, preset.id,
                        scope: _scope, slotId: widget.slotId));
                    setState(() => _status = context.pick(
                        '已应用「${preset.name}」', 'Applied ${preset.name}'));
                  },
                  child: Text(context.pick('应用', 'Apply')),
                ),
                IconButton(
                  key: ValueKey<String>('card-preset-copy-${preset.id}'),
                  tooltip: context.pick('复制', 'Duplicate'),
                  icon: const Icon(Icons.copy_outlined, size: 19),
                  onPressed: () => _emitLibrary(
                      library.duplicate(preset.id),
                      context.pick(
                          '已复制「${preset.name}」', 'Duplicated ${preset.name}')),
                ),
                IconButton(
                  key: ValueKey<String>('card-preset-delete-${preset.id}'),
                  tooltip: context.pick('删除', 'Delete'),
                  icon: Icon(Icons.delete_outline,
                      size: 19, color: palette.danger),
                  onPressed: () => _confirmDeletePreset(context, preset),
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            FilledButton.icon(
              key: const ValueKey<String>('card-save-preset'),
              onPressed: () => _saveCurrentPreset(context, resolved),
              icon: const Icon(Icons.bookmark_add_outlined),
              label: Text(context.pick('保存当前样式', 'Save Current Style')),
            ),
            OutlinedButton.icon(
              key: const ValueKey<String>('card-copy-builtin'),
              onPressed: () {
                final CardPresetLibrary next = library.copyBuiltin(
                  resolved.appearance,
                  CardTemplates.of(resolved.appearance, context.palette),
                );
                _emitLibrary(
                    next,
                    context.pick('已把「${resolved.appearance.label}」复制到我的样式',
                        'Copied ${resolved.appearance.labelEn} to My Styles'));
              },
              icon: const Icon(Icons.copy_all_outlined),
              label: Text(context.pick('复制「${resolved.appearance.label}」模板',
                  'Copy ${resolved.appearance.labelEn} Template')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _presetSwatch(BuildContext context, CardStylePreset preset) {
    final ResolvedCardStyle style =
        CardStyleConfig(global: preset.patch).resolve();
    final CardVisualSpec spec = style.visual(context.palette);
    return Container(
      width: 44,
      height: 32,
      decoration: BoxDecoration(
        color: spec.gradient == null ? spec.backgroundColor : null,
        gradient: spec.gradient,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(
            color: spec.borderRainbow ? spec.accentBarColor : spec.borderColor),
      ),
      child: spec.showAccentBar
          ? Align(
              alignment: Alignment.centerLeft,
              child: Container(width: 3, color: spec.accentBarColor),
            )
          : null,
    );
  }

  Future<void> _saveCurrentPreset(
      BuildContext context, ResolvedCardStyle resolved) async {
    final CardPresetLibrary library = _library!;
    final String scopeName = widget.slotId != null
        ? (widget.slotLabel ?? context.pick('此处', 'Here'))
        : context.pick(_scope.label, _scope.labelEn);
    final TextEditingController name = TextEditingController(
        text: library.uniqueName('${resolved.appearance.label} · $scopeName'));
    final String? chosen = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('保存样式', 'Save Style')),
        content: TextField(
          key: const ValueKey<String>('card-preset-name'),
          controller: name,
          autofocus: true,
          decoration: InputDecoration(labelText: context.pick('名称', 'Name')),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('card-preset-save-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(name.text),
            child: Text(context.pick('保存', 'Save')),
          ),
        ],
      ),
    );
    if (chosen == null || !context.mounted) return;
    final CardPresetLibrary next = library.save(
      chosen,
      CardTemplates.materializeResolved(resolved, context.palette),
    );
    _emitLibrary(
        next,
        context.pick('已保存「${next.presets.last.name}」',
            'Saved ${next.presets.last.name}'));
  }

  Future<void> _confirmDeletePreset(
      BuildContext context, CardStylePreset preset) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('删除样式', 'Delete Style')),
        content: Text(context.pick('删除「${preset.name}」？已应用到卡片的外观不受影响。',
            'Delete ${preset.name}? Cards already using it keep their look.')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('card-preset-delete-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.pick('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    _emitLibrary(_library!.delete(preset.id),
        context.pick('已删除「${preset.name}」', 'Deleted ${preset.name}'));
  }

  Widget _resetRow(BuildContext context) {
    final bool isGlobal =
        widget.slotId == null && _scope == CardStyleScope.global;
    final String label = isGlobal
        ? context.pick('恢复出厂默认', 'Restore Factory Default')
        : context.pick('恢复默认（跟随全局）', 'Reset (Follow Global)');
    return OutlinedButton.icon(
      key: const ValueKey<String>('card-reset-layer'),
      onPressed: () async {
        if (isGlobal) {
          final bool? confirmed = await showDialog<bool>(
            context: context,
            builder: (BuildContext dialogContext) => AlertDialog(
              title: Text(context.pick('恢复出厂默认', 'Restore Factory')),
              content: Text(context.pick('全局卡片样式回到「奶油渐变 · 详细」？各范围与每处的单独设置不受影响。',
                  'Reset the global card style? Scope and slot overrides are kept.')),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: Text(context.pick('取消', 'Cancel')),
                ),
                FilledButton(
                  key: const ValueKey<String>('card-reset-confirm'),
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: Text(context.pick('恢复', 'Restore')),
                ),
              ],
            ),
          );
          if (confirmed != true || !context.mounted) return;
        }
        _emit(_config.resetLayer(scope: _scope, slotId: widget.slotId));
        setState(() => _status = context.pick('已恢复默认', 'Reset to default'));
      },
      icon: const Icon(Icons.restart_alt),
      label: Text(label),
    );
  }
}

/// Opens the one card-style editor template for a single card
/// ([slotId]) or a whole [scope]: the same collapsible
/// [CardStylePicker] the settings page embeds, in a bottom
/// sheet, editing the app-wide provider state so the card
/// behind the sheet restyles live and the change persists.
/// No second, trimmed editor exists for single cards.
Future<void> showCardStyleEditorSheet(
  BuildContext context, {
  CardStyleScope scope = CardStyleScope.global,
  String? slotId,
  String? slotLabel,
}) {
  // Capture the provider callbacks before the sheet route:
  // the sheet inherits the provider too, but resolving here
  // keeps the write path explicit.
  final CardStyleConfig config = context.cardStyleConfig;
  final CardPresetLibrary library = context.cardPresetLibrary;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.palette.sheetBackground,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
    ),
    builder: (BuildContext sheetContext) {
      CardStyleConfig currentConfig = config;
      CardPresetLibrary currentLibrary = library;
      return StatefulBuilder(
        builder: (BuildContext context, StateSetter setSheetState) {
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.88,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      slotId != null
                          ? context.pick('单卡样式', 'Card Style')
                          : context.pick('卡片样式', 'Card Style'),
                      style: AppText.of(context)
                          .sectionTitle()
                          .copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      context.pick(
                        '只改这一张卡的外观与信息样式；恢复默认后重新跟随全局。'
                            '全局与各范围的默认在「设置 → 显示与省电 → 卡片样式」里改。',
                        'Restyles only this card; reset to follow the global '
                            'style again. Global and scope defaults live in '
                            'Settings.',
                      ),
                      style: AppText.of(context).bodySmall(),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    CardStylePicker(
                      config: currentConfig,
                      library: currentLibrary,
                      initialScope: scope,
                      slotId: slotId,
                      slotLabel: slotLabel,
                      initiallyExpanded: true,
                      title: slotLabel == null
                          ? context.pick('卡片样式', 'Card Style')
                          : context.pick(
                              '卡片样式 · $slotLabel', 'Card Style · $slotLabel'),
                      onConfigChanged: (CardStyleConfig next) {
                        currentConfig = next;
                        context.setCardStyleConfig(next);
                        setSheetState(() {});
                      },
                      onLibraryChanged: (CardPresetLibrary next) {
                        currentLibrary = next;
                        context.setCardPresetLibrary(next);
                        setSheetState(() {});
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

/// Small per-card style entry (palette icon): opens
/// [showCardStyleEditorSheet] for this one card. Hidden when
/// no provider is mounted (isolated tests), so it never
/// promises an edit that cannot persist.
class CardStyleEntryButton extends StatelessWidget {
  const CardStyleEntryButton({
    super.key,
    required this.slotId,
    required this.slotLabel,
    this.scope = CardStyleScope.global,
    this.compact = false,
  });

  final String slotId;
  final String slotLabel;
  final CardStyleScope scope;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (!context.hasCardStyleProvider) return const SizedBox.shrink();
    final bool overridden = context.cardStyleConfig.hasOverride(slotId: slotId);
    return IconButton(
      key: ValueKey<String>('card-style-entry-$slotId'),
      tooltip: context.pick(
        overridden ? '单卡样式（已单独设置）' : '单卡样式',
        'Card style',
      ),
      constraints: BoxConstraints(
        minWidth: compact ? 28 : 44,
        minHeight: 44,
      ),
      style: compact
          ? IconButton.styleFrom(
              minimumSize: const Size(28, 44),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
      padding: compact ? EdgeInsets.zero : null,
      icon: Icon(
        overridden ? Icons.palette : Icons.palette_outlined,
        size: 20,
        color: overridden
            ? context.palette.primarySolid
            : context.palette.textMuted,
      ),
      onPressed: () => showCardStyleEditorSheet(
        context,
        scope: scope,
        slotId: slotId,
        slotLabel: slotLabel,
      ),
    );
  }
}
