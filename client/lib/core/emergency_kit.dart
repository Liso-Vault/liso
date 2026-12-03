// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../l10n/l10n.dart';

/// Printable Emergency Kit made on device (PLAN §5.7): recovery phrase, Liso ID, server and a
/// blank line for the master password. The QR holds only the server and Liso ID (no secret), so a
/// photo of the QR alone gives nothing away.
Future<Uint8List> buildEmergencyKit({
  required String phrase,
  required String lisoId,
  required String server,
  required DateTime createdAt,
}) async {
  final words = phrase.split(' ');
  final doc = pw.Document(title: t('emergency_kit'), author: t('app_name'));
  pw.Widget label(String s) => pw.Text(
    s.toUpperCase(),
    style: pw.TextStyle(
      fontSize: 9,
      color: PdfColors.grey700,
      letterSpacing: 1,
    ),
  );
  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(40),
      build: (c) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Container(
            padding: const pw.EdgeInsets.all(16),
            color: PdfColor.fromInt(0xFF141414),
            child: pw.Row(
              children: [
                pw.Text(
                  t('emergency_kit_title'),
                  style: pw.TextStyle(
                    fontSize: 22,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColor.fromInt(0xFF02F297),
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 16),
          pw.Text(
            t('emergency_kit_intro'),
            style: const pw.TextStyle(fontSize: 11),
          ),
          pw.SizedBox(height: 20),
          label(t('recovery_phrase')),
          pw.SizedBox(height: 8),
          pw.Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < words.length; i++)
                pw.Container(
                  width: 150,
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey400),
                    borderRadius: pw.BorderRadius.circular(6),
                  ),
                  child: pw.Text(
                    '${i + 1}. ${words[i]}',
                    style: const pw.TextStyle(fontSize: 13),
                  ),
                ),
            ],
          ),
          pw.SizedBox(height: 20),
          label(t('master_password')),
          pw.SizedBox(height: 28),
          pw.Divider(color: PdfColors.grey500),
          pw.SizedBox(height: 16),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    label(t('liso_id')),
                    pw.Text(lisoId, style: const pw.TextStyle(fontSize: 13)),
                    pw.SizedBox(height: 12),
                    label(t('server')),
                    pw.Text(server, style: const pw.TextStyle(fontSize: 13)),
                    pw.SizedBox(height: 12),
                    label(t('date_created')),
                    pw.Text(
                      createdAt.toIso8601String().substring(0, 10),
                      style: const pw.TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),
              pw.BarcodeWidget(
                barcode: pw.Barcode.qrCode(),
                data: 'liso:$server#$lisoId',
                width: 96,
                height: 96,
              ),
            ],
          ),
          pw.Spacer(),
          pw.Text(
            t('emergency_kit_footer'),
            style: const pw.TextStyle(fontSize: 9),
          ),
        ],
      ),
    ),
  );
  return doc.save();
}
