/// Downloads the preset rule-sets and packages them into
/// `assets/rulesets/` so the APK ships with them built in and the
/// first connect needs no rule-set download.
///
/// Run by CI before `flutter build apk` (see
/// .github/workflows/build-apk.yml); can also be run locally:
///   dart run tool/bundle_rulesets.dart
///
/// The generated `.srs` files and `manifest.json` are git-ignored:
/// the repository never commits rule-set binaries, every build
/// fetches the current upstream copies. All preset categories are
/// bundled (including the default-disabled optional ones, so
/// enabling them later needs no download either). Total size is
/// ~0.2 MB.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/core/ruleset_sources.dart';

Future<List<int>> _download(String url) async {
  Object? lastError;
  for (final candidate in mirrorCandidatesFor(url)) {
    for (var attempt = 1; attempt <= 3; attempt++) {
      final client = HttpClient();
      try {
        final request = await client
            .getUrl(Uri.parse(candidate))
            .timeout(const Duration(seconds: 30));
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'SkyLane bundle-rulesets (build)',
        );
        final response = await request.close().timeout(
              const Duration(seconds: 30),
            );
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          lastError = 'HTTP ${response.statusCode} from $candidate';
          continue;
        }
        final bytes = <int>[];
        await for (final chunk in response.timeout(
          const Duration(seconds: 30),
        )) {
          bytes.addAll(chunk);
        }
        final magicOk = bytes.length > 4 &&
            bytes[0] == 0x53 &&
            bytes[1] == 0x52 &&
            bytes[2] == 0x53;
        if (!magicOk) {
          lastError = 'bad SRS magic from $candidate';
          continue;
        }
        return bytes;
      } catch (e) {
        lastError = e;
      } finally {
        client.close(force: true);
      }
    }
  }
  throw StateError('download failed for $url: $lastError');
}

Future<void> main() async {
  final profile = recommendedProfile();
  final outDir = Directory(bundledRulesetAssetDir);
  await outDir.create(recursive: true);

  final entries = <BundledRulesetEntry>[];
  var total = 0;
  for (final ref in profile.ruleSets) {
    final url = ref.url;
    if (url == null || url.isEmpty) continue;
    final bytes = await _download(url);
    final file = bundledRulesetFileName(ref.tag);
    await File('${outDir.path}/$file').writeAsBytes(bytes, flush: true);
    final entry = BundledRulesetEntry(
      tag: ref.tag,
      file: file,
      url: url,
      sizeBytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
    entries.add(entry);
    total += bytes.length;
    stdout.writeln('${ref.tag}: ${bytes.length} bytes');
  }

  final manifest = <String, dynamic>{
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'source': RulesetSource.sagernet,
    'sets': entries.map((e) => e.toJson()).toList(),
  };
  await File('${outDir.path}/manifest.json').writeAsString(
    const JsonEncoder.withIndent('  ').convert(manifest),
    flush: true,
  );
  stdout.writeln(
    'Bundled ${entries.length} rule-sets, $total bytes total '
    '(${(total / 1024).toStringAsFixed(1)} KiB) into ${outDir.path}/',
  );
}
