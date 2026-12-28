/// Rule-set update interface + implementations.
///
/// The app-level "一键更新规则集" flow is: [RulesetUpdater.check] →
/// [RulesetUpdater.download] → [RulesetUpdater.verify] →
/// [RulesetUpdater.atomicReplace]. [HttpRulesetUpdater] is the real
/// implementation (dart:io HttpClient, no extra dependency): HEAD for
/// the version stamp (ETag, falling back to Last-Modified), GET for
/// the bytes, SRS magic verification, atomic rename into place.
/// Downloads go direct; once the kernel is up the core itself also
/// refreshes remote sets via `download_detour`, this updater exists
/// so first launch / offline starts have a local copy.
library;

import 'dart:async';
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

/// Local-file side: cache paths, age-based check, magic verification
/// and atomic replace. [HttpRulesetUpdater] adds the network side.
///
/// [directoryPath] is the app-private directory holding cached `.srs`
/// files (provided by the platform layer).
class LocalRulesetUpdater extends RulesetUpdater {
  LocalRulesetUpdater({required this.directoryPath});

  final String directoryPath;

  String localPathFor(RuleSetRef ref) =>
      '$directoryPath/${ref.tag}.srs';

  @override
  Future<RulesetUpdateCheck> check(RuleSetRef ref) async {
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
    throw UnimplementedError(
      'use HttpRulesetUpdater for network downloads',
    );
  }

