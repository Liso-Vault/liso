// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/build_flavor.dart';
import '../../core/web/web_support_stub.dart'
    if (dart.library.js_interop) '../../core/web/web_support.dart';
import '../../l10n/l10n.dart';
import '../../ui/widgets.dart';

bool get _nativeCameraScan =>
    !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS);

/// Desktops (and desktop browsers) usually have the code on another screen and a webcam that
/// points at the user, so pasting comes first there and the camera is the second choice.
bool get qrPasteFirst => switch (defaultTargetPlatform) {
  TargetPlatform.macOS ||
  TargetPlatform.windows ||
  TargetPlatform.linux => true,
  _ => false,
};

/// Opens the OS camera privacy settings, where a denied camera is turned back on.
final Uri? _cameraSettingsUri = kIsWeb
    ? null
    : Platform.isMacOS
    ? Uri.parse(
        'x-apple.systempreferences:com.apple.preference.security?Privacy_Camera',
      )
    : null;

/// Camera scanning: iOS, Android and macOS, and browsers with the native `BarcodeDetector`
/// API. On the web mobile_scanner would otherwise load a ZXing decoder from a public CDN,
/// which a password manager must not run in its origin (and the CSP blocks), so browsers
/// without `BarcodeDetector` get the paste fallback.
Future<bool> cameraScanSupported() async {
  if (isFossAndroid) return true; // ZXing ([fossScanQr])
  if (!kIsWeb) return _nativeCameraScan;
  if (!await nativeBarcodeDetectorAvailable()) return false;
  MobileScannerPlatform.instance.setWebBarcodeReader(
    WebBarcodeReader.barcodeDetector,
  );
  return true;
}

/// Reads a QR code: the camera (mobile_scanner) on phones, or the text shown under the code
/// (an `otpauth://` URI, or a pairing code copied from the other screen or the CLI). On
/// desktops the paste dialog comes first, with the camera one tap away.
///
/// [title] and [hint] label the paste dialog (default: generic QR wording).
Future<String?> scanQrCode(
  BuildContext context, {
  String? title,
  String? hint,
}) async {
  if (isFossAndroid) return _scanFoss(context, title, hint);
  final camera = await cameraScanSupported();
  if (!context.mounted) return null;
  if (!camera || qrPasteFirst) {
    final r = await _askQrText(context, title, hint, canUseCamera: camera);
    if (r != _useCamera) return r;
    if (!context.mounted) return null;
  }
  return Navigator.of(context, rootNavigator: true).push<String>(
    MaterialPageRoute(
      builder: (_) => QrScanScreen(pasteTitle: title, pasteHint: hint),
      fullscreenDialog: true,
    ),
  );
}

const _fossQr = MethodChannel('com.liso.app/foss_qr');

/// Android `foss` build: ZXing's scan screen (android/app/src/foss, no Google ML Kit). Null when
/// the user backs out.
@visibleForTesting
Future<String?> fossScanQr({String? prompt}) =>
    _fossQr.invokeMethod<String>('scan', {'prompt': prompt});

/// foss: the ZXing camera first; backing out of it (or a camera that can't open) leads to the
/// paste dialog, so a denied or broken camera is never a dead end.
Future<String?> _scanFoss(
  BuildContext context,
  String? title,
  String? hint,
) async {
  try {
    final v = (await fossScanQr(prompt: title ?? t('scan_qr_code')))?.trim();
    if (v != null && v.isNotEmpty) return v;
  } on PlatformException {
    // No camera or no activity: offer the paste dialog below.
  } on MissingPluginException {
    // Same.
  }
  if (!context.mounted) return null;
  return _askQrText(context, title, hint, canUseCamera: false);
}

/// Returned by the paste dialog when the user picks the camera instead (not valid QR text:
/// it has a NUL, which no pasted text keeps).
const _useCamera = '\u0000camera';

