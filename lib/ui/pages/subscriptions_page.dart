import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

  /// Import nodes plus the subscription's routing template
  /// (template-style subscriptions).
  nodesAndTemplate,
}

/// 02 代理 — segmented 订阅 / 分组 / 全部 view, six add-entry tiles,
/// subscription sources, and the import-scope bottom sheet shown when
/// a subscription carries strategy groups / rules in addition to nodes.
class SubscriptionsPage extends StatefulWidget {
  const SubscriptionsPage({
    super.key,
    required this.askImportScope,
    required this.onAskImportScopeChanged,
  });

  /// When false, the import-scope sheet is skipped and the last
  /// chosen scope is reused (settings switch).
  final bool askImportScope;
  final ValueChanged<bool> onAskImportScopeChanged;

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

  /// LAN sharing state shown on its grid tile ('· 开' when on).
  bool _lanShareEnabled = false;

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
      if (widget.askImportScope) {
        final ImportScope? chosen = await _showScopeSheet(
          defaultScope: _scopeChosenOnce ? _lastImportScope : null,
          isTemplate: raw.toLowerCase().contains('template'),
        );
        if (chosen == null || !mounted) {
          if (mounted) showSkySnackBar(context, '已取消导入');
          return;
        }
        scope = chosen;
      } else if (_scopeChosenOnce) {
        // Prompt disabled in settings: reuse the last chosen scope.
        scope = _lastImportScope;
      }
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
      switch (scope) {
        ImportScope.nodesOnly => '已导入节点，保留本地策略',
        ImportScope.nodesAndStrategy => '已导入节点和策略，策略组与规则已合并',
        ImportScope.nodesAndTemplate => '已导入节点和路由模板，模板已应用',
      },
    );
  }

  Future<void> _updateSource(SubscriptionSource source) async {
    if (!source.containsStrategy) {
      showSkySnackBar(context, '「${source.name}」已更新（模拟）');
      return;
    }
    ImportScope? chosen;
    if (widget.askImportScope) {
      chosen = await _showScopeSheet(
        defaultScope: _scopeBySourceId[source.id] ??
            (_scopeChosenOnce ? _lastImportScope : null),
        isUpdate: true,
      );
      if (chosen == null || !mounted) {
        if (mounted) showSkySnackBar(context, '已取消更新');
        return;
      }
    } else {
      chosen = _scopeBySourceId[source.id] ??
          (_scopeChosenOnce ? _lastImportScope : ImportScope.nodesOnly);
    }
    final ImportScope scope = chosen!;
    setState(() {
      _lastImportScope = scope;
      _scopeChosenOnce = true;
      _scopeBySourceId[source.id] = scope;
    });
    showSkySnackBar(
      context,
      switch (scope) {
        ImportScope.nodesOnly => '「${source.name}」已更新节点，保留本地策略',
        ImportScope.nodesAndStrategy => '「${source.name}」已更新节点和策略',
        ImportScope.nodesAndTemplate => '「${source.name}」已更新节点和路由模板',
      },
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
    bool isTemplate = false,
  }) {
    return showModalBottomSheet<ImportScope>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _ImportScopeSheet(
          defaultScope: defaultScope,
          isUpdate: isUpdate,
          isTemplate: isTemplate,
        );
      },
    );
  }

  /// 协议地址导入： prefill from the clipboard, then import.
  Future<void> _startProtocolImport() async {
    final ClipboardData? data =
        await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final String? raw = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _ProtocolImportSheet(initialText: data?.text ?? '');
      },
    );
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    await _importFromRaw(raw.trim());
  }

  Future<void> _startManualProxy() async {
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return const _ManualProxySheet();
      },
    );
    if (result == null || !mounted) return;
    setState(() {
      _sources.insert(
        0,
        SubscriptionSource(
          id: 'manual-${DateTime.now().millisecondsSinceEpoch}',
          name: result['name']!.isEmpty ? '手动节点' : result['name']!,
          host: '${result['server']}:${result['port']}',
          nodeCount: 1,
          usedGb: 0,
          totalGb: 0,
          updatedLabel: '手动添加',
          healthy: true,
          formatLabel: result['protocol']!.toUpperCase(),
          containsStrategy: false,
        ),
      );
    });
    showSkySnackBar(context, '已添加手动节点（模拟）');
  }

  Future<void> _startEndpoint() async {
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return const _EndpointSheet();
      },
    );
    if (result == null || !mounted) return;
    setState(() {
      _sources.insert(
        0,
        SubscriptionSource(
          id: 'endpoint-${DateTime.now().millisecondsSinceEpoch}',
          name: result['name']!.isEmpty ? '端点' : result['name']!,
          host: result['endpoint']!,
          nodeCount: 1,
          usedGb: 0,
          totalGb: 0,
          updatedLabel: '手动添加',
          healthy: true,
          formatLabel: result['type']!,
          containsStrategy: false,
        ),
      );
    });
    showSkySnackBar(context, '已添加端点（模拟）');
  }

  Future<void> _startLanShare() async {
    final bool? enabled = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _LanShareSheet(initialEnabled: _lanShareEnabled);
      },
    );
    if (enabled == null || !mounted) return;
    setState(() => _lanShareEnabled = enabled);
    showSkySnackBar(
      context,
      enabled ? '局域网共享已开启，连接已热重载（模拟）' : '局域网共享已关闭（模拟）',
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
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        PageHeader(
          number: '02',
          title: '代理',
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
      subtitle: '策略组与当前选中的出口，详细选择在「工具 · 网络与分组」',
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
        _startProtocolImport,
      ),
      _AddEntry(
        Icons.add,
        '网页代理',
        _startManualProxy,
      ),
      _AddEntry(
        Icons.swap_horiz_outlined,
        '端点网络',
        _startEndpoint,
      ),
      _AddEntry(
        Icons.wifi_outlined,
        _lanShareEnabled ? '局域网共享 · 开' : '局域网共享',
        _startLanShare,
      ),
    ];
    return SectionCard(
      title: '添加订阅',
      accentColor: AppColors.accentMint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ResponsiveGrid(
            minTileWidth: 88,
            spacing: 8,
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
      borderRadius: BorderRadius.circular(AppRadius.gridTile),
      child: InkWell(
        onTap: entry.onTap,
        borderRadius: BorderRadius.circular(AppRadius.gridTile),
        child: DashedBorderBox(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: 14,
              horizontal: 4,
            ),
            child: Column(
              children: <Widget>[
                Icon(
                  entry.icon,
                  size: 22,
                  color: context.palette.primarySolid,
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  entry.label,
                  textAlign: TextAlign.center,
                  style: AppText.of(context).bodySmall(
                    context.palette.textPrimary,
                  ).copyWith(fontSize: 12, fontWeight: FontWeight.w600),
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
    required this.isTemplate,
  });

  final ImportScope? defaultScope;
  final bool isUpdate;

  /// Template-style subscription: second option imports the routing
  /// template instead of strategy groups.
  final bool isTemplate;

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
              label: isTemplate ? '导入节点和路由模板' : '导入节点和策略',
              isDefault: defaultScope ==
                  (isTemplate
                      ? ImportScope.nodesAndTemplate
                      : ImportScope.nodesAndStrategy),
              onTap: () => Navigator.of(context).pop(
                isTemplate
                    ? ImportScope.nodesAndTemplate
                    : ImportScope.nodesAndStrategy,
              ),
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
      borderRadius: BorderRadius.circular(AppRadius.button),
      child: Ink(
        decoration: BoxDecoration(
          gradient: context.palette.primaryGradient,
          borderRadius: BorderRadius.circular(AppRadius.button),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.button),
          child: SizedBox(
            height: 52,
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
      borderRadius: BorderRadius.circular(AppRadius.button),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.button),
        child: SizedBox(
          height: 52,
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
          fontSize: 14.5,
          fontWeight: FontWeight.w700,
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

/// Shared sheet scaffold: handle, title, subtitle, scrollable body.
class _SheetScaffold extends StatelessWidget {
  const _SheetScaffold({
    required this.title,
    required this.subtitle,
    required this.children,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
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
                  title,
                  style:
                      AppText.of(context).pageTitle().copyWith(fontSize: 22),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(subtitle, style: AppText.of(context).bodySmall()),
                const SizedBox(height: AppSpacing.lg),
                ...children,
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
      ),
    );
  }
}

Widget _sheetField(
  BuildContext context, {
  required TextEditingController controller,
  required String label,
  String? hint,
  IconData? icon,
  bool obscure = false,
  TextInputType? keyboardType,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.md),
    child: TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      style: AppText.of(context).mono(size: 13),
      decoration: skyInputDecoration(
        context,
        label: label,
        hint: hint,
        icon: icon,
      ),
    ),
  );
}

/// 协议地址导入 sheet, prefilled from the clipboard.
class _ProtocolImportSheet extends StatefulWidget {
  const _ProtocolImportSheet({required this.initialText});

  final String initialText;

  @override
  State<_ProtocolImportSheet> createState() => _ProtocolImportSheetState();
}

class _ProtocolImportSheetState extends State<_ProtocolImportSheet> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String raw = _controller.text.trim();
    if (raw.isEmpty) {
      showSkySnackBar(context, '请先粘贴协议地址');
      return;
    }
    Navigator.of(context).pop(raw);
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '协议地址导入',
      subtitle: '粘贴分享链接或协议地址内容，剪贴板内容已自动填入',
      children: <Widget>[
        _sheetField(
          context,
          controller: _controller,
          label: '协议地址',
          hint: 'ss:// / vmess:// / vless:// ...',
          icon: Icons.content_paste_outlined,
        ),
        _GradientButton(label: '导入', onTap: _submit),
      ],
    );
  }
}

