/// The one unified node template shared by 全部节点浏览 and
/// 出口池编辑： directly apply one template plus conditions —
/// the two entrances differ only by the conditions they pass
/// and the slots they inject, never by a forked list.
///
/// Browse ([NodeTemplateMode.browse], 全部节点）:
///  * no pool attributes (the caller simply passes no
///    [NodeTemplate.header]), no checkboxes;
///  * tapping the card only expands / collapses; setting
///    the current exit is the explicit 「设为当前」 text
///    button in the bottom row (non-current rows only),
///    reported through [NodeTemplate.onNodeTap];
///
/// Batch delete ([NodeTemplateMode.batchDelete], 全部节点
/// 批量管理）: same checkbox visuals as edit, but an
/// independent caller-owned selection reported through
/// [NodeTemplate.onBatchSelectionChanged]. Conditions only
/// filter display (like browse) — they never re-check by
/// condition and never touch pool membership.
///  * tapping a condition only filters what is displayed;
///  * [NodeTemplate.currentNodeId] is the 兜底池 current exit,
///    stated once by a text label on its row;
///  * 测速 + 改测速链接 entries stay, injected as callbacks;
///  * a vertical icon capsule floats on the right of the
///    list: ◎ locate-current on top, ↓ jump-to-bottom below
///    (↑ back-to-top once at the bottom); hidden entirely
///    when the list is too short to scroll.
///
/// Edit ([NodeTemplateMode.edit], 进池）:
///  * pool attributes arrive through [NodeTemplate.header],
///    the save bar through [NodeTemplate.footer] — both owned
///    by the caller, rendered by the template in place;
///  * every node carries a checkbox; membership is exactly
///    the checked set (plus 直连/拦截 sentinels when checked);
///  * [NodeTemplate.currentNodeId] is this pool's current
///    exit / manual landing, same text label as browse;
///  * tapping card / flag / title only toggles the check;
///    re-designating current / landing is the explicit
///    [NodeTemplate.setCurrentLabel] text button on
///    checked non-current rows (sentinels included),
///    reported through [NodeTemplate.onCurrentChanged];
///  * last action decides the membership mode:
///    - tapping a filter condition re-checks by condition
///      (only hits stay checked). With the 自动加入新节点
///      switch on that is dynamic mode: the conditions are
///      saved ([NodeMembership.conditions]) so future
///      subscription nodes matching them join automatically.
///      With the switch off it only checks today's hits and
///      saves the checked set, no dynamic conditions;
///    - manually toggling any node (row, checkbox, group
///      checkbox, bulk action) switches to manual mode:
///      conditions are cleared, membership is exactly the
///      checked set, and a switch that was on is turned off
///      automatically and said out loud (snackbar + the
///      always-visible mode line);
///    - removing a condition via its × tag deletes that
///      condition and recomputes hits from the remaining
///      ones; removing the last one converts the current
///      checked set into a manual set unchanged.
///  * an existing dynamic pool opens with the switch on, a
///    manual pool with it off ([NodeTemplate.initialAutoJoin]
///    defaults from whether initial conditions exist).
///    Opening never recomputes the checked set — the first
///    condition action does.
///
/// Both modes share the full condition set: 显示范围
/// 全部/可用/收藏/未分组， 地区/来源/协议多选， 名称包含/排除，
/// 排除倍率， 直连/拦截入池 (edit only), 搜索显示， 排序
/// 延迟评分/延迟/名称/地区， 分组 按地区/按订阅， 隐藏已选，
/// 全选/反选/清空当前列表 + 分组勾选 (edit only), 定位当前.
/// The filter area collapses to one line by default; while
/// collapsed every active condition shows below it as a tag
/// whose × is always visible and removes that condition.
/// Node rows are the existing [NodePickerRow] （国旗/名称换行/
/// 协议/延迟/来源， expand for 地区/标签/中转， favorite star,
/// 「更多」); favorites pin to the top of their group and the
/// caption says exactly that. Status is stated once: the
/// current exit by its text label, membership by the
/// checkbox, favorite by the star — no small dots.
///
/// The template owns its list scroll area, so it needs a
/// bounded height (Expanded in a page, a fixed-height sheet).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../core/models.dart'
    show kDirectMemberId, kRejectMemberId, nodeNameMultiplier;
import '../../data/app_controller.dart' show FavoriteScope;
import '../mock_data.dart' show ExitNode;
import 'common_widgets.dart';
import 'locate_current.dart';
import 'node_picker.dart';

/// Every node-picking entrance uses this one template —
/// 全部节点浏览， 池编辑勾选， 单选 （规则手动指定 / 前置节点 /
/// 首页测速选节点 / 代理链换节点）, 有序多选 （代理链多跳） —
/// three selection ways over one shared shell: collapsed
/// filter with removable × tags, current-exit text label,
/// locate / jump-to-bottom capsule. Integration replaces
/// each entrance with this template; no second node-picker
/// UI remains.
///
/// browse: conditions filter display only, row tap
/// expands, 「设为当前」 button is the caller's action.
/// edit: checkboxes, last-action membership mode, row
/// tap toggles the check. single: one designated node
/// ([NodeTemplate.currentNodeId] + label), tap re-designates
/// through [NodeTemplate.onNodeTap]. ordered: caller-owned
/// order list with 第 N 跳 chips.
enum NodeTemplateMode { browse, edit, single, ordered, batchDelete }

/// 显示范围 condition.
enum NodeDisplayScope {
  all('全部'),
  usable('可用'),
  favorite('收藏'),
  ungrouped('未分组');

  const NodeDisplayScope(this.label);
  final String label;
}

/// 排序 condition; labels double as [filterSortPickerNodes]
/// sort modes so the shared sorter stays the one ordering.
enum NodeSortMode {
  latencyScore('延迟评分'),
  latency('延迟'),
  name('名称'),
  region('地区');

  const NodeSortMode(this.label);
  final String label;
}

/// 分组 condition.
enum NodeGroupMode {
  region('按地区'),
  subscription('按订阅');

  const NodeGroupMode(this.label);
  final String label;
}

/// How the checked set was produced — and therefore what
/// the caller must save. [dynamic]: save [NodeMembership]
/// conditions, future matching nodes join automatically.
/// [manual]: save the checked set only.
enum NodeMembershipMode { dynamic, manual }

/// The membership conditions （筛选条件）: everything that
/// decides which nodes a condition tap checks / a browse
/// filter shows. Search text, sort, grouping and 隐藏已选
/// are display state, deliberately not part of this value,
/// so saving it never persists a view preference as a
/// membership rule. Groups intersect (AND); values inside a
/// group union (OR) — same reading as the pool compiler's
/// dynamic conditions.
@immutable
class NodeFilterConditions {
  const NodeFilterConditions({
    this.scope = NodeDisplayScope.all,
    this.regions = const <String>{},
    this.sources = const <String>{},
    this.protocols = const <String>{},
    this.nameInclude = const <String>[],
    this.nameExclude = const <String>[],
    this.excludeMultiplierAbove,
    this.includeDirect = false,
    this.includeReject = false,
  });

  final NodeDisplayScope scope;

  /// Region codes (`JP`, `HK`, `--` for unknown).
  final Set<String> regions;

  /// Source keys from [NodeTemplate.sourceKeyOf] (default:
  /// the source name; pass subscription ids to tell apart
  /// same-named subscriptions).
  final Set<String> sources;

  /// Protocol labels as shown on the row (`VLESS`, …).
  final Set<String> protocols;

  /// 名称包含 keywords: any hit matches.
  final List<String> nameInclude;

  /// 名称排除 keywords: any hit excludes.
  final List<String> nameExclude;

  /// 排除倍率 > cap: nodes whose name multiplier exceeds
  /// this are out (no multiplier in the name counts as 1x,
  /// same as [nodeNameMultiplier] in the compiler).
  final double? excludeMultiplierAbove;

