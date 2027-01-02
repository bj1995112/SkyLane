import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/tools_layout.dart';
import 'card_system.dart';
import 'scroll_card.dart';

/// Card-style editor: one draft, one sticky real-card preview,
/// save / cancel / undo.
///
/// One picker edits one layer of a [CardStyleConfig]: the scope
/// chosen in its 作用范围 row （全局 / 首页 / 策略 / 洞察 / 工具 / 规则 / 代理 / 订阅）, or a
/// single slot when [slotId] is given （每处覆盖）. Edits land in a
/// local draft only — nothing is emitted (and therefore nothing
/// persists or restyles the lists behind) until 保存； 取消
/// discards the draft and 撤销 steps back one edit. Saving
/// writes only the difference: the edited layer is stored as a
/// sparse diff against the layer below and the template, so one
/// slider stores one field and everything else keeps following
/// the global style / template.
///
/// The preview is pinned above the scrolling controls （吸顶） and
/// shows the actual card kind being edited （出口池 / 节点 / 订阅 /
/// 规则； the global and proxy layers can switch the preview
/// between the cards they cover).
///
/// 滚动卡三区排版固定、不再是设置：上区标题+属性、中区
/// 滚动屏整宽、下区历史/开关/更多同一行，按钮只文字（调色板/展开
/// 图标锚点），展开同规则，属性与卡左边缘对齐满宽排，标题
/// 左、调色板/展开右，摘要四事实，「更多」最右下。旧的
/// 左右间距滑杆、自适应/固定高度、信息样式四档、徽标形、
/// 密度入口已删，旧存档值解析时停用。
///
/// The editor has two pages behind one switch — 外卡样式
/// （主题 / 我的模板 / 外卡细节 / 底部按钮） and 滚动卡
/// （中间滚动屏） — sharing the sticky preview, scope and
/// save bar, so the two setting sets never mix in one long
/// list. Picking a theme edits it directly (no 自定义编辑 /
/// 从空白开始 gate); detail groups are collapsible with a
/// 已改动 dot, and 保存当前设置为新模板 stores the current
/// look as a named template (unlimited, rename/delete).
/// Library changes are draft edits too: emitted on 保存.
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
    this.onSaved,
    this.onCancelled,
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

  /// Called after 保存 emits (the sheet closes itself here), and
  /// after 取消 discards the draft.
  final VoidCallback? onSaved;
  final VoidCallback? onCancelled;

  @override
  State<CardStylePicker> createState() => _CardStylePickerState();
}

/// One undo step: the whole draft as it was before an edit.
class _DraftSnapshot {
  const _DraftSnapshot({
    required this.config,
    required this.library,
    required this.scope,
    required this.previewKind,
  });

  final CardStyleConfig config;
  final CardPresetLibrary? library;
  final CardStyleScope scope;
  final CardKind? previewKind;
}

class _CardStylePickerState extends State<CardStylePicker> {
  late CardStyleConfig _baselineConfig;
  late CardStyleConfig _draftConfig;
  CardPresetLibrary? _baselineLibrary;
  CardPresetLibrary? _draftLibrary;
  late CardStyleScope _scope;
  late bool _expanded;
  bool _showScrollSettings = false;
  final Set<String> _openGroups = <String>{'background'};
  final List<_DraftSnapshot> _undoStack = <_DraftSnapshot>[];
  CardKind? _previewKind;
  String? _status;

  /// 滚动屏预览的展开态：切换看「展开时滚动」开/关的差别，
  /// 只是预览开关，不写入样式。
  bool _scrollPreviewExpanded = false;

  @override
  void initState() {
    super.initState();
    _baselineConfig = widget.config;
    _draftConfig = widget.config;
    _baselineLibrary = widget.library;
    _draftLibrary = widget.library;
    _scope = widget.initialScope;
    _expanded = widget.initiallyExpanded;
  }

