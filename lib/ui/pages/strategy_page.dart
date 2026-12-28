import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../core/models.dart';
import '../../core/ruleset_sources.dart';
import '../../data/node_view.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 03 策略 — four-layer routing model with sub-pages:
/// 总览 / 出口池 / 规则集 / 流分类 / 流行为 / 流策略 / 路由链 /
/// 命中分析 / 匹配模拟.
///
/// Layout follows the measured component spec: strategy tiles are a
/// 2-column grid (gap 8, radius 18, padding 12), cards radius 22 /
/// padding 16, chips fully rounded at 11.5/600 with 6px status dots.
/// All copy is SkyLane's own; data comes from the live engine model.
class StrategyPage extends StatefulWidget {
  const StrategyPage({super.key, required this.engine});

  final EngineController engine;

  @override
  State<StrategyPage> createState() => _StrategyPageState();
}

class _StrategyPageState extends State<StrategyPage> {
  static const List<String> _subPages = <String>[
    '总览',
    '出口池',
    '规则集',
    '自定义规则',
    '流分类',
    '流行为',
    '流策略',
    '路由链',
    '命中分析',
    '匹配模拟',
  ];

  String _subPage = '总览';
  EngineController get _engine => widget.engine;
  RoutingProfile get _profile => _engine.profile;

  final TextEditingController _simController = TextEditingController();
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
      if (c.domainSuffixes.isNotEmpty) '域名后缀 ${c.domainSuffixes.length} 条',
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

  /// Layer 1 rows derived from the real profile (one class per policy).
  List<_LayerItem> get _classes => _profile.policies
      .map((FlowPolicy policy) => _LayerItem(
            policy.id,
            policy.flowClass.name,
            _classDetail(policy.flowClass),
            1,
          )..enabled = policy.enabled)
      .toList();

  /// Layer 2: the five dispositions with real usage counts.
  List<_LayerItem> get _behaviours {
    int count(FlowActionType type) =>
        _profile.policies.where((p) => p.action.type == type).length;
    return <_LayerItem>[
      _LayerItem('beh-route', '代理转发', 'Route · 交给流策略挑选出口',
          count(FlowActionType.route)),
      _LayerItem('beh-direct', '本地直连', 'Direct · 不经过代理出口',
          count(FlowActionType.direct)),
      _LayerItem(
          'beh-block', '直接拦截', 'Block · 丢弃连接不回复', count(FlowActionType.block)),
      _LayerItem('beh-reject', '拒绝连接', 'Reject · 回复拒绝让应用快速失败',
          count(FlowActionType.reject)),
      _LayerItem('beh-dns', 'DNS 处理', 'DNS · 交给内置 DNS 模块解析',
          count(FlowActionType.dns)),
    ];
  }

