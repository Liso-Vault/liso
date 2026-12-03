// SPDX-License-Identifier: AGPL-3.0-only
// A small local RFC 822 / MIME reader for .eml previews (Casama parsed email on its server).
// It decodes headers (RFC 2047), multipart bodies, base64 and quoted-printable, and keeps
// attachments as in-memory bytes. HTML bodies are reduced to plain text, never rendered.
import 'dart:convert';
import 'dart:typed_data';

class EmailAttachment {
  const EmailAttachment(this.name, this.mime, this.bytes);
  final String name;
  final String mime;
  final Uint8List bytes;
}

class ParsedEmail {
  const ParsedEmail({
    required this.headers,
    required this.body,
    required this.attachments,
    required this.fromHtml,
  });

  /// Display headers (From, To, Cc, Date, Subject), decoded.
  final Map<String, String> headers;
  final String body;
  final List<EmailAttachment> attachments;

  /// The body came from an HTML part (shown as text).
  final bool fromHtml;
}

const int _partCap = 200;
const int _depthCap = 8;

class _Part {
  _Part(this.headers, this.body);
  final Map<String, String> headers;
  final Uint8List body;

  String get contentType => (headers['content-type'] ?? 'text/plain')
      .split(';')
      .first
      .trim()
      .toLowerCase();

  String? param(String header, String key) {
    final v = headers[header];
    if (v == null) return null;
    final m = RegExp(
      '(?:^|;)\\s*$key\\*?=\\s*(?:"([^"]*)"|([^;\\s]*))',
      caseSensitive: false,
    ).firstMatch(v);
    if (m == null) return null;
    final raw = m.group(1) ?? m.group(2) ?? '';
    // RFC 2231: utf-8''name%20here
    final ext = RegExp(r"^([\w-]+)''(.*)$").firstMatch(raw);
    if (ext != null) {
      try {
        return Uri.decodeComponent(ext.group(2)!);
      } on ArgumentError {
        return ext.group(2);
      }
    }
    return decodeMimeWords(raw);
  }
}

int _headerEnd(Uint8List b) {
  for (var i = 0; i + 1 < b.length; i++) {
    if (b[i] == 10 && b[i + 1] == 10) return i;
    if (i + 3 < b.length &&
        b[i] == 13 &&
        b[i + 1] == 10 &&
        b[i + 2] == 13 &&
        b[i + 3] == 10) {
      return i;
    }
  }
  return -1;
}

_Part _split(Uint8List bytes) {
  final end = _headerEnd(bytes);
  final headText = latin1.decode(
    end < 0 ? bytes : Uint8List.sublistView(bytes, 0, end),
  );
  var bodyStart = end < 0 ? bytes.length : end;
  while (bodyStart < bytes.length &&
      (bytes[bodyStart] == 10 || bytes[bodyStart] == 13) &&
      bodyStart < end + 4) {
    bodyStart++;
  }
  final headers = <String, String>{};
  final unfolded = headText.replaceAll(RegExp(r'\r?\n[ \t]+'), ' ');
  for (final line in unfolded.split(RegExp(r'\r?\n'))) {
    final i = line.indexOf(':');
    if (i <= 0) continue;
    final k = line.substring(0, i).trim().toLowerCase();
    headers.putIfAbsent(k, () => line.substring(i + 1).trim());
  }
  return _Part(headers, Uint8List.sublistView(bytes, bodyStart));
}

Encoding _charset(String? name) {
  final n = (name ?? 'utf-8').toLowerCase();
  if (n == 'iso-8859-1' ||
      n == 'latin1' ||
      n == 'us-ascii' ||
      n == 'windows-1252') {
    return latin1;
  }
  return const Utf8Codec(allowMalformed: true);
}

Uint8List _decodeTransfer(Uint8List body, String? encoding) {
  switch ((encoding ?? '').toLowerCase().trim()) {
    case 'base64':
      final clean = latin1
          .decode(body)
          .replaceAll(RegExp(r'[^A-Za-z0-9+/=]'), '');
      try {
        return base64Decode(base64.normalize(clean));
      } on FormatException {
        return body;
      }
    case 'quoted-printable':
      return _qp(latin1.decode(body));
    default:
      return body;
  }
}

