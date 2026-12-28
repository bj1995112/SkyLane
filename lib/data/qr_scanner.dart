/// QR scanning seam.
///
/// The real implementation is `MobileQrScanner`
/// (lib/ui/pages/qr_scan_page.dart), backed by `mobile_scanner`
/// (CameraX + ML Kit on Android, CAMERA permission declared in
/// AndroidManifest). Scanned text goes through the exact same
/// import path as pasted protocol addresses
/// (SubscriptionsPage._importFromRaw), so a subscription URL and a
/// node share link are both accepted.
///
/// [UnavailableQrScanner] remains for tests and platforms without a
/// camera: it asks the caller to fall back to manual paste instead
/// of faking a scan.
library;

import 'package:flutter/widgets.dart';

/// Outcome of one scan attempt. A null outcome (from
/// [QrScanner.scan]) means the user cancelled.
class QrScanOutcome {
  /// A code was decoded; [text] is its raw payload, trimmed.
  const QrScanOutcome.scanned(this.text) : manualPaste = false;

  /// No scan happened (camera unavailable / permission denied / the
  /// user tapped 手动粘贴）: the caller should open manual paste.
  const QrScanOutcome.manualPaste()
      : text = null,
        manualPaste = true;

  final String? text;
  final bool manualPaste;
}

/// Opens a scanner UI and returns what it produced.
abstract interface class QrScanner {
  Future<QrScanOutcome?> scan(BuildContext context);
}

/// Fallback used where no camera scanner is wired in.
class UnavailableQrScanner implements QrScanner {
  const UnavailableQrScanner();

  @override
  Future<QrScanOutcome?> scan(BuildContext context) async =>
      const QrScanOutcome.manualPaste();
}

/// First non-empty decoded value in [values], trimmed, or null.
/// A capture can carry several barcodes (and empty raw values);
/// import consumes exactly one payload.
String? firstScannedText(Iterable<String?> values) {
  for (final String? value in values) {
    final String trimmed = value?.trim() ?? '';
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

/// True when [text] looks like a subscription URL (vs share links).
bool looksLikeSubscriptionUrl(String text) {
  final String trimmed = text.trim();
  if (trimmed.contains('\n')) return false;
  final Uri? uri = Uri.tryParse(trimmed);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}
