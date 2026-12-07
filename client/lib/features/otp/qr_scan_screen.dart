// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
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
import '../../ui/adaptive_sheet.dart';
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
    : Platform.isIOS
    ? Uri.parse('app-settings:')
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
/// [title] and [hint] label the paste dialog (default: generic QR wording). When [validator]
/// is supplied, camera reads that fail it stay on the scanner with [invalidMessage] instead of
/// closing the screen on a stray QR code.
Future<String?> scanQrCode(
  BuildContext context, {
  String? title,
  String? hint,
  bool Function(String value)? validator,
  String? invalidMessage,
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
      builder: (_) => QrScanScreen(
        pasteTitle: title,
        pasteHint: hint,
        validator: validator,
        invalidMessage: invalidMessage,
      ),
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
  return showResponsiveDialog<String>(
    context,
    builder: (_, isSheet) => _QrTextDialog(
      isSheet: isSheet,
      title: title ?? t('paste_qr_text'),
      hint: hint ?? t('qr_paste_hint'),
      canUseCamera: canUseCamera,
    ),
  );
}

class _QrTextDialog extends StatefulWidget {
  const _QrTextDialog({
    required this.isSheet,
    required this.title,
    required this.hint,
    required this.canUseCamera,
  });
  final bool isSheet;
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
    return AdaptiveDialogSurface(
      isSheet: widget.isSheet,
      dialogWidth: 440,
      title: Text(widget.title),
      content: SingleChildScrollView(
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

/// Extracts the first non-empty decoded string from a [BarcodeCapture].
///
/// On Apple platforms (iOS/macOS), `mobile_scanner` decodes UTF-8 QR payloads into
/// `displayValue` via `CIQRCodeDescriptor` while `rawValue` is Vision's Latin-1 string, so
/// [preferDisplayValue] picks `displayValue` first there and `rawValue` first elsewhere.
@visibleForTesting
String? extractQrBarcodeValue(
  BarcodeCapture capture, {
  bool preferDisplayValue = false,
}) {
  for (final b in capture.barcodes) {
    final first = preferDisplayValue ? b.displayValue : b.rawValue;
    final second = preferDisplayValue ? b.rawValue : b.displayValue;
    final primary = first?.trim();
    if (primary != null && primary.isNotEmpty) return primary;
    final fallback = second?.trim();
    if (fallback != null && fallback.isNotEmpty) return fallback;
  }
  return null;
}

class QrScanScreen extends StatefulWidget {
  const QrScanScreen({
    super.key,
    this.pasteTitle,
    this.pasteHint,
    this.validator,
    this.invalidMessage,
  });

  final String? pasteTitle;
  final String? pasteHint;
  final bool Function(String value)? validator;
  final String? invalidMessage;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen>
    with WidgetsBindingObserver {
  late final _ctl = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    // Android CameraX uses STRATEGY_KEEP_ONLY_LATEST and waits for each frame to close before
    // delivering the next, so `unrestricted` scans back-to-back (~25-30 fps) without queuing.
    // On iOS/macOS, `normal` with `detectionTimeoutMs: 0` avoids artificial sleep while keeping
    // the native `!imagesCurrentlyBeingProcessed` guard.
    detectionSpeed: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? DetectionSpeed.unrestricted
        : DetectionSpeed.normal,
    detectionTimeoutMs: 0,
    // Android defaults to 640x480 when cameraResolution is null, which is too low for dense
    // Google Authenticator migration QR codes (10 accounts) and causes ML Kit autoZoom to zoom
    // endlessly and crop the code out of frame.
    cameraResolution: const Size(1920, 1080),
    autoZoom: false,
  );
  bool _done = false;
  bool _lensChecked = false;
  bool _zoomed = false;
  String? _invalidNotice;
  Timer? _invalidTimer;
  Timer? _focusTimer;

  bool get _preferDisplayValue =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctl.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _invalidTimer?.cancel();
    _focusTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _ctl.removeListener(_onControllerChanged);
    _ctl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (!_lensChecked && _ctl.value.isRunning) {
      _lensChecked = true;
      unawaited(_selectCloseRangeLens());
      _startCenterFocusLoop();
    }
  }

  /// Triggers center-point autofocus once the camera starts and periodically while scanning so
  /// large-sensor phones (e.g. Samsung Ultra / iPhone Pro) lock onto screen QR codes quickly.
  void _startCenterFocusLoop() {
    if (kIsWeb) return;
    _focusTimer?.cancel();
    void pulse() {
      if (!mounted || _done || !_ctl.value.isRunning) return;
      unawaited(
        _ctl.setFocusPoint(const Offset(0.5, 0.5)).catchError((Object _) {}),
      );
    }

    Future<void>.delayed(const Duration(milliseconds: 300), pulse);
    _focusTimer = Timer.periodic(
      const Duration(milliseconds: 2500),
      (_) => pulse(),
    );
  }

  /// On iOS devices with multiple rear lenses (e.g. iPhone Pro triple-camera systems), the
  /// default virtual camera starts at 0.5x and struggles to focus on close-up QR codes on a
  /// screen. Pick the lens with the shortest minimum focus distance when available.
  Future<void> _selectCloseRangeLens() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      final bestLens = await _ctl.getBestCloseRangeScanningLens(
        facing: CameraFacing.back,
      );
      if (!mounted || _done || bestLens == null) return;
      final supported = await _ctl.getSupportedLenses(
        facing: CameraFacing.back,
      );
      if (!mounted || _done || !supported.contains(bestLens)) return;
      await _ctl.switchCamera(
        SelectCamera(facingDirection: CameraFacing.back, lensType: bestLens),
      );
    } on Object {
      // Keep the active default camera if lens querying/switching is unsupported.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_done || !_ctl.value.hasCameraPermission) return;
    switch (state) {
      case AppLifecycleState.resumed:
        unawaited(_ctl.start());
      case AppLifecycleState.inactive ||
          AppLifecycleState.paused ||
          AppLifecycleState.hidden ||
          AppLifecycleState.detached:
        unawaited(_ctl.stop());
    }
  }

  void _showInvalidNotice() {
    final msg = widget.invalidMessage ?? t('invalid_otp_qr');
    _invalidTimer?.cancel();
    if (_invalidNotice != msg) setState(() => _invalidNotice = msg);
    _invalidTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _invalidNotice = null);
    });
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    final v = extractQrBarcodeValue(
      capture,
      preferDisplayValue: _preferDisplayValue,
    );
    if (v == null) return;
    if (widget.validator != null && !widget.validator!(v)) {
      _showInvalidNotice();
      return;
    }
    _done = true;
    _focusTimer?.cancel();
    unawaited(HapticFeedback.mediumImpact());
    unawaited(_ctl.stop());
    Navigator.pop(context, v);
  }

  Future<void> _toggleZoom() async {
    final next = !_zoomed;
    try {
      await _ctl.setZoomScale(next ? 0.25 : 0.0);
      if (mounted) setState(() => _zoomed = next);
    } on Object {
      // Ignore if camera zoom is unsupported on this device.
    }
  }

  Future<void> _pickImage() async {
    if (_done) return;
    final picked = await FilePicker.pickFiles(type: FileType.image);
    final path = picked.singleOrNull?.path;
    if (path == null || path.isEmpty || !mounted || _done) return;
    try {
      final capture = await _ctl.analyzeImage(
        path,
        formats: const [BarcodeFormat.qrCode],
      );
      if (!mounted || _done) return;
      final v = capture == null
          ? null
          : extractQrBarcodeValue(
              capture,
              preferDisplayValue: _preferDisplayValue,
            );
      if (v == null || (widget.validator != null && !widget.validator!(v))) {
        _showInvalidNotice();
        return;
      }
      _done = true;
      unawaited(_ctl.stop());
      Navigator.pop(context, v);
    } on Object {
      if (mounted) _showInvalidNotice();
    }
  }

  Future<void> _paste(BuildContext context) async {
    unawaited(_ctl.stop());
    final v = await _askQrText(
      context,
      widget.pasteTitle,
      widget.pasteHint,
      canUseCamera: false,
    );
    if (v != null && v.isNotEmpty && context.mounted && !_done) {
      _done = true; // a barcode detected during the pop must not pop again
      Navigator.pop(context, v);
      return;
    }
    if (mounted && !_done) unawaited(_ctl.start());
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
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _ctl,
            builder: (context, state, _) {
              final showTorch =
                  state.isRunning && state.torchState != TorchState.unavailable;
              final showSwitch =
                  state.isRunning && (state.availableCameras ?? 0) > 1;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (state.isRunning && !kIsWeb)
                    IconButton(
                      key: const Key('qr.zoom'),
                      tooltip: _zoomed ? '1×' : '2×',
                      icon: Icon(
                        _zoomed
                            ? Symbols.zoom_out_rounded
                            : Symbols.zoom_in_rounded,
                      ),
                      onPressed: _toggleZoom,
                    ),
                  if (showTorch)
                    IconButton(
                      key: const Key('qr.torch'),
                      tooltip: 'Flashlight',
                      icon: Icon(
                        state.torchState == TorchState.on
                            ? Symbols.flash_on_rounded
                            : Symbols.flash_off_rounded,
                      ),
                      onPressed: () => unawaited(_ctl.toggleTorch()),
                    ),
                  if (showSwitch)
                    IconButton(
                      key: const Key('qr.switch_camera'),
                      tooltip: 'Switch camera',
                      icon: const Icon(Symbols.cameraswitch_rounded),
                      onPressed: () => unawaited(_ctl.switchCamera()),
                    ),
                ],
              );
            },
          ),
          TextButton(onPressed: () => _paste(context), child: Text(t('paste'))),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _ctl,
            tapToFocus: true,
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
            onDetect: _onDetect,
          ),
          // Non-blocking viewfinder guide so tap-to-focus reaches MobileScanner beneath it.
          IgnorePointer(
            child: Center(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.8),
                    width: 2.5,
                  ),
                ),
              ),
            ),
          ),
          if (_invalidNotice != null)
            Positioned(
              top: 16,
              left: 16,
              right: 16,
              child: Center(
                child: Material(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(20),
                  elevation: 2,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Text(
                      _invalidNotice!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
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
                              if (!kIsWeb)
                                FilledButton.tonalIcon(
                                  key: const Key('qr.scan_image'),
                                  onPressed: _pickImage,
                                  icon: const Icon(Symbols.photo_library_rounded),
                                  label: Text(t('qr_choose_photo')),
                                ),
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
