import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/custom_ruleset.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/ruleset_updater.dart';
import 'temp_dir_cleanup.dart';

void main() {
  group('extractRulesetUrls', () {
    test('extracts from mixed multi-line text and de-duplicates', () {
      const text = '''
好用的规则集分享：
广告拦截 https://example.com/rules/ads.srs 很好用
- AI: [ai.json](https://example.com/rules/ai.json)
（国内直连见 https://example.com/rules/cn.yaml）。
重复的 https://example.com/rules/ads.srs
还有 http://example.com/plain.txt, 以及不是链接的 example.com/x.srs
''';
      expect(extractRulesetUrls(text), <String>[
        'https://example.com/rules/ads.srs',
        'https://example.com/rules/ai.json',
        'https://example.com/rules/cn.yaml',
        'http://example.com/plain.txt',
      ]);
    });

    test('normalizes GitHub blob links while extracting', () {
      const text = 'https://github.com/DustinWin/ruleset_geodata/blob/'
          'sing-box-ruleset/ads.srs 和 '
          'https://raw.githubusercontent.com/DustinWin/ruleset_geodata/'
          'sing-box-ruleset/ads.srs 是同一个';
      expect(extractRulesetUrls(text), <String>[
        'https://raw.githubusercontent.com/DustinWin/ruleset_geodata/'
            'sing-box-ruleset/ads.srs',
      ]);
    });

    test('empty / link-free text yields nothing', () {
      expect(extractRulesetUrls(''), isEmpty);
      expect(extractRulesetUrls('没有链接的一段话'), isEmpty);
    });
  });

  group('normalizeRulesetUrl', () {
    test('blob and raw web URLs become raw.githubusercontent', () {
      expect(
        normalizeRulesetUrl(
          'https://github.com/MetaCubeX/meta-rules-dat/blob/sing/'
          'geo/geosite/cn.srs',
        ),
        'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/'
        'sing/geo/geosite/cn.srs',
      );
      expect(
        normalizeRulesetUrl('https://www.github.com/a/b/raw/main/x.yaml'),
        'https://raw.githubusercontent.com/a/b/main/x.yaml',
      );
    });

    test('other URLs pass through trimmed', () {
      expect(
        normalizeRulesetUrl('  https://example.com/x.srs?v=1 '),
        'https://example.com/x.srs?v=1',
      );
      expect(
        normalizeRulesetUrl('https://github.com/a/b'),
        'https://github.com/a/b',
      );
    });
  });

  group('inferCustomRuleset', () {
    test('srs is binary, name/tag from file base', () {
      final draft = inferCustomRuleset(
        'https://raw.githubusercontent.com/DustinWin/ruleset_geodata/'
        'sing-box-ruleset/apple-cn.srs',
      );
      expect(draft.name, 'apple-cn');
      expect(draft.tag, 'apple-cn');
      expect(draft.format, 'binary');
      expect(draft.formatLabel, contains('.srs'));
    });

    test('json/yaml/txt/list are source with conversion labels', () {
      expect(
          inferCustomRuleset('https://x.com/AI_Rules.json').format, 'source');
      expect(inferCustomRuleset('https://x.com/AI_Rules.json').tag, 'ai-rules');
      final yaml = inferCustomRuleset('https://x.com/cn.yml');
      expect(yaml.format, 'source');
      expect(yaml.formatLabel, contains('YAML'));
      expect(inferCustomRuleset('https://x.com/list.txt').formatLabel,
          contains('文本'));
      expect(inferCustomRuleset('https://x.com/rules.list').format, 'source');
    });

    test('tag conflicts get -2 / -3 suffixes', () {
      final draft = inferCustomRuleset(
        'https://x.com/ads.srs',
        existingTags: <String>{'ads', 'ads-2'},
      );
      expect(draft.tag, 'ads-3');
    });

    test('blob URL is normalized in the draft', () {
      final draft = inferCustomRuleset(
        'https://github.com/a/b/blob/main/GeoSite_CN.srs',
      );
      expect(
          draft.url,
          'https://raw.githubusercontent.com/a/b/main/'
          'GeoSite_CN.srs');
      expect(draft.tag, 'geosite-cn');
    });

    test('nameless URL still yields a usable draft', () {
      final draft = inferCustomRuleset('https://x.com/');
      expect(draft.name, isNotEmpty);
      expect(draft.tag, isNotEmpty);
    });
  });

  group('inspectRulesetBytes', () {
    test('srs magic is binary, stored as-is, count unknown', () {
      final bytes = <int>[0x53, 0x52, 0x53, 0x01, 1, 2, 3, 4];
      final result = inspectRulesetBytes(bytes, urlHint: 'https://x/a.srs');
      expect(result.format, 'binary');
      expect(result.entryCount, isNull);
      expect(result.storedBytes, bytes);
      expect(result.sizeBytes, bytes.length);
      expect(result.summary, contains('二进制'));
    });

    test('source JSON validates and counts entries', () {
      final bytes = utf8.encode(jsonEncode(<String, dynamic>{
        'version': 3,
        'rules': <Map<String, dynamic>>[
          <String, dynamic>{
            'domain_suffix': <String>['example.com', 'foo.com'],
            'ip_cidr': <String>['1.2.3.0/24'],
          },
          <String, dynamic>{
            'type': 'logical',
            'mode': 'or',
            'rules': <Map<String, dynamic>>[
              <String, dynamic>{
                'domain_keyword': <String>['ads'],
              },
            ],
          },
        ],
      }));
      final result = inspectRulesetBytes(bytes);
      expect(result.format, 'source');
      expect(result.entryCount, 4);
      expect(result.storedBytes, bytes);
    });

    test('Clash YAML payload converts to source JSON', () {
      const yaml = '''
payload:
  - DOMAIN-SUFFIX,example.com
  - DOMAIN,exact.example.org
  - DOMAIN-KEYWORD,tracker
  - IP-CIDR,1.2.3.0/24,no-resolve
  - IP-CIDR6,2001:db8::/32
  - +.suffix.example.net
  - plain.example.io
  - GEOIP,CN
''';
      final result = inspectRulesetBytes(utf8.encode(yaml),
          urlHint: 'https://x/rules.yaml');
      expect(result.format, 'source');
      expect(result.entryCount, 7);
      expect(result.summary, contains('跳过 1 条'));
      final stored =
          jsonDecode(utf8.decode(result.storedBytes)) as Map<String, dynamic>;
      expect(stored['version'], 1);
      // One rule per matcher field (OR across rules); merge for
      // field assertions.
      final rule = <String, dynamic>{
        for (final r in stored['rules'] as List) ...(r as Map<String, dynamic>),
      };
      expect(
          rule['domain_suffix'],
          containsAll(<String>[
            'example.com',
            'suffix.example.net',
            'plain.example.io'
          ]));
      expect(rule['domain'], <String>['exact.example.org']);
      expect(rule['domain_keyword'], <String>['tracker']);
      expect(rule['ip_cidr'],
          containsAll(<String>['1.2.3.0/24', '2001:db8::/32']));
      expect(result.sizeBytes, result.storedBytes.length);
    });

    test('plain text list converts, de-duplicates, skips comments', () {
      const text = '''
# comment line
+.example.com
example.com
DOMAIN-SUFFIX,example.com
1.2.3.4
10.0.0.0/8
2001:db8::1
''';
      final result = inspectRulesetBytes(utf8.encode(text));
      // example.com suffix once, two CIDRs, one v6 host route.
      expect(result.entryCount, 4);
      final stored =
          jsonDecode(utf8.decode(result.storedBytes)) as Map<String, dynamic>;
      // One rule per matcher field (OR across rules); merge for
      // field assertions.
      final rule = <String, dynamic>{
        for (final r in stored['rules'] as List) ...(r as Map<String, dynamic>),
      };
      expect(rule['ip_cidr'],
          containsAll(<String>['1.2.3.4/32', '10.0.0.0/8', '2001:db8::1/128']));
    });

    test('empty, HTML and junk throw Chinese FormatExceptions', () {
      expect(
        () => inspectRulesetBytes(const <int>[]),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('为空'))),
      );
      expect(
        () => inspectRulesetBytes(
            utf8.encode('<!DOCTYPE html><html><body>404</body></html>')),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('网页'))),
      );
      expect(
        () => inspectRulesetBytes(<int>[1, 2, 3, 250, 251]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => inspectRulesetBytes(utf8.encode('just some prose here')),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('没有识别到'))),
      );
    });

    test('JSON error page and rule-less JSON are rejected', () {
      expect(
        () => inspectRulesetBytes(
            utf8.encode('{"message":"Not Found","status":"404"}')),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('Not Found'))),
      );
      expect(
        () => inspectRulesetBytes(utf8.encode('{"version":1,"rules":[]}')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => inspectRulesetBytes(utf8.encode('{"version":1,"rules":[{}]}')),
        throwsA(isA<FormatException>()),
      );
    });

    test('truncated srs is rejected', () {
      expect(
        () => inspectRulesetBytes(<int>[0x53, 0x52, 0x53, 0x01]),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('不完整'))),
      );
    });
  });

  group('recommendedRulesets', () {
    test('catalog is sane: custom tags, https srs, known actions/groups', () {
      expect(recommendedRulesets.length, greaterThanOrEqualTo(12));
      final tags = <String>{};
      for (final item in recommendedRulesets) {
        expect(item.tag, startsWith('custom-'), reason: item.tag);
        expect(tags.add(item.tag), isTrue, reason: 'duplicate ${item.tag}');
        expect(item.url, startsWith('https://raw.githubusercontent.com/'));
        expect(item.url, endsWith('.srs'));
        expect(item.name, isNotEmpty);
        expect(item.description, isNotEmpty);
        expect(
          item.suggestedAction,
          isIn(<String>['proxy', 'direct', 'reject']),
        );
        expect(
          item.group,
          isIn(<String>['广告', 'AI', '国内直连', '流媒体', '社交', '游戏']),
        );
        // Inferred format for every catalog URL must be binary.
        expect(inferCustomRuleset(item.url).format, 'binary');
      }
    });

    test('covers every group', () {
      final groups = recommendedRulesets.map((r) => r.group).toSet();
      expect(
          groups, containsAll(<String>['广告', 'AI', '国内直连', '流媒体', '社交', '游戏']));
    });
  });

  group('RuleSetRef new fields', () {
    test('old JSON without new fields migrates to nulls', () {
      final ref = RuleSetRef.fromJson(<String, dynamic>{
        'tag': 'geosite-cn',
        'url': 'https://x/cn.srs',
        'format': 'binary',
      });
      expect(ref.displayName, isNull);
      expect(ref.entryCount, isNull);
      expect(ref.lastError, isNull);
    });

    test('round-trips displayName / entryCount / lastError', () {
      const ref = RuleSetRef(
        tag: 'custom-ads',
        url: 'https://x/ads.yaml',
        format: 'source',
        displayName: '广告拦截',
        entryCount: 123,
        lastError: '地址不存在（HTTP 404）',
      );
      final back = RuleSetRef.fromJson(ref.toJson());
      expect(back.displayName, '广告拦截');
      expect(back.entryCount, 123);
      expect(back.lastError, '地址不存在（HTTP 404）');
    });

    test('copyWith sets and clears lastError', () {
      const ref = RuleSetRef(tag: 'a', lastError: '旧错误');
      expect(ref.copyWith(clearLastError: true).lastError, isNull);
      expect(ref.copyWith(lastError: '新错误').lastError, '新错误');
      expect(ref.copyWith().lastError, '旧错误');
    });
  });

  group('ruleset updater integration', () {
    late Directory tempDir;
    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('skylane-custom-rs');
    });
    tearDown(() async {
      if (await tempDir.exists()) await tempDir.deleteTemp();
    });

    test('localPathFor follows format extension', () {
      final updater = LocalRulesetUpdater(directoryPath: tempDir.path);
      expect(
        updater.localPathFor(const RuleSetRef(tag: 'a', format: 'binary')),
        '${tempDir.path}/a.srs',
      );
      expect(
        updater.localPathFor(const RuleSetRef(tag: 'a', format: 'source')),
        '${tempDir.path}/a.json',
      );
    });

    test('verify really validates source structure', () async {
      final updater = LocalRulesetUpdater(directoryPath: tempDir.path);
      const ref =
          RuleSetRef(tag: 'a', format: 'source', url: 'https://x/a.json');
      expect(
        await updater.verify(
            ref, utf8.encode('{"version":1,"rules":[{"domain":["a.com"]}]}')),
        isTrue,
      );
      expect(await updater.verify(ref, utf8.encode('{"hello":1}')), isFalse);
      expect(
        await updater.verify(ref, utf8.encode('<html>nope</html>')),
        isFalse,
      );
    });

    test('atomicReplace converts YAML, stamps count, clears error', () async {
      final updater = LocalRulesetUpdater(directoryPath: tempDir.path);
      const ref = RuleSetRef(
        tag: 'custom-ads',
        url: 'https://x/ads.yaml',
        format: 'source',
        displayName: '广告拦截',
        lastError: '上次失败',
      );
      final after = await updater.atomicReplace(
        ref,
        utf8.encode('payload:\n  - DOMAIN-SUFFIX,ads.example.com\n'
            '  - +.tracker.example.net\n'),
      );
      expect(after.path, '${tempDir.path}/custom-ads.json');
      expect(after.format, 'source');
      expect(after.entryCount, 2);
      expect(after.lastError, isNull);
      expect(after.displayName, '广告拦截');
      final stored = jsonDecode(await File(after.path!).readAsString())
          as Map<String, dynamic>;
      expect((stored['rules'] as List), hasLength(1));
      expect(after.sizeBytes, await File(after.path!).length());
    });

    test('atomicReplace rejects junk without touching the old copy', () async {
      final updater = LocalRulesetUpdater(directoryPath: tempDir.path);
      const ref = RuleSetRef(tag: 'a', url: 'https://x/a.srs');
      final good = await updater.atomicReplace(ref,
          <int>[83, 82, 83, 1, 120, 156, 99, 100, 248, 207, 0, 0, 2, 6, 1, 1]);
      await expectLater(
        updater.atomicReplace(good, utf8.encode('<html>err</html>')),
        throwsA(isA<FormatException>()),
      );
      expect(await File(good.path!).readAsBytes(),
          <int>[83, 82, 83, 1, 120, 156, 99, 100, 248, 207, 0, 0, 2, 6, 1, 1]);
    });

    test('404 download error is human-readable and lands in lastError',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      final updater = HttpRulesetUpdater(directoryPath: tempDir.path);
      final ref = RuleSetRef(
        tag: 'custom-gone',
        url: 'http://127.0.0.1:${server.port}/gone.srs',
        displayName: '消失的规则集',
      );
      await expectLater(
        updater.downloadWithSource(ref),
        throwsA(isA<StateError>().having((e) => e.message, 'message',
            allOf(contains('地址不存在'), contains('消失的规则集')))),
      );
      final results = await updater.updateAll(<RuleSetRef>[ref], force: true);
      expect(results.single.updated, isFalse);
      expect(results.single.error, contains('地址不存在'));
      expect(results.single.ref.lastError, contains('地址不存在'));
    });

    test('HTML served with 200 is reported as not-a-ruleset', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.method == 'GET') {
          request.response.write('<html><body>login</body></html>');
        }
        await request.response.close();
      });
      final updater = HttpRulesetUpdater(directoryPath: tempDir.path);
      final ref = RuleSetRef(
        tag: 'custom-html',
        url: 'http://127.0.0.1:${server.port}/x.srs',
      );
      await expectLater(
        updater.downloadWithSource(ref),
        throwsA(isA<StateError>()
            .having((e) => e.message, 'message', contains('不是规则集'))),
      );
    });
  });
}
