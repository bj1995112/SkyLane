/// Downloads the rule-sets and packages them into
/// `assets/rulesets/` so the APK ships with them built in and the
/// first connect needs no rule-set download — the whole point on
/// networks where the upstream hosts are unreachable without a
/// proxy.
///
/// Coverage is [bundledRulesetTargets]: every preset category from
/// the default source, the same categories as multi-source
/// variants, and the curated recommended custom sets. Downloads
/// race the mirror candidates (see `downloadBytesRacing`) eight at
/// a time; a required (default-source preset) failure fails the
/// build, an optional variant/recommended failure is skipped with
/// a warning so one dead upstream cannot break packaging.
///
/// Run by CI before `flutter build apk` (see
/// .github/workflows/build-apk.yml); can also be run locally:
///   dart run tool/bundle_rulesets.dart
///
/// The generated `.srs` files and `manifest.json` are git-ignored:
/// the repository never commits rule-set binaries, every build
/// fetches the current upstream copies.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'package:skylane/core/ruleset_updater.dart' show downloadBytesRacing;

Future<void> main() async {
  final targets = bundledRulesetTargets();
  final outDir = Directory(bundledRulesetAssetDir);
  await outDir.create(recursive: true);

  final entries = <BundledRulesetEntry>[];
  final skipped = <String>[];
  // Several tags share one upstream URL (a recommended custom set
  // and the same category's source variant): download and store
  // the bytes once, point every tag's manifest entry at that file.
  final byUrl = <String, Future<({String file, int size, String sha})>>{};
  var total = 0;
  var next = 0;

  Future<void> worker() async {
    while (next < targets.length) {
      final target = targets[next++];
      try {
        final shared = await (byUrl[target.url] ??= () async {
          final result = await downloadBytesRacing(
            target.url,
            timeout: const Duration(seconds: 30),
            maxRounds: 3,
            userAgent: 'SkyLane bundle-rulesets (build)',
            validate: (bytes) {
              final magicOk = bytes.length > 4 &&
                  bytes[0] == 0x53 &&
                  bytes[1] == 0x52 &&
                  bytes[2] == 0x53;
              if (!magicOk) {
                throw const FormatException('bad SRS magic');
              }
            },
          );
          final file = bundledRulesetFileName(target.tag);
          await File('${outDir.path}/$file')
              .writeAsBytes(result.bytes, flush: true);
          total += result.bytes.length;
          stdout.writeln('${target.tag}: ${result.bytes.length} bytes '
              'via ${result.host}');
          return (
            file: file,
            size: result.bytes.length,
            sha: sha256.convert(result.bytes).toString(),
          );
        }());
        entries.add(BundledRulesetEntry(
          tag: target.tag,
          file: shared.file,
          url: target.url,
          sizeBytes: shared.size,
          sha256: shared.sha,
        ));
      } catch (e) {
        if (target.required) rethrow;
        skipped.add(target.tag);
        stderr.writeln('WARN skipping optional ${target.tag}: $e');
      }
    }
  }

  await Future.wait(List.generate(8, (_) => worker()));
  entries.sort((a, b) => a.tag.compareTo(b.tag));

  final manifest = <String, dynamic>{
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'source': 'multi',
    'sets': entries.map((e) => e.toJson()).toList(),
  };
  await File('${outDir.path}/manifest.json').writeAsString(
    const JsonEncoder.withIndent('  ').convert(manifest),
    flush: true,
  );
  stdout.writeln(
    'Bundled ${entries.length}/${targets.length} rule-sets'
    '${skipped.isEmpty ? '' : ' (skipped ${skipped.length} optional: '
        '${skipped.join(', ')})'}, '
    '$total bytes total (${(total / 1024).toStringAsFixed(1)} KiB) '
    'into ${outDir.path}/',
  );
}