  List<_LayerItem> get _policies => _profile.policies.map((FlowPolicy policy) {
        final ExitPool? pool = _profile.poolById(policy.poolId);
        return _LayerItem(
          policy.id,
          policy.name,
          policy.action.type == FlowActionType.route
              ? '出口池 ${pool?.name ?? '未绑定'} · 选择器 '
                  '${_selectorLabel(policy.selectorType)}'
              : '行为 ${_actionLabel(policy.action.type)}',
          pool == null ? 0 : 1,
          meta: _selectorLabel(policy.selectorType),
        )..enabled = policy.enabled;
      }).toList();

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
      final String source = ref.lastSource == null
          ? (ref.url == null ? '' : ' · ${Uri.tryParse(ref.url!)?.host ?? ''}')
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
        0,
        (ref.updatedAt == null
                ? '未下载（远程引用）'
                : '更新于 ${ref.updatedAt!.month}/${ref.updatedAt!.day} '
                    '${ref.updatedAt!.hour.toString().padLeft(2, '0')}:'
                    '${ref.updatedAt!.minute.toString().padLeft(2, '0')}') +
            size +
            source,
        refs,
      )..enabled = ref.enabled;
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
            ],
          ),
          const SizedBox(height: 18),
        ] else ...<Widget>[
          Row(
            children: <Widget>[
              IconButton(
                onPressed: () => _goTo('总览'),
                icon: const Icon(Icons.arrow_back),
                tooltip: '返回策略总览',
                visualDensity: VisualDensity.compact,
              ),
              Text(
                _subPage,
                style: AppText.of(context)
                    .pageTitle()
                    .copyWith(fontSize: 26, height: 1.15),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _subPageBar(),
          const SizedBox(height: AppSpacing.cardGap),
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
        : (percent >= 50
            ? context.palette.warning
            : context.palette.danger);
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
            '健康 $percent%',
            style: AppText.of(context).bodySmall(
              context.palette.textSecondary,
            ).copyWith(fontWeight: FontWeight.w600),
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
        return <Widget>[
          _layerCard(
            title: '流分类',
            subtitle: '按域名、IP 段、进程与协议把连接归入用途分组',
            items: _classes,
            accent: AppColors.accent,
            onNew: () => _editClass(null),
            onEdit: _editClass,
          ),
        ];
      case '流行为':
        return <Widget>[
          _layerCard(
            title: '流行为',
            subtitle: '五种处置方式：代理、直连、拦截、拒绝与 DNS',
            items: _behaviours,
            accent: AppColors.accentMint,
            onNew: () => _editBehaviour(null),
            onEdit: _editBehaviour,
            togglePolicies: false,
          ),
        ];
      case '流策略':
        return <Widget>[
          _layerCard(
            title: '流策略',
            subtitle: '绑定出口池，并决定在候选出口中如何挑选',
            items: _policies,
            accent: AppColors.accentBlue,
            onNew: () => _editPolicy(null),
            onEdit: _editPolicy,
          ),
        ];
      case '路由链':
        return <Widget>[_routeChainCard()];
      case '命中分析':
        return <Widget>[_hitsCard()];
      case '匹配模拟':
        return <Widget>[_simulatorCard()];
      default:
        return <Widget>[
          _trafficCard(),
          const SizedBox(height: AppSpacing.cardGap),
          _overviewTiles(),
          const SizedBox(height: AppSpacing.cardGap),
          _presetsCard(),
          const SizedBox(height: AppSpacing.cardGap),
          _simulatorCard(),
        ];
    }
  }

  // ------------------------------------------------------------------
  // Sub-page switcher: horizontally scrollable segmented capsule
  // (container radius 14 / padding 4, button radius 10, 13/600).
  // ------------------------------------------------------------------
  Widget _subPageBar() {
    return Stack(
      children: <Widget>[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: context.palette.capsuleTrack,
              borderRadius: BorderRadius.circular(AppRadius.seg),
            ),
            child: Row(
              children: _subPages.map((String page) {
                final bool selected = page == _subPage;
                return Material(
                  color: selected
                      ? context.palette.capsuleSelected
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppRadius.segButton),
                  child: InkWell(
                    onTap: () => setState(() => _subPage = page),
                    borderRadius: BorderRadius.circular(AppRadius.segButton),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                      child: Text(
                        page,
                        style: AppText.of(context)
                            .body(
                              selected
                                  ? context.palette.capsuleSelectedText
                                  : context.palette.textSecondary,
                            )
                            .copyWith(
                                fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
        // Right-edge fade hints that more sub-pages scroll sideways.
        Positioned(
          top: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Container(
              width: 36,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: <Color>[
                    context.palette.background.withValues(alpha: 0),
                    context.palette.background,
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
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
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(26),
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

  Widget _trafficCard() {
    final List<FlowPolicy> enabled =
        _profile.policies.where((p) => p.enabled).toList();
    int countOf(Set<FlowActionType> types) =>
        enabled.where((p) => types.contains(p.action.type)).length;
    final int proxy = countOf(<FlowActionType>{FlowActionType.route});
    final int direct = countOf(<FlowActionType>{FlowActionType.direct});
    final int block = countOf(
        <FlowActionType>{FlowActionType.block, FlowActionType.reject});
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
            '$label ${(share(n) * 100).round()}%',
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
            '流量去向',
            trailing: Text(
              '覆盖率  $coverage%',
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
            spacing: 22,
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

  Widget _overviewTiles() {
    final List<_Tile> main = <_Tile>[
      _Tile('规则集', '${_ruleSets.length}', '预定义的流量规则',
          Icons.format_list_bulleted, AppColors.accent, '规则集'),
      _Tile('流分类', '${_classes.length}', '按特征将流量分类',
          Icons.hub_outlined, AppColors.accent, '流分类'),
      _Tile('流行为', '${_behaviours.length}', '对流量的操作：代理 / 直连 / 拦截',
          Icons.refresh, AppColors.accent, '流行为'),
      _Tile('流策略', '${_policies.length}', '流量转发策略',
          Icons.alt_route, AppColors.accent, '流策略'),
    ];
    final List<_Tile> more = <_Tile>[
      _Tile('出口池', '${_pools.length}', '候选出口集合 · 可用节点 $_availableExits',
          Icons.group_work_outlined, AppColors.accent, '出口池'),
      _Tile('路由链', '${_chain.length}', '策略匹配顺序',
          Icons.account_tree_outlined, AppColors.accent, '路由链'),
      _Tile('命中分析', '${_policies.where((_LayerItem i) => i.enabled).length}',
          '逐策略命中统计', Icons.bar_chart_outlined, AppColors.accent, '命中分析'),
      _Tile('自定义规则', '${_profile.customRules.length}', '最高优先级手动规则',
          Icons.tune_outlined, AppColors.accent, '自定义规则'),
    ];
    Widget grid(List<_Tile> tiles) {
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final int columns = constraints.maxWidth >= 760 ? 4 : 2;
          const double gap = 12;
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

    return Column(
      children: <Widget>[
        grid(main),
        const SizedBox(height: 12),
        grid(more),
      ],
    );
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
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        onTap: () => _goTo(tile.target),
        borderRadius: BorderRadius.circular(24),
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: context.palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(tile.icon, size: 23, color: primary),
                  ),
                  const Spacer(),
                  Text(
                    tile.count,
                    style: TextStyle(
                      fontSize: 27,
                      height: 1.1,
                      fontWeight: FontWeight.w700,
                      color: primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                tile.label,
                style: AppText.of(context)
                    .sectionTitle()
                    .copyWith(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      tile.detail,
                      style: AppText.of(context).bodySmall(
                        context.palette.textSecondary,
                      ),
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
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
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
                          style: AppText.of(context).bodySmall(
                            context.palette.textSecondary,
                          ).copyWith(fontWeight: FontWeight.w600),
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
          for (int i = 0; i < _engine.presets.length; i++) ...<Widget>[
            _presetRow(_engine.presets[i]),
            if (i != _engine.presets.length - 1) const SizedBox(height: 10),
          ],
          if (_engine.hasSnapshot) ...<Widget>[
            const SizedBox(height: 10),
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

  Widget _presetRow(RoutingProfile preset) {
    final bool selected = preset.id == _engine.activePresetId;
    final Color primary = context.palette.primarySolid;
    final int setCount = preset.ruleSets
        .map((RuleSetRef r) => r.logicalTag)
        .toSet()
        .length;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: selected
            ? primary.withValues(alpha: 0.09)
            : context.palette.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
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
            '${preset.description.isEmpty ? '流分类分流' : preset.description}'
            ' · $setCount 规则集 / ${preset.policies.length} 策略',
            style: AppText.of(context).bodySmall(
              context.palette.textSecondary,
            ),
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
                    _engine.selectPreset(preset.id);
                    showSkySnackBar(
                      context,
                      '已应用模板「${preset.name}」'
                      '${_engine.connected ? '，内核已热重载' : ''}',
                    );
                  },
                  borderRadius: BorderRadius.circular(13),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 22, vertical: 10),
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
                    padding: const EdgeInsets.symmetric(
                        horizontal: 22, vertical: 10),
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
    return SectionCard(
      title: '出口池',
      subtitle: '候选出口集合；选择器决定在池内如何挑节点，改动立即生效并持久化',
      accentColor: AppColors.accentViolet,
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
            if (i != pools.length - 1) const SizedBox(height: 8),
          ],
          const SizedBox(height: AppSpacing.md),
          _newButton('新建出口池', () => _editPool(null)),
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
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.tile),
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
                      refCount == 0
                          ? '未被流策略引用 · 健康 待测速'
                          : '被 $refCount 条流策略引用 · 健康 待测速',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              Switch(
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
              Text(
                node.protocol.name,
                style: AppText.of(context).mono(
                  size: 11.5,
                  color: context.palette.textMuted,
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
    return SectionCard(
      title: '规则集',
      subtitle: '开源 .srs 集合（SagerNet），供流分类引用；下载后本地缓存',
      accentColor: AppColors.accent,
      trailing: TextButton.icon(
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('规则集来源（可同时开启多个，同分类合并引用）', style: AppText.of(context).caption()),
          const SizedBox(height: 6),
          for (final entry in RulesetSource.labels.entries) ...<Widget>[
            _sourceCard(entry.key, entry.value),
            const SizedBox(height: 8),
          ],
          if (_engine.rulesetProgress != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            LinearProgressIndicator(
              value: _engine.rulesetProgress!.$2 == 0
                  ? null
                  : _engine.rulesetProgress!.$1 / _engine.rulesetProgress!.$2,
            ),
            const SizedBox(height: 4),
            Text(
              _engine.rulesetStatus ?? '',
              style: AppText.of(context).caption(),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          for (int i = 0; i < _ruleSets.length; i++) ...<Widget>[
            _ruleSetRow(_ruleSets[i]),
            if (i != _ruleSets.length - 1) const SizedBox(height: 8),
          ],
          const SizedBox(height: AppSpacing.md),
          _newButton('添加规则集', () => _editRuleSet(null)),
        ],
      ),
    );
  }

  Widget _ruleSetRow(_RuleSet ruleSet) {
    return Material(
      color: context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.tile),
      child: InkWell(
        onTap: () => _editRuleSet(ruleSet),
        borderRadius: BorderRadius.circular(AppRadius.tile),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.tile),
            border: Border.all(color: context.palette.border),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      ruleSet.name,
                      style: AppText.of(context).mono(
                        size: 12.5,
                        weight: FontWeight.w700,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        TagChip(label: ruleSet.type),
                        Text(
                          '${ruleSet.updated} · '
                          '被 ${ruleSet.refCount} 条分类引用',
                          style: AppText.of(context).caption(),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '立即更新',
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
              Switch(
                value: ruleSet.enabled,
                onChanged: (bool v) => _engine.setRuleSetEnabled(ruleSet.id, v),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Generic four-layer list: name / detail / reference count / switch,
  // tap to edit in a bottom sheet, button to create.
  // ------------------------------------------------------------------
  Widget _layerCard({
    required String title,
    required String subtitle,
    required List<_LayerItem> items,
    required Color accent,
    required VoidCallback onNew,
    required ValueChanged<_LayerItem> onEdit,
    bool togglePolicies = true,
  }) {
    return SectionCard(
      title: title,
      subtitle: subtitle,
      accentColor: accent,
      trailing: TagChip(
        label: '${items.where((_LayerItem i) => i.enabled).length} 启用',
        mono: true,
      ),
      child: Column(
        children: <Widget>[
          for (int i = 0; i < items.length; i++) ...<Widget>[
            _layerRow(items[i], accent, () => onEdit(items[i]),
                togglePolicies: togglePolicies),
            if (i != items.length - 1) const SizedBox(height: 8),
          ],
          const SizedBox(height: AppSpacing.md),
          _newButton('新建$title', onNew),
        ],
      ),
    );
  }

  Widget _layerRow(_LayerItem item, Color accent, VoidCallback onTap,
      {bool togglePolicies = true}) {
    return Material(
      color: context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.tile),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.tile),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.tile),
            border: Border.all(color: context.palette.border),
          ),
          child: Row(
            children: <Widget>[
              StatusDot(
                color: item.enabled ? accent : AppColors.neutral,
                size: 6,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            item.name,
                            style: AppText.of(context)
                                .body()
                                .copyWith(fontWeight: FontWeight.w600),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (item.meta != null) ...<Widget>[
                          const SizedBox(width: AppSpacing.sm),
                          TagChip(label: item.meta!, color: accent),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${item.detail} · 被 ${item.refCount} 处引用',
                      style: AppText.of(context).caption(),
                    ),
                  ],
                ),
              ),
              Switch(
                value: item.enabled,
                onChanged: togglePolicies
                    ? (bool v) => _engine.setPolicyEnabled(item.id, v)
                    : null,
              ),
              Icon(
                Icons.chevron_right,
                size: 18,
                color: context.palette.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _newButton(String label, VoidCallback onPressed) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: const Icon(Icons.add, size: 17),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.tile),
          ),
          side: BorderSide(color: context.palette.borderStrong),
          foregroundColor: context.palette.textPrimary,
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
    final List<String> ids =
        _profile.policies.map((FlowPolicy p) => p.id).toList();
    final String moved = ids.removeAt(index);
    ids.insert(target, moved);
    _engine.reorderPolicies(ids);
  }

  Widget _routeChainCard() {
    return SectionCard(
      title: '路由链',
      subtitle: '编译后的真实匹配顺序，自上而下首中即停；排序即优先级',
      accentColor: AppColors.accentMint,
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
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.tile),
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
    return SectionCard(
      title: '命中分析',
      subtitle: '每条策略的命中次数与流量（来自内核连接统计）',
      accentColor: AppColors.accentBlue,
      child: Text(
        _engine.connected
            ? '内核运行中，但当前版本尚未上报逐策略命中统计；'
                '连接日志与总流量见「洞察」页。'
            : '暂无数据：连接内核并产生流量后，这里会显示逐策略命中统计。'
                '当前不会用模拟数据填充。',
        style: AppText.of(context).bodySmall(),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Match simulator: resident entry on the overview and its own
  // sub-page. Type a domain, see the hit chain and why.
  // ------------------------------------------------------------------
  Widget _simulatorCard() {
    return _plainCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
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
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _simController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onSubmitted: (_) => _runSimulation(),
                  decoration: skyInputDecoration(
                    context,
                    hint: '例如 chat.openai.com',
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
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 15),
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
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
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
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.tile),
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
          Text(result.reason, style: AppText.of(context).bodySmall()),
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
      packageNames: of('package_name'),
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
                                  : TextField(
                                      controller: rows[i].$2,
                                      decoration: skyInputDecoration(
                                        context,
                                        label: '',
                                        hint: _conditionTypes
                                            .where(
                                                ((String, String, String) t) =>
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

  Future<void> _editBehaviour(_LayerItem? item) async {
    // Behaviours are dispositions attached to policies, not standalone
    // objects; explain instead of pretending to edit.
    showSkySnackBar(
      context,
      '流行为是策略的处置方式：在「流策略」里调整对应策略，或切换预置方案。',
    );
  }

  Future<void> _editPolicy(_LayerItem? item) async {
    final FlowPolicy? policy = item == null
        ? null
        : _profile.policies.where((p) => p.id == item.id).firstOrNull;
    final List<String> poolNames =
        _profile.pools.map((ExitPool p) => p.name).toList();
    final ExitPool? currentPoolModel = policy?.poolId == null
        ? (_profile.pools.isEmpty ? null : _profile.pools.first)
        : (_profile.poolById(policy!.poolId) ??
            (_profile.pools.isEmpty ? null : _profile.pools.first));
    final String currentPool = currentPoolModel?.name ?? '';
    // The pool owns the selector (compiler reads pool level first);
    // the policy mirrors it via EngineController.setPoolSelector.
    final SelectorType currentSelector = currentPoolModel?.selectorType ??
        policy?.selectorType ??
        SelectorType.auto;
    final String? currentNodeId =
        currentPoolModel?.selectedNodeId ?? policy?.selectedNodeId;
    final Map<String, String>? result = await _showEditorSheet(
      title: item == null ? '新建流策略' : '编辑流策略',
      fields: <_Field>[
        _Field('name', '名称', item?.name ?? '', hint: '例如 游戏'),
        _Field(
          'pool',
          '绑定出口池',
          currentPool,
          options: poolNames.isEmpty ? const <String>['（无出口池）'] : poolNames,
        ),
        _Field(
          'behavior',
          '流行为（命中后怎么处理）',
          _actionLabel(policy?.action.type ?? FlowActionType.route),
          options: const <String>['代理', '直连', '拦截', 'DNS'],
        ),
        _Field(
          'selector',
          '选择器',
          _selectorLabel(currentSelector),
          options: const <String>['自动', '手动', '故障转移', '负载均衡'],
        ),
        _Field(
          'priority',
          '优先级（数字大先匹配，0 默认）',
          policy == null || policy.priority == 0 ? '' : '${policy.priority}',
          hint: '0',
        ),
        if (item == null)
          const _Field('suffix', '域名后缀（每行一条）', '',
              hint: 'example.com', multiline: true),
      ],
      canDelete: item != null,
      initialChoices: <String, String>{
        if (currentNodeId != null) 'node': currentNodeId,
        'ruleSets':
            (policy?.flowClass.ruleSetTags ?? const <String>[]).join(','),
      },
      extraBuilder: _policySelectorExtra,
    );
    if (result == null || !mounted) return;
    if (result.containsKey('__delete')) {
      _engine.deletePolicy(item!.id);
      showSkySnackBar(context, '流策略「${item.name}」已删除');
      return;
    }
    final ExitPool? pool = _profile.pools
        .where((ExitPool p) => p.name == result['pool'])
        .firstOrNull;
    final SelectorType selector = _selectorOf(result['selector']!);
    final FlowAction action = switch (result['behavior']) {
      '直连' => const FlowAction.direct(),
      '拦截' => const FlowAction.reject(),
      'DNS' => const FlowAction.dns(),
      _ => const FlowAction.route(),
    };
    final int priority = int.tryParse(result['priority'] ?? '') ?? 0;
    final List<String> ruleSetTags = (result['ruleSets'] ?? '')
        .split(',')
        .where((String t) => t.isNotEmpty)
        .toList();
    // Validate the picked node against the (possibly re-bound) pool;
    // stale picks fall back to the first member, matching the
    // compiler's selector default.
    String? pickedNodeId;
    if (pool != null) {
      final List<ProxyNode> members = _engine.poolMembers(pool);
      final String? wanted = result['node'];
      pickedNodeId = members.any((ProxyNode n) => n.id == wanted)
          ? wanted
          : (members.isEmpty ? null : members.first.id);
    }
    if (item == null) {
      final List<String> suffixes = (result['suffix'] ?? '')
          .split('\n')
          .map((String v) => v.trim())
          .where((String v) => v.isNotEmpty)
          .toList();
      _engine.addClassPolicy(result['name']!, suffixes);
      final FlowPolicy created = _engine.profile.policies
          .lastWhere((FlowPolicy p) => p.name == result['name']);
      _engine.updatePolicy(created.id,
          poolId: pool?.id,
          selectorType: selector,
          action: action,
          priority: priority,
          ruleSetTags: ruleSetTags);
    } else {
      _engine.updatePolicy(
        item.id,
        name: result['name'],
        poolId: pool?.id,
        selectorType: selector,
        action: action,
        priority: priority,
        ruleSetTags: ruleSetTags,
      );
    }
    // Write the selector through the pool so the pool sub-page, the
    // proxy-page group and the compiled config all agree.
    if (pool != null) {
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

  /// Below-the-fields section of the policy editor: manual mode gets
  /// a single-choice member list of the bound pool; the automatic
  /// modes explain their probing behaviour instead.
  Widget _policySelectorExtra(
    BuildContext context,
    Map<String, String> choices,
    void Function(String key, String value) setChoice,
  ) {
    final ExitPool? pool = _profile.pools
        .where((ExitPool p) => p.name == choices['pool'])
        .firstOrNull;
    final SelectorType selector = _selectorOf(choices['selector'] ?? '自动');
    // Bound rule-sets (classifier by rule set), multi-select chips.
    final Set<String> boundSets = (choices['ruleSets'] ?? '')
        .split(',')
        .where((String t) => t.isNotEmpty)
        .toSet();
    final List<String> allTags = <String>{
      for (final RuleSetRef r in _profile.ruleSets) r.logicalTag,
    }.toList()
      ..sort();
    final Widget ruleSetSection = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('流分类 · 规则集（可多选）', style: AppText.of(context).caption()),
        const SizedBox(height: AppSpacing.xs),
        if (allTags.isEmpty)
          Text('暂无规则集，先在「规则集」子页添加', style: AppText.of(context).caption())
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: SingleChildScrollView(
              child: Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  for (final String tag in allTags)
                    FilterChip(
                      label: Text(tag, style: const TextStyle(fontSize: 12)),
                      selected: boundSets.contains(tag),
                      onSelected: (bool on) {
                        final Set<String> next = Set<String>.of(boundSets);
                        if (on) {
                          next.add(tag);
                        } else {
                          next.remove(tag);
                        }
                        setChoice('ruleSets', next.join(','));
                      },
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: AppSpacing.md),
      ],
    );
    if (selector != SelectorType.manual) {
      final String note = switch (selector) {
        SelectorType.auto => '自动：每 3 分钟测速一次，始终使用延迟最低的节点'
            '（容差 50ms 内不频繁切换）。',
        SelectorType.failover => '故障转移：每 1 分钟测速，粘住当前最优节点，'
            '失效或明显变慢时立即切换。',
        SelectorType.loadBalance => '负载均衡：按测速结果在池内挑选出口'
            '（每 3 分钟测速，容差 50ms）。',
        SelectorType.manual => '',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ruleSetSection,
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: Text(note, style: AppText.of(context).caption()),
          ),
        ],
      );
    }
    final List<ProxyNode> members =
        pool == null ? <ProxyNode>[] : _engine.poolMembers(pool);
    final String? wanted = choices['node'];
    final String? effectiveId = members.any((ProxyNode n) => n.id == wanted)
        ? wanted
        : (members.isEmpty ? null : members.first.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ruleSetSection,
        Text(
          pool == null ? '选择节点' : '选择节点（${pool.name} · ${members.length} 个）',
          style: AppText.of(context).caption(),
        ),
        const SizedBox(height: AppSpacing.xs),
        if (members.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: Text(
              '出口池里还没有节点。先到「代理」页导入订阅，'
              '再回来选手动节点；未选时连接会走池内第一个可用出口。',
              style: AppText.of(context).bodySmall(),
            ),
          )
        else
          Container(
            constraints: const BoxConstraints(maxHeight: 252),
            margin: const EdgeInsets.only(bottom: AppSpacing.md),
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.tile),
              border: Border.all(color: context.palette.border),
            ),
            child: RadioGroup<String>(
              groupValue: effectiveId,
              onChanged: (String? id) {
                if (id != null) setChoice('node', id);
              },
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: members.length,
                itemBuilder: (BuildContext context, int i) {
                  final ProxyNode node = members[i];
                  final bool picked = node.id == effectiveId;
                  return InkWell(
                    onTap: () => setChoice('node', node.id),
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
                                  .bodySmall(
                                    context.palette.textPrimary,
                                  )
                                  .copyWith(
                                    fontWeight: picked
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                            ),
                          ),
                          TagChip(label: node.protocol.name, mono: true),
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            node.region ?? '--',
                            style: AppText.of(context).mono(
                              size: 11.5,
                              color: context.palette.textMuted,
                            ),
                          ),
                          if (picked) ...<Widget>[
                            const SizedBox(width: AppSpacing.sm),
                            Icon(
                              Icons.check_circle,
                              size: 16,
                              color: AppColors.accent,
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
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
    final DateTime? updated = _engine.sourceUpdatedAt(source);
    return Material(
      color: context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.tile),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.tile),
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
                    '支持 ${_engine.supportedCountFor(source)} 个分类 · '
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
            Switch(
              value: enabled,
              onChanged: _engine.rulesetUpdating
                  ? null
                  : (bool v) => _toggleSource(source, v),
            ),
          ],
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
    return SectionCard(
      title: '自定义规则',
      subtitle: '优先级最高：域名按后缀匹配，也可填 IP / CIDR',
      accentColor: AppColors.accentViolet,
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
              borderRadius: BorderRadius.circular(AppRadius.tile),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.tile),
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
                    Switch(
                      value: rules[i].enabled,
                      onChanged: (bool v) =>
                          _engine.setCustomRuleEnabled(rules[i].id, v),
                    ),
                  ],
                ),
              ),
            ),
            if (i != rules.length - 1) const SizedBox(height: 8),
          ],
          const SizedBox(height: AppSpacing.md),
          _newButton('添加自定义规则', _addCustomRule),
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
                            maxLines: field.multiline ? 3 : 1,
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
  _LayerItem(this.id, this.name, this.detail, this.refCount, {this.meta});

  final String id;
  String name;
  String detail;
  final int refCount;
  String? meta;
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
    this.multiline = false,
  });

  final String key;
  final String label;
  final String initial;
  final String? hint;
  final List<String>? options;
  final bool multiline;
}
