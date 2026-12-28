import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../app/app_theme.dart';
import '../../data/qr_scanner.dart';

/// Real [QrScanner]: pushes the full-screen camera page and returns
/// its outcome (scanned text / manual-paste request / cancelled).
class MobileQrScanner implements QrScanner {
  const MobileQrScanner();

  @override
  Future<QrScanOutcome?> scan(BuildContext context) {
    return Navigator.of(context).push<QrScanOutcome>(
      MaterialPageRoute<QrScanOutcome>(
        fullscreenDialog: true,
        builder: (BuildContext context) => const QrScanPage(),
      ),
    );
  }
}

/// 扫码导入 — live camera preview (mobile_scanner: CameraX + ML Kit
/// on Android) restricted to QR codes. The first decoded payload
/// pops the page as [QrScanOutcome.scanned]; the caller feeds it to
/// the same import flow as a pasted link. Camera errors (permission
/// denied, no camera) are shown in place with a manual-paste exit
/// instead of failing silently.
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
    facing: CameraFacing.back,
    // Android-only; ignored elsewhere. Helps with small codes held
    // at arm's length.
    autoZoom: true,
  );

  /// Latches on the first accepted code so repeat detections in the
  /// frames before the pop cannot double-import.
  bool _handled = false;

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    final String? text = firstScannedText(
      capture.barcodes.map((Barcode b) => b.rawValue),
    );
    if (text == null) return;
    _handled = true;
    HapticFeedback.mediumImpact();
    Navigator.of(context).pop(QrScanOutcome.scanned(text));
  }

  void _manualPaste() {
    if (_handled) return;
    _handled = true;
    Navigator.of(context).pop(const QrScanOutcome.manualPaste());
  }

  Future<void> _toggleTorch() async {
    try {
      await _controller.toggleTorch();
    } on MobileScannerException {
      // Camera not running yet / no torch: the icon already reflects
      // TorchState.unavailable, so there is nothing to report.
    }
  }

  Future<void> _switchCamera() async {
    try {
      await _controller.switchCamera();
    } on MobileScannerException {
      // Single-camera device or camera not running yet.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.black,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            placeholderBuilder: (BuildContext context) {
              return const ColoredBox(
                color: AppColors.black,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      CircularProgressIndicator(color: AppColors.white),
                      SizedBox(height: AppSpacing.md),
                      Text('正在启动相机…',
                          style: TextStyle(color: AppColors.white70)),
                    ],
                  ),
                ),
              );
            },
            errorBuilder: (BuildContext context, MobileScannerException error) {
              return _ScanError(
                error: error,
                onManualPaste: _manualPaste,
                onClose: () => Navigator.of(context).pop(),
              );
            },
          ),
          // Viewfinder frame + hint. Detection itself is full-frame
          // (no scanWindow), so a code anywhere in view is accepted;
          // the frame is only an aiming aid.
          IgnorePointer(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 260,
                    height: 260,
                    decoration: BoxDecoration(
                      border: Border.all(color: AppColors.white, width: 2),
                      borderRadius: BorderRadius.circular(AppRadius.xxl),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  const Text(
                    '将订阅或节点二维码放入框内',
                    style: TextStyle(
                        color: AppColors.white, fontSize: AppType.title),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  const Text(
                    '支持订阅链接与 ss / vmess / vless / trojan 等节点二维码',
                    style: TextStyle(
                        color: AppColors.white70, fontSize: AppType.labelLarge),
                  ),
                ],
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                child: Row(
                  children: <Widget>[
                    _roundButton(
                      icon: Icons.close,
                      tooltip: '关闭',
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const Expanded(
                      child: Text(
                        '扫码导入',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.white,
                          fontSize: AppType.bodyLarge,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ValueListenableBuilder<MobileScannerState>(
                      valueListenable: _controller,
                      builder: (
                        BuildContext context,
                        MobileScannerState state,
                        Widget? child,
                      ) {
                        final bool on = state.torchState == TorchState.on ||
                            state.torchState == TorchState.auto;
                        return _roundButton(
                          icon: on ? Icons.flash_on : Icons.flash_off,
                          tooltip: on ? '关闭闪光灯' : '打开闪光灯',
                          onTap: state.torchState == TorchState.unavailable
                              ? null
                              : _toggleTorch,
                        );
                      },
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    _roundButton(
                      icon: Icons.cameraswitch_outlined,
                      tooltip: '切换摄像头',
                      onTap: _switchCamera,
                    ),
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  0,
                  AppSpacing.xl,
                  AppSpacing.xl,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.white,
                      foregroundColor: AppColors.black,
                      minimumSize: const Size(0, 50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                      textStyle: const TextStyle(
                        fontSize: AppType.title,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    onPressed: _manualPaste,
                    icon: const Icon(Icons.content_paste_outlined, size: 17),
                    label: const Text('手动粘贴链接'),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _roundButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
  }) {
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: Material(
        color: AppColors.black.withValues(alpha: 0.45),
        shape: const CircleBorder(),
        child: IconButton(
          tooltip: tooltip,
          icon: Icon(icon, color: AppColors.white, size: 20),
          onPressed: onTap,
        ),
      ),
    );
  }
}

/// In-place camera failure: permission denied is the common case
/// (the plugin requests CAMERA on first start), so point at system
/// settings and keep the manual-paste exit one tap away.
class _ScanError extends StatelessWidget {
  const _ScanError({
    required this.error,
    required this.onManualPaste,
    required this.onClose,
  });

  final MobileScannerException error;
  final VoidCallback onManualPaste;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final (String title, String detail) = switch (error.errorCode) {
      MobileScannerErrorCode.permissionDenied => (
          '相机权限未开启',
          '扫码需要相机权限。请在系统设置中允许 SkyLane 使用相机，'
              '或改用手动粘贴链接导入，流程与扫码一致。',
        ),
      MobileScannerErrorCode.unsupported => (
          '此设备不支持扫码',
          '没有可用的摄像头。可改用手动粘贴链接导入。',
        ),
      _ => (
          '相机启动失败',
          '可重试扫码，或改用手动粘贴链接导入。'
              '${error.errorDetails?.message == null ? '' : '\n${error.errorDetails!.message}'}',
        ),
    };
    return ColoredBox(
      color: AppColors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.no_photography_outlined,
                size: 48,
                color: AppColors.white70,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                title,
                style: const TextStyle(
                  color: AppColors.white,
                  fontSize: AppType.subtitle,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.white70, height: 1.5),
              ),
              const SizedBox(height: AppSpacing.xl),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.white,
                    foregroundColor: AppColors.black,
                    minimumSize: const Size(0, 50),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    textStyle: const TextStyle(
                      fontSize: AppType.title,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: onManualPaste,
                  child: const Text('手动粘贴链接'),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              TextButton(
                onPressed: onClose,
                child: const Text(
                  '关闭',
                  style: TextStyle(color: AppColors.white70),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