/// 网页代理 sheet: manual socks/http node form.
class _ManualProxySheet extends StatefulWidget {
  const _ManualProxySheet();

  @override
  State<_ManualProxySheet> createState() => _ManualProxySheetState();
}

class _ManualProxySheetState extends State<_ManualProxySheet> {
  String _protocol = 'socks';
  final TextEditingController _name = TextEditingController();
  final TextEditingController _server = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '1080');
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _server.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_server.text.trim().isEmpty || _port.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写服务器地址与端口');
      return;
    }
    Navigator.of(context).pop(<String, String>{
      'protocol': _protocol,
      'name': _name.text.trim(),
      'server': _server.text.trim(),
      'port': _port.text.trim(),
      'username': _username.text.trim(),
      'password': _password.text,
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '网页代理',
      subtitle: '手动添加一个 socks 或 http 代理节点',
      children: <Widget>[
        ChoiceChips(
          options: const <String>['socks', 'http'],
          selected: _protocol,
          onSelected: (String value) => setState(() => _protocol = value),
        ),
        const SizedBox(height: AppSpacing.lg),
        _sheetField(
          context,
          controller: _name,
          label: '名称（可选）',
          hint: '例如：办公室跳板',
          icon: Icons.label_outline,
        ),
        _sheetField(
          context,
          controller: _server,
          label: '服务器地址',
          hint: 'host.example.net',
          icon: Icons.dns_outlined,
        ),
        _sheetField(
          context,
          controller: _port,
          label: '端口',
          hint: '1080',
          icon: Icons.numbers_outlined,
          keyboardType: TextInputType.number,
        ),
        _sheetField(
          context,
          controller: _username,
          label: '用户名（可选）',
          icon: Icons.person_outline,
        ),
        _sheetField(
          context,
          controller: _password,
          label: '密码（可选）',
          icon: Icons.lock_outline,
          obscure: true,
        ),
        _GradientButton(label: '添加节点', onTap: _submit),
      ],
    );
  }
}

