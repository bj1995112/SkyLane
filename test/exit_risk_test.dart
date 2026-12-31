import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/exit_probe_cache.dart';
import 'package:skylane/data/exit_risk.dart';
import 'package:skylane/data/exit_risk_keys.dart';
import 'package:skylane/data/network_info.dart';

const String _ip = '203.0.113.9';

String _ipQueryBody({bool vpn = true, bool dc = true, num score = 40}) =>
    jsonEncode(<String, Object?>{
      'ip': _ip,
      'isp': <String, Object?>{
        'asn': 'AS64500',
        'org': 'Example Hosting',
        'isp': 'Example ISP',
      },
      'location': <String, Object?>{'country': 'Netherlands'},
      'risk': <String, Object?>{
        'is_mobile': false,
        'is_vpn': vpn,
        'is_tor': false,
        'is_proxy': false,
        'is_datacenter': dc,
        'risk_score': score,
      },
    });

String _ipLocateBody({bool vpn = true, bool hosting = true}) =>
    jsonEncode(<String, Object?>{
      'ip': _ip,
      'country': 'Netherlands',
      'asn': <String, Object?>{
        'asn': 'AS64500',
        'type': 'hosting',
        'name': 'Example Hosting',
      },
      'privacy': <String, Object?>{
        'is_abuser': false,
        'is_anonymous': vpn,
        'is_hosting': hosting,
        'is_icloud_relay': false,
        'is_proxy': false,
        'is_tor': false,
        'is_vpn': vpn,
      },
      'hosting': <String, Object?>{'provider': 'Example Cloud'},
      'company': <String, Object?>{'name': 'Example Company'},
    });

String _proxyCheckBody({
  String type = 'VPN',
  String proxy = 'yes',
  num risk = 66,
}) =>
    jsonEncode(<String, Object?>{
      'status': 'ok',
      _ip: <String, Object?>{
        'proxy': proxy,
        'type': type,
        'risk': risk,
        'provider': 'Example Provider',
        'organisation': 'Example Org',
        'hostname': 'exit.example.net',
        'country': 'Netherlands',
        'asn': 'AS64500',
        'operator': <String, Object?>{'name': 'ExampleVPN'},
      },
    });

String _ipApiBody() => jsonEncode(<String, Object?>{
      'ip': _ip,
      'is_datacenter': true,
      'is_tor': false,
      'is_proxy': false,
      'is_vpn': true,
      'is_abuser': true,
      'is_mobile': false,
      'is_crawler': false,
      'datacenter': <String, Object?>{'datacenter': 'Example DC'},
      'vpn': <String, Object?>{'service': 'ExampleVPN'},
      'company': <String, Object?>{
        'name': 'Example Company',
        'type': 'hosting',
        'abuser_score': '0.0117 (Elevated)',
      },
      'asn': <String, Object?>{
        'asn': 'AS64500',
        'org': 'Example Org',
        'type': 'hosting',
      },
      'location': <String, Object?>{'country': 'Netherlands'},
      'hostname': 'exit.example.net',
    });

