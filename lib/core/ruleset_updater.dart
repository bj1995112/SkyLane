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
import 'ruleset_sources.dart' show mirrorCandidatesFor;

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
    String? source,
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

  String localPathFor(RuleSetRef ref) => '$directoryPath/${ref.tag}.srs';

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
    throw UnimplementedError('use HttpRulesetUpdater for network downloads');
  }

  @override
  Future<bool> verify(RuleSetRef ref, List<int> bytes) async {
    if (bytes.isEmpty) return false;
    if (ref.format == 'binary') {
      // .srs magic "SRS" + version byte (53 52 53 01 ...).
      return bytes.length > 4 &&
          bytes[0] == 0x53 &&
          bytes[1] == 0x52 &&
          bytes[2] == 0x53;
    }
    final head = String.fromCharCodes(bytes.take(64)).trimLeft();
    return head.startsWith('{');
  }

  @override
  Future<RuleSetRef> atomicReplace(
    RuleSetRef ref,
    List<int> bytes, {
    String? version,
    String? source,
  }) async {
    final target = File(localPathFor(ref));
    await target.parent.create(recursive: true);
    final temp = File('${target.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(target.path);
    return ref.copyWith(
      path: target.path,
      version: version ?? ref.version,
      updatedAt: DateTime.now(),
      sizeBytes: bytes.length,
      lastSource: source ?? ref.lastSource,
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

  final RuleSetRef ref;
  final bool updated;
  final String? error;
}

/// Real network updater on dart:io [HttpClient], with mirror
/// fallback (primary raw URL, then verified CDN mirrors).
class HttpRulesetUpdater extends LocalRulesetUpdater {
  HttpRulesetUpdater({
    required super.directoryPath,
    this.userAgent = 'SkyLane/0.1 (sing-box client)',
    this.timeout = const Duration(seconds: 30),
    this.maxBytes = 64 * 1024 * 1024,
    HttpClient Function()? clientFactory,
    List<String> Function(String url)? candidatesFor,
  })  : _clientFactory = clientFactory ?? HttpClient.new,
        _candidatesFor = candidatesFor ?? mirrorCandidatesFor;

  final String userAgent;
  final Duration timeout;
  final int maxBytes;
  final HttpClient Function() _clientFactory;
  final List<String> Function(String url) _candidatesFor;

  Uri _uriFor(RuleSetRef ref) {
    final url = ref.url;
    if (url == null || url.isEmpty) {
      throw StateError('rule-set ${ref.tag} has no remote URL');
    }
    return Uri.parse(url);
  }

  List<Uri> _candidateUris(RuleSetRef ref) =>
      _candidatesFor(_uriFor(ref).toString()).map(Uri.parse).toList();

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
    Object? lastError;
    for (final uri in _candidateUris(ref)) {
      final client = _clientFactory();
      try {
        final response = await _send(client, 'HEAD', uri);
        await response.drain<void>().timeout(timeout);
        if (response.statusCode != HttpStatus.ok) {
          lastError = 'HTTP ${response.statusCode} (${uri.host})';
          continue;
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
        lastError = e;
      } finally {
        client.close(force: true);
      }
    }
    final fallback = await super.check(ref);
    return RulesetUpdateCheck(
      ref: ref,
      hasUpdate: fallback.hasUpdate,
      message: '网络检查失败（$lastError），按本地缓存判断',
    );
  }

  @override
  Future<List<int>> download(RuleSetRef ref) async =>
      (await downloadWithSource(ref)).bytes;

  /// Download trying primary then mirrors; reports serving host.
  Future<({List<int> bytes, String source})> downloadWithSource(
    RuleSetRef ref,
  ) async {
    Object? lastError;
    for (final uri in _candidateUris(ref)) {
      final client = _clientFactory();
      try {
        final response = await _send(client, 'GET', uri);
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>().timeout(timeout);
          lastError = HttpException(
            'HTTP ${response.statusCode} downloading ${ref.tag}',
            uri: uri,
          );
          continue;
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
        if (!await verify(ref, bytes)) {
          lastError = StateError('${uri.host} 返回内容校验失败');
          continue;
        }
        return (bytes: bytes, source: uri.host);
      } catch (e) {
        lastError = e;
      } finally {
        client.close(force: true);
      }
    }
    throw StateError('规则集 ${ref.tag} 所有下载源均失败：$lastError');
  }

  @override
  Future<RuleSetRef> update(RuleSetRef ref, {bool force = false}) async {
    if (!ref.isRemote) return ref;
    final result = await check(ref);
    final local = File(ref.path ?? localPathFor(ref));
    if (!force && !result.hasUpdate && await local.exists()) {
      return ref.path == null ? ref.copyWith(path: local.path) : ref;
    }
    final downloaded = await downloadWithSource(ref);
    return atomicReplace(
      ref,
      downloaded.bytes,
      version: result.remoteVersion ?? ref.version,
      source: downloaded.source,
    );
  }

  /// Batch update with per-set failure isolation and progress.
  ///
  /// Runs [concurrency] downloads in parallel: sequential updates
  /// meant one blocked mirror (30s timeouts, several candidates)
  /// multiplied by every set, which could stall first connect for
  /// many minutes. Result order matches [refs].
  Future<List<RulesetUpdateResult>> updateAll(
    List<RuleSetRef> refs, {
    bool force = false,
    int concurrency = 6,
    void Function(int done, int total, String tag)? onProgress,
  }) async {
    final results = List<RulesetUpdateResult?>.filled(refs.length, null);
    var next = 0;
    var done = 0;
    Future<void> worker() async {
      while (next < refs.length) {
        final index = next++;
        final ref = refs[index];
        onProgress?.call(done, refs.length, ref.tag);
        if (!ref.isRemote) {
          results[index] = RulesetUpdateResult(ref: ref, updated: false);
        } else {
          try {
            final before = ref.version;
            final after = await update(ref, force: force);
            results[index] = RulesetUpdateResult(
              ref: after,
              updated: force || after.version != before || ref.path == null,
            );
          } catch (e) {
            results[index] = RulesetUpdateResult(
              ref: ref,
              updated: false,
              error: e.toString(),
            );
          }
        }
        done++;
        onProgress?.call(done, refs.length, ref.tag);
      }
    }

    final workers = concurrency.clamp(1, refs.isEmpty ? 1 : refs.length);
    await Future.wait(List.generate(workers, (_) => worker()));
    return results.cast<RulesetUpdateResult>();
  }
}
