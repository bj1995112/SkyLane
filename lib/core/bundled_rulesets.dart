/// Bundled rule-sets: `.srs` files packaged into the APK at build
/// time (CI runs `tool/bundle_rulesets.dart`, which downloads the
/// preset categories from the default source into
/// `assets/rulesets/` plus a `manifest.json`). On first launch /
/// first connect the app extracts them into the rule-set cache
/// directory, so connecting never has to download rule-sets first.
///
/// The repository itself does not commit `.srs` binaries; a local
/// build without the generated assets simply has no manifest and
/// falls back to the download path.
///
/// Upgrade rule: an app update may replace a cache file that still
/// matches the previously bundled copy (tracked in a sidecar meta
/// file), but never a file the user refreshed manually (its hash no
/// longer matches the bundled copy we installed).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'custom_ruleset.dart' show recommendedRulesets;
import 'presets.dart' show recommendedProfile;
import 'ruleset_sources.dart';

/// Asset directory (relative to the Flutter asset bundle).
const String bundledRulesetAssetDir = 'assets/rulesets';

/// One entry of the generated `manifest.json`.
class BundledRulesetEntry {
  const BundledRulesetEntry({
    required this.tag,
    required this.file,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final String tag;

  /// File name inside [bundledRulesetAssetDir] (sanitized tag).
  final String file;

  /// Upstream URL the bytes came from; only refs still pointing at
  /// this URL adopt the bundled copy.
  final String url;
  final int sizeBytes;
  final String sha256;

  factory BundledRulesetEntry.fromJson(Map<String, dynamic> json) =>
      BundledRulesetEntry(
        tag: '${json['tag']}',
        file: '${json['file']}',
        url: '${json['url']}',
        sizeBytes: (json['size'] as num?)?.toInt() ?? 0,
        sha256: '${json['sha256']}',
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tag': tag,
        'file': file,
        'url': url,
        'size': sizeBytes,
        'sha256': sha256,
      };
}

/// Parsed `assets/rulesets/manifest.json`.
class BundledRulesetManifest {
  const BundledRulesetManifest({
    required this.generatedAt,
    required this.source,
    required this.entries,
  });

  final DateTime? generatedAt;
  final String source;
  final List<BundledRulesetEntry> entries;

  int get totalBytes => entries.fold(0, (sum, e) => sum + e.sizeBytes);

  factory BundledRulesetManifest.fromJson(Map<String, dynamic> json) =>
      BundledRulesetManifest(
        generatedAt: DateTime.tryParse('${json['generatedAt']}'),
        source: '${json['source'] ?? 'sagernet'}',
        entries: (json['sets'] as List? ?? const <dynamic>[])
            .whereType<Map>()
            .map((e) => BundledRulesetEntry.fromJson(
                  e.map((k, v) => MapEntry(k.toString(), v)),
                ))
            .toList(),
      );
}

/// File name for [tag] inside the asset dir / cache dir. Tags may
/// contain characters that are awkward in asset paths (`!`, `@`).
String bundledRulesetFileName(String tag) =>
    '${tag.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}.srs';

enum BundledInstallStatus {
  /// No cache file existed; bundled copy written.
  installed,

  /// Previous bundled copy replaced by a newer bundled copy.
  upgraded,

  /// Cache already holds this exact bundled copy.
  current,

  /// Cache file differs from what we bundled (user refreshed it
  /// manually, or it predates bundling): left untouched.
  keptUserCopy,

  /// Asset missing/corrupt; nothing written.
  failed,
}

class BundledInstallResult {
  const BundledInstallResult({
    required this.entry,
    required this.status,
    required this.path,
    this.generatedAt,
  });

  final BundledRulesetEntry entry;
  final BundledInstallStatus status;

  /// When the bundled copy was fetched at build time.
  final DateTime? generatedAt;

  /// Cache file path for this tag (whether we wrote it or not).
  final String path;

  bool get usable =>
      status == BundledInstallStatus.installed ||
      status == BundledInstallStatus.upgraded ||
      status == BundledInstallStatus.current;
}

/// Loads one asset's bytes by bundle key; throws when absent.
/// Injected so the installer is testable without Flutter assets.
typedef AssetBytesLoader = Future<List<int>> Function(String key);

/// Extracts bundled rule-sets into [directoryPath] (the same cache
/// directory [HttpRulesetUpdater] writes to, files named
/// `<tag>.srs` to match `LocalRulesetUpdater.localPathFor`).
///
/// Returns an empty list when the build has no bundled manifest
/// (local build): callers fall back to downloading.
Future<List<BundledInstallResult>> installBundledRulesets({
  required String directoryPath,
  required AssetBytesLoader loadAsset,
}) async {
  final BundledRulesetManifest manifest;
  try {
    final bytes = await loadAsset('$bundledRulesetAssetDir/manifest.json');
    manifest = BundledRulesetManifest.fromJson(
      (jsonDecode(utf8.decode(bytes)) as Map)
          .map((k, v) => MapEntry(k.toString(), v)),
    );
  } catch (_) {
    return const <BundledInstallResult>[];
  }
  if (manifest.entries.isEmpty) return const <BundledInstallResult>[];

  final dir = Directory(directoryPath);
  await dir.create(recursive: true);
  final results = <BundledInstallResult>[];
  for (final entry in manifest.entries) {
    results.add(await _installOne(
      dir,
      entry,
      loadAsset,
      generatedAt: manifest.generatedAt,
    ));
  }
  return results;
}

Future<BundledInstallResult> _installOne(
  Directory dir,
  BundledRulesetEntry entry,
  AssetBytesLoader loadAsset, {
  DateTime? generatedAt,
}) async {
  // Manifest contents are build artifacts, but treat them as
  // untrusted anyway: the cache file name is the sanitized tag
  // (same rule as LocalRulesetUpdater.localPathFor, so adoption
  // still matches), and the asset file must be a plain basename.
  final String safeTag = sanitizeRulesetTagForFile(entry.tag);
  final target = File('${dir.path}/$safeTag.srs');
  final metaFile = File('${dir.path}/$safeTag.bundled.json');
  final bool assetNameSafe = entry.file.isNotEmpty &&
      !entry.file.contains('/') &&
      !entry.file.contains('\\') &&
      entry.file != '.' &&
      entry.file != '..';
  if (!assetNameSafe ||
      !isPathInsideDirectory(target.path, dir.path) ||
      !isPathInsideDirectory(metaFile.path, dir.path)) {
    return BundledInstallResult(
      entry: entry,
      status: BundledInstallStatus.failed,
      path: target.path,
      generatedAt: generatedAt,
    );
  }

  Future<String?> readMetaSha() async {
    try {
      final decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is Map) return decoded['sha256']?.toString();
    } catch (_) {}
    return null;
  }

  Future<void> writeMeta() async {
    await metaFile.writeAsString(
      jsonEncode(<String, dynamic>{
        'sha256': entry.sha256,
        'url': entry.url,
        'installedAt': DateTime.now().toIso8601String(),
      }),
      flush: true,
    );
  }

  BundledInstallResult result(BundledInstallStatus status) =>
      BundledInstallResult(
        entry: entry,
        status: status,
        path: target.path,
        generatedAt: generatedAt,
      );

  final metaSha = await readMetaSha();
  if (await target.exists()) {
    final currentSha = sha256.convert(await target.readAsBytes()).toString();
    if (currentSha == entry.sha256) {
      // Already the bundled copy (maybe adopted before meta existed).
      if (metaSha != entry.sha256) await writeMeta();
      return result(BundledInstallStatus.current);
    }
    if (metaSha == null || currentSha != metaSha) {
      // Not the copy we installed: user refreshed it (or it predates
      // bundling). Never overwrite a manual update.
      return result(BundledInstallStatus.keptUserCopy);
    }
    // Still our previous bundled copy: fall through and upgrade it.
  }

  final List<int> bytes;
  try {
    bytes = await loadAsset('$bundledRulesetAssetDir/${entry.file}');
  } catch (_) {
    return result(BundledInstallStatus.failed);
  }
  // Verify before writing: SRS magic + manifest hash.
  final magicOk = bytes.length > 4 &&
      bytes[0] == 0x53 &&
      bytes[1] == 0x52 &&
      bytes[2] == 0x53;
  if (!magicOk || sha256.convert(bytes).toString() != entry.sha256) {
    return result(BundledInstallStatus.failed);
  }
  final existed = await target.exists();
  final temp = File('${target.path}.tmp');
  await temp.writeAsBytes(bytes, flush: true);
  await temp.rename(target.path);
  await writeMeta();
  return result(
    existed ? BundledInstallStatus.upgraded : BundledInstallStatus.installed,
  );
}

/// One rule-set the build should bundle: cache [tag] + upstream
/// [url]. [required] sets (the default SagerNet preset) fail the
/// build when they cannot be fetched; optional ones are skipped
/// with a warning so one dead mirror cannot break packaging.
class BundledRulesetTarget {
  const BundledRulesetTarget({
    required this.tag,
    required this.url,
    required this.required,
  });

