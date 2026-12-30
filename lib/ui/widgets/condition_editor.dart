/// Shared match-condition editor: the exact rows, types, app
/// picker and validation used by 策略流分类编辑， reused by
/// 匹配模拟 / 链路追踪 test-condition input so the three surfaces
/// cannot drift into different field sets or package handling.
library;

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../platform/installed_apps.dart';
import 'common_widgets.dart' show skyInputDecoration;
import 'app_picker_sheet.dart';

typedef ConditionRow = (String, TextEditingController);

const List<(String, String, String)> kConditionTypes =
    <(String, String, String)>[
  ('domain_suffix', '域名后缀', 'example.com'),
  ('domain', '域名', 'www.example.com'),
  ('domain_keyword', '域名关键词', 'example'),
  ('domain_regex', '域名正则', r'^.*\.example\.com$'),
  ('ip_cidr', 'IP 段', '192.168.1.0/24'),
  ('port', '端口', '443'),
  ('port_range', '端口范围', '8000:9000'),
  ('network', '网络类型', 'tcp 或 udp'),
  ('protocol', '嗅探协议', 'tls / http / quic / bittorrent'),
  ('process_name', '进程名', 'chrome'),
  ('package_name', '安卓应用', 'com.example.app'),
  ('wifi_ssid', 'Wi-Fi 名称', 'MyWiFi'),
  ('source_ip_cidr', '源 IP 段', '192.168.1.0/24'),
  ('source_port', '源端口', '53'),
  ('ip_is_private', '私有 IP', '私有'),
  ('rule_set', '规则集', ''),
];

List<(String, String)> classConditions(FlowClass? c) {
  if (c == null) return <(String, String)>[('domain_suffix', '')];
  final rows = <(String, String)>[
    for (final String v in c.domainSuffixes) ('domain_suffix', v),
    for (final String v in c.domains) ('domain', v),
    for (final String v in c.domainKeywords) ('domain_keyword', v),
    for (final String v in c.domainRegexes) ('domain_regex', v),
    for (final String v in c.ipCidrs) ('ip_cidr', v),
    for (final int v in c.ports) ('port', '$v'),
    for (final String v in c.portRanges) ('port_range', v),
    for (final String v in c.networks) ('network', v),
    for (final String v in c.protocols) ('protocol', v),
    for (final String v in c.processNames) ('process_name', v),
    for (final String v in c.packageNames) ('package_name', v),
    for (final String v in c.wifiSsids) ('wifi_ssid', v),
    for (final String v in c.sourceIpCidrs) ('source_ip_cidr', v),
    for (final int v in c.sourcePorts) ('source_port', '$v'),
    if (c.ipIsPrivate != null) ('ip_is_private', c.ipIsPrivate! ? '私有' : '公网'),
    for (final String v in c.ruleSetTags) ('rule_set', v),
  ];
  return rows.isEmpty ? <(String, String)>[('domain_suffix', '')] : rows;
}

FlowClass classFromConditions(
  String id,
  String name,
  FlowLogic logic,
  List<(String, String)> rows,
  FlowClass? old, {
  bool invert = false,
}) {
  List<String> of(String type) => rows
      .where(((String, String) r) => r.$1 == type && r.$2.trim().isNotEmpty)
      .map(((String, String) r) => r.$2.trim())
      .toList();
  List<int> portsOf(String type) => of(type)
      .map((String v) => int.tryParse(v))
      .whereType<int>()
      .where((int v) => v > 0 && v <= 65535)
      .toList();
  return FlowClass(
    id: id,
    name: name,
    domains: of('domain'),
    domainSuffixes: of('domain_suffix'),
    domainKeywords: of('domain_keyword'),
    domainRegexes: of('domain_regex'),
    ipCidrs: of('ip_cidr'),
    ports: portsOf('port'),
    portRanges: of('port_range'),
    processNames: of('process_name'),
    processPaths: old?.processPaths ?? const <String>[],
    packageNames: <String>[
      for (final String v in of('package_name')) ...splitPackageNames(v),
    ],
    protocols: of('protocol'),
    networks: of('network'),
    ruleSetTags: of('rule_set'),
    wifiSsids: of('wifi_ssid'),
    sourceIpCidrs: of('source_ip_cidr'),
    sourcePorts: portsOf('source_port'),
    ipIsPrivate:
        of('ip_is_private').isEmpty ? null : of('ip_is_private').first != '公网',
    logic: logic,
    invert: invert,
  );
}

