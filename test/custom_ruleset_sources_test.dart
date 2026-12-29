// Custom rule-set source library: legacy migration, CRUD,
// single-select switching, transactional in-use template edit,
// delete-in-use ordering, scene/backup compatibility, and the
// source-picker UI (custom group + editor drawer preview).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_sources.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'temp_dir_cleanup.dart';

const List<int> _srs = <int>[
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
  1,
];

class _TempStore implements EngineStateStore {
  _TempStore(this.directoryPath);
  final String directoryPath;
  @override
  String get rulesetDirectory => '$directoryPath/rulesets';
  @override
  Future<Map<String, dynamic>?> load() async => null;
  @override
  Future<void> save(Map<String, dynamic> state) async {}
}

/// Rewrites (or blocks) non-loopback rule-set downloads so the
/// SagerNet switch inside delete-in-use is deterministic offline.
class _ExternalHttpOverrides extends HttpOverrides {
  _ExternalHttpOverrides({this.redirectPort});
  final int? redirectPort;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _ExternalHttpClient(super.createHttpClient(context), redirectPort);
}

class _ExternalHttpClient implements HttpClient {
  _ExternalHttpClient(this._real, this._redirectPort);
  final HttpClient _real;
  final int? _redirectPort;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (url.host == '127.0.0.1' || url.host == 'localhost') {
      return _real.openUrl(method, url);
    }
    final int? port = _redirectPort;
    if (port == null) {
      throw const SocketException('blocked in test');
    }
    return _real.openUrl(
      method,
      Uri.http('127.0.0.1:$port', url.path),
    );
  }

  @override
  void close({bool force = false}) => _real.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<HttpServer> _server({bool ok = true, void Function()? onRequest}) async {
  final HttpServer server =
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((HttpRequest req) async {
    onRequest?.call();
    try {
      if (!ok) {
        req.response.statusCode = HttpStatus.notFound;
      } else {
        req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
        if (req.method == 'GET') req.response.add(_srs);
      }
      await req.response.close();
    } catch (_) {
      // Client went away (lost a mirror race).
    }
  });
  return server;
}

String _template(HttpServer server, [String path = 'rules']) =>
    'http://127.0.0.1:${server.port}/$path/{tag}.srs';

