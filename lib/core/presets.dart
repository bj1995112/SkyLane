/// Built-in routing profiles （预置分流方案）.
///
/// Default rule-sets come from SagerNet's sing-geosite / sing-geoip
/// `rule-set` branches — native sing-box `.srs` binaries, GPL-3.0-or-later
/// (same licence family as the sing-box core itself). Selection rationale
/// and the full licence audit live in docs/rulesets.md.
///
/// Only categories verified to exist upstream are referenced: a missing
/// `.srs` (HTTP 404) prevents the core from starting, so new categories
/// must be checked against the upstream branch before being added here.
library;

import 'dart:convert';

import 'models.dart';
import 'ruleset_updater.dart' show sanitizeImportedRulesetRef;

/// URL template for SagerNet geosite rule-sets.
String geositeUrl(String category) =>
    'https://raw.githubusercontent.com/SagerNet/sing-geosite/'
    'rule-set/geosite-$category.srs';

/// URL template for SagerNet geoip rule-sets (country codes).
String geoipUrl(String country) =>
    'https://raw.githubusercontent.com/SagerNet/sing-geoip/'
    'rule-set/geoip-$country.srs';

RuleSetRef _geosite(String category, {bool enabled = true}) => RuleSetRef(
      tag: 'geosite-$category',
      url: geositeUrl(category),
      enabled: enabled,
    );

RuleSetRef _geoip(String country) => RuleSetRef(
      tag: 'geoip-$country',
      url: geoipUrl(country),
    );

/// The shared 兜底池 exit pool: every imported node, auto-selected.
/// It is the catch-all （兜底） pool: `route.final` and every preset
/// policy without a purpose pool bind here. The id and name predate
/// the purpose pools and stay unchanged so persisted profiles, the
/// dashboard primary-exit card and compiled outbound tags keep
/// working exactly as before.
ExitPool proxyPool() => ExitPool(
      id: kFallbackPoolId,
      name: '兜底池',
      includeAll: true,
    );

/// Built-in pool ids. Anything else in a profile — self-made pools
/// (`pool-<timestamp>`), region pools (`region-pool-<code>`), chain
/// pools (`chain-<timestamp>`) and subscription-imported groups
/// (`pool-<hash>`) — is a user pool: scene switches merge those
/// into the target scene instead of dropping them.
const String kFallbackPoolId = 'pool-proxy';
const String kAiPoolId = 'pool-ai';
const String kStreamingPoolId = 'pool-streaming';
const String kGamePoolId = 'pool-game';
const String kSocialPoolId = 'pool-social';
const String kDevPoolId = 'pool-dev';

const Set<String> builtinPoolIds = <String>{
  kFallbackPoolId,
  kAiPoolId,
  kStreamingPoolId,
  kGamePoolId,
  kSocialPoolId,
  kDevPoolId,
};

bool isBuiltinPoolId(String id) => builtinPoolIds.contains(id);

/// Display name for a policy's pool binding: the live pool, else
/// the stashed / fresh built-in definition for a purpose pool
/// the active scene does not preset (a disabled 游戏 policy in
/// 隐私 still reads 游戏池， not 未绑定出口池）, else [fallback].
String poolDisplayName(RoutingProfile profile, String? poolId,
        {String fallback = '未绑定出口池'}) =>
    profile.poolOrPreservedById(poolId)?.name ??
    (poolId == null ? null : builtinPoolById(poolId)?.name) ??
    fallback;

/// Every built-in purpose pool, in display order with the
/// catch-all first so `pools.first` keeps meaning the primary
/// exit. A scene presets only the subset its enabled policies
/// bind (see [scenePurposePools]): 隐私 ships the games policy
/// disabled, so it presets no 游戏池， and 极简 presets the
/// catch-all alone. These are template definitions: once a
/// scene lands, its policies bind dedicated clones and every
/// unreferenced purpose template exits the live pool list for
/// [RoutingProfile.preservedBuiltinPools] (clone source only;
/// see stashUnreferencedTemplatePools in models.dart), so a
/// scene's preset subset decides which templates it offers,
/// not which pools sit live.
///
/// Every pool defaults to [ExitPool.includeAll] — all nodes,
/// auto-selected — so a fresh scene routes exactly like the old
/// single-pool wiring; narrowing a pool's members (explicit nodes,
/// region filter, exclusions) is a per-purpose user edit that scene
/// switches and legacy migration preserve.
List<ExitPool> purposePools() => <ExitPool>[
      proxyPool(),
      ExitPool(id: kAiPoolId, name: 'AI池', includeAll: true),
      ExitPool(id: kStreamingPoolId, name: '流媒体池', includeAll: true),
      ExitPool(id: kGamePoolId, name: '游戏池', includeAll: true),
      ExitPool(id: kSocialPoolId, name: '社交池', includeAll: true),
      ExitPool(id: kDevPoolId, name: '开发池', includeAll: true),
    ];

/// The purpose pools a scene with [policies] presets: the
/// catch-all plus every built-in pool an enabled route policy
/// binds, in [purposePools] display order. A disabled policy's
/// pool is not preset — enabling the policy later heals the pool
/// back (stashed definition first, fresh otherwise).
List<ExitPool> scenePurposePools(List<FlowPolicy> policies) {
  final Set<String> bound = <String>{
    kFallbackPoolId,
    for (final FlowPolicy policy in policies)
      if (policy.enabled &&
          policy.action.type == FlowActionType.route &&
          policy.poolId != null)
        policy.poolId!,
  };
  return purposePools()
      .where((ExitPool pool) => bound.contains(pool.id))
      .toList();
}

/// The fresh built-in pool for [id], or null for a user pool id.
ExitPool? builtinPoolById(String id) {
  for (final ExitPool pool in purposePools()) {
    if (pool.id == id) return pool;
  }
  return null;
}

/// Whether a built-in pool carries user edits (renamed, membership
/// narrowed, selector pinned, …) versus the pristine preset
/// definition. Scene switches remove purpose pools a target scene
/// does not preset: pristine ones are dropped and recreated fresh
/// later, customized ones are stashed in
/// [RoutingProfile.preservedBuiltinPools] so an edit is never lost
/// by passing through a scene without that pool — but neither kind
/// stays in the live pool list.
bool isCustomizedBuiltinPool(ExitPool pool) {
  final ExitPool? fresh = builtinPoolById(pool.id);
  if (fresh == null) return false;
  return pool.name != fresh.name ||
      pool.nodeIds.isNotEmpty ||
      pool.regionFilter.isNotEmpty ||
      pool.excludedNodeIds.isNotEmpty ||
      pool.chainNodeIds.isNotEmpty ||
      pool.includeAll != fresh.includeAll ||
      pool.includeDirect != fresh.includeDirect ||
      pool.includeReject != fresh.includeReject ||
      pool.selectorType != fresh.selectorType ||
      pool.selectedNodeId != fresh.selectedNodeId ||
      pool.urltestUrl != fresh.urltestUrl ||
      pool.showOnHome != fresh.showOnHome ||
      pool.hasDynamicConditions;
}

/// A copy of [source]'s membership and selector under a new
/// id/name. True legacy single-pool profiles (see
/// [legacyInheritedPurposePoolIds]) split into purpose pools
/// this way: each inherited purpose pool starts with exactly the
/// members, exclusions and pick the old shared pool had, so
/// routing does not change until the user edits a pool on
/// purpose. Never use this for a pool a single-pool scene
/// （极简 / 全局代理 / 全部直连） simply did not preset: that pool
/// is new, and copying the catch-all into it would pin every
/// purpose exit to whatever the catch-all happened to use.
ExitPool inheritPoolMembership(
  ExitPool source, {
  required String id,
  required String name,
}) =>
    ExitPool(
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
      // The inherited pool probes the same URL the shared pool
      // did; dropping it would silently switch it to the global.
      urltestUrl: source.urltestUrl,
      // A purpose pool split out of the catch-all is a preset
      // template: shown on home by default, whatever the
      // catch-all's own home visibility was.
      showOnHome: true,
    );

/// Which purpose pool each preset policy binds. Policies absent
/// here （邮件 / 加密货币 / 亚马逊） bind the catch-all [kFallbackPoolId].
const Map<String, String> presetPolicyPoolIds = <String, String>{
  'policy-ai': kAiPoolId,
  'policy-streaming': kStreamingPoolId,
  'policy-entertainment': kStreamingPoolId,
  'policy-games': kGamePoolId,
  'policy-social': kSocialPoolId,
  'policy-communication': kSocialPoolId,
  'policy-dev': kDevPoolId,
  'policy-google': kDevPoolId,
};

/// Purpose pools whose preset policy in [profile] still binds
/// the catch-all [kFallbackPoolId] — the evidence of a true
/// legacy single-pool wiring, saved before purpose pools
/// existed, whose shared pool may be split into those pools via
/// [inheritPoolMembership].
///
/// Merely having no purpose pool is NOT evidence: 极简 / 全局代理
/// / 全部直连 preset only the catch-all and carry none of these
/// policies, so switching from one of them into a multi-pool
/// scene yields an empty set and every new purpose pool takes
/// its template default (include-all, auto-selected) instead of
/// inheriting the catch-all's members, mode and pin. The check
/// is per pool: a mixed wiring inherits only into the pools
/// whose policy never left the catch-all.
Set<String> legacyInheritedPurposePoolIds(RoutingProfile profile) => <String>{
      for (final FlowPolicy policy in profile.policies)
        if (policy.action.type == FlowActionType.route &&
            policy.poolId == kFallbackPoolId &&
            presetPolicyPoolIds[policy.id] != null)
          presetPolicyPoolIds[policy.id]!,
    };

