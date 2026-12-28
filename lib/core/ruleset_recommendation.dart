/// One-tap recommended rule-set enablement + scene-switch diff.
///
/// The recommended set for the current scene is derived, never
/// hard-coded per scene: every logical tag referenced by an
/// *enabled* policy of the active profile, plus every set the user
/// pinned into 「我的推荐」 ([RuleSetRef.myRecommended]). That keeps
/// the rule-set page, the flow classes and the scene templates in
/// agreement automatically — a new scene （极简 / 游戏 / …) only has
/// to wire its policies, and this layer follows.
///
/// Everything here is pure (profile in, plan/profile out) so the
/// scene-switch UI can ask for a diff *before* applying anything.
library;

import 'models.dart';

/// Display name for a logical tag within [profile]: the custom
/// display name when present, else the tag itself.
String ruleSetDisplayName(RoutingProfile profile, String logicalTag) {
  for (final RuleSetRef r in profile.ruleSets) {
    if (r.logicalTag == logicalTag &&
        r.displayName != null &&
        r.displayName!.trim().isNotEmpty) {
      return r.displayName!.trim();
    }
  }
  return logicalTag;
}

/// Logical tags the current scene wants enabled: referenced by an
/// enabled policy, or pinned into 「我的推荐」.
Set<String> recommendedRuleSetTags(RoutingProfile profile) {
  return <String>{
    for (final FlowPolicy p in profile.policies)
      if (p.enabled) ...p.flowClass.ruleSetTags,
    for (final RuleSetRef r in profile.ruleSets)
      if (r.myRecommended) r.logicalTag,
  };
}

/// What one-tap recommended enablement would change, computed
/// before anything is applied so the UI can show the diff on the
/// button card itself.
class RecommendedEnablePlan {
  const RecommendedEnablePlan({
    required this.sceneName,
    required this.recommendedTags,
    required this.toEnable,
    required this.toDisable,
    required this.alreadyEnabled,
    required this.missingTags,
    required this.myRecommendedTags,
  });

  /// Active profile / scene name the plan was derived from.
  final String sceneName;

  /// All logical tags that should end up enabled.
  final Set<String> recommendedTags;

  /// Present but currently disabled → will be switched on.
  final List<String> toEnable;

  /// Currently enabled but not recommended → will be switched off.
  final List<String> toDisable;

  /// Recommended and already enabled (no change).
  final List<String> alreadyEnabled;

  /// Recommended by an enabled policy but no such set exists in
  /// the profile (nothing to enable; surfaced so it is not silent).
  final List<String> missingTags;

  /// Subset of [recommendedTags] coming from 「我的推荐」 pins.
  final List<String> myRecommendedTags;

  bool get isNoop => toEnable.isEmpty && toDisable.isEmpty;

  /// One-line summary for the card / snackbar, e.g.
  /// 「将启用 3 个、关闭 5 个（推荐共 12 个，含我的推荐 2 个）」.
  String get summary {
    if (isNoop) {
      return '已是「$sceneName」推荐状态：${recommendedTags.length} 个规则集启用中'
          '${myRecommendedTags.isEmpty ? '' : '（含我的推荐 ${myRecommendedTags.length} 个）'}';
    }
    return '将启用 ${toEnable.length} 个、关闭 ${toDisable.length} 个'
        '（推荐共 ${recommendedTags.length} 个'
        '${myRecommendedTags.isEmpty ? '' : '，含我的推荐 ${myRecommendedTags.length} 个'}）';
  }
}

/// Computes the recommended-enable plan for [profile] without
/// mutating it. A logical tag counts as enabled when any source
/// variant is enabled (same convention as the rule-set list).
RecommendedEnablePlan planRecommendedEnable(RoutingProfile profile) {
  final Set<String> recommended = recommendedRuleSetTags(profile);
  final Map<String, bool> enabledByTag = <String, bool>{};
  for (final RuleSetRef r in profile.ruleSets) {
    enabledByTag[r.logicalTag] =
        (enabledByTag[r.logicalTag] ?? false) || r.enabled;
  }
  final List<String> toEnable = <String>[];
  final List<String> alreadyEnabled = <String>[];
  final List<String> missing = <String>[];
  for (final String tag in recommended) {
    final bool? enabled = enabledByTag[tag];
    if (enabled == null) {
      missing.add(tag);
    } else if (enabled) {
      alreadyEnabled.add(tag);
    } else {
      toEnable.add(tag);
    }
  }
  final List<String> toDisable = <String>[
    for (final MapEntry<String, bool> e in enabledByTag.entries)
      if (e.value && !recommended.contains(e.key)) e.key,
  ];
  int byName(String a, String b) =>
      ruleSetDisplayName(profile, a).compareTo(ruleSetDisplayName(profile, b));
  toEnable.sort(byName);
  toDisable.sort(byName);
  alreadyEnabled.sort(byName);
  missing.sort();
  return RecommendedEnablePlan(
    sceneName: profile.name,
    recommendedTags: recommended,
    toEnable: toEnable,
    toDisable: toDisable,
    alreadyEnabled: alreadyEnabled,
    missingTags: missing,
    myRecommendedTags: <String>{
      for (final RuleSetRef r in profile.ruleSets)
        if (r.myRecommended) r.logicalTag,
    }.toList()
      ..sort(byName),
  );
}

