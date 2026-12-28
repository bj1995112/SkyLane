import 'package:flutter/material.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 02 网络 — purpose-based exit groups with per-group selectors, plus
/// LAN sharing controls.
class NetworkPage extends StatefulWidget {
  const NetworkPage({
    super.key,
    required this.groupSelections,
    required this.onGroupSelected,
  });

  /// groupId -> selected exitId (owned by the shell).
  final Map<String, String> groupSelections;
  final void Function(String groupId, String exitId) onGroupSelected;

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  final Map<String, String> _groupModes = <String, String>{
    for (final ExitGroup group in MockData.groups) group.id: group.mode,
  };

  bool _lanEnabled = false;
  bool _lanAuthEnabled = true;
  final TextEditingController _lanPortController = TextEditingController(
    text: '${AppConfig.defaultLanPort}',
  );
  final TextEditingController _lanUserController = TextEditingController(
    text: 'skylane',
  );

  static const List<String> _modes = <String>['自动最优', '手动选择', '故障转移'];

  @override
  void dispose() {
    _lanPortController.dispose();
    _lanUserController.dispose();
    super.dispose();
  }

  IconData _groupIcon(String groupId) {
    switch (groupId) {
      case 'ai':
        return Icons.auto_awesome_outlined;
      case 'streaming':
        return Icons.play_circle_outline;
      case 'social':
        return Icons.forum_outlined;
      case 'dev':
        return Icons.code;
      case 'gaming':
        return Icons.sports_esports_outlined;
      case 'domestic':
        return Icons.home_outlined;
      case 'ads':
        return Icons.block_outlined;
      default:
        return Icons.hub_outlined;
    }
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
        const PageHeader(
          number: 'NET',
          title: '网络',
          subtitle: '按用途划分出口分组，并管理局域网共享',
        ),
        const SizedBox(height: AppSpacing.xl),
        ResponsiveGrid(
          minTileWidth: 360,
          maxColumns: 2,
          children: MockData.groups
              .map((ExitGroup group) => _groupCard(context, group))
              .toList(),
        ),
        const SizedBox(height: AppSpacing.md),
        _lanCard(context),
      ],
    );
  }

  Widget _groupCard(BuildContext context, ExitGroup group) {
    final String selectedId =
        widget.groupSelections[group.id] ?? group.selectedExitId;
    final ExitNode selected = MockData.exitById(selectedId);
    final String mode = _groupModes[group.id] ?? group.mode;
    return SectionCard(
      accentColor: AppColors.accent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: AppColors.accent.withValues(alpha: 0.4),
                  ),
                ),
                child: Icon(
                  _groupIcon(group.id),
                  size: 20,
                  color: AppColors.accent,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(group.name, style: AppText.of(context).sectionTitle()),
                    Text(
                      '${group.purpose} · ${group.ruleCount} 条规则',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              StatusDot(color: AppColors.scoreColor(selected.score)),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(group.description, style: AppText.of(context).bodySmall()),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              RegionBadge(code: selected.regionCode, size: 32),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '当前：${selected.name}',
                  style: AppText.of(context).body().copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                selected.latencyMs <= 0
                    ? '-'
                    : '${selected.latencyMs} ms',
                style: AppText.of(context).mono(
                  size: 13,
                  color: AppColors.latencyColor(selected.latencyMs),
                  weight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text('选择方式', style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.sm),
          ChoiceChips(
            options: _modes,
            selected: mode,
            onSelected: (String value) {
              setState(() => _groupModes[group.id] = value);
            },
          ),
          const SizedBox(height: AppSpacing.md),
          Text('候选出口', style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: group.candidateIds.map((String exitId) {
              final ExitNode node = MockData.exitById(exitId);
              final bool isSelected = exitId == selectedId;
              return Material(
                color: isSelected
                    ? AppColors.accentMint.withValues(alpha: 0.14)
                    : context.palette.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: () {
                    widget.onGroupSelected(group.id, exitId);
                    showSkySnackBar(
                      context,
                      '${group.name} 已切换到 ${node.name}',
                    );
                  },
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.accentMint.withValues(alpha: 0.6)
                            : context.palette.border,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          node.regionCode,
                          style: AppText.of(context).mono(
                            size: 10.5,
                            color: context.palette.textMuted,
                            weight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          node.name,
                          style: AppText.of(context).bodySmall(
                            isSelected
                                ? context.palette.textPrimary
                                : context.palette.textSecondary,
                          ).copyWith(
                            fontWeight: isSelected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        if (node.latencyMs > 0) ...<Widget>[
                          const SizedBox(width: 6),
                          Text(
                            '${node.latencyMs}ms',
                            style: AppText.of(context).mono(
                              size: 10.5,
                              color:
                                  AppColors.latencyColor(node.latencyMs),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _lanCard(BuildContext context) {
    return SectionCard(
      title: '局域网共享',
      subtitle: '让同一局域网内的其他设备经本机代理上网',
      accentColor: AppColors.accentMint,
      trailing: StatusLabel(
        color: _lanEnabled ? AppColors.success : AppColors.neutral,
        label: _lanEnabled ? '共享中' : '未开启',
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SwitchRow(
            title: '开启局域网共享',
            subtitle: '监听 0.0.0.0，局域网设备可连接本机代理端口',
            icon: Icons.lan_outlined,
            value: _lanEnabled,
            onChanged: (bool value) {
              setState(() => _lanEnabled = value);
              showSkySnackBar(
                context,
                value ? '局域网共享已开启' : '局域网共享已关闭',
              );
            },
          ),
          Divider(height: 1, color: context.palette.border),
          SwitchRow(
            title: '连接认证',
            subtitle: '要求局域网设备使用用户名与密码连接',
            icon: Icons.lock_outline,
            value: _lanAuthEnabled,
            onChanged: _lanEnabled
                ? (bool value) => setState(() => _lanAuthEnabled = value)
                : (_) {},
          ),
          const SizedBox(height: AppSpacing.md),
          ResponsiveGrid(
            minTileWidth: 220,
            maxColumns: 3,
            children: <Widget>[
              TextField(
                controller: _lanPortController,
                enabled: _lanEnabled,
                keyboardType: TextInputType.number,
                style: AppText.of(context).mono(size: 14),
                decoration: skyInputDecoration(context, 
                  label: '共享端口',
                  hint: '${AppConfig.defaultLanPort}',
                  icon: Icons.settings_ethernet,
                ),
              ),
              TextField(
                controller: _lanUserController,
                enabled: _lanEnabled && _lanAuthEnabled,
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(context, 
                  label: '用户名',
                  hint: 'skylane',
                  icon: Icons.person_outline,
                ),
              ),
              _lanAddressBox(),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            '提示：开启共享后，局域网内设备将共享本机的分流策略与出口；'
            '建议同时开启连接认证，避免被陌生设备蹭用。',
            style: AppText.of(context).caption(),
          ),
        ],
      ),
    );
  }

  Widget _lanAddressBox() {
    final String port = _lanPortController.text.trim().isEmpty
        ? '${AppConfig.defaultLanPort}'
        : _lanPortController.text.trim();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('局域网连接地址', style: AppText.of(context).caption()),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _lanEnabled ? '192.168.1.20:$port' : '未开启共享',
            style: AppText.of(context).mono(
              size: 15,
              color: _lanEnabled
                  ? AppColors.accentMint
                  : context.palette.textMuted,
              weight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text('HTTP / SOCKS5 混合入站', style: AppText.of(context).caption()),
        ],
      ),
    );
  }
}