Uint8List _qp(String s, {bool underscoreSpace = false}) {
  final out = BytesBuilder();
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '=' && i + 2 < s.length + 1) {
      if (i + 1 < s.length && (s[i + 1] == '\n' || s[i + 1] == '\r')) {
        i += s[i + 1] == '\r' && i + 2 < s.length && s[i + 2] == '\n' ? 2 : 1;
        continue;
      }
      if (i + 2 < s.length) {
        final v = int.tryParse(s.substring(i + 1, i + 3), radix: 16);
        if (v != null) {
          out.addByte(v);
          i += 2;
          continue;
        }
      }
    }
    if (underscoreSpace && c == '_') {
      out.addByte(32);
    } else {
      out.add(latin1.encode(c.codeUnitAt(0) > 255 ? '?' : c));
    }
  }
  return out.takeBytes();
}

/// Decodes RFC 2047 encoded words (`=?utf-8?B?...?=`, `=?iso-8859-1?Q?...?=`).
String decodeMimeWords(String s) =>
    s.replaceAllMapped(RegExp(r'\?=\s+=\?'), (_) => '?==?').replaceAllMapped(
      RegExp(r'=\?([^?]+)\?([bBqQ])\?([^?]*)\?=', multiLine: true),
      (m) {
        final enc = _charset(m.group(1));
        try {
          final data = m.group(2)!.toUpperCase() == 'B'
              ? base64Decode(base64.normalize(m.group(3)!))
              : _qp(m.group(3)!, underscoreSpace: true);
          return enc.decode(data);
        } on FormatException {
          return m.group(0)!;
        }
      },
    );

String htmlToText(String html) {
  var s = html
      .replaceAll(
        RegExp(
          r'<(script|style|head)[^>]*>[\s\S]*?</\1>',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(
        RegExp(r'</(p|div|tr|li|h[1-6])>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<[^>]+>'), '');
  const entities = {
    '&nbsp;': ' ',
    '&amp;': '&',
    '&lt;': '<',
    '&gt;': '>',
    '&quot;': '"',
    '&#39;': "'",
    '&apos;': "'",
  };
  entities.forEach((k, v) => s = s.replaceAll(k, v));
  s = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final n = int.tryParse(m.group(1)!);
    return n == null || n > 0x10FFFF ? '' : String.fromCharCode(n);
  });
  return s.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

ParsedEmail parseEmail(Uint8List bytes) {
  final root = _split(bytes);
  String? plain;
  String? html;
  final attachments = <EmailAttachment>[];
  var parts = 0;

  void walk(_Part p, int depth) {
    if (++parts > _partCap || depth > _depthCap) return;
    final type = p.contentType;
    if (type.startsWith('multipart/')) {
      final boundary = p.param('content-type', 'boundary');
      if (boundary == null || boundary.isEmpty) return;
      final text = latin1.decode(p.body);
      final sep = '--$boundary';
      final chunks = text.split(sep);
      for (var i = 1; i < chunks.length; i++) {
        var c = chunks[i];
        if (c.startsWith('--')) break;
        c = c.replaceFirst(RegExp(r'^\r?\n'), '');
        walk(_split(latin1.encode(c)), depth + 1);
      }
      return;
    }
    if (type == 'message/rfc822') {
      final data = _decodeTransfer(
        p.body,
        p.headers['content-transfer-encoding'],
      );
      attachments.add(EmailAttachment('message.eml', type, data));
      return;
    }
    final disposition = (p.headers['content-disposition'] ?? '').toLowerCase();
    final name =
        p.param('content-disposition', 'filename') ??
        p.param('content-type', 'name');
    final data = _decodeTransfer(
      p.body,
      p.headers['content-transfer-encoding'],
    );
    final isAttachment =
        disposition.startsWith('attachment') ||
        (name != null && !type.startsWith('text/'));
    if (isAttachment) {
      attachments.add(EmailAttachment(name ?? 'attachment', type, data));
      return;
    }
    final text = _charset(p.param('content-type', 'charset')).decode(data);
    if (type == 'text/html') {
      html ??= text;
    } else if (type.startsWith('text/')) {
      plain ??= text;
    } else if (name != null || data.isNotEmpty) {
      attachments.add(EmailAttachment(name ?? 'attachment', type, data));
    }
  }

  walk(root, 0);
  final headers = <String, String>{
    for (final k in const ['from', 'to', 'cc', 'date', 'subject'])
      if (root.headers[k] != null) k: decodeMimeWords(root.headers[k]!),
  };
  final fromHtml = plain == null && html != null;
  return ParsedEmail(
    headers: headers,
    body: plain ?? (html != null ? htmlToText(html!) : ''),
    attachments: attachments,
    fromHtml: fromHtml,
  );
}
