/// Rule-set update interface (route D).
///
/// The app-level "一键更新规则集" flow is: [RulesetUpdater.check] →
/// [RulesetUpdater.download] → [RulesetUpdater.verify] →
/// [RulesetUpdater.atomicReplace]. Only the local-file side is
/// implemented here; the network download is left as a TODO for the
/// platform layer (it needs the app's HTTP client / proxy detour
/// decisions), but the signatures are final.
library;

import 'dart:io';

import 'models.dart';

/// Result of checking whether a rule-set has a newer version upstream.
class RulesetUpdateCheck {
  const RulesetUpdateCheck({
    required this.ref,
    required this.hasUpdate,
    this.remoteVersion,
    this.message,
  });

  final RuleSetRef ref;
  final bool hasUpdate;

  /// Version stamp seen upstream (ETag / Last-Modified / commit), if any.
  final String? remoteVersion;

  /// Human-readable detail for the UI.
  final String? message;
}

/// Abstract rule-set updater. Implementations must guarantee that a
/// failed download/verify never destroys the currently working copy.
abstract class RulesetUpdater {
  /// Checks upstream for a newer copy of [ref] without downloading it.
  Future<RulesetUpdateCheck> check(RuleSetRef ref);

  /// Downloads the raw rule-set bytes for [ref].
  Future<List<int>> download(RuleSetRef ref);

  /// Verifies downloaded [bytes] (format sanity, optional checksum).
  /// Returns false instead of throwing on corrupt data.
  Future<bool> verify(RuleSetRef ref, List<int> bytes);

  /// Atomically replaces the local copy with [bytes] and returns the
  /// updated reference (local [RuleSetRef.path], [RuleSetRef.version]
  /// and [RuleSetRef.updatedAt] filled in).
  Future<RuleSetRef> atomicReplace(
    RuleSetRef ref,
    List<int> bytes, {
    String? version,
  });

  /// Convenience one-tap flow: check → download → verify → replace.
  /// Returns the (possibly unchanged) reference.
  Future<RuleSetRef> update(RuleSetRef ref) async {
    final result = await check(ref);
    if (!result.hasUpdate) return ref;
    final bytes = await download(ref);
    if (!await verify(ref, bytes)) {
      throw StateError('rule-set ${ref.tag} failed verification');
    }
    return atomicReplace(ref, bytes, version: result.remoteVersion);
  }
}

/// Local-file implementation skeleton.
///
/// [directoryPath] is the app-private directory holding cached `.srs`
/// files (provided by the platform layer). Network operations are TODO:
/// [check] currently reports an update whenever the local copy is
/// missing or older than [RuleSetRef.updateIntervalHours], and
/// [download] throws until the platform HTTP client is wired in.
class LocalRulesetUpdater extends RulesetUpdater {
  LocalRulesetUpdater({required this.directoryPath});

  final String directoryPath;

  String localPathFor(RuleSetRef ref) =>
      '$directoryPath/${ref.tag}.srs';

  @override
  Future<RulesetUpdateCheck> check(RuleSetRef ref) async {
    // TODO(platform): HEAD request against ref.url comparing
    // ETag/Last-Modified with ref.version. Until then, age-based check.
    final file = File(ref.path ?? localPathFor(ref));
    if (!await file.exists()) {
      return RulesetUpdateCheck(
        ref: ref,
        hasUpdate: ref.isRemote,
        message: '本地无缓存',
      );
    }
    if (ref.updateIntervalHours <= 0) {
      return RulesetUpdateCheck(ref: ref, hasUpdate: false);
    }
    final age = DateTime.now().difference(await file.lastModified());
    return RulesetUpdateCheck(
      ref: ref,
      hasUpdate: age.inHours >= ref.updateIntervalHours,
      message: '本地缓存 ${age.inHours} 小时前更新',
    );
  }

  @override
  Future<List<int>> download(RuleSetRef ref) {
    // TODO(platform): fetch ref.url via the app HTTP client, honouring
    // ref.downloadDetour (direct vs proxy pool) once nodes are up.
    throw UnimplementedError(
      'ruleset download is wired up by the platform layer',
    );
  }

  @override
  Future<bool> verify(RuleSetRef ref, List<int> bytes) async {
    if (bytes.isEmpty) return false;
    if (ref.format == 'binary') {
      // sing-box .srs files start with the "SRS" magic followed by a
      // format-version byte. TODO: confirm magic against the bundled
      // core version and add checksum verification when upstream
      // publishes hashes.
      return bytes.length > 4 &&
          bytes[0] == 0x53 && // S
          bytes[1] == 0x52 && // R
          bytes[2] == 0x53; // S
    }
    // Source (JSON) rule-sets must at least look like JSON.
    final head = String.fromCharCodes(bytes.take(64)).trimLeft();
    return head.startsWith('{');
  }

  @override
  Future<RuleSetRef> atomicReplace(
    RuleSetRef ref,
    List<int> bytes, {
    String? version,
  }) async {
    final target = File(localPathFor(ref));
    await target.parent.create(recursive: true);
    // Write to a temp file in the same directory, then rename over the
    // target: a crash mid-write can never leave a truncated rule-set.
    final temp = File('${target.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(target.path);
    return ref.copyWith(
      path: target.path,
      version: version ?? ref.version,
      updatedAt: DateTime.now(),
    );
  }
}
