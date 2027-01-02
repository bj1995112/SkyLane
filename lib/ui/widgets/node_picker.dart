import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart' show PoolProbeSummary;
import '../../app/l10n.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show LatencyLabels, NodeLatency;
import '../../data/node_view.dart' show latencyScore;
import '../mock_data.dart';
import 'card_system.dart';
import 'common_widgets.dart';
import 'exit_node_tile.dart';
import 'locate_current.dart';
import 'card_style_picker.dart';
import 'node_detail_sheet.dart';

/// Unsupported-node wording: [ExitNode.isUnsupported] covers both
/// xhttp transports and Tailscale endpoints, but they are different
/// reasons and must never share the xhttp label. `node_view` labels
/// Tailscale endpoints with protocol `Tailscale`, which is how the
/// row tells them apart without a model change.
bool isTailscaleExitNode(ExitNode node) => node.protocol == 'Tailscale';

String unsupportedNodeChipLabel(ExitNode node) =>
    isTailscaleExitNode(node) ? 'Tailscale 不支持' : 'xhttp 不支持';

String unsupportedNodeDetailLabel(ExitNode node) => isTailscaleExitNode(node)
    ? 'Tailscale 端点 · 内核未包含该组件 · 已排除出出口池'
    : 'xhttp 传输 · 内核不支持 · 已排除出出口池';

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

/// Re-read every node's latency from the shared store, keeping
/// the caller's snapshot for everything else (name / region /
/// protocol). Selector sheets are built once from a snapshot;
/// without this a sweep landing while the sheet is open never
/// shows until it is reopened.
List<ExitNode> refreshExitNodeLatencies(
  List<ExitNode> nodes,
  AppController? controller,
) {
  if (controller == null) return nodes;
  return <ExitNode>[
    for (final ExitNode node in nodes)
      if (node.isInfo || node.isUnsupported)
        node
      else
        switch (controller.latencyOf(node.id)) {
          // No shared record: keep the caller's snapshot (it may
          // carry a measurement the store never took); a record
          // appearing later still refreshes live via revision.
          null => node,
          final NodeLatency latency when latency.ok => node.copyWith(
              latencyMs: latency.latencyMs!,
              score: latencyScore(latency.latencyMs),
              latencyLabel: '${latency.latencyMs} ms',
            ),
          final NodeLatency latency => node.copyWith(
              latencyMs: 0,
              score: 0,
              latencyLabel: latency.failureLabel ?? LatencyLabels.untested,
            ),
        },
  ];
}