FlowPolicy _policy({
  required String id,
  required String name,
  required FlowClass flowClass,
  FlowAction action = const FlowAction.route(),
  String? poolId = kFallbackPoolId,
  SelectorType selectorType = SelectorType.auto,
  bool enabled = true,
}) {
  return FlowPolicy(
    id: id,
    name: name,
    flowClass: flowClass,
    action: action,
    poolId: action.type == FlowActionType.route ? poolId : null,
    selectorType: selectorType,
    enabled: enabled,
  );
}

/// The shared derivation base for 日常 / 隐私 / 全功能模板：
/// AI / streaming / social / dev via proxy, CN and private
/// traffic direct, ads rejected, everything else via proxy.
/// This is NOT a selectable template any more （推荐方案 was
/// removed from the built-in list): it only defines the policy
/// / rule-set / pool wiring the surviving templates derive
/// from, and the bundled rule-set targets. Its historical id
/// stays on the object so exports/fixtures keep a stable shape,
/// but nothing offers it for selection — a persisted profile
/// still carrying `preset-recommended` is an unknown preset id
/// and falls back like any other removed template (see
/// [migrateLegacyProfile]).
///
/// Policy order matters (first match wins):
///   ads → private → CN direct → AI/streaming/social/dev/… →
///   (final: proxy)
///
/// Specific brand/platform categories (games / Apple / Microsoft)
/// sit before the broad communication / entertainment / mail
/// categories: those broad sets overlap Steam, Apple Music/TV,
/// Teams and Outlook, so with the brand policies last (their old
/// slot) enabling 苹果/微软直连 or 游戏 changed almost nothing —
/// the broad proxy categories claimed the traffic first. They stay
/// after AI/streaming/social/dev/Google so explicit AI suffixes
/// (copilot.microsoft.com) and GitHub still win over Microsoft.
///
/// CN direct sits before every proxy category, not after them:
/// broad categories (dev/entertainment/communication/mail ports)
/// overlap domestic domains, and with CN last those overlaps —
/// plus any domestic name a category happened to list — went
/// through the proxy. The proxy categories are `!cn`-oriented
/// upstream, so claiming CN first costs them nothing.
RoutingProfile recommendedProfile() {
  final ruleSets = <RuleSetRef>[
    _geosite('category-ads-all'),
    _geosite('private'),
    _geosite('openai'),
    _geosite('anthropic'),
    _geosite('category-ai-!cn'),
    _geosite('youtube'),
    _geosite('netflix'),
    _geosite('spotify'),
    _geosite('disney'),
    _geosite('hbo'),
    _geosite('twitch'),
    _geosite('tiktok'),
    _geosite('telegram'),
    _geosite('twitter'),
    _geosite('facebook'),
    _geosite('instagram'),
    _geosite('discord'),
    _geosite('whatsapp'),
    _geosite('google'),
    _geosite('github'),
    _geosite('category-dev'),
    _geosite('category-communication'),
    _geosite('category-entertainment'),
    _geosite('cn'),
    _geoip('cn'),
    // Optional categories (verified upstream 2026-12-28, HEAD 200):
    // shipped disabled with their policies; enabling the policy in
    // the UI enables the sets too. Not downloaded while disabled.
    _geosite('category-games', enabled: false),
    _geosite('steam', enabled: false),
    _geosite('binance', enabled: false),
    _geosite('apple', enabled: false),
    _geosite('microsoft', enabled: false),
    _geosite('amazon', enabled: false),
  ];

  final policies = <FlowPolicy>[
    _policy(
      id: 'policy-ads',
      name: '广告拦截',
      flowClass: FlowClass(
        id: 'class-ads',
        name: '广告与追踪',
        ruleSetTags: const ['geosite-category-ads-all'],
      ),
      action: const FlowAction.reject(),
    ),
    _policy(
      id: 'policy-private',
      name: '局域网直连',
      flowClass: FlowClass(
        id: 'class-private',
        name: '私有网络',
        ruleSetTags: const ['geosite-private'],
      ),
      action: const FlowAction.direct(),
    ),
    _policy(
      id: 'policy-cn',
      name: '国内直连',
      flowClass: FlowClass(
        id: 'class-cn',
        name: '中国大陆',
        ruleSetTags: const ['geosite-cn', 'geoip-cn'],
      ),
      action: const FlowAction.direct(),
    ),
    _policy(
      id: 'policy-ai',
      poolId: kAiPoolId,
      name: 'AI 服务',
      flowClass: FlowClass(
        id: 'class-ai',
        name: 'AI',
        ruleSetTags: const [
          'geosite-openai',
          'geosite-anthropic',
          'geosite-category-ai-!cn',
        ],
        // Extra AI domains not covered by the openai category; kept as
        // explicit suffixes instead of referencing unverified rule-sets.
        domainSuffixes: const [
          'claude.ai',
          'anthropic.com',
          'gemini.google.com',
          'generativelanguage.googleapis.com',
          'aistudio.google.com',
          'copilot.microsoft.com',
          'perplexity.ai',
          'poe.com',
          'huggingface.co',
          'midjourney.com',
        ],
      ),
    ),
    _policy(
      id: 'policy-streaming',
      poolId: kStreamingPoolId,
      name: '流媒体',
      flowClass: FlowClass(
        id: 'class-streaming',
        name: '流媒体',
        ruleSetTags: const [
          'geosite-youtube',
          'geosite-netflix',
          'geosite-spotify',
          'geosite-disney',
          'geosite-hbo',
          'geosite-twitch',
          'geosite-tiktok',
        ],
        domainSuffixes: const [
          'disneyplus.com',
          'hulu.com',
          'max.com',
          'hbomax.com',
          'primevideo.com',
          'twitch.tv',
          'tiktok.com',
        ],
      ),
    ),
    _policy(
      id: 'policy-social',
      poolId: kSocialPoolId,
      name: '社交',
      flowClass: FlowClass(
        id: 'class-social',
        name: '社交',
        ruleSetTags: const [
          'geosite-telegram',
          'geosite-twitter',
          'geosite-facebook',
          'geosite-instagram',
          'geosite-discord',
          'geosite-whatsapp',
        ],
        domainSuffixes: const [
          'discord.com',
          'discord.gg',
          'whatsapp.com',
          'signal.org',
          'reddit.com',
          'x.com',
        ],
      ),
    ),
    _policy(
      id: 'policy-dev',
      poolId: kDevPoolId,
      name: '开发',
      flowClass: FlowClass(
        id: 'class-dev',
        name: '开发工具',
        ruleSetTags: const ['geosite-github', 'geosite-category-dev'],
        domainSuffixes: const [
          'gitlab.com',
          'docker.io',
          'docker.com',
          'npmjs.org',
          'pypi.org',
          'golang.org',
          'rust-lang.org',
          'crates.io',
          'stackoverflow.com',
        ],
      ),
    ),
    _policy(
      id: 'policy-google',
      poolId: kDevPoolId,
      name: '谷歌服务',
      flowClass: FlowClass(
        id: 'class-google',
        name: 'Google',
        ruleSetTags: const ['geosite-google'],
      ),
    ),
    _policy(
      id: 'policy-games',
      poolId: kGamePoolId,
      name: '游戏',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-games',
        name: '游戏平台',
        ruleSetTags: const ['geosite-category-games', 'geosite-steam'],
        domainSuffixes: const [
          'epicgames.com',
          'ea.com',
          'ubisoft.com',
          'battle.net',
          'blizzard.com',
          'riotgames.com',
          'rockstargames.com',
          'nintendo.com',
          'playstation.com',
        ],
      ),
    ),
    _policy(
      id: 'policy-apple',
      name: '苹果服务直连',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-apple',
        name: 'Apple',
        ruleSetTags: const ['geosite-apple'],
      ),
      action: const FlowAction.direct(),
    ),
    _policy(
      id: 'policy-microsoft',
      name: '微软服务直连',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-microsoft',
        name: 'Microsoft',
        ruleSetTags: const ['geosite-microsoft'],
      ),
      action: const FlowAction.direct(),
    ),
    _policy(
      id: 'policy-communication',
      poolId: kSocialPoolId,
      name: '通讯',
      flowClass: FlowClass(
        id: 'class-communication',
        name: '即时通讯',
        ruleSetTags: const ['geosite-category-communication'],
      ),
    ),
    _policy(
      id: 'policy-entertainment',
      poolId: kStreamingPoolId,
      name: '娱乐',
      flowClass: FlowClass(
        id: 'class-entertainment',
        name: '娱乐平台',
        ruleSetTags: const ['geosite-category-entertainment'],
      ),
    ),
    _policy(
      id: 'policy-mail',
      name: '邮件服务',
      flowClass: FlowClass(
        id: 'class-mail',
        name: '邮件',
        domainSuffixes: const [
          'gmail.com',
          'outlook.com',
          'hotmail.com',
          'yahoo.com',
          'icloud.com',
          'proton.me',
          'protonmail.com',
          // Real IMAP/SMTP hosts are rarely under the webmail
          // domain (imap-mail.outlook.com is, but
          // outlook.office365.com / smtp.office365.com are not
          // suffixes of outlook.com), so list the service domains.
          'office365.com',
          'live.com',
          'me.com',
          'mac.com',
          'gmx.com',
          'zoho.com',
          'fastmail.com',
          'tuta.com',
        ],
        // IMAPS / SMTPS / submission ports. AND with the suffixes:
        // OR made every connection to these ports proxied, so
        // domestic mail (QQ/163 on 993/465) went through the
        // proxy instead of going CN-direct.
        ports: const [993, 995, 465, 587],
        logic: FlowLogic.and,
      ),
    ),
    _policy(
      id: 'policy-p2p',
      name: 'P2P 直连',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-p2p',
        name: 'BitTorrent',
        protocols: const ['bittorrent'],
      ),
      action: const FlowAction.direct(),
    ),
    _policy(
      id: 'policy-crypto',
      name: '加密货币',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-crypto',
        name: '交易所',
        ruleSetTags: const ['geosite-binance'],
      ),
    ),
    _policy(
      id: 'policy-amazon',
      name: '亚马逊',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-amazon',
        name: 'Amazon',
        ruleSetTags: const ['geosite-amazon'],
      ),
    ),
  ];

  return RoutingProfile(
    id: 'preset-recommended',
    name: '推荐方案',
    description: 'AI/流媒体/社交/开发分别走专属出口池（游戏启用后走游戏池），'
        '国内与局域网直连，拦截广告，其余走兜底代理。各池默认含全部节点，可分别改成员。',
    policies: policies,
    pools: scenePurposePools(policies),
    ruleSets: ruleSets,
    finalPoolId: kFallbackPoolId,
  );
}

