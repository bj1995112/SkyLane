import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_recommendation.dart';
import 'package:skylane/data/app_store.dart';

FlowPolicy _policy(String id, List<String> tags, {bool enabled = true}) {
  return FlowPolicy(
    id: id,
    name: id,
    flowClass: FlowClass(id: 'class-$id', name: id, ruleSetTags: tags),
    action: const FlowAction.direct(),
    enabled: enabled,
  );
}

RuleSetRef _set(String tag, {bool enabled = true, bool pin = false}) {
  return RuleSetRef(
    tag: tag,
    url: 'https://example.com/$tag.srs',
    enabled: enabled,
    myRecommended: pin,
  );
}

void main() {
  group('one-tap recommended enable', () {
    test('derives from enabled policies plus my-recommended pins', () {
      final profile = RoutingProfile(
        id: 'scene-test',
        name: '测试场景',
        policies: <FlowPolicy>[
          _policy('cn', <String>['geosite-cn', 'geoip-cn']),
          _policy('ai', <String>['geosite-openai'], enabled: false),
        ],
        ruleSets: <RuleSetRef>[
          _set('geosite-cn', enabled: false),
          _set('geoip-cn'),
          _set('geosite-openai'),
          _set('custom-mine', enabled: false, pin: true),
          _set('geosite-youtube'),
        ],
      );
      final plan = planRecommendedEnable(profile);
      expect(plan.sceneName, '测试场景');
      expect(plan.toEnable, containsAll(<String>['geosite-cn', 'custom-mine']));
      expect(plan.toDisable,
          containsAll(<String>['geosite-openai', 'geosite-youtube']));
      expect(plan.alreadyEnabled, <String>['geoip-cn']);
      expect(plan.myRecommendedTags, <String>['custom-mine']);
      expect(plan.isNoop, isFalse);

      final applied = applyRecommendedEnable(profile);
      final enabled = <String>{
        for (final r in applied.ruleSets)
          if (r.enabled) r.logicalTag,
      };
      expect(enabled, <String>{'geosite-cn', 'geoip-cn', 'custom-mine'});
      expect(planRecommendedEnable(applied).isNoop, isTrue);
    });

    test('missing referenced sets are surfaced, not silent', () {
      final profile = RoutingProfile(
        id: 'scene-missing',
        name: '极简',
        policies: <FlowPolicy>[
          _policy('cn', <String>['geosite-cn', 'geoip-cn']),
        ],
        ruleSets: <RuleSetRef>[_set('geosite-cn')],
      );
      final plan = planRecommendedEnable(profile);
      expect(plan.missingTags, <String>['geoip-cn']);
      expect(plan.summary, contains('2 个规则集启用中'));
    });

    test('source variants toggle together at logical-tag level', () {
      final profile = RoutingProfile(
        id: 'scene-variants',
        name: '日常',
        policies: <FlowPolicy>[
          _policy('cn', <String>['geosite-cn']),
        ],
        ruleSets: <RuleSetRef>[
          _set('geosite-cn@sagernet', enabled: false),
          _set('geosite-cn@metacubex', enabled: false),
          _set('geosite-youtube@sagernet'),
        ],
      );
      final applied = applyRecommendedEnable(profile);
      expect(
        applied.ruleSets.where((r) => r.enabled).map((r) => r.tag),
        containsAll(<String>['geosite-cn@sagernet', 'geosite-cn@metacubex']),
      );
      expect(
        applied.ruleSets
            .firstWhere((r) => r.tag == 'geosite-youtube@sagernet')
            .enabled,
        isFalse,
      );
    });

    test('recommended preset is already in recommended state', () {
      final plan = planRecommendedEnable(recommendedProfile());
      expect(plan.toEnable, isEmpty);
      expect(plan.missingTags, isEmpty);
      // Optional categories ship disabled with disabled policies,
      // so nothing enabled is outside the recommended set either.
      expect(plan.toDisable, isEmpty);
      expect(plan.isNoop, isTrue);
    });
  });

  group('scene-switch ruleset diff', () {
    test('reports enable/disable/add/remove for the prompt', () {
      final from = RoutingProfile(
        id: 'a',
        name: '日常',
        ruleSets: <RuleSetRef>[
          _set('geosite-cn'),
          _set('geosite-youtube'),
          _set('custom-mine'),
        ],
      );
      final to = RoutingProfile(
        id: 'b',
        name: '极简',
        ruleSets: <RuleSetRef>[
          _set('geosite-cn'),
          _set('geosite-youtube', enabled: false),
          _set('geosite-category-ads-all'),
          _set('custom-mine'),
        ],
      );
      final diff = diffRuleSets(from, to);
      expect(diff.willDisable, <String>['geosite-youtube']);
      expect(diff.willAdd, <String>['geosite-category-ads-all']);
      expect(diff.willRemove, isEmpty);
      expect(diff.unchangedEnabled,
          containsAll(<String>['geosite-cn', 'custom-mine']));
      final text = diff.describe(from, to);
      expect(text, contains('规则集变化'));
      expect(text, contains('关闭 geosite-youtube'));
      expect(text, contains('新增 geosite-category-ads-all'));
    });

    test('identical profiles diff empty', () {
      final p = recommendedProfile();
      final diff = diffRuleSets(p, p);
      expect(diff.isEmpty, isTrue);
      expect(diff.describe(p, p), contains('无变化'));
    });
  });

  group('my-recommended pin persistence', () {
    test('round-trips through JSON, absent means unpinned', () {
      final pinned = _set('custom-mine', pin: true);
      expect(RuleSetRef.fromJson(pinned.toJson()).myRecommended, isTrue);
      final plain = _set('geosite-cn');
      expect(plain.toJson().containsKey('myRecommended'), isFalse);
      expect(RuleSetRef.fromJson(plain.toJson()).myRecommended, isFalse);
    });
  });

  group('update interval defaults', () {
    test('settings and per-set defaults are weekly', () {
      expect(AppSettings().rulesetAutoUpdateIntervalHours, 168);
      expect(
        AppSettings.fromJson(<String, dynamic>{})
            .rulesetAutoUpdateIntervalHours,
        168,
      );
      expect(const RuleSetRef(tag: 'geosite-cn').updateIntervalHours, 168);
      // A stored user choice is respected, not overwritten.
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'rulesetAutoUpdateIntervalHours': 24,
        }).rulesetAutoUpdateIntervalHours,
        24,
      );
    });
  });
}
