/// Release-batch tests: in-app update SHA-256 verification +
/// versionCode comparison (fail-closed), and the WebDAV plain-http
/// strong-warning gate helpers.
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/data/update_service.dart';
import 'package:skylane/data/webdav_sync.dart';

import 'temp_dir_cleanup.dart';

void main() {
  group('versionCode comparison', () {
    test('parses versionCode from CI release notes', () {
      expect(
        parseRemoteVersionCode(
            'SkyLane v0.2.0（versionName 0.2.0，versionCode 7）'),
        7,
      );
      expect(parseRemoteVersionCode('versionCode: 12'), 12);
      expect(parseRemoteVersionCode('no code here'), isNull);
      expect(parseRemoteVersionCode('versionCode 0'), isNull);
    });

    test('versionCode is authoritative when known', () {
      // Same versionName, higher code: a re-release IS an update.
      expect(
        isNewerRelease('v0.1.0', '0.1.0',
            remoteVersionCode: 2, currentBuildNumber: 1),
        isTrue,
      );
      // Higher versionName but lower/equal code: Android would
      // refuse it, so it is not offered as an update.
      expect(
        isNewerRelease('v9.9.9', '0.1.0',
            remoteVersionCode: 1, currentBuildNumber: 1),
        isFalse,
      );
      expect(
        isNewerRelease('v9.9.9', '0.1.0',
            remoteVersionCode: 1, currentBuildNumber: 5),
        isFalse,
      );
    });

    test('falls back to versionName without a remote code', () {
      expect(isNewerRelease('v0.2.0', '0.1.0'), isTrue);
      expect(isNewerRelease('v0.1.0', '0.1.0'), isFalse);
    });

    test('parseReleaseJson uses notes versionCode', () {
      final UpdateInfo info = parseReleaseJson(
        <String, dynamic>{
          'tag_name': 'v0.1.0',
          'body': 'SkyLane v0.1.0（versionName 0.1.0，versionCode 3）',
          'assets': <dynamic>[],
        },
        currentVersion: '0.1.0',
        currentBuildNumber: 1,
      );
      expect(info.remoteVersionCode, 3);
      expect(info.isNewer, isTrue);
    });
  });

  group('checksum parsing', () {
    final String hex = 'a' * 64;

    test('sha256sum line, bare digest, wrong-file line ignored', () {
      expect(
        parseSha256File('$hex  SkyLane-v1-arm64-release.apk\n',
            expectedFileName: 'SkyLane-v1-arm64-release.apk'),
        hex,
      );
      expect(parseSha256File('$hex\n'), hex);
      expect(
        parseSha256File('${'b' * 64}  other.apk\n$hex  mine.apk\n',
            expectedFileName: 'mine.apk'),
        hex,
      );
      expect(parseSha256File('not a checksum'), isNull);
    });

    test('asset digest field', () {
      expect(parseAssetDigest('sha256:${hex.toUpperCase()}'), hex);
      expect(parseAssetDigest('md5:$hex'), isNull);
      expect(parseAssetDigest(null), isNull);
    });

    test('pickApkAsset carries digest and .sha256 asset', () {
      final ApkAsset? apk = pickApkAsset(<dynamic>[
        <String, dynamic>{
          'name': 'SkyLane-v0.2.0-arm64-release.apk',
          'browser_download_url': 'https://example.com/app.apk',
          'size': 42,
          'digest': 'sha256:$hex',
        },
        <String, dynamic>{
          'name': 'SkyLane-v0.2.0-arm64-release.apk.sha256',
          'browser_download_url': 'https://example.com/app.apk.sha256',
          'size': 90,
        },
      ]);
      expect(apk?.sha256Digest, hex);
      expect(apk?.sha256Url, 'https://example.com/app.apk.sha256');
      expect(apk?.hasChecksum, isTrue);
    });
  });

  group('downloadApk SHA-256 verification', () {
    late HttpServer server;
    late Directory dir;
    final List<int> payload = List<int>.filled(8192, 9);
    late String payloadSha;
    String checksumBody = '';

    setUp(() async {
      payloadSha = sha256.convert(payload).toString();
      checksumBody = '$payloadSha  app.apk\n';
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) {
        if (request.uri.path.endsWith('.sha256')) {
          request.response
            ..statusCode = 200
            ..write(checksumBody)
            ..close();
        } else {
          request.response
            ..statusCode = 200
            ..add(payload)
            ..close();
        }
      });
      dir = await Directory.systemTemp.createTemp('skylane-release-');
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.deleteTemp();
    });

    ApkAsset asset({String? digest, bool withChecksumFile = false}) => ApkAsset(
          name: 'app.apk',
          url: 'http://127.0.0.1:${server.port}/app.apk',
          size: payload.length,
          sha256Digest: digest,
          sha256Url: withChecksumFile
              ? 'http://127.0.0.1:${server.port}/app.apk.sha256'
              : null,
        );

    test('matching digest downloads and renames', () async {
      final File file =
          await UpdateService().downloadApk(asset(digest: payloadSha), dir);
      expect(await file.length(), payload.length);
      expect(await File('${file.path}.part').exists(), isFalse);
    });

    test('matching .sha256 file downloads', () async {
      final File file =
          await UpdateService().downloadApk(asset(withChecksumFile: true), dir);
      expect(await file.exists(), isTrue);
    });

    test('mismatched digest refuses and leaves no APK', () async {
      await expectLater(
        UpdateService().downloadApk(asset(digest: 'b' * 64), dir),
        throwsA(isA<HttpException>()),
      );
      expect(await File('${dir.path}/app.apk').exists(), isFalse);
      expect(await File('${dir.path}/app.apk.part').exists(), isFalse);
    });

    test('no checksum source refuses before installing', () async {
      await expectLater(
        UpdateService().downloadApk(asset(), dir),
        throwsA(isA<HttpException>()),
      );
      expect(await File('${dir.path}/app.apk').exists(), isFalse);
    });

    test('digest vs .sha256 disagreement refuses', () async {
      checksumBody = '${'c' * 64}  app.apk\n';
      await expectLater(
        UpdateService().downloadApk(
          asset(digest: payloadSha, withChecksumFile: true),
          dir,
        ),
        throwsA(isA<HttpException>()),
      );
      expect(await File('${dir.path}/app.apk').exists(), isFalse);
    });
  });

  group('webdav plain-http warning gate', () {
    test('detects http only', () {
      expect(webDavUrlIsPlainHttp('http://dav.example.com/files/'), isTrue);
      expect(webDavUrlIsPlainHttp(' HTTP://192.168.1.2:5005/ '), isTrue);
      expect(webDavUrlIsPlainHttp('https://dav.example.com/'), isFalse);
      expect(webDavUrlIsPlainHttp('dav.example.com'), isFalse);
      expect(webDavUrlIsPlainHttp(''), isFalse);
    });

    test('warning copy names the actual risks', () {
      expect(webDavPlainHttpWarning, contains('明文'));
      expect(webDavPlainHttpWarning, contains('订阅链接'));
      expect(webDavPlainHttpWarning, contains('https'));
    });
  });
}
