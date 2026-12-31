/// 设置「出口风险检测」组：预置数据源勾选（默认无 key
/// 三家投票，ipapi.is 免费 key 可选填加入补字段）、
/// ipapi key 填写、网络出口检测保留时长。
///
/// 大白话用途（界面内写清，怕忘）：出口风险检测是看当前
/// 节点出口 IP 被各家数据库标成什么样——是不是机房、VPN、
/// 代理、Tor、有没有滥用记录。注册账号老被风控、验证码
/// 特别多时测一下，换节点前后对比；分数只是参考，
/// 「未检出」不等于干净。
///
/// key 安全：经 Android Keystore 加密保存
/// （data/exit_risk_keys.dart），不进设置备份、不写日志；
/// 恢复推荐只把勾选回默认三家、保留时长回 1 小时，不删 key。
/// 其他可选源本包不接，预置表（kExitRiskSourcePresets）
/// 留扩展位。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/exit_probe_cache.dart' show ExitProbeRetention;
import '../../data/exit_risk.dart';
import '../../data/exit_risk_keys.dart';
import '../pages/settings_page.dart'
    show SkyDropdownRow, SkyGroupCard, SkyRow, skyOutlineInputDecoration;
import 'common_widgets.dart' show showSkySnackBar;

class ExitRiskSettingsGroup extends StatefulWidget {
  const ExitRiskSettingsGroup({
    super.key,
    required this.enabledSourceIds,
    required this.retentionMinutes,
    required this.onSourcesChanged,
    required this.onRetentionChanged,
    this.keyStore,
  });

  final List<String> enabledSourceIds;
  final int retentionMinutes;
  final ValueChanged<List<String>> onSourcesChanged;
  final ValueChanged<int> onRetentionChanged;

  /// 测试注入；生产用进程级 Keystore 存储。
  final ExitRiskKeyStore? keyStore;

  @override
  State<ExitRiskSettingsGroup> createState() => _ExitRiskSettingsGroupState();
}

class _ExitRiskSettingsGroupState extends State<ExitRiskSettingsGroup> {
  late final ExitRiskKeyStore _store = widget.keyStore ?? exitRiskKeyStore;
  final TextEditingController _keyController = TextEditingController();
  bool _keySaved = false;
  bool _loaded = false;

  List<String> get _enabled =>
      sanitizeExitRiskSourceIds(widget.enabledSourceIds);

  @override
  void initState() {
    super.initState();
    _loadKey();
  }

