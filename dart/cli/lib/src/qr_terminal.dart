// SPDX-License-Identifier: Apache-2.0
import 'package:qr/qr.dart';

/// Renders [data] as a QR code with Unicode half blocks (two modules per character row),
/// dark modules drawn as spaces on a light background so it scans on dark terminals too.
String renderQr(String data, {int quiet = 2}) {
  final img = QrImage(
    QrCode(payload: QrPayload.fromString(data), errorCorrectLevel: QrErrorCorrectLevel.low),
  );
  final n = img.moduleCount;
  bool dark(int r, int c) => r >= 0 && c >= 0 && r < n && c < n && img.isDark(r, c);
  final b = StringBuffer();
  for (var r = -quiet; r < n + quiet; r += 2) {
    for (var c = -quiet; c < n + quiet; c++) {
      final top = dark(r, c);
      final bottom = dark(r + 1, c);
      b.write(switch ((top, bottom)) {
        (false, false) => '█', // both light
        (true, false) => '▄', // top dark, bottom light
        (false, true) => '▀', // top light, bottom dark
        (true, true) => ' ',
      });
    }
    b.writeln();
  }
  return b.toString();
}
