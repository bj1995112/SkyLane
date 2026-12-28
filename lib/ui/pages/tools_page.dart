import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/common_widgets.dart';
import 'network_page.dart';
import 'settings_page.dart';

/// 05 工具 — grouped white-card entries (clean-room wording).
///
/// Diagnostics run for real where a data source exists (interfaces,
/// resolver, TCP connect timing, engine logs, process RSS); entries
/// whose engine is not wired yet (WebDAV sync, automation execution)
/// say so on the row and inside their drawer instead of simulating
/// a result. Settings live in a bottom drawer, per the observed
/// layout; language is Chinese-only for now and labelled as such.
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
              subtitle: '网卡、DNS 解析与连通性 · $_kernelLabel',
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
                  : '直连 TCP 建连耗时 · 共 ${_engine.nodes.length} 个节点',
              onTap: () => showSkyDrawer(
                context,
                title: '节点测速',
                subtitle: '直连每个节点地址的 TCP 建连耗时，'
                    '不代表经代理的实际延迟',
                child: _SpeedTestDrawer(engine: _engine),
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
        const SkyGroupTitle('账号与自动化'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.cloud_outlined,
              color: SkyTileColors.blue,
              title: '账号与云备份',
              subtitle: _settings.webdavUrl.isEmpty
                  ? '本地优先，无需账号 · WebDAV 同步未实现'
                  : '已填写 WebDAV 地址 · 同步引擎未实现',
              onTap: () => showSkyDrawer(
                context,
                title: '账号与云备份',
                subtitle: 'SkyLane 本地优先，不需要注册账号',
                child: _AccountDrawer(controller: _controller),
              ),
            ),
            SkyRow(
              icon: Icons.auto_mode_outlined,
              color: SkyTileColors.purple,
              title: '自动化',
              subtitle: _settings.automationRules.isEmpty
                  ? '按 Wi-Fi 或时间自动连接 / 断开 · 执行引擎未接'
                  : '${_settings.automationRules.length} 条规则'
                      '（启用 $enabledRules）· 执行引擎未接',
              onTap: () => _pushPage(
                _AutomationPage(controller: _controller),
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
                  '国内 ${profile.dns.directServer} · '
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
              subtitle: '$_kernelLabel · 进程内存与诊断导出',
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
              subtitle: '连接、TUN、防泄漏、内核、TLS 与更新',
              onTap: () => showSettingsDrawer(
                context,
                engine: _engine,
                controller: _controller,
              ),
            ),
            SkyDropdownRow(
              icon: Icons.translate_outlined,
              color: SkyTileColors.blue,
              title: '语言',
              subtitle: '仅简体中文，其他未实现',
              options: const <(String, String)>[
                ('zh-Hans', '简体中文'),
              ],
              value: _settings.language,
              onChanged: (String v) {
                _settings.language = v;
                persistAppSettings(_controller);
              },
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
        const SizedBox(height: AppSpacing.cardGap),
        Text(
          '标注「待内核支持 / 未实现」的项目只会保存你的偏好，'
          '不会假装已经生效；接入后将直接沿用已保存的值。',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 自动化子页：规则真实持久化，执行引擎未接（明确标注）。
// ---------------------------------------------------------------------------

class _AutomationPage extends StatefulWidget {
  const _AutomationPage({required this.controller});

  final AppController controller;

  @override
  State<_AutomationPage> createState() => _AutomationPageState();
}

class _AutomationPageState extends State<_AutomationPage> {
  AppController get _controller => widget.controller;
  List<AutomationRule> get _rules => _controller.settings.automationRules;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    super.dispose();
  }

  String _ruleSubtitle(AutomationRule rule) {
    final String trigger = rule.kind == 'time'
        ? '每天 ${rule.startTime}–${rule.endTime}'
        : '连接 Wi-Fi「${rule.ssid.isEmpty ? '未填写' : rule.ssid}」时';
    final String action = rule.action == 'disconnect' ? '断开连接' : '自动连接';
    return '$trigger · $action';
  }

  Future<void> _editRule([AutomationRule? rule]) async {
    await showSkyDrawer(
      context,
      title: rule == null ? '新建自动化规则' : '编辑自动化规则',
      subtitle: '规则保存到本地；执行引擎未接，暂不会自动触发',
      child: _AutomationRuleEditor(controller: _controller, rule: rule),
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
          subtitle: '按 Wi-Fi 或时间自动连接 / 断开',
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
                  '规则会真实保存到本地，但自动执行引擎尚未接入'
                  '（需要 Wi-Fi 状态监听与后台调度），保存后不会自动触发。',
                  style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
                ),
              ),
            ],
          ),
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
                      '新建一条按 Wi-Fi 名称或时间段触发的规则',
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
                icon: rule.kind == 'time'
                    ? Icons.schedule_outlined
                    : Icons.wifi_outlined,
                color: rule.kind == 'time'
                    ? SkyTileColors.orange
                    : SkyTileColors.blue,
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
                    Switch(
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
      ],
    );
  }
}

