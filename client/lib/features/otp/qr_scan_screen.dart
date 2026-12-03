// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/web/web_support_stub.dart'
    if (dart.library.js_interop) '../../core/web/web_support.dart';
import '../../l10n/l10n.dart';
import '../../ui/dialogs.dart';

bool get _nativeCameraScan =>
    !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS);

/// Camera scanning: iOS, Android and macOS, and browsers with the native `BarcodeDetector`
/// API. On the web mobile_scanner would otherwise load a ZXing decoder from a public CDN,
/// which a password manager must not run in its origin (and the CSP blocks), so browsers
/// without `BarcodeDetector` get the paste fallback.
Future<bool> cameraScanSupported() async {
  if (!kIsWeb) return _nativeCameraScan;
  if (!await nativeBarcodeDetectorAvailable()) return false;
  MobileScannerPlatform.instance.setWebBarcodeReader(
    WebBarcodeReader.barcodeDetector,
  );
  return true;
}

/// Scans a QR code with the camera (mobile_scanner) or, without a camera, asks for the text
/// (an `otpauth://` URI or a pairing code copied from the other screen).
Future<String?> scanQrCode(BuildContext context) async {
  final camera = await cameraScanSupported();
  if (!context.mounted) return null;
  if (!camera) {
    return textInputDialog(
      context,
      title: t('paste_qr_text'),
      label: t('qr_text'),
      maxLines: 4,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
    );
  }
  return Navigator.of(context, rootNavigator: true).push<String>(
    MaterialPageRoute(
      builder: (_) => const QrScanScreen(),
      fullscreenDialog: true,
    ),
  );
}

class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final _ctl = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _done = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(t('scan_qr_code')),
      actions: [
        TextButton(
          onPressed: () async {
            final v = await textInputDialog(
              context,
              title: t('paste_qr_text'),
              maxLines: 4,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
            );
            if (v != null && v.trim().isNotEmpty && context.mounted) {
              Navigator.pop(context, v.trim());
            }
          },
          child: Text(t('paste')),
        ),
      ],
    ),
    body: MobileScanner(
      controller: _ctl,
      onDetect: (capture) {
        final v = capture.barcodes
            .map((b) => b.rawValue)
            .whereType<String>()
            .firstOrNull;
        if (v == null || _done) return;
        _done = true;
        Navigator.pop(context, v);
      },
    ),
  );
}
