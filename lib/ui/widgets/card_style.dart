import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'scroll_card.dart';

/// Card style system: data model (no rendering).
///
/// Three layers decide how any card looks, weakest first:
///   factory defaults < global patch < scope patch < slot patch
/// * global: the user's default for every card;
/// * scope ([CardStyleScope.home] / [CardStyleScope.rules] /
///   [CardStyleScope.proxy] / [CardStyleScope.subscription] /
///   [CardStyleScope.tools]): every card in that area; home
///   covers the traffic and network shells only (appearance,
///   no info fields); tools covers the tools-page group cards
///   (see ToolsCardGroups — a future group joins the scope
///   automatically through its `tools.<key>` slot);
/// * slot: one specific place, addressed by a caller-chosen id
///   (e.g. `'home.exit'`), overriding scope and global.
///
/// A [CardStylePatch] is sparse: null fields mean "follow the layer
/// below", so a scope can change only the corner radius while the
/// rest keeps following the global style. Custom values merge
/// field-by-field for the same reason.
///
/// The ten built-in appearances are full templates, not just names:
/// `CardTemplates.of(appearance, palette)` (card_system.dart)
/// materialises every custom field from the template, so custom
/// editing always starts from a complete copy of the chosen
/// template — never from a blank form.
///
/// Only differences are ever written: a layer's patch is the
/// sparse diff against the layer below (see
/// [CardStylePatch.diffAgainst] and
/// [CardStyleConfig.inheritedPatchFor]), so touching one slider
/// stores one field — it never freezes a complete template copy
/// into the config and blocks the layers below from showing
/// through everywhere else.
///
/// 滚动卡定版（2027-01-02，旧卡规则全部作废）：先排右侧
/// 开关再排左侧文字，滚动屏整宽，开关
/// 不随文字变动；开关在下区同行横排、填不下到上方行继续；
/// 按钮只显示文字（调色板/展开为图标锚点），展开同规则；
/// 属性左到右满排换行、间距一字，标题左、调色板与展开在
/// 右，摘要最多四事实，「更多」在最右下。排版由模板层
/// 实现；本层只保留主题/滚动屏等仍生效的设置，旧的左右
/// 间距、自适应/固定高度、信息样式四档、徽标形、密度只
/// 留模型字段兼容旧存档，解析时一律停用、不再露出入口。
///
/// Rendering lives in card_system.dart ([SkyCard] is re-exported
/// from there together with this file), the draft editor (sticky
/// real-card preview, save / cancel / undo) in
/// card_style_picker.dart. Nothing here touches existing pages;
/// pages opt in by resolving a style and handing it to a card.

/// The ten built-in card appearances （内置模板）.
enum CardAppearance {
  creamGradient('奶油渐变', 'Cream Gradient'),
  cloudWhite('云朵白', 'Cloud White'),
  deepSeaNight('深海夜', 'Deep Sea Night'),
  rainbowBorder('彩虹描边', 'Rainbow Border'),
  mint('薄荷', 'Mint'),
  sakura('樱花', 'Sakura'),
  sunset('落日', 'Sunset'),
  minimal('极简', 'Minimal'),
  frostedGlass('毛玻璃', 'Frosted Glass'),
  starrySky('星空', 'Starry Sky');