class _AutomationRuleEditor extends StatefulWidget {
  const _AutomationRuleEditor({required this.controller, this.rule});

  final AppController controller;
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
  late String _action = widget.rule?.action ?? 'connect';
  late bool _enabled = widget.rule?.enabled ?? true;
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
          action: _action,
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
        ..action = _action;
    }
    persistAppSettings(widget.controller);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('规则已保存到本地（执行引擎未接，暂不会自动触发）'),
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
          options: const <String>['Wi-Fi 触发', '时间触发'],
          selected: _kind == 'time' ? '时间触发' : 'Wi-Fi 触发',
          onSelected: (String v) =>
              setState(() => _kind = v == '时间触发' ? 'time' : 'wifi'),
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
            if (_kind == 'wifi')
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
              ],
              value: _action,
              onChanged: (String v) => setState(() => _action = v),
            ),
            SkySwitchRow(
              icon: Icons.toggle_on_outlined,
              color: SkyTileColors.green,
              title: '启用规则',
              subtitle: '执行引擎接入后按此开关生效',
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
// 测速抽屉：直连 TCP 建连耗时（真实探测，非经代理延迟）。
// ---------------------------------------------------------------------------

class _SpeedResult {
  const _SpeedResult({this.latencyMs, this.error});

  final int? latencyMs;
  final String? error;
}

class _SpeedTestDrawer extends StatefulWidget {
  const _SpeedTestDrawer({required this.engine});

  final EngineController engine;

  @override
  State<_SpeedTestDrawer> createState() => _SpeedTestDrawerState();
}

class _SpeedTestDrawerState extends State<_SpeedTestDrawer> {
  final Map<String, _SpeedResult> _results = <String, _SpeedResult>{};
  bool _running = false;
  bool _cancelled = false;
  int _done = 0;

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
      _results.clear();
    });
    int next = 0;
    Future<void> worker() async {
      while (!_cancelled && next < nodes.length) {
        final ProxyNode node = nodes[next++];
        final Stopwatch watch = Stopwatch()..start();
        Socket? socket;
        try {
          socket = await Socket.connect(
            node.server,
            node.port,
            timeout: const Duration(seconds: 4),
          );
          watch.stop();
          _record(node.id, _SpeedResult(latencyMs: watch.elapsedMilliseconds));
        } catch (e) {
          watch.stop();
          _record(node.id, _SpeedResult(error: _shortError(e)));
        } finally {
          socket?.destroy();
        }
      }
    }

    final int workers = nodes.length < 8 ? nodes.length : 8;
    await Future.wait(
      List<Future<void>>.generate(workers, (_) => worker()),
    );
    if (mounted) setState(() => _running = false);
  }

  void _record(String nodeId, _SpeedResult result) {
    if (!mounted) return;
    setState(() {
      _results[nodeId] = result;
      _done++;
    });
  }

  String _shortError(Object e) {
    if (e is SocketException) {
      return e.osError?.message ?? '连接失败';
    }
    return '连接失败';
  }

  @override
  Widget build(BuildContext context) {
    final List<ProxyNode> nodes = List<ProxyNode>.of(widget.engine.nodes)
      ..sort((ProxyNode a, ProxyNode b) {
        final int? la = _results[a.id]?.latencyMs;
        final int? lb = _results[b.id]?.latencyMs;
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
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _running
                    ? '测速中 $_done/${nodes.length}…'
                    : _results.isEmpty
                        ? '共 ${nodes.length} 个节点'
                        : '已完成 $_done/${nodes.length}，按耗时排序',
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
            fraction: nodes.isEmpty ? 0 : _done / nodes.length,
            color: SkyTileColors.orange,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        SkyGroupCard(
          children: nodes.map((ProxyNode node) {
            final _SpeedResult? result = _results[node.id];
            final Widget trailing;
            if (result == null) {
              trailing = Text(
                _running ? '等待中' : '未测',
                style: AppText.of(context).caption(),
              );
            } else if (result.latencyMs != null) {
              trailing = Text(
                '${result.latencyMs} ms',
                style: AppText.of(context).mono(
                  size: 13,
                  color: AppColors.latencyColor(result.latencyMs!),
                  weight: FontWeight.w700,
                ),
              );
            } else {
              trailing = Text(
                '不可达',
                style: AppText.of(context).bodySmall(AppColors.danger),
              );
            }
            return SkyRow(
              icon: Icons.dns_outlined,
              color: SkyTileColors.teal,
              title: node.name,
              subtitle: result?.error ??
                  '${node.server}:${node.port}'
                      '${node.region == null ? '' : ' · ${node.region}'}',
              trailing: trailing,
            );
          }).toList(),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '说明：这是从本机直连节点地址的 TCP 建连耗时，用于粗筛可用节点；'
          '它不经过代理协议，也不写入节点评分。连接 TUN 时路径会受隧道影响。',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 日志抽屉：真实引擎日志，可筛选、复制。
// ---------------------------------------------------------------------------

class _LogsDrawer extends StatefulWidget {
  const _LogsDrawer({required this.engine});

  final EngineController engine;

  @override
  State<_LogsDrawer> createState() => _LogsDrawerState();
}

class _LogsDrawerState extends State<_LogsDrawer> {
  String _filter = '全部';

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
    super.dispose();
  }

  bool _matches(String level) {
    return switch (_filter) {
      '信息' => level == 'info',
      '警告' => level == 'warn',
      '错误' => level == 'error',
      _ => true,
    };
  }

  Color _levelColor(BuildContext context, String level) {
    return switch (level) {
      'error' => AppColors.danger,
      'warn' => AppColors.warning,
      _ => context.palette.textSecondary,
    };
  }

  @override
  Widget build(BuildContext context) {
    final List<EngineLogEntry> logs = widget.engine.logs.reversed
        .where((EngineLogEntry e) => _matches(e.level))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SegmentedCapsule(
          options: const <String>['全部', '信息', '警告', '错误'],
          selected: _filter,
          onSelected: (String v) => setState(() => _filter = v),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyGroupCard(
          children: <Widget>[
            if (logs.isEmpty)
              Padding(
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
                      _filter == '全部' ? '暂无日志' : '没有$_filter级别的日志',
                      style: AppText.of(context)
                          .sectionTitle()
                          .copyWith(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '连接内核或更新规则集后，这里会出现记录',
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: 13),
                    ),
                  ],
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: logs.length,
                  itemBuilder: (BuildContext context, int i) {
                    final EngineLogEntry log = logs[i];
                    final String time =
                        '${log.at.hour.toString().padLeft(2, '0')}:'
                        '${log.at.minute.toString().padLeft(2, '0')}:'
                        '${log.at.second.toString().padLeft(2, '0')}';
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        '$time [${log.level}] ${log.message}',
                        style: AppText.of(context).mono(
                          size: 11.5,
                          color: _levelColor(context, log.level),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        SkyPrimaryButton(
          label: '复制全部日志',
          icon: Icons.copy_outlined,
          onPressed: widget.engine.logs.isEmpty
              ? null
              : () async {
                  await Clipboard.setData(
                    ClipboardData(text: widget.engine.exportLogs()),
                  );
                  if (context.mounted) {
                    showSkySnackBar(context, '日志已复制到剪贴板');
                  }
                },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 账号与云抽屉：WebDAV 地址/用户名真实持久化，同步引擎未实现（标注）。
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

  @override
  void dispose() {
    _urlController.dispose();
    _userController.dispose();
    super.dispose();
  }

  void _save() {
    final AppSettings settings = widget.controller.settings;
    settings
      ..webdavUrl = _urlController.text.trim()
      ..webdavUsername = _userController.text.trim();
    persistAppSettings(widget.controller);
    showSkySnackBar(context, 'WebDAV 目标已保存到本地');
  }

  @override
  Widget build(BuildContext context) {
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
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '同步引擎尚未实现：现在只能保存备份目标地址与用户名，'
          '不会上传任何数据；在引擎接入前也不收集密码。',
          style: AppText.of(context).bodySmall().copyWith(fontSize: 13),
        ),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: SkyPrimaryButton(label: '保存目标', onPressed: _save),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: null,
                icon: const Icon(Icons.cloud_sync_outlined, size: 18),
                label: const Text('立即同步（未实现）'),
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
              subtitle: 'DNS 分流跟随策略 · 当前固定遵循，关闭待内核支持',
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
// System 抽屉：真实内核/内存/流量；CPU 与连接数无来源时明确标注。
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
  String? _exportedPath;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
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
              subtitle: '平台层尚未暴露 CPU 数据，未接入',
              trailing: Text('未接入', style: AppText.of(context).caption()),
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
              subtitle: '内核尚未暴露连接列表，未接入',
              trailing: Text('未接入', style: AppText.of(context).caption()),
            ),
            SkyRow(
              icon: Icons.swap_vert_outlined,
              color: SkyTileColors.green,
              title: '会话流量',
              subtitle: '累计 ↓ ${_formatBytes(insights.totalDownlinkBytes)}'
                  ' · ↑ ${_formatBytes(insights.totalUplinkBytes)}',
              trailing: Text(
                '↓ ${_formatBytes(insights.sessionDownlinkBytes)}'
                ' ↑ ${_formatBytes(insights.sessionUplinkBytes)}',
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
