import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import '../../data/app_store.dart' show HomeTrafficCollapsedStyle;
import '../../data/home_cards.dart';
import 'card_style_picker.dart' show showCardStyleEditorSheet;
import 'card_system.dart';

/// 首页每卡右上角统一样式按钮 + 菜单：按钮只留调色板图标
/// （图标锚点，语义标签「调色板」），位置每卡一致（标题行右侧、展开锚点左侧、第一行等高），
/// 点开菜单选折叠样式 / 展开样式 / 主题三段。后续新增首页卡
/// 直接复用本组件即可。
///
/// - 折叠样式：选项由各卡传入（流量四种专用样式，其余卡
///   单行摘要 / 信息小格）；选中即折叠预览并持久记住。
/// - 展开样式：标准 / 紧凑密度（四卡共用
///   [HomeCardExpandedStyle]）；选中即展开预览并持久记住。
/// - 主题：共用 [showCardStyleEditorSheet] 改这一张卡的
///   slot（home 范围）；全局与各范围默认仍在设置里改。
///   无样式 Provider（孤立测试）时不显示主题项，不承诺
///   存不下来的编辑。

String homeCardCollapsedStyleLabel(
        BuildContext context, HomeCardCollapsedStyle style) =>
    switch (style) {
      HomeCardCollapsedStyle.line => context.pick('单行摘要', 'One-line summary'),
      HomeCardCollapsedStyle.tiles => context.pick('信息小格', 'Info tiles'),
      HomeCardCollapsedStyle.connectionE => context.pick('状态主行', 'State first'),
      HomeCardCollapsedStyle.connectionF => context.pick('节点主行', 'Node first'),
      HomeCardCollapsedStyle.connectionG =>
        context.pick('延迟仪表', 'Latency gauge'),
    };

String homeCardExpandedStyleLabel(
        BuildContext context, HomeCardExpandedStyle style) =>
    switch (style) {
      HomeCardExpandedStyle.standard => context.pick('标准', 'Standard'),
      HomeCardExpandedStyle.compact => context.pick('紧凑', 'Compact'),
    };

String homeTrafficCollapsedStyleLabel(
        BuildContext context, HomeTrafficCollapsedStyle style) =>
    switch (style) {
      HomeTrafficCollapsedStyle.fiveTiles => context.pick('四格小卡', 'Four tiles'),
      HomeTrafficCollapsedStyle.rateHero => context.pick('速率主视觉', 'Rate hero'),
      HomeTrafficCollapsedStyle.miniRiver =>
        context.pick('深色迷你河流', 'Dark mini river'),
      HomeTrafficCollapsedStyle.dualRings => context.pick('双圆环', 'Dual rings'),
    };

/// Content padding for one expanded density: compact truly
/// tightens the card inset (the style padding still scales it
/// inside SkyCard, so 主题 spacing keeps working on top).
EdgeInsets homeCardContentPadding(HomeCardExpandedStyle style) =>
    EdgeInsets.all(style.isCompact ? AppSpacing.s10 : AppSpacing.cardPadding);

/// One collapsed-style choice in the menu (id + display label).
class HomeCardStyleOption {
  const HomeCardStyleOption({required this.id, required this.label});

  final String id;
  final String label;
}

class HomeCardStyleButton extends StatelessWidget {
  const HomeCardStyleButton({
    super.key,
    required this.cardId,
    required this.slotId,
    required this.slotLabel,
    required this.collapsedOptions,
    required this.collapsedId,
    required this.onCollapsedSelected,
    required this.expandedStyle,
    required this.onExpandedSelected,
  });

  /// Home card id (see HomeCards); keys the button per card.
  final String cardId;

  /// Single-card theme slot this card renders with.
  final String slotId;
  final String slotLabel;

  final List<HomeCardStyleOption> collapsedOptions;
  final String collapsedId;
  final ValueChanged<String> onCollapsedSelected;

  final HomeCardExpandedStyle expandedStyle;
  final ValueChanged<HomeCardExpandedStyle> onExpandedSelected;

