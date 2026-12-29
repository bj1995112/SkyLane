/// Downloads the rule-sets and packages them into
/// `assets/rulesets/` so the APK ships with them built in and the
/// first connect needs no rule-set download — the whole point on
/// networks where the upstream hosts are unreachable without a
/// proxy.
///
/// Coverage by default is the default source (SagerNet, required)
/// plus the second recommended source (DustinWin variants and the
/// curated `custom-dustin-*` sets). MetaCubeX / Loyalsoldier
/// variants are deliberately NOT bundled: at the time of writing
/// they took the bundle from 55 tags / 44 unique downloads to
/// 100 tags / 82 unique downloads, for sources most users never
/// switch to, and the
/// app still downloads them on demand when a user does switch.
/// Pass `--all` to bundle every target from
/// [bundledRulesetTargets] again.
///
/// Lock file: `tool/rulesets.lock.json` (committed) pins tag, URL,
/// size and SHA-256 of every bundled set. When it exists, downloads
/// are verified against it and any drift fails the build — upstream
/// rule-sets change often, so a failure means "review and refresh
/// the lock", not "ship whatever arrived". Refresh with:
///
///   dart run tool/bundle_rulesets.dart --update-lock --primary-only
///
/// `--update-lock` requires `--primary-only` so lock bytes always
/// come from the canonical upstream URL, never a mirror relay.
/// Without a lock file the tool only warns (and CI uploads the
/// generated manifest as an artifact that can be committed as the
/// first lock).
///
/// `--verify-only` performs no network access: it re-hashes the
/// files already in `assets/rulesets/` against manifest.json and
/// the lock file. CI uses it on a ruleset-cache hit.
///
/// Downloads race the mirror candidates (see
/// `downloadBytesRacing`) eight at a time unless `--primary-only`
/// is given; a required (default-source preset) failure fails the
/// build, an optional variant failure is skipped with a warning so
/// one dead upstream cannot break packaging — unless a lock file
/// expects that set, in which case skipping also fails.
///
/// Run by CI before `flutter build apk` (see
/// .github/workflows/build-apk.yml); can also be run locally:
///   dart run tool/bundle_rulesets.dart
///
/// The generated `.srs` files and `manifest.json` are git-ignored:
/// the repository never commits rule-set binaries. The lock file
/// is the opposite: it must be committed.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:skylane/core/bundled_rulesets.dart';
import 'package:skylane/core/ruleset_updater.dart' show downloadBytesRacing;

const String _defaultLockPath = 'tool/rulesets.lock.json';

/// Default bundling scope: default source + second source only.
bool _inDefaultScope(BundledRulesetTarget target) =>
    target.required ||
    target.tag.endsWith('@dustinwin') ||
    target.tag.startsWith('custom-dustin-');

class _Options {
  bool all = false;
  bool primaryOnly = false;
  bool updateLock = false;
  bool verifyOnly = false;
  String lockPath = _defaultLockPath;
}

_Options _parseArgs(List<String> args) {
  final options = _Options();
  for (final arg in args) {
    switch (arg) {
      case '--all':
        options.all = true;
      case '--primary-only':
        options.primaryOnly = true;
      case '--update-lock':
        options.updateLock = true;
      case '--verify-only':
        options.verifyOnly = true;
      default:
        if (arg.startsWith('--lock=')) {
          options.lockPath = arg.substring('--lock='.length);
        } else {
          stderr.writeln('unknown argument: $arg');
          stderr.writeln('usage: dart run tool/bundle_rulesets.dart '
              '[--all] [--primary-only] [--update-lock] '
              '[--verify-only] [--lock=<path>]');
          exit(2);
        }
    }
  }
  if (options.updateLock && !options.primaryOnly) {
    stderr.writeln('--update-lock requires --primary-only: lock bytes '
        'must come from the canonical upstream URL, not a mirror.');
    exit(2);
  }
  if (options.verifyOnly && options.updateLock) {
    stderr.writeln('--verify-only and --update-lock are exclusive.');
    exit(2);
  }
  return options;
}

/// Lock entries keyed by tag, or null when no lock file exists.
Future<Map<String, BundledRulesetEntry>?> _readLock(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map || decoded['sets'] is! List) {
    throw FormatException('$path: not a rulesets lock file');
  }
  final entries = <String, BundledRulesetEntry>{};
  for (final raw in decoded['sets'] as List) {
    final entry = BundledRulesetEntry.fromJson(
      (raw as Map).map((k, v) => MapEntry(k.toString(), v)),
    );
    entries[entry.tag] = entry;
  }
  return entries;
}

String _lockJson(String scope, List<BundledRulesetEntry> entries) {
  final sorted = [...entries]..sort((a, b) => a.tag.compareTo(b.tag));
  return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
    'version': 1,
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'scope': scope,
    'sets': sorted.map((e) => e.toJson()).toList(),
  });
}

