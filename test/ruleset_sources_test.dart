import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_sources.dart';
import 'package:skylane/core/ruleset_updater.dart';
import 'temp_dir_cleanup.dart';

void main() {
  group('ruleset sources', () {
    test('mapping per source', () {
      expect(
        rulesetUrlFor(RulesetSource.sagernet, 'geosite-openai'),
        contains('sing-geosite/rule-set/geosite-openai.srs'),
      );
      expect(
        rulesetUrlFor(RulesetSource.metacubex, 'geosite-openai'),
        contains('meta-rules-dat/sing/geo/geosite/openai.srs'),
      );
      expect(
        rulesetUrlFor(RulesetSource.metacubex, 'geoip-cn'),
        contains('sing/geo/geoip/cn.srs'),
      );
      expect(
        rulesetUrlFor(RulesetSource.dustinwin, 'geosite-category-ads-all'),
        contains('sing-box-ruleset/ads.srs'),
      );
      expect(
        rulesetUrlFor(RulesetSource.dustinwin, 'geoip-cn'),
        contains('sing-box-ruleset/cnip.srs'),
      );
      // DustinWin does not publish these: unsupported, not a 404 URL.
      expect(
          rulesetUrlFor(RulesetSource.dustinwin, 'geosite-telegram'), isNull);
      expect(rulesetUrlFor(RulesetSource.dustinwin, 'geosite-google'), isNull);
      expect(
        rulesetUrlFor(
          RulesetSource.custom,
          'geosite-cn',
          customTemplate: 'https://example.com/{tag}-{category}.srs',
        ),
        'https://example.com/geosite-cn-cn.srs',
      );
    });

    test('preset categories all map on sagernet and metacubex', () {
      for (final ref in recommendedProfile().ruleSets) {
        expect(sourceSupports(RulesetSource.sagernet, ref.tag), isTrue,
            reason: ref.tag);
        expect(sourceSupports(RulesetSource.metacubex, ref.tag), isTrue,
            reason: ref.tag);
      }
    });

    test('mirror candidates', () {
      final url = geositeUrl('cn');
      final candidates = mirrorCandidatesFor(url);
      expect(candidates.first, url);
      expect(candidates[1], contains('cdn.statically.io'));
      expect(candidates[2], contains('fastly.jsdelivr.net'));
      expect(candidates[2],
          contains('SagerNet/sing-geosite@rule-set/geosite-cn.srs'));
      expect(candidates[3], contains('gcore.jsdelivr.net'));
      expect(candidates[4], contains('gh-proxy.com'));
      expect(candidates[5], contains('gh-proxy.org'));
      expect(mirrorUrlFor(url), candidates[1]);
      expect(mirrorCandidatesFor('https://example.com/x.srs'),
          <String>['https://example.com/x.srs']);
    });

    test('download falls back to mirror and records source/size', () async {
      final bad = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final good = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await bad.close(force: true);
        await good.close(force: true);
      });
      bad.listen((req) {
        req.response.statusCode = 503;
        req.response.close();
      });
      good.listen((req) {
        req.response.headers.set(HttpHeaders.etagHeader, '"v2"');
        if (req.method == 'GET') {
          req.response.add(<int>[
            83,
            82,
            83,
            1,
            120,
            156,
            99,
            100,
            248,
            207,
            0,
            0,
            2,
            6,
            1,
            1
          ]);
        }
        req.response.close();
      });
      final dir = await Directory.systemTemp.createTemp('skylane-rs-');
      addTearDown(() => dir.deleteTemp());
      final updater = HttpRulesetUpdater(
        directoryPath: dir.path,
        candidatesFor: (_) => <String>[
          'http://127.0.0.1:${bad.port}/geosite-cn.srs',
          'http://127.0.0.1:${good.port}/geosite-cn.srs',
        ],
      );
      final ref = RuleSetRef(
        tag: 'geosite-cn',
        url: 'http://127.0.0.1:${bad.port}/geosite-cn.srs',
      );
      final progress = <int>[];
      final results = await updater.updateAll(
        <RuleSetRef>[ref],
        force: true,
        onProgress: (done, total, tag) => progress.add(done),
      );
      expect(results.single.error, isNull);
      expect(results.single.ref.sizeBytes, 16);
      expect(results.single.ref.lastSource, '127.0.0.1');
      expect(progress, contains(1));
    });
  });

  group('custom rules + expanded presets compile', () {
    test('custom rules first, mirror url, proxy download detour', () {
      final profile = recommendedProfile().copyWith(
        customRules: const <CustomRule>[
          CustomRule(
            id: 'c1',
            value: '*.example.com',
            action: FlowActionType.direct,
          ),
          CustomRule(
            id: 'c2',
            value: '1.2.3.4',
            action: FlowActionType.reject,
          ),
        ],
      );
      final node = ProxyNode(
        id: 'n1',
        name: 'HK 01',
        protocol: ProxyProtocol.vless,
        server: 'hk.example.com',
        port: 443,
        uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
        region: 'HK',
      );
      final config = compileConfig(profile, <ProxyNode>[node]);
      final route = config['route'] as Map<String, dynamic>;
      final rules = (route['rules'] as List).cast<Map<String, dynamic>>();
      // sniff, auth_user probe rules, hijack-dns x2 (protocol +
      // port 53), DoT 853 reject, private, then custom rules.
      // Locate by predicate: probe-rule count varies with pools.
      final dot = rules.firstWhere(
        (r) => r['port'] is List && (r['port'] as List).contains(853),
      );
      expect(dot['action'], 'reject');
      final customDomain = rules.firstWhere(
        (r) => r['domain_suffix'] is List &&
            (r['domain_suffix'] as List).contains('example.com'),
      );
      expect(customDomain['outbound'], 'direct');
      final customIp = rules.firstWhere(
        (r) => r['ip_cidr'] is List &&
            (r['ip_cidr'] as List).contains('1.2.3.4/32'),
      );
      expect(customIp['action'], 'reject');
      // Custom rules still come after the DoT reject.
      expect(rules.indexOf(customDomain), greaterThan(rules.indexOf(dot)));
      final sets = (route['rule_set'] as List).cast<Map<String, dynamic>>();
      final cn = sets.firstWhere((s) => s['tag'] == 'geosite-cn');
      expect(cn['url'], contains('cdn.statically.io'));
      expect((cn['http_client'] as Map)['detour'], isNot('direct'));
      // Optional categories disabled by default: not declared.
      expect(sets.any((s) => s['tag'] == 'geosite-category-games'), isFalse);
      expect(jsonEncode(config), isNot(contains('geosite-steam')));
    });

    test('multi-source variants merge in compiled config', () {
      final base = recommendedProfile();
      final profile = base.copyWith(
        enabledRulesetSources: <String>[
          RulesetSource.sagernet,
          RulesetSource.metacubex,
          RulesetSource.loyalsoldier,
        ],
        ruleSets: <RuleSetRef>[
          ...base.ruleSets,
          const RuleSetRef(
            tag: 'geosite-cn@metacubex',
            url: 'https://raw.githubusercontent.com/MetaCubeX/'
                'meta-rules-dat/sing/geo/geosite/cn.srs',
            sourceId: RulesetSource.metacubex,
          ),
          const RuleSetRef(
            tag: 'geoip-cn@loyalsoldier',
            url: 'https://raw.githubusercontent.com/Loyalsoldier/'
                'geoip/release/srs/cn.srs',
            sourceId: RulesetSource.loyalsoldier,
          ),
        ],
      );
      final config = compileConfig(profile, const <ProxyNode>[]);
      final route = config['route'] as Map<String, dynamic>;
      final rules = (route['rules'] as List).cast<Map<String, dynamic>>();
      final cnRule = rules.firstWhere(
        (r) => (r['rule_set'] as List? ?? const []).contains('geosite-cn'),
      );
      expect(cnRule['rule_set'], contains('geosite-cn@metacubex'));
      expect(cnRule['rule_set'], contains('geoip-cn@loyalsoldier'));
    });

    test('source toggle selects/cancels all subordinate rules', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(recommendedProfile().copyWith(
        enabledRulesetSources: <String>[RulesetSource.sagernet],
        ruleSets: const <RuleSetRef>[
          RuleSetRef(tag: 'geosite-cn', url: 'https://x/cn.srs'),
          RuleSetRef(
            tag: 'geosite-openai',
            url: 'https://x/openai.srs',
            enabled: false,
          ),
          RuleSetRef(tag: 'geoip-cn', url: 'https://x/geoip-cn.srs'),
        ],
      ));
      // One category off: sagernet is partial (2/3).
      expect(engine.sourceSelection(RulesetSource.sagernet),
          (selected: 2, total: 3));

      // Turning a source on checks all of its subordinate rules,
      // including the category that was off.
      await engine.setRulesetSourceEnabled(
        RulesetSource.custom,
        true,
        customTemplate: 'http://127.0.0.1:1/{tag}.srs',
      );
      expect(engine.sourceSelection(RulesetSource.custom),
          (selected: 3, total: 3));
      expect(
        engine.profile.ruleSets
            .where((r) => r.sourceId == RulesetSource.custom)
            .every((r) => r.enabled),
        isTrue,
      );
      // The other source keeps its own partial state.
      expect(engine.sourceSelection(RulesetSource.sagernet),
          (selected: 2, total: 3));

      // Category-level adjustment puts both sources partial...
      engine.setRuleSetEnabled('geosite-cn', false);
      expect(engine.sourceSelection(RulesetSource.custom),
          (selected: 2, total: 3));
      // ...and tapping the partial source re-selects all of its own.
      await engine.setRulesetSourceEnabled(RulesetSource.custom, true);
      expect(engine.sourceSelection(RulesetSource.custom),
          (selected: 3, total: 3));
      expect(engine.sourceSelection(RulesetSource.sagernet),
          (selected: 1, total: 3));

      // Turning the source off sync-cancels its subordinate rules.
      await engine.setRulesetSourceEnabled(RulesetSource.custom, false);
      expect(engine.sourceSelection(RulesetSource.custom),
          (selected: 0, total: 3));
      expect(
        engine.profile.ruleSets
            .where((r) => r.sourceId == RulesetSource.custom && r.enabled),
        isEmpty,
      );

      // The last remaining source cannot be turned off.
      final message =
          await engine.setRulesetSourceEnabled(RulesetSource.sagernet, false);
      expect(message, contains('至少保留一个'));
      expect(engine.profile.enabledRulesetSources,
          <String>[RulesetSource.sagernet]);
    });

    test('switchRulesetSource is atomic single-select', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final engine = EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      engine.setProfile(recommendedProfile().copyWith(
        enabledRulesetSources: <String>[RulesetSource.sagernet],
        ruleSets: const <RuleSetRef>[
          RuleSetRef(tag: 'geosite-cn', url: 'https://x/cn.srs'),
          RuleSetRef(tag: 'geoip-cn', url: 'https://x/geoip-cn.srs'),
        ],
      ));
      await engine.switchRulesetSource(
        RulesetSource.custom,
        customTemplate: 'http://127.0.0.1:1/{tag}.srs',
      );
      // Exactly one source remains (old sequential disable hit the
      // at-least-one guard and left two enabled).
      expect(
          engine.profile.enabledRulesetSources, <String>[RulesetSource.custom]);
      expect(engine.sourceSelection(RulesetSource.custom),
          (selected: 2, total: 2));
      expect(
        engine.profile.ruleSets
            .where((r) => r.sourceId == RulesetSource.sagernet && r.enabled),
        isEmpty,
      );
    });

    test('profile json round-trips source and custom rules', () {
      final profile = recommendedProfile().copyWith(
        rulesetSource: RulesetSource.dustinwin,
        customRules: const <CustomRule>[
          CustomRule(id: 'c1', value: 'example.org'),
        ],
      );
      final back = RoutingProfile.fromJson(
        jsonDecode(jsonEncode(profile.toJson())) as Map<String, dynamic>,
      );
      expect(back.rulesetSource, RulesetSource.dustinwin);
      expect(back.customRules.single.value, 'example.org');
    });
  });
}