  const CardAppearance(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static CardAppearance? parse(String? name) {
    for (final CardAppearance value in CardAppearance.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Legacy information-layout档位，兼容旧存档保留。
/// 滚动卡不再按四档排版：[CardStyleConfig.resolve] 一律
/// 解析为 [CardInfoStyle.detailed]（字段全显、展开左对齐
/// 行），编辑器不再露出四档入口，旧存档的值不生效。
enum CardInfoStyle {
  compact('简洁', 'Compact'),
  detailed('详细', 'Detailed'),
  badge('徽标', 'Badges'),
  custom('自定义', 'Custom Fields');

  const CardInfoStyle(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static CardInfoStyle? parse(String? name) {
    for (final CardInfoStyle value in CardInfoStyle.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// An information field a card can show. Callers supply values
/// keyed by field; the resolved field set is the card kind's
/// full set (滚动卡摘要四事实由模板层截取，展开全显），旧的
/// 勾选字段集只兼容旧存档、不再决定显隐。
enum CardInfoField {
  status('状态', 'Status'),
  route('走向', 'Route'),
  latency('延迟', 'Latency'),
  traffic('流量', 'Traffic'),
  node('节点', 'Node'),
  protocol('协议', 'Protocol'),
  region('地区', 'Region'),
  updatedAt('更新时间', 'Updated');

  const CardInfoField(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static CardInfoField? parse(String? name) {
    for (final CardInfoField value in CardInfoField.values) {
      if (value.name == name) return value;
    }
    return null;
  }

  /// Legacy per-style field matrix, kept only so old archives /
  /// audits can still read it. Resolution no longer consults
  /// the non-detailed rows: every kind resolves to its full
  /// [CardKind.fields] set.
  static List<CardInfoField> defaultsFor(CardInfoStyle style,
      [CardKind kind = CardKind.all]) {
    List<CardInfoField> pick(List<CardInfoField> wanted) => <CardInfoField>[
          for (final CardInfoField f in kind.fields)
            if (wanted.contains(f)) f,
        ];
    return switch (style) {
      CardInfoStyle.compact => pick(const <CardInfoField>[
          CardInfoField.status,
          CardInfoField.route,
          CardInfoField.latency,
          CardInfoField.traffic,
        ]),
      CardInfoStyle.badge => pick(const <CardInfoField>[
          CardInfoField.status,
          CardInfoField.route,
          CardInfoField.latency,
          CardInfoField.traffic,
          CardInfoField.protocol,
          CardInfoField.region,
        ]),
      CardInfoStyle.detailed => kind.fields,
      CardInfoStyle.custom => pick(customDefaults),
    };
  }

  static const List<CardInfoField> customDefaults = <CardInfoField>[
    CardInfoField.status,
    CardInfoField.route,
    CardInfoField.latency,
    CardInfoField.traffic,
    CardInfoField.node,
  ];
}

/// Where a style patch applies. [global] is the default layer;
/// the others override it for their whole area. [home] manages
/// the five home card shells' appearance, each with its own
/// slot. [strategy] manages the strategy-page block cards
/// （场景条 / 流量走向 / 入口区）; rule cards keep [rules] and
/// pool cards keep [proxy], so the rule table stays unchanged.
/// [insights] manages the insights-page block card （现在）;
/// destination / app / connection entry rows are not cards
/// and keep their own row rendering. [tools] manages the
/// tools-page group cards （诊断与测速 / 连接与系统 /
/// 应用与数据， registry-driven so future groups join
/// automatically); the entry rows inside a group are not
/// cards and keep their own row rendering.
enum CardStyleScope {
  global('全局', 'Global'),
  home('首页', 'Home'),
  strategy('策略', 'Strategy'),
  insights('洞察', 'Insights'),
  tools('工具', 'Tools'),
  rules('规则', 'Rules'),
  proxy('代理', 'Proxy'),
  subscription('订阅', 'Subscriptions');

  const CardStyleScope(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static CardStyleScope? parse(String? name) {
    for (final CardStyleScope value in CardStyleScope.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Which real card a style lands on. Each kind renders its
/// own [fields] in full （滚动卡展开全显） and the editor
/// previews that card (速度 / 连接数 / 时长 were removed from
/// [CardInfoField] because no real card ever rendered them).
enum CardKind {
  rule('规则卡', 'Rule Card', <CardInfoField>[
    CardInfoField.status,
    CardInfoField.route,
    CardInfoField.node,
  ]),
  pool('出口池卡', 'Pool Card', <CardInfoField>[
    CardInfoField.status,
    CardInfoField.route,
    CardInfoField.latency,
    CardInfoField.updatedAt,
  ]),
  node('节点卡', 'Node Card', <CardInfoField>[
    CardInfoField.latency,
    CardInfoField.protocol,
    CardInfoField.region,
  ]),
  subscription('订阅卡', 'Subscription Card', <CardInfoField>[
    CardInfoField.traffic,
    CardInfoField.node,
    CardInfoField.updatedAt,
  ]),

  /// The 代理 scope covers pool cards and node rows together.
  proxy('代理卡', 'Proxy Cards', <CardInfoField>[
    CardInfoField.status,
    CardInfoField.route,
    CardInfoField.latency,
    CardInfoField.protocol,
    CardInfoField.region,
    CardInfoField.updatedAt,
  ]),

  /// Home connection shell: appearance only, the power orb /
  /// mode segment content is never field-gated.
  homeConnection('首页连接卡', 'Home Connection Card', <CardInfoField>[]),

  /// Home traffic shell: appearance only, its real content
  /// （河流 / 统计 / 实时进出） is never field-gated.
  homeTraffic('首页流量卡', 'Home Traffic Card', <CardInfoField>[]),

  /// Home default-exit shell: appearance only, the pool mode /
  /// current-node content is never field-gated. Its slot is
  /// `home.exit`, distinct from the pool card's `proxy.pool.<id>`
  /// slot on the proxy page.
  homeExit('首页默认出口卡', 'Home Default Exit Card', <CardInfoField>[]),

  /// Home other-routes shell: appearance only, pool / pinned /
  /// direct route content is never field-gated.
  homeOtherRoutes('首页其他路线卡', 'Home Other Routes Card', <CardInfoField>[]),

  /// Home network shell: appearance only, exit measurement
  /// content is never field-gated.
  homeNetwork('首页网络卡', 'Home Network Card', <CardInfoField>[]),

  /// The home scope spans all five home card shells.
  home('首页卡片', 'Home Cards', <CardInfoField>[]),

  /// Strategy scene strip: appearance only; scene name, counts
  /// and actions are never field-gated.
  strategyScene('策略场景条', 'Strategy Scene Strip', <CardInfoField>[]),

  /// Strategy traffic-flow / entry block: appearance only; its
  /// stages and entry actions are never field-gated.
  strategyFlow('策略流量走向卡', 'Strategy Flow Card', <CardInfoField>[]),

  /// Strategy content block （内容区：四页签/子页同壳）:
  /// appearance only; tabs and section bodies inside are
  /// never field-gated. Its slot is `strategy.content` —
  /// separate from `strategy.flow` so restyling the content
  /// card never restyles the traffic-flow card (and back).
  strategyContent('策略内容区卡', 'Strategy Content Card', <CardInfoField>[]),

  /// The strategy scope spans the scene strip, flow and
  /// content blocks, not rule or pool cards.
  strategy('策略区块卡', 'Strategy Block Cards', <CardInfoField>[]),

  /// Insights 现在 block card: appearance only; the share bar,
  /// tabs, filters and entry rows inside are never field-gated.
  /// Its slot is `insights.now`.
  insightsNow('洞察现在卡', 'Insights Now Card', <CardInfoField>[]),

  /// The insights scope spans the 现在 block card only.
  insights('洞察区块卡', 'Insights Block Cards', <CardInfoField>[]),

  /// One tools-page group card: appearance only; its entry
  /// rows are never field-gated. Any `tools.<key>` slot maps
  /// here, so a future registered group needs no new kind.
  toolsGroup('工具分组卡', 'Tools Group Card', <CardInfoField>[]),

  /// The tools scope spans every registered tools group card.
  tools('工具卡片', 'Tools Cards', <CardInfoField>[]),

  /// The global layer: every field any real card renders.
  all('全部卡片', 'All Cards', CardInfoField.values);

  const CardKind(this.label, this.labelEn, this.fields);

  final String label;
  final String labelEn;

  /// Fields this kind of card actually renders, catalog order.
  final List<CardInfoField> fields;

  /// The kind behind one layer: a slot id's prefix names its
  /// card (`policy.` / `proxy.pool.` / `proxy.single.` /
  /// `node.` / `proxy.subscription.`; legacy `pool.` /
  /// `single.` / `subscription.` still recognised so an
  /// unmigrated in-memory config keeps its kind), otherwise
  /// the scope decides.
  static CardKind of(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    if (slotId != null) {
      if (slotId.startsWith('policy.')) return CardKind.rule;
      if (slotId.startsWith('proxy.pool.') ||
          slotId.startsWith('proxy.single.') ||
          slotId.startsWith('pool.') ||
          slotId.startsWith('single.')) {
        return CardKind.pool;
      }
      if (slotId.startsWith('node.')) return CardKind.node;
      if (slotId.startsWith('proxy.subscription.') ||
          slotId.startsWith('subscription.')) {
        return CardKind.subscription;
      }
      if (slotId == 'home.connection') return CardKind.homeConnection;
      if (slotId == 'home.traffic') return CardKind.homeTraffic;
      if (slotId == 'home.exit') return CardKind.homeExit;
      if (slotId == 'home.otherRoutes') return CardKind.homeOtherRoutes;
      if (slotId == 'home.network') return CardKind.homeNetwork;
      if (slotId == 'strategy.scene') return CardKind.strategyScene;
      if (slotId == 'strategy.flow') return CardKind.strategyFlow;
      if (slotId == 'strategy.content') return CardKind.strategyContent;
      if (slotId == 'insights.now') return CardKind.insightsNow;
      if (slotId.startsWith('tools.') && slotId.length > 'tools.'.length) {
        return CardKind.toolsGroup;
      }
    }
    return switch (scope) {
      CardStyleScope.global => CardKind.all,
      CardStyleScope.home => CardKind.home,
      CardStyleScope.strategy => CardKind.strategy,
      CardStyleScope.insights => CardKind.insights,
      CardStyleScope.tools => CardKind.tools,
      CardStyleScope.rules => CardKind.rule,
      CardStyleScope.proxy => CardKind.proxy,
      CardStyleScope.subscription => CardKind.subscription,
    };
  }

  /// Concrete cards a preview can show for this kind: the global
  /// and proxy layers span several card types, so their editor
  /// lets the user switch the preview between them.
  List<CardKind> get previewKinds => switch (this) {
        CardKind.all => const <CardKind>[
            CardKind.pool,
            CardKind.node,
            CardKind.subscription,
            CardKind.rule,
          ],
        CardKind.proxy => const <CardKind>[CardKind.pool, CardKind.node],
        CardKind.home => const <CardKind>[
            CardKind.homeConnection,
            CardKind.homeTraffic,
            CardKind.homeExit,
            CardKind.homeOtherRoutes,
            CardKind.homeNetwork,
          ],
        CardKind.strategy => const <CardKind>[
            CardKind.strategyScene,
            CardKind.strategyFlow,
            CardKind.strategyContent,
          ],
        CardKind.insights => const <CardKind>[CardKind.insightsNow],
        CardKind.tools => const <CardKind>[CardKind.toolsGroup],
        _ => <CardKind>[this],
      };
}

/// Direction of the two-colour background gradient.
enum CardGradientDirection {
  diagonalDown('斜向', 'Diagonal', Alignment.topLeft, Alignment.bottomRight),
  horizontal('横向', 'Horizontal', Alignment.centerLeft, Alignment.centerRight),
  vertical('纵向', 'Vertical', Alignment.topCenter, Alignment.bottomCenter),
  diagonalUp(
      '反斜', 'Reverse Diagonal', Alignment.bottomLeft, Alignment.topRight);

  const CardGradientDirection(this.label, this.labelEn, this.begin, this.end);

  final String label;
  final String labelEn;
  final Alignment begin;
  final Alignment end;

  static CardGradientDirection? parse(String? name) {
    for (final CardGradientDirection value in CardGradientDirection.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Legacy badge shape,兼容旧存档保留。滚动卡属性左到右满排
/// 换行、一字间距，形状不再是用户设置：解析只取模板自带
/// 值（见 card_system.dart），编辑器不再露出徽标形入口。
enum CardBadgeShape {
  pill('胶囊', 'Pill'),
  rounded('圆角', 'Rounded'),
  square('方形', 'Square'),
  outline('描边', 'Outline');

  const CardBadgeShape(this.label, this.labelEn);

  final String label;
  final String labelEn;

  /// Corner radius for a badge of [height] in this shape.
  double radiusFor(double height) => switch (this) {
        CardBadgeShape.pill => height / 2,
        CardBadgeShape.rounded => 8,
        CardBadgeShape.square => 2,
        CardBadgeShape.outline => height / 2,
      };

  static CardBadgeShape? parse(String? name) {
    for (final CardBadgeShape value in CardBadgeShape.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Legacy density档位，兼容旧存档保留。滚动卡间距由定版
/// 规则决定（三区间距），密度不再缩放内边距/行距：解析
/// 一律标准，编辑器不再露出密度入口。
enum CardDensity {
  compact('紧凑', 'Compact', 0.75),
  standard('标准', 'Standard', 1),
  spacious('宽松', 'Spacious', 1.3);

  const CardDensity(this.label, this.labelEn, this.factor);

  final String label;
  final String labelEn;

  /// Legacy multiplier; resolution pins it to standard (1).
  final double factor;

  static CardDensity? parse(String? name) {
    for (final CardDensity value in CardDensity.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Animated border effect. Rendered on its own repaint-only layer
/// (see card_system.dart), so the card content never rebuilds for
/// the animation; [none] and reduced-motion render statically.
enum CardBorderEffect {
  none('关闭', 'Off'),
  shimmer('流光', 'Shimmer'),
  breathing('呼吸', 'Breathing'),
  rainbowFlow('彩虹流动', 'Rainbow Flow');

  const CardBorderEffect(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static CardBorderEffect? parse(String? name) {
    for (final CardBorderEffect value in CardBorderEffect.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// Semantic tone of one information item; colours its value.
enum CardInfoTone { neutral, success, warning, danger, accent }

const Object _unset = Object();

double? _clampNum(Object? raw, double min, double max) {
  if (raw is! num) return null;
  final double value = raw.toDouble();
  if (value.isNaN || value.isInfinite) return null;
  return value.clamp(min, max);
}

Color? _colorOf(Object? raw) =>
    raw is num ? Color(raw.toInt() & 0xFFFFFFFF) : null;

/// Control-id lists: blanks and duplicates dropped, order kept;
/// null stays null ("follow below") while an explicit empty
/// list stays empty ("hide nothing / default order").
List<String>? _cleanControlIds(Object? raw) {
  if (raw is! List) return null;
  final List<String> out = <String>[];
  for (final Object? item in raw) {
    if (item is String && item.isNotEmpty && !out.contains(item)) {
      out.add(item);
    }
  }
  return List<String>.unmodifiable(out);
}

/// Every customisable visual value of a card. All fields are
/// nullable: null means "follow the template / layer below".
/// A materialised copy of a built-in template (see
/// `CardTemplates.of`) has every field set, which is what the
/// custom editor starts from.
class CardCustomStyle {
  const CardCustomStyle({
    this.backgroundColor,
    this.backgroundOpacity,
    this.gradientStart,
    this.gradientEnd,
    this.gradientDirection,
    this.gradientEnabled,
    this.cornerRadius,
    this.borderColor,
    this.borderWidth,
    this.borderRainbow,
    this.shadowStrength,
    this.padding,
    this.showAccentBar,
    this.accentBarColor,
    this.accentBarWidth,
    this.titleColor,
    this.titleFontSize,
    this.subtitleColor,
    this.subtitleFontSize,
    this.latencyColor,
    this.latencyFontSize,
    this.badgeShape,
    this.badgeBackgroundColor,
    this.density,
    this.lineSpacing,
    this.fontScale,
    this.blurSigma,
    this.starField,
    this.borderEffect,
    this.borderEffectSpeed,
    this.borderEffectIntensity,
    this.adaptiveHeight,
    this.fixedHeight,
    this.railGap,
    this.scrollMode,
    this.scrollLines,
    this.scrollShowAll,
    this.scrollInterval,
    this.scrollSpeed,
    this.scrollEnabled,
    this.scrollHistoryEnabled,
    this.scrollExpandScroll,
    this.screenColorMode,
    this.screenBuiltin,
    this.screenColor,
    this.infoTitleColor,
    this.infoTitleSize,
    this.infoContentColor,
    this.infoContentSize,
    this.statusTextColor,
    this.statusTextSize,
    this.hiddenControls,
    this.controlOrder,
  });

  /// Legacy 左右间距 range/default,兼容旧存档保留。滚动卡
  /// 三区排布固定，不再有 8–32 滑杆设置；
  /// 常量只供旧代码/存档兼容，解析不读用户存的值。
  static const double minRailGap = 8;
  static const double maxRailGap = 32;
  static const double defaultRailGap = 14;

  /// Solid background. Setting this (without a gradient) replaces
  /// the template gradient; text colours are re-derived for
  /// contrast unless they are set explicitly.
  final Color? backgroundColor;

  /// 0..1 opacity applied to the background / gradient.
  final double? backgroundOpacity;

  /// Two-colour gradient; both stops must be set to take effect.
  final Color? gradientStart;
  final Color? gradientEnd;
  final CardGradientDirection? gradientDirection;

  /// 纯色 / 渐变 switch. Null keeps the legacy inference (a solid
  /// colour with no gradient stop is solid, otherwise gradient);
  /// an explicit false forces a solid fill even when a layer
  /// below supplies gradient stops, which a sparse patch could
  /// not otherwise switch off.
  final bool? gradientEnabled;

  /// Corner radius, 0..40.
  final double? cornerRadius;

  final Color? borderColor;

  /// Border width, 0..6 (0 = no static border).
  final double? borderWidth;

  /// Rainbow gradient border instead of [borderColor].
  final bool? borderRainbow;

  /// 0..1; 0 removes the shadow entirely.
  final double? shadowStrength;

  /// Inner padding, 4..32.
  final double? padding;

  /// Left accent bar （左边条）.
  final bool? showAccentBar;
  final Color? accentBarColor;

  /// Accent bar width, 0..10.
  final double? accentBarWidth;

  final Color? titleColor;

  /// Title font size, 11..26 (before [fontScale]).
  final double? titleFontSize;
  final Color? subtitleColor;

  /// Subtitle font size, 9..20 (before [fontScale]).
  final double? subtitleFontSize;

  /// Colour/size of the latency field wherever it is rendered.
  final Color? latencyColor;

  /// Latency font size, 10..24 (before [fontScale]).
  final double? latencyFontSize;

  /// Legacy:兼容旧存档，解析只取模板值（见 [CardBadgeShape]）。
  final CardBadgeShape? badgeShape;

  /// 卡内小块底色（展开胶囊/嵌套面等）; text on it is derived
  /// for contrast. This is a theme colour, still editable.
  final Color? badgeBackgroundColor;

  /// Legacy:兼容旧存档，解析一律标准（见 [CardDensity]）。
  final CardDensity? density;

  /// Text line-height multiplier, 1.0..1.9.
  final double? lineSpacing;

  /// Overall font multiplier, 0.8..1.4, applied on top of the
  /// per-role sizes.
  final double? fontScale;

  /// Backdrop blur （毛玻璃）, 0..30; 0 disables the blur layer.
  final double? blurSigma;

  /// Star particles over the background （星空）.
  final bool? starField;

  final CardBorderEffect? borderEffect;

  /// Effect speed multiplier, 0.25..3.
  final double? borderEffectSpeed;

  /// Effect strength, 0..1 (highlight brightness / pulse depth).
  final double? borderEffectIntensity;

  /// Legacy 自适应高度开关，兼容旧存档保留。滚动卡高度一律
  /// 随内容（滚动行数决定折叠高），解析恒为自适应，编辑器
  /// 不再露出开关，旧存档的关/固定值不生效。
  final bool? adaptiveHeight;

  /// Legacy 固定高度，兼容旧存档保留，解析不读。
  final double? fixedHeight;

  /// Legacy 左右间距，兼容旧存档保留。滚动卡文字距开关
  /// 固定一个中文字符，解析不读用户存的值，编辑器不再
  /// 露出滑杆。
  final double? railGap;

  /// 滚动卡 (scroll card) flat fields, layered like every
  /// other field here: null follows the layer below, so the
  /// global layer can set the default for all cards, a scope
  /// layer one card type, and a slot layer a single card —
  /// including [scrollEnabled] false to stop just that card
  /// while every other card keeps scrolling (the default).
  /// [scrollSettings] assembles them into [ScrollCardSettings].
  final ScrollCardMode? scrollMode;

  /// Visible information lines, 1..50 (custom, not just 1/2/3).
  final int? scrollLines;

  /// 展示全部 information lines instead of scrolling.
  final bool? scrollShowAll;

  /// Dwell seconds per step, 0.5..30.
  final double? scrollInterval;

  /// Scroll speed multiplier, 0.25..4.
  final double? scrollSpeed;

  /// Master scroll switch; default on for all cards.
  final bool? scrollEnabled;

  final bool? scrollHistoryEnabled;

  /// Keep scrolling while expanded (default: expanded shows
  /// everything without scrolling).
  final bool? scrollExpandScroll;

  /// Information-screen colour source: follow theme / built-in
  /// palette / custom [screenColor].
  final ScrollScreenColorMode? screenColorMode;

  /// Built-in screen palette id (see `scrollScreenPalettes`).
  final String? screenBuiltin;

  final Color? screenColor;

  /// 信息标题 / 信息内容 / 状态 colour + size on the screen.
  final Color? infoTitleColor;
  final double? infoTitleSize;
  final Color? infoContentColor;
  final double? infoContentSize;
  final Color? statusTextColor;
  final double? statusTextSize;

  /// Hidden control ids (`ScrollCardControls`), replaced
  /// wholesale per layer like the checked-field set.
  final List<String>? hiddenControls;

  /// User-dragged control order (control ids).
  final List<String>? controlOrder;

  bool get isEmpty =>
      backgroundColor == null &&
      backgroundOpacity == null &&
      gradientStart == null &&
      gradientEnd == null &&
      gradientDirection == null &&
      gradientEnabled == null &&
      cornerRadius == null &&
      borderColor == null &&
      borderWidth == null &&
      borderRainbow == null &&
      shadowStrength == null &&
      padding == null &&
      showAccentBar == null &&
      accentBarColor == null &&
      accentBarWidth == null &&
      titleColor == null &&
      titleFontSize == null &&
      subtitleColor == null &&
      subtitleFontSize == null &&
      latencyColor == null &&
      latencyFontSize == null &&
      badgeShape == null &&
      badgeBackgroundColor == null &&
      density == null &&
      lineSpacing == null &&
      fontScale == null &&
      blurSigma == null &&
      starField == null &&
      borderEffect == null &&
      borderEffectSpeed == null &&
      borderEffectIntensity == null &&
      adaptiveHeight == null &&
      fixedHeight == null &&
      railGap == null &&
      scrollMode == null &&
      scrollLines == null &&
      scrollShowAll == null &&
      scrollInterval == null &&
      scrollSpeed == null &&
      scrollEnabled == null &&
      scrollHistoryEnabled == null &&
      scrollExpandScroll == null &&
      screenColorMode == null &&
      screenBuiltin == null &&
      screenColor == null &&
      infoTitleColor == null &&
      infoTitleSize == null &&
      infoContentColor == null &&
      infoContentSize == null &&
      statusTextColor == null &&
      statusTextSize == null &&
      hiddenControls == null &&
      controlOrder == null;

  /// True when every field carries a value (a materialised
  /// template copy, as the custom editor works on).
  bool get isComplete => !isEmpty && _allSet;

  bool get _allSet =>
      backgroundColor != null &&
      backgroundOpacity != null &&
      gradientStart != null &&
      gradientEnd != null &&
      gradientDirection != null &&
      gradientEnabled != null &&
      cornerRadius != null &&
      borderColor != null &&
      borderWidth != null &&
      borderRainbow != null &&
      shadowStrength != null &&
      padding != null &&
      showAccentBar != null &&
      accentBarColor != null &&
      accentBarWidth != null &&
      titleColor != null &&
      titleFontSize != null &&
      subtitleColor != null &&
      subtitleFontSize != null &&
      latencyColor != null &&
      latencyFontSize != null &&
      badgeShape != null &&
      badgeBackgroundColor != null &&
      density != null &&
      lineSpacing != null &&
      fontScale != null &&
      blurSigma != null &&
      starField != null &&
      borderEffect != null &&
      borderEffectSpeed != null &&
      borderEffectIntensity != null &&
      adaptiveHeight != null &&
      fixedHeight != null &&
      railGap != null &&
      scrollMode != null &&
      scrollLines != null &&
      scrollShowAll != null &&
      scrollInterval != null &&
      scrollSpeed != null &&
      scrollEnabled != null &&
      scrollHistoryEnabled != null &&
      scrollExpandScroll != null &&
      screenColorMode != null &&
      screenBuiltin != null &&
      screenColor != null &&
      infoTitleColor != null &&
      infoTitleSize != null &&
      infoContentColor != null &&
      infoContentSize != null &&
      statusTextColor != null &&
      statusTextSize != null &&
      hiddenControls != null &&
      controlOrder != null;

  /// This style laid over [base]: set fields win, null fields
  /// keep the base value.
  CardCustomStyle mergeOver(CardCustomStyle base) => CardCustomStyle(
        backgroundColor: backgroundColor ?? base.backgroundColor,
        backgroundOpacity: backgroundOpacity ?? base.backgroundOpacity,
        gradientStart: gradientStart ?? base.gradientStart,
        gradientEnd: gradientEnd ?? base.gradientEnd,
        gradientDirection: gradientDirection ?? base.gradientDirection,
        gradientEnabled: gradientEnabled ?? base.gradientEnabled,
        cornerRadius: cornerRadius ?? base.cornerRadius,
        borderColor: borderColor ?? base.borderColor,
        borderWidth: borderWidth ?? base.borderWidth,
        borderRainbow: borderRainbow ?? base.borderRainbow,
        shadowStrength: shadowStrength ?? base.shadowStrength,
        padding: padding ?? base.padding,
        showAccentBar: showAccentBar ?? base.showAccentBar,
        accentBarColor: accentBarColor ?? base.accentBarColor,
        accentBarWidth: accentBarWidth ?? base.accentBarWidth,
        titleColor: titleColor ?? base.titleColor,
        titleFontSize: titleFontSize ?? base.titleFontSize,
        subtitleColor: subtitleColor ?? base.subtitleColor,
        subtitleFontSize: subtitleFontSize ?? base.subtitleFontSize,
        latencyColor: latencyColor ?? base.latencyColor,
        latencyFontSize: latencyFontSize ?? base.latencyFontSize,
        badgeShape: badgeShape ?? base.badgeShape,
        badgeBackgroundColor: badgeBackgroundColor ?? base.badgeBackgroundColor,
        density: density ?? base.density,
        lineSpacing: lineSpacing ?? base.lineSpacing,
        fontScale: fontScale ?? base.fontScale,
        blurSigma: blurSigma ?? base.blurSigma,
        starField: starField ?? base.starField,
        borderEffect: borderEffect ?? base.borderEffect,
        borderEffectSpeed: borderEffectSpeed ?? base.borderEffectSpeed,
        borderEffectIntensity:
            borderEffectIntensity ?? base.borderEffectIntensity,
        adaptiveHeight: adaptiveHeight ?? base.adaptiveHeight,
        fixedHeight: fixedHeight ?? base.fixedHeight,
        railGap: railGap ?? base.railGap,
        scrollMode: scrollMode ?? base.scrollMode,
        scrollLines: scrollLines ?? base.scrollLines,
        scrollShowAll: scrollShowAll ?? base.scrollShowAll,
        scrollInterval: scrollInterval ?? base.scrollInterval,
        scrollSpeed: scrollSpeed ?? base.scrollSpeed,
        scrollEnabled: scrollEnabled ?? base.scrollEnabled,
        scrollHistoryEnabled: scrollHistoryEnabled ?? base.scrollHistoryEnabled,
        scrollExpandScroll: scrollExpandScroll ?? base.scrollExpandScroll,
        screenColorMode: screenColorMode ?? base.screenColorMode,
        screenBuiltin: screenBuiltin ?? base.screenBuiltin,
        screenColor: screenColor ?? base.screenColor,
        infoTitleColor: infoTitleColor ?? base.infoTitleColor,
        infoTitleSize: infoTitleSize ?? base.infoTitleSize,
        infoContentColor: infoContentColor ?? base.infoContentColor,
        infoContentSize: infoContentSize ?? base.infoContentSize,
        statusTextColor: statusTextColor ?? base.statusTextColor,
        statusTextSize: statusTextSize ?? base.statusTextSize,
        hiddenControls: hiddenControls ?? base.hiddenControls,
        controlOrder: controlOrder ?? base.controlOrder,
      );

  /// Copy with fields replaced; pass null explicitly to clear a
  /// field back to "follow below".
  CardCustomStyle copyWith({
    Object? backgroundColor = _unset,
    Object? backgroundOpacity = _unset,
    Object? gradientStart = _unset,
    Object? gradientEnd = _unset,
    Object? gradientDirection = _unset,
    Object? gradientEnabled = _unset,
    Object? cornerRadius = _unset,
    Object? borderColor = _unset,
    Object? borderWidth = _unset,
    Object? borderRainbow = _unset,
    Object? shadowStrength = _unset,
    Object? padding = _unset,
    Object? showAccentBar = _unset,
    Object? accentBarColor = _unset,
    Object? accentBarWidth = _unset,
    Object? titleColor = _unset,
    Object? titleFontSize = _unset,
    Object? subtitleColor = _unset,
    Object? subtitleFontSize = _unset,
    Object? latencyColor = _unset,
    Object? latencyFontSize = _unset,
    Object? badgeShape = _unset,
    Object? badgeBackgroundColor = _unset,
    Object? density = _unset,
    Object? lineSpacing = _unset,
    Object? fontScale = _unset,
    Object? blurSigma = _unset,
    Object? starField = _unset,
    Object? borderEffect = _unset,
    Object? borderEffectSpeed = _unset,
    Object? borderEffectIntensity = _unset,
    Object? adaptiveHeight = _unset,
    Object? fixedHeight = _unset,
    Object? railGap = _unset,
    Object? scrollMode = _unset,
    Object? scrollLines = _unset,
    Object? scrollShowAll = _unset,
    Object? scrollInterval = _unset,
    Object? scrollSpeed = _unset,
    Object? scrollEnabled = _unset,
    Object? scrollHistoryEnabled = _unset,
    Object? scrollExpandScroll = _unset,
    Object? screenColorMode = _unset,
    Object? screenBuiltin = _unset,
    Object? screenColor = _unset,
    Object? infoTitleColor = _unset,
    Object? infoTitleSize = _unset,
    Object? infoContentColor = _unset,
    Object? infoContentSize = _unset,
    Object? statusTextColor = _unset,
    Object? statusTextSize = _unset,
    Object? hiddenControls = _unset,
    Object? controlOrder = _unset,
  }) {
    return CardCustomStyle(
      backgroundColor: identical(backgroundColor, _unset)
          ? this.backgroundColor
          : backgroundColor as Color?,
      backgroundOpacity: identical(backgroundOpacity, _unset)
          ? this.backgroundOpacity
          : backgroundOpacity as double?,
      gradientStart: identical(gradientStart, _unset)
          ? this.gradientStart
          : gradientStart as Color?,
      gradientEnd: identical(gradientEnd, _unset)
          ? this.gradientEnd
          : gradientEnd as Color?,
      gradientDirection: identical(gradientDirection, _unset)
          ? this.gradientDirection
          : gradientDirection as CardGradientDirection?,
      gradientEnabled: identical(gradientEnabled, _unset)
          ? this.gradientEnabled
          : gradientEnabled as bool?,
      cornerRadius: identical(cornerRadius, _unset)
          ? this.cornerRadius
          : cornerRadius as double?,
      borderColor: identical(borderColor, _unset)
          ? this.borderColor
          : borderColor as Color?,
      borderWidth: identical(borderWidth, _unset)
          ? this.borderWidth
          : borderWidth as double?,
      borderRainbow: identical(borderRainbow, _unset)
          ? this.borderRainbow
          : borderRainbow as bool?,
      shadowStrength: identical(shadowStrength, _unset)
          ? this.shadowStrength
          : shadowStrength as double?,
      padding: identical(padding, _unset) ? this.padding : padding as double?,
      showAccentBar: identical(showAccentBar, _unset)
          ? this.showAccentBar
          : showAccentBar as bool?,
      accentBarColor: identical(accentBarColor, _unset)
          ? this.accentBarColor
          : accentBarColor as Color?,
      accentBarWidth: identical(accentBarWidth, _unset)
          ? this.accentBarWidth
          : accentBarWidth as double?,
      titleColor: identical(titleColor, _unset)
          ? this.titleColor
          : titleColor as Color?,
      titleFontSize: identical(titleFontSize, _unset)
          ? this.titleFontSize
          : titleFontSize as double?,
      subtitleColor: identical(subtitleColor, _unset)
          ? this.subtitleColor
          : subtitleColor as Color?,
      subtitleFontSize: identical(subtitleFontSize, _unset)
          ? this.subtitleFontSize
          : subtitleFontSize as double?,
      latencyColor: identical(latencyColor, _unset)
          ? this.latencyColor
          : latencyColor as Color?,
      latencyFontSize: identical(latencyFontSize, _unset)
          ? this.latencyFontSize
          : latencyFontSize as double?,
      badgeShape: identical(badgeShape, _unset)
          ? this.badgeShape
          : badgeShape as CardBadgeShape?,
      badgeBackgroundColor: identical(badgeBackgroundColor, _unset)
          ? this.badgeBackgroundColor
          : badgeBackgroundColor as Color?,
      density:
          identical(density, _unset) ? this.density : density as CardDensity?,
      lineSpacing: identical(lineSpacing, _unset)
          ? this.lineSpacing
          : lineSpacing as double?,
      fontScale:
          identical(fontScale, _unset) ? this.fontScale : fontScale as double?,
      blurSigma:
          identical(blurSigma, _unset) ? this.blurSigma : blurSigma as double?,
      starField:
          identical(starField, _unset) ? this.starField : starField as bool?,
      borderEffect: identical(borderEffect, _unset)
          ? this.borderEffect
          : borderEffect as CardBorderEffect?,
      borderEffectSpeed: identical(borderEffectSpeed, _unset)
          ? this.borderEffectSpeed
          : borderEffectSpeed as double?,
      borderEffectIntensity: identical(borderEffectIntensity, _unset)
          ? this.borderEffectIntensity
          : borderEffectIntensity as double?,
      adaptiveHeight: identical(adaptiveHeight, _unset)
          ? this.adaptiveHeight
          : adaptiveHeight as bool?,
      fixedHeight: identical(fixedHeight, _unset)
          ? this.fixedHeight
          : fixedHeight as double?,
      // num, not double: copyWith(railGap: 20) must not crash
      // on an int literal.
      railGap: identical(railGap, _unset)
          ? this.railGap
          : (railGap as num?)?.toDouble(),
      scrollMode: identical(scrollMode, _unset)
          ? this.scrollMode
          : scrollMode as ScrollCardMode?,
      scrollLines: identical(scrollLines, _unset)
          ? this.scrollLines
          : (scrollLines as num?)?.toInt(),
      scrollShowAll: identical(scrollShowAll, _unset)
          ? this.scrollShowAll
          : scrollShowAll as bool?,
      scrollInterval: identical(scrollInterval, _unset)
          ? this.scrollInterval
          : (scrollInterval as num?)?.toDouble(),
      scrollSpeed: identical(scrollSpeed, _unset)
          ? this.scrollSpeed
          : (scrollSpeed as num?)?.toDouble(),
      scrollEnabled: identical(scrollEnabled, _unset)
          ? this.scrollEnabled
          : scrollEnabled as bool?,
      scrollHistoryEnabled: identical(scrollHistoryEnabled, _unset)
          ? this.scrollHistoryEnabled
          : scrollHistoryEnabled as bool?,
      scrollExpandScroll: identical(scrollExpandScroll, _unset)
          ? this.scrollExpandScroll
          : scrollExpandScroll as bool?,
      screenColorMode: identical(screenColorMode, _unset)
          ? this.screenColorMode
          : screenColorMode as ScrollScreenColorMode?,
      screenBuiltin: identical(screenBuiltin, _unset)
          ? this.screenBuiltin
          : screenBuiltin as String?,
      screenColor: identical(screenColor, _unset)
          ? this.screenColor
          : screenColor as Color?,
      infoTitleColor: identical(infoTitleColor, _unset)
          ? this.infoTitleColor
          : infoTitleColor as Color?,
      infoTitleSize: identical(infoTitleSize, _unset)
          ? this.infoTitleSize
          : (infoTitleSize as num?)?.toDouble(),
      infoContentColor: identical(infoContentColor, _unset)
          ? this.infoContentColor
          : infoContentColor as Color?,
      infoContentSize: identical(infoContentSize, _unset)
          ? this.infoContentSize
          : (infoContentSize as num?)?.toDouble(),
      statusTextColor: identical(statusTextColor, _unset)
          ? this.statusTextColor
          : statusTextColor as Color?,
      statusTextSize: identical(statusTextSize, _unset)
          ? this.statusTextSize
          : (statusTextSize as num?)?.toDouble(),
      hiddenControls: identical(hiddenControls, _unset)
          ? this.hiddenControls
          : hiddenControls as List<String>?,
      controlOrder: identical(controlOrder, _unset)
          ? this.controlOrder
          : controlOrder as List<String>?,
    );
  }

  /// Numeric fields clamped to their documented ranges; invalid
  /// (NaN/infinite) values drop back to null.
  CardCustomStyle sanitized() => CardCustomStyle(
        backgroundColor: backgroundColor,
        backgroundOpacity: _clampNum(backgroundOpacity, 0, 1),
        gradientStart: gradientStart,
        gradientEnd: gradientEnd,
        gradientDirection: gradientDirection,
        gradientEnabled: gradientEnabled,
        cornerRadius: _clampNum(cornerRadius, 0, 40),
        borderColor: borderColor,
        borderWidth: _clampNum(borderWidth, 0, 6),
        borderRainbow: borderRainbow,
        shadowStrength: _clampNum(shadowStrength, 0, 1),
        padding: _clampNum(padding, 4, 32),
        showAccentBar: showAccentBar,
        accentBarColor: accentBarColor,
        accentBarWidth: _clampNum(accentBarWidth, 0, 10),
        titleColor: titleColor,
        titleFontSize: _clampNum(titleFontSize, 11, 26),
        subtitleColor: subtitleColor,
        subtitleFontSize: _clampNum(subtitleFontSize, 9, 20),
        latencyColor: latencyColor,
        latencyFontSize: _clampNum(latencyFontSize, 10, 24),
        badgeShape: badgeShape,
        badgeBackgroundColor: badgeBackgroundColor,
        density: density,
        lineSpacing: _clampNum(lineSpacing, 1, 1.9),
        fontScale: _clampNum(fontScale, 0.8, 1.4),
        blurSigma: _clampNum(blurSigma, 0, 30),
        starField: starField,
        borderEffect: borderEffect,
        borderEffectSpeed: _clampNum(borderEffectSpeed, 0.25, 3),
        borderEffectIntensity: _clampNum(borderEffectIntensity, 0, 1),
        adaptiveHeight: adaptiveHeight,
        fixedHeight: _clampNum(fixedHeight, 96, 360),
        railGap: _clampNum(railGap, minRailGap, maxRailGap),
        scrollMode: scrollMode,
        scrollLines: scrollLines?.clamp(1, 50),
        scrollShowAll: scrollShowAll,
        scrollInterval: _clampNum(scrollInterval, 0.5, 30),
        scrollSpeed: _clampNum(scrollSpeed, 0.25, 4),
        scrollEnabled: scrollEnabled,
        scrollHistoryEnabled: scrollHistoryEnabled,
        scrollExpandScroll: scrollExpandScroll,
        screenColorMode: screenColorMode,
        screenBuiltin: (screenBuiltin?.isEmpty ?? true) ? null : screenBuiltin,
        screenColor: screenColor,
        infoTitleColor: infoTitleColor,
        infoTitleSize: _clampNum(infoTitleSize, 9, 28),
        infoContentColor: infoContentColor,
        infoContentSize: _clampNum(infoContentSize, 9, 28),
        statusTextColor: statusTextColor,
        statusTextSize: _clampNum(statusTextSize, 9, 28),
        hiddenControls: _cleanControlIds(hiddenControls),
        controlOrder: _cleanControlIds(controlOrder),
      );

  Map<String, dynamic> toJson() {
    final CardCustomStyle s = sanitized();
    return <String, dynamic>{
      if (s.backgroundColor != null)
        'backgroundColor': s.backgroundColor!.toARGB32(),
      if (s.backgroundOpacity != null) 'backgroundOpacity': s.backgroundOpacity,
      if (s.gradientStart != null) 'gradientStart': s.gradientStart!.toARGB32(),
      if (s.gradientEnd != null) 'gradientEnd': s.gradientEnd!.toARGB32(),
      if (s.gradientDirection != null)
        'gradientDirection': s.gradientDirection!.name,
      if (s.gradientEnabled != null) 'gradientEnabled': s.gradientEnabled,
      if (s.cornerRadius != null) 'cornerRadius': s.cornerRadius,
      if (s.borderColor != null) 'borderColor': s.borderColor!.toARGB32(),
      if (s.borderWidth != null) 'borderWidth': s.borderWidth,
      if (s.borderRainbow != null) 'borderRainbow': s.borderRainbow,
      if (s.shadowStrength != null) 'shadowStrength': s.shadowStrength,
      if (s.padding != null) 'padding': s.padding,
      if (s.showAccentBar != null) 'showAccentBar': s.showAccentBar,
      if (s.accentBarColor != null)
        'accentBarColor': s.accentBarColor!.toARGB32(),
      if (s.accentBarWidth != null) 'accentBarWidth': s.accentBarWidth,
      if (s.titleColor != null) 'titleColor': s.titleColor!.toARGB32(),
      if (s.titleFontSize != null) 'titleFontSize': s.titleFontSize,
      if (s.subtitleColor != null) 'subtitleColor': s.subtitleColor!.toARGB32(),
      if (s.subtitleFontSize != null) 'subtitleFontSize': s.subtitleFontSize,
      if (s.latencyColor != null) 'latencyColor': s.latencyColor!.toARGB32(),
      if (s.latencyFontSize != null) 'latencyFontSize': s.latencyFontSize,
      if (s.badgeShape != null) 'badgeShape': s.badgeShape!.name,
      if (s.badgeBackgroundColor != null)
        'badgeBackgroundColor': s.badgeBackgroundColor!.toARGB32(),
      if (s.density != null) 'density': s.density!.name,
      if (s.lineSpacing != null) 'lineSpacing': s.lineSpacing,
      if (s.fontScale != null) 'fontScale': s.fontScale,
      if (s.blurSigma != null) 'blurSigma': s.blurSigma,
      if (s.starField != null) 'starField': s.starField,
      if (s.borderEffect != null) 'borderEffect': s.borderEffect!.name,
      if (s.borderEffectSpeed != null) 'borderEffectSpeed': s.borderEffectSpeed,
      if (s.borderEffectIntensity != null)
        'borderEffectIntensity': s.borderEffectIntensity,
      if (s.adaptiveHeight != null) 'adaptiveHeight': s.adaptiveHeight,
      if (s.fixedHeight != null) 'fixedHeight': s.fixedHeight,
      if (s.railGap != null) 'railGap': s.railGap,
      if (s.scrollMode != null) 'scrollMode': s.scrollMode!.name,
      if (s.scrollLines != null) 'scrollLines': s.scrollLines,
      if (s.scrollShowAll != null) 'scrollShowAll': s.scrollShowAll,
      if (s.scrollInterval != null) 'scrollInterval': s.scrollInterval,
      if (s.scrollSpeed != null) 'scrollSpeed': s.scrollSpeed,
      if (s.scrollEnabled != null) 'scrollEnabled': s.scrollEnabled,
      if (s.scrollHistoryEnabled != null)
        'scrollHistoryEnabled': s.scrollHistoryEnabled,
      if (s.scrollExpandScroll != null)
        'scrollExpandScroll': s.scrollExpandScroll,
      if (s.screenColorMode != null) 'screenColorMode': s.screenColorMode!.name,
      if (s.screenBuiltin != null) 'screenBuiltin': s.screenBuiltin,
      if (s.screenColor != null) 'screenColor': s.screenColor!.toARGB32(),
      if (s.infoTitleColor != null)
        'infoTitleColor': s.infoTitleColor!.toARGB32(),
      if (s.infoTitleSize != null) 'infoTitleSize': s.infoTitleSize,
      if (s.infoContentColor != null)
        'infoContentColor': s.infoContentColor!.toARGB32(),
      if (s.infoContentSize != null) 'infoContentSize': s.infoContentSize,
      if (s.statusTextColor != null)
        'statusTextColor': s.statusTextColor!.toARGB32(),
      if (s.statusTextSize != null) 'statusTextSize': s.statusTextSize,
      if (s.hiddenControls != null) 'hiddenControls': s.hiddenControls,
      if (s.controlOrder != null) 'controlOrder': s.controlOrder,
    };
  }

  factory CardCustomStyle.fromJson(Map<String, dynamic> json) {
    bool? flag(String key) => json[key] is bool ? json[key] as bool : null;
    return CardCustomStyle(
      backgroundColor: _colorOf(json['backgroundColor']),
      backgroundOpacity: _clampNum(json['backgroundOpacity'], 0, 1),
      gradientStart: _colorOf(json['gradientStart']),
      gradientEnd: _colorOf(json['gradientEnd']),
      gradientDirection:
          CardGradientDirection.parse(json['gradientDirection'] as String?),
      gradientEnabled: flag('gradientEnabled'),
      cornerRadius: _clampNum(json['cornerRadius'], 0, 40),
      borderColor: _colorOf(json['borderColor']),
      borderWidth: _clampNum(json['borderWidth'], 0, 6),
      borderRainbow: flag('borderRainbow'),
      shadowStrength: _clampNum(json['shadowStrength'], 0, 1),
      padding: _clampNum(json['padding'], 4, 32),
      showAccentBar: flag('showAccentBar'),
      accentBarColor: _colorOf(json['accentBarColor']),
      accentBarWidth: _clampNum(json['accentBarWidth'], 0, 10),
      titleColor: _colorOf(json['titleColor']),
      titleFontSize: _clampNum(json['titleFontSize'], 11, 26),
      subtitleColor: _colorOf(json['subtitleColor']),
      subtitleFontSize: _clampNum(json['subtitleFontSize'], 9, 20),
      latencyColor: _colorOf(json['latencyColor']),
      latencyFontSize: _clampNum(json['latencyFontSize'], 10, 24),
      badgeShape: CardBadgeShape.parse(json['badgeShape'] as String?),
      badgeBackgroundColor: _colorOf(json['badgeBackgroundColor']),
      density: CardDensity.parse(json['density'] as String?),
      lineSpacing: _clampNum(json['lineSpacing'], 1, 1.9),
      fontScale: _clampNum(json['fontScale'], 0.8, 1.4),
      blurSigma: _clampNum(json['blurSigma'], 0, 30),
      starField: flag('starField'),
      borderEffect: CardBorderEffect.parse(json['borderEffect'] as String?),
      borderEffectSpeed: _clampNum(json['borderEffectSpeed'], 0.25, 3),
      borderEffectIntensity: _clampNum(json['borderEffectIntensity'], 0, 1),
      adaptiveHeight: flag('adaptiveHeight'),
      fixedHeight: _clampNum(json['fixedHeight'], 96, 360),
      railGap: _clampNum(json['railGap'], minRailGap, maxRailGap),
      scrollMode: ScrollCardMode.parse(json['scrollMode'] as String?),
      scrollLines: json['scrollLines'] is num
          ? (json['scrollLines'] as num).toInt().clamp(1, 50)
          : null,
      scrollShowAll: flag('scrollShowAll'),
      scrollInterval: _clampNum(json['scrollInterval'], 0.5, 30),
      scrollSpeed: _clampNum(json['scrollSpeed'], 0.25, 4),
      scrollEnabled: flag('scrollEnabled'),
      scrollHistoryEnabled: flag('scrollHistoryEnabled'),
      scrollExpandScroll: flag('scrollExpandScroll'),
      screenColorMode:
          ScrollScreenColorMode.parse(json['screenColorMode'] as String?),
      screenBuiltin: json['screenBuiltin'] is String &&
              (json['screenBuiltin'] as String).isNotEmpty
          ? json['screenBuiltin'] as String
          : null,
      screenColor: _colorOf(json['screenColor']),
      infoTitleColor: _colorOf(json['infoTitleColor']),
      infoTitleSize: _clampNum(json['infoTitleSize'], 9, 28),
      infoContentColor: _colorOf(json['infoContentColor']),
      infoContentSize: _clampNum(json['infoContentSize'], 9, 28),
      statusTextColor: _colorOf(json['statusTextColor']),
      statusTextSize: _clampNum(json['statusTextSize'], 9, 28),
      hiddenControls: _cleanControlIds(json['hiddenControls']),
      controlOrder: _cleanControlIds(json['controlOrder']),
    );
  }

  /// Only the fields that differ from [base] — the sparse form
  /// that gets written. A field equal to the baseline (template
  /// or layer below) is dropped, so it keeps following that
  /// baseline instead of being frozen at today's value.
  CardCustomStyle diffAgainst(CardCustomStyle base) => CardCustomStyle(
        backgroundColor:
            backgroundColor != null && backgroundColor != base.backgroundColor
                ? backgroundColor
                : null,
        backgroundOpacity: backgroundOpacity != null &&
                backgroundOpacity != base.backgroundOpacity
            ? backgroundOpacity
            : null,
        gradientStart:
            gradientStart != null && gradientStart != base.gradientStart
                ? gradientStart
                : null,
        gradientEnd: gradientEnd != null && gradientEnd != base.gradientEnd
            ? gradientEnd
            : null,
        gradientDirection: gradientDirection != null &&
                gradientDirection != base.gradientDirection
            ? gradientDirection
            : null,
        gradientEnabled:
            gradientEnabled != null && gradientEnabled != base.gradientEnabled
                ? gradientEnabled
                : null,
        cornerRadius: cornerRadius != null && cornerRadius != base.cornerRadius
            ? cornerRadius
            : null,
        borderColor: borderColor != null && borderColor != base.borderColor
            ? borderColor
            : null,
        borderWidth: borderWidth != null && borderWidth != base.borderWidth
            ? borderWidth
            : null,
        borderRainbow:
            borderRainbow != null && borderRainbow != base.borderRainbow
                ? borderRainbow
                : null,
        shadowStrength:
            shadowStrength != null && shadowStrength != base.shadowStrength
                ? shadowStrength
                : null,
        padding: padding != null && padding != base.padding ? padding : null,
        showAccentBar:
            showAccentBar != null && showAccentBar != base.showAccentBar
                ? showAccentBar
                : null,
        accentBarColor:
            accentBarColor != null && accentBarColor != base.accentBarColor
                ? accentBarColor
                : null,
        accentBarWidth:
            accentBarWidth != null && accentBarWidth != base.accentBarWidth
                ? accentBarWidth
                : null,
        titleColor: titleColor != null && titleColor != base.titleColor
            ? titleColor
            : null,
        titleFontSize:
            titleFontSize != null && titleFontSize != base.titleFontSize
                ? titleFontSize
                : null,
        subtitleColor:
            subtitleColor != null && subtitleColor != base.subtitleColor
                ? subtitleColor
                : null,
        subtitleFontSize: subtitleFontSize != null &&
                subtitleFontSize != base.subtitleFontSize
            ? subtitleFontSize
            : null,
        latencyColor: latencyColor != null && latencyColor != base.latencyColor
            ? latencyColor
            : null,
        latencyFontSize:
            latencyFontSize != null && latencyFontSize != base.latencyFontSize
                ? latencyFontSize
                : null,
        // 滚动卡停用项（徽标形/密度/自适应·固定高度/左右
        // 间距）永不写入：旧存档/旧预设带进来也在保存时
        // 被稀疏 diff 丢弃，不再复活成死设置。
        badgeShape: null,
        badgeBackgroundColor: badgeBackgroundColor != null &&
                badgeBackgroundColor != base.badgeBackgroundColor
            ? badgeBackgroundColor
            : null,
        density: null,
        lineSpacing: lineSpacing != null && lineSpacing != base.lineSpacing
            ? lineSpacing
            : null,
        fontScale:
            fontScale != null && fontScale != base.fontScale ? fontScale : null,
        blurSigma:
            blurSigma != null && blurSigma != base.blurSigma ? blurSigma : null,
        starField:
            starField != null && starField != base.starField ? starField : null,
        borderEffect: borderEffect != null && borderEffect != base.borderEffect
            ? borderEffect
            : null,
        borderEffectSpeed: borderEffectSpeed != null &&
                borderEffectSpeed != base.borderEffectSpeed
            ? borderEffectSpeed
            : null,
        borderEffectIntensity: borderEffectIntensity != null &&
                borderEffectIntensity != base.borderEffectIntensity
            ? borderEffectIntensity
            : null,
        adaptiveHeight: null,
        fixedHeight: null,
        railGap: null,
        scrollMode: scrollMode != null && scrollMode != base.scrollMode
            ? scrollMode
            : null,
        scrollLines: scrollLines != null && scrollLines != base.scrollLines
            ? scrollLines
            : null,
        scrollShowAll:
            scrollShowAll != null && scrollShowAll != base.scrollShowAll
                ? scrollShowAll
                : null,
        scrollInterval:
            scrollInterval != null && scrollInterval != base.scrollInterval
                ? scrollInterval
                : null,
        scrollSpeed: scrollSpeed != null && scrollSpeed != base.scrollSpeed
            ? scrollSpeed
            : null,
        scrollEnabled:
            scrollEnabled != null && scrollEnabled != base.scrollEnabled
                ? scrollEnabled
                : null,
        scrollHistoryEnabled: scrollHistoryEnabled != null &&
                scrollHistoryEnabled != base.scrollHistoryEnabled
            ? scrollHistoryEnabled
            : null,
        scrollExpandScroll: scrollExpandScroll != null &&
                scrollExpandScroll != base.scrollExpandScroll
            ? scrollExpandScroll
            : null,
        screenColorMode:
            screenColorMode != null && screenColorMode != base.screenColorMode
                ? screenColorMode
                : null,
        screenBuiltin:
            screenBuiltin != null && screenBuiltin != base.screenBuiltin
                ? screenBuiltin
                : null,
        screenColor: screenColor != null && screenColor != base.screenColor
            ? screenColor
            : null,
        infoTitleColor:
            infoTitleColor != null && infoTitleColor != base.infoTitleColor
                ? infoTitleColor
                : null,
        infoTitleSize:
            infoTitleSize != null && infoTitleSize != base.infoTitleSize
                ? infoTitleSize
                : null,
        infoContentColor: infoContentColor != null &&
                infoContentColor != base.infoContentColor
            ? infoContentColor
            : null,
        infoContentSize:
            infoContentSize != null && infoContentSize != base.infoContentSize
                ? infoContentSize
                : null,
        statusTextColor:
            statusTextColor != null && statusTextColor != base.statusTextColor
                ? statusTextColor
                : null,
        statusTextSize:
            statusTextSize != null && statusTextSize != base.statusTextSize
                ? statusTextSize
                : null,
        hiddenControls: hiddenControls != null &&
                !listEquals(hiddenControls, base.hiddenControls)
            ? hiddenControls
            : null,
        controlOrder:
            controlOrder != null && !listEquals(controlOrder, base.controlOrder)
                ? controlOrder
                : null,
      );

  /// The scroll-card settings these flat fields assemble into:
  /// unset fields take the 定版 defaults (scrolling on,
  /// vertical, two lines), so a sparse layered style — global
  /// < scope < slot already merged — yields the effective
  /// settings for one card, including a single card's own
  /// `scrollEnabled: false`.
  ScrollCardSettings get scrollSettings {
    final CardCustomStyle s = sanitized();
    return ScrollCardSettings(
      mode: s.scrollMode ?? ScrollCardMode.vertical,
      lines: s.scrollLines ?? 2,
      showAll: s.scrollShowAll ?? false,
      intervalSeconds: s.scrollInterval ?? 3,
      speed: s.scrollSpeed ?? 1,
      scrollEnabled: s.scrollEnabled ?? true,
      historyEnabled: s.scrollHistoryEnabled ?? true,
      expandScroll: s.scrollExpandScroll ?? false,
      screenColorMode: s.screenColorMode ?? ScrollScreenColorMode.followTheme,
      screenBuiltin: s.screenBuiltin ?? 'deepSea',
      screenColor: s.screenColor,
      infoTitleColor: s.infoTitleColor,
      infoTitleSize: s.infoTitleSize,
      infoContentColor: s.infoContentColor,
      infoContentSize: s.infoContentSize,
      statusColor: s.statusTextColor,
      statusSize: s.statusTextSize,
      hiddenControls: (s.hiddenControls ?? const <String>[]).toSet(),
      controlOrder: s.controlOrder ?? const <String>[],
    ).sanitized();
  }

  /// JSON keys of the fields set on this (sparse) style — what
  /// the editor's group headers use for their 已改动 dot.
  Set<String> get setKeys => toJson().keys.toSet();

  @override
  bool operator ==(Object other) =>
      other is CardCustomStyle &&
      other.backgroundColor == backgroundColor &&
      other.backgroundOpacity == backgroundOpacity &&
      other.gradientStart == gradientStart &&
      other.gradientEnd == gradientEnd &&
      other.gradientDirection == gradientDirection &&
      other.gradientEnabled == gradientEnabled &&
      other.cornerRadius == cornerRadius &&
      other.borderColor == borderColor &&
      other.borderWidth == borderWidth &&
      other.borderRainbow == borderRainbow &&
      other.shadowStrength == shadowStrength &&
      other.padding == padding &&
      other.showAccentBar == showAccentBar &&
      other.accentBarColor == accentBarColor &&
      other.accentBarWidth == accentBarWidth &&
      other.titleColor == titleColor &&
      other.titleFontSize == titleFontSize &&
      other.subtitleColor == subtitleColor &&
      other.subtitleFontSize == subtitleFontSize &&
      other.latencyColor == latencyColor &&
      other.latencyFontSize == latencyFontSize &&
      other.badgeShape == badgeShape &&
      other.badgeBackgroundColor == badgeBackgroundColor &&
      other.density == density &&
      other.lineSpacing == lineSpacing &&
      other.fontScale == fontScale &&
      other.blurSigma == blurSigma &&
      other.starField == starField &&
      other.borderEffect == borderEffect &&
      other.borderEffectSpeed == borderEffectSpeed &&
      other.borderEffectIntensity == borderEffectIntensity &&
      other.adaptiveHeight == adaptiveHeight &&
      other.fixedHeight == fixedHeight &&
      other.railGap == railGap &&
      other.scrollMode == scrollMode &&
      other.scrollLines == scrollLines &&
      other.scrollShowAll == scrollShowAll &&
      other.scrollInterval == scrollInterval &&
      other.scrollSpeed == scrollSpeed &&
      other.scrollEnabled == scrollEnabled &&
      other.scrollHistoryEnabled == scrollHistoryEnabled &&
      other.scrollExpandScroll == scrollExpandScroll &&
      other.screenColorMode == screenColorMode &&
      other.screenBuiltin == screenBuiltin &&
      other.screenColor == screenColor &&
      other.infoTitleColor == infoTitleColor &&
      other.infoTitleSize == infoTitleSize &&
      other.infoContentColor == infoContentColor &&
      other.infoContentSize == infoContentSize &&
      other.statusTextColor == statusTextColor &&
      other.statusTextSize == statusTextSize &&
      listEquals(other.hiddenControls, hiddenControls) &&
      listEquals(other.controlOrder, controlOrder);

  @override
  int get hashCode => Object.hashAll(<Object?>[
        backgroundColor,
        backgroundOpacity,
        gradientStart,
        gradientEnd,
        gradientDirection,
        gradientEnabled,
        cornerRadius,
        borderColor,
        borderWidth,
        borderRainbow,
        shadowStrength,
        padding,
        showAccentBar,
        accentBarColor,
        accentBarWidth,
        titleColor,
        titleFontSize,
        subtitleColor,
        subtitleFontSize,
        latencyColor,
        latencyFontSize,
        badgeShape,
        badgeBackgroundColor,
        density,
        lineSpacing,
        fontScale,
        blurSigma,
        starField,
        borderEffect,
        borderEffectSpeed,
        borderEffectIntensity,
        adaptiveHeight,
        fixedHeight,
        railGap,
        scrollMode,
        scrollLines,
        scrollShowAll,
        scrollInterval,
        scrollSpeed,
        scrollEnabled,
        scrollHistoryEnabled,
        scrollExpandScroll,
        screenColorMode,
        screenBuiltin,
        screenColor,
        infoTitleColor,
        infoTitleSize,
        infoContentColor,
        infoContentSize,
        statusTextColor,
        statusTextSize,
        hiddenControls == null ? null : Object.hashAll(hiddenControls!),
        controlOrder == null ? null : Object.hashAll(controlOrder!),
      ]);
}

/// One sparse layer of card style: appearance template and
/// custom values. Null = follow below. [infoStyle] / [fields]
/// are legacy archive fields only — resolution ignores them
/// and diffing never writes them again.
class CardStylePatch {
  const CardStylePatch({
    this.appearance,
    this.infoStyle,
    this.fields,
    this.custom,
  });

  final CardAppearance? appearance;

  /// Legacy:兼容旧存档，解析一律详细（见 [CardInfoStyle]）。
  final CardInfoStyle? infoStyle;

  /// Legacy checked-field set，兼容旧存档，解析不读。
  final Set<CardInfoField>? fields;

  final CardCustomStyle? custom;

  bool get isEmpty =>
      appearance == null &&
      infoStyle == null &&
      fields == null &&
      (custom == null || custom!.isEmpty);

  /// This patch laid over [base]; custom values merge
  /// field-by-field, the checked-field set replaces wholesale.
  CardStylePatch mergeOver(CardStylePatch base) => CardStylePatch(
        appearance: appearance ?? base.appearance,
        infoStyle: infoStyle ?? base.infoStyle,
        fields: fields ?? base.fields,
        custom: (custom ?? const CardCustomStyle())
            .mergeOver(base.custom ?? const CardCustomStyle()),
      );

  CardStylePatch copyWith({
    Object? appearance = _unset,
    Object? infoStyle = _unset,
    Object? fields = _unset,
    Object? custom = _unset,
  }) {
    return CardStylePatch(
      appearance: identical(appearance, _unset)
          ? this.appearance
          : appearance as CardAppearance?,
      infoStyle: identical(infoStyle, _unset)
          ? this.infoStyle
          : infoStyle as CardInfoStyle?,
      fields: identical(fields, _unset)
          ? this.fields
          : fields as Set<CardInfoField>?,
      custom:
          identical(custom, _unset) ? this.custom : custom as CardCustomStyle?,
    );
  }

  /// This patch reduced to what actually differs from the layer
  /// below ([inherited]): an appearance equal to the inherited
  /// one is dropped, legacy info-style / checked fields are
  /// never written again, and custom
  /// values are diffed against [customBaseline] (the inherited
  /// custom values laid over the effective template — the editor
  /// passes that, since templates live in card_system.dart;
  /// without it the inherited custom values alone are the
  /// baseline). The result is what gets written: 只写改动.
  CardStylePatch diffAgainst(CardStylePatch inherited,
      {CardCustomStyle? customBaseline}) {
    final CardCustomStyle customDiff = (custom ?? const CardCustomStyle())
        .diffAgainst(
            customBaseline ?? inherited.custom ?? const CardCustomStyle());
    return CardStylePatch(
      appearance: appearance != null && appearance != inherited.appearance
          ? appearance
          : null,
      // 信息样式四档/勾选字段已停用：保存时丢弃，不复活。
      infoStyle: null,
      fields: null,
      custom: customDiff.isEmpty ? null : customDiff,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (appearance != null) 'appearance': appearance!.name,
        if (infoStyle != null) 'infoStyle': infoStyle!.name,
        if (fields != null)
          'fields': <String>[
            for (final CardInfoField f in CardInfoField.values)
              if (fields!.contains(f)) f.name,
          ],
        if (custom != null && !custom!.isEmpty) 'custom': custom!.toJson(),
      };

  factory CardStylePatch.fromJson(Map<String, dynamic> json) {
    Set<CardInfoField>? fields;
    final Object? rawFields = json['fields'];
    if (rawFields is List) {
      fields = <CardInfoField>{
        for (final Object? raw in rawFields)
          if (raw is String && CardInfoField.parse(raw) != null)
            CardInfoField.parse(raw)!,
      };
    }
    final Object? rawCustom = json['custom'];
    return CardStylePatch(
      appearance: CardAppearance.parse(json['appearance'] as String?),
      infoStyle: CardInfoStyle.parse(json['infoStyle'] as String?),
      fields: fields,
      custom: rawCustom is Map
          ? CardCustomStyle.fromJson(rawCustom.cast<String, dynamic>())
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CardStylePatch &&
      other.appearance == appearance &&
      other.infoStyle == infoStyle &&
      setEquals(other.fields, fields) &&
      (other.custom ?? const CardCustomStyle()) ==
          (custom ?? const CardCustomStyle());

  @override
  int get hashCode => Object.hash(
        appearance,
        infoStyle,
        fields == null ? null : Object.hashAllUnordered(fields!),
        custom ?? const CardCustomStyle(),
      );
}

/// A fully layered style, ready to render: appearance is
/// decided, [infoStyle] is always detailed and [fields] the
/// kind's full field set （滚动卡）, and [custom] carries the
/// merged custom values
/// (still sparse — the template fills the gaps at render time,
/// see `ResolvedCardStyle.visual` in card_system.dart).
class ResolvedCardStyle {
  const ResolvedCardStyle({
    required this.appearance,
    required this.infoStyle,
    required this.fields,
    required this.checkedFields,
    required this.custom,
    this.kind = CardKind.all,
  });

  final CardAppearance appearance;

  /// Always [CardInfoStyle.detailed] from resolution; the
  /// legacy档位 no longer lays cards out.
  final CardInfoStyle infoStyle;

  /// Fields to render: the kind's full set, in catalog order.
  final List<CardInfoField> fields;

  /// Legacy checked set as archived (defaults when never
  /// ticked); kept for archive round-trips, decides nothing.
  final Set<CardInfoField> checkedFields;

  final CardCustomStyle custom;

  /// The card this style was resolved for; [fields] is already
  /// clipped to what that kind of card renders.
  final CardKind kind;

  /// Legacy 左右间距兼容读数：恒为旧默认值。滚动卡文字距
  /// 开关固定一个中文字符，模板不再读这个值，用户旧存档
  /// 里存的间距也不再影响排版。
  double get railGap => CardCustomStyle.defaultRailGap;

  /// Effective scroll-card settings for this resolved style
  /// (see [CardCustomStyle.scrollSettings]).
  ScrollCardSettings get scrollSettings => custom.scrollSettings;

  /// The same style as it lands on a [kind] card: appearance and
  /// custom values unchanged, effective fields recomputed for
  /// that kind. The editor previews the global / proxy layers on
  /// each concrete card type through this.
  ResolvedCardStyle forKind(CardKind kind) {
    if (kind == this.kind) return this;
    return ResolvedCardStyle(
      appearance: appearance,
      // 滚动卡：换卡种也恒详细 + 该卡种全字段，旧四档/勾选
      // 不再改变显隐。
      infoStyle: CardInfoStyle.detailed,
      fields: kind.fields,
      checkedFields: checkedFields,
      custom: custom,
      kind: kind,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ResolvedCardStyle &&
      other.kind == kind &&
      other.appearance == appearance &&
      other.infoStyle == infoStyle &&
      listEquals(other.fields, fields) &&
      setEquals(other.checkedFields, checkedFields) &&
      other.custom == custom;

  @override
  int get hashCode => Object.hash(appearance, infoStyle, Object.hashAll(fields),
      Object.hashAllUnordered(checkedFields), custom, kind);
}

/// The whole persisted card-style configuration: one global
/// default patch, one patch per non-global scope, and per-slot
/// overrides keyed by caller-chosen ids.
class CardStyleConfig {
  const CardStyleConfig({
    this.global = factoryGlobal,
    this.scopes = const <CardStyleScope, CardStylePatch>{},
    this.slots = const <String, CardStylePatch>{},
  });

  /// Factory default: 奶油渐变， no custom values. （信息样式
  /// 恒详细、卡高恒随内容、三区排布固定——滚动卡定版，
  /// 不是可调设置，故不在出厂值里登记。）
  static const CardStylePatch factoryGlobal = CardStylePatch(
    appearance: CardAppearance.creamGradient,
    infoStyle: CardInfoStyle.detailed,
  );

  static const CardStyleConfig factory = CardStyleConfig();

  /// Legacy proxy-card slot prefixes -> standard prefixes
  /// （代理页标准卡： `subscription.<id>` / `pool.<id>` /
  /// `single.<id>` became `proxy.subscription.<id>` /
  /// `proxy.pool.<id>` / `proxy.single.<id>`; node entry
  /// cards keep `node.<id>`). A persisted appearance under a
  /// legacy slot migrates to the standard slot on load, and
  /// an unmigrated in-memory config still resolves through
  /// the legacy patch, so a saved look is never lost. The
  /// standard slot wins when both exist; migration is
  /// idempotent (its output has no legacy keys left).
  static const Map<String, String> legacyProxySlotPrefixes = <String, String>{
    'subscription.': 'proxy.subscription.',
    'pool.': 'proxy.pool.',
    'single.': 'proxy.single.',
  };

  /// Standard slot id for a legacy one, or null when [slotId]
  /// is not a legacy proxy slot (already standard, a node
  /// slot, or any other card's slot).
  static String? standardSlotIdOf(String slotId) {
    for (final MapEntry<String, String> e in legacyProxySlotPrefixes.entries) {
      if (slotId.startsWith(e.key) && slotId.length > e.key.length) {
        return '${e.value}${slotId.substring(e.key.length)}';
      }
    }
    return null;
  }

  /// Legacy slot id behind a standard one, or null.
  static String? legacySlotIdOf(String slotId) {
    for (final MapEntry<String, String> e in legacyProxySlotPrefixes.entries) {
      if (slotId.startsWith(e.value) && slotId.length > e.value.length) {
        return '${e.key}${slotId.substring(e.value.length)}';
      }
    }
    return null;
  }

  /// [slots] with every legacy proxy slot moved to its
  /// standard id (standard wins on conflict, legacy dropped).
  static Map<String, CardStylePatch> migrateLegacyProxySlots(
      Map<String, CardStylePatch> slots) {
    if (!slots.keys.any((String k) => standardSlotIdOf(k) != null)) {
      return slots;
    }
    final Map<String, CardStylePatch> result = <String, CardStylePatch>{
      for (final MapEntry<String, CardStylePatch> e in slots.entries)
        if (standardSlotIdOf(e.key) == null) e.key: e.value,
    };
    for (final MapEntry<String, CardStylePatch> e in slots.entries) {
      final String? standard = standardSlotIdOf(e.key);
      if (standard != null) result.putIfAbsent(standard, () => e.value);
    }
    return result;
  }

  /// This config with legacy proxy slots migrated; returns
  /// `this` when there is nothing to move.
  CardStyleConfig migrateLegacyProxyCardSlots() {
    final Map<String, CardStylePatch> migrated = migrateLegacyProxySlots(slots);
    if (identical(migrated, slots)) return this;
    return CardStyleConfig(global: global, scopes: scopes, slots: migrated);
  }

  /// Slot patch with legacy fallback: the standard slot's
  /// patch, else the legacy slot's (unmigrated in-memory
  /// config), else null.
  CardStylePatch? _slotPatch(String slotId) {
    final CardStylePatch? direct = slots[slotId];
    if (direct != null) return direct;
    final String? legacy = legacySlotIdOf(slotId);
    return legacy == null ? null : slots[legacy];
  }

  final CardStylePatch global;

  /// Patches per non-global scope (home / strategy / insights /
  /// tools / rules / proxy / subscription).
  final Map<CardStyleScope, CardStylePatch> scopes;

  /// Per-place overrides, keyed by slot id (e.g. `'home.exit'`).
  final Map<String, CardStylePatch> slots;

  /// The patch stored at one layer, or null when that layer
  /// follows the one below. The global layer always exists.
  CardStylePatch? patchFor(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    if (slotId != null) return _slotPatch(slotId);
    if (scope == CardStyleScope.global) return global;
    return scopes[scope];
  }

  bool hasOverride(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    final CardStylePatch? patch = patchFor(scope: scope, slotId: slotId);
    return patch != null && !patch.isEmpty;
  }

  /// Everything below one layer, merged: what that layer
  /// inherits when it sets nothing. The global layer inherits
  /// the factory default; a scope inherits factory < global; a
  /// slot inherits factory < global < its scope. Diffing a
  /// layer's patch against this (see [CardStylePatch.diffAgainst])
  /// yields the sparse form that gets written.
  CardStylePatch inheritedPatchFor(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    CardStylePatch merged = factoryGlobal;
    if (slotId == null && scope == CardStyleScope.global) return merged;
    merged = global.mergeOver(merged);
    if (slotId != null && scope != CardStyleScope.global) {
      final CardStylePatch? scopePatch = scopes[scope];
      if (scopePatch != null) merged = scopePatch.mergeOver(merged);
    }
    return merged;
  }

  /// Layers factory < global < scope < slot into a renderable
  /// style. Pass [scope] for the card's area and/or [slotId] for
  /// one specific place.
  ResolvedCardStyle resolve(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    CardStylePatch merged = factoryGlobal
        .mergeOver(const CardStylePatch(custom: CardCustomStyle()));
    merged = global.mergeOver(merged);
    final CardStylePatch? scopePatch = scopes[scope];
    if (scope != CardStyleScope.global && scopePatch != null) {
      merged = scopePatch.mergeOver(merged);
    }
    final CardStylePatch? slotPatch =
        slotId == null ? null : _slotPatch(slotId);
    if (slotPatch != null) merged = slotPatch.mergeOver(merged);
    // 滚动卡：旧存档的信息样式四档/勾选字段一律停用，恒
    // 详细 + 该卡种全字段（摘要四事实/展开全显由模板截取）。
    final Set<CardInfoField> checked =
        merged.fields ?? CardInfoField.customDefaults.toSet();
    final CardKind kind = CardKind.of(scope: scope, slotId: slotId);
    return ResolvedCardStyle(
      appearance: merged.appearance ?? CardAppearance.creamGradient,
      infoStyle: CardInfoStyle.detailed,
      fields: kind.fields,
      checkedFields: checked,
      custom: (merged.custom ?? const CardCustomStyle()).sanitized(),
      kind: kind,
    );
  }

  /// Replaces one layer's patch. An empty patch at scope/slot
  /// level removes the override （恢复跟随全局）.
  CardStyleConfig withPatch(CardStylePatch patch,
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    if (slotId != null) {
      final Map<String, CardStylePatch> next =
          Map<String, CardStylePatch>.of(slots);
      if (patch.isEmpty) {
        next.remove(slotId);
      } else {
        next[slotId] = patch;
      }
      return CardStyleConfig(global: global, scopes: scopes, slots: next);
    }
    if (scope == CardStyleScope.global) {
      return CardStyleConfig(global: patch, scopes: scopes, slots: slots);
    }
    final Map<CardStyleScope, CardStylePatch> next =
        Map<CardStyleScope, CardStylePatch>.of(scopes);
    if (patch.isEmpty) {
      next.remove(scope);
    } else {
      next[scope] = patch;
    }
    return CardStyleConfig(global: global, scopes: next, slots: slots);
  }

  CardStyleConfig updatePatch(
    CardStylePatch Function(CardStylePatch current) update, {
    CardStyleScope scope = CardStyleScope.global,
    String? slotId,
  }) {
    final CardStylePatch current =
        patchFor(scope: scope, slotId: slotId) ?? const CardStylePatch();
    return withPatch(update(current), scope: scope, slotId: slotId);
  }

  /// 恢复默认 for one layer: scope/slot overrides are removed so
  /// they follow global again; the global layer returns to the
  /// factory default. Other layers are untouched.
  CardStyleConfig resetLayer(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    if (slotId != null || scope != CardStyleScope.global) {
      return withPatch(const CardStylePatch(), scope: scope, slotId: slotId);
    }
    return CardStyleConfig(global: factoryGlobal, scopes: scopes, slots: slots);
  }

  /// Clears only the custom values at one layer, keeping its
  /// appearance choice.
  CardStyleConfig resetCustom(
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    return updatePatch((CardStylePatch p) => p.copyWith(custom: null),
        scope: scope, slotId: slotId);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'global': global.toJson(),
        if (scopes.isNotEmpty)
          'scopes': <String, dynamic>{
            for (final MapEntry<CardStyleScope, CardStylePatch> e
                in scopes.entries)
              e.key.name: e.value.toJson(),
          },
        if (slots.isNotEmpty)
          'slots': <String, dynamic>{
            for (final MapEntry<String, CardStylePatch> e in slots.entries)
              e.key: e.value.toJson(),
          },
      };

  factory CardStyleConfig.fromJson(Map<String, dynamic> json) {
    CardStylePatch patchOf(Object? raw) => raw is Map
        ? CardStylePatch.fromJson(raw.cast<String, dynamic>())
        : const CardStylePatch();
    final Map<CardStyleScope, CardStylePatch> scopes =
        <CardStyleScope, CardStylePatch>{};
    final Object? rawScopes = json['scopes'];
    if (rawScopes is Map) {
      for (final MapEntry<dynamic, dynamic> e in rawScopes.entries) {
        final CardStyleScope? scope = CardStyleScope.parse(e.key as String?);
        if (scope != null && scope != CardStyleScope.global) {
          final CardStylePatch patch = patchOf(e.value);
          if (!patch.isEmpty) scopes[scope] = patch;
        }
      }
    }
    final Map<String, CardStylePatch> slots = <String, CardStylePatch>{};
    final Object? rawSlots = json['slots'];
    if (rawSlots is Map) {
      for (final MapEntry<dynamic, dynamic> e in rawSlots.entries) {
        final String key = '${e.key}'.trim();
        if (key.isEmpty || key.length > 128 || slots.length >= 200) continue;
        final CardStylePatch patch = patchOf(e.value);
        if (!patch.isEmpty) slots[key] = patch;
      }
    }
    return CardStyleConfig(
      global: patchOf(json['global']),
      scopes: scopes,
      // 存量外观迁移： legacy proxy slots move to the standard
      // ids on load, so the next save persists only standard
      // keys and the saved look follows its card.
      slots: migrateLegacyProxySlots(slots),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CardStyleConfig &&
      other.global == global &&
      mapEquals(other.scopes, scopes) &&
      mapEquals(other.slots, slots);

  @override
  int get hashCode => Object.hash(
        global,
        Object.hashAllUnordered(scopes.entries.map(
            (MapEntry<CardStyleScope, CardStylePatch> e) =>
                Object.hash(e.key, e.value))),
        Object.hashAllUnordered(slots.entries.map(
            (MapEntry<String, CardStylePatch> e) =>
                Object.hash(e.key, e.value))),
      );
}

/// One user-saved named style （我的样式）. [patch] is stored
/// complete (materialised from a template, then edited), so
/// applying it anywhere reproduces the same look.
class CardStylePreset {
  const CardStylePreset({
    required this.id,
    required this.name,
    required this.patch,
    this.builtinOrigin,
    this.createdAtMs = 0,
  });

  final String id;
  final String name;
  final CardStylePatch patch;

  /// Set when this preset was copied from a built-in template.
  final CardAppearance? builtinOrigin;
  final int createdAtMs;

  CardStylePreset copyWith({String? id, String? name, CardStylePatch? patch}) {
    return CardStylePreset(
      id: id ?? this.id,
      name: name ?? this.name,
      patch: patch ?? this.patch,
      builtinOrigin: builtinOrigin,
      createdAtMs: createdAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'patch': patch.toJson(),
        if (builtinOrigin != null) 'builtinOrigin': builtinOrigin!.name,
        'createdAtMs': createdAtMs,
      };

  static CardStylePreset? fromJson(Map<String, dynamic> json) {
    final Object? id = json['id'];
    if (id is! String || id.trim().isEmpty) return null;
    final Object? rawPatch = json['patch'];
    return CardStylePreset(
      id: id.trim(),
      name: CardPresetLibrary.sanitizeName(json['name'] as String?),
      patch: rawPatch is Map
          ? CardStylePatch.fromJson(rawPatch.cast<String, dynamic>())
          : const CardStylePatch(),
      builtinOrigin: CardAppearance.parse(json['builtinOrigin'] as String?),
      createdAtMs:
          json['createdAtMs'] is num ? (json['createdAtMs'] as num).toInt() : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CardStylePreset &&
      other.id == id &&
      other.name == name &&
      other.patch == patch &&
      other.builtinOrigin == builtinOrigin &&
      other.createdAtMs == createdAtMs;

  @override
  int get hashCode => Object.hash(id, name, patch, builtinOrigin, createdAtMs);
}

/// The user's saved-style library: save with a name, duplicate,
/// rename, delete, copy a built-in template in, and apply a saved
/// style to any layer of a [CardStyleConfig].
class CardPresetLibrary {
  const CardPresetLibrary([this.presets = const <CardStylePreset>[]]);

  final List<CardStylePreset> presets;

  static const int maxPresets = 100;

  CardStylePreset? byId(String id) {
    for (final CardStylePreset preset in presets) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  static String sanitizeName(String? raw) {
    final String name = (raw ?? '').trim();
    if (name.isEmpty) return '未命名样式';
    return name.length > 40 ? name.substring(0, 40) : name;
  }

  /// [base], or [base] 副本 / 副本2… until it is unique.
  String uniqueName(String base) {
    final String clean = sanitizeName(base);
    final Set<String> taken = <String>{
      for (final CardStylePreset p in presets) p.name,
    };
    if (!taken.contains(clean)) return clean;
    String candidate = '$clean 副本';
    int n = 2;
    while (taken.contains(candidate)) {
      candidate = '$clean 副本$n';
      n++;
    }
    return candidate;
  }

  String _uniqueId(String seed) {
    String candidate = seed;
    int n = 2;
    while (byId(candidate) != null) {
      candidate = '$seed-$n';
      n++;
    }
    return candidate;
  }

  /// Saves [patch] under [name] (uniquified). Returns the new
  /// library; the saved preset is `result.presets.last`.
  CardPresetLibrary save(String name, CardStylePatch patch,
      {String? id, int? nowMs, CardAppearance? builtinOrigin}) {
    if (presets.length >= maxPresets) return this;
    final int stamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final CardStylePreset preset = CardStylePreset(
      id: _uniqueId(id ?? 'preset-$stamp'),
      name: uniqueName(name),
      patch: patch,
      builtinOrigin: builtinOrigin,
      createdAtMs: stamp,
    );
    return CardPresetLibrary(<CardStylePreset>[...presets, preset]);
  }

  /// Copies a built-in template into the library as an editable
  /// named style. [templatePatch] comes from
  /// `CardTemplates.of(appearance, palette)` so the copy is
  /// complete, never blank.
  CardPresetLibrary copyBuiltin(
      CardAppearance appearance, CardStylePatch templatePatch,
      {String? name, String? id, int? nowMs}) {
    return save(name ?? '${appearance.label} 副本', templatePatch,
        id: id, nowMs: nowMs, builtinOrigin: appearance);
  }

  /// Duplicates a saved style under a uniquified 副本 name.
  CardPresetLibrary duplicate(String id, {String? newId, int? nowMs}) {
    final CardStylePreset? source = byId(id);
    if (source == null || presets.length >= maxPresets) return this;
    final int stamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return CardPresetLibrary(<CardStylePreset>[
      ...presets,
      CardStylePreset(
        id: _uniqueId(newId ?? 'preset-$stamp'),
        name: uniqueName(source.name),
        patch: source.patch,
        builtinOrigin: source.builtinOrigin,
        createdAtMs: stamp,
      ),
    ]);
  }

  CardPresetLibrary rename(String id, String name) {
    if (byId(id) == null) return this;
    final String clean = sanitizeName(name);
    return CardPresetLibrary(<CardStylePreset>[
      for (final CardStylePreset p in presets)
        if (p.id == id) p.copyWith(name: clean) else p,
    ]);
  }

  CardPresetLibrary delete(String id) {
    if (byId(id) == null) return this;
    return CardPresetLibrary(<CardStylePreset>[
      for (final CardStylePreset p in presets)
        if (p.id != id) p,
    ]);
  }

  /// Applies a saved style to one layer of [config], replacing
  /// that layer's patch wholesale.
  CardStyleConfig apply(CardStyleConfig config, String id,
      {CardStyleScope scope = CardStyleScope.global, String? slotId}) {
    final CardStylePreset? preset = byId(id);
    if (preset == null) return config;
    return config.withPatch(preset.patch, scope: scope, slotId: slotId);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'presets': <Map<String, dynamic>>[
          for (final CardStylePreset p in presets) p.toJson(),
        ],
      };

  factory CardPresetLibrary.fromJson(Map<String, dynamic> json) {
    final Object? raw = json['presets'];
    if (raw is! List) return const CardPresetLibrary();
    final List<CardStylePreset> result = <CardStylePreset>[];
    final Set<String> seen = <String>{};
    for (final Object? entry in raw) {
      if (result.length >= maxPresets) break;
      if (entry is! Map) continue;
      final CardStylePreset? preset =
          CardStylePreset.fromJson(entry.cast<String, dynamic>());
      if (preset != null && seen.add(preset.id)) result.add(preset);
    }
    return CardPresetLibrary(result);
  }

  @override
  bool operator ==(Object other) =>
      other is CardPresetLibrary && listEquals(other.presets, presets);

  @override
  int get hashCode => Object.hashAll(presets);
}

/// Effective card text sizes/colours handed from [SkyCard]
/// (card_system.dart, which resolves the visual spec) down to
/// the standard template inside the card, so the editor's
/// 标题字号 / 属性字号 settings actually render on template
/// cards — the template title and attribute row used to use
/// fixed AppType sizes and ignore the settings entirely.
/// Sizes are the *base* sizes (before 整体字号 fontScale):
/// card content already rides a fontScale-multiplied text
/// scaler, so applying the scaled spec size here would
/// scale twice.
class CardTextStyleScope extends InheritedWidget {
  const CardTextStyleScope({
    super.key,
    required this.titleFontSize,
    required this.subtitleFontSize,
    required this.titleColor,
    required this.subtitleColor,
    required super.child,
  });

  final double titleFontSize;
  final double subtitleFontSize;
  final Color titleColor;
  final Color subtitleColor;

  static CardTextStyleScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CardTextStyleScope>();

  @override
  bool updateShouldNotify(CardTextStyleScope oldWidget) =>
      titleFontSize != oldWidget.titleFontSize ||
      subtitleFontSize != oldWidget.subtitleFontSize ||
      titleColor != oldWidget.titleColor ||
      subtitleColor != oldWidget.subtitleColor;
}
