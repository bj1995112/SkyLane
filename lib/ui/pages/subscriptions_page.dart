import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/exit_node_tile.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// What to bring in when a subscription also carries strategy data.
enum ImportScope {
  /// Import nodes only, keep the local strategy (recommended).
  nodesOnly,

  /// Import nodes plus the subscription's strategy groups and rules.
  nodesAndStrategy,
}

/// 03 订阅 — segmented 订阅 / 分组 / 全部 view, six add-entry tiles,
/// subscription sources, and the import-scope bottom sheet shown when
/// a subscription carries strategy groups / rules in addition to nodes.
class SubscriptionsPage extends StatefulWidget {
  const SubscriptionsPage({super.key});

  @override
  State<SubscriptionsPage> createState() => _SubscriptionsPageState();
}

class _SubscriptionsPageState extends State<SubscriptionsPage> {
  final List<SubscriptionSource> _sources =
      List<SubscriptionSource>.of(MockData.subscriptions);
  String _segment = '订阅';
  String _selectedNodeId = 'hk-01';

  /// Last import-scope choice, remembered as the default for the next
  /// import/update (per-source override wins when present).
  ImportScope _lastImportScope = ImportScope.nodesOnly;
  bool _scopeChosenOnce = false;
  final Map<String, ImportScope> _scopeBySourceId =
      <String, ImportScope>{};

  // ------------------------------------------------------------------
  // Import / update flows
  // ------------------------------------------------------------------

  /// Mock detection: a payload "contains strategy" unless the URL is
  /// explicitly marked nodes-only. Real detection belongs to the
  /// parser layer; this keeps the UI flow demonstrable.
  bool _mockContainsStrategy(String raw) {
    return !raw.toLowerCase().contains('nodes-only');
  }

  Future<void> _startLinkImport() async {
    final String? raw = await _showLinkSheet();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    await _importFromRaw(raw.trim());
  }

  Future<void> _importFromRaw(String raw) async {
    ImportScope scope = ImportScope.nodesOnly;
    if (_mockContainsStrategy(raw)) {
      final ImportScope? chosen = await _showScopeSheet(
        defaultScope: _scopeChosenOnce ? _lastImportScope : null,
      );
      if (chosen == null || !mounted) {
        if (mounted) showSkySnackBar(context, '已取消导入');
        return;
      }
      scope = chosen;
    }
    if (!mounted) return;
    final Uri? uri = Uri.tryParse(raw);
    final String host =
        (uri != null && uri.host.isNotEmpty) ? uri.host : '手动添加';
    setState(() {
      _lastImportScope = scope;
      _scopeChosenOnce = true;
      _sources.insert(
        0,
        SubscriptionSource(
          id: 'sub-${DateTime.now().millisecondsSinceEpoch}',
          name: '新订阅',
          host: host,
          nodeCount: 0,
          usedGb: 0,
          totalGb: 0,
          updatedLabel: '刚刚添加，等待首次更新',
          healthy: false,
          formatLabel: '待识别',
          containsStrategy: _mockContainsStrategy(raw),
        ),
      );
    });
    showSkySnackBar(
      context,
      scope == ImportScope.nodesOnly
          ? '已导入节点，保留本地策略'
          : '已导入节点和策略，策略组与规则已合并',
    );
  }

  Future<void> _updateSource(SubscriptionSource source) async {
    if (!source.containsStrategy) {
      showSkySnackBar(context, '「${source.name}」已更新（模拟）');
      return;
    }
    final ImportScope? chosen = await _showScopeSheet(
      defaultScope: _scopeBySourceId[source.id] ??
          (_scopeChosenOnce ? _lastImportScope : null),
      isUpdate: true,
    );
    if (chosen == null || !mounted) {
      if (mounted) showSkySnackBar(context, '已取消更新');
      return;
    }
    setState(() {
      _lastImportScope = chosen;
      _scopeChosenOnce = true;
      _scopeBySourceId[source.id] = chosen;
    });
    showSkySnackBar(
      context,
      chosen == ImportScope.nodesOnly
          ? '「${source.name}」已更新节点，保留本地策略'
          : '「${source.name}」已更新节点和策略',
    );
  }

  // ------------------------------------------------------------------
  // Bottom sheets
  // ------------------------------------------------------------------

