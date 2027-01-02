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
import 'node_template.dart';
import 'card_style_picker.dart';
import 'node_detail_sheet.dart';
import 'scroll_card.dart';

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
              n.city.contains(q) ||
              n.regionCode.toLowerCase().contains(q) ||
              n.protocol.toLowerCase().contains(q) ||
              n.sourceName.contains(q),
        )
        .toList();
  }
  int byMode(ExitNode a, ExitNode b) => switch (sortMode) {
        // 延迟评分 （全部页默认）: score first, latency breaks ties.
        '延迟评分' => b.score != a.score
            ? b.score.compareTo(a.score)
            : (a.latencyMs <= 0 ? 1 << 30 : a.latencyMs).compareTo(
                b.latencyMs <= 0 ? 1 << 30 : b.latencyMs,
              ),
        '名称' => a.name.compareTo(b.name),
        '地区' =>
          '${a.regionName}${a.name}'.compareTo('${b.regionName}${b.name}'),
        _ => (a.latencyMs <= 0 ? 1 << 30 : a.latencyMs).compareTo(
            b.latencyMs <= 0 ? 1 << 30 : b.latencyMs,
          ),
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
            controller.favoriteScopeOf(poolId, node.id),
          );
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
                          minimumSize: const Size(0, 44),
                        ),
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

/// Node scroll queue （定版 2027-01-02): 协议 → 延迟 → 来源
/// → 所属池当前， same order on every entrance. 所属池当前
/// states where this node is the current exit: this
/// entrance's [currentLabel] first, else the other pools
/// whose current it is, else an honest 无. Info/unsupported
/// nodes say so on the protocol line instead of a fake
/// protocol. Default scrolling on, like every card.
List<ScrollInfoLine> nodeScrollInfoLines(
  BuildContext context, {
  required ExitNode node,
  required bool selected,
  String? currentLabel,
  List<String> otherPoolNames = const <String>[],
}) {
  final String poolCurrent = currentLabel ??
      (otherPoolNames.isNotEmpty
          ? context.pick(
              '${otherPoolNames.join('、')} 当前',
              'Current in ${otherPoolNames.join(', ')}',
            )
          : selected
              ? context.pick('本入口已选中', 'Selected here')
              : context.pick('无', 'None'));
  return <ScrollInfoLine>[
    ScrollInfoLine(
      label: context.pick('协议', 'Protocol'),
      value: node.isInfo
          ? context.tr('订阅信息 · 不是可用出口')
          : node.isUnsupported
              ? context.tr(unsupportedNodeDetailLabel(node))
              : node.protocol,
      tone: node.isInfo || node.isUnsupported
          ? ScrollInfoTone.warning
          : ScrollInfoTone.neutral,
      key: 'protocol',
    ),
    ScrollInfoLine(
      label: context.pick('延迟', 'Latency'),
      value: node.isInfo
          ? context.tr('信息')
          : node.latencyLabel.isEmpty
              ? context.pick('未测速', 'Not probed')
              : node.latencyLabel,
      tone: !node.isInfo &&
              node.latencyMs <= 0 &&
              node.latencyLabel.isNotEmpty &&
              node.latencyLabel != '未测速'
          ? ScrollInfoTone.danger
          : ScrollInfoTone.neutral,
      key: 'latency',
    ),
    ScrollInfoLine(
      label: context.pick('来源', 'Source'),
      value: node.sourceName.isEmpty
          ? context.pick('手动添加', 'Manual')
          : node.sourceName,
      key: 'source',
    ),
    ScrollInfoLine(
      label: context.pick('所属池当前', 'Pool current'),
      value: poolCurrent,
      key: 'pool-current',
    ),
  ];
}

