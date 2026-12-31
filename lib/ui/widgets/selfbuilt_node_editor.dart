import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../core/models.dart';
import '../../core/selfbuilt_node_schema.dart';
import 'common_widgets.dart';

/// 自建节点编辑器：新建和编辑共用一个 sheet。
///
/// 界面完全按 [SelfBuiltNodeRegistry] 的字段规格渲染（注册表 +
/// 字段规格 + 条件显隐，借鉴 AsteriskBOX 出站编辑器）：切协议、
/// 切传输、开关 TLS 时，条件组的草稿都保留，切回来还在；
/// 保存前走三层校验（字段 / 节点 / 整包编译），问题一次列全，
/// 名称和已有节点冲突会直接报错。保存成功把组装好的
/// [ProxyNode] 通过 Navigator 返回，落盘由调用方负责。
class SelfBuiltNodeEditorSheet extends StatefulWidget {
  const SelfBuiltNodeEditorSheet({
    super.key,
    this.initial,
    required this.existingNames,
  });

  /// 编辑时传已有节点；新建传 null。
  final ProxyNode? initial;

  /// 已有节点名集合，用于名称唯一校验。编辑时传全部或除自己
  /// 外都行（与自己同名不算冲突）。
  final Set<String> existingNames;

  static Future<ProxyNode?> show(
    BuildContext context, {
    ProxyNode? initial,
    required Set<String> existingNames,
  }) {
    return showModalBottomSheet<ProxyNode>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) => SelfBuiltNodeEditorSheet(
        initial: initial,
        existingNames: existingNames,
      ),
    );
  }

  @override
  State<SelfBuiltNodeEditorSheet> createState() =>
      _SelfBuiltNodeEditorSheetState();
}

class _SelfBuiltNodeEditorSheetState extends State<SelfBuiltNodeEditorSheet> {
  late final bool _unsupportedInitial = widget.initial != null &&
      !SelfBuiltNodeRegistry.supports(widget.initial!.protocol);

  late SelfBuiltNodeDraft _draft = _unsupportedInitial
      ? SelfBuiltNodeDraft.blank(ProxyProtocol.vless)
      : widget.initial == null
          ? SelfBuiltNodeDraft.blank(ProxyProtocol.vless)
          : SelfBuiltNodeDraft.fromNode(widget.initial!);

  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  List<SelfBuiltFieldError> _errors = const <SelfBuiltFieldError>[];
  bool _showSecrets = false;
  late bool _advancedExpanded = _hasNonDefaultAdvanced();

  bool get _isEditing => widget.initial != null;

  TextEditingController _controllerFor(SelfBuiltFieldSpec field) {
    return _controllers.putIfAbsent(
      field.id,
      () => TextEditingController(text: _draft.text(field.id)),
    );
  }