  Future<String?> _showLinkSheet() {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return const _LinkImportSheet();
      },
    );
  }

  Future<ImportScope?> _showScopeSheet({
    required ImportScope? defaultScope,
    bool isUpdate = false,
  }) {
    return showModalBottomSheet<ImportScope>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _ImportScopeSheet(
          defaultScope: defaultScope,
          isUpdate: isUpdate,
        );
      },
    );
  }

  // ------------------------------------------------------------------
  // Layout
  // ------------------------------------------------------------------

  Map<String, List<ExitNode>> _nodesByRegion() {
    final Map<String, List<ExitNode>> grouped = <String, List<ExitNode>>{};
    for (final ExitNode node in MockData.proxyExitsByScore) {
      grouped.putIfAbsent(node.regionName, () => <ExitNode>[]).add(node);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.page),
      children: <Widget>[
        PageHeader(
          number: '03',
          title: '订阅',
          subtitle: '订阅源、出口分组与全部节点',
          trailing: TagChip(
            label: '${MockData.proxyExitsByScore.length} 个节点',
            mono: true,
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        SegmentedCapsule(
          options: <String>[
            '订阅',
            '分组 · ${MockData.groups.length}',
            '全部 · ${MockData.proxyExitsByScore.length}',
          ],
          selected: _segmentLabel(),
          onSelected: (String value) {
            setState(() => _segment = value.split(' ·').first);
          },
        ),
        const SizedBox(height: AppSpacing.md),
        if (_segment == '订阅') ..._subscriptionTab(context),
        if (_segment == '分组') _groupsTab(context),
        if (_segment == '全部') ..._allNodesTab(context),
      ],
    );
  }

  String _segmentLabel() {
    switch (_segment) {
      case '分组':
        return '分组 · ${MockData.groups.length}';
      case '全部':
        return '全部 · ${MockData.proxyExitsByScore.length}';
      default:
        return '订阅';
    }
  }

  List<Widget> _subscriptionTab(BuildContext context) {
    return <Widget>[
      _addCard(context),
      const SizedBox(height: AppSpacing.md),
      SectionCard(
        title: '订阅源',
        subtitle: '流量用量与更新状态',
        accentColor: AppColors.accent,
        child: Column(
          children: <Widget>[
            for (int i = 0; i < _sources.length; i++) ...<Widget>[
              _sourceRow(context, _sources[i]),
              if (i != _sources.length - 1)
                Divider(height: 24, color: context.palette.border),
            ],
          ],
        ),
      ),
    ];
  }

  Widget _groupsTab(BuildContext context) {
    return SectionCard(
      title: '出口分组',
      subtitle: '策略组与当前选中的出口，详细选择在「网络」页',
      accentColor: AppColors.accentViolet,
      child: Column(
        children: <Widget>[
          for (int i = 0; i < MockData.groups.length; i++) ...<Widget>[
            _groupRow(MockData.groups[i]),
            if (i != MockData.groups.length - 1)
              Divider(height: 20, color: context.palette.border),
          ],
        ],
      ),
    );
  }

  Widget _groupRow(ExitGroup group) {
    final ExitNode selected = MockData.exitById(group.selectedExitId);
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                group.name,
                style: AppText.of(context).body().copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
              Text(
                '${group.purpose} · ${group.mode} · ${group.ruleCount} 条规则',
                style: AppText.of(context).caption(),
              ),
            ],
          ),
        ),
        RegionBadge(code: selected.regionCode, size: 30),
        const SizedBox(width: AppSpacing.sm),
        Text(
          selected.name,
          style: AppText.of(context).bodySmall(context.palette.textPrimary),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          selected.latencyMs <= 0 ? '-' : '${selected.latencyMs} ms',
          style: AppText.of(context).mono(
            size: 12,
            color: AppColors.latencyColor(selected.latencyMs),
            weight: FontWeight.w700,
          ),
        ),
      ],
    );
  }

  List<Widget> _allNodesTab(BuildContext context) {
    final Map<String, List<ExitNode>> grouped = _nodesByRegion();
    final int duplicateCount = MockData.exits
        .where((ExitNode node) => node.tags.contains('疑似重复'))
        .length;
    return <Widget>[
      if (duplicateCount > 0) ...<Widget>[
        _dedupeHint(context, duplicateCount),
        const SizedBox(height: AppSpacing.md),
      ],
      SectionCard(
        title: '全部节点',
        subtitle: '按地区分组，点击节点查看详情（模拟）',
        accentColor: AppColors.accentBlue,
        child: Column(
          children: grouped.entries
              .map((MapEntry<String, List<ExitNode>> entry) {
            return Theme(
              data: Theme.of(context).copyWith(
                dividerColor: Colors.transparent,
              ),
              child: ExpansionTile(
                initiallyExpanded: entry.key == '中国香港',
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(
                  bottom: AppSpacing.md,
                ),
                title: Row(
                  children: <Widget>[
                    Text(
                      entry.key,
                      style: AppText.of(context).sectionTitle(),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    TagChip(label: '${entry.value.length}', mono: true),
                  ],
                ),
                children: <Widget>[
                  for (int i = 0; i < entry.value.length; i++) ...<Widget>[
                    ExitNodeTile(
                      node: entry.value[i],
                      selected: entry.value[i].id == _selectedNodeId,
                      onTap: () {
                        setState(() => _selectedNodeId = entry.value[i].id);
                        showSkySnackBar(
                          context,
                          '已选中 ${entry.value[i].name}'
                          '（${entry.value[i].sourceName}）',
                        );
                      },
                    ),
                    if (i != entry.value.length - 1)
                      const SizedBox(height: AppSpacing.sm),
                  ],
                ],
              ),
            );
          }).toList(),
        ),
      ),
    ];
  }

  // ------------------------------------------------------------------
  // Add-entry six-grid
  // ------------------------------------------------------------------

  Widget _addCard(BuildContext context) {
    final List<_AddEntry> entries = <_AddEntry>[
      _AddEntry(Icons.link, '订阅链接', _startLinkImport),
      _AddEntry(
        Icons.qr_code_scanner,
        '扫码导入',
        () => showSkySnackBar(context, '扫码导入（模拟）'),
      ),
      _AddEntry(
        Icons.content_paste_outlined,
        '协议地址导入',
        () => _importFromRaw('ss://mock-endpoint'),
      ),
      _AddEntry(
        Icons.add,
        '网页代理',
        () => showSkySnackBar(context, '网页代理（模拟）'),
      ),
      _AddEntry(
        Icons.swap_horiz_outlined,
        '端点网络',
        () => showSkySnackBar(context, '端点网络（模拟）'),
      ),
      _AddEntry(
        Icons.wifi_outlined,
        '局域网共享',
        () => showSkySnackBar(context, '在「网络」页开启局域网共享'),
      ),
    ];
    return SectionCard(
      title: '添加订阅',
      accentColor: AppColors.accentMint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ResponsiveGrid(
            minTileWidth: 104,
            maxColumns: 3,
            children: entries
                .map((_AddEntry entry) => _addEntryTile(entry))
                .toList(),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            '支持 Clash、sing-box 等常见订阅格式，导入后自动去重'
            '并按地区分组；订阅若带有策略组与规则，导入时会询问'
            '是否一并带入。',
            style: AppText.of(context).bodySmall(),
          ),
        ],
      ),
    );
  }

  Widget _addEntryTile(_AddEntry entry) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: entry.onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: DashedBorderBox(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.lg,
              horizontal: AppSpacing.sm,
            ),
            child: Column(
              children: <Widget>[
                Icon(
                  entry.icon,
                  size: 26,
                  color: context.palette.primarySolid,
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  entry.label,
                  textAlign: TextAlign.center,
                  style: AppText.of(context).bodySmall(
                    context.palette.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Source rows / dedupe hint
  // ------------------------------------------------------------------

  Widget _sourceRow(BuildContext context, SubscriptionSource source) {
    final bool hasQuota = source.totalGb > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            StatusDot(
              color: source.healthy
                  ? AppColors.success
                  : AppColors.warning,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          source.name,
                          style: AppText.of(context).body().copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (source.containsStrategy) ...<Widget>[
                        const SizedBox(width: AppSpacing.sm),
                        const TagChip(
                          label: '含策略',
                          color: AppColors.accentViolet,
                        ),
                      ],
                    ],
                  ),
                  Text(
                    '${source.host} · ${source.formatLabel} · '
                    '${source.nodeCount} 个节点',
                    style: AppText.of(context).caption(),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Text(source.updatedLabel, style: AppText.of(context).caption()),
            const SizedBox(width: AppSpacing.sm),
            IconButton(
              tooltip: '更新订阅',
              onPressed: () => _updateSource(source),
              icon: const Icon(Icons.refresh, size: 19),
              color: context.palette.textSecondary,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        if (hasQuota)
          Row(
            children: <Widget>[
              Expanded(
                child: SkyProgressBar(
                  fraction: source.usageFraction,
                  color: source.usageFraction > 0.85
                      ? AppColors.warning
                      : AppColors.accent,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Text(
                '${source.usedGb.toStringAsFixed(1)} / '
                '${source.totalGb.toStringAsFixed(0)} GB',
                style: AppText.of(context).mono(
                  size: 12,
                  color: context.palette.textSecondary,
                ),
              ),
            ],
          )
        else
          Text('无流量配额信息', style: AppText.of(context).caption()),
      ],
    );
  }

  Widget _dedupeHint(BuildContext context, int duplicateCount) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: AppColors.warning.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(
            Icons.content_copy_outlined,
            size: 20,
            color: AppColors.warning,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '发现 $duplicateCount 个疑似重复节点',
                  style: AppText.of(context).body().copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 2),
                Text(
                  '不同订阅中存在同名且出口 IP 相同的节点（如「香港 01」），'
                  '去重后出口池更干净，评分也更准确。',
                  style: AppText.of(context).bodySmall(),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          OutlinedButton(
            onPressed: () => showSkySnackBar(context, '已合并重复节点（模拟）'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.warning,
              side: BorderSide(
                color: AppColors.warning.withValues(alpha: 0.6),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
            ),
            child: const Text('一键去重'),
          ),
        ],
      ),
    );
  }
}

class _AddEntry {
  const _AddEntry(this.icon, this.label, this.onTap);

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// Drag handle shared by the import sheets.
class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 44,
        height: 5,
        decoration: BoxDecoration(
          color: context.palette.borderStrong.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
      ),
    );
  }
}