/// Minimal profile （极简， the default scene): private direct first,
/// ads rejected,
/// CN direct, everything else via proxy. Only three rule-sets are
/// referenced — geosite-cn, geoip-cn and the ads set — so startup
/// and matching stay as light as possible. The private policy
/// matches `ip_is_private` instead of geosite-private to keep the
/// set count at three.
///
/// Minimal / global / direct preset only the catch-all pool: they
/// have no purpose policies to bind, and extra include-all pools
/// would each run their own urltest sweep. Switching into one of
/// them removes the purpose pools from the live list (customized
/// definitions are stashed, user pools stay; see
/// EngineController._applySceneProfile), so nothing is lost by
/// passing through and no pool the scene does not own is left
/// behind.
RoutingProfile minimalProfile() {
  return RoutingProfile(
    id: 'preset-minimal',
    name: '极简',
    description: '国内直连、国外走代理。仅国内与广告三套规则集，'
        '私有网络直连，拦截广告，其余走代理。',
    policies: <FlowPolicy>[
      _policy(
        id: 'policy-private',
        name: '局域网直连',
        flowClass: FlowClass(
          id: 'class-private',
          name: '私有网络',
          ipIsPrivate: true,
        ),
        action: const FlowAction.direct(),
      ),
      _policy(
        id: 'policy-ads',
        name: '广告拦截',
        flowClass: FlowClass(
          id: 'class-ads',
          name: '广告与追踪',
          ruleSetTags: const ['geosite-category-ads-all'],
        ),
        action: const FlowAction.reject(),
      ),
      _policy(
        id: 'policy-cn',
        name: '国内直连',
        flowClass: FlowClass(
          id: 'class-cn',
          name: '中国大陆',
          ruleSetTags: const ['geosite-cn', 'geoip-cn'],
        ),
        action: const FlowAction.direct(),
      ),
    ],
    pools: <ExitPool>[proxyPool()],
    ruleSets: <RuleSetRef>[
      _geosite('category-ads-all'),
      _geosite('cn'),
      _geoip('cn'),
    ],
    finalPoolId: kFallbackPoolId,
    blockQuic: true,
  );
}

/// Global profile: everything via proxy except private traffic and ads.
RoutingProfile globalProfile() {
  return RoutingProfile(
    id: 'preset-global',
    name: '全局代理',
    description: '除局域网与广告外全部走代理。',
    policies: <FlowPolicy>[
      _policy(
        id: 'policy-ads',
        name: '广告拦截',
        flowClass: FlowClass(
          id: 'class-ads',
          name: '广告与追踪',
          ruleSetTags: const ['geosite-category-ads-all'],
        ),
        action: const FlowAction.reject(),
      ),
      _policy(
        id: 'policy-private',
        name: '局域网直连',
        flowClass: FlowClass(
          id: 'class-private',
          name: '私有网络',
          ruleSetTags: const ['geosite-private'],
        ),
        action: const FlowAction.direct(),
      ),
    ],
    pools: <ExitPool>[proxyPool()],
    ruleSets: <RuleSetRef>[
      _geosite('category-ads-all'),
      _geosite('private'),
    ],
    finalPoolId: kFallbackPoolId,
  );
}

/// Direct profile: no proxying (ads still rejected). Useful for debugging
/// and as a safe fallback when no nodes are imported yet.
RoutingProfile directProfile() {
  return RoutingProfile(
    id: 'preset-direct',
    name: '全部直连',
    description: '全部直连，仅拦截广告。',
    policies: <FlowPolicy>[
      _policy(
        id: 'policy-ads',
        name: '广告拦截',
        flowClass: FlowClass(
          id: 'class-ads',
          name: '广告与追踪',
          ruleSetTags: const ['geosite-category-ads-all'],
        ),
        action: const FlowAction.reject(),
      ),
    ],
    pools: <ExitPool>[proxyPool()],
    ruleSets: <RuleSetRef>[_geosite('category-ads-all')],
    finalDirect: true,
  );
}

/// The five built-in templates shown in the 内置/场景模板区：
/// the three scenario templates （极简 / 日常 / 隐私）, then the
/// two whole-traffic modes the dashboard mode switch maps onto
/// （全局代理 / 全部直连， historical ids kept). Nothing else is
/// a built-in template: 流媒体 / 工作 / 游戏 / 推荐方案 were
/// removed, and 全功能模板 lives in the 规则模板区 instead
/// (see [fullProfile] / [selectablePresetProfiles]).
List<RoutingProfile> presetProfiles() => <RoutingProfile>[
      ...scenarioProfiles(),
      globalProfile(),
      directProfile(),
    ];

/// Scenario template ids, in display order （极简 / 日常 / 隐私）.
/// Minimal is first and is the default scene for fresh installs.
const List<String> scenarioPresetIds = <String>[
  'preset-minimal',
  'preset-daily',
  'preset-privacy',
];

/// The default scene for a fresh install / nodes-only import.
/// The default scene is an applied built-in template, so it
/// carries source marking from the start (a fresh install
/// switching to 全局代理 cancels 国内直连 instead of retaining
/// it as a user rule). Stock persisted profiles without
/// marking still count as user rules.
RoutingProfile defaultProfile() => stampBuiltinTemplate(minimalProfile());

bool isScenarioPresetId(String id) => scenarioPresetIds.contains(id);

/// Derives a scenario profile from the recommended wiring with real
/// routing differences: policies named in [enablePolicies] /
/// [disablePolicies] flip their enabled flag (their rule-sets follow,
/// so disabled categories are not downloaded), [policyOrder] moves
/// the named policies to the front in that order, and [finalDirect]
/// flips the catch-all exit. Everything else (pools, DNS, custom
/// rules handling on switch) rides the existing preset mechanism.
RoutingProfile _deriveScenario({
  required String id,
  required String name,
  required String description,
  Set<String> enablePolicies = const <String>{},
  Set<String> disablePolicies = const <String>{},
  List<String> policyOrder = const <String>[],
  bool? finalDirect,
  String? logLevel,
  DnsSettings? dns,
  bool? blockQuic,
  Map<String, SelectorType> policySelectors = const <String, SelectorType>{},
}) {
  final RoutingProfile base = recommendedProfile();
  final List<FlowPolicy> policies = base.policies.map((FlowPolicy p) {
    FlowPolicy out = p;
    if (enablePolicies.contains(p.id)) out = out.copyWith(enabled: true);
    if (disablePolicies.contains(p.id)) out = out.copyWith(enabled: false);
    final SelectorType? selector = policySelectors[p.id];
    if (selector != null) out = out.copyWith(selectorType: selector);
    return out;
  }).toList();
  if (policyOrder.isNotEmpty) {
    final Map<String, FlowPolicy> byId = <String, FlowPolicy>{
      for (final FlowPolicy p in policies) p.id: p,
    };
    final List<FlowPolicy> front = <FlowPolicy>[
      for (final String pid in policyOrder)
        if (byId[pid] != null) byId[pid]!,
    ];
    policies
      ..removeWhere((FlowPolicy p) => policyOrder.contains(p.id))
      ..insertAll(0, front);
  }
  // Rule-sets follow their policies: a set stays enabled only while
  // an enabled policy still references its logical tag.
  final Set<String> referenced = <String>{
    for (final FlowPolicy p in policies)
      if (p.enabled) ...p.flowClass.ruleSetTags,
  };
  final List<RuleSetRef> ruleSets = base.ruleSets
      .map((RuleSetRef r) =>
          r.copyWith(enabled: referenced.contains(r.logicalTag)))
      .toList();
  return RoutingProfile(
    id: id,
    name: name,
    description: description,
    policies: policies,
    // Only the pools this scene's enabled policies bind: 隐私
    // keeps no 游戏池 while its games policy ships disabled.
    pools: scenePurposePools(policies),
    ruleSets: ruleSets,
    dns: dns ?? base.dns,
    finalPoolId: base.finalPoolId,
    finalDirect: finalDirect ?? base.finalDirect,
    blockQuic: blockQuic ?? base.blockQuic,
    logLevel: logLevel ?? base.logLevel,
  );
}

