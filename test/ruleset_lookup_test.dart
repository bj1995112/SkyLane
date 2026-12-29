// 规则集速查：并入匹配模拟，纯本地缓存判定。
// Categories: enabled hit / disabled-but-matching / unknown
// (cache missing) / miss, with policy references.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/ruleset_match.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/pages/strategy_page.dart';

import 'temp_dir_cleanup.dart';

Future<File> _sourceSet(Directory dir, String name, Object rules) async {
  final File f = File('${dir.path}/$name.json');
  await f.writeAsString(jsonEncode(<String, dynamic>{
    'version': 3,
    'rules': rules,
  }));
  return f;
}

Future<RoutingProfile> _profile(Directory dir) async {
  final File ads = await _sourceSet(dir, 'ads', <Map<String, dynamic>>[
    <String, dynamic>{
      'domain_suffix': <String>['ads.example.com'],
    },
  ]);
  final File cn = await _sourceSet(dir, 'cn', <Map<String, dynamic>>[
    <String, dynamic>{
      'domain_suffix': <String>['example.com'],
    },
  ]);
  final File geo = await _sourceSet(dir, 'geo', <Map<String, dynamic>>[
    <String, dynamic>{
      'ip_cidr': <String>['203.0.113.0/24'],
    },
  ]);
  final File miss = await _sourceSet(dir, 'miss', <Map<String, dynamic>>[
    <String, dynamic>{
      'domain_suffix': <String>['other.example.org'],
    },
  ]);
  return RoutingProfile(
    id: 'lookup-test',
    name: 'lookup-test',
    customRulesetSources: <CustomRulesetSource>[
      CustomRulesetSource(
        id: 'custom:my-source',
        name: '我的来源',
        urlTemplate: 'https://example.com/{tag}.srs',
      ),
    ],
    ruleSets: <RuleSetRef>[
      RuleSetRef(
        tag: 'geosite-category-ads-all',
        path: ads.path,
        format: 'source',
        displayName: '广告集',
      ),
      RuleSetRef(
        tag: 'geosite-cn',
        path: cn.path,
        format: 'source',
        enabled: false,
        sourceId: 'custom:my-source',
      ),
      RuleSetRef(tag: 'geoip-cn', path: geo.path, format: 'source'),
      const RuleSetRef(tag: 'geosite-openai'),
      RuleSetRef(
        tag: 'geosite-youtube',
        path: miss.path,
        format: 'source',
      ),
    ],
    policies: <FlowPolicy>[
      FlowPolicy(
        id: 'p-ads',
        name: '广告拦截',
        flowClass: FlowClass(
          id: 'c-ads',
          name: '广告',
          ruleSetTags: const <String>['geosite-category-ads-all'],
        ),
        action: const FlowAction.reject(),
      ),
      FlowPolicy(
        id: 'p-cn',
        name: '国内直连',
        flowClass: FlowClass(
          id: 'c-cn',
          name: '国内',
          ruleSetTags: const <String>['geosite-cn', 'geoip-cn'],
        ),
        action: const FlowAction.direct(),
        enabled: false,
      ),
    ],
  );
}

RulesetLookupEntry _entry(RulesetLookupResult r, String tag) =>
    r.entries.singleWhere((RulesetLookupEntry e) => e.ref.tag == tag);

void main() {
  test('domain lookup: enabled/disabled/unknown/miss + references', () async {
    final Directory dir = await Directory.systemTemp.createTemp('lookup_test');
    addTearDown(() => dir.deleteTemp());
    final RoutingProfile profile = await _profile(dir);

    final RulesetLookupResult result = await lookupRulesetsForInput(
      profile,
      const SimInput(
        domain: 'www.ads.example.com',
        resolvedIps: <String>['203.0.113.9'],
      ),
    );

    final RulesetLookupEntry ads = _entry(result, 'geosite-category-ads-all');
    expect(ads.category, RulesetLookupCategory.enabledHit);
    expect(ads.displayName, '广告集');
    expect(ads.sourceLabel, 'SagerNet 官方');
    expect(ads.detail, contains('ads.example.com'));
    expect(ads.references.single.policyName, '广告拦截');
    expect(ads.references.single.actionLabel, '拦截');
    expect(ads.references.single.policyEnabled, isTrue);

    final RulesetLookupEntry cn = _entry(result, 'geosite-cn');
    expect(cn.category, RulesetLookupCategory.disabledHit);
    expect(cn.ref.enabled, isFalse);
    expect(cn.sourceLabel, '我的来源');
    expect(cn.references.single.policyName, '国内直连');
    expect(cn.references.single.policyEnabled, isFalse);

    // Resolved IP judged against the geoip set, same口径 as the
    // simulator's compiled rule_set rules.
    expect(
        _entry(result, 'geoip-cn').category, RulesetLookupCategory.enabledHit);
    expect(_entry(result, 'geoip-cn').detail, contains('203.0.113.0/24'));

    final RulesetLookupEntry missing = _entry(result, 'geosite-openai');
    expect(missing.category, RulesetLookupCategory.unknown);
    expect(missing.detail, contains('尚未下载'));
    expect(missing.references, isEmpty);

    expect(
        _entry(result, 'geosite-youtube').category, RulesetLookupCategory.miss);

    // Sort: enabled hits first, then disabled, unknown, miss.
    expect(result.entries.first.category, RulesetLookupCategory.enabledHit);
    expect(result.entries.last.category, RulesetLookupCategory.miss);
    expect(result.countOf(RulesetLookupCategory.enabledHit), 2);
  });

  test('bare IP lookup: geoip hit, domain set honestly unknown', () async {
    final Directory dir = await Directory.systemTemp.createTemp('lookup_ip');
    addTearDown(() => dir.deleteTemp());
    final RoutingProfile profile = await _profile(dir);

    final RulesetLookupResult result = await lookupRulesetsForInput(
      profile,
      const SimInput(ip: '203.0.113.9'),
    );
    expect(
        _entry(result, 'geoip-cn').category, RulesetLookupCategory.enabledHit);
    // A bare IP cannot decide a domain set (sniffed domain
    // unknown) — never a guessed miss.
    expect(_entry(result, 'geosite-category-ads-all').verdict,
        RulesetVerdict.unknown);
  });

  test('unresolved domain: geoip set unknown, not miss', () async {
    final Directory dir = await Directory.systemTemp.createTemp('lookup_dns');
    addTearDown(() => dir.deleteTemp());
    final RoutingProfile profile = await _profile(dir);

    final RulesetLookupResult result = await lookupRulesetsForInput(
      profile,
      const SimInput(domain: 'www.ads.example.com'),
    );
    expect(_entry(result, 'geoip-cn').category, RulesetLookupCategory.unknown);
    expect(_entry(result, 'geosite-category-ads-all').category,
        RulesetLookupCategory.enabledHit);
  });

  testWidgets('simulator purpose copy visible, EN 320px 2x no overflow',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final EngineController engine = EngineController(app: AppController());
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: SkyL10n(
        language: SkyLanguage.english,
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 1600),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: StrategyPage(engine: engine, initialSubPage: '匹配模拟'),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Rule-set lookup:'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.textContaining('When to use it'));
    await tester.tap(find.textContaining('When to use it'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('What it does'), findsOneWidget);
    expect(find.textContaining('How to read results'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView).first, const Offset(0, -900));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });
}