/// 端点网络 sheet: WireGuard / Tailscale endpoint form.
class _EndpointSheet extends StatefulWidget {
  const _EndpointSheet();

  @override
  State<_EndpointSheet> createState() => _EndpointSheetState();
}

class _EndpointSheetState extends State<_EndpointSheet> {
  String _type = 'WireGuard';
  final TextEditingController _name = TextEditingController();
  final TextEditingController _endpoint = TextEditingController();
  final TextEditingController _publicKey = TextEditingController();
  final TextEditingController _privateKey = TextEditingController();
  final TextEditingController _allowedIps =
      TextEditingController(text: '0.0.0.0/0, ::/0');
  final TextEditingController _authKey = TextEditingController();
  final TextEditingController _hostname = TextEditingController();

  bool get _isWireGuard => _type == 'WireGuard';

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _publicKey.dispose();
    _privateKey.dispose();
    _allowedIps.dispose();
    _authKey.dispose();
    _hostname.dispose();
    super.dispose();
  }

  void _submit() {
    if (_isWireGuard &&
        (_endpoint.text.trim().isEmpty ||
            _publicKey.text.trim().isEmpty ||
            _privateKey.text.trim().isEmpty)) {
      showSkySnackBar(context, '请填写对端地址与密钥');
      return;
    }
    if (!_isWireGuard && _authKey.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写 auth key');
      return;
    }
    Navigator.of(context).pop(<String, String>{
      'type': _type,
      'name': _name.text.trim(),
      'endpoint': _isWireGuard
          ? _endpoint.text.trim()
          : (_hostname.text.trim().isEmpty
              ? 'tailscale'
              : _hostname.text.trim()),
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '端点网络',
      subtitle: '添加 WireGuard 或 Tailscale 端点作为出口',
      children: <Widget>[
        ChoiceChips(
          options: const <String>['WireGuard', 'Tailscale'],
          selected: _type,
          onSelected: (String value) => setState(() => _type = value),
        ),
        const SizedBox(height: AppSpacing.lg),
        _sheetField(
          context,
          controller: _name,
          label: '名称（可选）',
          hint: '例如：家里 NAS',
          icon: Icons.label_outline,
        ),
        if (_isWireGuard) ...<Widget>[
          _sheetField(
            context,
            controller: _endpoint,
            label: '对端地址',
            hint: 'host.example.net:51820',
            icon: Icons.dns_outlined,
          ),
          _sheetField(
            context,
            controller: _publicKey,
            label: '对端公钥',
            icon: Icons.key_outlined,
          ),
          _sheetField(
            context,
            controller: _privateKey,
            label: '本机私钥',
            icon: Icons.lock_outline,
            obscure: true,
          ),
          _sheetField(
            context,
            controller: _allowedIps,
            label: '允许的 IP 段',
            icon: Icons.alt_route_outlined,
          ),
        ] else ...<Widget>[
          _sheetField(
            context,
            controller: _authKey,
            label: 'Auth key',
            hint: 'tskey-auth-...',
            icon: Icons.key_outlined,
            obscure: true,
          ),
          _sheetField(
            context,
            controller: _hostname,
            label: '主机名（可选）',
            hint: 'skylane-phone',
            icon: Icons.phone_android_outlined,
          ),
        ],
        _GradientButton(label: '添加端点', onTap: _submit),
      ],
    );
  }
}