/// Sheet 1: paste a subscription URL.
class _LinkImportSheet extends StatefulWidget {
  const _LinkImportSheet();

  @override
  State<_LinkImportSheet> createState() => _LinkImportSheetState();
}

class _LinkImportSheetState extends State<_LinkImportSheet> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String raw = _controller.text.trim();
    if (raw.isEmpty) {
      showSkySnackBar(context, '请先粘贴订阅链接');
      return;
    }
    Navigator.of(context).pop(raw);
  }

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.md,
            AppSpacing.xl,
            AppSpacing.xl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const _SheetHandle(),
              const SizedBox(height: AppSpacing.lg),
              Text(
                '订阅链接',
                style: AppText.of(context).pageTitle().copyWith(fontSize: 22),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '粘贴订阅 URL，格式会自动识别',
                style: AppText.of(context).bodySmall(),
              ),
              const SizedBox(height: AppSpacing.lg),
              TextField(
                controller: _controller,
                autofocus: true,
                keyboardType: TextInputType.url,
                style: AppText.of(context).mono(size: 13),
                decoration: skyInputDecoration(
                  context,
                  label: '订阅链接',
                  hint: 'https://example.net/sub?token=...',
                  icon: Icons.link,
                ),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: AppSpacing.lg),
              _GradientButton(label: '导入', onTap: _submit),
              const SizedBox(height: AppSpacing.sm),
              Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(
                    '取消',
                    style: AppText.of(context).body(
                      context.palette.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sheet 2: the subscription also carries strategy data — import nodes
/// only (recommended) or nodes plus strategy. The previously chosen
/// scope is marked as the default.
class _ImportScopeSheet extends StatelessWidget {
  const _ImportScopeSheet({
    required this.defaultScope,
    required this.isUpdate,
  });

  final ImportScope? defaultScope;
  final bool isUpdate;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.md,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const _SheetHandle(),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '检测到策略信息',
              style: AppText.of(context).pageTitle().copyWith(fontSize: 22),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              isUpdate
                  ? '这份订阅除了节点，还带有策略组和分流规则。'
                      '更新时请选择要同步的范围，上次的选择已标为默认。'
                  : '这份订阅除了节点，还带有策略组和分流规则。'
                      '请选择要导入的范围。',
              style: AppText.of(context).bodySmall().copyWith(fontSize: 14),
            ),
            const SizedBox(height: AppSpacing.xl),
            _GradientButton(
              label: '导入节点（推荐）',
              isDefault: defaultScope == ImportScope.nodesOnly,
              onTap: () =>
                  Navigator.of(context).pop(ImportScope.nodesOnly),
            ),
            const SizedBox(height: AppSpacing.md),
            _SolidButton(
              label: '导入节点和策略',
              isDefault: defaultScope == ImportScope.nodesAndStrategy,
              onTap: () =>
                  Navigator.of(context).pop(ImportScope.nodesAndStrategy),
            ),
            const SizedBox(height: AppSpacing.sm),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  '取消',
                  style: AppText.of(context).body(
                    context.palette.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Blue-violet -> cyan gradient primary button (screenshot-aligned).
class _GradientButton extends StatelessWidget {
  const _GradientButton({
    required this.label,
    required this.onTap,
    this.isDefault = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool isDefault;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: <Color>[
              context.palette.primaryGradientStart,
              context.palette.primaryGradientEnd,
            ],
          ),
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: SizedBox(
            height: 56,
            child: Center(child: _buttonLabel(label, isDefault)),
          ),
        ),
      ),
    );
  }
}

/// Solid indigo secondary button.
class _SolidButton extends StatelessWidget {
  const _SolidButton({
    required this.label,
    required this.onTap,
    this.isDefault = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool isDefault;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.palette.primarySolid,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: SizedBox(
          height: 56,
          child: Center(child: _buttonLabel(label, isDefault)),
        ),
      ),
    );
  }
}

Widget _buttonLabel(String label, bool isDefault) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      if (isDefault) ...<Widget>[
        const SizedBox(width: AppSpacing.sm),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.25),
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: const Text(
            '上次选择',
            style: TextStyle(color: Colors.white, fontSize: 10.5),
          ),
        ),
      ],
    ],
  );
}