/// Returns a copy of [profile] with exactly the recommended sets
/// enabled (every source variant of a recommended logical tag on,
/// everything else off). Policies, pools and pins are untouched.
RoutingProfile applyRecommendedEnable(RoutingProfile profile) {
  final Set<String> recommended = recommendedRuleSetTags(profile);
  return profile.copyWith(
    ruleSets: profile.ruleSets
        .map((RuleSetRef r) =>
            r.copyWith(enabled: recommended.contains(r.logicalTag)))
        .toList(),
  );
}

/// Rule-set difference between two profiles, for the scene-switch
/// confirmation prompt. Compared at logical-tag level; a tag is
/// "enabled" when any variant is on. Custom single sets that only
/// exist on one side are reported as added/removed, never silently
/// dropped from the description.
class RulesetProfileDiff {
  const RulesetProfileDiff({
    required this.fromName,
    required this.toName,
    required this.willEnable,
    required this.willDisable,
    required this.willAdd,
    required this.willRemove,
    required this.unchangedEnabled,
  });

  final String fromName;
  final String toName;

  /// Present in both, off now → on after the switch.
  final List<String> willEnable;

  /// Present in both, on now → off after the switch.
  final List<String> willDisable;

  /// Only in the target profile (enabled there).
  final List<String> willAdd;

  /// Only in the current profile (enabled now, gone after).
  final List<String> willRemove;

  /// Enabled on both sides.
  final List<String> unchangedEnabled;

  bool get isEmpty =>
      willEnable.isEmpty &&
      willDisable.isEmpty &&
      willAdd.isEmpty &&
      willRemove.isEmpty;

  /// Human-readable prompt body for the scene-switch dialog, e.g.
  /// 「规则集变化：新启用 geosite-cn、geoip-cn；关闭 …；新增 …」.
  /// Names are display names resolved against whichever profile
  /// knows the set. Long lists are truncated with a count so the
  /// dialog stays readable.
  String describe(
    RoutingProfile from,
    RoutingProfile to, {
    int maxNamesPerGroup = 6,
  }) {
    if (isEmpty) return '规则集无变化（${unchangedEnabled.length} 个保持启用）';
    String names(List<String> tags) {
      final List<String> shown = tags
          .take(maxNamesPerGroup)
          .map((String t) => ruleSetDisplayName(to, t) == t
              ? ruleSetDisplayName(from, t)
              : ruleSetDisplayName(to, t))
          .toList();
      final int rest = tags.length - shown.length;
      return shown.join('、') + (rest > 0 ? ' 等 ${tags.length} 个' : '');
    }

    final List<String> parts = <String>[
      if (willEnable.isNotEmpty) '新启用 ${names(willEnable)}',
      if (willAdd.isNotEmpty) '新增 ${names(willAdd)}',
      if (willDisable.isNotEmpty) '关闭 ${names(willDisable)}',
      if (willRemove.isNotEmpty) '移除 ${names(willRemove)}',
    ];
    return '规则集变化：${parts.join('；')}'
        '（${unchangedEnabled.length} 个保持启用）';
  }
}

/// Diffs the enabled rule-sets of [from] against [to]. This is the
/// interface the scene-switch UI calls before confirming:
/// `engine.rulesetDiffForPreset(id).describe(current, target)`.
RulesetProfileDiff diffRuleSets(RoutingProfile from, RoutingProfile to) {
  Map<String, bool> enabledByTag(RoutingProfile p) {
    final Map<String, bool> map = <String, bool>{};
    for (final RuleSetRef r in p.ruleSets) {
      map[r.logicalTag] = (map[r.logicalTag] ?? false) || r.enabled;
    }
    return map;
  }

  final Map<String, bool> a = enabledByTag(from);
  final Map<String, bool> b = enabledByTag(to);
  final List<String> willEnable = <String>[];
  final List<String> willDisable = <String>[];
  final List<String> willAdd = <String>[];
  final List<String> willRemove = <String>[];
  final List<String> unchanged = <String>[];
  for (final String tag in <String>{...a.keys, ...b.keys}) {
    final bool? inFrom = a[tag];
    final bool? inTo = b[tag];
    if (inFrom != null && inTo != null) {
      if (!inFrom && inTo) willEnable.add(tag);
      if (inFrom && !inTo) willDisable.add(tag);
      if (inFrom && inTo) unchanged.add(tag);
    } else if (inTo != null) {
      if (inTo) willAdd.add(tag);
    } else if (inFrom != null && inFrom) {
      willRemove.add(tag);
    }
  }
  for (final List<String> list in <List<String>>[
    willEnable,
    willDisable,
    willAdd,
    willRemove,
    unchanged,
  ]) {
    list.sort();
  }
  return RulesetProfileDiff(
    fromName: from.name,
    toName: to.name,
    willEnable: willEnable,
    willDisable: willDisable,
    willAdd: willAdd,
    willRemove: willRemove,
    unchangedEnabled: unchanged,
  );
}
