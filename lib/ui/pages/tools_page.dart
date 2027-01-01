import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/automation_engine.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../core/probe_auth.dart' show localProxyPassword, probePassword;
import '../../data/app_controller.dart';
import '../../data/app_store.dart';
import '../../data/backup_crypto.dart';
import '../../data/diagnostic_redaction.dart';
import '../../data/local_backup.dart';
import '../../data/node_probe.dart';
import '../../data/tools_layout.dart';
import '../../data/update_service.dart';
import '../../data/webdav_sync.dart';
import '../../platform/device_state.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/card_style_picker.dart';
import '../widgets/card_system.dart';
import '../widgets/common_widgets.dart';
import '../widgets/diagnostics_panel.dart';
import '../widgets/dns_trace_panel.dart';
import '../widgets/local_ping_panel.dart';
import '../widgets/exit_risk_panel.dart';
import '../widgets/stun_nat_panel.dart';
import 'network_page.dart';
import 'speedtest_page.dart';
import 'strategy_page.dart';
// SkyPrimaryButton also exists in common_widgets; hide the
// settings_page copy so this file has one unambiguous definition.
import 'settings_page.dart';

/// 05 工具 — grouped white-card entries (clean-room wording).
///
/// Diagnostics run for real where a data source exists (interfaces,
/// resolver, TCP connect timing, process RSS). Logs live only in
/// 设置 → 日志中心. WebDAV
/// backup/restore and the in-app automation engine are wired for
/// real; their limits (plain-text password storage, no background
/// execution) are stated inside their drawers instead of hidden.
/// Settings open as a full page; language switches between
/// Simplified Chinese and English (Beta).
class ToolsPage extends StatefulWidget {
  const ToolsPage({
    super.key,
    required this.engine,
    required this.controller,
    this.onOpenProxy,
    this.onSimulateDomain,
    this.simDomain,
    this.simRequestId = 0,
    this.active = true,
  });

  final EngineController engine;
  final AppController controller;

  /// Legacy callback; DNS 追踪 now opens 链路追踪 locally.
  final ValueChanged<String>? onSimulateDomain;

  /// Prefill domain for 链路追踪 when [simRequestId] changes
  /// （洞察 / 策略命中诊断 → 工具页链路追踪）.
  final String? simDomain;
  final int simRequestId;

  /// Switches to the proxy tab (shell-provided). Entries that
  /// point there （去代理页添加 / 导入节点） really navigate when
  /// this is set instead of only closing a drawer.
  final VoidCallback? onOpenProxy;

  /// False while another tab is in front (IndexedStack keeps
  /// this page mounted): notifications defer their rebuild to
  /// activation instead of rebuilding behind the home tab.
  final bool active;

  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  final ScrollController _scrollController = ScrollController();

  /// Selected group for the B 页签 / C 宫格 layouts (the A
  /// 分组列表 layout shows all three group cards instead).
  String _selectedGroup = ToolsCardGroups.all.first.key;

  bool _checkingUpdate = false;
  UpdateInfo? _availableUpdate;

