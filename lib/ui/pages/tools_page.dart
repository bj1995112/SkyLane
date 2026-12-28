import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../widgets/common_widgets.dart';
import 'network_page.dart';
import 'settings_page.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 05 工具 — diagnostics entry cards with a result skeleton panel,
/// plus entries into the settings and network-grouping sub-pages
/// (both live inside this tab). Running a tool fills the skeleton
/// with simulated checks.
class ToolsPage extends StatefulWidget {
  const ToolsPage({
    super.key,
    required this.engine,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.groupSelections,
    required this.onGroupSelected,
    required this.askImportScope,
    required this.onAskImportScopeChanged,
  });

  final EngineController engine;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final Map<String, String> groupSelections;
  final void Function(String groupId, String exitId) onGroupSelected;
  final bool askImportScope;
  final ValueChanged<bool> onAskImportScopeChanged;

  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  String _selectedToolId = _tools.first.id;
  final Set<String> _completedToolIds = <String>{};

  static const List<_Tool> _tools = <_Tool>[
    _Tool(
      id: 'trace',
      title: '链路追踪',
      subtitle: '输入域名，查看它将命中的分类、规则与出口',
      icon: Icons.route_outlined,
      color: AppColors.accent,
      checks: <_Check>[
        _Check('域名解析', 'Fake-IP 198.18.0.24', true),
        _Check('流分类', '命中 AI 服务域名集', true),
        _Check('流行为', '代理', true),
        _Check('出口选择', 'AI 出口组 → 东京 01（评分 93）', true),
        _Check('预计延迟', '62 ms', true),
      ],
    ),
    _Tool(
      id: 'unlock',
      title: '解锁检测',
      subtitle: '检测当前出口对主流流媒体与 AI 服务的可用性',
      icon: Icons.lock_open_outlined,
      color: AppColors.accentMint,
      checks: <_Check>[
        _Check('视频服务 A', '可观看 · 地区 HK', true),
        _Check('视频服务 B', '可观看 · 地区 HK', true),
        _Check('音乐服务', '可用', true),
        _Check('AI 服务', '可用 · 地区 JP（经 AI 出口组）', true),
        _Check('游戏平台', '商店地区与出口不一致', false),
      ],
    ),
    _Tool(
      id: 'leak',
      title: '泄漏检测',
      subtitle: '检查 DNS、WebRTC 与 IPv6 是否绕过代理泄漏',
      icon: Icons.shield_outlined,
      color: AppColors.accentBlue,
      checks: <_Check>[
        _Check('出口 IP', '203.0.113.18 · 中国香港', true),
        _Check('DNS 解析', '经代理出口解析，无本地 DNS 泄漏', true),
        _Check('WebRTC', '本地地址已隐藏', true),
        _Check('IPv6', '已接管，未发现直连泄漏', true),
      ],
    ),
    _Tool(
      id: 'diagnose',
      title: '网络诊断',
      subtitle: '一键排查连接问题：入站、内核、出口与规则',
      icon: Icons.monitor_heart_outlined,
      color: AppColors.accentViolet,
      checks: <_Check>[
        _Check('TUN 接口', '已建立 · MTU 9000', true),
        _Check('sing-box 内核', '运行中 · 配置校验通过', true),
        _Check('默认出口', '香港 01 · 延迟 38 ms', true),
        _Check('规则集', '7 个规则集均为最新', true),
        _Check('系统代理', '未开启（TUN 模式下非必需）', false),
      ],
    ),
    _Tool(
      id: 'speed',
      title: '节点测速',
      subtitle: '批量测试全部节点的延迟与下载速率',
      icon: Icons.speed_outlined,
      color: AppColors.warning,
      checks: <_Check>[
        _Check('香港 01', '38 ms · 186 Mbps', true),
        _Check('东京 01', '62 ms · 155 Mbps', true),
        _Check('新加坡 01', '71 ms · 142 Mbps', true),
        _Check('洛杉矶 01', '148 ms · 133 Mbps', true),
        _Check('伦敦 01', '214 ms · 74 Mbps', false),
      ],
    ),
    _Tool(
      id: 'config',
      title: '配置校验',
      subtitle: '校验当前策略编译出的 sing-box 配置是否合法',
      icon: Icons.fact_check_outlined,
      color: AppColors.neutral,
      checks: <_Check>[
        _Check('入站定义', 'TUN + 混合端口 7890', true),
        _Check('出站引用', '全部出口引用存在', true),
        _Check('路由规则', '6 条链式规则无环路', true),
        _Check('DNS 配置', 'Fake-IP + DoH 上游正常', true),
      ],
    ),
  ];