  @override
  void didUpdateWidget(CardStylePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Adopt external changes (backup restore, 恢复推荐） only
    // while there is no unsaved draft to lose; our own save echo
    // is identical to the baseline and ignored either way.
    if (!_dirty) {
      if (widget.config != _baselineConfig) {
        _baselineConfig = widget.config;
        _draftConfig = widget.config;
        _undoStack.clear();
      }
      if (widget.library != _baselineLibrary) {
        _baselineLibrary = widget.library;
        _draftLibrary = widget.library;
      }
    }
  }

  bool get _dirty =>
      _draftConfig != _baselineConfig || _draftLibrary != _baselineLibrary;

  CardStylePatch get _patch =>
      _draftConfig.patchFor(scope: _scope, slotId: widget.slotId) ??
      const CardStylePatch();

  ResolvedCardStyle get _resolved =>
      _draftConfig.resolve(scope: _scope, slotId: widget.slotId);

  CardKind get _kind => CardKind.of(scope: _scope, slotId: widget.slotId);

  /// The concrete card the preview shows: the layer's own
  /// kind, or the user's pick among the
  /// kinds a global / proxy layer covers.
  CardKind get _preview {
    final List<CardKind> kinds = _kind.previewKinds;
    return kinds.contains(_previewKind) ? _previewKind! : kinds.first;
  }

  bool get _hasCustom => _patch.custom != null && !_patch.custom!.isEmpty;

  // ---- draft plumbing --------------------------------------------------

  void _pushUndo() {
    _undoStack.add(_DraftSnapshot(
      config: _draftConfig,
      library: _draftLibrary,
      scope: _scope,
      previewKind: _previewKind,
    ));
    if (_undoStack.length > 50) _undoStack.removeAt(0);
  }

  /// [patch] reduced to the sparse diff that gets written: only
  /// what differs from the layer below and from the effective
  /// template. An untouched global layer stays the factory
  /// patch instead of an empty one.
  CardStylePatch _sparse(BuildContext context, CardStylePatch patch) {
    final CardStylePatch inherited =
        _draftConfig.inheritedPatchFor(scope: _scope, slotId: widget.slotId);
    final CardAppearance appearance = patch.appearance ??
        inherited.appearance ??
        CardAppearance.creamGradient;
    final CardCustomStyle template =
        CardTemplates.of(appearance, context.palette).custom!;
    final CardCustomStyle baseline =
        (inherited.custom ?? const CardCustomStyle()).mergeOver(template);
    final CardStylePatch sparse =
        patch.diffAgainst(inherited, customBaseline: baseline);
    if (widget.slotId == null &&
        _scope == CardStyleScope.global &&
        sparse.isEmpty) {
      return CardStyleConfig.factoryGlobal;
    }
    return sparse;
  }

  void _setPatch(BuildContext context, CardStylePatch patch,
      {bool pushUndo = true, String? status}) {
    if (pushUndo) _pushUndo();
    final CardStylePatch sparse = _sparse(context, patch);
    setState(() {
      _draftConfig =
          _draftConfig.withPatch(sparse, scope: _scope, slotId: widget.slotId);
      _status = status;
    });
  }

  void _updatePatch(
      BuildContext context, CardStylePatch Function(CardStylePatch) update,
      {bool pushUndo = true}) {
    _setPatch(context, update(_patch), pushUndo: pushUndo);
  }

  /// Complete custom values currently in effect (template- and
  /// inheritance-filled), which is what every editor control
  /// binds to.
  CardCustomStyle _effectiveCustom(BuildContext context) =>
      CardTemplates.materializeResolved(_resolved, context.palette).custom!;

  /// One custom edit against the complete effective values; the
  /// sparse diff on write keeps only the fields this edit
  /// actually changed.
  void _editCustom(
      BuildContext context, CardCustomStyle Function(CardCustomStyle) edit,
      {bool pushUndo = true}) {
    final CardCustomStyle edited = edit(_effectiveCustom(context));
    _updatePatch(context, (CardStylePatch p) => p.copyWith(custom: edited),
        pushUndo: pushUndo);
  }

  void _editLibrary(CardPresetLibrary library, String status) {
    _pushUndo();
    setState(() {
      _draftLibrary = library;
      _status = status;
    });
  }

  void _save() {
    final bool configChanged = _draftConfig != _baselineConfig;
    final bool libraryChanged = _draftLibrary != _baselineLibrary;
    setState(() {
      _baselineConfig = _draftConfig;
      _baselineLibrary = _draftLibrary;
      _undoStack.clear();
      _status = context.pick('已保存', 'Saved');
    });
    if (configChanged) widget.onConfigChanged(_draftConfig);
    if (libraryChanged && _draftLibrary != null) {
      widget.onLibraryChanged?.call(_draftLibrary!);
    }
    widget.onSaved?.call();
  }

  void _cancel() {
    setState(() {
      _draftConfig = _baselineConfig;
      _draftLibrary = _baselineLibrary;
      _undoStack.clear();
      _status = context.pick('已取消，未保存的改动已丢弃', 'Discarded unsaved changes');
    });
    widget.onCancelled?.call();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    final _DraftSnapshot snapshot = _undoStack.removeLast();
    setState(() {
      _draftConfig = snapshot.config;
      _draftLibrary = snapshot.library;
      _scope = snapshot.scope;
      _previewKind = snapshot.previewKind;
      _status = context.pick('已撤销一步', 'Undid one step');
    });
  }

  // ---- theme pick --------------------------------------------------------

  void _pickAppearance(BuildContext context, CardAppearance appearance) {
    // A template is a whole look: picking one must make the
    // card follow the new template exactly （撤销 can bring
    // the custom values back). Clearing this layer's custom
    // alone is not enough: custom values inherited from the
    // layer below (e.g. a customised global) merge over the
    // template at render time, so picking a theme — even the
    // inherited appearance itself — saved with no visible
    // change. Writing the template's complete custom values
    // lets the sparse diff store exactly the fields needed
    // to override the inherited custom; with no inherited
    // custom the diff is empty and only the appearance is
    // stored, as before.
    _updatePatch(
      context,
      (CardStylePatch p) => p.copyWith(
        appearance: appearance,
        custom: CardTemplates.of(appearance, context.palette).custom,
      ),
    );
  }

  // ---- build -------------------------------------------------------------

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
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Widget header = InkWell(
            key: const ValueKey<String>('card-style-picker-header'),
            borderRadius: BorderRadius.circular(AppRadius.card),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.cardPadding),
              child: Row(
                children: <Widget>[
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
                          '${context.pick(resolved.appearance.label, resolved.appearance.labelEn)}'
                          '${_hasCustom ? context.pick(' · 已自定义', ' · Customised') : ''}'
                          '${_dirty ? context.pick(' · 未保存', ' · Unsaved') : ''}',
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
          );
          // Bounded height (editor bottom sheet, every palette
          // entry): the body must fill exactly the remaining
          // height so the preview/controls shrink and scroll
          // instead of pushing the save bar out of the sheet.
          // Unbounded (settings page scroll) keeps the
          // animated fold with its fixed controls height.
          if (constraints.maxHeight.isFinite && _expanded) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                header,
                Expanded(child: _body(context, resolved)),
              ],
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              header,
              AnimatedSize(
                duration: AppMotion.effective(context, AppMotion.standard),
                curve: AppMotion.easeOut,
                alignment: Alignment.topCenter,
                child: _expanded
                    ? _body(context, resolved)
                    : const SizedBox(width: double.infinity),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context, ResolvedCardStyle resolved) {
    final SkyPalette palette = context.palette;
    final double controlsHeight =
        (MediaQuery.sizeOf(context).height * 0.38).clamp(220, 440);
    Widget controlsScroll() => SingleChildScrollView(
          key: const ValueKey<String>('card-editor-scroll'),
          padding: const EdgeInsets.fromLTRB(AppSpacing.cardPadding,
              AppSpacing.sm, AppSpacing.cardPadding, AppSpacing.lg),
          child: _controls(context, resolved),
        );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxHeight.isFinite) {
          // Sheet layout: preview capped to a share of the
          // available height, controls take the rest and
          // scroll, save bar pinned at the bottom — always
          // visible and hittable, never under the preview.
          // The sample cap must fit the whole sample card at
          // normal phone heights: the scroll-screen strip
          // below it is already counted by the outer 0.58
          // preview-section cap, so subtracting the strip
          // here too squeezed the sample to ~56dp and it
          // looked cropped mid-card (real-device report).
          // Only short screens / large fonts scroll the
          // sample inside its cap as a safety net.
          final double previewMax =
              (constraints.maxHeight * 0.42).clamp(160, 260);
          // The preview area is height-capped and scrollable
          // as a safety net (large fonts), so it can never
          // push the save bar out of the sheet.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Divider(color: palette.border, height: 1),
              ConstrainedBox(
                constraints:
                    BoxConstraints(maxHeight: constraints.maxHeight * 0.58),
                child: SingleChildScrollView(
                  child: _previewSection(
                    context,
                    resolved,
                    maxPreviewHeight: previewMax,
                  ),
                ),
              ),
              Divider(color: palette.border, height: 1),
              Expanded(child: controlsScroll()),
              Divider(color: palette.border, height: 1),
              _actionBar(context),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Divider(color: palette.border, height: 1),
            // Sticky preview: pinned above the scrolling
            // controls, so every change is visible where it
            // is made.
            _previewSection(context, resolved),
            Divider(color: palette.border, height: 1),
            SizedBox(height: controlsHeight, child: controlsScroll()),
            Divider(color: palette.border, height: 1),
            _actionBar(context),
          ],
        );
      },
    );
  }

  Widget _actionBar(BuildContext context) {
    final SkyPalette palette = context.palette;
    // Own Material surface: the save bar paints and hit-tests
    // as the bottom layer of the editor, never under the
    // preview or controls scroll views above it.
    return Material(
      key: const ValueKey<String>('card-editor-action-bar'),
      color: palette.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.cardPadding,
            AppSpacing.sm, AppSpacing.cardPadding, AppSpacing.md),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _status ??
                    (_dirty
                        ? context.pick('有未保存改动', 'Unsaved changes')
                        : context.pick('改动点保存后生效', 'Save to apply changes')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.of(context).caption().copyWith(
                    color: _dirty ? palette.warning : palette.textSecondary),
              ),
            ),
            TextButton(
              key: const ValueKey<String>('card-editor-undo'),
              onPressed: _undoStack.isEmpty ? null : _undo,
              child: Text(context.pick('撤销', 'Undo')),
            ),
            OutlinedButton(
              key: const ValueKey<String>('card-editor-cancel'),
              onPressed: _cancel,
              child: Text(context.pick('取消', 'Cancel')),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton(
              key: const ValueKey<String>('card-editor-save'),
              onPressed: _save,
              child: Text(context.pick('保存', 'Save')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, ResolvedCardStyle resolved) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.slotId == null) ...<Widget>[
          _sectionTitle(context, '作用范围', 'Applies To'),
          _scopeRow(context),
          if (_scope != CardStyleScope.global)
            _hint(
                context,
                _draftConfig.hasOverride(scope: _scope)
                    ? '本范围已单独设置，未设置项跟随全局。'
                    : '本范围暂跟随全局，改动后只影响本范围。'),
        ] else
          _hint(
              context,
              _draftConfig.hasOverride(slotId: widget.slotId)
                  ? '此处已单独设置，未设置项跟随作用范围与全局。'
                  : '此处暂跟随作用范围与全局，改动后只影响此处。'),
        const SizedBox(height: AppSpacing.md),
        _editorPageSwitch(context),
        if (!_showScrollSettings) ...<Widget>[
          _sectionTitle(context, '主题', 'Themes'),
          _hint(context, '选一个主题直接改下面的设置，改完可保存为新模板。'),
          _appearanceGrid(context, resolved),
          if (_hasCustom) _hint(context, '已改动：切换主题会清掉改动、跟随新主题（可撤销）。'),
          if (_draftLibrary != null && widget.onLibraryChanged != null)
            _presetSection(context, resolved),
          _outerDetailSection(context, resolved),
          _buttonControlsSection(context),
          if (widget.slotId == null &&
              _scope == CardStyleScope.strategy) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            for (final (String slot, String label) in const <(String, String)>[
              ('strategy.scene', '场景条'),
              ('strategy.flow', '流量走向'),
              ('strategy.content', '内容区'),
            ])
              Material(
                color: Colors.transparent,
                child: ListTile(
                  key: ValueKey<String>('card-strategy-slot-$slot'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                      context.pick('$label · 单独设置', '$label · Individual')),
                  subtitle: Text(context.pick(
                    _draftConfig.hasOverride(slotId: slot)
                        ? '已单独设置，未设置项跟随策略与全局'
                        : '暂跟随策略与全局，点开单独改这一块',
                    _draftConfig.hasOverride(slotId: slot)
                        ? 'Individually set; unset items follow Strategy and Global'
                        : 'Follows Strategy and Global; tap to restyle only this block',
                  )),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showCardStyleEditorSheet(
                    context,
                    scope: CardStyleScope.strategy,
                    slotId: slot,
                    slotLabel: label,
                  ),
                ),
              ),
          ],
          if (widget.slotId == null &&
              _scope == CardStyleScope.insights) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            for (final (String slot, String label) in const <(String, String)>[
              ('insights.now', '现在卡'),
            ])
              Material(
                color: Colors.transparent,
                child: ListTile(
                  key: ValueKey<String>('card-insights-slot-$slot'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                      context.pick('$label · 单独设置', '$label · Individual')),
                  subtitle: Text(context.pick(
                    _draftConfig.hasOverride(slotId: slot)
                        ? '已单独设置，未设置项跟随洞察与全局'
                        : '暂跟随洞察与全局，点开单独改这一块',
                    _draftConfig.hasOverride(slotId: slot)
                        ? 'Individually set; unset items follow Insights and Global'
                        : 'Follows Insights and Global; tap to restyle only this block',
                  )),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showCardStyleEditorSheet(
                    context,
                    scope: CardStyleScope.insights,
                    slotId: slot,
                    slotLabel: label,
                  ),
                ),
              ),
          ],
          if (widget.slotId == null &&
              _scope == CardStyleScope.tools) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            // Registry-driven: every registered tools group gets
            // its own 单独设置 entry here automatically, so a
            // future group joins the 工具 category with no
            // editor change.
            for (final ToolsCardGroup group in ToolsCardGroups.all)
              Material(
                color: Colors.transparent,
                child: ListTile(
                  key: ValueKey<String>('card-tools-slot-${group.slotId}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.pick('${group.title} · 单独设置',
                      '${group.titleEn} · Individual')),
                  subtitle: Text(context.pick(
                    _draftConfig.hasOverride(slotId: group.slotId)
                        ? '已单独设置，未设置项跟随工具与全局'
                        : '暂跟随工具与全局，点开单独改这一组',
                    _draftConfig.hasOverride(slotId: group.slotId)
                        ? 'Individually set; unset items follow Tools and Global'
                        : 'Follows Tools and Global; tap to restyle only this group',
                  )),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showCardStyleEditorSheet(
                    context,
                    scope: CardStyleScope.tools,
                    slotId: group.slotId,
                    slotLabel: group.title,
                  ),
                ),
              ),
          ],
          if (widget.slotId == null &&
              _scope == CardStyleScope.home) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            for (final (String slot, String label) in const <(String, String)>[
              ('home.connection', '连接状态'),
              ('home.traffic', '流量与会话'),
              ('home.exit', '默认出口'),
              ('home.otherRoutes', '其他路线'),
              ('home.network', '网络出口'),
            ])
              Material(
                color: Colors.transparent,
                child: ListTile(
                  key: ValueKey<String>('card-home-slot-$slot'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                      context.pick('$label · 单独设置', '$label · Individual')),
                  subtitle: Text(context.pick(
                    _draftConfig.hasOverride(slotId: slot)
                        ? '已单独设置，未设置项跟随首页与全局'
                        : '暂跟随首页与全局，点开单独改这一张',
                    _draftConfig.hasOverride(slotId: slot)
                        ? 'Individually set; unset items follow Home and Global'
                        : 'Follows Home and Global; tap to restyle only this card',
                  )),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showCardStyleEditorSheet(
                    context,
                    scope: CardStyleScope.home,
                    slotId: slot,
                    slotLabel: label,
                  ),
                ),
              ),
          ],
        ] else
          _scrollSection(context, resolved),
        const SizedBox(height: AppSpacing.lg),
        _resetRow(context),
      ],
    );
  }

  /// 外卡样式 / 滚动卡切换按键：两边设置整屏分开、各自
  /// 独立滚动，预览与作用范围共用。以后再加卡样式，
  /// 在这里加一个按键、设置仍与现有两边区分。
  Widget _editorPageSwitch(BuildContext context) {
    final SkyPalette palette = context.palette;
    Widget pageButton(bool scroll, String zh, String en, String keyName) {
      final bool selected = _showScrollSettings == scroll;
      return Expanded(
        child: FilledButton(
          key: ValueKey<String>(keyName),
          style: FilledButton.styleFrom(
            backgroundColor:
                selected ? palette.primarySolid : palette.surfaceMuted,
            foregroundColor: selected ? palette.onPrimary : palette.textPrimary,
            elevation: 0,
          ),
          onPressed: () => setState(() => _showScrollSettings = scroll),
          child: Text(context.pick(zh, en)),
        ),
      );
    }

    return Row(
      children: <Widget>[
        pageButton(false, '外卡样式', 'Outer Card', 'card-editor-page-outer'),
        const SizedBox(width: AppSpacing.sm),
        pageButton(true, '滚动卡', 'Scrolling Card', 'card-editor-page-scroll'),
      ],
    );
  }

  // ---- scroll card settings ----------------------------------------------
  //
  // 滚动卡定版（2027-01-02）：默认全部卡滚动；设置就在
  // 调色板卡样式编辑里，应用范围沿用现有分层（上方作用
  // 范围：全局=全部卡、类型范围=该类卡、单张卡槽位=
  // 只这一张）。所有控件走 _editCustom 稀疏 diff，点
  // 保存才生效、可撤销；吸顶预览里的滚动屏随草稿实时变。

  /// 可勾选展示的卡上开关（id 与契约一致）。「更多」不
  /// 可取消——定版是固定开关都可取消、只留更多。
  static const List<(String, String, String)> _scrollControls =
      <(String, String, String)>[
    ('palette', '调色板', 'Palette'),
    ('expand', '展开', 'Expand'),
    ('mainSwitch', '主开关', 'Main Switch'),
    ('favorite', '收藏', 'Favorite'),
    ('drag', '拖拽', 'Drag Handle'),
    ('status', '状态', 'Status'),
    ('history', '历史', 'History'),
    ('primary', '主操作（编辑/测速/更新）', 'Primary Action'),
    ('extra', '附加操作', 'Extra Actions'),
    ('remove', '移除', 'Remove'),
    ('more', '更多', 'More'),
  ];

  /// 可拖拽排序的开关默认顺序：列表越靠上，卡上越靠右
  /// （开关在下区同行横排、填不下到上方行继续，紧挨最右下
  /// 「更多」）；历史固定左下、更多固定最右下，调色板在
  /// 标题左、展开在右，都不进排序列表。
  static const List<String> _defaultControlOrder = <String>[
    'primary',
    'extra',
    'remove',
    'mainSwitch',
    'favorite',
    'drag',
    'status',
  ];

  static (String, String) _controlLabel(String id) {
    for (final (String cid, String zh, String en) in _scrollControls) {
      if (cid == id) return (zh, en);
    }
    return (id, id);
  }

  Widget _scrollSection(BuildContext context, ResolvedCardStyle resolved) {
    final CardCustomStyle c = _effectiveCustom(context);
    final ScrollCardSettings s = c.scrollSettings;
    final Set<String> written = _patch.custom?.setKeys ?? const <String>{};
    void edit(CardCustomStyle Function(CardCustomStyle) fn) =>
        _editCustom(context, fn);
    void editSlider(CardCustomStyle Function(CardCustomStyle) fn) =>
        _editCustom(context, fn, pushUndo: false);

    // 滚动开关的作用面文案：单张卡范围只停这一张，类型
    // 范围停该类卡，全局停全部卡——写清免得误关一片。
    final String scrollScopeZh = widget.slotId != null
        ? '只停这一张卡，其他卡照常滚动'
        : _scope == CardStyleScope.global
            ? '停全部卡的滚动'
            : '停${_scope.label}类卡的滚动，其他类照常';
    final String scrollScopeEn = widget.slotId != null
        ? 'Stops only this card; others keep scrolling'
        : _scope == CardStyleScope.global
            ? 'Stops scrolling on all cards'
            : 'Stops scrolling on ${_scope.labelEn} cards only';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _sectionTitle(context, '滚动卡', 'Scrolling Card'),
        _hint(context, '只改中间滚动屏；屏外自动停，按住暂停。'),
        _group(
          context,
          'scroll',
          '滚动方式与行数',
          'Scroll Mode & Lines',
          modified: written.intersection(<String>{
            'scrollMode',
            'scrollLines',
            'scrollShowAll',
            'scrollInterval',
            'scrollSpeed',
            'scrollEnabled',
            'scrollHistoryEnabled',
            'scrollExpandScroll',
          }).isNotEmpty,
          children: <Widget>[
            _scrollChipRow<ScrollCardMode>(
              context,
              '滚动方式',
              'Scroll Mode',
              ScrollCardMode.values,
              s.mode,
              (ScrollCardMode m) => context.pick(m.label, m.labelEn),
              (ScrollCardMode m) => 'card-scroll-mode-${m.name}',
              (ScrollCardMode m) =>
                  edit((CardCustomStyle v) => v.copyWith(scrollMode: m)),
            ),
            _hint(context, '左右滚动时短消息也滚，一条接一条循环；当前选中永远第一行。'),
            Row(
              children: <Widget>[
                SizedBox(
                  width: 96,
                  child: Text(context.pick('显示行数', 'Lines Shown'),
                      style: AppText.of(context).bodySmall()),
                ),
                TextButton(
                  key: const ValueKey<String>('card-scroll-lines-minus'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(36, 36),
                  ),
                  child: const Text('−'),
                  onPressed: s.showAll || s.lines <= 1
                      ? null
                      : () => edit((CardCustomStyle v) =>
                          v.copyWith(scrollLines: s.lines - 1)),
                ),
                SizedBox(
                  width: 64,
                  child: TextFormField(
                    // 行数/范围变化时重建取新值；输入中不提交
                    // 不重建，不丢焦点。回车或点别处提交。
                    key: ValueKey<String>(
                        'card-scroll-lines-${_scope.name}-${widget.slotId}-${s.lines}'),
                    initialValue: '${s.lines}',
                    enabled: !s.showAll,
                    keyboardType: TextInputType.number,
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      isDense: true,
                      suffixText: context.pick('行', ''),
                    ),
                    onFieldSubmitted: (String text) {
                      final int? parsed = int.tryParse(text.trim());
                      if (parsed == null) return;
                      edit((CardCustomStyle v) =>
                          v.copyWith(scrollLines: parsed.clamp(1, 20)));
                    },
                  ),
                ),
                TextButton(
                  key: const ValueKey<String>('card-scroll-lines-plus'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(36, 36),
                  ),
                  child: const Text('+'),
                  onPressed: s.showAll || s.lines >= 20
                      ? null
                      : () => edit((CardCustomStyle v) =>
                          v.copyWith(scrollLines: s.lines + 1)),
                ),
                Expanded(
                  child: Text(
                    context.pick(
                        '可自己填 1–20 行，屏高固定、长行续行滚入',
                        'Type 1–20; fixed screen height, long lines '
                            'scroll their continuation in'),
                    style: AppText.of(context).caption(),
                  ),
                ),
              ],
            ),
            _switchRow(
              context,
              '展示全部（不按行数截断）',
              'Show All Lines',
              s.showAll,
              (bool on) =>
                  edit((CardCustomStyle v) => v.copyWith(scrollShowAll: on)),
              keyName: 'card-scroll-show-all',
            ),
            _hint(context, '信息比行数少时不滚、不留空白。'),
            _slider(
              context,
              '滚动间隔',
              'Scroll Interval',
              s.intervalSeconds,
              1,
              10,
              (double v) => editSlider(
                  (CardCustomStyle c2) => c2.copyWith(scrollInterval: v)),
              format: (double v) =>
                  '${v.toStringAsFixed(1)}${context.pick(' 秒', 's')}',
              keyName: 'card-scroll-interval',
            ),
            _slider(
              context,
              '滚动速度',
              'Scroll Speed',
              s.speed,
              0.25,
              3,
              (double v) => editSlider(
                  (CardCustomStyle c2) => c2.copyWith(scrollSpeed: v)),
              format: (double v) => '${v.toStringAsFixed(2)}x',
              keyName: 'card-scroll-speed',
            ),
            _switchRow(
              context,
              '启用滚动（$scrollScopeZh）',
              'Scrolling On ($scrollScopeEn)',
              s.scrollEnabled,
              (bool on) =>
                  edit((CardCustomStyle v) => v.copyWith(scrollEnabled: on)),
              keyName: 'card-scroll-enabled',
            ),
            _switchRow(
              context,
              '历史记录（左下，保留最近 50 条真变化）',
              'History (bottom-left, last 50 real changes)',
              s.historyEnabled,
              (bool on) => edit(
                  (CardCustomStyle v) => v.copyWith(scrollHistoryEnabled: on)),
              keyName: 'card-scroll-history',
            ),
            _switchRow(
              context,
              '展开时也滚动（默认展开全部显示、不滚）',
              'Keep Scrolling When Expanded',
              s.expandScroll,
              (bool on) => edit(
                  (CardCustomStyle v) => v.copyWith(scrollExpandScroll: on)),
              keyName: 'card-scroll-expand-scroll',
            ),
          ],
        ),
        _group(
          context,
          'scrollScreen',
          '滚动屏与信息颜色',
          'Scroll Screen & Info Colours',
          modified: written.intersection(<String>{
            'screenColorMode',
            'screenBuiltin',
            'screenColor',
            'infoTitleColor',
            'infoTitleSize',
            'infoContentColor',
            'infoContentSize',
            'statusTextColor',
            'statusTextSize',
          }).isNotEmpty,
          children: <Widget>[
            _scrollChipRow<ScrollScreenColorMode>(
              context,
              '滚动屏颜色',
              'Screen Colour',
              ScrollScreenColorMode.values,
              s.screenColorMode,
              (ScrollScreenColorMode m) => context.pick(m.label, m.labelEn),
              (ScrollScreenColorMode m) => 'card-screen-color-mode-${m.name}',
              (ScrollScreenColorMode m) =>
                  edit((CardCustomStyle v) => v.copyWith(screenColorMode: m)),
            ),
            if (s.screenColorMode == ScrollScreenColorMode.followTheme)
              _hint(context, '跟随主题时整屏不单独设色，信息颜色仍可单独改。'),
            if (s.screenColorMode == ScrollScreenColorMode.builtin) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  for (final ScrollScreenPalette palette
                      in scrollScreenPalettes)
                    _screenPaletteChip(context, palette,
                        selected: s.screenBuiltin == palette.id, onTap: () {
                      edit((CardCustomStyle v) =>
                          v.copyWith(screenBuiltin: palette.id));
                    }),
                ],
              ),
              _hint(context, '内置屏色整套换；单独改过的颜色优先。'),
            ],
            if (s.screenColorMode == ScrollScreenColorMode.custom)
              _scrollColorRow(
                context,
                'screen',
                '屏底色',
                'Screen Background',
                c.screenColor,
                context.palette.surfaceMuted,
                (Color color) =>
                    edit((CardCustomStyle v) => v.copyWith(screenColor: color)),
                () =>
                    edit((CardCustomStyle v) => v.copyWith(screenColor: null)),
              ),
            const SizedBox(height: AppSpacing.sm),
            Text(
                context.pick('信息文字（预设色点选，弹窗里也可自定义）',
                    'Info Text (preset swatches, custom in the picker)'),
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontWeight: FontWeight.w700)),
            _scrollColorRow(
              context,
              'infoTitle',
              '信息标题色',
              'Info Title Colour',
              c.infoTitleColor,
              context.palette.textSecondary,
              (Color color) => edit(
                  (CardCustomStyle v) => v.copyWith(infoTitleColor: color)),
              () =>
                  edit((CardCustomStyle v) => v.copyWith(infoTitleColor: null)),
            ),
            _scrollSizeRow(
              context,
              'infoTitle',
              '信息标题字号',
              'Info Title Size',
              c.infoTitleSize,
              (double v) => editSlider(
                  (CardCustomStyle c2) => c2.copyWith(infoTitleSize: v)),
              () =>
                  edit((CardCustomStyle v) => v.copyWith(infoTitleSize: null)),
            ),
            _scrollColorRow(
              context,
              'infoContent',
              '信息内容色',
              'Info Content Colour',
              c.infoContentColor,
              context.palette.textPrimary,
              (Color color) => edit(
                  (CardCustomStyle v) => v.copyWith(infoContentColor: color)),
              () => edit(
                  (CardCustomStyle v) => v.copyWith(infoContentColor: null)),
            ),
            _scrollSizeRow(
              context,
              'infoContent',
              '信息内容字号',
              'Info Content Size',
              c.infoContentSize,
              (double v) => editSlider(
                  (CardCustomStyle c2) => c2.copyWith(infoContentSize: v)),
              () => edit(
                  (CardCustomStyle v) => v.copyWith(infoContentSize: null)),
            ),
            _scrollColorRow(
              context,
              'statusText',
              '状态色（只给异常）',
              'Status Colour (alerts only)',
              c.statusTextColor,
              context.palette.warning,
              (Color color) => edit(
                  (CardCustomStyle v) => v.copyWith(statusTextColor: color)),
              () => edit(
                  (CardCustomStyle v) => v.copyWith(statusTextColor: null)),
            ),
            _scrollSizeRow(
              context,
              'statusText',
              '状态字号',
              'Status Size',
              c.statusTextSize,
              (double v) => editSlider(
                  (CardCustomStyle c2) => c2.copyWith(statusTextSize: v)),
              () =>
                  edit((CardCustomStyle v) => v.copyWith(statusTextSize: null)),
            ),
            _hint(context, '状态色只给异常；颜色可预设或自定义。'),
          ],
        ),
      ],
    );
  }

  // ---- outer-card bottom buttons ----------------------------------------
  //
  // 底部按钮属于外卡，不属于滚动屏：一行一个开关的小菜单，
  // 左拖拽把手图标（不再写「拖动」两字）、中名称、右它在
  // 卡上的样子 + 展示开关；越靠上卡上越靠右紧挨「更多」，
  // 历史固定左下、「更多」固定最右下不参与排序。展示可全
  // 取消只留「更多」，调色板/展开也在列表里。

  Widget _buttonControlsSection(BuildContext context) {
    final CardCustomStyle c = _effectiveCustom(context);
    final ScrollCardSettings s = c.scrollSettings;
    final Set<String> written = _patch.custom?.setKeys ?? const <String>{};
    final List<String> order = <String>[
      for (final String id in s.controlOrder)
        if (_defaultControlOrder.contains(id)) id,
      for (final String id in _defaultControlOrder)
        if (!s.controlOrder.contains(id)) id,
    ];
    void edit(CardCustomStyle Function(CardCustomStyle) fn) =>
        _editCustom(context, fn);

    Widget previewOf(String id) {
      final SkyPalette palette = context.palette;
      switch (id) {
        case 'palette':
          return Icon(Icons.palette_outlined,
              size: 20, color: palette.textSecondary);
        case 'expand':
          return Icon(Icons.keyboard_arrow_down,
              size: 20, color: palette.textSecondary);
        case 'favorite':
          return Icon(Icons.star_border,
              size: 20, color: palette.textSecondary);
        case 'drag':
          return Icon(Icons.drag_indicator,
              size: 20, color: palette.textSecondary);
        case 'mainSwitch':
          return Switch(
            value: true,
            onChanged: null,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          );
        default:
          return Container(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
            decoration: BoxDecoration(
              color: palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: palette.border),
            ),
            child: Text(
              context.pick(_controlLabel(id).$1, _controlLabel(id).$2),
              style: AppText.of(context).caption(),
            ),
          );
      }
    }

    Widget row(String id, {int? dragIndex}) {
      final SkyPalette palette = context.palette;
      final bool shown = id == 'more' || !s.hiddenControls.contains(id);
      return Container(
        key: ValueKey<String>(dragIndex == null
            ? 'card-control-row-$id'
            : 'card-control-order-$id'),
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          children: <Widget>[
            if (dragIndex != null)
              ReorderableDragStartListener(
                index: dragIndex,
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Icon(Icons.drag_indicator,
                      size: 20, color: palette.textSecondary),
                ),
              )
            else
              const SizedBox(width: 36),
            Expanded(
              child: Text(
                context.pick(_controlLabel(id).$1, _controlLabel(id).$2),
                style: AppText.of(context).bodySmall(),
              ),
            ),
            previewOf(id),
            const SizedBox(width: AppSpacing.sm),
            Switch(
              key: ValueKey<String>('card-control-show-$id'),
              value: shown,
              onChanged: id == 'more'
                  ? null
                  : (bool on) {
                      final Set<String> next = Set<String>.of(s.hiddenControls);
                      if (on) {
                        next.remove(id);
                      } else {
                        next.add(id);
                      }
                      next.remove('more');
                      edit((CardCustomStyle v) =>
                          v.copyWith(hiddenControls: next.toList()..sort()));
                    },
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _sectionTitle(context, '底部按钮', 'Bottom Buttons'),
        _group(
          context,
          'scrollControls',
          '展示与顺序',
          'Shown & Order',
          modified: written.intersection(
              <String>{'hiddenControls', 'controlOrder'}).isNotEmpty,
          children: <Widget>[
            _hint(context, '拖把手排序，越靠上卡上越靠右；开关关掉就不展示，只留「更多」也可以。'),
            const SizedBox(height: AppSpacing.sm),
            row('palette'),
            row('expand'),
            row('history'),
            ReorderableListView(
              key: const ValueKey<String>('card-control-order'),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: (int oldIndex, int newIndex) {
                final List<String> next = List<String>.of(order);
                final String moved = next.removeAt(oldIndex);
                next.insert(newIndex, moved);
                edit((CardCustomStyle v) => v.copyWith(controlOrder: next));
              },
              children: <Widget>[
                for (int i = 0; i < order.length; i++)
                  row(order[i], dragIndex: i),
              ],
            ),
            row('more'),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey<String>('card-control-order-reset'),
                onPressed: s.controlOrder.isEmpty
                    ? null
                    : () => edit((CardCustomStyle v) =>
                        v.copyWith(controlOrder: const <String>[])),
                child: Text(context.pick('恢复默认顺序', 'Reset Order')),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Chip row with clean per-value keys (the shared _chipRow
  /// keys by enum toString, which tests would have to spell).
  Widget _scrollChipRow<T>(
    BuildContext context,
    String zh,
    String en,
    List<T> values,
    T selected,
    String Function(T) labelOf,
    String Function(T) keyOf,
    ValueChanged<T> onPick,
  ) {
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
                      () => onPick(value), keyOf(value)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// One built-in screen palette: screen-colour dot + name,
  /// selected ring. Tapping writes only screenBuiltin.
  Widget _screenPaletteChip(
    BuildContext context,
    ScrollScreenPalette palette, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    final SkyPalette theme = context.palette;
    return InkWell(
      key: ValueKey<String>('card-screen-builtin-${palette.id}'),
      borderRadius: BorderRadius.circular(AppRadius.pill),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
        decoration: BoxDecoration(
          color: selected ? theme.capsuleSelected : theme.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(
            color: selected ? theme.primarySolid : theme.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: palette.background,
                shape: BoxShape.circle,
                border: Border.all(color: theme.borderStrong),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              context.pick(palette.label, palette.labelEn),
              style: AppText.of(context).bodySmall().copyWith(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
            ),
          ],
        ),
      ),
    );
  }

  /// Colour row for scroll settings: like _colorRow (preset
  /// swatches + RGB/HEX custom in the dialog) but nullable —
  /// null shows 跟随 and a set value can 恢复默认 (sparse diff
  /// then drops it back to following theme/builtin/layer).
  Widget _scrollColorRow(
    BuildContext context,
    String id,
    String zh,
    String en,
    Color? value,
    Color fallback,
    ValueChanged<Color> onPick,
    VoidCallback onClear,
  ) {
    final SkyPalette palette = context.palette;
    final Color current = value ?? fallback;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Text(context.pick(zh, en),
                style: AppText.of(context).bodySmall()),
          ),
          Expanded(
            child: InkWell(
              key: ValueKey<String>('card-color-$id'),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              onTap: () async {
                final Color? picked =
                    await _pickColorDialog(context, zh, en, current);
                if (picked != null && context.mounted) onPick(picked);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: current,
                        shape: BoxShape.circle,
                        border:
                            Border.all(color: palette.borderStrong, width: 1),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        value == null
                            ? context.pick('跟随', 'Following')
                            : _hexOf(current),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(context).mono(size: AppType.caption),
                      ),
                    ),
                    Text(context.pick('点选', 'Pick'),
                        style: AppText.of(context).caption()),
                  ],
                ),
              ),
            ),
          ),
          if (value != null)
            TextButton(
              key: ValueKey<String>('card-color-$id-reset'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 36),
              ),
              onPressed: onClear,
              child: Text(context.pick('恢复默认', 'Reset')),
            ),
        ],
      ),
    );
  }

  /// Font-size row for scroll info text: slider at the default
  /// 13 while following (null), 恢复默认 clears back to null.
  Widget _scrollSizeRow(
    BuildContext context,
    String id,
    String zh,
    String en,
    double? value,
    ValueChanged<double> onChanged,
    VoidCallback onClear,
  ) {
    return Row(
      children: <Widget>[
        Expanded(
          child: _slider(
            context,
            zh,
            en,
            value ?? 13,
            10,
            20,
            onChanged,
            format: (double v) => value == null
                ? context.pick('跟随', 'Auto')
                : v.toStringAsFixed(0),
            keyName: 'card-scroll-size-$id',
          ),
        ),
        if (value != null)
          TextButton(
            key: ValueKey<String>('card-scroll-size-$id-reset'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 36),
            ),
            onPressed: onClear,
            child: Text(context.pick('恢复默认', 'Reset')),
          ),
      ],
    );
  }

  // ---- sticky real-card preview -----------------------------------------

  Widget _previewSection(BuildContext context, ResolvedCardStyle resolved,
      {double maxPreviewHeight = 260}) {
    final CardKind preview = _preview;
    final ResolvedCardStyle style = resolved.forKind(preview);
    return Container(
      key: const ValueKey<String>('card-preview-sticky'),
      padding: const EdgeInsets.fromLTRB(AppSpacing.cardPadding, AppSpacing.md,
          AppSpacing.cardPadding, AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '${context.pick('真实预览', 'Live Preview')} · '
            '${context.pick(preview.label, preview.labelEn)}'
            '${_dirty ? context.pick('（未保存）', ' (unsaved)') : ''}',
            style: AppText.of(context).caption(),
          ),
          if (_kind.previewKinds.length > 1) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: <Widget>[
                for (final CardKind kind in _kind.previewKinds)
                  _chip(
                    context,
                    context.pick(kind.label, kind.labelEn),
                    preview == kind,
                    () => setState(() => _previewKind = kind),
                    'card-preview-kind-${kind.name}',
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxPreviewHeight),
            child: SingleChildScrollView(
              child: _previewCard(context, style, preview),
            ),
          ),
          // 滚动屏真实预览：真 ScrollInfoScreen + 当前草稿的
          // 滚动设置，改方式/行数/间隔/速度/屏色/信息色
          // 立刻在吸顶预览里动起来，不用保存回列表看。
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  context.pick('滚动屏预览', 'Scroll Screen Preview'),
                  style: AppText.of(context).caption(),
                ),
              ),
              _chip(
                context,
                context.pick('折叠', 'Collapsed'),
                !_scrollPreviewExpanded,
                () => setState(() => _scrollPreviewExpanded = false),
                'card-scroll-preview-collapsed',
              ),
              const SizedBox(width: AppSpacing.xs),
              _chip(
                context,
                context.pick('展开', 'Expanded'),
                _scrollPreviewExpanded,
                () => setState(() => _scrollPreviewExpanded = true),
                'card-scroll-preview-expanded',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          ScrollInfoScreen(
            key: const ValueKey<String>('card-scroll-preview'),
            lines: <ScrollInfoLine>[
              ScrollInfoLine(
                label: context.pick('当前', 'Current'),
                value: context.pick('东京 01 · 42 ms', 'Tokyo 01 · 42 ms'),
              ),
              ScrollInfoLine(
                label: context.pick('成员', 'Members'),
                value: context.pick('3 节点 · 健康 3', '3 nodes · 3 healthy'),
              ),
              ScrollInfoLine(
                label: context.pick('测速', 'Probed'),
                value:
                    context.pick('08:00 已测 · 下次 08:15', '08:00 · next 08:15'),
              ),
              ScrollInfoLine(
                label: context.pick('状态', 'Status'),
                value: context.pick('已启用 · 规则模式', 'Enabled · Rules'),
                tone: ScrollInfoTone.success,
              ),
              ScrollInfoLine(
                label: context.pick('提醒', 'Notice'),
                value: context.pick('成员有变化', 'Members changed'),
                tone: ScrollInfoTone.warning,
              ),
            ],
            settings: _effectiveCustom(context).scrollSettings,
            expanded: _scrollPreviewExpanded,
            fallbackBackground: context.palette.surfaceMuted,
            fallbackTitleColor: context.palette.textSecondary,
            fallbackContentColor: context.palette.textPrimary,
            fallbackStatusColor: context.palette.warning,
          ),
        ],
      ),
    );
  }

  /// The preview is the real card's structure (same shell
  /// padding, same full field set) with sample data, so what
  /// is pinned at the top is what the list shows.
  Widget _previewCard(
      BuildContext context, ResolvedCardStyle style, CardKind kind) {
    bool shows(CardInfoField field) => style.fields.contains(field);
    final SkyPalette outerPalette = context.palette;
    // 预览标题/属性字号读草稿有效值（base 尺寸，整体字号
    // 由卡内 scaler 叠加），改滑杆立刻可见——此前预览
    // 手写固定 AppType 字号，改了看不到变化。
    final CardVisualSpec previewSpec = style.visual(outerPalette);
    final double previewTitleSize =
        previewSpec.titleFontSize / previewSpec.fontScale;
    final double previewSubtitleSize =
        previewSpec.subtitleFontSize / previewSpec.fontScale;
    final Widget child = Builder(
      builder: (BuildContext context) {
        final SkyPalette palette = context.palette;
        Widget chip(String label) => Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm, vertical: 2),
              decoration: BoxDecoration(
                color: palette.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text(label,
                  style: AppText.of(context)
                      .caption()
                      .copyWith(fontSize: previewSubtitleSize)),
            );
        Widget nameRow(String name, List<Widget> chips, {Widget? trailing}) =>
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Wrap(
                    spacing: AppSpacing.s6,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(name,
                          style: AppText.of(context).body().copyWith(
                                fontWeight: FontWeight.w700,
                                fontSize: previewTitleSize,
                                color: previewSpec.titleColor,
                              )),
                      ...chips,
                    ],
                  ),
                ),
                if (trailing != null) trailing,
              ],
            );
        return switch (kind) {
          CardKind.pool || CardKind.proxy => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Container(
                      width: AppSpacing.iconTile,
                      height: AppSpacing.iconTile,
                      decoration: BoxDecoration(
                        color: palette.surfaceMuted,
                        borderRadius: BorderRadius.circular(AppRadius.iconTile),
                      ),
                      child: Icon(Icons.route_outlined,
                          size: 18, color: palette.primarySolid),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          nameRow(context.pick('香港池 · 示例', 'HK Pool · Sample'),
                              <Widget>[chip(context.pick('自动', 'Auto'))]),
                          if (shows(CardInfoField.route))
                            Text(context.pick('当前 东京 01', 'Current Tokyo 01'),
                                style: AppText.of(context).bodySmall().copyWith(
                                    fontSize: previewSubtitleSize,
                                    color: previewSpec.subtitleColor)),
                        ],
                      ),
                    ),
                    if (shows(CardInfoField.latency))
                      Text('42 ms',
                          style: AppText.of(context).mono(
                              size: AppType.bodyCompact,
                              color: outerPalette.latencyColor(42),
                              weight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: AppSpacing.s6),
                CardInfoView(
                  style: style,
                  items: <CardInfoItem>[
                    CardInfoItem(
                        field: CardInfoField.status,
                        label: context.pick('成员', 'Members'),
                        value:
                            context.pick('3节点 · 健康 3', '3 nodes · 3 healthy')),
                    CardInfoItem(
                        field: CardInfoField.updatedAt,
                        label: context.pick('测速', 'Probed'),
                        value: context.pick(
                            '08:00 已测 · 下次 08:15', '08:00 · next 08:15')),
                  ],
                ),
              ],
            ),
          CardKind.node => Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md, vertical: AppSpacing.s10),
              child: Row(
                children: <Widget>[
                  if (shows(CardInfoField.region))
                    Container(
                      width: AppSpacing.iconTile,
                      height: AppSpacing.iconTile,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: palette.surfaceMuted,
                        borderRadius: BorderRadius.circular(AppRadius.iconTile),
                      ),
                      child: Text('JP',
                          style: AppText.of(context)
                              .caption()
                              .copyWith(fontWeight: FontWeight.w700)),
                    )
                  else
                    const SizedBox(width: AppSpacing.iconTile),
                  const SizedBox(width: AppSpacing.s6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(context.pick('东京 01 · 示例', 'Tokyo 01 · Sample'),
                            style: AppText.of(context)
                                .body()
                                .copyWith(fontWeight: FontWeight.w700)),
                        // Mirror the real node row: protocol
                        // text + latency pill （滚动卡字段全显，
                        // 旧信息四档不再改变预览）。
                        Wrap(
                          spacing: AppSpacing.sm,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            if (shows(CardInfoField.protocol))
                              Text('VLESS',
                                  style: AppText.of(context)
                                      .bodySmall()
                                      .copyWith(
                                          fontSize: previewSubtitleSize,
                                          color: previewSpec.subtitleColor)),
                            if (shows(CardInfoField.latency)) chip('42 ms'),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Text(context.pick('展开', 'Expand'),
                      style: AppText.of(context).caption()),
                ],
              ),
            ),
          CardKind.subscription => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                nameRow(context.pick('订阅A · 示例', 'Sub A · Sample'),
                    <Widget>[chip(context.pick('订阅', 'Subscription'))]),
                // Mirror the real subscription card: host
                // line + traffic bar + updated line （字段全显，
                // 旧信息四档不再改变预览）。
                if (shows(CardInfoField.node)) ...<Widget>[
                  const SizedBox(height: AppSpacing.s6),
                  Text('example.com',
                      style: AppText.of(context).bodySmall().copyWith(
                          fontSize: previewSubtitleSize,
                          color: previewSpec.subtitleColor)),
                ],
                if (shows(CardInfoField.traffic)) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                          child: LinearProgressIndicator(
                            value: 0.35,
                            minHeight: 6,
                            backgroundColor: palette.surfaceMuted,
                            color: palette.primarySolid,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Text('35.0 / 100 GB',
                          style: AppText.of(context).mono(size: 12)),
                    ],
                  ),
                ],
                if (shows(CardInfoField.updatedAt)) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Text(context.pick('上次更新 12:30', 'Updated 12:30'),
                      style: AppText.of(context).bodySmall().copyWith(
                          fontSize: previewSubtitleSize,
                          color: previewSpec.subtitleColor)),
                ],
              ],
            ),
          CardKind.homeConnection ||
          CardKind.homeTraffic ||
          CardKind.homeExit ||
          CardKind.homeOtherRoutes ||
          CardKind.homeNetwork ||
          CardKind.home ||
          CardKind.strategyScene ||
          CardKind.strategyFlow ||
          CardKind.strategyContent ||
          CardKind.strategy ||
          CardKind.insightsNow ||
          CardKind.insights ||
          CardKind.toolsGroup ||
          CardKind.tools =>
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                nameRow(
                  switch (kind) {
                    CardKind.homeConnection =>
                      context.pick('连接状态 · 示例', 'Connection · Sample'),
                    CardKind.homeExit =>
                      context.pick('默认出口 · 示例', 'Default Exit · Sample'),
                    CardKind.homeOtherRoutes =>
                      context.pick('其他路线 · 示例', 'Other Routes · Sample'),
                    CardKind.homeNetwork =>
                      context.pick('网络出口 · 示例', 'Network Exit · Sample'),
                    CardKind.strategyScene =>
                      context.pick('当前场景 · 示例', 'Current Scene · Sample'),
                    CardKind.strategyContent =>
                      context.pick('内容区 · 示例', 'Content · Sample'),
                    CardKind.strategyFlow ||
                    CardKind.strategy =>
                      context.pick('流量走向 · 示例', 'Traffic Flow · Sample'),
                    CardKind.insightsNow ||
                    CardKind.insights =>
                      context.pick('现在 · 示例', 'Now · Sample'),
                    CardKind.toolsGroup || CardKind.tools => context.pick(
                        '${widget.slotLabel ?? '工具分组'} · 示例',
                        '${widget.slotLabel ?? 'Tools Group'} · Sample'),
                    _ => context.pick('流量与会话 · 示例', 'Traffic · Sample'),
                  },
                  <Widget>[chip(context.pick('展开', 'Expand'))],
                ),
                const SizedBox(height: AppSpacing.s6),
                Text(
                  switch (kind) {
                    CardKind.homeConnection => context.pick(
                        '已连接 · 规则模式 · 东京 01', 'Connected · Rules · Tokyo 01'),
                    CardKind.homeExit => context.pick(
                        '兜底池 · 东京 01 · 自动', 'Fallback pool · Tokyo 01 · Auto'),
                    CardKind.homeOtherRoutes =>
                      context.pick('2 个池 · 共用 2', '2 pools · 2 shared'),
                    CardKind.homeNetwork => context.pick(
                        '日本 · 203.0.113.8 · 纯净度 92',
                        'Japan · 203.0.113.8 · Purity 92'),
                    CardKind.strategyScene => context.pick(
                        '日常 · 启用 15/17 · 兜底直连',
                        'Daily · 15/17 enabled · Fallback direct'),
                    CardKind.strategyContent => context.pick(
                        '规则表 · 出口池 · 规则集 · 诊断',
                        'Rules · Pools · Rule sets · Diagnostics'),
                    CardKind.strategyFlow || CardKind.strategy => context.pick(
                        '流量入口 → 规则表 → 出口池', 'Entry → Rules → Exit pools'),
                    CardKind.insightsNow || CardKind.insights => context.pick(
                        '已连接 · 目的地 3 · 按应用 2 · 活跃连接 5',
                        'Connected · 3 destinations · 2 apps · 5 live'),
                    CardKind.toolsGroup || CardKind.tools => context.pick(
                        '组内入口行不隐藏，只改分组卡外观',
                        'Entry rows stay; only the group card restyles'),
                    _ => context.pick('↓ 12.4 MB/s · ↑ 1.2 MB/s · 活跃 8',
                        'Down 12.4 MB/s · Up 1.2 MB/s · Active 8'),
                  },
                  style: AppText.of(context).bodySmall().copyWith(
                      fontSize: previewSubtitleSize,
                      color: previewSpec.subtitleColor),
                ),
              ],
            ),
          CardKind.rule || CardKind.all => Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.s13, AppSpacing.sm, AppSpacing.s13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  nameRow(context.pick('规则 · 示例', 'Rule · Sample'),
                      <Widget>[chip(context.pick('代理', 'Proxy'))]),
                  const SizedBox(height: AppSpacing.s3),
                  CardInfoView(
                    style: style,
                    items: <CardInfoItem>[
                      CardInfoItem(
                          field: CardInfoField.route,
                          label: context.pick('匹配', 'Match'),
                          value: context.pick(
                              '域名 example.com', 'Domain example.com')),
                      CardInfoItem(
                          field: CardInfoField.route,
                          label: context.pick('出口', 'Exit'),
                          value: context.pick('香港池', 'HK Pool')),
                      CardInfoItem(
                          field: CardInfoField.node,
                          label: context.pick('当前', 'Current'),
                          value: context.pick('东京 01', 'Tokyo 01')),
                      CardInfoItem(
                          field: CardInfoField.status,
                          label: context.pick('状态', 'Status'),
                          value: context.pick('已启用', 'Enabled'),
                          tone: CardInfoTone.success),
                    ],
                  ),
                ],
              ),
            ),
        };
      },
    );
    // Same shell padding as the real card of this kind.
    final EdgeInsetsGeometry padding = switch (kind) {
      CardKind.pool ||
      CardKind.proxy ||
      CardKind.subscription ||
      CardKind.homeConnection ||
      CardKind.homeTraffic ||
      CardKind.homeExit ||
      CardKind.homeOtherRoutes ||
      CardKind.homeNetwork ||
      CardKind.home ||
      CardKind.strategyScene ||
      CardKind.strategyFlow ||
      CardKind.strategyContent ||
      CardKind.strategy ||
      CardKind.insightsNow ||
      CardKind.insights ||
      CardKind.toolsGroup ||
      CardKind.tools =>
        const EdgeInsets.all(AppSpacing.cardPadding),
      CardKind.node || CardKind.rule || CardKind.all => EdgeInsets.zero,
    };
    return SkyCard(
      key: const ValueKey<String>('card-style-preview'),
      style: style,
      // 卡高恒随内容（滚动卡），预览与真卡一致；参数仅
      // 兼容旧调用。
      ignoreFixedHeight: true,
      contentPadding: padding,
      child: child,
    );
  }

  // ---- shared controls ----------------------------------------------------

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
      visualDensity: VisualDensity.compact,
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
            () => setState(() {
              _scope = scope;
              _previewKind = null;
            }),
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

  // ---- outer-card details: collapsible groups --------------------------

  Widget _outerDetailSection(BuildContext context, ResolvedCardStyle resolved) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _sectionTitle(context, '外卡细节', 'Outer Card Details'),
        _hint(context, '选主题后直接改这里，只保存改过的项。'),
        ..._customGroups(context, resolved),
        if (_hasCustom) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          OutlinedButton(
            key: const ValueKey<String>('card-clear-custom'),
            onPressed: () => _updatePatch(
                context, (CardStylePatch p) => p.copyWith(custom: null)),
            child: Text(
                context.pick('恢复主题默认（清除改动）', 'Back to Theme (Clear Changes)')),
          ),
        ],
      ],
    );
  }

  List<Widget> _customGroups(BuildContext context, ResolvedCardStyle resolved) {
    final CardCustomStyle c = _effectiveCustom(context);
    final Set<String> written = _patch.custom?.setKeys ?? const <String>{};
    void edit(CardCustomStyle Function(CardCustomStyle) fn) =>
        _editCustom(context, fn);
    void editSlider(CardCustomStyle Function(CardCustomStyle) fn) =>
        _editCustom(context, fn, pushUndo: false);

    // Same fill inference as CardVisualSpec.resolve, so the
    // 纯色 / 渐变 chips never disagree with the preview.
    final CardCustomStyle rc = resolved.custom;
    final bool solidMode = !(rc.gradientEnabled ??
        (rc.gradientStart != null || rc.gradientEnd != null
            ? true
            : rc.backgroundColor != null
                ? false
                : CardTemplates.of(resolved.appearance, context.palette)
                        .custom!
                        .gradientEnabled ??
                    true));

    final List<(String, String, String, Set<String>, List<Widget>)> groups =
        <(String, String, String, Set<String>, List<Widget>)>[
      (
        'background',
        '背景',
        'Background',
        <String>{
          'backgroundColor',
          'backgroundOpacity',
          'gradientStart',
          'gradientEnd',
          'gradientDirection',
          'gradientEnabled',
        },
        <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 96,
                  child: Text(context.pick('填充', 'Fill'),
                      style: AppText.of(context).bodySmall()),
                ),
                _chip(
                    context,
                    context.pick('纯色', 'Solid'),
                    solidMode,
                    () => edit((CardCustomStyle s) => s.copyWith(
                        backgroundColor: s.backgroundColor,
                        gradientEnabled: false)),
                    'card-bg-solid'),
                const SizedBox(width: AppSpacing.sm),
                _chip(
                    context,
                    context.pick('渐变', 'Gradient'),
                    !solidMode,
                    () => edit((CardCustomStyle s) =>
                        s.copyWith(gradientEnabled: true)),
                    'card-bg-gradient'),
              ],
            ),
          ),
          if (solidMode)
            _colorRow(
                context,
                'background',
                '底色',
                'Background Colour',
                c.backgroundColor,
                (Color color) => edit((CardCustomStyle s) =>
                    s.copyWith(backgroundColor: color, gradientEnabled: false)))
          else ...<Widget>[
            _colorRow(
                context,
                'gradientStart',
                '渐变起色',
                'Gradient Start',
                c.gradientStart,
                (Color color) => edit((CardCustomStyle s) =>
                    s.copyWith(gradientStart: color, gradientEnabled: true))),
            _colorRow(
                context,
                'gradientEnd',
                '渐变止色',
                'Gradient End',
                c.gradientEnd,
                (Color color) => edit((CardCustomStyle s) =>
                    s.copyWith(gradientEnd: color, gradientEnabled: true))),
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
          ],
          _slider(
              context,
              '背景透明度',
              'Background Opacity',
              c.backgroundOpacity ?? 1,
              0.2,
              1,
              (double v) => editSlider(
                  (CardCustomStyle s) => s.copyWith(backgroundOpacity: v)),
              format: (double v) => '${(v * 100).round()}%'),
        ],
      ),
      (
        'border',
        '边框与形状',
        'Border & Shape',
        <String>{
          'cornerRadius',
          'borderColor',
          'borderWidth',
          'borderRainbow',
          'shadowStrength',
          'padding',
          'blurSigma',
          'starField',
        },
        <Widget>[
          _slider(
              context,
              '圆角',
              'Corner Radius',
              c.cornerRadius ?? 20,
              0,
              40,
              (double v) => editSlider(
                  (CardCustomStyle s) => s.copyWith(cornerRadius: v)),
              format: (double v) => v.round().toString()),
          _colorRow(
              context,
              'border',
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
                  editSlider((CardCustomStyle s) => s.copyWith(borderWidth: v)),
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
              (double v) => editSlider(
                  (CardCustomStyle s) => s.copyWith(shadowStrength: v)),
              format: (double v) => '${(v * 100).round()}%'),
          _slider(
              context,
              '内边距',
              'Padding',
              c.padding ?? 18,
              4,
              32,
              (double v) =>
                  editSlider((CardCustomStyle s) => s.copyWith(padding: v)),
              format: (double v) => v.round().toString()),
          _slider(
              context,
              '毛玻璃模糊',
              'Frosted Blur',
              c.blurSigma ?? 0,
              0,
              30,
              (double v) =>
                  editSlider((CardCustomStyle s) => s.copyWith(blurSigma: v)),
              format: (double v) => v.round().toString()),
          _switchRow(
              context,
              '星空粒子',
              'Star Particles',
              c.starField ?? false,
              (bool on) =>
                  edit((CardCustomStyle s) => s.copyWith(starField: on))),
        ],
      ),
      (
        'accent',
        '左边条',
        'Left Accent Bar',
        <String>{'showAccentBar', 'accentBarColor', 'accentBarWidth'},
        <Widget>[
          _switchRow(
              context,
              '显示左边条',
              'Show Accent Bar',
              c.showAccentBar ?? false,
              (bool on) =>
                  edit((CardCustomStyle s) => s.copyWith(showAccentBar: on))),
          _colorRow(
              context,
              'accentBar',
              '左边条颜色',
              'Accent Bar Colour',
              c.accentBarColor,
              (Color color) => edit(
                  (CardCustomStyle s) => s.copyWith(accentBarColor: color))),
          _slider(
              context,
              '左边条宽度',
              'Accent Bar Width',
              c.accentBarWidth ?? 4,
              0,
              10,
              (double v) => editSlider(
                  (CardCustomStyle s) => s.copyWith(accentBarWidth: v)),
              format: (double v) => v.toStringAsFixed(1)),
        ],
      ),
      (
        'text',
        '文字',
        'Text',
        <String>{
          'titleColor',
          'subtitleColor',
          'titleFontSize',
          'subtitleFontSize',
          'fontScale',
        },
        <Widget>[
          _colorRow(
              context,
              'title',
              '标题颜色',
              'Title Colour',
              c.titleColor,
              (Color color) =>
                  edit((CardCustomStyle s) => s.copyWith(titleColor: color))),
          _colorRow(
              context,
              'subtitle',
              '副文字颜色',
              'Subtitle Colour',
              c.subtitleColor,
              (Color color) => edit(
                  (CardCustomStyle s) => s.copyWith(subtitleColor: color))),
          _slider(
              context,
              '标题字号',
              'Title Size',
              c.titleFontSize ?? AppType.title,
              11,
              26,
              (double v) => editSlider(
                  (CardCustomStyle s) => s.copyWith(titleFontSize: v)),
              format: (double v) => v.round().toString(),
              keyName: 'card-title-font-size'),
          _slider(
              context,
              '属性字号',
              'Attribute Size',
              c.subtitleFontSize ?? AppType.bodySmall,
              9,
              20,
              (double v) => editSlider(
                  (CardCustomStyle s) => s.copyWith(subtitleFontSize: v)),
              format: (double v) => v.round().toString(),
              keyName: 'card-subtitle-font-size'),
          _slider(
              context,
              '整体字号',
              'Overall Font Scale',
              c.fontScale ?? 1,
              0.8,
              1.4,
              (double v) =>
                  editSlider((CardCustomStyle s) => s.copyWith(fontScale: v)),
              format: (double v) => '${(v * 100).round()}%'),
          _hint(context, '标题/属性字号单独调，整体字号再一起缩放。'),
        ],
      ),
      (
        'badge',
        '卡内小块',
        'In-Card Blocks',
        <String>{'badgeBackgroundColor'},
        <Widget>[
          _colorRow(
              context,
              'badgeBackground',
              '小块底色',
              'Block Background',
              c.badgeBackgroundColor,
              (Color color) => edit((CardCustomStyle s) =>
                  s.copyWith(badgeBackgroundColor: color))),
          _hint(context, '小块底色是卡内胶囊、嵌套面等小块的底色。'),
        ],
      ),
      (
        'effect',
        '边框动态效果',
        'Animated Border',
        <String>{'borderEffect', 'borderEffectSpeed', 'borderEffectIntensity'},
        <Widget>[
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
                (double v) => editSlider(
                    (CardCustomStyle s) => s.copyWith(borderEffectSpeed: v)),
                format: (double v) => '${v.toStringAsFixed(2)}x'),
            _slider(
                context,
                '效果强度',
                'Effect Intensity',
                c.borderEffectIntensity ?? 0.7,
                0,
                1,
                (double v) => editSlider((CardCustomStyle s) =>
                    s.copyWith(borderEffectIntensity: v)),
                format: (double v) => '${(v * 100).round()}%'),
            _hint(context, '动态效果只重绘边框层，不重建卡片内容；系统开启减少动态效果时自动静止。'),
          ],
        ],
      ),
    ];

    return <Widget>[
      for (final (
            String id,
            String zh,
            String en,
            Set<String> keys,
            List<Widget> children
          ) in groups)
        _group(context, id, zh, en,
            modified: written.intersection(keys).isNotEmpty,
            children: children),
    ];
  }

  Widget _group(BuildContext context, String id, String zh, String en,
      {required bool modified, required List<Widget> children}) {
    final SkyPalette palette = context.palette;
    final bool open = _openGroups.contains(id);
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      decoration: BoxDecoration(
        color: palette.surfaceMuted.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          InkWell(
            key: ValueKey<String>('card-custom-group-$id'),
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: () => setState(() {
              if (open) {
                _openGroups.remove(id);
              } else {
                _openGroups.add(id);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md, vertical: AppSpacing.s10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(context.pick(zh, en),
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontWeight: FontWeight.w700)),
                  ),
                  if (modified) ...<Widget>[
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: palette.primarySolid,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(context.pick('已改动', 'Modified'),
                        style: AppText.of(context).caption()),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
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
            child: open
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(
                        AppSpacing.md, 0, AppSpacing.md, AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _slider(BuildContext context, String zh, String en, double value,
      double min, double max, ValueChanged<double> onChanged,
      {required String Function(double) format, String? keyName}) {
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
            key: keyName == null ? null : ValueKey<String>(keyName),
            value: clamped,
            min: min,
            max: max,
            // One undo step per drag, not per tick.
            onChangeStart: (_) => _pushUndo(),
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
      ValueChanged<bool> onChanged,
      {String? keyName}) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(context.pick(zh, en),
              style: AppText.of(context).bodySmall()),
        ),
        Switch(
          key: keyName == null ? null : ValueKey<String>(keyName),
          value: value,
          onChanged: onChanged,
        ),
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

  // ---- colour point-select -----------------------------------------------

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

  static String _hexOf(Color color) =>
      '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  /// One colour row: current colour dot + hex, tap to pick.
  /// The swatch wall only exists inside the picker dialog, so
  /// the editor stays short.
  Widget _colorRow(BuildContext context, String id, String zh, String en,
      Color? value, ValueChanged<Color> onPick) {
    final SkyPalette palette = context.palette;
    final Color current = value ?? palette.primarySolid;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Text(context.pick(zh, en),
                style: AppText.of(context).bodySmall()),
          ),
          Expanded(
            child: InkWell(
              key: ValueKey<String>('card-color-$id'),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              onTap: () async {
                final Color? picked =
                    await _pickColorDialog(context, zh, en, current);
                if (picked != null && context.mounted) onPick(picked);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: current,
                        shape: BoxShape.circle,
                        border:
                            Border.all(color: palette.borderStrong, width: 1),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(_hexOf(current),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              AppText.of(context).mono(size: AppType.caption)),
                    ),
                    Text(context.pick('点选', 'Pick'),
                        style: AppText.of(context).caption()),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Swatches tap-to-apply; RGB sliders + HEX confirm with 确定.
  Future<Color?> _pickColorDialog(
      BuildContext context, String zh, String en, Color initial) {
    double r = initial.r * 255;
    double g = initial.g * 255;
    double b = initial.b * 255;
    final TextEditingController hex =
        TextEditingController(text: _hexOf(initial).substring(1));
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
              title: Text(context.pick(zh, en)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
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
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      children: <Widget>[
                        for (final Color swatch in _swatches)
                          InkWell(
                            key: ValueKey<String>(
                                'card-swatch-${_hexOf(swatch).substring(1)}'),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            onTap: () =>
                                Navigator.of(dialogContext).pop(swatch),
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: swatch,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: current == swatch
                                      ? context.palette.primarySolid
                                      : context.palette.borderStrong,
                                  width: current == swatch ? 2.5 : 1,
                                ),
                              ),
                            ),
                          ),
                      ],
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
                        final int? parsed =
                            int.tryParse(text.trim(), radix: 16);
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
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(context.pick('取消', 'Cancel')),
                ),
                FilledButton(
                  key: const ValueKey<String>('card-color-confirm'),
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

  // ---- preset library (draft edits, emitted on save) ----------------------

  Widget _presetSection(BuildContext context, ResolvedCardStyle resolved) {
    final CardPresetLibrary library = _draftLibrary!;
    final SkyPalette palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _sectionTitle(context, '我的模板', 'My Templates'),
        if (library.presets.isEmpty)
          _hint(context, '还没有保存的模板。选主题改好后，点下面保存为新模板。'),
        for (final CardStylePreset preset in library.presets)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                _presetSwatch(context, preset),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(preset.name,
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600)),
                ),
                TextButton(
                  key: ValueKey<String>('card-preset-apply-${preset.id}'),
                  onPressed: () => _setPatch(context, preset.patch,
                      status: context.pick('已应用「${preset.name}」，保存后生效',
                          'Applied ${preset.name}, save to keep')),
                  child: Text(context.pick('应用', 'Apply')),
                ),
                TextButton(
                  key: ValueKey<String>('card-preset-rename-${preset.id}'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 36),
                  ),
                  onPressed: () => _renamePreset(context, preset),
                  child: Text(context.pick('重命名', 'Rename')),
                ),
                TextButton(
                  key: ValueKey<String>('card-preset-delete-${preset.id}'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 36),
                    foregroundColor: palette.danger,
                  ),
                  onPressed: () => _confirmDeletePreset(context, preset),
                  child: Text(context.pick('删除', 'Delete')),
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        FilledButton(
          key: const ValueKey<String>('card-save-preset'),
          onPressed: () => _saveCurrentPreset(context, resolved),
          child: Text(context.pick(
              '保存当前设置为新模板', 'Save Current Settings as New Template')),
        ),
      ],
    );
  }

  Future<void> _renamePreset(
      BuildContext context, CardStylePreset preset) async {
    final TextEditingController name = TextEditingController(text: preset.name);
    final String? chosen = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('重命名模板', 'Rename Template')),
        content: TextField(
          key: const ValueKey<String>('card-preset-rename-name'),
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
            key: const ValueKey<String>('card-preset-rename-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(name.text),
            child: Text(context.pick('保存', 'Save')),
          ),
        ],
      ),
    );
    if (chosen == null || chosen.trim().isEmpty || !context.mounted) return;
    final CardPresetLibrary next =
        _draftLibrary!.rename(preset.id, chosen.trim());
    _editLibrary(
        next,
        context.pick('已重命名为「${chosen.trim()}」，保存后生效',
            'Renamed to ${chosen.trim()}, save to keep'));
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
    final CardPresetLibrary library = _draftLibrary!;
    final String scopeName = widget.slotId != null
        ? (widget.slotLabel ?? context.pick('此处', 'Here'))
        : context.pick(_scope.label, _scope.labelEn);
    final TextEditingController name = TextEditingController(
        text: library.uniqueName('${resolved.appearance.label} · $scopeName'));
    final String? chosen = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('保存为新模板', 'Save as New Template')),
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
    // A named preset is standalone, so it stores the complete
    // look; applying it later still writes only the diff.
    final CardPresetLibrary next = library.save(
      chosen,
      CardTemplates.materializeResolved(resolved, context.palette),
    );
    _editLibrary(
        next,
        context.pick('已保存「${next.presets.last.name}」到我的模板，点保存后写入',
            'Saved ${next.presets.last.name}, tap Save to write'));
  }

  Future<void> _confirmDeletePreset(
      BuildContext context, CardStylePreset preset) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('删除模板', 'Delete Template')),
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
    _editLibrary(
        _draftLibrary!.delete(preset.id),
        context.pick('已删除「${preset.name}」，保存后生效',
            'Deleted ${preset.name}, save to keep'));
  }

  Widget _resetRow(BuildContext context) {
    final bool isGlobal =
        widget.slotId == null && _scope == CardStyleScope.global;
    final String label = isGlobal
        ? context.pick('恢复出厂默认', 'Restore Factory Default')
        : context.pick('恢复默认（跟随全局）', 'Reset (Follow Global)');
    return OutlinedButton(
      key: const ValueKey<String>('card-reset-layer'),
      onPressed: () async {
        if (isGlobal) {
          final bool? confirmed = await showDialog<bool>(
            context: context,
            builder: (BuildContext dialogContext) => AlertDialog(
              title: Text(context.pick('恢复出厂默认', 'Restore Factory')),
              content: Text(context.pick(
                  '全局卡片样式回到「奶油渐变」与滚动卡默认？各范围与每处的单独设置不受影响。',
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
        _pushUndo();
        setState(() {
          _draftConfig =
              _draftConfig.resetLayer(scope: _scope, slotId: widget.slotId);
          _status = context.pick('已恢复默认，保存后生效', 'Reset, save to apply');
        });
      },
      child: Text(label),
    );
  }
}

/// Opens the one card-style editor template for a single card
/// ([slotId]) or a whole [scope]: the same [CardStylePicker]
/// the settings page embeds, in a bottom sheet. Edits preview
/// on the pinned real-card mock inside the sheet and reach the
/// app-wide provider only on 保存； 取消 closes without writing.
/// No second, trimmed editor exists for single cards.
Future<void> showCardStyleEditorSheet(
  BuildContext context, {
  CardStyleScope scope = CardStyleScope.global,
  String? slotId,
  String? slotLabel,
}) {
  final CardStyleConfig config = context.cardStyleConfig;
  final CardPresetLibrary library = context.cardPresetLibrary;
  // Capture the provider setters now: the entry that opened
  // this sheet may unmount before 保存 (list rebuild), and a
  // stale-context lookup then would drop the save silently.
  final ValueChanged<CardStyleConfig>? setConfig =
      context.cardStyleConfigSetter;
  final ValueChanged<CardPresetLibrary>? setLibrary =
      context.cardPresetLibrarySetter;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.palette.sheetBackground,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
    ),
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.92,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  slotId != null
                      ? sheetContext.pick('单卡样式', 'Card Style')
                      : sheetContext.pick('卡片样式', 'Card Style'),
                  style: AppText.of(sheetContext)
                      .sectionTitle()
                      .copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: AppSpacing.md),
                Flexible(
                  child: CardStylePicker(
                    config: config,
                    library: library,
                    initialScope: scope,
                    slotId: slotId,
                    slotLabel: slotLabel,
                    initiallyExpanded: true,
                    title: slotLabel == null
                        ? sheetContext.pick('卡片样式', 'Card Style')
                        : sheetContext.pick(
                            '卡片样式 · $slotLabel', 'Card Style · $slotLabel'),
                    onConfigChanged: (CardStyleConfig next) {
                      setConfig?.call(next);
                    },
                    onLibraryChanged: (CardPresetLibrary next) {
                      setLibrary?.call(next);
                    },
                    onSaved: () => Navigator.of(sheetContext).pop(),
                    onCancelled: () => Navigator.of(sheetContext).pop(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Small per-card style entry (调色板图标锚点）: opens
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
    // 按钮只展示文字定版的例外：调色板与展开是图标锚点，
    // 调色板只留图标不写「调色板」三字；已单独设置时
    // 实心图标 + 强调色区分（同首页样式按钮）。
    return TextButton(
      key: ValueKey<String>('card-style-entry-$slotId'),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        // 图标统一：compact 调色板全卡 36×28+图标 20。
        minimumSize: Size(compact ? 36 : 0,
            compact ? SkyCardTemplate.expandCapsuleHeight : 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: overridden
            ? context.palette.primarySolid
            : context.palette.textMuted,
      ),
      onPressed: () => showCardStyleEditorSheet(
        context,
        scope: scope,
        slotId: slotId,
        slotLabel: slotLabel,
      ),
      child: Tooltip(
        message: context.pick('调色板', 'Palette'),
        child: Icon(
          overridden ? Icons.palette : Icons.palette_outlined,
          size: 20,
          semanticLabel: context.pick('调色板', 'Palette'),
        ),
      ),
    );
  }
}
