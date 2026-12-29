import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/data/network_info.dart';

/// Fake HTTP layer keyed by URL substring; records every URL
/// hit so cache tests can prove geo providers were not
/// re-queried.
class FakeHttp {
  FakeHttp(this.handlers);

  final Map<String, Future<NetworkHttpResult> Function()> handlers;
  final List<String> hits = <String>[];

  Future<NetworkHttpResult> call(String url,
      {Duration timeout = const Duration(seconds: 5)}) {
    hits.add(url);
    for (final MapEntry<String, Future<NetworkHttpResult> Function()> e
        in handlers.entries) {
      if (url.contains(e.key)) return e.value();
    }
    return Future<NetworkHttpResult>.value(
        const NetworkHttpResult(statusCode: 404, body: ''));
  }

  int hitsContaining(String needle) =>
      hits.where((String u) => u.contains(needle)).length;
}

NetworkHttpResult ok(String body) =>
    NetworkHttpResult(statusCode: 200, body: body);
NetworkHttpResult status(int code) =>
    NetworkHttpResult(statusCode: code, body: '');

const String ipifyBody = '{"ip":"203.0.113.9"}';
const String whoBody = '{"success":true,"ip":"203.0.113.9",'
    '"country":"Japan","region":"Tokyo","city":"Tokyo",'
    '"connection":{"asn":2516,"isp":"KDDI"},'
    '"timezone":{"id":"Asia/Tokyo"}}';
const String freeBody = '{"ipVersion":4,"ipAddress":"203.0.113.9",'
    '"countryName":"Japan","countryCode":"JP","regionName":"Tokyo",'
    '"cityName":"Tokyo","asn":"2516","asnOrganization":"KDDI",'
    '"timeZones":["Asia/Tokyo"],"isProxy":true}';