/// 局域网共享 sheet: enable switch, port and auth credentials.
class _LanShareSheet extends StatefulWidget {
  const _LanShareSheet({required this.initialEnabled});

  final bool initialEnabled;

  @override
  State<_LanShareSheet> createState() => _LanShareSheetState();
}

class _LanShareSheetState extends State<_LanShareSheet> {
  late bool _enabled = widget.initialEnabled;
  bool _authEnabled = false;
  final TextEditingController _port = TextEditingController(text: '7890');
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();

  @override
  void dispose() {
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_enabled && _port.text.trim().isEmpty) {
      showSkySnackBar(context, '请填写共享端口');
      return;
    }
    if (_enabled &&
        _authEnabled &&
        (_username.text.trim().isEmpty || _password.text.isEmpty)) {
      showSkySnackBar(context, '开启鉴权时请填写用户名与密码');
      return;
    }
    Navigator.of(context).pop(_enabled);
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      title: '局域网共享',
      subtitle: '让同一局域网内的其他设备经本机代理上网，保存后热重载连接',
      children: <Widget>[
        SwitchRow(
          title: '开启局域网共享',
          subtitle: '监听局域网地址，其他设备可连接本机代理端口',
          icon: Icons.wifi_outlined,
          value: _enabled,
          onChanged: (bool value) => setState(() => _enabled = value),
        ),
        if (_enabled) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _sheetField(
            context,
            controller: _port,
            label: '共享端口',
            hint: '7890',
            icon: Icons.numbers_outlined,
            keyboardType: TextInputType.number,
          ),
          SwitchRow(
            title: '连接鉴权',
            subtitle: '要求局域网设备使用用户名与密码连接',
            icon: Icons.lock_outline,
            value: _authEnabled,
            onChanged: (bool value) => setState(() => _authEnabled = value),
          ),
          if (_authEnabled) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _sheetField(
              context,
              controller: _username,
              label: '用户名',
              icon: Icons.person_outline,
            ),
            _sheetField(
              context,
              controller: _password,
              label: '密码',
              icon: Icons.lock_outline,
              obscure: true,
            ),
          ],
        ],
        const SizedBox(height: AppSpacing.md),
        _GradientButton(label: '保存', onTap: _submit),
      ],
    );
  }
}
