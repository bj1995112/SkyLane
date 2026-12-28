import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/data/qr_scanner.dart';
import 'package:skylane/ui/pages/qr_scan_page.dart';
import 'package:skylane/ui/widgets/qr_share.dart';

const String _link = 'vless://00000000-0000-4000-8000-000000000001'
    '@example.com:443?encryption=none&security=tls#node';

Widget _host(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  group('qr scan seam', () {
    test('firstScannedText picks first non-empty trimmed value', () {
      expect(firstScannedText(<String?>[null, '', '  ', ' $_link ']), _link);
      expect(firstScannedText(<String?>[null, '']), isNull);
      expect(firstScannedText(const <String?>[]), isNull);
    });

    testWidgets('UnavailableQrScanner asks for manual paste', (
      WidgetTester tester,
    ) async {
      QrScanOutcome? outcome;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                outcome = await const UnavailableQrScanner().scan(context);
              },
              child: const Text('scan'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('scan'));
      await tester.pump();
      expect(outcome?.manualPaste, isTrue);
      expect(outcome?.text, isNull);
    });

    testWidgets('scan page offers manual paste exit', (
      WidgetTester tester,
    ) async {
      QrScanOutcome? outcome;
      bool done = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  outcome = await const MobileQrScanner().scan(context);
                  done = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      // Not pumpAndSettle: the camera placeholder may keep a
      // progress indicator animating (no camera in tests).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('扫码导入'), findsOneWidget);
      expect(find.text('手动粘贴链接'), findsWidgets);
      await tester.tap(find.text('手动粘贴链接').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(done, isTrue);
      expect(outcome?.manualPaste, isTrue);
    });
  });

  group('qr share', () {
    testWidgets('QrShareCard renders a QR image for a node link', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_host(const QrShareCard(data: _link)));
      await tester.pump();
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.textContaining('无法生成二维码'), findsNothing);
    });

    testWidgets('QrShareCard degrades honestly on over-long payload', (
      WidgetTester tester,
    ) async {
      // Beyond QR version 40 capacity at error-correction M.
      final String huge = 'https://example.com/sub?token=${'a' * 4000}';
      await tester.pumpWidget(_host(QrShareCard(data: huge)));
      await tester.pump();
      expect(find.textContaining('链接过长，无法生成二维码'), findsOneWidget);
    });

    testWidgets('share sheet shows QR, link and copies it', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      await tester.pumpWidget(
        _host(
          Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => showQrShareSheet(
                context,
                title: '分享节点',
                subtitle: 'node',
                data: _link,
                copyLabel: '复制节点链接',
                copiedMessage: '已复制',
                warning: '链接内含节点凭据，请勿公开传播。',
              ),
              child: const Text('share'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('share'));
      await tester.pumpAndSettle();
      expect(find.byType(QrShareCard), findsOneWidget);
      expect(find.text(_link), findsOneWidget);
      await tester.tap(find.text('复制节点链接'));
      await tester.pump();
      expect(copied, _link);
      expect(find.text('已复制'), findsOneWidget);
    });
  });
}
