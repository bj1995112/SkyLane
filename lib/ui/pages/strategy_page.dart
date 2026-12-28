import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../core/ruleset_sources.dart';
import '../../data/app_store.dart' show SubscriptionTemplate;
import '../../data/node_view.dart';
import '../../platform/installed_apps.dart';
import '../mock_data.dart';
import '../widgets/app_picker_sheet.dart';
import '../widgets/common_widgets.dart';
import '../widgets/status_dot.dart';
import 'settings_page.dart' show skyIosSwitch, skyOutlineInputDecoration;

/// 03 策略 — four-layer routing model with sub-pages:
/// 总览 / 出口池 / 规则集 / 流分类 / 流行为 / 流策略 / 路由链 /
/// 命中分析 / 匹配模拟.
///
/// Layout follows the measured component spec (390-wide reference):
/// strategy tiles are a 2-column grid (~44% of screen width each,
/// gap 12, radius 20, padding 18, 32px icon tile, 26px count,
/// 18px title, 13px subtitle), cards radius 20 / padding 18,
/// inner cards radius 18, list rows ~64px with 18/14 padding.
/// All copy is SkyLane's own; data comes from the live engine model.
class StrategyPage extends StatefulWidget {
  const StrategyPage({super.key, required this.engine, this.initialSubPage});

  final EngineController engine;

  /// Optional sub-page to open first (deep links / screenshot harness).
  final String? initialSubPage;

  @override
  State<StrategyPage> createState() => _StrategyPageState();
}

class _StrategyPageState extends State<StrategyPage> {
  late String _subPage = widget.initialSubPage ?? '总览';
  EngineController get _engine => widget.engine;
  RoutingProfile get _profile => _engine.profile;

  final TextEditingController _simController =
      TextEditingController(text: 'chat.openai.com');
  final TextEditingController _ruleSetSearch = TextEditingController();
  final TextEditingController _classSearch = TextEditingController();
  final TextEditingController _policySearch = TextEditingController();
  String _ruleSetQuery = '';
  String _classQuery = '';
  String _policyQuery = '';
  bool _simWhy = false;
  _SimResult? _simResult;
  String? _simError;

  /// Expanded pool ids (view-only state).
  final Set<String> _expandedPools = <String>{};

  static String _selectorLabel(SelectorType type) => switch (type) {
        SelectorType.auto => '自动',
        SelectorType.manual => '手动',
        SelectorType.failover => '故障转移',
        SelectorType.loadBalance => '负载均衡',
      };

