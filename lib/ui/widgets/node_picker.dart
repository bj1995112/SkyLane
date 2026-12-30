import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/app_controller.dart';
import '../mock_data.dart';
import 'common_widgets.dart';
import 'exit_node_tile.dart';
import 'locate_current.dart';

/// Favorite scope wording shared by every node list.
String nodeFavoriteScopeLabel(FavoriteScope scope) => switch (scope) {
      FavoriteScope.global => '全局收藏',
      FavoriteScope.poolOnly => '本池收藏',
      FavoriteScope.both => '全局+本池收藏',
      FavoriteScope.none => '',
    };

/// Search + favorite pinning + sort shared by the pool panel and
/// the rule editor's manual-node picker: favorites first
/// （全局+本池 > 全局 > 仅本池 > 普通）, then 延迟 / 名称 / 地区.
/// [excludedIds] sink below usable members (pool panel only).
List<ExitNode> filterSortPickerNodes(
  List<ExitNode> nodes, {
  required String query,
  required String sortMode,
  FavoriteScope Function(ExitNode node)? favoriteScopeOf,
  Set<String> excludedIds = const <String>{},
}) {
  final String q = query.trim().toLowerCase();
  List<ExitNode> members = List<ExitNode>.of(nodes);
  if (q.isNotEmpty) {
    members = members
        .where(
          (ExitNode n) =>
              n.name.toLowerCase().contains(q) ||
              n.regionName.contains(q) ||
              n.regionCode.toLowerCase().contains(q) ||
              n.protocol.toLowerCase().contains(q) ||
              n.sourceName.contains(q),
        )
        .toList();
  }
  int byMode(ExitNode a, ExitNode b) => switch (sortMode) {
        '名称' => a.name.compareTo(b.name),
        '地区' =>
          '${a.regionName}${a.name}'.compareTo('${b.regionName}${b.name}'),
        _ => (a.latencyMs <= 0 ? 1 << 30 : a.latencyMs)
            .compareTo(b.latencyMs <= 0 ? 1 << 30 : b.latencyMs),
      };
  int favRank(ExitNode n) =>
      switch (favoriteScopeOf?.call(n) ?? FavoriteScope.none) {
        FavoriteScope.both => 0,
        FavoriteScope.global => 1,
        FavoriteScope.poolOnly => 2,
        FavoriteScope.none => 3,
      };
  members.sort((ExitNode a, ExitNode b) {
    final bool aExcluded = excludedIds.contains(a.id);
    final bool bExcluded = excludedIds.contains(b.id);
    if (aExcluded != bExcluded) return aExcluded ? 1 : -1;
    final int rank = favRank(a).compareTo(favRank(b));
    if (rank != 0) return rank;
    final int c = byMode(a, b);
    return c != 0 ? c : a.name.compareTo(b.name);
  });
  return members;
}

