/// Scene template redesign: minimal default, six scenes, preview
/// diff, QUIC guard placement, legacy migration, user scenes.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'temp_dir_cleanup.dart';

ProxyNode _node() => ProxyNode(
      id: 'n1',
      name: 'HK 01',
      protocol: ProxyProtocol.vless,
      server: 'hk.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

List<Map<String, dynamic>> _rules(RoutingProfile p) {
  final Map<String, dynamic> config = compileConfig(p, <ProxyNode>[_node()]);
  final Map<String, dynamic> route =
      (config['route'] as Map).cast<String, dynamic>();
  return (route['rules'] as List)
      .whereType<Map>()
      .map((Map e) => e.cast<String, dynamic>())
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('minimal scene', () {
    test('is the default and references only three rule-sets', () {
      final RoutingProfile minimal = defaultProfile();
      expect(minimal.id, 'preset-minimal');
      expect(scenarioProfiles().first.id, 'preset-minimal');
      expect(
        minimal.ruleSets.map((RuleSetRef r) => r.logicalTag).toSet(),
        <String>{'geosite-category-ads-all', 'geosite-cn', 'geoip-cn'},
      );
      expect(
        minimal.policies.map((FlowPolicy p) => p.id).toList(),
        <String>['policy-private', 'policy-ads', 'policy-cn'],
      );
      expect(minimal.finalDirect, isFalse);
      expect(minimal.blockQuic, isTrue);
    });

    test('compiler order: private, custom, ads, CN, QUIC, final proxy', () {
      final RoutingProfile profile = minimalProfile().copyWith(
        customRules: <CustomRule>[
          CustomRule(
            id: 'c1',
            value: 'example.org',
            action: FlowActionType.direct,
          ),
        ],
      );
      final List<Map<String, dynamic>> rules = _rules(profile);
      int indexOf(bool Function(Map<String, dynamic>) test) =>
          rules.indexWhere(test);
      final int privateAt =
          indexOf((Map<String, dynamic> r) => r['ip_is_private'] == true);
      final int customAt = indexOf((Map<String, dynamic> r) =>
          (r['domain_suffix'] as List?)?.contains('example.org') == true);
      final int adsAt = indexOf((Map<String, dynamic> r) =>
          (r['rule_set'] as List?)?.contains('geosite-category-ads-all') ==
          true);
      final int cnAt = indexOf((Map<String, dynamic> r) =>
          (r['rule_set'] as List?)?.contains('geosite-cn') == true);
      final int quicAt = indexOf((Map<String, dynamic> r) =>
          (r['protocol'] as List?)?.contains('quic') == true &&
          r['action'] == 'reject');
      expect(privateAt, greaterThanOrEqualTo(0));
      expect(customAt, greaterThan(privateAt));
      expect(adsAt, greaterThan(customAt));
      expect(cnAt, greaterThan(adsAt));
      expect(quicAt, greaterThan(cnAt));
    });

    test('QUIC guard off emits no quic reject (game scene)', () {
      final RoutingProfile game = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-game');
      expect(game.blockQuic, isFalse);
      expect(
        _rules(game).any((Map<String, dynamic> r) =>
            (r['protocol'] as List?)?.contains('quic') == true),
        isFalse,
      );
      final FlowPolicy games =
          game.policies.firstWhere((FlowPolicy p) => p.id == 'policy-games');
      expect(games.enabled, isTrue);
      expect(games.selectorType, SelectorType.smart);
      expect(game.policies.first.id, 'policy-ads');
      expect(game.policies[1].id, 'policy-games');
    });
  });

  group('preview diff', () {
    test('minimal -> privacy reports policy, QUIC and set changes', () {
      final RoutingProfile privacy = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-privacy');
      final List<String> diff = profileDiffLines(minimalProfile(), privacy);
      expect(diff.any((String l) => l.contains('关闭策略「国内直连」')), isTrue);
      expect(diff.any((String l) => l.contains('停用规则集')), isTrue);
      expect(profileDiffLines(minimalProfile(), minimalProfile()), isEmpty);
    });

    test('final exit and QUIC changes are reported', () {
      final RoutingProfile streaming = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-streaming');
      final List<String> diff = profileDiffLines(minimalProfile(), streaming);
      expect(diff.any((String l) => l.contains('兜底出口')), isTrue);
      final List<String> quicDiff = profileDiffLines(
        minimalProfile(),
        minimalProfile().copyWith(blockQuic: false),
      );
      expect(quicDiff.single, contains('QUIC 拦截'));
    });
  });

  group('legacy migration', () {
    test('unknown preset id falls back to minimal, custom rules kept', () {
      final RoutingProfile old = recommendedProfile().copyWith(
        id: 'preset-removed-old',
        customRules: <CustomRule>[
          CustomRule(
            id: 'c1',
            value: 'example.org',
            action: FlowActionType.direct,
          ),
        ],
      );
      final RoutingProfile migrated = migrateLegacyProfile(old);
      expect(migrated.id, 'preset-minimal');
      expect(migrated.customRules.single.value, 'example.org');
    });

    test('known scene gains missing policies disabled, wiring kept', () {
      final RoutingProfile daily = scenarioProfiles()
          .firstWhere((RoutingProfile p) => p.id == 'preset-daily');
      final RoutingProfile stripped = daily.copyWith(
        policies: daily.policies
            .where((FlowPolicy p) => p.id != 'policy-games')
            .toList(),
      );
      final RoutingProfile migrated = migrateLegacyProfile(stripped);
      final FlowPolicy games = migrated.policies
          .firstWhere((FlowPolicy p) => p.id == 'policy-games');
      expect(games.enabled, isFalse);
      // Untouched user profile passes through.
      final RoutingProfile user = daily.copyWith(id: 'user-scene-1');
      expect(migrateLegacyProfile(user).policies.length, user.policies.length);
    });

    test('blockQuic round-trips and defaults off for old JSON', () {
      final Map<String, dynamic> json = minimalProfile().toJson();
      expect(RoutingProfile.fromJson(json).blockQuic, isTrue);
      json.remove('blockQuic');
      expect(RoutingProfile.fromJson(json).blockQuic, isFalse);
    });
  });

  group('user scenes', () {
    test('save, apply and delete through engine + store', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane_scene_test');
      addTearDown(() => dir.deleteTemp());
      final AppController app = AppController(store: AppStore(directory: dir));
      await app.load();
      final EngineController engine = EngineController(app: app);
      expect(engine.profile.id, 'preset-minimal');
      final RoutingProfile? saved = engine.saveCurrentAsScenario('出差');
      expect(saved, isNotNull);
      expect(engine.userScenarios.single.name, '出差');
      // Persisted in the stored state document.
      expect(app.state.userScenarios.single.id, saved!.id);
      final StoredState roundTrip = StoredState.fromJson(app.state.toJson());
      expect(roundTrip.userScenarios.single.name, '出差');

      engine.selectPreset('preset-privacy');
      expect(engine.profile.id, 'preset-privacy');
      engine.applyUserScenario(saved);
      expect(engine.profile.id, saved.id);
      expect(engine.hasSnapshot, isTrue);
      engine.rollbackSnapshot();
      expect(engine.profile.id, 'preset-privacy');

      engine.deleteUserScenario(saved.id);
      expect(engine.userScenarios, isEmpty);
      engine.dispose();
      app.dispose();
    });

    test('selectPreset applies user scenes and reports honestly',
        () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('skylane_scene_test2');
      addTearDown(() => dir.deleteTemp());
      final AppController app = AppController(store: AppStore(directory: dir));
      await app.load();
      final EngineController engine = EngineController(app: app);
      final RoutingProfile saved = engine.saveCurrentAsScenario('家里')!;
      engine.selectPreset('preset-privacy');
      expect(engine.profile.id, 'preset-privacy');
      // Dashboard chips pass user-scene ids through selectPreset:
      // it must apply immediately, not silently no-op.
      expect(engine.selectPreset(saved.id), isTrue);
      expect(engine.profile.id, saved.id);
      expect(app.state.activeProfile?.id, saved.id);
      // Unknown id: no change, honest false.
      expect(engine.selectPreset('user-scene-missing'), isFalse);
      expect(engine.profile.id, saved.id);
      // Re-selecting the current scene after an in-place edit
      // re-applies it (reset), instead of being swallowed.
      engine.applyProfile(
          engine.profile.copyWith(blockQuic: !engine.profile.blockQuic));
      final bool editedQuic = engine.profile.blockQuic;
      expect(engine.selectPreset(saved.id), isTrue);
      expect(engine.profile.blockQuic, isNot(editedQuic));
      engine.dispose();
      app.dispose();
    });
  });
}