  final String tag;
  final String url;
  final bool required;
}

/// Everything worth shipping in the APK so first use needs no
/// download at all, even without a proxy:
///
///  - every preset category from the default source (required);
///  - the same categories as multi-source variants
///    (`geosite-cn@metacubex`, `@dustinwin`, `@loyalsoldier` where
///    that source publishes them), so switching/enabling another
///    source does not suddenly need the network;
///  - the curated recommended custom sets (`custom-*`), so
///    one-tap adding them works offline too.
///
/// Tags are unique; the installer writes `<tag>.srs` and the
/// engine adopts a copy only when the ref URL still matches.
List<BundledRulesetTarget> bundledRulesetTargets() {
  final targets = <String, BundledRulesetTarget>{};
  void add(String tag, String? url, {required bool required}) {
    if (url == null || url.isEmpty || targets.containsKey(tag)) return;
    targets[tag] = BundledRulesetTarget(tag: tag, url: url, required: required);
  }

  for (final ref in recommendedProfile().ruleSets) {
    add(ref.tag, ref.url, required: true);
    for (final source in const <String>[
      RulesetSource.metacubex,
      RulesetSource.dustinwin,
      RulesetSource.loyalsoldier,
    ]) {
      add('${ref.tag}@$source', rulesetUrlFor(source, ref.tag),
          required: false);
    }
  }
  for (final set in recommendedRulesets) {
    add(set.tag, set.url, required: false);
  }
  return targets.values.toList();
}