/// The three scenario templates, shown as horizontal cards next
/// to 全局代理 / 全部直连 (the five built-ins, [presetProfiles]).
/// Each is a genuinely different routing wiring, not a renamed
/// copy:
///
///  - 极简： CN direct + ads only, three rule-sets (see
///    [minimalProfile]).
///  - 日常： base wiring + games / P2P-direct / Apple & Microsoft
///    direct switched on, catch-all via proxy.
///  - 隐私： no CN-direct carve-out at all — everything except the
///    LAN leaves through the proxy, ads/tracking rejected first,
///    quieter core logs.
List<RoutingProfile> scenarioProfiles() => <RoutingProfile>[
      minimalProfile(),
      _deriveScenario(
        id: 'preset-daily',
        name: '日常',
        description: '均衡分流：常用海外服务走代理，国内与局域网直连，'
            '游戏走游戏池、P2P 与苹果/微软服务直连，广告拦截，其余走代理。',
        enablePolicies: const <String>{
          'policy-games',
          'policy-p2p',
          'policy-apple',
          'policy-microsoft',
        },
        blockQuic: true,
      ),
      _deriveScenario(
        id: 'preset-privacy',
        name: '隐私',
        description: '除局域网外全部走代理（国内流量也不直连），'
            '广告与追踪先拦截，日志更克制。',
        disablePolicies: const <String>{
          'policy-cn',
          'policy-apple',
          'policy-microsoft',
        },
        policyOrder: const <String>['policy-ads', 'policy-private'],
        logLevel: 'warn',
        // DNS never resolves direct in this scene: FakeIP on and
        // the CN sets are disabled with their policy, so names go
        // to the remote (proxied) resolver.
        dns: const DnsSettings(fakeIpEnabled: true),
        blockQuic: true,
      ),
    ];

/// 全功能模板： the pre-seeded entry of the 规则模板区 (where
/// customised templates live), NOT one of the five built-in
/// templates — it never appears in [presetProfiles] /
/// [scenarioProfiles]. Every policy of the base wiring is
/// enabled (日常 plus 加密货币 / 亚马逊）, and every rule-set an
/// enabled policy references is enabled with it. All of those
/// tags are bundled rule-sets (the required
/// `bundledRulesetTargets()` / `assets/rulesets/manifest.json`
/// entries), so applying it downloads nothing. It can be
/// applied as-is or copied into a user rule template and
/// edited, exactly like a built-in.
RoutingProfile fullProfile() {
  final RoutingProfile base = recommendedProfile();
  final List<FlowPolicy> policies =
      base.policies.map((FlowPolicy p) => p.copyWith(enabled: true)).toList();
  final Set<String> referenced = <String>{
    for (final FlowPolicy p in policies) ...p.flowClass.ruleSetTags,
  };
  return base.copyWith(
    id: 'preset-full',
    name: '全功能模板',
    description: '所有策略全部启用（AI/流媒体/社交/开发/游戏/加密货币/亚马逊'
        '分别走专属出口池，P2P 与苹果/微软服务直连），国内与局域网直连，'
        '拦截广告，其余走兜底代理。只引用内置规则集，零下载；可直接应用，'
        '也可复制编辑成自己的规则模板。',
    policies: policies,
    pools: scenePurposePools(policies),
    ruleSets: base.ruleSets
        .map((RuleSetRef r) =>
            r.copyWith(enabled: referenced.contains(r.logicalTag)))
        .toList(),
    // Same QUIC guard as 日常 (domestic / game traffic exempt).
    blockQuic: true,
  );
}

/// Every preset a user can actually select/apply: the five
/// built-ins plus 全功能模板 from the 规则模板区. Selection
/// channels (engine selectPreset / copy-edit / preview diff,
/// automation switchProfile, persisted-profile recognition in
/// [migrateLegacyProfile]) resolve ids through this list, so
/// `preset-full` applies, copies, automates and survives
/// restarts like a built-in, while the 内置模板区 UI only ever
/// renders [presetProfiles] and the 规则模板区 renders
/// [fullProfile] separately. Removed template ids
/// (`preset-streaming` / `preset-work` / `preset-game` /
/// `preset-recommended`) resolve to nothing here.
List<RoutingProfile> selectablePresetProfiles() => <RoutingProfile>[
      ...presetProfiles(),
      fullProfile(),
    ];

/// The selectable preset with [id], or null for a removed /
/// unknown template id.
RoutingProfile? selectablePresetById(String id) {
  for (final RoutingProfile preset in selectablePresetProfiles()) {
    if (preset.id == id) return preset;
  }
  return null;
}

// ---------------------------------------------------------------------------
// Template source marking + scene-switch preview
// ---------------------------------------------------------------------------

/// What a scene switch does with template rules the user has
/// modified ([FlowPolicy.sourceModified]).
enum ModifiedRulesChoice {
  /// Default: modified template rules are kept as user rules —
  /// retained across the switch with their dedicated pools
  /// live, overriding a same-id rule in the target template.
  keepAsUser,

  /// Modified template rules are discarded with the old
  /// template: cancelled when the target does not contain
  /// them (dedicated pool stashed), reset to the target
  /// template's version when it does.
  discard,
}

/// Stamps every policy and pool of a built-in template
/// [profile] with its template id, unmodified. Applied when
/// the template is applied (engine scene switch), never to
/// user-created rules/pools and never retroactively to stock
/// JSON (no marking = user rule, see
/// [FlowPolicy.sourceTemplateId]).
RoutingProfile stampBuiltinTemplate(RoutingProfile profile) => profile.copyWith(
      policies: profile.policies
          .map((FlowPolicy policy) => policy.copyWith(
                sourceTemplateId: profile.id,
                sourceModified: false,
                clearSourceSubscriptionId: true,
              ))
          .toList(),
      pools: profile.pools
          .map((ExitPool pool) => pool.copyWith(
                sourceTemplateId: profile.id,
                sourceModified: false,
                clearSourceSubscriptionId: true,
              ))
          .toList(),
    );

/// Whether [policy] counts as a modified template rule in
/// [profile]: the stored flag, or — as a safety net for edit
/// paths that bypassed the engine diff — a substantive
/// difference from its source template's version of the rule
/// (name / conditions / action / direct pin / chain /
/// fallback, or an exit binding that no longer resolves to
/// the template's pool). Enabled state is deliberately not
/// compared here: scenes ship the same rule enabled or
/// disabled, and a user toggle is marked by the engine diff
/// at save time. Unmarked (user / stock) rules are never
/// "modified template rules".
bool isModifiedTemplateRule(FlowPolicy policy, RoutingProfile profile) {
  if (!policy.isTemplateSourced) return false;
  if (policy.sourceModified) return true;
  final RoutingProfile? source = selectablePresetById(policy.sourceTemplateId!);
  if (source == null) return false;
  FlowPolicy? templatePolicy;
  for (final FlowPolicy candidate in source.policies) {
    if (candidate.id == policy.id) templatePolicy = candidate;
  }
  if (templatePolicy == null) return true;
  Map<String, dynamic> substance(FlowPolicy p) =>
      Map<String, dynamic>.of(p.toJson())
        ..remove('sourceTemplateId')
        ..remove('sourceModified')
        ..remove('sourceSubscriptionId')
        ..remove('priority')
        ..remove('enabled')
        ..remove('logHits')
        ..remove('poolId');
  if (jsonEncode(substance(policy)) != jsonEncode(substance(templatePolicy))) {
    return true;
  }
  // Exit binding: the dedicated pool cloned from the template
  // pool (or the template pool itself before migration) is
  // the template choice; anything else is the user's.
  final String? poolId = policy.poolId;
  if (templatePolicy.poolId == null) return poolId != null;
  if (poolId == null) return true;
  if (poolId == templatePolicy.poolId) return false;
  final ExitPool? pool = profile.poolOrPreservedById(poolId);
  return !(pool != null &&
      isDedicatedPoolForRule(pool, policy.id) &&
      pool.originPoolId == templatePolicy.poolId);
}

/// Core classification counts for a scene switch, so the UI
/// never re-derives them (its fallback classification would
/// disagree on stock unmarked rules, which count as user
/// rules here). All counts come from [SceneSwitchPreview].
class SceneSwitchPreview {
  const SceneSwitchPreview({
    required this.current,
    required this.landed,
    required this.cancelled,
    required this.modified,
    required this.retainedModified,
    required this.discardedModified,
    required this.retainedUserRules,
    required this.subscriptionRetained,
    required this.subscriptionStashed,
    required this.subscriptionCleared,
    required this.stashedPools,
    required this.restoredPools,
    required this.lines,
  });

  /// Profile before the switch.
  final RoutingProfile current;

  /// Profile as it will actually land after the switch.
  final RoutingProfile landed;

  /// Unmodified template rules the switch cancels (absent
  /// from the target; dedicated pools stashed).
  final List<FlowPolicy> cancelled;

  /// Modified template rules affected by the switch (all of
  /// them, whichever [ModifiedRulesChoice] was previewed).
  final List<FlowPolicy> modified;

  /// Of [modified], those kept as user rules in [landed].
  final List<FlowPolicy> retainedModified;

  /// Of [modified], those discarded / reset by the switch.
  final List<FlowPolicy> discardedModified;

  /// User rules (unmarked, incl. stock data) retained in
  /// [landed] that the target template does not contain.
  final List<FlowPolicy> retainedUserRules;

  /// Subscription rules live in [landed] that came from
  /// [current] (retained or restored).
  final List<FlowPolicy> subscriptionRetained;

  /// Subscription rules put away by the switch (stashed,
  /// not effective; restored by their subscription
  /// template). Includes rules already stashed before.
  final List<FlowPolicy> subscriptionStashed;

  /// Subscription rules the switch clears (live or
  /// previously stashed, gone from [landed] entirely).
  final List<FlowPolicy> subscriptionCleared;

  /// Dedicated pools moving live -> stash (not shown, not
  /// probed while stashed).
  final List<ExitPool> stashedPools;

  /// Dedicated pools restored stash -> live (same pool, no
  /// re-clone).
  final List<ExitPool> restoredPools;

  /// Human-readable diff lines for the preview sheet.
  final List<String> lines;