RoutingProfile _profileWith({
  required List<CustomRulesetSource> sources,
  required String active,
  List<RuleSetRef>? ruleSets,
}) {
  return recommendedProfile().copyWith(
    customRulesetSources: sources,
    enabledRulesetSources: <String>[active],
    rulesetSource: active,
    ruleSets: ruleSets ??
        <RuleSetRef>[
          RuleSetRef(
            tag: active == RulesetSource.sagernet
                ? 'geosite-cn'
                : 'geosite-cn@$active',
            url: 'https://example.com/geosite-cn.srs',
            sourceId: active,
          ),
          RuleSetRef(
            tag: active == RulesetSource.sagernet
                ? 'geoip-cn'
                : 'geoip-cn@$active',
            url: 'https://example.com/geoip-cn.srs',
            sourceId: active,
          ),
        ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = null);

  group('model migration + validation', () {
    test('legacy customRulesetTemplate migrates to custom/自定义模板', () {
      final Map<String, dynamic> json = recommendedProfile().toJson()
        ..['rulesetSource'] = 'custom'
        ..['enabledRulesetSources'] = <String>['custom']
        ..['customRulesetTemplate'] = 'https://example.com/{tag}.srs'
        ..remove('customRulesetSources');
      final RoutingProfile profile = RoutingProfile.fromJson(json);
      expect(profile.customRulesetSources, hasLength(1));
      expect(profile.customRulesetSources.single.id, 'custom');
      expect(profile.customRulesetSources.single.name, '自定义模板');
      expect(profile.enabledRulesetSources, <String>['custom']);
      // Round-trip keeps the library and the legacy mirror.
      final Map<String, dynamic> out = profile.toJson();
      expect(out['customRulesetSources'], isA<List<dynamic>>());
      expect(out['customRulesetTemplate'], 'https://example.com/{tag}.srs');
      final RoutingProfile back = RoutingProfile.fromJson(
        jsonDecode(jsonEncode(out)) as Map<String, dynamic>,
      );
      expect(back.customRulesetSources.single.id, 'custom');
    });

    test('library wins over legacy mirror; dangling source heals', () {
      final RoutingProfile profile = RoutingProfile.fromJson(
        <String, dynamic>{
          'id': 'p1',
          'name': 'p',
          'rulesetSource': 'custom:abc',
          'enabledRulesetSources': <String>['custom:abc'],
          'customRulesetSources': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'custom:abc',
              'name': '镜像 A',
              'urlTemplate': 'https://a.example.com/{category}.srs',
            },
          ],
          // Mirror of the active source (downgrade hint): must not
          // resurrect a separate legacy `custom` entry.
          'customRulesetTemplate': 'https://a.example.com/{category}.srs',
        },
      );
      expect(profile.customRulesetSources, hasLength(1));
      expect(profile.customRulesetSources.single.name, '镜像 A');

      final RoutingProfile dangling = profile.copyWith(
        customRulesetSources: const <CustomRulesetSource>[],
      );
      expect(dangling.enabledRulesetSources, <String>['sagernet']);
      expect(dangling.rulesetSource, 'sagernet');
      expect(dangling.customRulesetTemplate, isNull);
    });

    test('template validation', () {
      expect(validateCustomRulesetTemplate('https://e.com/{tag}.srs'), isNull);
      expect(
          validateCustomRulesetTemplate('http://e.com/{category}.srs'), isNull);
      expect(validateCustomRulesetTemplate('https://e.com/x.srs'),
          contains('{tag}'));
      expect(validateCustomRulesetTemplate('ftp://e.com/{tag}.srs'),
          contains('http'));
      expect(
          validateCustomRulesetTemplate('https://e.com/{name}.srs'), isNotNull);
      expect(validateCustomRulesetTemplate(''), isNotNull);
      expect(
        expandCustomRulesetTemplate(
            'https://e.com/{tag}-{category}.srs', 'geoip-cn'),
        'https://e.com/geoip-cn-geoip-cn.srs',
      );
      expect(
        rulesetUrlFor('custom:xyz', 'geosite-cn',
            customTemplate: 'https://e.com/{category}.srs'),
        'https://e.com/cn.srs',
      );
      expect(customRulesetTemplateHost('https://e.com/{tag}.srs?token=secret'),
          'e.com');
    });
  });

  group('library CRUD + single-select', () {
    late Directory dir;
    late EngineController engine;
    late HttpServer good;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-custom-src-');
      engine = EngineController(store: _TempStore(dir.path));
      good = await _server();
    });
    tearDown(() async {
      engine.dispose();
      await good.close(force: true);
      await dir.deleteTemp();
    });

    test('add while in use, copy, rename, switch keeps single-select',
        () async {
      final CustomRulesetSource legacy = CustomRulesetSource(
        id: 'custom',
        name: '自定义模板',
        urlTemplate: _template(good, 'legacy'),
      );
      engine.setProfile(_profileWith(
        sources: <CustomRulesetSource>[legacy],
        active: 'custom',
      ));

      // Adding while a custom source is in use: no switch.
      final CustomRulesetSourceResult added =
          await engine.addCustomRulesetSource(
        name: '镜像 B',
        urlTemplate: _template(good, 'b'),
      );
      expect(added.ok, isTrue);
      expect(added.source!.id, startsWith('custom:'));
      expect(engine.activeRulesetSource, 'custom');
      expect(engine.customRulesetSources, hasLength(2));

      // Invalid templates are rejected without committing.
      final CustomRulesetSourceResult invalid =
          await engine.addCustomRulesetSource(
        name: '坏模板',
        urlTemplate: 'https://example.com/no-placeholder.srs',
      );
      expect(invalid.ok, isFalse);
      expect(engine.customRulesetSources, hasLength(2));

      // Copy gets a fresh stable id and a 副本 name, not selected.
      final CustomRulesetSourceResult copied =
          await engine.copyCustomRulesetSource(added.source!.id);
      expect(copied.ok, isTrue);
      expect(copied.source!.id, startsWith('custom:'));
      expect(copied.source!.id, isNot(added.source!.id));
      expect(copied.source!.name, '镜像 B 副本');
      expect(engine.activeRulesetSource, 'custom');

      // Rename in use: id/tag suffix unchanged.
      final CustomRulesetSourceResult renamed =
          await engine.updateCustomRulesetSource(
        'custom',
        name: '我的旧模板',
        urlTemplate: legacy.urlTemplate,
      );
      expect(renamed.ok, isTrue);
      expect(engine.profile.ruleSets.first.tag, 'geosite-cn@custom');

      // Switch to the new entry: exactly one source, tag suffix is
      // the stable id (not the name), library retained.
      await engine.switchRulesetSource(added.source!.id);
      expect(engine.profile.enabledRulesetSources, <String>[added.source!.id]);
      expect(
        engine.profile.ruleSets.map((RuleSetRef r) => r.tag),
        contains('geosite-cn@${added.source!.id}'),
      );
      expect(engine.customRulesetSources, hasLength(3));
      expect(engine.sourceSelection(added.source!.id), (selected: 2, total: 2));

      // Refresh of an unused entry validates without switching.
      final CustomRulesetSourceResult refreshed =
          await engine.refreshCustomRulesetSource('custom');
      expect(refreshed.ok, isTrue);
      expect(engine.activeRulesetSource, added.source!.id);

      // Delete unused entry.
      final CustomRulesetSourceResult deleted =
          await engine.deleteCustomRulesetSource(copied.source!.id);
      expect(deleted.ok, isTrue);
      expect(engine.customRulesetSources, hasLength(2));
    });
  });

  group('in-use template edit transaction', () {
    late Directory dir;
    late EngineController engine;
    late HttpServer good;
    late HttpServer bad;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-custom-tx-');
      engine = EngineController(store: _TempStore(dir.path));
      good = await _server();
      bad = await _server(ok: false);
    });
    tearDown(() async {
      engine.dispose();
      await good.close(force: true);
      await bad.close(force: true);
      await dir.deleteTemp();
    });

    test('download failure keeps old template, refs and cache', () async {
      final File cache = File('${dir.path}/old-cache.srs');
      await cache.parent.create(recursive: true);
      await cache.writeAsBytes(_srs);
      final CustomRulesetSource source = CustomRulesetSource(
        id: 'custom:main',
        name: '主镜像',
        urlTemplate: _template(good, 'old'),
      );
      engine.setProfile(_profileWith(
        sources: <CustomRulesetSource>[source],
        active: source.id,
        ruleSets: <RuleSetRef>[
          RuleSetRef(
            tag: 'geosite-cn@${source.id}',
            url: _template(good, 'old').replaceAll('{tag}', 'geosite-cn'),
            path: cache.path,
            sourceId: source.id,
            updatedAt: DateTime(2026, 12, 1),
          ),
        ],
      ));

      final CustomRulesetSourceResult result =
          await engine.updateCustomRulesetSource(
        source.id,
        name: '新名字',
        urlTemplate: _template(bad, 'new'),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('已保留旧模板'));
      final CustomRulesetSource kept =
          engine.profile.customRulesetSourceById(source.id)!;
      expect(kept.name, '主镜像');
      expect(kept.urlTemplate, source.urlTemplate);
      expect(engine.profile.ruleSets.single.path, cache.path);
      expect(await cache.readAsBytes(), _srs);
    });

    test('download success commits template, urls and caches', () async {
      final CustomRulesetSource source = CustomRulesetSource(
        id: 'custom:main',
        name: '主镜像',
        urlTemplate: _template(bad, 'old'),
      );
      engine.setProfile(_profileWith(
        sources: <CustomRulesetSource>[source],
        active: source.id,
      ));
      final CustomRulesetSourceResult result =
          await engine.updateCustomRulesetSource(
        source.id,
        name: '主镜像二号',
        urlTemplate: _template(good, 'new'),
      );
      expect(result.ok, isTrue, reason: result.message);
      final CustomRulesetSource kept =
          engine.profile.customRulesetSourceById(source.id)!;
      expect(kept.name, '主镜像二号');
      expect(kept.urlTemplate, _template(good, 'new'));
      for (final RuleSetRef ref in engine.profile.ruleSets) {
        expect(ref.url, contains('/new/'));
        expect(ref.path, isNotNull);
        expect(await File(ref.path!).exists(), isTrue);
        expect(ref.updatedAt, isNotNull);
        expect(ref.tag, endsWith('@${source.id}'));
      }
    });
  });

  group('delete in use', () {
    late Directory dir;
    late EngineController engine;
    late HttpServer good;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('skylane-custom-del-');
      engine = EngineController(store: _TempStore(dir.path));
      good = await _server();
    });
    tearDown(() async {
      HttpOverrides.global = null;
      engine.dispose();
      await good.close(force: true);
      await dir.deleteTemp();
    });

    test('switches to SagerNet first, then deletes', () async {
      final CustomRulesetSource source = CustomRulesetSource(
        id: 'custom:main',
        name: '主镜像',
        urlTemplate: _template(good),
      );
      engine.setProfile(_profileWith(
        sources: <CustomRulesetSource>[source],
        active: source.id,
      ));
      HttpOverrides.global = _ExternalHttpOverrides(redirectPort: good.port);
      final CustomRulesetSourceResult result =
          await engine.deleteCustomRulesetSource(source.id);
      expect(result.ok, isTrue, reason: result.message);
      expect(engine.activeRulesetSource, RulesetSource.sagernet);
      expect(engine.customRulesetSources, isEmpty);
    });

    test('SagerNet switch failure keeps the custom source in use', () async {
      final CustomRulesetSource source = CustomRulesetSource(
        id: 'custom:main',
        name: '主镜像',
        urlTemplate: _template(good),
      );
      engine.setProfile(_profileWith(
        sources: <CustomRulesetSource>[source],
        active: source.id,
      ));
      HttpOverrides.global = _ExternalHttpOverrides();
      final CustomRulesetSourceResult result =
          await engine.deleteCustomRulesetSource(source.id);
      expect(result.ok, isFalse);
      expect(engine.activeRulesetSource, source.id);
      expect(engine.customRulesetSources.single.id, source.id);
      expect(
        engine.profile.ruleSets.map((RuleSetRef r) => r.tag),
        contains('geosite-cn@${source.id}'),
      );
    });
  });

  group('scene + backup compatibility', () {
    test('scene switch preserves library and active custom source', () {
      final EngineController engine =
          EngineController(store: MemoryEngineStateStore());
      addTearDown(engine.dispose);
      final CustomRulesetSource source = const CustomRulesetSource(
        id: 'custom:main',
        name: '主镜像',
        urlTemplate: 'https://example.com/{tag}.srs',
      );
      engine.setProfile(_profileWith(
        sources: <CustomRulesetSource>[source],
        active: source.id,
      ));
      expect(engine.selectPreset('preset-minimal'), isTrue);
      expect(engine.customRulesetSources.single.id, source.id);
      expect(engine.activeRulesetSource, source.id);
      expect(
        engine.profile.ruleSets
            .where((RuleSetRef r) => r.sourceId == source.id),
        isNotEmpty,
      );
    });

    test('backup round-trip and old backup migration', () {
      final RoutingProfile profile = _profileWith(
        sources: const <CustomRulesetSource>[
          CustomRulesetSource(
            id: 'custom:main',
            name: '主镜像',
            urlTemplate: 'https://example.com/{tag}.srs',
          ),
        ],
        active: 'custom:main',
      );
      final StoredState state = StoredState(
        activeProfile: profile,
        userScenarios: <RoutingProfile>[profile.clone()],
      );
      final Map<String, dynamic> json = state.toJson();
      expect(damagedStoredStateSections(json), isEmpty);
      final StoredState back = StoredState.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(back.activeProfile!.customRulesetSources.single.name, '主镜像');
      expect(back.userScenarios.single.customRulesetSources.single.id,
          'custom:main');

      // Old backup: only the legacy template field.
      final Map<String, dynamic> oldJson =
          jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
      final Map<String, dynamic> oldProfile =
          (oldJson['activeProfile'] as Map).cast<String, dynamic>()
            ..remove('customRulesetSources')
            ..['rulesetSource'] = 'custom'
            ..['enabledRulesetSources'] = <String>['custom']
            ..['customRulesetTemplate'] = 'https://old.example.com/{tag}.srs';
      oldJson['activeProfile'] = oldProfile;
      expect(damagedStoredStateSections(oldJson), isEmpty);
      final StoredState migrated = StoredState.fromJson(oldJson);
      expect(migrated.activeProfile!.customRulesetSources.single.id, 'custom');
      expect(migrated.activeProfile!.customRulesetSources.single.name, '自定义模板');
    });
  });

  testWidgets('source picker: custom group, add drawer preview, active edit',
      (WidgetTester tester) async {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.setProfile(_profileWith(
      sources: const <CustomRulesetSource>[
        CustomRulesetSource(
          id: 'custom:main',
          name: '主镜像',
          urlTemplate: 'https://mirror.example.com/{tag}.srs',
        ),
        CustomRulesetSource(
          id: 'custom:backup',
          name: '备用镜像',
          urlTemplate: 'https://backup.example.com/{category}.srs',
        ),
      ],
      active: 'custom:main',
    ));
    tester.view.physicalSize = const Size(780, 3600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StrategyPage(engine: engine, initialSubPage: '规则集'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(
      find.text('我的自定义来源').first,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('SagerNet 官方'), findsOneWidget);
    expect(find.text('主镜像'), findsOneWidget);
    expect(find.text('备用镜像'), findsOneWidget);
    expect(find.text('使用中'), findsOneWidget);
    expect(find.textContaining('mirror.example.com'), findsOneWidget);
    expect(find.text('新增来源'), findsOneWidget);
    expect(find.text('编辑'), findsNWidgets(2));
    expect(find.text('复制'), findsNWidgets(2));
    expect(find.text('删除'), findsNWidgets(2));
    expect(find.text('刷新'), findsNWidgets(2));

    // Add while a custom source is in use.
    await tester.tap(find.text('新增来源'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('新增自定义来源'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, '来源名称'),
      '第三镜像',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'URL 模板（{tag} / {category}）'),
      'https://third.example.com/{tag}.srs',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.textContaining(
          'geosite-cn → https://third.example.com/geosite-cn.srs'),
      findsOneWidget,
    );
    await tester.tap(find.text('新增来源').last);
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(engine.customRulesetSources, hasLength(3));
    expect(engine.activeRulesetSource, 'custom:main');
    expect(find.text('第三镜像'), findsOneWidget);

    // Tapping the in-use card opens the editor (not a dead card).
    await tester.tap(find.text('主镜像'));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('编辑自定义来源'), findsOneWidget);
    expect(find.textContaining('只改名不重载'), findsOneWidget);
    await tester.tap(find.text('取消'));
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}