/// Result line for one manual 测速本池 sweep, shared by every
/// selector carrying the button: coverage, fastest member, and
/// which path measured （经代理 urltest / TCP 建连 / 两者）.
String poolProbeSummaryMessage(
  PoolProbeSummary summary, {
  required String poolName,
  String? fastestName,
  bool english = false,
}) {
  if (summary.total == 0) {
    return english ? 'No members to test in $poolName' : '「$poolName」暂无成员可测速';
  }
  final String path = summary.viaUrltest && summary.viaTcp
      ? (english ? 'proxy urltest + TCP' : '经代理 urltest + TCP 建连')
      : summary.viaUrltest
          ? (english ? 'proxy urltest delay' : '经代理 urltest 延迟')
          : (english ? 'TCP connect delay' : 'TCP 建连延迟');
  final String unsupported = summary.unsupported > 0
      ? (english
          ? ', ${summary.unsupported} UDP not measurable'
          : '，${summary.unsupported} 个 UDP 协议测不了')
      : '';
  // Members neither measured nor unsupported were not covered by
  // this sweep; naming them keeps the denominator honest instead
  // of reading as if the whole pool was tested.
  final int unmeasured = summary.total - summary.measured - summary.unsupported;
  final String unmeasuredLabel = unmeasured > 0
      ? (english ? ', $unmeasured not covered' : '，$unmeasured 个未覆盖')
      : '';
  if (summary.ok == 0) {
    return english
        ? '$poolName tested: none of ${summary.measured} reachable$unsupported$unmeasuredLabel ($path)'
        : '「$poolName」测速完成：可测的 ${summary.measured} 个${summary.viaUrltest ? '均未测通（超时/无报告）' : '均未连通'}$unsupported$unmeasuredLabel（$path）';
  }
  final String fastest = fastestName == null || summary.fastestMs == null
      ? ''
      : (english
          ? ', fastest $fastestName · ${summary.fastestMs} ms'
          : '，最快 $fastestName · ${summary.fastestMs} ms');
  return english
      ? '$poolName tested: ${summary.ok}/${summary.measured} reachable$fastest$unsupported$unmeasuredLabel ($path)'
      : '「$poolName」测速完成：${summary.ok}/${summary.measured} 连通$fastest$unsupported$unmeasuredLabel（$path）';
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

/// The one rich node row for every node-picking entrance （代理 →
/// 全部 / 未分组 / 分组展开， 策略 → 出口池 / 规则手动指定， 首页
/// 当前出口 / 其他路线 / 规则指定 / 测速全部， 链跳与上游， 代理链
/// 编辑多选， 池编辑成员勾选， 全局搜索定位）, rendered through
/// the one [SkyCardTemplate] （定版 2027-01-01): left the flag
/// badge, bold full-wrapping name and a summary hard-capped
/// at four fields （协议 / 延迟 / 来源； hop / other-pool
/// chips — capped, overflow counted — live in the attribute
/// row, favorite state only on the star); bottom bar
/// right-to-left — 「更多」 rightmost, then [removeAction],
/// then the favorite star (no ⓘ anywhere). Selected state is
/// stated exactly once, by a check: the entrance's own
/// checkbox ([leadingControl], 池编辑成员）, the hop chip
/// ([orderIndex], 代理链）, or a check badge on the flag —
/// never a 当前 text on every card and never an empty circle
/// propping up a bottom row. Expanding never moves the
/// bottom bar; region / source / tag details run full width
/// underneath. Entrances that need extra controls pass them
/// through [leadingControl] / [trailingControl] /
/// [orderIndex] / [removeAction] instead of forking the row.
class NodePickerRow extends StatefulWidget {
  const NodePickerRow({
    super.key,
    required this.node,
    required this.selected,
    required this.onTap,
    this.favoriteScope,
    this.onFavoriteTap,
    this.onNodeMenu,
    this.onDetailTap,
    this.detourName,
    this.otherPoolNames = const <String>[],
    this.leadingControl,
    this.trailingControl,
    this.orderIndex,
    this.extraDetail,
    this.removeAction,
  });

  final ExitNode node;
  final bool selected;
  final VoidCallback onTap;
  final FavoriteScope? favoriteScope;
  final VoidCallback? onFavoriteTap;

  /// 「更多」 menu (proxy page), in the rail's more slot; also
  /// the long-press action. Hidden when null and no
  /// [onDetailTap] either.
  final VoidCallback? onNodeMenu;

  /// Detail entry: the 「更多」 more slot when there is no menu
  /// (and long-press); no ⓘ button anywhere. Tapping the
  /// row itself always stays select-only.
  final VoidCallback? onDetailTap;

  /// Upstream （链式） node name shown on the protocol line.
  final String? detourName;

  /// Other pools whose current exit is this node (全部页 chips).
  final List<String> otherPoolNames;

  /// Extra control before the region badge （池编辑成员勾选框）.
  /// When present it is the selected-state statement, so the
  /// row adds no check badge of its own.
  final Widget? leadingControl;

  /// Extra inline control at the end of the summary line
  /// （池编辑手动单选）. Inline and compact, never a bottom
  /// row of its own: an unchecked circle must not prop the
  /// card taller than its neighbours.
  final Widget? trailingControl;

  /// 移出 entry inside the card's bottom bar, tight left of
  /// 「更多」 (the template's remove slot) — for pool members
  /// being excluded/restored without a button hanging
  /// outside the card. Null = no remove entry.
  final Widget? removeAction;

  /// 1-based position in an ordered multi-pick （代理链第 N 跳）;
  /// shown as a chip so order survives sorting / searching.
  final int? orderIndex;

  /// Legacy extra wording （池编辑的地区 · 来源）: no longer
  /// spliced into the summary protocol line — 地区 lives in
  /// the expanded detail and 来源 is its own summary field,
  /// so the same facts are never said twice. Kept so
  /// existing callers compile unchanged.
  final String? extraDetail;

  @override
  State<NodePickerRow> createState() => _NodePickerRowState();
}

class _NodePickerRowState extends State<NodePickerRow> {
  /// Collapsed by default: name + protocol/latency summary;
  /// the rail's expand capsule opens region/source/tag
  /// details full width below. Tapping the row itself still
  /// selects the node.
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ExitNode node = widget.node;
    final bool selected = widget.selected;
    final FavoriteScope? favoriteScope = widget.favoriteScope;
    final VoidCallback? onFavoriteTap = widget.onFavoriteTap;
    final VoidCallback? onNodeMenu = widget.onNodeMenu;
    final VoidCallback? onDetailTap = widget.onDetailTap;
    final String? detourName = widget.detourName;
    final List<String> otherPoolNames = widget.otherPoolNames;
    final Widget? leadingControl = widget.leadingControl;
    final Widget? trailingControl = widget.trailingControl;
    final int? orderIndex = widget.orderIndex;
    // 国旗去重：名称自带旗帜 emoji 时徽标已显示同一面旗，
    // 展示名去掉开头旗帜，避免一卡两旗。
    final String displayName = node.name.replaceFirst(
      RegExp(r'^[\u{1F1E6}-\u{1F1FF}]{2}\s*', unicode: true),
      '',
    );
    // Card style: global < 代理 scope < this node's slot.
    // Appearance paints the row shell; the info style gates
    // 协议 / 延迟 / 地区 / 状态 chips (name always shows);
    // the left/right gap follows the style's railGap.
    final ResolvedCardStyle? style = context.hasCardStyleProvider
        ? context.resolvedCardStyle(
            scope: CardStyleScope.proxy, slotId: 'node.${node.id}')
        : null;
    bool shows(CardInfoField field) =>
        style == null || style.fields.contains(field);

    // Attribute-row chips under the title （跳序 / 其他池
    // 当前 / 信息·不支持）; the summary below keeps
    // protocol / latency / source, nothing said twice.
    // 收藏只由右列星标表示（颜色+圆点分作用域，点按改），
    // 不再叠一枚收藏芯片重复状态。多池当前芯片封顶两枚，
    // 其余合并成一枚计数，完整名单进展开详情。
    const int maxOtherPoolChips = 2;
    final List<Widget> chips = <Widget>[
      if (orderIndex != null)
        TagChip(
          label: context.pick(
            '第 $orderIndex 跳',
            'Hop $orderIndex',
          ),
          color: AppColors.accentViolet,
        ),
      for (final String poolName in otherPoolNames.take(maxOtherPoolChips))
        TagChip(
          label: context.pick(
            '$poolName 当前',
            '$poolName current',
          ),
          color: AppColors.accentBlue,
        ),
      if (otherPoolNames.length > maxOtherPoolChips)
        TagChip(
          label: context.pick(
            '+${otherPoolNames.length - maxOtherPoolChips} 个池当前',
            '+${otherPoolNames.length - maxOtherPoolChips} more pools current',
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
            color: context.palette.warning.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: context.palette.warning.withValues(alpha: 0.45),
            ),
          ),
          child: Text(
            context.tr(node.isInfo ? '信息' : unsupportedNodeChipLabel(node)),
            style: TextStyle(
              color: context.palette.warning,
              fontSize: AppType.label,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
    ];
    final bool showProtocolText = node.isInfo ||
        node.isUnsupported ||
        (style == null || style.infoStyle == CardInfoStyle.detailed) &&
            shows(CardInfoField.protocol);
    final bool showLatencyCapsule =
        (node.isInfo || node.latencyLabel.isNotEmpty) &&
            (style == null ||
                style.infoStyle == CardInfoStyle.detailed ||
                node.isInfo ||
                node.isUnsupported) &&
            shows(CardInfoField.latency);
    // 信息版式跟随：简洁=一行文字，徽标=字段芯片，自定义=
    // 两列小格；详细保留上面的地区徽标+协议文字+延迟胶囊
    // 标准版式。徽标与详细字段相同但版式真不同。
    final bool showInfoView = style != null &&
        !node.isInfo &&
        !node.isUnsupported &&
        style.infoStyle != CardInfoStyle.detailed;

    // Selected state, stated once by a check: the entrance's
    // checkbox （池编辑成员） or hop chip （代理链） already says
    // it, so only entrances with neither get the check badge
    // on the flag. No 当前 summary text, no empty circle in
    // the bottom bar propping the card taller.
    final bool showSelectedCheck = selected &&
        node.isSelectableExit &&
        leadingControl == null &&
        orderIndex == null;
    final Widget? favoriteStar =
        !node.isInfo && !node.isUnsupported && favoriteScope != null
            ? _favoriteStarButton(context, favoriteScope, onFavoriteTap)
            : null;
    // 「更多」 more slot: the node menu where one exists (it
    // carries 查看详情）, otherwise the detail sheet
    // itself — the ⓘ replacement. Info nodes go straight
    // to their detail, as long-press always did.
    final VoidCallback? moreTap =
        node.isInfo ? onDetailTap : (onNodeMenu ?? onDetailTap);
    // 来源进摘要（节点字段归属：协议 / 延迟 / 来源，摘要
    // 硬封四字段；选中态由勾选表示，不占摘要字段）。
    // 地区 / 标签 / 中转 / 芯片封顶外的其余池当前名单
    // 进展开详情，不拼进摘要协议行、不与摘要重复。
    final String detailLine = <String>[
      if (node.regionName.isNotEmpty)
        node.city.isEmpty
            ? node.regionName
            : '${node.regionName} · ${node.city}',
      if (node.tags.isNotEmpty) node.tags.join(' · '),
      if (detourName != null && detourName.isNotEmpty)
        context.pick('经 $detourName 中转', 'Via $detourName'),
      if (otherPoolNames.length > 2)
        context.pick(
          '另有 ${otherPoolNames.length - 2} 个池当前：'
              '${otherPoolNames.skip(2).join('、')}',
          'Also current in ${otherPoolNames.length - 2} more pools: '
              '${otherPoolNames.skip(2).join(', ')}',
        ),
    ].join(' · ');

    final Widget row = Semantics(
      button: node.isSelectableExit,
      selected: selected && node.isSelectableExit,
      child: Material(
        color: selected && node.isSelectableExit
            ? AppColors.accentViolet.withValues(alpha: 0.10)
            : style != null
                ? AppColors.transparent
                : context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: InkWell(
          onTap: node.isInfo
              ? () => showSkySnackBar(context, '这是订阅信息节点（${node.name}），不能设为出口')
              : node.isUnsupported
                  ? () => showSkySnackBar(
                        context,
                        isTailscaleExitNode(node)
                            ? context.pick(
                                '「${node.name}」是 Tailscale 端点，当前内核构建未包含该组件，暂不支持，已排除出出口池',
                                '"${node.name}" is a Tailscale endpoint; this core build does not include that component, so it is excluded from exit pools',
                              )
                            : context.pick(
                                '「${node.name}」是 xhttp 传输，当前内核不支持，已排除出出口池',
                                '"${node.name}" uses xhttp transport, which the core does not support; it is excluded from exit pools',
                              ),
                      )
                  : widget.onTap,
          // Long-press: the More menu where one exists, otherwise
          // the detail sheet — info nodes included (their detail
          // explains they are subscription notices, not exits).
          onLongPress: node.isInfo ? onDetailTap : (onNodeMenu ?? onDetailTap),
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.rowHeight),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md, vertical: AppSpacing.s10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              border: Border.all(
                color: selected
                    ? AppColors.accentViolet.withValues(alpha: 0.45)
                    : style != null
                        ? AppColors.transparent
                        : context.palette.border,
              ),
            ),
            child: SkyCardSpecView(
              spec: SkyCardSpec(
              kind: CardKind.node,
              title: displayName,
              titleWidget: Text(
                displayName,
                softWrap: true,
                overflow: TextOverflow.visible,
                style: AppText.of(context).body().copyWith(
                      fontSize: AppType.title,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              leading: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (leadingControl != null) leadingControl,
                  Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      if (shows(CardInfoField.region) &&
                          style?.infoStyle != CardInfoStyle.custom)
                        RegionBadge(
                            code: node.regionCode, size: AppSpacing.iconTile)
                      else
                        const SizedBox(
                          width: AppSpacing.iconTile,
                          height: AppSpacing.iconTile,
                        ),
                      if (showSelectedCheck)
                        Positioned(
                          right: -5,
                          bottom: -5,
                          child: Container(
                            key: ValueKey<String>(
                                'node-selected-check-${node.id}'),
                            width: 17,
                            height: 17,
                            decoration: BoxDecoration(
                              color: AppColors.accentViolet,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: context.palette.surface,
                                width: 1.5,
                              ),
                            ),
                            child: const Icon(
                              Icons.check,
                              size: 11,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              attributes: chips,
              summary: <SkySummarySpec>[
                if (showProtocolText)
                  SkySummarySpec(
                    id: 'protocol',
                    field: CardInfoField.protocol,
                    widget: Text(
                    node.isInfo
                        ? context.tr('订阅信息 · 不是可用出口')
                        : node.isUnsupported
                            ? context.tr(unsupportedNodeDetailLabel(node))
                            // 协议字段只说协议；地区/中转进展开，
                            // 来源是摘要自己的字段。
                            : node.protocol,
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontSize: AppType.bodyCompact),
                    ),
                  ),
                if (showLatencyCapsule)
                  SkySummarySpec(
                    id: 'latency',
                    field: CardInfoField.latency,
                    widget: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s9, vertical: AppSpacing.xs),
                    decoration: BoxDecoration(
                      color: context.palette.surfaceMuted,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text(
                      node.isInfo ? context.tr('信息') : node.latencyLabel,
                      style: AppText.of(context).mono(
                        size: 11.5,
                        color: node.isInfo || node.latencyMs <= 0
                            ? context.palette.textMuted
                            : context.palette.textPrimary,
                        weight: FontWeight.w600,
                      ),
                    ),
                    ),
                  ),
                if (showInfoView)
                  SkySummarySpec(
                    id: 'info',
                    widget: CardInfoView(style: style, items: <CardInfoItem>[
                    CardInfoItem(
                      field: CardInfoField.protocol,
                      value: node.protocol,
                    ),
                    if (node.latencyLabel.isNotEmpty)
                      CardInfoItem(
                        field: CardInfoField.latency,
                        value: node.latencyLabel,
                      ),
                    ]),
                  ),
                // 来源与协议 / 延迟同为节点摘要字段（硬封
                // 四字段：协议 / 延迟 / 来源至多三字段，
                // 选中态由勾选表示、不写当前、不占字段）。
                if (!node.isInfo)
                  SkySummarySpec(
                    id: 'source',
                    widget: Text(
                    context.pick(
                      '来源 ${node.sourceName.isEmpty ? '手动添加' : node.sourceName}',
                      'Source ${node.sourceName.isEmpty ? 'Manual' : node.sourceName}',
                    ),
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontSize: AppType.bodyCompact),
                    ),
                  ),
                // 入口附加控件（池编辑手动单选）内联在摘要行
                // 末尾并压到行高：空圈不再单独撑起底部一排。
                if (trailingControl != null)
                  SkySummarySpec(
                    id: 'manualPick',
                    widget: SizedBox(
                    width: 32,
                    height: 32,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: trailingControl,
                    ),
                    ),
                  ),
              ],
              palette: style == null
                  ? null
                  : CardStyleEntryButton(
                      slotId: 'node.${node.id}',
                      slotLabel: displayName,
                      scope: CardStyleScope.proxy,
                      compact: true,
                    ),
              expanded: _expanded,
              onExpansionChanged: (bool value) =>
                  setState(() => _expanded = value),
              switches: <SkyControlSpec>[
                if (favoriteStar != null)
                  SkyControlSpec(
                      role: SkyCardRole.favorite, widget: favoriteStar),
              ],
              actions: <SkyControlSpec>[
                if (widget.removeAction != null)
                  SkyControlSpec(
                      role: SkyCardRole.remove,
                      widget: widget.removeAction!),
                if (moreTap != null)
                  SkyControlSpec(
                    role: SkyCardRole.more,
                    widget: SkyMoreActionsButton<void>(
                      key: ValueKey<String>('node-menu-${node.id}'),
                      tooltip: context.tr(onNodeMenu != null && !node.isInfo
                          ? '节点操作'
                          : '查看节点详情'),
                      onPressed: moreTap,
                    ),
                  ),
              ],
              gap: style?.railGap ?? CardCustomStyle.defaultRailGap,
              // 展开内容整宽在下：地区/标签/中转/其余池
              // 当前（摘要已说的协议/延迟/来源不重复，
              // 收藏只看星标，「更多」 在功能区不重复）。
              expansion: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(context.tr('内容'),
                      style: AppText.of(context)
                          .caption()
                          .copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    detailLine.isEmpty
                        ? context.pick('暂无地区/标签信息', 'No region/tag info')
                        : detailLine,
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontSize: AppType.bodyCompact),
                  ),
                ],
              ),
              ),
            ),
          ),
        ),
      ),
    );
    final Widget styledRow = style == null
        ? row
        : SkyCard(
            style: style,
            // 节点行高度随内容（展开详情/长名换行），与
            // 代理标准卡一致忽略固定高度；编辑器因此不
            // 给代理/节点层显示自适应高度死设置。
            ignoreFixedHeight: true,
            contentPadding: EdgeInsets.zero,
            child: row,
          );
    if (node.isInfo || node.isUnsupported) {
      return Opacity(opacity: 0.62, child: styledRow);
    }
    return styledRow;
  }

  /// Favorite star in the rail's status slot (no floating
  /// overlay to clip or cover the previous card): gold = 全局
  /// 收藏， violet = 仅本池收藏， gold with violet dot = both,
  /// outline = none. Compact 28dp wide, 44dp tall like the
  /// other rail controls.
  Widget _favoriteStarButton(
    BuildContext context,
    FavoriteScope favoriteScope,
    VoidCallback? onFavoriteTap,
  ) {
    final Color starColor = switch (favoriteScope) {
      FavoriteScope.poolOnly => AppColors.accentViolet,
      FavoriteScope.global || FavoriteScope.both => context.palette.warning,
      FavoriteScope.none => context.palette.textMuted,
    };
    return Tooltip(
      message: favoriteScope == FavoriteScope.none
          ? context.tr('收藏（选作用域）')
          : '${context.tr(nodeFavoriteScopeLabel(favoriteScope))} · '
              '${context.pick('点按改作用域', 'tap to change scope')}',
      child: Semantics(
        button: true,
        // 星标是收藏状态的唯一表示：语义标签带作用域，
        // 读屏也能分清全局/本池，不靠颜色猜。
        label: favoriteScope == FavoriteScope.none
            ? context.tr('收藏（选作用域）')
            : '${context.tr(nodeFavoriteScopeLabel(favoriteScope))}'
                ' · ${context.pick('点按改作用域', 'tap to change scope')}',
        child: Material(
          color: AppColors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            key: ValueKey<String>('node-favorite-${widget.node.id}'),
            customBorder: const CircleBorder(),
            onTap: onFavoriteTap,
            child: SizedBox(
              width: 28,
              height: 44,
              child: Center(
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Icon(
                      favoriteScope == FavoriteScope.none
                          ? Icons.star_border
                          : Icons.star,
                      size: 18,
                      color: starColor,
                    ),
                    if (favoriteScope == FavoriteScope.both)
                      const Positioned(
                        right: 0,
                        bottom: 0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppColors.accentViolet,
                            shape: BoxShape.circle,
                          ),
                          child: SizedBox(width: 7, height: 7),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// DIRECT / REJECT specification row, shared by every picker
/// that offers those sentinel exits （首页池 / 规则指定， 代理池
/// 展开面板， 策略规则编辑， 池编辑）: the same
/// [SkyCardTemplate] as the node rows beside it — label +
/// detail on the left, violet highlight when picked, and the
/// picked state stated once by a check beside the label (no
/// 已指定 text, no empty radio circle propping up a bottom
/// row on unpicked cards). One component so the sentinel
/// rows never drift from the node rows.
class SpecialNodePickerRow extends StatelessWidget {
  const SpecialNodePickerRow({
    super.key,
    required this.label,
    required this.detail,
    required this.picked,
    required this.onTap,
    this.rowKey,
  });

  final String label;
  final String detail;
  final bool picked;
  final VoidCallback onTap;

  /// Key for the tappable row itself (tests / finders); [key]
  /// stays on the widget.
  final Key? rowKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Semantics(
        button: true,
        selected: picked,
        child: Material(
          color: picked
              ? AppColors.accentViolet.withValues(alpha: 0.10)
              : context.palette.surface,
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          child: InkWell(
            key: rowKey,
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.innerCard),
                border: Border.all(
                  color: picked
                      ? AppColors.accentViolet.withValues(alpha: 0.45)
                      : context.palette.border,
                ),
              ),
              child: SkyCardTemplate(
                title: label,
                titleWidget: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        label,
                        softWrap: true,
                        overflow: TextOverflow.visible,
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (picked) ...<Widget>[
                      const SizedBox(width: AppSpacing.xs),
                      Container(
                        key: const ValueKey<String>('special-picked-check'),
                        width: 17,
                        height: 17,
                        decoration: const BoxDecoration(
                          color: AppColors.accentViolet,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.check,
                          size: 11,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ],
                ),
                summary: <Widget>[
                  Text(detail, style: AppText.of(context).bodySmall()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The one ◎ locate button shared by every node list （代理池展开
/// 面板 / 规则编辑手动指定节点）: crosshair icon + short label in a
/// violet-tinted capsule, 44dp tall, label wraps instead of
/// shrinking at large text scales. [label] arrives already
/// localised （定位当前 / 定位已选）. The two labels are kept by
/// scope — 定位当前 finds the pool's current exit, 定位已选 finds
/// the node designated in this picker — and [hint] states that
/// scope the same way everywhere (tooltip + semantics), so the
/// short label never has to carry the explanation alone.
class LocateCurrentButton extends StatelessWidget {
  const LocateCurrentButton({
    super.key,
    required this.label,
    required this.onTap,
    this.hint,
  });

  final String label;
  final VoidCallback? onTap;

  /// Scope explanation, already localised; null = label only.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    final Color fg =
        enabled ? AppColors.accentViolet : context.palette.textMuted;
    final Widget button = Semantics(
      button: true,
      enabled: enabled,
      label: label,
      hint: hint,
      child: Material(
        color: AppColors.accentViolet.withValues(alpha: enabled ? 0.12 : 0.05),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, maxWidth: 168),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(
                color: AppColors.accentViolet
                    .withValues(alpha: enabled ? 0.55 : 0.25),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.my_location_outlined, size: 17, color: fg),
                const SizedBox(width: AppSpacing.s5),
                Flexible(
                  child: Text(
                    label,
                    style: AppText.of(context)
                        .bodySmall(fg)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (hint == null || hint!.isEmpty) return button;
    return Tooltip(message: hint!, child: button);
  }
}

/// Top banner naming the currently designated / current node, so
/// opening a long node list never hides which node is already
/// chosen: ◎ badge + [title] + node name (wraps in full) +
/// [subtitle] （地区 · 协议 · 延迟 / 当前依据）, with the shared
/// [LocateCurrentButton] on the right. A null [node] shows
/// [emptyText] instead （尚未指定 / 直连 / 拦截 / 暂无成员） and the
/// button stays tappable so the caller can explain why there is
/// nothing to locate. All copy arrives already localised.
class CurrentNodeBanner extends StatelessWidget {
  const CurrentNodeBanner({
    super.key,
    required this.title,
    required this.node,
    required this.emptyText,
    required this.locateLabel,
    required this.onLocate,
    this.subtitle,
    this.locateButtonKey,
    this.locateHint,
  });

  final String title;
  final ExitNode? node;
  final String emptyText;
  final String? subtitle;
  final String locateLabel;
  final VoidCallback? onLocate;
  final Key? locateButtonKey;

  /// Scope explanation for the locate button (see
  /// [LocateCurrentButton.hint]); already localised.
  final String? locateHint;

  @override
  Widget build(BuildContext context) {
    final ExitNode? current = node;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: AppColors.accentViolet.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(
          color: AppColors.accentViolet.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AppColors.accentViolet.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.my_location_outlined,
              size: 18,
              color: AppColors.accentViolet,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: AppText.of(context).caption().copyWith(
                        color: AppColors.accentViolet,
                        fontWeight: FontWeight.w700,
                      ),
                ),
                Text(
                  current?.name ?? emptyText,
                  softWrap: true,
                  overflow: TextOverflow.visible,
                  style: AppText.of(context).body().copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(
                    subtitle!,
                    softWrap: true,
                    overflow: TextOverflow.visible,
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontSize: AppType.bodyCompact),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          LocateCurrentButton(
            key: locateButtonKey,
            label: locateLabel,
            hint: locateHint,
            onTap: onLocate,
          ),
        ],
      ),
    );
  }
}

/// Node picker with the same search / sort / favorite pinning /
/// rich rows as the pool expansion panel — the one template for
/// every single-choice entrance (rule editor 手动指定， 首页池 /
/// 规则指定 / 测速全部， 链跳前置节点） and, with [selectedOrder]
/// + [onToggleSelected], ordered multi-choice （代理链编辑点选
/// 添加跳）. Selection is reported through callbacks and never
/// writes the pool itself.
///
/// Opening it never hides the existing pick in a long list: a
/// [CurrentNodeBanner] at the top names the designated node, the
/// bounded list opens already scrolled to the selected row (only
/// the inner list moves — the surrounding sheet stays put), and
/// the shared ◎ button re-locates it on demand, clearing a search
/// that hides it. Same banner + button design as the pool
/// expansion panel.
class NodePickerList extends StatefulWidget {
  const NodePickerList({
    super.key,
    required this.nodes,
    required this.selectedId,
    this.onSelected,
    this.controller,
    this.poolId,
    this.poolName = '',
    this.maxHeight = 320,
    this.currentTitle,
    this.locateLabel,
    this.detourNameOf,
    this.onProbePool,
    this.probePoolNote,
    this.selectedOrder,
    this.onToggleSelected,
    this.bannerSubtitle,
    this.onNodeDetail,
    this.onConfigChanged,
  });

  final List<ExitNode> nodes;
  final String? selectedId;

  /// Single-choice callback; null in multi-pick mode.
  final ValueChanged<String>? onSelected;

  /// Shared store for favorites + per-pool sort; optional in
  /// tests / embeds (favorites hidden, sort stays local).
  final AppController? controller;

  /// Pool the nodes belong to: favorite scope + persisted sort.
  final String? poolId;
  final String poolName;
  final double maxHeight;

  /// Banner title / locate label overrides (already localised);
  /// default 当前指定 / 定位已选.
  final String? currentTitle;
  final String? locateLabel;

  /// Front-node （经 X 中转） name per node, shown on the row's
  /// protocol line so a node that already dials through another
  /// node says so wherever it can be picked.
  final String? Function(ExitNode node)? detourNameOf;

  /// Explicit 测速本池 action for manual / rule-designated
  /// selectors (which never auto-probe): shown as a button at
  /// the top with [probePoolNote] explaining that. Returns an
  /// optional result message for the snackbar. Null hides it.
  final Future<String?> Function()? onProbePool;
  final String? probePoolNote;

  /// Ordered multi-pick mode （代理链跳序）: non-null switches the
  /// list from single-choice [selectedId] / [onSelected] to
  /// toggling ids in this order; rows show 第 N 跳 chips and the
  /// banner names the current order. [onToggleSelected] receives
  /// each tap; the caller owns the order list.
  final List<String>? selectedOrder;
  final ValueChanged<String>? onToggleSelected;

  /// Banner subtitle override (already localised), e.g. the
  /// chain hop order; default derives from the selected node.
  final String? bannerSubtitle;

  /// 「更多」 detail override per row. Default (null): when [controller]
  /// is present every row opens the shared node detail sheet
  /// (detail + manual edit / copy-as-manual), so every entrance
  /// built on this list gets 查看节点详情 without extra wiring;
  /// without a controller there is no stored record to show and
  /// the button stays hidden.
  final ValueChanged<ExitNode>? onNodeDetail;

  /// Forwarded to the detail sheet so an edit/copy can nudge the
  /// engine (the controller notify already reloads it).
  final VoidCallback? onConfigChanged;

  bool get isMulti => selectedOrder != null;

  @override
  State<NodePickerList> createState() => _NodePickerListState();
}

class _NodePickerListState extends State<NodePickerList> {
  static const int _pageSize = 60;

  /// Selected rows above this index are already visible in the
  /// bounded viewport on open, so auto-locate leaves the list at
  /// the top instead of jumping for nothing.
  static const int _autoLocateThreshold = 4;

  /// Rough row extent (row + spacing) used only to land near a
  /// deep selected row before the exact refinement pass measures
  /// the built row.
  static const double _rowExtentEstimate = 95; // standard-template row

  String _query = '';
  int _cap = _pageSize;
  String _localSortMode = '延迟';
  final TextEditingController _queryController = TextEditingController();
  late final ScrollController _scrollController;
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  final GlobalKey _listKey = GlobalKey();
  String? _highlightId;
  Timer? _highlightTimer;

  /// Live copy of [NodePickerList.nodes] with latencies re-read
  /// from the shared store whenever its revision moves, so a
  /// sweep landing while this selector is open shows in place
  /// instead of freezing at the open-time snapshot.
  late List<ExitNode> _liveNodes;
  int _seenLatencyRevision = -1;
  bool _probingPool = false;

  @override
  void initState() {
    super.initState();
    _liveNodes = refreshExitNodeLatencies(widget.nodes, widget.controller);
    _seenLatencyRevision = widget.controller?.latencyRevision ?? -1;
    widget.controller?.addListener(_onControllerChanged);
    // Open already scrolled to the designated row: seed the
    // inner list's offset from its sorted index (expanding the
    // paging cap so the row exists), then refine exactly after
    // the first frame. No outer sheet scroll is touched.
    final int index = _sortedMembers('').indexWhere(
      (ExitNode n) => n.id == _effectiveSelectedId,
    );
    double initialOffset = 0;
    if (index >= _autoLocateThreshold) {
      if (_cap <= index) _cap = index + 1;
      initialOffset = (index * _rowExtentEstimate - widget.maxHeight * 0.33)
          .clamp(0, double.infinity)
          .toDouble();
      _highlightId = _effectiveSelectedId;
      _armHighlightTimer();
    }
    _scrollController = ScrollController(initialScrollOffset: initialOffset);
    if (index >= _autoLocateThreshold) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _locateSelected(automatic: true, instant: true);
      });
    }
  }

  void _onControllerChanged() {
    final AppController? controller = widget.controller;
    if (controller == null || !mounted) return;
    if (controller.latencyRevision == _seenLatencyRevision) return;
    _seenLatencyRevision = controller.latencyRevision;
    setState(() {
      _liveNodes = refreshExitNodeLatencies(_liveNodes, controller);
    });
  }

  @override
  void didUpdateWidget(NodePickerList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller?.removeListener(_onControllerChanged);
      widget.controller?.addListener(_onControllerChanged);
      _seenLatencyRevision = widget.controller?.latencyRevision ?? -1;
    }
    if (!identical(widget.nodes, oldWidget.nodes)) {
      _liveNodes = refreshExitNodeLatencies(widget.nodes, widget.controller);
    }
    // Switching the bound pool in the rule editor re-designates
    // that pool's node: reset the search and locate the new pick.
    // A plain selection change (the user just tapped a row) never
    // scrolls — they are already looking at it.
    if (widget.poolId != oldWidget.poolId) {
      _query = '';
      _queryController.clear();
      _cap = _pageSize;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _locateSelected(automatic: true, instant: true);
      });
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onControllerChanged);
    _highlightTimer?.cancel();
    _scrollController.dispose();
    _queryController.dispose();
    super.dispose();
  }

  GlobalKey _rowKey(String nodeId) =>
      _rowKeys.putIfAbsent(nodeId, () => GlobalKey());

  String? get _effectiveSelectedId => widget.isMulti
      ? (widget.selectedOrder!.isEmpty ? null : widget.selectedOrder!.first)
      : widget.selectedId;

  ExitNode? get _selectedNode {
    for (final ExitNode node in _liveNodes) {
      if (node.id == _effectiveSelectedId) return node;
    }
    return null;
  }

  List<ExitNode> _sortedMembers(String query) => filterSortPickerNodes(
        _liveNodes,
        query: query,
        sortMode: _sortMode,
        favoriteScopeOf: widget.controller == null
            ? null
            : (ExitNode n) => _scopeOf(n) ?? FavoriteScope.none,
      );

  void _armHighlightTimer() {
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightId = null);
    });
  }

  /// ◎ 定位已选 (and the open-time auto-locate): expand paging to
  /// the selected row, scroll only the inner list so the row sits
  /// in its upper third, and glow it. A search hiding the row is
  /// cleared (and said so on a manual tap); no pick / a pick
  /// outside this list explains instead of locating a stand-in.
  Future<void> _locateSelected({
    bool automatic = false,
    bool instant = false,
  }) async {
    final String? selectedId = _effectiveSelectedId;
    if (selectedId == null || selectedId.isEmpty) {
      if (!automatic) {
        showSkySnackBar(
          context,
          context.pick('尚未指定节点，先在下方列表里选一个',
              'No node designated yet; pick one below first'),
        );
      }
      return;
    }
    List<ExitNode> members = _sortedMembers(_query);
    int index = members.indexWhere((ExitNode n) => n.id == selectedId);
    bool clearedSearch = false;
    if (index < 0 && _query.isNotEmpty) {
      _query = '';
      _queryController.clear();
      clearedSearch = true;
      members = _sortedMembers('');
      index = members.indexWhere((ExitNode n) => n.id == selectedId);
    }
    if (index < 0) {
      if (clearedSearch && mounted) setState(() {});
      if (!automatic && mounted) {
        showSkySnackBar(
          context,
          context.pick('已选节点不在本列表中（可能已被移出出口池）',
              'The designated node is not in this list'),
        );
      }
      return;
    }
    if (automatic && index < _autoLocateThreshold) {
      if (clearedSearch && mounted) setState(() {});
      return;
    }
    setState(() {
      if (_cap <= index) _cap = index + 1;
      _highlightId = selectedId;
    });
    _armHighlightTimer();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await _scrollListToRow(selectedId, index, instant: instant);
    if (!mounted) return;
    if (clearedSearch && !automatic) {
      showSkySnackBar(
        context,
        context.pick('已清除搜索并定位已选节点',
            'Cleared the search and located the designated node'),
      );
    }
  }

  /// Scroll the inner list (never an ancestor sheet/page) so the
  /// row at [index] sits in the upper third of the list viewport.
  /// Deep rows are not built yet, so first land near the estimated
  /// offset, then measure the built row and refine.
  Future<void> _scrollListToRow(
    String nodeId,
    int index, {
    required bool instant,
  }) async {
    if (!_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    double clampOffset(double value) =>
        value.clamp(0, position.maxScrollExtent).toDouble();
    Future<void> moveTo(double target) async {
      final double clamped = clampOffset(target);
      if (instant ||
          context.reduceMotion ||
          (clamped - _scrollController.offset).abs() > widget.maxHeight) {
        _scrollController.jumpTo(clamped);
      } else {
        await _scrollController.animateTo(
          clamped,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
    }

    if (_rowKey(nodeId).currentContext == null) {
      await moveTo(index * _rowExtentEstimate - widget.maxHeight * 0.33);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      // Estimate can miss by more than the cache extent on
      // tall template rows: step through the list until the
      // row builds (down first, then back up), then refine.
      for (int step = 0;
          step < 40 && _rowKey(nodeId).currentContext == null;
          step++) {
        final double next = _scrollController.offset +
            (step < 20 ? widget.maxHeight * 0.8 : -widget.maxHeight * 0.8);
        if (next < 0 && step >= 20) break;
        await moveTo(next);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
    }
    for (int attempt = 0; attempt < 6; attempt++) {
      final BuildContext? rowContext = _rowKey(nodeId).currentContext;
      final BuildContext? listContext = _listKey.currentContext;
      if (rowContext == null || listContext == null) return;
      final RenderObject? rowObject = rowContext.findRenderObject();
      final RenderObject? listObject = listContext.findRenderObject();
      if (rowObject is! RenderBox || listObject is! RenderBox) return;
      final double delta = (rowObject.localToGlobal(Offset.zero).dy -
              listObject.localToGlobal(Offset.zero).dy) -
          listObject.size.height * 0.33;
      if (delta.abs() < 1) return;
      await moveTo(_scrollController.offset + delta);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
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
      title: '池内排序',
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

  Future<void> _probePool() async {
    final Future<String?> Function()? action = widget.onProbePool;
    if (action == null || _probingPool) return;
    setState(() => _probingPool = true);
    String? message;
    try {
      message = await action();
    } catch (e) {
      message =
          mounted ? context.pick('测速失败：$e', 'Speed test failed: $e') : null;
    }
    if (!mounted) return;
    setState(() => _probingPool = false);
    if (message != null && message.isNotEmpty) {
      showSkySnackBar(context, message);
    }
  }

  Widget _probePoolHeader(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Semantics(
          button: true,
          enabled: !_probingPool,
          label: context.tr('测速本池'),
          child: Material(
            color: AppColors.accentViolet.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: InkWell(
              key: const ValueKey<String>('node-picker-probe-pool'),
              onTap: _probingPool ? null : _probePool,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: AppColors.accentViolet.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (_probingPool)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      const Icon(Icons.bolt_outlined,
                          size: 17, color: AppColors.accentViolet),
                    const SizedBox(width: AppSpacing.s5),
                    Text(
                      _probingPool
                          ? context.pick('测速中…', 'Testing…')
                          : context.tr('测速本池'),
                      style: AppText.of(context)
                          .bodySmall(AppColors.accentViolet)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.probePoolNote != null) ...<Widget>[
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              widget.probePoolNote!,
              style: AppText.of(context).caption(),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<ExitNode> members = _sortedMembers(_query);
    final int shown = members.length < _cap ? members.length : _cap;
    final ExitNode? selected = _selectedNode;
    final bool hasPick =
        _effectiveSelectedId != null && _effectiveSelectedId!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (widget.onProbePool != null) ...<Widget>[
          _probePoolHeader(context),
          const SizedBox(height: AppSpacing.sm),
        ],
        // Top banner: the designated node is readable before
        // scrolling anywhere, with the shared ◎ locate button.
        CurrentNodeBanner(
          key: const ValueKey<String>('node-picker-current-banner'),
          title: widget.currentTitle ??
              context.pick('当前指定', 'Currently designated'),
          node: selected,
          emptyText: hasPick
              ? context.pick('已选节点不在本列表中', 'Designated node not in this list')
              : context.pick('尚未指定节点', 'No node designated yet'),
          subtitle: widget.bannerSubtitle ??
              (selected == null
                  ? null
                  : '${selected.regionName} · ${selected.protocol} · '
                      '${selected.latencyLabel}'),
          locateLabel:
              widget.locateLabel ?? context.pick('定位已选', 'Locate pick'),
          locateHint: widget.locateLabel == null
              ? context.pick(
                  '在本列表里找到已指定的节点', 'Find the designated node in this list')
              : context.pick(
                  '在本列表里找到上方横幅所指的节点', 'Find the node named above in this list'),
          locateButtonKey: const ValueKey<String>('node-picker-locate'),
          onLocate: () => _locateSelected(),
        ),
        const SizedBox(height: AppSpacing.sm),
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
              key: _listKey,
              controller: _scrollController,
              shrinkWrap: true,
              // Wider cache so a deep selected row is built (and
              // measurable) right after the estimate jump.
              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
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
                final int orderIndex = widget.isMulti
                    ? widget.selectedOrder!.indexOf(node.id)
                    : -1;
                return Padding(
                  padding: EdgeInsets.only(
                      bottom: i == shown - 1 ? 0 : AppSpacing.sm),
                  child: LocateGlow(
                    key: _rowKey(node.id),
                    highlighted: _highlightId == node.id,
                    child: NodePickerRow(
                      node: node,
                      selected: widget.isMulti
                          ? orderIndex >= 0
                          : node.id == widget.selectedId,
                      orderIndex: orderIndex >= 0 ? orderIndex + 1 : null,
                      favoriteScope: _scopeOf(node),
                      detourName: widget.detourNameOf?.call(node),
                      onFavoriteTap: () => _onFavoriteTap(node),
                      onDetailTap: widget.onNodeDetail != null
                          ? () => widget.onNodeDetail!(node)
                          : widget.controller == null
                              ? null
                              : () => showNodeDetailSheet(
                                    context,
                                    controller: widget.controller!,
                                    node: node,
                                    onConfigChanged: widget.onConfigChanged,
                                  ),
                      onTap: () => widget.isMulti
                          ? widget.onToggleSelected?.call(node.id)
                          : widget.onSelected?.call(node.id),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
