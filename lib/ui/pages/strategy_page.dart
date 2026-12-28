import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 04 策略 — the four-layer routing model (classification → behaviour →
/// policy → exit pool), preset schemes and the ordered route chain.
class StrategyPage extends StatefulWidget {
  const StrategyPage({super.key});

  @override
  State<StrategyPage> createState() => _StrategyPageState();
}

class _StrategyPageState extends State<StrategyPage> {
  String _selectedPresetId = MockData.presets.first.id;
  final List<RouteChainStep> _chain =
      List<RouteChainStep>.of(MockData.routeChain);

  void _moveStep(int index, int delta) {
    final int target = index + delta;
    if (target < 0 || target >= _chain.length) return;
    setState(() {
      final RouteChainStep step = _chain.removeAt(index);
      _chain.insert(target, step);
    });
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
        const PageHeader(
          number: '03',
          title: '策略',
          subtitle: '四层分流模型：先分类，再决定行为与出口',
        ),
        const SizedBox(height: AppSpacing.xl),
        _fourLayerCard(),
        const SizedBox(height: AppSpacing.md),
        _presetsCard(context),
        const SizedBox(height: AppSpacing.md),
        _routeChainCard(),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Four-layer model overview
  // ------------------------------------------------------------------
  Widget _fourLayerCard() {
    const List<_Layer> layers = <_Layer>[
      _Layer(
        number: 'L1',
        title: '流分类',
        icon: Icons.category_outlined,
        color: AppColors.accent,
        detail: '按域名集、IP 段与应用把连接归入用途分组',
        example: 'AI / 流媒体 / 社交 / 国内 / 广告',
      ),
      _Layer(
        number: 'L2',
        title: '流行为',
        icon: Icons.call_split_outlined,
        color: AppColors.accentMint,
        detail: '决定每类流量的处置方式',
        example: '代理 / 直连 / 拦截 / 拒绝',
      ),
      _Layer(
        number: 'L3',
        title: '流策略',
        icon: Icons.tune_outlined,
        color: AppColors.accentBlue,
        detail: '在候选出口中挑选的算法',
        example: '自动最优 / 手动 / 故障转移',
      ),
      _Layer(
        number: 'L4',
        title: '出口池',
        icon: Icons.hub_outlined,
        color: AppColors.accentViolet,
        detail: '订阅节点与内置出口组成的候选集合',
        example: '11 个节点 · 直连 · 拦截',
      ),
    ];
    return SectionCard(
      title: '四层模型总览',
      subtitle: '一条连接依次经过四层，最终落到具体出口',
      accentColor: AppColors.accentViolet,
      child: Column(
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool wide = constraints.maxWidth >= 760;
              if (!wide) {
                return Column(
                  children: <Widget>[
                    for (int i = 0; i < layers.length; i++) ...<Widget>[
                      _layerCard(layers[i]),
                      if (i != layers.length - 1)
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: 4),
                          child: Icon(
                            Icons.arrow_downward,
                            size: 16,
                            color: context.palette.textMuted,
                          ),
                        ),
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (int i = 0; i < layers.length; i++) ...<Widget>[
                    Expanded(child: _layerCard(layers[i])),
                    if (i != layers.length - 1)
                      Padding(
                        padding: EdgeInsets.only(top: 34),
                        child: Icon(
                          Icons.arrow_forward,
                          size: 16,
                          color: context.palette.textMuted,
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.md),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: context.palette.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.palette.border),
            ),
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text('示例链路：', style: AppText.of(context).caption()),
                const TagChip(label: 'api.openai.com', mono: true),
                Icon(
                  Icons.arrow_forward,
                  size: 14,
                  color: context.palette.textMuted,
                ),
                const TagChip(label: '分类 · AI 服务'),
                Icon(
                  Icons.arrow_forward,
                  size: 14,
                  color: context.palette.textMuted,
                ),
                const TagChip(label: '行为 · 代理'),
                Icon(
                  Icons.arrow_forward,
                  size: 14,
                  color: context.palette.textMuted,
                ),
                const TagChip(label: '策略 · 自动最优'),
                Icon(
                  Icons.arrow_forward,
                  size: 14,
                  color: context.palette.textMuted,
                ),
                const TagChip(label: '出口 · 东京 01', color: AppColors.accentMint),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _layerCard(_Layer layer) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: layer.color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: layer.color.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(layer.icon, size: 19, color: layer.color),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                layer.number,
                style: AppText.of(context).mono(
                  size: 12,
                  color: layer.color,
                  weight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(layer.title, style: AppText.of(context).sectionTitle()),
          const SizedBox(height: 2),
          Text(layer.detail, style: AppText.of(context).bodySmall()),
          const SizedBox(height: AppSpacing.sm),
          Text(
            layer.example,
            style: AppText.of(context).mono(size: 11, color: context.palette.textMuted),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Preset schemes
  // ------------------------------------------------------------------
  Widget _presetsCard(BuildContext context) {
    return SectionCard(
      title: '预置方案',
      subtitle: '一键切换整套四层配置，之后仍可逐项微调',
      accentColor: AppColors.accent,
      child: Column(
        children: <Widget>[
          for (int i = 0; i < MockData.presets.length; i++) ...<Widget>[
            _presetRow(context, MockData.presets[i]),
            if (i != MockData.presets.length - 1)
              const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ),
    );
  }

  Widget _presetRow(BuildContext context, StrategyPreset preset) {
    final bool selected = preset.id == _selectedPresetId;
    return Material(
      color: selected
          ? AppColors.accent.withValues(alpha: 0.09)
          : context.palette.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: () {
          setState(() => _selectedPresetId = preset.id);
          showSkySnackBar(context, '已应用方案「${preset.name}」');
        },
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.55)
                  : context.palette.border,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                selected
                    ? Icons.check_circle
                    : Icons.radio_button_unchecked,
                size: 21,
                color: selected ? AppColors.accent : context.palette.textMuted,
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
                            preset.name,
                            style: AppText.of(context).body().copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (preset.recommended) ...<Widget>[
                          const SizedBox(width: AppSpacing.sm),
                          const TagChip(
                            label: '推荐',
                            color: AppColors.accentMint,
                          ),
                        ],
                        if (selected) ...<Widget>[
                          const SizedBox(width: AppSpacing.sm),
                          const StatusLabel(
                            color: AppColors.success,
                            label: '使用中',
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(preset.description, style: AppText.of(context).bodySmall()),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      preset.layerSummary,
                      style: AppText.of(context).mono(
                        size: 11,
                        color: context.palette.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Text(preset.updatedLabel, style: AppText.of(context).caption()),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Ordered route chain
  // ------------------------------------------------------------------
  Widget _routeChainCard() {
    return SectionCard(
      title: '路由链顺序',
      subtitle: '自上而下匹配，命中即停；用箭头调整优先级',
      accentColor: AppColors.accentMint,
      child: Column(
        children: <Widget>[
          for (int i = 0; i < _chain.length; i++) ...<Widget>[
            _chainRow(i),
            if (i != _chain.length - 1)
              Padding(
                padding: EdgeInsets.only(left: 27),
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
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.palette.border),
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
                Text(
                  step.title,
                  style: AppText.of(context).body().copyWith(fontWeight: FontWeight.w600),
                ),
                Text(step.detail, style: AppText.of(context).caption()),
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
          const SizedBox(width: AppSpacing.sm),
          IconButton(
            tooltip: '上移',
            onPressed: index == 0 ? null : () => _moveStep(index, -1),
            icon: const Icon(Icons.keyboard_arrow_up, size: 20),
            color: context.palette.textSecondary,
            disabledColor: context.palette.textMuted.withValues(alpha: 0.4),
          ),
          IconButton(
            tooltip: '下移',
            onPressed: isFinal ? null : () => _moveStep(index, 1),
            icon: const Icon(Icons.keyboard_arrow_down, size: 20),
            color: context.palette.textSecondary,
            disabledColor: context.palette.textMuted.withValues(alpha: 0.4),
          ),
        ],
      ),
    );
  }
}

class _Layer {
  const _Layer({
    required this.number,
    required this.title,
    required this.icon,
    required this.color,
    required this.detail,
    required this.example,
  });

  final String number;
  final String title;
  final IconData icon;
  final Color color;
  final String detail;
  final String example;
}