void main() {
  final DateTime t0 = DateTime(2026, 12, 30, 1, 0);

  test('parseFreeIpApi extracts geo, asn, timezone; rejects garbage', () {
    final ExitIpDetail? d = parseFreeIpApi(freeBody);
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Japan');
    expect(d?.city, 'Tokyo');
    expect(d?.asn, 'AS2516');
    expect(d?.isp, 'KDDI');
    expect(d?.timezone, 'Asia/Tokyo');
    expect(d?.source, 'freeipapi.com');
    // Private / unknown: location fields null -> IP-only detail.
    final ExitIpDetail? priv = parseFreeIpApi(
        '{"ipAddress":"192.168.1.1","countryName":null,"cityName":null}');
    expect(priv?.ip, '192.168.1.1');
    expect(priv?.hasGeo, isFalse);
    expect(parseFreeIpApi('not json'), isNull);
    expect(parseFreeIpApi('{}'), isNull);
    // Free tier endpoint shape (paid /api/json form must not creep in).
    expect(freeIpApiUrl(), 'https://free.freeipapi.com/api/v1/json');
    expect(freeIpApiUrl('1.2.3.4'),
        'https://free.freeipapi.com/api/v1/json/1.2.3.4');
  });

  test('cache hit: same exit IP does not re-hit geo providers', () async {
    final ExitGeoCache cache = ExitGeoCache();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'ipwho.is': () async => ok(whoBody),
    });
    final ExitIpDetail? first =
        await resolveExitDetail(get: http.call, cache: cache, now: () => t0);
    expect(first?.country, 'Japan');
    expect(first?.geoFromCache, isFalse);
    expect(first?.geoFetchedAt, t0);
    expect(http.hitsContaining('ipwho.is'), 1);

    final ExitIpDetail? second = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(hours: 23)),
    );
    expect(second?.country, 'Japan');
    expect(second?.geoFromCache, isTrue);
    expect(second?.geoFetchedAt, t0);
    expect(http.hitsContaining('ipwho.is'), 1,
        reason: 'cached geo must not re-query ipwho.is');
    expect(http.hitsContaining('freeipapi'), 0);
    expect(
      second!.sourceStatuses
          .any((GeoSourceStatus s) => s.source == '本地缓存' && s.ok),
      isTrue,
    );

    // Past the 24h TTL the geo is queried again.
    final ExitIpDetail? third = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(hours: 25)),
    );
    expect(third?.geoFromCache, isFalse);
    expect(http.hitsContaining('ipwho.is'), 2);
  });

  test('degraded round keeps cached geo and exposes 429 reasons', () async {
    final ExitGeoCache cache = ExitGeoCache();
    cache.store(
      ExitIpDetail(
          ip: '203.0.113.9',
          country: 'Japan',
          city: 'Tokyo',
          source: 'ipwho.is',
          geoFetchedAt: t0),
      t0,
    );
    // Cache expired for the short-circuit, but a degraded round
    // within TTL is the merge case; use a fresh-but-bypassed
    // entry by expiring ipify instead: ipify fails, geo sources
    // 429, ipinfo reveals the IP only.
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => status(429),
      'ipwho.is': () async => status(429),
      'freeipapi': () async => status(429),
      'ipinfo.io': () async => ok('{"ip":"203.0.113.9"}'),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: cache,
      now: () => t0.add(const Duration(hours: 1)),
      raceDelay: const Duration(milliseconds: 1),
    );
    expect(d?.ip, '203.0.113.9');
    expect(d?.country, 'Japan',
        reason: 'degraded result must not overwrite cached geo');
    expect(d?.geoFromCache, isTrue);
    expect(d?.geoFetchedAt, t0);
    final Map<String, GeoSourceStatus> bySource = <String, GeoSourceStatus>{
      for (final GeoSourceStatus s in d!.sourceStatuses) s.source: s,
    };
    expect(bySource['ipwho.is']?.statusCode, 429);
    expect(bySource['ipwho.is']?.label, contains('HTTP 429'));
    expect(bySource['freeipapi.com']?.statusCode, 429);
    expect(bySource['ipinfo.io']?.errorKind, 'noGeo');
  });

  test('all sources fail: null detail, every reason reported', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async =>
          const NetworkHttpResult(errorKind: 'timeout'),
      'ipwho.is': () async => status(429),
      'freeipapi': () async => const NetworkHttpResult(errorKind: 'network'),
      'ipinfo.io': () async => ok('garbage'),
    });
    List<GeoSourceStatus> reported = const <GeoSourceStatus>[];
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 1),
      onStatuses: (List<GeoSourceStatus> s) => reported = s,
    );
    expect(d, isNull);
    expect(reported.length, 4);
    expect(
      reported.map((GeoSourceStatus s) => s.displayLine).join('；'),
      allOf(contains('超时'), contains('HTTP 429'), contains('网络错误'),
          contains('响应无法解析')),
    );
  });

  test('hedged race: slow ipwho, FreeIPAPI joins and wins', () async {
    final Completer<NetworkHttpResult> whoGate = Completer<NetworkHttpResult>();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'ipwho.is': () => whoGate.future,
      'freeipapi': () async => ok(freeBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 10),
    );
    expect(d?.source, 'freeipapi.com');
    expect(d?.country, 'Japan');
    expect(http.hitsContaining('freeipapi'), 1);
    expect(http.hits,
        contains('https://free.freeipapi.com/api/v1/json/203.0.113.9'));
    whoGate.complete(ok(whoBody)); // release the loser
  });

  test('fast ipwho success never starts FreeIPAPI', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => ok(ipifyBody),
      'ipwho.is': () async => ok(whoBody),
      'freeipapi': () async => ok(freeBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 50),
    );
    expect(d?.source, 'ipwho.is');
    expect(http.hitsContaining('freeipapi'), 0);
  });

  test('slow ipify: geo self-query starts after hedge and wins', () async {
    final Completer<NetworkHttpResult> ipifyGate =
        Completer<NetworkHttpResult>();
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () => ipifyGate.future,
      'ipwho.is': () async => ok(whoBody),
    });
    final ExitIpDetail? d = await resolveExitDetail(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
      raceDelay: const Duration(milliseconds: 10),
    );
    expect(d?.country, 'Japan');
    expect(http.hits, contains('https://ipwho.is/'));
    ipifyGate.complete(ok(ipifyBody));
  });

  test('baseline falls back ipify -> ipwho -> FreeIPAPI with reasons',
      () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => status(429),
      'api64.ipify.org': () async => ok('{"ip":"2001:db8::7"}'),
      'ipwho.is': () async => const NetworkHttpResult(errorKind: 'timeout'),
      'freeipapi': () async =>
          ok(freeBody.replaceAll('203.0.113.9', '198.51.100.7')),
    });
    final DirectBaseline b = await resolveDirectBaseline(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
    );
    expect(b.ip, '198.51.100.7');
    expect(b.ipv6, '2001:db8::7');
    expect(b.error, isNull);
    expect(b.sourceStatuses.length, 3);
    expect(b.sourceStatuses.first.label, contains('HTTP 429'));
  });

  test(
      'baseline all fail: error carries per-source reasons, leak '
      'finding repeats them', () async {
    final FakeHttp http =
        FakeHttp(<String, Future<NetworkHttpResult> Function()>{
      'api.ipify.org': () async => status(429),
      'api64.ipify.org': () async => status(503),
      'ipwho.is': () async => const NetworkHttpResult(errorKind: 'timeout'),
      'freeipapi': () async => status(500),
    });
    final DirectBaseline b = await resolveDirectBaseline(
      get: http.call,
      cache: ExitGeoCache(),
      now: () => t0,
    );
    expect(b.ip, isNull);
    expect(b.error, contains('api.ipify.org：HTTP 429'));
    expect(b.error, contains('ipwho.is：超时'));
    expect(b.error, contains('freeipapi.com：HTTP 500'));

    final LeakAssessment a = assessExitLeak(
      connected: true,
      expectsDirect: false,
      snapshot: NetworkSnapshot(
        exit: const ExitIpDetail(ip: '203.0.113.9', country: 'Japan'),
        baseline: b,
      ),
    );
    expect(a.level, LeakBadgeLevel.unknown);
    expect(
      a.findings.any((LeakFinding f) => f.detail.contains('HTTP 429')),
      isTrue,
    );
  });
}