  Widget _sectionHeader(BuildContext context, String zh, String en) {
    return Text(
      context.pick(zh, en),
      style: AppText.of(context).caption().copyWith(
            fontWeight: FontWeight.w700,
            color: context.palette.textSecondary,
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final bool themeAvailable = context.hasCardStyleProvider;
    return PopupMenuButton<String>(
      key: ValueKey<String>('home-$cardId-style-menu'),
      tooltip: context.pick('样式：$slotLabel', 'Style: $slotLabel'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onSelected: (String picked) {
        if (picked == 'theme') {
          showCardStyleEditorSheet(
            context,
            scope: CardStyleScope.home,
            slotId: slotId,
            slotLabel: slotLabel,
          );
        } else if (picked.startsWith('collapsed:')) {
          onCollapsedSelected(picked.substring('collapsed:'.length));
        } else if (picked.startsWith('expanded:')) {
          onExpandedSelected(HomeCardExpandedStyle.fromName(
              picked.substring('expanded:'.length)));
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          enabled: false,
          child: _sectionHeader(context, '折叠样式', 'Collapsed style'),
        ),
        for (final HomeCardStyleOption option in collapsedOptions)
          CheckedPopupMenuItem<String>(
            value: 'collapsed:${option.id}',
            checked: option.id == collapsedId,
            child: Text(option.label),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          enabled: false,
          child: _sectionHeader(context, '展开样式', 'Expanded style'),
        ),
        for (final HomeCardExpandedStyle option in HomeCardExpandedStyle.values)
          CheckedPopupMenuItem<String>(
            value: 'expanded:${option.name}',
            checked: option == expandedStyle,
            child: Text(homeCardExpandedStyleLabel(context, option)),
          ),
        if (themeAvailable) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'theme',
            child: Row(
              children: <Widget>[
                Icon(
                  context.cardStyleConfig.hasOverride(slotId: slotId)
                      ? Icons.palette
                      : Icons.palette_outlined,
                  size: 18,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(context.pick('主题', 'Theme')),
              ],
            ),
          ),
        ],
      ],
      // Icon anchor （定版 §3/§7): palette glyph, no text,
      // same box as the expand anchor. A filled palette
      // marks a card whose theme slot is individually set,
      // same signal as CardStyleEntryButton.
      child: Semantics(
        button: true,
        label: context.pick('调色板', 'Palette'),
        child: SizedBox(
          width: SkyCardTemplate.expandCapsuleHeight,
          height: SkyCardTemplate.expandCapsuleHeight,
          child: Icon(
            themeAvailable &&
                    context.cardStyleConfig.hasOverride(slotId: slotId)
                ? Icons.palette
                : Icons.palette_outlined,
            size: 18,
            color: themeAvailable &&
                    context.cardStyleConfig.hasOverride(slotId: slotId)
                ? palette.primarySolid
                : palette.textMuted,
          ),
        ),
      ),
    );
  }
}

/// 折叠「信息小格」摘要：与单行摘要同一份真实值，排成带标签
/// 的小格（两列）。各卡只传自己的字段，不跨卡通用。
class HomeCardSummaryTiles extends StatelessWidget {
  const HomeCardSummaryTiles({
    super.key,
    required this.items,
  });

  /// (label, value) pairs in display order.
  final List<(String, String)> items;

  @override
  Widget build(BuildContext context) {
    // 摘要最多四字段（定版硬约束）：小格也守同一上限，
    // 超出直接在调试期暴露，不静默多排一行。
    assert(items.length <= 4, '摘要最多四字段');
    final SkyPalette palette = context.palette;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double tileWidth = (constraints.maxWidth - AppSpacing.sm) / 2;
        return Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            for (final (String label, String value) in items)
              SizedBox(
                width: tileWidth,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.s10,
                    vertical: AppSpacing.sm,
                  ),
                  decoration: BoxDecoration(
                    color: palette.surfaceMuted,
                    border: Border.all(color: palette.border),
                    borderRadius: BorderRadius.circular(AppRadius.innerCard),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        label,
                        softWrap: true,
                        overflow: TextOverflow.visible,
                        style: AppText.of(context).caption(),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        value,
                        softWrap: true,
                        overflow: TextOverflow.visible,
                        style: AppText.of(context).bodySmall().copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
