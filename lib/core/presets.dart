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

/// The shared "Proxy" exit pool: every imported node, auto-selected.
ExitPool proxyPool() => ExitPool(
      id: 'pool-proxy',
      name: 'Proxy',
      includeAll: true,
    );

FlowPolicy _policy({
  required String id,
  required String name,
  required FlowClass flowClass,
  FlowAction action = const FlowAction.route(),
  String? poolId = 'pool-proxy',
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

/// Recommended profile: AI / streaming / social / dev via proxy, CN and
/// private traffic direct, ads rejected, everything else via proxy.
///
/// Policy order matters (first match wins):
///   ads → private → CN direct → AI/streaming/social/dev/… →
///   (final: proxy)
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
      name: '谷歌服务',
      flowClass: FlowClass(
        id: 'class-google',
        name: 'Google',
        ruleSetTags: const ['geosite-google'],
      ),
    ),
    _policy(
      id: 'policy-communication',
      name: '通讯',
      flowClass: FlowClass(
        id: 'class-communication',
        name: '即时通讯',
        ruleSetTags: const ['geosite-category-communication'],
      ),
    ),
    _policy(
      id: 'policy-entertainment',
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
      id: 'policy-games',
      name: '游戏',
      enabled: false,
      flowClass: FlowClass(
        id: 'class-games',
        name: '游戏平台',
        ruleSetTags: const ['geosite-category-games', 'geosite-steam'],
      ),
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
    description: 'AI/流媒体/社交/开发走代理，国内与局域网直连，拦截广告，其余走代理。',
    policies: policies,
    pools: <ExitPool>[proxyPool()],
    ruleSets: ruleSets,
    finalPoolId: 'pool-proxy',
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
    finalPoolId: 'pool-proxy',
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

/// All built-in presets, recommended first, then the scenario
/// templates, then the two whole-traffic modes the dashboard mode
/// switch maps onto (global / direct keep their historical ids).
List<RoutingProfile> presetProfiles() => <RoutingProfile>[
      recommendedProfile(),
      ...scenarioProfiles(),
      globalProfile(),
      directProfile(),
    ];

/// Scenario template ids, in display order （日常 / 隐私 / 流媒体 / 工作）.
const List<String> scenarioPresetIds = <String>[
  'preset-daily',
  'preset-privacy',
  'preset-streaming',
  'preset-work',
];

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
}) {
  final RoutingProfile base = recommendedProfile();
  final List<FlowPolicy> policies = base.policies.map((FlowPolicy p) {
    if (enablePolicies.contains(p.id)) return p.copyWith(enabled: true);
    if (disablePolicies.contains(p.id)) return p.copyWith(enabled: false);
    return p;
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
    pools: base.pools,
    ruleSets: ruleSets,
    dns: base.dns,
    finalPoolId: base.finalPoolId,
    finalDirect: finalDirect ?? base.finalDirect,
    logLevel: logLevel ?? base.logLevel,
  );
}

/// The four scenario templates shown as horizontal cards. Each is a
/// genuinely different routing wiring, not a renamed copy:
///
///  - 日常： recommended + games / P2P-direct / Apple & Microsoft
///    direct switched on, catch-all via proxy.
///  - 隐私： no CN-direct carve-out at all — everything except the
///    LAN leaves through the proxy, ads/tracking rejected first,
///    quieter core logs.
///  - 流媒体： streaming claimed before the CN-direct rule (so
///    domestic CDNs of global platforms still exit abroad), games
///    on, and the catch-all goes direct so only the named
///    categories use the proxy.
///  - 工作： dev / AI / Google / mail claimed first, social,
///    streaming and entertainment policies off, Apple/Microsoft
///    direct, catch-all direct.
List<RoutingProfile> scenarioProfiles() => <RoutingProfile>[
      _deriveScenario(
        id: 'preset-daily',
        name: '日常',
        description: '均衡分流：常用海外服务走代理，国内与局域网直连，'
            '游戏与 P2P 直连，广告拦截，其余走代理。',
        enablePolicies: const <String>{
          'policy-games',
          'policy-p2p',
          'policy-apple',
          'policy-microsoft',
        },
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
      ),
      _deriveScenario(
        id: 'preset-streaming',
        name: '流媒体',
        description: '流媒体与游戏优先走代理（排在国内直连之前），'
            'AI/社交走代理，其余全部直连，省流量。',
        enablePolicies: const <String>{'policy-games'},
        policyOrder: const <String>[
          'policy-ads',
          'policy-streaming',
          'policy-games',
          'policy-private',
        ],
        finalDirect: true,
      ),
      _deriveScenario(
        id: 'preset-work',
        name: '工作',
        description: '开发/AI/谷歌/邮件走代理，社交、流媒体与娱乐关闭，'
            '苹果与微软服务直连，其余直连。',
        enablePolicies: const <String>{
          'policy-apple',
          'policy-microsoft',
        },
        disablePolicies: const <String>{
          'policy-social',
          'policy-streaming',
          'policy-entertainment',
        },
        policyOrder: const <String>[
          'policy-ads',
          'policy-dev',
          'policy-ai',
          'policy-google',
          'policy-mail',
          'policy-private',
        ],
        finalDirect: true,
      ),
    ];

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
  return (profile: profile, nodes: nodes);
}