  @override
  Future<bool> verify(RuleSetRef ref, List<int> bytes) async {
    if (bytes.isEmpty) return false;
    if (ref.format == 'binary') {
      // sing-box .srs files start with the "SRS" magic followed by a
      // format-version byte (verified against SagerNet geosite sets:
      // 53 52 53 01 ...). Upstream publishes no hashes, so the ETag
      // is recorded as the version stamp instead.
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

/// Outcome of updating one rule-set in a batch.
class RulesetUpdateResult {
  const RulesetUpdateResult({
    required this.ref,
    required this.updated,
    this.error,
  });

  /// The reference after the attempt (new path/version when updated).
  final RuleSetRef ref;

  /// True when fresh bytes were downloaded and installed.
  final bool updated;

  /// Failure detail; null on success or when already current.
  final String? error;
}

/// Real network updater on dart:io [HttpClient].
///
/// - [check]: HEAD, version stamp = ETag (quotes stripped) or
///   Last-Modified; an update exists when there is no local copy or
///   the stamp differs from [RuleSetRef.version]. A failed HEAD falls
///   back to the age-based local check so the UI can still offer a
///   manual refresh.
/// - [download]: GET with redirect following, 30s timeouts, and a
///   size cap so a broken mirror cannot fill the disk.
/// - [update] is overridden to always fetch when the local copy is
///   missing, even if the stamp matches (stamp recorded but file
///   deleted).
class HttpRulesetUpdater extends LocalRulesetUpdater {
  HttpRulesetUpdater({
    required super.directoryPath,
    this.userAgent = 'SkyLane/0.1 (sing-box client)',
    this.timeout = const Duration(seconds: 30),
    this.maxBytes = 64 * 1024 * 1024,
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final String userAgent;
  final Duration timeout;

  /// Hard cap on one rule-set download (largest geosite set is a few
  /// MB; 64 MiB leaves generous headroom).
  final int maxBytes;

  final HttpClient Function() _clientFactory;

  Uri _uriFor(RuleSetRef ref) {
    final url = ref.url;
    if (url == null || url.isEmpty) {
      throw StateError('rule-set ${ref.tag} has no remote URL');
    }
    return Uri.parse(url);
  }

  Future<HttpClientResponse> _send(
    HttpClient client,
    String method,
    Uri uri,
  ) async {
    final request = await client.openUrl(method, uri).timeout(timeout);
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    request.followRedirects = true;
    request.maxRedirects = 5;
    return request.close().timeout(timeout);
  }

  String? _stampOf(HttpClientResponse response) {
    final etag = response.headers.value(HttpHeaders.etagHeader);
    if (etag != null && etag.isNotEmpty) {
      return etag.replaceAll('"', '').trim();
    }
    return response.headers.value(HttpHeaders.lastModifiedHeader);
  }

  @override
  Future<RulesetUpdateCheck> check(RuleSetRef ref) async {
    if (!ref.isRemote) {
      return RulesetUpdateCheck(
        ref: ref,
        hasUpdate: false,
        message: '本地规则集，无远程源',
      );
    }
    final local = File(ref.path ?? localPathFor(ref));
    final hasLocal = await local.exists();
    final client = _clientFactory();
    try {
      final response = await _send(client, 'HEAD', _uriFor(ref));
      await response.drain<void>();
      if (response.statusCode != HttpStatus.ok) {
        return RulesetUpdateCheck(
          ref: ref,
          hasUpdate: !hasLocal,
          message: '检查失败（HTTP ${response.statusCode}）',
        );
      }
      final stamp = _stampOf(response);
      final hasUpdate = !hasLocal || (stamp != null && stamp != ref.version);
      return RulesetUpdateCheck(
        ref: ref,
        hasUpdate: hasUpdate,
        remoteVersion: stamp,
        message: hasUpdate ? '有新版本' : '已是最新',
      );
    } catch (e) {
      // Offline / DNS failure: fall back to age-based local state.
      final fallback = await super.check(ref);
      return RulesetUpdateCheck(
        ref: ref,
        hasUpdate: fallback.hasUpdate,
        message: '网络检查失败（$e），按本地缓存判断',
      );
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<List<int>> download(RuleSetRef ref) async {
    final client = _clientFactory();
    try {
      final response = await _send(client, 'GET', _uriFor(ref));
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException(
          'HTTP ${response.statusCode} downloading ${ref.tag}',
          uri: _uriFor(ref),
        );
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > maxBytes) {
          throw StateError(
            'rule-set ${ref.tag} exceeds $maxBytes bytes, aborted',
          );
        }
      }
      return bytes;
    } finally {
      client.close(force: true);
    }
  }

  /// Download + verify + install, recording the HEAD stamp as the
  /// version. [force] skips the up-to-date short-circuit (manual
  /// "规则集更新" button).
  @override
  Future<RuleSetRef> update(RuleSetRef ref, {bool force = false}) async {
    if (!ref.isRemote) return ref;
    final result = await check(ref);
    final local = File(ref.path ?? localPathFor(ref));
    if (!force && !result.hasUpdate && await local.exists()) {
      // Still refresh path/updatedAt bookkeeping if missing.
      return ref.path == null
          ? ref.copyWith(path: local.path)
          : ref;
    }
    final bytes = await download(ref);
    if (!await verify(ref, bytes)) {
      throw StateError('rule-set ${ref.tag} failed verification');
    }
    return atomicReplace(
      ref,
      bytes,
      version: result.remoteVersion ?? ref.version,
    );
  }

  /// Batch update: every remote ref in [refs], failures isolated per
  /// set (one bad mirror never blocks the rest). Returns one result
  /// per input ref, in order.
  Future<List<RulesetUpdateResult>> updateAll(
    List<RuleSetRef> refs, {
    bool force = false,
  }) async {
    final results = <RulesetUpdateResult>[];
    for (final ref in refs) {
      if (!ref.isRemote) {
        results.add(RulesetUpdateResult(ref: ref, updated: false));
        continue;
      }
      try {
        final before = ref.version;
        final after = await update(ref, force: force);
        results.add(RulesetUpdateResult(
          ref: after,
          updated: force || after.version != before || ref.path == null,
        ));
      } catch (e) {
        results.add(RulesetUpdateResult(
          ref: ref,
          updated: false,
          error: e.toString(),
        ));
      }
    }
    return results;
  }
}