/// The one rich node row for every node-picking entrance （代理 →
/// 全部 / 未分组 / 分组展开， 策略 → 出口池 / 规则手动指定， 首页
/// 当前出口 / 其他路线 / 规则指定 / 测速全部， 链跳与上游， 代理链
/// 编辑多选， 池编辑成员勾选， 全局搜索定位）, rendered through
/// the one [SkyCardTemplate] （滚动卡定版 2027-01-02):
/// flag badge + bold full-wrapping name 左， 调色板/展开
/// 右， attribute chips 紧接标题满排换行 (hop / other-pool
/// chips capped, overflow counted; favorite state only on
/// the star), summary hard-capped at four facts （协议 /
/// 延迟 / 来源）, 状态只说一次；下区历史/开关/更多
/// 同一行横排（收藏/拖拽图标控件除外按钮只文字）
/// — 「更多」最右下， then [removeAction]
/// (no ⓘ anywhere). Selected state is stated exactly
/// once, by a check: the entrance's own checkbox
/// ([memberChecked], 池编辑成员）, the hop chip
/// ([orderIndex], 代理链）, or a check badge on the flag —
/// never a 当前 text on every card and never an empty
/// circle propping the card taller. Expanding flows
/// buttons from the expand position down; region / source
/// / tag details run full width in the text flow. There
/// are no generic widget slots: membership
/// is the typed [memberChecked] checkbox, order is
/// [orderIndex], removal is [removeAction] — entrances state
/// what they mean instead of injecting arbitrary controls.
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
    this.memberChecked,
    this.memberCheckAllowsAnyNode = false,
    this.onMemberCheckedChanged,
    this.memberCheckKey,
    this.currentLabel,
    this.orderIndex,
    this.removeAction,
    this.primaryAction,
    this.tapExpands = false,
  });

  final ExitNode node;
  final bool selected;
  final VoidCallback onTap;
  final FavoriteScope? favoriteScope;
  final VoidCallback? onFavoriteTap;

  /// 「更多」 menu (proxy page), in the template's more slot
  /// （最右下）; also
  /// the long-press action. Hidden when null and no
  /// [onDetailTap] either.
  final VoidCallback? onNodeMenu;

  /// Detail entry: the 「更多」 more slot when there is no menu
  /// (and long-press); no ⓘ button anywhere. Row tap
  /// meaning is the entrance's: check toggle (edit /
  /// batch), expand (browse), pick (single / ordered).
  final VoidCallback? onDetailTap;

  /// Upstream （链式） node name shown on the protocol line.
  final String? detourName;

  /// Other pools whose current exit is this node (全部页 chips).
  final List<String> otherPoolNames;

  /// Pool-membership checkbox state （池编辑成员勾选）: non-null
  /// renders the one standard checkbox overlaid on the
  /// region badge's bottom-right corner (no separate column,
  /// title starts right after the badge) and is the
  /// membership statement, so the row adds no check badge
  /// of its own. Null = no checkbox (browse / single /
  /// ordered entrances). This typed pair replaces the old
  /// generic leading/trailing widget slots.
  final bool? memberChecked;

  /// Batch-delete checks may target info / unsupported nodes
  /// too; pool membership checks stay selectable-only.
  final bool memberCheckAllowsAnyNode;
  final ValueChanged<bool>? onMemberCheckedChanged;

  /// Key for the membership checkbox itself (tests /
  /// finders); defaults to `node-member-check-<id>`.
  final Key? memberCheckKey;

  /// Text label stating this row is the current exit
  /// （当前选中 / 兜底池当前 / 该池当前）, shown as an attribute
  /// chip when [selected]. The unified template passes it
  /// only on the current row: the state is said once, in
  /// words — the flag check badge is suppressed whenever a
  /// label is present (no small dot / circle standing in
  /// for the wording). Null keeps the legacy check badge
  /// for entrances that have not moved to the template.
  final String? currentLabel;

  /// 移出 entry in the template's remove slot, tight left
  /// of 「更多」 in the below-text right-to-left flow — for
  /// pool members
  /// being excluded/restored without a button hanging
  /// outside the card. Null = no remove entry.
  final Widget? removeAction;

  /// 1-based position in an ordered multi-pick （代理链第 N 跳）;
  /// shown as a chip so order survives sorting / searching.
  final int? orderIndex;

  /// Explicit text-only main action in the template's
  /// primary slot （设为当前 / 设为落位）, same bottom row as
  /// favorite / 更多. Null = no button (already current,
  /// unchecked in edit, batch / single / ordered).
  final Widget? primaryAction;

  /// Browse （全部节点）: tapping the card body only
  /// expands / collapses; setting the current exit is the
  /// explicit [primaryAction] button, never a row tap.
  /// Edit / batch taps toggle the check and single /
  /// ordered taps pick, all through [onTap] as before.
  final bool tapExpands;

  @override
  State<NodePickerRow> createState() => _NodePickerRowState();
}