String? invalidCondition(List<ConditionRow> rows) {
  for (final ConditionRow r in rows) {
    final String v = r.$2.text.trim();
    if (v.isEmpty) continue;
    switch (r.$1) {
      case 'port':
      case 'source_port':
        final int? port = int.tryParse(v);
        if (port == null || port < 1 || port > 65535) {
          return '端口「$v」无效，应为 1–65535 的数字';
        }
      case 'port_range':
        final List<String> parts = v.split(':');
        final int? a = parts.length == 2 ? int.tryParse(parts[0]) : null;
        final int? b = parts.length == 2 ? int.tryParse(parts[1]) : null;
        if (a == null || b == null || a < 1 || b > 65535 || a > b) {
          return '端口范围「$v」无效，应形如 8000:9000';
        }
      case 'ip_cidr':
      case 'source_ip_cidr':
        final List<String> parts = v.split('/');
        final int? bits = parts.length == 2 ? int.tryParse(parts[1]) : null;
        final bool v6 = v.contains(':');
        if (bits == null || bits < 0 || bits > (v6 ? 128 : 32)) {
          return 'IP 段「$v」无效，应形如 192.168.1.0/24';
        }
      case 'domain_regex':
        try {
          RegExp(v);
        } catch (_) {
          return '域名正则「$v」无效';
        }
      case 'network':
        if (v != 'tcp' && v != 'udp') {
          return '网络类型「$v」无效，应为 tcp 或 udp';
        }
      case 'package_name':
        for (final String pkg in splitPackageNames(v)) {
          if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$')
              .hasMatch(pkg)) {
            return '应用包名「$pkg」无效，应形如 com.example.app';
          }
        }
      case 'protocol':
        const Set<String> known = <String>{
          'dns',
          'tls',
          'http',
          'quic',
          'stun',
          'bittorrent',
          'dtls',
          'ssh',
          'rdp',
          'ntp',
        };
        if (!known.contains(v.toLowerCase())) {
          return '嗅探协议「$v」不在已知列表（${known.join(' / ')}），内核可能永不命中';
        }
    }
  }
  return null;
}

/// First non-empty value of [type] in test-condition rows.
String? conditionRowValue(List<ConditionRow> rows, String type) {
  for (final ConditionRow r in rows) {
    if (r.$1 == type && r.$2.text.trim().isNotEmpty) {
      return r.$2.text.trim();
    }
  }
  return null;
}

class ConditionRowsEditor extends StatefulWidget {
  const ConditionRowsEditor({
    super.key,
    required this.rows,
    required this.onChanged,
    this.ruleSetTags = const <String>[],
    this.logic,
    this.allowedTypes,
    this.singleApp = false,
    this.appLoader = listInstalledApps,
    this.addLabel = '添加匹配条件',
    this.enabledTypes,
    this.onToggleType,
    this.typeNotes = const <String, String>{},
  });

  final List<ConditionRow> rows;
  final VoidCallback onChanged;
  final List<String> ruleSetTags;
  final FlowLogic? logic;
  final Set<String>? allowedTypes;
  final bool singleApp;
  final Future<List<InstalledApp>> Function() appLoader;
  final String addLabel;

  /// Checkable mode （链路追踪）: when non-null, each row gets a
  /// checkbox keyed by condition type; only checked types take
  /// part in the test. Unchecked values stay editable/retained.
  final Set<String>? enabledTypes;
  final void Function(String type, bool enabled)? onToggleType;

  /// Per-type honesty note shown under the row (e.g. real
  /// request vs rule judging), already localized by caller.
  final Map<String, String> typeNotes;

  @override
  State<ConditionRowsEditor> createState() => _ConditionRowsEditorState();
}

class _ConditionRowsEditorState extends State<ConditionRowsEditor> {
  final Map<String, InstalledApp> _appsByPackage = <String, InstalledApp>{};

