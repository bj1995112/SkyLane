import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/automation_engine.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart';
import '../../data/node_probe.dart';
import '../../data/webdav_sync.dart';
import '../../platform/device_state.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/common_widgets.dart';
import 'network_page.dart';
// SkyPrimaryButton also exists in common_widgets; hide the
// settings_page copy so this file has one unambiguous definition.
import 'settings_page.dart';

/// 05 工具 — grouped white-card entries (clean-room wording).
///
/// Diagnostics run for real where a data source exists (interfaces,
/// resolver, TCP connect timing, engine logs, process RSS). WebDAV
/// backup/restore and the in-app automation engine are wired for
/// real; their limits (plain-text password storage, no background
/// execution) are stated inside their drawers instead of hidden.
/// Settings live in a bottom drawer, per the observed layout;
/// language is Chinese-only for now and labelled as such.
class ToolsPage extends StatefulWidget {
  const ToolsPage({
    super.key,
    required this.engine,
    required this.controller,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final EngineController engine;
  final AppController controller;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  EngineController get _engine => widget.engine;
  AppController get _controller => widget.controller;
  AppSettings get _settings => _controller.settings;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onChanged);
    _controller.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onChanged);
    _controller.removeListener(_onChanged);
    super.dispose();
  }

  String get _kernelLabel {
    final String state = switch (_engine.kernelState) {
      KernelState.running => '运行中',
      KernelState.starting => '启动中',
      KernelState.stopping => '停止中',
      KernelState.error => '异常',
      KernelState.stopped => _engine.kernelAvailable ? '已停止' : '未集成',
    };
    final String? version = _engine.kernelVersion;
    return version == null ? '内核$state' : '内核$state · $version';
  }

  static String _shortSyncTime(String iso) {
    final DateTime? at = DateTime.tryParse(iso);
    if (at == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  void _pushPage(Widget page) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext routeContext) => Scaffold(body: page),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = _engine.profile;
    final int enabledRules =
        _settings.automationRules.where((AutomationRule r) => r.enabled).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        const PageHeader(
          number: '05',
          title: '工具',
          subtitle: '检测、解析、系统状态与偏好设置',
        ),
        const SkyGroupTitle('诊断'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.monitor_heart_outlined,
              color: SkyTileColors.teal,
              title: '网络检测',
              subtitle: '网卡、DNS 解析与连通性',
              onTap: () => _pushPage(
                NetworkPage(engine: _engine),
              ),
            ),
            SkyRow(
              icon: Icons.speed_outlined,
              color: SkyTileColors.orange,
              title: '节点测速',
              subtitle: _engine.nodes.isEmpty
                  ? '暂无节点，导入订阅后可测速'
                  : _engine.connected
                      ? '经代理 urltest 延迟 · 共 ${_engine.nodes.length} 个节点'
                      : '直连 TCP 建连耗时 · 共 ${_engine.nodes.length} 个节点',
              onTap: () => showSkyDrawer(
                context,
                title: '节点测速',
                subtitle: _engine.connected
                    ? '已连接：内核经每个节点请求测速地址的真实延迟（urltest）'
                    : '未连接：直连每个节点地址的 TCP 建连耗时，'
                        '不代表经代理的实际延迟',
                child:
                    _SpeedTestDrawer(engine: _engine, controller: _controller),
              ),
            ),
            SkyRow(
              icon: Icons.terminal_outlined,
              color: SkyTileColors.slate,
              title: '运行日志',
              subtitle: _engine.logs.isEmpty
                  ? '暂无日志'
                  : '共 ${_engine.logs.length} 条 · '
                      '错误 ${_engine.insights.errorCount} 条',
              onTap: () => showSkyDrawer(
                context,
                title: '运行日志',
                subtitle: '内核与引擎的最近日志，可复制导出',
                child: _LogsDrawer(engine: _engine),
              ),
            ),
          ],
        ),
        // Grouping follows the observed layout: account/cloud and
        // automation are their own cards, DNS/system share one,
        // settings/language/appearance close the page.
        const SkyGroupTitle('账号与云'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.cloud_outlined,
              color: SkyTileColors.blue,
              title: '账号与云备份',
              subtitle: _settings.webdavUrl.isEmpty
                  ? '本地优先 · WebDAV 备份可选'
                  : _settings.webdavLastSyncAt.isEmpty
                      ? 'WebDAV 已配置 · 尚未备份'
                      : 'WebDAV · 上次同步 ${_shortSyncTime(_settings.webdavLastSyncAt)}',
              onTap: () => showSkyDrawer(
                context,
                title: '账号与云备份',
                subtitle: 'SkyLane 本地优先，不需要注册账号',
                child: _AccountDrawer(controller: _controller),
              ),
            ),
          ],
        ),
        const SkyGroupTitle('自动化'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.auto_mode_outlined,
              color: SkyTileColors.purple,
              title: '自动化',
              subtitle: _settings.automationRules.isEmpty
                  ? 'Wi-Fi / 时间 / 充电自动切换'
                  : '${_settings.automationRules.length} 条规则'
                      '（启用 $enabledRules）',
              onTap: () => _pushPage(
                _AutomationPage(controller: _controller, engine: _engine),
              ),
            ),
          ],
        ),
        const SkyGroupTitle('解析与系统'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.dns_outlined,
              color: SkyTileColors.green,
              title: 'DNS',
              subtitle: '境外 ${profile.dns.remoteServer} · '
                  'FakeIP ${profile.dns.fakeIpEnabled ? '开' : '关'}',
              onTap: () => showSkyDrawer(
                context,
                title: 'DNS',
                subtitle: '应用后写入当前方案，内核运行中自动热重载',
                child: _DnsDrawer(engine: _engine, controller: _controller),
              ),
            ),
            SkyRow(
              icon: Icons.memory_outlined,
              color: SkyTileColors.pink,
              title: '系统状态',
              subtitle: '$_kernelLabel · 内存与诊断导出',
              onTap: () => showSkyDrawer(
                context,
                title: '系统状态',
                subtitle: '只显示有真实来源的数据，缺失项明确标注',
                child: _SystemDrawer(
                  engine: _engine,
                  controller: _controller,
                ),
              ),
            ),
          ],
        ),
        const SkyGroupTitle('偏好'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.settings_outlined,
              color: SkyTileColors.slate,
              title: '设置',
              subtitle: '连接、TUN、防泄漏、TLS 与更新',
              onTap: () => showSettingsDrawer(
                context,
                engine: _engine,
                controller: _controller,
              ),
            ),
            // Language is a dropdown in the observed layout; only
            // Simplified Chinese exists so far, stated in the
            // subtitle instead of offering fake options.
            SkyDropdownRow(
              icon: Icons.translate_outlined,
              color: SkyTileColors.blue,
              title: '语言',
              subtitle: '其他语言暂未提供',
              options: const <(String, String)>[
                ('zh-Hans', '简体中文'),
              ],
              value: 'zh-Hans',
              onChanged: (String _) {},
            ),
            SkyDropdownRow(
              icon: Icons.brightness_6_outlined,
              color: SkyTileColors.orange,
              title: '外观',
              subtitle: '切换立即生效',
              options: const <(String, String)>[
                ('light', '浅色'),
                ('dark', '深色'),
                ('system', '跟随系统'),
              ],
              value: widget.themeMode.name,
              onChanged: (String v) {
                widget.onThemeModeChanged(switch (v) {
                  'dark' => ThemeMode.dark,
                  'system' => ThemeMode.system,
                  _ => ThemeMode.light,
                });
              },
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 自动化子页：规则由 App 内引擎真实执行（30 秒轮询 + 状态变化触发）；
// App 被系统杀掉期间不执行，页面明确说明。
// ---------------------------------------------------------------------------

class _AutomationPage extends StatefulWidget {
  const _AutomationPage({required this.controller, required this.engine});

  final AppController controller;
  final EngineController engine;

  @override
  State<_AutomationPage> createState() => _AutomationPageState();
}

class _AutomationPageState extends State<_AutomationPage> {
  AppController get _controller => widget.controller;
  EngineController get _engine => widget.engine;
  List<AutomationRule> get _rules => _controller.settings.automationRules;

  DeviceState? _device;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    _engine.addListener(_onChanged);
    _refreshDevice();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _engine.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _refreshDevice() async {
    if (_refreshing) return;
    _refreshing = true;
    final DeviceState device = await DeviceStateChannel.fetch();
    _refreshing = false;
    if (mounted) setState(() => _device = device);
  }

  String _ruleSubtitle(AutomationRule rule) =>
      '${automationTriggerLabel(rule)} · ${automationActionLabel(rule)}';

  String get _deviceSummary {
    final DeviceState? device = _device ?? _engine.automation?.lastDeviceState;
    if (device == null) return '正在读取当前 Wi-Fi 与充电状态…';
    final String wifi = !device.wifiConnected
        ? '未连接 Wi-Fi'
        : device.ssid == null
            ? '已连 Wi-Fi（名称不可见，需定位权限）'
            : 'Wi-Fi「${device.ssid}」';
    final String charging = device.charging ? '充电中' : '未充电';
    final String battery =
        device.batteryLevel == null ? '' : ' · 电量 ${device.batteryLevel}%';
    return '当前：$wifi · $charging$battery';
  }

  Future<void> _editRule([AutomationRule? rule]) async {
    await showSkyDrawer(
      context,
      title: rule == null ? '新建自动化规则' : '编辑自动化规则',
      subtitle: '保存后立即按新规则检查一次，之后每 30 秒自动检查',
      child: _AutomationRuleEditor(
        controller: _controller,
        engine: _engine,
        rule: rule,
      ),
    );
    if (mounted) setState(() {});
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
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, size: 20),
            label: const Text('返回'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
        PageHeader(
          number: '05',
          title: '自动化',
          subtitle: '按 Wi-Fi、时间或充电状态自动连接 / 断开 / 切换方案',
          trailing: OutlinedButton.icon(
            onPressed: () => _editRule(),
            icon: const Icon(Icons.add, size: 17),
            label: const Text('新建'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              side: const BorderSide(color: AppColors.accentBlue),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.cardPadding,
            vertical: 14,
          ),
          decoration: BoxDecoration(
            color: SkyTileColors.orange.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            border: Border.all(
              color: SkyTileColors.orange.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(
                Icons.info_outline,
                size: 18,
                color: SkyTileColors.orange,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'App 运行期间每 30 秒检查一次并真实执行（连接状态变化时也会检查）；'
                  'App 被系统杀掉期间不会触发，重新打开后会立即补检。'
                  '多条规则同时命中且动作冲突时，断开优先（切换方案会被压住）；'
                  '切换方案可与自动连接组合（先切换再连接），切换前会保留快照可回滚。'
                  '手动切换连接后，引擎不会反复干预，直到条件发生变化。',
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
                ),
              ),
            ],
          ),
        ),
        const SkyGroupTitle('当前状态'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.sensors_outlined,
              color: SkyTileColors.teal,
              title: _deviceSummary,
              subtitle: _engine.automation?.lastActionSummary == null
                  ? '引擎尚未触发过动作'
                  : '上次动作：${_engine.automation!.lastActionSummary}',
              trailing: IconButton(
                tooltip: '刷新并立即检查',
                onPressed: () async {
                  await _refreshDevice();
                  await _engine.automation?.check();
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.refresh_outlined, size: 19),
              ),
            ),
          ],
        ),
        const SkyGroupTitle('我的规则'),
        if (_rules.isEmpty)
          SkyGroupCard(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppSpacing.xl,
                ),
                child: Column(
                  children: <Widget>[
                    Icon(
                      Icons.auto_mode_outlined,
                      size: 36,
                      color: context.palette.textMuted,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      '还没有自动化规则',
                      style: AppText.of(context)
                          .sectionTitle()
                          .copyWith(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '新建一条按 Wi-Fi 名称、时间段或充电状态触发的规则',
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: 13),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    SkyPrimaryButton(
                      label: '新建规则',
                      icon: Icons.add,
                      onPressed: () => _editRule(),
                    ),
                  ],
                ),
              ),
            ],
          )
        else
          SkyGroupCard(
            children: _rules.map((AutomationRule rule) {
              return SkyRow(
                icon: switch (rule.kind) {
                  'time' => Icons.schedule_outlined,
                  'charging' => Icons.battery_charging_full_outlined,
                  _ => Icons.wifi_outlined,
                },
                color: switch (rule.kind) {
                  'time' => SkyTileColors.orange,
                  'charging' => SkyTileColors.green,
                  _ => SkyTileColors.blue,
                },
                title: rule.name,
                subtitle: _ruleSubtitle(rule),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    IconButton(
                      tooltip: '编辑',
                      onPressed: () => _editRule(rule),
                      icon: const Icon(Icons.edit_outlined, size: 19),
                    ),
                    IconButton(
                      tooltip: '删除',
                      onPressed: () {
                        _rules.removeWhere(
                          (AutomationRule r) => r.id == rule.id,
                        );
                        persistAppSettings(_controller);
                        showSkySnackBar(context, '规则「${rule.name}」已删除');
                      },
                      icon: const Icon(Icons.delete_outline, size: 19),
                    ),
                    skyIosSwitch(
                      context,
                      value: rule.enabled,
                      onChanged: (bool v) {
                        rule.enabled = v;
                        persistAppSettings(_controller);
                      },
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        const SkyGroupTitle('执行历史'),
        SkyGroupCard(
          children: _historyRows(),
        ),
      ],
    );
  }

  List<Widget> _historyRows() {
    final List<AutomationHistoryEntry> history =
        _controller.settings.automationHistory;
    if (history.isEmpty) {
      return <Widget>[
        SkyRow(
          icon: Icons.history_outlined,
          color: SkyTileColors.slate,
          title: '暂无执行记录',
          subtitle: '规则触发连接、断开或切换方案后会记录在这里（最近 30 条）',
        ),
      ];
    }
    String two(int v) => v.toString().padLeft(2, '0');
    return history.map((AutomationHistoryEntry entry) {
      final DateTime at = entry.at;
      return SkyRow(
        icon: entry.success ? Icons.check_circle_outline : Icons.error_outline,
        color: entry.success ? SkyTileColors.green : SkyTileColors.pink,
        title: entry.summary,
        subtitle: '${at.month}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}'
            '${entry.ruleNames.isEmpty ? '' : ' · 规则「${entry.ruleNames.join('、')}」'}',
      );
    }).toList();
  }
}

class _AutomationRuleEditor extends StatefulWidget {
  const _AutomationRuleEditor({
    required this.controller,
    required this.engine,
    this.rule,
  });

  final AppController controller;
  final EngineController engine;
  final AutomationRule? rule;

  @override
  State<_AutomationRuleEditor> createState() => _AutomationRuleEditorState();
}

class _AutomationRuleEditorState extends State<_AutomationRuleEditor> {
  late final TextEditingController _nameController =
      TextEditingController(text: widget.rule?.name ?? '');
  late final TextEditingController _ssidController =
      TextEditingController(text: widget.rule?.ssid ?? '');
  late String _kind = widget.rule?.kind ?? 'wifi';
  late bool _chargingWhen = widget.rule?.chargingWhen ?? true;
  late String _action = widget.rule?.action ?? 'connect';
  late String _targetProfileId = widget.rule?.targetProfileId ?? '';
  late bool _enabled = widget.rule?.enabled ?? true;
  @override
  void initState() {
    super.initState();
    // A saved target that no longer exists (template deleted)
    // falls back to the first option so what the dropdown shows
    // is what saving writes.
    if (_action == 'switchProfile' &&
        _targetOption(_targetProfileId) == null &&
        _targetOptions.isNotEmpty) {
      _targetProfileId = _targetOptions.first.$1;
    }
  }

  late TimeOfDay _start = _parseTime(widget.rule?.startTime, 8, 0);
  late TimeOfDay _end = _parseTime(widget.rule?.endTime, 23, 0);
  String? _error;

  static TimeOfDay _parseTime(String? value, int hour, int minute) {
    final List<String> parts = (value ?? '').split(':');
    if (parts.length == 2) {
      final int? h = int.tryParse(parts[0]);
      final int? m = int.tryParse(parts[1]);
      if (h != null && m != null && h >= 0 && h < 24 && m >= 0 && m < 60) {
        return TimeOfDay(hour: h, minute: m);
      }
    }
    return TimeOfDay(hour: hour, minute: minute);
  }

  static String _formatTime(TimeOfDay time) =>
      '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _nameController.dispose();
    _ssidController.dispose();
    super.dispose();
  }

  Future<void> _pickTime(bool isStart) async {
    final TimeOfDay? picked = await showTimePicker(
      context: context,
      initialTime: isStart ? _start : _end,
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isStart) {
        _start = picked;
      } else {
        _end = picked;
      }
    });
  }

  Future<void> _fillCurrentSsid() async {
    final DeviceState device = await DeviceStateChannel.fetch();
    if (!mounted) return;
    if (device.ssid != null) {
      setState(() {
        _ssidController.text = device.ssid!;
        _error = null;
      });
      return;
    }
    if (!device.wifiConnected) {
      setState(() => _error = '当前未连接 Wi-Fi，先连上目标网络再填入');
      return;
    }
    // Android hides the SSID without fine-location permission.
    final bool granted = await DeviceStateChannel.requestLocationPermission();
    if (!mounted) return;
    if (!granted) {
      setState(
        () => _error = '未授予定位权限，系统不让读取 Wi-Fi 名称；'
            '也可以手动填写 SSID（但匹配同样需要该权限）',
      );
      return;
    }
    final DeviceState retry = await DeviceStateChannel.fetch();
    if (!mounted) return;
    setState(() {
      if (retry.ssid != null) {
        _ssidController.text = retry.ssid!;
        _error = null;
      } else {
        _error = '仍读不到 Wi-Fi 名称：请确认系统定位服务已开启';
      }
    });
  }

  /// Switch targets: built-in/scenario presets plus subscription
  /// templates, as (id, display name) pairs.
  List<(String, String)> get _targetOptions => <(String, String)>[
        for (final RoutingProfile preset in widget.engine.presets)
          (preset.id, preset.name),
        for (final SubscriptionTemplate template
            in widget.engine.subscriptionTemplates)
          (template.id, '${template.name}（订阅模板）'),
      ];

  (String, String)? _targetOption(String id) {
    for (final (String, String) option in _targetOptions) {
      if (option.$1 == id) return option;
    }
    return null;
  }

  void _save() {
    final String name = _nameController.text.trim();
    final String ssid = _ssidController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '给规则起个名字吧');
      return;
    }
    if (_kind == 'wifi' && ssid.isEmpty) {
      setState(() => _error = 'Wi-Fi 规则需要填写网络名称（SSID）');
      return;
    }
    final (String, String)? target =
        _action == 'switchProfile' ? _targetOption(_targetProfileId) : null;
    if (_action == 'switchProfile' && target == null) {
      setState(() => _error = '切换方案需要选择一个目标模板');
      return;
    }
    final List<AutomationRule> rules =
        widget.controller.settings.automationRules;
    final AutomationRule? existing = widget.rule;
    if (existing == null) {
      rules.add(
        AutomationRule(
          id: 'rule-${DateTime.now().millisecondsSinceEpoch}',
          name: name,
          kind: _kind,
          enabled: _enabled,
          ssid: ssid,
          startTime: _formatTime(_start),
          endTime: _formatTime(_end),
          chargingWhen: _chargingWhen,
          action: _action,
          targetProfileId: target?.$1 ?? '',
          targetProfileName: target?.$2 ?? '',
        ),
      );
    } else {
      existing
        ..name = name
        ..kind = _kind
        ..enabled = _enabled
        ..ssid = ssid
        ..startTime = _formatTime(_start)
        ..endTime = _formatTime(_end)
        ..chargingWhen = _chargingWhen
        ..action = _action
        ..targetProfileId = target?.$1 ?? ''
        ..targetProfileName = target?.$2 ?? '';
    }
    persistAppSettings(widget.controller);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('规则已保存，引擎已按新规则检查'),
        duration: Duration(milliseconds: 2400),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SegmentedCapsule(
          options: const <String>['Wi-Fi 触发', '时间触发', '充电触发'],
          selected: switch (_kind) {
            'time' => '时间触发',
            'charging' => '充电触发',
            _ => 'Wi-Fi 触发',
          },
          onSelected: (String v) => setState(
            () => _kind = switch (v) {
              '时间触发' => 'time',
              '充电触发' => 'charging',
              _ => 'wifi',
            },
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyGroupCard(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: TextField(
                controller: _nameController,
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(
                  context,
                  label: '规则名称',
                  hint: '例如：到家自动断开',
                  icon: Icons.label_outline,
                ),
              ),
            ),
            if (_kind == 'wifi') ...<Widget>[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: TextField(
                  controller: _ssidController,
                  autocorrect: false,
                  style: AppText.of(context).body(),
                  decoration: skyInputDecoration(
                    context,
                    label: 'Wi-Fi 名称（SSID）',
                    hint: '例如：HomeWiFi',
                    icon: Icons.wifi_outlined,
                  ),
                ),
              ),
              SkyRow(
                icon: Icons.my_location_outlined,
                color: SkyTileColors.teal,
                title: '填入当前 Wi-Fi',
                subtitle: '读取 SSID 需要定位权限（仅用于匹配，不采集位置）',
                onTap: _fillCurrentSsid,
              ),
            ] else if (_kind == 'charging')
              SkyDropdownRow(
                icon: Icons.battery_charging_full_outlined,
                color: SkyTileColors.green,
                title: '充电状态',
                options: const <(String, String)>[
                  ('charging', '充电时（含已充满）'),
                  ('discharging', '未充电时'),
                ],
                value: _chargingWhen ? 'charging' : 'discharging',
                onChanged: (String v) =>
                    setState(() => _chargingWhen = v == 'charging'),
              )
            else ...<Widget>[
              SkyRow(
                icon: Icons.schedule_outlined,
                color: SkyTileColors.orange,
                title: '开始时间',
                trailing: Text(
                  _formatTime(_start),
                  style: AppText.of(context).mono(size: 14),
                ),
                onTap: () => _pickTime(true),
              ),
              SkyRow(
                icon: Icons.schedule_outlined,
                color: SkyTileColors.slate,
                title: '结束时间',
                trailing: Text(
                  _formatTime(_end),
                  style: AppText.of(context).mono(size: 14),
                ),
                onTap: () => _pickTime(false),
              ),
            ],
            SkyDropdownRow(
              icon: Icons.bolt_outlined,
              color: SkyTileColors.purple,
              title: '触发动作',
              options: const <(String, String)>[
                ('connect', '自动连接'),
                ('disconnect', '断开连接'),
                ('switchProfile', '切换方案'),
              ],
              value: _action,
              onChanged: (String v) => setState(() {
                _action = v;
                if (v == 'switchProfile' &&
                    _targetOption(_targetProfileId) == null &&
                    _targetOptions.isNotEmpty) {
                  _targetProfileId = _targetOptions.first.$1;
                }
              }),
            ),
            if (_action == 'switchProfile')
              SkyDropdownRow(
                icon: Icons.swap_horiz_outlined,
                color: SkyTileColors.blue,
                title: '目标模板',
                options: _targetOptions.isEmpty
                    ? const <(String, String)>[('', '暂无可用模板')]
                    : _targetOptions,
                value: _targetOption(_targetProfileId)?.$1 ??
                    (_targetOptions.isEmpty ? '' : _targetOptions.first.$1),
                onChanged: (String v) => setState(() => _targetProfileId = v),
              ),
            SkySwitchRow(
              icon: Icons.toggle_on_outlined,
              color: SkyTileColors.green,
              title: '启用规则',
              subtitle: '关闭后引擎忽略这条规则',
              value: _enabled,
              onChanged: (bool v) => setState(() => _enabled = v),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            _error!,
            style: AppText.of(context).bodySmall(AppColors.danger),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        SkyPrimaryButton(label: '保存规则', onPressed: _save),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 测速抽屉：与首页/代理页共用同一套测速与共享延迟库。打开即显示
// 共享库已有值（带「x 分钟前测」与历史平均/最低/抖动）；未连接时
// 直连 TCP 建连耗时（node_probe.probeNodes，并发 8、超时 5 秒，
// UDP 协议不支持并单列），结果回写共享库；已连接时经代理 urltest
// （内核上报并由引擎落盘，仅出口池成员，池外保留上次结果）。
// ---------------------------------------------------------------------------

class _SpeedTestDrawer extends StatefulWidget {
  const _SpeedTestDrawer({required this.engine, required this.controller});

  final EngineController engine;
  final AppController controller;

  @override
  State<_SpeedTestDrawer> createState() => _SpeedTestDrawerState();
}

class _SpeedTestDrawerState extends State<_SpeedTestDrawer> {
  /// Results of the current/last run in this drawer; nodes without
  /// an entry fall back to the shared latency store.
  final Map<String, ProbeResult> _results = <String, ProbeResult>{};
  bool _running = false;
  bool _cancelled = false;
  int _done = 0;
  int _total = 0;

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  Future<void> _run() async {
    final List<ProxyNode> nodes = widget.engine.nodes;
    if (nodes.isEmpty || _running) return;
    setState(() {
      _running = true;
      _cancelled = false;
      _done = 0;
      _total = nodes.length;
      _results.clear();
    });
    if (widget.engine.connected) {
      // Through-proxy urltest: the kernel sweeps every pool group
      // and the engine persists the delays as urltest latencies.
      // Nodes outside every pool are absent from the result: they
      // keep their stored value instead of a fake 未连通.
      final Map<String, int?> delays = await widget.engine.urlTestAll();
      if (!mounted) return;
      setState(() {
        if (!_cancelled) {
          for (final MapEntry<String, int?> e in delays.entries) {
            _results[e.key] = e.value == null
                ? const ProbeResult(error: '经代理未连通')
                : ProbeResult(latencyMs: e.value);
          }
          _done = delays.length;
        }
        _running = false;
      });
      return;
    }
    final Map<String, ProbeResult> results = await probeNodes(
      nodes,
      concurrency: 8,
      timeout: const Duration(seconds: 5),
      isCancelled: () => _cancelled,
      onResult: (ProxyNode node, ProbeResult result) {
        if (!mounted) return;
        setState(() {
          _results[node.id] = result;
          _done++;
        });
      },
    );
    // Write back to the shared store (also when stopped early or
    // the drawer was closed mid-run: finished probes are real).
    // UDP-unsupported entries are skipped inside, so they never
    // overwrite a good urltest value.
    widget.controller.recordProbeResults(results);
    if (mounted) setState(() => _running = false);
  }

  /// Effective latency ms for sorting/display: this run's result
  /// first, then the shared store.
  int? _effectiveMs(ProxyNode node) {
    final ProbeResult? result = _results[node.id];
    if (result != null) return result.latencyMs;
    return widget.controller.latencyOf(node.id)?.latencyMs;
  }

  @override
  Widget build(BuildContext context) {
    final List<ProxyNode> nodes = List<ProxyNode>.of(widget.engine.nodes)
      ..sort((ProxyNode a, ProxyNode b) {
        final int? la = _effectiveMs(a);
        final int? lb = _effectiveMs(b);
        if (la != null && lb != null) return la.compareTo(lb);
        if (la != null) return -1;
        if (lb != null) return 1;
        return a.name.compareTo(b.name);
      });
    if (nodes.isEmpty) {
      return SkyGroupCard(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Column(
              children: <Widget>[
                Icon(
                  Icons.speed_outlined,
                  size: 36,
                  color: context.palette.textMuted,
                ),
                const SizedBox(height: AppSpacing.sm),
                Text('暂无可测速的节点',
                    style: AppText.of(context)
                        .sectionTitle()
                        .copyWith(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  '先在代理页导入订阅或添加节点',
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
                ),
                const SizedBox(height: AppSpacing.md),
                SkyPrimaryButton(
                  label: '去代理页添加',
                  icon: Icons.add,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ),
        ],
      );
    }
    // Summary over the effective state (this run merged over the
    // shared store); UDP-unsupported counted separately, never
    // as 未连通.
    int ok = 0;
    int timeout = 0;
    int unreachable = 0;
    int udp = 0;
    int untested = 0;
    for (final ProxyNode node in nodes) {
      final ProbeResult? result = _results[node.id];
      if (result != null) {
        if (result.ok) {
          ok++;
        } else if (result.unsupported) {
          udp++;
        } else if (result.failureLabel == LatencyLabels.timeout) {
          timeout++;
        } else {
          unreachable++;
        }
        continue;
      }
      final NodeLatency? stored = widget.controller.latencyOf(node.id);
      if (stored == null) {
        if (!widget.engine.connected && !isTcpProbeable(node.protocol)) {
          udp++;
        } else {
          untested++;
        }
      } else if (stored.ok) {
        ok++;
      } else if (stored.failureLabel == LatencyLabels.timeout) {
        timeout++;
      } else {
        unreachable++;
      }
    }
    final String summary = <String>[
      '连通 $ok/${nodes.length}',
      if (timeout > 0) '${LatencyLabels.timeout} $timeout',
      if (unreachable > 0) '${LatencyLabels.unreachable} $unreachable',
      if (udp > 0) '${LatencyLabels.udpUnsupported} $udp',
      if (untested > 0) '${LatencyLabels.untested} $untested',
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _running
                    ? '测速中 $_done/$_total…'
                    : _results.isEmpty
                        ? '共 ${nodes.length} 个节点 · $summary'
                        : '已完成 $_done/$_total · $summary',
                style: AppText.of(context).bodySmall(),
              ),
            ),
            if (_running)
              OutlinedButton(
                onPressed: () => setState(() => _cancelled = true),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.textSecondary,
                  side: BorderSide(color: context.palette.borderStrong),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
                child: const Text('停止'),
              )
            else
              SkyPrimaryButton(
                label: _results.isEmpty ? '开始测速' : '重新测速',
                icon: Icons.play_arrow,
                onPressed: _run,
              ),
          ],
        ),
        if (_running) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          SkyProgressBar(
            fraction: _total == 0 ? 0 : _done / _total,
            color: SkyTileColors.orange,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        SkyGroupCard(
          children:
              nodes.map((ProxyNode node) => _nodeRow(context, node)).toList(),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          widget.engine.connected
              ? '说明：这是内核经每个节点请求测速地址的往返延迟（urltest），'
                  '已写入共享节点延迟；仅出口池成员参与，池外节点保留上次结果。'
                  '统一延迟开启时会跑两轮取第二轮。'
              : '说明：这是从本机直连节点地址的 TCP 建连耗时（并发 8、超时 5 秒），'
                  '用于粗筛可用节点，结果已写入共享节点延迟；它不经过代理协议，'
                  'UDP 协议（Hysteria2/TUIC/WireGuard）不支持 TCP 测速。'
                  '连接后测速会改用经代理的 urltest 延迟。',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
      ],
    );
  }

  Widget _nodeRow(BuildContext context, ProxyNode node) {
    final ProbeResult? result = _results[node.id];
    final NodeLatency? stored = widget.controller.latencyOf(node.id);
    final Widget trailing;
    if (result != null && result.ok) {
      trailing = _msText(context, result.latencyMs!);
    } else if (result != null) {
      trailing = Text(
        result.failureLabel!,
        style: AppText.of(context).bodySmall(
          result.unsupported ? null : AppColors.danger,
        ),
      );
    } else if (stored != null && stored.ok) {
      trailing = _msText(context, stored.latencyMs!);
    } else if (stored != null) {
      trailing = Text(
        stored.failureLabel!,
        style: AppText.of(context).bodySmall(AppColors.danger),
      );
    } else if (_running) {
      trailing = Text('等待中', style: AppText.of(context).caption());
    } else if (!widget.engine.connected && !isTcpProbeable(node.protocol)) {
      trailing = Text(
        LatencyLabels.udpUnsupported,
        style: AppText.of(context).bodySmall(),
      );
    } else {
      trailing = Text(
        LatencyLabels.untested,
        style: AppText.of(context).caption(),
      );
    }
    // Subtitle: address, then provenance/freshness of the value on
    // show, then the history summary when there is enough of it.
    final List<String> parts = <String>[
      '${node.server}:${node.port}',
      if (node.region != null) node.region!,
    ];
    if (result != null && !result.unsupported) {
      parts.add(widget.engine.connected ? '经代理 urltest' : '直连 TCP');
      parts.add('刚刚测');
    } else if (stored?.checkedAt != null) {
      parts.add(stored!.source == 'urltest' ? '经代理 urltest' : '直连 TCP');
      parts.add(latencyCheckedAgoLabel(stored.checkedAt!));
    }
    if (stored != null && stored.sampleCount >= 2) {
      parts.add(
        '近 ${stored.sampleCount} 次平均 ${stored.averageMs} · '
        '最低 ${stored.minMs} · 抖动 ±${stored.jitterMs} ms',
      );
    }
    return SkyRow(
      icon: Icons.dns_outlined,
      color: SkyTileColors.teal,
      title: node.name,
      subtitle: parts.join(' · '),
      trailing: trailing,
    );
  }

  Widget _msText(BuildContext context, int ms) => Text(
        '$ms ms',
        style: AppText.of(context).mono(
          size: 13,
          color: AppColors.latencyColor(ms),
          weight: FontWeight.w700,
        ),
      );
}

// ---------------------------------------------------------------------------
// 日志抽屉：真实引擎日志，可搜索、按来源（内核 core / 引擎）与级别过滤、
// 复制、导出为 txt 文件。引擎暂无清除日志接口，「清除」只隐藏当前抽屉
// 视图里已有的条目并如实标注，新日志仍会出现，重开抽屉旧日志会再现。
// ---------------------------------------------------------------------------

class _LogsDrawer extends StatefulWidget {
  const _LogsDrawer({required this.engine});

  final EngineController engine;

  @override
  State<_LogsDrawer> createState() => _LogsDrawerState();
}

class _LogsDrawerState extends State<_LogsDrawer> {
  final TextEditingController _searchController = TextEditingController();
  String _levelFilter = '全部';
  String _sourceFilter = '全部来源';
  String _query = '';

  /// Local-view clear watermark: entries up to and including this one
  /// are hidden in this drawer instance only. The engine has no
  /// clear-logs API, so nothing is deleted engine-side.
  EngineLogEntry? _clearedThrough;
  bool _exporting = false;
  String? _exportedPath;

  @override
  void initState() {
    super.initState();
    widget.engine.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.engine.removeListener(_onChanged);
    _searchController.dispose();
    super.dispose();
  }

  /// Core lines carry a [core] / [core-file] message prefix; anything
  /// else was logged by the app engine itself.
  static bool _isCore(EngineLogEntry entry) =>
      entry.message.startsWith('[core]') ||
      entry.message.startsWith('[core-file]');

  bool _matchesLevel(String level) {
    return switch (_levelFilter) {
      '信息' => level == 'info',
      '警告' => level == 'warn',
      '错误' => level == 'error',
      _ => true,
    };
  }

  bool _matchesSource(EngineLogEntry entry) {
    return switch (_sourceFilter) {
      '内核 core' => _isCore(entry),
      '引擎' => !_isCore(entry),
      _ => true,
    };
  }

  bool _matchesQuery(EngineLogEntry entry) {
    final String query = _query.trim().toLowerCase();
    if (query.isEmpty) return true;
    return entry.message.toLowerCase().contains(query) ||
        entry.level.toLowerCase().contains(query);
  }

  bool get _filterActive =>
      _levelFilter != '全部' ||
      _sourceFilter != '全部来源' ||
      _query.trim().isNotEmpty;

  /// Entries not hidden by the local-view clear, oldest first.
  List<EngineLogEntry> get _visibleEntries {
    final List<EngineLogEntry> all = widget.engine.logs;
    final EngineLogEntry? through = _clearedThrough;
    if (through == null) return all;
    final int index = all.indexWhere(
      (EngineLogEntry e) => identical(e, through),
    );
    // Watermark already trimmed by the engine cap: everything left
    // is newer than the clear.
    if (index < 0) return all;
    return all.sublist(index + 1);
  }

  List<EngineLogEntry> get _shownLogs => _visibleEntries.reversed
      .where(
        (EngineLogEntry e) =>
            _matchesLevel(e.level) && _matchesSource(e) && _matchesQuery(e),
      )
      .toList();

  int get _hiddenCount => widget.engine.logs.length - _visibleEntries.length;

  static String _levelLabel(String level) {
    return switch (level) {
      'info' => '信息',
      'warn' => '警告',
      'error' => '错误',
      'debug' => '调试',
      'trace' => '跟踪',
      _ => level,
    };
  }

  Color _levelColor(BuildContext context, String level) {
    return switch (level) {
      'error' => AppColors.danger,
      'warn' => AppColors.warning,
      _ => context.palette.textSecondary,
    };
  }

  String _formatEntries(List<EngineLogEntry> entries) => entries
      .map(
        (EngineLogEntry e) =>
            '${e.latestAt.toIso8601String()} [${e.level}]${e.count > 1 ? ' (×${e.count})' : ''} ${e.message}',
      )
      .join('\n');

  void _resetFilters() {
    setState(() {
      _levelFilter = '全部';
      _sourceFilter = '全部来源';
      _query = '';
      _searchController.clear();
    });
  }

  Future<void> _confirmClearView() async {
    final int count = _visibleEntries.length;
    if (count == 0) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('清除日志（仅当前视图）？'),
        content: Text(
          '引擎暂无清除日志接口，此操作不会删除引擎里的日志，'
          '只把当前抽屉里已有的 $count 条隐藏起来，方便看之后的新日志。'
          '关闭并重开抽屉后，这些日志会再次出现。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('仅清当前视图'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _clearedThrough = widget.engine.logs.last);
    showSkySnackBar(context, '已隐藏当前视图的 $count 条日志（引擎未删除）');
  }

  /// Same export route as the diagnostics file in the system drawer:
  /// a timestamped .txt in the app documents directory, with the
  /// path shown in the drawer and copied for pasting elsewhere.
  Future<void> _exportLogsFile() async {
    if (_exporting) return;
    final List<EngineLogEntry> shown = _shownLogs.reversed.toList();
    if (shown.isEmpty) return;
    setState(() => _exporting = true);
    try {
      final Directory dir = await getApplicationDocumentsDirectory();
      final DateTime now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final String name = 'skylane-logs-'
          '${now.year}${two(now.month)}${two(now.day)}-'
          '${two(now.hour)}${two(now.minute)}${two(now.second)}.txt';
      final File file = File('${dir.path}/$name');
      final String header = 'SkyLane 运行日志\n'
          '导出时间：${now.toIso8601String()}\n'
          '范围：${_filterActive ? '当前筛选结果' : '全部日志'}'
          '（级别 $_levelFilter · 来源 $_sourceFilter'
          '${_query.trim().isEmpty ? '' : ' · 搜索「${_query.trim()}」'}）'
          '，共 ${shown.length} 条\n'
          '---\n';
      await file.writeAsString(
        '$header${_formatEntries(shown)}\n',
        flush: true,
      );
      await Clipboard.setData(ClipboardData(text: file.path));
      if (!mounted) return;
      setState(() => _exportedPath = file.path);
      showSkySnackBar(context, '日志文件已导出，文件路径已复制');
    } catch (e) {
      if (!mounted) return;
      showSkySnackBar(context, '导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _emptyState(BuildContext context) {
    final bool clearedEmpty =
        _visibleEntries.isEmpty && widget.engine.logs.isNotEmpty;
    final String title;
    final String hint;
    final Widget action;
    if (_filterActive && _visibleEntries.isNotEmpty) {
      title = '没有匹配的日志';
      hint = '换个关键词，或清除级别 / 来源筛选再看';
      action = SkyPrimaryButton(
        label: '清除筛选',
        icon: Icons.filter_alt_off_outlined,
        onPressed: _resetFilters,
      );
    } else if (clearedEmpty) {
      title = '当前视图已清空';
      hint = '只是隐藏了已有条目，新日志出现时会在这里显示；'
          '引擎里的日志并未删除';
      action = SkyPrimaryButton(
        label: '恢复显示',
        icon: Icons.visibility_outlined,
        onPressed: () => setState(() => _clearedThrough = null),
      );
    } else {
      title = '暂无日志';
      hint = '去首页连接内核，或更新规则集后，这里会出现记录';
      action = SkyPrimaryButton(
        label: '关闭',
        icon: Icons.close,
        onPressed: () => Navigator.of(context).maybePop(),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
      child: Column(
        children: <Widget>[
          Icon(
            Icons.terminal_outlined,
            size: 36,
            color: context.palette.textMuted,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            title,
            style: AppText.of(context)
                .sectionTitle()
                .copyWith(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
          ),
          const SizedBox(height: AppSpacing.md),
          action,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<EngineLogEntry> logs = _shownLogs;
    final int visibleTotal = _visibleEntries.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          controller: _searchController,
          autocorrect: false,
          style: AppText.of(context).body(),
          decoration: skyInputDecoration(
            context,
            label: '搜索日志',
            hint: '输入关键词过滤日志内容',
            icon: Icons.search_outlined,
          ).copyWith(
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除搜索',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() {
                      _query = '';
                      _searchController.clear();
                    }),
                  ),
          ),
          onChanged: (String v) => setState(() => _query = v),
        ),
        const SizedBox(height: AppSpacing.md),
        SegmentedCapsule(
          options: const <String>['全部来源', '内核 core', '引擎'],
          selected: _sourceFilter,
          onSelected: (String v) => setState(() => _sourceFilter = v),
        ),
        const SizedBox(height: AppSpacing.sm),
        SegmentedCapsule(
          options: const <String>['全部', '信息', '警告', '错误'],
          selected: _levelFilter,
          onSelected: (String v) => setState(() => _levelFilter = v),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '显示 ${logs.length} 条 · 当前视图共 $visibleTotal 条'
          '${_hiddenCount > 0 ? '（已隐藏 $_hiddenCount 条，仅本视图）' : ''}',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
        const SizedBox(height: AppSpacing.sm),
        SkyGroupCard(
          children: <Widget>[
            if (logs.isEmpty)
              _emptyState(context)
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: logs.length,
                  itemBuilder: (BuildContext context, int i) {
                    final EngineLogEntry log = logs[i];
                    final String time =
                        '${log.latestAt.hour.toString().padLeft(2, '0')}:'
                        '${log.latestAt.minute.toString().padLeft(2, '0')}:'
                        '${log.latestAt.second.toString().padLeft(2, '0')}';
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        '$time [${_levelLabel(log.level)}]${log.count > 1 ? ' ×${log.count}' : ''} ${log.message}',
                        style: AppText.of(context).mono(
                          size: 11.5,
                          color: log.isRoutineConnectionError
                              ? context.palette.textMuted
                              : _levelColor(context, log.level),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
        if (_exportedPath != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '日志文件：$_exportedPath（路径已复制）',
            style: AppText.of(context).mono(
              size: 11.5,
              color: context.palette.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: SkyPrimaryButton(
                label: _filterActive ? '复制筛选结果' : '复制全部日志',
                icon: Icons.copy_outlined,
                onPressed: logs.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(
                          ClipboardData(
                            text: _formatEntries(logs.reversed.toList()),
                          ),
                        );
                        if (context.mounted) {
                          showSkySnackBar(
                            context,
                            _filterActive
                                ? '已复制 ${logs.length} 条筛选结果'
                                : '日志已复制到剪贴板',
                          );
                        }
                      },
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: logs.isEmpty || _exporting ? null : _exportLogsFile,
                icon: _exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('导出日志文件'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.textSecondary,
                  side: BorderSide(color: context.palette.borderStrong),
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.md,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: visibleTotal == 0 ? null : _confirmClearView,
            icon: const Icon(Icons.delete_outline, size: 17),
            label: const Text('清除日志（仅当前视图）'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.danger,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 账号与云抽屉：WebDAV 备份/恢复真实执行（PUT/GET 配置 JSON，Basic Auth）。
// 密码明文存于应用私有目录（无加密存储组件），界面明确提示。
// ---------------------------------------------------------------------------

class _AccountDrawer extends StatefulWidget {
  const _AccountDrawer({required this.controller});

  final AppController controller;

  @override
  State<_AccountDrawer> createState() => _AccountDrawerState();
}

class _AccountDrawerState extends State<_AccountDrawer> {
  late final TextEditingController _urlController =
      TextEditingController(text: widget.controller.settings.webdavUrl);
  late final TextEditingController _userController =
      TextEditingController(text: widget.controller.settings.webdavUsername);
  late final TextEditingController _passwordController =
      TextEditingController(text: widget.controller.settings.webdavPassword);

  bool _showPassword = false;
  bool _busy = false;
  String? _status;
  bool _statusIsError = false;

  @override
  void dispose() {
    _urlController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  AppSettings get _settings => widget.controller.settings;

  void _saveTarget() {
    widget.controller.updateSettings((AppSettings settings) {
      settings
        ..webdavUrl = _urlController.text.trim()
        ..webdavUsername = _userController.text.trim()
        ..webdavPassword = _passwordController.text;
    });
  }

  WebDavClient _client() {
    _saveTarget();
    return WebDavClient(
      url: _urlController.text,
      username: _userController.text.trim(),
      password: _passwordController.text,
    );
  }

  void _recordSync(String result) {
    widget.controller.updateSettings((AppSettings settings) {
      settings
        ..webdavLastSyncAt = DateTime.now().toIso8601String()
        ..webdavLastSyncResult = result;
    });
  }

  Future<void> _run(Future<String> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      final String message = await action();
      if (mounted) setState(() => _status = message);
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = e is WebDavException ? e.message : '操作失败：$e';
          _statusIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testConnection() => _run(() async {
        final WebDavClient client = _client();
        final String result = await client.testConnection();
        return '$result（备份文件：${client.fileUri.pathSegments.last}）';
      });

  Future<void> _backup() => _run(() async {
        final WebDavClient client = _client();
        final String json = buildBackupJson(widget.controller.state);
        await client.upload(json);
        final String summary = backupSummary(widget.controller.state);
        _recordSync('备份成功：$summary');
        return '备份成功：$summary 已上传到云端';
      });

  Future<void> _restore() async {
    if (_busy) return;
    final WebDavClient client;
    final String text;
    final StoredState restored;
    setState(() {
      _busy = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      client = _client();
      text = await client.download();
      restored = parseBackupJson(text);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = e is WebDavException ? e.message : '恢复失败：$e';
          _statusIsError = true;
        });
      }
      return;
    }
    if (!mounted) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('从云端恢复？'),
        content: Text(
          '云端备份包含 ${backupSummary(restored)}。\n\n'
          '恢复会覆盖本机现有的订阅、节点、策略与设置'
          '（WebDAV 地址与密码保留本机的）。此操作不可撤销。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('覆盖恢复'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      setState(() => _busy = false);
      return;
    }
    widget.controller.replaceState(restored);
    _recordSync('恢复成功：${backupSummary(restored)}');
    setState(() {
      _busy = false;
      _status = '恢复成功：${backupSummary(restored)} 已应用到本机';
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool isHttp =
        _urlController.text.trim().toLowerCase().startsWith('http://');
    final String lastSync = _settings.webdavLastSyncAt.isEmpty
        ? '尚未同步过'
        : '上次同步 ${_ToolsPageState._shortSyncTime(_settings.webdavLastSyncAt)}'
            '${_settings.webdavLastSyncResult.isEmpty ? '' : ' · ${_settings.webdavLastSyncResult}'}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            const SkyRow(
              icon: Icons.person_outline,
              color: SkyTileColors.blue,
              title: '本地账号',
              subtitle: '无需注册或登录，订阅与策略只保存在本机',
              trailing: Text('本地优先'),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                style: AppText.of(context).mono(size: 13),
                decoration: skyInputDecoration(
                  context,
                  label: 'WebDAV 服务器地址',
                  hint: 'https://dav.example.com/remote.php/dav/files/me/',
                  icon: Icons.cloud_outlined,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: TextField(
                controller: _userController,
                autocorrect: false,
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(
                  context,
                  label: 'WebDAV 用户名',
                  icon: Icons.person_outline,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: TextField(
                controller: _passwordController,
                obscureText: !_showPassword,
                autocorrect: false,
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(
                  context,
                  label: 'WebDAV 密码（建议用应用专用密码）',
                  icon: Icons.lock_outline,
                ).copyWith(
                  suffixIcon: IconButton(
                    tooltip: _showPassword ? '隐藏密码' : '显示密码',
                    icon: Icon(
                      _showPassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 19,
                    ),
                    onPressed: () =>
                        setState(() => _showPassword = !_showPassword),
                  ),
                ),
              ),
            ),
            SkyRow(
              icon: Icons.history_outlined,
              color: SkyTileColors.slate,
              title: '同步状态',
              subtitle: lastSync,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '备份内容：订阅、节点、策略、自动化规则与设置（JSON，'
          '存到地址下的 skylane-backup.json；地址直接指向 .json 文件时用该文件）。'
          '备份包含订阅链接与节点凭据，请确保 WebDAV 服务器可信。\n'
          '密码安全：密码以明文保存在 App 私有目录（暂无加密存储），'
          '不会写进备份文件；建议为 SkyLane 单独创建应用专用密码，'
          '不要用主账号密码。',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
        if (isHttp) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '警告：当前是 http 明文地址，密码与备份内容在传输中可被窃听，'
            '强烈建议改用 https。',
            style: AppText.of(context)
                .bodySmall(AppColors.danger)
                .copyWith(fontSize: 13),
          ),
        ],
        if (_status != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            _status!,
            style: AppText.of(context)
                .bodySmall(_statusIsError ? AppColors.danger : null)
                .copyWith(fontSize: 13),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _testConnection,
                icon: const Icon(Icons.cloud_done_outlined, size: 18),
                label: const Text('测试连接'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.md,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: SkyPrimaryButton(
                label: _busy ? '处理中…' : '立即备份',
                icon: Icons.cloud_upload_outlined,
                onPressed: _busy ? null : _backup,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () {
                        _saveTarget();
                        showSkySnackBar(context, 'WebDAV 目标已保存到本地');
                      },
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('保存目标'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.md,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _restore,
                icon: const Icon(Icons.cloud_download_outlined, size: 18),
                label: const Text('从云端恢复'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.md,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// DNS 抽屉：境外/国内/自定义分段，应用真写 profile.dns。
// ---------------------------------------------------------------------------

class _DnsDrawer extends StatefulWidget {
  const _DnsDrawer({required this.engine, required this.controller});

  final EngineController engine;
  final AppController controller;

  @override
  State<_DnsDrawer> createState() => _DnsDrawerState();
}

class _DnsDrawerState extends State<_DnsDrawer> {
  static const List<(String, String)> _remotePresets = <(String, String)>[
    ('dns.google', 'Google DoH'),
    ('cloudflare-dns.com', 'Cloudflare DoH'),
    ('dns.quad9.net', 'Quad9 DoH'),
    ('doh.pub', '腾讯 DoH'),
    ('dns.alidns.com', '阿里 DoH'),
  ];
  static const List<(String, String)> _directPresets = <(String, String)>[
    ('dns.alidns.com', '阿里 DoH'),
    ('doh.pub', '腾讯 DoH'),
    ('223.5.5.5', '阿里公共 DNS'),
    ('119.29.29.29', '腾讯公共 DNS'),
  ];

  late String _segment = switch (widget.controller.settings.dnsSegment) {
    'direct' => 'direct',
    'custom' => 'custom',
    _ => 'remote',
  };
  late final TextEditingController _remoteController =
      TextEditingController(text: widget.engine.profile.dns.remoteServer);
  late final TextEditingController _directController =
      TextEditingController(text: widget.engine.profile.dns.directServer);
  late bool _fakeIp = widget.engine.profile.dns.fakeIpEnabled;
  late String _strategy = widget.engine.profile.dns.strategy;
  late bool _respectRules = widget.controller.settings.dnsRespectRules;
  String? _error;

  @override
  void dispose() {
    _remoteController.dispose();
    _directController.dispose();
    super.dispose();
  }

  String get _segmentLabel => switch (_segment) {
        'direct' => '国内',
        'custom' => '自定义',
        _ => '境外',
      };

  /// Parses `host`, `host/path` or a full DoH URL into (host, path).
  (String, String?)? _parseServer(String raw) {
    final String value = raw.trim();
    if (value.isEmpty || value.contains(' ')) return null;
    if (value.contains('://')) {
      final Uri? uri = Uri.tryParse(value);
      if (uri == null || uri.host.isEmpty) return null;
      return (uri.host, uri.path.isEmpty ? null : uri.path);
    }
    final int slash = value.indexOf('/');
    final String host = slash < 0 ? value : value.substring(0, slash);
    final String? path = slash < 0 ? null : value.substring(slash);
    if (host.isEmpty) return null;
    return (host, path);
  }

  void _apply() {
    final DnsSettings current = widget.engine.profile.dns;
    final (String, String?)? remote = _parseServer(_remoteController.text);
    final (String, String?)? direct = _parseServer(_directController.text);
    if (remote == null || direct == null) {
      setState(() => _error = 'DNS 地址不合法：填写域名、IP 或完整 DoH 地址');
      return;
    }
    final DnsSettings next = DnsSettings(
      remoteServer: remote.$1,
      remotePath: remote.$2 ?? current.remotePath,
      directServer: direct.$1,
      directPath: direct.$2 ?? current.directPath,
      strategy: _strategy,
      fakeIpEnabled: _fakeIp,
      fakeIpInet4Range: current.fakeIpInet4Range,
      fakeIpInet6Range: current.fakeIpInet6Range,
    );
    widget.engine.setProfile(
      widget.engine.profile.copyWith(dns: next),
    );
    widget.controller.settings
      ..dnsSegment = _segment
      ..dnsRespectRules = _respectRules;
    persistAppSettings(widget.controller);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool running = widget.engine.connected;
    Navigator.of(context).pop();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          running ? 'DNS 已应用，内核正在热重载' : 'DNS 已应用到当前方案',
        ),
        duration: const Duration(milliseconds: 2400),
      ),
    );
  }

  Widget _serverField({
    required String label,
    required TextEditingController controller,
    required String hint,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.url,
        autocorrect: false,
        style: AppText.of(context).mono(size: 13.5),
        decoration: skyInputDecoration(
          context,
          label: label,
          hint: hint,
          icon: Icons.dns_outlined,
        ),
        onChanged: (_) => setState(() => _error = null),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final DnsSettings applied = widget.engine.profile.dns;
    final bool isRemote = _segment == 'remote';
    final bool isCustom = _segment == 'custom';
    final List<(String, String)> presets =
        isRemote ? _remotePresets : _directPresets;
    final TextEditingController activeController =
        isRemote ? _remoteController : _directController;
    final String activeValue = activeController.text.trim();
    final List<(String, String)> presetOptions = <(String, String)>[
      if (!presets.any(((String, String) p) => p.$1 == activeValue))
        (activeValue, '当前：$activeValue'),
      ...presets,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SegmentedCapsule(
          options: const <String>['境外', '国内', '自定义'],
          selected: _segmentLabel,
          onSelected: (String v) {
            setState(() {
              _segment = switch (v) {
                '国内' => 'direct',
                '自定义' => 'custom',
                _ => 'remote',
              };
              _error = null;
            });
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          switch (_segment) {
            'direct' => '国内域名直连解析用的服务器',
            'custom' => '分别填写境外与国内服务器，并选择解析策略',
            _ => '境外域名经代理出口解析用的服务器',
          },
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyGroupCard(
          children: <Widget>[
            if (!isCustom)
              SkyDropdownRow(
                icon: Icons.cloud_outlined,
                color: SkyTileColors.blue,
                title: 'DoH 服务',
                subtitle: '选择预设会填入下方主 DNS',
                options: presetOptions,
                value: activeValue,
                onChanged: (String v) {
                  setState(() {
                    activeController.text = v;
                    _error = null;
                  });
                },
              ),
            if (isCustom) ...<Widget>[
              _serverField(
                label: '境外主 DNS',
                controller: _remoteController,
                hint: 'dns.google',
              ),
              _serverField(
                label: '国内主 DNS',
                controller: _directController,
                hint: 'dns.alidns.com',
              ),
              SkyDropdownRow(
                icon: Icons.swap_horiz_outlined,
                color: SkyTileColors.purple,
                title: '解析策略',
                subtitle: '写入当前方案的 DNS strategy',
                options: const <(String, String)>[
                  ('prefer_ipv4', '优先 IPv4'),
                  ('prefer_ipv6', '优先 IPv6'),
                  ('ipv4_only', '仅 IPv4'),
                  ('ipv6_only', '仅 IPv6'),
                ],
                value: _strategy,
                onChanged: (String v) => setState(() => _strategy = v),
              ),
            ] else
              _serverField(
                label: isRemote ? '境外主 DNS' : '国内主 DNS',
                controller: activeController,
                hint: isRemote ? 'dns.google' : 'dns.alidns.com',
              ),
            SkySwitchRow(
              icon: Icons.badge_outlined,
              color: SkyTileColors.teal,
              title: 'FakeIP',
              subtitle: '虚拟 IP 占位解析结果 · 网段 '
                  '${applied.fakeIpInet4Range} / ${applied.fakeIpInet6Range}',
              value: _fakeIp,
              onChanged: (bool v) => setState(() => _fakeIp = v),
            ),
            SkySwitchRow(
              icon: Icons.alt_route_outlined,
              color: SkyTileColors.orange,
              title: '遵循路由规则',
              subtitle: '国内域名直连解析 · 关闭则全部经代理解析',
              value: _respectRules,
              onChanged: (bool v) => setState(() => _respectRules = v),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '当前已应用：境外 ${applied.remoteServer} · '
          '国内 ${applied.directServer} · '
          'FakeIP ${applied.fakeIpEnabled ? '开' : '关'} · '
          '策略 ${applied.strategy}',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _error!,
            style: AppText.of(context).bodySmall(AppColors.danger),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        SkyPrimaryButton(label: '应用 DNS 设置', onPressed: _apply),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// System 抽屉：真实内核/CPU/内存/连接/流量，均来自内核事件与
// 平台采样；无样本时明确标注采样中/未连接，不展示模拟值。
// ---------------------------------------------------------------------------

class _SystemDrawer extends StatefulWidget {
  const _SystemDrawer({required this.engine, required this.controller});

  final EngineController engine;
  final AppController controller;

  @override
  State<_SystemDrawer> createState() => _SystemDrawerState();
}

class _SystemDrawerState extends State<_SystemDrawer> {
  EngineController get _engine => widget.engine;

  int _rssBytes = ProcessInfo.currentRss;
  bool _restarting = false;
  bool _exporting = false;
  bool _showConnections = false;
  String? _exportedPath;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onChanged);
    // CPU needs two native samples to diff; poll while the drawer
    // is open so it (and RSS) stay live even with the kernel
    // stopped. First poll only establishes the baseline.
    unawaited(_engine.refreshSystemStats());
    _refreshTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_engine.refreshSystemStats());
      if (mounted) setState(() => _rssBytes = ProcessInfo.currentRss);
    });
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _engine.removeListener(_onChanged);
    super.dispose();
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  String get _kernelStateLabel {
    return switch (_engine.kernelState) {
      KernelState.running => '运行中',
      KernelState.starting => '启动中',
      KernelState.stopping => '停止中',
      KernelState.error => '异常',
      KernelState.stopped => _engine.kernelAvailable ? '已停止' : '未集成',
    };
  }

  /// Diagnostics text without secrets: no subscription URLs, node
  /// servers/passwords, or LAN credentials are included.
  String _diagnosticsText() {
    final profile = _engine.profile;
    final settings = widget.controller.settings;
    final insights = _engine.insights;
    final int cached = profile.ruleSets
        .where((RuleSetRef r) => r.path != null && r.path!.isNotEmpty)
        .length;
    final StringBuffer buffer = StringBuffer()
      ..writeln('SkyLane 诊断报告')
      ..writeln('生成时间：${DateTime.now().toIso8601String()}')
      ..writeln('App：${AppConfig.versionLabel}（${AppConfig.packageName}）')
      ..writeln(
        '内核：$_kernelStateLabel · '
        '${_engine.kernelVersion ?? '未集成'}',
      )
      ..writeln('方案：${profile.name}（${profile.id}）')
      ..writeln(
        '入站：TUN ${profile.tunEnabled ? '开' : '关'} · '
        '混合端口 ${profile.mixedPort} · 日志级别 ${profile.logLevel}',
      )
      ..writeln(
        'DNS：境外 ${profile.dns.remoteServer} · '
        '国内 ${profile.dns.directServer} · '
        'FakeIP ${profile.dns.fakeIpEnabled} · 策略 ${profile.dns.strategy}',
      )
      ..writeln(
        '节点：${_engine.nodes.length} 个 · '
        '订阅：${widget.controller.subscriptions.length} 个'
        '（地址未包含）',
      )
      ..writeln(
        '规则集：${profile.ruleSets.length} 个，本地缓存 $cached 个，'
        '最近更新 ${_engine.rulesetsUpdatedAt?.toIso8601String() ?? '无'}',
      )
      ..writeln(
        '流量：会话 ↓${insights.sessionDownlinkBytes} '
        '↑${insights.sessionUplinkBytes} 字节 · '
        '累计 ↓${insights.totalDownlinkBytes} '
        '↑${insights.totalUplinkBytes} 字节',
      )
      ..writeln(
        'CPU：${_engine.cpuPercent == null ? '采样中' : '${_engine.cpuPercent!.toStringAsFixed(1)}%（本进程占全部核心）'} · '
        '连接：入 ${_engine.connectionsIn ?? 0} · 出 ${_engine.connectionsOut ?? 0}'
        ' · 活动列表 ${_engine.activeConnections} 条',
      )
      ..writeln('进程内存 RSS：$_rssBytes 字节')
      ..writeln(
        '偏好：开机自连 ${settings.autoConnectOnBoot} · '
        'Kill switch ${settings.killSwitchEnabled} · '
        '允许局域网 ${settings.lanShareEnabled} · '
        'TUN 栈 ${settings.tunStack} · MTU ${settings.tunMtu}',
      );
    if (_engine.lastError != null) {
      buffer.writeln('最近错误：${_engine.lastError}');
    }
    buffer
      ..writeln()
      ..writeln('--- 最近日志 ---')
      ..writeln(
        _engine.logs.isEmpty ? '（无）' : _engine.exportLogs(),
      );
    return buffer.toString();
  }

  Future<void> _restartCore() async {
    if (_restarting || _engine.busy) return;
    setState(() => _restarting = true);
    try {
      if (_engine.connected) {
        await _engine.disconnect();
      }
      final bool accepted = await _engine.connect();
      if (!mounted) return;
      showSkySnackBar(
        context,
        accepted ? '内核启动请求已受理，等待就绪' : (_engine.lastError ?? '内核启动失败'),
      );
    } finally {
      if (mounted) setState(() => _restarting = false);
    }
  }

  Future<void> _exportDiagnostics() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final Directory dir = await getApplicationDocumentsDirectory();
      final DateTime now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final String name = 'skylane-diagnostics-'
          '${now.year}${two(now.month)}${two(now.day)}-'
          '${two(now.hour)}${two(now.minute)}${two(now.second)}.txt';
      final File file = File('${dir.path}/$name');
      await file.writeAsString(_diagnosticsText(), flush: true);
      if (!mounted) return;
      setState(() => _exportedPath = file.path);
      showSkySnackBar(context, '诊断文件已导出');
    } catch (e) {
      if (!mounted) return;
      showSkySnackBar(context, '导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Live connection list aggregated from CommandConnections
  /// events (domain/destination, outbound, per-connection bytes).
  Widget _connectionList(BuildContext context) {
    final List<ActiveConnection> connections = _engine.activeConnectionList;
    if (connections.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(52, 0, 0, AppSpacing.md),
        child: Text(
          _engine.connected ? '暂无活动连接' : '连接后由内核实时上报',
          style: AppText.of(context).caption(),
        ),
      );
    }
    final List<ActiveConnection> shown = connections.take(20).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(52, 0, 0, AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final ActiveConnection conn in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    conn.host.isEmpty ? '未知目标' : conn.host,
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    '${conn.network.isEmpty ? '' : '${conn.network.toUpperCase()} · '}'
                    '${conn.outbound.isEmpty ? '未知出口' : conn.outbound}'
                    ' · ↓ ${_formatBytes(conn.downlinkBytes)}'
                    ' ↑ ${_formatBytes(conn.uplinkBytes)}',
                    style: AppText.of(context).caption(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          if (connections.length > shown.length)
            Text(
              '另有 ${connections.length - shown.length} 条未显示（按流量排序）',
              style: AppText.of(context).caption(),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final insights = _engine.insights;
    final int cached = _engine.profile.ruleSets
        .where((RuleSetRef r) => r.path != null && r.path!.isNotEmpty)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.memory_outlined,
              color: SkyTileColors.purple,
              title: 'sing-box 内核',
              subtitle: _engine.kernelVersion == null
                  ? '当前构建未集成内核（libbox）'
                  : '版本 ${_engine.kernelVersion}'
                      '${_engine.connected ? ' · 已运行 ${formatDuration(insights.connectedSeconds)}' : ''}',
              trailing: Text(
                _kernelStateLabel,
                style: AppText.of(context).bodySmall(
                  _engine.connected
                      ? AppColors.success
                      : context.palette.textMuted,
                ),
              ),
            ),
            SkyRow(
              icon: Icons.developer_board_outlined,
              color: SkyTileColors.slate,
              title: 'CPU 占用',
              subtitle: '本进程（含内核）占全部核心',
              trailing: Text(
                _engine.cpuPercent == null
                    ? '采样中'
                    : '${_engine.cpuPercent!.toStringAsFixed(1)}%',
                style: AppText.of(context).mono(size: 13),
              ),
              onTap: () => unawaited(_engine.refreshSystemStats()),
            ),
            SkyRow(
              icon: Icons.storage_outlined,
              color: SkyTileColors.teal,
              title: '进程内存',
              subtitle: '本机 App 进程 RSS，点按刷新',
              trailing: Text(
                _formatBytes(_rssBytes),
                style: AppText.of(context).mono(size: 13),
              ),
              onTap: () => setState(() => _rssBytes = ProcessInfo.currentRss),
            ),
            SkyRow(
              icon: Icons.cable_outlined,
              color: SkyTileColors.blue,
              title: '活动连接',
              subtitle: !_engine.connected
                  ? '未连接'
                  : _engine.connectionsIn == null
                      ? '等待内核上报'
                      : '入站 ${_engine.connectionsIn} · '
                          '出站 ${_engine.connectionsOut ?? 0}，点按看列表',
              trailing: Text(
                '${_engine.activeConnections} 条',
                style: AppText.of(context).mono(size: 13),
              ),
              onTap: () => setState(() => _showConnections = !_showConnections),
            ),
            if (_showConnections) _connectionList(context),
            SkyRow(
              icon: Icons.swap_vert_outlined,
              color: SkyTileColors.green,
              title: '会话流量',
              // Short subtitle + total-only trailing: the old
              // cumulative subtitle and ↓/↑ trailing squeezed
              // each other into truncation on narrow screens.
              subtitle: '↓ ${_formatBytes(insights.sessionDownlinkBytes)}'
                  ' · ↑ ${_formatBytes(insights.sessionUplinkBytes)}',
              trailing: Text(
                _formatBytes(
                  insights.sessionDownlinkBytes + insights.sessionUplinkBytes,
                ),
                style: AppText.of(context).mono(size: 13),
              ),
            ),
            SkyRow(
              icon: Icons.history_outlined,
              color: SkyTileColors.green,
              title: '累计流量',
              subtitle: '历史总计（跨会话）',
              trailing: Text(
                '↓ ${_formatBytes(insights.totalDownlinkBytes)}'
                ' ↑ ${_formatBytes(insights.totalUplinkBytes)}',
                style: AppText.of(context).mono(size: 12),
              ),
            ),
            SkyRow(
              icon: Icons.rule_outlined,
              color: SkyTileColors.orange,
              title: '规则集缓存',
              subtitle: '本地缓存 $cached/${_engine.profile.ruleSets.length} 个'
                  '${_engine.rulesetStatus == null ? '' : ' · ${_engine.rulesetStatus}'}',
            ),
            if (_engine.lastError != null)
              SkyRow(
                icon: Icons.error_outline,
                color: SkyTileColors.orange,
                title: '最近错误',
                subtitle: _engine.lastError,
              ),
          ],
        ),
        if (_exportedPath != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '诊断文件：$_exportedPath',
            style: AppText.of(context).mono(
              size: 11.5,
              color: context.palette.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: SkyPrimaryButton(
                label: _engine.connected ? '重启内核' : '启动内核',
                icon: Icons.restart_alt,
                onPressed: (_restarting || _engine.busy) ? null : _restartCore,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _exporting ? null : _exportDiagnostics,
                icon: _exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('导出诊断'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.textSecondary,
                  side: BorderSide(color: context.palette.borderStrong),
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.md,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: _diagnosticsText()),
              );
              if (context.mounted) {
                showSkySnackBar(context, '诊断文本已复制（不含订阅地址与密码）');
              }
            },
            icon: const Icon(Icons.copy_outlined, size: 17),
            label: const Text('复制诊断文本'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ],
    );
  }
}