  Future<void> _loadKey() async {
    final String? value = await _store.read(ExitRiskKeyKind.ipapi);
    if (!mounted) return;
    _keyController.text = value ?? '';
    setState(() {
      _keySaved = value != null && value.isNotEmpty;
      _loaded = true;
    });
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  void _toggleSource(ExitRiskSourcePreset preset, bool on) {
    final List<String> next = <String>[
      for (final ExitRiskSourcePreset p in kExitRiskSourcePresets)
        if (p.id == preset.id ? on : _enabled.contains(p.id)) p.id,
    ];
    if (next.isEmpty) {
      showSkySnackBar(
        context,
        context.pick('至少勾选一家数据源', 'Keep at least one source'),
      );
      return;
    }
    widget.onSourcesChanged(next);
  }

  Future<void> _saveKey() async {
    final String value = _keyController.text.trim();
    await _store.write(ExitRiskKeyKind.ipapi, value);
    if (!mounted) return;
    setState(() => _keySaved = value.isNotEmpty);
    showSkySnackBar(
      context,
      value.isEmpty
          ? context.pick('ipapi.is key 已删除', 'ipapi.is key removed')
          : _store.persistent
              ? context.pick('ipapi.is key 已加密保存（不进备份）',
                  'ipapi.is key saved encrypted (not in backups)')
              : context.pick('ipapi.is key 已保存到本次运行内存（安全存储不可用，重启需重填）',
                  'ipapi.is key kept in memory only (secure storage unavailable)'),
    );
  }

  Future<void> _copySignup(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    showSkySnackBar(
      context,
      context.pick('已复制注册链接：$url', 'Signup link copied: $url'),
    );
  }

  Widget _sourceRow(ExitRiskSourcePreset preset) {
    final bool on = _enabled.contains(preset.id);
    return SkyRow(
      icon:
          preset.requiresKey ? Icons.key_outlined : Icons.how_to_vote_outlined,
      color: preset.requiresKey ? AppColors.catAmber : AppColors.catTeal,
      title: preset.label,
      subtitle: context.pick(
        '${preset.description}'
        '${preset.defaultEnabled ? ' · 默认勾选（推荐）' : ''}'
        '${preset.signupUrl == null ? '' : '\n注册：${preset.signupUrl}'}'
        '${preset.freeQuotaNote == null ? '' : ' · ${preset.freeQuotaNote}'}',
        preset.description,
      ),
      trailing: Checkbox(
        key: ValueKey<String>('exit-risk-source-${preset.id}'),
        value: on,
        onChanged: (bool? v) => _toggleSource(preset, v ?? false),
      ),
      onTap: () => _toggleSource(preset, !on),
    );
  }

  Widget _keyRow() {
    return SkyRow(
      icon: Icons.lock_outline,
      color: AppColors.catAmber,
      title: 'ipapi.is key（可选填）',
      subtitle: context.pick(
        '填了并勾选 ipapi.is 后作为第四家加入补字段；'
            '注册：https://ipapi.is/app/signup · 免费 1000 次/天'
            '${_keySaved ? ' · 已填写' : ' · 未填写'}'
            '${_store.persistent ? ' · Keystore 加密保存，不进备份' : ' · 安全存储不可用，仅本次运行内存'}',
        'Optional free key (1000/day): https://ipapi.is/app/signup',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: TextField(
                key: const ValueKey<String>('exit-risk-key-ipapi'),
                controller: _keyController,
                enabled: _loaded,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textAlign: TextAlign.right,
                style: AppText.of(context).body(),
                decoration: skyOutlineInputDecoration(
                  context,
                  hint: context.pick('粘贴 key', 'Paste key'),
                  fill: context.palette.background,
                  radius: 12,
                  dense: true,
                ),
                onSubmitted: (_) => _saveKey(),
              ),
            ),
          ),
          IconButton(
            tooltip: context.pick('保存 key', 'Save key'),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: _loaded ? _saveKey : null,
            icon: Icon(
              _keySaved ? Icons.check_circle_outline : Icons.save_outlined,
              size: 20,
              color: context.palette.primarySolid,
            ),
          ),
          IconButton(
            tooltip: context.pick('复制注册链接', 'Copy signup link'),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: () => _copySignup('https://ipapi.is/app/signup'),
            icon: Icon(
              Icons.link_outlined,
              size: 20,
              color: context.palette.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool english = context.l10n.isEnglish;
    return SkyGroupCard(
      children: <Widget>[
        SkyRow(
          icon: Icons.shield_outlined,
          color: AppColors.catTeal,
          title: '出口风险检测是干什么的',
          subtitle: context.pick(
            '看出口 IP 被标成机房/VPN/代理/Tor/滥用的情况；'
                '注册老被风控、验证码多时测，换节点前后对比。'
                '入口在工具页「出口风险检测」，手动点才查；'
                '未检出不等于干净，分数只是参考',
            'Shows how databases label your exit IP '
                '(datacenter/VPN/proxy/Tor/abuse). Run it manually '
                'from Tools; not detected does not mean clean.',
          ),
        ),
        SkyRow(
          icon: Icons.how_to_vote_outlined,
          color: AppColors.catBlue,
          title: '出口风险检测数据源',
          subtitle: context.pick(
            '默认三家无 key 投票；ipapi.is 填免费 key 勾选后'
                '加入补字段。勾得越多投票越可信，查询也越慢',
            'Three keyless sources vote by default; ipapi.is '
                'joins with a free key for fuller fields.',
          ),
        ),
        for (final ExitRiskSourcePreset preset in kExitRiskSourcePresets)
          _sourceRow(preset),
        _keyRow(),
        SkyDropdownRow(
          icon: Icons.schedule_outlined,
          color: AppColors.catCyan,
          title: '出口检测保留时长',
          subtitle: context.pick(
            '首页出口卡的结果保留多久：时长内滑回卡片直接看'
                '上次结果（带更新时间），不重复检测；出口/池变化'
                '或手动刷新才重测。推荐 1 小时',
            'How long the home exit result is kept before '
                're-checking. Pool/exit changes or manual refresh '
                'always re-check. Recommended: 1 hour.',
          ),
          options: <(String, String)>[
            for (final int minutes in const <int>[10, 60, 360, 1440, 0])
              (
                '$minutes',
                minutes == 60
                    ? '${ExitProbeRetention.label(minutes, english: english)}'
                        '${context.pick('（推荐）', ' (recommended)')}'
                    : ExitProbeRetention.label(minutes, english: english),
              ),
          ],
          value: '${widget.retentionMinutes}',
          onChanged: (String v) =>
              widget.onRetentionChanged(int.tryParse(v) ?? 60),
        ),
      ],
    );
  }
}
