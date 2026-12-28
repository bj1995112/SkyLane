import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/common_widgets.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 设置（工具页子页） — network inbounds, DNS, core, appearance and backup.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.engine,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.askImportScope,
    required this.onAskImportScopeChanged,
  });

  final EngineController engine;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  /// Prompt for the import scope when a subscription carries
  /// strategy data; off reuses the last chosen scope silently.
  final bool askImportScope;
  final ValueChanged<bool> onAskImportScopeChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _tunEnabled = true;
  bool _systemProxyEnabled = false;
  bool _autoStart = false;
  bool _ipv6Enabled = true;
  bool _fakeIpEnabled = true;
  bool _ruleAutoUpdate = true;
  String _dnsProvider = 'DoH · Cloudflare';
  String _language = '简体中文';
  bool _autoCheckUpdate = true;
  String _lastUpdateCheck = '尚未检查';

  final TextEditingController _mixedPortController = TextEditingController(
    text: '${AppConfig.defaultMixedPort}',
  );
  final TextEditingController _mtuController =
      TextEditingController(text: '9000');

  static const List<String> _dnsOptions = <String>[
    'DoH · Cloudflare',
    'DoH · AliDNS',
    'DoT · Quad9',
    '本地 DNS',
  ];

  EngineController get _engine => widget.engine;

  String get _rulesetUpdatedLabel {
    DateTime? latest;
    int cached = 0;
    for (final RuleSetRef ref in _engine.profile.ruleSets) {
      if (ref.path != null && ref.path!.isNotEmpty) cached++;
      if (ref.updatedAt != null &&
          (latest == null || ref.updatedAt!.isAfter(latest))) {
        latest = ref.updatedAt;
      }
    }
    if (latest == null) return '未下载（远程引用）· 缓存 0/${_engine.profile.ruleSets.length}';
    return '${latest.year}-${latest.month.toString().padLeft(2, '0')}-'
        '${latest.day.toString().padLeft(2, '0')} '
        '${latest.hour.toString().padLeft(2, '0')}:'
        '${latest.minute.toString().padLeft(2, '0')} 更新 · '
        '缓存 $cached/${_engine.profile.ruleSets.length}';
  }

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onEngineChanged);
  }

  void _onEngineChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onEngineChanged);
    _mixedPortController.dispose();
    _mtuController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        const SizedBox(height: AppSpacing.sm),
        _networkCard(),
        const SizedBox(height: AppSpacing.md),
        _subscriptionCard(),
        const SizedBox(height: AppSpacing.md),
        _dnsCard(),
        const SizedBox(height: AppSpacing.md),
        ResponsiveGrid(
          minTileWidth: 360,
          maxColumns: 2,
          children: <Widget>[
            _coreCard(context),
            _appearanceCard(),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _backupCard(context),
        const SizedBox(height: AppSpacing.md),
        _updateCard(context),
        const SizedBox(height: AppSpacing.md),
        _aboutCard(),
      ],
    );
  }

  Widget _subscriptionCard() {
    return SectionCard(
      title: '订阅',
      subtitle: '导入与更新订阅时的行为',
      accentColor: AppColors.accentViolet,
      child: SwitchRow(
        title: '导入时询问范围',
        subtitle: '订阅带有策略组与规则时，先询问只导入节点还是连同策略一起导入；关闭后沿用上次选择',
        icon: Icons.rss_feed_outlined,
        value: widget.askImportScope,
        onChanged: widget.onAskImportScopeChanged,
      ),
    );
  }

  Widget _networkCard() {
    return SectionCard(
      title: '网络',
      subtitle: '流量接管方式与本地入站',
      accentColor: AppColors.accent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SwitchRow(
            title: 'TUN 模式',
            subtitle: '通过虚拟网卡接管全部流量（推荐）',
            icon: Icons.vpn_lock_outlined,
            value: _tunEnabled,
            onChanged: (bool value) => setState(() => _tunEnabled = value),
          ),
          Divider(height: 1, color: context.palette.border),
          SwitchRow(
            title: '系统代理',
            subtitle: '把本机代理地址写入系统设置',
            icon: Icons.settings_system_daydream_outlined,
            value: _systemProxyEnabled,
            onChanged: (bool value) =>
                setState(() => _systemProxyEnabled = value),
          ),
          Divider(height: 1, color: context.palette.border),
          SwitchRow(
            title: '开机自启',
            subtitle: '系统启动后自动恢复上次连接状态',
            icon: Icons.power_settings_new_outlined,
            value: _autoStart,
            onChanged: (bool value) => setState(() => _autoStart = value),
          ),
          Divider(height: 1, color: context.palette.border),
          SwitchRow(
            title: 'IPv6',
            subtitle: '接管 IPv6 流量，避免绕过代理',
            icon: Icons.language_outlined,
            value: _ipv6Enabled,
            onChanged: (bool value) => setState(() => _ipv6Enabled = value),
          ),
          const SizedBox(height: AppSpacing.md),
          ResponsiveGrid(
            minTileWidth: 220,
            maxColumns: 2,
            children: <Widget>[
              TextField(
                controller: _mixedPortController,
                keyboardType: TextInputType.number,
                style: AppText.of(context).mono(size: 14),
                decoration: skyInputDecoration(context, 
                  label: '混合代理端口',
                  hint: '${AppConfig.defaultMixedPort}',
                  icon: Icons.settings_ethernet,
                ),
              ),
              TextField(
                controller: _mtuController,
                enabled: _tunEnabled,
                keyboardType: TextInputType.number,
                style: AppText.of(context).mono(size: 14),
                decoration: skyInputDecoration(context, 
                  label: 'TUN MTU',
                  hint: '9000',
                  icon: Icons.straighten_outlined,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '本地入站地址 127.0.0.1:${_mixedPortController.text.trim()}'
            '（HTTP / SOCKS5 混合）。修改端口后需重启内核生效。',
            style: AppText.of(context).caption(),
          ),
        ],
      ),
    );
  }

  Widget _dnsCard() {
    return SectionCard(
      title: 'DNS',
      subtitle: '解析方式与防泄漏设置',
      accentColor: AppColors.accentMint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('上游解析服务', style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.sm),
          ChoiceChips(
            options: _dnsOptions,
            selected: _dnsProvider,
            onSelected: (String value) =>
                setState(() => _dnsProvider = value),
          ),
          const SizedBox(height: AppSpacing.md),
          SwitchRow(
            title: 'Fake-IP',
            subtitle: '用虚拟 IP 占位解析结果，路由匹配更准确',
            icon: Icons.badge_outlined,
            value: _fakeIpEnabled,
            onChanged: (bool value) =>
                setState(() => _fakeIpEnabled = value),
          ),
          Divider(height: 1, color: context.palette.border),
          SwitchRow(
            title: '规则集自动更新',
            subtitle: '域名 / IP 规则集每日自动拉取最新版本',
            icon: Icons.update_outlined,
            value: _ruleAutoUpdate,
            onChanged: (bool value) =>
                setState(() => _ruleAutoUpdate = value),
          ),
          const SizedBox(height: AppSpacing.sm),
          const InfoRow(
            label: 'Fake-IP 网段',
            value: '198.18.0.0/15',
            monoValue: true,
          ),
          const InfoRow(
            label: '国内域名解析',
            value: '本地直连解析',
          ),
          const InfoRow(
            label: '海外域名解析',
            value: '经代理出口解析',
          ),
        ],
      ),
    );
  }

  Widget _coreCard(BuildContext context) {
    final bool running = _engine.connected;
    final String stateLabel = switch (_engine.kernelState) {
      KernelState.running => '运行中',
      KernelState.starting => '启动中',
      KernelState.stopping => '停止中',
      KernelState.error => '异常',
      KernelState.stopped => _engine.kernelAvailable ? '已停止' : '未集成',
    };
    return SectionCard(
      title: '内核',
      subtitle: 'sing-box 运行状态',
      accentColor: AppColors.accentBlue,
      trailing: StatusLabel(
        color: running
            ? AppColors.success
            : (_engine.kernelState == KernelState.error
                ? AppColors.danger
                : AppColors.neutral),
        label: stateLabel,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InfoRow(
            label: '内核版本',
            value: _engine.kernelVersion ?? '未集成（当前构建无 libbox）',
            monoValue: true,
          ),
          InfoRow(
            label: '运行模式',
            value: _engine.profile.tunEnabled
                ? 'TUN + 混合入站 ${ _engine.profile.mixedPort}'
                : '混合入站 ${_engine.profile.mixedPort}',
          ),
          InfoRow(
            label: '运行时长',
            value: running
                ? formatDuration(_engine.insights.connectedSeconds)
                : '-',
            monoValue: true,
          ),
          if (_engine.connectStage != null)
            InfoRow(label: '启动阶段', value: _engine.connectStage!),
          if (_engine.lastError != null)
            InfoRow(
              label: '最近错误',
              value: _engine.lastError!,
              valueColor: AppColors.danger,
            ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: () async {
                  if (_engine.connected) {
                    await _engine.disconnect();
                  }
                  final bool ok = await _engine.connect();
                  if (context.mounted) {
                    showSkySnackBar(
                      context,
                      ok ? '内核已重启' : (_engine.lastError ?? '内核启动失败'),
                    );
                  }
                },
                icon: const Icon(Icons.restart_alt, size: 17),
                label: const Text('重启内核'),
                style: _outlineStyle(),
              ),
              OutlinedButton.icon(
                onPressed: () => _showLogs(context),
                icon: const Icon(Icons.terminal_outlined, size: 17),
                label: const Text('查看日志'),
                style: _outlineStyle(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showLogs(BuildContext context) {
    final List<EngineLogEntry> logs = _engine.logs.reversed.toList();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.7,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('内核日志',
                          style: AppText.of(sheetContext).sectionTitle()),
                    ),
                    TextButton.icon(
                      onPressed: logs.isEmpty
                          ? null
                          : () async {
                              await Clipboard.setData(
                                ClipboardData(text: _engine.exportLogs()),
                              );
                              if (sheetContext.mounted) {
                                showSkySnackBar(sheetContext, '日志已复制');
                              }
                            },
                      icon: const Icon(Icons.copy_outlined, size: 16),
                      label: const Text('复制日志'),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Flexible(
                  child: logs.isEmpty
                      ? Text('暂无日志',
                          style: AppText.of(sheetContext).bodySmall())
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: logs.length,
                          itemBuilder: (BuildContext context, int i) {
                            final EngineLogEntry log = logs[i];
                            return Padding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 3),
                              child: Text(
                                '[${log.level}] ${log.message}',
                                style: AppText.of(context).mono(
                                  size: 11.5,
                                  color: log.level == 'error'
                                      ? AppColors.danger
                                      : context.palette.textSecondary,
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _appearanceCard() {
    return SectionCard(
      title: '外观与语言',
      subtitle: '浅色暖米与深色蓝灰双主题，切换立即生效',
      accentColor: AppColors.accentViolet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('主题', style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.sm),
          ChoiceChips(
            options: const <String>['浅色', '深色', '跟随系统'],
            selected: _themeModeLabel(widget.themeMode),
            onSelected: (String value) {
              widget.onThemeModeChanged(_themeModeFromLabel(value));
            },
          ),
          const SizedBox(height: AppSpacing.lg),
          Text('界面语言', style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.sm),
          ChoiceChips(
            options: const <String>['简体中文', 'English'],
            selected: _language,
            onSelected: (String value) =>
                setState(() => _language = value),
          ),
          const SizedBox(height: AppSpacing.lg),
          const InfoRow(label: '字体', value: 'Inter + JetBrains Mono'),
          const InfoRow(label: '数字样式', value: '等宽数字（tabular）'),
        ],
      ),
    );
  }

  Widget _backupCard(BuildContext context) {
    return SectionCard(
      title: '备份与恢复',
      subtitle: '订阅、策略与设置的本地备份文件',
      accentColor: AppColors.warning,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const InfoRow(label: '上次备份', value: '2026-12-27 21:14'),
          const InfoRow(
            label: '备份内容',
            value: '订阅源 · 策略方案 · 分组选择 · 设置',
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              FilledButton.icon(
                onPressed: () =>
                    showSkySnackBar(context, '备份文件已导出（模拟）'),
                icon: const Icon(Icons.upload_file_outlined, size: 17),
                label: const Text('导出备份'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    showSkySnackBar(context, '选择备份文件恢复（模拟）'),
                icon: const Icon(Icons.download_outlined, size: 17),
                label: const Text('导入恢复'),
                style: _outlineStyle(),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    showSkySnackBar(context, 'WebDAV 同步（规划中）'),
                icon: const Icon(Icons.cloud_sync_outlined, size: 17),
                label: const Text('WebDAV 同步'),
                style: _outlineStyle(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _themeModeLabel(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return '浅色';
      case ThemeMode.dark:
        return '深色';
      case ThemeMode.system:
        return '跟随系统';
    }
  }

  ThemeMode _themeModeFromLabel(String label) {
    switch (label) {
      case '深色':
        return ThemeMode.dark;
      case '跟随系统':
        return ThemeMode.system;
      default:
        return ThemeMode.light;
    }
  }

  /// App / core version display plus update entry points (UI skeleton;
  /// real update checks are wired by the platform layer later).
  Widget _updateCard(BuildContext context) {
    return SectionCard(
      title: '版本与更新',
      subtitle: '应用、内核与规则集的版本状态',
      accentColor: AppColors.accentBlue,
      trailing: TagChip(
        label: _engine.rulesetUpdating ? '规则集更新中' : '规则集 ${_engine.profile.ruleSets.length} 个',
        color: AppColors.accentBlue,
        mono: true,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const InfoRow(
            label: 'App 版本',
            value: AppConfig.versionLabel,
            monoValue: true,
          ),
          InfoRow(
            label: '内核版本',
            value: _engine.kernelVersion ?? '未集成（随整包更新）',
            monoValue: true,
          ),
          InfoRow(label: '上次检查更新', value: _lastUpdateCheck),
          InfoRow(
            label: '规则集',
            value: _rulesetUpdatedLabel,
            monoValue: true,
          ),
          if (_engine.rulesetStatus != null)
            InfoRow(label: '更新状态', value: _engine.rulesetStatus!),
          const SizedBox(height: AppSpacing.sm),
          SwitchRow(
            title: '自动检查更新',
            subtitle: '启动时检查 App 与规则集的新版本',
            icon: Icons.system_update_outlined,
            value: _autoCheckUpdate,
            onChanged: (bool value) =>
                setState(() => _autoCheckUpdate = value),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              FilledButton.icon(
                onPressed: () {
                  setState(() => _lastUpdateCheck = '刚刚');
                  showSkySnackBar(
                    context,
                    '整包更新检查尚未接入自有 Releases；规则集可直接更新',
                  );
                },
                icon: const Icon(Icons.system_update_alt, size: 17),
                label: const Text('检查更新'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _engine.rulesetUpdating
                    ? null
                    : () async {
                        final String message =
                            await _engine.updateRuleSets(force: true);
                        if (context.mounted) {
                          showSkySnackBar(context, message);
                        }
                      },
                icon: _engine.rulesetUpdating
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.rule_outlined, size: 17),
                label: Text(_engine.rulesetUpdating ? '更新中' : '规则集更新'),
                style: _outlineStyle(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _aboutCard() {
    return SectionCard(
      title: '关于',
      accentColor: AppColors.neutral,
      child: Column(
        children: <Widget>[
          const InfoRow(label: '应用', value: AppConfig.appName),
          const InfoRow(
            label: '版本',
            value: AppConfig.versionLabel,
            monoValue: true,
          ),
          const InfoRow(
            label: '包名',
            value: AppConfig.packageName,
            monoValue: true,
          ),
          const InfoRow(
            label: '内核',
            value: AppConfig.coreVersionLabel,
            monoValue: true,
          ),
        ],
      ),
    );
  }

  ButtonStyle _outlineStyle() {
    return OutlinedButton.styleFrom(
      foregroundColor: context.palette.textSecondary,
      side: BorderSide(color: context.palette.borderStrong),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
    );
  }
}