  static SelectorType _selectorOf(String label) => switch (label) {
        '手动' => SelectorType.manual,
        '故障转移' => SelectorType.failover,
        '负载均衡' => SelectorType.loadBalance,
        _ => SelectorType.auto,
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
    ('direct', '直连', '不经过代理出口，直接从本机发出', Icons.arrow_forward, Color(0xFF3E9B4F)),
    ('proxy', '代理', '交给出口池挑选一个代理出口转发', Icons.alt_route, Color(0xFF4F46E5)),
    ('block', '拦截', '拒绝连接，让应用尽快失败', Icons.block, Color(0xFFD64545)),
    ('failover', '故障转移', '代理出口失效时自动换一个', Icons.swap_horiz, Color(0xFFD97706)),
    ('loadBalance', '负载均衡', '在出口池节点之间分摊连接', Icons.balance, Color(0xFF0891B2)),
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

  SelectorType _selectorOfPolicy(FlowPolicy policy) =>
      _profile.poolById(policy.poolId)?.selectorType ?? policy.selectorType;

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

  List<_RuleSet> get _ruleSets {
    final Map<String, RuleSetRef> byLogical = <String, RuleSetRef>{};
    for (final RuleSetRef r in _profile.ruleSets) {
      byLogical.putIfAbsent(r.logicalTag, () => r);
    }
    return byLogical.values.map((RuleSetRef ref) {
      final int refs = _profile.policies
          .where((p) => p.flowClass.ruleSetTags.contains(ref.logicalTag))
          .length;
      final String size = ref.sizeBytes == null
          ? ''
          : ' · ${(ref.sizeBytes! / 1024).toStringAsFixed(ref.sizeBytes! >= 102400 ? 0 : 1)} KB';
      final String host = Uri.tryParse(ref.url ?? '')?.host ?? '';
      final String source = ref.lastSource == null
          ? (host.isEmpty
              ? ''
              : ' · ${host == 'raw.githubusercontent.com' ? 'GitHub raw' : host}')
          : ' · 经 ${ref.lastSource}';
      final bool unsupported =
          _engine.unsupportedRuleSetTags.contains(ref.logicalTag);
      return _RuleSet(
        ref.logicalTag,
        ref.logicalTag,
        unsupported
            ? '该来源不支持 · 保留原地址'
            : (ref.path != null && ref.path!.isNotEmpty
                ? '本地缓存 · .srs'
                : '远程 · .srs'),
        _profile.ruleSets.where((r) => r.logicalTag == ref.logicalTag).length,
        (ref.updatedAt == null
                ? '尚未下载'
                : '更新于 ${ref.updatedAt!.month}/${ref.updatedAt!.day} '
                    '${ref.updatedAt!.hour.toString().padLeft(2, '0')}:'
                    '${ref.updatedAt!.minute.toString().padLeft(2, '0')}') +
            size +
            source,
        refs,
      )
        // A category counts as on when any source variant is
        // checked; toggling it adjusts every variant at once.
        ..enabled = _profile.ruleSets
            .any((r) => r.logicalTag == ref.logicalTag && r.enabled)
        ..enabledCount = _profile.ruleSets
            .where((r) => r.logicalTag == ref.logicalTag && r.enabled)
            .length;
    }).toList();
  }

  /// Route chain = enabled policies in compile order.
  List<RouteChainStep> get _chain => _profile.policies
      .map((FlowPolicy policy) => RouteChainStep(
            id: policy.id,
            title: policy.name,
            detail: _classDetail(policy.flowClass),
            action: _actionLabel(policy.action.type),
          ))
      .toList();

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onEngineChanged);
  }

  void _onEngineChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onEngineChanged);
    _simController.dispose();
    _ruleSetSearch.dispose();
    _classSearch.dispose();
    _policySearch.dispose();
    super.dispose();
  }

  int get _availableExits => _engine.nodes.length;

  @override
  Widget build(BuildContext context) {
    final bool overview = _subPage == '总览';
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        if (overview) ...<Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Text(
                  '策略',
                  style: AppText.of(context)
                      .pageTitle()
                      .copyWith(fontSize: 32, height: 1.15),
                ),
              ),
              _healthCapsule(),
              const SizedBox(width: 8),
              Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: _showTemplates,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(color: context.palette.primarySolid),
                    ),
                    child: Text(
                      '模板',
                      style: TextStyle(
                        color: context.palette.primarySolid,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
        ] else ...<Widget>[
          _subHeader(),
          const SizedBox(height: 18),
        ],
        ..._subPageContent(),
      ],
    );
  }

  /// Health = enabled policies (60%) + enabled rule-sets (25%) +
  /// having usable exit nodes (15%), all from the live model.
  double get _healthFraction {
    final int totalPolicies = _profile.policies.length;
    final double policyPart = totalPolicies == 0
        ? 0
        : _profile.policies.where((p) => p.enabled).length / totalPolicies;
    final int totalSets = _ruleSets.length;
    final double setPart = totalSets == 0
        ? 1
        : _ruleSets.where((_RuleSet r) => r.enabled).length / totalSets;
    final double nodePart = _engine.nodes.isEmpty ? 0 : 1;
    return policyPart * 0.6 + setPart * 0.25 + nodePart * 0.15;
  }

  Widget _healthCapsule() {
    final int percent = (_healthFraction * 100).round();
    final Color dot = percent >= 80
        ? context.palette.success
        : (percent >= 50 ? context.palette.warning : context.palette.danger);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: context.palette.surface,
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
              color: dot,
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(color: dot.withValues(alpha: 0.45), blurRadius: 7),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '配置健康 $percent%',
            style: AppText.of(context)
                .bodySmall(
                  context.palette.textSecondary,
                )
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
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
        // Reference order: traffic, 2x2 core tiles, templates,
        // simulator. The extra entry tiles (pools / chain / hits /
        // custom rules) sit below so the first screen matches.
        return <Widget>[
          _howItWorksCard(),
          const SizedBox(height: AppSpacing.cardGap),
          _trafficCard(),
          const SizedBox(height: AppSpacing.cardGap),
          _overviewTiles(more: false),
          const SizedBox(height: AppSpacing.cardGap),
          _presetsCard(),
          const SizedBox(height: AppSpacing.cardGap),
          _simulatorCard(),
          const SizedBox(height: AppSpacing.cardGap),
          _overviewTiles(more: true),
        ];
    }
  }

  /// Sub-page header, observation-aligned: blue text back link on the
  /// left, large title + grey subtitle, blue outlined "+新建" capsule
  /// top-right (only where creating is a real operation).
  Widget _subHeader() {
    final (String subtitle, String? actionLabel, VoidCallback? onAction) =
        switch (_subPage) {
      '规则集' => ('预定义的流量规则集合，供流分类引用', '添加', () => _editRuleSet(null)),
      '流分类' => ('按特征把连接归入用途分组', '新建', () => _editClass(null)),
      '流行为' => ('命中分类后，对连接的五种处置方式', null, null),
      '流策略' => ('分类与处置的绑定，靠前先匹配', '新建', () => _editPolicy(null)),
      '出口池' => ('候选出口集合，选择器决定池内如何挑节点', '新建', () => _editPool(null)),
      '自定义规则' => ('优先级最高的手动规则', '添加', _addCustomRule),
      '路由链' => ('编译后的真实匹配顺序，自上而下首中即停', null, null),
      '命中分析' => ('每个出口的命中次数与流量', null, null),
      '匹配模拟' => ('输入域名，看看它会走哪条策略', null, null),
      _ => ('', null, null),
    };
    final Color blue = context.palette.primarySolid;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InkWell(
          onTap: () => _goTo('总览'),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.chevron_left, size: 20, color: blue),
                Text(
                  '策略',
                  style: TextStyle(
                    color: blue,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _subPage,
                    style: AppText.of(context)
                        .pageTitle()
                        .copyWith(fontSize: 30, height: 1.15),
                  ),
                  const SizedBox(height: 4),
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
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: onAction,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(color: blue),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.add, size: 16, color: blue),
                        const SizedBox(width: 3),
                        Text(
                          actionLabel,
                          style: TextStyle(
                            color: blue,
                            fontSize: 14,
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
        borderRadius: BorderRadius.circular(12),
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

  void _goTo(String page) => setState(() => _subPage = page);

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
            style: AppText.of(context)
                .sectionTitle()
                .copyWith(fontSize: 19, fontWeight: FontWeight.w700),
          ),
        ),
        if (trailing != null) trailing,
      ],
    );
  }

  Future<void> _showTemplates() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (BuildContext sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
            child: _presetsCard(),
          ),
        ),
      ),
    );
  }

  Widget _howItWorksCard() {
    const List<(String, String, IconData, Color)> steps =
        <(String, String, IconData, Color)>[
      ('1 · 流分类', '按域名、IP、应用或规则集把连接归类', Icons.hub_outlined, Color(0xFF4F46E5)),
      ('2 · 流行为', '决定代理、直连、拦截或故障转移', Icons.alt_route, Color(0xFF0891B2)),
      (
        '3 · 出口池',
        '代理流量从候选节点里挑一个出口',
        Icons.group_work_outlined,
        Color(0xFF3E9B4F)
      ),
    ];
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader('工作原理'),
          const SizedBox(height: 14),
          for (int i = 0; i < steps.length; i++) ...<Widget>[
            Row(
              children: <Widget>[
                _iconTile(steps[i].$3, steps[i].$4),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(steps[i].$1,
                          style: AppText.of(context)
                              .body()
                              .copyWith(fontWeight: FontWeight.w600)),
                      Text(steps[i].$2, style: AppText.of(context).caption()),
                    ],
                  ),
                ),
              ],
            ),
            if (i != steps.length - 1) const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }

  Widget _emptyState(IconData icon, String title, String subtitle,
      {String? actionLabel, VoidCallback? onAction}) {
    return _plainCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Column(
          children: <Widget>[
            _iconTile(icon, context.palette.primarySolid, size: 48),
            const SizedBox(height: 12),
            Text(title,
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(subtitle,
                textAlign: TextAlign.center,
                style: AppText.of(context).caption()),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(height: 14),
              _blackButton(actionLabel, onAction),
            ],
          ],
        ),
      ),
    );
  }

  Widget _trafficCard() {
    final List<FlowPolicy> enabled =
        _profile.policies.where((p) => p.enabled).toList();
    int countOf(Set<FlowActionType> types) =>
        enabled.where((p) => types.contains(p.action.type)).length;
    final int proxy = countOf(<FlowActionType>{FlowActionType.route});
    final int direct = countOf(<FlowActionType>{FlowActionType.direct});
    final int block =
        countOf(<FlowActionType>{FlowActionType.block, FlowActionType.reject});
    final int total = proxy + direct + block;
    double share(int n) => total == 0 ? 0 : n / total;
    final int coverage = _profile.policies.isEmpty
        ? 0
        : (enabled.length / _profile.policies.length * 100).round();
    final Color proxyColor = context.palette.primarySolid;
    final Color directColor = const Color(0xFF3E9B4F);
    final Color blockColor = const Color(0xFFD64545);
    Widget legend(Color color, String label, int n) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3.5),
            ),
          ),
          const SizedBox(width: 7),
          Text(
            '$label $n 条 · ${(share(n) * 100).round()}%',
            style: AppText.of(context).bodySmall(
              context.palette.textSecondary,
            ),
          ),
        ],
      );
    }

    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader(
            '策略去向分布',
            trailing: Text(
              '已启用  $coverage%',
              style: AppText.of(context).bodySmall(
                context.palette.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: 18),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: SizedBox(
              height: 13,
              child: Row(
                children: <Widget>[
                  if (proxy > 0)
                    Expanded(
                      flex: proxy,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: <Color>[
                              context.palette.primaryGradientMid,
                              context.palette.primaryGradientEnd,
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (direct > 0)
                    Expanded(
                      flex: direct,
                      child: Container(color: directColor),
                    ),
                  if (block > 0)
                    Expanded(
                      flex: block,
                      child: Container(color: blockColor),
                    ),
                  if (total == 0)
                    Expanded(
                      child: Container(color: context.palette.surfaceMuted),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: <Widget>[
              legend(proxyColor, '代理', proxy),
              legend(directColor, '直连', direct),
              legend(blockColor, '拦截', block),
            ],
          ),
        ],
      ),
    );
  }

  Widget _overviewTiles({required bool more}) {
    final List<_Tile> main = <_Tile>[
      _Tile('规则集', '${_ruleSets.length}', '预定义的流量规则',
          Icons.format_list_bulleted, AppColors.accent, '规则集'),
      _Tile('流分类', '${_profile.policies.length}', '按特征将流量分类',
          Icons.hub_outlined, AppColors.accent, '流分类'),
      _Tile('流行为', '${_behaviourDefs.length}', '代理 · 直连 · 拦截', Icons.refresh,
          AppColors.accent, '流行为'),
      _Tile('流策略', '${_profile.policies.length}', '流量转发策略', Icons.alt_route,
          AppColors.accent, '流策略'),
    ];
    final List<_Tile> moreTiles = <_Tile>[
      _Tile('出口池', '${_pools.length}', '候选出口集合 · $_availableExits 节点',
          Icons.group_work_outlined, AppColors.accent, '出口池'),
      _Tile('路由链', '${_chain.length}', '策略匹配顺序', Icons.account_tree_outlined,
          AppColors.accent, '路由链'),
      _Tile('命中分析', '${_profile.policies.where((p) => p.enabled).length}',
          '逐出口命中统计', Icons.bar_chart_outlined, AppColors.accent, '命中分析'),
      _Tile('自定义规则', '${_profile.customRules.length}', '最高优先级手动规则',
          Icons.tune_outlined, AppColors.accent, '自定义规则'),
    ];
    Widget grid(List<_Tile> tiles) {
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final int columns = constraints.maxWidth >= 760 ? 4 : 2;
          const double gap = AppSpacing.cardGap;
          final double tileWidth =
              (constraints.maxWidth - gap * (columns - 1)) / columns;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: tiles
                .map((tile) => SizedBox(width: tileWidth, child: _tile(tile)))
                .toList(),
          );
        },
      );
    }

    return grid(more ? moreTiles : main);
  }

  Widget _arrow() => Icon(
        Icons.arrow_forward,
        size: 14,
        color: context.palette.textMuted,
      );

  Widget _tile(_Tile tile) {
    final Color primary = context.palette.primarySolid;
    return Material(
      color: context.palette.surface,
      borderRadius: BorderRadius.circular(AppRadius.tile),
      child: InkWell(
        onTap: () => _goTo(tile.target),
        borderRadius: BorderRadius.circular(AppRadius.tile),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.cardPadding),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.tile),
            border: Border.all(color: context.palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Container(
                    width: AppSpacing.iconTile,
                    height: AppSpacing.iconTile,
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(tile.icon, size: 18, color: primary),
                  ),
                  const Spacer(),
                  Text(
                    tile.count,
                    style: TextStyle(
                      fontSize: 26,
                      height: 1.1,
                      fontWeight: FontWeight.w700,
                      color: primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                tile.label,
                style: AppText.of(context)
                    .sectionTitle()
                    .copyWith(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      tile.detail,
                      style: AppText.of(context)
                          .bodySmall(
                            context.palette.textSecondary,
                          )
                          .copyWith(fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    size: 17,
                    color: context.palette.textMuted,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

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
                style: AppText.of(context)
                    .sectionTitle()
                    .copyWith(fontSize: 19, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  '方案导入与切换',
                  style: AppText.of(context).bodySmall(
                    context.palette.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Material(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: InkWell(
                  onTap: _importTemplate,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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
                        const SizedBox(width: 8),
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
          const SizedBox(height: 18),
          if (_engine.subscriptionTemplates.isNotEmpty) ...<Widget>[
            Text(
              '订阅模板',
              style: AppText.of(context)
                  .bodySmall(context.palette.textSecondary)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            for (final SubscriptionTemplate template
                in _engine.subscriptionTemplates) ...<Widget>[
              _subscriptionTemplateRow(template),
              const SizedBox(height: AppSpacing.cardGap),
            ],
            Text(
              '内置模板',
              style: AppText.of(context)
                  .bodySmall(context.palette.textSecondary)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
          ],
          for (int i = 0; i < _engine.presets.length; i++) ...<Widget>[
            _presetRow(_engine.presets[i]),
            if (i != _engine.presets.length - 1)
              const SizedBox(height: AppSpacing.cardGap),
          ],
          if (_engine.hasSnapshot) ...<Widget>[
            const SizedBox(height: AppSpacing.cardGap),
            OutlinedButton.icon(
              onPressed: () {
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
      onDelete: () {
        _engine.deleteSubscriptionTemplate(template.id);
        showSkySnackBar(context, '已删除订阅模板「${template.name}」');
      },
    );
  }

  Widget _presetRow(
    RoutingProfile preset, {
    String? subtitleOverride,
    VoidCallback? onApply,
    VoidCallback? onDelete,
  }) {
    final bool selected = preset.id == _engine.activePresetId;
    final Color primary = context.palette.primarySolid;
    final int setCount =
        preset.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet().length;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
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
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              if (selected)
                Container(
                  width: 30,
                  height: 30,
                  decoration:
                      BoxDecoration(color: primary, shape: BoxShape.circle),
                  child: const Icon(Icons.check, size: 18, color: Colors.white),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            subtitleOverride ??
                '$setCount 规则集 / ${preset.policies.length} 策略 · '
                    '${preset.description.isEmpty ? '流分类分流' : preset.description}',
            style: AppText.of(context).bodySmall(
              context.palette.textSecondary,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              Material(
                color: selected
                    ? primary.withValues(alpha: 0.16)
                    : primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(13),
                child: InkWell(
                  onTap: () {
                    if (selected) {
                      showSkySnackBar(context, '模板「${preset.name}」已在使用中');
                      return;
                    }
                    if (onApply != null) {
                      onApply();
                    } else {
                      _engine.selectPreset(preset.id);
                    }
                    showSkySnackBar(
                      context,
                      '已应用模板「${preset.name}」'
                      '${_engine.connected ? '，内核已热重载' : ''}',
                    );
                  },
                  borderRadius: BorderRadius.circular(13),
                  child: Container(
                    height: 40,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(13),
                      border:
                          Border.all(color: primary.withValues(alpha: 0.45)),
                    ),
                    child: Text(
                      '应用',
                      style: TextStyle(
                        color: primary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Material(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(13),
                child: InkWell(
                  onTap: () => _previewTemplate(preset),
                  borderRadius: BorderRadius.circular(13),
                  child: Container(
                    height: 40,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: context.palette.border),
                    ),
                    child: Text(
                      '预览',
                      style: AppText.of(context)
                          .bodySmall()
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ),
              if (onDelete != null) ...<Widget>[
                const SizedBox(width: 10),
                Material(
                  color: context.palette.surface,
                  borderRadius: BorderRadius.circular(13),
                  child: InkWell(
                    onTap: onDelete,
                    borderRadius: BorderRadius.circular(13),
                    child: Container(
                      height: 40,
                      width: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: context.palette.border),
                      ),
                      child: const Icon(Icons.delete_outline,
                          size: 18, color: Color(0xFFD64545)),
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

  void _previewTemplate(RoutingProfile preset) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.72,
            ),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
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
                const SizedBox(height: 18),
                Text(
                  preset.name,
                  style: AppText.of(context)
                      .sectionTitle()
                      .copyWith(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  '${preset.description} · 规则集 '
                  '${preset.ruleSets.map((r) => r.logicalTag).toSet().length} 个'
                  ' · 策略 ${preset.policies.length} 条'
                  ' · 出口池 ${preset.pools.length} 个',
                  style: AppText.of(context).bodySmall(
                    context.palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                for (final FlowPolicy policy in preset.policies)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: <Widget>[
                        StatusDot(
                          color: policy.enabled
                              ? context.palette.success
                              : context.palette.textMuted,
                          size: 7,
                        ),
                        const SizedBox(width: 10),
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
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _importTemplate() async {
    final TextEditingController controller = TextEditingController();
    final String? text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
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
                const SizedBox(height: 18),
                Text(
                  '导入策略模板',
                  style: AppText.of(context)
                      .sectionTitle()
                      .copyWith(fontSize: 19, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  '粘贴模板 JSON（RoutingProfile 格式），导入前会自动保存当前方案快照。',
                  style: AppText.of(context).bodySmall(
                    context.palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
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
                const SizedBox(height: 14),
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
                    const SizedBox(width: 10),
                    _primaryButton(
                      '导入',
                      () => Navigator.of(sheetContext).pop(controller.text),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    controller.dispose();
    if (text == null || text.trim().isEmpty || !mounted) return;
    try {
      final Object? decoded = jsonDecode(text);
      if (decoded is! Map) throw const FormatException('不是 JSON 对象');
      final RoutingProfile profile =
          RoutingProfile.fromJson(decoded.cast<String, dynamic>());
      if (profile.policies.isEmpty) {
        throw const FormatException('模板不含策略');
      }
      _engine.importProfile(profile);
      showSkySnackBar(
        context,
        '已导入模板「${profile.name}」'
        '${_engine.connected ? '，内核已热重载' : ''}',
      );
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
    final String? storedNodeId =
        model?.selectedNodeId ?? policy?.selectedNodeId;
    // A stored pick that left the pool falls back to the first
    // member, which is also the compiler's selector default.
    final String? selectedNodeId =
        members.any((ProxyNode n) => n.id == storedNodeId)
            ? storedNodeId
            : (members.isEmpty ? null : members.first.id);
    final ProxyNode? currentNode =
        members.where((ProxyNode n) => n.id == selectedNodeId).firstOrNull;
    // No latency data source yet: never invent a fastest node.
    final String currentLabel = members.isEmpty
        ? '暂无节点'
        : selector == SelectorType.manual
            ? '当前 ${currentNode?.name ?? '未选'}'
            : '最快 待测速';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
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
                      refCount == 0 ? '未被引用 · 健康待测速' : '引用 $refCount 条 · 健康待测速',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              skyIosSwitch(
                context,
                value: pool.enabled,
                onChanged: policy == null
                    ? null
                    : (bool v) {
                        for (final FlowPolicy bound in _profile.policies
                            .where((p) => p.poolId == pool.id)) {
                          _engine.setPolicyEnabled(bound.id, v);
                        }
                      },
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
          if (pool.expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text('选择器', style: AppText.of(context).caption()),
            const SizedBox(height: AppSpacing.xs),
            ChoiceChips(
              options: const <String>['自动', '手动', '故障转移', '负载均衡'],
              selected: _selectorLabel(selector),
              onSelected: (String label) {
                _engine.setPoolSelector(
                  pool.id,
                  selectorType: _selectorOf(label),
                  selectedNodeId: selectedNodeId,
                );
                showSkySnackBar(
                  context,
                  '「${pool.name}」选择器已切换为$label',
                );
              },
            ),
            const SizedBox(height: AppSpacing.sm),
            if (candidates.isEmpty)
              Text('暂无成员节点', style: AppText.of(context).caption()),
            for (final ProxyNode node in candidates)
              _poolMemberRow(
                pool: pool,
                node: node,
                selector: selector,
                selectedNodeId: selectedNodeId,
                excluded: excludedIds.contains(node.id),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => _editPool(pool),
                child: const Text('编辑出口池'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _poolMemberRow({
    required _Pool pool,
    required ProxyNode node,
    required SelectorType selector,
    required String? selectedNodeId,
    required bool excluded,
  }) {
    final bool picked =
        selector == SelectorType.manual && node.id == selectedNodeId;
    final Color nameColor =
        excluded ? context.palette.textMuted : context.palette.textPrimary;
    return Material(
      color: picked
          ? AppColors.accent.withValues(alpha: 0.12)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.tile),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.tile),
        onTap: selector == SelectorType.manual && !excluded
            ? () => _engine.setPoolSelector(
                  pool.id,
                  selectorType: SelectorType.manual,
                  selectedNodeId: node.id,
                )
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Row(
            children: <Widget>[
              if (selector == SelectorType.manual && !excluded)
                Radio<String>(
                  value: node.id,
                  groupValue: selectedNodeId,
                  onChanged: (String? id) {
                    if (id == null) return;
                    _engine.setPoolSelector(
                      pool.id,
                      selectorType: SelectorType.manual,
                      selectedNodeId: id,
                    );
                  },
                )
              else ...<Widget>[
                StatusDot(
                  color: excluded ? AppColors.neutral : AppColors.accent,
                  size: 6,
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              Expanded(
                child: Text(
                  node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(context).bodySmall(nameColor).copyWith(
                        fontWeight: picked ? FontWeight.w600 : FontWeight.w400,
                        decoration:
                            excluded ? TextDecoration.lineThrough : null,
                      ),
                ),
              ),
              if (picked) ...<Widget>[
                Icon(Icons.check_circle, size: 16, color: AppColors.accent),
                const SizedBox(width: AppSpacing.sm),
              ],
              Flexible(
                child: Text(
                  node.protocol.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.of(context).mono(
                    size: 11.5,
                    color: context.palette.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                excluded
                    ? '已排除'
                    : selector == SelectorType.manual
                        ? (node.region ?? '--')
                        : '${node.region ?? '--'} · 待测速',
                style: AppText.of(context).mono(
                  size: 11.5,
                  color: context.palette.textMuted,
                ),
              ),
              IconButton(
                tooltip: excluded ? '恢复节点' : '排除节点',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  _engine.setPoolNodeExcluded(pool.id, node.id, !excluded);
                  showSkySnackBar(
                    context,
                    excluded
                        ? '${node.name} 已恢复到「${pool.name}」'
                        : '${node.name} 已从「${pool.name}」排除',
                  );
                },
                icon: Icon(
                  excluded
                      ? Icons.add_circle_outline
                      : Icons.remove_circle_outline,
                  size: 18,
                ),
                color: context.palette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Rule sets: name / type / count / updated / switch / refresh.
  // ------------------------------------------------------------------
  Widget _ruleSetsCard() {
    final String query = _ruleSetQuery.trim().toLowerCase();
    final List<_RuleSet> visible = _ruleSets
        .where((r) => query.isEmpty || r.name.toLowerCase().contains(query))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          controller: _ruleSetSearch,
          onChanged: (String v) => setState(() => _ruleSetQuery = v),
          decoration: skyOutlineInputDecoration(
            context,
            hint: '搜索规则集',
            icon: Icons.search,
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        if (visible.isEmpty)
          _plainCard(
            child: Text(
              '没有名称包含「$_ruleSetQuery」的规则集。',
              style: AppText.of(context).bodySmall(),
            ),
          )
        else
          _rowsCard(<Widget>[
            for (final _RuleSet ruleSet in visible) _ruleSetRow(ruleSet),
          ]),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            '缺失的本地缓存会在连接前自动下载；点行尾刷新可立即检查更新。'
            '关闭某个规则集后，引用它的分类将不再按它匹配。',
            style: AppText.of(context).caption(),
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        // Multi-source cards are a SkyLane feature beyond the
        // observation; they sit below the aligned search + list.
        _plainCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '规则集来源',
                      style: AppText.of(context)
                          .sectionTitle()
                          .copyWith(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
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
              Text(
                '开启来源将勾选其全部下属规则，关闭同步取消；'
                '上方分类可单独调整，来源随之显示部分选中。'
                '可同时开启多个来源，同分类合并引用。',
                style: AppText.of(context).caption(),
              ),
              const SizedBox(height: 10),
              for (final entry in RulesetSource.labels.entries) ...<Widget>[
                _sourceCard(entry.key, entry.value),
                const SizedBox(height: AppSpacing.cardGap),
              ],
              if (_engine.rulesetProgress != null) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                LinearProgressIndicator(
                  value: _engine.rulesetProgress!.$2 == 0
                      ? null
                      : _engine.rulesetProgress!.$1 /
                          _engine.rulesetProgress!.$2,
                ),
                const SizedBox(height: 4),
                Text(
                  _engine.rulesetStatus ?? '',
                  style: AppText.of(context).caption(),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  (IconData, Color) _ruleSetIcon(String tag) {
    final String t = tag.toLowerCase();
    if (t.contains('ads') || t.contains('ad')) {
      return (Icons.block, const Color(0xFFD64545));
    }
    if (t.contains('private') || t.contains('lan')) {
      return (Icons.home_outlined, const Color(0xFF7C5CD6));
    }
    if (t.contains('cn') || t.contains('china')) {
      return (Icons.flag_outlined, const Color(0xFF3E9B4F));
    }
    if (t.contains('ai') || t.contains('openai') || t.contains('anthropic')) {
      return (Icons.auto_awesome_outlined, const Color(0xFF7C5CD6));
    }
    if (t.contains('stream') ||
        t.contains('netflix') ||
        t.contains('youtube') ||
        t.contains('media')) {
      return (Icons.play_circle_outline, const Color(0xFFD97706));
    }
    if (t.contains('social') ||
        t.contains('telegram') ||
        t.contains('twitter')) {
      return (Icons.forum_outlined, const Color(0xFF0891B2));
    }
    if (t.contains('final') || t.contains('geolocation')) {
      return (Icons.public, const Color(0xFF4F46E5));
    }
    return (Icons.format_list_bulleted, const Color(0xFF4F46E5));
  }

  Widget _ruleSetRow(_RuleSet ruleSet) {
    final (IconData icon, Color color) = _ruleSetIcon(ruleSet.name);
    return InkWell(
      onTap: () => _editRuleSet(ruleSet),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
        child: Row(
          children: <Widget>[
            _iconTile(icon, color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    ruleSet.name,
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${ruleSet.type} · 来源 ${ruleSet.enabledCount}/${ruleSet.count}'
                    ' · 引用 ${ruleSet.refCount}',
                    style: AppText.of(context).caption(),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    ruleSet.updated,
                    style: AppText.of(context).caption(),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '立即更新',
              visualDensity: VisualDensity.compact,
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
      Color(0xFF4F46E5),
      Color(0xFF0891B2),
      Color(0xFF3E9B4F),
      Color(0xFFD97706),
      Color(0xFF7C5CD6),
      Color(0xFFD64545),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _plainCard(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _iconTile(Icons.hub_outlined, const Color(0xFF4F46E5)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '先把连接按域名、IP 段、应用或协议归成一类，'
                  '再由流策略决定去向。点一行可改匹配条件；'
                  '无条件的分类是兜底，接住其余全部流量。',
                  style: AppText.of(context).bodySmall(
                    context.palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        TextField(
          controller: _classSearch,
          onChanged: (String v) => setState(() => _classQuery = v),
          decoration: skyOutlineInputDecoration(
            context,
            hint: '搜索流分类',
            icon: Icons.search,
          ),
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
          _rowsCard(<Widget>[
            for (int i = 0; i < _profile.policies.length; i++)
              if (_classQuery.trim().isEmpty ||
                  _profile.policies[i].flowClass.name
                      .contains(_classQuery.trim()))
                _classRow(_profile.policies[i], palette[i % palette.length]),
          ]),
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
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        child: Row(
          children: <Widget>[
            _iconTile(Icons.hub_outlined, color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    c.name,
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    entries == 0
                        ? '兜底 · 匹配全部流量'
                        : '$entries 条条件'
                            '${c.ruleSetTags.isEmpty ? '' : ' · 规则集 ${c.ruleSetTags.length} 个'}'
                            '${c.domainSuffixes.isEmpty ? '' : ' · 域名后缀 ${c.domainSuffixes.length} 条'}',
                    style: AppText.of(context).caption(),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (!policy.enabled) ...<Widget>[
              const TagChip(label: '已停用'),
              const SizedBox(width: 6),
            ],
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
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            child: Row(
              children: <Widget>[
                _iconTile(def.$4, def.$5),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        def.$2,
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        def.$3,
                        style: AppText.of(context).caption(),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: context.palette.primarySolid.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '${_behaviourCount(def.$1)} 条策略',
                    style: TextStyle(
                      color: context.palette.primarySolid,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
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
        _plainCard(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _iconTile(Icons.drag_indicator, const Color(0xFF4F46E5)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '从上往下依次匹配，首个命中的策略决定去向。'
                  '按住行尾拖拽柄调序并立即生效；兜底固定在最后。'
                  '点一行编辑详情；搜索时不可拖拽，清空后恢复。',
                  style: AppText.of(context).bodySmall(
                    context.palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),
        TextField(
          controller: _policySearch,
          onChanged: (String v) => setState(() => _policyQuery = v),
          decoration: skyOutlineInputDecoration(
            context,
            hint: '搜索流策略',
            icon: Icons.search,
          ),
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
          _rowsCard(<Widget>[
            for (int i = 0; i < policies.length; i++)
              if (policies[i].name.contains(_policyQuery.trim()) ||
                  policies[i].flowClass.name.contains(_policyQuery.trim()))
                _policyRow(policies[i], i, policies.length),
          ])
        else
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
              itemCount: policies.length,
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
        const SizedBox(height: AppSpacing.cardGap),
        // Entries the observation folds into the detail drawer /
        // insights; kept reachable here so no feature is lost.
        _rowsCard(<Widget>[
          _entryRow(
            Icons.group_work_outlined,
            const Color(0xFF7C5CD6),
            '出口池',
            '${_profile.pools.length} 个候选出口集合，详情里也可直接切换',
            () => _goTo('出口池'),
          ),
          _entryRow(
            Icons.account_tree_outlined,
            const Color(0xFF0891B2),
            '路由链',
            '编译后的匹配顺序视图',
            () => _goTo('路由链'),
          ),
          _entryRow(
            Icons.bar_chart_outlined,
            const Color(0xFFD97706),
            '命中分析',
            '逐出口命中统计',
            () => _goTo('命中分析'),
          ),
        ]),
      ],
    );
  }

  Widget _entryRow(
    IconData icon,
    Color color,
    String title,
    String subtitle,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        child: Row(
          children: <Widget>[
            _iconTile(icon, color),
            const SizedBox(width: 12),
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
                  const SizedBox(height: 2),
                  Text(subtitle, style: AppText.of(context).caption()),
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

  Widget _policyRow(FlowPolicy policy, int index, int total) {
    final bool catchAll = _isCatchAll(policy);
    final ExitPool? pool = _profile.poolById(policy.poolId);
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
          padding: const EdgeInsets.fromLTRB(18, 14, 8, 14),
          child: Row(
            children: <Widget>[
              Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.palette.primarySolid.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: context.palette.primarySolid,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${policy.flowClass.name} → $behaviour',
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      <String>[
                        policy.name,
                        if (policy.action.type == FlowActionType.route)
                          '出口池 ${pool?.name ?? '未绑定'}',
                        if (policy.chainPoolId != null) '链式二跳',
                        if (catchAll) '兜底 · 固定末尾',
                        if (!policy.enabled) '已停用',
                      ].join(' · '),
                      style: AppText.of(context).caption(),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (catchAll)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Icon(
                    Icons.lock_outline,
                    size: 18,
                    color: context.palette.textMuted,
                  ),
                )
              else
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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
    if (index == _chain.length - 1 ||
        target < 0 ||
        target >= _chain.length - 1) {
      return;
    }
    final List<FlowPolicy> ordered = List<FlowPolicy>.of(_profile.policies);
    final FlowPolicy moved = ordered.removeAt(index);
    ordered.insert(target, moved);
    _applyPolicyOrder(ordered);
  }

  Widget _routeChainCard() {
    return _plainCard(
      child: Column(
        children: <Widget>[
          for (int i = 0; i < _chain.length; i++) ...<Widget>[
            _chainRow(i),
            if (i != _chain.length - 1)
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
        ],
      ),
    );
  }

  Widget _chainRow(int index) {
    final RouteChainStep step = _chain[index];
    final bool isFinal = index == _chain.length - 1;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(
          color:
              isFinal ? context.palette.borderStrong : context.palette.border,
          width: isFinal ? 1.4 : 1,
        ),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.13),
              shape: BoxShape.circle,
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
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        step.title,
                        style: AppText.of(context)
                            .body()
                            .copyWith(fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (isFinal) ...<Widget>[
                      const SizedBox(width: AppSpacing.sm),
                      const TagChip(
                        label: '兜底 · 固定末尾',
                        color: AppColors.warning,
                      ),
                    ],
                  ],
                ),
                Text(
                  step.detail,
                  style: AppText.of(context).caption(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          TagChip(
            label: step.action,
            color: step.action == '拦截'
                ? AppColors.danger
                : step.action == '直连'
                    ? AppColors.neutral
                    : AppColors.accentMint,
          ),
          const SizedBox(width: AppSpacing.xs),
          if (isFinal)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Icon(
                Icons.lock_outline,
                size: 17,
                color: context.palette.textMuted,
              ),
            )
          else ...<Widget>[
            IconButton(
              tooltip: '上移（提高优先级）',
              onPressed: index == 0 ? null : () => _moveStep(index, -1),
              icon: const Icon(Icons.keyboard_arrow_up, size: 20),
              color: context.palette.textSecondary,
              disabledColor: context.palette.textMuted.withValues(alpha: 0.4),
            ),
            IconButton(
              tooltip: '下移（降低优先级）',
              onPressed:
                  index >= _chain.length - 2 ? null : () => _moveStep(index, 1),
              icon: const Icon(Icons.keyboard_arrow_down, size: 20),
              color: context.palette.textSecondary,
              disabledColor: context.palette.textMuted.withValues(alpha: 0.4),
            ),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Hit analysis: today / cumulative hits and traffic per policy;
  // zero-hit rows are visually weakened.
  // ------------------------------------------------------------------
  Widget _hitsCard() {
    final hits = _engine.outboundHits;
    if (hits.isEmpty) {
      return _plainCard(
        child: Text(
          _engine.connected
              ? '内核运行中，等待连接事件上报…产生流量后这里会按出口'
                  '聚合命中次数与流量。'
              : '暂无数据：连接内核并产生流量后，这里会显示逐出口命中统计。'
                  '当前不会用模拟数据填充。',
          style: AppText.of(context).bodySmall(),
        ),
      );
    }
    final int totalConnections = hits.fold(0, (sum, h) => sum + h.connections);
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader('出口命中'),
          const SizedBox(height: 4),
          Text(
            '本次会话 $totalConnections 条连接 · '
            '当前活跃 ${_engine.activeConnections} 条',
            style: AppText.of(context).bodySmall(),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final hit in hits) ...<Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          hit.outbound,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.of(context).body(
                            context.palette.textPrimary,
                          ),
                        ),
                        Text(
                          <String>[
                            if (hit.outboundType.isNotEmpty) hit.outboundType,
                            if (hit.rule.isNotEmpty) hit.rule,
                            '${hit.connections} 条连接',
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.of(context).bodySmall(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '↓${formatBytes(hit.downlinkBytes)} '
                    '↑${formatBytes(hit.uplinkBytes)}',
                    style: AppText.of(context).mono(size: 12),
                  ),
                ],
              ),
            ),
            if (hit != hits.last)
              Divider(height: 1, color: context.palette.border),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Match simulator: resident entry on the overview and its own
  // sub-page. Type a domain, see the hit chain and why.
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
                '这个域名走哪？',
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 18),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _simController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onSubmitted: (_) => _runSimulation(),
                  style: AppText.of(context).body(),
                  decoration: skyOutlineInputDecoration(
                    context,
                    hint: '输入域名，如 chat.openai.com',
                    fill: context.palette.background,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _blackButton('测试', _runSimulation),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <String>[
              'api.openai.com',
              'www.bilibili.com',
              'ads.doubleclick.net',
              'unknown.example.org',
            ]
                .map(
                  (String example) => ActionChip(
                    label: Text(example),
                    labelStyle: AppText.of(context)
                        .bodySmall(context.palette.textPrimary)
                        .copyWith(fontSize: 13),
                    backgroundColor:
                        context.palette.surfaceMuted.withValues(alpha: 0.6),
                    side: BorderSide(color: context.palette.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    onPressed: () {
                      _simController.text = example;
                      _runSimulation();
                    },
                  ),
                )
                .toList(),
          ),
          if (_simError != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _simError!,
              style: AppText.of(context).bodySmall(AppColors.danger),
            ),
          ],
          if (_simResult != null) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _simResultView(_simResult!),
          ],
        ],
      ),
    );
  }

  Widget _blackButton(String label, VoidCallback onPressed) {
    return Material(
      color: context.palette.capsuleSelected,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
          child: Text(
            label,
            style: TextStyle(
              color: context.palette.capsuleSelectedText,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _primaryButton(String label, VoidCallback onPressed) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.button),
      child: Ink(
        decoration: BoxDecoration(
          gradient: context.palette.primaryGradient,
          borderRadius: BorderRadius.circular(AppRadius.button),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppRadius.button),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _simResultView(_SimResult result) {
    final List<(String, String)> steps = <(String, String)>[
      ('流分类', result.className),
      ('流行为', result.behaviour),
      ('流策略', result.policy),
      ('出口', result.exit),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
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
              TagChip(label: result.domain, mono: true),
              for (final (String, String) step in steps) ...<Widget>[
                _arrow(),
                TagChip(label: '${step.$1} · ${step.$2}'),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          InkWell(
            onTap: () => setState(() => _simWhy = !_simWhy),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('为什么',
                    style: TextStyle(
                      color: context.palette.primarySolid,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    )),
                Icon(
                  _simWhy ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                  size: 17,
                  color: context.palette.primarySolid,
                ),
              ],
            ),
          ),
          if (_simWhy) ...<Widget>[
            const SizedBox(height: 6),
            Text(result.reason, style: AppText.of(context).bodySmall()),
            const SizedBox(height: 4),
            Text(
              '按流策略列表自上而下匹配，首个命中的分类决定行为与出口；'
              '规则集内容需内核加载后判定，模拟只对显式域名规则给出确定结论。',
              style: AppText.of(context).caption(),
            ),
          ],
        ],
      ),
    );
  }

  void _runSimulation() {
    String domain = _simController.text.trim().toLowerCase();
    domain = domain
        .replaceFirst(RegExp(r'^[a-z]+://'), '')
        .split('/')
        .first
        .split(':')
        .first;
    if (domain.isEmpty || !domain.contains('.')) {
      setState(() {
        _simError = '请输入完整域名，例如 api.openai.com';
        _simResult = null;
      });
      return;
    }
    // Real matching against the current profile's explicit domain
    // rules, in compile order. Rule-set (.srs) contents cannot be
    // evaluated locally, so classes that only match via rule-sets
    // are reported as candidates instead of a false certainty.
    FlowPolicy? matched;
    String matchedBy = '';
    final List<String> ruleSetCandidates = <String>[];
    for (final FlowPolicy policy in _profile.policies) {
      if (!policy.enabled) continue;
      final FlowClass c = policy.flowClass;
      final bool explicit = c.domains.contains(domain) ||
          c.domainSuffixes.any((String suffix) =>
              domain == suffix || domain.endsWith('.$suffix')) ||
          c.domainKeywords.any((String k) => domain.contains(k));
      if (explicit) {
        matched = policy;
        matchedBy = '命中显式域名规则';
        break;
      }
      if (c.ruleSetTags.isNotEmpty) {
        ruleSetCandidates.add(policy.name);
      }
    }
    String exitOf(FlowPolicy policy) {
      switch (policy.action.type) {
        case FlowActionType.direct:
          return '本地直连';
        case FlowActionType.block:
        case FlowActionType.reject:
          return '无出口（拦截）';
        case FlowActionType.dns:
          return 'DNS 模块';
        case FlowActionType.route:
          final ExitPool? pool = _profile.poolById(policy.poolId);
          if (pool == null) return '未绑定出口池';
          if (policy.selectorType == SelectorType.manual &&
              policy.selectedNodeId != null) {
            for (final ProxyNode node in _engine.nodes) {
              if (node.id == policy.selectedNodeId) {
                return '${pool.name} · ${node.name}';
              }
            }
          }
          return '${pool.name} · ${_selectorLabel(policy.selectorType)}选择';
      }
    }

    final _SimResult result;
    if (matched != null) {
      result = _SimResult(
        domain,
        matched.flowClass.name,
        '${_actionLabel(matched.action.type)} · ${matched.action.type.name}',
        matched.name,
        exitOf(matched),
        '$matchedBy，按编译顺序首中即停。'
            '${ruleSetCandidates.isEmpty ? '' : '更靠前的规则集分类（${ruleSetCandidates.join('、')}）需内核加载 .srs 后判定，可能先命中。'}',
      );
    } else {
      final FlowPolicy? fallback = _profile.policies.isEmpty
          ? null
          : _profile.policies.lastWhere(
              (FlowPolicy p) => p.enabled,
              orElse: () => _profile.policies.last,
            );
      result = _SimResult(
        domain,
        fallback?.flowClass.name ?? '无策略',
        fallback == null
            ? '-'
            : '${_actionLabel(fallback.action.type)} · ${fallback.action.type.name}',
        fallback?.name ?? '-',
        fallback == null ? '-' : exitOf(fallback),
        ruleSetCandidates.isEmpty
            ? '未命中显式域名规则，落到兜底策略。'
            : '未命中显式域名规则；规则集分类（${ruleSetCandidates.join('、')}）'
                '需内核加载 .srs 后判定，未命中时落到兜底策略。',
      );
    }
    setState(() {
      _simError = null;
      _simResult = result;
    });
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
      for (final String v in c.ruleSetTags) ('rule_set', v),
    ];
    return rows.isEmpty ? <(String, String)>[('domain_suffix', '')] : rows;
  }

  FlowClass _classFromConditions(
    String id,
    String name,
    FlowLogic logic,
    List<(String, String)> rows,
    FlowClass? old,
  ) {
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
      ipIsPrivate: old?.ipIsPrivate,
      logic: logic,
      invert: old?.invert ?? false,
    );
  }

  Future<void> _editClass(_LayerItem? item) async {
    final FlowPolicy? policy = item == null
        ? null
        : _profile.policies.where((p) => p.id == item.id).firstOrNull;
    final FlowClass? old = policy?.flowClass;
    final TextEditingController nameController =
        TextEditingController(text: old?.name ?? '');
    FlowLogic logic = old?.logic ?? FlowLogic.or;
    final List<(String, TextEditingController)> rows = _classConditions(old)
        .map(((String, String) r) => (r.$1, TextEditingController(text: r.$2)))
        .toList();
    final List<String> ruleSetTags = <String>{
      for (final RuleSetRef r in _profile.ruleSets) r.logicalTag,
    }.toList()
      ..sort();
    String? error;

    final bool? saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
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
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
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
                            borderRadius: BorderRadius.circular(AppRadius.pill),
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
                      const SizedBox(height: AppSpacing.md),
                      Text('匹配条件', style: AppText.of(context).caption()),
                      const SizedBox(height: AppSpacing.xs),
                      for (int i = 0; i < rows.length; i++) ...<Widget>[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            SizedBox(
                              width: 118,
                              child: DropdownButtonFormField<String>(
                                initialValue: rows[i].$1,
                                isExpanded: true,
                                decoration:
                                    skyInputDecoration(context, label: ''),
                                items: <DropdownMenuItem<String>>[
                                  for (final (String, String, String) t
                                      in _conditionTypes)
                                    DropdownMenuItem<String>(
                                      value: t.$1,
                                      child: Text(t.$2,
                                          style: const TextStyle(fontSize: 13)),
                                    ),
                                ],
                                onChanged: (String? v) {
                                  if (v == null) return;
                                  setSheetState(() {
                                    rows[i] = (v, rows[i].$2);
                                    if (v == 'rule_set' &&
                                        !ruleSetTags
                                            .contains(rows[i].$2.text) &&
                                        ruleSetTags.isNotEmpty) {
                                      rows[i].$2.text = ruleSetTags.first;
                                    }
                                  });
                                },
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: rows[i].$1 == 'rule_set'
                                  ? DropdownButtonFormField<String>(
                                      initialValue:
                                          ruleSetTags.contains(rows[i].$2.text)
                                              ? rows[i].$2.text
                                              : (ruleSetTags.isEmpty
                                                  ? null
                                                  : ruleSetTags.first),
                                      isExpanded: true,
                                      decoration: skyInputDecoration(context,
                                          label: ''),
                                      items: <DropdownMenuItem<String>>[
                                        for (final String tag in ruleSetTags)
                                          DropdownMenuItem<String>(
                                            value: tag,
                                            child: Text(tag,
                                                style: const TextStyle(
                                                    fontSize: 13)),
                                          ),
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
                                              setSheetState(() => rows[i]
                                                  .$2
                                                  .text = picked.join(', '));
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
                                              color: context.palette.textMuted,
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
                                        ),
                            ),
                            if (rows.length > 1)
                              IconButton(
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: () => setSheetState(() {
                                  rows[i].$2.dispose();
                                  rows.removeAt(i);
                                }),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                      TextButton.icon(
                        onPressed: () => setSheetState(
                          () => rows
                              .add(('domain_suffix', TextEditingController())),
                        ),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加匹配条件'),
                      ),
                      if (error != null) ...<Widget>[
                        Text(
                          error!,
                          style: AppText.of(context)
                              .caption()
                              .copyWith(color: AppColors.danger),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                      Row(
                        children: <Widget>[
                          if (item != null)
                            TextButton(
                              onPressed: () => Navigator.of(context).pop(false),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.danger,
                              ),
                              child: const Text('删除'),
                            ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          _primaryButton('保存', () {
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
        );
      },
    );
    final List<(String, String)> values = rows
        .map(((String, TextEditingController) r) => (r.$1, r.$2.text))
        .toList();
    final String name = nameController.text.trim();
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      nameController.dispose();
      for (final (String, TextEditingController) r in rows) {
        r.$2.dispose();
      }
    });
    if (saved == null || !mounted) return;
    if (!saved) {
      _engine.deletePolicy(item!.id);
      showSkySnackBar(context, '流分类「${item.name}」已删除');
      return;
    }
    if (item == null) {
      _engine.addFlowClassPolicy(_classFromConditions(
        'class-${DateTime.now().millisecondsSinceEpoch}',
        name,
        logic,
        values,
        null,
      ));
    } else {
      _engine.updateFlowClass(
        item.id,
        flowClass: _classFromConditions(old!.id, name, logic, values, old),
      );
    }
    showSkySnackBar(context, '流分类已保存');
  }

  /// Behaviour editor: dispositions live on policies (failover /
  /// load-balance as pool selector strategies), so editing a
  /// behaviour means reassigning policies — applied immediately.
  Future<void> _editBehaviour(String key) async {
    final def = _behaviourDefs.firstWhere((d) => d.$1 == key);
    final String offNote = switch (key) {
      'direct' => '关闭某条即改回代理；开启即改为直连。',
      'block' => '关闭某条即改回代理；开启即改为拦截。',
      'proxy' => '关闭某条即改为直连；故障转移 / 负载均衡也属于代理，会一并计入。',
      'failover' => '开启即代理并把所在出口池切到故障转移；关闭则切回自动选最快。'
          '同池策略共享选择器，改动会影响同池其它策略。',
      _ => '开启即代理并把所在出口池切到负载均衡；关闭则切回自动选最快。'
          '同池策略共享选择器，改动会影响同池其它策略。',
    };
    void apply(FlowPolicy policy, bool on) {
      final ExitPool? pool = _profile.poolById(policy.poolId) ??
          (_profile.pools.isEmpty ? null : _profile.pools.first);
      FlowAction action = policy.action;
      SelectorType selector = _selectorOfPolicy(policy);
      switch (key) {
        case 'direct':
          action = on ? const FlowAction.direct() : const FlowAction.route();
        case 'block':
          action = on ? const FlowAction.reject() : const FlowAction.route();
        case 'proxy':
          action = on ? const FlowAction.route() : const FlowAction.direct();
        case 'failover':
          if (on) action = const FlowAction.route();
          selector = on ? SelectorType.failover : SelectorType.auto;
        case 'loadBalance':
          if (on) action = const FlowAction.route();
          selector = on ? SelectorType.loadBalance : SelectorType.auto;
      }
      _engine.updatePolicy(
        policy.id,
        poolId: pool?.id,
        action: action,
        selectorType: selector,
      );
      if ((key == 'failover' || key == 'loadBalance') && pool != null) {
        _engine.setPoolSelector(
          pool.id,
          selectorType: selector,
          selectedNodeId: pool.selectedNodeId,
        );
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.8,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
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
                      const SizedBox(height: 16),
                      Row(
                        children: <Widget>[
                          _iconTile(def.$4, def.$5),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  def.$2,
                                  style: AppText.of(context)
                                      .sectionTitle()
                                      .copyWith(
                                          fontSize: 19,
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
                      const SizedBox(height: 8),
                      Text(offNote, style: AppText.of(context).caption()),
                      const SizedBox(height: 12),
                      for (final FlowPolicy policy in _profile.policies)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      policy.name,
                                      style: AppText.of(context)
                                          .body()
                                          .copyWith(
                                              fontWeight: FontWeight.w600),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '${policy.flowClass.name} → '
                                      '${_behaviourLabelOf(policy)}'
                                      '${policy.enabled ? '' : ' · 已停用'}',
                                      style: AppText.of(context).caption(),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              skyIosSwitch(
                                context,
                                value: _policyHasBehaviour(policy, key),
                                onChanged: (bool on) => setSheetState(
                                  () => apply(policy, on),
                                ),
                              ),
                            ],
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
        DropdownButtonFormField<T>(
          key: ValueKey<T>(value),
          initialValue: value,
          isExpanded: true,
          decoration: skyInputDecoration(context, label: ''),
          items: <DropdownMenuItem<T>>[
            for (final (T, String) option in options)
              DropdownMenuItem<T>(
                value: option.$1,
                child: Text(
                  option.$2,
                  style: const TextStyle(fontSize: 14),
                  overflow: TextOverflow.ellipsis,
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
      padding: const EdgeInsets.symmetric(vertical: 6),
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
    Set<String> ruleSetTags = <String>{
      ...?(policy?.flowClass.ruleSetTags ??
          (_profile.policies.isEmpty
              ? null
              : _profile.policies.first.flowClass.ruleSetTags)),
    };
    bool enabled = policy?.enabled ?? true;
    bool chainOn = policy?.chainPoolId != null;
    String chainPoolId = policy?.chainPoolId ?? '';
    bool logHits = policy?.logHits ?? true;
    String fallback =
        _profile.finalDirect || _profile.poolById(_profile.finalPoolId) == null
            ? (_profile.finalDirect || _profile.pools.isEmpty
                ? 'direct'
                : _profile.pools.first.id)
            : _profile.finalPoolId!;
    String? error;

    final String? result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.palette.sheetBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final ExitPool? pool = _profile.poolById(poolId);
            final List<ProxyNode> members =
                pool == null ? <ProxyNode>[] : _engine.poolMembers(pool);
            final String? effectiveNodeId =
                members.any((ProxyNode n) => n.id == nodeId)
                    ? nodeId
                    : (members.isEmpty ? null : members.first.id);
            final List<String> allTags = <String>{
              for (final RuleSetRef r in _profile.ruleSets) r.logicalTag,
            }.toList()
              ..sort();
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.88,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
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
                      const SizedBox(height: 16),
                      Text(
                        policy == null ? '新建流策略' : '流策略详情',
                        style: AppText.of(context).sectionTitle().copyWith(
                            fontSize: 20, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 14),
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
                      else
                        _dropdownField<String>(
                          label: '流分类',
                          value: classSourceId ?? _profile.policies.first.id,
                          options: <(String, String)>[
                            for (final FlowPolicy p in _profile.policies)
                              (p.id, p.flowClass.name),
                          ],
                          onChanged: (String v) => setSheetState(() {
                            classSourceId = v;
                            // Keep the tag chips in sync with the
                            // newly chosen class instead of wiping it.
                            ruleSetTags = <String>{
                              ..._profile.policies
                                  .firstWhere((p) => p.id == v)
                                  .flowClass
                                  .ruleSetTags,
                            };
                          }),
                        ),
                      if (policy != null)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () =>
                                Navigator.of(context).pop('editClass'),
                            child: const Text('编辑匹配条件'),
                          ),
                        ),
                      const SizedBox(height: AppSpacing.sm),
                      _dropdownField<String>(
                        label: '流行为',
                        value: behaviour,
                        options: const <(String, String)>[
                          ('proxy', '代理'),
                          ('direct', '直连'),
                          ('block', '拦截'),
                          ('failover', '故障转移'),
                          ('loadBalance', '负载均衡'),
                          ('dns', 'DNS 处理'),
                        ],
                        onChanged: (String v) => setSheetState(() {
                          behaviour = v;
                          if (v == 'failover') {
                            selector = SelectorType.failover;
                          } else if (v == 'loadBalance') {
                            selector = SelectorType.loadBalance;
                          } else if (selector == SelectorType.failover ||
                              selector == SelectorType.loadBalance) {
                            selector = SelectorType.auto;
                          }
                        }),
                      ),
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
                          onPressed: () => Navigator.of(context).pop('pools'),
                          child: const Text('管理出口池'),
                        ),
                      ),
                      _dropdownField<SelectorType>(
                        label: '池内选择器',
                        value: selector,
                        options: const <(SelectorType, String)>[
                          (SelectorType.auto, '自动（选最快）'),
                          (SelectorType.manual, '手动（指定节点）'),
                          (SelectorType.failover, '故障转移'),
                          (SelectorType.loadBalance, '负载均衡'),
                        ],
                        onChanged: (SelectorType v) => setSheetState(() {
                          selector = v;
                          if (v == SelectorType.failover) {
                            behaviour = 'failover';
                          } else if (v == SelectorType.loadBalance) {
                            behaviour = 'loadBalance';
                          } else if (behaviour == 'failover' ||
                              behaviour == 'loadBalance') {
                            behaviour = 'proxy';
                          }
                        }),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      if (selector == SelectorType.manual) ...<Widget>[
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
                            constraints: const BoxConstraints(maxHeight: 220),
                            decoration: BoxDecoration(
                              color: context.palette.surfaceMuted,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.tile),
                              border: Border.all(color: context.palette.border),
                            ),
                            child: RadioGroup<String>(
                              groupValue: effectiveNodeId,
                              onChanged: (String? id) =>
                                  setSheetState(() => nodeId = id),
                              child: ListView.builder(
                                shrinkWrap: true,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                itemCount: members.length,
                                itemBuilder: (BuildContext context, int i) {
                                  final ProxyNode node = members[i];
                                  return InkWell(
                                    onTap: () =>
                                        setSheetState(() => nodeId = node.id),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 2),
                                      child: Row(
                                        children: <Widget>[
                                          Radio<String>(value: node.id),
                                          Expanded(
                                            child: Text(
                                              node.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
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
                          switch (selector) {
                            SelectorType.auto => '自动：定期测速，始终使用延迟最低的节点。',
                            SelectorType.failover =>
                              '故障转移：粘住当前最优节点，失效或明显变慢时切换。',
                            SelectorType.loadBalance => '负载均衡：按测速结果在池内分摊连接。',
                            SelectorType.manual => '',
                          },
                          style: AppText.of(context).caption(),
                        ),
                      const SizedBox(height: AppSpacing.md),
                      Text('分类引用的规则集（可多选）',
                          style: AppText.of(context).caption()),
                      const SizedBox(height: AppSpacing.xs),
                      if (allTags.isEmpty)
                        Text('暂无规则集，先在「规则集」子页添加',
                            style: AppText.of(context).caption())
                      else
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: <Widget>[
                            for (final String tag in allTags)
                              FilterChip(
                                label: Text(tag,
                                    style: const TextStyle(fontSize: 12)),
                                selected: ruleSetTags.contains(tag),
                                onSelected: (bool on) => setSheetState(() {
                                  if (on) {
                                    ruleSetTags.add(tag);
                                  } else {
                                    ruleSetTags.remove(tag);
                                  }
                                }),
                              ),
                          ],
                        ),
                      const SizedBox(height: AppSpacing.md),
                      _switchRow(
                        title: '链式代理（二跳）',
                        subtitle: '先经第二跳出口池拨号，再从本策略出口池出站',
                        value: chainOn,
                        onChanged: (bool v) => setSheetState(() => chainOn = v),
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
                      const SizedBox(height: AppSpacing.sm),
                      _dropdownField<String>(
                        label: '兜底（全部未命中时 · 全局）',
                        value: fallback,
                        options: <(String, String)>[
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
                        onChanged: (bool v) => setSheetState(() => enabled = v),
                      ),
                      _switchRow(
                        title: '记录命中',
                        subtitle: '在命中分析中统计这条策略出口的连接与流量',
                        value: logHits,
                        onChanged: (bool v) => setSheetState(() => logHits = v),
                      ),
                      if (policy != null)
                        Text(
                          '匹配顺序由列表拖拽决定（当前优先级 ${policy.priority}），'
                          '保存后会按列表顺序重新编号。',
                          style: AppText.of(context).caption(),
                        ),
                      if (error != null) ...<Widget>[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          error!,
                          style: AppText.of(context)
                              .caption()
                              .copyWith(color: AppColors.danger),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.md),
                      Row(
                        children: <Widget>[
                          if (policy != null)
                            TextButton(
                              onPressed: () =>
                                  Navigator.of(context).pop('delete'),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.danger,
                              ),
                              child: const Text('删除这条策略'),
                            ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('取消'),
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
        );
      },
    );
    final String name = nameController.text.trim();
    Future<void>.delayed(
      const Duration(milliseconds: 400),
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
      _engine.deletePolicy(policy.id);
      showSkySnackBar(context, '流策略「${policy.name}」已删除');
      return;
    }
    if (result != 'save' || classSourceId == null) return;

    final FlowPolicy? source = _profile.policies
        .where((FlowPolicy p) => p.id == classSourceId)
        .firstOrNull;
    if (source == null) return;
    final FlowClass flowClass =
        source.flowClass.copyWith(ruleSetTags: ruleSetTags.toList());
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
      chainPoolId: chainOn ? chainPoolId : null,
      logHits: logHits,
    );
    final List<FlowPolicy> policies = List<FlowPolicy>.of(_profile.policies);
    if (policy == null) {
      final int catchAll = policies.lastIndexWhere(_isCatchAll);
      if (catchAll >= 0) {
        policies.insert(catchAll, saved);
      } else {
        policies.add(saved);
      }
    } else {
      final int index = policies.indexWhere((p) => p.id == policy.id);
      if (index < 0) return;
      policies[index] = saved;
    }
    _engine.applyProfile(_profile.copyWith(
      policies: policies,
      // Enabling a policy also enables the rule-sets it references.
      ruleSets: enabled
          ? _profile.ruleSets
              .map((r) => ruleSetTags.contains(r.logicalTag) && !r.enabled
                  ? r.copyWith(enabled: true)
                  : r)
              .toList()
          : _profile.ruleSets,
      finalDirect: fallback == 'direct',
      finalPoolId: fallback == 'direct' ? _profile.finalPoolId : fallback,
    ));
    // Visual order is the match order: renumber priorities to match.
    _applyPolicyOrder(_profile.policies);
    // Write the selector through the pool so the pool sub-page, the
    // proxy-page group and the compiled config all agree.
    if (pool != null && action.type == FlowActionType.route) {
      _engine.setPoolSelector(
        pool.id,
        selectorType: selector,
        selectedNodeId: pickedNodeId,
      );
    }
    showSkySnackBar(
      context,
      selector == SelectorType.manual && pickedNodeId == null
          ? '流策略已保存；出口池暂无节点，导入订阅后再选节点'
          : '流策略已保存',
    );
  }

  Future<void> _editPool(_Pool? pool) async {
    // Always prefill from the stored model, never from view state:
    // imported pools carry explicit nodeIds with no region filter,
    // and must not be presented (or saved) as "全部".
    final ExitPool? model = pool == null ? null : _profile.poolById(pool.id);
    final Map<String, int> regionCounts = <String, int>{};
    for (final ProxyNode node in _engine.nodes) {
      final String? region = node.region?.toUpperCase();
      if (region == null || region.isEmpty) continue;
      if (node.protocol == ProxyProtocol.unknown) continue;
      regionCounts[region] = (regionCounts[region] ?? 0) + 1;
    }
    // Keep stored regions visible even if no current node matches.
    for (final String region in model?.regionFilter ?? const <String>[]) {
      regionCounts.putIfAbsent(region.toUpperCase(), () => 0);
    }
    final List<MapEntry<String, int>> regions = regionCounts.entries.toList()
      ..sort((a, b) {
        final int byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });

    String generatedName(bool includeAll, Set<String> selected) {
      if (includeAll) return '全部节点';
      if (selected.isEmpty) return '';
      final List<String> ordered =
          regions.map((e) => e.key).where(selected.contains).toList();
      return ordered.map(regionNameOf).join('+');
    }

    final TextEditingController nameController =
        TextEditingController(text: model?.name ?? '');
    bool includeAll = model?.includeAll ?? false;
    final Set<String> selectedRegions = <String>{
      for (final String r in model?.regionFilter ?? const <String>[])
        r.toUpperCase(),
    };
    bool nameDirty = model != null;
    if (model == null) {
      nameController.text = generatedName(includeAll, selectedRegions);
    }

    final String? action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            void refreshGeneratedName() {
              if (!nameDirty) {
                nameController.text =
                    generatedName(includeAll, selectedRegions);
              }
            }

            final int memberCount = _engine.nodes.where((ProxyNode n) {
              if (n.protocol == ProxyProtocol.unknown) return false;
              if ((model?.excludedNodeIds ?? const <String>[]).contains(n.id)) {
                return false;
              }
              if (includeAll) return true;
              if ((model?.nodeIds ?? const <String>[]).contains(n.id)) {
                return true;
              }
              return n.region != null &&
                  selectedRegions.contains(n.region!.toUpperCase());
            }).length;
            final bool nameOk = nameController.text.trim().isNotEmpty;
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.72,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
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
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        pool == null ? '新建出口池' : '编辑出口池',
                        style: AppText.of(context).sectionTitle(),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      TextField(
                        controller: nameController,
                        onChanged: (_) => setSheetState(() {
                          nameDirty = true;
                        }),
                        decoration: skyInputDecoration(
                          context,
                          label: '名称',
                          hint: '例如 亚太池',
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text('按地区纳入（可多选）', style: AppText.of(context).caption()),
                      const SizedBox(height: AppSpacing.xs),
                      if (regions.isEmpty)
                        Text(
                          '还没有带地区信息的节点，导入订阅后这里会按地区生成选项。',
                          style: AppText.of(context).bodySmall(),
                        )
                      else
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: <Widget>[
                            _regionChip(
                              context,
                              label: '全部 · ${_engine.nodes.length}',
                              selected: includeAll,
                              onTap: () => setSheetState(() {
                                includeAll = !includeAll;
                                if (includeAll) selectedRegions.clear();
                                refreshGeneratedName();
                              }),
                            ),
                            for (final MapEntry<String, int> e in regions)
                              _regionChip(
                                context,
                                label:
                                    '${regionNameOf(e.key)} ${e.key} · ${e.value}',
                                selected: selectedRegions.contains(e.key),
                                onTap: () => setSheetState(() {
                                  includeAll = false;
                                  if (!selectedRegions.remove(e.key)) {
                                    selectedRegions.add(e.key);
                                  }
                                  refreshGeneratedName();
                                }),
                              ),
                          ],
                        ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        '保存后池内 $memberCount 个节点'
                        '${(model?.nodeIds.isNotEmpty ?? false) ? '（含 ${model!.nodeIds.length} 个指定节点，保留不变）' : ''}'
                        '${(model?.excludedNodeIds.isNotEmpty ?? false) ? '，已排除 ${model!.excludedNodeIds.length} 个' : ''}。',
                        style: AppText.of(context).caption(),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Row(
                        children: <Widget>[
                          if (pool != null)
                            TextButton(
                              onPressed: () =>
                                  Navigator.of(context).pop('delete'),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.danger,
                              ),
                              child: const Text('删除'),
                            ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Opacity(
                            opacity: nameOk ? 1 : 0.4,
                            child: _primaryButton('保存', () {
                              if (!nameOk) return;
                              Navigator.of(context).pop('save');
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
        );
      },
    );
    final String name = nameController.text.trim();
    Future<void>.delayed(
      const Duration(milliseconds: 400),
      nameController.dispose,
    );
    if (action == null || !mounted) return;
    if (action == 'delete') {
      if (!_engine.deletePool(pool!.id)) {
        final int refs =
            _profile.policies.where((p) => p.poolId == pool.id).length;
        showSkySnackBar(
          context,
          '「${pool.name}」被 $refs 条流策略引用，先解绑再删除',
        );
        return;
      }
      showSkySnackBar(context, '出口池已删除');
      return;
    }
    _engine.upsertPool(ExitPool(
      id: pool?.id ?? 'pool-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      nodeIds: model?.nodeIds ?? <String>[],
      regionFilter: includeAll
          ? <String>[]
          : regions.map((e) => e.key).where(selectedRegions.contains).toList(),
      excludedNodeIds: model?.excludedNodeIds ?? <String>[],
      includeAll: includeAll,
      // Editing name/regions must not reset the selector choice.
      selectorType: model?.selectorType ?? SelectorType.auto,
      selectedNodeId: model?.selectedNodeId,
    ));
    showSkySnackBar(context, '出口池已保存');
  }

  Widget _regionChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected
          ? AppColors.accent.withValues(alpha: 0.16)
          : context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: 7,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.55)
                  : context.palette.border,
            ),
          ),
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
    );
  }

  Widget _sourceCard(String source, String label) {
    final bool enabled = _profile.enabledRulesetSources.contains(source);
    final ({int selected, int total}) selection =
        _engine.sourceSelection(source);
    final bool partial = enabled &&
        selection.selected > 0 &&
        selection.selected < selection.total;
    final DateTime? updated = _engine.sourceUpdatedAt(source);
    return Material(
      color: context.palette.surfaceMuted.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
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
                  Text(label,
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(
                    '${rulesetSourceInfo[source] ?? ''}\n'
                    '下属规则已勾选 ${selection.selected}/${selection.total}'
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
            _sourceSwitch(
              state: !enabled
                  ? _SourceSwitchState.off
                  : (partial
                      ? _SourceSwitchState.partial
                      : _SourceSwitchState.on),
              // Off or partial: select all subordinate rules.
              // Fully on: cancel them all.
              onTap: _engine.rulesetUpdating
                  ? null
                  : () => _toggleSource(source, !enabled || partial),
            ),
          ],
        ),
      ),
    );
  }

  /// Tri-state source switch: thumb right = all subordinate rules
  /// checked, centred on a half-tinted track = partial, left = off.
  Widget _sourceSwitch({
    required _SourceSwitchState state,
    required VoidCallback? onTap,
  }) {
    final palette = context.palette;
    final double alignment = switch (state) {
      _SourceSwitchState.off => -1,
      _SourceSwitchState.partial => 0,
      _SourceSwitchState.on => 1,
    };
    return Semantics(
      button: true,
      label: switch (state) {
        _SourceSwitchState.off => '来源已关闭，点按勾选全部下属规则',
        _SourceSwitchState.partial => '来源部分选中，点按勾选全部下属规则',
        _SourceSwitchState.on => '来源已开启，点按取消全部下属规则',
      },
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 51,
          height: 31,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            color: switch (state) {
              _SourceSwitchState.off => palette.surfaceMuted,
              _SourceSwitchState.partial =>
                palette.primarySolid.withValues(alpha: 0.45),
              _SourceSwitchState.on => palette.primarySolid,
            },
            border: Border.all(
              color: state == _SourceSwitchState.off
                  ? palette.borderStrong
                  : Colors.transparent,
            ),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment(alignment, 0),
            child: Container(
              width: 27,
              height: 27,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: state == _SourceSwitchState.partial
                  ? Icon(
                      Icons.remove,
                      size: 16,
                      color: palette.primarySolid,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggleSource(String source, bool enabled) async {
    if (source == RulesetSource.custom && enabled) {
      final Map<String, String>? result = await _showEditorSheet(
        title: '自定义规则集模板',
        fields: <_Field>[
          _Field(
            'name',
            'URL 模板（{tag} / {category}）',
            _profile.customRulesetTemplate ?? '',
            hint: 'https://example.com/{tag}.srs',
          ),
        ],
      );
      if (result == null || !mounted) return;
      final String template = result['name']!.trim();
      if (template.isEmpty) return;
      final String message = await _engine.setRulesetSourceEnabled(
        source,
        true,
        customTemplate: template,
      );
      if (mounted) showSkySnackBar(context, message);
      return;
    }
    final String message =
        await _engine.setRulesetSourceEnabled(source, enabled);
    if (mounted) showSkySnackBar(context, message);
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
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                '暂无自定义规则。添加后优先于所有流策略生效。',
                style: AppText.of(context).caption(),
              ),
            ),
          for (int i = 0; i < rules.length; i++) ...<Widget>[
            Material(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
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
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 3),
                          TagChip(
                            label: '${rules[i].isIp ? 'IP 段' : '域名后缀'} · '
                                '${_actionLabel(rules[i].action)}',
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '删除',
                      onPressed: () => _engine.deleteCustomRule(rules[i].id),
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

  Future<void> _editRuleSet(_RuleSet? ruleSet) async {
    final RuleSetRef? ref = ruleSet == null
        ? null
        : _profile.ruleSets.where((r) => r.tag == ruleSet.id).firstOrNull;
    final Map<String, String>? result = await _showEditorSheet(
      title: ruleSet == null ? '添加规则集' : '编辑规则集',
      fields: <_Field>[
        _Field('name', '名称（tag）', ruleSet?.name ?? '',
            hint: '例如 geosite-netflix'),
        _Field('source', '远程 .srs 地址', ref?.url ?? '',
            hint: 'https://…/rules.srs'),
      ],
      canDelete: ruleSet != null,
    );
    if (result == null || !mounted) return;
    if (result.containsKey('__delete')) {
      if (ruleSet!.refCount > 0) {
        showSkySnackBar(
          context,
          '「${ruleSet.name}」被 ${ruleSet.refCount} 条流分类引用，先解绑再删除',
        );
        return;
      }
      _engine.deleteRuleSet(ruleSet.id);
      showSkySnackBar(context, '规则集已删除');
      return;
    }
    final String url = result['source']!.trim();
    _engine.upsertRuleSet(RuleSetRef(
      tag: result['name']!.trim(),
      url: url.isEmpty ? ref?.url : url,
      path: ref?.path,
      version: ref?.version,
      updatedAt: ref?.updatedAt,
      enabled: ref?.enabled ?? true,
    ));
    showSkySnackBar(context, '规则集已保存');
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
    final Map<String, String>? result =
        await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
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
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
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
                            borderRadius: BorderRadius.circular(AppRadius.pill),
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
                              onPressed: () => Navigator.of(context)
                                  .pop(<String, String>{'__delete': '1'}),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.danger,
                              ),
                              child: const Text('删除'),
                            ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('取消'),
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
        );
      },
    );
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      for (final TextEditingController c in controllers.values) {
        c.dispose();
      }
    });
    return result;
  }
}

/// One overview tile (.ptile).
class _Tile {
  const _Tile(
    this.label,
    this.count,
    this.detail,
    this.icon,
    this.color,
    this.target,
  );

  final String label;
  final String count;
  final String detail;
  final IconData icon;
  final Color color;
  final String target;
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

enum _SourceSwitchState { off, partial, on }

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
}

class _SimResult {
  const _SimResult(
    this.domain,
    this.className,
    this.behaviour,
    this.policy,
    this.exit,
    this.reason,
  );

  final String domain;
  final String className;
  final String behaviour;
  final String policy;
  final String exit;
  final String reason;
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