  bool _hasNonDefaultAdvanced() {
    for (final SelfBuiltFieldSpec f in _draft.spec.fields) {
      if (f.section != SelfBuiltSection.advanced) continue;
      if (_draft.text(f.id) != f.defaultValue &&
          _draft.text(f.id).trim().isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    for (final TextEditingController c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _setField(String fieldId, String value) {
    setState(() {
      _draft.setText(fieldId, value);
      // 改过的字段先撤掉它的旧错误；其余错误保留到下次保存复核。
      _errors = _errors
          .where((SelfBuiltFieldError e) => e.fieldId != fieldId)
          .toList();
    });
  }

  void _setBool(SelfBuiltFieldSpec field, bool value) {
    // HTTP 的 HTTPS 开关：端口还停在默认时跟着换（8080 <-> 443），
    // 自己改过的端口不动。
    if (field.id == 'tls' && _draft.protocol == ProxyProtocol.http) {
      final String port = _draft.text('port').trim();
      if (value && port == '8080') _syncPort('443');
      if (!value && port == '443') _syncPort('8080');
    }
    setState(() {
      _draft.setBool(field.id, value);
      _errors = _errors
          .where((SelfBuiltFieldError e) => e.fieldId != field.id)
          .toList();
    });
  }

  void _syncPort(String port) {
    _draft.setText('port', port);
    final TextEditingController? c = _controllers['port'];
    if (c != null && c.text != port) {
      c.value = TextEditingValue(
        text: port,
        selection: TextSelection.collapsed(offset: port.length),
      );
    }
  }

  void _switchProtocol(ProxyProtocol next) {
    if (next == _draft.protocol) return;
    setState(() {
      _draft.switchProtocol(next);
      _errors = const <SelfBuiltFieldError>[];
      _syncPort(_draft.text('port'));
      if (_hasNonDefaultAdvanced()) _advancedExpanded = true;
    });
  }

  void _save() {
    // 控制器是文本字段的事实源，保存前同步回草稿（onChanged
    // 已同步，这里兜底程序化改动）。
    for (final MapEntry<String, TextEditingController> e
        in _controllers.entries) {
      _draft.setText(e.key, e.value.text);
    }
    final SelfBuiltValidationResult result = validateSelfBuiltDraft(
      _draft,
      existingNames: widget.existingNames,
      initial: widget.initial,
    );
    if (!result.isValid) {
      setState(() {
        _errors = result.errors;
        // 错误在「更多设置」里时自动展开，别让用户找不到。
        final Set<String> advancedIds = _draft.spec.fields
            .where((SelfBuiltFieldSpec f) =>
                f.section == SelfBuiltSection.advanced)
            .map((SelfBuiltFieldSpec f) => f.id)
            .toSet();
        if (result.errors
            .any((SelfBuiltFieldError e) => advancedIds.contains(e.fieldId))) {
          _advancedExpanded = true;
        }
      });
      return;
    }
    Navigator.of(context).pop(result.node);
  }

  String? _errorFor(String fieldId) {
    for (final SelfBuiltFieldError e in _errors) {
      if (e.fieldId == fieldId) return e.message;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.92,
          ),
          child: SingleChildScrollView(
            key: const ValueKey<String>('selfbuilt-editor-scroll'),
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.cardPadding,
              AppSpacing.s10,
              AppSpacing.cardPadding,
              AppSpacing.xl,
            ),
            child: Column(
              key: const ValueKey<String>('selfbuilt-editor'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                      color: context.palette.borderStrong,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                if (_unsupportedInitial)
                  _buildUnsupported(context)
                else
                  ..._buildEditor(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnsupported(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '这个节点不能在这里编辑',
          style: AppText.of(context)
              .pageTitle()
              .copyWith(fontSize: AppType.metricLarge),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '自建节点编辑器支持 VLESS / VMess / Trojan / Shadowsocks / '
          'Hysteria2 / TUIC / AnyTLS / SOCKS / HTTP 九个协议；'
          '这个节点是 ${widget.initial!.protocol.wireName}，不在支持范围里。'
          'WireGuard 请走「端点网络」添加。',
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.lg),
        SkyPrimaryButton(
          label: '关闭',
          expand: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  List<Widget> _buildEditor(BuildContext context) {
    final SelfBuiltProtocolSpec spec = _draft.spec;
    return <Widget>[
      Text(
        _isEditing ? '编辑自建节点' : '新建自建节点',
        style: AppText.of(context)
            .pageTitle()
            .copyWith(fontSize: AppType.metricLarge),
      ),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '自己填服务器参数建的节点，不跟订阅走，订阅更新不会把它冲掉。'
        '保存前会查必填项和名称重复，并把整份配置编译一遍，确认内核真能用才保存。'
        '带 * 的是必填；每项下面都写了它是干什么的，不确定的先别改。',
        style: AppText.of(context).bodySmall(),
      ),
      const SizedBox(height: AppSpacing.lg),
      Text('协议', style: AppText.of(context).sectionTitle()),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '选服务商给你的那种协议。切换协议时名称、服务器和填过的同名字段会保留，'
        '但凭据要按新协议重新核对。',
        style: AppText.of(context).caption(),
      ),
      const SizedBox(height: AppSpacing.sm),
      Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: <Widget>[
          for (final SelfBuiltProtocolSpec p in SelfBuiltNodeRegistry.specs)
            _protocolChip(context, p),
        ],
      ),
      const SizedBox(height: AppSpacing.sm),
      Text(spec.summary, style: AppText.of(context).caption()),
      for (final SelfBuiltSection section in SelfBuiltSection.values)
        ..._buildSection(context, section),
      if (_errors.isNotEmpty) ...<Widget>[
        const SizedBox(height: AppSpacing.lg),
        Container(
          key: const ValueKey<String>('selfbuilt-errors'),
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: context.palette.danger.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: context.palette.danger.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '还有 ${_errors.length} 个问题，改完再保存：',
                style: AppText.of(context)
                    .sectionTitle()
                    .copyWith(color: context.palette.danger),
              ),
              const SizedBox(height: AppSpacing.xs),
              for (final SelfBuiltFieldError e in _errors)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                  child: Text(
                    '· ${e.message}',
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(color: context.palette.danger),
                  ),
                ),
            ],
          ),
        ),
      ],
      const SizedBox(height: AppSpacing.lg),
      SkyPrimaryButton(
        key: const ValueKey<String>('selfbuilt-save'),
        label: _isEditing ? '保存修改' : '保存节点',
        expand: true,
        onPressed: _save,
      ),
      const SizedBox(height: AppSpacing.sm),
      Center(
        child: TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            '取消',
            style: AppText.of(context).body(context.palette.textSecondary),
          ),
        ),
      ),
    ];
  }