class _NodePickerRowState extends State<NodePickerRow> {
  /// Collapsed by default: name + protocol/latency summary;
  /// the expand capsule （标题右） opens region/source/tag
  /// details full width in the text flow. In browse the
  /// row tap toggles the same expansion.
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
    // 三区排布由模板定死，页面不传间距。
    final ResolvedCardStyle? style = context.hasCardStyleProvider
        ? context.resolvedCardStyle(
            scope: CardStyleScope.proxy,
            slotId: 'node.${node.id}',
          )
        : null;
    bool shows(CardInfoField field) =>
        style == null || style.fields.contains(field);

    // Attribute-row chips under the title （跳序 / 其他池
    // 当前 / 信息·不支持）; the summary below keeps
    // protocol / latency / source, nothing said twice.
    // 收藏只由右侧星标表示（颜色+圆点分作用域，点按改），
    // 不再叠一枚收藏芯片重复状态。多池当前芯片封顶两枚，
    // 其余合并成一枚计数，完整名单进展开详情。
    const int maxOtherPoolChips = 2;
    final List<Widget> chips = <Widget>[
      // 当前选中带字标签：状态只说一次，不用小圆点/勾徽标代替。
      if (selected && widget.currentLabel != null)
        TagChip(
          key: ValueKey<String>('node-current-label-${node.id}'),
          label: widget.currentLabel!,
          color: AppColors.accentViolet,
        ),
      if (orderIndex != null)
        TagChip(
          label: context.pick('第 $orderIndex 跳', 'Hop $orderIndex'),
          color: AppColors.accentViolet,
        ),
      for (final String poolName in otherPoolNames.take(maxOtherPoolChips))
        TagChip(
          label: context.pick('$poolName 当前', '$poolName current'),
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
    // propping the card taller.
    final bool showSelectedCheck = selected &&
        node.isSelectableExit &&
        widget.memberChecked == null &&
        orderIndex == null &&
        widget.currentLabel == null;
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
          onTap: widget.tapExpands
              ? () => setState(() => _expanded = !_expanded)
              : widget.memberCheckAllowsAnyNode
                  ? widget.onTap
                  : node.isInfo
                      ? () => showSkySnackBar(
                          context, '这是订阅信息节点（${node.name}），不能设为出口')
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
              horizontal: AppSpacing.md,
              vertical: AppSpacing.s10,
            ),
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
            child: SkyCardTemplate(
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
              // 编辑态勾选框叠国旗块右下角，不单独占列：
              // leading 布局宽恒为国旗 32，标题紧跟国旗后
              // 起始，与浏览态一致；点整个国旗块（40×40
              // 热区，溢出不占布局）切换勾选。
              leading: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  if (shows(CardInfoField.region) &&
                      style?.infoStyle != CardInfoStyle.custom)
                    RegionBadge(
                      code: node.regionCode,
                      size: AppSpacing.iconTile,
                    )
                  else
                    const SizedBox(
                      width: AppSpacing.iconTile,
                      height: AppSpacing.iconTile,
                    ),
                  if (widget.memberChecked != null)
                    Positioned(
                      left: -4,
                      top: -4,
                      width: 40,
                      height: 40,
                      child: GestureDetector(
                        key: ValueKey<String>(
                          'node-member-flag-${node.id}',
                        ),
                        behavior: HitTestBehavior.opaque,
                        onTap: (node.isSelectableExit ||
                                    widget.memberCheckAllowsAnyNode) &&
                                widget.onMemberCheckedChanged != null
                            ? () => widget.onMemberCheckedChanged!(
                                  !widget.memberChecked!,
                                )
                            : null,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  if (widget.memberChecked != null)
                    Positioned(
                      right: -4,
                      bottom: -4,
                      width: 20,
                      height: 20,
                      child: Container(
                        decoration: BoxDecoration(
                          color: context.palette.surface,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Checkbox(
                          key: widget.memberCheckKey ??
                              ValueKey<String>(
                                'node-member-check-${node.id}',
                              ),
                          value: (node.isSelectableExit ||
                                  widget.memberCheckAllowsAnyNode) &&
                              widget.memberChecked!,
                          visualDensity: const VisualDensity(
                            horizontal: -4,
                            vertical: -4,
                          ),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          onChanged: (node.isSelectableExit ||
                                      widget.memberCheckAllowsAnyNode) &&
                                  widget.onMemberCheckedChanged != null
                              ? (bool? v) =>
                                  widget.onMemberCheckedChanged!(v ?? false)
                              : null,
                        ),
                      ),
                    ),
                  if (showSelectedCheck)
                    Positioned(
                      right: -5,
                      bottom: -5,
                      child: Container(
                        key: ValueKey<String>(
                          'node-selected-check-${node.id}',
                        ),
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
              attributeRow: chips.isEmpty
                  ? null
                  // 属性左边缘对齐卡内容左边缘、换行仍
                  // 左对齐，不自带缩进/居中/右对齐。
                  : Wrap(
                      alignment: WrapAlignment.start,
                      spacing: AppSpacing.s6,
                      runSpacing: AppSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: chips,
                    ),
              // 信息行：协议/延迟/来源/所属池当前；
              // summary 保留作模板回退。节点卡无历史
              // （历史按池记），不占位。
              infoLines: nodeScrollInfoLines(
                context,
                node: node,
                selected: selected,
                currentLabel: widget.currentLabel,
                otherPoolNames: otherPoolNames,
              ),
              summary: <Widget>[
                if (showProtocolText)
                  Text(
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
                if (showLatencyCapsule)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s9,
                      vertical: AppSpacing.xs,
                    ),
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
                if (showInfoView)
                  CardInfoView(
                    style: style,
                    items: <CardInfoItem>[
                      CardInfoItem(
                        field: CardInfoField.protocol,
                        value: node.protocol,
                      ),
                      if (node.latencyLabel.isNotEmpty)
                        CardInfoItem(
                          field: CardInfoField.latency,
                          value: node.latencyLabel,
                        ),
                    ],
                  ),
                // 来源与协议 / 延迟同为节点摘要字段（硬封
                // 四字段：协议 / 延迟 / 来源至多三字段，
                // 选中态由勾选表示、不写当前、不占字段）。
                if (!node.isInfo)
                  Text(
                    context.pick(
                      '来源 ${node.sourceName.isEmpty ? '手动添加' : node.sourceName}',
                      'Source ${node.sourceName.isEmpty ? 'Manual' : node.sourceName}',
                    ),
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontSize: AppType.bodyCompact),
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
              favoriteAction: favoriteStar,
              primaryAction: widget.primaryAction,
              // 移出进模板槽位，下区同行横排紧贴「更多」左边（模板
              // remove 槽位右往左排第二），不在卡外悬着。
              removeAction: widget.removeAction,
              moreAction: moreTap == null
                  ? null
                  : SkyMoreActionsButton<void>(
                      key: ValueKey<String>('node-menu-${node.id}'),
                      tooltip: context.tr(
                        onNodeMenu != null && !node.isInfo ? '节点操作' : '查看节点详情',
                      ),
                      onPressed: moreTap,
                    ),
              // 展开内容整宽在下：地区/标签/中转/其余池
              // 当前（摘要已说的协议/延迟/来源不重复，
              // 收藏只看星标，「更多」槽位不重复）。
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    context.tr('内容'),
                    style: AppText.of(context)
                        .caption()
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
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

  /// Favorite star (icon control) in the right-side switch
  /// area (no floating overlay to clip or cover the
  /// previous card): gold = 全局收藏， violet = 仅本池收藏，
  /// gold with violet dot = both, outline = none. Compact
  /// 28dp wide, 44dp tall like the other slot controls.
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
              width: 32,
              height: 32,
              child: Center(
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Icon(
                      favoriteScope == FavoriteScope.none
                          ? Icons.star_border
                          : Icons.star,
                      size: 20,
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
    this.primaryAction,
    this.currentLabel,
  });

  final String label;
  final String detail;
  final bool picked;
  final VoidCallback onTap;

  /// Key for the tappable row itself (tests / finders); [key]
  /// stays on the widget.
  final Key? rowKey;

  /// Explicit text-only main action （设为当前 / 设为落位）
  /// in the template primary slot; null when already
  /// current / landing or not checked in.
  final Widget? primaryAction;

  /// Current / landing chip label, shown as an attribute
  /// chip like node rows; null = not current.
  final String? currentLabel;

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
                horizontal: AppSpacing.s14,
                vertical: AppSpacing.sm,
              ),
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
                attributeRow: currentLabel == null
                    ? null
                    : Wrap(
                        alignment: WrapAlignment.start,
                        children: <Widget>[
                          TagChip(
                            key: const ValueKey<String>(
                              'special-current-label',
                            ),
                            label: currentLabel!,
                            color: AppColors.accentViolet,
                          ),
                        ],
                      ),
                summary: <Widget>[
                  Text(detail, style: AppText.of(context).bodySmall()),
                ],
                primaryAction: primaryAction,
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
                color: AppColors.accentViolet.withValues(
                  alpha: enabled ? 0.55 : 0.25,
                ),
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
/// [emptyText] instead （尚未指定 / 直连 / 拦截 / 暂无成员）. A null
/// [onLocate] hides the button entirely (the unified node
/// template carries its own ◎ locate capsule, so its banner
/// must not show a second, dead locate entry). All copy
/// arrives already localised.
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
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w700),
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
          if (onLocate != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            LocateCurrentButton(
              key: locateButtonKey,
              label: locateLabel,
              hint: locateHint,
              onTap: onLocate,
            ),
          ],
        ],
      ),
    );
  }
}

/// Compatibility shell over the one unified node template
/// ([NodeTemplate]): every single-choice entrance （规则手动
/// 指定 / 首页默认出口与测速选节点 / 代理链前置节点） maps to
/// [NodeTemplateMode.single] and ordered multi-choice （代理链
/// 跳序） to [NodeTemplateMode.ordered]. Search, filtering,
/// sorting, grouping, favorite pinning and ◎ locate are the
/// template's — this shell owns no list/search/sort/locate
/// implementation of its own, it only maps the existing
/// caller parameters onto the template and keeps the
/// designated-node banner as the template header, live
/// latency refresh, favorite-scope handling and the default
/// node-detail sheet. Selection is reported through
/// callbacks and never writes the pool itself.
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

  /// Shared store for favorites + per-pool sort + live
  /// latencies; optional in tests / embeds (favorites hidden,
  /// sort starts at 延迟）.
  final AppController? controller;

  /// Pool the nodes belong to: favorite scope + the sort the
  /// template opens with. Changing it remounts the template
  /// (search/filter state resets for the new pool).
  final String? poolId;
  final String poolName;

  /// List-area height budget; the template's banner / filter
  /// bar / search row sit above it, so the shell's total
  /// height is this plus that chrome.
  final double maxHeight;

  /// Banner title override (already localised); default
  /// 当前指定. In single mode it also labels the designated
  /// row （默认出口 / 当前前置节点 / …).
  final String? currentTitle;

  /// Retained for caller compatibility: locating is the
  /// template's ◎ capsule now, so no separate locate button
  /// (and no label for one) is rendered by this shell.
  final String? locateLabel;

  /// Front-node （经 X 中转） name per node, shown in the row
  /// expansion so a node that already dials through another
  /// node says so wherever it can be picked.
  final String? Function(ExitNode node)? detourNameOf;

  /// Explicit 测速本池 action for manual / rule-designated
  /// selectors (which never auto-probe): the template's probe
  /// entry, labelled 测速本池, with [probePoolNote] under the
  /// banner explaining that. Returns an optional result
  /// message for the snackbar. Null hides it.
  final Future<String?> Function()? onProbePool;
  final String? probePoolNote;

  /// Ordered multi-pick mode （代理链跳序）: non-null switches
  /// the template to [NodeTemplateMode.ordered], toggling ids
  /// in this order; rows show 第 N 跳 chips and the banner
  /// names the current order. [onToggleSelected] receives
  /// each tap; the caller owns the order list.
  final List<String>? selectedOrder;
  final ValueChanged<String>? onToggleSelected;

  /// Banner subtitle override (already localised), e.g. the
  /// chain hop order; default derives from the selected node.
  final String? bannerSubtitle;

  /// 「更多」 detail override per row. Default (null): when
  /// [controller] is present every row opens the shared node
  /// detail sheet (detail + manual edit / copy-as-manual), so
  /// every entrance built on this shell gets 查看节点详情
  /// without extra wiring; without a controller there is no
  /// stored record to show and the button stays hidden.
  final ValueChanged<ExitNode>? onNodeDetail;

  /// Forwarded to the detail sheet so an edit/copy can nudge
  /// the engine (the controller notify already reloads it).
  final VoidCallback? onConfigChanged;

  bool get isMulti => selectedOrder != null;

  @override
  State<NodePickerList> createState() => _NodePickerListState();
}

class _NodePickerListState extends State<NodePickerList> {
  /// Live copy of [NodePickerList.nodes] with latencies
  /// re-read from the shared store whenever its revision
  /// moves, so a sweep landing while this selector is open
  /// shows in place instead of freezing at the open-time
  /// snapshot. The template renders this list verbatim.
  late List<ExitNode> _liveNodes;
  int _seenLatencyRevision = -1;