  int get cancelledCount => cancelled.length;
  int get modifiedCount => modified.length;
  int get retainedModifiedCount => retainedModified.length;
  int get discardedModifiedCount => discardedModified.length;
  int get retainedUserRuleCount => retainedUserRules.length;
  int get subscriptionRetainedCount => subscriptionRetained.length;
  int get subscriptionStashedCount => subscriptionStashed.length;
  int get subscriptionClearedCount => subscriptionCleared.length;
  int get stashedPoolCount => stashedPools.length;
  int get restoredPoolCount => restoredPools.length;
}

/// Builds the [SceneSwitchPreview] for [current] -> [landed]
/// (the profile a switch would land, computed by the
/// engine). Classification is core-owned: unmarked rules are
/// user rules, unmodified template rules absent from
/// [landed] are cancelled, modified template rules are
/// reported whether kept or discarded.
SceneSwitchPreview buildSceneSwitchPreview(
  RoutingProfile current,
  RoutingProfile landed,
) {
  final Set<String> landedPolicyIds =
      landed.policies.map((FlowPolicy p) => p.id).toSet();
  final Map<String, FlowPolicy> landedById = <String, FlowPolicy>{
    for (final FlowPolicy p in landed.policies) p.id: p,
  };
  final List<FlowPolicy> cancelled = <FlowPolicy>[];
  final List<FlowPolicy> modified = <FlowPolicy>[];
  final List<FlowPolicy> retainedModified = <FlowPolicy>[];
  final List<FlowPolicy> discardedModified = <FlowPolicy>[];
  for (final FlowPolicy policy in current.policies) {
    if (!policy.isTemplateSourced) continue;
    if (isModifiedTemplateRule(policy, current)) {
      modified.add(policy);
      final FlowPolicy? landedPolicy = landedById[policy.id];
      if (landedPolicy != null &&
          landedPolicy.sourceTemplateId == policy.sourceTemplateId &&
          landedPolicy.sourceModified) {
        retainedModified.add(policy);
      } else {
        discardedModified.add(policy);
      }
    } else if (!landedPolicyIds.contains(policy.id)) {
      cancelled.add(policy);
    }
  }
  final Set<String> currentPolicyIds =
      current.policies.map((FlowPolicy p) => p.id).toSet();
  final List<FlowPolicy> retainedUserRules = <FlowPolicy>[
    for (final FlowPolicy policy in landed.policies)
      if (policy.isSelfBuiltRule && currentPolicyIds.contains(policy.id))
        policy,
  ];
  final Map<String, FlowPolicy> currentSubById = <String, FlowPolicy>{
    for (final FlowPolicy policy in <FlowPolicy>[
      ...current.policies,
      ...current.preservedSubscriptionPolicies,
    ])
      if (policy.isSubscriptionSourced) policy.id: policy,
  };
  final Set<String> landedLiveIds =
      landed.policies.map((FlowPolicy p) => p.id).toSet();
  final Set<String> landedStashedIds =
      landed.preservedSubscriptionPolicies.map((FlowPolicy p) => p.id).toSet();
  final List<FlowPolicy> subscriptionRetained = <FlowPolicy>[
    for (final FlowPolicy policy in currentSubById.values)
      if (landedLiveIds.contains(policy.id)) policy,
  ];
  final List<FlowPolicy> subscriptionStashed = <FlowPolicy>[
    for (final FlowPolicy policy in currentSubById.values)
      if (!landedLiveIds.contains(policy.id) &&
          landedStashedIds.contains(policy.id))
        policy,
  ];
  final List<FlowPolicy> subscriptionCleared = <FlowPolicy>[
    for (final FlowPolicy policy in currentSubById.values)
      if (!landedLiveIds.contains(policy.id) &&
          !landedStashedIds.contains(policy.id))
        policy,
  ];
  final Set<String> landedPoolIds =
      landed.pools.map((ExitPool p) => p.id).toSet();
  final Set<String> currentPoolIds =
      current.pools.map((ExitPool p) => p.id).toSet();
  final List<ExitPool> stashedPools = <ExitPool>[
    for (final ExitPool pool in current.pools)
      if (!landedPoolIds.contains(pool.id) &&
          landed.preservedScenePools.containsKey(pool.id))
        landed.preservedScenePools[pool.id]!,
  ];
  final List<ExitPool> restoredPools = <ExitPool>[
    for (final ExitPool pool in landed.pools)
      if (!currentPoolIds.contains(pool.id) &&
          current.preservedScenePools.containsKey(pool.id))
        pool,
  ];
  final List<String> lines = <String>[
    if (cancelled.isNotEmpty)
      '取消未修改的模板规则 ${cancelled.length} 条：'
          '${cancelled.map((FlowPolicy p) => p.name).join('、')}'
          '（专属池暂存、不展示不测速，切回时恢复同一池）',
    if (retainedModified.isNotEmpty)
      '保留已修改的模板规则 ${retainedModified.length} 条（按自建规则保留）：'
          '${retainedModified.map((FlowPolicy p) => p.name).join('、')}',
    if (discardedModified.isNotEmpty)
      '丢弃已修改的模板规则 ${discardedModified.length} 条：'
          '${discardedModified.map((FlowPolicy p) => p.name).join('、')}',
    if (retainedUserRules.isNotEmpty)
      '保留自建规则 ${retainedUserRules.length} 条：'
          '${retainedUserRules.map((FlowPolicy p) => p.name).join('、')}',
    if (subscriptionRetained.isNotEmpty)
      '保留订阅规则 ${subscriptionRetained.length} 条：'
          '${subscriptionRetained.map((FlowPolicy p) => p.name).join('、')}',
    if (subscriptionStashed.isNotEmpty)
      '收起订阅规则 ${subscriptionStashed.length} 条（暂存不生效，切回订阅模板自动恢复）：'
          '${subscriptionStashed.map((FlowPolicy p) => p.name).join('、')}',
    if (subscriptionCleared.isNotEmpty)
      '清除订阅规则 ${subscriptionCleared.length} 条：'
          '${subscriptionCleared.map((FlowPolicy p) => p.name).join('、')}',
    ...profileDiffLines(current, landed, actualTarget: true),
  ];
  return SceneSwitchPreview(
    current: current,
    landed: landed,
    cancelled: cancelled,
    modified: modified,
    retainedModified: retainedModified,
    discardedModified: discardedModified,
    retainedUserRules: retainedUserRules,
    subscriptionRetained: subscriptionRetained,
    subscriptionStashed: subscriptionStashed,
    subscriptionCleared: subscriptionCleared,
    stashedPools: stashedPools,
    restoredPools: restoredPools,
    lines: lines,
  );
}

// ---------------------------------------------------------------------------
// Scene preview diff + legacy migration
// ---------------------------------------------------------------------------

