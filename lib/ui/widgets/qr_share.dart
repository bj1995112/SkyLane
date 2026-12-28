import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/app_theme.dart';
import 'common_widgets.dart';

/// QR code for a share payload (node link / subscription URL),
/// rendered by `qr_flutter` on a white card in both themes: scanners
/// need the dark-on-light contrast and quiet zone, so this surface
/// deliberately ignores the palette. Payloads too long to encode
/// (QrVersions.auto tops out at version 40) degrade to an honest
/// message; the copy-link path below the code still works.
class QrShareCard extends StatelessWidget {
  const QrShareCard({super.key, required this.data, this.size = 224});

  final String data;
  final double size;

  /// qr_flutter's errorStateBuilder does not catch over-long
  /// payloads: validation passes and the painter throws
  /// InputTooLongException during layout. Probe the encoder first
  /// (same version/correction the view uses) so the fallback below
  /// is what actually renders.
  bool get _encodable {
    try {
      QrImage(QrCode.fromData(
        data: data,
        errorCorrectLevel: QrErrorCorrectLevel.M,
      ));
      return true;
    } on InputTooLongException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: _encodable ? _qrImageView() : _tooLong(),
    );
  }

  Widget _tooLong() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(AppSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.qr_code_2_outlined, size: 40, color: AppColors.black45),
            SizedBox(height: AppSpacing.sm),
            Text(
              '链接过长，无法生成二维码\n请复制链接分享',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: AppColors.black54, fontSize: AppType.bodyCompact),
            ),
          ],
        ),
      ),
    );
  }

  Widget _qrImageView() {
    return QrImageView(
      data: data,
      version: QrVersions.auto,
      // M balances density against scan tolerance for the long
      // vmess/vless payloads; L would be sparser but brittle.
      errorCorrectionLevel: QrErrorCorrectLevel.M,
      padding: EdgeInsets.zero,
      backgroundColor: AppColors.white,
      eyeStyle: const QrEyeStyle(
        eyeShape: QrEyeShape.square,
        color: AppColors.black,
      ),
      dataModuleStyle: const QrDataModuleStyle(
        dataModuleShape: QrDataModuleShape.square,
        color: AppColors.black,
      ),
      semanticsLabel: '分享二维码',
      errorStateBuilder: (BuildContext context, Object? error) => _tooLong(),
    );
  }
}

/// Share drawer shared by node and subscription sharing: QR code,
/// the raw link (selectable), a copy button and a credential
/// warning. [data] is the exact payload encoded in the QR code.
Future<void> showQrShareSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required String data,
  required String copyLabel,
  required String copiedMessage,
  required String warning,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      final double maxHeight = MediaQuery.of(sheetContext).size.height * 0.88;
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.cardPadding,
                AppSpacing.s10,
                AppSpacing.cardPadding,
                AppSpacing.xl,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 40,
                      height: 5,
                      decoration: BoxDecoration(
                        color: sheetContext.palette.borderStrong.withValues(
                          alpha: 0.7,
                        ),
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    title,
                    style: AppText.of(
                      sheetContext,
                    ).pageTitle().copyWith(fontSize: AppType.metricLarge),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle,
                    style: AppText.of(
                      sheetContext,
                    ).bodySmall().copyWith(fontSize: AppType.bodyCompact),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Center(child: QrShareCard(data: data)),
                  const SizedBox(height: AppSpacing.lg),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    decoration: BoxDecoration(
                      color: sheetContext.palette.surfaceMuted,
                      borderRadius: BorderRadius.circular(AppRadius.innerCard),
                      border: Border.all(color: sheetContext.palette.border),
                    ),
                    child: SelectableText(
                      data,
                      style: AppText.of(sheetContext).mono(size: 12),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: sheetContext.palette.capsuleSelected,
                        foregroundColor:
                            sheetContext.palette.capsuleSelectedText,
                        minimumSize: const Size(0, 50),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        textStyle: const TextStyle(
                          fontSize: AppType.title,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: data));
                        if (sheetContext.mounted) {
                          showSkySnackBar(sheetContext, copiedMessage);
                        }
                      },
                      icon: const Icon(Icons.copy_outlined, size: 17),
                      label: Text(copyLabel),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(warning, style: AppText.of(sheetContext).caption()),
                  const SizedBox(height: AppSpacing.sm),
                  Center(
                    child: TextButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: Text(
                        '关闭',
                        style: AppText.of(
                          sheetContext,
                        ).body(sheetContext.palette.textSecondary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
