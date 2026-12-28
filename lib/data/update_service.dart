/// App update check + APK download against GitHub Releases.
///
/// Check is real (api.github.com latest release); download streams
/// the release APK asset to a local file with progress, and the
/// caller hands it to the platform installer
/// (KernelChannel.installApk / FileProvider). Nothing here pretends
/// a failed check means "already latest": failures surface as
/// [UpdateCheckResult.error] text for the UI to show verbatim.
library;

import 'dart:convert';
import 'dart:io';

import '../app/app_config.dart';

/// One downloadable APK asset of a release.
class ApkAsset {
  const ApkAsset({required this.name, required this.url, required this.size});

  final String name;
  final String url;

  /// Bytes, 0 when the release metadata does not say.
  final int size;
}

class UpdateInfo {
  const UpdateInfo({
    required this.tag,
    required this.htmlUrl,
    required this.isNewer,
    this.apk,
    this.notes = '',
  });

  final String tag;
  final String? htmlUrl;
  final bool isNewer;
  final ApkAsset? apk;
  final String notes;
}

class UpdateCheckResult {
  const UpdateCheckResult({this.info, this.error});

  final UpdateInfo? info;

  /// Human-readable failure (404 / HTTP / network), null on success.
  final String? error;

  bool get ok => info != null;

  /// One-line summary persisted as lastUpdateCheckResult.
  String get summary {
    final UpdateInfo? i = info;
    if (i == null) return error ?? '检查失败';
    if (i.isNewer) {
      return '发现新版本 ${i.tag}（当前 ${AppConfig.version}）';
    }
    return '已是最新版本（最新发布 ${i.tag}）';
  }
}

/// Numeric semver-ish comparison; `v1.2.3-custom.1` vs `0.1.0`.
/// Pre-release suffixes are ignored beyond the numeric core, which
/// matches how SkyLane tags its releases.
bool isNewerVersion(String tag, String current) {
  List<int> parse(String v) {
    final String core =
        v.trim().replaceFirst(RegExp(r'^v'), '').split('-').first;
    return core
        .split('.')
        .map((String p) =>
            int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }

  final List<int> a = parse(tag);
  final List<int> b = parse(current);
  for (int i = 0; i < a.length || i < b.length; i++) {
    final int x = i < a.length ? a[i] : 0;
    final int y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Picks the APK asset to install: prefers an arm64 release APK,
/// then any arm64 APK, then any `.apk`. Null when the release has
/// no APK asset (download then falls back to the release page).
ApkAsset? pickApkAsset(List<dynamic> assets) {
  final List<ApkAsset> apks = <ApkAsset>[];
  for (final Object? raw in assets) {
    if (raw is! Map) continue;
    final Map<String, dynamic> asset =
        raw.map((k, v) => MapEntry<String, dynamic>(k.toString(), v));
    final String name = asset['name']?.toString() ?? '';
    final String url = asset['browser_download_url']?.toString() ?? '';
    if (!name.toLowerCase().endsWith('.apk') || url.isEmpty) continue;
    apks.add(ApkAsset(
      name: name,
      url: url,
      size: (asset['size'] as num?)?.toInt() ?? 0,
    ));
  }
  if (apks.isEmpty) return null;
  int score(ApkAsset a) {
    final String n = a.name.toLowerCase();
    int s = 0;
    if (n.contains('arm64')) s += 4;
    if (n.contains('release')) s += 2;
    if (n.contains('debug')) s -= 2;
    if (n.contains('x86')) s -= 4;
    return s;
  }

  apks.sort((ApkAsset a, ApkAsset b) => score(b).compareTo(score(a)));
  return apks.first;
}

/// Parses a GitHub `releases/latest` JSON body. Split out for tests.
UpdateInfo parseReleaseJson(Map<String, dynamic> json,
    {String currentVersion = AppConfig.version}) {
  final String tag = json['tag_name']?.toString() ?? '';
  final Object? assets = json['assets'];
  return UpdateInfo(
    tag: tag,
    htmlUrl: json['html_url']?.toString(),
    isNewer: tag.isNotEmpty && isNewerVersion(tag, currentVersion),
    apk: assets is List ? pickApkAsset(assets) : null,
    notes: json['body']?.toString() ?? '',
  );
}

class UpdateService {
  UpdateService({HttpClient Function()? clientFactory})
      : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  static final Uri latestReleaseUri = Uri.https(
    'api.github.com',
    '/repos/bj1995112/SkyLane/releases/latest',
  );

  Future<UpdateCheckResult> checkLatest() async {
    final HttpClient client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final HttpClientRequest request = await client
          .getUrl(latestReleaseUri)
          .timeout(const Duration(seconds: 12));
      request.headers
          .set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'SkyLane/${AppConfig.version}',
      );
      final HttpClientResponse response =
          await request.close().timeout(const Duration(seconds: 12));
      final String body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 404) {
        return const UpdateCheckResult(
          error: '未找到发布信息（仓库可能暂无 Release 或不可公开访问）',
        );
      }
      if (response.statusCode != 200) {
        return UpdateCheckResult(error: '检查失败：HTTP ${response.statusCode}');
      }
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) {
        return const UpdateCheckResult(error: '发布信息不完整（无法解析）');
      }
      final UpdateInfo info = parseReleaseJson(
        decoded.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
      );
      if (info.tag.isEmpty) {
        return const UpdateCheckResult(error: '发布信息不完整（缺少版本号）');
      }
      return UpdateCheckResult(info: info);
    } catch (e) {
      return UpdateCheckResult(error: '检查失败：网络错误（$e）');
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads [asset] into [directory] (created if needed),
  /// reporting 0..1 progress (null fraction when size unknown).
  /// Writes to a `.part` file and renames on success so a killed
  /// download never leaves a half APK the installer would choke on.
  /// Throws on HTTP/network/size mismatch; caller shows the error.
  Future<File> downloadApk(
    ApkAsset asset,
    Directory directory, {
    void Function(double? fraction, int receivedBytes)? onProgress,
  }) async {
    await directory.create(recursive: true);
    final String safeName =
        asset.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final File part = File('${directory.path}/$safeName.part');
    final File target = File('${directory.path}/$safeName');
    final HttpClient client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final HttpClientRequest request =
          await client.getUrl(Uri.parse(asset.url));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'SkyLane/${AppConfig.version}',
      );
      // GitHub asset URLs redirect to signed storage; HttpClient
      // follows GET redirects by default.
      final HttpClientResponse response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException('下载失败：HTTP ${response.statusCode}');
      }
      final int total = asset.size > 0 ? asset.size : response.contentLength;
      int received = 0;
      final IOSink sink = part.openWrite();
      try {
        await for (final List<int> chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(
            total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : null,
            received,
          );
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (asset.size > 0 && received != asset.size) {
        throw HttpException(
          '下载不完整：收到 $received 字节，应为 ${asset.size} 字节',
        );
      }
      if (await target.exists()) await target.delete();
      return await part.rename(target.path);
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}