  /// 直连入池 / 拦截入池 (edit mode only).
  final bool includeDirect;
  final bool includeReject;

  bool get isEmpty =>
      scope == NodeDisplayScope.all &&
      regions.isEmpty &&
      sources.isEmpty &&
      protocols.isEmpty &&
      nameInclude.isEmpty &&
      nameExclude.isEmpty &&
      excludeMultiplierAbove == null &&
      !includeDirect &&
      !includeReject;

  bool get isNotEmpty => !isEmpty;

  NodeFilterConditions copyWith({
    NodeDisplayScope? scope,
    Set<String>? regions,
    Set<String>? sources,
    Set<String>? protocols,
    List<String>? nameInclude,
    List<String>? nameExclude,
    double? excludeMultiplierAbove,
    bool clearMultiplier = false,
    bool? includeDirect,
    bool? includeReject,
  }) {
    return NodeFilterConditions(
      scope: scope ?? this.scope,
      regions: regions ?? this.regions,
      sources: sources ?? this.sources,
      protocols: protocols ?? this.protocols,
      nameInclude: nameInclude ?? this.nameInclude,
      nameExclude: nameExclude ?? this.nameExclude,
      excludeMultiplierAbove: clearMultiplier
          ? null
          : (excludeMultiplierAbove ?? this.excludeMultiplierAbove),
      includeDirect: includeDirect ?? this.includeDirect,
      includeReject: includeReject ?? this.includeReject,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NodeFilterConditions &&
      other.scope == scope &&
      _setEquals(other.regions, regions) &&
      _setEquals(other.sources, sources) &&
      _setEquals(other.protocols, protocols) &&
      _listEquals(other.nameInclude, nameInclude) &&
      _listEquals(other.nameExclude, nameExclude) &&
      other.excludeMultiplierAbove == excludeMultiplierAbove &&
      other.includeDirect == includeDirect &&
      other.includeReject == includeReject;

  @override
  int get hashCode => Object.hash(
        scope,
        Object.hashAllUnordered(regions),
        Object.hashAllUnordered(sources),
        Object.hashAllUnordered(protocols),
        Object.hashAll(nameInclude),
        Object.hashAll(nameExclude),
        excludeMultiplierAbove,
        includeDirect,
        includeReject,
      );
}

bool _setEquals(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

bool _listEquals(List<String> a, List<String> b) =>
    a.length == b.length &&
    List<int>.generate(a.length, (int i) => i).every((int i) => a[i] == b[i]);

/// Whether [node] hits [conditions]. [isFavorite] /
/// [isUngrouped] feed the 收藏 / 未分组 scopes (the template
/// derives them from its callbacks; direct callers pass
/// their own). [sourceKey] is the node's source key as
/// [NodeTemplate.sourceKeyOf] would produce it. Info and
/// unsupported nodes never hit — they cannot be members.
bool nodeMatchesConditions(
  ExitNode node,
  NodeFilterConditions conditions, {
  bool isFavorite = false,
  bool isUngrouped = false,
  String? sourceKey,
}) {
  if (!node.isSelectableExit) return false;
  switch (conditions.scope) {
    case NodeDisplayScope.all:
      break;
    case NodeDisplayScope.usable:
      if (node.latencyMs <= 0) return false;
    case NodeDisplayScope.favorite:
      if (!isFavorite) return false;
    case NodeDisplayScope.ungrouped:
      if (!isUngrouped) return false;
  }
  if (conditions.regions.isNotEmpty &&
      !conditions.regions.contains(node.regionCode)) {
    return false;
  }
  if (conditions.sources.isNotEmpty &&
      !conditions.sources.contains(sourceKey ?? node.sourceName)) {
    return false;
  }
  if (conditions.protocols.isNotEmpty &&
      !conditions.protocols.contains(node.protocol)) {
    return false;
  }
  final String name = node.name.toLowerCase();
  final List<String> include = conditions.nameInclude
      .map((String k) => k.trim().toLowerCase())
      .where((String k) => k.isNotEmpty)
      .toList();
  if (include.isNotEmpty && !include.any(name.contains)) return false;
  if (conditions.nameExclude.any(
    (String k) => k.trim().isNotEmpty && name.contains(k.trim().toLowerCase()),
  )) {
    return false;
  }
  final double? cap = conditions.excludeMultiplierAbove;
  if (cap != null && (nodeNameMultiplier(node.name) ?? 1) > cap) {
    return false;
  }
  return true;
}

/// Edit-mode membership as the caller must save it, reported
/// on every change through [NodeTemplate.onMembershipChanged].
@immutable
class NodeMembership {
  const NodeMembership({
    required this.mode,
    required this.checkedIds,
    required this.conditions,
    required this.autoJoin,
  });

  /// Last action decides: condition tap with the switch on
  /// is [NodeMembershipMode.dynamic]; manual toggling (or a
  /// condition tap with the switch off) is manual.
  final NodeMembershipMode mode;

  /// Effective members right now. May contain
  /// [kDirectMemberId] / [kRejectMemberId] when 直连/拦截
  /// are checked in. Membership is exactly this set.
  final Set<String> checkedIds;

  /// Conditions to save for future auto-join. Non-empty
  /// only in dynamic mode; manual mode always reports
  /// empty conditions so a stale dynamic definition can
  /// never be saved by accident.
  final NodeFilterConditions conditions;

  /// The 自动加入新节点 switch state. [mode] is the
  /// authority for saving; the switch can be on with no
  /// conditions yet (manual set until a condition is tapped).
  final bool autoJoin;
}

/// The unified node template. See the library doc for the
/// browse/edit contract. Requires a bounded height.
class NodeTemplate extends StatefulWidget {
  const NodeTemplate({
    super.key,
    required this.nodes,
    this.mode = NodeTemplateMode.browse,
    this.currentNodeId,
    this.currentLabel = '当前选中',
    this.setCurrentLabel = '设为当前',
    this.header,
    this.footer,
    this.initialConditions = const NodeFilterConditions(),
    this.initialCheckedIds = const <String>{},
    this.initialAutoJoin,
    this.initialSort = NodeSortMode.latencyScore,
    this.initialGroup = NodeGroupMode.region,
    this.filtersInitiallyExpanded = false,
    this.onMembershipChanged,
    this.onConditionsChanged,
    this.onNodeTap,
    this.onCurrentChanged,
    this.selectedOrder = const <String>[],
    this.onToggleOrdered,
    this.batchSelectedIds = const <String>{},
    this.onBatchSelectionChanged,
    this.onProbe,
    this.probeLabel = '测速',
    this.onEditProbeUrl,
    this.favoriteScopeOf,
    this.onFavoriteTap,
    this.isUngrouped,
    this.detourNameOf,
    this.otherPoolNamesOf,
    this.onNodeMenu,
    this.onDetailTap,
    this.sourceKeyOf,
    this.sourceLabelOf,
  });

  final List<ExitNode> nodes;
  final NodeTemplateMode mode;

  /// Current exit: the 兜底池 exit in browse, this pool's
  /// exit in edit. May be [kDirectMemberId] /
  /// [kRejectMemberId] in edit. Its row carries
  /// [currentLabel] as a text chip — the one statement of
  /// the state, no dot.
  final String? currentNodeId;
  final String currentLabel;

  /// Bottom-row text button that explicitly designates a
  /// non-current row: 「设为当前」 (browse / manual pool) or
  /// 「设为落位」 (non-manual pool edit). The current /
  /// landing row shows [currentLabel] chip instead and no
  /// button; unchecked edit rows show no button either.
  final String setCurrentLabel;

  /// Caller-injected header: pool attributes in edit, the
  /// designated-node banner in single/ordered entrances.
  /// Browse passes null and no pool attribute is shown.
  final Widget? header;

  /// Save bar injected by the caller (edit), pinned below
  /// the list. The template never saves anything itself.
  final Widget? footer;

  /// Conditions the template opens with. In edit these are
  /// the pool's saved dynamic conditions; opening does not
  /// recompute the checked set from them.
  final NodeFilterConditions initialConditions;

  /// Checked members the template opens with (edit).
  /// Unknown ids are kept (a node temporarily gone after a
  /// subscription update revives instead of being dropped).
  final Set<String> initialCheckedIds;

  /// 自动加入新节点 switch initial state (edit). Null =
  /// on when [initialConditions] is non-empty (existing
  /// dynamic pool), off otherwise (manual pool).
  final bool? initialAutoJoin;

  final NodeSortMode initialSort;
  final NodeGroupMode initialGroup;

  /// Filter area opens expanded instead of the default
  /// one-line collapsed bar with active-condition tags.
  final bool filtersInitiallyExpanded;

  /// Edit: every membership change (condition tap, manual
  /// toggle, × removal, switch flip) with the mode the
  /// caller must save. Browse never calls this.
  final ValueChanged<NodeMembership>? onMembershipChanged;

  /// Both modes: the visible condition selection changed.
  /// Browse uses it to persist the display filter if it
  /// wants; edit callers should save from
  /// [onMembershipChanged] instead (this also fires for
  /// transient conditions that must not be saved).
  final ValueChanged<NodeFilterConditions>? onConditionsChanged;

  /// Browse 「设为当前」 button (pin as 兜底池 exit) and
  /// single row-tap pick （规则手动指定 / 前置节点 / 测速选
  /// 节点 / 链换节点）. Browse row taps only expand and
  /// never call this; edit / batch row taps toggle the
  /// check and never call this; ordered taps go through
  /// [onToggleOrdered].
  final ValueChanged<ExitNode>? onNodeTap;

  /// Edit only: the explicit [setCurrentLabel] button on a
  /// checked non-current row (sentinels included)
  /// re-designates it as the pool's 当前选中 / 手动落位
  /// without changing membership. Row / flag / title taps
  /// only toggle the check. The caller keeps this in
  /// editor-local state until save — nothing is persisted
  /// by the tap itself. Null hides the button.
  final ValueChanged<String>? onCurrentChanged;

  /// ordered: selected ids in order, owned by the caller
  /// （代理链跳序）. Rows show 第 N 跳 chips; locate targets
  /// [currentNodeId] or, when null, the first in order.
  final List<String> selectedOrder;

  /// ordered row tap: toggle this id in the caller's
  /// order list (append when absent, remove when present).
  final ValueChanged<String>? onToggleOrdered;

  /// batchDelete: caller-owned checked set (delete targets).
  final Set<String> batchSelectedIds;
  final ValueChanged<Set<String>>? onBatchSelectionChanged;

  /// 测速 entry (browse keeps it; edit may pass it too).
  /// Returns an optional result message for the snackbar.
  final Future<String?> Function()? onProbe;
  final String probeLabel;

  /// 改测速链接 entry, shown beside 测速 when provided.
  final VoidCallback? onEditProbeUrl;

  /// Favorite scope per node: drives the star, favorite
  /// pinning within each group, and the 收藏 scope. Browse
  /// （全部页） passes global-only scopes so 收藏 means global
  /// favorites exactly as its wording says; edit passes the
  /// pool scope. Null hides stars and empties 收藏.
  final FavoriteScope Function(ExitNode node)? favoriteScopeOf;
  final ValueChanged<ExitNode>? onFavoriteTap;

  /// 未分组判定 (node in no exit pool). Null empties the
  /// 未分组 scope.
  final bool Function(ExitNode node)? isUngrouped;

  /// 经 X 中转 name per node, shown in the row expansion.
  final String? Function(ExitNode node)? detourNameOf;

  /// Other pools whose current exit is this node (chips).
  final List<String> Function(ExitNode node)? otherPoolNamesOf;

  /// 「更多」 menu / detail entry per row.
  final ValueChanged<ExitNode>? onNodeMenu;
  final ValueChanged<ExitNode>? onDetailTap;

  /// Source identity for the 来源 condition and 按订阅
  /// grouping. Default: source name. Pass subscription ids
  /// when same-named subscriptions must stay apart.
  final String Function(ExitNode node)? sourceKeyOf;

  /// Display label for a source key. Default: the key
  /// itself (empty reads 手动添加）.
  final String Function(String sourceKey)? sourceLabelOf;

  bool get isEdit => mode == NodeTemplateMode.edit;

  bool get isOrdered => mode == NodeTemplateMode.ordered;

  bool get isBatchDelete => mode == NodeTemplateMode.batchDelete;

  @override
  State<NodeTemplate> createState() => _NodeTemplateState();
}

class _NodeTemplateState extends State<NodeTemplate> {
  late NodeFilterConditions _conditions;
  late Set<String> _checked;
  late bool _autoJoin;
  late NodeMembershipMode _mode;
  late NodeSortMode _sort;
  late NodeGroupMode _group;
  late bool _filtersExpanded;
  bool _hideSelected = false;
  String _query = '';
  bool _probing = false;

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _nameIncludeController = TextEditingController();
  final TextEditingController _nameExcludeController = TextEditingController();
  final TextEditingController _multiplierController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  String? _highlightId;
  Timer? _highlightTimer;

  /// Floating capsule visibility / direction, driven by the
  /// list scroll position: hidden when nothing can scroll
  /// (short list), ↓ until the bottom, then ↑.
  bool _canScroll = false;
  bool _atBottom = false;

  @override
  void initState() {
    super.initState();
    _conditions = widget.initialConditions;
    _checked = Set<String>.of(widget.initialCheckedIds);
    _autoJoin = widget.initialAutoJoin ?? _conditions.isNotEmpty;
    _mode = _autoJoin && _conditions.isNotEmpty
        ? NodeMembershipMode.dynamic
        : NodeMembershipMode.manual;
    _sort = widget.initialSort;
    _group = widget.initialGroup;
    _filtersExpanded = widget.filtersInitiallyExpanded;
    _nameIncludeController.text = _conditions.nameInclude.join(', ');
    _nameExcludeController.text = _conditions.nameExclude.join(', ');
    final double? cap = _conditions.excludeMultiplierAbove;
    _multiplierController.text = cap == null
        ? ''
        : (cap == cap.roundToDouble() ? '${cap.toInt()}' : '$cap');
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _nameIncludeController.dispose();
    _nameExcludeController.dispose();
    _multiplierController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    final bool canScroll = position.maxScrollExtent > 1;
    final bool atBottom =
        canScroll && position.pixels >= position.maxScrollExtent - 1;
    if (canScroll != _canScroll || atBottom != _atBottom) {
      if (mounted) {
        setState(() {
          _canScroll = canScroll;
          _atBottom = atBottom;
        });
      }
    }
  }

  /// Locate / current-label target: the caller's current
  /// node, or the first hop in ordered.
  String? get _effectiveCurrentId =>
      widget.currentNodeId ??
      (widget.isOrdered && widget.selectedOrder.isNotEmpty
          ? widget.selectedOrder.first
          : null);

  GlobalKey _rowKey(String nodeId) =>
      _rowKeys.putIfAbsent(nodeId, () => GlobalKey());

  String _sourceKey(ExitNode node) =>
      widget.sourceKeyOf?.call(node) ?? node.sourceName;

  String _sourceLabel(String key) =>
      widget.sourceLabelOf?.call(key) ?? (key.isEmpty ? '手动添加' : key);

  bool _isFavorite(ExitNode node) =>
      (widget.favoriteScopeOf?.call(node) ?? FavoriteScope.none) !=
      FavoriteScope.none;

  bool _hits(ExitNode node, NodeFilterConditions conditions) =>
      nodeMatchesConditions(
        node,
        conditions,
        isFavorite: _isFavorite(node),
        isUngrouped: widget.isUngrouped?.call(node) ?? false,
        sourceKey: _sourceKey(node),
      );

  /// Checked set a condition tap produces: only hits, plus
  /// the 直连/拦截 sentinels when those conditions are on.
  Set<String> _checkedForConditions(NodeFilterConditions conditions) =>
      <String>{
        for (final ExitNode node in widget.nodes)
          if (_hits(node, conditions)) node.id,
        if (conditions.includeDirect) kDirectMemberId,
        if (conditions.includeReject) kRejectMemberId,
      };

  void _reportMembership() {
    widget.onMembershipChanged?.call(
      NodeMembership(
        mode: _mode,
        checkedIds: Set<String>.unmodifiable(_checked),
        conditions: _mode == NodeMembershipMode.dynamic
            ? _conditions
            : const NodeFilterConditions(),
        autoJoin: _autoJoin,
      ),
    );
  }

  /// A membership-condition control changed. Browse: filter
  /// display only. Edit: re-check by condition — dynamic
  /// (conditions saved for future auto-join) when the
  /// switch is on, otherwise only today's hits are checked
  /// and the checked set is what gets saved.
  void _applyConditions(NodeFilterConditions next) {
    setState(() {
      final bool removedLast = _conditions.isNotEmpty && next.isEmpty;
      _conditions = next;
      if (widget.isEdit) {
        if (removedLast) {
          // Deleting the last condition (× tag, untapping
          // the chip, clearing the field) converts the
          // current checked set into a manual set unchanged
          // — never silently checks everything.
          _mode = NodeMembershipMode.manual;
        } else {
          _checked = _checkedForConditions(next);
          _mode = _autoJoin && next.isNotEmpty
              ? NodeMembershipMode.dynamic
              : NodeMembershipMode.manual;
        }
      }
    });
    widget.onConditionsChanged?.call(_conditions);
    if (widget.isEdit) _reportMembership();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  /// × on an active-condition tag: delete that condition
  /// and recompute from the remaining ones. Removing the
  /// last condition converts the current checked set into
  /// a manual set unchanged (never silently checks all).
  void _removeCondition(NodeFilterConditions next) {
    if (widget.isEdit && next.isEmpty) {
      setState(() {
        _conditions = next;
        _mode = NodeMembershipMode.manual;
      });
      widget.onConditionsChanged?.call(_conditions);
      _reportMembership();
      return;
    }
    _applyConditions(next);
  }

  /// Manual toggling is the last action: switch to manual
  /// mode, clear conditions, membership is exactly the
  /// checked set. A switch that was on turns off and the
  /// change is said out loud.
  void _applyManualChecked(Set<String> next) {
    final bool wasAutoJoin = _autoJoin;
    setState(() {
      _checked = next;
      _mode = NodeMembershipMode.manual;
      _autoJoin = false;
      _conditions = const NodeFilterConditions();
      _nameIncludeController.clear();
      _nameExcludeController.clear();
      _multiplierController.clear();
    });
    widget.onConditionsChanged?.call(_conditions);
    _reportMembership();
    if (wasAutoJoin && mounted) {
      showSkySnackBar(context, '已切换为按勾选保存：自动加入新节点已关闭，只保存现在勾选的');
    }
  }

  void _toggleNode(ExitNode node) {
    if (widget.isBatchDelete) {
      // Any listed node can be deleted, info / unsupported
      // included; membership semantics never apply here.
      final Set<String> next = Set<String>.of(widget.batchSelectedIds);
      if (!next.remove(node.id)) next.add(node.id);
      widget.onBatchSelectionChanged?.call(Set<String>.unmodifiable(next));
      return;
    }
    if (!node.isSelectableExit) return;
    final Set<String> next = Set<String>.of(_checked);
    if (!next.remove(node.id)) next.add(node.id);
    _applyManualChecked(next);
  }

  void _toggleSentinel(String memberId) {
    final Set<String> next = Set<String>.of(_checked);
    if (!next.remove(memberId)) next.add(memberId);
    _applyManualChecked(next);
  }

  /// Bulk / group actions operate on the currently listed
  /// nodes and count as manual actions.
  void _bulk(List<ExitNode> scope, String action) {
    if (widget.isBatchDelete) {
      final Set<String> next = Set<String>.of(widget.batchSelectedIds);
      for (final ExitNode node in scope) {
        final bool target = switch (action) {
          'all' => true,
          'invert' => !next.contains(node.id),
          _ => false,
        };
        if (target) {
          next.add(node.id);
        } else {
          next.remove(node.id);
        }
      }
      widget.onBatchSelectionChanged?.call(Set<String>.unmodifiable(next));
      return;
    }
    final Set<String> next = Set<String>.of(_checked);
    for (final ExitNode node in scope) {
      if (!node.isSelectableExit) continue;
      final bool target = switch (action) {
        'all' => true,
        'invert' => !next.contains(node.id),
        _ => false,
      };
      if (target) {
        next.add(node.id);
      } else {
        next.remove(node.id);
      }
    }
    _applyManualChecked(next);
  }

  void _setAutoJoin(bool value) {
    setState(() {
      _autoJoin = value;
      if (value && _conditions.isNotEmpty) {
        _mode = NodeMembershipMode.dynamic;
        _checked = _checkedForConditions(_conditions);
      } else if (!value) {
        // Keep today's hits as the manual set; the visible
        // condition selection stays for reference but is no
        // longer saved as a dynamic definition.
        _mode = NodeMembershipMode.manual;
      }
    });
    _reportMembership();
  }

  /// Nodes the list shows before search/sort/grouping.
  /// Browse: conditions filter display. Edit: every node
  /// stays listed (unchecked ones must remain visible to
  /// toggle); conditions decide checking, not visibility.
  /// 隐藏已选 hides checked nodes in edit, the current node
  /// in browse.
  List<ExitNode> get _displayBase {
    Iterable<ExitNode> list = widget.nodes;
    if (!widget.isEdit) {
      list = list.where(
        (ExitNode n) =>
            _hits(n, _conditions) ||
            // Info / unsupported rows stay visible in browse
            // (marked, sunk to their group bottom) unless a
            // real condition is narrowing the list.
            (_conditions.isEmpty && !n.isSelectableExit),
      );
    }
    if (_hideSelected) {
      list = list.where(
        (ExitNode n) => widget.isEdit
            ? !_checked.contains(n.id)
            : widget.isBatchDelete
                ? !widget.batchSelectedIds.contains(n.id)
                : widget.isOrdered
                    ? !widget.selectedOrder.contains(n.id)
                    : n.id != _effectiveCurrentId,
      );
    }
    return list.toList();
  }

  String _groupTitle(ExitNode node) => _group == NodeGroupMode.region
      ? '${node.regionName} ${node.regionCode}'.trim()
      : _sourceLabel(_sourceKey(node));

  /// Grouped, searched, sorted display: favorites pinned
  /// to the top of their group (the caption says so), then
  /// the sort mode; info/unsupported sink within the group.
  /// Groups order by size, then title — the pool editor's
  /// existing rule, now shared by browse.
  List<(String, List<ExitNode>)> get _groups {
    final Map<String, List<ExitNode>> byTitle = <String, List<ExitNode>>{};
    for (final ExitNode node in _displayBase) {
      byTitle.putIfAbsent(_groupTitle(node), () => <ExitNode>[]).add(node);
    }
    final List<(String, List<ExitNode>)> groups = <(String, List<ExitNode>)>[];
    for (final MapEntry<String, List<ExitNode>> entry in byTitle.entries) {
      final List<ExitNode> sorted = filterSortPickerNodes(
        entry.value,
        query: _query,
        sortMode: _sort.label,
        favoriteScopeOf: widget.favoriteScopeOf,
      );
      if (sorted.isEmpty) continue;
      groups.add((
        entry.key,
        <ExitNode>[
          ...sorted.where((ExitNode n) => n.isSelectableExit),
          ...sorted.where((ExitNode n) => n.isUnsupported && !n.isInfo),
          ...sorted.where((ExitNode n) => n.isInfo),
        ],
      ));
    }
    groups.sort((a, b) {
      final int byCount = b.$2.length.compareTo(a.$2.length);
      return byCount != 0 ? byCount : a.$1.compareTo(b.$1);
    });
    return groups;
  }

  List<ExitNode> get _listedNodes => <ExitNode>[
        for (final (String, List<ExitNode>) group in _groups) ...group.$2,
      ];

  int get _checkedKnownCount {
    final Set<String> known = <String>{
      for (final ExitNode n in widget.nodes) n.id,
      kDirectMemberId,
      kRejectMemberId,
    };
    return _checked.where(known.contains).length;
  }

  /// ◎ 定位当前： clear whatever hides the current node
  /// (browse: conditions too; edit: only search/隐藏已选 —
  /// clearing conditions there would destroy the dynamic
  /// definition), then scroll it into the upper third and
  /// glow it. Direct/reject/empty explains instead.
  Future<void> _locateCurrent() async {
    final String? currentId = _effectiveCurrentId;
    if (currentId == null || currentId.isEmpty) {
      showSkySnackBar(context, '暂无当前节点可定位');
      return;
    }
    if (currentId == kDirectMemberId || currentId == kRejectMemberId) {
      showSkySnackBar(
        context,
        currentId == kDirectMemberId ? '当前走直连，没有当前节点可定位' : '当前为拦截，没有当前节点可定位',
      );
      return;
    }
    bool cleared = false;
    if (!_listedNodes.any((ExitNode n) => n.id == currentId)) {
      if (_query.isNotEmpty || _hideSelected) {
        _query = '';
        _searchController.clear();
        _hideSelected = false;
        cleared = true;
      }
      if (!widget.isEdit && _conditions.isNotEmpty) {
        _conditions = const NodeFilterConditions();
        _nameIncludeController.clear();
        _nameExcludeController.clear();
        _multiplierController.clear();
        cleared = true;
        widget.onConditionsChanged?.call(_conditions);
      }
      if (cleared) setState(() {});
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final List<ExitNode> listed = _listedNodes;
    final int index = listed.indexWhere((ExitNode n) => n.id == currentId);
    if (index < 0) {
      showSkySnackBar(context, '当前节点不在本列表中');
      return;
    }
    setState(() => _highlightId = currentId);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightId = null);
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (_rowKey(currentId).currentContext == null &&
        _scrollController.hasClients) {
      // Deep rows are not built yet: land near the estimate
      // (group headers + rows above), then refine exactly.
      final double estimate = (index * 104 + _groups.length * 44)
          .clamp(0, _scrollController.position.maxScrollExtent)
          .toDouble();
      _scrollController.jumpTo(estimate);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      for (int step = 0;
          step < 20 && _rowKey(currentId).currentContext == null;
          step++) {
        final double next = _scrollController.offset + (step < 10 ? 600 : -600);
        _scrollController.jumpTo(
          next.clamp(0, _scrollController.position.maxScrollExtent),
        );
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
    }
    await scrollRowIntoView(context, _rowKey(currentId));
    if (cleared && mounted) {
      showSkySnackBar(context, '已清除筛选并定位当前节点');
    }
  }

  Future<void> _scrollToEndOrTop() async {
    if (!_scrollController.hasClients) return;
    if (_atBottom) {
      if (context.reduceMotion) {
        _scrollController.jumpTo(0);
      } else {
        await _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
      _onScroll();
      return;
    }
    if (context.reduceMotion) {
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    } else {
      await _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    }
    // Lazy rows measure as they build, so the extent grows
    // during the jump; settle onto the real bottom so the
    // capsule flips to ↑ instead of stopping short.
    for (int i = 0; i < 5 && mounted && _scrollController.hasClients; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scrollController.hasClients) return;
      final ScrollPosition position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent - 1) break;
      _scrollController.jumpTo(position.maxScrollExtent);
    }
    _onScroll();
  }

  Future<void> _probe() async {
    final Future<String?> Function()? action = widget.onProbe;
    if (action == null || _probing) return;
    setState(() => _probing = true);
    String? message;
    try {
      message = await action();
    } catch (e) {
      message = mounted ? '测速失败：$e' : null;
    }
    if (!mounted) return;
    setState(() => _probing = false);
    if (message != null && message.isNotEmpty) {
      showSkySnackBar(context, message);
    }
  }

  static List<String> _splitKeywords(String text) => text
      .split(RegExp(r'[,，]'))
      .map((String k) => k.trim())
      .where((String k) => k.isNotEmpty)
      .toList();

  static String _trimNumber(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  // ------------------------------------------------------------------
  // Filter bar / panel / tags
  // ------------------------------------------------------------------

  Widget _chip({
    required String chipKey,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? AppColors.accent.withValues(alpha: 0.16)
            : context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          key: ValueKey<String>(chipKey),
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(
                color: selected
                    ? AppColors.accent.withValues(alpha: 0.55)
                    : context.palette.border,
              ),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: AppText.of(context)
                    .bodySmall(
                      selected
                          ? context.palette.textPrimary
                          : context.palette.textSecondary,
                    )
                    .copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String label) => Padding(
        padding:
            const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.sm),
        child: Text(label, style: AppText.of(context).caption()),
      );

  /// (key, label, count) options present in the node list,
  /// plus any selected value with no current nodes so a
  /// saved condition never silently disappears.
  List<(String, String, int)> _options(
    String Function(ExitNode node) keyOf,
    String Function(String key, ExitNode? sample) labelOf,
    Set<String> selected,
  ) {
    final Map<String, int> counts = <String, int>{};
    final Map<String, ExitNode> samples = <String, ExitNode>{};
    for (final ExitNode node in widget.nodes) {
      if (!node.isSelectableExit) continue;
      final String key = keyOf(node);
      counts[key] = (counts[key] ?? 0) + 1;
      samples.putIfAbsent(key, () => node);
    }
    for (final String key in selected) {
      counts.putIfAbsent(key, () => 0);
    }
    final List<(String, String, int)> options = <(String, String, int)>[
      for (final MapEntry<String, int> e in counts.entries)
        (e.key, labelOf(e.key, samples[e.key]), e.value),
    ]..sort((a, b) {
        final int byCount = b.$3.compareTo(a.$3);
        return byCount != 0 ? byCount : a.$2.compareTo(b.$2);
      });
    return options;
  }

  Set<String> _toggled(Set<String> set, String value) {
    final Set<String> next = Set<String>.of(set);
    if (!next.remove(value)) next.add(value);
    return next;
  }

  Widget _filterPanel() {
    final NodeFilterConditions c = _conditions;
    final bool multiplierInvalid =
        _multiplierController.text.trim().isNotEmpty &&
            (double.tryParse(_multiplierController.text.trim()) == null ||
                double.parse(_multiplierController.text.trim()) <= 0);
    return Container(
      key: const ValueKey<String>('node-template-filter-panel'),
      constraints: const BoxConstraints(maxHeight: 360),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (widget.isEdit) ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '自动加入新节点',
                          style: AppText.of(context)
                              .body()
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          _autoJoin
                              ? '开：点条件按条件勾选并保存动态条件，未来匹配的新节点自动加入'
                              : '关：点条件只勾当前命中，保存勾选集，不保存动态条件',
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const ValueKey<String>('node-template-auto-join'),
                    value: _autoJoin,
                    onChanged: _setAutoJoin,
                  ),
                ],
              ),
            ],
            _sectionLabel('显示范围'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final NodeDisplayScope scope in NodeDisplayScope.values)
                  _chip(
                    chipKey: 'node-template-chip-scope-${scope.name}',
                    label: scope.label,
                    selected: c.scope == scope,
                    onTap: () => _applyConditions(c.copyWith(scope: scope)),
                  ),
              ],
            ),
            _sectionLabel('地区（多选）'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final (String, String, int) option in _options(
                  (ExitNode n) => n.regionCode,
                  (String key, ExitNode? sample) =>
                      sample == null ? key : '${sample.regionName} $key'.trim(),
                  c.regions,
                ))
                  _chip(
                    chipKey: 'node-template-chip-region-${option.$1}',
                    label: '${option.$2} · ${option.$3}',
                    selected: c.regions.contains(option.$1),
                    onTap: () => _applyConditions(
                      c.copyWith(regions: _toggled(c.regions, option.$1)),
                    ),
                  ),
              ],
            ),
            _sectionLabel('来源（多选）'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final (String, String, int) option in _options(
                  _sourceKey,
                  (String key, ExitNode? sample) => _sourceLabel(key),
                  c.sources,
                ))
                  _chip(
                    chipKey: 'node-template-chip-source-${option.$1}',
                    label: '${option.$2} · ${option.$3}',
                    selected: c.sources.contains(option.$1),
                    onTap: () => _applyConditions(
                      c.copyWith(sources: _toggled(c.sources, option.$1)),
                    ),
                  ),
              ],
            ),
            _sectionLabel('协议（多选）'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final (String, String, int) option in _options(
                  (ExitNode n) => n.protocol,
                  (String key, ExitNode? sample) => key,
                  c.protocols,
                ))
                  _chip(
                    chipKey: 'node-template-chip-protocol-${option.$1}',
                    label: '${option.$2} · ${option.$3}',
                    selected: c.protocols.contains(option.$1),
                    onTap: () => _applyConditions(
                      c.copyWith(protocols: _toggled(c.protocols, option.$1)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              key: const ValueKey<String>('node-template-name-include'),
              controller: _nameIncludeController,
              onChanged: (String v) => _applyConditions(
                _conditions.copyWith(nameInclude: _splitKeywords(v)),
              ),
              decoration: skyInputDecoration(
                context,
                label: '名称包含',
                hint: '逗号分隔，任一命中',
                icon: Icons.text_fields,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const ValueKey<String>('node-template-name-exclude'),
              controller: _nameExcludeController,
              onChanged: (String v) => _applyConditions(
                _conditions.copyWith(nameExclude: _splitKeywords(v)),
              ),
              decoration: skyInputDecoration(
                context,
                label: '名称排除',
                hint: '逗号分隔',
                icon: Icons.block_outlined,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const ValueKey<String>('node-template-multiplier'),
              controller: _multiplierController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (String v) {
                final double? cap = double.tryParse(v.trim());
                _applyConditions(
                  _conditions.copyWith(
                    excludeMultiplierAbove:
                        (cap != null && cap > 0) ? cap : null,
                    clearMultiplier: cap == null || cap <= 0,
                  ),
                );
              },
              decoration: skyInputDecoration(
                context,
                label: '排除倍率 >',
                hint: '如 2 表示排除 2 倍以上节点',
                icon: Icons.close,
              ),
            ),
            if (multiplierInvalid) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(
                '排除倍率填一个正数，如 2 表示排除 2 倍以上节点',
                style: AppText.of(context).caption(context.palette.danger),
              ),
            ],
            if (widget.isEdit) ...<Widget>[
              _sectionLabel('入池'),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  _chip(
                    chipKey: 'node-template-chip-direct',
                    label: '直连 DIRECT 入池',
                    selected: c.includeDirect,
                    onTap: () => _applyConditions(
                      c.copyWith(includeDirect: !c.includeDirect),
                    ),
                  ),
                  _chip(
                    chipKey: 'node-template-chip-reject',
                    label: '拦截 REJECT 入池',
                    selected: c.includeReject,
                    onTap: () => _applyConditions(
                      c.copyWith(includeReject: !c.includeReject),
                    ),
                  ),
                ],
              ),
            ],
            _sectionLabel('排序（收藏在本组内置顶）'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final NodeSortMode sort in NodeSortMode.values)
                  _chip(
                    chipKey: 'node-template-chip-sort-${sort.name}',
                    label: sort.label,
                    selected: _sort == sort,
                    onTap: () => setState(() => _sort = sort),
                  ),
              ],
            ),
            _sectionLabel('分组'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final NodeGroupMode group in NodeGroupMode.values)
                  _chip(
                    chipKey: 'node-template-chip-group-${group.name}',
                    label: group.label,
                    selected: _group == group,
                    onTap: () => setState(() => _group = group),
                  ),
                _chip(
                  chipKey: 'node-template-chip-hide-selected',
                  label: '隐藏已选',
                  selected: _hideSelected,
                  onTap: () => setState(() => _hideSelected = !_hideSelected),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              widget.isBatchDelete
                  ? '批量删除：筛选和搜索只改变当前列表，全选/反选/清空只作用于当前列表；'
                      '勾选不会改任何出口池，点底部删除才生效。'
                  : widget.isEdit
                      ? '点筛选条件即按条件重新勾选，只勾命中的节点；'
                          '手动勾选任一节点即改成按勾选保存，清筛选条件并关自动加入。'
                          '收藏节点在本组内置顶，排序只决定同层顺序。'
                      : '筛选只改变显示，不改变当前出口。'
                          '收藏节点在本组内置顶，排序只决定同层顺序；'
                          '「未分组」是不在任何出口池中的节点。',
              style: AppText.of(context).caption(),
            ),
          ],
        ),
      ),
    );
  }

  /// Active conditions as removable tags, shown under the
  /// collapsed one-line filter bar. Every × is always
  /// visible and removes exactly that condition.
  List<(String, String, VoidCallback)> get _activeTags {
    final NodeFilterConditions c = _conditions;
    String regionLabel(String code) {
      for (final ExitNode node in widget.nodes) {
        if (node.regionCode == code) {
          return '${node.regionName} $code'.trim();
        }
      }
      return code;
    }

    return <(String, String, VoidCallback)>[
      if (c.scope != NodeDisplayScope.all)
        (
          'scope',
          '显示范围·${c.scope.label}',
          () => _removeCondition(c.copyWith(scope: NodeDisplayScope.all)),
        ),
      for (final String region in c.regions)
        (
          'region-$region',
          '地区·${regionLabel(region)}',
          () => _removeCondition(
                c.copyWith(regions: _toggled(c.regions, region)),
              ),
        ),
      for (final String source in c.sources)
        (
          'source-$source',
          '来源·${_sourceLabel(source)}',
          () => _removeCondition(
                c.copyWith(sources: _toggled(c.sources, source)),
              ),
        ),
      for (final String protocol in c.protocols)
        (
          'protocol-$protocol',
          '协议·$protocol',
          () => _removeCondition(
                c.copyWith(protocols: _toggled(c.protocols, protocol)),
              ),
        ),
      if (c.nameInclude.isNotEmpty)
        (
          'name-include',
          '名称包含·${c.nameInclude.join(',')}',
          () {
            _nameIncludeController.clear();
            _removeCondition(c.copyWith(nameInclude: const <String>[]));
          },
        ),
      if (c.nameExclude.isNotEmpty)
        (
          'name-exclude',
          '名称排除·${c.nameExclude.join(',')}',
          () {
            _nameExcludeController.clear();
            _removeCondition(c.copyWith(nameExclude: const <String>[]));
          },
        ),
      if (c.excludeMultiplierAbove != null)
        (
          'multiplier',
          '排除倍率>${_trimNumber(c.excludeMultiplierAbove!)}',
          () {
            _multiplierController.clear();
            _removeCondition(c.copyWith(clearMultiplier: true));
          },
        ),
      if (c.includeDirect)
        (
          'direct',
          '直连入池',
          () => _removeCondition(c.copyWith(includeDirect: false)),
        ),
      if (c.includeReject)
        (
          'reject',
          '拦截入池',
          () => _removeCondition(c.copyWith(includeReject: false)),
        ),
      if (_query.isNotEmpty)
        (
          'query',
          '搜索·$_query',
          () => setState(() {
                _query = '';
                _searchController.clear();
              }),
        ),
      if (_hideSelected)
        ('hide-selected', '隐藏已选', () => setState(() => _hideSelected = false)),
      if (_sort != widget.initialSort)
        (
          'sort',
          '排序·${_sort.label}',
          () => setState(() => _sort = widget.initialSort),
        ),
      if (_group != widget.initialGroup)
        (
          'group',
          '分组·${_group.label}',
          () => setState(() => _group = widget.initialGroup),
        ),
    ];
  }

  Widget _tagRow() {
    final List<(String, String, VoidCallback)> tags = _activeTags;
    if (tags.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: <Widget>[
          for (final (String, String, VoidCallback) tag in tags)
            Container(
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(
                  color: AppColors.accent.withValues(alpha: 0.5),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(left: AppSpacing.md),
                    child: Text(
                      tag.$2,
                      style: AppText.of(context)
                          .bodySmall(context.palette.textPrimary),
                    ),
                  ),
                  IconButton(
                    key: ValueKey<String>('node-template-tag-${tag.$1}'),
                    tooltip: '取消该条件',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: tag.$3,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _filterBar() {
    final int active = _activeTags.length;
    final String summary = active == 0
        ? '${_conditions.scope.label} · ${_sort.label} · ${_group.label}'
        : '已选 $active 个条件 · ${_sort.label} · ${_group.label}';
    return Material(
      color: context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        key: const ValueKey<String>('node-template-filter-toggle'),
        onTap: () => setState(() => _filtersExpanded = !_filtersExpanded),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Row(
            children: <Widget>[
              const Icon(Icons.tune, size: 17),
              const SizedBox(width: AppSpacing.sm),
              Text(
                '筛选',
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(context).bodySmall(
                    active == 0
                        ? context.palette.textSecondary
                        : context.palette.textPrimary,
                  ),
                ),
              ),
              Icon(
                _filtersExpanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // List
  // ------------------------------------------------------------------

  Widget _groupHeader(String title, List<ExitNode> nodes) {
    final List<ExitNode> selectable = widget.isBatchDelete
        ? nodes
        : nodes.where((ExitNode n) => n.isSelectableExit).toList();
    final int checked = selectable
        .where((ExitNode n) => widget.isBatchDelete
            ? widget.batchSelectedIds.contains(n.id)
            : _checked.contains(n.id))
        .length;
    final bool? value =
        checked == 0 ? false : (checked == selectable.length ? true : null);
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.md,
        bottom: AppSpacing.xxs,
      ),
      child: Row(
        children: <Widget>[
          if (widget.isEdit || widget.isBatchDelete) ...<Widget>[
            // 分组勾选收窄并对齐节点列：占位宽 = 节点卡
            // 内边距 12 + 国旗 32，框居中在国旗列上，
            // 后留模板同款 12 间距，分组名与节点标题
            // 左边缘对齐。
            GestureDetector(
              key: ValueKey<String>('node-template-group-check-$title'),
              behavior: HitTestBehavior.opaque,
              onTap: selectable.isEmpty
                  ? null
                  : () => _bulk(selectable, value == true ? 'clear' : 'all'),
              child: SizedBox(
                // +1 节点卡边框，分组名与节点标题严丝合缝。
                width: AppSpacing.md + AppSpacing.iconTile + 1,
                height: AppSpacing.iconTile,
                child: Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.md),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: IgnorePointer(
                        child: Checkbox(
                          tristate: true,
                          value: selectable.isEmpty ? false : value,
                          visualDensity: const VisualDensity(
                            horizontal: -4,
                            vertical: -4,
                          ),
                          onChanged: selectable.isEmpty
                              ? null
                              : (_) => _bulk(
                                  selectable, value == true ? 'clear' : 'all'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
          ],
          Expanded(
            child: Text(
              title,
              style: AppText.of(context)
                  .body()
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          Text(
            widget.isEdit || widget.isBatchDelete
                ? '已选 $checked/${nodes.length}'
                : widget.isOrdered
                    ? '已选 ${nodes.where((ExitNode n) => widget.selectedOrder.contains(n.id)).length}/${nodes.length}'
                    : '${nodes.length} 个',
            style: AppText.of(context).caption(),
          ),
        ],
      ),
    );
  }

  Widget _nodeRow(ExitNode node) {
    final bool isCurrent = node.id == _effectiveCurrentId;
    final bool checked = widget.isBatchDelete
        ? widget.batchSelectedIds.contains(node.id)
        : _checked.contains(node.id);
    final int orderIndex =
        widget.isOrdered ? widget.selectedOrder.indexOf(node.id) : -1;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: LocateGlow(
        key: _rowKey(node.id),
        highlighted: _highlightId == node.id,
        child: NodePickerRow(
          node: node,
          // Highlight: browse the current exit, edit every
          // checked member. The current exit additionally
          // carries the text label; membership itself is
          // stated by the checkbox, once.
          selected: widget.isEdit || widget.isBatchDelete
              ? checked
              : widget.isOrdered
                  ? orderIndex >= 0
                  : isCurrent,
          orderIndex: orderIndex >= 0 ? orderIndex + 1 : null,
          currentLabel: isCurrent ? widget.currentLabel : null,
          favoriteScope: widget.favoriteScopeOf?.call(node),
          onFavoriteTap: widget.onFavoriteTap == null
              ? null
              : () => widget.onFavoriteTap!(node),
          detourName: widget.detourNameOf?.call(node),
          otherPoolNames:
              widget.otherPoolNamesOf?.call(node) ?? const <String>[],
          onNodeMenu:
              widget.onNodeMenu == null ? null : () => widget.onNodeMenu!(node),
          onDetailTap: widget.onDetailTap == null
              ? null
              : () => widget.onDetailTap!(node),
          memberChecked: widget.isEdit || widget.isBatchDelete ? checked : null,
          memberCheckAllowsAnyNode: widget.isBatchDelete,
          onMemberCheckedChanged: widget.isEdit || widget.isBatchDelete
              ? (_) => _toggleNode(node)
              : null,
          memberCheckKey: ValueKey<String>('node-template-check-${node.id}'),
          // Explicit set-current / set-landing button, text
          // only, bottom row via the template primary slot.
          // Browse: non-current selectable rows. Edit:
          // checked non-current rows only. Batch / single /
          // ordered never show it (tap already means pick /
          // check there).
          primaryAction: !isCurrent &&
                  node.isSelectableExit &&
                  ((widget.mode == NodeTemplateMode.browse &&
                          widget.onNodeTap != null) ||
                      (widget.isEdit &&
                          checked &&
                          widget.onCurrentChanged != null))
              ? TextButton(
                  key: ValueKey<String>(
                    'node-template-set-current-${node.id}',
                  ),
                  onPressed: widget.isEdit
                      ? () => widget.onCurrentChanged!(node.id)
                      : () => widget.onNodeTap!(node),
                  child: Text(widget.setCurrentLabel),
                )
              : null,
          tapExpands: widget.mode == NodeTemplateMode.browse,
          onTap: widget.isBatchDelete || widget.isEdit
              ? () => _toggleNode(node)
              : widget.isOrdered
                  ? () => widget.onToggleOrdered?.call(node.id)
                  : () => widget.onNodeTap?.call(node),
        ),
      ),
    );
  }

  Widget _sentinelRow({
    required String memberId,
    required String label,
    required String detail,
  }) {
    final bool checked = _checked.contains(memberId);
    final bool isCurrent = widget.currentNodeId == memberId;
    return SpecialNodePickerRow(
      rowKey: ValueKey<String>('node-template-sentinel-$memberId'),
      label: label,
      detail: detail,
      picked: checked,
      currentLabel: isCurrent ? widget.currentLabel : null,
      primaryAction: checked && !isCurrent && widget.onCurrentChanged != null
          ? TextButton(
              key: ValueKey<String>(
                'node-template-set-current-$memberId',
              ),
              onPressed: () => widget.onCurrentChanged!(memberId),
              child: Text(widget.setCurrentLabel),
            )
          : null,
      onTap: () => _toggleSentinel(memberId),
    );
  }

  /// Right-side vertical icon capsule: ◎ locate-current on
  /// top, ↓ jump-to-bottom below, ↑ back-to-top at the
  /// bottom. Hidden when the list cannot scroll.
  Widget _floatingCapsule() {
    if (!_canScroll) return const SizedBox.shrink();
    Widget capsuleButton({
      required String buttonKey,
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
    }) {
      return IconButton(
        key: ValueKey<String>(buttonKey),
        tooltip: tooltip,
        icon: Icon(icon, size: 20),
        color: context.palette.capsuleSelectedText,
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        onPressed: onTap,
      );
    }

    return Material(
      key: const ValueKey<String>('node-template-capsule'),
      color: context.palette.capsuleSelected,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      elevation: 3,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          capsuleButton(
            buttonKey: 'node-template-locate',
            icon: Icons.my_location_outlined,
            tooltip: '定位当前',
            onTap: _locateCurrent,
          ),
          capsuleButton(
            buttonKey: 'node-template-scroll-end',
            icon: _atBottom ? Icons.arrow_upward : Icons.arrow_downward,
            tooltip: _atBottom ? '回到顶部' : '跳到底部',
            onTap: _scrollToEndOrTop,
          ),
        ],
      ),
    );
  }

  Widget _probeRow() {
    return Row(
      children: <Widget>[
        if (widget.onProbe != null)
          Semantics(
            button: true,
            enabled: !_probing,
            label: widget.probeLabel,
            child: Material(
              color: AppColors.accentViolet.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: InkWell(
                key: const ValueKey<String>('node-template-probe'),
                onTap: _probing ? null : _probe,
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
                      if (_probing)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        const Icon(
                          Icons.bolt_outlined,
                          size: 17,
                          color: AppColors.accentViolet,
                        ),
                      const SizedBox(width: AppSpacing.s5),
                      Text(
                        _probing ? '测速中…' : widget.probeLabel,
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
        if (widget.onEditProbeUrl != null)
          TextButton.icon(
            key: const ValueKey<String>('node-template-probe-url'),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: widget.onEditProbeUrl,
            icon: const Icon(Icons.link_outlined, size: 17),
            label: const Text('改测速链接'),
          ),
      ],
    );
  }

  /// Always-visible mode line in edit: which mode the last
  /// action left membership in, and what saving means.
  Widget _modeLine() {
    final String text = switch (_mode) {
      NodeMembershipMode.dynamic => '动态模式：按条件勾选，保存条件，未来匹配的新节点自动加入',
      NodeMembershipMode.manual => _autoJoin
          ? '现在按勾选保存。点筛选条件会改成按条件保存，之后匹配的新节点自动加入。'
          : '现在按勾选保存，不保存筛选条件，之后的新节点不会自动加入。',
    };
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Row(
        children: <Widget>[
          Icon(
            _mode == NodeMembershipMode.dynamic
                ? Icons.autorenew
                : Icons.check_box_outlined,
            size: 15,
            color: context.palette.textSecondary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              text,
              key: const ValueKey<String>('node-template-mode-line'),
              style: AppText.of(context).caption(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bulkRow(List<ExitNode> listed) {
    return Wrap(
      spacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text(
          widget.isBatchDelete
              ? '已勾选 ${widget.batchSelectedIds.length} 个待删除'
              : '已选 $_checkedKnownCount/${widget.nodes.length}',
          style: AppText.of(context).caption(),
        ),
        TextButton(
          key: const ValueKey<String>('node-template-bulk-all'),
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: listed.isEmpty ? null : () => _bulk(listed, 'all'),
          child: const Text('全选（当前列表）'),
        ),
        TextButton(
          key: const ValueKey<String>('node-template-bulk-invert'),
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: listed.isEmpty ? null : () => _bulk(listed, 'invert'),
          child: const Text('反选'),
        ),
        TextButton(
          key: const ValueKey<String>('node-template-bulk-clear'),
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: listed.isEmpty ? null : () => _bulk(listed, 'clear'),
          child: const Text('清空（当前列表）'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<(String, List<ExitNode>)> groups = _groups;
    final List<ExitNode> listed = <ExitNode>[
      for (final (String, List<ExitNode>) group in groups) ...group.$2,
    ];
    // Sentinel rows show while their condition is on, and
    // stay visible as manual members after a manual toggle
    // cleared the conditions — a checked member must never
    // become invisible.
    final bool showDirect = widget.isEdit &&
        (_conditions.includeDirect ||
            _checked.contains(kDirectMemberId) ||
            widget.currentNodeId == kDirectMemberId);
    final bool showReject = widget.isEdit &&
        (_conditions.includeReject ||
            _checked.contains(kRejectMemberId) ||
            widget.currentNodeId == kRejectMemberId);
    // Flatten sentinel rows + group headers + node rows for
    // one lazy list; the capsule overlays its right side.
    final List<Object> entries = <Object>[
      if (showDirect) kDirectMemberId,
      if (showReject) kRejectMemberId,
      for (final (String, List<ExitNode>) group in groups) ...<Object>[
        group,
        ...group.$2,
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (widget.header != null) ...<Widget>[
          widget.header!,
          const SizedBox(height: AppSpacing.sm),
        ],
        if (widget.onProbe != null ||
            widget.onEditProbeUrl != null) ...<Widget>[
          _probeRow(),
          const SizedBox(height: AppSpacing.sm),
        ],
        _filterBar(),
        if (_filtersExpanded) _filterPanel() else _tagRow(),
        if (widget.isEdit) _modeLine(),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const ValueKey<String>('node-template-search'),
          controller: _searchController,
          onChanged: (String v) => setState(() => _query = v),
          style: AppText.of(context).body(),
          decoration: skyInputDecoration(
            context,
            label: '搜索节点',
            hint: '名称、地区、协议或订阅',
            icon: Icons.search,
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
        ),
        if (widget.isEdit || widget.isBatchDelete) _bulkRow(listed),
        Expanded(
          child: Stack(
            children: <Widget>[
              if (entries.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.md),
                  child: Text(
                    _hideSelected ? '当前列表里没有未选节点。' : '没有匹配的节点，换个关键词或条件试试。',
                    style: AppText.of(context).caption(),
                  ),
                )
              else
                ListView.builder(
                  key: const ValueKey<String>('node-template-list'),
                  controller: _scrollController,
                  // Floating locate/jump capsule overlays the
                  // rows (covering is fine); node cards fill
                  // to the right margin, no reserved rail.
                  padding: const EdgeInsets.only(
                    bottom: AppSpacing.md,
                  ),
                  itemCount: entries.length,
                  itemBuilder: (BuildContext context, int index) {
                    final Object entry = entries[index];
                    if (entry == kDirectMemberId) {
                      return _sentinelRow(
                        memberId: kDirectMemberId,
                        label: '直连 DIRECT',
                        detail: '已入池：命中流量直连，不经代理',
                      );
                    }
                    if (entry == kRejectMemberId) {
                      return _sentinelRow(
                        memberId: kRejectMemberId,
                        label: '拦截 REJECT',
                        detail: '已入池：命中流量直接拒绝',
                      );
                    }
                    if (entry is (String, List<ExitNode>)) {
                      return _groupHeader(entry.$1, entry.$2);
                    }
                    return _nodeRow(entry as ExitNode);
                  },
                ),
              Positioned(
                right: 0,
                bottom: AppSpacing.md,
                child: _floatingCapsule(),
              ),
            ],
          ),
        ),
        if (widget.footer != null) widget.footer!,
      ],
    );
  }
}