  _Tool get _selectedTool =>
      _tools.firstWhere((_Tool tool) => tool.id == _selectedToolId);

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
        const PageHeader(
          number: '05',
          title: '工具',
          subtitle: '链路、解锁、泄漏与健康诊断',
        ),
        const SizedBox(height: AppSpacing.xl),
        _entriesCard(context),
        const SizedBox(height: AppSpacing.md),
        ResponsiveGrid(
          minTileWidth: 300,
          maxColumns: 3,
          children: _tools.map((_Tool tool) => _toolCard(tool)).toList(),
        ),
        const SizedBox(height: AppSpacing.md),
        _resultCard(context),
      ],
    );
  }

  /// Sub-page entries: settings and network grouping.
  Widget _entriesCard(BuildContext context) {
    return SectionCard(
      title: '更多',
      subtitle: '设置与网络分组收在这里',
      accentColor: context.palette.primarySolid,
      child: Column(
        children: <Widget>[
          _entryRow(
            context,
            icon: Icons.settings_outlined,
            title: '设置',
            subtitle: '网络入站、DNS、内核、外观与备份',
            onTap: () => _pushSubPage(
              context,
              '设置',
              SettingsPage(
                engine: widget.engine,
                themeMode: widget.themeMode,
                onThemeModeChanged: widget.onThemeModeChanged,
                askImportScope: widget.askImportScope,
                onAskImportScopeChanged: widget.onAskImportScopeChanged,
              ),
            ),
          ),
          Divider(height: 20, color: context.palette.border),
          _entryRow(
            context,
            icon: Icons.hub_outlined,
            title: '网络与分组',
            subtitle: '按用途划分出口分组，并管理局域网共享',
            onTap: () => _pushSubPage(
              context,
              '网络与分组',
              NetworkPage(
                groupSelections: widget.groupSelections,
                onGroupSelected: widget.onGroupSelected,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _entryRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 21, color: context.palette.primarySolid),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: AppText.of(context).body().copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  Text(subtitle, style: AppText.of(context).caption()),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: 20,
              color: context.palette.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  void _pushSubPage(BuildContext context, String title, Widget page) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext routeContext) {
          return Scaffold(
            appBar: AppBar(
              title: Text(title),
              backgroundColor: routeContext.palette.background,
              foregroundColor: routeContext.palette.textPrimary,
              elevation: 0,
            ),
            body: page,
          );
        },
      ),
    );
  }

  Widget _toolCard(_Tool tool) {
    final bool selected = tool.id == _selectedToolId;
    final bool done = _completedToolIds.contains(tool.id);
    return Material(
      color: selected
          ? tool.color.withValues(alpha: 0.09)
          : context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: () => setState(() => _selectedToolId = tool.id),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.lg),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: selected
                  ? tool.color.withValues(alpha: 0.55)
                  : context.palette.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: tool.color.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(
                        color: tool.color.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Icon(tool.icon, size: 21, color: tool.color),
                  ),
                  const Spacer(),
                  if (done)
                    const StatusLabel(
                      color: AppColors.success,
                      label: '已检测',
                    )
                  else
                    StatusLabel(
                      color: AppColors.neutral,
                      label: '未运行',
                      textColor: context.palette.textMuted,
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Text(tool.title, style: AppText.of(context).sectionTitle()),
              const SizedBox(height: 2),
              Text(tool.subtitle, style: AppText.of(context).bodySmall()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultCard(BuildContext context) {
    final _Tool tool = _selectedTool;
    final bool done = _completedToolIds.contains(tool.id);
    final int passed =
        tool.checks.where((_Check check) => check.passed).length;
    return SectionCard(
      title: '${tool.title} · 结果',
      subtitle: done ? '模拟检测结果，接入引擎后替换为真实探测' : '尚未运行，点击右侧按钮开始',
      accentColor: tool.color,
      trailing: FilledButton.icon(
        onPressed: () {
          setState(() => _completedToolIds.add(tool.id));
          showSkySnackBar(context, '${tool.title} 检测完成（模拟）');
        },
        icon: const Icon(Icons.play_arrow, size: 18),
        label: Text(done ? '重新检测' : '开始检测'),
        style: FilledButton.styleFrom(
          backgroundColor: tool.color,
          foregroundColor: const Color(0xFF0A1119),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (done) ...<Widget>[
            Row(
              children: <Widget>[
                StatusLabel(
                  color: passed == tool.checks.length
                      ? AppColors.success
                      : AppColors.warning,
                  label: '$passed / ${tool.checks.length} 项正常',
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: SkyProgressBar(
                    fraction: tool.checks.isEmpty
                        ? 0
                        : passed / tool.checks.length,
                    color: passed == tool.checks.length
                        ? AppColors.success
                        : AppColors.warning,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          for (int i = 0; i < tool.checks.length; i++) ...<Widget>[
            _checkRow(tool.checks[i], done),
            if (i != tool.checks.length - 1)
              Divider(height: 20, color: context.palette.border),
          ],
        ],
      ),
    );
  }

  Widget _checkRow(_Check check, bool done) {
    final Color color = !done
        ? AppColors.neutral
        : check.passed
            ? AppColors.success
            : AppColors.warning;
    return Row(
      children: <Widget>[
        Icon(
          !done
              ? Icons.hourglass_empty
              : check.passed
                  ? Icons.check_circle_outline
                  : Icons.error_outline,
          size: 19,
          color: color,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Text(
            check.name,
            style: AppText.of(context).body().copyWith(fontWeight: FontWeight.w500),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Flexible(
          child: Text(
            done ? check.detail : '等待检测…',
            textAlign: TextAlign.right,
            style: AppText.of(context).mono(
              size: 12,
              color: done ? context.palette.textSecondary : context.palette.textMuted,
            ),
          ),
        ),
      ],
    );
  }
}

class _Tool {
  const _Tool({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.checks,
  });

  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final List<_Check> checks;
}

class _Check {
  const _Check(this.name, this.detail, this.passed);

  final String name;
  final String detail;
  final bool passed;
}
