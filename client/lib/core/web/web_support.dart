// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// True when the browser has the Shape Detection `BarcodeDetector` with QR support, so the
/// camera scanner needs no third-party decoder script.
Future<bool> nativeBarcodeDetectorAvailable() async {
  try {
    if (!globalContext.has('BarcodeDetector')) return false;
    final ctor = globalContext['BarcodeDetector']! as JSObject;
    final p = ctor.callMethod<JSPromise<JSArray<JSString>>>(
      'getSupportedFormats'.toJS,
    );
    final formats = (await p.toDart).toDart.map((f) => f.toDart);
    return formats.contains('qr_code');
  } on Object {
    return false;
  }
}