Future<String?> _askQrText(
  BuildContext context,
  String? title,
  String? hint, {
  required bool canUseCamera,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return showDialog<String>(
    context: context,
    builder: (_) => _QrTextDialog(
      title: title ?? t('paste_qr_text'),
      hint: hint ?? t('qr_paste_hint'),
      canUseCamera: canUseCamera,
    ),
  );
}

class _QrTextDialog extends StatefulWidget {
  const _QrTextDialog({
    required this.title,
    required this.hint,
    required this.canUseCamera,
  });
  final String title;
  final String hint;
  final bool canUseCamera;

  @override
  State<_QrTextDialog> createState() => _QrTextDialogState();
}

class _QrTextDialogState extends State<_QrTextDialog> {
  final _ctl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ctl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  // Only on the user's tap: the clipboard is never read on its own.
  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final v = data?.text?.trim();
    if (v == null || v.isEmpty || !mounted) return;
    _ctl.value = TextEditingValue(
      text: v,
      selection: TextSelection.collapsed(offset: v.length),
    );
  }

  void _submit() {
    final v = _ctl.text.trim();
    if (v.isNotEmpty) Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.hint,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('qr.text'),
              controller: _ctl,
              autofocus: true,
              minLines: 3,
              maxLines: 5,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              decoration: InputDecoration(
                labelText: t('qr_text'),
                alignLabelWithHint: true,
                suffixIcon: IconButton(
                  key: const Key('qr.paste'),
                  tooltip: t('paste'),
                  icon: const Icon(Symbols.content_paste_rounded),
                  onPressed: _paste,
                ),
              ),
            ),
            if (widget.canUseCamera) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const Key('qr.use_camera'),
                  onPressed: () => Navigator.pop(context, _useCamera),
                  icon: const Icon(Symbols.photo_camera_rounded),
                  label: Text(t('qr_use_camera')),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('cancel')),
        ),
        FilledButton(
          key: const Key('qr.submit'),
          onPressed: _ctl.text.trim().isEmpty ? null : _submit,
          child: Text(t('continue')),
        ),
      ],
    );
  }
}

class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, this.pasteTitle, this.pasteHint});

  final String? pasteTitle;
  final String? pasteHint;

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

  Future<void> _paste(BuildContext context) async {
    final v = await _askQrText(
      context,
      widget.pasteTitle,
      widget.pasteHint,
      canUseCamera: false,
    );
    if (v != null && v.isNotEmpty && context.mounted && !_done) {
      _done = true; // a barcode detected during the pop must not pop again
      Navigator.pop(context, v);
    }
  }

  Widget _settingsButton() => OutlinedButton.icon(
    onPressed: () => launchUrl(_cameraSettingsUri!),
    icon: const Icon(Symbols.settings_rounded),
    label: Text(t('qr_camera_settings')),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(t('scan_qr_code')),
        actions: [
          TextButton(onPressed: () => _paste(context), child: Text(t('paste'))),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _ctl,
            placeholderBuilder: (_) =>
                const Center(child: CircularProgressIndicator()),
            errorBuilder: (context, error) => EmptyState(
              icon: Symbols.videocam_off_rounded,
              title: t('scan_qr_code'),
              message: error.errorDetails?.message ?? error.errorCode.name,
              action: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton(
                    onPressed: () => _paste(context),
                    child: Text(t('paste_qr_text')),
                  ),
                  if (_cameraSettingsUri != null &&
                      error.errorCode ==
                          MobileScannerErrorCode.permissionDenied)
                    _settingsButton(),
                ],
              ),
            ),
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
          // Always offered: a camera can start and still show nothing (covered, in use by
          // another app, or a Continuity Camera the scanner does not pick).
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            t('qr_camera_trouble'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              FilledButton.icon(
                                key: const Key('qr.scan_paste'),
                                onPressed: () => _paste(context),
                                icon: const Icon(Symbols.content_paste_rounded),
                                label: Text(t('paste_qr_text')),
                              ),
                              if (_cameraSettingsUri != null) _settingsButton(),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