  @override
  void initState() {
    super.initState();
    _liveNodes = refreshExitNodeLatencies(widget.nodes, widget.controller);
    _seenLatencyRevision = widget.controller?.latencyRevision ?? -1;
    widget.controller?.addListener(_onControllerChanged);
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
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onControllerChanged);
    super.dispose();
  }

  String? get _effectiveSelectedId => widget.isMulti
      ? (widget.selectedOrder!.isEmpty ? null : widget.selectedOrder!.first)
      : widget.selectedId;

  ExitNode? get _selectedNode {
    for (final ExitNode node in _liveNodes) {
      if (node.id == _effectiveSelectedId) return node;
    }
    return null;
  }

  /// The sort the template opens with: the pool's persisted
  /// sort when bound to a pool, else 延迟 (this shell's old
  /// local default). Sort changes inside the template are
  /// display state there and are not persisted back.
  NodeSortMode get _initialSort {
    final String label = (widget.controller != null && widget.poolId != null)
        ? widget.controller!.poolSortMode(widget.poolId!)
        : '延迟';
    for (final NodeSortMode mode in NodeSortMode.values) {
      if (mode.label == label) return mode;
    }
    return NodeSortMode.latency;
  }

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
    final ExitNode? selected = _selectedNode;
    final bool hasPick =
        _effectiveSelectedId != null && _effectiveSelectedId!.isNotEmpty;
    // Banner as the template header: the designated node is
    // readable before scrolling anywhere. No locate button
    // here — the template's ◎ capsule is the one locate entry.
    final Widget header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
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
          onLocate: null,
        ),
        if (widget.probePoolNote != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(widget.probePoolNote!, style: AppText.of(context).caption()),
        ],
      ],
    );
    // maxHeight budgets the list area; banner + filter bar +
    // search (and the probe row / note when present) are the
    // chrome above it.
    final double chrome = 196 +
        (widget.onProbePool != null ? 56 : 0) +
        (widget.probePoolNote != null ? 36 : 0);
    return SizedBox(
      height: widget.maxHeight + chrome,
      child: NodeTemplate(
        // A new pool / mode is a new picker: remount so the
        // template's search/filter state never leaks across.
        key: ValueKey<String>(
          'node-picker-template-${widget.poolId ?? ''}-${widget.isMulti}',
        ),
        nodes: _liveNodes,
        mode:
            widget.isMulti ? NodeTemplateMode.ordered : NodeTemplateMode.single,
        currentNodeId: widget.isMulti ? null : widget.selectedId,
        currentLabel: widget.isMulti
            ? context.pick('首跳', 'First hop')
            : (widget.currentTitle ??
                context.pick('当前选中', 'Currently selected')),
        header: header,
        initialSort: _initialSort,
        selectedOrder: widget.selectedOrder ?? const <String>[],
        onToggleOrdered: widget.onToggleSelected,
        onNodeTap: widget.isMulti
            ? null
            : (ExitNode node) => widget.onSelected?.call(node.id),
        onProbe: widget.onProbePool,
        probeLabel: context.tr('测速本池'),
        favoriteScopeOf: widget.controller == null
            ? null
            : (ExitNode node) => _scopeOf(node) ?? FavoriteScope.none,
        onFavoriteTap: widget.controller == null ? null : _onFavoriteTap,
        detourNameOf: widget.detourNameOf,
        onDetailTap: widget.onNodeDetail ??
            (widget.controller == null
                ? null
                : (ExitNode node) => showNodeDetailSheet(
                      context,
                      controller: widget.controller!,
                      node: node,
                      onConfigChanged: widget.onConfigChanged,
                    )),
      ),
    );
  }
}