/// Compares downloaded [entries] with the lock; returns problems.
List<String> _lockProblems(
  Map<String, BundledRulesetEntry> lock,
  List<BundledRulesetEntry> entries,
) {
  final problems = <String>[];
  final byTag = {for (final e in entries) e.tag: e};
  for (final locked in lock.values) {
    final got = byTag[locked.tag];
    if (got == null) {
      problems.add('${locked.tag}: in lock file but not bundled '
          '(download skipped/failed or scope changed)');
    } else if (got.url != locked.url) {
      problems.add('${locked.tag}: URL changed '
          '${locked.url} -> ${got.url}');
    } else if (got.sha256 != locked.sha256) {
      problems.add('${locked.tag}: SHA-256 drift '
          'lock=${locked.sha256} downloaded=${got.sha256}');
    }
  }
  for (final entry in entries) {
    if (!lock.containsKey(entry.tag)) {
      problems.add('${entry.tag}: bundled but not in lock file');
    }
  }
  return problems;
}

Future<void> _verifyOnly(_Options options) async {
  final dir = Directory(bundledRulesetAssetDir);
  final manifestFile = File('${dir.path}/manifest.json');
  if (!await manifestFile.exists()) {
    stderr.writeln('verify-only: ${manifestFile.path} missing; '
        'run without --verify-only to download first.');
    exit(1);
  }
  final manifest = BundledRulesetManifest.fromJson(
    (jsonDecode(await manifestFile.readAsString()) as Map)
        .map((k, v) => MapEntry(k.toString(), v)),
  );
  final problems = <String>[];
  for (final entry in manifest.entries) {
    final file = File('${dir.path}/${entry.file}');
    if (!await file.exists()) {
      problems.add('${entry.tag}: ${entry.file} missing');
      continue;
    }
    final bytes = await file.readAsBytes();
    if (bytes.length != entry.sizeBytes ||
        sha256.convert(bytes).toString() != entry.sha256) {
      problems.add('${entry.tag}: file does not match manifest '
          'size/SHA-256');
    }
  }
  final lock = await _readLock(options.lockPath);
  if (lock == null) {
    stdout.writeln('WARN no lock file at ${options.lockPath}; '
        'verified against manifest only.');
  } else {
    problems.addAll(_lockProblems(lock, manifest.entries));
  }
  if (problems.isNotEmpty) {
    for (final problem in problems) {
      stderr.writeln('ERROR $problem');
    }
    exit(1);
  }
  stdout.writeln('Verified ${manifest.entries.length} bundled '
      'rule-sets in ${dir.path}/ against manifest'
      '${lock == null ? '' : ' and lock file'}.');
}

Future<void> main(List<String> args) async {
  final options = _parseArgs(args);
  if (options.verifyOnly) {
    await _verifyOnly(options);
    return;
  }

  final allTargets = bundledRulesetTargets();
  final targets = options.all
      ? allTargets
      : allTargets.where(_inDefaultScope).toList();
  final scope = options.all ? 'all' : 'default+dustinwin';
  stdout.writeln('Bundling ${targets.length}/${allTargets.length} '
      'rule-set targets (scope: $scope'
      '${options.primaryOnly ? ', primary URLs only' : ''}).');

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
            candidatesFor:
                options.primaryOnly ? (url) => <String>[url] : null,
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

  // Remove stale .srs files from a previous wider-scope run so the
  // APK never ships sets the manifest does not list.
  final keepFiles = entries.map((e) => e.file).toSet();
  await for (final entity in outDir.list()) {
    if (entity is File &&
        entity.path.endsWith('.srs') &&
        !keepFiles.contains(entity.uri.pathSegments.last)) {
      await entity.delete();
    }
  }

  final manifest = <String, dynamic>{
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'source': scope,
    'sets': entries.map((e) => e.toJson()).toList(),
  };
  await File('${outDir.path}/manifest.json').writeAsString(
    const JsonEncoder.withIndent('  ').convert(manifest),
    flush: true,
  );

  if (options.updateLock) {
    if (skipped.isNotEmpty) {
      stderr.writeln('ERROR refusing to write lock file: '
          '${skipped.length} optional sets were skipped '
          '(${skipped.join(', ')}); fix downloads and retry.');
      exit(1);
    }
    await File(options.lockPath)
        .writeAsString('${_lockJson(scope, entries)}\n', flush: true);
    stdout.writeln('Wrote lock file ${options.lockPath} '
        '(${entries.length} sets). Commit it.');
  } else {
    final lock = await _readLock(options.lockPath);
    if (lock == null) {
      stdout.writeln('WARN no lock file at ${options.lockPath}: '
          'bundled rule-sets are not pinned. Generate one with '
          '`dart run tool/bundle_rulesets.dart --update-lock '
          '--primary-only` and commit it.');
    } else {
      final problems = _lockProblems(lock, entries);
      if (problems.isNotEmpty) {
        for (final problem in problems) {
          stderr.writeln('ERROR $problem');
        }
        stderr.writeln('Bundled rule-sets drifted from '
            '${options.lockPath}. If this upstream update is '
            'intended, refresh the lock with --update-lock '
            '--primary-only and commit it in the same change.');
        exit(1);
      }
      stdout.writeln('All ${entries.length} bundled rule-sets '
          'match ${options.lockPath}.');
    }
  }

  stdout.writeln(
    'Bundled ${entries.length}/${targets.length} rule-sets'
    '${skipped.isEmpty ? '' : ' (skipped ${skipped.length} optional: '
        '${skipped.join(', ')})'}, '
    '$total bytes total (${(total / 1024).toStringAsFixed(1)} KiB) '
    'into ${outDir.path}/',
  );
}