  EngineController get _engine => widget.engine;
  AppController get _controller => widget.controller;
  AppSettings get _settings => _controller.settings;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onEngineChanged);
    _controller.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted && widget.active) setState(() {});
  }

  /// Engine events arrive at traffic cadence; the tools list
  /// only renders kernel state, node count and DNS summary.
  int? _engineSignature;

  void _onEngineChanged() {
    final int signature = Object.hash(
      _engine.connected,
      _engine.kernelState,
      _engine.kernelVersion,
      _engine.nodes.length,
      identityHashCode(_engine.profile),
    );
    if (signature == _engineSignature) return;
    _engineSignature = signature;
    if (mounted && widget.active) setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onEngineChanged);
    _controller.removeListener(_onChanged);
    _scrollController.dispose();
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
    final String? version = _engine.kernelVersionLabel;
    return version == null ? '内核$state' : '内核$state · $version';
  }

  static String _shortSyncTime(String iso) {
    final DateTime? at = DateTime.tryParse(iso);
    if (at == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  @override
  void didUpdateWidget(covariant ToolsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.simRequestId != oldWidget.simRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openTrace(domain: widget.simDomain);
      });
    }
  }

  void _openTrace({String? domain}) {
    _pushPage(
      StrategyPage(
        engine: _engine,
        controller: _controller,
        traceOnly: true,
        simDomain: domain,
      ),
    );
  }

  void _openDiagnostics(DiagnosticsTab tab, String title) {
    showSkyDrawer(
      context,
      title: title,
      child: DiagnosticsPanel(
        engine: _engine,
        controller: _controller,
        onlyTab: tab,
      ),
    );
  }

  void _pushPage(Widget page) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext routeContext) => Scaffold(body: page),
      ),
    );
  }

  /// One tools group: the same entries rendered by all three
  /// layouts, so no entry is duplicated or lost per layout.
  List<_ToolsGroup> _groups(int enabledRules) => <_ToolsGroup>[
        _ToolsGroup(
          group: ToolsCardGroups.diag,
          summary: context.pick(
            '9 项 · 链路追踪 · 泄漏检测 · 测速',
            '9 tools · Trace · Leak · Speed',
          ),
          icon: Icons.monitor_heart_outlined,
          color: AppColors.catCyan,
          count: 9,
          child: _rowsColumn(
            <Widget>[
              SkyRow(
                icon: Icons.route_outlined,
                color: AppColors.catCyan,
                title: '链路追踪',
                subtitle: '选条件看判定路径，并与真实请求对照；可只选应用测',
                onTap: () => _openTrace(),
              ),
              SkyRow(
                icon: Icons.water_drop_outlined,
                color: AppColors.catBlue,
                title: '泄漏检测',
                subtitle: '对比代理与直连出口，看真实 IP / IPv6 是否泄漏',
                onTap: () => _openDiagnostics(
                  DiagnosticsTab.leak,
                  '泄漏检测',
                ),
              ),
              SkyRow(
                icon: Icons.shield_outlined,
                color: AppColors.catTeal,
                title: '出口风险检测',
                subtitle: '看出口 IP 被标成机房/VPN/代理/Tor/滥用的情况，多源投票给参考分',
                onTap: () => showSkyDrawer(
                  context,
                  title: '出口风险检测',
                  subtitle: '手动点才查，经所选出口池；未检出不等于干净',
                  child: ExitRiskPanel(
                    engine: _engine,
                    controller: _controller,
                    embedded: true,
                  ),
                ),
              ),
              SkyRow(
                icon: Icons.lock_open_outlined,
                color: AppColors.catViolet,
                title: '解锁检测',
                subtitle: '测常用服务经当前出口是否可达（可达不等于解锁）',
                onTap: () => _openDiagnostics(
                  DiagnosticsTab.unlock,
                  '解锁检测',
                ),
              ),
              SkyRow(
                icon: Icons.monitor_heart_outlined,
                color: AppColors.catTeal,
                title: '网络诊断',
                subtitle: '一键全面诊断：连接、DNS、出口、延迟、规则与泄漏',
                onTap: () => _pushPage(
                  NetworkPage(
                    engine: _engine,
                    controller: _controller,
                    onOpenProxy: widget.onOpenProxy,
                  ),
                ),
              ),
              SkyRow(
                icon: Icons.speed_outlined,
                color: AppColors.catOrange,
                title: '测速',
                subtitle: context.pick(
                  '节点延迟选节点 · 带宽 Mbps 看实际快慢',
                  'Node latency · bandwidth Mbps',
                ),
                onTap: _showSpeedChooser,
              ),
              SkyRow(
                icon: Icons.router_outlined,
                color: AppColors.catCyan,
                title: 'STUN / NAT 检测',
                subtitle: '看出口 UDP 通不通、NAT 严不严格；游戏慢、语音断时测',
                onTap: () => showSkyDrawer(
                  context,
                  title: 'STUN / NAT 检测',
                  child: StunNatPanel(
                    engine: _engine,
                    controller: _controller,
                    embedded: true,
                  ),
                ),
              ),
              SkyRow(
                icon: Icons.account_tree_outlined,
                color: AppColors.catBlue,
                title: 'DNS 追踪',
                subtitle: '看域名怎么解析、最后走哪条路；网站打不开时查',
                onTap: () => showSkyDrawer(
                  context,
                  title: 'DNS 追踪',
                  child: DnsTracePanel(
                    engine: _engine,
                    controller: _controller,
                    onOpenMatchSimulator: (String domain) {
                      Navigator.of(context).pop();
                      _openTrace(domain: domain);
                    },
                  ),
                ),
              ),
              SkyRow(
                icon: Icons.network_ping_outlined,
                color: AppColors.catOrange,
                title: 'LocalPing 延迟检测',
                subtitle: '测到任意目标的延迟、抖动和丢包，含 UDP',
                onTap: () => _pushPage(
                  LocalPingPage(engine: _engine, controller: _controller),
                ),
              ),
            ],
          ),
        ),
        _ToolsGroup(
          group: ToolsCardGroups.system,
          summary: context.pick(
            '自动化规则 · 内核与内存状态',
            'Automation · core and memory status',
          ),
          icon: Icons.memory_outlined,
          color: AppColors.catViolet,
          count: 2,
          child: _rowsColumn(
            <Widget>[
              SkyRow(
                icon: Icons.auto_mode_outlined,
                color: AppColors.catViolet,
                title: '自动化',
                subtitle: _settings.automationRules.isEmpty
                    ? 'Wi-Fi / 时间 / 充电自动切换'
                    : '${_settings.automationRules.length} 条规则'
                        '（启用 $enabledRules）',
                onTap: () => _pushPage(
                  _AutomationPage(controller: _controller, engine: _engine),
                ),
              ),
              SkyRow(
                icon: Icons.memory_outlined,
                color: AppColors.catPink,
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
        ),
        _ToolsGroup(
          group: ToolsCardGroups.prefs,
          summary: context.pick(
            '检查更新 · 设置 · 语言 · 外观',
            'Updates · settings · language · appearance',
          ),
          icon: Icons.settings_outlined,
          color: AppColors.catOrange,
          count: SkyThemeId.parse(
                    _settings.themeId,
                    legacyMode: _settings.themeMode,
                  ) ==
                  SkyThemeId.custom
              ? 6
              : 5,
          child: _rowsColumn(
            <Widget>[
              _updateRow(),
              SkyRow(
                icon: Icons.settings_outlined,
                color: AppColors.catSlate,
                title: '设置',
                subtitle: '连接、TUN、DNS、防泄漏、TLS 与更新',
                onTap: () => showSettingsDrawer(
                  context,
                  engine: _engine,
                  controller: _controller,
                ),
              ),
              SkyDropdownRow(
                icon: Icons.translate_outlined,
                color: AppColors.catBlue,
                title: '语言',
                subtitle: 'English 为 Beta，未译文案回退中文 · 切换立即生效',
                options: const <(String, String)>[
                  ('system', '跟随系统'),
                  ('zh-Hans', '简体中文'),
                  ('en', 'English (Beta)'),
                ],
                value: SkyLanguage.normalize(_settings.language),
                onChanged: (String v) => _controller.setLanguage(v),
              ),
              SkyDropdownRow(
                icon: Icons.palette_outlined,
                color: AppColors.catOrange,
                title: '外观',
                subtitle: '切换立即生效',
                options: <(String, String)>[
                  for (final SkyThemeId id in SkyThemeId.values)
                    (id.name, id.label),
                ],
                value: SkyThemeId.parse(
                  _settings.themeId,
                  legacyMode: _settings.themeMode,
                ).name,
                onChanged: (String v) => _controller.setTheme(v),
              ),
              if (SkyThemeId.parse(
                    _settings.themeId,
                    legacyMode: _settings.themeMode,
                  ) ==
                  SkyThemeId.custom)
                SkyRow(
                  icon: Icons.color_lens_outlined,
                  color: Color(_settings.customThemeSeed),
                  title: '自定义主色',
                  subtitle: '选一个颜色，整套配色自动生成',
                  onTap: () => _showCustomSeedSheet(context),
                ),
              SkyRow(
                icon: Icons.cloud_outlined,
                color: AppColors.catBlue,
                title: '账号与云备份',
                subtitle: _settings.webdavUrl.isEmpty
                    ? '本地优先 · 本地备份文件 / WebDAV 可选'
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
        ),
      ];

  /// Rows inside a group shell: same SkyRow set everywhere,
  /// divider-separated, no second card nested inside SkyCard.
  Widget _rowsColumn(List<Widget> children) {
    return Column(
      children: <Widget>[
        for (int i = 0; i < children.length; i++) ...<Widget>[
          if (i > 0)
            Divider(
              height: 1,
              indent: 44,
              color: context.palette.border,
            ),
          children[i],
        ],
      ],
    );
  }

  void _toggleGroup(String key) {
    _controller.updateSettings((AppSettings settings) {
      if (settings.toolsExpandedGroups.contains(key)) {
        settings.toolsExpandedGroups.remove(key);
      } else {
        settings.toolsExpandedGroups.add(key);
      }
    });
  }

  /// Group shell: standard template inside the shared
  /// SkyCard appearance. Style resolves slot
  /// (`tools.<key>`, this group alone) > 工具 scope (every
  /// group card) > global, so a future registered group
  /// joins the 工具 category automatically and new entry
  /// rows inside a group inherit its shell. Page palette
  /// 外观 edits the 工具 scope (per-group 单独设置 lives in
  /// that editor); text colours follow the template. Left
  /// title + summary (<=4 fields), rail expand only — no
  /// per-group palette. Grouped layout folds per group
  /// (persisted); tabs/grid show the current group expanded
  /// in the same shell (expanded null: no fold control,
  /// content full width below).
  Widget _groupShell(_ToolsGroup group, {required bool collapsible}) {
    final bool expanded =
        !collapsible || _settings.toolsExpandedGroups.contains(group.key);
    final ResolvedCardStyle? style = context.hasCardStyleProvider
        ? context.resolvedCardStyle(
            scope: CardStyleScope.tools, slotId: group.group.slotId)
        : null;
    final Widget template = SkyCardTemplate(
      hideSummaryWhenExpanded: true,
      title: context.tr(group.title),
      foldKey: ValueKey<String>('tools-group-${group.key}'),
      summary: <Widget>[Text(group.summary)],
      expanded: collapsible ? expanded : null,
      onExpansionChanged: collapsible ? (_) => _toggleGroup(group.key) : null,
      gap: style?.railGap ?? CardCustomStyle.defaultRailGap,
      child: group.child,
    );
    if (style == null) {
      return Container(
        key: ValueKey<String>('tools-group-shell-${group.key}'),
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.cardPadding),
        decoration: BoxDecoration(
          color: context.palette.surface,
          borderRadius: BorderRadius.circular(AppRadius.card),
          border: Border.all(color: context.palette.border),
        ),
        child: template,
      );
    }
    return SkyCard(
      key: ValueKey<String>('tools-group-shell-${group.key}'),
      style: style,
      ignoreFixedHeight: true,
      // Template owns folding/summary; a non-null
      // collapsedSummary keeps SkyCard off its
      // AnimatedSize path (live summary content
      // mutating during AnimatedSize layout throws).
      collapsedSummary: const SizedBox.shrink(),
      contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs, vertical: AppSpacing.xs),
      child: template,
    );
  }

  /// 检查更新置顶应用与数据：当前版本常显，点行真检查；
  /// 有新版红点 + 去更新（进设置更新区下载安装，自动
  /// 检查开关仍只在设置里）。
  Widget _updateRow() {
    final UpdateInfo? update = _availableUpdate;
    final String last = _settings.lastUpdateCheckResult;
    return SkyRow(
      key: const ValueKey<String>('tools-check-update'),
      icon: Icons.system_update_alt,
      color: AppColors.catBlue,
      title: '检查更新',
      subtitle: update != null
          ? '当前 ${AppConfig.versionLabel} · 发现新版本 ${update.tag}'
          : '当前 ${AppConfig.versionLabel}'
              '${last.isEmpty ? ' · 尚未检查' : ' · $last'}',
      trailing: _checkingUpdate
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : update != null
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      key: const ValueKey<String>('tools-update-dot'),
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: context.palette.danger,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton(
                      key: const ValueKey<String>('tools-go-update'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md),
                      ),
                      onPressed: () => showSettingsDrawer(
                        context,
                        engine: _engine,
                        controller: _controller,
                      ),
                      child: Text(context.pick('去更新', 'Update')),
                    ),
                  ],
                )
              : null,
      onTap: _checkingUpdate ? null : _checkUpdate,
    );
  }

  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    final UpdateCheckResult result = await UpdateService().checkLatest();
    if (!mounted) return;
    _availableUpdate =
        (result.info != null && result.info!.isNewer) ? result.info : null;
    _controller.updateSettings((AppSettings settings) {
      settings.lastUpdateCheckAt = DateTime.now().toIso8601String();
      settings.lastUpdateCheckResult = result.summary;
    });
    setState(() => _checkingUpdate = false);
    showSkySnackBar(context, result.summary);
  }

  /// Page-header palette, three sections like 策略页：
  /// 布局 (A 分组列表 / B 页签 / C 宫格， persisted, scroll
  /// offset restored) / 折叠 (per-group toggles on the same
  /// persisted set) / 外观 (shared editor, 工具 scope the
  /// group shells follow, per-group slots inside it).
  Widget _toolsPaletteMenu() {
    return PopupMenuButton<String>(
      key: const ValueKey<String>('tools-palette-menu'),
      tooltip: context.pick('工具页样式', 'Tools style'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onSelected: (String picked) {
        if (picked.startsWith('layout:')) {
          _setLayout(ToolsLayout.fromName(picked.substring(7)));
        } else if (picked.startsWith('fold:')) {
          _toggleGroup(picked.substring(5));
        } else if (picked == 'appearance') {
          showCardStyleEditorSheet(
            context,
            scope: CardStyleScope.tools,
            slotLabel: context.pick('工具页', 'Tools'),
          );
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          enabled: false,
          child: Text(
            context.pick('布局', 'Layout'),
            style: AppText.of(context).caption().copyWith(
                  fontWeight: FontWeight.w700,
                  color: context.palette.textSecondary,
                ),
          ),
        ),
        for (final ToolsLayout layout in ToolsLayout.values)
          CheckedPopupMenuItem<String>(
            key: ValueKey<String>('tools-layout-${layout.name}'),
            value: 'layout:${layout.name}',
            checked: layout == _controller.toolsLayout,
            child: Text(context.pick(layout.label, layout.labelEn)),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          enabled: false,
          child: Text(
            context.pick('折叠', 'Folding'),
            style: AppText.of(context).caption().copyWith(
                  fontWeight: FontWeight.w700,
                  color: context.palette.textSecondary,
                ),
          ),
        ),
        for (final ToolsCardGroup group in ToolsCardGroups.all)
          CheckedPopupMenuItem<String>(
            key: ValueKey<String>('tools-fold-${group.key}'),
            value: 'fold:${group.key}',
            checked: !_settings.toolsExpandedGroups.contains(group.key),
            child: Text(context.tr(group.foldLabel)),
          ),
        if (context.hasCardStyleProvider) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            enabled: false,
            child: Text(
              context.pick('外观', 'Appearance'),
              style: AppText.of(context).caption().copyWith(
                    fontWeight: FontWeight.w700,
                    color: context.palette.textSecondary,
                  ),
            ),
          ),
          PopupMenuItem<String>(
            key: const ValueKey<String>('tools-appearance'),
            value: 'appearance',
            child: Row(
              children: <Widget>[
                Icon(Icons.palette_outlined,
                    size: 18, color: context.palette.textSecondary),
                const SizedBox(width: AppSpacing.sm),
                Text(context.pick('主题', 'Theme')),
              ],
            ),
          ),
        ],
      ],
      child: SizedBox(
        width: 44,
        height: 44,
        child: Icon(Icons.palette_outlined,
            size: 22, color: context.palette.textMuted),
      ),
    );
  }

  void _setLayout(ToolsLayout layout) {
    final double offset =
        _scrollController.hasClients ? _scrollController.offset : 0;
    _controller.setToolsLayout(layout);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(
        offset.clamp(0, _scrollController.position.maxScrollExtent),
      );
    });
  }

  void _selectGroup(String key) {
    if (_selectedGroup == key) return;
    setState(() => _selectedGroup = key);
  }

  _ToolsGroup _currentGroup(List<_ToolsGroup> groups) => groups.firstWhere(
        (_ToolsGroup g) => g.key == _selectedGroup,
        orElse: () => groups.first,
      );

  /// B 页签： equal-width tabs （诊断 / 系统 / 偏好）, only the
  /// selected group's entries below.
  Widget _toolsTabs(List<_ToolsGroup> groups) {
    final _ToolsGroup current = _currentGroup(groups);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (final _ToolsGroup group in groups)
                Expanded(
                  child: Material(
                    color: group.key == current.key
                        ? context.palette.primarySolid.withValues(alpha: 0.12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    child: InkWell(
                      key: ValueKey<String>('tools-tab-${group.key}'),
                      onTap: () => _selectGroup(group.key),
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 56),
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs, vertical: AppSpacing.sm),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Text(
                              context.tr(group.shortTitle),
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.center,
                              style: AppText.of(context).bodySmall().copyWith(
                                    fontWeight: group.key == current.key
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: group.key == current.key
                                        ? context.palette.primarySolid
                                        : null,
                                  ),
                            ),
                            const SizedBox(height: AppSpacing.xxs),
                            Text(
                              context.pick('${group.count} 个入口',
                                  '${group.count} entries'),
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.center,
                              style: AppText.of(context).caption(),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        _groupShell(current, collapsible: false),
      ],
    );
  }

  /// C 宫格： three group entry tiles on top (every tile
  /// tappable), the current group's entries below.
  Widget _toolsGrid(List<_ToolsGroup> groups) {
    final _ToolsGroup current = _currentGroup(groups);
    Widget tile(_ToolsGroup group) {
      final bool selected = group.key == current.key;
      return Material(
        color: context.palette.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          key: ValueKey<String>('tools-grid-${group.key}'),
          onTap: () => _selectGroup(group.key),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Container(
            constraints: const BoxConstraints(minHeight: 96),
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: selected
                    ? context.palette.primarySolid
                    : context.palette.border,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: AppSpacing.iconTile,
                  height: AppSpacing.iconTile,
                  decoration: BoxDecoration(
                    color: group.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppRadius.iconTile),
                  ),
                  child: Icon(group.icon, size: 18, color: group.color),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  context.tr(group.title),
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.pick('${group.count} 个入口', '${group.count} entries'),
                  style: AppText.of(context).bodySmall(),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool oneColumn = constraints.maxWidth < 300 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.6;
            if (oneColumn) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < groups.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(height: AppSpacing.md),
                    tile(groups[i]),
                  ],
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (int i = 0; i < groups.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: AppSpacing.md),
                  Expanded(child: tile(groups[i])),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.md),
        _groupShell(current, collapsible: false),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final int enabledRules =
        _settings.automationRules.where((AutomationRule r) => r.enabled).length;
    final List<_ToolsGroup> groups = _groups(enabledRules);
    return ListView(
      controller: _scrollController,
      // See dashboard: safe-area inset stacks under the floating
      // nav, so add it on top of pageBottom.
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        PageHeader(
          number: '05',
          title: '工具',
          subtitle: '检测、诊断、系统与偏好',
          trailing: _toolsPaletteMenu(),
        ),
        const SizedBox(height: AppSpacing.md),
        switch (_controller.toolsLayout) {
          // A 分组列表 (default): the three collapsible group
          // cards, exactly as before.
          ToolsLayout.grouped => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final _ToolsGroup group in groups)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.md),
                    child: _groupShell(group, collapsible: true),
                  ),
              ],
            ),
          ToolsLayout.tabs => _toolsTabs(groups),
          ToolsLayout.grid => _toolsGrid(groups),
        },
      ],
    );
  }

  /// Merged speed entry: node latency and bandwidth share one
  /// row; the drawer offers both real tools.
  void _showSpeedChooser() {
    showSkyDrawer(
      context,
      title: '测速',
      subtitle: context.pick(
        '节点延迟看选哪个节点，带宽看实际快慢',
        'Node latency for picking, bandwidth for real speed',
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SkyRow(
            icon: Icons.speed_outlined,
            color: AppColors.catOrange,
            title: '立即测速全部节点',
            subtitle: _engine.nodes.isEmpty
                ? '暂无节点，导入订阅后可测速'
                : _engine.connected
                    ? '经代理 urltest 延迟 · 共 ${_engine.nodes.length} 个节点'
                    : '直连 TCP 建连耗时 · 共 ${_engine.nodes.length} 个节点',
            onTap: () {
              Navigator.of(context).pop();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                showSkyDrawer(
                  context,
                  title: '立即测速全部节点',
                  subtitle: _engine.connected
                      ? '已连接：内核经每个节点请求测速地址的真实延迟（urltest）'
                      : '未连接：直连每个节点地址的 TCP 建连耗时，'
                          '不代表经代理的实际延迟',
                  child: _SpeedTestDrawer(
                    engine: _engine,
                    controller: _controller,
                    onOpenProxy: widget.onOpenProxy,
                  ),
                );
              });
            },
          ),
          SkyRow(
            icon: Icons.speed,
            color: AppColors.catViolet,
            title: '带宽测速',
            subtitle: '真测下载 / 上传 Mbps；换节点前后对比快慢',
            onTap: () {
              Navigator.of(context).pop();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                Navigator.of(context).push(
                  SpeedtestPage.route(engine: _engine, controller: _controller),
                );
              });
            },
          ),
        ],
      ),
    );
  }

  /// Custom seed colour picker: preset swatches + hue slider.
  /// Every change persists and re-themes the app immediately.
  void _showCustomSeedSheet(BuildContext context) {
    const List<Color> swatches = <Color>[
      AppColors.catIndigo,
      AppColors.catBlue,
      AppColors.catCyan,
      AppColors.catTeal,
      AppColors.catGreenStrong,
      AppColors.catAmber,
      AppColors.catOrange,
      AppColors.catRed,
      AppColors.catPink,
      AppColors.catViolet,
      AppColors.catSlate,
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final Color seed = Color(_settings.customThemeSeed);
            final HSLColor hsl = HSLColor.fromColor(seed);
            void apply(Color color) {
              _controller.setTheme(
                SkyThemeId.custom.name,
                customSeed: color.toARGB32(),
              );
              setSheetState(() {});
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.page,
                  AppSpacing.lg,
                  AppSpacing.page,
                  AppSpacing.xl,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '自定义主色',
                      style: AppText.of(context).sectionTitle(),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '整套配色由主色自动生成，对比度自动校正',
                      style: AppText.of(context).bodySmall(),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Wrap(
                      spacing: AppSpacing.md,
                      runSpacing: AppSpacing.md,
                      children: <Widget>[
                        for (final Color color in swatches)
                          GestureDetector(
                            onTap: () => apply(color),
                            child: Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: seed == color
                                      ? context.palette.textPrimary
                                      : AppColors.transparent,
                                  width: 3,
                                ),
                              ),
                              child: seed == color
                                  ? const Icon(
                                      Icons.check,
                                      color: AppColors.white,
                                      size: 20,
                                    )
                                  : null,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      '色相',
                      style: AppText.of(context).bodySmall(),
                    ),
                    Slider(
                      value: hsl.hue,
                      min: 0,
                      max: 360,
                      activeColor: seed,
                      onChanged: (double hue) => apply(
                        HSLColor.fromAHSL(1, hue, 0.65, 0.5).toColor(),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// One tools group: registry identity ([ToolsCardGroups])
/// + header copy + its entry card, shared by the
/// A 分组列表 / B 页签 / C 宫格 layouts.
class _ToolsGroup {
  const _ToolsGroup({
    required this.group,
    required this.summary,
    required this.icon,
    required this.color,
    required this.count,
    required this.child,
  });

  final ToolsCardGroup group;
  String get key => group.key;
  String get title => group.title;
  String get shortTitle => group.shortTitle;
  final String summary;
  final IconData icon;
  final Color color;

  /// Entry count shown on tabs / tiles (real rows in [child]).
  final int count;
  final Widget child;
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
    _engine.addListener(_onEngineChanged);
    _refreshDevice();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Only automation outcomes / connection state matter here,
  /// not traffic-cadence engine events.
  int? _engineSignature;

  void _onEngineChanged() {
    final int signature = Object.hash(
      _engine.connected,
      _engine.automation?.lastActionSummary,
      identityHashCode(_engine.automation?.lastDeviceState),
    );
    if (signature == _engineSignature) return;
    _engineSignature = signature;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _engine.removeListener(_onEngineChanged);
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

  /// Delete asks first, then offers undo: the rule is removed
  /// and persisted immediately, and 撤销 restores it at its
  /// original position (also persisted).
  Future<void> _confirmDeleteRule(AutomationRule rule) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('删除自动化规则？', 'Delete automation rule?')),
        content: Text(context.pick(
          '规则「${rule.name}」将被删除，引擎不再按它自动切换。删除后可在提示条里撤销。',
          'Rule "${rule.name}" will be deleted. You can undo from the '
              'snackbar.',
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.tr('删除')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final int index = _rules.indexWhere((AutomationRule r) => r.id == rule.id);
    if (index < 0) return;
    _rules.removeAt(index);
    persistAppSettings(_controller);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
            context.pick('规则「${rule.name}」已删除', 'Rule "${rule.name}" deleted')),
        duration: const Duration(seconds: 6),
        persist: false, // action snackbars persist by default
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: context.pick('撤销', 'Undo'),
          onPressed: () {
            if (_rules.any((AutomationRule r) => r.id == rule.id)) return;
            _rules.insert(index.clamp(0, _rules.length), rule);
            persistAppSettings(_controller);
          },
        ),
      ),
    );
  }

  bool _historyExpanded = false;

  @override
  Widget build(BuildContext context) {
    return ListView(
      // See dashboard: safe-area inset stacks under the floating
      // nav, so add it on top of pageBottom.
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, size: 20),
            label: Text(context.tr('返回')),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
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
            label: Text(context.tr('新建')),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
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
            vertical: AppSpacing.s14,
          ),
          decoration: BoxDecoration(
            color: AppColors.catOrange.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            border: Border.all(
              color: AppColors.catOrange.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(
                Icons.info_outline,
                size: 18,
                color: AppColors.catOrange,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'App 运行期间每 30 秒检查一次并真实执行（连接状态变化时也会检查）；'
                  'App 被系统杀掉期间不会触发，重新打开后会立即补检。'
                  '多条规则同时命中且动作冲突时，断开优先（切换方案会被压住）；'
                  '切换方案可与自动连接组合（先切换再连接），切换前会保留快照可回滚。'
                  '手动切换连接后，引擎不会反复干预，直到条件发生变化。',
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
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
              color: AppColors.catTeal,
              title: _deviceSummary,
              subtitle: _engine.automation?.lastActionSummary == null
                  ? '引擎尚未触发过动作'
                  : '上次动作：${_engine.automation!.lastActionSummary}',
              trailing: IconButton(
                tooltip: '刷新并立即检查',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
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
                  vertical: AppSpacing.lg,
                ),
                child: Column(
                  children: <Widget>[
                    Icon(
                      Icons.auto_mode_outlined,
                      size: 30,
                      color: context.palette.textMuted,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      '还没有自动化规则',
                      style: AppText.of(context).sectionTitle().copyWith(
                          fontSize: AppType.subtitle,
                          fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      '新建一条按 Wi-Fi 名称、时间段或充电状态触发的规则',
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: AppType.bodyCompact),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    SkyPrimaryButton(
                      label: '新建规则',
                      icon: Icons.add,
                      height: 44,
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
                  'time' => AppColors.catOrange,
                  'charging' => AppColors.catGreenStrong,
                  _ => AppColors.catBlue,
                },
                title: rule.name,
                subtitle: _ruleSubtitle(rule),
                onTap: () => _editRule(rule),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    IconButton(
                      tooltip: context.tr('删除'),
                      constraints:
                          const BoxConstraints(minWidth: 44, minHeight: 44),
                      onPressed: () => _confirmDeleteRule(rule),
                      icon: const Icon(Icons.delete_outline, size: 19),
                    ),
                    skyIosSwitch(
                      context,
                      compact: true,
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
          color: AppColors.catSlate,
          title: '暂无执行记录',
          subtitle: '规则触发连接、断开或切换方案后会记录在这里（最近 30 条）',
        ),
      ];
    }
    String two(int v) => v.toString().padLeft(2, '0');
    const int collapsedCount = 10;
    final bool collapsible = history.length > collapsedCount;
    final List<AutomationHistoryEntry> shown = _historyExpanded || !collapsible
        ? history
        : history.take(collapsedCount).toList();
    return <Widget>[
      ...shown.map((AutomationHistoryEntry entry) {
        final DateTime at = entry.at;
        return SkyRow(
          icon:
              entry.success ? Icons.check_circle_outline : Icons.error_outline,
          color: entry.success ? AppColors.catGreenStrong : AppColors.catPink,
          title: entry.summary,
          subtitle:
              '${at.month}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}'
              '${entry.ruleNames.isEmpty ? '' : ' · 规则「${entry.ruleNames.join('、')}」'}',
        );
      }),
      if (collapsible)
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () =>
                setState(() => _historyExpanded = !_historyExpanded),
            icon: Icon(
              _historyExpanded ? Icons.expand_less : Icons.expand_more,
              size: 18,
            ),
            label: Text(_historyExpanded
                ? context.tr('收起')
                : context.pick('展开全部（共 ${history.length} 条）',
                    'Show all (${history.length})')),
          ),
        ),
    ];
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

  /// Switch targets: selectable presets (five built-ins plus
  /// 全功能模板） plus subscription templates, as (id, display
  /// name) pairs.
  List<(String, String)> get _targetOptions => <(String, String)>[
        for (final RoutingProfile preset in widget.engine.selectablePresets)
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
        duration: AppMotion.toast,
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
                color: AppColors.catTeal,
                title: '填入当前 Wi-Fi',
                subtitle: '读取 SSID 需要定位权限（仅用于匹配，不采集位置）',
                onTap: _fillCurrentSsid,
              ),
            ] else if (_kind == 'charging')
              SkyDropdownRow(
                icon: Icons.battery_charging_full_outlined,
                color: AppColors.catGreenStrong,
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
                color: AppColors.catOrange,
                title: '开始时间',
                trailing: Text(
                  _formatTime(_start),
                  style: AppText.of(context).mono(size: 14),
                ),
                onTap: () => _pickTime(true),
              ),
              SkyRow(
                icon: Icons.schedule_outlined,
                color: AppColors.catSlate,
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
              color: AppColors.catViolet,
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
            if (_action == 'switchProfile') ...<Widget>[
              SkyDropdownRow(
                icon: Icons.swap_horiz_outlined,
                color: AppColors.catBlue,
                title: '目标模板',
                options: _targetOptions.isEmpty
                    ? const <(String, String)>[('', '暂无可用模板')]
                    : _targetOptions,
                value: _targetOption(_targetProfileId)?.$1 ??
                    (_targetOptions.isEmpty ? '' : _targetOptions.first.$1),
                onChanged: (String v) => setState(() => _targetProfileId = v),
              ),
              // Unattended switch: no preview to ask in, so the
              // residue default is stated here instead of
              // offered as a fake choice. Same default as the
              // manual preview (keep edited rules as the
              // user's own); the manual switch is where the
              // other option lives.
              Padding(
                padding: const EdgeInsets.only(
                  left: AppSpacing.s14,
                  right: AppSpacing.s14,
                  bottom: AppSpacing.md,
                ),
                child: Text(
                  '自动切换时，旧模板里没改过的规则会取消（专属出口池一起收起，'
                  '不留在新场景）；你改过的规则默认保留，变成你的规则继续生效。'
                  '想连改过的也一起取消，去「策略」页手动切换时选。',
                  style: AppText.of(context).caption(),
                ),
              ),
            ],
            SkySwitchRow(
              icon: Icons.toggle_on_outlined,
              color: AppColors.catGreenStrong,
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
            style: AppText.of(context).bodySmall(context.palette.danger),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        SkyPrimaryButton(label: '保存规则', height: 44, onPressed: _save),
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
  const _SpeedTestDrawer({
    required this.engine,
    required this.controller,
    this.onOpenProxy,
  });

  final EngineController engine;
  final AppController controller;
  final VoidCallback? onOpenProxy;

  @override
  State<_SpeedTestDrawer> createState() => _SpeedTestDrawerState();
}

class _SpeedTestDrawerState extends State<_SpeedTestDrawer> {
  /// Results of the current/last run in this drawer; nodes without
  /// an entry fall back to the shared latency store.
  final Map<String, ProbeResult> _results = <String, ProbeResult>{};
  bool _running = false;
  bool _cancelled = false;
  bool _hasRun = false;
  int _done = 0;
  int _total = 0;

  /// Usable nodes de-duplicated by id (the same node listed by
  /// two sources is one measurement; counting it twice made
  /// coverage read as permanently incomplete).
  List<ProxyNode> get _nodes {
    final Set<String> seen = <String>{};
    return <ProxyNode>[
      for (final ProxyNode n in widget.engine.nodes)
        if (n.isUsableExit && seen.add(n.id)) n,
    ];
  }

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  Future<void> _run() async {
    final List<ProxyNode> nodes = _nodes;
    if (nodes.isEmpty || _running) return;
    setState(() {
      _running = true;
      _hasRun = true;
      _cancelled = false;
      _done = 0;
      _total = nodes.length;
      _results.clear();
    });
    if (widget.engine.connected) {
      // Through-proxy urltest: the kernel sweeps every pool group
      // and the engine persists the delays as urltest latencies.
      // Nodes outside every auto (urltest) pool — incl. manual /
      // chain selector pools — are absent from the result: they
      // keep their stored value instead of a fake 超时.
      final Map<String, int?> delays = await widget.engine.urlTestAll();
      if (!mounted) return;
      setState(() {
        if (!_cancelled) {
          for (final MapEntry<String, int?> e in delays.entries) {
            _results[e.key] = e.value == null
                ? const ProbeResult(error: '经代理测速超时')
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
      // Probe concurrency 4 everywhere (was 8 here): a fresh
      // import's first sweep must not flood the network /
      // kernel with parallel dials.
      concurrency: 4,
      timeout: const Duration(seconds: 5),
      isCancelled: () => _cancelled,
      onResult: (ProxyNode node, ProbeResult result) {
        if (!mounted) return;
        setState(() {
          _results[node.id] = result;
          _done = _results.length;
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
    final List<ProxyNode> nodes = _nodes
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
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Column(
              children: <Widget>[
                Icon(
                  Icons.speed_outlined,
                  size: 30,
                  color: context.palette.textMuted,
                ),
                const SizedBox(height: AppSpacing.sm),
                Text('暂无可测速的节点',
                    style: AppText.of(context).sectionTitle().copyWith(
                        fontSize: AppType.subtitle,
                        fontWeight: FontWeight.w700)),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  '先在代理页导入订阅或添加节点',
                  style: AppText.of(context)
                      .bodySmall()
                      .copyWith(fontSize: AppType.bodyCompact),
                ),
                const SizedBox(height: AppSpacing.md),
                SkyPrimaryButton(
                  label: context.pick('去代理页添加', 'Add on Proxy tab'),
                  icon: Icons.add,
                  height: 44,
                  onPressed: () {
                    Navigator.of(context).maybePop();
                    widget.onOpenProxy?.call();
                  },
                ),
              ],
            ),
          ),
        ],
      );
    }
    // Before the first run the summary describes the shared
    // store; once a run starts it describes THIS run only.
    // Merging the store into a finished run counted stale values
    // for nodes the sweep never covered (manual/chain-pool-only
    // nodes while connected) as if they had just been measured.
    // UDP-unsupported counted separately, never as 未连通.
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
      if (_hasRun) {
        untested++;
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
      if (untested > 0)
        _hasRun ? '未覆盖 $untested' : '${LatencyLabels.untested} $untested',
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
                    : !_hasRun
                        ? '共 ${nodes.length} 个节点 · $summary'
                        : '本轮覆盖 $_done/$_total · $summary',
                style: AppText.of(context).bodySmall(),
              ),
            ),
            if (_running)
              OutlinedButton(
                onPressed: () => setState(() => _cancelled = true),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  foregroundColor: context.palette.textSecondary,
                  side: BorderSide(color: context.palette.borderStrong),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
                child: Text(context.tr('停止')),
              )
            else
              SkyPrimaryButton(
                label: context.tr(_hasRun ? '重新测速' : '开始测速'),
                icon: Icons.play_arrow,
                height: 44,
                onPressed: _run,
              ),
          ],
        ),
        if (_running) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          SkyProgressBar(
            fraction: _total == 0 ? 0 : _done / _total,
            color: AppColors.catOrange,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Container(
          decoration: BoxDecoration(
            color: context.palette.surface,
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(color: context.palette.border),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.cardPadding,
            vertical: AppSpacing.xs,
          ),
          // Few nodes: natural-height column. A fixed 72px/row
          // ListView clipped rows whose subtitle wraps (history
          // summary), hiding later nodes entirely. Many nodes:
          // capped scrollable list as before.
          child: nodes.length <= 6
              ? Column(
                  children: <Widget>[
                    for (int i = 0; i < nodes.length; i++)
                      _nodeListItem(context, nodes, i),
                  ],
                )
              : SizedBox(
                  height: 432,
                  child: ListView.builder(
                    itemCount: nodes.length,
                    itemBuilder: (BuildContext context, int index) =>
                        _nodeListItem(context, nodes, index),
                  ),
                ),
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
          style: AppText.of(context)
              .bodySmall()
              .copyWith(fontSize: AppType.bodyCompact),
        ),
      ],
    );
  }

  Widget _nodeListItem(
          BuildContext context, List<ProxyNode> nodes, int index) =>
      RepaintBoundary(
        child: Column(
          children: <Widget>[
            if (index > 0)
              Divider(
                height: 1,
                indent: 44,
                color: context.palette.border,
              ),
            _nodeRow(context, nodes[index]),
          ],
        ),
      );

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
          result.unsupported ? null : context.palette.danger,
        ),
      );
    } else if (stored != null && stored.ok) {
      trailing = _msText(context, stored.latencyMs!);
    } else if (stored != null) {
      trailing = Text(
        stored.failureLabel!,
        style: AppText.of(context).bodySmall(context.palette.danger),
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
      color: AppColors.catTeal,
      title: node.name,
      subtitle: parts.join(' · '),
      trailing: trailing,
    );
  }

  Widget _msText(BuildContext context, int ms) => Text(
        '$ms ms',
        style: AppText.of(context).mono(
          size: 13,
          color: context.palette.latencyColor(ms),
          weight: FontWeight.w700,
        ),
      );
}

// ---------------------------------------------------------------------------
// 账号与云抽屉：没有账号系统，「本地优先」靠本地备份文件真导出/导入
// （SAF 选位置写文件 / 选文件读回，见 lib/data/local_backup.dart），
// WebDAV 备份/恢复真实执行（PUT/GET 配置 JSON，Basic Auth），两者
// 共用同一备份信封、文件可互通。密码明文存于应用私有目录（无加密
// 存储组件），界面明确提示。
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

  /// Backup passphrase （口令加密）: session-only, never persisted.
  /// Non-empty = exports / WebDAV backups are encrypted with it;
  /// restoring an encrypted backup prompts for it separately.
  final TextEditingController _passphraseController = TextEditingController();

  bool _showPassword = false;
  bool _busy = false;
  String? _status;
  bool _statusIsError = false;

  /// Typed-but-unsaved target fields. Shown as a 未保存 hint;
  /// leaving a field auto-saves so closing the drawer never
  /// silently drops a typed server/username/password.
  bool get _dirty =>
      _urlController.text.trim() != _settings.webdavUrl ||
      _userController.text.trim() != _settings.webdavUsername ||
      _passwordController.text != _settings.webdavPassword;

  void _autoSaveTarget() {
    if (!_dirty) return;
    _saveTarget();
    if (mounted) {
      setState(() {
        _status = context.pick('WebDAV 目标已自动保存', 'WebDAV target saved');
        _statusIsError = false;
      });
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _passphraseController.dispose();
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
          _status = switch (e) {
            WebDavException() => e.message,
            PlatformException() => '操作失败：${e.message ?? e.code}',
            _ => '操作失败：$e',
          };
          _statusIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 覆盖恢复的统一确认（云端 / 本地文件共用）：说清备份里有什么、
  /// 与本机现状的完整数量差异（订阅/节点/策略/出口池/模板/场景/
  /// 自动化）、会覆盖什么、WebDAV 目标保留本机。
  Future<bool> _confirmOverwrite(
    StoredState restored, {
    required String title,
    required String sourceDesc,
  }) async {
    final String diff =
        backupRestoreDiffSummary(widget.controller.state, restored);
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Text(
            '$sourceDesc包含 ${backupSummary(restored)}。\n\n'
            '与本机现状的差异：\n$diff\n\n'
            '恢复会覆盖本机现有的订阅、节点、策略与设置'
            '（WebDAV 密码、Clash API 密钥与局域网密码始终保留本机的、'
            '不会从备份采用；WebDAV 地址/账号与局域网账号本机已设时保留本机，'
            '本机未设时才采用备份里的）。'
            '恢复前会自动快照本机现状，恢复后可在本页回滚。',
          ),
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
    return confirmed == true;
  }

  /// Encrypts [json] when a backup passphrase is typed
  /// (background isolate: PBKDF2 must not freeze the UI).
  Future<String> _maybeEncryptBackup(String json) async {
    final String passphrase = _passphraseController.text;
    return passphrase.isEmpty ? json : encryptBackupJsonAsync(json, passphrase);
  }

  bool get _encrypting => _passphraseController.text.isNotEmpty;

  /// Parses a backup, prompting for the passphrase first when
  /// the file is encrypted. Throws [WebDavException] on cancel /
  /// wrong passphrase / damage, like the plain parser.
  Future<StoredState> _parseBackupMaybeEncrypted(String text) async {
    if (!isEncryptedBackup(text)) return parseBackupJson(text);
    final TextEditingController controller = TextEditingController();
    final String? passphrase = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('输入备份口令'),
        content: TextField(
          key: const ValueKey<String>('backup-passphrase-input'),
          controller: controller,
          obscureText: true,
          autocorrect: false,
          decoration: skyInputDecoration(
            context,
            label: '备份口令',
            hint: '导出时设置的口令',
            icon: Icons.lock_outline,
          ),
          onSubmitted: (String v) => Navigator.of(dialogContext).pop(v),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('解密恢复'),
          ),
        ],
      ),
    );
    if (passphrase == null) {
      throw WebDavException('已取消恢复');
    }
    return parseBackupJson(await decryptBackupJsonAsync(text, passphrase));
  }

  /// 本地备份导出：同一备份信封经 SAF 写到用户选的位置。文件含
  /// 订阅链接与节点凭据（WebDAV 密码等本地密钥已剔除），导出前
  /// 先明示。无 SAF 通道的平台兜底写应用文档目录并复制路径。
  Future<void> _exportLocalBackup() async {
    if (_busy) return;
    final String summary = backupSummary(widget.controller.state);
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('导出本地备份？'),
        content: Text(
          '备份包含 $summary，以及策略、自动化规则与设置。\n\n'
          '文件里有订阅链接与节点凭据（WebDAV 密码、Clash API 密钥、'
          '局域网密码不会写进去），'
          '请存到可信位置，不要随手转发。'
          '${_encrypting ? '\n\n已填写备份口令：文件将口令加密，忘记口令无法恢复。' : ''}',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('选择保存位置'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _run(() async {
      final String json =
          await _maybeEncryptBackup(buildBackupJson(widget.controller.state));
      final String name = localBackupFileName(DateTime.now());
      try {
        final String? saved =
            await KernelChannel.saveTextFile(name: name, content: json);
        if (saved == null) return '已取消导出';
        return '本地备份已导出：$saved（$summary）';
      } on MissingPluginException {
        final Directory dir = await getApplicationDocumentsDirectory();
        final File file = File('${dir.path}/$name');
        await file.writeAsString(json, flush: true);
        await Clipboard.setData(ClipboardData(text: file.path));
        return '本地备份已导出到应用目录，文件路径已复制：${file.path}';
      }
    });
  }

  /// 本地备份导入：SAF 选文件 → 解析同一备份信封（WebDAV 备份
  /// 文件也可导）→ 确认覆盖 → replaceState。不写云同步状态，
  /// 免得把本地导入冒充成云端同步。
  Future<void> _importLocalBackup() async {
    if (_busy) return;
    final ({String name, String content})? picked;
    final StoredState restored;
    setState(() {
      _busy = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      picked = await KernelChannel.pickTextFile();
      if (picked == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (picked.content.length > localBackupMaxBytes) {
        throw WebDavException('备份文件过大（超过 64 MB），无法恢复');
      }
      restored = await _parseBackupMaybeEncrypted(picked.content);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = switch (e) {
            WebDavException() => e.message,
            PlatformException() => '读取文件失败：${e.message ?? e.code}',
            MissingPluginException() => '当前平台不支持文件选择，无法导入本地备份',
            _ => '导入失败：$e',
          };
          _statusIsError = true;
        });
      }
      return;
    }
    if (!mounted) return;
    final bool confirmed = await _confirmOverwrite(
      restored,
      title: '从本地文件恢复？',
      sourceDesc: '文件「${picked.name}」',
    );
    if (!mounted) return;
    if (!confirmed) {
      setState(() => _busy = false);
      return;
    }
    widget.controller.replaceState(restored);
    setState(() {
      _busy = false;
      _status = '恢复成功：${backupSummary(restored)} 已应用到本机';
    });
  }

  /// Plain-http gate: no WebDAV transfer (test / backup / restore)
  /// over http without an explicit strong-warning confirmation.
  /// https (and invalid URLs, which fail later with their own
  /// message) pass straight through.
  Future<bool> _confirmPlainHttpIfNeeded() async {
    if (!webDavUrlIsPlainHttp(_urlController.text)) return true;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        icon: const Icon(Icons.warning_amber_outlined),
        title: const Text('http 明文传输警告'),
        content: const Text('$webDavPlainHttpWarning\n\n确定仍要继续吗？'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消，改用 https'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('我知道风险，仍要继续'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _testConnection() async {
    if (!await _confirmPlainHttpIfNeeded() || !mounted) return;
    await _run(() async {
      final WebDavClient client = _client();
      final String result = await client.testConnection();
      return '$result（备份文件：${client.fileUri.pathSegments.last}）';
    });
  }

  Future<void> _backup() async {
    if (!await _confirmPlainHttpIfNeeded() || !mounted) return;
    await _run(() async {
      final WebDavClient client = _client();
      final String json =
          await _maybeEncryptBackup(buildBackupJson(widget.controller.state));
      await client.upload(json);
      final String summary = backupSummary(widget.controller.state);
      _recordSync('备份成功：$summary');
      return '备份成功：$summary 已上传到云端';
    });
  }

  Future<void> _restore() async {
    if (_busy) return;
    if (!await _confirmPlainHttpIfNeeded() || !mounted) return;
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
      restored = await _parseBackupMaybeEncrypted(text);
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
    final bool confirmed = await _confirmOverwrite(
      restored,
      title: '从云端恢复？',
      sourceDesc: '云端备份',
    );
    if (!mounted) return;
    if (!confirmed) {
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
    final bool isHttp = webDavUrlIsPlainHttp(_urlController.text);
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
              color: AppColors.catBlue,
              title: '本地账号',
              subtitle: '无需注册或登录，订阅与策略只保存在本机；'
                  '换机/防丢靠下方本地备份文件',
              trailing: Text('本地优先'),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _exportLocalBackup,
                      icon: const Icon(Icons.file_download_outlined, size: 18),
                      label: Text(context.tr('导出本地备份')),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.sm,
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
                      onPressed: _busy ? null : _importLocalBackup,
                      icon: const Icon(Icons.file_upload_outlined, size: 18),
                      label: Text(context.tr('导入本地备份')),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.sm,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: TextField(
                key: const ValueKey<String>('backup-passphrase'),
                controller: _passphraseController,
                obscureText: true,
                autocorrect: false,
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(
                  context,
                  label: '备份口令（可选，填了则加密导出/云备份）',
                  hint: '留空不加密；口令不保存，忘记无法恢复',
                  icon: Icons.lock_outline,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            if (widget.controller.preRestoreSnapshot != null)
              SkyRow(
                icon: Icons.history_outlined,
                color: AppColors.catTeal,
                title: '恢复前快照',
                subtitle: '上次恢复前自动保存的本机状态，可回滚（再次回滚则重做恢复）',
                trailing: TextButton(
                  onPressed: _busy
                      ? null
                      : () {
                          final bool ok =
                              widget.controller.rollbackPreRestoreSnapshot();
                          setState(() {
                            _status = ok ? '已回滚到恢复前快照' : '恢复前快照已损坏，无法回滚';
                            _statusIsError = !ok;
                          });
                        },
                  child: const Text('回滚'),
                ),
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
                onSubmitted: (_) => _autoSaveTarget(),
                onTapOutside: (_) => _autoSaveTarget(),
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
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _autoSaveTarget(),
                onTapOutside: (_) => _autoSaveTarget(),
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
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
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
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _autoSaveTarget(),
                onTapOutside: (_) => _autoSaveTarget(),
              ),
            ),
            SkyRow(
              icon: Icons.history_outlined,
              color: AppColors.catSlate,
              title: '同步状态',
              subtitle: lastSync,
            ),
          ],
        ),
        if (_dirty) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            context.pick('有未保存修改，离开输入框会自动保存，也可点「保存目标」。',
                'Unsaved changes — they save when you leave the field.'),
            style:
                AppText.of(context).bodySmall(context.palette.warning).copyWith(
                      fontSize: AppType.bodyCompact,
                      fontWeight: FontWeight.w600,
                    ),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Text(
          '备份内容：订阅、节点、策略、自动化规则与设置（JSON）。'
          '本地备份导出为 skylane-backup-日期时间.json 文件，导入选该文件即可；'
          'WebDAV 则存到地址下的 skylane-backup.json（地址直接指向 .json 文件时用该文件），'
          '两种备份文件格式相同、可互通。'
          '备份包含订阅链接与节点凭据，请存到可信位置、确保 WebDAV 服务器可信。\n'
          '密码安全：密码以明文保存在 App 私有目录（暂无加密存储），'
          '不会写进备份文件；建议为 SkyLane 单独创建应用专用密码，'
          '不要用主账号密码。',
          style: AppText.of(context)
              .bodySmall()
              .copyWith(fontSize: AppType.bodyCompact),
        ),
        if (isHttp) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '警告：当前是 http 明文地址，密码与备份内容在传输中可被窃听，'
            '强烈建议改用 https。',
            style: AppText.of(context)
                .bodySmall(context.palette.danger)
                .copyWith(fontSize: AppType.bodyCompact),
          ),
        ],
        if (_status != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            _status!,
            style: AppText.of(context)
                .bodySmall(_statusIsError ? context.palette.danger : null)
                .copyWith(fontSize: AppType.bodyCompact),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _testConnection,
                icon: const Icon(Icons.cloud_done_outlined, size: 18),
                label: Text(context.tr('测试连接')),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.sm,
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
                label: context.tr(_busy ? '处理中…' : '立即备份'),
                icon: Icons.cloud_upload_outlined,
                height: 44,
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
                label: Text(_dirty
                    ? context.pick('保存目标（未保存）', 'Save target (unsaved)')
                    : context.tr('保存目标')),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.sm,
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
                label: Text(context.tr('从云端恢复')),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.sm,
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

  Timer? _rebuildTimer;

  /// Live stats still update, but traffic-cadence engine
  /// events are coalesced to at most one rebuild per second.
  void _onChanged() {
    if (_rebuildTimer != null) return;
    _rebuildTimer = Timer(const Duration(seconds: 1), () {
      _rebuildTimer = null;
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _rebuildTimer?.cancel();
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
  /// servers/passwords, or LAN credentials are included. The
  /// header fields are chosen to carry none, and the whole text
  /// (recent log and last error included — log lines can echo
  /// exactly those values) passes through [redactDiagnosticText]
  /// with every credential this install knows as an exact-match
  /// secret before it is exported or copied.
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
        '${_engine.kernelVersionLabel ?? '未集成'}',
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
      ..writeln('--- 最近日志（已脱敏） ---')
      ..writeln(
        _engine.logs.isEmpty ? '（无）' : _engine.exportLogs(),
      );
    return redactDiagnosticText(
      buffer.toString(),
      knownSecrets: <String?>[
        for (final sub in widget.controller.subscriptions) sub.url,
        for (final node in widget.controller.allNodes) ...<String?>[
          node.server,
          node.password,
          node.uuid,
          ...sensitiveOptionValues(node.options),
        ],
        settings.lanPassword,
        settings.webdavUrl,
        settings.webdavPassword,
        settings.clashApiSecret,
        localProxyPassword,
        probePassword,
        for (final ref in profile.ruleSets) ref.url,
        for (final source in profile.customRulesetSources) source.urlTemplate,
        profile.customRulesetTemplate,
      ],
    );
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
        padding: const EdgeInsets.fromLTRB(AppSpacing.s52, 0, 0, AppSpacing.md),
        child: Text(
          _engine.connected ? '暂无活动连接' : '连接后由内核实时上报',
          style: AppText.of(context).caption(),
        ),
      );
    }
    final List<ActiveConnection> shown = connections.take(20).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.s52, 0, 0, AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final ActiveConnection conn in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // No maxLines/ellipsis on either line: this
                  // expanded list is the detail view (no deeper
                  // entry), so a long host or outbound name must
                  // wrap rather than hide the tail — the byte
                  // counts sit at the end of line two and were
                  // the first thing ellipsised away.
                  Text(
                    conn.host.isEmpty ? '未知目标' : conn.host,
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${conn.network.isEmpty ? '' : '${conn.network.toUpperCase()} · '}'
                    '${conn.outbound.isEmpty ? '未知出口' : conn.outbound}'
                    ' · ↓ ${_formatBytes(conn.downlinkBytes)}'
                    ' ↑ ${_formatBytes(conn.uplinkBytes)}',
                    style: AppText.of(context).caption(),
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
              color: AppColors.catViolet,
              title: 'sing-box 内核',
              subtitle: _engine.kernelVersionLabel == null
                  ? '当前构建未集成内核（libbox）'
                  : '版本 ${_engine.kernelVersionLabel}'
                      '${_engine.connected ? ' · 已运行 ${formatDuration(insights.connectedSeconds)}' : ''}',
              trailing: Text(
                _kernelStateLabel,
                style: AppText.of(context).bodySmall(
                  _engine.connected
                      ? context.palette.success
                      : context.palette.textMuted,
                ),
              ),
            ),
            SkyRow(
              icon: Icons.developer_board_outlined,
              color: AppColors.catSlate,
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
              color: AppColors.catTeal,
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
              color: AppColors.catBlue,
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
              color: AppColors.catGreenStrong,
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
              color: AppColors.catGreenStrong,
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
              color: AppColors.catOrange,
              title: '规则集缓存',
              subtitle: '本地缓存 $cached/${_engine.profile.ruleSets.length} 个'
                  '${_engine.rulesetStatus == null ? '' : ' · ${_engine.rulesetStatus}'}',
            ),
            if (_engine.lastError != null)
              SkyRow(
                icon: Icons.error_outline,
                color: AppColors.catOrange,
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
                label: context.tr(_engine.connected ? '重启内核' : '启动内核'),
                icon: Icons.restart_alt,
                height: 44,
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
                label: Text(context.tr('导出诊断')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.textSecondary,
                  side: BorderSide(color: context.palette.borderStrong),
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.sm,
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
            label: Text(context.tr('复制诊断文本')),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.accentBlue,
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            ),
          ),
        ),
      ],
    );
  }
}