void main() {
  group('parsers: unified field model', () {
    test('ipquery maps signals/operator/asn/country/score', () {
      final ExitRiskSourceAnswer? a =
          parseExitRiskIpQuery(_ipQueryBody(), expectedIp: _ip);
      expect(a?.signals[ExitRiskSignal.vpn], isTrue);
      expect(a?.signals[ExitRiskSignal.datacenter], isTrue);
      expect(a?.signals[ExitRiskSignal.tor], isFalse);
      expect(a?.operatorName, 'Example ISP');
      expect(a?.asnLabel, 'AS64500');
      expect(a?.countryLabel, 'Netherlands');
      expect(a?.providerScore, 40);
    });

    test('iplocate maps privacy/hosting/company', () {
      final ExitRiskSourceAnswer? a =
          parseExitRiskIpLocate(_ipLocateBody(), expectedIp: _ip);
      expect(a?.signals[ExitRiskSignal.vpn], isTrue);
      expect(a?.signals[ExitRiskSignal.datacenter], isTrue);
      expect(a?.signals[ExitRiskSignal.abuser], isFalse);
      expect(a?.signals[ExitRiskSignal.relay], isFalse);
      expect(a?.operatorName, 'Example Company');
      expect(a?.typeLabel, contains('hosting'));
    });

    test('proxycheck splits type into signals, keeps operator/hostname', () {
      final ExitRiskSourceAnswer? vpn =
          parseExitRiskProxyCheck(_proxyCheckBody(), expectedIp: _ip);
      expect(vpn?.signals[ExitRiskSignal.vpn], isTrue);
      expect(vpn?.signals[ExitRiskSignal.proxy], isFalse,
          reason: 'VPN type must not double-count as proxy');
      expect(vpn?.vpnService, 'ExampleVPN');
      expect(vpn?.hostname, 'exit.example.net');
      expect(vpn?.providerScore, 66);

      final ExitRiskSourceAnswer? tor = parseExitRiskProxyCheck(
          _proxyCheckBody(type: 'TOR', risk: 100),
          expectedIp: _ip);
      expect(tor?.signals[ExitRiskSignal.tor], isTrue);

      final ExitRiskSourceAnswer? clean = parseExitRiskProxyCheck(
          _proxyCheckBody(type: 'Residential', proxy: 'no', risk: 0),
          expectedIp: _ip);
      expect(clean?.signals[ExitRiskSignal.proxy], isFalse);
      expect(clean?.signals[ExitRiskSignal.vpn], isFalse);
      expect(clean?.signals[ExitRiskSignal.datacenter], isFalse);
    });

    test('ipapi maps every field incl. abuser score and service', () {
      final ExitRiskSourceAnswer? a =
          parseExitRiskIpApi(_ipApiBody(), expectedIp: _ip);
      expect(a?.signals[ExitRiskSignal.vpn], isTrue);
      expect(a?.signals[ExitRiskSignal.abuser], isTrue);
      expect(a?.signals[ExitRiskSignal.crawler], isFalse);
      expect(a?.vpnService, 'ExampleVPN');
      expect(a?.operatorName, 'Example Company');
      expect(a?.hostname, 'exit.example.net');
      expect(a?.abuserScore, closeTo(0.0117, 0.0001));
      expect(a?.abuserScoreLabel, contains('Elevated'));
      expect(a?.typeLabel, contains('hosting'));
    });

    test('other-IP and garbage answers rejected', () {
      expect(
          parseExitRiskIpQuery('{"ip":"198.51.100.1","risk":{}}',
              expectedIp: _ip),
          isNull);
      expect(parseExitRiskIpLocate('nope', expectedIp: _ip), isNull);
      expect(parseExitRiskProxyCheck('{"status":"error"}', expectedIp: _ip),
          isNull);
      expect(parseExitRiskIpApi('[1]', expectedIp: _ip), isNull);
    });

    test('URLs are https only; ipapi key never in URL', () {
      expect(exitRiskIpLocateUrl(_ip), startsWith('https://'));
      expect(exitRiskProxyCheckUrl(_ip), startsWith('https://'));
      expect(exitRiskIpApiUrl(_ip), isNot(contains('key=')));
    });
  });

  group('voting + scoring', () {
    ExitRiskSourceAnswer answer(
      String id,
      Map<ExitRiskSignal, bool?> signals, {
      num? score,
      double? abuserScore,
    }) =>
        ExitRiskSourceAnswer(
          sourceId: id,
          sourceLabel: id,
          signals: signals,
          providerScore: score,
          abuserScore: abuserScore,
        );

    test('tri-state, ratio, confidence, disagreement sources', () {
      final Map<ExitRiskSignal, ExitRiskVote> votes = voteSignals(
        <ExitRiskSourceAnswer>[
          answer('a', <ExitRiskSignal, bool?>{
            ExitRiskSignal.vpn: true,
            ExitRiskSignal.tor: false,
          }),
          answer('b', <ExitRiskSignal, bool?>{
            ExitRiskSignal.vpn: false,
            ExitRiskSignal.tor: false,
          }),
          answer('c', <ExitRiskSignal, bool?>{
            ExitRiskSignal.vpn: true,
          }),
        ],
      );
      expect(votes[ExitRiskSignal.vpn]!.state, ExitRiskTriState.hit);
      expect(votes[ExitRiskSignal.vpn]!.hits, 2);
      expect(votes[ExitRiskSignal.vpn]!.answered, 3);
      expect(votes[ExitRiskSignal.vpn]!.disagrees, isTrue);
      expect(votes[ExitRiskSignal.vpn]!.confidence, '中');
      expect(votes[ExitRiskSignal.tor]!.state, ExitRiskTriState.notDetected);
      expect(votes[ExitRiskSignal.tor]!.confidence, '高');
      expect(votes[ExitRiskSignal.proxy]!.state, ExitRiskTriState.unknown);
      expect(votes[ExitRiskSignal.proxy]!.confidence, '无数据');
    });

    test('deductions: majority full, minority half, anonymizer overlap', () {
      final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
        answer(
            'a',
            <ExitRiskSignal, bool?>{
              ExitRiskSignal.tor: false,
              ExitRiskSignal.vpn: true,
              ExitRiskSignal.proxy: true,
              ExitRiskSignal.datacenter: true,
            },
            score: 66),
        answer(
            'b',
            <ExitRiskSignal, bool?>{
              ExitRiskSignal.tor: false,
              ExitRiskSignal.vpn: true,
              ExitRiskSignal.proxy: false,
              ExitRiskSignal.datacenter: true,
            },
            score: 66),
        answer('c', <ExitRiskSignal, bool?>{
          ExitRiskSignal.tor: false,
          ExitRiskSignal.vpn: false,
          ExitRiskSignal.proxy: false,
          ExitRiskSignal.datacenter: false,
        }),
      ];
      final scored = scoreExitRisk(
        sources: sources,
        votes: voteSignals(sources),
        configuredCount: 3,
      );
      // vpn 2/3 majority -25; proxy 1/3 minority half of 30=15,
      // overlap with vpn max -> 30% => -5 (rounded 4.5->5);
      // datacenter 2/3 -15; provider avg 66 -> ((33)/67*15)=7.
      expect(scored.score, 100 - 25 - 5 - 15 - 7);
      expect(
        scored.deductions.map((ExitRiskDeduction d) => d.label),
        containsAll(<String>['VPN', '代理', '机房/托管', '各家风险分偏高']),
      );
    });

    test('score gate: single source of three gives no score', () {
      final List<ExitRiskSourceAnswer> sources = <ExitRiskSourceAnswer>[
        answer('a', <ExitRiskSignal, bool?>{
          ExitRiskSignal.tor: false,
          ExitRiskSignal.vpn: false,
          ExitRiskSignal.proxy: false,
          ExitRiskSignal.datacenter: false,
        }),
        const ExitRiskSourceAnswer(
            sourceId: 'b', sourceLabel: 'b', errorKind: 'network'),
        const ExitRiskSourceAnswer(
            sourceId: 'c', sourceLabel: 'c', errorKind: 'cooldown'),
      ];
      final scored = scoreExitRisk(
        sources: sources,
        votes: voteSignals(sources),
        configuredCount: 3,
      );
      expect(scored.score, isNull);
      expect(scored.blockedReason, contains('证据不足'));
    });

    test('score gate: single checked source with full signals may score', () {
      final ExitRiskSourceAnswer? a =
          parseExitRiskIpApi(_ipApiBody(), expectedIp: _ip);
      final scored = scoreExitRisk(
        sources: <ExitRiskSourceAnswer>[a!],
        votes: voteSignals(<ExitRiskSourceAnswer>[a]),
        configuredCount: 1,
      );
      expect(scored.score, isNotNull);
      // vpn -25, datacenter -15, abuser -30, abuser score -8.
      expect(scored.score, 100 - 25 - 15 - 30 - 8);
    });

    test('grade never says clean; derived type honest', () {
      final ExitRiskReport report = ExitRiskReport(
        ip: _ip,
        sources: const <ExitRiskSourceAnswer>[],
        votes: voteSignals(<ExitRiskSourceAnswer>[
          answer('a', <ExitRiskSignal, bool?>{
            ExitRiskSignal.vpn: false,
            ExitRiskSignal.datacenter: false,
          }),
        ]),
        deductions: const <ExitRiskDeduction>[],
        fetchedAt: DateTime(2026, 12, 31),
        score: 100,
      );
      expect(report.grade, '风险较低');
      expect(report.derivedTypeLabel, '未检出匿名/机房标记');
    });
  });

  group('resolver', () {
    late DateTime clock;
    late List<String> urls;
    late List<Map<String, String>?> headersSeen;

    setUp(() {
      clock = DateTime(2026, 12, 31, 12);
      urls = <String>[];
      headersSeen = <Map<String, String>?>[];
    });

    RiskHttpGet fakeGet({
      Map<String, NetworkHttpResult> failures =
          const <String, NetworkHttpResult>{},
    }) {
      return (String url,
          {Duration timeout = const Duration(seconds: 8),
          Map<String, String>? headers}) async {
        urls.add(url);
        headersSeen.add(headers);
        for (final MapEntry<String, NetworkHttpResult> e in failures.entries) {
          if (url.contains(e.key)) return e.value;
        }
        if (url.contains('api.ipquery.io')) {
          return NetworkHttpResult(statusCode: 200, body: _ipQueryBody());
        }
        if (url.contains('iplocate.io')) {
          return NetworkHttpResult(statusCode: 200, body: _ipLocateBody());
        }
        if (url.contains('proxycheck.io')) {
          return NetworkHttpResult(statusCode: 200, body: _proxyCheckBody());
        }
        if (url.contains('api.ipapi.is')) {
          return NetworkHttpResult(statusCode: 200, body: _ipApiBody());
        }
        return const NetworkHttpResult(errorKind: 'network');
      };
    }

    test('default three keyless: first wave, merged vote, 3-day cache',
        () async {
      final ExitRiskResolver resolver = ExitRiskResolver(
        now: () => clock,
        useDiskCache: false,
      );
      final ExitRiskReport report = await resolver.check(
        _ip,
        enabledSourceIds: kExitRiskDefaultSourceIds,
        get: fakeGet(),
      );
      expect(urls, hasLength(3));
      expect(report.answeredSources, 3);
      expect(report.votes[ExitRiskSignal.vpn]!.hits, 3);
      expect(report.score, isNotNull);
      expect(report.fromCache, isFalse);

      urls.clear();
      clock = clock.add(const Duration(days: 2, hours: 23));
      final ExitRiskReport cached = await resolver.check(
        _ip,
        enabledSourceIds: kExitRiskDefaultSourceIds,
        get: fakeGet(),
      );
      expect(cached.fromCache, isTrue);
      expect(urls, isEmpty, reason: '3-day cache must not re-query');

      clock = clock.add(const Duration(hours: 2));
      final ExitRiskReport expired = await resolver.check(
        _ip,
        enabledSourceIds: kExitRiskDefaultSourceIds,
        get: fakeGet(),
      );
      expect(expired.fromCache, isFalse);
      expect(urls, hasLength(3));
    });

    test('partial failure: scored, cached only 6h, failure cooldown', () async {
      final ExitRiskResolver resolver = ExitRiskResolver(
        now: () => clock,
        useDiskCache: false,
      );
      final RiskHttpGet get = fakeGet(failures: <String, NetworkHttpResult>{
        'iplocate.io': const NetworkHttpResult(errorKind: 'network'),
      });
      final ExitRiskReport report = await resolver.check(_ip,
          enabledSourceIds: kExitRiskDefaultSourceIds, get: get);
      expect(report.answeredSources, 2);
      expect(report.score, isNotNull);
      expect(
        report.sources
            .firstWhere((ExitRiskSourceAnswer s) => s.sourceId == 'iplocate')
            .errorKind,
        'network',
      );

      // Force refresh inside failure cooldown: iplocate not re-hit.
      urls.clear();
      final ExitRiskReport second = await resolver.check(
        _ip,
        enabledSourceIds: kExitRiskDefaultSourceIds,
        get: get,
        forceRefresh: true,
      );
      expect(urls.where((String u) => u.contains('iplocate')), isEmpty);
      expect(
        second.sources
            .firstWhere((ExitRiskSourceAnswer s) => s.sourceId == 'iplocate')
            .errorKind,
        'cooldown',
      );

      // Partial cache expires after 6h (not 3 days).
      clock = clock.add(const Duration(hours: 7));
      urls.clear();
      await resolver.check(_ip,
          enabledSourceIds: kExitRiskDefaultSourceIds, get: get);
      expect(urls, isNotEmpty);
    });

    test('429: no retry, long cooldown for daily-quota source', () async {
      final ExitRiskResolver resolver = ExitRiskResolver(
        now: () => clock,
        useDiskCache: false,
      );
      final RiskHttpGet get = fakeGet(failures: <String, NetworkHttpResult>{
        'proxycheck.io':
            const NetworkHttpResult(statusCode: 429, body: 'slow down'),
      });
      await resolver.check(_ip,
          enabledSourceIds: kExitRiskDefaultSourceIds, get: get);
      expect(urls.where((String u) => u.contains('proxycheck')), hasLength(1),
          reason: '429 must not retry within the round');
      clock = clock.add(const Duration(hours: 2));
      urls.clear();
      final ExitRiskReport second = await resolver.check(
        _ip,
        enabledSourceIds: kExitRiskDefaultSourceIds,
        get: get,
        forceRefresh: true,
      );
      expect(urls.where((String u) => u.contains('proxycheck')), isEmpty);
      expect(
        second.sources
            .firstWhere((ExitRiskSourceAnswer s) => s.sourceId == 'proxycheck')
            .errorKind,
        'cooldown',
      );
    });

    test('ipapi checked with key joins as fourth, key in header not URL',
        () async {
      final ExitRiskResolver resolver = ExitRiskResolver(
        now: () => clock,
        useDiskCache: false,
      );
      final ExitRiskReport report = await resolver.check(
        _ip,
        enabledSourceIds: const <String>[
          'ipquery',
          'iplocate',
          'proxycheck',
          'ipapi',
        ],
        get: fakeGet(),
        ipapiKey: 'test-ipapi-key',
      );
      expect(urls, hasLength(4));
      final String ipapiUrl =
          urls.firstWhere((String u) => u.contains('api.ipapi.is'));
      expect(ipapiUrl, isNot(contains('test-ipapi-key')));
      expect(
        headersSeen.whereType<Map<String, String>>().single['Authorization'],
        'Bearer test-ipapi-key',
      );
      expect(report.score, isNotNull);
      // ipapi full fields survive.
      expect(
        report
            .fieldValues((ExitRiskSourceAnswer s) => s.vpnService)
            .map((({String source, String value}) v) => v.value)
            .toSet(),
        <String>{'ExampleVPN'},
      );
    });

    test('ipapi checked without key: noKey status, others still vote',
        () async {
      final ExitRiskResolver resolver = ExitRiskResolver(
        now: () => clock,
        useDiskCache: false,
      );
      final ExitRiskReport report = await resolver.check(
        _ip,
        enabledSourceIds: const <String>[
          'ipquery',
          'iplocate',
          'proxycheck',
          'ipapi',
        ],
        get: fakeGet(),
      );
      expect(urls, hasLength(3), reason: 'ipapi without key not queried');
      expect(report.score, isNotNull);
      expect(
        report.sources
            .firstWhere((ExitRiskSourceAnswer s) => s.sourceId == 'ipapi')
            .errorKind,
        'noKey',
      );
    });

    test('disk cache round-trips report without keys', () async {
      final Directory dir =
          await Directory.systemTemp.createTemp('exit_risk_test');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/cache.json');
      final ExitRiskResolver resolver = ExitRiskResolver(
        now: () => clock,
        cacheFile: file,
      );
      await resolver.check(
        _ip,
        enabledSourceIds: const <String>[
          'ipquery',
          'iplocate',
          'proxycheck',
          'ipapi',
        ],
        get: fakeGet(),
        ipapiKey: 'secret-key-value',
      );
      await resolver.flush();
      final String onDisk = await file.readAsString();
      expect(onDisk, isNot(contains('secret-key-value')));

      final ExitRiskResolver reloaded = ExitRiskResolver(
        now: () => clock.add(const Duration(days: 1)),
        cacheFile: file,
      );
      urls.clear();
      final ExitRiskReport cached = await reloaded.check(
        _ip,
        enabledSourceIds: const <String>[
          'ipquery',
          'iplocate',
          'proxycheck',
          'ipapi',
        ],
        get: fakeGet(),
        ipapiKey: 'secret-key-value',
      );
      expect(cached.fromCache, isTrue);
      expect(urls, isEmpty);
      expect(cached.score, isNotNull);
    });
  });

  group('settings + keys', () {
    test('AppSettings defaults and JSON round-trip; no key fields', () {
      final AppSettings s = AppSettings();
      expect(s.exitRiskSources, <String>['ipquery', 'iplocate', 'proxycheck']);
      expect(s.exitProbeRetentionMinutes, 60);
      s.exitRiskSources.add('ipapi');
      s.exitProbeRetentionMinutes = 0;
      final Map<String, dynamic> json = s.toJson();
      expect(json.keys.where((String k) => k.toLowerCase().contains('key')),
          isEmpty,
          reason: 'keys must never enter settings JSON / backups');
      final AppSettings back = AppSettings.fromJson(json);
      expect(back.exitRiskSources, contains('ipapi'));
      expect(back.exitProbeRetentionMinutes, 0);
      // Old state without the fields defaults sanely.
      final AppSettings old = AppSettings.fromJson(<String, dynamic>{});
      expect(old.exitRiskSources, hasLength(3));
      expect(old.exitProbeRetentionMinutes, 60);
      // Garbage values fall back.
      final AppSettings bad = AppSettings.fromJson(<String, dynamic>{
        'exitRiskSources': <String>['wat', 'ipapi'],
        'exitProbeRetentionMinutes': 999,
      });
      expect(bad.exitRiskSources, <String>['ipapi']);
      expect(bad.exitProbeRetentionMinutes, 60);
    });

    test('memory key store write/read/delete', () async {
      final MemoryExitRiskKeyStore store = MemoryExitRiskKeyStore();
      expect(store.persistent, isFalse);
      await store.write(ExitRiskKeyKind.ipapi, ' abc ');
      expect(await store.read(ExitRiskKeyKind.ipapi), 'abc');
      await store.write(ExitRiskKeyKind.ipapi, '');
      expect(await store.read(ExitRiskKeyKind.ipapi), isNull);
    });
  });

  group('exit probe retention cache', () {
    setUp(() {
      ExitProbeSnapshotCache.clear();
      ExitProbeRetention.minutes = 60;
    });
    tearDown(() {
      ExitProbeSnapshotCache.clear();
      ExitProbeRetention.minutes = 60;
    });

    ExitProbeCacheEntry entry(DateTime at, {String refreshKey = 'k1'}) =>
        ExitProbeCacheEntry(
          context: 'ctx',
          refreshKey: refreshKey,
          snapshot: NetworkSnapshot(
            exit: ExitIpDetail(ip: _ip),
            fetchedAt: at,
          ),
          selectedKey: 'pool:a',
        );

    test('within retention usable, past retention not', () {
      final DateTime now = DateTime(2026, 12, 31, 12);
      ExitProbeSnapshotCache.store(
          entry(now.subtract(const Duration(minutes: 59))));
      expect(
        ExitProbeSnapshotCache.usable(
            context: 'ctx', refreshKey: 'k1', now: now),
        isNotNull,
      );
      ExitProbeSnapshotCache.store(
          entry(now.subtract(const Duration(minutes: 61))));
      expect(
        ExitProbeSnapshotCache.usable(
            context: 'ctx', refreshKey: 'k1', now: now),
        isNull,
      );
    });

    test('refreshKey change (exit may have changed) forces re-check', () {
      final DateTime now = DateTime(2026, 12, 31, 12);
      ExitProbeSnapshotCache.store(entry(now));
      expect(
        ExitProbeSnapshotCache.usable(
            context: 'ctx', refreshKey: 'k2', now: now),
        isNull,
      );
      expect(
        ExitProbeSnapshotCache.usable(
            context: 'other', refreshKey: 'k1', now: now),
        isNull,
      );
    });

    test('manual-only keeps cache until manual refresh', () {
      ExitProbeRetention.minutes = 0;
      final DateTime now = DateTime(2026, 12, 31, 12);
      ExitProbeSnapshotCache.store(
          entry(now.subtract(const Duration(days: 7))));
      expect(
        ExitProbeSnapshotCache.usable(
            context: 'ctx', refreshKey: 'changed', now: now),
        isNotNull,
      );
    });

    test('failed snapshot not retained', () {
      final DateTime now = DateTime(2026, 12, 31, 12);
      ExitProbeSnapshotCache.store(ExitProbeCacheEntry(
        context: 'ctx',
        refreshKey: 'k1',
        snapshot: NetworkSnapshot(fetchedAt: now, error: 'boom'),
        selectedKey: null,
      ));
      expect(
        ExitProbeSnapshotCache.usable(
            context: 'ctx', refreshKey: 'k1', now: now),
        isNull,
      );
    });
  });
}
