import 'dart:async' show Timer;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/custom_ruleset.dart';
import '../../core/chain_hops.dart';
import '../../core/compiler.dart' show compileTags, policyOutboundTagLabel;
import '../../core/match_simulator.dart';
import '../../core/models.dart';
import '../../core/policy_diagnosis.dart';
import '../../core/presets.dart';
import '../../core/ruleset_match.dart';
import '../../core/ruleset_recommendation.dart';
import '../../core/ruleset_sources.dart';
import '../../data/app_controller.dart';
import '../../data/strategy_layout.dart';
import '../../data/app_store.dart'
    show SubscriptionTemplate, TraceAppHistoryEntry;
import '../../data/net_diagnostics.dart'
    show
        CustomUnlockTarget,
        HandshakeResult,
        customTargetDomain,
        mergedCustomProbeDomains,
        siteEntryForDomain,
        tcpHandshakeTimed;
import '../../data/node_probe.dart' show isTcpProbeable;
import '../../data/node_view.dart';
import '../../platform/installed_apps.dart';
import '../mock_data.dart';
import '../widgets/app_picker_sheet.dart';
import '../widgets/card_style_picker.dart';
import '../widgets/proxy_card_standard.dart' show ProxyFoldCapsule;
import '../widgets/card_system.dart';
import '../widgets/common_widgets.dart';
import '../widgets/condition_editor.dart';
import '../widgets/diagnostics_panel.dart' show ProbeDomainField;
import '../widgets/chain_hops_editor.dart';
import '../widgets/node_picker.dart';
import '../widgets/pool_card.dart';
import '../widgets/pool_editor_sheet.dart';
import '../widgets/pool_expansion_panel.dart';
import '../widgets/probe_url_diff_dialog.dart';
import '../widgets/scene_switch_residue.dart';
import '../widgets/status_dot.dart';
import 'settings_page.dart' show skyIosSwitch, skyOutlineInputDecoration;

/// 03 策略 — four-layer routing model with sub-pages:
/// 总览 / 出口池 / 规则集 / 流分类 / 流行为 / 流策略 / 路由链 /
/// 命中诊断 / 链路追踪.
///
/// Layout follows the measured component spec (390-wide reference):
/// strategy tiles are a 2-column grid (~44% of screen width each,
/// gap 12, radius 20, padding 18, 32px icon tile, 26px count,
/// 18px title, 13px subtitle), cards radius 20 / padding 18,
/// inner cards radius 18, list rows ~64px with 18/14 padding.
/// All copy is SkyLane's own; data comes from the live engine model.
class _SceneNameDialog extends StatefulWidget {
  const _SceneNameDialog({
    required this.title,
    required this.initialName,
    required this.confirmLabel,
    required this.nameTaken,
  });

  final String title;
  final String initialName;
  final String confirmLabel;
  final bool Function(String name) nameTaken;

  @override
  State<_SceneNameDialog> createState() => _SceneNameDialogState();
}

class _SceneNameDialogState extends State<_SceneNameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);

  @override
  void initState() {
    super.initState();
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String trimmed = _controller.text.trim();
    final String? error = trimmed.isEmpty
        ? context.pick('请输入模板名称', 'Enter a template name')
        : widget.nameTaken(trimmed)
            ? context.pick(
                '已有同名模板，请换一个名称',
                'A template with this name already exists',
              )
            : null;
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick(
              '给这个模板起个名字，之后在「规则模板」里按这个名字找它。',
              'Name this template so you can find it later in Rule Templates.',
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            key: const ValueKey<String>('scene-name-field'),
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (error == null) Navigator.of(context).pop(trimmed);
            },
            decoration: skyInputDecoration(
              context,
              label: context.pick('模板名称', 'Template name'),
              hint: context.pick(
                  '例如：出差 / 家里 / 游戏专用', 'e.g. Travel / Home / Gaming'),
            ).copyWith(errorText: error),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.pick('取消', 'Cancel')),
        ),
        FilledButton(
          onPressed:
              error == null ? () => Navigator.of(context).pop(trimmed) : null,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Overview fallback wording, from the profile's actual final
/// route — never a blanket 代理. Mirrors the compiler: finalDirect
/// goes direct; otherwise route.final points at [finalPoolId]
/// (falling back to the first pool), a manual pool pinned to
/// REJECT / DIRECT rejects / goes direct, and a final pool with
/// no usable member rejects instead of going direct. Returns
/// (Chinese, English) for `context.pick`.
(String, String) strategyFallbackLabels(
  RoutingProfile profile, {
  List<ProxyNode> nodes = const <ProxyNode>[],
}) {
  if (profile.finalDirect) return ('直连', 'Direct');
  final ExitPool? pool = profile.poolById(profile.finalPoolId) ??
      (profile.pools.isEmpty ? null : profile.pools.first);
  if (pool == null) {
    return ('拦截（无兜底出口池）', 'Reject (no fallback pool)');
  }
  if (!pool.isChain && pool.selectorType == SelectorType.manual) {
    if (pool.selectedNodeId == kRejectMemberId) {
      return ('拦截 · ${pool.name}', 'Reject · ${pool.name}');
    }
    if (pool.selectedNodeId == kDirectMemberId) {
      return pool.includeDirect
          ? ('直连 · ${pool.name}', 'Direct · ${pool.name}')
          : (
              '拦截 · ${pool.name}（指定直连已失效）',
              'Reject · ${pool.name} (direct pin no longer offered)'
            );
    }
  }
  final Set<String> excluded = pool.excludedNodeIds.toSet();
  final bool hasMember = pool.isChain
      ? pool.chainNodeIds.every(
          (String id) => nodes.any(
            (ProxyNode n) => n.id == id && n.isUsableExit,
          ),
        )
      : nodes.any(
          (ProxyNode n) =>
              n.isUsableExit &&
              !excluded.contains(n.id) &&
              (pool.nodeIds.contains(n.id) || poolDynamicMatches(pool, n)),
        );
  if (!hasMember && (pool.isChain || !pool.includeDirect)) {
    return (
      '拦截 · ${pool.name}（池内暂无可用成员）',
      'Reject · ${pool.name} (no usable pool members)'
    );
  }
  if (!hasMember && !pool.isChain && pool.includeDirect) {
    // Only the DIRECT member can carry traffic.
    return ('直连 · ${pool.name}', 'Direct · ${pool.name}');
  }
  return ('代理池 · ${pool.name}', 'Proxy pool · ${pool.name}');
}

/// Built-in pool names a rule's exclusive pool may never take,
/// even when the active scene does not preset that pool right
/// now （兜底池 + the purpose pools). Auto naming avoids
/// them (suffix) instead of colliding with the built-in
/// identity the scene heals back.
const Set<String> ruleDraftBuiltinPoolNames = <String>{
  '兜底池',
  'AI池',
  '流媒体池',
  '游戏池',
  '社交池',
  '开发池',
};

/// Why [name] cannot name a rule's exclusive pool, or null
/// when it can. Empty, a built-in pool name, or a name an
/// existing pool already carries (case-insensitive) all
/// conflict — auto naming suffixes past them, never errors,
/// never blocks the save with a rename dialog.
String? ruleDraftPoolNameError(
  String name, {
  required Iterable<String> existingNames,
}) {
  final String trimmed = name.trim();
  if (trimmed.isEmpty) return '请给新池起个名字';
  final String lower = trimmed.toLowerCase();
  if (ruleDraftBuiltinPoolNames.any((String n) => n.toLowerCase() == lower)) {
    return '「$trimmed」是内置池名（Proxy / AI池 / 流媒体池 / 游戏池 / '
        '社交池 / 开发池），不能用作新池名，请换一个';
  }
  if (existingNames.any((String n) => n.trim().toLowerCase() == lower)) {
    return '已有同名出口池「$trimmed」，请换一个名字';
  }
  return null;
}

/// Name for a rule's exclusive pool: the rule's own name
/// （复用所选模板池的定义，名字=规则名）. No rename dialog, no
/// branch choice — a duplicate or built-in collision just
/// gets a numeric suffix （规则名 2, 3, …) until it is free.
/// Renaming the rule renames its exclusive pool the same way
/// on save, silently.
String autoRulePoolName({
  required String ruleName,
  required Iterable<String> existingNames,
}) {
  final String trimmed = ruleName.trim();
  final String base = trimmed.isEmpty ? '规则' : trimmed;
  String candidate = base;
  int suffix = 2;
  while (
      ruleDraftPoolNameError(candidate, existingNames: existingNames) != null) {
    candidate = '$base ${suffix++}';
  }
  return candidate;
}

/// [source] re-identified as one rule's exclusive pool （专属池）:
/// membership口径 / mode / parameters / pin copied in full
/// (region picks stay [ExitPool.regionFilter] conditions,
/// never a node snapshot), under [id] and [name], with no
/// subscription provenance ([ExitPool.sourceSubscriptionId] is
/// never copied, so a subscription re-import cannot overwrite
/// it). [originRuleId] marks the owning rule and
/// [originPoolId] the template pool it was cloned from (the
/// source itself by default; an in-place update of an existing
/// exclusive pool passes its stored origin through unchanged).
/// The template pool is never written by this — cloning is
/// the one and only way a rule gets a pool, and afterwards
/// edits update that same exclusive pool in place.
ExitPool exitPoolWithNewIdentity(
  ExitPool source, {
  required String id,
  required String name,
  String? originRuleId,
  String? originPoolId,
  bool showOnHome = true,
  bool? customName,
}) {
  return ExitPool(
    id: id,
    name: name,
    nodeIds: List<String>.of(source.nodeIds),
    regionFilter: List<String>.of(source.regionFilter),
    excludedNodeIds: List<String>.of(source.excludedNodeIds),
    chainNodeIds: List<String>.of(source.chainNodeIds),
    sourceSubscriptionIds: List<String>.of(source.sourceSubscriptionIds),
    protocolFilter: List<String>.of(source.protocolFilter),
    nameKeywords: List<String>.of(source.nameKeywords),
    nameExcludeKeywords: List<String>.of(source.nameExcludeKeywords),
    excludeMultiplierAbove: source.excludeMultiplierAbove,
    includeAll: source.includeAll,
    includeDirect: source.includeDirect,
    includeReject: source.includeReject,
    selectorType: source.selectorType,
    selectedNodeId: source.selectedNodeId,
    originRuleId: originRuleId,
    originPoolId:
        originRuleId == null ? null : (originPoolId ?? source.originPoolId),
    generatedByRule: originRuleId != null,
    urltestUrl: source.urltestUrl,
    // A freshly cloned dedicated pool defaults to shown on
    // home; an in-place update of an existing dedicated pool
    // passes that pool's own flag so an edit never re-shows a
    // pool the user hid.
    showOnHome: showOnHome,
    sourceTemplateId: source.sourceTemplateId,
    sourceModified: source.sourceModified,
    customName: customName ?? source.customName,
  );
}

/// Whether [pool] is a rule's exclusive pool （专属池）: the
/// generatedByRule flag, or an origin rule left by an older
/// build that only stamped [ExitPool.originRuleId]. Everything
/// else is a template pool （预置 / 手动建的模板池）: rules clone
/// it, they never bind or edit it directly.
bool poolIsRuleExclusive(ExitPool pool) =>
    pool.generatedByRule || pool.originRuleId != null;

/// Whether [pool] is [ruleId]'s own exclusive pool.
bool poolIsExclusiveForRule(ExitPool pool, String? ruleId) =>
    ruleId != null && poolIsRuleExclusive(pool) && pool.originRuleId == ruleId;

/// [ruleId]'s exclusive pool among [pools], or null when the
/// rule has none yet (a new rule, a stock single-node pin, or
/// a stock rule the load-time migration has not cloned yet).
/// The bound pool ([FlowPolicy.poolId], which a direct pin
/// keeps pointing at its exclusive pool) wins, then any pool
/// stamped with this rule — a rule only ever edits
/// this one pool, in place, under this one id.
ExitPool? ruleExclusivePool({
  required Iterable<ExitPool> pools,
  required String? ruleId,
  String? boundPoolId,
}) {
  if (ruleId == null) return null;
  final List<ExitPool> own = <ExitPool>[
    for (final ExitPool pool in pools)
      if (poolIsExclusiveForRule(pool, ruleId)) pool,
  ];
  for (final String? id in <String?>[boundPoolId]) {
    for (final ExitPool pool in own) {
      if (pool.id == id) return pool;
    }
  }
  return own.isEmpty ? null : own.first;
}

class StrategyPage extends StatefulWidget {
  const StrategyPage({
    super.key,
    required this.engine,
    this.controller,
    this.initialSubPage,
    this.sourceNameOf,
    this.simDomain,
    this.simRequestId = 0,
    this.rulePrefillDomain,
    this.rulePrefillPackage,
    this.rulePrefillDomains = const <String>[],
    this.rulePrefillPackages = const <String>[],
    this.rulePrefillName,
    this.ruleRequestId = 0,
    this.onOpenInsights,
    this.onOpenTrace,
    this.traceOnly = false,
    this.active = true,
  });

  final EngineController engine;

  /// Shared node store (favorites / pool sort / latency) so the
  /// 出口池 expansion panel behaves exactly like 代理 → 分组.
  /// Optional for embeds/tests; the app always passes it.
  final AppController? controller;

  /// Resolves a node's owning subscription name for the pool
  /// editor's 按订阅 grouping; falls back to a generic label.
  final String Function(ProxyNode node)? sourceNameOf;

  /// Optional sub-page to open first (deep links / screenshot harness).
  final String? initialSubPage;

  /// Domain to prefill in 链路追踪 when [simRequestId] changes
  /// (洞察 → 连接详情 → 链路追踪).
  final String? simDomain;
  final int simRequestId;

  /// 洞察 → 加入规则： open 新建规则 prefilled with this domain
  /// (or package) when [ruleRequestId] changes. The single-value
  /// props stay for the detail-sheet entry; the batch lists carry
  /// a multi-select from 洞察 and are merged with (and deduped
  /// against) the single values into one 任一命中 (OR) rule.
  final String? rulePrefillDomain;
  final String? rulePrefillPackage;
  final List<String> rulePrefillDomains;
  final List<String> rulePrefillPackages;
  final String? rulePrefillName;
  final int ruleRequestId;

  /// Jump to the 洞察 tab (命中诊断 → 查看会话去向).
  final VoidCallback? onOpenInsights;

  /// Open 链路追踪 on the tools tab (its only home now).
  final VoidCallback? onOpenTrace;

  /// Render only the 链路追踪 surface (pushed from 工具）:
  /// back pops the route instead of returning to 策略总览.
  final bool traceOnly;

  /// False while another tab is in front (the shell keeps this
  /// page mounted in an IndexedStack). Engine notifications
  /// then only update bookkeeping; the rebuild is deferred to
  /// activation instead of rebuilding this whole page on every
  /// traffic/log notify behind the home tab.
  final bool active;

  @override
  State<StrategyPage> createState() => _StrategyPageState();
}

class _StrategyPageState extends State<StrategyPage> {
  // 匹配模拟已并入链路追踪：旧深链名仍落到合并后的唯一入口。
  // 流分类/流行为/流策略/路由链已合并进总览规则表，
  // 旧深链名落到总览，不白屏。
  late String _subPage = widget.traceOnly
      ? '链路追踪'
      : widget.initialSubPage == '匹配模拟'
          ? '链路追踪'
          : const <String>{'流分类', '流行为', '流策略', '路由链'}
                  .contains(widget.initialSubPage)
              ? '总览'
              : widget.initialSubPage ?? '总览';
  EngineController get _engine => widget.engine;
  RoutingProfile get _profile => _engine.profile;

  /// Layout/scene-fold persistence: app controller when wired,
  /// page-local fallback for isolated embeds/tests.
  StrategyLayout _localLayout = StrategyLayout.tabs;
  bool _localSceneCollapsed = true;
  bool _localFlowCollapsed = true;
  bool _contentCollapsed = false;
  String _strategyTab = '规则表';
  String _diagTab = '命中分析';

  /// Per-tab scroll offsets: switching tabs restores where
  /// each tab was left (expanded rule cards already persist
  /// in [_expandedPolicies] across tab/layout switches).
  final Map<String, double> _tabScrollOffsets = <String, double>{};

  void _switchStrategyTab(String label) {
    if (label == _strategyTab) return;
    if (_scrollController.hasClients) {
      _tabScrollOffsets[_strategyTab] = _scrollController.offset;
    }
    setState(() => _strategyTab = label);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final double target = _tabScrollOffsets[label] ?? 0;
      _scrollController.jumpTo(
        target.clamp(0, _scrollController.position.maxScrollExtent),
      );
    });
  }

  AppController? get _appController =>
      widget.controller ?? _engine.appController;
  StrategyLayout get _layout => _appController?.strategyLayout ?? _localLayout;
  bool get _sceneCollapsed =>
      _appController?.strategySceneCollapsed ?? _localSceneCollapsed;
  bool get _flowCollapsed =>
      _appController?.strategyFlowCollapsed ?? _localFlowCollapsed;

  void _setLayout(StrategyLayout layout) {
    setState(() {
      _localLayout = layout;
      _subPage = '总览';
      if (layout == StrategyLayout.tabs) _strategyTab = '规则表';
    });
    _appController?.setStrategyLayout(layout);
  }

  void _setSceneCollapsed(bool collapsed) {
    setState(() => _localSceneCollapsed = collapsed);
    _appController?.setStrategySceneCollapsed(collapsed);
  }

  void _setFlowCollapsed(bool collapsed) {
    setState(() => _localFlowCollapsed = collapsed);
    _appController?.setStrategyFlowCollapsed(collapsed);
  }

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _simController =
      TextEditingController(text: 'chat.openai.com');
  final List<ConditionRow> _simAdvancedRows = <ConditionRow>[
    ('port', TextEditingController()),
  ];
  final TextEditingController _simPackageController = TextEditingController();
  final TextEditingController _ruleSetSearch = TextEditingController();
  final TextEditingController _policySearch = TextEditingController();
  String _ruleSetQuery = '';

  /// Rule-set list filter: 全部 / 自定义.
  String _ruleSetFilter = '全部';

  static const int _ruleSetPageSize = 30;
  int _ruleSetVisibleCap = _ruleSetPageSize;
  bool _recommendedExpanded = false;

  /// Recommended sets currently downloading (by URL).
  final Set<String> _addingRecommended = <String>{};
  String _policyQuery = '';

  /// Policy/class/chain lists render at most this many rows at
  /// once (a legacy 9k-policy profile must never build 9k rows);
  /// "显示更多" raises the cap in pages.
  static const int _policyPageSize = 60;
  int _policyVisibleCap = _policyPageSize;

  Widget _showMoreRow(int shown, int total, VoidCallback onMore) {
    if (shown >= total) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Center(
        child: TextButton(
          onPressed: onMore,
          child: Text(context.pick(
              '显示更多（已显示 $shown / 共 $total）', 'Show more ($shown of $total)')),
        ),
      ),
    );
  }

  /// 命中诊断 filter: 全部 / 已命中 / 零命中 / 需关注.
  String _diagFilter = '全部';

  bool _simWhy = false;
  bool _simAdvancedExpanded = false;

  /// 链路追踪勾选参与测试的条件（持久化于 settings）：
  /// domain / app / port / network / protocol。未勾选保留
  /// 填写值但不参与判定，界面明示「不参与」。
  late Set<String> _simEnabledConditions;
  (String, String)? _simRunSummary;
  InstalledApp? _simApp;
  List<SimOutcome> _simResults = const <SimOutcome>[];
  int _simSelected = 0;
  String? _simError;
  bool _simRunning = false;

  /// Custom-template editing state is derived from the active
  /// profile identity (engine.activeUserScene / activeSceneDirty),
  /// never page memory: it survives restarts and sub-pages.

  /// 规则集速查 purpose explanation expanded (summary always
  /// visible; user asked for用途 written in-app,怕忘记）.
  bool _simLookupPurposeExpanded = false;

  /// 规则集速查 for the selected result only (batch results
  /// load on selection, so a 50-target batch never scans every
  /// rule-set 50 times).
  RulesetLookupResult? _simLookup;
  String? _simLookupTarget;
  bool _simLookupRunning = false;
  int _simLookupGeneration = 0;
  bool _simLookupShowUnknown = false;
  bool _simLookupShowMiss = false;

  /// 真实请求对照（合并后的链路追踪）：判定出口的直连握手
  /// 实测，与判定路径并排显示。只测选中结果，批量切换时重测。
  String? _simProbeTarget;
  bool _simProbeRunning = false;
  (String, String)? _simProbeLine;
  int _simProbeGeneration = 0;

  /// Expanded pool ids (view-only state).
  final Set<String> _expandedPools = <String>{};

  /// Expanded rule-card ids; collapsed by default to one
  /// line of 走向 （名称 → 出口）, tap expands the full-width
  /// 处置/匹配/出口/当前 fields and the single edit button.
  final Set<String> _expandedPolicies = <String>{};

  /// Expanded single-exit row ids (policy id).
  final Set<String> _expandedSingles = <String>{};

  String _exitKindFilter = '全部';

  bool _poolSpeedTesting = false;
  int _poolSpeedDone = 0;
  int _poolSpeedTotal = 0;

  /// 测速本池 from the shared pool panel: same sweep + reporting
  /// as the proxy page (urltest while connected, TCP otherwise).
  Future<void> _speedTestPool(ExitGroup group, List<ExitNode> nodes) async {
    final AppController? controller = widget.controller;
    if (_poolSpeedTesting || controller == null) return;
    final Map<String, ExitNode> byId = <String, ExitNode>{
      for (final ExitNode n in nodes) n.id: n,
    };
    setState(() {
      _poolSpeedTesting = true;
      _poolSpeedDone = 0;
      _poolSpeedTotal = group.candidateIds.length;
    });
    await runPoolSpeedTest(
      context,
      controller: controller,
      engine: _engine,
      targets: <ExitNode>[
        for (final String id in group.candidateIds)
          if (byId[id] != null) byId[id]!,
      ],
      scopeLabel: '本池',
      poolId: group.id,
      onProgress: (int done, int total) {
        if (mounted) {
          setState(() {
            _poolSpeedDone = done;
            _poolSpeedTotal = total;
          });
        }
      },
    );
    if (mounted) setState(() => _poolSpeedTesting = false);
  }

  /// 测速本池 inside the rule editor while a pool draft is
  /// changed: sweep the draft's member nodes only, never the
  /// stored pool's urltest group (poolId null), so probing a
  /// draft cannot re-pick the original pool's exit.
  Future<void> _speedTestDraftPool(
      ExitGroup group, List<ExitNode> nodes) async {
    final AppController? controller = widget.controller;
    if (_poolSpeedTesting || controller == null) return;
    final Map<String, ExitNode> byId = <String, ExitNode>{
      for (final ExitNode n in nodes) n.id: n,
    };
    setState(() {
      _poolSpeedTesting = true;
      _poolSpeedDone = 0;
      _poolSpeedTotal = group.candidateIds.length;
    });
    await runPoolSpeedTest(
      context,
      controller: controller,
      engine: _engine,
      targets: <ExitNode>[
        for (final String id in group.candidateIds)
          if (byId[id] != null) byId[id]!,
      ],
      scopeLabel: '草稿池',
      onProgress: (int done, int total) {
        if (mounted) {
          setState(() {
            _poolSpeedDone = done;
            _poolSpeedTotal = total;
          });
        }
      },
    );
    if (mounted) setState(() => _poolSpeedTesting = false);
  }

  static String _actionLabel(FlowActionType type) => switch (type) {
        FlowActionType.route => '代理',
        FlowActionType.direct => '直连',
        FlowActionType.block => '拦截',
        FlowActionType.reject => '拦截',
        FlowActionType.dns => 'DNS',
      };

  /// Full match detail for the rule card: every condition
  /// group's actual values, never a count-only summary, so
  /// 匹配 reads complete on the card (the card text wraps in
  /// full, nothing is ellipsised away).
  String _classDetail(FlowClass c) {
    final List<String> parts = <String>[
      if (c.ruleSetTags.isNotEmpty) '规则集 ${c.ruleSetTags.join('、')}',
      if (c.domainSuffixes.isNotEmpty) '后缀 ${c.domainSuffixes.join('、')}',
      if (c.domains.isNotEmpty) '域名 ${c.domains.join('、')}',
      if (c.domainKeywords.isNotEmpty) '关键词 ${c.domainKeywords.join('、')}',
      if (c.domainRegexes.isNotEmpty) '域名正则 ${c.domainRegexes.join('、')}',
      if (c.ipCidrs.isNotEmpty) 'IP 段 ${c.ipCidrs.join('、')}',
      if (c.ports.isNotEmpty) '端口 ${c.ports.join('/')}',
      if (c.portRanges.isNotEmpty) '端口范围 ${c.portRanges.join('、')}',
      if (c.protocols.isNotEmpty) '协议 ${c.protocols.join('/')}',
      if (c.networks.isNotEmpty) '网络 ${c.networks.join('/')}',
      if (c.processNames.isNotEmpty) '进程 ${c.processNames.join('、')}',
      if (c.processPaths.isNotEmpty) '进程路径 ${c.processPaths.join('、')}',
      if (c.packageNames.isNotEmpty) '应用 ${c.packageNames.join('、')}',
      if (c.wifiSsids.isNotEmpty) 'Wi-Fi ${c.wifiSsids.join('、')}',
      if (c.sourceIpCidrs.isNotEmpty) '源 IP ${c.sourceIpCidrs.join('、')}',
      if (c.sourcePorts.isNotEmpty) '源端口 ${c.sourcePorts.join('/')}',
      if (c.ipIsPrivate != null) c.ipIsPrivate! ? '私有 IP' : '公网 IP',
    ];
    if (parts.isEmpty) return '兜底匹配全部流量';
    final String logic = c.conditionCount > 1
        ? ' · ${c.logic == FlowLogic.and ? '全部命中' : '任一命中'}'
        : '';
    return '${parts.join(' · ')}$logic${c.invert ? ' · 取反' : ''}';
  }

  /// 当前 for the rule card: the engine's one current-exit
  /// resolver for a pool-bound rule (same truth as home / pool
  /// cards, basis named), the pinned node itself for an
  /// effective single-node pin, and the plain disposition for
  /// direct / block / DNS rules. Never a stored pin dressed up
  /// as the pool's current node.
  String _policyCurrentLabel(
      FlowPolicy policy, ExitPool? exitPool, bool effectivePin) {
    switch (policy.action.type) {
      case FlowActionType.direct:
        return '本机直连';
      case FlowActionType.block:
      case FlowActionType.reject:
        return '拦截';
      case FlowActionType.dns:
        return 'DNS';
      case FlowActionType.route:
        break;
    }
    if (effectivePin) {
      return switch (policy.directNodeId) {
        kDirectMemberId => '直连',
        kRejectMemberId => '拦截',
        _ => _nodeById(policy.directNodeId)?.name ??
            '失效节点（${policy.directNodeId}）',
      };
    }
    if (exitPool == null) return '出口池失效或未绑定';
    final CurrentExit current = _engine.currentExitOf(exitPool);
    return switch (current.basis) {
      CurrentExitBasis.direct => '直连',
      CurrentExitBasis.reject => '拦截',
      CurrentExitBasis.none =>
        _engine.poolMembers(exitPool).isEmpty ? '暂无节点' : '未选（暂无可用或未测速）',
      _ => '${current.node!.name}（${current.basisLabel}）',
    };
  }

  /// Dispositions only. Pool modes live on the pool.
  static const List<(String, String, String, IconData, Color)> _behaviourDefs =
      <(String, String, String, IconData, Color)>[
    ('direct', '直连', '本机直连', Icons.arrow_forward, AppColors.catGreen),
    ('proxy', '代理', '走下面选的出口', Icons.alt_route, AppColors.catIndigo),
    ('block', '拦截', '拒绝连接', Icons.block, AppColors.catRed),
  ];

  bool _policyHasBehaviour(FlowPolicy policy, String key) => switch (key) {
        'direct' => policy.action.type == FlowActionType.direct,
        'block' => policy.action.type == FlowActionType.block ||
            policy.action.type == FlowActionType.reject,
        'failover' => policy.action.type == FlowActionType.route &&
            _selectorOfPolicy(policy) == SelectorType.failover,
        'loadBalance' => policy.action.type == FlowActionType.route &&
            _selectorOfPolicy(policy) == SelectorType.loadBalance,
        _ => policy.action.type == FlowActionType.route,
      };

  /// Simple group model: a rule's effective mode is its bound
  /// pool's mode — the one exception is a direct single-node
  /// pin stored on the rule (manual + selectedNodeId), which
  /// never creates a pool.
  SelectorType _selectorOfPolicy(FlowPolicy policy) {
    if (policy.hasDirectPin) return SelectorType.manual;
    return _profile.poolOrPreservedById(policy.poolId)?.selectorType ??
        policy.selectorType;
  }

  String _behaviourLabelOf(FlowPolicy policy) {
    for (final def in _behaviourDefs) {
      if (def.$1 != 'proxy' && _policyHasBehaviour(policy, def.$1)) {
        return def.$2;
      }
    }
    return _actionLabel(policy.action.type);
  }

  int _behaviourCount(String key) =>
      _profile.policies.where((p) => _policyHasBehaviour(p, key)).length;

  List<_Pool> get _pools => _profile.pools
          .where((ExitPool pool) =>
              !_profile.isRetainedPinPool(pool) && !pool.isBuiltinTemplatePool)
          .map((ExitPool pool) {
        final List<FlowPolicy> bound =
            _profile.policies.where((p) => p.poolId == pool.id).toList();
        return _Pool(
          id: pool.id,
          name: pool.name,
          regionCode: pool.includeAll
              ? 'ALL'
              : (pool.regionFilter.isEmpty
                  ? '自定义'
                  : pool.regionFilter.join('/')),
          memberIds:
              _engine.poolMembers(pool).map((ProxyNode n) => n.id).toList(),
        )
          ..enabled = bound.isEmpty || bound.any((p) => p.enabled)
          ..expanded = _expandedPools.contains(pool.id);
      }).toList();

  RoutingProfile? _ruleSetsCacheProfile;
  List<_RuleSet>? _ruleSetsCache;

  /// Memoised by profile identity: progress notifies during an
  /// update rebuild the page many times while the profile object
  /// is unchanged, and recomputing rows scans every policy per set.
  List<_RuleSet> get _ruleSets {
    if (identical(_ruleSetsCacheProfile, _profile) && _ruleSetsCache != null) {
      return _ruleSetsCache!;
    }
    final List<_RuleSet> computed = _computeRuleSets();
    _ruleSetsCacheProfile = _profile;
    _ruleSetsCache = computed;
    return computed;
  }

  List<_RuleSet> _computeRuleSets() {
    final Map<String, List<RuleSetRef>> byLogical =
        <String, List<RuleSetRef>>{};
    for (final RuleSetRef r in _profile.ruleSets) {
      byLogical.putIfAbsent(r.logicalTag, () => <RuleSetRef>[]).add(r);
    }
    return byLogical.entries.map((entry) {
      final List<RuleSetRef> variants = entry.value;
      // Representative variant: a user-added set wins (its name /
      // entry count / error are the interesting ones), else the
      // first enabled source variant.
      final RuleSetRef ref = variants.firstWhere(
        (r) => r.sourceId == 'custom-single',
        orElse: () => variants.firstWhere(
          (r) => r.enabled,
          orElse: () => variants.first,
        ),
      );
      final int refs = _profile.policies
          .where((p) => p.flowClass.ruleSetTags.contains(ref.logicalTag))
          .length;
      String? displayName;
      int? entryCount;
      String? lastError;
      DateTime? updatedAt;
      int? sizeBytes;
      for (final RuleSetRef v in variants) {
        if (displayName == null &&
            v.displayName != null &&
            v.displayName!.trim().isNotEmpty) {
          displayName = v.displayName!.trim();
        }
        entryCount ??= v.entryCount;
        if (lastError == null &&
            v.lastError != null &&
            v.lastError!.trim().isNotEmpty) {
          lastError = v.lastError!.trim();
        }
        if (v.updatedAt != null &&
            (updatedAt == null || v.updatedAt!.isAfter(updatedAt))) {
          updatedAt = v.updatedAt;
        }
        if (v.sizeBytes != null) {
          sizeBytes = (sizeBytes ?? 0) + v.sizeBytes!;
        }
      }
      final String host = Uri.tryParse(ref.url ?? '')?.host ?? '';
      final bool isCustom = ref.sourceId == 'custom-single';
      final bool unsupported =
          _engine.unsupportedRuleSetTags.contains(ref.logicalTag);
      final String sourceLabel = isCustom
          ? '自定义添加'
          : variants
              .map((v) => _engine.rulesetSourceLabel(v.sourceId))
              .toSet()
              .join(' + ');
      final int staleDays =
          updatedAt == null ? 0 : DateTime.now().difference(updatedAt).inDays;
      // Binding: policies referencing this set. The primary one
      // (enabled first, then chain order) decides which purpose
      // group the row sits under: direct -> 国内直连, reject ->
      // 拦截, route -> its proxy category; a custom set bound to
      // nothing is 自定义未绑定.
      final List<(int, FlowPolicy)> binding = <(int, FlowPolicy)>[
        for (int i = 0; i < _profile.policies.length; i++)
          if (_profile.policies[i].flowClass.ruleSetTags
              .contains(ref.logicalTag))
            (i, _profile.policies[i]),
      ]..sort((a, b) {
          final int byEnabled = (a.$2.enabled ? 0 : 1) - (b.$2.enabled ? 0 : 1);
          return byEnabled != 0 ? byEnabled : a.$1 - b.$1;
        });
      final FlowPolicy? primary = binding.isEmpty ? null : binding.first.$2;
      final String bindingLabel = primary == null
          ? (isCustom ? '未绑定' : '未被分类引用')
          : (refs > 1
              ? '绑定 ${primary.name} 等 $refs 个分类'
              : '绑定 ${primary.name}');
      final (String groupLabel, int groupOrder) = () {
        if (primary == null) {
          if (isCustom) return ('自定义未绑定', 90);
          final String t = ref.logicalTag.toLowerCase();
          if (t.contains('ads')) return ('拦截', 80);
          if (t.endsWith('-cn') || t.contains('private')) {
            return ('国内直连', 10);
          }
          return ('代理分类', 20);
        }
        switch (primary.action.type) {
          case FlowActionType.direct:
            return ('国内直连', 10);
          case FlowActionType.block:
          case FlowActionType.reject:
            return ('拦截', 80);
          default:
            // Auto-created policy named after the set itself:
            // generic proxy group. Bound to a named category:
            // shown under that category.
            final bool autoOwn = primary.flowClass.ruleSetTags.length == 1 &&
                (primary.id.startsWith('pol-custom-') ||
                    primary.name == displayName);
            return autoOwn
                ? ('代理分类', 20)
                : ('代理分类 · ${primary.name}', 30 + binding.first.$1);
        }
      }();
      return _RuleSet(
        ref.logicalTag,
        displayName ?? ref.logicalTag,
        unsupported
            ? '该来源不支持 · 保留原地址'
            : (ref.path != null && ref.path!.isNotEmpty ? '本地缓存' : '远程'),
        variants.length,
        updatedAt == null
            ? '尚未下载'
            : '更新于 ${updatedAt.month}/${updatedAt.day} '
                '${updatedAt.hour.toString().padLeft(2, '0')}:'
                '${updatedAt.minute.toString().padLeft(2, '0')}',
        refs,
      )
        // A category counts as on when any source variant is
        // checked; toggling it adjusts every variant at once.
        ..enabled = variants.any((r) => r.enabled)
        ..enabledCount = variants.where((r) => r.enabled).length
        ..displayName = displayName
        ..host = host
        ..lastSource = ref.lastSource
        ..sourceLabel = sourceLabel
        ..entryCount = entryCount
        ..sizeLabel = sizeBytes == null ? '' : _formatBytes(sizeBytes)
        ..updatedAt = updatedAt
        ..lastError = lastError
        ..staleDays = staleDays
        ..isCustom = isCustom
        ..myRecommended = variants.any((v) => v.myRecommended)
        ..format = ref.format
        ..bindingLabel = bindingLabel
        ..isBound = primary != null
        ..groupLabel = groupLabel
        ..groupOrder = groupOrder
        ..searchText =
            '${displayName ?? ''} ${ref.logicalTag} $host ${ref.url ?? ''} '
                    '$sourceLabel $bindingLabel $groupLabel ${variants.any((v) => v.myRecommended) ? '我的推荐' : ''}'
                .toLowerCase();
    }).toList();
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(bytes >= 102400 ? 0 : 1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// Last profile object seen, for the apply-status band: a new
  /// identity means an edit was saved (every engine mutation
  /// replaces the profile and persists it). [_lastChangeAt] /
  /// [_changeWhileConnected] let the band report the real apply
  /// state (saved locally / hot-reloading / hot-reloaded / failed /
  /// applies on next connect) instead of pretending.
  RoutingProfile? _seenProfile;
  DateTime? _lastChangeAt;
  bool _changeWhileConnected = false;

  /// One-shot rebuild at the banner's receipt grace deadline, so
  /// a change whose reload receipt never arrives (dropped queue,
  /// non-reload profile bump) flips to the timeout text instead
  /// of hanging in "热重载中，等内核受理…" until some unrelated
  /// engine notify happens to rebuild the page.
  Timer? _applyBandTimer;

  Duration get _applyBandGrace =>
      _engine.reloadAckTimeout + const Duration(seconds: 20);

  @override
  void initState() {
    super.initState();
    _seenProfile = _engine.profile;
    _simEnabledConditions = _engine.traceEnabledConditions;
    if (widget.simDomain?.isNotEmpty ?? false) {
      _simController.text = widget.simDomain!;
      _simEnabledConditions.add('domain');
    }
    _engine.addListener(_onEngineChanged);
    if (widget.ruleRequestId > 0) {
      _handledRuleRequestId = widget.ruleRequestId;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openPrefilledRule());
    }
  }

  int _handledRuleRequestId = 0;

  void _openPrefilledRule() {
    if (!mounted || widget.traceOnly) return;
    if (_subPage != '总览') {
      setState(() => _subPage = '总览');
    }
    _editPolicy(
      null,
      prefillName: widget.rulePrefillName,
      prefillDomain: widget.rulePrefillDomain,
      prefillPackage: widget.rulePrefillPackage,
      prefillDomains: widget.rulePrefillDomains,
      prefillPackages: widget.rulePrefillPackages,
    );
  }

  void _onEngineChanged() {
    if (!identical(_seenProfile, _engine.profile)) {
      _seenProfile = _engine.profile;
      _lastChangeAt = DateTime.now();
      _changeWhileConnected = _engine.connected;
      _applyBandTimer?.cancel();
      if (_changeWhileConnected) {
        _applyBandTimer = Timer(_applyBandGrace, () {
          if (!mounted) return;
          // Off-tab: the activation rebuild picks it up.
          if (widget.active) setState(() {});
        });
      }
    }
    // Off-tab changes need no flag: activation rebuilds the
    // page (parent passes active=true), reading live state.
    if (mounted && widget.active) setState(() {});
  }

  @override
  void dispose() {
    _applyBandTimer?.cancel();
    _engine.removeListener(_onEngineChanged);
    _scrollController.dispose();
    _simController.dispose();
    _simPackageController.dispose();
    for (final ConditionRow r in _simAdvancedRows) {
      r.$2.dispose();
    }
    _ruleSetSearch.dispose();
    _policySearch.dispose();
    super.dispose();
  }

  /// Shared delete confirmation. Returns true only on explicit
  /// 删除 tap; barrier/back dismiss counts as cancel.
  Future<bool> _confirmDelete({
    required String title,
    required String body,
  }) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style:
                TextButton.styleFrom(foregroundColor: context.palette.danger),
            child: Text(context.tr('删除')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// Confirmation toast with a real 撤销 action (6s window). The
  /// undo closure must restore only the deleted item against the
  /// *current* profile, never a whole stale profile snapshot.
  void _showUndoSnackBar(String message, VoidCallback onUndo) =>
      showSkyUndoSnackBar(context, message, onUndo: onUndo);

  /// Discard-draft confirmation for editor sheets. Returns true
  /// when the sheet may close (clean, or user chose 放弃修改).
  Future<bool> _confirmDiscard(BuildContext sheetContext) async {
    final bool? ok = await showDialog<bool>(
      context: sheetContext,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('放弃未保存的修改？', 'Discard unsaved changes?')),
        content: Text(context.pick(
          '这个表单有还没保存的改动，关闭后将丢失。',
          'This form has unsaved changes that will be lost if you close it.',
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.pick('继续编辑', 'Keep editing')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style:
                TextButton.styleFrom(foregroundColor: context.palette.danger),
            child: Text(context.pick('放弃修改', 'Discard')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// Wraps an editor sheet so system back / barrier tap / drag
  /// dismiss cannot silently drop a dirty draft: [dirty] is read
  /// at pop time, and a dirty sheet asks first. Imperative
  /// `Navigator.pop(result)` (save / delete / confirmed cancel)
  /// bypasses PopScope, so those paths keep working.
  Widget _draftGuard({
    required BuildContext sheetContext,
    required bool Function() dirty,
    required Widget child,
  }) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        if (didPop) return;
        if (!dirty() || await _confirmDiscard(sheetContext)) {
          if (sheetContext.mounted) Navigator.of(sheetContext).pop();
        }
      },
      child: child,
    );
  }

  /// Cancel-button handler for guarded sheets: same discard check
  /// as back/barrier, then pop with no result.
  Future<void> _cancelSheet(
    BuildContext sheetContext,
    bool Function() dirty,
  ) async {
    if (!dirty() || await _confirmDiscard(sheetContext)) {
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
    }
  }

  /// Search field with a real clear button (shown only while a
  /// query is present); clearing also restores drag-reorder.
  Widget _searchField({
    required TextEditingController controller,
    required String query,
    required String hint,
    required ValueChanged<String> onChanged,
  }) {
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: skyOutlineInputDecoration(
        context,
        hint: hint,
        icon: Icons.search,
      ).copyWith(
        suffixIcon: query.isEmpty
            ? null
            : IconButton(
                tooltip: context.pick('清空搜索', 'Clear search'),
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
      ),
    );
  }

  /// Apply-status band: derived only from real signals — profile
  /// identity changes (saved + persisted by the engine), kernel
  /// state, connect time, and the engine's hot-reload receipt
  /// (requested / accepted / applied / rolled-back / timed-out).
  /// It never claims a reload succeeded before the kernel
  /// applied it, and a receipt that never arrives ends in the
  /// timeout text after [_applyBandGrace] instead of hanging.
  /// (The old log-text scan could never match the engine's
  /// "配置热重载已生效" line against its "配置已热重载" success
  /// predicate, and hung in 热重载中 whenever no outcome line
  /// landed after the change.)
  Widget _applyStatusBand() {
    final DateTime? changedAt = _lastChangeAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final String at = changedAt == null
        ? ''
        : ' ${two(changedAt.hour)}:${two(changedAt.minute)}';
    final (IconData icon, Color color, String text) = () {
      if (_engine.busy) {
        return (
          Icons.hourglass_top_outlined,
          context.palette.warning,
          context.pick(
            '已保存到本地 · 内核启动/停止中，生效以连接结果为准',
            'Saved locally · core is starting/stopping; effect follows the connection result',
          ),
        );
      }
      if (_engine.connected) {
        if (changedAt != null && _changeWhileConnected) {
          final ReloadReceipt receipt = _engine.lastReloadReceipt;
          // A receipt stamped before this change belongs to an
          // earlier edit; this change's pass has not reported
          // yet (or never will — the grace deadline covers it).
          final bool current = !receipt.at.isBefore(changedAt);
          final bool graceExpired =
              DateTime.now().difference(changedAt) > _applyBandGrace;
          if (current && !receipt.isPending) {
            return switch (receipt.state) {
              ReloadReceiptState.applied => (
                  Icons.check_circle_outline,
                  context.palette.success,
                  context.pick(
                    '已保存$at · 已热重载生效',
                    'Saved$at · hot-reloaded and in effect',
                  ),
                ),
              ReloadReceiptState.rolledBack => (
                  Icons.error_outline,
                  context.palette.danger,
                  context.pick(
                    '已保存$at · 热重载未生效：内核已回滚到上一配置（见日志中心）',
                    'Saved$at · hot reload rolled back to the previous config',
                  ),
                ),
              ReloadReceiptState.timedOut => (
                  Icons.error_outline,
                  context.palette.warning,
                  context.pick(
                    '已保存$at · 热重载回执超时，未确认生效，请留意实际出口（见日志中心）',
                    'Saved$at · hot-reload ack timed out; effect unconfirmed',
                  ),
                ),
              _ => (
                  Icons.error_outline,
                  context.palette.danger,
                  context.pick(
                    '已保存$at · 热重载未生效：${receipt.message ?? '内核未受理'}（见日志中心）',
                    'Saved$at · hot reload did not take effect: ${receipt.message ?? ''}',
                  ),
                ),
            };
          }
          if (graceExpired) {
            return (
              Icons.error_outline,
              context.palette.warning,
              context.pick(
                '已保存$at · 热重载回执超时，未确认生效，请留意实际出口（见日志中心）',
                'Saved$at · hot-reload ack timed out; effect unconfirmed',
              ),
            );
          }
          return (
            Icons.sync_outlined,
            context.palette.warning,
            context.pick(
              current && receipt.state == ReloadReceiptState.accepted
                  ? '已保存$at · 热重载已受理，等内核生效回执…'
                  : '已保存$at · 热重载中，等内核受理…',
              'Saved$at · hot-reloading, waiting for the core…',
            ),
          );
        }
        if (changedAt != null &&
            _engine.connectedSince != null &&
            !_engine.connectedSince!.isBefore(changedAt)) {
          return (
            Icons.check_circle_outline,
            context.palette.success,
            context.pick(
              '已保存$at · 已随本次连接生效',
              'Saved$at · in effect since this connection',
            ),
          );
        }
        return (
          Icons.check_circle_outline,
          context.palette.success,
          context.pick(
            '已连接 · 改动保存后自动热重载，受理结果显示在这里',
            'Connected · edits hot-reload on save; the result shows here',
          ),
        );
      }
      if (changedAt != null) {
        return (
          Icons.save_outlined,
          context.palette.warning,
          context.pick(
            '已保存$at到本地 · 未连接，连接后生效',
            'Saved$at locally · not connected, applies on connect',
          ),
        );
      }
      return (
        Icons.save_outlined,
        context.palette.textSecondary,
        context.pick(
          '未连接 · 改动先保存到本地，连接后生效',
          'Not connected · edits save locally and apply on connect',
        ),
      );
    }();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md, vertical: AppSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: AppText.of(context)
                  .bodySmall(context.palette.textPrimary)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (_engine.rulesetUpdating)
            Flexible(
              child: Text(
                context.pick('规则集更新中', 'Updating rule sets'),
                textAlign: TextAlign.right,
                style: AppText.of(context).caption(),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool overview = _subPage == '总览';
    // System back on a sub-page returns to the overview instead of
    // leaving the app. TickerMode is false while another tab is
    // selected (IndexedStack), so a hidden strategy page never
    // intercepts back presses meant for the visible tab. Sheets
    // are their own routes and still close first.
    final bool visible = TickerMode.of(context);
    // Bottom padding must clear the floating nav (70 tall + 10
    // gap, see AppSpacing.floatingNavClearance) plus the device
    // safe-area inset the nav floats above; the fixed
    // pageBottom alone is short on large-inset devices.
    final double navClearance = AppSpacing.floatingNavClearance +
        MediaQuery.viewPaddingOf(context).bottom +
        AppSpacing.lg;
    final double bottomPadding = navClearance > AppSpacing.pageBottom
        ? navClearance
        : AppSpacing.pageBottom;
    // Local button themes: every in-page text/outlined/icon
    // button keeps a >=44 tap target (Material defaults are
    // 40); per-button styles still merge over these.
    return Theme(
      data: Theme.of(context).copyWith(
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
        ),
      ),
      child: PopScope(
        // traceOnly is a route pushed from 工具： system back must
        // pop that route back to 工具， not switch this pushed
        // copy to the 策略 overview in place.
        canPop: widget.traceOnly || overview || !visible,
        onPopInvokedWithResult: (bool didPop, Object? result) {
          if (!didPop && visible && !overview && !widget.traceOnly) {
            _goTo('总览');
          }
        },
        child: ListView(
          // Keyed by sub-page so each page starts at its own top
          // instead of inheriting the previous page's scroll offset.
          key: ValueKey<String>(_subPage),
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.page,
            AppSpacing.page,
            bottomPadding,
          ),
          children: <Widget>[
            if (overview) ...<Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      context.tr('策略'),
                      style: AppText.of(context)
                          .pageTitle()
                          .copyWith(fontSize: AppType.hero, height: 1.15),
                    ),
                  ),
                  _strategyPaletteMenu(),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              _applyStatusBand(),
              const SizedBox(height: AppSpacing.s18),
              ..._overviewContent(),
            ] else
              _sectionTemplate(_subPage, showBack: true),
          ],
        ),
      ),
    );
  }

  /// 分区内容本体：页签版与一页滚动版子页共用同一份，
  /// 出口池 / 规则集 / 诊断不另造变体。
  List<Widget> _sectionContent(String page) {
    switch (page) {
      case '出口池':
        return <Widget>[_poolsCard()];
      case '规则集':
        return <Widget>[_ruleSetsCard()];
      case '诊断':
        return _diagnosticsContent();
      case '命中分析':
        return <Widget>[_hitsCard()];
      case '链路追踪':
        return <Widget>[_simulatorCard(showHeader: false)];
      default:
        return <Widget>[_policyCardStream()];
    }
  }

  /// 子页模板（唯一一份）：[返回链] → 分区头（标题+
  /// 副标题+新建胶囊）→ 内容。页签版 showBack=false
  /// 直接嵌在页签下；一页滚动版点进去 showBack=true。
  Widget _sectionTemplate(String page, {required bool showBack}) {
    return Column(
      key: ValueKey<String>('strategy-section-template-$page'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showBack) ...<Widget>[
          _backLink(),
          const SizedBox(height: AppSpacing.sm),
        ],
        _sectionHeader(page),
        const SizedBox(height: AppSpacing.md),
        if (showBack) ...<Widget>[
          _applyStatusBand(),
          const SizedBox(height: AppSpacing.s18),
        ],
        ..._sectionContent(page),
      ],
    );
  }

  /// Page-title palette: 布局 / 折叠 / 外观 three sections.
  /// Layout choice and scene/flow fold defaults live here only
  /// (settings entry removed); appearance edits the strategy
  /// scope (follows global, single-page override).
  Widget _strategyPaletteMenu() {
    Widget header(String zh, String en) => Text(
          context.pick(zh, en),
          style: AppText.of(context).caption().copyWith(
                fontWeight: FontWeight.w700,
                color: context.palette.textSecondary,
              ),
        );
    return PopupMenuButton<String>(
      key: const ValueKey<String>('strategy-palette-menu'),
      tooltip: context.pick('策略页样式', 'Strategy style'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onSelected: (String picked) {
        if (picked.startsWith('layout:')) {
          _setLayout(StrategyLayout.fromName(picked.substring(7)));
        } else if (picked == 'fold:scene') {
          _setSceneCollapsed(!_sceneCollapsed);
        } else if (picked == 'fold:flow') {
          _setFlowCollapsed(!_flowCollapsed);
        } else if (picked == 'appearance') {
          showCardStyleEditorSheet(
            context,
            scope: CardStyleScope.strategy,
            slotLabel: context.pick('策略页', 'Strategy'),
          );
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(enabled: false, child: header('布局', 'Layout')),
        for (final StrategyLayout layout in StrategyLayout.values)
          CheckedPopupMenuItem<String>(
            key: ValueKey<String>('strategy-layout-${layout.name}'),
            value: 'layout:${layout.name}',
            checked: layout == _layout,
            child: Text(context.pick(layout.label, layout.labelEn)),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(enabled: false, child: header('折叠', 'Folding')),
        CheckedPopupMenuItem<String>(
          key: const ValueKey<String>('strategy-fold-scene'),
          value: 'fold:scene',
          checked: _sceneCollapsed,
          child: Text(context.pick('场景卡折叠', 'Scene card collapsed')),
        ),
        CheckedPopupMenuItem<String>(
          key: const ValueKey<String>('strategy-fold-flow'),
          value: 'fold:flow',
          checked: _flowCollapsed,
          child: Text(context.pick('走向卡折叠', 'Flow card collapsed')),
        ),
        if (context.hasCardStyleProvider) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
              enabled: false, child: header('外观', 'Appearance')),
          PopupMenuItem<String>(
            key: const ValueKey<String>('strategy-appearance'),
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

  List<Widget> _sceneAndDraft() => <Widget>[
        _sceneCard(),
        if (_engine.activeSceneDirty) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _customDraftBanner(),
        ],
      ];

  List<Widget> _overviewContent() {
    switch (_layout) {
      case StrategyLayout.scroll:
        return <Widget>[
          ..._sceneAndDraft(),
          const SizedBox(height: AppSpacing.md),
          _trafficFlowCard(),
          const SizedBox(height: AppSpacing.md),
          _contentCard(
            title: context.pick('规则表', 'Rule table'),
            subtitle: context.pick(
                '自上而下 · 首中即停', 'Top-down · first match wins'),
            summary: context.pick('规则表', 'Rule table'),
            children: <Widget>[_policyCardStream()],
          ),
        ];
      case StrategyLayout.tabs:
        // 规则表保留内容卡本体：卡头直接是分区名+副标题，
        // 等宽四页签在卡头下，规则表本体原样。
        if (_strategyTab == '规则表') {
          return <Widget>[
            ..._sceneAndDraft(),
            const SizedBox(height: AppSpacing.md),
            _trafficFlowCard(),
            const SizedBox(height: AppSpacing.md),
            _contentCard(
              title: context.pick('规则表', 'Rule table'),
              subtitle: context.pick(
                  '自上而下 · 首中即停', 'Top-down · first match wins'),
              summary:
                  context.pick('当前 $_strategyTab', 'Current: $_strategyTab'),
              children: <Widget>[
                _strategyTabs(),
                const SizedBox(height: AppSpacing.lg),
                _policyCardStream(),
              ],
            ),
          ];
        }
        // 出口池 / 规则集 / 诊断去掉内容区大卡嵌套外壳：
        // 只留等宽页签 + 子页头部（标题/副标题/新建）+ 列表，
        // 与一页滚动版子页共用同一头部与列表组件。
        return <Widget>[
          ..._sceneAndDraft(),
          const SizedBox(height: AppSpacing.md),
          _trafficFlowCard(),
          const SizedBox(height: AppSpacing.md),
          _strategyTabs(),
          const SizedBox(height: AppSpacing.lg),
          _sectionTemplate(_strategyTab, showBack: false),
        ];
    }
  }

  /// 内容区卡（策略页第三卡，仅规则表保留）：默认展开，
  /// 卡头直接是当前分区名 + 一句副标题，不再叠「内容区」
  /// 双标题；页签版等宽四页签在卡头下。规则表本体整块
  /// 复用 [_policyCardStream]，一行不改。折叠只留摘要。
  Widget _contentCard({
    required String title,
    required String subtitle,
    required String summary,
    required List<Widget> children,
  }) {
    final ResolvedCardStyle? style =
        _cardStyle(CardStyleScope.strategy, 'strategy.flow');
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
    final Widget summaryWidget =
        Text(summary, style: AppText.of(context).bodySmall());
    if (style == null) {
      return KeyedSubtree(
        key: const ValueKey<String>('strategy-content-card'),
        child: _plainCard(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm, vertical: AppSpacing.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _plainBlockHeader(
              title,
              collapsed: _contentCollapsed,
              onCollapsed: (bool c) => setState(() => _contentCollapsed = c),
              foldKey: const ValueKey<String>('strategy-content-fold'),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              subtitle,
              style: AppText.of(context)
                  .bodySmall(context.palette.textSecondary),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_contentCollapsed) summaryWidget else body,
          ],
        ),
        ),
      );
    }
    return SkyCard(
      key: const ValueKey<String>('strategy-content-card'),
      style: style,
      title: title,
      subtitle: subtitle,
      trailing: CardStyleEntryButton(
        slotId: 'strategy.flow',
        slotLabel: context.pick('策略内容区卡', 'Strategy Content Card'),
        scope: CardStyleScope.strategy,
        compact: true,
      ),
      collapsible: true,
      expanded: !_contentCollapsed,
      onExpansionChanged: (bool e) => setState(() => _contentCollapsed = !e),
      foldKey: const ValueKey<String>('strategy-content-fold'),
      collapsedSummary: summaryWidget,
      ignoreFixedHeight: true,
      keepHeaderControlsInline: true,
      contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.cardPadding),
      child: body,
    );
  }

  Widget _strategyTabs() {
    final List<(String, String)> tabs = <(String, String)>[
      (
        '规则表',
        '${_profile.policies.where((p) => p.enabled).length}/${_profile.policies.length}'
      ),
      ('出口池', '${_profile.pools.length}'),
      ('规则集', '${_ruleSets.length}'),
      ('诊断', _hitTabLabel()),
    ];
    final Widget row = IntrinsicHeight(
      child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final (String label, String sub) in tabs)
          Expanded(
            child: Material(
              color: _strategyTab == label
                  ? context.palette.primarySolid.withValues(alpha: 0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: InkWell(
                key: ValueKey<String>('strategy-tab-$label'),
                onTap: () => _switchStrategyTab(label),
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
                        context.tr(label),
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: AppText.of(context).bodySmall().copyWith(
                              fontWeight: _strategyTab == label
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: _strategyTab == label
                                  ? context.palette.primarySolid
                                  : null,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        sub,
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
    );
    return row;
  }

  /// 诊断 = 命中分析 + 链路追踪，内部分段切换，复用现有组件。
  List<Widget> _diagnosticsContent() {
    return <Widget>[
      Row(
        children: <Widget>[
          for (final String label in <String>['命中分析', '链路追踪'])
            Expanded(
              child: Padding(
                padding:
                    EdgeInsets.only(right: label == '命中分析' ? AppSpacing.sm : 0),
                child: ChoiceChip(
                  key: ValueKey<String>('strategy-diag-$label'),
                  label: SizedBox(
                    width: double.infinity,
                    child: Text(context.tr(label), textAlign: TextAlign.center),
                  ),
                  selected: _diagTab == label,
                  onSelected: (_) => setState(() => _diagTab = label),
                  showCheckmark: false,
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: AppSpacing.lg),
      if (_diagTab == '链路追踪')
        _simulatorCard(showHeader: false)
      else
        _hitsCard(),
    ];
  }

  /// 分区头部元信息：副标题一句 + 右端新建动作（无新建
  /// 操作的分区为 null）。页签版分区头与一页滚动版子页头
  /// 共用，保证两版标题/副标题/新建一致。
  (String, String?, VoidCallback?) _sectionMeta(String page) =>
      switch (page) {
        '规则集' => (
            context.pick('供流分类引用的规则集合',
                'Predefined rule collections referenced by flow classes'),
            context.tr('添加'),
            _showAddRuleSetsSheet
          ),
        '出口池' => (
            context.pick('选择器决定池内如何挑节点',
                'Candidate exits; the selector picks a node in the pool'),
            context.pick('新建', 'New'),
            () => _editPool(null)
          ),
        '诊断' => (
            context.pick('命中分析与链路追踪', 'Hit analysis and trace'),
            null,
            null
          ),
        '命中分析' => (
            context.pick('逐策略诊断：谁命中、谁零命中、为什么',
                'Per-policy diagnosis: hits, zeros and why'),
            null,
            null
          ),
        '链路追踪' => (
            context.pick('选条件看判定路径，并与真实请求对照',
                'Pick conditions to see the judged path against a real request'),
            null,
            null
          ),
        _ => ('', null, null),
      };

  /// 子页头部本体：按卡头标准收小——标题（卡头字号）+
  /// 一行副标题，右端同行小号蓝色描边「+新建」胶囊
  /// （仅真有新建操作的分区），不与页签重复大标题。
  /// 页签版直接用，一页滚动版子页在它上方再加返回链。
  Widget _sectionHeader(String page) {
    final (String subtitle, String? actionLabel, VoidCallback? onAction) =
        _sectionMeta(page);
    final Color blue = context.palette.primarySolid;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.tr(page),
                maxLines: 1,
                softWrap: false,
                style: AppText.of(context).sectionTitle(),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.of(context).caption(
                  context.palette.textSecondary,
                ),
              ),
            ],
          ),
        ),
        if (actionLabel != null && onAction != null)
          Material(
            color: AppColors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: InkWell(
              key: ValueKey<String>('strategy-section-new-$page'),
              onTap: onAction,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: Container(
                constraints: const BoxConstraints(minHeight: 36),
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(color: blue),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.add, size: 14, color: blue),
                    const SizedBox(width: AppSpacing.s3),
                    Text(
                      actionLabel,
                      style: TextStyle(
                        color: blue,
                        fontSize: AppType.bodySmall,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 返回链：仅一页滚动版子页模板带，页签版不带。
  Widget _backLink() {
    final Color blue = context.palette.primarySolid;
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
          key: const ValueKey<String>('strategy-section-back'),
          onTap: () => widget.traceOnly && Navigator.of(context).canPop()
              ? Navigator.of(context).pop()
              : _goTo('总览'),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(
                vertical: AppSpacing.xs, horizontal: AppSpacing.xxs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.chevron_left, size: 20, color: blue),
                Text(
                  context.tr(widget.traceOnly ? '工具' : '策略'),
                  style: TextStyle(
                    color: blue,
                    fontSize: AppType.bodyStrong,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
    );
  }

  /// Coloured rounded-square icon tile used by sub-page rows.
  Widget _iconTile(IconData icon, Color color,
      {double size = AppSpacing.iconTile}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Icon(icon, size: size * 0.5625, color: color),
    );
  }

  /// White card of divider-separated rows (observation sub-page list).
  Widget _rowsCard(List<Widget> rows) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        children: <Widget>[
          for (int i = 0; i < rows.length; i++) ...<Widget>[
            rows[i],
            if (i != rows.length - 1)
              Divider(
                height: 1,
                indent: 62,
                color: context.palette.border,
              ),
          ],
        ],
      ),
    );
  }

  void _goTo(String page) {
    setState(() {
      _subPage = page;
      _policyVisibleCap = _policyPageSize;
    });
    // Sub-pages share one ListView; without this the new page
    // inherits the overview scroll offset and its header starts
    // off-screen.
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  @override
  void didUpdateWidget(covariant StrategyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.simRequestId != oldWidget.simRequestId &&
        (widget.simDomain?.isNotEmpty ?? false)) {
      _simController.text = widget.simDomain!;
      _simEnabledConditions.add('domain');
      _engine.setTraceConditionEnabled('domain', true);
      _subPage = '链路追踪';
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
    }
    if (widget.ruleRequestId != oldWidget.ruleRequestId &&
        widget.ruleRequestId != _handledRuleRequestId) {
      _handledRuleRequestId = widget.ruleRequestId;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openPrefilledRule());
    }
  }

  // ------------------------------------------------------------------
  // Overview (screenshot-aligned): traffic-direction card, 2x2 main
  // tiles, secondary entry tiles. All counts/shares are derived from
  // the live profile; copy is SkyLane's own.
  // ------------------------------------------------------------------
  Widget _plainCard({required Widget child, EdgeInsets? padding}) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
      ),
      child: child,
    );
  }

  ResolvedCardStyle? _cardStyle(CardStyleScope scope, String slotId) =>
      context.hasCardStyleProvider
          ? context.resolvedCardStyle(scope: scope, slotId: slotId)
          : null;

  /// Pool-row shell: SkyCard appearance when styled, legacy
  /// muted inner card otherwise; same inner padding either way.
  Widget _poolShell(ResolvedCardStyle? style, Widget child) {
    const EdgeInsets padding = EdgeInsets.fromLTRB(
        AppSpacing.lg, AppSpacing.s14, AppSpacing.lg, AppSpacing.s14);
    if (style == null) {
      return Container(
        padding: padding,
        decoration: BoxDecoration(
          color: context.palette.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.innerCard),
          border: Border.all(color: context.palette.border),
        ),
        child: child,
      );
    }
    return SkyCard(style: style, contentPadding: padding, child: child);
  }

  Widget _cardHeader(String title, {Widget? trailing}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Text(
            title,
            style: AppText.of(context).sectionTitle().copyWith(
                fontSize: AppType.section, fontWeight: FontWeight.w700),
          ),
        ),
        if (trailing != null) Flexible(child: trailing),
      ],
    );
  }

  /// Plain-shell block header (no card-style provider): same
  /// 一头 shape — title left, fold capsule right.
  Widget _plainBlockHeader(
    String title, {
    required bool collapsed,
    required ValueChanged<bool> onCollapsed,
    required Key foldKey,
  }) {
    return Row(
      children: <Widget>[
        Expanded(child: _cardHeader(title)),
        TextButton(
          key: foldKey,
          onPressed: () => onCollapsed(!collapsed),
          child: Text(collapsed
              ? context.pick('展开', 'Expand')
              : context.pick('收起', 'Collapse')),
        ),
      ],
    );
  }

  Future<void> _showTemplates() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      // ListenableBuilder: the sheet is its own route, so the
      // page's setState never rebuilds it — without this the
      // selected scene / counts inside stay stale after applying.
      builder: (BuildContext sheetContext) => ListenableBuilder(
        listenable: _engine,
        builder: (BuildContext context, Widget? child) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.85,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.s14, AppSpacing.lg, AppSpacing.xl),
              child: _presetsCard(),
            ),
          ),
        ),
      ),
    );
  }

  /// 当前场景区块卡（卡片规矩最终版：一壳一头、三问四字段、
  /// 一钮、不重复）。折叠摘要左列 = 场景名（+已修改徽标）
  /// 一行、启用条数/兜底副行，右端小胶囊「切换场景」同行；
  /// 展开看说明、四等分处置统计、⋯ 菜单（复制为新模板/
  /// 重命名/导出/导入/恢复内置原版），底部 QUIC 状态在左、
  /// 「切换场景」在右（展开区无同一操作，保留主操作按钮）。
  /// 内置场景直接改并持久化，不自动复制；改过标「已修改」。
  Widget _sceneCard() {
    final List<FlowPolicy> enabled =
        _profile.policies.where((p) => p.enabled).toList();
    int countOf(Set<FlowActionType> types) =>
        enabled.where((p) => types.contains(p.action.type)).length;
    final int proxy = countOf(<FlowActionType>{FlowActionType.route});
    final int direct = countOf(<FlowActionType>{FlowActionType.direct});
    final int block =
        countOf(<FlowActionType>{FlowActionType.block, FlowActionType.reject});
    final bool sceneDirty = _engine.activeSceneDirty;
    final bool isUserScene = _engine.activeIsUserScene;
    final RoutingProfile? builtin = presetProfiles()
        .where((RoutingProfile r) => r.id == _profile.id)
        .firstOrNull;
    final bool builtinModified = builtin != null &&
        profileDiffLines(
          _profile,
          _engine.previewSceneSwitch(builtin.id)?.landed ?? builtin,
          actualTarget: true,
        ).isNotEmpty;
    final bool modified = sceneDirty || builtinModified;
    final (String fallbackZh, String fallbackEn) =
        strategyFallbackLabels(_profile, nodes: _engine.nodes);
    final String fallback = context.pick(fallbackZh, fallbackEn);
    final ResolvedCardStyle? style =
        _cardStyle(CardStyleScope.strategy, 'strategy.scene');

    // 主操作小胶囊：折叠摘要右端与展开底部右端共用同一
    // 样式/动作（展开区无同一操作，按规矩例外保留）。
    Widget switchCapsule(Key key) => FilledButton.tonal(
          key: key,
          onPressed: _showTemplates,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s14, vertical: AppSpacing.xs),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
                fontSize: AppType.labelLarge, fontWeight: FontWeight.w700),
          ),
          child: Text(context.tr('切换场景')),
        );
    final Widget summary = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 同行不堆叠；极窄/大字号时胶囊可收缩换行不溢出。
        final bool tight = constraints.maxWidth < 300 ||
            MediaQuery.textScalerOf(context).scale(1) > 1.6;
        final Widget capsule =
            switchCapsule(const ValueKey<String>('strategy-scene-switch'));
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      _profile.name,
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w800),
                    ),
                    if (modified)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.s9, vertical: AppSpacing.xs),
                        decoration: BoxDecoration(
                          color:
                              context.palette.warning.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        child: Text(
                          context.pick('已修改', 'Modified'),
                          style: TextStyle(
                              color: context.palette.warning,
                              fontSize: AppType.label,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  context.pick(
                    '启用 ${enabled.length}/${_profile.policies.length} 条 · 兜底$fallback',
                    '${enabled.length}/${_profile.policies.length} enabled · Fallback: $fallback',
                  ),
                  style: AppText.of(context).bodySmall(),
                ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            if (tight) Flexible(child: capsule) else capsule,
          ],
        );
      },
    );

    // 四等分统计：标签在上、数值在下，兜底去向池名完整
    // 换行不截断。
    Widget stat(String value, String label, {bool last = false}) => Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: last ? 0 : AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.xxs),
                Text(value,
                    style: AppText.of(context).body().copyWith(
                        fontSize: AppType.bodyLarge,
                        fontWeight: FontWeight.w700,
                        height: 1.15)),
              ],
            ),
          ),
        );

    final Widget expandedBody = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    _profile.name,
                    style: AppText.of(context).body().copyWith(
                        fontSize: AppType.section, fontWeight: FontWeight.w800),
                  ),
                  if (modified)
                    Text(context.pick('已修改', 'Modified'),
                        style: TextStyle(
                            color: context.palette.warning,
                            fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            SkyMoreActionsButton<String>(
              key: const ValueKey<String>('strategy-scene-menu'),
              tooltip: context.pick('场景操作', 'Scene actions'),
              onSelected: (String picked) {
                switch (picked) {
                  case 'copy':
                    _copyCurrentAndEdit();
                  case 'rename':
                    _renameUserScene(_engine.activeUserScene!);
                  case 'export':
                    _exportTemplate(_profile);
                  case 'import':
                    _importTemplate();
                  case 'restore':
                    if (builtin != null) _previewTemplate(builtin);
                  case 'update':
                    _updateActiveScene();
                }
              },
              itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                PopupMenuItem<String>(
                  key: const ValueKey<String>('strategy-scene-copy'),
                  value: 'copy',
                  child: Text(context.pick('复制为新模板', 'Copy as new template')),
                ),
                if (sceneDirty)
                  PopupMenuItem<String>(
                    value: 'update',
                    child: Text(context.pick('更新此模板', 'Update this template')),
                  ),
                if (isUserScene)
                  PopupMenuItem<String>(
                    value: 'rename',
                    child: Text(context.pick('重命名', 'Rename')),
                  ),
                PopupMenuItem<String>(
                  value: 'export',
                  child: Text(context.pick('导出', 'Export')),
                ),
                PopupMenuItem<String>(
                  value: 'import',
                  child: Text(context.pick('导入', 'Import')),
                ),
                if (builtinModified)
                  PopupMenuItem<String>(
                    key: const ValueKey<String>('strategy-scene-restore'),
                    value: 'restore',
                    child: Text(context.pick('恢复内置原版', 'Restore built-in')),
                  ),
              ],
            ),
          ],
        ),
        if (_profile.description.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_profile.description,
              style: AppText.of(context).bodySmall().copyWith(height: 1.35)),
        ],
        const SizedBox(height: AppSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            stat('$proxy', context.pick('代理', 'Proxy')),
            stat('$direct', context.pick('直连', 'Direct')),
            stat('$block', context.pick('拦截', 'Reject')),
            stat(fallback, context.pick('兜底去向', 'Fallback'), last: true),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          context.pick(
            '拒绝未被前面策略命中的 QUIC（UDP/443）促其回退 TCP；未被国内集命中的国内/游戏 QUIC 也会被拒绝。',
            'Reject QUIC (UDP/443) not matched earlier, forcing TCP fallback.',
          ),
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.sm),
        // 底部一行：QUIC 状态在左，「切换场景」按钮在右；
        // 极窄/大字号时胶囊可收缩换行不溢出。
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool tight = constraints.maxWidth < 300 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.6;
            final Widget capsule = switchCapsule(
                const ValueKey<String>('strategy-scene-switch-expanded'));
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        context.pick('QUIC 拦截', 'QUIC block'),
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      skyIosSwitch(
                        context,
                        value: _profile.blockQuic,
                        onChanged: (bool v) =>
                            _engine.applyProfile(_profile.copyWith(blockQuic: v)),
                      ),
                      Text(
                        _profile.blockQuic
                            ? context.pick('已开启', 'On')
                            : context.pick('已关闭', 'Off'),
                        key: const ValueKey<String>('strategy-quic-status'),
                        style: AppText.of(context).bodySmall(),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (tight) Flexible(child: capsule) else capsule,
              ],
            );
          },
        ),
      ],
    );

    if (style == null) {
      return _plainCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _plainBlockHeader(
              context.pick('当前场景', 'Current scene'),
              collapsed: _sceneCollapsed,
              onCollapsed: _setSceneCollapsed,
              foldKey: const ValueKey<String>('strategy-scene-fold'),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_sceneCollapsed) summary else expandedBody,
          ],
        ),
      );
    }
    return SkyCard(
      key: const ValueKey<String>('strategy-scene-strip'),
      style: style,
      title: context.pick('当前场景', 'Current scene'),
      trailing: CardStyleEntryButton(
        slotId: 'strategy.scene',
        slotLabel: context.pick('策略场景卡', 'Strategy Scene Card'),
        scope: CardStyleScope.strategy,
        compact: true,
      ),
      collapsible: true,
      expanded: !_sceneCollapsed,
      onExpansionChanged: (bool e) => _setSceneCollapsed(!e),
      foldKey: const ValueKey<String>('strategy-scene-fold'),
      collapsedSummary: summary,
      ignoreFixedHeight: true,
      keepHeaderControlsInline: true,
      contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
      child: expandedBody,
    );
  }

  /// Traffic-flow summary: entry -> rule table -> exit pool.
  /// Classification, disposition and binding live in the one
  /// rule table below; this card only summarises the path.
  Widget _trafficFlowCard() {
    final int enabledRules = _profile.ruleSets.where((r) => r.enabled).length;
    final int enabledPolicies =
        _profile.policies.where((p) => p.enabled).length;
    final int proxy = _profile.policies
        .where((p) => p.enabled && p.action.type == FlowActionType.route)
        .length;
    final int direct = _profile.policies
        .where((p) => p.enabled && p.action.type == FlowActionType.direct)
        .length;
    final int block = _profile.policies
        .where((p) =>
            p.enabled &&
            (p.action.type == FlowActionType.block ||
                p.action.type == FlowActionType.reject))
        .length;
    final List<(String, String, String, IconData, Color, String?)> stages =
        <(String, String, String, IconData, Color, String?)>[
      (
        '流量入口',
        _engine.connected ? '已连接 · TUN 接管' : '未连接 · TUN 待命',
        '应用流量从这里进入',
        Icons.input_outlined,
        AppColors.catCyan,
        null,
      ),
      (
        '规则表',
        '启用 $enabledPolicies/${_profile.policies.length} 条',
        '代理 $proxy · 直连 $direct · '
            '拦截 $block · 引用规则集 $enabledRules/${_profile.ruleSets.length} 套',
        Icons.account_tree_outlined,
        AppColors.catIndigo,
        null,
      ),
      (
        '出口池',
        '${_profile.pools.length} 个池',
        () {
          final (String zh, String en) =
              strategyFallbackLabels(_profile, nodes: _engine.nodes);
          return context.pick('兜底$zh', 'Fallback: $en');
        }(),
        Icons.group_work_outlined,
        AppColors.catGreen,
        '出口池',
      ),
    ];
    final List<(String, String, IconData)> pills = <(String, String, IconData)>[
      ('规则集', '${_ruleSets.length} 套', Icons.library_books_outlined),
      (
        '诊断',
        _hitSummaryLabel(),
        Icons.bar_chart_outlined,
      ),
    ];
    final ResolvedCardStyle? flowStyle =
        _cardStyle(CardStyleScope.strategy, 'strategy.flow');
    // 折叠摘要一行：连接状态 · TUN · 规则表条数 · 规则集套数。
    final Widget flowSummary = Text(
      _engine.connected
          ? context.pick(
              '已连接 · TUN 接管 · 规则表 $enabledPolicies/${_profile.policies.length} 条 · 规则集 $enabledRules/${_profile.ruleSets.length} 套',
              'Connected · TUN · Rules $enabledPolicies/${_profile.policies.length} · Rule sets $enabledRules/${_profile.ruleSets.length}')
          : context.pick(
              '未连接 · TUN 待命 · 规则表 $enabledPolicies/${_profile.policies.length} 条 · 规则集 $enabledRules/${_profile.ruleSets.length} 套',
              'Disconnected · TUN standby · Rules $enabledPolicies/${_profile.policies.length} · Rule sets $enabledRules/${_profile.ruleSets.length}'),
      style: AppText.of(context)
          .bodySmall()
          .copyWith(fontWeight: FontWeight.w700),
    );
    final Widget flowContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (int i = 0; i < stages.length; i++) ...<Widget>[
          _flowStage(stages[i], last: i == stages.length - 1),
        ],
        const SizedBox(height: AppSpacing.s14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final (String label, String sub, IconData icon) in pills)
              Material(
                color: context.palette.surfaceElevated,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: () => _goTo(label),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md, vertical: AppSpacing.sm),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(color: context.palette.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(icon,
                            size: 15, color: context.palette.primarySolid),
                        const SizedBox(width: AppSpacing.s6),
                        // Label + count/status wrap at normal
                        // size inside the pill instead of
                        // ellipsizing (hit summary is long).
                        Flexible(
                          child: Text(
                            context.tr(label),
                            style: AppText.of(context)
                                .bodySmall(context.palette.textPrimary)
                                .copyWith(
                                    fontSize: AppType.labelLarge,
                                    fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.s5),
                        Flexible(
                          child: Text(sub,
                              style: AppText.of(context)
                                  .caption()
                                  .copyWith(fontSize: AppType.label)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
    if (flowStyle == null) {
      return _plainCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _plainBlockHeader(
              context.tr('流量走向'),
              collapsed: _flowCollapsed,
              onCollapsed: _setFlowCollapsed,
              foldKey: const ValueKey<String>('strategy-flow-fold'),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_flowCollapsed) flowSummary else flowContent,
          ],
        ),
      );
    }
    return SkyCard(
      key: const ValueKey<String>('strategy-flow-card'),
      style: flowStyle,
      title: context.tr('流量走向'),
      trailing: CardStyleEntryButton(
        slotId: 'strategy.flow',
        slotLabel: context.pick('策略流量走向卡', 'Strategy Flow Card'),
        scope: CardStyleScope.strategy,
        compact: true,
      ),
      collapsible: true,
      expanded: !_flowCollapsed,
      onExpansionChanged: (bool e) => _setFlowCollapsed(!e),
      foldKey: const ValueKey<String>('strategy-flow-fold'),
      collapsedSummary: flowSummary,
      ignoreFixedHeight: true,
      keepHeaderControlsInline: true,
      contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
      child: flowContent,
    );
  }

  Widget _flowStage(
    (String, String, String, IconData, Color, String?) stage, {
    required bool last,
  }) {
    final (
      String title,
      String count,
      String detail,
      IconData icon,
      Color color,
      String? page
    ) = stage;
    final Widget row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Column(
          children: <Widget>[
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.13),
                shape: BoxShape.circle,
                border: Border.all(color: color.withValues(alpha: 0.35)),
              ),
              child: Icon(icon, size: 21, color: color),
            ),
            if (!last)
              Container(
                width: 2,
                height: 26,
                margin: const EdgeInsets.symmetric(vertical: AppSpacing.s3),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      color.withValues(alpha: 0.55),
                      color.withValues(alpha: 0.12),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.micro),
                ),
              ),
          ],
        ),
        const SizedBox(width: AppSpacing.s14),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xxs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            context.tr(title),
                            style: AppText.of(context).body().copyWith(
                                fontSize: AppType.bodyStrong,
                                fontWeight: FontWeight.w800),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                                vertical: AppSpacing.s3),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.12),
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(
                              count,
                              style: TextStyle(
                                color: color,
                                fontSize: AppType.label,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    if (page != null)
                      Icon(Icons.chevron_right,
                          size: 19, color: context.palette.textMuted),
                  ],
                ),
                const SizedBox(height: AppSpacing.s3),
                Text(
                  context.tr(detail),
                  style: AppText.of(context)
                      .bodySmall(context.palette.textSecondary)
                      .copyWith(fontSize: AppType.labelLarge),
                ),
                if (!last) const SizedBox(height: AppSpacing.s10),
              ],
            ),
          ),
        ),
      ],
    );
    if (page == null) return row;
    return Material(
      color: AppColors.transparent,
      child: InkWell(
        onTap: () => _goTo(page),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: row,
      ),
    );
  }

  /// The one rule table: every policy in match order. Classification (conditions),
  /// disposition (behaviour) and binding (exit pool / manual
  /// node) are edited from the row. Title/subtitle live on the
  /// content-card header (no double title); this header row is
  /// only 批量改行为 + ＋新建 on one row, body unchanged. No
  /// separate class/behaviour/policy/route-chain sub-pages.
  Widget _policyCardStream() {
    final List<FlowPolicy> policies = _profile.policies;
    final String query = _policyQuery.trim();
    final List<int> hits = <int>[
      for (int i = 0; i < policies.length; i++)
        if (query.isEmpty ||
            policies[i].name.contains(query) ||
            policies[i].flowClass.name.contains(query))
          i,
    ];
    final int shown =
        hits.length < _policyVisibleCap ? hits.length : _policyVisibleCap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 头部动作行：批量改行为与 ＋新建同行（标题/副标题
        // 已在内容区卡头，本体以下原样）。
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              TextButton(
                key: const ValueKey<String>('strategy-policy-batch'),
                onPressed: _showBehaviourBatchSheet,
                child: Text(context.pick('批量改行为', 'Batch behaviour')),
              ),
              Material(
                color: context.palette.primarySolid,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  key: const ValueKey<String>('strategy-policy-new'),
                  onTap: () => _editPolicy(null),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.add,
                            size: 15, color: context.palette.onPrimary),
                        const SizedBox(width: AppSpacing.xxs),
                        Text(
                          context.pick('新建', 'New'),
                          style: TextStyle(
                            color: context.palette.onPrimary,
                            fontSize: AppType.bodyCompact,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        _searchField(
          controller: _policySearch,
          query: _policyQuery,
          hint: context.pick('搜索规则', 'Search rules'),
          onChanged: (String v) => setState(() {
            _policyQuery = v;
            _policyVisibleCap = _policyPageSize;
          }),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        if (policies.isEmpty)
          _emptyState(Icons.alt_route, '暂无规则', '新建一条规则，把匹配条件绑定到处置方式与出口池。',
              actionLabel: '新建规则', onAction: () => _editPolicy(null))
        else if (hits.isEmpty)
          _emptyState(Icons.search_off, '没有匹配的规则', '换个关键词试试。')
        else if (query.isNotEmpty)
          Column(
            children: <Widget>[
              for (int j = 0; j < shown; j++)
                _policyCard(policies[hits[j]], hits[j], policies.length,
                    draggable: false),
            ],
          )
        else
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: shown,
            onReorderItem: _onPolicyReorder,
            proxyDecorator: (Widget child, int index, Animation<double> anim) {
              return Material(
                color: context.palette.surface,
                elevation: 8,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                child: child,
              );
            },
            itemBuilder: (BuildContext context, int i) =>
                _policyCard(policies[i], i, policies.length),
          ),
        _showMoreRow(
          shown,
          hits.length,
          () => setState(() => _policyVisibleCap += _policyPageSize),
        ),
      ],
    );
  }

  /// Batch behaviour: pick a disposition, then reassign policies
  /// in the existing behaviour editor (real reassignment).
  Future<void> _showBehaviourBatchSheet() async {
    final String? key = await showModalBottomSheet<String>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Text(
                sheetContext.pick('批量改行为', 'Batch behaviour'),
                style: AppText.of(sheetContext).sectionTitle(),
              ),
            ),
            for (final def in _behaviourDefs)
              ListTile(
                leading: Icon(def.$4, color: def.$5),
                title: Text(def.$2),
                subtitle: Text('${def.$3} · ${_behaviourCount(def.$1)} 条策略'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(sheetContext).pop(def.$1),
              ),
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      ),
    );
    if (key == null || !mounted) return;
    await _editBehaviour(key);
  }

  Widget _policyCard(FlowPolicy policy, int index, int total,
      {bool draggable = true}) {
    final bool catchAll = _isCatchAll(policy);
    final String behaviour = _behaviourLabelOf(policy);
    // 折叠一行走向（名称 → 出口，默认出口标明）；展开后
    // 处置 / 匹配（条件实际值）/ 出口（池名 + 默认·专属·共用
    // 口径）/ 当前（引擎同一解析的当前节点）整宽字段全折行，
    // 不计数代替。固定单节点 inside a chain is inert except
    // the REJECT sentinel, mirroring the compiler.
    final ExitPool? exitPool = policy.action.type == FlowActionType.route
        ? _profile.poolOrPreservedById(policy.poolId)
        : null;
    final bool effectivePin = policy.hasDirectPin &&
        (!policy.chainEnabled || policy.directNodeId == kRejectMemberId);
    final bool isDefaultExit =
        exitPool != null && _profile.isDefaultExitPool(exitPool.id);
    final String poolName = poolDisplayName(_profile, policy.poolId);
    final String exitLabel = switch (policy.action.type) {
      FlowActionType.route => effectivePin
          ? '固定单节点'
          : poolName == policy.name
              ? (exitPool?.isDedicatedPool ?? false)
                  ? '专属池'
                  : '共用池'
              : poolName,
      FlowActionType.direct => '本机直连',
      FlowActionType.block || FlowActionType.reject => '拒绝连接',
      FlowActionType.dns => 'DNS',
    };
    final String currentLabel =
        _policyCurrentLabel(policy, exitPool, effectivePin);
    // Front wiring at a glance: 经「X」中转 for a one-hop front,
    // 链式N跳：A→B for multi-hop; none/inherit-only stays silent
    // here (the editor's path diagram shows the real state).
    final String frontLabel = _chainSummaryLabel(policy.chainHops);
    final Color behaviourColor = switch (policy.action.type) {
      FlowActionType.route => AppColors.catIndigo,
      FlowActionType.direct => AppColors.catGreen,
      FlowActionType.block || FlowActionType.reject => AppColors.catRed,
      FlowActionType.dns => AppColors.catAmber,
    };
    // Fixed attribute row under the name, folded or
    // expanded: 兜底 → 处置 → 属性 → 模式. Badges carry the
    // attributes, so route/field text never repeats them.
    final List<CardBadge> badges = <CardBadge>[
      if (catchAll || isDefaultExit)
        CardBadge(context.pick('兜底', 'Fallback'), context.palette.warning),
      CardBadge(behaviour, behaviourColor),
      if (policy.action.type == FlowActionType.route) ...<CardBadge>[
        if (effectivePin)
          CardBadge(context.pick('单一', 'Single'), AppColors.catAmber)
        else if (exitPool != null)
          exitPool.isDedicatedPool
              ? CardBadge(
                  context.pick('专属', 'Dedicated'), AppColors.accentViolet)
              : CardBadge(
                  context.pick(
                      '共用 · ${_profile.policiesUsingPool(exitPool.id).length}条',
                      'Shared · ${_profile.policiesUsingPool(exitPool.id).length}'),
                  AppColors.neutral),
        if (effectivePin)
          CardBadge(context.pick('手动', 'Manual'), AppColors.neutral)
        else if (exitPool != null)
          CardBadge(
            exitPool.isChain
                ? '代理链'
                : poolModeBadgeLabel(context, exitPool.selectorType),
            exitPool.isChain
                ? AppColors.accentViolet
                : poolModeColor(context, exitPool.selectorType),
          ),
      ],
    ];
    final ResolvedCardStyle? style =
        _cardStyle(CardStyleScope.rules, 'policy.${policy.id}');
    final bool expanded = _expandedPolicies.contains(policy.id);
    // Collapsed: exactly one line of 走向 — 名称 → 出口 (the
    // default exit is labelled inside the exit text), both
    // sides ellipsizing instead of wrapping the card taller.
    // Expanded: the name wraps in full in the header, then
    // the 处置 / 匹配 / 出口 / 当前 fields span the card's
    // full width below the header — never squeezed beside
    // the switch / drag handle — wrapping in full, with a
    // ⋯ menu (编辑规则 inside it). Conditions live inside that
    // editor; there is no separate 编辑条件 entry.
    Widget fieldRow(String label, String value) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: 44,
                child: Text(
                  label,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textMuted)
                      .copyWith(
                          fontSize: AppType.labelLarge,
                          fontWeight: FontWeight.w700),
                ),
              ),
              Expanded(
                child: Text(
                  value,
                  softWrap: true,
                  overflow: TextOverflow.visible,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textSecondary)
                      .copyWith(fontSize: AppType.labelLarge),
                ),
              ),
            ],
          ),
        );
    // Narrow cards (320px): the one-line route must not
    // squeeze the rule name to a stub beside switch + drag,
    // so the index drops, controls compact and the name
    // takes the larger flex share.
    final Widget header = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool narrow = constraints.maxWidth < 320;
        return Row(
          children: <Widget>[
            Container(
              width: 4,
              height: 40,
              decoration: BoxDecoration(
                color: policy.enabled
                    ? behaviourColor
                    : behaviourColor.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(AppRadius.xxs),
              ),
            ),
            SizedBox(width: narrow ? AppSpacing.sm : AppSpacing.md),
            if (!narrow)
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 22),
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: context.palette.textMuted,
                    fontSize: AppType.bodyCompact,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures()
                    ],
                  ),
                ),
              ),
            Expanded(
              child: Opacity(
                opacity: policy.enabled ? 1 : 0.45,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      policy.name,
                      softWrap: true,
                      overflow: TextOverflow.visible,
                      style: AppText.of(context).body().copyWith(
                          fontSize: AppType.title, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    AttributeBadgeRow(badges: badges),
                    if (!expanded) ...<Widget>[
                      const SizedBox(height: AppSpacing.xs),
                      // Folded route wraps in full — never an
                      // ellipsis hiding the exit.
                      Text(
                        key: ValueKey<String>('policy-route-${policy.id}'),
                        '→ $exitLabel$frontLabel',
                        softWrap: true,
                        overflow: TextOverflow.visible,
                        style: AppText.of(context)
                            .bodySmall(context.palette.textSecondary)
                            .copyWith(fontSize: AppType.labelLarge),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            // 卡头最终版：调色板 + 展开/收起胶囊右，折叠
            // 展开都在；开关/把手列保留在摘要右端。
            CardStyleEntryButton(
              slotId: 'policy.${policy.id}',
              slotLabel: policy.name,
              scope: CardStyleScope.rules,
              compact: true,
            ),
            ProxyFoldCapsule(
              key: ValueKey<String>('policy-fold-${policy.id}'),
              expanded: expanded,
              onTap: () => setState(() => expanded
                  ? _expandedPolicies.remove(policy.id)
                  : _expandedPolicies.add(policy.id)),
            ),
            // 启用开关与拖拽把手同一列：开关在上、把手在
            // 开关正下方同列对齐（兜底锁 / 搜索禁用把手
            // 同样占这一列）。把手样式与拖拽方式不变
            // （ReorderableDragStartListener 即拖即走，
            // 不加长按拖拽）。
            Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                KeyedSubtree(
                  key: ValueKey<String>('policy-switch-${policy.id}'),
                  child: skyIosSwitch(
                    context,
                    compact: narrow,
                    value: policy.enabled,
                    onChanged: (bool v) {
                      final bool moved =
                          _engine.setPolicyEnabled(policy.id, v);
                      if (v && moved) {
                        showSkySnackBar(
                          context,
                          context.pick(
                            '已启用，并移到国内直连等宽分类前面，避免被遮蔽',
                            'Enabled and moved ahead of the broad '
                                'category rules so it is not shadowed',
                          ),
                        );
                      }
                    },
                  ),
                ),
                KeyedSubtree(
                  key: ValueKey<String>('policy-drag-${policy.id}'),
                  child: catchAll
                      ? SizedBox(
                          width: narrow ? 40 : 44,
                          height: 44,
                          child: Icon(
                            Icons.lock_outline,
                            size: 18,
                            color: context.palette.textMuted,
                          ),
                        )
                      : !draggable
                          ? IconButton(
                              tooltip: context.pick('搜索时不可拖拽',
                                  'Dragging is off while searching'),
                              constraints: const BoxConstraints(
                                  minWidth: 44, minHeight: 44),
                              onPressed: () => showSkySnackBar(
                                context,
                                context.pick('搜索时不可拖拽，清空搜索后恢复调序',
                                    'Clear the search to drag-reorder again'),
                              ),
                              icon: Icon(
                                Icons.drag_indicator,
                                size: 22,
                                color: context.palette.textMuted
                                    .withValues(alpha: 0.35),
                              ),
                            )
                          : ReorderableDragStartListener(
                              index: index,
                              child: SizedBox(
                                width: narrow ? 40 : 44,
                                height: 44,
                                child: Icon(
                                  Icons.drag_indicator,
                                  size: 22,
                                  color: context.palette.textMuted,
                                ),
                              ),
                            ),
                ),
              ],
            ),
          ],
        );
      },
    );
    final Widget cardBody = Material(
      color: AppColors.transparent,
      child: InkWell(
        key: ValueKey<String>('policy-toggle-${policy.id}'),
        onTap: () => setState(() => expanded
            ? _expandedPolicies.remove(policy.id)
            : _expandedPolicies.add(policy.id)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg, AppSpacing.s13, AppSpacing.sm, AppSpacing.s13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              header,
              if (expanded)
                Padding(
                  // Full card width: the outer right padding is
                  // sm, so sm more aligns fields with the left
                  // lg inset instead of the header controls.
                  padding: const EdgeInsets.only(
                      top: AppSpacing.sm, right: AppSpacing.sm),
                  child: Column(
                    key: ValueKey<String>('policy-fields-${policy.id}'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(context.tr('信息'),
                          style: AppText.of(context).caption().copyWith(
                              fontWeight: FontWeight.w700)),
                      Opacity(
                        opacity: policy.enabled ? 1 : 0.45,
                        child: style == null
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  fieldRow(
                                    context.pick('状态', 'Status'),
                                    policy.enabled
                                        ? context.pick('已启用', 'Enabled')
                                        : context.pick('已关闭', 'Disabled'),
                                  ),
                                  fieldRow(
                                    context.pick('匹配', 'Match'),
                                    '${policy.flowClass.name.trim().isEmpty ? '' : '${policy.flowClass.name} · '}'
                                    '${_classDetail(policy.flowClass)}',
                                  ),
                                  fieldRow(
                                    context.pick('出口', 'Exit'),
                                    '$exitLabel$frontLabel',
                                  ),
                                  fieldRow(
                                    context.pick('当前', 'Current'),
                                    currentLabel,
                                  ),
                                ],
                              )
                            // 信息样式：匹配/出口是走向字段，
                            // 当前是节点字段；简洁/徽标只留走向，
                            // 详细全显，自定义按勾选。字段区
                            // 同样整宽，不再被表头控件挤压。
                            : CardInfoView(
                                style: style,
                                items: <CardInfoItem>[
                                  CardInfoItem(
                                    field: CardInfoField.route,
                                    label: context.pick('匹配', 'Match'),
                                    value:
                                        '${policy.flowClass.name.trim().isEmpty ? '' : '${policy.flowClass.name} · '}'
                                        '${_classDetail(policy.flowClass)}',
                                  ),
                                  CardInfoItem(
                                    field: CardInfoField.route,
                                    label: context.pick('出口', 'Exit'),
                                    value: '$exitLabel$frontLabel',
                                  ),
                                  CardInfoItem(
                                    field: CardInfoField.node,
                                    label: context.pick('当前', 'Current'),
                                    value: currentLabel,
                                  ),
                                  CardInfoItem(
                                    field: CardInfoField.status,
                                    label: context.pick('状态', 'Status'),
                                    value: policy.enabled
                                        ? context.pick('已启用', 'Enabled')
                                        : context.pick('已关闭', 'Disabled'),
                                  ),
                                ],
                              ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      // 展开操作段只留 ⋯ 圆钮（全站共用
                      // SkyMoreActionsButton）：原底部全部
                      // 操作（编辑规则）收进菜单，不丢失。
                      Row(
                        key: ValueKey<String>(
                            'policy-actions-row-${policy.id}'),
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          Text(context.tr('操作'),
                              style: AppText.of(context)
                                  .caption()
                                  .copyWith(fontWeight: FontWeight.w700)),
                          SkyMoreActionsButton<String>(
                            key: ValueKey<String>(
                                'policy-actions-${policy.id}'),
                            tooltip:
                                context.pick('规则操作', 'Rule actions'),
                            onSelected: (String picked) {
                              if (picked == 'edit') _editPolicy(policy);
                            },
                            itemBuilder: (BuildContext context) =>
                                <PopupMenuEntry<String>>[
                              PopupMenuItem<String>(
                                key: ValueKey<String>(
                                    'policy-edit-${policy.id}'),
                                value: 'edit',
                                child: Row(
                                  children: <Widget>[
                                    Icon(Icons.edit_outlined,
                                        size: 18,
                                        color:
                                            context.palette.textSecondary),
                                    const SizedBox(width: AppSpacing.sm),
                                    Text(context.pick(
                                        '编辑规则', 'Edit rule')),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (style == null) {
      return Column(
        key: ValueKey<String>(policy.id),
        children: <Widget>[
          cardBody,
          if (index != total - 1)
            Divider(height: 1, indent: 54, color: context.palette.border),
        ],
      );
    }
    return Padding(
      key: ValueKey<String>(policy.id),
      padding:
          EdgeInsets.only(bottom: index == total - 1 ? 0 : AppSpacing.cardGap),
      child: SkyCard(
        style: style,
        contentPadding: EdgeInsets.zero,
        child: cardBody,
      ),
    );
  }

  Widget _emptyState(IconData icon, String title, String subtitle,
      {String? actionLabel, VoidCallback? onAction}) {
    return _plainCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s18),
        child: Column(
          children: <Widget>[
            _iconTile(icon, context.palette.primarySolid, size: 48),
            const SizedBox(height: AppSpacing.md),
            Text(context.tr(title),
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: AppSpacing.xs),
            Text(context.tr(subtitle),
                textAlign: TextAlign.center,
                style: AppText.of(context).caption()),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(height: AppSpacing.s14),
              _blackButton(actionLabel, onAction),
            ],
          ],
        ),
      ),
    );
  }

  /// Value pill for information the user reads back (scene
  /// name, sim target/package/DNS): same look as TagChip but
  /// the text wraps in full — no 200px single-line ellipsis.
  Widget _infoPill(String label, {bool mono = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.s3),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: mono
            ? AppText.of(context).mono(
                size: 10.5, color: AppColors.accent, weight: FontWeight.w700)
            : AppText.of(context)
                .caption(AppColors.accent)
                .copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _arrow() => Icon(
        Icons.arrow_forward,
        size: 14,
        color: context.palette.textMuted,
      );

  // ------------------------------------------------------------------
  // Preset schemes: one tap applies the whole four-layer wiring;
  // a snapshot of the current wiring is kept first.
  // ------------------------------------------------------------------
  Widget _presetsCard() {
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Text(
                '策略模板',
                style: AppText.of(context).sectionTitle().copyWith(
                    fontSize: AppType.section, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: AppSpacing.s14),
              Expanded(
                child: Text(
                  '方案导入与切换',
                  style: AppText.of(context).bodySmall(
                    context.palette.textSecondary,
                  ),
                ),
              ),
              Material(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: _importTemplate,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(color: context.palette.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: context.palette.success,
                            shape: BoxShape.circle,
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: context.palette.success
                                    .withValues(alpha: 0.45),
                                blurRadius: 7,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          '导入',
                          style: AppText.of(context)
                              .bodySmall(
                                context.palette.textSecondary,
                              )
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: context.palette.textMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s18),
          Text(
            context.tr('场景模板'),
            style: AppText.of(context)
                .bodySmall(context.palette.textSecondary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s10),
          _scenarioCards(),
          const SizedBox(height: AppSpacing.cardGap),
          // 规则模板区： customised templates all live here —
          // the pre-seeded 全功能模板， the user's own copies and
          // subscription templates (source labelled per row).
          Text(
            context.tr('规则模板'),
            style: AppText.of(context)
                .bodySmall(context.palette.textSecondary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s10),
          _fullTemplateRow(),
          const SizedBox(height: AppSpacing.cardGap),
          for (final RoutingProfile scene in _engine.userScenarios) ...<Widget>[
            _presetRow(
              scene,
              subtitleOverride:
                  '自定义 · ${scene.policies.where((FlowPolicy p) => p.enabled).length} 条启用策略 · '
                  '兜底${strategyFallbackLabels(scene, nodes: _engine.nodes).$1}',
              applyWithChoice: (
                ModifiedRulesChoice choice,
                SubscriptionAssetChoice subChoice,
              ) =>
                  _engine.applyUserScenario(
                scene,
                modifiedRules: choice,
                subscriptionAssets: subChoice,
              ),
              switchPreviewFor: (SubscriptionAssetChoice subChoice) =>
                  _engine.previewUserScenarioSwitch(
                scene,
                subscriptionAssets: subChoice,
              ),
              onRename: () => _renameUserScene(scene),
              onEdit: () => _editUserScene(scene),
              onDelete: () async {
                if (scene.id == _profile.id && _engine.activeSceneDirty) {
                  showSkySnackBar(
                      context,
                      context.pick('当前模板有未保存修改，先更新或放弃修改再删除',
                          'Unsaved changes: update or discard before deleting'));
                  return;
                }
                if (!await _confirmDelete(
                  title: context.pick('删除规则模板', 'Delete template'),
                  body: context.pick(
                    '「${scene.name}」将被删除，当前方案不受影响。此操作不可撤销。',
                    '"${scene.name}" will be deleted; the current profile is unaffected. This cannot be undone.',
                  ),
                )) {
                  return;
                }
                _engine.deleteUserScenario(scene.id);
                if (mounted) {
                  showSkySnackBar(
                      context,
                      context.pick('已删除规则模板「${scene.name}」',
                          'Deleted template "${scene.name}"'));
                }
              },
            ),
            const SizedBox(height: AppSpacing.cardGap),
          ],
          for (final SubscriptionTemplate template
              in _engine.subscriptionTemplates) ...<Widget>[
            _subscriptionTemplateRow(template),
            const SizedBox(height: AppSpacing.cardGap),
          ],
          OutlinedButton.icon(
            onPressed: () => _exportTemplate(_profile),
            icon: const Icon(Icons.ios_share_outlined, size: 16),
            label: Text('导出当前方案「${_profile.name}」'),
          ),
          if (_engine.hasSnapshot) ...<Widget>[
            const SizedBox(height: AppSpacing.cardGap),
            OutlinedButton.icon(
              onPressed: () async {
                if (!await _confirmDiscardUnsaved()) return;
                if (!mounted) return;
                _engine.rollbackSnapshot();
                showSkySnackBar(context, '已回滚到快照「${_engine.snapshotName}」');
              },
              icon: const Icon(Icons.restore, size: 16),
              label: Text('回滚到切换前快照（${_engine.snapshotName}）'),
            ),
          ],
        ],
      ),
    );
  }

  /// Horizontal built-in template cards （极简 / 日常 / 隐私 /
  /// 全局代理 / 全部直连 — exactly the five built-ins, after the
  /// custom-template card): each applies a genuinely different
  /// wiring via the preset channel, after a preview-diff
  /// confirmation. 全功能模板 is not here; it lives in the
  /// 规则模板区 below.
  Widget _scenarioCards() {
    const Map<String, (IconData, Color)> visuals = <String, (IconData, Color)>{
      'preset-minimal': (Icons.bolt_outlined, AppColors.catGreenStrong),
      'preset-daily': (Icons.wb_sunny_outlined, AppColors.catAmberSoft),
      'preset-privacy': (Icons.shield_outlined, AppColors.catIndigo),
      'preset-global': (Icons.language_outlined, AppColors.catCyan),
      'preset-direct': (Icons.east_outlined, AppColors.catViolet),
    };
    final List<RoutingProfile> scenarios = presetProfiles();
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    final double grow = (textScale - 1).clamp(0, 1);
    // Height fits the longest scenario description in full
    // (no 3-line ellipsis): ~5 lines at normal size, more
    // lines at 2x where the card also widens.
    return SizedBox(
      height: 272 + grow * 150,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: scenarios.length + 1,
        separatorBuilder: (BuildContext context, int index) =>
            const SizedBox(width: AppSpacing.cardGap),
        itemBuilder: (BuildContext context, int index) {
          if (index == 0) return _customTemplateCard(grow);
          final RoutingProfile preset = scenarios[index - 1];
          final bool selected = preset.id == _engine.activePresetId;
          final (IconData, Color) visual =
              visuals[preset.id] ?? (Icons.tune_outlined, AppColors.accentBlue);
          final Color primary = context.palette.primarySolid;
          return Container(
            key: ValueKey<String>('scenario-card-${preset.id}'),
            width: 176 + grow * 64,
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.s14, AppSpacing.s14, AppSpacing.s14, AppSpacing.md),
            decoration: BoxDecoration(
              color: selected
                  ? primary.withValues(alpha: 0.09)
                  : context.palette.surfaceElevated,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              border: Border.all(
                color: selected
                    ? primary.withValues(alpha: 0.55)
                    : context.palette.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    _iconTile(visual.$1, visual.$2),
                    const SizedBox(width: AppSpacing.s10),
                    Expanded(
                      child: Text(
                        preset.name,
                        style: AppText.of(context).body().copyWith(
                            fontSize: AppType.bodyStrong,
                            fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (selected)
                      Icon(Icons.check_circle, size: 18, color: primary),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Expanded(
                  child: Text(
                    preset.description,
                    style: AppText.of(context)
                        .bodySmall(context.palette.textSecondary)
                        .copyWith(fontSize: AppType.labelLarge),
                  ),
                ),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Material(
                        color: primary.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(AppRadius.iconTile),
                        child: InkWell(
                          onTap: () {
                            // Even when selected, open the preview:
                            // the live wiring may have drifted from
                            // the template, and the preview shows
                            // the actual diff / re-apply action.
                            _previewTemplate(preset);
                          },
                          borderRadius:
                              BorderRadius.circular(AppRadius.iconTile),
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              borderRadius:
                                  BorderRadius.circular(AppRadius.iconTile),
                              border: Border.all(
                                  color: primary.withValues(alpha: 0.45)),
                            ),
                            child: Text(
                              selected ? '使用中' : '应用',
                              style: TextStyle(
                                color: primary,
                                fontSize: AppType.bodyCompact,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    IconButton(
                      tooltip: '预览',
                      constraints:
                          const BoxConstraints(minWidth: 44, minHeight: 44),
                      padding: EdgeInsets.zero,
                      onPressed: () => _previewTemplate(preset),
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                    ),
                    IconButton(
                      tooltip: '导出',
                      constraints:
                          const BoxConstraints(minWidth: 44, minHeight: 44),
                      padding: EdgeInsets.zero,
                      onPressed: () => _exportTemplate(preset),
                      icon: const Icon(Icons.ios_share_outlined, size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                OutlinedButton(
                  onPressed: () => _copyPresetAndEdit(preset),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: Text(context.pick('复制编辑', 'Copy & edit')),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Export sheet: template JSON (current scheme or a chosen
  /// template), copyable / selectable for sharing. Including nodes
  /// is opt-in (default off) with an explicit credential warning.
  Future<void> _exportTemplate(RoutingProfile profile) async {
    bool includeNodes = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final String text = buildTemplateExport(
              profile,
              nodes: _engine.nodes,
              includeNodes: includeNodes,
            );
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetContext).size.height * 0.85,
                ),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.s20,
                      AppSpacing.s14, AppSpacing.s20, AppSpacing.xl),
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
                    const SizedBox(height: AppSpacing.s18),
                    Text(
                      '导出模板「${profile.name}」',
                      style: AppText.of(context).sectionTitle().copyWith(
                            fontSize: AppType.section,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: AppSpacing.s6),
                    Text(
                      '${profile.policies.length} 条策略 · '
                      '${profile.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet().length} 个规则集 · '
                      '${profile.pools.length} 个出口池。'
                      '复制后可在另一台设备的「导入」里粘贴应用。',
                      style: AppText.of(context)
                          .bodySmall(context.palette.textSecondary),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '同时包含节点（${_engine.nodes.where((ProxyNode n) => !n.isInfoNode).length} 个）',
                                style: AppText.of(context)
                                    .body()
                                    .copyWith(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                includeNodes
                                    ? '警告：节点含服务器地址与密码/UUID 等凭据，'
                                        '拿到这份文本的人就能使用你的节点，只发给可信的人。'
                                    : '默认不含节点，只导出分流方案本身。',
                                style: AppText.of(context).bodySmall(
                                  includeNodes
                                      ? context.palette.danger
                                      : context.palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppSpacing.s10),
                        skyIosSwitch(
                          context,
                          value: includeNodes,
                          onChanged: (bool v) =>
                              setSheetState(() => includeNodes = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 260),
                      padding: const EdgeInsets.all(AppSpacing.md),
                      decoration: BoxDecoration(
                        color:
                            context.palette.surfaceMuted.withValues(alpha: 0.6),
                        borderRadius:
                            BorderRadius.circular(AppRadius.innerCard),
                        border: Border.all(color: context.palette.border),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          text,
                          style: AppText.of(context).mono(size: 11),
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.s14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        OutlinedButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('关闭'),
                        ),
                        const SizedBox(width: AppSpacing.s10),
                        _primaryButton('复制导出文本', () async {
                          await Clipboard.setData(ClipboardData(text: text));
                          if (sheetContext.mounted) {
                            Navigator.of(sheetContext).pop();
                          }
                          if (mounted) {
                            showSkySnackBar(
                              context,
                              includeNodes
                                  ? '已复制（含节点凭据，请勿外泄）'
                                  : '已复制模板「${profile.name}」',
                            );
                          }
                        }),
                      ],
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

  /// 全功能模板 row, pre-seeded at the top of the 规则模板区：
  /// every policy enabled, bundled rule-sets only (zero
  /// download). Applies via selectPreset and copies into a
  /// user rule template for editing, like a built-in.
  Widget _fullTemplateRow() {
    final RoutingProfile full = fullProfile();
    final int enabled = full.policies.where((FlowPolicy p) => p.enabled).length;
    final int sets =
        full.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet().length;
    return _presetRow(
      full,
      subtitleOverride: '预置 · $enabled/${full.policies.length} 条策略全部启用 · '
          '$sets 套内置规则集零下载',
      onCopyEdit: () => _copyPresetAndEdit(full),
    );
  }

  Widget _subscriptionTemplateRow(SubscriptionTemplate template) {
    final bool deleted = _engine.templateSourceDeleted(template);
    final DateTime? at = template.updatedAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final String when = at == null
        ? ''
        : ' · 更新于 ${at.month}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
    return _presetRow(
      template.profile,
      subtitleOverride: '订阅模板 · ${deleted ? '来源订阅已删除' : '来源订阅'} · '
          '${template.profile.policies.length} 策略$when',
      applyWithChoice:
          (ModifiedRulesChoice choice, SubscriptionAssetChoice subChoice) {
        _engine.applySubscriptionTemplate(
          template,
          modifiedRules: choice,
          subscriptionAssets: subChoice,
        );
        return _engine.profile.id == template.profile.id;
      },
      // Core preview of the landed profile (modified template
      // rules kept under the default choice, cache carried).
      switchPreviewFor: (SubscriptionAssetChoice subChoice) =>
          _engine.previewSubscriptionTemplateSwitch(
        template,
        subscriptionAssets: subChoice,
      ),
      targetSubscriptionId: template.subscriptionId,
      onDelete: () async {
        if (!await _confirmDelete(
          title: context.pick('删除订阅模板', 'Delete template'),
          body: context.pick(
            '「${template.name}」将被删除，当前方案不受影响。此操作不可撤销。',
            '"${template.name}" will be deleted; the current profile is unaffected. This cannot be undone.',
          ),
        )) {
          return;
        }
        _engine.deleteSubscriptionTemplate(template.id);
        if (mounted) {
          showSkySnackBar(
              context,
              context.pick('已删除订阅模板「${template.name}」',
                  'Deleted template "${template.name}"'));
        }
      },
    );
  }

  Widget _presetRow(
    RoutingProfile preset, {
    String? subtitleOverride,
    bool Function(
      ModifiedRulesChoice choice,
      SubscriptionAssetChoice subChoice,
    )? applyWithChoice,
    SceneSwitchPreview? Function(SubscriptionAssetChoice subChoice)?
        switchPreviewFor,
    String? targetSubscriptionId,
    VoidCallback? onRename,
    VoidCallback? onEdit,
    VoidCallback? onCopyEdit,
    VoidCallback? onDelete,
  }) {
    final bool selected = preset.id == _engine.activePresetId;
    final Color primary = context.palette.primarySolid;
    final int setCount =
        preset.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet().length;
    return Container(
      key: ValueKey<String>('preset-row-${preset.id}'),
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.s18, AppSpacing.lg, AppSpacing.s18, AppSpacing.lg),
      decoration: BoxDecoration(
        color: selected
            ? primary.withValues(alpha: 0.09)
            : context.palette.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(
          color: selected
              ? primary.withValues(alpha: 0.55)
              : context.palette.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Text(
                  preset.name,
                  style: AppText.of(context).body().copyWith(
                      fontSize: AppType.bodyStrong,
                      fontWeight: FontWeight.w700),
                ),
              ),
              if (selected)
                Container(
                  width: 30,
                  height: 30,
                  decoration:
                      BoxDecoration(color: primary, shape: BoxShape.circle),
                  child: Icon(Icons.check,
                      size: 18, color: context.palette.onPrimary),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.s5),
          Text(
            subtitleOverride ??
                '$setCount 规则集 / ${preset.policies.length} 策略 · '
                    '${preset.description.isEmpty ? '流分类分流' : preset.description}',
            style: AppText.of(context).bodySmall(
              context.palette.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.s14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpacing.s10,
            runSpacing: AppSpacing.s10,
            children: <Widget>[
              Material(
                color: selected
                    ? primary.withValues(alpha: 0.16)
                    : primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppRadius.button),
                child: InkWell(
                  // Always preview first: even the in-use template
                  // may differ from the current wiring after edits,
                  // and the preview shows that diff / re-apply.
                  onTap: () => _previewTemplate(
                    preset,
                    applyWithChoice: applyWithChoice,
                    switchPreviewFor: switchPreviewFor,
                    targetSubscriptionId: targetSubscriptionId,
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    // No alignment: in a Wrap it expands to full
                    // width. Center with factors shrink-wraps.
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.s22),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.button),
                      border:
                          Border.all(color: primary.withValues(alpha: 0.45)),
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Text(
                        '应用',
                        style: TextStyle(
                          color: primary,
                          fontSize: AppType.body,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Material(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.button),
                child: InkWell(
                  onTap: () => _previewTemplate(
                    preset,
                    applyWithChoice: applyWithChoice,
                    switchPreviewFor: switchPreviewFor,
                    targetSubscriptionId: targetSubscriptionId,
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.s22),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.button),
                      border: Border.all(color: context.palette.border),
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Text(
                        '预览',
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),
              ),
              Material(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.button),
                child: InkWell(
                  onTap: () => _exportTemplate(preset),
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    width: 44,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.button),
                      border: Border.all(color: context.palette.border),
                    ),
                    child: const Center(
                      child: Icon(Icons.ios_share_outlined, size: 18),
                    ),
                  ),
                ),
              ),
              if (onCopyEdit != null)
                Material(
                  color: context.palette.surface,
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: InkWell(
                    onTap: onCopyEdit,
                    borderRadius: BorderRadius.circular(AppRadius.button),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.s22),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.button),
                        border: Border.all(color: context.palette.border),
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          context.pick('复制编辑', 'Copy & edit'),
                          style: AppText.of(context)
                              .bodySmall()
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ),
              if (onRename != null)
                Material(
                  color: context.palette.surface,
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: InkWell(
                    onTap: onRename,
                    borderRadius: BorderRadius.circular(AppRadius.button),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.s22),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.button),
                        border: Border.all(color: context.palette.border),
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(Icons.edit_outlined, size: 16),
                            const SizedBox(width: AppSpacing.xs),
                            Text(
                              context.pick('重命名', 'Rename'),
                              style: AppText.of(context)
                                  .bodySmall()
                                  .copyWith(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (onEdit != null)
                Material(
                  color: context.palette.surface,
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: InkWell(
                    onTap: onEdit,
                    borderRadius: BorderRadius.circular(AppRadius.button),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.s22),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.button),
                        border: Border.all(color: context.palette.border),
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          context.pick('编辑', 'Edit'),
                          style: AppText.of(context)
                              .bodySmall()
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ),
              if (onDelete != null) ...<Widget>[
                Material(
                  color: context.palette.surface,
                  borderRadius: BorderRadius.circular(AppRadius.button),
                  child: InkWell(
                    onTap: onDelete,
                    borderRadius: BorderRadius.circular(AppRadius.button),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      width: 44,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.button),
                        border: Border.all(color: context.palette.border),
                      ),
                      child: const Center(
                        child: Icon(Icons.delete_outline,
                            size: 18, color: AppColors.catRed),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// Scene preview: summary first, full diff collapsed, and a
  /// sticky apply bar. Applying closes BOTH sheets (preview +
  /// templates) so the updated overview is immediately visible —
  /// previously only the preview popped and the stale templates
  /// sheet stayed on top, looking like nothing happened.
  void _previewTemplate(
    RoutingProfile preset, {
    bool Function(
      ModifiedRulesChoice choice,
      SubscriptionAssetChoice subChoice,
    )? applyWithChoice,
    SceneSwitchPreview? Function(SubscriptionAssetChoice subChoice)?
        switchPreviewFor,
    String? targetSubscriptionId,
  }) {
    ModifiedTemplateRuleChoice residueChoice =
        ModifiedTemplateRuleChoice.keepAsUser;
    // Subscription rules/groups at stake (the target
    // subscription's own excluded: they stay / restore).
    final ({int rules, int pools}) subCounts =
        _profile.subscriptionAssetCountsExcluding(targetSubscriptionId);
    final bool hasSubAssets = subCounts.rules > 0 || subCounts.pools > 0;
    SubscriptionAssetChoice subChoice = _engine.subscriptionAssetChoice;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadius.sheet),
        ),
      ),
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext sheetContext, StateSetter setSheetState) {
            // Core preview of this switch: the landed profile
            // plus the cancelled / modified old-template rules,
            // classified by the core (unmarked stock/user rules
            // count as user rules). Recomputed when the
            // subscription pick changes, so the diff/detail
            // always describe what applying will land.
            final SceneSwitchPreview? preview = switchPreviewFor != null
                ? switchPreviewFor(subChoice)
                : _engine.previewSceneSwitch(
                    preset.id,
                    subscriptionAssets: subChoice,
                  );
            final RoutingProfile landed = preview?.landed ?? preset;
            final List<String> diff =
                profileDiffLines(_profile, landed, actualTarget: true);
            final bool hasResidue = preview?.hasResidue ?? false;
            final bool selected = preset.id == _engine.activePresetId;
            final bool inUseAsIs = selected && diff.isEmpty;
            final int enabledCount =
                landed.policies.where((FlowPolicy p) => p.enabled).length;
            return SafeArea(
              child: SizedBox(
                height: MediaQuery.of(sheetContext).size.height * 0.82,
                child: Column(
                  children: <Widget>[
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(AppSpacing.s20,
                            AppSpacing.s14, AppSpacing.s20, AppSpacing.md),
                        children: <Widget>[
                          Center(
                            child: Container(
                              width: 44,
                              height: 5,
                              decoration: BoxDecoration(
                                color: context.palette.borderStrong,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.s18),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      preset.name,
                                      style: AppText.of(context)
                                          .sectionTitle()
                                          .copyWith(
                                              fontSize: AppType.metricXLarge,
                                              fontWeight: FontWeight.w800),
                                    ),
                                    const SizedBox(height: AppSpacing.xs),
                                    Text(
                                      preset.description,
                                      style: AppText.of(context).bodySmall(
                                        context.palette.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (selected)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.s10,
                                      vertical: AppSpacing.s5),
                                  decoration: BoxDecoration(
                                    color: context.palette.primarySolid
                                        .withValues(alpha: 0.12),
                                    borderRadius:
                                        BorderRadius.circular(AppRadius.pill),
                                  ),
                                  child: Text(
                                    '使用中',
                                    style: TextStyle(
                                      color: context.palette.primarySolid,
                                      fontSize: AppType.labelLarge,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: AppSpacing.lg),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: <Widget>[
                              TagChip(
                                  label:
                                      '策略 $enabledCount/${landed.policies.length} 条启用'),
                              TagChip(
                                  label:
                                      '规则集 ${landed.ruleSets.map((r) => r.logicalTag).toSet().length} 套'),
                              TagChip(label: '出口池 ${landed.pools.length} 个'),
                              TagChip(
                                  label:
                                      '兜底${strategyFallbackLabels(landed, nodes: _engine.nodes).$1}'),
                              TagChip(
                                  label:
                                      'QUIC 拦截${landed.blockQuic ? '开' : '关'}'),
                            ],
                          ),
                          if (hasResidue && !inUseAsIs) ...<Widget>[
                            const SizedBox(height: AppSpacing.s18),
                            SceneSwitchResidueNotice(
                              preview: preview!,
                              oldSceneName: _profile.name,
                              // Built-in scenes merge user assets in;
                              // user / subscription templates apply
                              // as saved (only modified template
                              // rules merge under the keep choice).
                              userRulesKept: applyWithChoice == null,
                              onChoiceChanged:
                                  (ModifiedTemplateRuleChoice choice) =>
                                      residueChoice = choice,
                            ),
                          ],
                          if (hasSubAssets) ...<Widget>[
                            const SizedBox(height: AppSpacing.s18),
                            SubscriptionAssetNotice(
                              ruleCount: subCounts.rules,
                              poolCount: subCounts.pools,
                              initialChoice: subChoice,
                              onChoiceChanged: (
                                SubscriptionAssetChoice choice,
                              ) =>
                                  setSheetState(() => subChoice = choice),
                            ),
                          ],
                          const SizedBox(height: AppSpacing.s18),
                          Text(
                            '策略明细',
                            style: AppText.of(context)
                                .bodySmall(context.palette.textSecondary)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          for (final FlowPolicy policy in landed.policies)
                            Padding(
                              padding:
                                  const EdgeInsets.only(bottom: AppSpacing.s10),
                              child: Row(
                                children: <Widget>[
                                  StatusDot(
                                    color: policy.enabled
                                        ? context.palette.success
                                        : context.palette.textMuted,
                                    size: 7,
                                  ),
                                  const SizedBox(width: AppSpacing.s10),
                                  Expanded(
                                    child: Text(
                                      policy.name,
                                      style: AppText.of(context)
                                          .bodySmall()
                                          .copyWith(
                                              fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  Text(
                                    _actionLabel(policy.action.type),
                                    style: AppText.of(context).caption(),
                                  ),
                                ],
                              ),
                            ),
                          if (diff.isNotEmpty)
                            ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              childrenPadding:
                                  const EdgeInsets.only(bottom: AppSpacing.sm),
                              shape: const Border(),
                              collapsedShape: const Border(),
                              title: Text(
                                '与当前方案的差异（${diff.length} 项）',
                                style: AppText.of(context)
                                    .bodySmall(context.palette.textSecondary)
                                    .copyWith(fontWeight: FontWeight.w700),
                              ),
                              children: <Widget>[
                                for (final String line in diff)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                        bottom: AppSpacing.s6),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Icon(Icons.swap_horiz,
                                            size: 15,
                                            color: context.palette.textMuted),
                                        const SizedBox(width: AppSpacing.sm),
                                        Expanded(
                                          child: Text(line,
                                              style: AppText.of(context)
                                                  .bodySmall()),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          if (diff.isEmpty)
                            Text(
                              selected
                                  ? '当前分流与该模板应用后的结果一致。'
                                  : '应用后的分流与当前一致，仅名称不同。',
                              style: AppText.of(context)
                                  .bodySmall(context.palette.textSecondary),
                            ),
                        ],
                      ),
                    ),
                    // Sticky apply bar: always reachable without
                    // scrolling the whole diff first.
                    Container(
                      padding: const EdgeInsets.fromLTRB(AppSpacing.s20,
                          AppSpacing.s10, AppSpacing.s20, AppSpacing.lg),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: context.palette.border),
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          OutlinedButton(
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: _primaryButton(
                              inUseAsIs
                                  ? '已在使用中'
                                  : selected
                                      ? '重新应用「${preset.name}」（恢复模板）'
                                      : '应用「${preset.name}」',
                              () async {
                                if (inUseAsIs) {
                                  Navigator.of(sheetContext).pop();
                                  return;
                                }
                                if (!await _confirmDiscardUnsaved()) return;
                                if (!sheetContext.mounted) return;
                                // The residue pick goes into the
                                // core apply call: keep-as-user, or
                                // discard (cancel / reset) when the
                                // user chose cancel-with-template.
                                final bool applied = applyWithChoice != null
                                    ? applyWithChoice(
                                        residueChoice.coreChoice,
                                        subChoice,
                                      )
                                    : _engine.selectPreset(
                                        preset.id,
                                        modifiedRules: residueChoice.coreChoice,
                                        subscriptionAssets:
                                            hasSubAssets ? subChoice : null,
                                      );
                                // Close preview AND the templates sheet
                                // underneath so the refreshed overview
                                // (new scene card + policy list) is
                                // what the user lands on.
                                Navigator.of(sheetContext)
                                    .popUntil((Route<dynamic> r) => r.isFirst);
                                if (_scrollController.hasClients) {
                                  _scrollController.jumpTo(0);
                                }
                                if (mounted) setState(() {});
                                if (applied) {
                                  final int undoToken = _engine.switchUndoToken;
                                  showSkyUndoSnackBar(
                                    context,
                                    '已切换到「${preset.name}」'
                                    '${_engine.connected ? '，内核热重载中' : ''}',
                                    onUndo: () => _engine
                                        .undoLastTemplateSwitch(undoToken),
                                  );
                                } else {
                                  showSkySnackBar(context, '场景应用失败，请重试');
                                }
                              },
                            ),
                          ),
                        ],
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

  Widget _customTemplateCard(double grow) {
    final Color primary = context.palette.primarySolid;
    return Container(
      width: 176 + grow * 64,
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.s14, AppSpacing.s14, AppSpacing.s14, AppSpacing.md),
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: primary.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              _iconTile(Icons.tune_outlined, primary),
              const SizedBox(width: AppSpacing.s10),
              Expanded(
                child: Text(
                  context.tr('自定义模板'),
                  style: AppText.of(context).body().copyWith(
                      fontSize: AppType.bodyStrong,
                      fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Expanded(
            child: Text(
              context.pick(
                '复制当前方案自己改策略、顺序和出口池，保存到规则模板区，可做多个。想从其他模板起步，点它卡片上的复制编辑。',
                'Copy the current profile and edit policies, order and pools; saved under Rule Templates, make as many as you like. To start from another template, tap Copy & edit on its card.',
              ),
              style: AppText.of(context)
                  .bodySmall(context.palette.textSecondary)
                  .copyWith(fontSize: AppType.labelLarge),
            ),
          ),
          Material(
            color: primary,
            borderRadius: BorderRadius.circular(AppRadius.iconTile),
            child: InkWell(
              onTap: _copyCurrentAndEdit,
              borderRadius: BorderRadius.circular(AppRadius.iconTile),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.center,
                child: Text(
                  context.pick('复制当前方案并编辑', 'Copy current & edit'),
                  style: TextStyle(
                    color: context.palette.onPrimary,
                    fontSize: AppType.bodyCompact,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Unsaved-edit banner, derived from the active scene
  /// identity: shown whenever the active user scene differs
  /// from its saved snapshot, across restarts and sub-pages.
  Widget _customDraftBanner() {
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick(
              '规则模板「${_profile.name}」· 已修改未保存',
              'Rule template "${_profile.name}" · unsaved changes',
            ),
            style: AppText.of(context)
                .body()
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(
              '改动已在当前方案生效，但还没写回这个模板。更新保存、另存一份，或放弃修改恢复已保存版本。',
              'Edits are live in the current profile but not saved back to this template yet. Update it, save as a new template, or discard to restore the saved version.',
            ),
            style: AppText.of(context).bodySmall(context.palette.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              _primaryButton(
                context.pick('更新此模板', 'Update this template'),
                _updateActiveScene,
              ),
              OutlinedButton(
                onPressed: _saveAsNewScene,
                child: Text(context.pick('另存为', 'Save as new')),
              ),
              OutlinedButton(
                onPressed: _discardSceneEdits,
                child: Text(context.pick('放弃修改', 'Discard changes')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _goOverviewTop() {
    setState(() => _subPage = '总览');
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  String _suggestedSceneName(String base) {
    if (!_engine.userSceneNameTaken(base)) return base;
    var i = 2;
    while (_engine.userSceneNameTaken('$base $i')) {
      i++;
    }
    return '$base $i';
  }

  /// Obvious scene-name prompt shared by copy, save-as and
  /// rename. Empty and duplicate names stay in the dialog with
  /// an inline error instead of being silently suffixed.
  Future<String?> _promptSceneName({
    required String title,
    required String initialName,
    required String confirmLabel,
    String? excludeSceneId,
  }) {
    return showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => _SceneNameDialog(
        title: title,
        initialName: initialName,
        confirmLabel: confirmLabel,
        nameTaken: (String name) => _engine.userSceneNameTaken(
          name,
          excludeSceneId: excludeSceneId,
        ),
      ),
    );
  }

  Future<void> _renameUserScene(RoutingProfile scene) async {
    final String? name = await _promptSceneName(
      title: context.pick('重命名模板', 'Rename template'),
      initialName: scene.name,
      confirmLabel: context.pick('保存名称', 'Save name'),
      excludeSceneId: scene.id,
    );
    if (name == null || !mounted) return;
    final RoutingProfile? renamed = _engine.renameUserScene(scene.id, name);
    if (!mounted) return;
    showSkySnackBar(
      context,
      renamed == null
          ? context.pick('重命名失败，已有同名模板', 'Rename failed: name already exists')
          : context.pick(
              '已重命名为「${renamed.name}」', 'Renamed to "${renamed.name}"'),
    );
    setState(() {});
  }

  /// Copy the current wiring into a new user scene after the
  /// user names it, adopting the copy identity so editing
  /// continues on it.
  Future<void> _copyCurrentAndEdit() async {
    if (!await _confirmDiscardUnsaved()) return;
    if (!mounted) return;
    final String? name = await _promptSceneName(
      title: context.pick('给规则模板命名', 'Name your rule template'),
      initialName: _suggestedSceneName(context.pick(
        '${_profile.name} · 我的版',
        '${_profile.name} · my version',
      )),
      confirmLabel: context.pick('复制并编辑', 'Copy & edit'),
    );
    if (name == null || !mounted) return;
    final RoutingProfile? saved = _engine.copyCurrentToUserScene(name: name);
    if (!mounted) return;
    if (saved == null) {
      showSkySnackBar(context, context.pick('复制失败', 'Copy failed'));
      return;
    }
    Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
    _goOverviewTop();
    showSkySnackBar(
      context,
      context.pick(
        '已复制为规则模板「${saved.name}」，直接改策略，改完点更新此模板',
        'Copied to Rule Templates as "${saved.name}"; edit policies, then tap Update this template',
      ),
    );
  }

  /// Copy-edit a built-in template: generates the copy first,
  /// then switches to the copy for editing (pre-switch
  /// snapshot kept for rollback), and says so plainly.
  Future<void> _copyPresetAndEdit(RoutingProfile preset) async {
    if (!await _confirmDiscardUnsaved()) return;
    if (!mounted) return;
    final String? name = await _promptSceneName(
      title: context.pick('给规则模板命名', 'Name your rule template'),
      initialName: _suggestedSceneName(context.pick(
        '${preset.name} · 我的版',
        '${preset.name} · my version',
      )),
      confirmLabel: context.pick('复制并编辑', 'Copy & edit'),
    );
    if (name == null || !mounted) return;
    final bool switching = preset.id != _profile.id;
    final RoutingProfile? saved =
        _engine.copyPresetToUserScene(preset.id, name: name);
    if (!mounted) return;
    if (saved == null) {
      showSkySnackBar(context, context.pick('复制失败', 'Copy failed'));
      return;
    }
    Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
    _goOverviewTop();
    showSkySnackBar(
      context,
      switching
          ? context.pick(
              '已复制并切换到副本「${saved.name}」编辑，可回滚到切换前快照',
              'Copied and switched to "${saved.name}" for editing; rollback snapshot kept',
            )
          : context.pick(
              '已复制为规则模板「${saved.name}」，直接改策略，改完点更新此模板',
              'Copied to Rule Templates as "${saved.name}"; edit policies, then tap Update this template',
            ),
    );
  }

  void _updateActiveScene() {
    final RoutingProfile? saved = _engine.updateActiveUserScene();
    if (!mounted) return;
    showSkySnackBar(
      context,
      saved == null
          ? context.pick('保存失败', 'Save failed')
          : context.pick(
              '已更新规则模板「${saved.name}」', 'Updated template "${saved.name}"'),
    );
    setState(() {});
  }

  /// Explicit save-as: name prompt, new scene, adopt identity.
  Future<void> _saveAsNewScene() async {
    final String? name = await _promptSceneName(
      title: context.pick('另存为规则模板', 'Save as new template'),
      initialName: _suggestedSceneName('${_profile.name} 2'),
      confirmLabel: context.pick('保存', 'Save'),
    );
    if (name == null || !mounted) return;
    final RoutingProfile? saved = _engine.copyCurrentToUserScene(name: name);
    if (!mounted) return;
    showSkySnackBar(
      context,
      saved == null
          ? context.pick('保存失败', 'Save failed')
          : context.pick('已另存为规则模板「${saved.name}」',
              'Saved as new template "${saved.name}"'),
    );
    setState(() {});
  }

  void _discardSceneEdits() {
    final bool ok = _engine.discardActiveSceneEdits();
    if (!mounted) return;
    showSkySnackBar(
      context,
      ok
          ? context.pick(
              '已放弃修改，恢复已保存版本', 'Changes discarded; saved version restored')
          : context.pick('没有可放弃的修改', 'No changes to discard'),
    );
    setState(() {});
  }

  /// Unsaved-change protection for every apply entry: update
  /// first, switch without saving, or cancel.
  Future<bool> _confirmDiscardUnsaved() async {
    if (!_engine.activeSceneDirty) return true;
    final String? choice = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('有未保存的修改', 'Unsaved changes')),
        content: Text(context.pick(
          '规则模板「${_profile.name}」有未保存修改。切换后这些修改会丢失，先更新此模板再切换吗？',
          'Rule template "${_profile.name}" has unsaved changes that switching would lose. Update it first?',
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('cancel'),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('discard'),
            child: Text(context.pick('不保存直接切换', 'Switch without saving')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('save'),
            child: Text(context.pick('先更新', 'Update first')),
          ),
        ],
      ),
    );
    if (choice == 'save') {
      _engine.updateActiveUserScene();
      return !_engine.activeSceneDirty;
    }
    return choice == 'discard';
  }

  Future<void> _editUserScene(RoutingProfile scene) async {
    bool switched = false;
    if (scene.id != _profile.id) {
      if (!await _confirmDiscardUnsaved()) return;
      if (!mounted) return;
      switched = _engine.applyUserScenario(scene);
    }
    if (!mounted) return;
    Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
    _goOverviewTop();
    final String message = context.pick(
      '已切换到「${scene.name}」，正在编辑，改完点更新此模板',
      'Switched to "${scene.name}"; tap Update this template when done',
    );
    if (switched) {
      final int undoToken = _engine.switchUndoToken;
      showSkyUndoSnackBar(
        context,
        message,
        onUndo: () => _engine.undoLastTemplateSwitch(undoToken),
      );
    } else {
      showSkySnackBar(context, message);
    }
  }

  Future<void> _importTemplate() async {
    final TextEditingController controller = TextEditingController();
    final String? text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => controller.text.trim().isNotEmpty,
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                14,
                20,
                24 + MediaQuery.of(sheetContext).viewInsets.bottom,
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
                  const SizedBox(height: AppSpacing.s18),
                  Text(
                    '导入策略模板',
                    style: AppText.of(context).sectionTitle().copyWith(
                        fontSize: AppType.section, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppSpacing.s6),
                  Text(
                    '粘贴导出的模板文本（可含节点），导入前会自动保存当前方案快照。',
                    style: AppText.of(context).bodySmall(
                      context.palette.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.s14),
                  TextField(
                    controller: controller,
                    minLines: 5,
                    maxLines: 9,
                    decoration: skyInputDecoration(
                      context,
                      label: '模板 JSON',
                      hint: '{"id": "...", "name": "...", ...}',
                    ),
                  ),
                  const SizedBox(height: AppSpacing.s14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      OutlinedButton(
                        onPressed: () async {
                          final ClipboardData? data =
                              await Clipboard.getData(Clipboard.kTextPlain);
                          if (data?.text != null) controller.text = data!.text!;
                        },
                        child: const Text('粘贴剪贴板'),
                      ),
                      const SizedBox(width: AppSpacing.s10),
                      _primaryButton(
                        '导入',
                        () => Navigator.of(sheetContext).pop(controller.text),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    controller.dispose();
    if (text == null || text.trim().isEmpty || !mounted) return;
    try {
      // Accepts the export envelope (optionally with nodes) and the
      // older bare RoutingProfile JSON.
      final TemplateImport parsed = parseTemplateExport(text);
      if (!await _confirmDiscardUnsaved()) return;
      if (!mounted) return;
      // Snapshot pending probe-URL diffs so the prompt below
      // only lists pools this template import produced (the
      // engine detects new pool ids with an own URL differing
      // from the global one; not re-detected here).
      final Set<String> pendingProbeDiffsBefore = <String>{
        for (final diff in _engine.pendingPoolProbeUrlDiffs) diff.poolId,
      };
      final int importedNodes =
          parsed.nodes.isEmpty ? 0 : _engine.importTemplateNodes(parsed.nodes);
      _engine.importProfile(parsed.profile);
      final int undoToken = _engine.switchUndoToken;
      showSkyUndoSnackBar(
        context,
        '已切换到「${parsed.profile.name}」'
        '${importedNodes > 0 ? '，含 $importedNodes 个节点' : ''}'
        '${_engine.connected ? '，正在热重载（结果见页首状态）' : '，连接后生效'}',
        onUndo: () => _engine.undoLastTemplateSwitch(undoToken),
      );
      // 导入的池自带测速网址与全局不同：逐个覆盖（写全局）/
      // 跳过（保留池网址），不静默覆盖。
      final diffs = _engine.pendingPoolProbeUrlDiffs
          .where((diff) => !pendingProbeDiffsBefore.contains(diff.poolId))
          .toList();
      if (diffs.isNotEmpty && mounted) {
        final Set<String> overwritten = await showProbeUrlDiffDialog(
          context,
          diffs: diffs,
          onResolve: _engine.resolvePoolProbeUrlDiff,
        );
        if (overwritten.isNotEmpty && mounted) {
          showSkySnackBar(
            context,
            '已把全局测速网址写进 ${overwritten.length} 个池，'
            '其余 ${diffs.length - overwritten.length} 个保留池自己的网址',
          );
        }
      }
    } on FormatException catch (e) {
      showSkySnackBar(context, '导入失败：${e.message}');
    } catch (e) {
      showSkySnackBar(context, '导入失败：$e');
    }
  }

  // ------------------------------------------------------------------
  // Exit pools: auto-generated by region, expandable members.
  // ------------------------------------------------------------------
  Widget _poolsCard() {
    final List<_Pool> pools = _pools;
    if (pools.isEmpty) {
      return _emptyState(
          Icons.group_work_outlined, '暂无出口池', '新建一个出口池，圈定候选节点与挑选方式。',
          actionLabel: '新建出口池', onAction: () => _editPool(null));
    }
    bool isDedicated(_Pool pool) =>
        _profile.poolById(pool.id)?.isDedicatedPool ?? false;
    final List<FlowPolicy> singlePolicies = <FlowPolicy>[
      for (final FlowPolicy policy in _profile.policies)
        if (policy.action.type == FlowActionType.route && policy.hasDirectPin)
          policy,
    ];
    final int dedicatedCount = pools.where(isDedicated).length;
    final List<_Pool> visiblePools = pools.where((_Pool pool) {
      return switch (_exitKindFilter) {
        '专属' => isDedicated(pool),
        '共用' => !isDedicated(pool),
        '单一' => false,
        _ => true,
      };
    }).toList();
    final bool showSingle = _exitKindFilter == '全部' || _exitKindFilter == '单一';
    Widget filterChip(String label, int count) => ChoiceChip(
          key: ValueKey<String>('strategy-exit-kind-$label'),
          label: Text('$label · $count'),
          selected: _exitKindFilter == label,
          onSelected: (_) => setState(() => _exitKindFilter = label),
        );
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_engine.nodes.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Text(
                '尚未导入节点，池成员为空。到「代理」页导入订阅后自动填充。',
                style: AppText.of(context).bodySmall(),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                filterChip('全部', pools.length + singlePolicies.length),
                const SizedBox(width: AppSpacing.sm),
                filterChip('专属', dedicatedCount),
                const SizedBox(width: AppSpacing.sm),
                filterChip('共用', pools.length - dedicatedCount),
                const SizedBox(width: AppSpacing.sm),
                filterChip('单一', singlePolicies.length),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),
          for (int i = 0; i < visiblePools.length; i++) ...<Widget>[
            _poolRow(visiblePools[i]),
            if (i != visiblePools.length - 1 ||
                (showSingle && singlePolicies.isNotEmpty))
              const SizedBox(height: AppSpacing.cardGap),
          ],
          if (showSingle)
            for (int i = 0; i < singlePolicies.length; i++) ...<Widget>[
              _singleExitRow(singlePolicies[i]),
              if (i != singlePolicies.length - 1)
                const SizedBox(height: AppSpacing.cardGap),
            ],
          if (visiblePools.isEmpty && (!showSingle || singlePolicies.isEmpty))
            Text('暂无$_exitKindFilter出口',
                style: AppText.of(context).bodySmall()),
        ],
      ),
    );
  }

  Widget _singleExitRow(FlowPolicy policy) {
    final ProxyNode? node = _engine.nodes
        .where((ProxyNode n) => n.id == policy.directNodeId)
        .firstOrNull;
    final ResolvedCardStyle? style =
        _cardStyle(CardStyleScope.proxy, 'proxy.single.${policy.id}');
    final bool expanded = _expandedSingles.contains(policy.id);
    final Widget header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        PoolCardHeader.fromFields(
          fields: PoolCardFields.forSingle(
            context,
            nodeName: node?.name ?? policy.directNodeId ?? '单一节点',
            policyName: policy.name,
            policyEnabled: policy.enabled,
            regionCode: node?.region ?? '',
            latencyText: '—',
            latencyColor: context.palette.textMuted,
          ),
          style: style,
          trailing: CardStyleEntryButton(
            slotId: 'proxy.single.${policy.id}',
            slotLabel: node?.name ?? policy.name,
            scope: CardStyleScope.proxy,
            compact: true,
          ),
          expanded: expanded,
          onTap: () => setState(() => expanded
              ? _expandedSingles.remove(policy.id)
              : _expandedSingles.add(policy.id)),
        ),
        if (expanded) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '单一节点出口：规则「${policy.name}」固定走此节点，不建池；'
            '在代理页「出口 → 单一」可换节点或改回专属/共用。',
            style: AppText.of(context).caption(),
          ),
        ],
      ],
    );
    return Opacity(
      opacity: policy.enabled ? 1 : 0.55,
      child: style == null
          ? Container(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.s14, AppSpacing.lg, AppSpacing.s14),
              decoration: BoxDecoration(
                color: context.palette.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.innerCard),
                border: Border.all(color: context.palette.border),
              ),
              child: header,
            )
          : SkyCard(
              style: style,
              contentPadding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.s14, AppSpacing.lg, AppSpacing.s14),
              child: header,
            ),
    );
  }

  Widget _poolRow(_Pool pool) {
    final ExitPool? model = _profile.poolById(pool.id);
    final bool inactive = model != null && _profile.isPoolInactive(model);
    final List<ProxyNode> members =
        model == null ? <ProxyNode>[] : _engine.poolMembers(model);
    final List<ProxyNode> candidates =
        model == null ? <ProxyNode>[] : _engine.poolCandidates(model);
    final Set<String> excludedIds =
        model?.excludedNodeIds.toSet() ?? <String>{};
    final int refCount =
        _profile.policies.where((p) => p.poolId == pool.id).length;
    final SelectorType selector = model?.selectorType ?? SelectorType.auto;
    // Current node from the engine resolver — same truth as
    // home and the proxy page, never the stored pin alone.
    final CurrentExit? current =
        model == null ? null : _engine.currentExitOf(model);
    final String? selectedNodeId = current?.node?.id;
    final String currentLabel = switch (current?.basis) {
      CurrentExitBasis.direct => '当前 直连',
      CurrentExitBasis.reject => '当前 拦截',
      CurrentExitBasis.none || null => members.isEmpty ? '暂无节点' : '未选',
      _ => '当前 ${current!.node!.name}',
    };
    final ResolvedCardStyle? style =
        _cardStyle(CardStyleScope.proxy, 'proxy.pool.${pool.id}');
    return Opacity(
      opacity: inactive ? 0.55 : 1,
      child: _poolShell(
        style,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // Same factory / fields / badge row as 首页 and
            // 代理 → 出口 for the same pool.
            PoolCardHeader.fromFields(
              fields: model == null
                  ? PoolCardFields(
                      name: pool.name,
                      modeLabel: poolModeBadgeLabel(context, selector),
                      modeColor: poolModeColor(context, selector),
                      currentLabel: currentLabel,
                      metaLine: '${candidates.length}节点 · 健康 0',
                      timingLine: '',
                      regionCode: current?.node?.region ?? '',
                      latencyText: '无',
                      latencyColor: context.palette.textMuted,
                    )
                  : PoolCardFields.forPool(
                      context,
                      pool: model,
                      profile: _profile,
                      currentBasisLabel:
                          current?.node == null ? null : current!.basisLabel,
                      currentName: switch (current?.basis) {
                        CurrentExitBasis.direct => '直连',
                        CurrentExitBasis.reject => '拦截',
                        CurrentExitBasis.none ||
                        null =>
                          members.isEmpty ? '暂无节点' : '未选',
                        _ => current!.node!.name,
                      },
                      memberCount: candidates.length,
                      healthyCount: candidates
                          .where((ProxyNode n) =>
                              latencyScore(widget.controller
                                  ?.latencyOf(n.id)
                                  ?.latencyMs) >=
                              70)
                          .length,
                      excludedCount: excludedIds.length,
                      timingLine: inactive
                          ? '规则已关闭 · 不测速'
                          : () {
                              final timing = _engine.poolProbeTiming(model);
                              return poolTimingLine(
                                lastProbeAt: timing.lastProbeAt,
                                nextProbeAt: timing.nextProbeAt,
                                lastAttemptAt: timing.lastAttemptAt,
                                lastAttemptAllFailed:
                                    timing.lastAttemptAllFailed,
                                connected: _engine.connected,
                                manual: selector == SelectorType.manual,
                                chain: model.isChain,
                                manualFailoverEnabled:
                                    _engine.manualFailoverEnabled,
                                compact: true,
                                probing: _poolSpeedTesting,
                              );
                            }(),
                      regionCode: current?.node?.region ?? '',
                      latencyText: () {
                        final int? ms = current?.node == null
                            ? null
                            : widget.controller
                                ?.latencyOf(current!.node!.id)
                                ?.latencyMs;
                        return current?.node == null
                            ? '无'
                            : (ms != null && ms > 0)
                                ? '$ms ms'
                                : '未测速';
                      }(),
                      latencyColor: () {
                        final int? ms = current?.node == null
                            ? null
                            : widget.controller
                                ?.latencyOf(current!.node!.id)
                                ?.latencyMs;
                        return (ms != null && ms > 0)
                            ? context.palette.latencyColor(ms)
                            : context.palette.textMuted;
                      }(),
                    ),
              style: style,
              trailing: CardStyleEntryButton(
                slotId: 'proxy.pool.${pool.id}',
                slotLabel: pool.name,
                scope: CardStyleScope.proxy,
                compact: true,
              ),
              expanded: pool.expanded,
              onTap: () => setState(() {
                if (pool.expanded) {
                  _expandedPools.remove(pool.id);
                } else {
                  _expandedPools.add(pool.id);
                }
              }),
            ),
            if (pool.expanded && model != null) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                poolScopeNote(context, model),
                style: AppText.of(context).caption(),
              ),
              const SizedBox(height: AppSpacing.md),
              // The one expanded-pool surface, shared verbatim with
              // 代理 → 分组 (same panel widget, same pool truth):
              // mode segmented + 高级， edit / speed capsules,
              // enable-policy switch, member search / sort /
              // favorite pinning / rich rows / paging.
              Builder(
                builder: (BuildContext context) {
                  final List<ExitNode> nodes = <ExitNode>[
                    for (final ProxyNode n in _engine.nodes)
                      exitNodeOf(
                        n,
                        sourceName: widget.sourceNameOf?.call(n) ??
                            (n.subscriptionId == null ? '手动添加' : '订阅节点'),
                        latency: widget.controller?.latencyOf(n.id),
                      ),
                  ];
                  final ExitGroup group = exitGroupForPool(
                    pool: model,
                    members: members,
                    candidates: candidates,
                    selectedNodeId: selectedNodeId,
                    ruleCount: refCount,
                    policiesEnabled: refCount == 0
                        ? null
                        : _profile.policies
                            .where((p) => p.poolId == pool.id)
                            .any((p) => p.enabled),
                    purpose: '策略出口池',
                  );
                  return PoolExpansionPanel(
                    key: ValueKey<String>('pool-panel-${pool.id}'),
                    group: group,
                    nodes: nodes,
                    isPool: true,
                    connected: _engine.connected,
                    controller: widget.controller,
                    engine: _engine,
                    // Chain pools: the editor sheet only renames and
                    // preserves hop order here, so keep the honest
                    // 编辑出口池 label (hop order shows in the panel).
                    editLabel: group.isChain ? '编辑出口池' : null,
                    onEditPool: () => _editPool(pool),
                    onSpeedTestGroup: widget.controller == null
                        ? null
                        : () => _speedTestPool(group, nodes),
                    speedTesting: _poolSpeedTesting,
                    speedLabel: '测速中 $_poolSpeedDone/$_poolSpeedTotal',
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Rule sets: name / type / count / updated / switch / refresh.
  // ------------------------------------------------------------------
  Widget _ruleSetsCard() {
    final String query = _ruleSetQuery.trim().toLowerCase();
    final List<_RuleSet> all = _ruleSets;
    final List<_RuleSet> visible = all
        .where((r) =>
            (_ruleSetFilter != '自定义' || r.isCustom) &&
            (query.isEmpty || r.searchText.contains(query)))
        .toList();
    final int customCount = all.where((r) => r.isCustom).length;
    final int enabledCount = all.where((r) => r.enabled).length;
    // Incremental reveal: building every row (31+ sets, each with
    // switches/buttons) on every progress rebuild was part of the
    // update jank. Search/filter resets the cap via the setters.
    final List<(String, List<_RuleSet>)> groups = _groupedRuleSets(visible);
    var remaining = _ruleSetVisibleCap;
    final List<(String, List<_RuleSet>)> shownGroups =
        <(String, List<_RuleSet>)>[];
    for (final (String group, List<_RuleSet> items) in groups) {
      if (remaining <= 0) break;
      shownGroups.add((
        group,
        items.length <= remaining ? items : items.sublist(0, remaining),
      ));
      remaining -= items.length;
    }
    final int shownCount =
        shownGroups.fold(0, (int sum, g) => sum + g.$2.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // Search first: finding a set is the common job, so it sits
        // above the one-tap / source / catalog cards. Stacked on
        // narrow width / large text so the filter chips do not
        // crush the search field (or overflow the row).
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool stacked =
                MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
                    constraints.maxWidth < 340;
            final Widget search = _searchField(
              controller: _ruleSetSearch,
              query: _ruleSetQuery,
              hint:
                  context.pick('搜索名称 / tag / 来源', 'Search name / tag / source'),
              onChanged: (String v) => setState(() {
                _ruleSetQuery = v;
                _ruleSetVisibleCap = _ruleSetPageSize;
              }),
            );
            final Widget filter = ChoiceChips(
              options: <String>[
                context.tr('全部'),
                '${context.pick('自定义', 'Custom')} $customCount'
              ],
              selected: _ruleSetFilter == '自定义'
                  ? '${context.pick('自定义', 'Custom')} $customCount'
                  : context.tr('全部'),
              onSelected: (String v) => setState(() {
                _ruleSetFilter =
                    v.startsWith(context.pick('自定义', 'Custom')) ? '自定义' : '全部';
                _ruleSetVisibleCap = _ruleSetPageSize;
              }),
            );
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  search,
                  const SizedBox(height: AppSpacing.sm),
                  Align(alignment: Alignment.centerLeft, child: filter),
                ],
              );
            }
            return Row(
              children: <Widget>[
                Expanded(child: search),
                const SizedBox(width: AppSpacing.sm),
                filter,
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.cardGap),
        // 一键推荐 + 来源 below the search.
        _oneTapRecommendedCard(),
        const SizedBox(height: AppSpacing.cardGap),
        _rulesetSourceCard(),
        const SizedBox(height: AppSpacing.cardGap),
        // 3) 推荐目录 (collapsed by default) + 粘贴添加.
        _recommendedRuleSetsCard(),
        const SizedBox(height: AppSpacing.cardGap),
        _pasteAddRuleSetsButton(),
        const SizedBox(height: AppSpacing.s20),
        // 4) List header: count + update-all, progress under it.
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '规则集 $enabledCount/${all.length} 已启用',
              style: AppText.of(context).sectionTitle().copyWith(
                  fontSize: AppType.bodyStrong, fontWeight: FontWeight.w700),
            ),
            TextButton.icon(
              onPressed: _engine.rulesetUpdating
                  ? null
                  : () async {
                      final String message =
                          await _engine.updateRuleSets(force: true);
                      if (mounted) showSkySnackBar(context, message);
                    },
              icon: _engine.rulesetUpdating
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_download_outlined, size: 16),
              label: Text(_engine.rulesetUpdating ? '更新中' : '全部更新'),
            ),
          ],
        ),
        if (_engine.rulesetProgress != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          LinearProgressIndicator(
            value: _engine.rulesetProgress!.$2 == 0
                ? null
                : _engine.rulesetProgress!.$1 / _engine.rulesetProgress!.$2,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _engine.rulesetStatus ?? '',
            style: AppText.of(context).caption(),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        // Grouped clean rows.
        if (visible.isEmpty)
          _plainCard(
            child: Text(
              query.isNotEmpty
                  ? '没有匹配「$_ruleSetQuery」的规则集，可按名称、tag 或来源域名搜索。'
                  : '还没有自定义规则集，点上方「粘贴链接添加」，'
                      '或从推荐里一键添加；可添加任意多个，各自独立管理。',
              style: AppText.of(context).bodySmall(),
            ),
          )
        else
          for (final (String group, List<_RuleSet> items)
              in shownGroups) ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.s6, AppSpacing.md, AppSpacing.s6, AppSpacing.sm),
              child: Row(
                children: <Widget>[
                  Text(
                    group,
                    style: AppText.of(context)
                        .bodySmall(context.palette.textSecondary)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: AppSpacing.s6),
                  Text('${items.length} 个',
                      style: AppText.of(context).caption()),
                ],
              ),
            ),
            _rowsCard(<Widget>[
              for (final _RuleSet ruleSet in items) _ruleSetRow(ruleSet),
            ]),
          ],
        if (shownCount < visible.length) ...<Widget>[
          const SizedBox(height: AppSpacing.cardGap),
          Center(
            child: OutlinedButton(
              onPressed: () =>
                  setState(() => _ruleSetVisibleCap += _ruleSetPageSize * 2),
              child: Text('展开更多（还有 ${visible.length - shownCount} 个）'),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        _rulesetAutoUpdateCard(),
        const SizedBox(height: AppSpacing.md),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s6),
          child: Text(
            '缺失的本地缓存会在连接前自动下载；点行尾刷新可立即检查更新。'
            '关闭某个规则集后，引用它的分类将不再按它匹配：唯一条件时会整条停用；'
            '「全部命中」或取反分类少了这一条件后可能扩大匹配，关闭前请核对。'
            '更新失败或超过 7 天未更新的集会在行内标出。',
            style: AppText.of(context).caption(),
          ),
        ),
      ],
    );
  }

  /// Source picker, directly under the one-tap card: built-in
  /// sources as a single-select group, then the user's custom
  /// source library (also single-select against the built-ins).
  Widget _rulesetSourceCard() {
    final List<CustomRulesetSource> customSources =
        _profile.customRulesetSources;
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                '规则集来源',
                style: AppText.of(context).sectionTitle().copyWith(
                    fontSize: AppType.bodyStrong, fontWeight: FontWeight.w700),
              ),
              Text('单选 · 默认 SagerNet', style: AppText.of(context).caption()),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '单选一个来源：默认 SagerNet（推荐），也可切 DustinWin，'
            '或使用下方保存的自定义来源。切换后果：新来源下属规则集会全部启用'
            '（原先单独关掉的也会重新打开），旧来源下属规则集同步取消，'
            '自定义集不受影响；旧来源的本地缓存不会迁移到新来源，'
            '新来源需要重新下载；下载失败也不会自动切回旧来源，'
            '需要手动切回或重试更新。',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.s10),
          for (final String source in RulesetSource.builtinIds) ...<Widget>[
            _sourceCard(source, RulesetSource.labels[source]!),
            const SizedBox(height: AppSpacing.sm),
          ],
          const Divider(height: AppSpacing.lg),
          Row(
            children: <Widget>[
              Expanded(
                child: Wrap(
                  spacing: AppSpacing.s6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      '我的自定义来源',
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '${customSources.length} 个',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              // Always present — including while a custom source
              // is in use — so the library can grow without first
              // switching away from the active source.
              TextButton.icon(
                onPressed: () => _showCustomSourceEditor(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新增来源'),
              ),
            ],
          ),
          if (customSources.isEmpty)
            Text(
              '还没有自定义来源。新增后可保存多个 URL 模板，'
              '与内置来源一起单选切换。',
              style: AppText.of(context).caption(),
            )
          else
            for (int i = 0; i < customSources.length; i++) ...<Widget>[
              _customSourceCard(customSources[i]),
              if (i != customSources.length - 1)
                const SizedBox(height: AppSpacing.sm),
            ],
        ],
      ),
    );
  }

  /// Auto-update as one compact settings row at the bottom.
  Widget _rulesetAutoUpdateCard() {
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text('自动更新规则集',
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600)),
              ),
              skyIosSwitch(
                context,
                value: _engine.rulesetAutoUpdateEnabled,
                onChanged: (bool v) => _engine.setRulesetAutoUpdate(enabled: v),
              ),
            ],
          ),
          if (_engine.rulesetAutoUpdateEnabled) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            ChoiceChips(
              options: const <String>['每 6 小时', '每 12 小时', '每天', '每周'],
              selected: switch (_engine.rulesetAutoUpdateIntervalHours) {
                6 => '每 6 小时',
                12 => '每 12 小时',
                168 => '每周',
                _ => '每天',
              },
              onSelected: (String v) => _engine.setRulesetAutoUpdate(
                intervalHours: switch (v) {
                  '每 6 小时' => 6,
                  '每 12 小时' => 12,
                  '每周' => 168,
                  _ => 24,
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Top card: one-tap enable the recommended sets for the current
  /// scene (enabled policies' sets + 「我的推荐」 pins), everything
  /// else off. The diff is shown before tapping, not hidden.
  Widget _oneTapRecommendedCard() {
    final RecommendedEnablePlan plan = _engine.recommendedRulesetPlan;
    String names(List<String> tags) => tags
        .take(4)
        .map((String t) => ruleSetDisplayName(_profile, t))
        .join('、');
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                '一键启用推荐规则集',
                style: AppText.of(context).sectionTitle().copyWith(
                    fontSize: AppType.bodyStrong, fontWeight: FontWeight.w700),
              ),
              // Info pill (not TagChip): a long scene name
              // wraps instead of ellipsizing at TagChip's
              // 200px single-line cap.
              _infoPill('当前场景 · ${plan.sceneName}'),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '按当前场景启用的策略自动对齐：该开的开、其余关，'
            '「我的推荐」里收藏的集在任何场景都保留。',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            plan.summary,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(fontWeight: FontWeight.w600),
          ),
          if (plan.toEnable.isNotEmpty)
            Text(
                '将启用：${names(plan.toEnable)}'
                '${plan.toEnable.length > 4 ? ' 等 ${plan.toEnable.length} 个' : ''}',
                style: AppText.of(context).caption()),
          if (plan.toDisable.isNotEmpty)
            Text(
                '将关闭：${names(plan.toDisable)}'
                '${plan.toDisable.length > 4 ? ' 等 ${plan.toDisable.length} 个' : ''}',
                style: AppText.of(context).caption()),
          if (plan.missingTags.isNotEmpty)
            Text(
              '被策略引用但未添加：${names(plan.missingTags)}，'
              '可从下方推荐或粘贴链接补上。',
              style: AppText.of(context).caption(context.palette.warning),
            ),
          const SizedBox(height: AppSpacing.s10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: plan.isNoop || _engine.rulesetUpdating
                  ? null
                  : () {
                      final String message =
                          _engine.enableRecommendedRuleSets();
                      showSkySnackBar(context, message);
                    },
              icon: const Icon(Icons.auto_fix_high_outlined, size: 16),
              label: Text(plan.isNoop ? '已是推荐状态' : '一键启用推荐'),
            ),
          ),
        ],
      ),
    );
  }

  /// Group rows by purpose / bound category: 国内直连, proxy
  /// categories (generic 代理分类 for auto-created bindings, then
  /// 代理分类 · <分类名> per bound category), 拦截, 自定义未绑定.
  /// Group order and labels are computed per row in [_ruleSets].
  List<(String, List<_RuleSet>)> _groupedRuleSets(List<_RuleSet> visible) {
    final Map<String, List<_RuleSet>> byGroup = <String, List<_RuleSet>>{};
    final Map<String, int> orderOf = <String, int>{};
    for (final _RuleSet r in visible) {
      byGroup.putIfAbsent(r.groupLabel, () => <_RuleSet>[]).add(r);
      final int known = orderOf[r.groupLabel] ?? 1 << 30;
      if (r.groupOrder < known) orderOf[r.groupLabel] = r.groupOrder;
    }
    final List<String> labels = byGroup.keys.toList()
      ..sort((a, b) {
        final int byOrder = orderOf[a]! - orderOf[b]!;
        return byOrder != 0 ? byOrder : a.compareTo(b);
      });
    return <(String, List<_RuleSet>)>[
      for (final String label in labels)
        (
          label,
          byGroup[label]!
            ..sort((a, b) {
              final int byBinding = a.bindingLabel.compareTo(b.bindingLabel);
              return byBinding != 0 ? byBinding : a.name.compareTo(b.name);
            }),
        ),
    ];
  }

  /// The prominent entry point: paste one or many rule-set links.
  Widget _pasteAddRuleSetsButton() {
    return Material(
      color: AppColors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.card),
      child: Ink(
        decoration: BoxDecoration(
          gradient: context.palette.primaryGradient,
          borderRadius: BorderRadius.circular(AppRadius.card),
        ),
        child: InkWell(
          onTap: _showAddRuleSetsSheet,
          borderRadius: BorderRadius.circular(AppRadius.card),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.s18, AppSpacing.lg, AppSpacing.s14, AppSpacing.lg),
            child: Row(
              children: <Widget>[
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: context.palette.onPrimary.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Icon(
                    Icons.content_paste_go_outlined,
                    color: context.palette.onPrimary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '粘贴链接添加',
                        style: TextStyle(
                          color: context.palette.onPrimary,
                          fontSize: AppType.bodyStrong,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        '支持 .srs / JSON / Clash YAML / 文本列表，可多行批量粘贴',
                        style: TextStyle(
                          color: context.palette.onPrimary,
                          fontSize: AppType.labelLarge,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right,
                    color: context.palette.onPrimary, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _rulesetActionLabel(String action) =>
      switch (action.trim().toLowerCase()) {
        'direct' || '直连' => '直连',
        'reject' || 'block' || '拦截' => '拦截',
        _ => '代理',
      };

  bool _isRecommendedAdded(RecommendedRuleset r) {
    final String normalized = normalizeRulesetUrl(r.url);
    return _profile.ruleSets.any((ref) =>
        ref.logicalTag == r.tag ||
        (ref.url != null && normalizeRulesetUrl(ref.url!) == normalized));
  }

  /// One-tap recommended catalog, grouped by purpose.
  Widget _recommendedRuleSetsCard() {
    final Map<String, List<RecommendedRuleset>> byGroup =
        <String, List<RecommendedRuleset>>{};
    for (final RecommendedRuleset r in recommendedRulesets) {
      byGroup.putIfAbsent(r.group, () => <RecommendedRuleset>[]).add(r);
    }
    final int notAdded = recommendedRulesets
        .where((RecommendedRuleset r) => !_isRecommendedAdded(r))
        .length;
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            onTap: () =>
                setState(() => _recommendedExpanded = !_recommendedExpanded),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '推荐规则集',
                    style: AppText.of(context).sectionTitle().copyWith(
                        fontSize: AppType.bodyStrong,
                        fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  notAdded == 0 ? '已全部添加' : '$notAdded 个可添加',
                  style: AppText.of(context).caption(),
                ),
                const SizedBox(width: AppSpacing.xs),
                Icon(
                  _recommendedExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 20,
                  color: context.palette.textSecondary,
                ),
              ],
            ),
          ),
          if (_recommendedExpanded) ...<Widget>[
            for (final MapEntry<String, List<RecommendedRuleset>> group
                in byGroup.entries) ...<Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    0, AppSpacing.s14, 0, AppSpacing.xs),
                child: Text(
                  group.key,
                  style: AppText.of(context)
                      .bodySmall(context.palette.textSecondary)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              for (int i = 0; i < group.value.length; i++) ...<Widget>[
                _recommendedRuleSetRow(group.value[i]),
                if (i != group.value.length - 1)
                  Divider(height: 1, color: context.palette.border),
              ],
            ],
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _showAddRuleSetsSheet,
                icon: const Icon(Icons.add_link, size: 16),
                label: const Text('没找到？粘贴链接自定义添加（有模板）'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _recommendedRuleSetRow(RecommendedRuleset r) {
    final bool added = _isRecommendedAdded(r);
    final bool adding = _addingRecommended.contains(r.url);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s9),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        r.name,
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.s6),
                    TagChip(
                        label: '建议${_rulesetActionLabel(r.suggestedAction)}'),
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  r.description,
                  style: AppText.of(context).caption(),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (added)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.check_circle,
                  size: 16,
                  color: context.palette.success,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '已添加',
                  style: AppText.of(context)
                      .bodySmall(context.palette.success)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            )
          else
            TextButton.icon(
              onPressed: adding || _engine.rulesetUpdating
                  ? null
                  : () async {
                      setState(() => _addingRecommended.add(r.url));
                      final String message =
                          await _engine.addRecommendedRuleset(r);
                      if (!mounted) return;
                      setState(() => _addingRecommended.remove(r.url));
                      showSkySnackBar(
                        context,
                        message.split('\n').take(2).join(' '),
                      );
                    },
              icon: adding
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add, size: 16),
              label: Text(adding ? '添加中' : '添加'),
            ),
        ],
      ),
    );
  }

  (IconData, Color) _ruleSetIcon(String tag) {
    final String t = tag.toLowerCase();
    if (t.contains('ads') || t.contains('ad')) {
      return (Icons.block, AppColors.catRed);
    }
    if (t.contains('private') || t.contains('lan')) {
      return (Icons.home_outlined, AppColors.catVioletSoft);
    }
    if (t.contains('cn') || t.contains('china')) {
      return (Icons.flag_outlined, AppColors.catGreen);
    }
    if (t.contains('ai') || t.contains('openai') || t.contains('anthropic')) {
      return (Icons.auto_awesome_outlined, AppColors.catVioletSoft);
    }
    if (t.contains('stream') ||
        t.contains('netflix') ||
        t.contains('youtube') ||
        t.contains('media')) {
      return (Icons.play_circle_outline, AppColors.catAmber);
    }
    if (t.contains('social') ||
        t.contains('telegram') ||
        t.contains('twitter')) {
      return (Icons.forum_outlined, AppColors.catCyan);
    }
    if (t.contains('final') || t.contains('geolocation')) {
      return (Icons.public, AppColors.catIndigo);
    }
    return (Icons.format_list_bulleted, AppColors.catIndigo);
  }

  Widget _ruleSetRow(_RuleSet ruleSet) {
    final (IconData icon, Color color) =
        _ruleSetIcon('${ruleSet.id} ${ruleSet.displayName ?? ''}');
    final List<String> meta = <String>[
      ruleSet.bindingLabel,
      if (ruleSet.count > 1) '来源已选 ${ruleSet.enabledCount}/${ruleSet.count}',
      if (ruleSet.entryCount != null) '${ruleSet.entryCount} 条',
      if (ruleSet.sizeLabel.isNotEmpty) ruleSet.sizeLabel,
      ruleSet.updated,
      if (ruleSet.myRecommended) '★ 我的推荐',
    ];
    return InkWell(
      onTap: () => _editRuleSet(ruleSet),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg, AppSpacing.s11, AppSpacing.sm, AppSpacing.s11),
        child: Row(
          children: <Widget>[
            _iconTile(icon, color, size: 36),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    ruleSet.name,
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  // Meta (binding/count/size/updated/star)
                  // wraps in full instead of one-line ellipsis
                  // dropping the tail fields.
                  Text(
                    meta.join(' · '),
                    style: AppText.of(context).caption(),
                  ),
                  if (ruleSet.isCustom && !ruleSet.isBound)
                    Text(
                      '未绑定分类，不参与分流（点行编辑或重新添加时绑定）',
                      style: AppText.of(context)
                          .caption(context.palette.warning)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  if (ruleSet.lastError != null)
                    Text(
                      '更新失败：${ruleSet.lastError}',
                      style: AppText.of(context)
                          .caption(context.palette.danger)
                          .copyWith(fontWeight: FontWeight.w600),
                    )
                  else if (ruleSet.staleDays > 7)
                    Text(
                      '可能失效：已 ${ruleSet.staleDays} 天未更新',
                      style: AppText.of(context)
                          .caption(context.palette.warning)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: ruleSet.myRecommended ? '移出我的推荐' : '加入我的推荐',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
              onPressed: () {
                _engine.setRuleSetMyRecommended(
                    ruleSet.id, !ruleSet.myRecommended);
                showSkySnackBar(
                  context,
                  ruleSet.myRecommended ? '已移出我的推荐' : '已加入我的推荐：一键启用推荐时在任何场景都保留',
                );
              },
              icon: Icon(
                ruleSet.myRecommended ? Icons.star : Icons.star_border,
                size: 18,
              ),
              color: ruleSet.myRecommended
                  ? AppColors.catAmber
                  : context.palette.textSecondary,
            ),
            IconButton(
              tooltip: '立即更新',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
              onPressed: _engine.rulesetUpdating
                  ? null
                  : () async {
                      final String message =
                          await _engine.updateRuleSet(ruleSet.id);
                      if (mounted) showSkySnackBar(context, message);
                    },
              icon: const Icon(Icons.refresh, size: 18),
              color: context.palette.textSecondary,
            ),
            skyIosSwitch(
              context,
              value: ruleSet.enabled,
              onChanged: (bool v) => _engine.setRuleSetEnabled(ruleSet.id, v),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Flow classes: explanation card + rows (icon, name, condition
  // count, chevron). Tap keeps the multi-condition editor.
  // ------------------------------------------------------------------
  int _conditionEntries(FlowClass c) =>
      c.domains.length +
      c.domainSuffixes.length +
      c.domainKeywords.length +
      c.domainRegexes.length +
      c.ipCidrs.length +
      c.ports.length +
      c.portRanges.length +
      c.processNames.length +
      c.processPaths.length +
      c.packageNames.length +
      c.protocols.length +
      c.networks.length +
      c.ruleSetTags.length +
      c.wifiSsids.length +
      c.sourceIpCidrs.length +
      c.sourcePorts.length +
      (c.ipIsPrivate == null ? 0 : 1);

  // ------------------------------------------------------------------
  // Flow policies: ordered list, drag to reorder. The catch-all
  // stays pinned last. Dragging rewrites list order AND descending
  // priorities, so the visual order is the compiled match order
  // (compiler sorts by priority, then list position).
  // ------------------------------------------------------------------
  bool _isCatchAll(FlowPolicy policy) =>
      _conditionEntries(policy.flowClass) == 0;

  void _applyPolicyOrder(List<FlowPolicy> ordered) {
    final int n = ordered.length;
    _engine.applyProfile(_profile.copyWith(
      policies: <FlowPolicy>[
        for (int i = 0; i < n; i++) ordered[i].copyWith(priority: (n - i) * 10),
      ],
    ));
  }

  void _onPolicyReorder(int oldIndex, int newIndex) {
    final List<FlowPolicy> ordered = List<FlowPolicy>.of(_profile.policies);
    if (_isCatchAll(ordered[oldIndex])) return;
    // onReorderItem already adjusts newIndex for the removed item.
    // Never drop below a trailing catch-all.
    final int maxIndex = ordered.isNotEmpty && _isCatchAll(ordered.last)
        ? ordered.length - 2
        : ordered.length - 1;
    if (newIndex > maxIndex) newIndex = maxIndex;
    if (newIndex < 0) newIndex = 0;
    final FlowPolicy moved = ordered.removeAt(oldIndex);
    ordered.insert(newIndex, moved);
    _applyPolicyOrder(ordered);
  }

  // ------------------------------------------------------------------
  // Hit diagnosis: per-policy hit / zero / why, with real actions
  // (enable, turn hit-recording on, edit, simulate). Session scope;
  // shared outbounds are never split by guesswork.
  // ------------------------------------------------------------------
  /// 页签副文案只留一行短计数，避免换行撑高页签格。
  String _hitTabLabel() {
    final List<PolicyDiagnosis> diags =
        diagnosePolicies(_profile, _engine.outboundHits);
    if (diags.isEmpty) return context.pick('暂无数据', 'No data');
    final int hit = diags
        .where((PolicyDiagnosis d) =>
            d.kind == PolicyDiagnosisKind.hit ||
            d.kind == PolicyDiagnosisKind.sharedHit)
        .length;
    return context.pick(
        '命中 $hit/${diags.length}', 'Hits $hit/${diags.length}');
  }

  String _hitSummaryLabel() {
    final List<PolicyDiagnosis> diags =
        diagnosePolicies(_profile, _engine.outboundHits);
    if (diags.isEmpty) return '逐策略诊断';
    final int hit = diags
        .where((PolicyDiagnosis d) =>
            d.kind == PolicyDiagnosisKind.hit ||
            d.kind == PolicyDiagnosisKind.sharedHit)
        .length;
    final int attention =
        diags.where((PolicyDiagnosis d) => d.needsAttention).length;
    return '命中 $hit/${diags.length} · 需关注 $attention';
  }

  void _diagFixPolicy(FlowPolicy policy, {bool? enabled, bool? logHits}) {
    final List<FlowPolicy> policies = <FlowPolicy>[
      for (final FlowPolicy p in _profile.policies)
        if (p.id == policy.id)
          p.copyWith(enabled: enabled, logHits: logHits)
        else
          p,
    ];
    _engine.applyProfile(_profile.copyWith(policies: policies));
    showSkySnackBar(
      context,
      _engine.connected ? '已更新并热重载，产生新流量后诊断会刷新' : '已保存，连接后生效',
    );
  }

  Widget _hitsCard() {
    final List<PolicyDiagnosis> diags =
        diagnosePolicies(_profile, _engine.outboundHits);
    final int totalConnections =
        _engine.outboundHits.fold(0, (int sum, h) => sum + h.connections);
    bool inFilter(PolicyDiagnosis d) => switch (_diagFilter) {
          '已命中' => d.kind == PolicyDiagnosisKind.hit ||
              d.kind == PolicyDiagnosisKind.sharedHit,
          '零命中' => d.kind == PolicyDiagnosisKind.zero ||
              d.kind == PolicyDiagnosisKind.sharedZero,
          '需关注' =>
            d.needsAttention || d.kind == PolicyDiagnosisKind.unverifiable,
          _ => true,
        };
    int countOf(String filter) {
      final String keep = _diagFilter;
      _diagFilter = filter;
      final int n = diags.where(inFilter).length;
      _diagFilter = keep;
      return n;
    }

    final List<PolicyDiagnosis> shown = diags.where(inFilter).toList();
    (String, Color) chipOf(PolicyDiagnosisKind kind) => switch (kind) {
          PolicyDiagnosisKind.hit => ('已命中', context.palette.success),
          PolicyDiagnosisKind.sharedHit => ('共用命中', AppColors.accentBlue),
          PolicyDiagnosisKind.zero => ('零命中', context.palette.warning),
          PolicyDiagnosisKind.sharedZero => ('共用零命中', context.palette.warning),
          PolicyDiagnosisKind.disabled => ('已停用', AppColors.neutral),
          PolicyDiagnosisKind.logHitsOff => ('未记录', context.palette.danger),
          PolicyDiagnosisKind.unverifiable => ('不可验证', AppColors.neutral),
          PolicyDiagnosisKind.rulesetUnavailable => (
              '规则集未就绪',
              context.palette.danger
            ),
        };
    String targetOf(FlowPolicy policy) => switch (policy.action.type) {
          FlowActionType.route => poolDisplayName(_profile, policy.poolId),
          FlowActionType.direct => '直连',
          FlowActionType.reject || FlowActionType.block => '拦截',
          FlowActionType.dns => 'DNS',
        };

    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader('命中诊断'),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _engine.connected
                ? '本次会话 $totalConnections 条连接 · 活跃 ${_engine.activeConnections} 条 · ${_hitSummaryLabel()}'
                : '未连接：以下为上次会话口径（内核停止即清空），连接并产生流量后刷新',
            style: AppText.of(context).bodySmall(),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '命中按出口链头（池/策略出口）归因：共用出口不硬拆；拦截/DNS 不回传出口，标为不可验证；规则集无本地副本的策略会单独标出。',
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              for (final String filter in <String>['全部', '已命中', '零命中', '需关注'])
                GestureDetector(
                  key: ValueKey<String>('diag-filter-$filter'),
                  onTap: () => setState(() => _diagFilter = filter),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    // No alignment: in a Wrap it expands to full
                    // width (giant full-row pill).
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md, vertical: AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: _diagFilter == filter
                          ? context.palette.primarySolid
                          : context.palette.surfaceMuted,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Text(
                        '$filter ${countOf(filter)}',
                        textAlign: TextAlign.center,
                        style: AppText.of(context).caption().copyWith(
                              color: _diagFilter == filter
                                  ? context.palette.onPrimary
                                  : context.palette.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ),
                ),
              if (widget.onOpenInsights != null)
                TextButton.icon(
                  onPressed: widget.onOpenInsights,
                  icon: const Icon(Icons.insights_outlined, size: 16),
                  label: const Text('查看会话去向'),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (diags.isEmpty)
            Text('当前方案没有策略。', style: AppText.of(context).bodySmall())
          else if (shown.isEmpty)
            Text('该筛选下没有策略。', style: AppText.of(context).bodySmall())
          else
            for (int i = 0; i < shown.length; i++) ...<Widget>[
              InkWell(
                key: ValueKey<String>('diag-${shown[i].policy.id}'),
                onTap: () => _editPolicy(shown[i].policy),
                borderRadius: BorderRadius.circular(AppRadius.md),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s7),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                                vertical: AppSpacing.xxs),
                            decoration: BoxDecoration(
                              color: chipOf(shown[i].kind)
                                  .$2
                                  .withValues(alpha: 0.14),
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(
                              chipOf(shown[i].kind).$1,
                              style: AppText.of(context).caption().copyWith(
                                    color: chipOf(shown[i].kind).$2,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              shown[i].policy.name,
                              style: AppText.of(context)
                                  .body(context.palette.textPrimary)
                                  .copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Flexible(
                            child: Text(
                              shown[i].hasHits
                                  ? '${shown[i].connections} 连接 · ↓${formatBytes(shown[i].downlinkBytes)} ↑${formatBytes(shown[i].uplinkBytes)}'
                                  : '—',
                              textAlign: TextAlign.right,
                              style: AppText.of(context).mono(size: 12),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        '${shown[i].policy.flowClass.name} → ${targetOf(shown[i].policy)}'
                        '${shown[i].outboundLabel.isEmpty ? '' : ' · 出口 ${shown[i].outboundLabel}'}',
                        style: AppText.of(context).caption(),
                      ),
                      Text(
                        shown[i].reason,
                        style: AppText.of(context).bodySmall(),
                      ),
                      if (shown[i].kind == PolicyDiagnosisKind.disabled ||
                          shown[i].kind == PolicyDiagnosisKind.logHitsOff ||
                          shown[i].kind == PolicyDiagnosisKind.zero ||
                          shown[i].kind == PolicyDiagnosisKind.sharedZero ||
                          shown[i].kind ==
                              PolicyDiagnosisKind.rulesetUnavailable ||
                          shown[i].kind == PolicyDiagnosisKind.unverifiable)
                        Wrap(
                          spacing: AppSpacing.xs,
                          children: <Widget>[
                            if (shown[i].kind == PolicyDiagnosisKind.disabled)
                              TextButton(
                                onPressed: () => _diagFixPolicy(shown[i].policy,
                                    enabled: true),
                                child: const Text('启用这条策略'),
                              ),
                            if (shown[i].kind ==
                                PolicyDiagnosisKind.rulesetUnavailable)
                              TextButton(
                                onPressed: () async {
                                  final String message =
                                      await _engine.updateRuleSets();
                                  if (mounted) {
                                    showSkySnackBar(context, message);
                                  }
                                },
                                child: const Text('更新规则集补齐'),
                              ),
                            if (shown[i].kind == PolicyDiagnosisKind.logHitsOff)
                              TextButton(
                                onPressed: () => _diagFixPolicy(shown[i].policy,
                                    logHits: true),
                                child: const Text('开启记录命中'),
                              ),
                            TextButton(
                              onPressed:
                                  widget.onOpenTrace ?? () => _goTo('链路追踪'),
                              child: const Text('去链路追踪验证'),
                            ),
                            TextButton(
                              onPressed: () => _editPolicy(shown[i].policy),
                              child: const Text('编辑策略'),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
              if (i != shown.length - 1)
                Divider(height: 1, color: context.palette.border),
            ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Match simulator: secondary diagnostic at the bottom of the
  // overview and its own sub-page. Type a domain, see the hit
  // chain and why.
  // ------------------------------------------------------------------
  void _toggleSimCondition(String key, bool enabled) {
    setState(() {
      if (enabled) {
        _simEnabledConditions.add(key);
      } else {
        _simEnabledConditions.remove(key);
      }
    });
    _engine.setTraceConditionEnabled(key, enabled);
  }

  /// One checkable trace condition: checkbox + label + explicit
  /// 参与测试 / 不参与 status + honesty note (real request vs
  /// rule judging), field below dimmed when excluded but still
  /// editable so the value is ready when re-checked.
  Widget _simConditionSection({
    required String keyName,
    required String label,
    required String note,
    required Widget child,
  }) {
    final bool enabled = _simEnabledConditions.contains(keyName);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Checkbox(
                key: ValueKey<String>('trace-check-$keyName'),
                value: enabled,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onChanged: (bool? v) =>
                    _toggleSimCondition(keyName, v ?? false),
              ),
              Expanded(
                child: Text(
                  label,
                  style: AppText.of(context).body(
                    context.palette.textPrimary,
                  ),
                ),
              ),
              Text(
                enabled
                    ? context.pick('参与测试', 'Included')
                    : context.pick('不参与', 'Excluded'),
                style: AppText.of(context).caption().copyWith(
                      color: enabled
                          ? context.palette.primarySolid
                          : context.palette.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          ),
          Opacity(opacity: enabled ? 1 : 0.55, child: child),
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(note, style: AppText.of(context).caption()),
          ),
        ],
      ),
    );
  }

  /// Fill the trace app field from a history chip: same effect
  /// as picking the app (package set, 应用 condition checked),
  /// minus the icon — history persists name + package only, and
  /// re-opening the picker highlights the real installed app.
  void _fillTraceAppFromHistory(TraceAppHistoryEntry entry) {
    setState(() {
      _simApp = InstalledApp(
        name: entry.name,
        packageName: entry.packageName,
        isSystem: false,
      );
      _simPackageController.text = entry.packageName;
      _simEnabledConditions.add('app');
    });
    _engine.setTraceConditionEnabled('app', true);
  }

  /// 最近测过的应用 history chips under the app picker: tap fills
  /// the app in, × deletes that single entry (persisted via the
  /// engine; deleting the currently filled app's chip keeps the
  /// current selection, it only forgets the history).
  Widget _traceAppHistoryChips() {
    final List<TraceAppHistoryEntry> history = _engine.traceAppHistory;
    if (history.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick('最近测过（点按填入，× 删除单条）',
                'Recently tested (tap to fill, × deletes one)'),
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              for (final TraceAppHistoryEntry entry in history)
                _traceAppHistoryChip(entry),
            ],
          ),
        ],
      ),
    );
  }

  Widget _traceAppHistoryChip(TraceAppHistoryEntry entry) {
    final bool selected = _simApp?.packageName == entry.packageName;
    final Color fg =
        selected ? AppColors.accentViolet : context.palette.textPrimary;
    return Tooltip(
      message: entry.packageName,
      child: Material(
        color: selected
            ? AppColors.accentViolet.withValues(alpha: 0.12)
            : context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          key: ValueKey<String>('trace-app-history-${entry.packageName}'),
          onTap: () => _fillTraceAppFromHistory(entry),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, maxWidth: 300),
            padding: const EdgeInsets.only(left: AppSpacing.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(
                color: selected
                    ? AppColors.accentViolet.withValues(alpha: 0.55)
                    : context.palette.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  selected ? Icons.check_circle : Icons.history,
                  size: 15,
                  color: selected
                      ? AppColors.accentViolet
                      : context.palette.textMuted,
                ),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    entry.name,
                    style: AppText.of(context).bodySmall(fg).copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                        ),
                  ),
                ),
                IconButton(
                  key: ValueKey<String>(
                      'trace-app-history-delete-${entry.packageName}'),
                  tooltip: context.pick('删除这条应用历史：${entry.name}',
                      'Delete history entry: ${entry.name}'),
                  constraints:
                      const BoxConstraints(minWidth: 44, minHeight: 44),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    Icons.close,
                    size: 16,
                    color: context.palette.textMuted,
                  ),
                  onPressed: () => setState(
                    () => _engine.removeTraceAppHistory(entry.packageName),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _simulatorCard({bool showHeader = true}) {
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (showHeader) ...<Widget>[
            _cardHeader(
              '链路追踪',
              trailing: Text(
                '按实际编译规则判定',
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.s18),
          ],
          _simLookupPurpose(),
          Text(
            context.pick(
              '勾选才参与测试；未勾选保留填写值，但不参与判定。',
              'Only checked conditions take part; unchecked values are kept but excluded.',
            ),
            style: AppText.of(context).bodySmall(
              context.palette.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _simConditionSection(
            keyName: 'domain',
            label: context.pick('域名或 IP', 'Domain or IP'),
            note: context.pick(
              '真实请求 + 规则判定：DNS 解析和出口握手真实发出，分流按真实编译规则判定。',
              'Real request + rule judging: DNS and the exit handshake are real; routing is judged by the compiled rules.',
            ),
            child: ProbeDomainField(
              controller: _simController,
              hintText: '域名或 IP',
              style: AppText.of(context).body(),
              keyboardType: TextInputType.multiline,
              maxLines: 4,
              customs: widget.controller == null
                  ? _engine.customProbeDomains
                  : mergedCustomProbeDomains(
                      customProbeDomains: _engine.customProbeDomains,
                      customUnlockTargets:
                          widget.controller!.settings.customUnlockTargets,
                    ),
              history: _engine.simHistory,
              onClearHistory: () => setState(_engine.clearSimHistory),
              onPick: (String domain) {
                _toggleSimCondition('domain', true);
                _runSimulation();
              },
              onAddCustom: (String domain) => setState(() {
                _engine.addCustomProbeDomain(domain);
                // 原工具页追踪存候选会同步解锁列表占位
                // （默认未开启）；合并后保留此行为。
                widget.controller?.updateSettings((settings) {
                  final bool represented = siteEntryForDomain(domain) != null ||
                      settings.customUnlockTargets.any(
                        (CustomUnlockTarget t) =>
                            customTargetDomain(t) == domain,
                      );
                  if (!represented) {
                    settings.customUnlockTargets.add(CustomUnlockTarget(
                      name: domain,
                      url: 'https://$domain',
                      enabled: false,
                    ));
                  }
                });
              }),
              onDeleteCustom: (String domain) => setState(() {
                _engine.removeCustomProbeDomain(domain);
                widget.controller?.updateSettings((settings) {
                  settings.customUnlockTargets.removeWhere(
                    (CustomUnlockTarget t) => customTargetDomain(t) == domain,
                  );
                });
              }),
            ),
          ),
          _simConditionSection(
            keyName: 'app',
            label: context.pick('应用', 'App'),
            note: context.pick(
              '规则判定：包名参与分流判定，无法伪造该应用的真实流量。',
              'Rule judging only: the package name takes part in routing judgement and cannot fake that app\'s traffic.',
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppPackagePickerField(
                  selected: _simApp,
                  onChanged: (InstalledApp? app) => setState(() {
                    _simApp = app;
                    _simPackageController.text = app?.packageName ?? '';
                    if (app != null) {
                      _simEnabledConditions.add('app');
                      _engine.setTraceConditionEnabled('app', true);
                    }
                  }),
                ),
                _traceAppHistoryChips(),
              ],
            ),
          ),
          InkWell(
            onTap: () =>
                setState(() => _simAdvancedExpanded = !_simAdvancedExpanded),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      _simAdvancedExpanded
                          ? context.pick('收起高级条件', 'Hide advanced conditions')
                          : context.pick(
                              '高级条件（端口、网络、嗅探协议 · 已勾选 ${_simEnabledConditions.intersection(const <String>{
                                    'port',
                                    'network',
                                    'protocol'
                                  }).length} 项）',
                              'Advanced conditions (port, network, protocol · ${_simEnabledConditions.intersection(const <String>{
                                    'port',
                                    'network',
                                    'protocol'
                                  }).length} checked)',
                            ),
                      style: TextStyle(
                        color: context.palette.primarySolid,
                        fontSize: AppType.bodyCompact,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(
                    _simAdvancedExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 17,
                    color: context.palette.primarySolid,
                  ),
                ],
              ),
            ),
          ),
          if (_simAdvancedExpanded)
            ConditionRowsEditor(
              rows: _simAdvancedRows,
              // Only conditions a phone connection really
              // carries: port / tcp-udp / sniffed protocol.
              allowedTypes: const <String>{
                'port',
                'network',
                'protocol',
              },
              enabledTypes: _simEnabledConditions,
              onToggleType: _toggleSimCondition,
              typeNotes: <String, String>{
                'port': context.pick(
                  '真实请求 + 规则判定：端口决定真实握手的目标端口，也参与分流判定。域名里写的端口同样受此勾选控制。',
                  'Real request + rule judging: the port sets the real handshake target port and takes part in routing judgement. A port written in the domain follows this checkbox too.',
                ),
                'network': context.pick(
                  '真实请求 + 规则判定：填 udp 时不做 TCP 握手（明说无握手），网络类型参与分流判定。',
                  'Real request + rule judging: with udp there is no TCP handshake (stated as such); the network type takes part in routing judgement.',
                ),
                'protocol': context.pick(
                  '规则判定：嗅探协议按你输入的值判定，无法真实伪造内核嗅探结果，所以默认不勾。',
                  'Rule judging only: the sniffed protocol is judged from your input; a real kernel sniff result cannot be faked, so it is unchecked by default.',
                ),
              },
              addLabel: context.pick('添加高级条件', 'Add advanced condition'),
              onChanged: () => setState(() {}),
            ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            width: double.infinity,
            child: _blackButton(_simRunning ? '判定中…' : '测试', _runSimulation),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.pick(
              '判定路径按当前真实编译规则判定，DNS 解析与出口握手是真实发出的请求，两者对照显示。包名只参与规则判定，无法伪造该应用的真实流量。',
              'The judged path uses the actual compiled rules; DNS and the exit handshake are real requests shown side by side. A package name only takes part in rule judging and cannot fake that app\'s traffic.',
            ),
            style: AppText.of(context).caption(),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (_simError != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _simError!,
              style: AppText.of(context).bodySmall(context.palette.danger),
            ),
          ],
          if (_simResults.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            if (_simRunSummary != null) ...<Widget>[
              Text(
                context.pick(_simRunSummary!.$1, _simRunSummary!.$2),
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            if (_simResults.length > 1) ...<Widget>[
              Text(
                '批量结果 ${_simResults.length} 个：'
                '确定 ${_simResults.where((SimOutcome r) => r.certain).length} · '
                '候选 ${_simResults.where((SimOutcome r) => !r.certain).length}',
                style: AppText.of(context).bodySmall(),
              ),
              const SizedBox(height: AppSpacing.xs),
              for (int i = 0; i < _simResults.length; i++)
                InkWell(
                  onTap: () {
                    setState(() => _simSelected = i);
                    _loadSimLookup(_simResults[i]);
                    _loadSimProbe(_simResults[i]);
                  },
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.centerLeft,
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          i == _simSelected
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 16,
                          color: context.palette.primarySolid,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '${_simResults[i].input.targetLabel} → '
                            '${_outboundLabel(_simResults[i].outboundTag)}'
                            '${_simResults[i].certain ? '' : '（候选）'}',
                            style: AppText.of(context)
                                .bodySmall(context.palette.textPrimary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
            ],
            _simResultView(
                _simResults[_simSelected.clamp(0, _simResults.length - 1)]),
          ],
        ],
      ),
    );
  }

  Widget _blackButton(String label, VoidCallback onPressed) {
    return Material(
      color: context.palette.capsuleSelected,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg, vertical: AppSpacing.s14),
          child: Text(
            context.tr(label),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.palette.capsuleSelectedText,
              fontSize: AppType.title,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _primaryButton(String label, VoidCallback onPressed) {
    return Material(
      color: AppColors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.button),
      child: Ink(
        decoration: BoxDecoration(
          gradient: context.palette.primaryGradient,
          borderRadius: BorderRadius.circular(AppRadius.button),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppRadius.button),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg, vertical: AppSpacing.s11),
            child: Text(
              context.tr(label),
              style: TextStyle(
                color: context.palette.onPrimary,
                fontSize: AppType.bodyRelaxed,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Human label for a compiled outbound tag: pool/node names
  /// where the tag maps back, kernel-selected node when reported.
  String _outboundLabel(String tag) {
    if (tag == 'direct') return '本地直连（direct）';
    if (tag == 'reject') return '拦截（reject）';
    if (tag == 'hijack-dns') return 'DNS 劫持（hijack-dns）';
    final tags = compileTags(_profile, _engine.nodes);
    for (final ExitPool pool in _profile.pools) {
      if (tags.poolTags[pool.id] == tag) {
        final String? selectedId = _engine.kernelSelectedNodeId(pool);
        if (selectedId != null) {
          for (final ProxyNode node in _engine.nodes) {
            if (node.id == selectedId) {
              return '${pool.name} · 当前 ${node.name}';
            }
          }
        }
        return '${pool.name}（$tag）';
      }
    }
    final String? nodeId = tags.tagToNodeId[tag];
    if (nodeId != null) {
      for (final ProxyNode node in _engine.nodes) {
        if (node.id == nodeId) return node.name;
      }
    }
    return tag;
  }

  Widget _simResultView(SimOutcome result) {
    final SimRuleStep? hit = result.hit;
    final String headline = hit == null
        ? '落到兜底 route.final → ${_outboundLabel(result.finalOutbound)}'
        : '命中规则 #${hit.index} → ${_outboundLabel(result.outboundTag)}';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg, AppSpacing.s14, AppSpacing.lg, AppSpacing.s14),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              // Info pills, not TagChip: target / package /
              // DNS answers are values the user reads back;
              // they wrap in full instead of ellipsizing at
              // TagChip's 200px single-line cap.
              _infoPill(result.input.targetLabel, mono: true),
              if (result.input.port != null)
                _infoPill('端口 ${result.input.port}'),
              if (result.input.packageName != null)
                _infoPill(result.input.packageName!, mono: true),
              if (result.input.resolvedIps.isNotEmpty)
                _infoPill(
                  'DNS → ${result.input.resolvedIps.join('、')}'
                  '${result.input.dnsMs != null ? ' · ${result.input.dnsMs}ms' : ''}',
                  mono: true,
                ),
              _arrow(),
              TagChip(
                label: result.certain ? '确定' : '候选（有无法判定项）',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            headline,
            style: AppText.of(context).body(context.palette.textPrimary),
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final String line in result.explain(labelOf: _outboundLabel))
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Text(line, style: AppText.of(context).bodySmall()),
            ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick('判定路径与真实请求对照', 'Judged path vs real request'),
            style: AppText.of(context).body(context.palette.textPrimary),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(
              '判定出口：${_outboundLabel(result.outboundTag)}',
              'Judged exit: ${_outboundLabel(result.outboundTag)}',
            ),
            style: AppText.of(context).bodySmall(),
          ),
          Text(
            result.input.domain == null
                ? context.pick('真实 DNS：输入为 IP，无需解析',
                    'Real DNS: IP input, no resolution needed')
                : result.input.resolvedIps.isNotEmpty
                    ? context.pick(
                        '真实 DNS：${result.input.domain} → '
                            '${result.input.resolvedIps.take(3).join('、')}'
                            '${result.input.dnsMs != null ? ' · ${result.input.dnsMs} ms' : ''}',
                        'Real DNS: ${result.input.domain} → '
                            '${result.input.resolvedIps.take(3).join(', ')}'
                            '${result.input.dnsMs != null ? ' · ${result.input.dnsMs} ms' : ''}',
                      )
                    : context.pick(
                        '真实 DNS：解析失败${result.input.dnsError == null ? '' : '（${result.input.dnsError}）'}',
                        'Real DNS: resolution failed'
                            '${result.input.dnsError == null ? '' : ' (${result.input.dnsError})'}',
                      ),
            style: AppText.of(context).bodySmall(),
          ),
          Text(
            _simProbeTarget != result.input.targetLabel || _simProbeRunning
                ? context.pick('真实握手：正在直连判定出口测建连…',
                    'Real handshake: connecting to the judged exit…')
                : context.pick(
                    '真实握手：${_simProbeLine?.$1 ?? '未测'}',
                    'Real handshake: ${_simProbeLine?.$2 ?? 'not measured'}',
                  ),
            style: AppText.of(context).bodySmall(),
          ),
          Text(
            context.pick(
              '握手是直连判定出口地址的 TCP 建连耗时，不代表经代理延迟；选了应用时包名只参与规则判定，无法伪造该应用的真实流量。',
              'The handshake is a direct TCP connect to the judged exit, not proxied latency. A chosen app\'s package name only takes part in rule judging.',
            ),
            style: AppText.of(context).caption(),
          ),
          for (final DisabledPolicyShadow shadow
              in result.disabledShadows) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.pick(
                '停用策略「${shadow.policyName}」本可命中，但已停用不生效。',
                'Disabled policy "${shadow.policyName}" would have '
                    'matched, but it is off and has no effect.',
              ),
              style: AppText.of(context).bodySmall(context.palette.danger),
            ),
            InkWell(
              onTap: () {
                final bool moved =
                    _engine.setPolicyEnabled(shadow.policyId, true);
                showSkySnackBar(
                  context,
                  moved
                      ? context.pick(
                          '已启用「${shadow.policyName}」，并移到宽分类前面，重新测试看结果',
                          'Enabled "${shadow.policyName}" and moved it '
                              'ahead of broad rules; test again',
                        )
                      : context.pick(
                          '已启用「${shadow.policyName}」，重新测试看结果',
                          'Enabled "${shadow.policyName}"; test again',
                        ),
                );
              },
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.centerLeft,
                child: Text(
                  context.pick('启用这条策略', 'Enable this policy'),
                  style: TextStyle(
                    color: context.palette.primarySolid,
                    fontSize: AppType.bodyCompact,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          if (!result.certain) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '更靠前的规则 #${result.unknownBefore.map((SimRuleStep s) => s.index).join('、#')} '
              '本地无法判定，可能先命中；补齐输入或更新规则集缓存后可确定。',
              style: AppText.of(context).bodySmall(context.palette.danger),
            ),
          ],
          if (result.binaryRulesets.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '无法解析的规则集：${result.binaryRulesets.join('、')}'
              '（二进制 .srs 或未缓存）。去规则集页更新为源码格式缓存后，'
              '这里就能逐条判定。',
              style: AppText.of(context).bodySmall(),
            ),
            const SizedBox(height: AppSpacing.s6),
            InkWell(
              onTap: () => _goTo('规则集'),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.centerLeft,
                child: Text(
                  '去规则集更新 / 转换',
                  style: TextStyle(
                    color: context.palette.primarySolid,
                    fontSize: AppType.bodyCompact,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          _rulesetLookupView(result),
          const SizedBox(height: AppSpacing.sm),
          InkWell(
            onTap: () => setState(() => _simWhy = !_simWhy),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text('逐条判定（编译规则原文）',
                      style: TextStyle(
                        color: context.palette.primarySolid,
                        fontSize: AppType.bodyCompact,
                        fontWeight: FontWeight.w600,
                      )),
                  Icon(
                    _simWhy
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 17,
                    color: context.palette.primarySolid,
                  ),
                ],
              ),
            ),
          ),
          if (_simWhy) ...<Widget>[
            const SizedBox(height: AppSpacing.s6),
            for (final SimRuleStep step in result.steps) ...<Widget>[
              Text(
                '#${step.index} ${switch (step.verdict) {
                  RulesetVerdict.hit => '命中',
                  RulesetVerdict.miss => '未命中',
                  RulesetVerdict.unknown => '无法判定',
                }}'
                '${step.detail.isEmpty ? '' : ' · ${step.detail}'}',
                style: AppText.of(context).bodySmall(
                  step.verdict == RulesetVerdict.hit
                      ? context.palette.textPrimary
                      : context.palette.textSecondary,
                ),
              ),
              SelectableText(
                step.ruleJson,
                style: AppText.of(context).mono(size: 11),
              ),
              const SizedBox(height: AppSpacing.s6),
            ],
            Text(
              '按连接时实际编译的 route.rules 自上而下判定，与内核日志的 '
              'match 顺序一致；嗅探/DNS 劫持等非终局动作会继续往下判。'
              '域名输入判不了 IP 段、裸 IP 判不了域名条件时明确标无法判定，'
              '不给假结论。',
              style: AppText.of(context).caption(),
            ),
          ],
        ],
      ),
    );
  }

  /// 规则集速查用途说明：常驻一行摘要 + 可展开三点（干什么 /
  /// 什么时候用 / 结果怎么看），首次进入直接看到，怕忘记不用猜。
  Widget _simLookupPurpose() {
    final String summary = context.pick(
      '规则集速查：看这个域名或 IP 属于哪些规则集，纯本地判定，不联网、不下载。',
      'Rule-set lookup: see which rule sets this domain or IP '
          'belongs to. Local only, no network, no downloads.',
    );
    final List<(String, String)> points = <(String, String)>[
      (
        context.pick('① 这是干什么的', '1. What it does'),
        context.pick(
          '测试后在结果里列出命中的规则集清单：已启用且命中、未启用但归属命中、判不了、未命中，分开显示。',
          'After a test, the result lists the rule sets it hits, '
              'split into enabled hits, disabled-but-matching, '
              'undecidable, and misses.',
        ),
      ),
      (
        context.pick('② 什么时候用它', '2. When to use it'),
        context.pick(
          '想不通为什么被广告规则拦了、为什么走了直连、或者某个站为什么没按预期分流时，拿域名来查一遍。',
          'When you cannot tell why something was blocked as ads, '
              'went direct, or did not route as expected.',
        ),
      ),
      (
        context.pick('③ 结果怎么看', '3. How to read results'),
        context.pick(
          '先看「已启用且命中」，那是真正在生效的；「未启用但归属命中」只是说明它属于这个集，当前不生效，开了才会管。'
              '「判不了」多半是规则集还没下载缓存，或域名还没解析出 IP，去规则集页更新后重测。',
          'Enabled hits are what actually takes effect. '
              'Disabled-but-matching only shows belonging; it does '
              'nothing until enabled. Undecidable usually means the '
              'set is not cached yet or the domain has no resolved IP.',
        ),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(summary, style: AppText.of(context).bodySmall()),
        InkWell(
          onTap: () => setState(
              () => _simLookupPurposeExpanded = !_simLookupPurposeExpanded),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: Text(
                    _simLookupPurposeExpanded
                        ? context.pick('收起说明', 'Hide explanation')
                        : context.pick(
                            '什么时候用、结果怎么看', 'When to use it, how to read it'),
                    style: TextStyle(
                      color: context.palette.primarySolid,
                      fontSize: AppType.bodyCompact,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  _simLookupPurposeExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 17,
                  color: context.palette.primarySolid,
                ),
              ],
            ),
          ),
        ),
        if (_simLookupPurposeExpanded)
          for (final (String title, String body) in points)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Text(
                '$title：$body',
                style: AppText.of(context).bodySmall(),
              ),
            ),
      ],
    );
  }

  Future<void> _loadSimLookup(SimOutcome outcome) async {
    final int generation = ++_simLookupGeneration;
    if (outcome.input.domain == null && outcome.input.ip == null) {
      // App-only test has no target for rule-set lookup.
      setState(() {
        _simLookupRunning = false;
        _simLookup = null;
        _simLookupTarget = null;
      });
      return;
    }
    final String target = outcome.input.targetLabel;
    setState(() {
      _simLookupRunning = true;
      _simLookupTarget = target;
      _simLookup = null;
      _simLookupShowUnknown = false;
      _simLookupShowMiss = false;
    });
    try {
      final RulesetLookupResult lookup =
          await lookupRulesetsForInput(_profile, outcome.input);
      if (!mounted || generation != _simLookupGeneration) return;
      setState(() {
        _simLookup = lookup;
        _simLookupRunning = false;
      });
    } catch (_) {
      if (!mounted || generation != _simLookupGeneration) return;
      setState(() {
        _simLookup = const RulesetLookupResult(<RulesetLookupEntry>[]);
        _simLookupRunning = false;
        _simProbeTarget = null;
        _simProbeRunning = false;
        _simProbeLine = null;
      });
    }
  }

  Widget _rulesetLookupView(SimOutcome result) {
    final RulesetLookupResult? lookup =
        _simLookupTarget == result.input.targetLabel ? _simLookup : null;
    final List<Widget> children = <Widget>[
      Text(
        context.pick('规则集速查（命中的规则集清单）', 'Rule-set lookup'),
        style: AppText.of(context).body(context.palette.textPrimary),
      ),
      const SizedBox(height: AppSpacing.xs),
    ];
    if (lookup == null) {
      children.add(Text(
        _simLookupRunning
            ? context.pick('正在本地判定规则集…', 'Checking rule sets locally…')
            : context.pick('规则集判定未完成，重新测试可重试。',
                'Rule-set check did not finish; run the test again.'),
        style: AppText.of(context).bodySmall(),
      ));
      return Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: children);
    }
    if (lookup.entries.isEmpty) {
      children.add(Text(
        context.pick('当前方案没有规则集。', 'No rule sets in this profile.'),
        style: AppText.of(context).bodySmall(),
      ));
      return Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: children);
    }
    children.add(Text(
      context.pick(
        '已启用且命中 ${lookup.countOf(RulesetLookupCategory.enabledHit)} · '
            '未启用但归属命中 ${lookup.countOf(RulesetLookupCategory.disabledHit)} · '
            '判不了 ${lookup.countOf(RulesetLookupCategory.unknown)} · '
            '未命中 ${lookup.countOf(RulesetLookupCategory.miss)}',
        'Enabled hits ${lookup.countOf(RulesetLookupCategory.enabledHit)} · '
            'disabled matches ${lookup.countOf(RulesetLookupCategory.disabledHit)} · '
            'undecidable ${lookup.countOf(RulesetLookupCategory.unknown)} · '
            'misses ${lookup.countOf(RulesetLookupCategory.miss)}',
      ),
      style: AppText.of(context).bodySmall(),
    ));

    void addCategory(
      RulesetLookupCategory category,
      String title, {
      bool collapsible = false,
      bool expanded = true,
      VoidCallback? onToggle,
    }) {
      final List<RulesetLookupEntry> entries = lookup.ofCategory(category);
      if (entries.isEmpty) return;
      children.add(const SizedBox(height: AppSpacing.sm));
      if (collapsible) {
        children.add(InkWell(
          onTap: onToggle,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: Text(
                    '$title（${entries.length}）',
                    style: TextStyle(
                      color: context.palette.primarySolid,
                      fontSize: AppType.bodyCompact,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 17,
                  color: context.palette.primarySolid,
                ),
              ],
            ),
          ),
        ));
        if (!expanded) return;
      } else {
        children.add(Text(
          '$title（${entries.length}）',
          style: AppText.of(context).bodySmall(context.palette.textPrimary),
        ));
        children.add(const SizedBox(height: AppSpacing.xs));
      }
      for (final RulesetLookupEntry entry in entries) {
        children.add(_rulesetLookupRow(entry));
      }
    }

    addCategory(
      RulesetLookupCategory.enabledHit,
      context.pick('已启用且命中（正在生效）', 'Enabled and matching (in effect)'),
    );
    addCategory(
      RulesetLookupCategory.disabledHit,
      context.pick('未启用但归属命中（当前不生效）', 'Disabled but matching (not in effect)'),
    );
    addCategory(
      RulesetLookupCategory.unknown,
      context.pick('判不了（缓存缺失或条件不足）', 'Undecidable (no cache or missing input)'),
      collapsible: true,
      expanded: _simLookupShowUnknown,
      onToggle: () =>
          setState(() => _simLookupShowUnknown = !_simLookupShowUnknown),
    );
    addCategory(
      RulesetLookupCategory.miss,
      context.pick('未命中', 'Misses'),
      collapsible: true,
      expanded: _simLookupShowMiss,
      onToggle: () => setState(() => _simLookupShowMiss = !_simLookupShowMiss),
    );
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }

  Widget _rulesetLookupRow(RulesetLookupEntry entry) {
    final String refs = entry.references.isEmpty
        ? context.pick('无策略引用', 'No policy references it')
        : entry.references
            .map((RulesetLookupReference r) => context.pick(
                  '策略「${r.policyName}」${r.policyEnabled ? '' : '（策略已停用）'}'
                      '· 分类「${r.className}」· ${r.actionLabel}',
                  'Policy "${r.policyName}"${r.policyEnabled ? '' : ' (disabled)'}'
                      ' · class "${r.className}" · ${r.actionLabel}',
                ))
            .join(context.pick('；', '; '));
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                entry.displayName,
                style: AppText.of(context).bodySmall(
                  context.palette.textPrimary,
                ),
              ),
              TagChip(
                label: entry.ref.enabled
                    ? context.pick('已启用', 'Enabled')
                    : context.pick('未启用', 'Disabled'),
              ),
            ],
          ),
          Text(
            context.pick(
              'tag ${entry.ref.tag} · 来源 ${entry.sourceLabel}',
              'tag ${entry.ref.tag} · source ${entry.sourceLabel}',
            ),
            style: AppText.of(context).caption(),
          ),
          if (entry.detail.isNotEmpty)
            Text(entry.detail, style: AppText.of(context).bodySmall()),
          Text(refs, style: AppText.of(context).caption()),
          if (entry.category == RulesetLookupCategory.disabledHit)
            Text(
              context.pick(
                '这个集没启用，所以这条归属现在不生效；启用后才会参与分流。',
                'This set is disabled, so the match has no effect '
                    'until it is enabled.',
              ),
              style: AppText.of(context).bodySmall(context.palette.danger),
            ),
        ],
      ),
    );
  }

  /// 真实请求对照：直连判定出口地址测 TCP 建连（原链路追踪
  /// 的出口握手）。判定出口解析与原追踪同一口径：策略克隆组
  /// 先认策略、手动指定节点优先、无上报选择时成员只作样本并
  /// 明说。结果中英文双存，渲染时按语言取。
  Future<void> _loadSimProbe(SimOutcome outcome) async {
    final int generation = ++_simProbeGeneration;
    setState(() {
      _simProbeRunning = true;
      _simProbeTarget = outcome.input.targetLabel;
      _simProbeLine = null;
    });
    (String, String) line;
    try {
      final String tag = outcome.outboundTag;
      if (outcome.input.network == 'udp') {
        line = (
          '网络类型为 UDP，无 TCP 握手可测；本次只有规则判定',
          'Network is UDP, so there is no TCP handshake to probe; rule judging only'
        );
      } else if (tag == 'reject') {
        line = ('判定为拦截，无出口可握手', 'Judged as blocked; no exit to probe');
      } else if (tag == 'hijack-dns') {
        line = ('DNS 劫持由内核接管，无出口握手', 'DNS hijack is handled by the kernel');
      } else if (tag == 'direct') {
        final String? ip = outcome.input.effectiveIps.firstOrNull;
        if (ip == null) {
          line = ('直连但无解析地址，未测握手', 'Direct, but no resolved address to probe');
        } else {
          final int port = outcome.input.port ?? 443;
          final HandshakeResult hs = await tcpHandshakeTimed(ip, port,
              timeout: const Duration(seconds: 4));
          line = hs.ok
              ? (
                  '直连目标 $ip:$port 建连 ${hs.ms} ms${outcome.input.port == null ? '（端口未勾选，握手用默认 443）' : ''}',
                  'Direct connect to $ip:$port in ${hs.ms} ms${outcome.input.port == null ? ' (port unchecked; handshake used default 443)' : ''}'
                )
              : (
                  '直连目标 $ip:$port 握手失败（${hs.error ?? '未知'}）',
                  'Direct connect to $ip:$port failed (${hs.error ?? 'unknown'})'
                );
        }
      } else {
        final tags = compileTags(_profile, _engine.nodes);
        ExitPool? pool;
        for (final ExitPool p in _profile.pools) {
          if (tags.poolTags[p.id] == tag) pool = p;
        }
        FlowPolicy? policy;
        String strip(String t) => t.replaceFirst(RegExp(r' #\d+$'), '');
        for (final FlowPolicy p in _profile.policies) {
          if (!p.enabled) continue;
          final String label = policyOutboundTagLabel(_profile, p);
          if (label.isNotEmpty && strip(tag) == strip(label)) {
            policy = p;
            break;
          }
        }
        pool ??=
            policy?.poolId == null ? null : _profile.poolById(policy!.poolId);
        if (policy == null && pool != null) {
          for (final FlowPolicy p in _profile.policies) {
            if (p.enabled && p.poolId == pool.id) {
              policy = p;
              break;
            }
          }
        }
        ProxyNode? node;
        String howZh = '';
        String howEn = '';
        if (pool != null) {
          final List<ProxyNode> members = _engine.poolMembers(pool);
          ProxyNode? byId(String? id) {
            if (id == null) return null;
            for (final ProxyNode n in members) {
              if (n.id == id) return n;
            }
            return null;
          }

          final bool policyManual = policy?.hasDirectPin ?? false;
          final String? kernelId = _engine.kernelSelectedNodeId(pool);
          node = policyManual
              ? byId(policy!.selectedNodeId)
              : byId(kernelId) ?? byId(pool.selectedNodeId);
          if (node != null) {
            howZh = policyManual
                ? '策略手动指定'
                : kernelId != null
                    ? '池内选中（内核上报）'
                    : '手动指定';
            howEn = policyManual
                ? 'manually pinned by policy'
                : kernelId != null
                    ? 'selected in pool (kernel-reported)'
                    : 'manually pinned';
          } else if (members.isNotEmpty) {
            node = members.first;
            howZh = _engine.connected ? '成员样本，非内核已选出口' : '未连接，成员样本';
            howEn = _engine.connected
                ? 'member sample, not the kernel-chosen exit'
                : 'not connected; member sample';
          }
        } else {
          final String? nodeId = tags.tagToNodeId[tag];
          if (nodeId != null) {
            for (final ProxyNode n in _engine.nodes) {
              if (n.id == nodeId) node = n;
            }
            howZh = '策略直达节点';
            howEn = 'direct node from policy';
          }
        }
        if (node == null) {
          line = ('判定出口无可用成员，未测握手', 'Judged exit has no member to probe');
        } else if (!isTcpProbeable(node.protocol)) {
          line = (
            '${node.name}（$howZh）为 UDP 类协议，无 TCP 握手',
            '${node.name} ($howEn) is UDP-based; no TCP handshake'
          );
        } else {
          final HandshakeResult hs = await tcpHandshakeTimed(
              node.server, node.port,
              timeout: const Duration(seconds: 4));
          line = hs.ok
              ? (
                  '${node.name}（$howZh）直连建连 ${hs.ms} ms',
                  '${node.name} ($howEn) direct connect ${hs.ms} ms'
                )
              : (
                  '${node.name}（$howZh）握手失败（${hs.error ?? '未知'}）',
                  '${node.name} ($howEn) handshake failed (${hs.error ?? 'unknown'})'
                );
        }
      }
    } catch (e) {
      line = ('握手实测失败：$e', 'Handshake probe failed: $e');
    }
    if (!mounted || generation != _simProbeGeneration) return;
    setState(() {
      _simProbeRunning = false;
      _simProbeLine = line;
    });
  }

  Future<void> _runSimulation() async {
    if (_simRunning) return;
    // Only checked conditions take part; unchecked values are
    // retained in the fields but excluded from judging and
    // from the real handshake target.
    bool on(String key) => _simEnabledConditions.contains(key);
    String? rowValue(String type) =>
        on(type) ? conditionRowValue(_simAdvancedRows, type) : null;
    int? rowPort(String type) {
      final int? v = int.tryParse(rowValue(type) ?? '');
      return (v != null && v >= 1 && v <= 65535) ? v : null;
    }

    final String pkg = on('app') ? _simPackageController.text.trim() : '';
    List<SimInput> inputs = on('domain')
        ? parseSimBatch(
            _simController.text,
            port: rowPort('port'),
            packageName: pkg.isEmpty ? null : pkg,
            network: rowValue('network')?.toLowerCase(),
            protocol: rowValue('protocol')?.toLowerCase(),
            useEmbeddedPort: on('port'),
          )
        : <SimInput>[];
    // No checked domain: judge by the checked app and/or
    // checked advanced conditions alone. Domain-dependent
    // rules ahead stay honestly unknown (candidate label).
    if (inputs.isEmpty &&
        (pkg.isNotEmpty ||
            rowPort('port') != null ||
            rowValue('network') != null ||
            rowValue('protocol') != null)) {
      inputs = <SimInput>[
        SimInput(
          packageName: pkg.isEmpty ? null : pkg,
          port: rowPort('port'),
          network: rowValue('network')?.toLowerCase(),
          protocol: rowValue('protocol')?.toLowerCase(),
        ),
      ];
    }
    // 本次参与 / 不参与 summary, shown above the result.
    final List<(String, String, bool, bool)> conditionStates =
        <(String, String, bool, bool)>[
      (
        '域名或 IP',
        'Domain/IP',
        on('domain'),
        _simController.text.trim().isNotEmpty
      ),
      ('应用', 'App', on('app'), _simPackageController.text.trim().isNotEmpty),
      (
        '端口',
        'Port',
        on('port'),
        conditionRowValue(_simAdvancedRows, 'port') != null
      ),
      (
        '网络类型',
        'Network',
        on('network'),
        conditionRowValue(_simAdvancedRows, 'network') != null
      ),
      (
        '嗅探协议',
        'Protocol',
        on('protocol'),
        conditionRowValue(_simAdvancedRows, 'protocol') != null
      ),
    ];
    String joinStates(bool zh, bool included) => conditionStates
        .where(((String, String, bool, bool) c) =>
            c.$4 && (included ? c.$3 : !c.$3))
        .map(((String, String, bool, bool) c) => zh ? c.$1 : c.$2)
        .join(zh ? '、' : ', ');
    final String includedZh = joinStates(true, true);
    final String excludedZh = joinStates(true, false);
    final String includedEn = joinStates(false, true);
    final String excludedEn = joinStates(false, false);
    _simRunSummary = (
      '本次参与：${includedZh.isEmpty ? '无' : includedZh}'
          '${excludedZh.isEmpty ? '' : '；不参与（未勾选）：$excludedZh'}',
      'Included: ${includedEn.isEmpty ? 'none' : includedEn}'
          '${excludedEn.isEmpty ? '' : '; excluded (unchecked): $excludedEn'}',
    );
    if (inputs.isEmpty) {
      _simLookupGeneration++;
      _simProbeGeneration++;
      setState(() {
        _simError = context.pick(
          '没有可测条件：请勾选域名或 IP 并填写，或勾选应用并选择应用；高级条件勾选并填写后也能单独测。',
          'Nothing to test: check and fill Domain/IP, or check App and choose an app; checked advanced conditions can also be tested alone.',
        );
        _simResults = const <SimOutcome>[];
        _simLookup = null;
        _simLookupTarget = null;
        _simLookupRunning = false;
        _simProbeTarget = null;
        _simProbeRunning = false;
        _simProbeLine = null;
      });
      return;
    }
    setState(() => _simRunning = true);
    try {
      // Real DNS first, then judge IP rules against the answers.
      final List<SimOutcome> outcomes = await simulateBatch(
        _engine.compiledConfigForSimulation(),
        _profile,
        inputs,
      );
      if (!mounted) return;
      if (on('domain')) {
        _engine.recordSimHistory(
            inputs.map((SimInput i) => i.targetLabel).toList());
      }
      // An app that actually took part in this run joins the
      // 最近测过 history chips (persisted, newest first).
      if (on('app') && pkg.isNotEmpty) {
        _engine.recordTraceAppHistory(
          name: _simApp?.packageName == pkg ? _simApp!.name : pkg,
          packageName: pkg,
        );
      }
      setState(() {
        _simRunning = false;
        _simError = null;
        _simResults = outcomes;
        _simSelected = 0;
      });
      if (outcomes.isNotEmpty) {
        _loadSimLookup(outcomes.first);
        _loadSimProbe(outcomes.first);
      }
    } catch (e) {
      if (!mounted) return;
      _simLookupGeneration++;
      _simProbeGeneration++;
      setState(() {
        _simRunning = false;
        _simError = '判定失败：$e';
        _simResults = const <SimOutcome>[];
        _simLookup = null;
        _simLookupTarget = null;
        _simLookupRunning = false;
        _simProbeTarget = null;
        _simProbeRunning = false;
        _simProbeLine = null;
      });
    }
  }

  // ------------------------------------------------------------------
  // Create / edit drawers (bottom sheets). Deleting a referenced
  // object is blocked and the referencing count is reported.
  // ------------------------------------------------------------------
  /// Batch disposition editor: proxy / direct / block only.
  Future<void> _editBehaviour(String key) async {
    final def = _behaviourDefs.firstWhere((d) => d.$1 == key);
    String behaviourOf(FlowPolicy policy) {
      if (policy.action.type == FlowActionType.dns) return 'dns';
      for (final d in _behaviourDefs) {
        if (d.$1 != 'proxy' && _policyHasBehaviour(policy, d.$1)) {
          return d.$1;
        }
      }
      return 'proxy';
    }

    // Cap the drawer on huge profiles; unshown policies keep their
    // current behaviour (draft simply has no entry for them).
    final List<FlowPolicy> drawerPolicies =
        _profile.policies.take(200).toList();
    final Map<String, String> draft = <String, String>{
      for (final FlowPolicy policy in drawerPolicies)
        policy.id: behaviourOf(policy),
    };
    final Map<String, String> initialDraft = Map<String, String>.of(draft);
    bool dirty() => draft.entries
        .any((MapEntry<String, String> e) => initialDraft[e.key] != e.value);
    String? error;
    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => dirty(),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.85,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.s20,
                        AppSpacing.s14, AppSpacing.s20, AppSpacing.xl),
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
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        Row(
                          children: <Widget>[
                            _iconTile(def.$4, def.$5),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    def.$2,
                                    style: AppText.of(context)
                                        .sectionTitle()
                                        .copyWith(
                                            fontSize: AppType.section,
                                            fontWeight: FontWeight.w700),
                                  ),
                                  Text(
                                    '${def.$3} · 当前 ${_behaviourCount(key)} 条策略',
                                    style: AppText.of(context).caption(),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          '改完点保存。故障转移、负载均衡在池模式里选。',
                          style: AppText.of(context).caption(),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        if (_profile.policies.isEmpty)
                          Text('暂无规则，先新建一条。',
                              style: AppText.of(context).bodySmall())
                        else
                          for (final FlowPolicy policy in drawerPolicies)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppSpacing.s6),
                              child: Builder(
                                builder: (BuildContext context) {
                                  final Widget nameColumn = Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        policy.name,
                                        style: AppText.of(context)
                                            .body()
                                            .copyWith(
                                                fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        '${policy.flowClass.name}'
                                        '${policy.enabled ? '' : ' · 已停用'}',
                                        style: AppText.of(context).caption(),
                                      ),
                                    ],
                                  );
                                  final Widget behaviourField =
                                      DropdownButtonFormField<String>(
                                    key: ValueKey<String>(
                                        '${policy.id}-${draft[policy.id]}'),
                                    initialValue: draft[policy.id],
                                    isExpanded: true,
                                    itemHeight: null,
                                    decoration:
                                        skyInputDecoration(context, label: ''),
                                    items: <DropdownMenuItem<String>>[
                                      for (final d in _behaviourDefs)
                                        DropdownMenuItem<String>(
                                          value: d.$1,
                                          child: Text(d.$2,
                                              style: const TextStyle(
                                                  fontSize: AppType.body)),
                                        ),
                                      if (draft[policy.id] == 'dns')
                                        const DropdownMenuItem<String>(
                                          value: 'dns',
                                          child: Text('DNS 处理',
                                              style: TextStyle(
                                                  fontSize: AppType.body)),
                                        ),
                                    ],
                                    onChanged: (String? v) {
                                      if (v != null) {
                                        setSheetState(
                                            () => draft[policy.id] = v);
                                      }
                                    },
                                  );
                                  if (MediaQuery.textScalerOf(context)
                                          .scale(1) >
                                      1.25) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: <Widget>[
                                        nameColumn,
                                        const SizedBox(height: AppSpacing.sm),
                                        behaviourField,
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: <Widget>[
                                      Expanded(child: nameColumn),
                                      const SizedBox(width: AppSpacing.md),
                                      SizedBox(
                                          width: 132, child: behaviourField),
                                    ],
                                  );
                                },
                              ),
                            ),
                        if (error != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            error!,
                            style: AppText.of(context)
                                .caption()
                                .copyWith(color: context.palette.danger),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: <Widget>[
                            const Spacer(),
                            TextButton(
                              onPressed: () => _cancelSheet(context, dirty),
                              child: Text(context.tr('取消')),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            _primaryButton('保存', () {
                              for (final FlowPolicy policy in drawerPolicies) {
                                final String b = draft[policy.id]!;
                                if (b == 'proxy' &&
                                    _profile.poolOrPreservedById(
                                            policy.poolId) ==
                                        null &&
                                    !policy.hasDirectPin) {
                                  setSheetState(() =>
                                      error = '「${policy.name}」没选出口，先进规则选。');
                                  return;
                                }
                              }
                              Navigator.of(context).pop(true);
                            }),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
    if (saved != true || !mounted) return;
    final List<ExitPool> pools = List<ExitPool>.of(_profile.pools);
    final Set<String> takenNames = <String>{
      for (final ExitPool pool in pools) pool.name.trim().toLowerCase(),
    };
    int cloned = 0;
    int updated = 0;
    String uniquePoolName(String base) {
      String name = base;
      int suffix = 2;
      while (ruleDraftPoolNameError(name, existingNames: takenNames) != null) {
        name = '$base${suffix++}';
      }
      takenNames.add(name.trim().toLowerCase());
      return name;
    }

    final List<FlowPolicy> policies = <FlowPolicy>[
      for (final FlowPolicy policy in _profile.policies)
        () {
          final String? b = draft[policy.id];
          if (b == null) return policy;
          // Untouched in this drawer: leave the rule exactly as
          // stored — a batch save must not mass-clone stock
          // rules that nobody changed here.
          if (b == initialDraft[policy.id]) return policy;
          final FlowAction action = switch (b) {
            'direct' => const FlowAction.direct(),
            'block' => const FlowAction.reject(),
            'dns' => const FlowAction.dns(),
            _ => const FlowAction.route(),
          };
          if (action.type != FlowActionType.route) {
            // The exclusive-pool reference rides along untouched,
            // so switching back to a proxy behaviour reuses the
            // same exclusive pool instead of cloning again.
            return policy.copyWith(action: action);
          }
          final ExitPool? own = ruleExclusivePool(
            pools: pools,
            ruleId: policy.id,
            boundPoolId: policy.poolId,
          );
          final ExitPool? pool =
              own ?? _profile.poolOrPreservedById(policy.poolId);
          if (pool == null || pool.isChain) {
            return policy.copyWith(action: action);
          }
          final bool directPin = policy.hasDirectPin;
          // Desired exclusive-pool mode for this behaviour;
          // plain proxy keeps whatever non-failover/load-balance
          // mode the pool already runs (and a direct pin stays
          // a direct pin, no pool touched).
          final SelectorType desired = pool.selectorType;
          if (directPin && b == 'proxy') {
            return policy.copyWith(
              action: action,
              poolId: pool.id,
            );
          }
          if (own != null && desired == own.selectorType && !directPin) {
            return policy.copyWith(
              action: action,
              poolId: own.id,
              selectorType: SelectorType.auto,
              clearSelectedNodeId: true,
            );
          }
          // Mode change (or a pin converting to a pool mode):
          // the rule's exclusive pool takes the desired mode in
          // place — same id, members / parameters / pin copied
          // through, never a new pool. Only a rule with no
          // exclusive pool yet clones its template pool once.
          final ExitPool source = pool.copyWith(selectorType: desired);
          final ExitPool target;
          if (own != null) {
            target = exitPoolWithNewIdentity(
              source,
              id: own.id,
              name: own.name,
              originRuleId: policy.id,
              originPoolId: own.originPoolId,
              showOnHome: own.showOnHome,
            );
            pools[pools.indexWhere((ExitPool p) => p.id == own.id)] = target;
            updated++;
          } else {
            String newId =
                'pool-${DateTime.now().millisecondsSinceEpoch}-${cloned++}';
            while (pools.any((ExitPool p) => p.id == newId)) {
              newId = '$newId-x';
            }
            target = exitPoolWithNewIdentity(
              source,
              id: newId,
              name: uniquePoolName(autoRulePoolName(
                ruleName: policy.name,
                existingNames: takenNames,
              )),
              originRuleId: policy.id,
            );
            pools.add(target);
          }
          return policy.copyWith(
            action: action,
            poolId: target.id,
            selectorType: SelectorType.auto,
            clearSelectedNodeId: true,
          );
        }(),
    ];
    _engine.applyProfile(_profile.copyWith(policies: policies, pools: pools));
    showSkySnackBar(
      context,
      cloned == 0 && updated == 0
          ? '批量行为已保存'
          : '批量行为已保存'
              '${updated == 0 ? '' : '；$updated 条规则的专属池已原地改模式（未新增池）'}'
              '',
    );
  }

  // -- 前置代理 (chain front) helpers --------------------------------------
  //
  // One truth shared by the rule editor's path diagram, candidate
  // disabling and save validation, mirroring the compiler: a
  // node's own front is its nodeDetours entry (dialer-proxy
  // resolved at import, or set by hand on the proxy page); a pool
  // can front only with a real dial path (non-WireGuard member,
  // usable chain hops, or a DIRECT member).

  Map<String, String> get _nodeDetours =>
      widget.controller?.state.nodeDetours ?? const <String, String>{};

  Map<String, List<ChainHop>> get _nodeChainHops =>
      widget.controller?.state.nodeChainHops ??
      const <String, List<ChainHop>>{};

  /// Short chain summary for list rows: '' when no concrete hop,
  /// 经「X」中转 / 经「X」池中转 for one hop, 链式N跳：A→B beyond.
  String _chainSummaryLabel(List<ChainHop> hops) {
    final List<ChainHop> concrete =
        hops.where((ChainHop h) => h.isConcrete).toList();
    if (concrete.isEmpty) return '';
    String label(ChainHop h) => chainHopLabel(
          h,
          nodeNameOf: (String? id) => _nodeById(id)?.name,
          poolNameOf: (String? id) => _profile.poolOrPreservedById(id)?.name,
        );
    if (hops.length == 1) {
      final ChainHop hop = hops.single;
      return hop.mode == ChainFrontMode.pool
          ? ' · 经「${_profile.poolOrPreservedById(hop.poolId)?.name ?? '失效池'}」池中转'
          : ' · 经「${_nodeById(hop.nodeId)?.name ?? '失效节点'}」中转';
    }
    return ' · 链式${hops.length}跳：${hops.map(label).join('→')}';
  }

  ProxyNode? _nodeById(String? id) {
    if (id == null) return null;
    for (final ProxyNode node in _engine.nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  /// Name of [node]'s own front node, or null when it dials
  /// direct (no entry, dangling entry, or a WireGuard front the
  /// compiler would ignore).
  String? _selfFrontName(ProxyNode node) {
    final List<ChainHop>? chain = _nodeChainHops[node.id];
    if (chain != null && chain.isNotEmpty) {
      final String summary = _chainSummaryLabel(chain);
      return summary.isEmpty
          ? null
          : summary.replaceFirst(' · ', '').replaceFirst('经', '');
    }
    final String? frontId = _nodeDetours[node.id];
    if (frontId == null || frontId == node.id) return null;
    final ProxyNode? front = _nodeById(frontId);
    if (front == null ||
        !front.isUsableExit ||
        front.protocol == ProxyProtocol.wireguard) {
      return null;
    }
    return front.name;
  }

  /// Distinct own-front names across [members], in member order.
  List<String> _selfFrontNames(List<ProxyNode> members) {
    final List<String> names = <String>[];
    for (final ProxyNode member in members) {
      final String? name = _selfFrontName(member);
      if (name != null && !names.contains(name)) names.add(name);
    }
    return names;
  }

  /// Creates a pool through the same unified editor the proxy
  /// page uses (pool_editor_sheet), stacked over the rule editor
  /// so the rule draft survives; returns the saved pool so the
  /// caller can select it as the front right away.
  Future<ExitPool?> _createPoolForFront(BuildContext sheetContext) async {
    final Set<String> taken = <String>{
      for (final ExitPool pool in _profile.pools) pool.name,
    };
    String initialName = '前置池';
    int suffix = 2;
    while (taken.contains(initialName)) {
      initialName = '前置池${suffix++}';
    }
    final PoolEditorResult? result = await showPoolEditorSheet(
      sheetContext,
      nodes: <PoolEditorNode>[
        for (final ProxyNode n in _engine.nodes)
          if (n.isUsableExit)
            PoolEditorNode(
              id: n.id,
              name: n.name,
              regionCode: (n.region == null || n.region!.isEmpty)
                  ? '--'
                  : n.region!.toUpperCase(),
              protocolLabel: protocolLabelOf(n.protocol),
              sourceName: widget.sourceNameOf?.call(n) ??
                  (n.subscriptionId == null ? '手动添加' : '订阅节点'),
              sourceId: n.subscriptionId ?? kManualSourceId,
              protocolWire: n.protocol.wireName,
            ),
      ],
      initialName: initialName,
      otherPoolNames: taken.toList(),
      allowDelete: false,
      globalProbeUrl: _engine.globalProbeUrl,
      probeUrlTester: _engine.probeUrlReachable,
    );
    if (result == null || result.pool == null || !mounted) return null;
    final ExitPool saved = result.pool!;
    _engine.upsertPool(saved);
    return saved;
  }

  Widget _dropdownField<T>({
    required String label,
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T> onChanged,
    Set<T> disabledValues = const <Never>{},
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        DropdownButtonFormField<T>(
          key: ValueKey<T>(value),
          initialValue: value,
          isExpanded: true,
          itemHeight: null,
          decoration: skyInputDecoration(context, label: ''),
          items: <DropdownMenuItem<T>>[
            for (final (T, String) option in options)
              DropdownMenuItem<T>(
                value: option.$1,
                enabled: !disabledValues.contains(option.$1),
                child: Text(
                  option.$2,
                  softWrap: true,
                  overflow: TextOverflow.visible,
                  style: TextStyle(
                    fontSize: AppType.body,
                    color: disabledValues.contains(option.$1)
                        ? context.palette.textMuted
                        : null,
                  ),
                ),
              ),
          ],
          onChanged: (T? v) {
            if (v != null) onChanged(v);
          },
        ),
      ],
    );
  }

  Widget _switchRow({
    required String title,
    String? subtitle,
    required bool value,
    ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                if (subtitle != null)
                  Text(subtitle, style: AppText.of(context).caption()),
              ],
            ),
          ),
          skyIosSwitch(context, value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  /// Unified rule editor: name, placement (new rules), match
  /// conditions and exit in one sheet — the rule card's single
  /// 编辑规则 button opens it; there is no separate condition
  /// entry.
  Future<void> _editPolicy(FlowPolicy? policy,
      {String? prefillName,
      String? prefillDomain,
      String? prefillPackage,
      List<String> prefillDomains = const <String>[],
      List<String> prefillPackages = const <String>[]}) async {
    // 洞察加入规则预填（单条 + 批量合并）：域名走域名后缀，IP 走
    // ip_cidr（裸 IPv4 补 /32、裸 IPv6 补 /128，已带前缀的原样
    // 保留），应用走包名条件；归一化后去重，多条件任一命中
    // (OR)。位置与出口仍是编辑器里的默认项，由用户在保存前选，
    // 这里不替用户落盘。
    bool isIpv4(String v) {
      final List<String> parts = v.split('.');
      return parts.length == 4 &&
          parts.every((String p) {
            final int? n = int.tryParse(p);
            return n != null && n >= 0 && n <= 255 && p == '$n';
          });
    }

    bool isIpv6(String v) =>
        v.contains(':') && RegExp(r'^[0-9a-f:.]+$').hasMatch(v);

    (String, String)? destinationCondition(String raw) {
      String v = raw.trim().toLowerCase();
      if (v.isEmpty) return null;
      // Bracketed IPv6, optionally with a port: [2001:db8::1]:443.
      if (v.startsWith('[') && v.contains(']')) {
        v = v.substring(1, v.indexOf(']'));
      }
      if (v.contains('://')) {
        final String host = Uri.tryParse(v)?.host ?? '';
        if (host.isNotEmpty) v = host;
      }
      String? prefix;
      final int slash = v.lastIndexOf('/');
      if (slash > 0) {
        final String host = v.substring(0, slash);
        final String tail = v.substring(slash + 1);
        if ((isIpv4(host) || isIpv6(host)) && int.tryParse(tail) != null) {
          prefix = tail;
          v = host;
        }
      }
      if (isIpv4(v)) return ('ip_cidr', '$v/${prefix ?? '32'}');
      if (isIpv6(v)) return ('ip_cidr', '$v/${prefix ?? '128'}');
      if (v.startsWith('*.')) v = v.substring(2);
      final RegExpMatch? hostPort =
          RegExp(r'^([a-z0-9.-]+):\d+$').firstMatch(v);
      if (hostPort != null) v = hostPort.group(1)!;
      while (v.startsWith('.')) {
        v = v.substring(1);
      }
      while (v.endsWith('.')) {
        v = v.substring(0, v.length - 1);
      }
      if (v.isEmpty) return null;
      return ('domain_suffix', v);
    }

    final List<(String, String)> prefillConditions = <(String, String)>[];
    if (policy == null) {
      final Set<String> seen = <String>{};
      void addCondition((String, String)? condition) {
        if (condition == null) return;
        if (seen.add('${condition.$1}=${condition.$2}')) {
          prefillConditions.add(condition);
        }
      }

      for (final String raw in <String>[
        if (prefillDomain != null) prefillDomain,
        ...prefillDomains,
      ]) {
        addCondition(destinationCondition(raw));
      }
      for (final String raw in <String>[
        if (prefillPackage != null) prefillPackage,
        ...prefillPackages,
      ]) {
        for (final String pkg in splitPackageNames(raw)) {
          addCondition(('package_name', pkg));
        }
      }
    }

    String generatedPrefillName() {
      if (prefillConditions.isEmpty) return '';
      String display((String, String) c) => c.$1 == 'ip_cidr'
          ? c.$2.replaceFirst(RegExp(r'/(32|128)$'), '')
          : c.$2;
      final String first = display(prefillConditions.first);
      final int count = prefillConditions.length;
      if (count == 1) return first;
      final bool allPackages = prefillConditions
          .every(((String, String) c) => c.$1 == 'package_name');
      final bool allDestinations = prefillConditions
          .every(((String, String) c) => c.$1 != 'package_name');
      if (allPackages) {
        return context.pick(
            '$first 等 $count 个应用', '$first + ${count - 1} more apps');
      }
      if (allDestinations) {
        return context.pick(
            '$first 等 $count 个目的地', '$first + ${count - 1} more destinations');
      }
      return context.pick(
          '$first 等 $count 项', '$first + ${count - 1} more items');
    }

    final String trimmedPrefillName = prefillName?.trim() ?? '';
    final TextEditingController nameController = TextEditingController(
      text: policy?.name ??
          (trimmedPrefillName.isNotEmpty
              ? trimmedPrefillName
              : generatedPrefillName()),
    );
    String copySourceId = '';
    FlowClass? conditionBase = policy?.flowClass;
    FlowLogic logic = prefillConditions.isNotEmpty
        ? FlowLogic.or
        : policy?.flowClass.logic ?? FlowLogic.or;
    bool invert = policy?.flowClass.invert ?? false;
    const int editableCap = 100;
    List<(String, String)> allConditions = prefillConditions.isNotEmpty
        ? prefillConditions
        : classConditions(policy?.flowClass);
    List<(String, String)> hiddenConditions = allConditions.length > editableCap
        ? allConditions.sublist(editableCap)
        : const <(String, String)>[];
    List<ConditionRow> conditionRows = (allConditions.length > editableCap
            ? allConditions.sublist(0, editableCap)
            : allConditions)
        .map(((String, String) r) => (r.$1, TextEditingController(text: r.$2)))
        .toList();
    final List<String> ruleSetTags = <String>{
      for (final RuleSetRef r in _profile.ruleSets) r.logicalTag,
    }.toList()
      ..sort();
    // Without a 国内直连 policy there is nothing to be before/after:
    // afterCn would append behind the trailing catch-all （兜底） and
    // the new rule could never match, so those two options are
    // hidden and the default is 末尾（兜底之前）.
    final bool hasCnDirect =
        _profile.policies.any((FlowPolicy p) => p.id == 'policy-cn');
    NewRulePlacement placement =
        hasCnDirect ? NewRulePlacement.afterCn : NewRulePlacement.end;
    String behaviour = policy == null
        ? 'proxy'
        : switch (policy.action.type) {
            FlowActionType.direct => 'direct',
            FlowActionType.block || FlowActionType.reject => 'block',
            FlowActionType.dns => 'dns',
            FlowActionType.route => 'proxy',
          };
    final String originalBehaviour = behaviour;
    // Exclusive-pool model: a rule that selects a pool clones
    // that template pool into its own exclusive pool on first
    // save and afterwards only ever edits that exclusive pool
    // in place; selecting one node is a direct pin on the rule
    // and creates no pool. Initialisation follows the rule's
    // *current bound exit* ([boundPool] / [FlowPolicy.poolId])
    // exactly: a residual exclusive pool ([ownPool]) left over
    // from an earlier dedicated phase never outranks the bound
    // shared / template / single-node exit, and opening (or
    // saving untouched) never silently switches to it. The
    // residual pool is only reused when the user explicitly
    // chooses 专属出口 again, or when single-node member edits
    // need a dedicated draft holder (see the save below).
    // Only a new rule (or a pool-less pin, for its candidate
    // list) preselects the fallback pool Proxy explicitly,
    // never merely "the first pool", whose identity shifts
    // with scene presets. A dangling bound id stays selected
    // as-is instead of being silently replaced.
    final ExitPool? ownPool = ruleExclusivePool(
      pools: _profile.pools,
      ruleId: policy?.id,
      boundPoolId: policy?.poolId,
    );
    final ExitPool? boundPool = _profile.poolOrPreservedById(policy?.poolId);
    final bool boundIsOwnPool =
        boundPool != null && ownPool != null && boundPool.id == ownPool.id;
    String poolId = policy?.poolId ??
        (_profile.poolById(kFallbackPoolId)?.id ??
            () {
              for (final ExitPool pool in _profile.sharedPools) {
                return pool.id;
              }
              return '';
            }());
    // [selector] is the draft pool mode shown in the panel —
    // it starts as the bound pool's mode, and changing it
    // edits the draft copy below. The one exception is a
    // direct single-node pin ([directPin]): designating one
    // node pins it straight onto the rule, no pool created.
    // A brand-new dedicated exit is the only auto/all-nodes
    // start; an existing rule bound to a template / shared
    // pool keeps that pool's members and mode as the draft
    // base it clones from, so a condition-only save cannot
    // silently widen the exit to all nodes.
    bool directPin = policy?.hasDirectPin ?? false;
    String exitKind = directPin
        ? 'single'
        : (policy?.sharedExit == true &&
                    !(boundPool?.isBuiltinTemplatePool ?? false)) ||
                (boundPool != null &&
                    boundPool.isDedicatedPool &&
                    !boundIsOwnPool)
            ? 'shared'
            : 'dedicated';
    final String originalExitKind = exitKind;
    // 改出口属性 = 处置 chips 变了（代理 ↔ 直连/拦截），或
    // 明确点了专属/共用/固定单节点 chips 换属性。保存时旧
    // 专属池自动清理、旧绑定不残留（见 save 处
    // pruneDedicatedPoolResidue）。面板里点一个节点 / 切
    // 手动模式只是当前出口内选节点（pin），不是改属性：
    // 保留池引用，切回池模式还是原池。没改属性的保存
    // （含只换节点、只改条件）原样保留残留专属池，打开
    // 编辑器本身什么都不动。切过去又切回来等于没改。
    bool explicitExitKindSwitch = false;
    bool exitAttributeChanged() =>
        policy != null &&
        (behaviour != originalBehaviour ||
            (explicitExitKindSwitch &&
                behaviour == 'proxy' &&
                exitKind != originalExitKind));
    bool dedicatedNameTouched = false;
    // 专属池默认不出现在共用下拉里：只有用户打开「显示专属池」
    // 开关才列出（选后改共用）。Opening a rule whose bound exit
    // is another rule's dedicated pool does not auto-open it —
    // that bound pool alone stays as the selected fallback entry
    // below so the current binding still reads true.
    bool showDedicatedPools = false;
    // 共用下拉命名：默认出口池标「默认出口 · 池名」，每项都带
    // 「N条规则在用」，一眼看出改它会牵动几条规则。
    String sharedPoolOptionLabel(ExitPool p) =>
        '${_profile.isDefaultExitPool(p.id) ? '默认出口 · ' : ''}'
        '${p.name} · ${_profile.policiesUsingPool(p.id).length}条规则在用';
    // The one dedicated entry that may show with the switch off:
    // this rule's own current binding, labelled as such (never a
    // plain name masquerading as a shared pool), with the
    // default-exit mark when it is the default exit.
    String boundFallbackOptionLabel(String id) {
      final ExitPool? bound = _profile.poolOrPreservedById(id);
      if (bound == null) return '失效出口（原绑定）';
      final String prefix =
          _profile.isDefaultExitPool(bound.id) ? '默认出口 · ' : '';
      return bound.isDedicatedPool
          ? '$prefix${bound.name}（专属 · 当前绑定）'
          : '$prefix${bound.name}（当前绑定）';
    }

    final TextEditingController dedicatedNameController = TextEditingController(
        text:
            boundIsOwnPool ? ownPool.name : policy?.name ?? trimmedPrefillName);
    SelectorType selector = directPin
        ? SelectorType.manual
        : policy == null
            ? SelectorType.auto
            : boundPool?.selectorType ?? SelectorType.auto;
    String? nodeId = directPin
        ? policy!.selectedNodeId
        : policy == null
            ? null
            : boundPool?.selectedNodeId;
    bool enabled = policy?.enabled ?? true;
    // 链式多跳：one switch + hop list (shared ChainHopsEditor).
    // Stored hops win; chain off shows the real state in the
    // path diagram （自带前置 or 无）. Stale hops (pool deleted,
    // node gone, collision with the exit pool, duplicates) are
    // cleaned on open with a notice instead of saving a
    // dangling id that only fails closed at compile time.
    bool chainOn = policy?.chainEnabled ?? false;
    final ({List<ChainHop> hops, String? notice}) sanitized = sanitizeChainHops(
      policy?.chainHops ?? const <ChainHop>[],
      pools: _profile.sharedPools,
      exitPoolId: poolId,
      membersOf: _engine.poolMembers,
      nodeById: _nodeById,
      nodeCandidates: chainNodeCandidates(_engine.nodes),
    );
    List<ChainHop> chainHops = sanitized.hops;
    String? frontNotice = sanitized.notice;
    int frontNoticeVersion = 0;
    bool logHits = policy?.logHits ?? true;
    // A specified fallback pool that was deleted stays
    // specified (and rejects at compile time,明示) instead of
    // silently becoming 跟随全局 on the next save.
    String fallback = policy?.fallbackDirect == true
        ? 'direct'
        : (policy?.fallbackPoolId ?? 'global');
    // Panel switch on = the selected pool's standard panel is
    // open: its 池模式 segment and member edits go to the draft
    // copy, a member tap is a direct single-node pin. Opening
    // the panel alone changes nothing. It starts open for a
    // direct pin or a manual pool.
    bool panelOpen = selector == SelectorType.manual;
    // --- Exclusive-pool draft （专属池草稿） -------------------------
    // Mode / member edits (panel segment, exclusion, pool
    // editor picks, region picks) operate on this draft copy
    // only; cancelling discards it and nothing stored moves.
    // Saving writes the draft into the rule's exclusive pool
    // in place (same id — switching mode / members / pin
    // never adds a pool), or, when the rule has no exclusive
    // pool yet, clones the selected template pool once
    // (named after the rule, suffix on collision). The
    // template pool itself is never written by a rule save.
    // A single-node pin is direct and creates no pool.
    ExitPool? draftPool;
    String? draftBasePoolId;
    // Member-definition edits only (exclusion / pool-editor
    // picks), as opposed to a mode-segment flip: a pin save
    // with member edits and no exclusive pool yet clones the
    // draft once to hold that member口径, while a pure pin
    // (even after flipping modes in the panel) creates none.
    bool draftMembersEdited = false;
    // True when the user picked a pool from the 出口池 dropdown
    // in this edit: picking a template pool re-bases the
    // exclusive pool on that template's definition on save
    // (cloned in place when an exclusive pool exists, cloned
    // once when it does not). poolExplicitlyChosen additionally
    // covers an existing rule's stored selection, for the
    // default-pool hint wording.
    bool explicitPoolPick = false;
    // Only a brand-new rule's dedicated exit starts from the
    // synthetic all-nodes draft. Every other kind — an
    // existing dedicated conversion, a shared exit, and a
    // single-node pin — drafts from the currently selected
    // bound pool definition (stashed templates included), so
    // members / mode / exclusions shown are the bound exit's
    // own, never a residual own pool's and never all-nodes.
    bool syntheticDedicated() =>
        exitKind == 'dedicated' &&
        ownPool == null &&
        (policy == null || policy.poolId == null);
    String activePoolId() => syntheticDedicated() ? '__new_exit__' : poolId;
    ExitPool? activeBasePool() => syntheticDedicated()
        ? ExitPool(
            id: '__new_exit__',
            name: dedicatedNameController.text.trim(),
            includeAll: true,
            selectorType: SelectorType.auto,
          )
        : _profile.poolOrPreservedById(poolId);
    bool draftEdited() =>
        draftPool != null && draftBasePoolId == activePoolId();

    /// True once the user touches the exit in this edit (mode
    /// segment, node pin, pool re-pick, panel close). An
    /// existing direct-pin rule edited only for its conditions
    /// keeps its pin and its exclusive-pool reference exactly
    /// as stored — no clone, no silent rebind.
    bool exitTouched = false;

    /// Draft-mode edit: [selector] mirrors the draft pool mode
    /// and the draft copy carries it; saving writes it into
    /// the exclusive pool in place. Switching an existing
    /// direct pin to 自动/智能/故障/均衡 goes through here too:
    /// the preselected pool (the rule's exclusive pool, else
    /// the selected template pool) is the member口径 being
    /// confirmed — a single node is never stretched into an
    /// auto pool of its own.
    void applyDraftMode(SelectorType type) {
      exitTouched = true;
      selector = type;
      directPin = false;
      final ExitPool? base = activeBasePool();
      if (base == null) return;
      // A member draft made under another exit kind (single →
      // dedicated) is rebased, never dropped for the base.
      final ExitPool draft =
          draftPool != null && (draftEdited() || draftMembersEdited)
              ? draftPool!
              : base;
      draftPool = draft.copyWith(selectorType: type);
      draftBasePoolId = activePoolId();
    }

    /// Direct single-node pin: supersedes any draft mode (the
    /// draft keeps only its member edits, at the stored pool
    /// mode), and never creates or renames a pool by itself.
    void applyDirectPin(String? id) {
      exitTouched = true;
      selector = SelectorType.manual;
      nodeId = id;
      directPin = true;
      final ExitPool? base = activeBasePool();
      if (base != null &&
          draftPool != null &&
          (draftEdited() || draftMembersEdited)) {
        draftPool = draftPool!.copyWith(
          selectorType: base.selectorType,
          selectedNodeId: base.selectedNodeId,
          clearSelectedNodeId: base.selectedNodeId == null,
        );
        draftBasePoolId = activePoolId();
      }
    }

    /// Drop a direct pin / draft mode back to the bound pool's
    /// own mode and pin (panel switch off, pool re-picked).
    /// Member edits in the draft survive the mode reset.
    void resetToPoolMode() {
      exitTouched = true;
      final ExitPool? base = activeBasePool();
      selector = base?.selectorType ?? SelectorType.auto;
      nodeId = base?.selectedNodeId;
      directPin = false;
      if (base != null &&
          draftPool != null &&
          (draftEdited() || draftMembersEdited)) {
        draftPool = draftPool!.copyWith(
          selectorType: base.selectorType,
          selectedNodeId: base.selectedNodeId,
          clearSelectedNodeId: base.selectedNodeId == null,
        );
        draftBasePoolId = activePoolId();
      }
    }

    String? error;
    String snapshot() => <Object?>[
          nameController.text,
          copySourceId,
          logic,
          invert,
          placement,
          for (final ConditionRow r in conditionRows) '${r.$1}=${r.$2.text}',
          behaviour,
          poolId,
          selector,
          nodeId,
          enabled,
          chainOn,
          chainHops.map((ChainHop h) => h.encode).join(','),
          logHits,
          fallback,
          panelOpen,
          draftPool?.toJson().toString(),
          draftBasePoolId,
          directPin,
          exitTouched,
          exitKind,
          dedicatedNameController.text,
        ].join('|');
    final String initialSnapshot = snapshot();
    bool dirty() => snapshot() != initialSnapshot;

    final String? result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => dirty(),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              final ExitPool? pool = syntheticDedicated()
                  ? ExitPool(
                      id: '__new_exit__',
                      name: dedicatedNameController.text.trim().isEmpty
                          ? '专属出口'
                          : dedicatedNameController.text.trim(),
                      includeAll: true,
                      selectorType: SelectorType.auto,
                    )
                  : _profile.poolOrPreservedById(poolId);
              // The draft copy is what the panel / editor show and
              // edit; nothing stored changes until save writes
              // the draft into the exclusive pool in place.
              final ExitPool? effectivePool = draftEdited() ? draftPool : pool;
              final List<ProxyNode> members = effectivePool == null
                  ? <ProxyNode>[]
                  : _engine.poolMembers(effectivePool);
              final String? effectiveNodeId = (nodeId == kDirectMemberId &&
                          (effectivePool?.includeDirect ?? false)) ||
                      nodeId == kRejectMemberId ||
                      (members.any((ProxyNode n) => n.id == nodeId) ||
                          (directPin &&
                              _engine.nodes
                                  .any((ProxyNode n) => n.id == nodeId)))
                  ? nodeId
                  : (members.isEmpty ? null : members.first.id);
              // 前置区真实现状：出口成员自带前置的名字（去重），
              // 路径图与覆盖说明都以它为准。
              final List<String> selfFronts = _selfFrontNames(members);
              // The template pool this rule's exclusive pool was
              // cloned from, while that exclusive pool is the
              // selected exit. It is a distinct pool and stays
              // manually selectable as a front, but it must not
              // win the chain editor's first-usable preselection:
              // switching the chain on would otherwise front the
              // exit with its own clone source (same member
              // definition) instead of a real front pool. The
              // hop candidate list below therefore puts it last.
              final String? exitOriginPoolId =
                  ownPool != null && poolId == ownPool.id
                      ? ownPool.originPoolId
                      : null;
              // 改出口属性的清理/保留说明，保存前明示：旧专属池
              // 自动清理；但它若是默认出口（未命中规则的流量
              // 还走它）或被其他接线引用，则保留并标明。
              final bool ownIsDefaultExit =
                  ownPool != null && _profile.isDefaultExitPool(ownPool.id);
              final bool abandoningOwnPool = ownPool != null &&
                  (behaviour != 'proxy' ||
                      poolId != ownPool.id ||
                      (exitKind == 'single' && !draftMembersEdited));
              final String cleanupNote =
                  !exitAttributeChanged() || !abandoningOwnPool
                      ? ''
                      : ownIsDefaultExit
                          ? '原专属池「${ownPool.name}」是默认出口，未命中规则的流量还走它，保存后保留不删。'
                          : '保存后旧专属池自动清理（被默认出口或其他规则引用时保留）。';
              final String selectedDefaultNote =
                  _profile.isDefaultExitPool(poolId)
                      ? '所选是默认出口，未命中任何规则的流量也走它。'
                      : '';
              return Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.88,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.s20,
                        AppSpacing.s14, AppSpacing.s20, AppSpacing.xl),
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
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        Text(
                          policy == null ? '新建规则' : '规则详情',
                          style: AppText.of(context).sectionTitle().copyWith(
                              fontSize: AppType.sectionLarge,
                              fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: AppSpacing.s14),
                        TextField(
                          controller: nameController,
                          decoration: skyInputDecoration(
                            context,
                            label: '名称',
                            hint: '例如 游戏平台',
                          ),
                        ),
                        if (policy == null) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          Text(context.pick('放在哪里', 'Placement'),
                              style: AppText.of(context).caption()),
                          const SizedBox(height: AppSpacing.xs),
                          ChoiceChips(
                            options: hasCnDirect
                                ? const <String>[
                                    '规则表最前',
                                    '国内直连之前',
                                    '国内直连之后',
                                    '末尾（兜底之前）',
                                  ]
                                : const <String>[
                                    '规则表最前',
                                    '末尾（兜底之前）',
                                  ],
                            selected: switch (placement) {
                              NewRulePlacement.first => '规则表最前',
                              NewRulePlacement.beforeCn => '国内直连之前',
                              NewRulePlacement.afterCn => '国内直连之后',
                              NewRulePlacement.end => '末尾（兜底之前）',
                            },
                            onSelected: (String v) => setSheetState(() {
                              placement = switch (v) {
                                '规则表最前' => NewRulePlacement.first,
                                '国内直连之前' => NewRulePlacement.beforeCn,
                                '末尾（兜底之前）' => NewRulePlacement.end,
                                _ => NewRulePlacement.afterCn,
                              };
                            }),
                          ),
                          if (!hasCnDirect)
                            Padding(
                              padding:
                                  const EdgeInsets.only(top: AppSpacing.xs),
                              child: Text(
                                context.pick(
                                  '当前没有「国内直连」策略，所以没有「国内直连之前 / 之后」；'
                                      '「末尾（兜底之前）」放在兜底策略之前，仍能命中。',
                                  'There is no China-direct policy, so before/after '
                                      'options are hidden; the end option sits before '
                                      'the fallback and can still match.',
                                ),
                                style: AppText.of(context).caption(),
                              ),
                            ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              context.pick('1 匹配什么', '1 Match what'),
                              style: AppText.of(context).caption(),
                            ),
                            if (policy != null && !policy.enabled)
                              Padding(
                                padding:
                                    const EdgeInsets.only(top: AppSpacing.xs),
                                child: Text(
                                  context.pick(
                                    '这条规则已停用：打开下方「启用」保存后才生效。',
                                    'This rule is disabled: turn on Enabled below and save for it to take effect.',
                                  ),
                                  style: AppText.of(context)
                                      .bodySmall(context.palette.danger),
                                ),
                              ),
                            const SizedBox(height: AppSpacing.xs),
                            if (_profile.policies.isNotEmpty)
                              _dropdownField<String>(
                                label: context.pick('只复制条件（不复制出口）',
                                    'Copy conditions only (not the exit)'),
                                value: copySourceId,
                                options: <(String, String)>[
                                  (
                                    '',
                                    context.pick(
                                        '不复制，自己填', 'No copy, fill in myself')
                                  ),
                                  for (final FlowPolicy p
                                      in _profile.policies.take(200))
                                    if (p.id != policy?.id)
                                      (p.id, p.flowClass.name),
                                ],
                                onChanged: (String v) {
                                  if (v.isEmpty) {
                                    setSheetState(() => copySourceId = '');
                                    return;
                                  }
                                  final FlowPolicy source = _profile.policies
                                      .firstWhere((FlowPolicy p) => p.id == v);
                                  final List<ConditionRow> oldRows =
                                      conditionRows;
                                  setSheetState(() {
                                    copySourceId = v;
                                    conditionBase = source.flowClass;
                                    logic = source.flowClass.logic;
                                    invert = source.flowClass.invert;
                                    allConditions =
                                        classConditions(source.flowClass);
                                    hiddenConditions =
                                        allConditions.length > editableCap
                                            ? allConditions.sublist(editableCap)
                                            : const <(String, String)>[];
                                    conditionRows = (allConditions.length >
                                                editableCap
                                            ? allConditions.sublist(
                                                0, editableCap)
                                            : allConditions)
                                        .map(((String, String) r) => (
                                              r.$1,
                                              TextEditingController(text: r.$2)
                                            ))
                                        .toList();
                                  });
                                  Future<void>.delayed(AppMotion.slow, () {
                                    for (final ConditionRow r in oldRows) {
                                      r.$2.dispose();
                                    }
                                  });
                                },
                              ),
                            const SizedBox(height: AppSpacing.sm),
                            ChoiceChips(
                              options: const <String>['任一命中', '全部命中'],
                              selected: logic == FlowLogic.or ? '任一命中' : '全部命中',
                              onSelected: (String v) => setSheetState(
                                () => logic =
                                    v == '任一命中' ? FlowLogic.or : FlowLogic.and,
                              ),
                            ),
                            _switchRow(
                              title: '取反',
                              subtitle: '命中时不算这条',
                              value: invert,
                              onChanged: (bool v) =>
                                  setSheetState(() => invert = v),
                            ),
                            if (hiddenConditions.isNotEmpty)
                              Text(
                                '共 ${allConditions.length} 条条件，此处编辑前 '
                                '$editableCap 条，其余 ${hiddenConditions.length} '
                                '条原样保留',
                                style: AppText.of(context).caption(),
                              ),
                            ConditionRowsEditor(
                              rows: conditionRows,
                              ruleSetTags: ruleSetTags,
                              logic: logic,
                              onChanged: () => setSheetState(() {}),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        const SizedBox(height: AppSpacing.md),
                        Text(context.pick('2 怎么处置', '2 Disposition'),
                            style: AppText.of(context).caption()),
                        const SizedBox(height: AppSpacing.xs),
                        ChoiceChips(
                          options: <String>[
                            '代理',
                            '直连',
                            '拦截',
                            if (behaviour == 'dns') 'DNS 处理',
                          ],
                          selected: switch (behaviour) {
                            'direct' => '直连',
                            'block' => '拦截',
                            'dns' => 'DNS 处理',
                            _ => '代理',
                          },
                          onSelected: (String v) => setSheetState(() {
                            behaviour = switch (v) {
                              '直连' => 'direct',
                              '拦截' => 'block',
                              'DNS 处理' => 'dns',
                              _ => 'proxy',
                            };
                          }),
                        ),
                        if (behaviour != 'proxy' && exitAttributeChanged())
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.xs),
                            child: Text(
                              '保存后清掉原出口绑定，不残留。$cleanupNote',
                              style: AppText.of(context).caption(),
                            ),
                          ),
                        if (behaviour == 'proxy') ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          Text(context.pick('3 走哪个出口池', '3 Which exit pool'),
                              style: AppText.of(context).caption()),
                          const SizedBox(height: AppSpacing.xs),
                          ChoiceChips(
                            options: const <String>['专属出口', '共用出口', '固定单节点'],
                            selected: switch (exitKind) {
                              'shared' => '共用出口',
                              'single' => '固定单节点',
                              _ => '专属出口',
                            },
                            onSelected: (String v) => setSheetState(() {
                              final String oldKind = exitKind;
                              exitKind = switch (v) {
                                '共用出口' => 'shared',
                                '固定单节点' => 'single',
                                _ => 'dedicated',
                              };
                              exitTouched = true;
                              if (oldKind == exitKind) return;
                              explicitExitKindSwitch = true;
                              // Explicit kind switch is the one
                              // moment a residual own pool may
                              // become the exit again （专属出口）;
                              // returning to 共用出口 goes back to
                              // the originally bound pool when it
                              // is a shared / other-dedicated exit,
                              // never silently to the first pool.
                              if (exitKind == 'dedicated' && ownPool != null) {
                                poolId = ownPool.id;
                                if (!dedicatedNameTouched) {
                                  dedicatedNameController.text = ownPool.name;
                                }
                              } else if (exitKind == 'shared' &&
                                  (_profile
                                          .poolOrPreservedById(poolId)
                                          ?.isDedicatedPool ??
                                      false)) {
                                if (boundPool != null &&
                                    !boundIsOwnPool &&
                                    !boundPool.isBuiltinTemplatePool) {
                                  poolId = boundPool.id;
                                } else {
                                  poolId =
                                      _profile.sharedPools.firstOrNull?.id ??
                                          '';
                                }
                              }
                              // Switching to 共用出口 never auto-shows
                              // dedicated pools either: they stay
                              // hidden until the 显示专属池 switch
                              // is opened by hand (a bound
                              // other-dedicated exit remains only
                              // as the selected fallback entry).
                              // Member draft survives kind switches
                              // （共用→单节点、专属→单节点、单节点→专属）:
                              // rebase it onto the new active exit
                              // instead of discarding it. The one
                              // exception is landing on a *different*
                              // shared pool, where applying another
                              // pool's member draft would silently
                              // rewrite that shared pool.
                              if (draftPool != null) {
                                if (exitKind == 'shared' &&
                                    draftBasePoolId != poolId) {
                                  draftPool = null;
                                  draftBasePoolId = null;
                                  draftMembersEdited = false;
                                } else {
                                  draftBasePoolId = activePoolId();
                                }
                              }
                              if (exitKind == 'single') {
                                panelOpen = true;
                                applyDirectPin(
                                    nodeId ?? activeBasePool()?.selectedNodeId);
                              } else {
                                resetToPoolMode();
                              }
                            }),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          if (exitKind == 'dedicated') ...<Widget>[
                            TextField(
                              controller: dedicatedNameController,
                              decoration: skyInputDecoration(
                                context,
                                label: '专属出口名称（可重命名）',
                                hint: '默认跟规则名',
                              ),
                              onChanged: (_) => setSheetState(
                                  () => dedicatedNameTouched = true),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                          if (exitKind == 'dedicated')
                            Text(
                              ownPool != null
                                  ? '只影响这条规则。'
                                  : policy == null || policy.poolId == null
                                      ? '全部节点 · 自动起步，下面可改节点和模式。只影响这条规则。'
                                      : boundPool == null
                                          ? exitTouched
                                              ? '原绑定出口已失效；保存将按全部节点新建专属出口，只影响这条规则。'
                                              : '原绑定出口已失效；不改出口保存会保留原绑定，不会静默换池。'
                                          : '按当前绑定出口「${boundPool.name}」的成员和模式复制成专属池，只影响这条规则。',
                              style: AppText.of(context).caption(),
                            ),
                          if (exitKind == 'shared') ...<Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text('共用出口',
                                      style: AppText.of(context).caption()),
                                ),
                                const Text('显示专属池'),
                                Switch(
                                  key: const ValueKey<String>(
                                      'show-dedicated-pools'),
                                  value: showDedicatedPools,
                                  onChanged: (bool v) => setSheetState(() {
                                    showDedicatedPools = v;
                                    // Closing the switch withdraws a
                                    // dedicated pool picked in this
                                    // edit, but never silently
                                    // rebinds away from the rule's
                                    // original bound exit (that one
                                    // stays as the 当前绑定 entry).
                                    if (!v &&
                                        poolId != boundPool?.id &&
                                        (_profile
                                                .poolById(poolId)
                                                ?.isDedicatedPool ??
                                            false)) {
                                      poolId = _profile
                                              .sharedPools.firstOrNull?.id ??
                                          '';
                                      draftPool = null;
                                      draftBasePoolId = null;
                                      resetToPoolMode();
                                    }
                                  }),
                                ),
                              ],
                            ),
                            _dropdownField<String>(
                              label: '选共用出口',
                              value: poolId,
                              options: <(String, String)>[
                                ('', '（未选）'),
                                for (final ExitPool p in _profile.sharedPools)
                                  (p.id, sharedPoolOptionLabel(p)),
                                if (showDedicatedPools)
                                  for (final ExitPool p in _profile.pools)
                                    if (p.isDedicatedPool &&
                                        p.originRuleId != policy?.id)
                                      (
                                        p.id,
                                        '${_profile.isDefaultExitPool(p.id) ? '默认出口 · ' : ''}'
                                            '${p.name}（专属 · '
                                            '${_profile.policiesUsingPool(p.id).length}条规则在用 · '
                                            '选后改共用）',
                                      ),
                                if (poolId.isNotEmpty &&
                                    !_profile.sharedPools
                                        .any((ExitPool p) => p.id == poolId) &&
                                    !(showDedicatedPools &&
                                        (_profile
                                                .poolById(poolId)
                                                ?.isDedicatedPool ??
                                            false) &&
                                        _profile
                                                .poolById(poolId)
                                                ?.originRuleId !=
                                            policy?.id))
                                  (poolId, boundFallbackOptionLabel(poolId)),
                              ],
                              onChanged: (String v) => setSheetState(() {
                                poolId = v;
                                explicitPoolPick = true;
                                draftPool = null;
                                draftBasePoolId = null;
                                draftMembersEdited = false;
                                resetToPoolMode();
                                panelOpen = selector == SelectorType.manual;
                                final ({
                                  List<ChainHop> hops,
                                  String? notice
                                }) fixedResult = sanitizeChainHops(
                                  chainHops,
                                  pools: _profile.sharedPools,
                                  exitPoolId: v,
                                  membersOf: _engine.poolMembers,
                                  nodeById: _nodeById,
                                  nodeCandidates:
                                      chainNodeCandidates(_engine.nodes),
                                );
                                chainHops = fixedResult.hops;
                                if (fixedResult.notice != null) {
                                  frontNotice = fixedResult.notice;
                                  frontNoticeVersion++;
                                }
                              }),
                            ),
                          ],
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.xs),
                            child: Text(
                              switch (exitKind) {
                                'shared' =>
                                  '共用规则：${_profile.policiesUsingPool(poolId).where((FlowPolicy p) => p.id != policy?.id).map((FlowPolicy p) => p.name).join('、').isEmpty ? '暂无其他规则' : _profile.policiesUsingPool(poolId).where((FlowPolicy p) => p.id != policy?.id).map((FlowPolicy p) => p.name).join('、')}。改这里一起变。$selectedDefaultNote$cleanupNote',
                                'single' => '只走选中的一个节点，不建池。$cleanupNote',
                                _ => selectedDefaultNote,
                              },
                              style: AppText.of(context).caption(),
                            ),
                          ),
                          if (behaviour == 'proxy') ...<Widget>[
                            if (exitKind != 'single')
                              _switchRow(
                                title: '选节点 / 改池模式',
                                subtitle: '故障转移、负载均衡都在池模式里选。',
                                value: panelOpen,
                                onChanged: (bool v) => setSheetState(() {
                                  panelOpen = v;
                                  if (!v) resetToPoolMode();
                                }),
                              ),
                            if (panelOpen || exitKind == 'single') ...<Widget>[
                              if (pool?.isChain ?? false) ...<Widget>[
                                Text(
                                  '代理链以最后一跳为出口，改跳去代理页。',
                                  style: AppText.of(context).bodySmall(),
                                ),
                                if (pool?.includeReject ?? false)
                                  SpecialNodePickerRow(
                                    rowKey: const ValueKey<String>(
                                        'rule-editor-reject'),
                                    label: '拦截 REJECT',
                                    detail: '命中直接拒绝',
                                    picked:
                                        directPin && nodeId == kRejectMemberId,
                                    onTap: () => setSheetState(
                                        () => applyDirectPin(kRejectMemberId)),
                                  ),
                              ] else if (pool == null)
                                Text(
                                  '先选出口。',
                                  style: AppText.of(context).bodySmall(),
                                )
                              else
                                // The corresponding pool's standard
                                // expansion template, complete and
                                // unchanged in appearance (mode /
                                // edit / speed / enable-policy /
                                // members): only the write targets
                                // differ — mode / exclusion /
                                // enable-policy / pool-editor edits
                                // land on the exclusive-pool draft
                                // copy (saving updates the exclusive
                                // pool in place), while a member
                                // tap is a direct pin. No stored
                                // pool is written here.
                                Builder(
                                  builder: (BuildContext context) {
                                    final ExitPool draftBase =
                                        effectivePool ?? pool;
                                    final List<ExitNode> nodes = <ExitNode>[
                                      for (final ProxyNode n in _engine.nodes)
                                        exitNodeOf(
                                          n,
                                          sourceName:
                                              widget.sourceNameOf?.call(n) ??
                                                  (n.subscriptionId == null
                                                      ? '手动添加'
                                                      : '订阅节点'),
                                          latency: widget.controller
                                              ?.latencyOf(n.id),
                                        ),
                                    ];
                                    final int refCount = _profile.policies
                                        .where((p) => p.poolId == pool.id)
                                        .length;
                                    // group.mode carries the DRAFT
                                    // pool mode (or manual for a
                                    // direct pin); members come from
                                    // the draft pool definition.
                                    final ExitGroup group = exitGroupForPool(
                                      pool: draftBase,
                                      members: members,
                                      candidates:
                                          _engine.poolCandidates(draftBase),
                                      selectedNodeId: effectiveNodeId,
                                      ruleCount: refCount,
                                      // One enabled truth for this
                                      // rule: the panel switch and
                                      // the editor's bottom 启用
                                      // switch read/write the same
                                      // [enabled], never "any rule
                                      // bound to this pool".
                                      policiesEnabled: enabled,
                                      purpose: '策略出口池',
                                    ).copyWith(
                                      mode: poolModeLabelOf(selector),
                                    );
                                    return PoolExpansionPanel(
                                      key: ValueKey<String>(
                                          'rule-pool-panel-${pool.id}'),
                                      group: group,
                                      nodes: nodes,
                                      isPool: true,
                                      connected: _engine.connected,
                                      controller: widget.controller,
                                      engine: _engine,
                                      draftPool: draftBase,
                                      // 池模式 segment: a non-manual
                                      // mode edits the draft copy
                                      // (saving updates the exclusive
                                      // pool in place); manual is the
                                      // direct single-node pin
                                      // exception (no pool created).
                                      onDraftModeChanged:
                                          (SelectorType type, String? sel) =>
                                              setSheetState(() {
                                        if (exitKind == 'shared') {
                                          selector = type;
                                          directPin = false;
                                          nodeId = sel ?? nodeId;
                                          draftPool = draftBase.copyWith(
                                            selectorType: type,
                                            selectedNodeId: sel ?? nodeId,
                                            clearSelectedNodeId:
                                                (sel ?? nodeId) == null,
                                          );
                                          draftBasePoolId = pool.id;
                                          draftMembersEdited = true;
                                          exitTouched = true;
                                        } else if (type ==
                                            SelectorType.manual) {
                                          exitKind = 'single';
                                          applyDirectPin(sel ?? nodeId);
                                        } else {
                                          exitKind = 'dedicated';
                                          applyDraftMode(type);
                                          if (sel != null) nodeId = sel;
                                        }
                                      }),
                                      onDraftNodeExcludedChanged:
                                          (String id, bool excluded) =>
                                              setSheetState(() {
                                        final List<String> ids =
                                            List<String>.of(
                                                draftBase.excludedNodeIds);
                                        if (excluded) {
                                          if (!ids.contains(id)) ids.add(id);
                                        } else {
                                          ids.remove(id);
                                        }
                                        draftPool = draftBase.copyWith(
                                          excludedNodeIds: ids,
                                          clearSelectedNodeId: excluded &&
                                              draftBase.selectedNodeId == id,
                                        );
                                        draftBasePoolId = pool.id;
                                        draftMembersEdited = true;
                                        if (excluded &&
                                            directPin &&
                                            nodeId == id) {
                                          // The pinned node left the
                                          // draft members: the pin
                                          // cannot stand.
                                          directPin = false;
                                          if (exitKind == 'single') {
                                            exitKind = 'dedicated';
                                          }
                                          selector = draftPool!.selectorType;
                                          nodeId = draftPool!.selectedNodeId;
                                        }
                                      }),
                                      onDraftPoliciesEnabledChanged: (bool v) =>
                                          setSheetState(() => enabled = v),
                                      onEditPool: () async {
                                        // The unified pool editor,
                                        // seeded with the draft copy
                                        // (draft mode, or manual for a
                                        // direct pin); results return
                                        // to the draft only — no
                                        // upsert, no delete entry in
                                        // rule context.
                                        final PoolEditorResult? edited =
                                            await showPoolEditorSheet(
                                          context,
                                          nodes: <PoolEditorNode>[
                                            for (final ProxyNode n
                                                in _engine.nodes)
                                              if (n.isUsableExit)
                                                PoolEditorNode(
                                                  id: n.id,
                                                  name: n.name,
                                                  regionCode: (n.region ==
                                                              null ||
                                                          n.region!.isEmpty)
                                                      ? '--'
                                                      : n.region!.toUpperCase(),
                                                  protocolLabel:
                                                      protocolLabelOf(
                                                          n.protocol),
                                                  sourceName: widget
                                                          .sourceNameOf
                                                          ?.call(n) ??
                                                      (n.subscriptionId == null
                                                          ? '手动添加'
                                                          : '订阅节点'),
                                                  sourceId: n.subscriptionId ??
                                                      kManualSourceId,
                                                  protocolWire:
                                                      n.protocol.wireName,
                                                ),
                                          ],
                                          existing: draftBase.copyWith(
                                            selectorType: selector,
                                            selectedNodeId: nodeId,
                                            clearSelectedNodeId: nodeId == null,
                                          ),
                                          // Only the OTHER pools' names:
                                          // poolNameConflict already
                                          // reserves the built-in names
                                          // for every pool except the
                                          // one that owns the name, so
                                          // also listing them here made
                                          // a built-in pool (Proxy /
                                          // AI池 / …) conflict with its
                                          // own name and the editor
                                          // could never save a member
                                          // draft from a rule.
                                          otherPoolNames: <String>[
                                            for (final ExitPool p
                                                in _profile.pools)
                                              if (p.id != pool.id) p.name,
                                          ],
                                          allowDelete: false,
                                          globalProbeUrl:
                                              _engine.globalProbeUrl,
                                          probeUrlTester: (String url) =>
                                              _engine.probeUrlReachable(url,
                                                  poolId: pool.id),
                                          boundRuleCount: refCount,
                                          draftContext: true,
                                        );
                                        if (edited?.pool == null ||
                                            !context.mounted) {
                                          return;
                                        }
                                        // The pool editor sheet does
                                        // not carry customName /
                                        // showOnHome: the draft keeps
                                        // the base pool's own flags.
                                        final ExitPool resultPool =
                                            edited!.pool!.copyWith(
                                          showOnHome: draftBase.showOnHome,
                                          customName: draftBase.customName,
                                        );
                                        setSheetState(() {
                                          if (exitKind != 'shared' &&
                                              resultPool.name !=
                                                  draftBase.name) {
                                            dedicatedNameController.text =
                                                resultPool.name;
                                            dedicatedNameTouched = true;
                                          }
                                          if (resultPool.selectorType ==
                                              SelectorType.manual) {
                                            // 指定单个节点 in the editor
                                            // is a direct pin: member
                                            // edits still go to the
                                            // draft (at the selected
                                            // pool's mode), the pin
                                            // itself creates no pool.
                                            draftPool = resultPool.copyWith(
                                              selectorType: pool.selectorType,
                                              selectedNodeId:
                                                  pool.selectedNodeId,
                                              clearSelectedNodeId:
                                                  pool.selectedNodeId == null,
                                            );
                                            draftBasePoolId = pool.id;
                                            draftMembersEdited = true;
                                            exitKind = 'single';
                                            applyDirectPin(
                                                resultPool.selectedNodeId);
                                          } else {
                                            // Mode + members are the
                                            // exclusive-pool draft
                                            // definition as-is; saving
                                            // writes it into the
                                            // exclusive pool in place
                                            // (or clones the template
                                            // once when none exists).
                                            draftPool = resultPool;
                                            draftMembersEdited = true;
                                            selector = resultPool.selectorType;
                                            nodeId = resultPool.selectedNodeId;
                                            directPin = false;
                                            if (exitKind == 'single') {
                                              exitKind = 'dedicated';
                                            }
                                            draftBasePoolId = activePoolId();
                                          }
                                        });
                                      },
                                      onSpeedTestGroup: widget.controller ==
                                              null
                                          ? null
                                          : () => draftEdited()
                                              ? _speedTestDraftPool(
                                                  group, nodes)
                                              : _speedTestPool(group, nodes),
                                      speedTesting: _poolSpeedTesting,
                                      speedLabel:
                                          '测速中 $_poolSpeedDone/$_poolSpeedTotal',
                                      detourNameOf: (ExitNode n) {
                                        final ProxyNode? node = _nodeById(n.id);
                                        return node == null
                                            ? null
                                            : _selfFrontName(node);
                                      },
                                      selectionOverrideId: effectiveNodeId,
                                      // Single-node pin: direct,
                                      // never a pool creation or
                                      // rename.
                                      onSelectionOverride: (String id) =>
                                          setSheetState(() {
                                        if (exitKind == 'shared') {
                                          selector = SelectorType.manual;
                                          directPin = false;
                                          nodeId = id;
                                          draftPool = draftBase.copyWith(
                                            selectorType: SelectorType.manual,
                                            selectedNodeId: id,
                                          );
                                          draftBasePoolId = pool.id;
                                          draftMembersEdited = true;
                                          exitTouched = true;
                                        } else {
                                          exitKind = 'single';
                                          applyDirectPin(id);
                                        }
                                      }),
                                    );
                                  },
                                ),
                            ],
                            const SizedBox(height: AppSpacing.md),
                            // 链式多跳 shared editor (same component
                            // as the node upstream sheet): switch,
                            // path diagram, hop cards with the
                            // four choices each.
                            ChainHopsEditor(
                              key: ValueKey<String>(
                                  'rule-chain-editor-$frontNoticeVersion'),
                              enabled: chainOn,
                              onEnabledChanged: (bool v) =>
                                  setSheetState(() => chainOn = v),
                              hops: chainHops,
                              onHopsChanged: (List<ChainHop> hops) =>
                                  setSheetState(() => chainHops = hops),
                              // Hop pools are template pools (or
                              // this rule's own exclusive pool);
                              // another rule's exclusive pool is
                              // never offered as a hop. The exit's
                              // clone-source template goes last (see
                              // exitOriginPoolId) so first-usable
                              // preselection picks a real front pool
                              // first; it remains selectable by hand.
                              pools: <ExitPool>[
                                for (final ExitPool p in <String, ExitPool>{
                                  for (final ExitPool p in _profile.sharedPools)
                                    p.id: p,
                                  if (ownPool != null) ownPool.id: ownPool,
                                  for (final ExitPool p in _profile.pools)
                                    if (chainHops
                                        .any((ChainHop h) => h.poolId == p.id))
                                      p.id: p,
                                }.values)
                                  if (p.id != exitOriginPoolId) p,
                                for (final ExitPool p in _profile.sharedPools)
                                  if (p.id == exitOriginPoolId) p,
                              ],
                              membersOf: _engine.poolMembers,
                              nodes: _engine.nodes,
                              exitLabel: pool?.name ?? '未选出口',
                              exitPoolId: poolId,
                              selfFrontNames: selfFronts,
                              offSubtitle: selfFronts.isEmpty
                                  ? '关：本机直连出口节点。'
                                  : '关：节点自带前置（${selfFronts.join('、')}）照常生效。',
                              onCreatePool: _createPoolForFront,
                              controller: widget.controller,
                              sourceNameOf: widget.sourceNameOf,
                              latencyOf: (String id) =>
                                  widget.controller?.latencyOf(id),
                              detourNameOf: (String id) {
                                final ProxyNode? node = _nodeById(id);
                                return node == null
                                    ? null
                                    : _selfFrontName(node);
                              },
                              initialNotice: frontNotice,
                            ),
                          ],
                        ],
                        const SizedBox(height: AppSpacing.sm),
                        _dropdownField<String>(
                          label: '出口不可用时',
                          value: fallback,
                          options: <(String, String)>[
                            (
                              'global',
                              _profile.finalDirect
                                  ? '跟随全局兜底（默认出口 · 直连）'
                                  : '跟随全局兜底（默认出口 · '
                                      '${_profile.poolOrPreservedById(_profile.finalPoolId)?.name ?? '未设'}）'
                            ),
                            ('direct', '直连'),
                            if (fallback != 'global' &&
                                fallback != 'direct' &&
                                _profile.poolOrPreservedById(fallback) == null)
                              (fallback, '指定兜底池（已失效）'),
                            // Fallback pools are template pools
                            // (stashed presets included; picking
                            // one references it and it returns to
                            // the live list on save); another
                            // rule's exclusive pool is not offered
                            // (an already-stored one stays listed
                            // so it can be changed).
                            for (final ExitPool p in _profile.sharedPools)
                              (
                                p.id,
                                '出口池 · '
                                    '${_profile.isDefaultExitPool(p.id) ? '默认出口 · ' : ''}'
                                    '${p.name}'
                              ),
                            if (fallback != 'global' &&
                                fallback != 'direct' &&
                                _profile.poolById(fallback) != null &&
                                !_profile.sharedPools
                                    .any((ExitPool p) => p.id == fallback))
                              (
                                fallback,
                                '出口池 · '
                                    '${_profile.isDefaultExitPool(fallback) ? '默认出口 · ' : ''}'
                                    '${_profile.poolById(fallback)!.name}',
                              ),
                          ],
                          onChanged: (String v) =>
                              setSheetState(() => fallback = v),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          fallback == 'global'
                              ? '走全局兜底。'
                              : fallback == 'direct'
                                  ? '改直连。'
                                  : _profile.poolOrPreservedById(fallback) ==
                                          null
                                      ? '兜底已失效，会拒绝连接。'
                                      : '走所选兜底池，不可用就拒绝。',
                          style: AppText.of(context).caption(),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        _switchRow(
                          title: '启用',
                          subtitle: '只作用于本规则，与池面板「启用策略」是同一开关；关掉不匹配',
                          value: enabled,
                          onChanged: (bool v) =>
                              setSheetState(() => enabled = v),
                        ),
                        _switchRow(
                          title: '记录命中',
                          subtitle: '统计这条的连接和流量',
                          value: logHits,
                          onChanged: (bool v) =>
                              setSheetState(() => logHits = v),
                        ),
                        if (error != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            error!,
                            style: AppText.of(context)
                                .caption()
                                .copyWith(color: context.palette.danger),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: <Widget>[
                            if (policy != null)
                              TextButton(
                                onPressed: () {
                                  final FlowPolicy? copy =
                                      _engine.duplicatePolicy(policy.id);
                                  showSkySnackBar(
                                    context,
                                    copy == null
                                        ? '克隆失败'
                                        : '已克隆整条规则「${copy.name}」',
                                  );
                                  Navigator.of(context).pop();
                                },
                                child: const Text('克隆整条'),
                              ),
                            if (policy != null)
                              TextButton(
                                onPressed: () async {
                                  if (await _confirmDelete(
                                    title:
                                        context.pick('删除流策略', 'Delete policy'),
                                    body: context.pick(
                                      '「${policy.name}」将被删除，删除后可撤销。',
                                      '"${policy.name}" will be deleted. You can undo right after.',
                                    ),
                                  )) {
                                    if (context.mounted) {
                                      Navigator.of(context).pop('delete');
                                    }
                                  }
                                },
                                style: TextButton.styleFrom(
                                  foregroundColor: context.palette.danger,
                                ),
                                child: const Text('删除这条策略'),
                              ),
                            const Spacer(),
                            TextButton(
                              onPressed: () => _cancelSheet(context, dirty),
                              child: Text(context.tr('取消')),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            _primaryButton('保存', () async {
                              if (nameController.text.trim().isEmpty) {
                                setSheetState(() => error = '请填写策略名称');
                                return;
                              }
                              final bool anyCondition = conditionRows.any(
                                      (ConditionRow r) =>
                                          r.$2.text.trim().isNotEmpty) ||
                                  hiddenConditions.isNotEmpty;
                              if (!anyCondition &&
                                  !(policy?.flowClass.isCatchAll ?? false)) {
                                setSheetState(() => error = '请至少填写一条匹配条件');
                                return;
                              }
                              final String? invalid =
                                  invalidCondition(conditionRows);
                              if (invalid != null) {
                                setSheetState(() => error = invalid);
                                return;
                              }
                              if (behaviour == 'proxy' &&
                                  exitKind == 'shared' &&
                                  poolId.isEmpty) {
                                setSheetState(() => error = '先选出口');
                                return;
                              }
                              final bool routeBehaviour = behaviour == 'proxy';
                              if (routeBehaviour && chainOn) {
                                final String? chainError = chainHopsError(
                                  chainHops,
                                  pools: _profile.sharedPools,
                                  exitPoolId: poolId,
                                  membersOf: _engine.poolMembers,
                                  nodeById: _nodeById,
                                  nodeCandidates:
                                      chainNodeCandidates(_engine.nodes),
                                );
                                if (chainError != null) {
                                  setSheetState(() => error = chainError);
                                  return;
                                }
                              }
                              // No save-time dialog and no rename
                              // interception: saving clones the
                              // selected template pool once or
                              // updates the exclusive pool in
                              // place, per the draft state.
                              if (context.mounted) {
                                Navigator.of(context).pop('save');
                              }
                            }),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
    final String name = nameController.text.trim();
    final List<(String, String)> conditionValues = <(String, String)>[
      ...conditionRows
          .map(((String, TextEditingController) r) => (r.$1, r.$2.text)),
      ...hiddenConditions,
    ];
    Future<void>.delayed(AppMotion.feedbackDelay, () {
      nameController.dispose();
      dedicatedNameController.dispose();
      for (final ConditionRow r in conditionRows) {
        r.$2.dispose();
      }
    });
    if (result == null || !mounted) return;
    if (result == 'pools') {
      _goTo('出口池');
      return;
    }
    if (result == 'delete' && policy != null) {
      final int index = _profile.policies.indexWhere((p) => p.id == policy.id);
      // Deletion itself is the engine's job (it owns removing
      // the rule's exclusive pool with it); the UI only keeps
      // an undo snapshot so undo can restore rule + exclusive
      // pool together if the engine removed both.
      final ExitPool? ownSnapshot = ownPool;
      _engine.deletePolicy(policy.id);
      _showUndoSnackBar('流策略「${policy.name}」已删除', () {
        if (_profile.policies.any((p) => p.id == policy.id)) return;
        final List<FlowPolicy> policies =
            List<FlowPolicy>.of(_profile.policies);
        policies.insert(index.clamp(0, policies.length), policy);
        _engine.applyProfile(_profile.copyWith(
          policies: policies,
          pools:
              ownSnapshot != null && _profile.poolById(ownSnapshot.id) == null
                  ? <ExitPool>[..._profile.pools, ownSnapshot]
                  : _profile.pools,
        ));
      });
      return;
    }
    if (result != 'save') return;

    final FlowClass flowClass = classFromConditions(
      policy?.flowClass.id ?? 'class-${DateTime.now().millisecondsSinceEpoch}',
      name,
      logic,
      conditionValues,
      conditionBase,
      invert: invert,
    );
    final FlowAction action = switch (behaviour) {
      'direct' => const FlowAction.direct(),
      'block' => const FlowAction.reject(),
      'dns' => const FlowAction.dns(),
      _ => const FlowAction.route(),
    };
    final bool routeBehaviour = behaviour == 'proxy';
    // A dangling bound exit the user did not replace stays
    // dangling on save (poolId preserved below) instead of
    // silently becoming the fallback / a fresh all-nodes pool.
    // Only an explicit 专属出口 choice over it creates the
    // synthetic dedicated draft.
    final ExitPool? storedPool = syntheticDedicated() ||
            (exitKind == 'dedicated' &&
                ownPool == null &&
                boundPool == null &&
                policy != null &&
                exitTouched)
        ? ExitPool(
            id: '__new_exit__',
            name: dedicatedNameController.text.trim(),
            includeAll: true,
            selectorType: SelectorType.auto,
          )
        : _profile.poolOrPreservedById(poolId);
    ExitPool? pool = storedPool;
    ExitPool? clonedPool;
    ExitPool? updatedOwnPool;
    ExitPool? updatedSharedPool;
    // Pre-generate the rule id so a cloned exclusive pool can
    // carry it as originRuleId （代理页折叠区标注来源规则）.
    final String savedPolicyId =
        policy?.id ?? 'pol-${DateTime.now().millisecondsSinceEpoch}';
    // Exclusive-pool save (final model, no interception, no
    // definition comparison, no reuse):
    //  - Pool mode, rule has an exclusive pool: the draft
    //    (or the explicitly re-picked template definition)
    //    is written into that pool in place — same id, so
    //    switching mode / members / pin never adds a pool.
    //  - Pool mode, no exclusive pool yet (new rule, stock
    //    pin switched to a pool mode, stock rule not yet
    //    migrated): clone the selected template pool once
    //    (named after the rule, suffix on collision;
    //    membership / mode / parameters / pin copied in
    //    full, sourceSubscriptionId not copied) and bind the
    //    clone. The template pool is never written.
    //  - Direct single-node pin: a pure pin creates no pool
    //    and preserves the current bound pool reference
    //    exactly (shared / template / exclusive / dangling /
    //    pool-less), never rebinding to a residual exclusive
    //    pool — unless the pin is an exit-attribute change
    //    （专属/共用 → 固定单节点）, where the old binding is
    //    dropped and the old exclusive pool auto-cleaned
    //    below instead of lingering as residue. Member edits
    //    made while pinning are preserved
    //    too: written into the exclusive pool in place when
    //    one exists, or cloned once into a new exclusive
    //    pool that the pin then references, so the draft is
    //    not lost and the original shared / template pool is
    //    not rewritten.
    //  - Non-route behaviours keep the current bound pool
    //    reference untouched when nothing changed; switching
    //    代理 → 直连/拦截 is an exit-attribute change and
    //    drops the binding + cleans the old exclusive pool.
    //  - Switching 专属 → 共用 likewise auto-cleans the old
    //    exclusive pool. A pool the default exit / fallback /
    //    hops / another rule / stashed wiring still references
    //    is always kept (and labelled 默认出口 where it is
    //    the default), never dangled.
    // The exclusive pool is named after the rule: renaming
    // the rule renames its pool on save (suffix on collision,
    // no dialog, no interception). Own current name excluded
    // from the collision check so an unchanged name stays.
    final String dedicatedDesiredName = !dedicatedNameTouched
        ? (ownPool?.customName == true &&
                (boundIsOwnPool || exitKind == 'dedicated')
            ? ownPool!.name
            : name)
        : dedicatedNameController.text.trim().isEmpty
            ? name
            : dedicatedNameController.text.trim();
    final bool dedicatedCustomName =
        (exitKind == 'dedicated' || dedicatedNameTouched) &&
            dedicatedDesiredName != name;
    final String? syncedOwnName = ownPool == null
        ? null
        : exitKind == 'dedicated' && routeBehaviour
            ? autoRulePoolName(
                ruleName: dedicatedDesiredName,
                existingNames: <String>[
                  for (final ExitPool p in _profile.pools)
                    if (p.id != ownPool.id) p.name,
                ],
              )
            : ownPool.name;
    if (routeBehaviour && storedPool != null) {
      final bool draftForSelected = draftPool != null &&
          (draftBasePoolId == activePoolId() || draftMembersEdited);
      ExitPool cloneOnce(ExitPool source) {
        String newId = 'pool-${DateTime.now().millisecondsSinceEpoch}';
        int suffix = 2;
        while (_profile.poolById(newId) != null) {
          newId = 'pool-${DateTime.now().millisecondsSinceEpoch}-${suffix++}';
        }
        return exitPoolWithNewIdentity(
          source,
          id: newId,
          name: autoRulePoolName(
            ruleName: dedicatedDesiredName,
            existingNames: <String>[
              for (final ExitPool p in _profile.pools) p.name,
            ],
          ),
          originRuleId: savedPolicyId,
          originPoolId: source.id == '__new_exit__' ? null : source.id,
          showOnHome: source.showOnHome,
          customName: dedicatedCustomName,
        );
      }

      if (exitKind == 'shared') {
        directPin = false;
        final ExitPool draftBase = draftForSelected
            ? draftPool!
            : storedPool.copyWith(selectorType: selector);
        // The shared pool keeps its identity and its own
        // customName / showOnHome flags; only the edited
        // definition (members / mode / pin / name) is written.
        final ExitPool base =
            draftBase.copyWithIdentity(id: storedPool.id).copyWith(
                  showOnHome: storedPool.showOnHome,
                  customName: storedPool.customName,
                );
        // Picking another rule's dedicated pool (shown only via
        // 显示专属池) converts it to a shared pool.
        pool = base.isDedicatedPool
            ? base.copyWith(
                clearOriginRuleId: true,
                generatedByRule: false,
                clearSourceTemplateId: true,
              )
            : base;
        updatedSharedPool = pool;
      } else if (directPin) {
        if (draftMembersEdited && draftPool != null) {
          // Member draft + single-node pin: preserve both.
          // The draft lands in this rule's exclusive pool
          // (in place, or cloned once) and the pin references
          // that pool; the bound shared / template pool the
          // draft was edited from stays untouched.
          final ExitPool source = draftPool!;
          if (ownPool != null) {
            updatedOwnPool = exitPoolWithNewIdentity(
              source,
              id: ownPool.id,
              name: ownPool.name,
              originRuleId: savedPolicyId,
              originPoolId:
                  source.id == ownPool.id || source.id == '__new_exit__'
                      ? ownPool.originPoolId
                      : source.id,
              showOnHome: ownPool.showOnHome,
              customName: ownPool.customName,
            );
            pool = updatedOwnPool;
          } else {
            clonedPool = cloneOnce(source);
            pool = clonedPool;
          }
        } else if (policy == null || policy.poolId == null) {
          // Pure pin with no stored reference: pool-less,
          // unless the user explicitly picked a shared pool
          // first — that picked reference is kept.
          pool = explicitPoolPick ? storedPool : null;
        } else {
          // Pure pin: preserve the current bound reference
          // exactly. A residual exclusive pool is not
          // substituted for a bound shared / template pool.
          pool = poolId == policy.poolId ? boundPool : storedPool;
        }
      } else {
        final ExitPool source = draftForSelected
            ? draftPool!
            : storedPool.copyWith(selectorType: selector);
        if (ownPool != null) {
          updatedOwnPool = exitPoolWithNewIdentity(
            source,
            id: ownPool.id,
            name: syncedOwnName!,
            originRuleId: savedPolicyId,
            originPoolId: source.id == ownPool.id || source.id == '__new_exit__'
                ? ownPool.originPoolId
                : source.id,
            showOnHome: ownPool.showOnHome,
            customName: dedicatedCustomName,
          );
          pool = updatedOwnPool;
        } else {
          clonedPool = cloneOnce(source);
          pool = clonedPool;
        }
      }
    } else {
      // Non-route behaviour, or a dangling bound exit the user
      // did not replace: keep the current bound reference
      // (possibly null / dangling, preserved below) and leave
      // any residual exclusive pool untouched.
      pool = boundPool;
    }
    // Existing direct pin with no bound pool and no explicit
    // pool pick / member draft: keep it pool-less exactly as
    // stored instead of silently binding the preselected
    // candidate pool.
    final bool keepPoolLessPin = directPin &&
        policy != null &&
        policy.poolId == null &&
        !explicitPoolPick &&
        !draftMembersEdited;
    if (keepPoolLessPin) pool = null;
    final List<ProxyNode> members =
        pool == null ? <ProxyNode>[] : _engine.poolMembers(pool);
    if (pool != null && pool.isChain && nodeId != kRejectMemberId) {
      // A node/direct pin on a chain pool is inert (last hop is
      // the exit); do not store a fake specification. REJECT
      // is the one pin that truly applies to a chain exit.
      directPin = false;
      selector = pool.selectorType;
      nodeId = pool.selectedNodeId;
    }
    if (!directPin && pool != null) {
      selector = pool.selectorType;
      nodeId = pool.selectedNodeId;
    }
    final String? pickedNodeId = directPin && !exitTouched
        ? nodeId
        : (nodeId == kDirectMemberId && (pool?.includeDirect ?? false)) ||
                nodeId == kRejectMemberId ||
                (members.any((ProxyNode n) => n.id == nodeId) ||
                    (directPin &&
                        _engine.nodes.any((ProxyNode n) => n.id == nodeId)))
            ? nodeId
            : (members.isEmpty ? null : members.first.id);
    // 改出口属性无残留：非代理处置、或纯单节点 pin（无成员
    // 草稿 holder）不再保留旧出口绑定；旧专属池在下面落盘
    // 前自动清理。没改属性时旧口径不变（纯 pin 保留引用、
    // 失效绑定原样保留）。
    final bool exitChanged = exitAttributeChanged();
    final bool dropRetainedRef = exitChanged &&
        (!routeBehaviour ||
            (exitKind == 'single' &&
                directPin &&
                clonedPool == null &&
                updatedOwnPool == null));
    final bool savedSharedExit = !routeBehaviour || dropRetainedRef
        ? false
        : (exitKind == 'shared' && !directPin) ||
            (directPin &&
                clonedPool == null &&
                updatedOwnPool == null &&
                policy?.sharedExit == true &&
                pool?.id == policy?.poolId);
    final FlowPolicy saved = FlowPolicy(
      id: savedPolicyId,
      name: name,
      flowClass: flowClass,
      action: action,
      // The bound reference is preserved exactly when no new
      // pool took over: a pure pin keeps pointing at its
      // bound pool, and a dangling bound id the user did not
      // replace is kept instead of being silently dropped or
      // swapped for the fallback. An exit-attribute change
      // is the exception: the old reference is dropped.
      poolId: dropRetainedRef
          ? null
          : pool?.id ??
              (policy != null && poolId == policy.poolId
                  ? policy.poolId
                  : null),
      selectorType: directPin ? SelectorType.manual : SelectorType.auto,
      selectedNodeId: directPin ? pickedNodeId : null,
      enabled: enabled,
      priority: policy?.priority ?? 0,
      // Chain hops only apply to route rules; other behaviours
      // store no chain, as before.
      chainHops: action.type == FlowActionType.route && chainOn
          ? chainHops
          : const <ChainHop>[],
      logHits: logHits,
      // 出口不可用时兜底只对代理规则有意义；改成直连/拦截
      // 时一并清掉，不残留旧兜底指向。
      fallbackPoolId: exitChanged && !routeBehaviour
          ? null
          : fallback == 'global' || fallback == 'direct'
              ? null
              : fallback,
      fallbackDirect:
          exitChanged && !routeBehaviour ? false : fallback == 'direct',
      sourceTemplateId: policy?.sourceTemplateId,
      sourceModified: policy?.sourceModified ?? false,
      sharedExit: savedSharedExit,
    );
    if (routeBehaviour &&
        exitKind == 'dedicated' &&
        boundIsOwnPool &&
        updatedOwnPool == null &&
        clonedPool == null &&
        syncedOwnName != ownPool.name) {
      updatedOwnPool = ownPool.copyWith(
          name: syncedOwnName, customName: dedicatedCustomName);
    }
    final List<FlowPolicy> policies = <FlowPolicy>[
      for (final FlowPolicy p in _profile.policies)
        if (exitKind == 'shared' &&
            updatedSharedPool != null &&
            p.poolId == updatedSharedPool.id &&
            p.id != savedPolicyId)
          p.copyWith(sharedExit: true)
        else
          p,
    ];
    if (policy == null) {
      // Exactly where the user chose in the editor; no guessing.
      policies.insert(newRulePlacementIndex(policies, placement), saved);
    } else {
      final int index = policies.indexWhere((p) => p.id == policy.id);
      if (index < 0) return;
      policies[index] = saved;
    }
    RoutingProfile candidate = _profile.copyWith(
      policies: policies,
      pools: <ExitPool>[
        for (final ExitPool p in _profile.pools)
          if (updatedOwnPool != null && p.id == updatedOwnPool.id)
            updatedOwnPool
          else if (updatedSharedPool != null && p.id == updatedSharedPool.id)
            updatedSharedPool
          else
            p,
        if (clonedPool != null) clonedPool,
        if (updatedSharedPool != null &&
            _profile.poolById(updatedSharedPool.id) == null)
          updatedSharedPool,
      ],
    );
    // 改出口属性：旧专属池自动清理。没改属性的保存不碰
    // 残留专属池（它等用户明确切回专属出口时复用）；清理
    // 时被默认出口 / 兜底 / 跳 / 其他规则 / 暂存接线引用
    // 的池保留，不制造悬空引用。成员草稿 holder 与新绑定
    // 的专属池是当前出口，keepPoolId 保住。
    bool cleanedOldPool = false;
    if (exitChanged) {
      final RoutingProfile pruned = pruneDedicatedPoolResidue(
        candidate,
        savedPolicyId,
        keepPoolId: saved.poolId,
      );
      cleanedOldPool = pruned.pools.length < candidate.pools.length;
      candidate = pruned;
    }
    _engine.applyProfile(candidate);
    // Visual order is the match order: renumber priorities to match.
    _applyPolicyOrder(_profile.policies);
    showSkySnackBar(
      context,
      selector == SelectorType.manual && pickedNodeId == null
          ? '规则已保存，导入节点后再选'
          : cleanedOldPool
              ? '规则已保存，旧专属池已自动清理'
              : '规则已保存',
    );
  }

  /// Create / edit an exit pool through the unified editor shared
  /// with 代理 → 分组 (same sheet, same [ExitPool] model, every
  /// node individually selectable). Always prefill from the stored
  /// model, never from view state.
  Future<void> _editPool(_Pool? pool) async {
    final ExitPool? model =
        pool == null ? null : _profile.poolOrPreservedById(pool.id);
    final bool stashedTemplate =
        model != null && _profile.isPreservedTemplatePool(model.id);
    final PoolEditorResult? result = await showPoolEditorSheet(
      context,
      nodes: <PoolEditorNode>[
        for (final ProxyNode n in _engine.nodes)
          if (n.isUsableExit)
            PoolEditorNode(
              id: n.id,
              name: n.name,
              regionCode: (n.region == null || n.region!.isEmpty)
                  ? '--'
                  : n.region!.toUpperCase(),
              protocolLabel: protocolLabelOf(n.protocol),
              sourceName: widget.sourceNameOf?.call(n) ??
                  (n.subscriptionId == null ? '手动添加' : '订阅节点'),
              sourceId: n.subscriptionId ?? kManualSourceId,
              protocolWire: n.protocol.wireName,
            ),
      ],
      existing: model,
      otherPoolNames: <String>[
        for (final ExitPool p in _profile.pools)
          if (p.id != model?.id) p.name,
        for (final ExitPool p in _profile.preservedBuiltinPools.values)
          if (p.id != model?.id && _profile.poolById(p.id) == null) p.name,
      ],
      globalProbeUrl: _engine.globalProbeUrl,
      probeUrlTester: (String url) =>
          _engine.probeUrlReachable(url, poolId: model?.id),
      boundRuleCount: model == null
          ? null
          : _profile.policies.where((p) => p.poolId == model.id).length,
    );
    if (result == null || !mounted) return;
    if (result.deleteRequested) {
      // The editor sheet already confirmed the delete; deleting
      // lives only there (one entry, one confirmation, undoable).
      if (!mounted || model == null) return;
      if (!_engine.deletePool(model.id)) {
        final int refs =
            _profile.policies.where((p) => p.poolId == model.id).length;
        showSkySnackBar(
          context,
          '「${model.name}」被 $refs 条流策略引用，先解绑再删除',
        );
        return;
      }
      _showUndoSnackBar(
        context.pick('出口池「${model.name}」已删除', 'Deleted pool "${model.name}"'),
        () {
          if (_profile.poolOrPreservedById(model.id) != null) return;
          // Undo restores a stashed template to the stash, not
          // into the live list.
          if (stashedTemplate) {
            _engine.applyProfile(_profile.copyWith(
              preservedBuiltinPools: <String, ExitPool>{
                ..._profile.preservedBuiltinPools,
                model.id: model,
              },
            ));
          } else {
            _engine.upsertPool(model);
          }
        },
      );
      return;
    }
    // The editor sheet does not carry customName / showOnHome;
    // an edit must neither silently re-show a pool the user
    // hid from home nor drop its custom-name marker. A
    // stashed template saves back into the stash.
    final ExitPool saved = model == null
        ? result.pool!
        : result.pool!.copyWith(
            showOnHome: model.showOnHome,
            customName: model.customName,
          );
    // Renaming a built-in template pool or a rule's dedicated
    // pool does not rename the original in place: it copies.
    // The rule table gains a new rule carrying the new name
    // (conditions copied from the owning / bound rule) and
    // the proxy pools gain its new exclusive pool with the
    // edited definition; the original rule and pool — live or
    // stashed — stay exactly as they were. Saving without a
    // rename edits the original pool in place, as does
    // renaming an ordinary shared pool.
    final bool renamed =
        model != null && saved.name.trim() != model.name.trim();
    if (model != null &&
        renamed &&
        (model.isBuiltinTemplatePool ||
            model.isDedicatedPool ||
            model.isTemplateSourced)) {
      final int stamp = DateTime.now().millisecondsSinceEpoch;
      String newRuleId = 'pol-$stamp';
      int ruleSuffix = 2;
      while (_profile.policies.any((FlowPolicy p) => p.id == newRuleId)) {
        newRuleId = 'pol-$stamp-${ruleSuffix++}';
      }
      String newPoolId = 'pool-$stamp';
      int poolSuffix = 2;
      while (_profile.poolOrPreservedById(newPoolId) != null) {
        newPoolId = 'pool-$stamp-${poolSuffix++}';
      }
      // Copy-add: the new rule/pool are the user's own, so
      // template/subscription markers do not carry over.
      final ExitPool copiedPool = exitPoolWithNewIdentity(
        saved,
        id: newPoolId,
        name: saved.name.trim(),
        originRuleId: newRuleId,
        originPoolId: model.id,
        showOnHome: model.showOnHome,
        customName: model.customName,
      ).copyWith(
        clearSourceTemplateId: true,
        clearSourceSubscriptionId: true,
      );
      FlowPolicy? sourceRule;
      for (final FlowPolicy p in _profile.policies) {
        if (p.id == model.originRuleId) sourceRule = p;
      }
      if (sourceRule == null) {
        final List<FlowPolicy> bound = <FlowPolicy>[
          for (final FlowPolicy p in _profile.policies)
            if (p.poolId == model.id) p,
        ]..sort((FlowPolicy a, FlowPolicy b) =>
            (a.enabled ? 0 : 1) - (b.enabled ? 0 : 1));
        sourceRule = bound.firstOrNull;
      }
      final String newClassId = 'class-$stamp';
      final FlowPolicy copiedRule = sourceRule == null
          ? FlowPolicy(
              id: newRuleId,
              name: copiedPool.name,
              flowClass: FlowClass(id: newClassId, name: copiedPool.name),
              poolId: copiedPool.id,
              // No source rule to copy conditions from: start
              // disabled so an empty catch-all cannot hijack
              // traffic before the user fills conditions in.
              enabled: false,
            )
          : FlowPolicy(
              id: newRuleId,
              name: copiedPool.name,
              flowClass: sourceRule.flowClass.copyWith(
                id: newClassId,
                name: copiedPool.name,
                domains: List<String>.of(sourceRule.flowClass.domains),
                domainSuffixes:
                    List<String>.of(sourceRule.flowClass.domainSuffixes),
                domainKeywords:
                    List<String>.of(sourceRule.flowClass.domainKeywords),
                domainRegexes:
                    List<String>.of(sourceRule.flowClass.domainRegexes),
                ipCidrs: List<String>.of(sourceRule.flowClass.ipCidrs),
                ports: List<int>.of(sourceRule.flowClass.ports),
                portRanges: List<String>.of(sourceRule.flowClass.portRanges),
                processNames:
                    List<String>.of(sourceRule.flowClass.processNames),
                processPaths:
                    List<String>.of(sourceRule.flowClass.processPaths),
                packageNames:
                    List<String>.of(sourceRule.flowClass.packageNames),
                protocols: List<String>.of(sourceRule.flowClass.protocols),
                networks: List<String>.of(sourceRule.flowClass.networks),
                ruleSetTags: List<String>.of(sourceRule.flowClass.ruleSetTags),
                wifiSsids: List<String>.of(sourceRule.flowClass.wifiSsids),
                sourceIpCidrs:
                    List<String>.of(sourceRule.flowClass.sourceIpCidrs),
                sourcePorts: List<int>.of(sourceRule.flowClass.sourcePorts),
              ),
              action: const FlowAction.route(),
              poolId: copiedPool.id,
              enabled: sourceRule.enabled,
              priority: sourceRule.priority,
              chainHops: List<ChainHop>.of(sourceRule.chainHops),
              logHits: sourceRule.logHits,
              fallbackPoolId: sourceRule.fallbackPoolId,
              fallbackDirect: sourceRule.fallbackDirect,
            );
      final List<FlowPolicy> policies = List<FlowPolicy>.of(_profile.policies);
      final int sourceIndex = sourceRule == null
          ? -1
          : policies.indexWhere((FlowPolicy p) => p.id == sourceRule!.id);
      policies.insert(
        sourceIndex >= 0
            ? sourceIndex + 1
            : newRulePlacementIndex(policies, NewRulePlacement.end),
        copiedRule,
      );
      _engine.applyProfile(_profile.copyWith(
        policies: policies,
        pools: <ExitPool>[..._profile.pools, copiedPool],
      ));
      _applyPolicyOrder(_profile.policies);
      final int members = _engine.poolMembers(copiedPool).length;
      showSkySnackBar(
        context,
        '已复制新增规则「${copiedRule.name}」和专属池「${copiedPool.name}」'
        '（$members 个成员）；原「${model.name}」保持不变',
      );
      return;
    }
    if (stashedTemplate) {
      _engine.applyProfile(_profile.copyWith(
        preservedBuiltinPools: <String, ExitPool>{
          ..._profile.preservedBuiltinPools,
          saved.id: saved,
        },
      ));
    } else {
      _engine.upsertPool(saved);
    }
    final int members = _engine.poolMembers(saved).length;
    showSkySnackBar(
      context,
      poolIsRuleExclusive(saved)
          ? '专属池「${saved.name}」已保存（$members 个成员）；'
              '只影响这条规则'
          : '共用出口「${saved.name}」已保存（$members 个成员），共用它的规则一起变',
    );
  }

  Widget _sourceCard(String source, String label) {
    // Single-select: the first enabled source is the selected one
    // (legacy multi-source profiles show their primary; tapping
    // any card collapses to exactly that source).
    final bool enabled = _profile.enabledRulesetSources.isNotEmpty &&
        _profile.enabledRulesetSources.first == source;
    final ({int selected, int total}) selection =
        _engine.sourceSelection(source);
    final bool partial = enabled &&
        selection.selected > 0 &&
        selection.selected < selection.total;
    final DateTime? updated = _engine.sourceUpdatedAt(source);
    return Material(
      color: enabled
          ? context.palette.primarySolid.withValues(alpha: 0.08)
          : context.palette.surfaceMuted.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: InkWell(
        onTap: enabled || _engine.rulesetUpdating
            ? null
            : () => _selectSource(source),
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: Container(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg, AppSpacing.s14, AppSpacing.md, AppSpacing.s14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            border: Border.all(
              color: enabled
                  ? context.palette.primarySolid
                  : context.palette.border,
              width: enabled ? 1.6 : 1,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                enabled
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 22,
                color: enabled
                    ? context.palette.primarySolid
                    : context.palette.textSecondary,
              ),
              const SizedBox(width: AppSpacing.s10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: AppSpacing.s6,
                      runSpacing: AppSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(label,
                            style: AppText.of(context)
                                .body()
                                .copyWith(fontWeight: FontWeight.w700)),
                        if (source == RulesetSource.sagernet)
                          const TagChip(label: '★ 推荐'),
                        if (enabled)
                          Text(
                            '使用中',
                            style: AppText.of(context)
                                .bodySmall(context.palette.primarySolid)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.s3),
                    Text(
                      '${rulesetSourceInfo[source] ?? ''}\n'
                      '下属规则已选 ${selection.selected}/${selection.total}'
                      '${partial ? '（部分选中）' : ''} · '
                      '${updated == null ? '未更新' : '更新于 ${updated.month}/${updated.day}'}',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '单独更新此来源',
                onPressed: !enabled || _engine.rulesetUpdating
                    ? null
                    : () async {
                        final String message = await _engine.updateRuleSets(
                            force: true, sourceId: source);
                        if (mounted) showSkySnackBar(context, message);
                      },
                icon: const Icon(Icons.refresh, size: 18),
                color: context.palette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _selectSource(String source) async {
    final String message = await _engine.switchRulesetSource(source);
    if (mounted) showSkySnackBar(context, message);
  }

  /// One library entry. Tapping selects it (single-select against
  /// built-ins and other custom entries); tapping the in-use card
  /// opens the editor instead of doing nothing. Edit / copy /
  /// delete / refresh stay reachable in both states.
  Widget _customSourceCard(CustomRulesetSource source) {
    final bool enabled = _engine.isActiveRulesetSource(source.id);
    final ({int selected, int total}) selection =
        _engine.sourceSelection(source.id);
    final bool partial = enabled &&
        selection.selected > 0 &&
        selection.selected < selection.total;
    final DateTime? updated = _engine.sourceUpdatedAt(source.id);
    final String host = customRulesetTemplateHost(source.urlTemplate);
    Widget action({
      required IconData icon,
      required String label,
      required VoidCallback? onPressed,
      bool danger = false,
    }) {
      return TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor:
              danger ? context.palette.danger : context.palette.textSecondary,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          minimumSize: const Size(0, 36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
    }

    return Material(
      color: enabled
          ? context.palette.primarySolid.withValues(alpha: 0.08)
          : context.palette.surfaceMuted.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: InkWell(
        onTap: _engine.rulesetUpdating && !enabled
            ? null
            : () {
                if (enabled) {
                  _showCustomSourceEditor(existing: source);
                } else {
                  _selectSource(source.id);
                }
              },
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: Container(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg, AppSpacing.s14, AppSpacing.md, AppSpacing.sm),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.innerCard),
            border: Border.all(
              color: enabled
                  ? context.palette.primarySolid
                  : context.palette.border,
              width: enabled ? 1.6 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    enabled
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 22,
                    color: enabled
                        ? context.palette.primarySolid
                        : context.palette.textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.s10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: AppSpacing.s6,
                          runSpacing: AppSpacing.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            Text(
                              source.name,
                              style: AppText.of(context)
                                  .body()
                                  .copyWith(fontWeight: FontWeight.w700),
                            ),
                            if (enabled)
                              Text(
                                '使用中',
                                style: AppText.of(context)
                                    .bodySmall(context.palette.primarySolid)
                                    .copyWith(fontWeight: FontWeight.w700),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.s3),
                        Text(
                          '${host.isEmpty ? '域名无法解析' : host}\n'
                          '下属规则已选 ${selection.selected}/${selection.total}'
                          '${partial ? '（部分选中）' : ''} · '
                          '${updated == null ? '未更新' : '更新于 ${updated.month}/${updated.day}'}',
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                children: <Widget>[
                  action(
                    icon: Icons.edit_outlined,
                    label: '编辑',
                    onPressed: () => _showCustomSourceEditor(existing: source),
                  ),
                  action(
                    icon: Icons.copy_outlined,
                    label: '复制',
                    onPressed: () async {
                      final CustomRulesetSourceResult result =
                          await _engine.copyCustomRulesetSource(source.id);
                      if (mounted) showSkySnackBar(context, result.message);
                    },
                  ),
                  action(
                    icon: Icons.refresh,
                    label: '刷新',
                    onPressed: _engine.rulesetUpdating
                        ? null
                        : () async {
                            final CustomRulesetSourceResult result =
                                await _engine
                                    .refreshCustomRulesetSource(source.id);
                            if (mounted) {
                              showSkySnackBar(context, result.message);
                            }
                          },
                  ),
                  action(
                    icon: Icons.delete_outline,
                    label: '删除',
                    danger: true,
                    onPressed: _engine.rulesetUpdating
                        ? null
                        : () => _deleteCustomSource(source),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _deleteCustomSource(CustomRulesetSource source) async {
    final bool inUse = _profile.enabledRulesetSources.contains(source.id);
    final bool confirmed = await _confirmDelete(
      title: '删除自定义来源',
      body: inUse
          ? '「${source.name}」正在使用中。删除前会先切换到 SagerNet '
              '官方并下载校验，成功后才删除；切换失败则保留该来源。'
          : '「${source.name}」将从我的自定义来源中删除。',
    );
    if (!confirmed || !mounted) return;
    final CustomRulesetSourceResult result =
        await _engine.deleteCustomRulesetSource(source.id);
    if (mounted) showSkySnackBar(context, result.message);
  }

  /// Add/edit drawer for one library entry: name + URL template
  /// with placeholder insertion and live expansion preview. Save
  /// failures (validation, in-use template download) keep the
  /// drawer open with the reason inline; nothing is committed.
  Future<void> _showCustomSourceEditor({
    CustomRulesetSource? existing,
  }) async {
    final TextEditingController nameController =
        TextEditingController(text: existing?.name ?? '');
    final TextEditingController templateController =
        TextEditingController(text: existing?.urlTemplate ?? '');
    bool saving = false;
    String? saveError;
    bool dirty() =>
        nameController.text != (existing?.name ?? '') ||
        templateController.text != (existing?.urlTemplate ?? '');
    final bool inUse = existing != null &&
        _profile.enabledRulesetSources.contains(existing.id);
    final String? message = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => !saving && dirty(),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              final String name = nameController.text.trim();
              final String template = templateController.text.trim();
              final String? templateError =
                  template.isEmpty || template == existing?.urlTemplate
                      ? null
                      : validateCustomRulesetTemplate(template);
              final bool canSave = !saving &&
                  name.isNotEmpty &&
                  template.isNotEmpty &&
                  templateError == null;
              void insertPlaceholder(String placeholder) {
                final TextSelection selection = templateController.selection;
                final String text = templateController.text;
                final int start =
                    selection.isValid ? selection.start : text.length;
                final int end = selection.isValid ? selection.end : text.length;
                templateController.value = TextEditingValue(
                  text: text.replaceRange(start, end, placeholder),
                  selection: TextSelection.collapsed(
                      offset: start + placeholder.length),
                );
                setSheetState(() {});
              }

              return Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.85,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                        AppSpacing.s10, AppSpacing.s18, AppSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Center(
                          child: Container(
                            width: 40,
                            height: 5,
                            decoration: BoxDecoration(
                              color: context.palette.borderStrong,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          existing == null ? '新增自定义来源' : '编辑自定义来源',
                          style: AppText.of(context).sectionTitle(),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          existing == null
                              ? '保存到我的自定义来源，不会立即切换；点卡片才使用。'
                              : inUse
                                  ? '使用中：改 URL 模板会先下载校验已选规则集，'
                                      '成功才保存，失败保留旧模板；只改名不重载。'
                                  : '保存不会切换来源，点卡片才使用。',
                          style: AppText.of(context).caption(),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: nameController,
                          enabled: !saving,
                          maxLines: 1,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: skyInputDecoration(
                            context,
                            label: '来源名称',
                            hint: '例如：我的镜像',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: templateController,
                          enabled: !saving,
                          maxLines: 2,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          enableSuggestions: false,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: skyInputDecoration(
                            context,
                            label: 'URL 模板（{tag} / {category}）',
                            hint: 'https://example.com/rules/{tag}.srs',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.sm,
                          children: <Widget>[
                            ActionChip(
                              label: const Text('插入 {tag}'),
                              onPressed: saving
                                  ? null
                                  : () => insertPlaceholder('{tag}'),
                            ),
                            ActionChip(
                              label: const Text('插入 {category}'),
                              onPressed: saving
                                  ? null
                                  : () => insertPlaceholder('{category}'),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(AppSpacing.md),
                          decoration: BoxDecoration(
                            color: context.palette.surfaceMuted
                                .withValues(alpha: 0.55),
                            borderRadius:
                                BorderRadius.circular(AppRadius.innerCard),
                            border: Border.all(color: context.palette.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '占位符预览',
                                style: AppText.of(context)
                                    .bodySmall()
                                    .copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              if (template.isEmpty)
                                Text(
                                  '填写模板后，这里会显示 geosite-cn / '
                                  'geoip-cn 展开后的地址。',
                                  style: AppText.of(context).caption(),
                                )
                              else ...<Widget>[
                                Text(
                                  'geosite-cn → '
                                  '${expandCustomRulesetTemplate(template, 'geosite-cn')}',
                                  style: AppText.of(context).caption(),
                                ),
                                const SizedBox(height: AppSpacing.xs),
                                Text(
                                  'geoip-cn → '
                                  '${expandCustomRulesetTemplate(template, 'geoip-cn')}',
                                  style: AppText.of(context).caption(),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (templateError != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            templateError,
                            style: AppText.of(context)
                                .bodySmall(context.palette.danger),
                          ),
                        ],
                        if (saveError != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            saveError!,
                            style: AppText.of(context)
                                .bodySmall(context.palette.danger),
                          ),
                        ],
                        if (saving) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          const LinearProgressIndicator(),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            inUse && template != existing.urlTemplate
                                ? '正在下载校验新模板，成功后才会保存…'
                                : '正在保存…',
                            style: AppText.of(context).caption(),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: <Widget>[
                            const Spacer(),
                            TextButton(
                              onPressed: saving
                                  ? null
                                  : () => _cancelSheet(context, dirty),
                              child: Text(context.tr('取消')),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Opacity(
                              opacity: canSave ? 1 : 0.4,
                              child: _primaryButton(
                                existing == null ? '新增来源' : '保存',
                                () async {
                                  if (!canSave) return;
                                  setSheetState(() {
                                    saving = true;
                                    saveError = null;
                                  });
                                  final CustomRulesetSourceResult result =
                                      existing == null
                                          ? await _engine
                                              .addCustomRulesetSource(
                                              name: name,
                                              urlTemplate: template,
                                            )
                                          : await _engine
                                              .updateCustomRulesetSource(
                                              existing.id,
                                              name: name,
                                              urlTemplate: template,
                                            );
                                  if (!context.mounted) return;
                                  if (result.ok) {
                                    Navigator.of(context).pop(result.message);
                                  } else {
                                    setSheetState(() {
                                      saving = false;
                                      saveError = result.message;
                                    });
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
    Future<void>.delayed(AppMotion.feedbackDelay, () {
      nameController.dispose();
      templateController.dispose();
    });
    if (message != null && mounted) showSkySnackBar(context, message);
  }

  /// Paste-link add sheet: multi-line input (batch), clipboard
  /// import, live inferred preview, disposition or bind-to-category,
  /// progress + per-item results. Any number of custom entries can
  /// be added; each is downloaded, validated and bound on its own.
  Future<void> _showAddRuleSetsSheet() async {
    final TextEditingController controller = TextEditingController();
    String actionLabel = '代理';
    String? bindPolicyId;
    bool joinMyRecommendations = false;
    bool busy = false;
    List<String>? resultLines;
    String? clipboardHint;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final List<String> urls = extractRulesetUrls(controller.text);
            // Live preview with the same de-confliction the engine
            // applies (existing URL re-adds in place, same name/tag
            // gets a suffix).
            final Set<String> takenTags =
                _profile.ruleSets.map((r) => r.tag).toSet();
            final Set<String> takenNames = <String>{
              for (final RuleSetRef r in _profile.ruleSets)
                if (r.displayName != null) r.displayName!,
            };
            final List<({String name, String tag, String detail})> previews =
                <({String name, String tag, String detail})>[];
            for (final String url in urls) {
              final RuleSetRef? existing = _profile.ruleSets
                  .where((r) =>
                      r.sourceId == 'custom-single' &&
                      r.url != null &&
                      normalizeRulesetUrl(r.url!) == url)
                  .firstOrNull;
              if (existing != null) {
                previews.add((
                  name: existing.displayName ?? existing.tag,
                  tag: existing.tag,
                  detail: '已存在，将重新下载更新',
                ));
                continue;
              }
              final CustomRulesetDraft draft =
                  inferCustomRuleset(url, existingTags: takenTags);
              takenTags.add(draft.tag);
              String name = draft.name;
              if (takenNames.contains(name)) {
                int i = 2;
                while (takenNames.contains('$name（$i）')) {
                  i++;
                }
                name = '$name（$i）';
              }
              takenNames.add(name);
              previews.add((
                name: name,
                tag: draft.tag,
                detail:
                    '${draft.formatLabel} · ${Uri.tryParse(url)?.host ?? ''}',
              ));
            }
            final bool canAdd = urls.isNotEmpty && !busy;
            return PopScope(
              canPop: false,
              onPopInvokedWithResult: (bool didPop, Object? result) async {
                if (didPop) return;
                if (busy) {
                  showSkySnackBar(
                    context,
                    context.pick('正在添加规则集，完成后再关闭',
                        'Adding rule sets — close when it finishes'),
                  );
                  return;
                }
                final bool dirtyDraft =
                    controller.text.trim().isNotEmpty && resultLines == null;
                if (!dirtyDraft || await _confirmDiscard(context)) {
                  if (context.mounted) Navigator.of(context).pop();
                }
              },
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.88,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                        AppSpacing.s10, AppSpacing.s18, AppSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Center(
                          child: Container(
                            width: 40,
                            height: 5,
                            decoration: BoxDecoration(
                              color: context.palette.borderStrong,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          '粘贴链接添加规则集',
                          style: AppText.of(context).sectionTitle(),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '每行一个链接，可一次粘贴多个；支持 .srs、sing-box JSON、'
                          'Clash YAML 与域名/IP 文本列表。添加时会真下载并校验内容，'
                          '每个条目独立命名、绑定与管理。',
                          style: AppText.of(context).caption(),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text('常用模板（点选填示例 + 预选处置）',
                            style: AppText.of(context).caption()),
                        const SizedBox(height: AppSpacing.xs),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            for (final RulesetAddTemplate t
                                in rulesetAddTemplates)
                              // Custom capsule, not ActionChip:
                              // the label wraps instead of
                              // Chip's single-line ellipsis.
                              Material(
                                color: context.palette.surfaceMuted,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill),
                                child: InkWell(
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.pill),
                                  onTap: busy
                                      ? null
                                      : () => setSheetState(() {
                                            final List<String> merged =
                                                extractRulesetUrls(
                                                    controller.text);
                                            if (!merged
                                                .contains(t.exampleUrl)) {
                                              merged.add(t.exampleUrl);
                                            }
                                            controller.text = merged.join('\n');
                                            if (bindPolicyId == null) {
                                              actionLabel = t.actionLabel;
                                            }
                                            clipboardHint = t.hint;
                                            resultLines = null;
                                          }),
                                  child: Container(
                                    constraints:
                                        const BoxConstraints(minHeight: 44),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: AppSpacing.md,
                                        vertical: AppSpacing.sm),
                                    decoration: BoxDecoration(
                                      borderRadius:
                                          BorderRadius.circular(AppRadius.pill),
                                      border: Border.all(
                                          color: context.palette.border),
                                    ),
                                    child: Center(
                                      widthFactor: 1,
                                      heightFactor: 1,
                                      child: Text(
                                        t.label,
                                        textAlign: TextAlign.center,
                                        style: AppText.of(context).bodySmall(
                                            context.palette.textPrimary),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: controller,
                          maxLines: 5,
                          minLines: 3,
                          enabled: !busy,
                          onChanged: (_) => setSheetState(() {
                            resultLines = null;
                            clipboardHint = null;
                          }),
                          decoration: skyInputDecoration(
                            context,
                            label: '规则集链接（可多行）',
                            hint: 'https://…/rules.srs',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Row(
                          children: <Widget>[
                            OutlinedButton.icon(
                              onPressed: busy
                                  ? null
                                  : () async {
                                      final ClipboardData? data =
                                          await Clipboard.getData(
                                              Clipboard.kTextPlain);
                                      final List<String> found =
                                          extractRulesetUrls(data?.text ?? '');
                                      if (!context.mounted) return;
                                      setSheetState(() {
                                        if (found.isEmpty) {
                                          clipboardHint = '剪贴板里没有识别到规则集链接';
                                        } else {
                                          final List<String> merged =
                                              extractRulesetUrls(
                                                  controller.text);
                                          for (final String url in found) {
                                            if (!merged.contains(url)) {
                                              merged.add(url);
                                            }
                                          }
                                          controller.text = merged.join('\n');
                                          clipboardHint = null;
                                          resultLines = null;
                                        }
                                      });
                                    },
                              icon: const Icon(Icons.content_paste, size: 16),
                              label: const Text('从剪贴板粘贴'),
                            ),
                            if (controller.text.isNotEmpty) ...<Widget>[
                              const SizedBox(width: AppSpacing.sm),
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => setSheetState(() {
                                          controller.clear();
                                          resultLines = null;
                                        }),
                                child: const Text('清空'),
                              ),
                            ],
                          ],
                        ),
                        if (clipboardHint != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            clipboardHint!,
                            style: AppText.of(context)
                                .caption(context.palette.warning),
                          ),
                        ],
                        if (controller.text.trim().isNotEmpty &&
                            urls.isEmpty) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            '未识别到链接：请粘贴 http(s) 规则集地址，每行一个。',
                            style: AppText.of(context)
                                .caption(context.palette.warning),
                          ),
                        ],
                        if (previews.isNotEmpty) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            '将添加 ${previews.length} 个',
                            style: AppText.of(context).caption(),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          for (final preview in previews)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppSpacing.s3),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    Icons.playlist_add_check,
                                    size: 16,
                                    color: context.palette.primarySolid,
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  Expanded(
                                    child: Text(
                                      '${preview.name}（${preview.tag}）',
                                      style: AppText.of(context).bodySmall(),
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  Flexible(
                                    child: Text(
                                      preview.detail,
                                      textAlign: TextAlign.right,
                                      style: AppText.of(context).caption(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        _dropdownField<String>(
                          label: '绑定方式',
                          value: bindPolicyId ?? '',
                          options: <(String, String)>[
                            ('', '新建策略（按下方处置，每个条目一条）'),
                            for (final FlowPolicy p in _profile.policies)
                              (
                                p.id,
                                '绑定到「${p.name}」· ${_actionLabel(p.action.type)}',
                              ),
                          ],
                          onChanged: (String v) => setSheetState(
                            () => bindPolicyId = v.isEmpty ? null : v,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text('处置', style: AppText.of(context).caption()),
                        const SizedBox(height: AppSpacing.xs),
                        Opacity(
                          opacity: bindPolicyId == null ? 1 : 0.4,
                          child: ChoiceChips(
                            options: const <String>['代理', '直连', '拦截'],
                            selected: actionLabel,
                            onSelected: (String v) {
                              if (bindPolicyId == null && !busy) {
                                setSheetState(() => actionLabel = v);
                              }
                            },
                          ),
                        ),
                        if (bindPolicyId != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            '已选择绑定到已有分类，处置由该分类决定。',
                            style: AppText.of(context).caption(),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '加入我的推荐',
                                    style: AppText.of(context)
                                        .body()
                                        .copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  Text(
                                    '一键启用推荐时在任何场景都保留这些集',
                                    style: AppText.of(context).caption(),
                                  ),
                                ],
                              ),
                            ),
                            skyIosSwitch(
                              context,
                              value: joinMyRecommendations,
                              onChanged: busy
                                  ? (_) {}
                                  : (bool v) => setSheetState(
                                      () => joinMyRecommendations = v),
                            ),
                          ],
                        ),
                        if (busy)
                          ListenableBuilder(
                            listenable: _engine,
                            builder: (BuildContext context, Widget? child) {
                              final (int, int, String)? progress =
                                  _engine.rulesetProgress;
                              return Padding(
                                padding:
                                    const EdgeInsets.only(top: AppSpacing.md),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    LinearProgressIndicator(
                                      value:
                                          progress == null || progress.$2 == 0
                                              ? null
                                              : progress.$1 / progress.$2,
                                    ),
                                    const SizedBox(height: AppSpacing.xs),
                                    Text(
                                      _engine.rulesetStatus ?? '正在下载校验…',
                                      style: AppText.of(context).caption(),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        if (resultLines != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          for (int i = 0; i < resultLines!.length; i++)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppSpacing.xxs),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  if (i > 0) ...<Widget>[
                                    Icon(
                                      resultLines![i].startsWith('✓')
                                          ? Icons.check_circle
                                          : Icons.error_outline,
                                      size: 16,
                                      color: resultLines![i].startsWith('✓')
                                          ? context.palette.success
                                          : context.palette.danger,
                                    ),
                                    const SizedBox(width: AppSpacing.s6),
                                  ],
                                  Expanded(
                                    child: Text(
                                      i == 0
                                          ? resultLines![i]
                                          : resultLines![i].substring(2),
                                      style: i == 0
                                          ? AppText.of(context)
                                              .bodySmall()
                                              .copyWith(
                                                  fontWeight: FontWeight.w700)
                                          : AppText.of(context).bodySmall(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: <Widget>[
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => _cancelSheet(
                                        context,
                                        () =>
                                            controller.text.trim().isNotEmpty &&
                                            resultLines == null,
                                      ),
                              child: Text(resultLines == null
                                  ? context.tr('取消')
                                  : context.tr('完成')),
                            ),
                            const Spacer(),
                            Opacity(
                              opacity: canAdd ? 1 : 0.4,
                              child: _primaryButton(
                                busy
                                    ? '添加中…'
                                    : '添加${urls.isEmpty ? '' : ' ${urls.length} 个'}',
                                () async {
                                  if (!canAdd) return;
                                  setSheetState(() {
                                    busy = true;
                                    resultLines = null;
                                  });
                                  final result =
                                      await _engine.addCustomRuleSets(
                                    urls,
                                    action: switch (actionLabel) {
                                      '直连' => 'direct',
                                      '拦截' => 'reject',
                                      _ => 'proxy',
                                    },
                                    bindPolicyId: bindPolicyId,
                                    joinMyRecommendations:
                                        joinMyRecommendations,
                                  );
                                  if (!context.mounted) return;
                                  setSheetState(() {
                                    busy = false;
                                    resultLines = result.message.split('\n');
                                  });
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    Future<void>.delayed(AppMotion.feedbackDelay, controller.dispose);
  }

  /// Edit one rule-set (all source variants of the logical tag):
  /// display name, tag and remote URL with live validation.
  /// Custom entries can always be deleted (binding is removed
  /// with them); preset sets keep the referenced-by guard.
  Future<void> _editRuleSet(_RuleSet? ruleSet) async {
    if (ruleSet == null) {
      await _showAddRuleSetsSheet();
      return;
    }
    final List<RuleSetRef> variants =
        _profile.ruleSets.where((r) => r.logicalTag == ruleSet.id).toList();
    if (variants.isEmpty) return;
    final RuleSetRef ref = variants.firstWhere(
      (r) => r.sourceId == 'custom-single',
      orElse: () => variants.firstWhere(
        (r) => r.enabled,
        orElse: () => variants.first,
      ),
    );
    final TextEditingController nameController =
        TextEditingController(text: ref.displayName ?? '');
    final TextEditingController tagController =
        TextEditingController(text: ref.logicalTag);
    final TextEditingController urlController =
        TextEditingController(text: ref.url ?? '');
    bool dirty() =>
        nameController.text != (ref.displayName ?? '') ||
        tagController.text != ref.logicalTag ||
        urlController.text != (ref.url ?? '');
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => dirty(),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              final String newTag = tagController.text.trim();
              final String rawUrl = urlController.text.trim();
              final String normalizedUrl = normalizeRulesetUrl(rawUrl);
              final Uri? uri = Uri.tryParse(normalizedUrl);
              final bool urlValid = rawUrl.isEmpty ||
                  (uri != null &&
                      (uri.scheme == 'http' || uri.scheme == 'https') &&
                      uri.host.isNotEmpty);
              final bool tagValid =
                  RegExp(r'^[A-Za-z0-9_!.\-]+$').hasMatch(newTag);
              final bool tagTaken = newTag != ref.logicalTag &&
                  _profile.ruleSets.any((r) => r.logicalTag == newTag);
              final bool canSave = tagValid && !tagTaken && urlValid;
              final String urlHint = rawUrl.isEmpty
                  ? (ref.url == null ? '请填写远程地址' : '留空将保留原地址')
                  : !urlValid
                      ? '链接无效：需要 http(s) 地址，例如 https://…/rules.srs'
                      : normalizedUrl != rawUrl
                          ? 'GitHub 页面链接将自动转换为 raw 直链'
                          : '${inferCustomRuleset(normalizedUrl).formatLabel}'
                              ' · ${uri!.host}';
              return Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.88,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                        AppSpacing.s10, AppSpacing.s18, AppSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Center(
                          child: Container(
                            width: 40,
                            height: 5,
                            decoration: BoxDecoration(
                              color: context.palette.borderStrong,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          '编辑规则集',
                          style: AppText.of(context).sectionTitle(),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          <String>[
                            ruleSet.sourceLabel,
                            ruleSet.bindingLabel,
                            if (ruleSet.entryCount != null)
                              '${ruleSet.entryCount} 条',
                            if (ruleSet.sizeLabel.isNotEmpty) ruleSet.sizeLabel,
                            ruleSet.updated,
                          ].join(' · '),
                          style: AppText.of(context).caption(),
                        ),
                        if (ruleSet.lastError != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            '上次更新失败：${ruleSet.lastError}',
                            style: AppText.of(context)
                                .caption(context.palette.danger),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: nameController,
                          maxLines: 1,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: skyInputDecoration(
                            context,
                            label: '显示名称',
                            hint: '留空则显示 tag',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: tagController,
                          maxLines: 1,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: skyInputDecoration(
                            context,
                            label: '名称（tag）',
                            hint: '例如 geosite-netflix',
                          ),
                        ),
                        if (!tagValid || tagTaken) ...<Widget>[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            tagTaken
                                ? '该 tag 已被其他规则集占用'
                                : 'tag 只能包含字母、数字与 - _ . !',
                            style: AppText.of(context)
                                .caption(context.palette.danger),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: urlController,
                          maxLines: 2,
                          minLines: 1,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: skyInputDecoration(
                            context,
                            label: '远程地址',
                            hint: 'https://…/rules.srs',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          urlHint,
                          style: AppText.of(context).caption(
                            urlValid
                                ? context.palette.textMuted
                                : context.palette.danger,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: <Widget>[
                            TextButton(
                              onPressed: () async {
                                if (!ruleSet.isCustom && ruleSet.refCount > 0) {
                                  Navigator.of(context).pop();
                                  showSkySnackBar(
                                    this.context,
                                    '「${ruleSet.name}」被 ${ruleSet.refCount} 条'
                                    '流分类引用，先解绑再删除',
                                  );
                                  return;
                                }
                                if (!await _confirmDelete(
                                  title:
                                      context.pick('删除规则集', 'Delete rule set'),
                                  body: context.pick(
                                    '「${ruleSet.name}」将被删除并解除分类绑定；'
                                        '只靠它匹配的策略会一并删除，'
                                        '不会变成全匹配。删除后可撤销。',
                                    '"${ruleSet.name}" will be deleted and unbound from classes; policies matching only via it are removed too, never left as catch-alls. You can undo right after.',
                                  ),
                                )) {
                                  return;
                                }
                                if (!context.mounted) return;
                                final RoutingProfile before = _profile;
                                _engine.deleteRuleSet(ref.logicalTag);
                                Navigator.of(context).pop();
                                _showUndoSnackBar(
                                  context.pick('规则集「${ruleSet.name}」已删除',
                                      'Deleted rule set "${ruleSet.name}"'),
                                  () {
                                    // Targeted restore against the
                                    // current profile: re-add missing
                                    // variants, re-bind the tag, and
                                    // re-insert auto-created policies
                                    // the delete removed.
                                    final List<RuleSetRef> sets =
                                        List<RuleSetRef>.of(_profile.ruleSets);
                                    for (final RuleSetRef v
                                        in before.ruleSets) {
                                      if (v.logicalTag == ref.logicalTag &&
                                          !sets.any((r) => r.tag == v.tag)) {
                                        sets.add(v);
                                      }
                                    }
                                    final List<FlowPolicy> policies =
                                        List<FlowPolicy>.of(_profile.policies);
                                    for (int i = 0;
                                        i < before.policies.length;
                                        i++) {
                                      final FlowPolicy old = before.policies[i];
                                      if (!old.flowClass.ruleSetTags
                                          .contains(ref.logicalTag)) {
                                        continue;
                                      }
                                      final int at = policies
                                          .indexWhere((p) => p.id == old.id);
                                      if (at < 0) {
                                        policies.insert(
                                            i.clamp(0, policies.length), old);
                                      } else if (!policies[at]
                                          .flowClass
                                          .ruleSetTags
                                          .contains(ref.logicalTag)) {
                                        policies[at] = policies[at].copyWith(
                                          flowClass:
                                              policies[at].flowClass.copyWith(
                                            ruleSetTags: <String>[
                                              ...policies[at]
                                                  .flowClass
                                                  .ruleSetTags,
                                              ref.logicalTag,
                                            ],
                                          ),
                                        );
                                      }
                                    }
                                    _engine.applyProfile(_profile.copyWith(
                                      ruleSets: sets,
                                      policies: policies,
                                    ));
                                  },
                                );
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: context.palette.danger,
                              ),
                              child: const Text('删除'),
                            ),
                            const Spacer(),
                            TextButton(
                              onPressed: () => _cancelSheet(context, dirty),
                              child: Text(context.tr('取消')),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Opacity(
                              opacity: canSave ? 1 : 0.4,
                              child: _primaryButton('保存', () {
                                if (!canSave) return;
                                final String? newName =
                                    nameController.text.trim().isEmpty
                                        ? null
                                        : nameController.text.trim();
                                final String? newUrl =
                                    rawUrl.isEmpty ? ref.url : normalizedUrl;
                                final bool urlChanged = newUrl != ref.url;
                                final List<RuleSetRef> sets =
                                    _profile.ruleSets.map((r) {
                                  if (r.logicalTag != ref.logicalTag) return r;
                                  final String suffix = r.tag.contains('@')
                                      ? '@${r.tag.split('@').skip(1).join('@')}'
                                      : '';
                                  return RuleSetRef(
                                    tag: '$newTag$suffix',
                                    url: r.tag == ref.tag ? newUrl : r.url,
                                    path: r.path,
                                    format: r.format,
                                    updateIntervalHours: r.updateIntervalHours,
                                    downloadDetour: r.downloadDetour,
                                    version: r.version,
                                    updatedAt: r.updatedAt,
                                    enabled: r.enabled,
                                    sizeBytes: r.sizeBytes,
                                    lastSource: r.lastSource,
                                    sourceId: r.sourceId,
                                    displayName: newName,
                                    entryCount: r.entryCount,
                                    lastError: r.tag == ref.tag && urlChanged
                                        ? null
                                        : r.lastError,
                                  );
                                }).toList();
                                final List<FlowPolicy> policies =
                                    _profile.policies.map((p) {
                                  final bool references = p
                                      .flowClass.ruleSetTags
                                      .contains(ref.logicalTag);
                                  if (!references) return p;
                                  final bool autoOwn =
                                      p.flowClass.ruleSetTags.length == 1 &&
                                          (p.id.startsWith('pol-custom-') ||
                                              p.name == ref.displayName);
                                  return p.copyWith(
                                    name:
                                        autoOwn ? (newName ?? newTag) : p.name,
                                    flowClass: p.flowClass.copyWith(
                                      name: autoOwn
                                          ? (newName ?? newTag)
                                          : p.flowClass.name,
                                      ruleSetTags: p.flowClass.ruleSetTags
                                          .map((t) =>
                                              t == ref.logicalTag ? newTag : t)
                                          .toList(),
                                    ),
                                  );
                                }).toList();
                                _engine.applyProfile(_profile.copyWith(
                                  ruleSets: sets,
                                  policies: policies,
                                ));
                                Navigator.of(context).pop();
                                showSkySnackBar(
                                  this.context,
                                  urlChanged ? '规则集已保存，点行尾刷新下载新地址' : '规则集已保存',
                                );
                              }),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
    Future<void>.delayed(AppMotion.feedbackDelay, () {
      nameController.dispose();
      tagController.dispose();
      urlController.dispose();
    });
  }
}

class _Pool {
  _Pool({
    required this.id,
    required this.name,
    required this.regionCode,
    required this.memberIds,
  });

  final String id;
  String name;
  String regionCode;
  List<String> memberIds;
  bool enabled = true;
  bool expanded = false;
}

class _RuleSet {
  _RuleSet(
    this.id,
    this.name,
    this.type,
    this.count,
    this.updated,
    this.refCount,
  );

  final String id;
  String name;
  String type;
  final int count;
  String updated;
  final int refCount;
  bool enabled = true;

  /// Source variants currently checked for this category.
  int enabledCount = 0;

  String? displayName;
  String host = '';
  String? lastSource;
  String sourceLabel = '';
  int? entryCount;
  String sizeLabel = '';
  DateTime? updatedAt;
  String? lastError;
  int staleDays = 0;
  bool isCustom = false;
  bool myRecommended = false;
  String format = 'binary';
  String bindingLabel = '';
  bool isBound = false;
  String groupLabel = '其他';
  int groupOrder = 50;
  String searchText = '';
}
