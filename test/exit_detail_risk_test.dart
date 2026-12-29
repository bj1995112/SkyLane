import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/data/exit_detail_risk.dart';
import 'package:skylane/data/network_info.dart';

void main() {
  group('parseIpQueryRisk', () {
    test('nested risk block parses score and flags', () {
      final ExitRiskDetail? risk = parseIpQueryRisk(
        '{"ip":"203.0.113.9","risk":{"is_mobile":false,"is_vpn":true,'
        '"is_tor":false,"is_proxy":false,"is_datacenter":true,'
        '"risk_score":42}}',
        expectedIp: '203.0.113.9',
      );
      expect(risk?.riskScore, 42);
      expect(risk?.isVpn, isTrue);
      expect(risk?.isDatacenter, isTrue);
      expect(risk?.isTor, isFalse);
      expect(risk?.isProxy, isFalse);
      expect(risk?.isMobile, isFalse);
    });

    test('flat variants and string score tolerated, missing stays null', () {
      final ExitRiskDetail? risk = parseIpQueryRisk(
        '{"ip":"203.0.113.9","is_proxy":"true","risk_score":"7.5"}',
        expectedIp: '203.0.113.9',
      );
      expect(risk?.riskScore, 7.5);
      expect(risk?.isProxy, isTrue);
      expect(risk?.isVpn, isNull);
      expect(risk?.isDatacenter, isNull);
    });

    test('garbage, no risk fields, and other-IP answers rejected', () {
      expect(parseIpQueryRisk('not json', expectedIp: '203.0.113.9'), isNull);
      expect(
          parseIpQueryRisk('{"ip":"203.0.113.9"}', expectedIp: '203.0.113.9'),
          isNull);
      expect(
        parseIpQueryRisk('{"ip":"198.51.100.1","risk":{"risk_score":1}}',
            expectedIp: '203.0.113.9'),
        isNull,
      );
    });
  });

  group('derivedTags', () {
    ExitRiskDetail detail({
      bool? tor,
      bool? vpn,
      bool? proxy,
      bool? datacenter,
      bool? mobile,
      String? errorKind,
    }) =>
        ExitRiskDetail(
          ip: '203.0.113.9',
          isTor: tor,
          isVpn: vpn,
          isProxy: proxy,
          isDatacenter: datacenter,
          isMobile: mobile,
          errorKind: errorKind,
        );

    test('priority order, multiple tags kept', () {
      expect(
        detail(
                tor: true,
                vpn: true,
                proxy: true,
                datacenter: true,
                mobile: true)
            .derivedTags,
        <ExitRiskTag>[
          ExitRiskTag.tor,
          ExitRiskTag.vpn,
          ExitRiskTag.publicProxy,
          ExitRiskTag.datacenter,
          ExitRiskTag.mobile,
        ],
      );
      expect(detail(datacenter: true, vpn: false).derivedTags,
          <ExitRiskTag>[ExitRiskTag.datacenter]);
    });

    test('all false is noneDetected, unknown is empty, failure is empty', () {
      expect(
        detail(
                tor: false,
                vpn: false,
                proxy: false,
                datacenter: false,
                mobile: false)
            .derivedTags,
        <ExitRiskTag>[ExitRiskTag.noneDetected],
      );
      expect(detail().derivedTags, isEmpty);
      expect(detail(vpn: true, errorKind: 'http').derivedTags, isEmpty);
    });
  });

  group('parseGeoJsPtr / geoJsPtrUrl', () {
    test('ptr field, trailing dot trimmed', () {
      expect(parseGeoJsPtr('{"ptr":"host.example.net."}'), 'host.example.net');
      expect(parseGeoJsPtr('{"ptr":"host.example.net"}'), 'host.example.net');
    });

    test('missing / empty ptr is no record, garbage throws', () {
      expect(parseGeoJsPtr('{}'), isNull);
      expect(parseGeoJsPtr('{"ptr":""}'), isNull);
      expect(parseGeoJsPtr('{"ptr":null}'), isNull);
      expect(() => parseGeoJsPtr('not json'), throwsFormatException);
      expect(() => parseGeoJsPtr('[1]'), throwsFormatException);
    });

    test('IPv6 percent-encoded into one path segment', () {
      expect(geoJsPtrUrl('203.0.113.9'),
          'https://get.geojs.io/v1/dns/ptr/203.0.113.9.json');
      expect(geoJsPtrUrl('2001:db8::9'),
          'https://get.geojs.io/v1/dns/ptr/2001%3Adb8%3A%3A9.json');
    });
  });

  group('ExitDetailRiskResolver', () {
    late DateTime clock;
    late List<String> urls;
    late ExitDetailRiskResolver resolver;

    setUp(() {
      clock = DateTime(2026, 12, 30, 2, 0);
      urls = <String>[];
      resolver = ExitDetailRiskResolver(
        now: () => clock,
        cooldown: MemoryExitDetailCooldown(),
      );
    });

    NetworkHttpGet okGet() =>
        (String url, {Duration timeout = const Duration(seconds: 8)}) async {
          urls.add(url);
          if (url.contains('/dns/ptr/')) {
            return const NetworkHttpResult(
                statusCode: 200, body: '{"ptr":"host.example.net"}');
          }
          return const NetworkHttpResult(
            statusCode: 200,
            body: '{"ip":"203.0.113.9","risk":{"is_datacenter":true,'
                '"is_vpn":false,"risk_score":0}}',
          );
        };

    test('risk cached 1h, hostname cached 6h, per IP', () async {
      final ExitRiskDetail first =
          await resolver.fetchRisk('203.0.113.9', get: okGet());
      expect(first.ok, isTrue);
      expect(first.fromCache, isFalse);
      expect(urls.single, contains('api.ipquery.io/203.0.113.9'));

      clock = clock.add(const Duration(minutes: 59));
      final ExitRiskDetail cached =
          await resolver.fetchRisk('203.0.113.9', get: okGet());
      expect(cached.fromCache, isTrue);
      expect(urls, hasLength(1), reason: 'cache hit must not re-query');

      clock = clock.add(const Duration(minutes: 2));
      final ExitRiskDetail expired =
          await resolver.fetchRisk('203.0.113.9', get: okGet());
      expect(expired.fromCache, isFalse);
      expect(urls, hasLength(2));

      final ExitHostnameDetail host =
          await resolver.fetchHostname('203.0.113.9', get: okGet());
      expect(host.hostname, 'host.example.net');
      clock = clock.add(const Duration(hours: 5, minutes: 59));
      final int before = urls.length;
      final ExitHostnameDetail hostCached =
          await resolver.fetchHostname('203.0.113.9', get: okGet());
      expect(hostCached.fromCache, isTrue);
      expect(urls, hasLength(before));
      clock = clock.add(const Duration(minutes: 2));
      await resolver.fetchHostname('203.0.113.9', get: okGet());
      expect(urls, hasLength(before + 1));
    });

    test('no PTR record is unknown and cached', () async {
      int calls = 0;
      Future<NetworkHttpResult> get(String url,
          {Duration timeout = const Duration(seconds: 8)}) async {
        calls++;
        return const NetworkHttpResult(statusCode: 200, body: '{}');
      }

      final ExitHostnameDetail host =
          await resolver.fetchHostname('203.0.113.9', get: get);
      expect(host.hostname, isNull);
      expect(host.noRecord, isTrue);
      expect(host.ok, isTrue);
      await resolver.fetchHostname('203.0.113.9', get: get);
      expect(calls, 1);
    });

    test('failure is honest unknown and not cached', () async {
      int calls = 0;
      Future<NetworkHttpResult> get(String url,
          {Duration timeout = const Duration(seconds: 8)}) async {
        calls++;
        return const NetworkHttpResult(errorKind: 'network');
      }

      final ExitRiskDetail risk =
          await resolver.fetchRisk('203.0.113.9', get: get);
      expect(risk.ok, isFalse);
      expect(risk.errorKind, 'network');
      expect(risk.riskScore, isNull);
      expect(risk.derivedTags, isEmpty);
      await resolver.fetchRisk('203.0.113.9', get: get);
      expect(calls, 2, reason: 'reopen may retry once; nothing auto-retries');
    });

    test('429 cools down: next call answers cooldown without querying',
        () async {
      int calls = 0;
      Future<NetworkHttpResult> get(String url,
          {Duration timeout = const Duration(seconds: 8)}) async {
        calls++;
        return const NetworkHttpResult(statusCode: 429, body: 'slow down');
      }

      final ExitRiskDetail first =
          await resolver.fetchRisk('203.0.113.9', get: get);
      expect(first.statusCode, 429);
      final ExitRiskDetail second =
          await resolver.fetchRisk('203.0.113.9', get: get);
      expect(second.errorKind, 'cooldown');
      expect(second.statusCode, 429);
      expect(calls, 1);
      // Cooldown is per source+IP: hostname (geojs) unaffected,
      // and another IP unaffected.
      final ExitHostnameDetail host =
          await resolver.fetchHostname('203.0.113.9', get: get);
      expect(host.errorKind, isNot('cooldown'));
      await resolver.fetchRisk('198.51.100.1', get: get);
      expect(calls, 3);
      // After the 20-minute minute-tier cooldown it may query again.
      clock = clock.add(const Duration(minutes: 21));
      await resolver.fetchRisk('203.0.113.9', get: get);
      expect(calls, 4);
    });

    test('concurrent same-IP calls single-flight', () async {
      int calls = 0;
      final Completer<NetworkHttpResult> pending =
          Completer<NetworkHttpResult>();
      Future<NetworkHttpResult> get(String url,
          {Duration timeout = const Duration(seconds: 8)}) {
        calls++;
        return pending.future;
      }

      final Future<ExitRiskDetail> a =
          resolver.fetchRisk('203.0.113.9', get: get);
      final Future<ExitRiskDetail> b =
          resolver.fetchRisk('203.0.113.9', get: get);
      pending.complete(const NetworkHttpResult(
        statusCode: 200,
        body: '{"ip":"203.0.113.9","risk":{"risk_score":3}}',
      ));
      expect((await a).riskScore, 3);
      expect((await b).riskScore, 3);
      expect(calls, 1);
    });
  });
}