/// Human-readable differences between [current] and [target], shown
/// in the scene preview sheet before applying: which policies turn
/// on/off, the catch-all exit, DNS, QUIC and enabled rule-sets.
/// Empty when the two wirings are equivalent for routing.
///
/// With [actualTarget] the caller passes the profile as it will
/// actually land after applying (user assets merged, DNS kept,
/// stashes applied — see EngineController.previewPresetProfile),
/// so no survival assumptions are made: every policy/pool/set
/// addition, removal and same-id wiring change is reported.
/// Without it [target] is a raw template and the merge-survival
/// rules are approximated instead.
List<String> profileDiffLines(
  RoutingProfile current,
  RoutingProfile target, {
  bool actualTarget = false,
}) {
  final List<String> lines = <String>[];
  final Map<String, FlowPolicy> curById = <String, FlowPolicy>{
    for (final FlowPolicy p in current.policies) p.id: p,
  };
  final Map<String, FlowPolicy> tgtById = <String, FlowPolicy>{
    for (final FlowPolicy p in target.policies) p.id: p,
  };
  String policyWiring(FlowPolicy policy) {
    final Map<String, dynamic> json = Map<String, dynamic>.of(policy.toJson())
      ..remove('name')
      ..remove('enabled')
      ..remove('logHits');
    if (!actualTarget) {
      // Raw-template mode: pool bindings / manual picks merge
      // across a scene switch, so only condition/action wiring
      // is a change the preview may promise.
      json
        ..remove('poolId')
        ..remove('selectorType')
        ..remove('selectedNodeId');
    }
    return jsonEncode(json);
  }

  for (final FlowPolicy p in target.policies) {
    final FlowPolicy? cur = curById[p.id];
    if (cur == null) {
      if (p.enabled || actualTarget) {
        lines.add('新增策略「${p.name}」（${p.enabled ? '启用' : '停用'}）');
      }
    } else {
      if (cur.enabled != p.enabled) {
        lines.add('${p.enabled ? '启用' : '关闭'}策略「${p.name}」');
      }
      if (policyWiring(cur) != policyWiring(p)) {
        lines.add('策略「${p.name}」条件/出口变化');
      }
    }
  }
  for (final FlowPolicy p in current.policies) {
    if (!tgtById.containsKey(p.id) && (p.enabled || actualTarget)) {
      lines.add('移除策略「${p.name}」');
    }
  }
  final List<String> curOrder = <String>[
    for (final FlowPolicy p in current.policies)
      if (p.enabled && tgtById[p.id]?.enabled == true) p.id,
  ];
  final List<String> tgtOrder = <String>[
    for (final FlowPolicy p in target.policies)
      if (p.enabled && curById[p.id]?.enabled == true) p.id,
  ];
  if (curOrder.join(',') != tgtOrder.join(',')) {
    lines.add('策略匹配顺序变化');
  }
  // Exit pools: purpose pools the target presets that the current
  // wiring lacks, purpose pools it removes, and per-policy
  // binding changes. User pools are merged across a switch, so
  // their absence from the target template is never reported as
  // a removal; a purpose pool a live custom policy (or an enabled
  // target policy's chain / fallback) still references stays too.
  final Set<String> curPoolIds =
      current.pools.map((ExitPool p) => p.id).toSet();
  final Set<String> tgtPoolIds = target.pools.map((ExitPool p) => p.id).toSet();
  final List<String> addedPools = <String>[
    for (final ExitPool p in target.pools)
      if ((actualTarget || isBuiltinPoolId(p.id)) && !curPoolIds.contains(p.id))
        p.name,
  ];
  if (addedPools.isNotEmpty) {
    lines.add(actualTarget
        ? '新增出口池：${addedPools.join('、')}'
        : '新增出口池：${addedPools.join('、')}（默认含全部节点）');
  }
  if (actualTarget) {
    final Map<String, ExitPool> curPoolById = <String, ExitPool>{
      for (final ExitPool pool in current.pools) pool.id: pool,
    };
    for (final ExitPool pool in target.pools) {
      final ExitPool? cur = curPoolById[pool.id];
      if (cur != null &&
          jsonEncode(cur.toJson()) != jsonEncode(pool.toJson())) {
        lines.add('出口池「${pool.name}」成员/模式变化');
      }
    }
  }
  final Set<String> keptPoolIds = <String>{
    for (final FlowPolicy policy in current.policies)
      if (policy.enabled && policy.id.startsWith('pol-'))
        ...<String?>[policy.poolId, ...policy.hopPoolIds, policy.fallbackPoolId]
            .whereType<String>(),
    for (final FlowPolicy policy in current.policies)
      if (tgtById[policy.id]?.enabled == true)
        ...<String?>[...policy.hopPoolIds, policy.fallbackPoolId]
            .whereType<String>(),
  };
  final List<ExitPool> removedPoolObjs = <ExitPool>[
    for (final ExitPool pool in current.pools)
      if (!tgtPoolIds.contains(pool.id) &&
          (actualTarget ||
              (isBuiltinPoolId(pool.id) && !keptPoolIds.contains(pool.id))))
        pool,
  ];
  if (removedPoolObjs.isNotEmpty) {
    final String names =
        removedPoolObjs.map((ExitPool pool) => pool.name).join('、');
    final bool stashed = removedPoolObjs.any((ExitPool pool) =>
        target.preservedBuiltinPools.containsKey(pool.id) ||
        target.preservedScenePools.containsKey(pool.id));
    lines.add(stashed || !actualTarget
        ? '移除出口池：$names（该场景不预置，自定义设置会保留、切回时恢复）'
        : '移除出口池：$names');
  }
  String poolName(RoutingProfile profile, String? poolId) =>
      profile.poolById(poolId)?.name ?? poolId ?? '无';
  final List<String> bindingChanges = <String>[
    for (final FlowPolicy p in target.policies)
      if (curById[p.id] != null &&
          curById[p.id]!.poolId != p.poolId &&
          // Raw-template mode: a binding to a user pool survives
          // the switch, so it is not a change to promise. An
          // actual landed target already reflects survival.
          (actualTarget ||
              !(curById[p.id]!.poolId != null &&
                  !isBuiltinPoolId(curById[p.id]!.poolId!))))
        '「${p.name}」${poolName(current, curById[p.id]!.poolId)}'
            ' → ${poolName(target, p.poolId)}',
  ];
  if (bindingChanges.isNotEmpty) {
    lines.add('策略出口池变化：${bindingChanges.join('、')}');
  }
  if (current.finalDirect != target.finalDirect) {
    lines.add('兜底出口：${current.finalDirect ? '直连' : '代理'}'
        ' → ${target.finalDirect ? '直连' : '代理'}');
  } else if (!current.finalDirect &&
      current.finalPoolId != target.finalPoolId &&
      // Raw-template mode: a user-pool final exit is preserved.
      (actualTarget ||
          current.finalPoolId == null ||
          isBuiltinPoolId(current.finalPoolId!))) {
    lines.add('兜底出口池：${poolName(current, current.finalPoolId)}'
        ' → ${poolName(target, target.finalPoolId)}');
  }
  // Built-in scene switches preserve the user's DNS settings
  // (see EngineController._applySceneProfile), so raw-template
  // DNS differences are not changes the preview should promise.
  // An actual landed target already carries the kept DNS.
  if (actualTarget || !target.id.startsWith('preset-')) {
    if (current.dns.fakeIpEnabled != target.dns.fakeIpEnabled) {
      lines.add('FakeIP：${current.dns.fakeIpEnabled ? '开' : '关'}'
          ' → ${target.dns.fakeIpEnabled ? '开' : '关'}');
    }
    if (current.dns.strategy != target.dns.strategy) {
      lines.add('DNS 策略：${current.dns.strategy} → ${target.dns.strategy}');
    }
    if (current.dns.remoteServer != target.dns.remoteServer ||
        current.dns.directServer != target.dns.directServer) {
      lines.add('DNS 服务器：境外 ${target.dns.remoteServer} · '
          '国内 ${target.dns.directServer}');
    }
  }
  if (current.blockQuic != target.blockQuic) {
    lines.add('QUIC 拦截：${current.blockQuic ? '开' : '关'}'
        ' → ${target.blockQuic ? '开' : '关'}');
  }
  if (current.tunEnabled != target.tunEnabled) {
    lines.add('TUN 模式：${current.tunEnabled ? '开' : '关'}'
        ' → ${target.tunEnabled ? '开' : '关'}');
  }
  if (current.mixedPort != target.mixedPort) {
    lines.add('混合端口：${current.mixedPort} → ${target.mixedPort}');
  }
  if (current.clashApiEnabled != target.clashApiEnabled ||
      current.clashApiPort != target.clashApiPort) {
    lines.add('Clash API：${current.clashApiEnabled ? '开' : '关'}'
        '（${current.clashApiPort}）→ ${target.clashApiEnabled ? '开' : '关'}'
        '（${target.clashApiPort}）');
  }
  if (current.logLevel != target.logLevel) {
    lines.add('日志级别：${current.logLevel} → ${target.logLevel}');
  }
  Set<String> enabledSets(RoutingProfile p) => <String>{
        for (final RuleSetRef r in p.ruleSets)
          if (r.enabled) r.logicalTag,
      };
  final Set<String> curSets = enabledSets(current);
  final Set<String> tgtSets = enabledSets(target);
  final List<String> added = tgtSets.difference(curSets).toList()..sort();
  final List<String> removed = curSets.difference(tgtSets).toList()..sort();
  if (added.isNotEmpty) lines.add('启用规则集：${added.join('、')}');
  if (removed.isNotEmpty) lines.add('停用规则集：${removed.join('、')}');
  if (actualTarget) {
    final Set<String> curAll =
        current.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet();
    final Set<String> tgtAll =
        target.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet();
    final List<String> addedSets = tgtAll.difference(curAll).toList()..sort();
    final List<String> removedSets = curAll.difference(tgtAll).toList()..sort();
    if (addedSets.isNotEmpty) lines.add('新增规则集：${addedSets.join('、')}');
    if (removedSets.isNotEmpty) {
      lines.add('移除规则集：${removedSets.join('、')}');
    }
  }
  return lines;
}