  List<(String, String, String)> get _types => widget.allowedTypes == null
      ? kConditionTypes
      : kConditionTypes
          .where(((String, String, String) t) =>
              widget.allowedTypes!.contains(t.$1))
          .toList();

  void _changed() {
    setState(() {});
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final List<ConditionRow> rows = widget.rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (rows.any((ConditionRow r) => r.$1 == 'process_name'))
          Text(
            '提醒：安卓上进程名通常识别不到，按应用分流请用「安卓应用」包名条件。',
            style: AppText.of(context).caption(),
          ),
        if (rows.any((ConditionRow r) => r.$1 == 'wifi_ssid'))
          Text(
            '提醒：Wi-Fi 名称需要精确定位权限才能读到，未授权时此条件永不命中。',
            style: AppText.of(context).caption(),
          ),
        if (widget.logic == FlowLogic.and &&
            rows.any((ConditionRow r) => r.$1 == 'package_name') &&
            rows.any((ConditionRow r) =>
                r.$1 != 'package_name' && r.$2.text.trim().isNotEmpty))
          Text(
            context.pick(
              '提醒：当前是「全部命中」，应用条件还必须与其它条件同时满足，单独打开该应用不会命中。只想按应用走指定出口，请改「任一命中」或单独新建只有应用条件的分类。',
              'Note: with "match all", the app condition must also satisfy every other condition; opening the app alone will not match. Use "match any" or a separate app-only class for per-app routing.',
            ),
            style: AppText.of(context)
                .caption()
                .copyWith(color: context.palette.danger),
          ),
        if (rows.any((ConditionRow r) => r.$1 == 'ip_is_private'))
          Text(
            '提醒：私有 IP 流量由系统规则优先直连，此条件不能把局域网流量改走代理。',
            style: AppText.of(context).caption(),
          ),
        for (int i = 0; i < rows.length; i++) ...<Widget>[
          _row(context, i),
          const SizedBox(height: AppSpacing.sm),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () {
              rows.add((_types.first.$1, TextEditingController()));
              widget.onToggleType?.call(_types.first.$1, true);
              _changed();
            },
            icon: const Icon(Icons.add, size: 16),
            label: Text(widget.addLabel),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, int i) {
    final List<ConditionRow> rows = widget.rows;
    final Widget typeField = DropdownButtonFormField<String>(
      initialValue:
          _types.any(((String, String, String) t) => t.$1 == rows[i].$1)
              ? rows[i].$1
              : _types.first.$1,
      isExpanded: true,
      itemHeight: null,
      decoration: skyInputDecoration(context, label: ''),
      items: <DropdownMenuItem<String>>[
        for (final (String, String, String) t in _types)
          DropdownMenuItem<String>(
            value: t.$1,
            child: Text(t.$2,
                style: const TextStyle(fontSize: AppType.bodyCompact)),
          ),
      ],
      onChanged: (String? v) {
        if (v == null) return;
        final bool wasEnabled =
            widget.enabledTypes?.contains(rows[i].$1) ?? false;
        rows[i] = (v, rows[i].$2);
        if (widget.enabledTypes != null) {
          widget.onToggleType?.call(v, wasEnabled);
        }
        if (v == 'ip_is_private' && rows[i].$2.text != '公网') {
          rows[i].$2.text = '私有';
        }
        if (v == 'rule_set' &&
            !widget.ruleSetTags.contains(rows[i].$2.text) &&
            widget.ruleSetTags.isNotEmpty) {
          rows[i].$2.text = widget.ruleSetTags.first;
        }
        _changed();
      },
    );
    final Widget valueField = _valueField(context, i);
    final Widget? deleteButton = rows.length > 1
        ? IconButton(
            icon: const Icon(Icons.close, size: 18),
            onPressed: () {
              rows[i].$2.dispose();
              rows.removeAt(i);
              _changed();
            },
          )
        : null;
    final bool checkable = widget.enabledTypes != null;
    final bool enabled =
        !checkable || widget.enabledTypes!.contains(rows[i].$1);
    final Widget? checkbox = checkable
        ? Checkbox(
            key: ValueKey<String>('trace-check-${rows[i].$1}'),
            value: enabled,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            onChanged: (bool? v) =>
                widget.onToggleType?.call(rows[i].$1, v ?? false),
          )
        : null;
    final Widget fields = Opacity(
      opacity: enabled ? 1 : 0.55,
      child: valueField,
    );
    final Widget? status = checkable
        ? Text(
            enabled
                ? context.pick('参与测试', 'Included')
                : context.pick('不参与', 'Excluded'),
            style: AppText.of(context).caption().copyWith(
                  color: enabled
                      ? context.palette.primarySolid
                      : context.palette.textMuted,
                  fontWeight: FontWeight.w600,
                ),
          )
        : null;
    final bool stacked = MediaQuery.textScalerOf(context).scale(1) > 1.25;
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (checkbox != null) checkbox,
              Expanded(child: typeField),
              if (status != null) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                status,
              ],
              if (deleteButton != null) deleteButton,
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          fields,
          if (widget.typeNotes[rows[i].$1] != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(widget.typeNotes[rows[i].$1]!,
                  style: AppText.of(context).caption()),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (checkbox != null) checkbox,
            SizedBox(width: 118, child: typeField),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: fields),
            if (status != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.s14),
                child: status,
              ),
            if (deleteButton != null) deleteButton,
          ],
        ),
        if (widget.typeNotes[rows[i].$1] != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(widget.typeNotes[rows[i].$1]!,
                style: AppText.of(context).caption()),
          ),
      ],
    );
  }

  Widget _valueField(BuildContext context, int i) {
    final ConditionRow row = widget.rows[i];
    switch (row.$1) {
      case 'rule_set':
        return DropdownButtonFormField<String>(
          initialValue: widget.ruleSetTags.contains(row.$2.text)
              ? row.$2.text
              : (widget.ruleSetTags.isEmpty ? null : widget.ruleSetTags.first),
          isExpanded: true,
          itemHeight: null,
          decoration: skyInputDecoration(context, label: ''),
          items: <DropdownMenuItem<String>>[
            for (final String tag in widget.ruleSetTags)
              DropdownMenuItem<String>(
                value: tag,
                child: Text(tag,
                    style: const TextStyle(fontSize: AppType.bodyCompact)),
              ),
          ],
          onChanged: (String? v) {
            if (v != null) row.$2.text = v;
            _changed();
          },
        );
      case 'ip_is_private':
        return DropdownButtonFormField<String>(
          initialValue: row.$2.text == '公网' ? '公网' : '私有',
          isExpanded: true,
          itemHeight: null,
          decoration: skyInputDecoration(context, label: ''),
          items: const <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(value: '私有', child: Text('私有 IP')),
            DropdownMenuItem<String>(value: '公网', child: Text('公网 IP')),
          ],
          onChanged: (String? v) {
            if (v != null) row.$2.text = v;
            _changed();
          },
        );
      case 'package_name':
        if (widget.singleApp) {
          final String pkg = row.$2.text.trim();
          return AppPackagePickerField(
            selected: pkg.isEmpty
                ? null
                : _appsByPackage[pkg] ??
                    InstalledApp(name: pkg, packageName: pkg, isSystem: false),
            loader: widget.appLoader,
            onChanged: (InstalledApp? app) {
              if (app != null) _appsByPackage[app.packageName] = app;
              row.$2.text = app?.packageName ?? '';
              _changed();
            },
          );
        }
        return TextField(
          controller: row.$2,
          readOnly: true,
          onTap: () async {
            final List<String>? picked = await showAppPickerSheet(
              context,
              initiallySelected: splitPackageNames(row.$2.text).toSet(),
              loader: widget.appLoader,
            );
            if (picked != null) {
              row.$2.text = picked.join(', ');
              _changed();
            }
          },
          decoration: skyInputDecoration(
            context,
            label: '',
            hint: '点按选择应用',
          ).copyWith(
            suffixIcon: Icon(
              Icons.apps_outlined,
              size: 18,
              color: context.palette.textMuted,
            ),
          ),
        );
      default:
        return TextField(
          controller: row.$2,
          onChanged: (_) => widget.onChanged(),
          decoration: skyInputDecoration(
            context,
            label: '',
            hint: kConditionTypes
                .where(((String, String, String) t) => t.$1 == row.$1)
                .firstOrNull
                ?.$3,
          ),
        );
    }
  }
}
