import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'temp_dir_cleanup.dart';

List<int> _srs(String marker) =>
    <int>[0x53, 0x52, 0x53, 0x01, ...utf8.encode(marker)];

/// Fake asset bundle holding one bundled set, versioned by [marker].
AssetBytesLoader _assets(String marker, {String tag = 'geosite-cn'}) {
  final bytes = _srs(marker);
  final entry = BundledRulesetEntry(
    tag: tag,
    file: bundledRulesetFileName(tag),
    url: 'https://example.com/$tag.srs',
    sizeBytes: bytes.length,
    sha256: sha256.convert(bytes).toString(),
  );
  final manifest = utf8.encode(jsonEncode(<String, dynamic>{
    'generatedAt': '2026-12-28T00:00:00Z',
    'source': 'sagernet',
    'sets': <Map<String, dynamic>>[entry.toJson()],
  }));
  return (key) async {
    if (key.endsWith('manifest.json')) return manifest;
    if (key.endsWith(entry.file)) return bytes;
    throw StateError('no asset $key');
  };
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skylane-bundled-');
  });

  tearDown(() async {
    await dir.deleteTemp();
  });

  test('fresh install extracts bundled copy', () async {
    final results = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v1'),
    );
    expect(results, hasLength(1));
    expect(results.single.status, BundledInstallStatus.installed);
    expect(results.single.usable, isTrue);
    expect(
      await File('${dir.path}/geosite-cn.srs').readAsBytes(),
      _srs('v1'),
    );
  });

  test('same bundle again is current, newer bundle upgrades', () async {
    await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v1'),
    );
    final again = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v1'),
    );
    expect(again.single.status, BundledInstallStatus.current);

    final upgraded = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v2'),
    );
    expect(upgraded.single.status, BundledInstallStatus.upgraded);
    expect(
      await File('${dir.path}/geosite-cn.srs').readAsBytes(),
      _srs('v2'),
    );
  });

  test('manually updated copy is never overwritten', () async {
    await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v1'),
    );
    // User hits 一键更新: updater replaces the file directly.
    await File('${dir.path}/geosite-cn.srs').writeAsBytes(_srs('manual'));
    final results = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v2'),
    );
    expect(results.single.status, BundledInstallStatus.keptUserCopy);
    expect(results.single.usable, isFalse);
    expect(
      await File('${dir.path}/geosite-cn.srs').readAsBytes(),
      _srs('manual'),
    );
  });

  test('pre-existing cache without meta is kept', () async {
    await File('${dir.path}/geosite-cn.srs').writeAsBytes(_srs('old'));
    final results = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: _assets('v1'),
    );
    expect(results.single.status, BundledInstallStatus.keptUserCopy);
    expect(
      await File('${dir.path}/geosite-cn.srs').readAsBytes(),
      _srs('old'),
    );
  });

  test('no manifest (local build) degrades to empty', () async {
    final results = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: (key) async => throw StateError('missing'),
    );
    expect(results, isEmpty);
  });

  test('corrupt asset bytes are rejected', () async {
    final good = _assets('v1');
    final results = await installBundledRulesets(
      directoryPath: dir.path,
      loadAsset: (key) async =>
          key.endsWith('manifest.json') ? good(key) : _srs('tampered'),
    );
    expect(results.single.status, BundledInstallStatus.failed);
    expect(await File('${dir.path}/geosite-cn.srs').exists(), isFalse);
  });
}