  Widget _protocolChip(BuildContext context, SelfBuiltProtocolSpec p) {
    final bool selected = p.protocol == _draft.protocol;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? AppColors.accent.withValues(alpha: 0.16)
            : context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          key: ValueKey<String>('selfbuilt-protocol-${p.protocol.wireName}'),
          onTap: () => _switchProtocol(p.protocol),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(
                color: selected
                    ? AppColors.accent.withValues(alpha: 0.6)
                    : context.palette.border,
              ),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  p.label,
                  style: AppText.of(context)
                      .bodySmall(
                        selected
                            ? context.palette.textPrimary
                            : context.palette.textSecondary,
                      )
                      .copyWith(
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildSection(BuildContext context, SelfBuiltSection section) {
    final List<SelfBuiltFieldSpec> fields =
        _draft.spec.visibleFieldsIn(section, _draft);
    if (fields.isEmpty) return const <Widget>[];
    final bool isAdvanced = section == SelfBuiltSection.advanced;
    final List<Widget> fieldWidgets = <Widget>[
      for (final SelfBuiltFieldSpec f in fields) _buildField(context, f),
      if (section == SelfBuiltSection.protocol &&
          fields.any((SelfBuiltFieldSpec f) => f.secret))
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            key: const ValueKey<String>('selfbuilt-toggle-secrets'),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () => setState(() => _showSecrets = !_showSecrets),
            icon: Icon(
              _showSecrets
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 17,
            ),
            label: Text(_showSecrets ? '隐藏凭据' : '显示凭据'),
          ),
        ),
    ];
    return <Widget>[
      const SizedBox(height: AppSpacing.lg),
      if (isAdvanced)
        InkWell(
          key: const ValueKey<String>('selfbuilt-advanced-toggle'),
          onTap: () => setState(() => _advancedExpanded = !_advancedExpanded),
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(section.title,
                          style: AppText.of(context).sectionTitle()),
                      Text(section.description,
                          style: AppText.of(context).caption()),
                    ],
                  ),
                ),
                Icon(
                  _advancedExpanded
                      ? Icons.expand_less_outlined
                      : Icons.expand_more_outlined,
                  color: context.palette.textSecondary,
                ),
              ],
            ),
          ),
        )
      else ...<Widget>[
        Text(section.title, style: AppText.of(context).sectionTitle()),
        const SizedBox(height: AppSpacing.xxs),
        Text(section.description, style: AppText.of(context).caption()),
      ],
      const SizedBox(height: AppSpacing.sm),
      if (!isAdvanced || _advancedExpanded) ...fieldWidgets,
    ];
  }

  Widget _buildField(BuildContext context, SelfBuiltFieldSpec field) {
    final String? error = _errorFor(field.id);
    final Widget input = switch (field.kind) {
      SelfBuiltFieldKind.boolean => _buildSwitch(context, field),
      SelfBuiltFieldKind.select => _buildSelect(context, field, error),
      _ => _buildText(context, field, error),
    };
    return Padding(
      key: ValueKey<String>('selfbuilt-field-wrap-${field.id}'),
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          input,
          const SizedBox(height: AppSpacing.xs),
          Text(field.help, style: AppText.of(context).caption()),
          if (error != null && field.kind == SelfBuiltFieldKind.boolean)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xxs),
              child: Text(
                error,
                style: AppText.of(context)
                    .caption()
                    .copyWith(color: context.palette.danger),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSwitch(BuildContext context, SelfBuiltFieldSpec field) {
    final bool value = _draft.boolean(field.id);
    return SwitchListTile(
      key: ValueKey<String>('selfbuilt-field-${field.id}'),
      contentPadding: EdgeInsets.zero,
      title: Text(
        field.required ? '${field.label} *' : field.label,
        style: AppText.of(context).body(),
      ),
      subtitle: field.locked
          ? Text('这个协议必须开，不能关。', style: AppText.of(context).caption())
          : null,
      value: value,
      onChanged: field.locked ? null : (bool v) => _setBool(field, v),
    );
  }

  Widget _buildSelect(
    BuildContext context,
    SelfBuiltFieldSpec field,
    String? error,
  ) {
    final String current = _draft.text(field.id);
    final List<SelfBuiltFieldOption> options = <SelfBuiltFieldOption>[
      if (!field.options.any((SelfBuiltFieldOption o) => o.value == current))
        SelfBuiltFieldOption(current, '当前值：$current（不支持，请改）'),
      ...field.options,
    ];
    return DropdownButtonFormField<String>(
      key: ValueKey<String>('selfbuilt-select-${field.id}-$current'),
      initialValue: current,
      isExpanded: true,
      style: AppText.of(context).body(),
      decoration: skyInputDecoration(
        context,
        label: field.required ? '${field.label} *' : field.label,
      ).copyWith(errorText: error),
      items: <DropdownMenuItem<String>>[
        for (final SelfBuiltFieldOption o in options)
          DropdownMenuItem<String>(
            value: o.value,
            child: Text(o.label, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: field.locked
          ? null
          : (String? value) {
              if (value != null) _setField(field.id, value);
            },
    );
  }

  Widget _buildText(
    BuildContext context,
    SelfBuiltFieldSpec field,
    String? error,
  ) {
    final bool multiline = field.kind == SelfBuiltFieldKind.multiline ||
        field.kind == SelfBuiltFieldKind.keyValue;
    return TextField(
      key: ValueKey<String>('selfbuilt-field-${field.id}'),
      controller: _controllerFor(field),
      enabled: !field.locked,
      obscureText: field.secret && !_showSecrets,
      minLines: multiline ? 3 : 1,
      maxLines: multiline ? 8 : 1,
      keyboardType: switch (field.kind) {
        SelfBuiltFieldKind.integer => TextInputType.number,
        SelfBuiltFieldKind.multiline ||
        SelfBuiltFieldKind.keyValue =>
          TextInputType.multiline,
        _ => field.id == 'server' || field.id == 'sni'
            ? TextInputType.url
            : TextInputType.text,
      },
      inputFormatters: field.kind == SelfBuiltFieldKind.integer
          ? <TextInputFormatter>[FilteringTextInputFormatter.digitsOnly]
          : null,
      autocorrect: false,
      enableSuggestions: !field.secret,
      style: AppText.of(context).body(),
      decoration: skyInputDecoration(
        context,
        label: field.required ? '${field.label} *' : field.label,
        hint: field.hint,
      ).copyWith(errorText: error),
      onChanged: (String value) => _setField(field.id, value),
    );
  }
}