/// Migrates a persisted profile from before the scene redesign.
///
/// Existing users keep their wiring: a known selectable preset
/// (the five built-ins plus 全功能模板， [selectablePresetProfiles])
/// only gains policies and rule-sets the new templates added
/// (appended disabled, so nothing starts matching or
/// downloading unasked), and profiles saved before [RoutingProfile
/// .blockQuic] existed keep it off (the JSON default). Unknown
/// `preset-*` ids — including the removed 流媒体 / 工作 / 游戏 /
/// 推荐方案 templates, which are deliberately not migrated —
/// fall back to the minimal scene instead of a wiring nothing
/// recognises (user pools / DNS survive that
/// fallback). User/imported profiles pass through untouched.
///
/// Purpose-pool migration: a known multi-pool scene saved when
/// every policy shared the single `pool-proxy` gains the purpose
/// pools. Inheritance is per pool and needs legacy evidence
/// ([legacyInheritedPurposePoolIds]): only a purpose pool whose
/// preset policy still binds `pool-proxy` inherits the old
/// pool's membership, exclusions and selector pick (and that
/// policy rebinds to it); a missing pool whose policy already
/// names it heals back as the template default instead of
/// copying the catch-all. A policy the user had bound to their
/// own pool keeps that binding, and a profile that already has
/// any purpose pool is treated as new-format (a deliberately
/// deleted purpose pool is not resurrected; only a pool an
/// enabled policy still references is healed back).
///
/// Residue cleanup: a known scene profile carrying built-in
/// purpose pools the scene does not preset (left behind by older
/// scene switches that carried customized pools into every
/// scene) has them removed from the live list — definitions
/// move to [RoutingProfile.preservedBuiltinPools] as clone
/// sources, pristine or customized alike (a hidden-from-home
/// flag on a pristine template is user state too). Pools an
/// enabled policy or the final exit still references, and
/// every user pool, stay.
RoutingProfile migrateLegacyProfile(RoutingProfile profile) {
  // Selectable, not just built-in: a persisted 全功能模板
  // (preset-full) must be recognised, not fall back to 极简.
  final RoutingProfile? fresh = selectablePresetById(profile.id);
  if (fresh == null) {
    if (profile.id.startsWith('preset-')) {
      final RoutingProfile minimal = minimalProfile();
      return minimal.copyWith(
        // User pools survive even this fallback; the old scene
        // wiring does not. Customized purpose pools are stashed,
        // not left in the minimal pool list.
        pools: <ExitPool>[
          ...minimal.pools,
          for (final ExitPool pool in profile.pools)
            if (pool.id != kFallbackPoolId && !isBuiltinPoolId(pool.id)) pool,
        ],
        // Templates exit the live list for the stash, pristine
        // or customized alike: they stay clone sources (and
        // home cards) without sitting in 极简's pool list.
        preservedBuiltinPools: <String, ExitPool>{
          ...profile.preservedBuiltinPools,
          for (final ExitPool pool in profile.pools)
            if (isBuiltinPoolId(pool.id) && pool.id != kFallbackPoolId)
              pool.id: pool,
        },
        preservedScenePools: profile.preservedScenePools,
        dns: profile.dns,
        rulesetSource: profile.rulesetSource,
        enabledRulesetSources: profile.enabledRulesetSources,
        customRulesetSources: profile.customRulesetSources,
      );
    }
    // A user/imported stock profile: wiring passes through,
    // but unreferenced preset templates still exit the live
    // list for the stash (referenced ones stay, labelled).
    return stashUnreferencedTemplatePools(profile);
  }
  final Set<String> havePolicies =
      profile.policies.map((FlowPolicy p) => p.id).toSet();
  final List<FlowPolicy> addedPolicies = fresh.policies
      .where((FlowPolicy p) => !havePolicies.contains(p.id))
      .map((FlowPolicy p) => p.copyWith(
            enabled: false,
            sourceTemplateId: profile.id,
            sourceModified: false,
          ))
      .toList();
  final Set<String> haveSets =
      profile.ruleSets.map((RuleSetRef r) => r.tag).toSet();
  final List<RuleSetRef> addedSets = fresh.ruleSets
      .where((RuleSetRef r) => !haveSets.contains(r.tag))
      .map((RuleSetRef r) => r.copyWith(enabled: false))
      .toList();

  // -- purpose pools -----------------------------------------------------
  final List<ExitPool> freshPurposePools =
      fresh.pools.where((ExitPool pool) => pool.id != kFallbackPoolId).toList();
  final Set<String> freshPoolIds =
      fresh.pools.map((ExitPool pool) => pool.id).toSet();
  final Set<String> havePools =
      profile.pools.map((ExitPool pool) => pool.id).toSet();
  // No purpose pool at all is only the shape of a legacy
  // wiring; which pools may inherit from the catch-all still
  // needs per-policy legacy evidence. Without it (policies
  // already name their purpose pools) the missing pools heal
  // as template defaults below.
  final bool noFreshPurposePool = freshPurposePools.isNotEmpty &&
      !freshPurposePools.any((ExitPool pool) => havePools.contains(pool.id));
  final Set<String> inheritPoolIds = noFreshPurposePool
      ? legacyInheritedPurposePoolIds(profile)
      : const <String>{};
  final ExitPool? oldFallback = profile.poolById(kFallbackPoolId);
  // Pools live wiring still needs even when the scene template
  // does not preset them: an enabled policy's pool / chain /
  // fallback (incl. a custom policy the user enabled in this
  // scene) and the final exit.
  final Set<String> liveReferenced = <String>{
    for (final FlowPolicy policy in profile.policies)
      if (policy.enabled)
        ...<String?>[policy.poolId, ...policy.hopPoolIds, policy.fallbackPoolId]
            .whereType<String>(),
    if (!profile.finalDirect && profile.finalPoolId != null)
      profile.finalPoolId!,
  };
  final List<ExitPool> addedPools = <ExitPool>[];
  if (noFreshPurposePool) {
    for (final ExitPool pool in freshPurposePools) {
      addedPools.add(profile.preservedBuiltinPools[pool.id] ??
          (oldFallback != null && inheritPoolIds.contains(pool.id)
              ? inheritPoolMembership(oldFallback, id: pool.id, name: pool.name)
              : pool));
    }
  } else {
    // Heal only pools an enabled policy still references (a
    // disabled policy's pool heals when the policy is enabled),
    // plus any stashed definition for a pool this scene presets;
    // an unreferenced missing purpose pool was deleted on purpose.
    for (final ExitPool pool in freshPurposePools) {
      if (havePools.contains(pool.id)) continue;
      final ExitPool? stashed = profile.preservedBuiltinPools[pool.id];
      if (stashed != null) {
        addedPools.add(stashed);
      } else if (liveReferenced.contains(pool.id)) {
        addedPools.add(pool);
      }
    }
  }
  // Prune residue: built-in pools this scene does not preset and
  // no live wiring references leave the pool list; definitions
  // are stashed as clone sources for the next scene that
  // presets them.
  final List<ExitPool> keptPools = <ExitPool>[];
  final Map<String, ExitPool> stash = <String, ExitPool>{
    ...profile.preservedBuiltinPools,
  };
  var pruned = false;
  for (final ExitPool pool in profile.pools) {
    if (isBuiltinPoolId(pool.id) &&
        !freshPoolIds.contains(pool.id) &&
        !liveReferenced.contains(pool.id)) {
      pruned = true;
      stash[pool.id] = pool;
      continue;
    }
    keptPools.add(pool);
  }
  final Set<String> livePoolIds = <String>{
    for (final ExitPool pool in <ExitPool>[...keptPools, ...addedPools])
      pool.id,
  };
  stash.removeWhere((String id, ExitPool pool) => livePoolIds.contains(id));
  final bool stashChanged =
      stash.length != profile.preservedBuiltinPools.length ||
          stash.entries.any((MapEntry<String, ExitPool> e) =>
              !identical(e.value, profile.preservedBuiltinPools[e.key]));
  var rebound = false;
  final List<FlowPolicy> policies = <FlowPolicy>[];
  for (final FlowPolicy policy in profile.policies) {
    final String? purposePoolId = presetPolicyPoolIds[policy.id];
    if (noFreshPurposePool &&
        policy.action.type == FlowActionType.route &&
        policy.poolId == kFallbackPoolId &&
        purposePoolId != null) {
      rebound = true;
      policies.add(policy.copyWith(poolId: purposePoolId));
    } else {
      policies.add(policy);
    }
  }
  if (addedPolicies.isEmpty &&
      addedSets.isEmpty &&
      addedPools.isEmpty &&
      !rebound &&
      !pruned &&
      !stashChanged) {
    return stashUnreferencedTemplatePools(profile);
  }
  // Purpose pools this scene presets were healed/added above
  // so legacy wiring keeps its definitions; templates no live
  // wiring references then exit the live list for the stash
  // (a policy still bound straight to a template keeps it
  // live until dedicated-pool migration clones it).
  return stashUnreferencedTemplatePools(profile.copyWith(
    policies: <FlowPolicy>[...policies, ...addedPolicies],
    pools: <ExitPool>[
      ...keptPools,
      for (final ExitPool pool in addedPools)
        pool.isTemplateSourced
            ? pool
            : pool.copyWith(
                sourceTemplateId: profile.id, sourceModified: false),
    ],
    ruleSets: <RuleSetRef>[...profile.ruleSets, ...addedSets],
    preservedBuiltinPools: stash,
  ));
}

// ---------------------------------------------------------------------------
// Template export / import codec
// ---------------------------------------------------------------------------

/// Builds the shareable template JSON for [profile].
///
/// The envelope is `{skylaneTemplate: 1, exportedAt, profile, nodes?}`
/// so the importer can tell a template bundle apart from a bare
/// RoutingProfile. Nodes are only included when [includeNodes] is
/// true — they carry server addresses and credentials, so the UI
/// defaults it off and warns before enabling. Local rule-set cache
/// paths are stripped: they are device-specific and meaningless (and
/// mildly identifying) on another install.
String buildTemplateExport(
  RoutingProfile profile, {
  List<ProxyNode> nodes = const <ProxyNode>[],
  bool includeNodes = false,
  DateTime? exportedAt,
}) {
  final RoutingProfile cleaned = profile.copyWith(
    ruleSets: profile.ruleSets
        .map((RuleSetRef r) => r.copyWith(clearCache: true))
        .toList(),
  );
  final Map<String, dynamic> envelope = <String, dynamic>{
    'skylaneTemplate': 1,
    'exportedAt': (exportedAt ?? DateTime.now()).toIso8601String(),
    'profile': cleaned.toJson(),
    if (includeNodes)
      'nodes': nodes
          .where((ProxyNode n) => !n.isInfoNode)
          .map((ProxyNode n) => n.toJson())
          .toList(),
  };
  return const JsonEncoder.withIndent('  ').convert(envelope);
}

/// One parsed template import: the routing profile plus any bundled
/// nodes (empty for template-only exports and bare profiles).
typedef TemplateImport = ({RoutingProfile profile, List<ProxyNode> nodes});

/// Parses template text produced by [buildTemplateExport], and also
/// accepts a bare RoutingProfile JSON (the pre-export import format).
/// Throws [FormatException] with a plain-Chinese reason otherwise.
TemplateImport parseTemplateExport(String text) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw const FormatException('不是有效的 JSON');
  }
  if (decoded is! Map) {
    throw const FormatException('不是 JSON 对象');
  }
  final Map<String, dynamic> root = decoded.cast<String, dynamic>();
  final Object? profileJson = root['profile'];
  final RoutingProfile profile;
  final List<ProxyNode> nodes = <ProxyNode>[];
  if (profileJson is Map) {
    profile = RoutingProfile.fromJson(profileJson.cast<String, dynamic>());
    final Object? rawNodes = root['nodes'];
    if (rawNodes is List) {
      for (final Object? entry in rawNodes) {
        if (entry is Map) {
          final ProxyNode node =
              ProxyNode.fromJson(entry.cast<String, dynamic>());
          if (node.server.isNotEmpty && node.port > 0 && !node.isInfoNode) {
            nodes.add(node);
          }
        }
      }
    }
  } else {
    profile = RoutingProfile.fromJson(root);
  }
  if (profile.policies.isEmpty) {
    throw const FormatException('模板不含策略');
  }
  // Template text is external input: rule-set refs must not
  // smuggle a local cache path from the exporting install.
  final RoutingProfile sanitized = profile.copyWith(
    ruleSets: profile.ruleSets.map(sanitizeImportedRulesetRef).toList(),
  );
  return (profile: sanitized, nodes: nodes);
}