/// Favorite scope picker for a pool member: 全局收藏 applies to
/// every pool + the 全部收藏 filter; 仅本池收藏 pins only here.
/// Both can be on at once; tapping a row toggles that scope.
Future<void> showNodeFavoriteScopeMenu(
  BuildContext context, {
  required AppController controller,
  required String poolId,
  required String poolName,
  required ExitNode node,
  VoidCallback? onChanged,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      return StatefulBuilder(
        builder: (BuildContext context, StateSetter sheetSetState) {
          final bool global = controller.isFavoriteNode(node.id);
          final bool poolOnly = controller.isPoolFavoriteNode(poolId, node.id);
          Widget scopeTile({
            required Color color,
            required String title,
            required String subtitle,
            required bool value,
            required VoidCallback onTap,
          }) {
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.star, size: 20, color: color),
              title: Text(title, style: AppText.of(context).body()),
              subtitle: Text(
                subtitle,
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontSize: AppType.bodyCompact),
              ),
              trailing: Icon(
                value ? Icons.check_circle : Icons.circle_outlined,
                size: 20,
                color: value ? color : context.palette.textMuted,
              ),
              onTap: () {
                onTap();
                sheetSetState(() {});
                onChanged?.call();
              },
            );
          }

          final String scopeLabel = nodeFavoriteScopeLabel(
              controller.favoriteScopeOf(poolId, node.id));
          return SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.72,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.cardPadding,
                  AppSpacing.s10,
                  AppSpacing.cardPadding,
                  AppSpacing.xl,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Center(
                      child: Container(
                        width: 44,
                        height: 5,
                        decoration: BoxDecoration(
                          color: context.palette.borderStrong,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      context.tr('收藏作用域'),
                      style: AppText.of(context)
                          .pageTitle()
                          .copyWith(fontSize: AppType.metricLarge),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '${node.name} · 当前：'
                      '${scopeLabel.isEmpty ? '未收藏' : scopeLabel}',
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontSize: AppType.bodyCompact),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    scopeTile(
                      color: context.palette.warning,
                      title: '全局收藏（应用到全部）',
                      subtitle: '金色星标：每个池都置顶，并出现在「全部 → 全局收藏」',
                      value: global,
                      onTap: () {
                        controller.toggleFavoriteNode(node.id);
                        showSkySnackBar(
                          context,
                          controller.isFavoriteNode(node.id)
                              ? '${node.name} 已全局收藏，全部池置顶'
                              : '${node.name} 已取消全局收藏',
                        );
                      },
                    ),
                    scopeTile(
                      color: AppColors.accentViolet,
                      title: '仅本池收藏（$poolName）',
                      subtitle: '紫色星标：只在本池置顶，不影响其他池与全部页',
                      value: poolOnly,
                      onTap: () {
                        controller.togglePoolFavoriteNode(poolId, node.id);
                        showSkySnackBar(
                          context,
                          controller.isPoolFavoriteNode(poolId, node.id)
                              ? '${node.name} 已收藏到本池并置顶'
                              : '${node.name} 已取消本池收藏',
                        );
                      },
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Center(
                      child: TextButton(
                        style: TextButton.styleFrom(
                            minimumSize: const Size(0, 44)),
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(
                          context.tr('完成'),
                          style: AppText.of(context)
                              .body(context.palette.textSecondary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

/// The one rich node row used by 代理 → 全部 / 分组， 策略 → 出口池
/// and the rule editor's manual-node picker: flag badge, bold
/// two-line name, favorite scope chip, protocol + latency capsule,
/// favorite star pinned to the top-left corner, violet highlight
/// when selected.
class NodePickerRow extends StatelessWidget {
  const NodePickerRow({
    super.key,
    required this.node,
    required this.selected,
    required this.onTap,
    this.favoriteScope,
    this.onFavoriteTap,
    this.onNodeMenu,
    this.detourName,
    this.otherPoolNames = const <String>[],
  });

  final ExitNode node;
  final bool selected;
  final VoidCallback onTap;
  final FavoriteScope? favoriteScope;
  final VoidCallback? onFavoriteTap;

  /// ⋯ / long-press menu (proxy page); hidden when null.
  final VoidCallback? onNodeMenu;

  /// Upstream （链式） node name shown on the protocol line.
  final String? detourName;

  /// Other pools whose current exit is this node (全部页 chips).
  final List<String> otherPoolNames;

  @override
  Widget build(BuildContext context) {
    final Widget row = Semantics(
      button: node.isSelectableExit,
      selected: selected && node.isSelectableExit,
      child: Material(
        color: selected && node.isSelectableExit
            ? AppColors.accentViolet.withValues(alpha: 0.10)
            : context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: InkWell(
          onTap: node.isInfo
              ? () => showSkySnackBar(context, '这是订阅信息节点（${node.name}），不能设为出口')
              : node.isUnsupported
                  ? () => showSkySnackBar(
                      context, '「${node.name}」是 xhttp 传输，当前内核不支持，已排除出出口池')
                  : onTap,
          onLongPress: node.isInfo ? null : onNodeMenu,
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s14, vertical: AppSpacing.s10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              border: Border.all(
                color: selected
                    ? AppColors.accentViolet.withValues(alpha: 0.45)
                    : context.palette.border,
              ),
            ),
            child: Row(
              children: <Widget>[
                RegionBadge(code: node.regionCode, size: AppSpacing.iconTile),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Text(
                        node.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.of(context).body().copyWith(
                              fontSize: AppType.title,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Wrap(
                        spacing: AppSpacing.s6,
                        runSpacing: AppSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          if (!node.isInfo &&
                              favoriteScope != null &&
                              favoriteScope != FavoriteScope.none)
                            TagChip(
                              label: nodeFavoriteScopeLabel(favoriteScope!),
                              color: favoriteScope == FavoriteScope.poolOnly
                                  ? AppColors.accentViolet
                                  : context.palette.warning,
                            ),
                          for (final String poolName in otherPoolNames)
                            TagChip(
                              label: context.pick(
                                '$poolName 当前',
                                '$poolName current',
                              ),
                              color: AppColors.accentBlue,
                            ),
                          if (node.isInfo || node.isUnsupported)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s6,
                                vertical: AppSpacing.s1,
                              ),
                              decoration: BoxDecoration(
                                color: context.palette.warning
                                    .withValues(alpha: 0.14),
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                                border: Border.all(
                                  color: context.palette.warning
                                      .withValues(alpha: 0.45),
                                ),
                              ),
                              child: Text(
                                context.tr(node.isInfo ? '信息' : 'xhttp 不支持'),
                                style: TextStyle(
                                  color: context.palette.warning,
                                  fontSize: AppType.label,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          Text(
                            node.isInfo
                                ? context.tr('订阅信息 · 不是可用出口')
                                : node.isUnsupported
                                    ? context.tr('xhttp 传输 · 内核不支持 · 已排除出出口池')
                                    : '${node.protocol}'
                                        '${detourName == null ? '' : ' · 经 $detourName 中转'}',
                            style: AppText.of(context)
                                .bodySmall()
                                .copyWith(fontSize: AppType.bodyCompact),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s9,
                                vertical: AppSpacing.xs),
                            decoration: BoxDecoration(
                              color: context.palette.surfaceMuted,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(
                              node.isInfo
                                  ? context.tr('信息')
                                  : node.latencyLabel,
                              style: AppText.of(context).mono(
                                size: 11.5,
                                color: node.isInfo || node.latencyMs <= 0
                                    ? context.palette.textMuted
                                    : context.palette.textPrimary,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (!node.isInfo && onNodeMenu != null)
                  IconButton(
                    tooltip: context.tr('节点操作'),
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.more_vert,
                      size: 20,
                      color: context.palette.textMuted,
                    ),
                    onPressed: onNodeMenu,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (node.isInfo || node.isUnsupported) {
      return Opacity(opacity: 0.62, child: row);
    }
    if (favoriteScope == null) return row;
    // Star badge pinned to the card's top-left corner (overlay,
    // so it never squeezes the name): gold = 全局收藏， violet =
    // 仅本池收藏， gold with a violet dot = both, outline = none.
    final Color starColor = switch (favoriteScope!) {
      FavoriteScope.poolOnly => AppColors.accentViolet,
      FavoriteScope.global || FavoriteScope.both => context.palette.warning,
      FavoriteScope.none => context.palette.textMuted,
    };
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        row,
        Positioned(
          left: -16,
          top: -16,
          child: Tooltip(
            message: favoriteScope == FavoriteScope.none
                ? context.tr('收藏（选作用域）')
                : '${context.tr(nodeFavoriteScopeLabel(favoriteScope!))} · '
                    '${context.pick('点按改作用域', 'tap to change scope')}',
            child: Semantics(
              button: true,
              label: context.tr('收藏（选作用域）'),
              child: Material(
                color: AppColors.transparent,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onFavoriteTap,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Material(
                        color: context.palette.surface,
                        shape: CircleBorder(
                          side: BorderSide(color: context.palette.border),
                        ),
                        elevation: 1,
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Stack(
                            alignment: Alignment.center,
                            children: <Widget>[
                              Icon(
                                favoriteScope == FavoriteScope.none
                                    ? Icons.star_border
                                    : Icons.star,
                                size: 15,
                                color: starColor,
                              ),
                              if (favoriteScope == FavoriteScope.both)
                                Positioned(
                                  right: 2,
                                  bottom: 2,
                                  child: Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: AppColors.accentViolet,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Single-choice node picker with the same search / sort /
/// favorite pinning / rich rows as the pool expansion panel.
/// Used by the rule editor's 手动指定节点； selection is reported
/// through [onSelected] and never writes the pool itself.
class NodePickerList extends StatefulWidget {
  const NodePickerList({
    super.key,
    required this.nodes,
    required this.selectedId,
    required this.onSelected,
    this.controller,
    this.poolId,
    this.poolName = '',
    this.maxHeight = 320,
  });

  final List<ExitNode> nodes;
  final String? selectedId;
  final ValueChanged<String> onSelected;

  /// Shared store for favorites + per-pool sort; optional in
  /// tests / embeds (favorites hidden, sort stays local).
  final AppController? controller;

  /// Pool the nodes belong to: favorite scope + persisted sort.
  final String? poolId;
  final String poolName;
  final double maxHeight;

  @override
  State<NodePickerList> createState() => _NodePickerListState();
}

class _NodePickerListState extends State<NodePickerList> {
  static const int _pageSize = 60;
  String _query = '';
  int _cap = _pageSize;
  String _localSortMode = '延迟';
  final TextEditingController _queryController = TextEditingController();

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  String get _sortMode => (widget.controller != null && widget.poolId != null)
      ? widget.controller!.poolSortMode(widget.poolId!)
      : _localSortMode;

  FavoriteScope? _scopeOf(ExitNode node) {
    final AppController? controller = widget.controller;
    if (controller == null) return null;
    if (widget.poolId != null) {
      return controller.favoriteScopeOf(widget.poolId!, node.id);
    }
    return controller.isFavoriteNode(node.id)
        ? FavoriteScope.global
        : FavoriteScope.none;
  }

  void _openSortDrawer() {
    showFilterDrawer(
      context,
      title: '组内排序',
      footerNote: context.pick(
        '收藏节点始终置顶（全局收藏在仅本池收藏之前），排序只决定同层顺序。',
        'Favorites always stay pinned (global before pool-only); '
            'sort only orders within each layer.',
      ),
      sections: (BuildContext sheetContext) => <Widget>[
        StatefulBuilder(
          builder: (BuildContext context, StateSetter sheetSetState) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final String mode in const <String>['延迟', '名称', '地区'])
                  DrawerOptionTile(
                    label: context.tr(mode),
                    selected: _sortMode == mode,
                    onTap: () {
                      if (widget.controller != null && widget.poolId != null) {
                        widget.controller!
                            .setPoolSortMode(widget.poolId!, mode);
                      } else {
                        _localSortMode = mode;
                      }
                      sheetSetState(() {});
                      setState(() {});
                    },
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _onFavoriteTap(ExitNode node) async {
    final AppController? controller = widget.controller;
    if (controller == null) return;
    if (widget.poolId == null) {
      controller.toggleFavoriteNode(node.id);
      showSkySnackBar(
        context,
        controller.isFavoriteNode(node.id)
            ? '${node.name} 已全局收藏，全部池置顶'
            : '${node.name} 已取消全局收藏',
      );
      setState(() {});
      return;
    }
    await showNodeFavoriteScopeMenu(
      context,
      controller: controller,
      poolId: widget.poolId!,
      poolName: widget.poolName,
      node: node,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final List<ExitNode> members = filterSortPickerNodes(
      widget.nodes,
      query: _query,
      sortMode: _sortMode,
      favoriteScopeOf: widget.controller == null
          ? null
          : (ExitNode n) => _scopeOf(n) ?? FavoriteScope.none,
    );
    final int shown = members.length < _cap ? members.length : _cap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _queryController,
                onChanged: (String v) => setState(() {
                  _query = v;
                  _cap = _pageSize;
                }),
                style: AppText.of(context).body(),
                decoration: skyInputDecoration(
                  context,
                  label: context.tr('搜索节点'),
                  hint: context.tr('名称、地区、协议或订阅'),
                  icon: Icons.search,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            SummaryCapsule(
              label: '${context.tr(_sortMode)} ★',
              icon: Icons.swap_vert,
              emphasised: _sortMode != '延迟',
              onTap: _openSortDrawer,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        if (members.isEmpty)
          Text(
            context.pick('没有匹配的节点', 'No matching nodes'),
            style: AppText.of(context).caption(),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            child: ListView.builder(
              shrinkWrap: true,
              // Room for the favorite star overlay at row corners.
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md, AppSpacing.md, AppSpacing.xs, AppSpacing.xs),
              itemCount: shown + (shown < members.length ? 1 : 0),
              itemBuilder: (BuildContext context, int i) {
                if (i >= shown) {
                  return Center(
                    child: TextButton.icon(
                      onPressed: () => setState(() => _cap += _pageSize),
                      style:
                          TextButton.styleFrom(minimumSize: const Size(0, 44)),
                      icon: const Icon(Icons.expand_more, size: 18),
                      label: Text(context.pick(
                        '显示更多（已显示 $shown / ${members.length}）',
                        'Show more ($shown / ${members.length} shown)',
                      )),
                    ),
                  );
                }
                final ExitNode node = members[i];
                return Padding(
                  padding: EdgeInsets.only(
                      bottom: i == shown - 1 ? 0 : AppSpacing.sm),
                  child: NodePickerRow(
                    node: node,
                    selected: node.id == widget.selectedId,
                    favoriteScope: _scopeOf(node),
                    onFavoriteTap: () => _onFavoriteTap(node),
                    onTap: () => widget.onSelected(node.id),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
