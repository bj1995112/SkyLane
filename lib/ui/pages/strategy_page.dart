import 'dart:async' show Timer;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/custom_ruleset.dart';
import '../../core/compiler.dart' show compileTags;
import '../../core/match_simulator.dart';
import '../../core/models.dart';
import '../../core/policy_diagnosis.dart';
import '../../core/presets.dart';
import '../../core/ruleset_match.dart';
import '../../core/ruleset_recommendation.dart';
import '../../core/ruleset_sources.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart' show SubscriptionTemplate;
import '../../data/node_view.dart';
import '../../platform/installed_apps.dart';
import '../mock_data.dart';
import '../widgets/app_picker_sheet.dart';
import '../widgets/common_widgets.dart';
import '../widgets/diagnostics_panel.dart' show ProbeDomainField;
import '../widgets/pool_editor_sheet.dart';
import '../widgets/pool_expansion_panel.dart';
import '../widgets/status_dot.dart';
import 'settings_page.dart' show skyIosSwitch, skyOutlineInputDecoration;

/// 03 策略 — four-layer routing model with sub-pages:
/// 总览 / 出口池 / 规则集 / 流分类 / 流行为 / 流策略 / 路由链 /
/// 命中诊断 / 匹配模拟.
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
        ? context.pick('请输入场景名称', 'Enter a scene name')
        : widget.nameTaken(trimmed)
            ? context.pick(
                '已有同名场景，请换一个名称',
                'A scene with this name already exists',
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
              '给这个场景起个名字，之后在「我的场景」里按这个名字找它。',
              'Name this scene so you can find it later in My Scenes.',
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
              label: context.pick('场景名称', 'Scene name'),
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

class StrategyPage extends StatefulWidget {
  const StrategyPage({
    super.key,
    required this.engine,
    this.controller,
    this.initialSubPage,
    this.sourceNameOf,
    this.simDomain,
    this.simRequestId = 0,
    this.onOpenInsights,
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

  /// Domain to prefill in 匹配模拟 when [simRequestId] changes
  /// (洞察 → 连接详情 → 匹配模拟).
  final String? simDomain;
  final int simRequestId;

  /// Jump to the 洞察 tab (命中诊断 → 查看会话去向).
  final VoidCallback? onOpenInsights;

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
  late String _subPage = widget.initialSubPage ?? '总览';
  EngineController get _engine => widget.engine;
  RoutingProfile get _profile => _engine.profile;

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _simController =
      TextEditingController(text: 'chat.openai.com');
  final TextEditingController _simPortController = TextEditingController();
  final TextEditingController _simPackageController = TextEditingController();
  final TextEditingController _simNetworkController = TextEditingController();
  final TextEditingController _simProtocolController = TextEditingController();
  final TextEditingController _simProcessController = TextEditingController();
  final TextEditingController _simWifiController = TextEditingController();
  final TextEditingController _simSourceIpController = TextEditingController();
  final TextEditingController _simSourcePortController =
      TextEditingController();
  final TextEditingController _ruleSetSearch = TextEditingController();
  final TextEditingController _classSearch = TextEditingController();
  final TextEditingController _policySearch = TextEditingController();
  String _ruleSetQuery = '';

  /// Rule-set list filter: 全部 / 自定义.
  String _ruleSetFilter = '全部';

  static const int _ruleSetPageSize = 30;
  int _ruleSetVisibleCap = _ruleSetPageSize;
  bool _recommendedExpanded = false;

  /// Recommended sets currently downloading (by URL).
  final Set<String> _addingRecommended = <String>{};
  String _classQuery = '';
  String _policyQuery = '';

  /// Policy/class/chain lists render at most this many rows at
  /// once (a legacy 9k-policy profile must never build 9k rows);
  /// "显示更多" raises the cap in pages.
  static const int _policyPageSize = 60;
  int _policyVisibleCap = _policyPageSize;
  int _classVisibleCap = _policyPageSize;
  int _chainVisibleCap = _policyPageSize;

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

  /// Expanded pool ids (view-only state).
  final Set<String> _expandedPools = <String>{};

  bool _poolSpeedTesting = false;
  int _poolSpeedDone = 0;
  int _poolSpeedTotal = 0;

  /// 测速本组 from the shared pool panel: same sweep + reporting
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
      scopeLabel: '本组',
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

  static String _selectorLabel(SelectorType type) => switch (type) {
        SelectorType.auto => '自动',
        SelectorType.smart => '智能',
        SelectorType.manual => '手动',
        SelectorType.failover => '故障转移',
        SelectorType.loadBalance => '负载均衡',
      };

  static String _actionLabel(FlowActionType type) => switch (type) {
        FlowActionType.route => '代理',
        FlowActionType.direct => '直连',
        FlowActionType.block => '拦截',
        FlowActionType.reject => '拦截',
        FlowActionType.dns => 'DNS',
      };

  String _classDetail(FlowClass c) {
    final List<String> parts = <String>[
      if (c.ruleSetTags.isNotEmpty) '规则集 ${c.ruleSetTags.length} 个',
      if (c.domainSuffixes.isNotEmpty) '后缀 ${c.domainSuffixes.length} 条',
      if (c.domains.isNotEmpty) '域名 ${c.domains.length} 条',
      if (c.domainKeywords.isNotEmpty) '关键词 ${c.domainKeywords.length} 条',
      if (c.domainRegexes.isNotEmpty) '域名正则 ${c.domainRegexes.length} 条',
      if (c.ipCidrs.isNotEmpty) 'IP 段 ${c.ipCidrs.length} 条',
      if (c.ports.isNotEmpty) '端口 ${c.ports.join('/')}',
      if (c.portRanges.isNotEmpty) '端口范围 ${c.portRanges.length} 条',
      if (c.protocols.isNotEmpty) '协议 ${c.protocols.join('/')}',
      if (c.networks.isNotEmpty) '网络 ${c.networks.join('/')}',
      if (c.processNames.isNotEmpty) '进程 ${c.processNames.length} 个',
      if (c.packageNames.isNotEmpty) '应用 ${c.packageNames.length} 个',
      if (c.wifiSsids.isNotEmpty) 'Wi-Fi ${c.wifiSsids.join('/')}',
      if (c.sourceIpCidrs.isNotEmpty) '源 IP ${c.sourceIpCidrs.length} 条',
      if (c.sourcePorts.isNotEmpty) '源端口 ${c.sourcePorts.join('/')}',
      if (c.ipIsPrivate != null) c.ipIsPrivate! ? '私有 IP' : '公网 IP',
    ];
    if (parts.isEmpty) return '兜底匹配全部流量';
    final String logic = c.conditionCount > 1
        ? ' · ${c.logic == FlowLogic.and ? '全部命中' : '任一命中'}'
        : '';
    return '${parts.join(' · ')}$logic${c.invert ? ' · 取反' : ''}';
  }

  /// The five observed dispositions. Failover / load-balance are
  /// selector strategies on a proxied policy in our model, so their
  /// counts overlap with 代理 (noted in the editor sheet).
  static const List<(String, String, String, IconData, Color)> _behaviourDefs =
      <(String, String, String, IconData, Color)>[
    (
      'direct',
      '直连',
      '不经过代理出口，直接从本机发出',
      Icons.arrow_forward,
      AppColors.catGreen
    ),
    ('proxy', '代理', '交给出口池挑选一个代理出口转发', Icons.alt_route, AppColors.catIndigo),
    ('block', '拦截', '拒绝连接，让应用尽快失败', Icons.block, AppColors.catRed),
    (
      'failover',
      '故障转移',
      'urltest 近似：频繁测速选最优，失效时快速切换（非按顺序转移）',
      Icons.swap_horiz,
      AppColors.catAmber
    ),
    (
      'loadBalance',
      '负载均衡',
      'urltest 近似：频繁测速选最优，内核无真负载均衡、不分摊连接',
      Icons.balance,
      AppColors.catCyan
    ),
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

  SelectorType _selectorOfPolicy(FlowPolicy policy) => policy.selectorType;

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

  List<_Pool> get _pools => _profile.pools.map((ExitPool pool) {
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

  /// Route chain = policies in compile order. Built per visible
  /// row only: materialising every step (with detail strings) on
  /// each access was O(n^2) on huge imported profiles.
  int get _chainLength => _profile.policies.length;

  RouteChainStep _chainStepAt(int index) {
    final FlowPolicy policy = _profile.policies[index];
    return RouteChainStep(
      id: policy.id,
      title: policy.name,
      detail: _classDetail(policy.flowClass),
      action: _actionLabel(policy.action.type),
    );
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
    _engine.addListener(_onEngineChanged);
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
    _simPortController.dispose();
    _simPackageController.dispose();
    _simNetworkController.dispose();
    _simProtocolController.dispose();
    _simProcessController.dispose();
    _simWifiController.dispose();
    _simSourceIpController.dispose();
    _simSourcePortController.dispose();
    _ruleSetSearch.dispose();
    _classSearch.dispose();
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
  void _showUndoSnackBar(String message, VoidCallback onUndo) {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        persist: false, // action snackbars persist by default
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          keyboardUp
              ? AppSpacing.lg
              : AppSpacing.floatingNavClearance +
                  MediaQuery.viewPaddingOf(context).bottom,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.seg),
        ),
        action: SnackBarAction(
          label: context.pick('撤销', 'Undo'),
          onPressed: onUndo,
        ),
      ),
    );
  }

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

  /// Leave a guarded sheet with a result (in-sheet navigation
  /// jumps): same discard check as cancel.
  Future<void> _leaveSheet(
    BuildContext sheetContext,
    bool Function() dirty,
    String result,
  ) async {
    if (!dirty() || await _confirmDiscard(sheetContext)) {
      if (sheetContext.mounted) Navigator.of(sheetContext).pop(result);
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
        canPop: overview || !visible,
        onPopInvokedWithResult: (bool didPop, Object? result) {
          if (!didPop && visible && !overview) _goTo('总览');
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
                ],
              ),
              const SizedBox(height: AppSpacing.md),
            ] else ...<Widget>[
              _subHeader(),
              const SizedBox(height: AppSpacing.md),
            ],
            _applyStatusBand(),
            const SizedBox(height: AppSpacing.s18),
            ..._subPageContent(),
          ],
        ),
      ),
    );
  }

  List<Widget> _subPageContent() {
    switch (_subPage) {
      case '出口池':
        return <Widget>[_poolsCard()];
      case '规则集':
        return <Widget>[_ruleSetsCard()];
      case '自定义规则':
        return <Widget>[_customRulesCard()];
      case '流分类':
        return <Widget>[_classesCard()];
      case '流行为':
        return <Widget>[_behavioursCard()];
      case '流策略':
        return <Widget>[_policiesCard()];
      case '路由链':
        return <Widget>[_routeChainCard()];
      case '命中分析':
        return <Widget>[_hitsCard()];
      case '匹配模拟':
        return <Widget>[_simulatorCard(showHeader: false)];
      default:
        // Overview: scene card, then the sub-page entries
        // (traffic-flow chain + pills) up front — they used to
        // sit below the whole policy list, so reaching 规则集 /
        // 流分类 / 出口池 meant scrolling past every policy.
        // The policy list follows, then the simulator entry.
        return <Widget>[
          _sceneCard(),
          if (_engine.activeSceneDirty) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _customDraftBanner(),
          ],
          const SizedBox(height: AppSpacing.s20),
          _trafficFlowCard(),
          const SizedBox(height: AppSpacing.xl),
          _policyCardStream(),
          const SizedBox(height: AppSpacing.xl),
          _bottomEntries(),
        ];
    }
  }

  /// Sub-page header, observation-aligned: blue text back link on the
  /// left, large title + grey subtitle, blue outlined "+新建" capsule
  /// top-right (only where creating is a real operation).
  Widget _subHeader() {
    final (String subtitle, String? actionLabel, VoidCallback? onAction) =
        switch (_subPage) {
      '规则集' => (
          context.pick('预定义的流量规则集合，供流分类引用',
              'Predefined rule collections referenced by flow classes'),
          context.tr('添加'),
          _showAddRuleSetsSheet
        ),
      '流分类' => (
          context.pick('按特征把连接归入用途分组', 'Group connections by their traits'),
          context.pick('新建', 'New'),
          () => _editClass(null)
        ),
      '流行为' => (
          context.pick('命中分类后，对连接的五种处置方式',
              'Five dispositions applied after a class matches'),
          null,
          null
        ),
      '流策略' => (
          context.pick('分类与处置的绑定，靠前先匹配',
              'Class + disposition bindings; earlier matches first'),
          context.pick('新建', 'New'),
          () => _editPolicy(null)
        ),
      '出口池' => (
          context.pick('候选出口集合，选择器决定池内如何挑节点',
              'Candidate exits; the selector picks a node in the pool'),
          context.pick('新建', 'New'),
          () => _editPool(null)
        ),
      '自定义规则' => (
          context.pick('优先级最高的手动规则', 'Manual rules with top priority'),
          context.tr('添加'),
          _addCustomRule
        ),
      '路由链' => (
          context.pick('编译后的真实匹配顺序，自上而下首中即停',
              'Compiled match order, top-down, first hit wins'),
          null,
          null
        ),
      '命中分析' => (
          context.pick('逐策略诊断：谁命中、谁零命中、为什么',
              'Per-policy diagnosis: hits, zeros and why'),
          null,
          null
        ),
      '匹配模拟' => (
          context.pick(
              '输入域名，看看它会走哪条策略', 'Enter a domain to see which policy it hits'),
          null,
          null
        ),
      _ => ('', null, null),
    };
    final Color blue = context.palette.primarySolid;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InkWell(
          onTap: () => _goTo('总览'),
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
                  context.tr('策略'),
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
        const SizedBox(height: AppSpacing.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.tr(_subPage),
                    style: AppText.of(context)
                        .pageTitle()
                        .copyWith(fontSize: AppType.heroSmall, height: 1.15),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle,
                    style: AppText.of(context).bodySmall(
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
                  onTap: onAction,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(color: blue),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.add, size: 16, color: blue),
                        const SizedBox(width: AppSpacing.s3),
                        Text(
                          actionLabel,
                          style: TextStyle(
                            color: blue,
                            fontSize: AppType.body,
                            fontWeight: FontWeight.w600,
                          ),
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
      _classVisibleCap = _policyPageSize;
      _chainVisibleCap = _policyPageSize;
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
      _subPage = '匹配模拟';
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
    }
  }

  // ------------------------------------------------------------------
  // Overview (screenshot-aligned): traffic-direction card, 2x2 main
  // tiles, secondary entry tiles. All counts/shares are derived from
  // the live profile; copy is SkyLane's own.
  // ------------------------------------------------------------------
  Widget _plainCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
      ),
      child: child,
    );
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

  /// v2 top: one gradient scene card. Name first, three stats,
  /// switch action — no explanatory copy competing with the list.
  Widget _sceneCard() {
    final List<FlowPolicy> enabled =
        _profile.policies.where((p) => p.enabled).toList();
    int countOf(Set<FlowActionType> types) =>
        enabled.where((p) => types.contains(p.action.type)).length;
    final int proxy = countOf(<FlowActionType>{FlowActionType.route});
    final int direct = countOf(<FlowActionType>{FlowActionType.direct});
    final int block =
        countOf(<FlowActionType>{FlowActionType.block, FlowActionType.reject});
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    Widget stat(String value, String label) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                value,
                style: const TextStyle(
                  color: AppColors.white,
                  fontSize: AppType.bodyLarge,
                  fontWeight: FontWeight.w700,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                label,
                style: TextStyle(
                  color: AppColors.white.withValues(alpha: 0.72),
                  fontSize: AppType.label,
                ),
              ),
            ],
          ),
        );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.s20, AppSpacing.s18, AppSpacing.s20, AppSpacing.s18),
      decoration: BoxDecoration(
        gradient: context.palette.primaryGradient,
        borderRadius: BorderRadius.circular(AppRadius.xxl),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: context.palette.primarySolid.withValues(alpha: 0.28),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // Wrap, not Row+ellipsis: at 2x text / English the
          // label and the QUIC badge each get their own line
          // instead of squeezing each other into unreadable stubs.
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                context.pick('当前场景', 'Current scene'),
                style: TextStyle(
                  color: AppColors.white.withValues(alpha: 0.78),
                  fontSize: AppType.labelLarge,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.2,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.s9, vertical: AppSpacing.xs),
                decoration: BoxDecoration(
                  color: AppColors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                  context.pick('QUIC 拦截${_profile.blockQuic ? '开' : '关'}',
                      'QUIC block ${_profile.blockQuic ? 'on' : 'off'}'),
                  style: const TextStyle(
                    color: AppColors.white,
                    fontSize: AppType.label,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s6),
          // Name + switch action: side by side only while both
          // fit; narrow width or large text stacks the action
          // under the name (EN "Switch scene" at 2x overflowed
          // the row and crushed the scene name).
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool stacked =
                  textScale > 1.25 || constraints.maxWidth < 260;
              // Scene name wraps in full in both layouts; a
              // long user scene name is not ellipsized beside
              // the switch action.
              final Widget name = Text(
                _profile.name,
                style: const TextStyle(
                  color: AppColors.white,
                  fontSize: AppType.hero,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                ),
              );
              final Widget action = Material(
                color: AppColors.white,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: _showTemplates,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
                    child: Text(
                      context.tr('切换场景'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: context.palette.primarySolid,
                        fontSize: AppType.body,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              );
              // One context action: built-in/imported profiles
              // copy into My Scenes; a dirty user scene updates;
              // a clean user scene shows no save button at all.
              final bool sceneDirty = _engine.activeSceneDirty;
              final bool isUserScene = _engine.activeIsUserScene;
              final Widget? saveAction = (isUserScene && !sceneDirty)
                  ? null
                  : Material(
                      color: AppColors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      child: InkWell(
                        onTap: sceneDirty
                            ? _updateActiveScene
                            : _copyCurrentAndEdit,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.lg,
                              vertical: AppSpacing.sm),
                          child: Text(
                            sceneDirty
                                ? context.pick('更新此场景', 'Update this scene')
                                : context.pick('复制为我的场景', 'Copy to My Scenes'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: AppColors.white,
                              fontSize: AppType.body,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    );
              final Widget? renameAction = !isUserScene
                  ? null
                  : Material(
                      color: AppColors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      child: InkWell(
                        onTap: () => _renameUserScene(_engine.activeUserScene!),
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.lg,
                              vertical: AppSpacing.sm),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(Icons.edit_outlined,
                                  size: 16, color: AppColors.white),
                              const SizedBox(width: AppSpacing.xs),
                              Text(
                                context.pick('重命名', 'Rename'),
                                style: const TextStyle(
                                  color: AppColors.white,
                                  fontSize: AppType.body,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
              final Widget actions = Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  action,
                  if (saveAction != null) saveAction,
                  if (renameAction != null) renameAction,
                ],
              );
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    name,
                    const SizedBox(height: AppSpacing.sm),
                    actions,
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  name,
                  const SizedBox(height: AppSpacing.sm),
                  actions,
                ],
              );
            },
          ),
          if (_profile.description.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.s6),
            Text(
              _profile.description,
              style: TextStyle(
                color: AppColors.white.withValues(alpha: 0.82),
                fontSize: AppType.bodyCompact,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Container(
            height: 1,
            color: AppColors.white.withValues(alpha: 0.22),
          ),
          const SizedBox(height: AppSpacing.s14),
          Row(
            children: <Widget>[
              stat('${enabled.length}/${_profile.policies.length}',
                  context.pick('启用策略', 'Enabled')),
              const SizedBox(width: AppSpacing.sm),
              stat(
                  _profile.finalDirect
                      ? context.tr('直连')
                      : context.pick('代理', 'Proxy'),
                  context.pick('兜底去向', 'Fallback')),
              const SizedBox(width: AppSpacing.sm),
              stat('$proxy · $direct · $block',
                  context.pick('代理 · 直连 · 拦截', 'Proxy · Direct · Reject')),
            ],
          ),
        ],
      ),
    );
  }

  /// Traffic-flow layout: a connection enters at the top and is
  /// classified, disposed of, then sent to an exit pool. Each
  /// stage is tappable into its editor sub-page with live counts;
  /// secondary entries sit as pills under the chain.
  Widget _trafficFlowCard() {
    final int enabledRules = _profile.ruleSets.where((r) => r.enabled).length;
    final int enabledPolicies =
        _profile.policies.where((p) => p.enabled).length;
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
        '流分类',
        // Distinct classes, not the policy count: several
        // policies can bind the same flow class.
        '${_profile.policies.map((p) => p.flowClass.id).toSet().length} 个分类',
        '引用规则集 $enabledRules/${_profile.ruleSets.length} 套 · 按特征归组',
        Icons.hub_outlined,
        AppColors.catIndigo,
        '流分类',
      ),
      (
        '流行为',
        '${_behaviourDefs.length} 种处置',
        '直连 / 代理 / 拦截 / 故障转移 / 负载均衡',
        Icons.alt_route,
        AppColors.catAmber,
        '流行为',
      ),
      (
        '出口池',
        '${_profile.pools.length} 个池',
        '兜底${_profile.finalDirect ? '直连' : '代理'} · 启用策略 $enabledPolicies/${_profile.policies.length} 条',
        Icons.group_work_outlined,
        AppColors.catGreen,
        '出口池',
      ),
    ];
    final List<(String, String, IconData)> pills = <(String, String, IconData)>[
      ('规则集', '${_ruleSets.length} 套', Icons.library_books_outlined),
      ('流策略', '${_profile.policies.length} 条', Icons.account_tree_outlined),
      ('自定义规则', '${_profile.customRules.length} 条', Icons.tune_outlined),
      ('路由链', '匹配顺序', Icons.swap_vert),
      (
        '命中分析',
        _hitSummaryLabel(),
        Icons.bar_chart_outlined,
      ),
    ];
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader(context.tr('流量走向'),
              trailing: Text(
                context.tr('自上而下 · 首中即停'),
                style: AppText.of(context).caption(),
              )),
          const SizedBox(height: AppSpacing.lg),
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
      ),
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

  /// v2 core: the policy list is the page. One grouped card,
  /// divider rows, behaviour colour bar + pill, switch, drag.
  Widget _policyCardStream() {
    final List<FlowPolicy> policies = _profile.policies;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.tr('策略顺序'),
                    style: AppText.of(context).sectionTitle().copyWith(
                        fontSize: AppType.sectionLarge,
                        fontWeight: FontWeight.w800),
                  ),
                  Text(
                    context.pick('从上往下首中即停 · 拖拽调序 · 点行编辑',
                        'First match wins · drag to reorder · tap to edit'),
                    style: AppText.of(context)
                        .bodySmall(context.palette.textSecondary),
                  ),
                ],
              ),
            ),
            Material(
              color: context.palette.primarySolid,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: InkWell(
                onTap: () => _editPolicy(null),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s14, vertical: AppSpacing.sm),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.add, size: 15, color: AppColors.white),
                      const SizedBox(width: AppSpacing.xxs),
                      Text(
                        context.pick('新建', 'New'),
                        style: TextStyle(
                          color: AppColors.white,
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
        const SizedBox(height: AppSpacing.cardGap),
        if (policies.isEmpty)
          _emptyState(Icons.alt_route, '暂无流策略', '新建一条策略，把流分类绑定到处置方式与出口池。',
              actionLabel: '新建流策略', onAction: () => _editPolicy(null))
        else
          Container(
            decoration: BoxDecoration(
              color: context.palette.surface,
              borderRadius: BorderRadius.circular(AppRadius.xxl),
              border: Border.all(color: context.palette.border),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.xxl),
              child: ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: policies.length < _policyVisibleCap
                    ? policies.length
                    : _policyVisibleCap,
                onReorderItem: _onPolicyReorder,
                proxyDecorator:
                    (Widget child, int index, Animation<double> anim) {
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
            ),
          ),
        _showMoreRow(
          policies.length < _policyVisibleCap
              ? policies.length
              : _policyVisibleCap,
          policies.length,
          () => setState(() => _policyVisibleCap += _policyPageSize),
        ),
      ],
    );
  }

  Widget _policyCard(FlowPolicy policy, int index, int total) {
    final bool catchAll = _isCatchAll(policy);
    final String behaviour = _behaviourLabelOf(policy);
    final String exitLabel = switch (policy.action.type) {
      FlowActionType.route => poolDisplayName(_profile, policy.poolId),
      FlowActionType.direct => '本机直连',
      FlowActionType.block || FlowActionType.reject => '拒绝连接',
      FlowActionType.dns => 'DNS',
    };
    final Color behaviourColor = switch (policy.action.type) {
      FlowActionType.route => AppColors.catIndigo,
      FlowActionType.direct => AppColors.catGreen,
      FlowActionType.block || FlowActionType.reject => AppColors.catRed,
      FlowActionType.dns => AppColors.catAmber,
    };
    return Column(
      key: ValueKey<String>(policy.id),
      children: <Widget>[
        Material(
          color: AppColors.transparent,
          child: InkWell(
            onTap: () => _editPolicy(policy),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.s13, AppSpacing.sm, AppSpacing.s13),
              child: Row(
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
                  const SizedBox(width: AppSpacing.md),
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
                          Wrap(
                            spacing: AppSpacing.sm,
                            runSpacing: AppSpacing.xxs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              Text(
                                policy.name,
                                style: AppText.of(context).body().copyWith(
                                    fontSize: AppType.title,
                                    fontWeight: FontWeight.w700),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.sm,
                                    vertical: AppSpacing.s3),
                                decoration: BoxDecoration(
                                  color: behaviourColor.withValues(alpha: 0.12),
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.pill),
                                ),
                                child: Text(
                                  behaviour,
                                  style: TextStyle(
                                    color: behaviourColor,
                                    fontSize: AppType.label,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (catchAll)
                                Text(
                                  '兜底',
                                  style: TextStyle(
                                    color: context.palette.textMuted,
                                    fontSize: AppType.label,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: AppSpacing.s3),
                          Text(
                            '${policy.flowClass.name} → $exitLabel'
                            '${policy.chainPoolId != null ? ' · 链式二跳' : ''}'
                            ' · ${_classDetail(policy.flowClass)}',
                            style: AppText.of(context)
                                .bodySmall(context.palette.textSecondary)
                                .copyWith(fontSize: AppType.labelLarge),
                          ),
                        ],
                      ),
                    ),
                  ),
                  skyIosSwitch(
                    context,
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
                  if (catchAll)
                    SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(
                        Icons.lock_outline,
                        size: 18,
                        color: context.palette.textMuted,
                      ),
                    )
                  else
                    ReorderableDragStartListener(
                      index: index,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Icon(
                          Icons.drag_indicator,
                          size: 22,
                          color: context.palette.textMuted,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (index != total - 1)
          Divider(height: 1, indent: 54, color: context.palette.border),
      ],
    );
  }

  /// v2 bottom: templates and the simulator are entry rows, not
  /// full cards. Both open their existing full surfaces.
  Widget _bottomEntries() {
    Widget row(IconData icon, Color color, String title, String sub,
        VoidCallback onTap) {
      return Material(
        color: AppColors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg, vertical: AppSpacing.s14),
            child: Row(
              children: <Widget>[
                _iconTile(icon, color, size: 38),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        context.tr(title),
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        context.tr(sub),
                        style: AppText.of(context)
                            .bodySmall(context.palette.textSecondary),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right,
                    size: 20, color: context.palette.textMuted),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.xxl),
        border: Border.all(color: context.palette.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.xxl),
        child: Column(
          children: <Widget>[
            // Single template entry lives on the scene card
            // （切换场景）; no duplicate menu row here.
            row(Icons.travel_explore_outlined, AppColors.catCyan, '匹配模拟',
                '输入域名，看看它会走哪条策略', () => _goTo('匹配模拟')),
          ],
        ),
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
            '场景模板',
            style: AppText.of(context)
                .bodySmall(context.palette.textSecondary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s10),
          _scenarioCards(),
          const SizedBox(height: AppSpacing.cardGap),
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'QUIC 拦截',
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '境外 QUIC（UDP/443）拒绝后走 TCP，分流更准；'
                      '国内与游戏流量不受影响。',
                      style: AppText.of(context)
                          .bodySmall(context.palette.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.s10),
              skyIosSwitch(
                context,
                value: _profile.blockQuic,
                onChanged: (bool v) =>
                    _engine.applyProfile(_profile.copyWith(blockQuic: v)),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.cardGap),
          Text(
            '我的场景',
            style: AppText.of(context)
                .bodySmall(context.palette.textSecondary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s10),
          for (final RoutingProfile scene in _engine.userScenarios) ...<Widget>[
            _presetRow(
              scene,
              subtitleOverride:
                  '${scene.policies.where((FlowPolicy p) => p.enabled).length} 条启用策略 · '
                  '兜底${scene.finalDirect ? '直连' : '代理'}',
              onApply: () => _engine.applyUserScenario(scene),
              onRename: () => _renameUserScene(scene),
              onEdit: () => _editUserScene(scene),
              onDelete: () async {
                if (scene.id == _profile.id && _engine.activeSceneDirty) {
                  showSkySnackBar(
                      context,
                      context.pick('当前场景有未保存修改，先更新或放弃修改再删除',
                          'Unsaved changes: update or discard before deleting'));
                  return;
                }
                if (!await _confirmDelete(
                  title: context.pick('删除我的场景', 'Delete scene'),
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
                      context.pick('已删除我的场景「${scene.name}」',
                          'Deleted scene "${scene.name}"'));
                }
              },
            ),
            const SizedBox(height: AppSpacing.cardGap),
          ],
          if (_engine.subscriptionTemplates.isNotEmpty) ...<Widget>[
            Text(
              '订阅模板',
              style: AppText.of(context)
                  .bodySmall(context.palette.textSecondary)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpacing.s10),
            for (final SubscriptionTemplate template
                in _engine.subscriptionTemplates) ...<Widget>[
              _subscriptionTemplateRow(template),
              const SizedBox(height: AppSpacing.cardGap),
            ],
          ],
          Text(
            '通用方案',
            style: AppText.of(context)
                .bodySmall(context.palette.textSecondary)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s10),
          for (final RoutingProfile preset in _engine.presets.where(
            (RoutingProfile p) => !isScenarioPresetId(p.id),
          )) ...<Widget>[
            _presetRow(preset, onCopyEdit: () => _copyPresetAndEdit(preset)),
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

  /// Horizontal scenario cards （极简 / 日常 / 隐私 / 流媒体 / 工作 /
  /// 游戏）: each applies a genuinely different wiring via the
  /// preset channel, after a preview-diff confirmation.
  Widget _scenarioCards() {
    const Map<String, (IconData, Color)> visuals = <String, (IconData, Color)>{
      'preset-minimal': (Icons.bolt_outlined, AppColors.catGreenStrong),
      'preset-daily': (Icons.wb_sunny_outlined, AppColors.catAmberSoft),
      'preset-privacy': (Icons.shield_outlined, AppColors.catIndigo),
      'preset-streaming': (Icons.play_circle_outline, AppColors.catRed),
      'preset-work': (Icons.work_outline, AppColors.catCyan),
      'preset-game': (Icons.sports_esports_outlined, AppColors.catViolet),
    };
    final List<RoutingProfile> scenarios = scenarioProfiles();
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
                            if (selected) {
                              showSkySnackBar(
                                  context, '模板「${preset.name}」已在使用中');
                              return;
                            }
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

  Widget _subscriptionTemplateRow(SubscriptionTemplate template) {
    final bool deleted = _engine.templateSourceDeleted(template);
    final DateTime? at = template.updatedAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final String when = at == null
        ? ''
        : ' · 更新于 ${at.month}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
    return _presetRow(
      template.profile,
      subtitleOverride: '${deleted ? '来源订阅已删除' : '来源订阅'} · '
          '${template.profile.policies.length} 策略$when',
      onApply: () => _engine.applySubscriptionTemplate(template),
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
    VoidCallback? onApply,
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
                  child:
                      const Icon(Icons.check, size: 18, color: AppColors.white),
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
                  onTap: () {
                    if (selected) {
                      showSkySnackBar(context, '模板「${preset.name}」已在使用中');
                      return;
                    }
                    _previewTemplate(preset, onApply: onApply);
                  },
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
                  onTap: () => _previewTemplate(preset),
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
  void _previewTemplate(RoutingProfile preset, {VoidCallback? onApply}) {
    final List<String> diff = profileDiffLines(_profile, preset);
    final bool selected = preset.id == _engine.activePresetId;
    final int enabledCount =
        preset.policies.where((FlowPolicy p) => p.enabled).length;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext sheetContext) {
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
                            borderRadius: BorderRadius.circular(AppRadius.pill),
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
                                  '策略 $enabledCount/${preset.policies.length} 条启用'),
                          TagChip(
                              label:
                                  '规则集 ${preset.ruleSets.map((r) => r.logicalTag).toSet().length} 套'),
                          TagChip(label: '出口池 ${preset.pools.length} 个'),
                          TagChip(
                              label: '兜底${preset.finalDirect ? '直连' : '代理'}'),
                          TagChip(
                              label: 'QUIC 拦截${preset.blockQuic ? '开' : '关'}'),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.s18),
                      Text(
                        '策略明细',
                        style: AppText.of(context)
                            .bodySmall(context.palette.textSecondary)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      for (final FlowPolicy policy in preset.policies)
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
                                      .copyWith(fontWeight: FontWeight.w600),
                                ),
                              ),
                              Text(
                                _actionLabel(policy.action.type),
                                style: AppText.of(context).caption(),
                              ),
                            ],
                          ),
                        ),
                      if (!selected && diff.isNotEmpty)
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
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Icon(Icons.swap_horiz,
                                        size: 15,
                                        color: context.palette.textMuted),
                                    const SizedBox(width: AppSpacing.sm),
                                    Expanded(
                                      child: Text(line,
                                          style:
                                              AppText.of(context).bodySmall()),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      if (!selected && diff.isEmpty)
                        Text(
                          '分流逻辑与当前一致，仅名称不同。',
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
                          selected ? '已在使用中' : '应用「${preset.name}」',
                          () async {
                            if (selected) {
                              Navigator.of(sheetContext).pop();
                              return;
                            }
                            if (!await _confirmDiscardUnsaved()) return;
                            if (!sheetContext.mounted) return;
                            final bool applied = onApply != null
                                ? _applyVia(onApply, preset)
                                : _engine.selectPreset(preset.id);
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
                            showSkySnackBar(
                              context,
                              applied
                                  ? '已应用场景「${preset.name}」，可回滚到切换前快照'
                                      '${_engine.connected ? '，内核热重载中' : ''}'
                                  : '场景应用失败，请重试',
                            );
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
  }

  bool _applyVia(VoidCallback onApply, RoutingProfile preset) {
    onApply();
    return _engine.profile.id == preset.id;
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
                '复制当前方案自己改策略、顺序和出口池，可做多个场景。想从其他模板起步，点它卡片上的复制编辑。',
                'Copy the current profile and edit policies, order and pools; make as many scenes as you like. To start from another template, tap Copy & edit on its card.',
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
                  style: const TextStyle(
                    color: AppColors.white,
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
              '我的场景「${_profile.name}」· 已修改未保存',
              'My scene "${_profile.name}" · unsaved changes',
            ),
            style: AppText.of(context)
                .body()
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(
              '改动已在当前方案生效，但还没写回这个场景。更新保存、另存一份，或放弃修改恢复已保存版本。',
              'Edits are live in the current profile but not saved back to this scene yet. Update it, save as a new scene, or discard to restore the saved version.',
            ),
            style: AppText.of(context).bodySmall(context.palette.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              _primaryButton(
                context.pick('更新此场景', 'Update this scene'),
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
      title: context.pick('重命名场景', 'Rename scene'),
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
          ? context.pick('重命名失败，已有同名场景', 'Rename failed: name already exists')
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
      title: context.pick('给自定义场景命名', 'Name your custom scene'),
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
        '已复制为我的场景「${saved.name}」，直接改策略，改完点更新此场景',
        'Copied to My Scenes as "${saved.name}"; edit policies, then tap Update this scene',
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
      title: context.pick('给自定义场景命名', 'Name your custom scene'),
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
              '已复制为我的场景「${saved.name}」，直接改策略，改完点更新此场景',
              'Copied to My Scenes as "${saved.name}"; edit policies, then tap Update this scene',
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
              '已更新我的场景「${saved.name}」', 'Updated scene "${saved.name}"'),
    );
    setState(() {});
  }

  /// Explicit save-as: name prompt, new scene, adopt identity.
  Future<void> _saveAsNewScene() async {
    final String? name = await _promptSceneName(
      title: context.pick('另存为我的场景', 'Save as new scene'),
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
          : context.pick(
              '已另存为我的场景「${saved.name}」', 'Saved as new scene "${saved.name}"'),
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
          '我的场景「${_profile.name}」有未保存修改。切换后这些修改会丢失，先更新此场景再切换吗？',
          'My scene "${_profile.name}" has unsaved changes that switching would lose. Update it first?',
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
    if (scene.id != _profile.id) {
      if (!await _confirmDiscardUnsaved()) return;
      if (!mounted) return;
      _engine.applyUserScenario(scene);
    }
    if (!mounted) return;
    Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
    _goOverviewTop();
    showSkySnackBar(
      context,
      context.pick(
        '正在编辑我的场景「${scene.name}」，改完点更新此场景',
        'Editing my scene "${scene.name}"; tap Update this scene when done',
      ),
    );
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
      final int importedNodes =
          parsed.nodes.isEmpty ? 0 : _engine.importTemplateNodes(parsed.nodes);
      _engine.importProfile(parsed.profile);
      showSkySnackBar(
        context,
        '已导入模板「${parsed.profile.name}」'
        '${importedNodes > 0 ? '，含 $importedNodes 个节点' : ''}'
        '${_engine.connected ? '，正在热重载（结果见页首状态）' : '，连接后生效'}',
      );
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
    return _plainCard(
      child: Column(
        children: <Widget>[
          if (_engine.nodes.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Text(
                '尚未导入节点，池成员为空。到「代理」页导入订阅后自动填充。',
                style: AppText.of(context).bodySmall(),
              ),
            ),
          for (int i = 0; i < pools.length; i++) ...<Widget>[
            _poolRow(pools[i]),
            if (i != pools.length - 1)
              const SizedBox(height: AppSpacing.cardGap),
          ],
        ],
      ),
    );
  }

  Widget _poolRow(_Pool pool) {
    final ExitPool? model = _profile.poolById(pool.id);
    final FlowPolicy? policy = _engine.policyForPool(pool.id);
    final List<ProxyNode> members =
        model == null ? <ProxyNode>[] : _engine.poolMembers(model);
    final List<ProxyNode> candidates =
        model == null ? <ProxyNode>[] : _engine.poolCandidates(model);
    final Set<String> excludedIds =
        model?.excludedNodeIds.toSet() ?? <String>{};
    final int refCount =
        _profile.policies.where((p) => p.poolId == pool.id).length;
    final SelectorType selector =
        model?.selectorType ?? policy?.selectorType ?? SelectorType.auto;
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
    return Container(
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
          Row(
            children: <Widget>[
              TagChip(label: pool.regionCode, mono: true),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      pool.name,
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${members.length} 个节点'
                      '${excludedIds.isEmpty ? '' : ' · 已排除 ${excludedIds.length}'}'
                      ' · 选择器 ${_selectorLabel(selector)}'
                      ' · $currentLabel',
                      style: AppText.of(context).caption(),
                    ),
                    Text(
                      refCount == 0 ? '未被引用' : '被 $refCount 条策略引用',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: pool.expanded ? '收起成员' : '展开成员',
                onPressed: () => setState(() {
                  if (pool.expanded) {
                    _expandedPools.remove(pool.id);
                  } else {
                    _expandedPools.add(pool.id);
                  }
                }),
                icon: Icon(
                  pool.expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 20,
                ),
                color: context.palette.textSecondary,
              ),
            ],
          ),
          if (pool.expanded && model != null) ...<Widget>[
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
                final List<String> candidateIds =
                    members.map((ProxyNode n) => n.id).toList();
                final ExitGroup group = ExitGroup(
                  id: model.id,
                  name: model.name,
                  purpose: '策略出口池',
                  mode: poolModeLabelOf(selector),
                  candidateIds: candidateIds,
                  selectedExitId: selectedNodeId ?? '',
                  ruleCount: refCount,
                  description: '',
                  allCandidateIds:
                      candidates.map((ProxyNode n) => n.id).toList(),
                  excludedIds: excludedIds
                      .where((String id) =>
                          candidates.any((ProxyNode n) => n.id == id))
                      .toList(),
                  policiesEnabled: refCount == 0
                      ? null
                      : _profile.policies
                          .where((p) => p.poolId == pool.id)
                          .any((p) => p.enabled),
                  chainIds: model.chainNodeIds,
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
            '关闭某个规则集后，引用它的分类将不再按它匹配。'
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
            '单选一个来源：默认 SagerNet 官方最稳，可切 DustinWin 国内优化，'
            '也可使用下方保存的自定义来源。切换后下属规则同步勾选，'
            '旧来源同步取消，自定义集不受影响。',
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
                    color: AppColors.white.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: const Icon(
                    Icons.content_paste_go_outlined,
                    color: AppColors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '粘贴链接添加',
                        style: TextStyle(
                          color: AppColors.white,
                          fontSize: AppType.bodyStrong,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: AppSpacing.xxs),
                      Text(
                        '支持 .srs / JSON / Clash YAML / 文本列表，可多行批量粘贴',
                        style: TextStyle(
                          color: AppColors.white85,
                          fontSize: AppType.labelLarge,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right,
                    color: AppColors.white, size: 20),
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

  Widget _classesCard() {
    const List<Color> palette = <Color>[
      AppColors.catIndigo,
      AppColors.catCyan,
      AppColors.catGreen,
      AppColors.catAmber,
      AppColors.catVioletSoft,
      AppColors.catRed,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _searchField(
          controller: _classSearch,
          query: _classQuery,
          hint: context.pick('搜索流分类', 'Search flow classes'),
          onChanged: (String v) => setState(() {
            _classQuery = v;
            _classVisibleCap = _policyPageSize;
          }),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.pick(
            '先把连接按域名、IP 段、应用或协议归成一类，再由流策略决定去向。'
                '点一行可改匹配条件；无条件的分类是兜底，接住其余全部流量。',
            'Group connections by domain, IP range, app or protocol; '
                'policies decide where each class goes. A class with no '
                'conditions is the catch-all.',
          ),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        if (_profile.policies.isEmpty)
          _emptyState(Icons.hub_outlined, '暂无流分类', '新建一个分类，把连接按域名、IP 或应用归组。',
              actionLabel: '新建流分类', onAction: () => _editClass(null))
        else if (_profile.policies
            .where((FlowPolicy p) =>
                _classQuery.trim().isEmpty ||
                p.flowClass.name.contains(_classQuery.trim()))
            .isEmpty)
          _emptyState(Icons.search_off, '没有匹配的流分类', '换个关键词试试。')
        else
          Builder(builder: (BuildContext context) {
            final List<int> hits = <int>[
              for (int i = 0; i < _profile.policies.length; i++)
                if (_classQuery.trim().isEmpty ||
                    _profile.policies[i].flowClass.name
                        .contains(_classQuery.trim()))
                  i,
            ];
            final int shown =
                hits.length < _classVisibleCap ? hits.length : _classVisibleCap;
            return Column(
              children: <Widget>[
                _rowsCard(<Widget>[
                  for (int j = 0; j < shown; j++)
                    _classRow(_profile.policies[hits[j]],
                        palette[hits[j] % palette.length]),
                ]),
                _showMoreRow(shown, hits.length,
                    () => setState(() => _classVisibleCap += _policyPageSize)),
              ],
            );
          }),
      ],
    );
  }

  Widget _classRow(FlowPolicy policy, Color color) {
    final FlowClass c = policy.flowClass;
    final int entries = _conditionEntries(c);
    return InkWell(
      onTap: () => _editClass(_LayerItem(
        policy.id,
        c.name,
        _classDetail(c),
        1,
      )..enabled = policy.enabled),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.s18, AppSpacing.s14, AppSpacing.s18, AppSpacing.s14),
        child: Row(
          children: <Widget>[
            _iconTile(Icons.hub_outlined, color),
            const SizedBox(width: AppSpacing.md),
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
                        c.name,
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (!policy.enabled) const TagChip(label: '已停用'),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    entries == 0
                        ? '兜底 · 匹配全部流量'
                        : '$entries 条条件'
                            '${c.ruleSetTags.isEmpty ? '' : ' · 规则集 ${c.ruleSetTags.length} 个'}'
                            '${c.domainSuffixes.isEmpty ? '' : ' · 域名后缀 ${c.domainSuffixes.length} 条'}',
                    style: AppText.of(context).caption(),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: 19,
              color: context.palette.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Flow behaviours: the five dispositions with live usage counts.
  // Tap opens an editor that reassigns policies for real.
  // ------------------------------------------------------------------
  Widget _behavioursCard() {
    return _rowsCard(<Widget>[
      for (final def in _behaviourDefs)
        InkWell(
          onTap: () => _editBehaviour(def.$1),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.s18, AppSpacing.s14, AppSpacing.s18, AppSpacing.s14),
            child: Row(
              children: <Widget>[
                _iconTile(def.$4, def.$5),
                const SizedBox(width: AppSpacing.md),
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
                            def.$2,
                            style: AppText.of(context)
                                .body()
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s10,
                                vertical: AppSpacing.xs),
                            decoration: BoxDecoration(
                              color: context.palette.primarySolid
                                  .withValues(alpha: 0.10),
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(
                              '${_behaviourCount(def.$1)} 条策略',
                              style: TextStyle(
                                color: context.palette.primarySolid,
                                fontSize: AppType.labelLarge,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        def.$3,
                        style: AppText.of(context).caption(),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.s6),
                Icon(
                  Icons.chevron_right,
                  size: 19,
                  color: context.palette.textMuted,
                ),
              ],
            ),
          ),
        ),
    ]);
  }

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

  Widget _policiesCard() {
    final List<FlowPolicy> policies = _profile.policies;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _searchField(
          controller: _policySearch,
          query: _policyQuery,
          hint: context.pick('搜索流策略', 'Search flow policies'),
          onChanged: (String v) => setState(() {
            _policyQuery = v;
            _policyVisibleCap = _policyPageSize;
          }),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.pick(
            '从上往下依次匹配，首个命中的策略决定去向。按住行尾拖拽柄调序，'
                '保存后连接中自动热重载（状态见页首）；兜底固定在最后。'
                '点一行编辑详情；搜索时不可拖拽，清空后恢复。',
            'Matched top-down; the first hit decides. Drag the handle '
                'to reorder — saved edits hot-reload while connected '
                '(see the status band). Search disables dragging.',
          ),
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        if (policies.isEmpty)
          _emptyState(Icons.alt_route, '暂无流策略', '新建一条策略，把流分类绑定到处置方式与出口池。',
              actionLabel: '新建流策略', onAction: () => _editPolicy(null))
        else if (_policyQuery.trim().isNotEmpty &&
            !policies.any((FlowPolicy p) =>
                p.name.contains(_policyQuery.trim()) ||
                p.flowClass.name.contains(_policyQuery.trim())))
          _emptyState(Icons.search_off, '没有匹配的流策略', '换个关键词试试。')
        else if (_policyQuery.trim().isNotEmpty)
          Builder(builder: (BuildContext context) {
            final List<int> hits = <int>[
              for (int i = 0; i < policies.length; i++)
                if (policies[i].name.contains(_policyQuery.trim()) ||
                    policies[i].flowClass.name.contains(_policyQuery.trim()))
                  i,
            ];
            final int shown = hits.length < _policyVisibleCap
                ? hits.length
                : _policyVisibleCap;
            return Column(
              children: <Widget>[
                _rowsCard(<Widget>[
                  for (int j = 0; j < shown; j++)
                    _policyRow(policies[hits[j]], hits[j], policies.length,
                        draggable: false),
                ]),
                _showMoreRow(shown, hits.length,
                    () => setState(() => _policyVisibleCap += _policyPageSize)),
              ],
            );
          })
        else ...<Widget>[
          Container(
            decoration: BoxDecoration(
              color: context.palette.surface,
              borderRadius: BorderRadius.circular(AppRadius.card),
              border: Border.all(color: context.palette.border),
            ),
            child: ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: policies.length < _policyVisibleCap
                  ? policies.length
                  : _policyVisibleCap,
              onReorderItem: _onPolicyReorder,
              proxyDecorator:
                  (Widget child, int index, Animation<double> anim) {
                return Material(
                  color: context.palette.surface,
                  elevation: 6,
                  borderRadius: BorderRadius.circular(AppRadius.innerCard),
                  child: child,
                );
              },
              itemBuilder: (BuildContext context, int i) =>
                  _policyRow(policies[i], i, policies.length),
            ),
          ),
          _showMoreRow(
            policies.length < _policyVisibleCap
                ? policies.length
                : _policyVisibleCap,
            policies.length,
            () => setState(() => _policyVisibleCap += _policyPageSize),
          ),
        ],
      ],
    );
  }

  Widget _policyRow(FlowPolicy policy, int index, int total,
      {bool draggable = true}) {
    final bool catchAll = _isCatchAll(policy);
    final String behaviour = _behaviourLabelOf(policy);
    return Container(
      key: ValueKey<String>(policy.id),
      decoration: BoxDecoration(
        border: index == total - 1
            ? null
            : Border(bottom: BorderSide(color: context.palette.border)),
      ),
      child: InkWell(
        onTap: () => _editPolicy(policy),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.s18, AppSpacing.s14, AppSpacing.sm, AppSpacing.s14),
          child: Row(
            children: <Widget>[
              Container(
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.palette.primarySolid.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: context.palette.primarySolid,
                    fontSize: AppType.bodyCompact,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${policy.flowClass.name} → $behaviour',
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      <String>[
                        policy.name,
                        if (policy.action.type == FlowActionType.route)
                          '出口池 ${poolDisplayName(_profile, policy.poolId, fallback: '未绑定')}',
                        if (policy.chainPoolId != null) '链式二跳',
                        if (catchAll) '兜底 · 固定末尾',
                        if (!policy.enabled) '已停用',
                      ].join(' · '),
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              if (catchAll)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                  child: Icon(
                    Icons.lock_outline,
                    size: 18,
                    color: context.palette.textMuted,
                  ),
                )
              else if (!draggable)
                // Search results are not a reorderable list: a live
                // drag handle here would be a fake control (and
                // ReorderableDragStartListener outside a
                // ReorderableListView asserts). Show it disabled;
                // tapping explains how to get dragging back.
                IconButton(
                  tooltip: context.pick(
                      '搜索时不可拖拽', 'Dragging is off while searching'),
                  onPressed: () => showSkySnackBar(
                    context,
                    context.pick('搜索时不可拖拽，清空搜索后恢复调序',
                        'Clear the search to drag-reorder again'),
                  ),
                  icon: Icon(
                    Icons.drag_indicator,
                    size: 22,
                    color: context.palette.textMuted.withValues(alpha: 0.35),
                  ),
                )
              else
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s10, vertical: AppSpacing.sm),
                    child: Icon(
                      Icons.drag_indicator,
                      size: 22,
                      color: context.palette.textMuted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Route chain: compiled match order, first hit wins. Sorting is
  // priority; the fallback step is pinned to the end.
  // ------------------------------------------------------------------
  void _moveStep(int index, int delta) {
    final int target = index + delta;
    // The fallback (last step) never moves, and nothing may move past it.
    if (index == _chainLength - 1 || target < 0 || target >= _chainLength - 1) {
      return;
    }
    final List<FlowPolicy> ordered = List<FlowPolicy>.of(_profile.policies);
    final FlowPolicy moved = ordered.removeAt(index);
    ordered.insert(target, moved);
    _applyPolicyOrder(ordered);
  }

  Widget _routeChainCard() {
    final int total = _chainLength;
    final int shown = total < _chainVisibleCap ? total : _chainVisibleCap;
    return _plainCard(
      child: Column(
        children: <Widget>[
          for (int i = 0; i < shown; i++) ...<Widget>[
            _chainRow(i),
            if (i != shown - 1)
              Padding(
                padding: const EdgeInsets.only(left: 27),
                child: SizedBox(
                  height: 18,
                  child: VerticalDivider(
                    width: 2,
                    thickness: 2,
                    color: context.palette.borderStrong,
                  ),
                ),
              ),
          ],
          _showMoreRow(shown, total,
              () => setState(() => _chainVisibleCap += _policyPageSize)),
        ],
      ),
    );
  }

  Widget _chainRow(int index) {
    final RouteChainStep step = _chainStepAt(index);
    final bool isFinal = index == _chainLength - 1;
    // Two-row layout: title/detail get the full width on top,
    // the action badge and reorder buttons sit on their own
    // row below. The old single row (number + title + badge +
    // two 48px arrow buttons) squeezed the third title
    // （国内直连） into a ~32px stub at 320px and overflowed.
    return Container(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg, AppSpacing.s14, AppSpacing.lg, AppSpacing.s14),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(
          color:
              isFinal ? context.palette.borderStrong : context.palette.border,
          width: isFinal ? 1.4 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: AppColors.accent.withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  '${index + 1}',
                  style: AppText.of(context).mono(
                    size: 13,
                    color: AppColors.accent,
                    weight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      step.title,
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      step.detail,
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    TagChip(
                      label: step.action,
                      color: step.action == '拦截'
                          ? context.palette.danger
                          : step.action == '直连'
                              ? AppColors.neutral
                              : context.palette.success,
                    ),
                    if (isFinal)
                      TagChip(
                        label: '兜底 · 固定末尾',
                        color: context.palette.warning,
                      ),
                  ],
                ),
              ),
              if (isFinal)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(
                    Icons.lock_outline,
                    size: 17,
                    color: context.palette.textMuted,
                  ),
                )
              else ...<Widget>[
                IconButton(
                  tooltip: '上移（提高优先级）',
                  constraints:
                      const BoxConstraints(minWidth: 44, minHeight: 44),
                  padding: EdgeInsets.zero,
                  onPressed: index == 0 ? null : () => _moveStep(index, -1),
                  icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                  color: context.palette.textSecondary,
                  disabledColor:
                      context.palette.textMuted.withValues(alpha: 0.4),
                ),
                IconButton(
                  tooltip: '下移（降低优先级）',
                  constraints:
                      const BoxConstraints(minWidth: 44, minHeight: 44),
                  padding: EdgeInsets.zero,
                  onPressed: index >= _chainLength - 2
                      ? null
                      : () => _moveStep(index, 1),
                  icon: const Icon(Icons.keyboard_arrow_down, size: 20),
                  color: context.palette.textSecondary,
                  disabledColor:
                      context.palette.textMuted.withValues(alpha: 0.4),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Hit diagnosis: per-policy hit / zero / why, with real actions
  // (enable, turn hit-recording on, edit, simulate). Session scope;
  // shared outbounds are never split by guesswork.
  // ------------------------------------------------------------------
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
                              onPressed: () => _goTo('匹配模拟'),
                              child: const Text('去匹配模拟验证'),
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
  Widget _simulatorCard({bool showHeader = true}) {
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (showHeader) ...<Widget>[
            _cardHeader(
              '匹配模拟',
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
          const SizedBox(height: AppSpacing.sm),
          // Inputs stack on narrow width / large text: side by
          // side, the 测试 button crushed the domain field (its
          // long hint wrapped and stretched the field) and the
          // port placeholder truncated to 「端口（可…」. Hints
          // are short now; the explanation is one helper line.
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool stacked =
                  MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
                      constraints.maxWidth < 300;
              final Widget domainField = ProbeDomainField(
                controller: _simController,
                hintText: '域名或 IP',
                style: AppText.of(context).body(),
                keyboardType: TextInputType.multiline,
                maxLines: 4,
                customs: _engine.customProbeDomains,
                history: _engine.simHistory,
                onClearHistory: () => setState(_engine.clearSimHistory),
                onPick: (String domain) => _runSimulation(),
                onAddCustom: (String domain) =>
                    setState(() => _engine.addCustomProbeDomain(domain)),
                onDeleteCustom: (String domain) =>
                    setState(() => _engine.removeCustomProbeDomain(domain)),
              );
              final Widget testButton =
                  _blackButton(_simRunning ? '判定中…' : '测试', _runSimulation);
              final Widget portField = TextField(
                controller: _simPortController,
                keyboardType: TextInputType.number,
                autocorrect: false,
                style: AppText.of(context).body(),
                decoration: skyOutlineInputDecoration(
                  context,
                  hint: '端口',
                  fill: context.palette.background,
                ).copyWith(hintMaxLines: 1),
              );
              final Widget packageField = TextField(
                controller: _simPackageController,
                autocorrect: false,
                style: AppText.of(context).body(),
                decoration: skyOutlineInputDecoration(
                  context,
                  hint: '应用包名',
                  fill: context.palette.background,
                ).copyWith(hintMaxLines: 1),
              );
              Widget optField(TextEditingController c, String hint) =>
                  TextField(
                    controller: c,
                    autocorrect: false,
                    style: AppText.of(context).body(),
                    decoration: skyOutlineInputDecoration(
                      context,
                      hint: hint,
                      fill: context.palette.background,
                    ).copyWith(hintMaxLines: 1),
                  );
              final Widget extraFields = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: <Widget>[
                      Expanded(
                          child: optField(_simNetworkController, 'tcp/udp')),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                          child: optField(_simProtocolController, '嗅探协议 tls')),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: <Widget>[
                      Expanded(child: optField(_simProcessController, '进程名')),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(child: optField(_simWifiController, 'Wi-Fi 名称')),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: <Widget>[
                      Expanded(child: optField(_simSourceIpController, '源 IP')),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                          child: optField(_simSourcePortController, '源端口')),
                    ],
                  ),
                ],
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (stacked) ...<Widget>[
                    domainField,
                    const SizedBox(height: AppSpacing.sm),
                    Align(
                      alignment: Alignment.centerRight,
                      child: testButton,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    portField,
                    const SizedBox(height: AppSpacing.sm),
                    packageField,
                    extraFields,
                  ] else ...<Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(child: domainField),
                        const SizedBox(width: AppSpacing.sm),
                        testButton,
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Row(
                      children: <Widget>[
                        Expanded(child: portField),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(flex: 2, child: packageField),
                      ],
                    ),
                    extraFields,
                  ],
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '可多行批量，如 chat.openai.com；端口、应用包名与其余条件均可选，填了才能判定对应条件',
                    style: AppText.of(context).caption(),
                  ),
                ],
              );
            },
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
              style: const TextStyle(
                color: AppColors.white,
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

  Future<void> _runSimulation() async {
    if (_simRunning) return;
    final int? port = int.tryParse(_simPortController.text.trim());
    final String pkg = _simPackageController.text.trim();
    String? opt(TextEditingController c) {
      final String v = c.text.trim();
      return v.isEmpty ? null : v;
    }

    final int? sourcePort = int.tryParse(_simSourcePortController.text.trim());
    final List<SimInput> inputs = parseSimBatch(
      _simController.text,
      port: (port != null && port >= 1 && port <= 65535) ? port : null,
      packageName: pkg.isEmpty ? null : pkg,
      network: opt(_simNetworkController)?.toLowerCase(),
      protocol: opt(_simProtocolController)?.toLowerCase(),
      processName: opt(_simProcessController),
      wifiSsid: opt(_simWifiController),
      sourceIp: opt(_simSourceIpController),
      sourcePort: (sourcePort != null && sourcePort >= 1 && sourcePort <= 65535)
          ? sourcePort
          : null,
    );
    if (inputs.isEmpty) {
      _simLookupGeneration++;
      setState(() {
        _simError = '请输入完整域名或 IP，例如 api.openai.com 或 1.2.3.4:443（可多行批量）';
        _simResults = const <SimOutcome>[];
        _simLookup = null;
        _simLookupTarget = null;
        _simLookupRunning = false;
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
      _engine
          .recordSimHistory(inputs.map((SimInput i) => i.targetLabel).toList());
      setState(() {
        _simRunning = false;
        _simError = null;
        _simResults = outcomes;
        _simSelected = 0;
      });
      if (outcomes.isNotEmpty) _loadSimLookup(outcomes.first);
    } catch (e) {
      if (!mounted) return;
      _simLookupGeneration++;
      setState(() {
        _simRunning = false;
        _simError = '判定失败：$e';
        _simResults = const <SimOutcome>[];
        _simLookup = null;
        _simLookupTarget = null;
        _simLookupRunning = false;
      });
    }
  }

  // ------------------------------------------------------------------
  // Create / edit drawers (bottom sheets). Deleting a referenced
  // object is blocked and the referencing count is reported.
  // ------------------------------------------------------------------
  /// Match-condition types offered by the class editor, in the same
  /// order a user would reach for them. Keys are sing-box field names.
  static const List<(String, String, String)> _conditionTypes =
      <(String, String, String)>[
    ('domain_suffix', '域名后缀', 'example.com'),
    ('domain', '域名', 'www.example.com'),
    ('domain_keyword', '域名关键词', 'example'),
    ('domain_regex', '域名正则', r'^.*\.example\.com$'),
    ('ip_cidr', 'IP 段', '192.168.1.0/24'),
    ('port', '端口', '443'),
    ('port_range', '端口范围', '8000:9000'),
    ('network', '网络类型', 'tcp 或 udp'),
    ('protocol', '嗅探协议', 'tls / http / quic / bittorrent'),
    ('process_name', '进程名', 'chrome'),
    ('package_name', '安卓应用', 'com.example.app'),
    ('wifi_ssid', 'Wi-Fi 名称', 'MyWiFi'),
    ('source_ip_cidr', '源 IP 段', '192.168.1.0/24'),
    ('source_port', '源端口', '53'),
    ('ip_is_private', '私有 IP', '私有'),
    ('rule_set', '规则集', ''),
  ];

  /// Expands a class into editable (type, value) condition rows.
  List<(String, String)> _classConditions(FlowClass? c) {
    if (c == null) return <(String, String)>[('domain_suffix', '')];
    final rows = <(String, String)>[
      for (final String v in c.domainSuffixes) ('domain_suffix', v),
      for (final String v in c.domains) ('domain', v),
      for (final String v in c.domainKeywords) ('domain_keyword', v),
      for (final String v in c.domainRegexes) ('domain_regex', v),
      for (final String v in c.ipCidrs) ('ip_cidr', v),
      for (final int v in c.ports) ('port', '$v'),
      for (final String v in c.portRanges) ('port_range', v),
      for (final String v in c.networks) ('network', v),
      for (final String v in c.protocols) ('protocol', v),
      for (final String v in c.processNames) ('process_name', v),
      for (final String v in c.packageNames) ('package_name', v),
      for (final String v in c.wifiSsids) ('wifi_ssid', v),
      for (final String v in c.sourceIpCidrs) ('source_ip_cidr', v),
      for (final int v in c.sourcePorts) ('source_port', '$v'),
      if (c.ipIsPrivate != null)
        ('ip_is_private', c.ipIsPrivate! ? '私有' : '公网'),
      for (final String v in c.ruleSetTags) ('rule_set', v),
    ];
    return rows.isEmpty ? <(String, String)>[('domain_suffix', '')] : rows;
  }

  FlowClass _classFromConditions(
    String id,
    String name,
    FlowLogic logic,
    List<(String, String)> rows,
    FlowClass? old, {
    bool invert = false,
  }) {
    List<String> of(String type) => rows
        .where(((String, String) r) => r.$1 == type && r.$2.trim().isNotEmpty)
        .map(((String, String) r) => r.$2.trim())
        .toList();
    List<int> portsOf(String type) => of(type)
        .map((String v) => int.tryParse(v))
        .whereType<int>()
        .where((int v) => v > 0 && v <= 65535)
        .toList();
    return FlowClass(
      id: id,
      name: name,
      domains: of('domain'),
      domainSuffixes: of('domain_suffix'),
      domainKeywords: of('domain_keyword'),
      domainRegexes: of('domain_regex'),
      ipCidrs: of('ip_cidr'),
      ports: portsOf('port'),
      portRanges: of('port_range'),
      processNames: of('process_name'),
      processPaths: old?.processPaths ?? const <String>[],
      packageNames: <String>[
        for (final String v in of('package_name')) ...splitPackageNames(v),
      ],
      protocols: of('protocol'),
      networks: of('network'),
      ruleSetTags: of('rule_set'),
      wifiSsids: of('wifi_ssid'),
      sourceIpCidrs: of('source_ip_cidr'),
      sourcePorts: portsOf('source_port'),
      ipIsPrivate: of('ip_is_private').isEmpty
          ? null
          : of('ip_is_private').first != '公网',
      logic: logic,
      invert: invert,
    );
  }

  /// First invalid condition value, as a human-readable error.
  /// Empty rows are ignored (they are dropped on save).
  String? _invalidCondition(List<(String, TextEditingController)> rows) {
    for (final (String, TextEditingController) r in rows) {
      final String v = r.$2.text.trim();
      if (v.isEmpty) continue;
      switch (r.$1) {
        case 'port':
        case 'source_port':
          final int? port = int.tryParse(v);
          if (port == null || port < 1 || port > 65535) {
            return '端口「$v」无效，应为 1–65535 的数字';
          }
        case 'port_range':
          final List<String> parts = v.split(':');
          final int? a = parts.length == 2 ? int.tryParse(parts[0]) : null;
          final int? b = parts.length == 2 ? int.tryParse(parts[1]) : null;
          if (a == null || b == null || a < 1 || b > 65535 || a > b) {
            return '端口范围「$v」无效，应形如 8000:9000';
          }
        case 'ip_cidr':
        case 'source_ip_cidr':
          final List<String> parts = v.split('/');
          final int? bits = parts.length == 2 ? int.tryParse(parts[1]) : null;
          final bool v6 = v.contains(':');
          if (bits == null || bits < 0 || bits > (v6 ? 128 : 32)) {
            return 'IP 段「$v」无效，应形如 192.168.1.0/24';
          }
        case 'domain_regex':
          try {
            RegExp(v);
          } catch (_) {
            return '域名正则「$v」无效';
          }
        case 'network':
          if (v != 'tcp' && v != 'udp') {
            return '网络类型「$v」无效，应为 tcp 或 udp';
          }
        case 'package_name':
          for (final String pkg in splitPackageNames(v)) {
            if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$')
                .hasMatch(pkg)) {
              return '应用包名「$pkg」无效，应形如 com.example.app';
            }
          }
        case 'protocol':
          const Set<String> known = <String>{
            'dns',
            'tls',
            'http',
            'quic',
            'stun',
            'bittorrent',
            'dtls',
            'ssh',
            'rdp',
            'ntp',
          };
          if (!known.contains(v.toLowerCase())) {
            return '嗅探协议「$v」不在已知列表（${known.join(' / ')}），内核可能永不命中';
          }
      }
    }
    return null;
  }

  Future<void> _editClass(_LayerItem? item) async {
    final FlowPolicy? policy = item == null
        ? null
        : _profile.policies.where((p) => p.id == item.id).firstOrNull;
    final FlowClass? old = policy?.flowClass;
    final TextEditingController nameController =
        TextEditingController(text: old?.name ?? '');
    FlowLogic logic = old?.logic ?? FlowLogic.or;
    bool invert = old?.invert ?? false;
    // Aggregated imported classes can hold thousands of conditions;
    // only the first chunk becomes editable rows, the rest is kept
    // verbatim and merged back on save (never truncated).
    final List<(String, String)> allConditions = _classConditions(old);
    const int editableCap = 100;
    final List<(String, String)> hiddenConditions =
        allConditions.length > editableCap
            ? allConditions.sublist(editableCap)
            : const <(String, String)>[];
    final List<(String, TextEditingController)> rows = (allConditions.length >
                editableCap
            ? allConditions.sublist(0, editableCap)
            : allConditions)
        .map(((String, String) r) => (r.$1, TextEditingController(text: r.$2)))
        .toList();
    final List<String> ruleSetTags = <String>{
      for (final RuleSetRef r in _profile.ruleSets) r.logicalTag,
    }.toList()
      ..sort();
    String? error;
    bool saveAndEnable = false;
    String snapshot() => <String>[
          nameController.text,
          logic.name,
          '$invert',
          for (final (String, TextEditingController) r in rows)
            '${r.$1}=${r.$2.text}',
        ].join('|');
    final String initialSnapshot = snapshot();
    bool dirty() => snapshot() != initialSnapshot;

    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => dirty(),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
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
                          item == null ? '新建流分类' : '编辑流分类',
                          style: AppText.of(context).sectionTitle(),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '多条件组合 · 在流策略中绑定处置后生效',
                          style: AppText.of(context).caption(),
                        ),
                        if (policy != null && !policy.enabled) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(AppSpacing.sm),
                            decoration: BoxDecoration(
                              color: context.palette.danger
                                  .withValues(alpha: 0.08),
                              borderRadius:
                                  BorderRadius.circular(AppRadius.innerCard),
                              border: Border.all(
                                  color: context.palette.danger
                                      .withValues(alpha: 0.35)),
                            ),
                            child: Text(
                              context.pick(
                                '所属策略「${policy.name}」已停用：只保存条件不会生效，'
                                '请用「保存并启用」，或保存后到策略列表打开开关。',
                                'Policy "${policy.name}" is disabled: saving '
                                    'conditions alone has no effect. Use '
                                    '"Save and enable", or switch it on in '
                                    'the policy list after saving.',
                              ),
                              style: AppText.of(context)
                                  .bodySmall(context.palette.danger),
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: nameController,
                          decoration: skyInputDecoration(
                            context,
                            label: '名称',
                            hint: '例如 游戏平台',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text('条件逻辑', style: AppText.of(context).caption()),
                        const SizedBox(height: AppSpacing.xs),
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
                          subtitle: '命中条件时不归入这一类',
                          value: invert,
                          onChanged: (bool v) =>
                              setSheetState(() => invert = v),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Text('匹配条件', style: AppText.of(context).caption()),
                        if (rows.any((r) => r.$1 == 'process_name'))
                          Text(
                            '提醒：安卓上进程名通常识别不到，按应用分流请用「安卓应用」包名条件。',
                            style: AppText.of(context).caption(),
                          ),
                        if (rows.any((r) => r.$1 == 'wifi_ssid'))
                          Text(
                            '提醒：Wi-Fi 名称需要精确定位权限才能读到，未授权时此条件永不命中。',
                            style: AppText.of(context).caption(),
                          ),
                        if (rows.any((r) => r.$1 == 'ip_is_private'))
                          Text(
                            '提醒：私有 IP 流量由系统规则优先直连，此条件不能把局域网流量改走代理。',
                            style: AppText.of(context).caption(),
                          ),
                        if (hiddenConditions.isNotEmpty)
                          Text(
                            '共 ${allConditions.length} 条条件，此处编辑前 '
                            '$editableCap 条，其余 ${hiddenConditions.length} '
                            '条原样保留',
                            style: AppText.of(context).caption(),
                          ),
                        const SizedBox(height: AppSpacing.xs),
                        for (int i = 0; i < rows.length; i++) ...<Widget>[
                          // Type + value side by side normally;
                          // stacked full-width at large text so
                          // neither the type label nor the value
                          // hint ellipsizes in a fixed 118px box.
                          Builder(
                            builder: (BuildContext context) {
                              final Widget typeField =
                                  DropdownButtonFormField<String>(
                                initialValue: rows[i].$1,
                                isExpanded: true,
                                itemHeight: null,
                                decoration:
                                    skyInputDecoration(context, label: ''),
                                items: <DropdownMenuItem<String>>[
                                  for (final (String, String, String) t
                                      in _conditionTypes)
                                    DropdownMenuItem<String>(
                                      value: t.$1,
                                      child: Text(t.$2,
                                          style: const TextStyle(
                                              fontSize: AppType.bodyCompact)),
                                    ),
                                ],
                                onChanged: (String? v) {
                                  if (v == null) return;
                                  setSheetState(() {
                                    rows[i] = (v, rows[i].$2);
                                    if (v == 'ip_is_private' &&
                                        rows[i].$2.text != '公网') {
                                      rows[i].$2.text = '私有';
                                    }
                                    if (v == 'rule_set' &&
                                        !ruleSetTags
                                            .contains(rows[i].$2.text) &&
                                        ruleSetTags.isNotEmpty) {
                                      rows[i].$2.text = ruleSetTags.first;
                                    }
                                  });
                                },
                              );
                              final Widget valueField = rows[i].$1 == 'rule_set'
                                  ? DropdownButtonFormField<String>(
                                      initialValue:
                                          ruleSetTags.contains(rows[i].$2.text)
                                              ? rows[i].$2.text
                                              : (ruleSetTags.isEmpty
                                                  ? null
                                                  : ruleSetTags.first),
                                      isExpanded: true,
                                      itemHeight: null,
                                      decoration: skyInputDecoration(context,
                                          label: ''),
                                      items: <DropdownMenuItem<String>>[
                                        for (final String tag in ruleSetTags)
                                          DropdownMenuItem<String>(
                                            value: tag,
                                            child: Text(tag,
                                                style: const TextStyle(
                                                    fontSize:
                                                        AppType.bodyCompact)),
                                          ),
                                      ],
                                      onChanged: (String? v) {
                                        if (v != null) rows[i].$2.text = v;
                                      },
                                    )
                                  : rows[i].$1 == 'ip_is_private'
                                      ? DropdownButtonFormField<String>(
                                          initialValue: rows[i].$2.text == '公网'
                                              ? '公网'
                                              : '私有',
                                          isExpanded: true,
                                          itemHeight: null,
                                          decoration: skyInputDecoration(
                                              context,
                                              label: ''),
                                          items: const <DropdownMenuItem<
                                              String>>[
                                            DropdownMenuItem<String>(
                                                value: '私有',
                                                child: Text('私有 IP')),
                                            DropdownMenuItem<String>(
                                                value: '公网',
                                                child: Text('公网 IP')),
                                          ],
                                          onChanged: (String? v) {
                                            if (v != null) rows[i].$2.text = v;
                                          },
                                        )
                                      : rows[i].$1 == 'package_name'
                                          ? TextField(
                                              controller: rows[i].$2,
                                              readOnly: true,
                                              onTap: () async {
                                                final List<String>? picked =
                                                    await showAppPickerSheet(
                                                  context,
                                                  initiallySelected:
                                                      splitPackageNames(
                                                              rows[i].$2.text)
                                                          .toSet(),
                                                );
                                                if (picked != null) {
                                                  setSheetState(() =>
                                                      rows[i].$2.text =
                                                          picked.join(', '));
                                                }
                                              },
                                              decoration: skyInputDecoration(
                                                context,
                                                label: '',
                                                hint: '点按选择应用',
                                              ).copyWith(
                                                suffixIcon: Icon(
                                                  Icons.apps_outlined,
                                                  size: 18,
                                                  color:
                                                      context.palette.textMuted,
                                                ),
                                              ),
                                            )
                                          : TextField(
                                              controller: rows[i].$2,
                                              decoration: skyInputDecoration(
                                                context,
                                                label: '',
                                                hint: _conditionTypes
                                                    .where(((
                                                              String,
                                                              String,
                                                              String
                                                            ) t) =>
                                                        t.$1 == rows[i].$1)
                                                    .first
                                                    .$3,
                                              ),
                                            );
                              final Widget? deleteButton = rows.length > 1
                                  ? IconButton(
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () => setSheetState(() {
                                        rows[i].$2.dispose();
                                        rows.removeAt(i);
                                      }),
                                    )
                                  : null;
                              final bool stacked =
                                  MediaQuery.textScalerOf(context).scale(1) >
                                      1.25;
                              if (stacked) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    Row(
                                      children: <Widget>[
                                        Expanded(child: typeField),
                                        if (deleteButton != null) deleteButton,
                                      ],
                                    ),
                                    const SizedBox(height: AppSpacing.sm),
                                    valueField,
                                  ],
                                );
                              }
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  SizedBox(width: 118, child: typeField),
                                  const SizedBox(width: AppSpacing.sm),
                                  Expanded(child: valueField),
                                  if (deleteButton != null) deleteButton,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: AppSpacing.sm),
                        ],
                        TextButton.icon(
                          onPressed: () => setSheetState(
                            () => rows.add(
                                ('domain_suffix', TextEditingController())),
                          ),
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('添加匹配条件'),
                        ),
                        if (error != null) ...<Widget>[
                          Text(
                            error!,
                            style: AppText.of(context)
                                .caption()
                                .copyWith(color: context.palette.danger),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                        ],
                        Row(
                          children: <Widget>[
                            if (item != null)
                              TextButton(
                                onPressed: () async {
                                  final bool? ok = await showDialog<bool>(
                                    context: context,
                                    builder: (BuildContext dialogContext) =>
                                        AlertDialog(
                                      title: const Text('删除流分类'),
                                      content: Text(
                                          '「${item.name}」及其绑定的流策略会一并删除，确定吗？'),
                                      actions: <Widget>[
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.of(dialogContext)
                                                  .pop(false),
                                          child: const Text('取消'),
                                        ),
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.of(dialogContext)
                                                  .pop(true),
                                          style: TextButton.styleFrom(
                                            foregroundColor:
                                                context.palette.danger,
                                          ),
                                          child: const Text('删除'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (ok == true && context.mounted) {
                                    Navigator.of(context).pop(false);
                                  }
                                },
                                style: TextButton.styleFrom(
                                  foregroundColor: context.palette.danger,
                                ),
                                child: const Text('删除分类及策略'),
                              ),
                            const Spacer(),
                            TextButton(
                              onPressed: () => _cancelSheet(context, dirty),
                              child: Text(context.tr('取消')),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            if (policy != null && !policy.enabled)
                              TextButton(
                                onPressed: () {
                                  if (nameController.text.trim().isEmpty) {
                                    setSheetState(
                                        () => error = '请填写流分类名称');
                                    return;
                                  }
                                  if (!rows.any(
                                      ((String, TextEditingController) r) =>
                                          r.$2.text.trim().isNotEmpty)) {
                                    setSheetState(
                                        () => error = '请至少填写一条匹配条件');
                                    return;
                                  }
                                  final String? invalid =
                                      _invalidCondition(rows);
                                  if (invalid != null) {
                                    setSheetState(() => error = invalid);
                                    return;
                                  }
                                  saveAndEnable = false;
                                  Navigator.of(context).pop(true);
                                },
                                child: Text(context.pick(
                                    '仅保存', 'Save only')),
                              ),
                            _primaryButton(
                                policy != null && !policy.enabled
                                    ? context.pick(
                                        '保存并启用', 'Save and enable')
                                    : '保存', () {
                              if (nameController.text.trim().isEmpty) {
                                setSheetState(() => error = '请填写流分类名称');
                                return;
                              }
                              final bool anyValue = rows.any(
                                ((String, TextEditingController) r) =>
                                    r.$2.text.trim().isNotEmpty,
                              );
                              if (!anyValue) {
                                setSheetState(() => error = '请至少填写一条匹配条件');
                                return;
                              }
                              final String? invalid = _invalidCondition(rows);
                              if (invalid != null) {
                                setSheetState(() => error = invalid);
                                return;
                              }
                              saveAndEnable =
                                  policy != null && !policy.enabled;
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
    final List<(String, String)> values = <(String, String)>[
      ...rows.map(((String, TextEditingController) r) => (r.$1, r.$2.text)),
      // Hidden tail conditions survive the edit verbatim.
      ...hiddenConditions,
    ];
    final String name = nameController.text.trim();
    Future<void>.delayed(AppMotion.feedbackDelay, () {
      nameController.dispose();
      for (final (String, TextEditingController) r in rows) {
        r.$2.dispose();
      }
    });
    if (saved == null || !mounted) return;
    if (!saved) {
      final int index = _profile.policies.indexWhere((p) => p.id == item!.id);
      final FlowPolicy? removed = index < 0 ? null : _profile.policies[index];
      _engine.deletePolicy(item!.id);
      if (removed == null) {
        showSkySnackBar(context, '流分类「${item.name}」已删除');
      } else {
        _showUndoSnackBar('流分类「${item.name}」已删除', () {
          if (_profile.policies.any((p) => p.id == removed.id)) return;
          final List<FlowPolicy> policies =
              List<FlowPolicy>.of(_profile.policies);
          policies.insert(index.clamp(0, policies.length), removed);
          _engine.applyProfile(_profile.copyWith(policies: policies));
        });
      }
      return;
    }
    if (item == null) {
      _engine.addFlowClassPolicy(_classFromConditions(
        'class-${DateTime.now().millisecondsSinceEpoch}',
        name,
        logic,
        values,
        null,
        invert: invert,
      ));
      showSkySnackBar(
          context,
          context.pick('流分类已保存并启用',
              'Flow class saved and enabled'));
    } else {
      _engine.updateFlowClass(
        item.id,
        flowClass: _classFromConditions(old!.id, name, logic, values, old,
            invert: invert),
        enablePolicy: saveAndEnable,
      );
      showSkySnackBar(
        context,
        saveAndEnable
            ? context.pick('流分类已保存，所属策略已启用',
                'Flow class saved; its policy is now enabled')
            : (policy != null && !policy.enabled
                ? context.pick(
                    '流分类已保存，但所属策略仍停用，不会生效',
                    'Flow class saved, but its policy is still '
                        'disabled and has no effect')
                : context.pick(
                    '流分类已保存', 'Flow class saved')),
      );
    }
  }

  /// Behaviour drawer (borrowed layout): the five dispositions are
  /// editable here, not read-only. Every policy gets a behaviour
  /// dropdown; edits stay local until 保存, 取消 discards them, so
  /// nothing silently rewrites shared state. Failover / load-balance
  /// write the bound pool's selector on save (pool mode is the
  /// compiled truth, same as the policy detail drawer).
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
                          '直接改每条策略的行为，点保存才生效，取消不改动。'
                          '故障转移 / 负载均衡只作用于该条策略，不影响共用同一出口池的其他策略。',
                          style: AppText.of(context).caption(),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        if (_profile.policies.isEmpty)
                          Text('暂无流策略，先到「流策略」新建。',
                              style: AppText.of(context).bodySmall())
                        else
                          for (final FlowPolicy policy in drawerPolicies)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: AppSpacing.s6),
                              // Name full-width with the behaviour
                              // dropdown under it at large text,
                              // instead of a fixed 132px dropdown
                              // squeezing the policy name.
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
                                if ((b == 'proxy' ||
                                        b == 'failover' ||
                                        b == 'loadBalance') &&
                                    _profile.poolById(policy.poolId) == null) {
                                  setSheetState(() =>
                                      error = '「${policy.name}」是代理类行为但没有出口池，'
                                          '先在流策略详情里选出口池');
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
    final List<FlowPolicy> policies = <FlowPolicy>[
      for (final FlowPolicy policy in _profile.policies)
        () {
          final String? b = draft[policy.id];
          if (b == null) return policy; // beyond drawer cap: unchanged
          final FlowAction action = switch (b) {
            'direct' => const FlowAction.direct(),
            'block' => const FlowAction.reject(),
            'dns' => const FlowAction.dns(),
            _ => const FlowAction.route(),
          };
          SelectorType selector = policy.selectorType;
          if (b == 'failover') {
            selector = SelectorType.failover;
          } else if (b == 'loadBalance') {
            selector = SelectorType.loadBalance;
          } else if (b == 'proxy' &&
              (selector == SelectorType.failover ||
                  selector == SelectorType.loadBalance)) {
            selector = SelectorType.auto;
          }
          return policy.copyWith(action: action, selectorType: selector);
        }(),
    ];
    _engine.applyProfile(_profile.copyWith(policies: policies));
    showSkySnackBar(context, '流行为已保存');
  }

  Widget _dropdownField<T>({
    required String label,
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        // itemHeight null: menu items (pool/class names) wrap
        // at their intrinsic height instead of ellipsizing
        // inside the fixed 48px item height.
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
                child: Text(
                  option.$2,
                  style: const TextStyle(fontSize: AppType.body),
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

  /// Policy detail drawer, observation-aligned fields: flow class /
  /// behaviour / exit-pool dropdowns, chain-proxy switch, fallback
  /// dropdown, enabled / log-hits switches, red delete. Fields with
  /// All fields map to real model fields; nothing is a placeholder.
  Future<void> _editPolicy(FlowPolicy? policy) async {
    final TextEditingController nameController =
        TextEditingController(text: policy?.name ?? '');
    String? classSourceId = policy?.id ??
        (_profile.policies.isEmpty ? null : _profile.policies.first.id);
    String behaviour = policy == null
        ? 'proxy'
        : policy.action.type == FlowActionType.dns
            ? 'dns'
            : _behaviourDefs
                .firstWhere(
                  (d) => d.$1 != 'proxy' && _policyHasBehaviour(policy, d.$1),
                  orElse: () => _behaviourDefs[1],
                )
                .$1;
    String poolId = _profile.poolById(policy?.poolId) != null
        ? policy!.poolId!
        : (_profile.pools.isEmpty ? '' : _profile.pools.first.id);
    SelectorType selector =
        policy == null ? SelectorType.auto : _selectorOfPolicy(policy);
    String? nodeId =
        _profile.poolById(poolId)?.selectedNodeId ?? policy?.selectedNodeId;
    bool enabled = policy?.enabled ?? true;
    bool chainOn = policy?.chainPoolId != null;
    String chainPoolId = policy?.chainPoolId ?? '';
    bool logHits = policy?.logHits ?? true;
    String fallback = policy?.fallbackDirect == true
        ? 'direct'
        : (_profile.poolById(policy?.fallbackPoolId) != null
            ? policy!.fallbackPoolId!
            : 'global');
    bool manualNode = selector == SelectorType.manual;
    String? error;
    String snapshot() => <Object?>[
          nameController.text,
          classSourceId,
          behaviour,
          poolId,
          selector,
          nodeId,
          enabled,
          chainOn,
          chainPoolId,
          logHits,
          fallback,
          manualNode,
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
              final ExitPool? pool = _profile.poolById(poolId);
              final List<ProxyNode> members =
                  pool == null ? <ProxyNode>[] : _engine.poolMembers(pool);
              final String? effectiveNodeId =
                  members.any((ProxyNode n) => n.id == nodeId)
                      ? nodeId
                      : (members.isEmpty ? null : members.first.id);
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
                          policy == null ? '新建流策略' : '流策略详情',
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
                        const SizedBox(height: AppSpacing.md),
                        if (_profile.policies.isEmpty)
                          Text(
                            '暂无流分类，先到「流分类」新建一个再来绑策略。',
                            style: AppText.of(context).bodySmall(),
                          )
                        else if (policy != null) ...<Widget>[
                          // Borrowed layout: Class is an editable
                          // dropdown. Picking another class adopts its
                          // matching conditions on save (new class id,
                          // no shared mutation); keeping the current
                          // one leaves conditions untouched.
                          _dropdownField<String>(
                            label: '流分类',
                            value: classSourceId ?? policy.id,
                            // Cap options on huge profiles; the
                            // current class is always present.
                            options: <(String, String)>[
                              if (!_profile.policies.take(200).any(
                                  (FlowPolicy p) =>
                                      p.id ==
                                      (classSourceId ??
                                          _profile.policies.first.id)))
                                (
                                  classSourceId ?? _profile.policies.first.id,
                                  _profile.policies
                                      .firstWhere((FlowPolicy p) =>
                                          p.id ==
                                          (classSourceId ??
                                              _profile.policies.first.id))
                                      .flowClass
                                      .name,
                                ),
                              for (final FlowPolicy p
                                  in _profile.policies.take(200))
                                (p.id, p.flowClass.name),
                            ],
                            onChanged: (String v) =>
                                setSheetState(() => classSourceId = v),
                          ),
                          // Detail gets the full width; the edit
                          // button sits under it instead of
                          // squeezing the detail into a capped
                          // two-line stub beside it.
                          Text(
                            _classDetail(_profile.policies
                                .firstWhere(
                                  (FlowPolicy p) =>
                                      p.id == (classSourceId ?? policy.id),
                                  orElse: () => policy,
                                )
                                .flowClass),
                            style: AppText.of(context).caption(),
                          ),
                          if ((classSourceId ?? policy.id) == policy.id)
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: () =>
                                    _leaveSheet(context, dirty, 'editClass'),
                                child: Text(
                                    context.pick('编辑匹配条件', 'Edit conditions')),
                              ),
                            ),
                        ] else
                          _dropdownField<String>(
                            label: '流分类（复制其匹配条件）',
                            value: classSourceId ?? _profile.policies.first.id,
                            // Cap options on huge profiles; the
                            // current class is always present.
                            options: <(String, String)>[
                              if (!_profile.policies.take(200).any(
                                  (FlowPolicy p) =>
                                      p.id ==
                                      (classSourceId ??
                                          _profile.policies.first.id)))
                                (
                                  classSourceId ?? _profile.policies.first.id,
                                  _profile.policies
                                      .firstWhere((FlowPolicy p) =>
                                          p.id ==
                                          (classSourceId ??
                                              _profile.policies.first.id))
                                      .flowClass
                                      .name,
                                ),
                              for (final FlowPolicy p
                                  in _profile.policies.take(200))
                                (p.id, p.flowClass.name),
                            ],
                            onChanged: (String v) =>
                                setSheetState(() => classSourceId = v),
                          ),
                        const SizedBox(height: AppSpacing.sm),
                        _dropdownField<String>(
                          label: '流行为',
                          value: behaviour,
                          options: <(String, String)>[
                            const ('proxy', '代理'),
                            const ('direct', '直连'),
                            const ('block', '拦截'),
                            const ('failover', '故障转移'),
                            const ('loadBalance', '负载均衡'),
                            if (behaviour == 'dns') const ('dns', 'DNS 处理'),
                          ],
                          onChanged: (String v) => setSheetState(() {
                            behaviour = v;
                            if (v == 'failover') {
                              selector = SelectorType.failover;
                            } else if (v == 'loadBalance') {
                              selector = SelectorType.loadBalance;
                            } else if (selector == SelectorType.failover ||
                                selector == SelectorType.loadBalance) {
                              selector = manualNode
                                  ? SelectorType.manual
                                  : SelectorType.auto;
                            }
                          }),
                        ),
                        if (behaviour == 'proxy' ||
                            behaviour == 'failover' ||
                            behaviour == 'loadBalance') ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          _dropdownField<String>(
                            label: '出口池',
                            value: poolId,
                            options: <(String, String)>[
                              ('', '（无出口池）'),
                              for (final ExitPool p in _profile.pools)
                                (p.id, p.name),
                            ],
                            onChanged: (String v) => setSheetState(() {
                              poolId = v;
                              nodeId = _profile.poolById(v)?.selectedNodeId;
                            }),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                              onPressed: () =>
                                  _leaveSheet(context, dirty, 'pools'),
                              child:
                                  Text(context.pick('管理出口池', 'Manage pools')),
                            ),
                          ),
                          // Per-policy selector, distinct from the
                          // pool's own 自动/智能/手动 in the pool
                          // expansion panel: saving here never
                          // rewrites the shared pool.
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.sm),
                            child: Text(
                              '本策略选择器（不改出口池）：只影响这条策略如何'
                              '在池内挑节点；出口池本身的模式在出口池展开区设置。',
                              style: AppText.of(context).caption(),
                            ),
                          ),
                          if (behaviour == 'proxy') ...<Widget>[
                            _switchRow(
                              title: '手动指定节点',
                              subtitle: '关则自动选最快；故障转移 / 负载均衡'
                                  '在上方流行为里选',
                              value: manualNode,
                              onChanged: (bool v) => setSheetState(() {
                                manualNode = v;
                                selector =
                                    v ? SelectorType.manual : SelectorType.auto;
                              }),
                            ),
                            if (manualNode) ...<Widget>[
                              Text(
                                pool == null
                                    ? '选择节点'
                                    : '选择节点（${pool.name} · ${members.length} 个）',
                                style: AppText.of(context).caption(),
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              if (members.isEmpty)
                                Text(
                                  '出口池里还没有节点。先到「代理」页导入订阅，'
                                  '再回来选手动节点；未选时走池内第一个可用出口。',
                                  style: AppText.of(context).bodySmall(),
                                )
                              else
                                Container(
                                  constraints:
                                      const BoxConstraints(maxHeight: 220),
                                  decoration: BoxDecoration(
                                    color: context.palette.surfaceMuted,
                                    borderRadius:
                                        BorderRadius.circular(AppRadius.tile),
                                    border: Border.all(
                                        color: context.palette.border),
                                  ),
                                  child: RadioGroup<String>(
                                    groupValue: effectiveNodeId,
                                    onChanged: (String? id) =>
                                        setSheetState(() => nodeId = id),
                                    child: ListView.builder(
                                      shrinkWrap: true,
                                      padding: const EdgeInsets.symmetric(
                                          vertical: AppSpacing.xs),
                                      itemCount: members.length,
                                      itemBuilder:
                                          (BuildContext context, int i) {
                                        final ProxyNode node = members[i];
                                        return InkWell(
                                          onTap: () => setSheetState(
                                              () => nodeId = node.id),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: AppSpacing.sm,
                                                vertical: AppSpacing.xxs),
                                            child: Row(
                                              children: <Widget>[
                                                Radio<String>(value: node.id),
                                                Expanded(
                                                  child: Text(
                                                    node.name,
                                                    style: AppText.of(context)
                                                        .bodySmall(),
                                                  ),
                                                ),
                                                TagChip(
                                                    label: node.protocol.name,
                                                    mono: true),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                            ] else
                              Text(
                                '自动：定期测速，始终使用延迟最低的节点。',
                                style: AppText.of(context).caption(),
                              ),
                          ] else
                            Text(
                              behaviour == 'failover'
                                  ? '故障转移：urltest 近似，频繁测速选当前最优，'
                                      '失效时快速切换（非按顺序转移）。'
                                  : '负载均衡：urltest 近似，频繁测速选当前最优；'
                                      '内核无真负载均衡，不分摊连接。',
                              style: AppText.of(context).caption(),
                            ),
                          const SizedBox(height: AppSpacing.sm),
                          _switchRow(
                            title: '链式代理（二跳）',
                            subtitle: '先经第二跳出口池拨号，再从本策略出口池出站',
                            value: chainOn,
                            onChanged: (bool v) =>
                                setSheetState(() => chainOn = v),
                          ),
                          if (chainOn) ...<Widget>[
                            _dropdownField<String>(
                              label: '第二跳出口池',
                              value: chainPoolId,
                              options: <(String, String)>[
                                ('', '（请选择）'),
                                for (final ExitPool p in _profile.pools)
                                  if (p.id != poolId) (p.id, p.name),
                              ],
                              onChanged: (String v) =>
                                  setSheetState(() => chainPoolId = v),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                        ],
                        const SizedBox(height: AppSpacing.sm),
                        _dropdownField<String>(
                          label: '兜底（本条出口池无可用节点时）',
                          value: fallback,
                          options: <(String, String)>[
                            ('global', '跟随全局兜底'),
                            ('direct', '直连'),
                            for (final ExitPool p in _profile.pools)
                              (p.id, '出口池 · ${p.name}'),
                          ],
                          onChanged: (String v) =>
                              setSheetState(() => fallback = v),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        _switchRow(
                          title: '启用',
                          subtitle: '停用后这条策略不参与匹配',
                          value: enabled,
                          onChanged: (bool v) =>
                              setSheetState(() => enabled = v),
                        ),
                        _switchRow(
                          title: '记录命中',
                          subtitle: '在命中诊断中统计这条策略出口的连接与流量',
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
                            _primaryButton('保存', () {
                              if (nameController.text.trim().isEmpty) {
                                setSheetState(() => error = '请填写策略名称');
                                return;
                              }
                              if (classSourceId == null) {
                                setSheetState(() => error = '暂无流分类可绑，先新建流分类');
                                return;
                              }
                              if ((behaviour == 'proxy' ||
                                      behaviour == 'failover' ||
                                      behaviour == 'loadBalance') &&
                                  poolId.isEmpty) {
                                setSheetState(() => error = '代理类行为需选择出口池');
                                return;
                              }
                              if (chainOn &&
                                  (chainPoolId.isEmpty ||
                                      chainPoolId == poolId)) {
                                setSheetState(
                                    () => error = '链式代理需选择与出口池不同的第二跳出口池');
                                return;
                              }
                              Navigator.of(context).pop('save');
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
    Future<void>.delayed(
      AppMotion.slow,
      nameController.dispose,
    );
    if (result == null || !mounted) return;
    if (result == 'pools') {
      _goTo('出口池');
      return;
    }
    if (result == 'editClass' && policy != null) {
      await _editClass(_LayerItem(
        policy.id,
        policy.flowClass.name,
        _classDetail(policy.flowClass),
        1,
      )..enabled = policy.enabled);
      return;
    }
    if (result == 'delete' && policy != null) {
      final int index = _profile.policies.indexWhere((p) => p.id == policy.id);
      _engine.deletePolicy(policy.id);
      _showUndoSnackBar('流策略「${policy.name}」已删除', () {
        if (_profile.policies.any((p) => p.id == policy.id)) return;
        final List<FlowPolicy> policies =
            List<FlowPolicy>.of(_profile.policies);
        policies.insert(index.clamp(0, policies.length), policy);
        _engine.applyProfile(_profile.copyWith(policies: policies));
      });
      return;
    }
    if (result != 'save' || classSourceId == null) return;

    final FlowPolicy? source = _profile.policies
        .where((FlowPolicy p) => p.id == classSourceId)
        .firstOrNull;
    if (source == null) return;
    final FlowClass flowClass = policy != null && classSourceId == policy.id
        ? policy.flowClass
        : FlowClass.fromJson(<String, dynamic>{
            ...source.flowClass.toJson(),
            'id': 'class-${DateTime.now().millisecondsSinceEpoch}',
            'name': policy == null ? name : source.flowClass.name,
          });
    final FlowAction action = switch (behaviour) {
      'direct' => const FlowAction.direct(),
      'block' => const FlowAction.reject(),
      'dns' => const FlowAction.dns(),
      _ => const FlowAction.route(),
    };
    final ExitPool? pool = _profile.poolById(poolId);
    final List<ProxyNode> members =
        pool == null ? <ProxyNode>[] : _engine.poolMembers(pool);
    final String? pickedNodeId = members.any((ProxyNode n) => n.id == nodeId)
        ? nodeId
        : (members.isEmpty ? null : members.first.id);
    final FlowPolicy saved = FlowPolicy(
      id: policy?.id ?? 'pol-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      flowClass: flowClass,
      action: action,
      poolId: pool?.id,
      selectorType: selector,
      selectedNodeId: pickedNodeId,
      enabled: enabled,
      priority: policy?.priority ?? 0,
      chainPoolId:
          chainOn && action.type == FlowActionType.route ? chainPoolId : null,
      logHits: logHits,
      fallbackPoolId:
          fallback == 'global' || fallback == 'direct' ? null : fallback,
      fallbackDirect: fallback == 'direct',
    );
    final List<FlowPolicy> policies = List<FlowPolicy>.of(_profile.policies);
    if (policy == null) {
      // Before the broad category policies, like new flow classes:
      // appending a specific rule behind them left it shadowed.
      policies.insert(newPolicyInsertionIndex(policies), saved);
    } else {
      final int index = policies.indexWhere((p) => p.id == policy.id);
      if (index < 0) return;
      policies[index] = saved;
    }
    _engine.applyProfile(_profile.copyWith(policies: policies));
    // Visual order is the match order: renumber priorities to match.
    _applyPolicyOrder(_profile.policies);
    // Selector stays on this policy only; the compiler clones a
    // group outbound when it differs from the pool's, so shared
    // pools are not rewritten.
    showSkySnackBar(
      context,
      selector == SelectorType.manual && pickedNodeId == null
          ? '流策略已保存；出口池暂无节点，导入订阅后再选节点'
          : '流策略已保存',
    );
  }

  /// Create / edit an exit pool through the unified editor shared
  /// with 代理 → 分组 (same sheet, same [ExitPool] model, every
  /// node individually selectable). Always prefill from the stored
  /// model, never from view state.
  Future<void> _editPool(_Pool? pool) async {
    final ExitPool? model = pool == null ? null : _profile.poolById(pool.id);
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
      ],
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
          if (_profile.poolById(model.id) == null) {
            _engine.upsertPool(model);
          }
        },
      );
      return;
    }
    final ExitPool saved = result.pool!;
    _engine.upsertPool(saved);
    final int members = _engine.poolMembers(saved).length;
    showSkySnackBar(context, '出口池「${saved.name}」已保存（$members 个成员）');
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
                          const TagChip(label: '★ 第一推荐')
                        else if (source == RulesetSource.dustinwin)
                          const TagChip(label: '第二推荐'),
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

  // ------------------------------------------------------------------
  // Custom rules: highest priority, domain suffix or IP/CIDR.
  // ------------------------------------------------------------------
  Widget _customRulesCard() {
    final List<CustomRule> rules = _profile.customRules;
    return _plainCard(
      child: Column(
        children: <Widget>[
          if (rules.isEmpty)
            // Compact empty state with the practical next step
            // right here (Wrap so 2x text stacks instead of
            // squeezing the button).
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Wrap(
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    '暂无自定义规则。添加后优先于所有流策略生效。',
                    style: AppText.of(context).caption(),
                  ),
                  _blackButton('添加自定义规则', _addCustomRule),
                ],
              ),
            ),
          for (int i = 0; i < rules.length; i++) ...<Widget>[
            Material(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              child: Container(
                padding: const EdgeInsets.fromLTRB(AppSpacing.lg,
                    AppSpacing.s14, AppSpacing.lg, AppSpacing.s14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.innerCard),
                  border: Border.all(color: context.palette.border),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            rules[i].value,
                            style: AppText.of(context).mono(
                              size: 12.5,
                              weight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.s3),
                          TagChip(
                            label: '${rules[i].isIp ? 'IP 段' : '域名后缀'} · '
                                '${_actionLabel(rules[i].action)}',
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('删除'),
                      onPressed: () async {
                        final CustomRule rule = rules[i];
                        if (!await _confirmDelete(
                          title: context.pick('删除自定义规则', 'Delete custom rule'),
                          body: context.pick(
                            '「${rule.value}」将被删除，删除后可撤销。',
                            '"${rule.value}" will be deleted. You can undo right after.',
                          ),
                        )) {
                          return;
                        }
                        if (!mounted) return;
                        final int index = _profile.customRules
                            .indexWhere((r) => r.id == rule.id);
                        _engine.deleteCustomRule(rule.id);
                        _showUndoSnackBar(
                          context.pick('自定义规则「${rule.value}」已删除',
                              'Deleted rule "${rule.value}"'),
                          () {
                            if (_profile.customRules
                                .any((r) => r.id == rule.id)) {
                              return;
                            }
                            final List<CustomRule> restored =
                                List<CustomRule>.of(_profile.customRules);
                            restored.insert(
                                index.clamp(0, restored.length), rule);
                            _engine.applyProfile(
                                _profile.copyWith(customRules: restored));
                          },
                        );
                      },
                      icon: const Icon(Icons.delete_outline, size: 18),
                      color: context.palette.textSecondary,
                    ),
                    skyIosSwitch(
                      context,
                      value: rules[i].enabled,
                      onChanged: (bool v) =>
                          _engine.setCustomRuleEnabled(rules[i].id, v),
                    ),
                  ],
                ),
              ),
            ),
            if (i != rules.length - 1)
              const SizedBox(height: AppSpacing.cardGap),
          ],
        ],
      ),
    );
  }

  Future<void> _addCustomRule() async {
    final Map<String, String>? result = await _showEditorSheet(
      title: '添加自定义规则',
      fields: const <_Field>[
        _Field('name', '域名或 IP/CIDR', '', hint: '例如 example.com 或 1.2.3.0/24'),
        _Field('action', '处置', '代理', options: <String>['代理', '直连', '拦截']),
      ],
    );
    if (result == null || !mounted) return;
    final FlowActionType action = switch (result['action']) {
      '直连' => FlowActionType.direct,
      '拦截' => FlowActionType.reject,
      _ => FlowActionType.route,
    };
    _engine.addCustomRule(result['name']!.trim(), action);
    showSkySnackBar(context, '自定义规则已添加（最高优先级）');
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
                                    '「${ruleSet.name}」将被删除并解除分类绑定，删除后可撤销。',
                                    '"${ruleSet.name}" will be deleted and unbound from classes. You can undo right after.',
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

  /// Generic editor sheet: text fields and single-choice chip fields,
  /// save returns a value map, delete returns `{'__delete': '1'}`.
  Future<Map<String, String>?> _showEditorSheet({
    required String title,
    required List<_Field> fields,
    bool canDelete = false,
    Map<String, String> initialChoices = const <String, String>{},

    /// Optional section rendered below the fields; receives the live
    /// choices map and a setter, so it can react to chip changes
    /// (e.g. the manual-mode node picker in the policy editor).
    Widget Function(
      BuildContext context,
      Map<String, String> choices,
      void Function(String key, String value) setChoice,
    )? extraBuilder,
  }) async {
    final Map<String, TextEditingController> controllers =
        <String, TextEditingController>{
      for (final _Field f in fields)
        if (f.options == null) f.key: TextEditingController(text: f.initial),
    };
    final Map<String, String> choices = <String, String>{
      for (final _Field f in fields)
        if (f.options != null) f.key: f.initial,
      ...initialChoices,
    };
    final Map<String, String> initialChoicesSnapshot =
        Map<String, String>.of(choices);
    bool dirty() =>
        controllers.entries.any((MapEntry<String, TextEditingController> e) =>
            e.value.text !=
            fields.firstWhere((_Field f) => f.key == e.key).initial) ||
        choices.entries.any((MapEntry<String, String> e) =>
            initialChoicesSnapshot[e.key] != e.value);
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _draftGuard(
          sheetContext: sheetContext,
          dirty: () => dirty(),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              final bool nameOk = controllers['name'] == null ||
                  controllers['name']!.text.trim().isNotEmpty;
              return Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.72,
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
                        Text(title, style: AppText.of(context).sectionTitle()),
                        const SizedBox(height: AppSpacing.md),
                        for (final _Field field in fields) ...<Widget>[
                          if (field.options != null) ...<Widget>[
                            Text(
                              field.label,
                              style: AppText.of(context).caption(),
                            ),
                            const SizedBox(height: AppSpacing.xs),
                          ],
                          if (field.options != null)
                            ChoiceChips(
                              options: field.options!,
                              selected: choices[field.key]!,
                              onSelected: (String v) =>
                                  setSheetState(() => choices[field.key] = v),
                            )
                          else
                            TextField(
                              controller: controllers[field.key],
                              maxLines: 1,
                              onChanged: (_) => setSheetState(() {}),
                              decoration: skyInputDecoration(
                                context,
                                label: field.label,
                                hint: field.hint,
                              ),
                            ),
                          const SizedBox(height: AppSpacing.md),
                        ],
                        if (extraBuilder != null)
                          extraBuilder(
                            context,
                            choices,
                            (String key, String value) =>
                                setSheetState(() => choices[key] = value),
                          ),
                        Row(
                          children: <Widget>[
                            if (canDelete)
                              TextButton(
                                onPressed: () async {
                                  if (await _confirmDelete(
                                    title: context.pick('确认删除', 'Delete?'),
                                    body: context.pick(
                                      '删除后将立即保存此改动。',
                                      'This deletion will be saved right away.',
                                    ),
                                  )) {
                                    if (context.mounted) {
                                      Navigator.of(context).pop(
                                          <String, String>{'__delete': '1'});
                                    }
                                  }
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
                              opacity: nameOk ? 1 : 0.4,
                              child: _primaryButton('保存', () {
                                if (!nameOk) return;
                                Navigator.of(context).pop(<String, String>{
                                  for (final MapEntry<String,
                                          TextEditingController> e
                                      in controllers.entries)
                                    e.key: e.value.text.trim(),
                                  ...choices,
                                });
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
    Future<void>.delayed(AppMotion.slow, () {
      for (final TextEditingController c in controllers.values) {
        c.dispose();
      }
    });
    return result;
  }
}

/// A named row in one of the four layers.
class _LayerItem {
  _LayerItem(this.id, this.name, this.detail, this.refCount);

  final String id;
  String name;
  String detail;
  final int refCount;
  bool enabled = true;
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

/// One field in the generic editor sheet.
class _Field {
  const _Field(
    this.key,
    this.label,
    this.initial, {
    this.hint,
    this.options,
  });

  final String key;
  final String label;
  final String initial;
  final String? hint;
  final List<String>? options;
}