// ---------------------------------------------------------------------------
// Three-way merge for subscription strategy updates
// ---------------------------------------------------------------------------

/// Outcome of [mergeImportedProfile]: the merged profile plus
/// human-readable notes for every place both sides changed the
/// same thing (the user's version won) so the update report can
/// say what was kept instead of silently overwriting edits.
typedef ImportedProfileMerge = ({RoutingProfile profile, List<String> notes});

bool _sameJson(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

/// Three-way merge of a subscription strategy update.
///
/// [base] is the profile as last imported (the snapshot taken at
/// import/update time), [current] is what the user has now
/// (possibly edited), [incoming] is the newly mapped profile.
/// Per pool / policy / rule-set (by id/tag) and per
/// scalar setting:
///  - only incoming changed  -> take incoming;
///  - only the user changed  -> keep the user's version
///    (including deletions and additions);
///  - both changed the same entry differently -> keep the
///    user's version and note the conflict;
///  - both made the same change -> that change.
/// Policy order follows incoming unless only the user reordered.
/// User-added entries keep their relative position as far as the
/// incoming order allows. This is deliberately entry-granular:
/// field-level merging inside one edited policy would invent
/// combinations neither side chose.
ImportedProfileMerge mergeImportedProfile({
  required RoutingProfile base,
  required RoutingProfile current,
  required RoutingProfile incoming,
}) {
  final List<String> notes = <String>[];
  // Stock entries saved before rule source marking: an id
  // the incoming subscription payload carries proves the
  // base/current entry came from that subscription, so
  // stamp it before diffing — otherwise the marker alone
  // would read as a user edit and win over provider
  // updates forever.
  final Map<String, String> policyEvidence = <String, String>{
    for (final FlowPolicy policy in incoming.policies)
      if (policy.isSubscriptionSourced) policy.id: policy.sourceSubscriptionId!,
  };
  final Map<String, String> poolEvidence = <String, String>{
    for (final ExitPool pool in incoming.pools)
      if (pool.isSubscriptionSourced) pool.id: pool.sourceSubscriptionId!,
  };
  base = backfillSubscriptionMarkers(
    base,
    policyEvidence: policyEvidence,
    poolEvidence: poolEvidence,
  );
  current = backfillSubscriptionMarkers(
    current,
    policyEvidence: policyEvidence,
    poolEvidence: poolEvidence,
  );

  List<T> mergeList<T>(
    List<T> baseList,
    List<T> currentList,
    List<T> incomingList,
    String Function(T) idOf,
    Object? Function(T) jsonOf,
    String label,
    String Function(T) nameOf,
  ) {
    final Map<String, T> baseById = <String, T>{
      for (final T e in baseList) idOf(e): e,
    };
    final Map<String, T> currentById = <String, T>{
      for (final T e in currentList) idOf(e): e,
    };
    final Set<String> incomingIds = <String>{
      for (final T e in incomingList) idOf(e),
    };
    final List<T> out = <T>[];
    for (final T inc in incomingList) {
      final String id = idOf(inc);
      final T? bas = baseById[id];
      final T? cur = currentById[id];
      if (bas == null) {
        // New from the provider (or user-added with a colliding
        // id): incoming wins only when the user has no such entry.
        if (cur != null && !_sameJson(jsonOf(cur), jsonOf(inc))) {
          notes.add('$label「${nameOf(cur)}」与订阅新增同名条目冲突，已保留你的版本');
          out.add(cur);
        } else {
          out.add(inc);
        }
        continue;
      }
      if (cur == null) {
        // User deleted it. Stay deleted unless the provider also
        // changed it, in which case deletion still wins (the user
        // said no) but the change is reported.
        if (!_sameJson(jsonOf(bas), jsonOf(inc))) {
          notes.add('订阅更新了你已删除的$label「${nameOf(inc)}」，仍保持删除');
        }
        continue;
      }
      final bool userChanged = !_sameJson(jsonOf(cur), jsonOf(bas));
      final bool providerChanged = !_sameJson(jsonOf(inc), jsonOf(bas));
      if (!userChanged) {
        out.add(inc);
      } else if (!providerChanged || _sameJson(jsonOf(cur), jsonOf(inc))) {
        out.add(cur);
      } else {
        notes.add('$label「${nameOf(cur)}」你和订阅都改过，已保留你的版本');
        out.add(cur);
      }
    }
    // Entries the provider dropped: keep only user edits/additions.
    for (int i = 0; i < currentList.length; i++) {
      final T cur = currentList[i];
      final String id = idOf(cur);
      if (incomingIds.contains(id)) continue;
      final T? bas = baseById[id];
      if (bas != null && _sameJson(jsonOf(cur), jsonOf(bas))) {
        continue; // provider removed an untouched entry
      }
      if (bas != null) {
        notes.add('订阅移除了$label「${nameOf(cur)}」，但你改过它，已保留你的版本');
      }
      // User-added (or kept) entry: restore near its old position.
      final int at = i.clamp(0, out.length);
      out.insert(at, cur);
    }
    return out;
  }

  final List<ExitPool> pools = mergeList<ExitPool>(
    base.pools,
    current.pools,
    incoming.pools,
    (ExitPool p) => p.id,
    (ExitPool p) => p.toJson(),
    '出口池',
    (ExitPool p) => p.name,
  );
  List<FlowPolicy> policies = mergeList<FlowPolicy>(
    base.policies,
    current.policies,
    incoming.policies,
    (FlowPolicy p) => p.id,
    (FlowPolicy p) => p.toJson(),
    '策略',
    (FlowPolicy p) => p.name,
  );
  // Order: if only the user reordered (incoming order == base
  // order for the surviving ids), honour the user's order.
  List<String> orderOf(List<FlowPolicy> ps, Set<String> keep) => <String>[
        for (final FlowPolicy p in ps)
          if (keep.contains(p.id)) p.id,
      ];
  final Set<String> surviving = <String>{
    for (final FlowPolicy p in policies) p.id,
  };
  final List<String> baseOrder = orderOf(base.policies, surviving);
  final List<String> incomingOrder = orderOf(incoming.policies, surviving);
  final List<String> currentOrder = orderOf(current.policies, surviving);
  if (_sameJson(baseOrder, incomingOrder) &&
      !_sameJson(baseOrder, currentOrder) &&
      currentOrder.length == surviving.length) {
    final Map<String, FlowPolicy> byId = <String, FlowPolicy>{
      for (final FlowPolicy p in policies) p.id: p,
    };
    policies = <FlowPolicy>[
      for (final String id in currentOrder) byId[id]!,
    ];
  } else if (!_sameJson(baseOrder, incomingOrder) &&
      !_sameJson(baseOrder, currentOrder) &&
      !_sameJson(incomingOrder, currentOrder)) {
    notes.add('策略顺序你和订阅都改过，已按订阅的新顺序');
  }

  final List<RuleSetRef> ruleSets = mergeList<RuleSetRef>(
    base.ruleSets,
    current.ruleSets,
    incoming.ruleSets,
    (RuleSetRef r) => r.tag,
    (RuleSetRef r) => r.toJson(),
    '规则集',
    (RuleSetRef r) => r.displayName ?? r.tag,
  );
  T scalar<T>(T bas, T cur, T inc, String label) {
    if (_sameJson(cur, bas)) return inc;
    if (_sameJson(inc, bas) || _sameJson(cur, inc)) return cur;
    notes.add('$label你和订阅都改过，已保留你的设置');
    return cur;
  }

  // Built directly (not copyWith) so a scalar the user cleared
  // to null stays cleared.
  final RoutingProfile merged = RoutingProfile(
    id: incoming.id,
    name: incoming.name,
    description: scalar(
        base.description, current.description, incoming.description, '方案说明'),
    policies: policies,
    pools: pools,
    ruleSets: ruleSets,
    dns: DnsSettings.fromJson(scalar<Map<String, dynamic>>(
      base.dns.toJson(),
      current.dns.toJson(),
      incoming.dns.toJson(),
      'DNS 设置',
    )),
    finalPoolId: scalar(
        base.finalPoolId, current.finalPoolId, incoming.finalPoolId, '兜底出口池'),
    finalDirect: scalar(
        base.finalDirect, current.finalDirect, incoming.finalDirect, '兜底直连'),
    blockQuic: scalar(
        base.blockQuic, current.blockQuic, incoming.blockQuic, 'QUIC 拦截'),
    tunEnabled: scalar(
        base.tunEnabled, current.tunEnabled, incoming.tunEnabled, 'TUN 开关'),
    mixedPort:
        scalar(base.mixedPort, current.mixedPort, incoming.mixedPort, '混合端口'),
    clashApiEnabled: incoming.clashApiEnabled,
    clashApiPort: incoming.clashApiPort,
    logLevel:
        scalar(base.logLevel, current.logLevel, incoming.logLevel, '日志级别'),
    rulesetSource: current.rulesetSource,
    enabledRulesetSources: current.enabledRulesetSources,
    customRulesetSources: current.customRulesetSources,
    // User wiring stashes are local state, never provider data.
    preservedPolicyBindings: current.preservedPolicyBindings,
    preservedFinalPoolId: current.preservedFinalPoolId,
    preservedBuiltinPools: current.preservedBuiltinPools,
    preservedScenePools: current.preservedScenePools,
    preservedSubscriptionPolicies: current.preservedSubscriptionPolicies,
    preservedSubscriptionPools: current.preservedSubscriptionPools,
  );
  return (profile: merged, notes: notes);
}
