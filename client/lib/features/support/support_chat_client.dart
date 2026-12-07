// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:http/http.dart' as http;

const supportChatUrl = String.fromEnvironment(
  'LISO_SUPPORT_CHAT_URL',
  defaultValue: 'https://lisovault.com/api/support/chat',
);

bool get supportChatEnabled => supportChatUrl.trim().isNotEmpty;

class SupportChatException implements Exception {
  const SupportChatException(this.code);
  final String? code;
}

class SupportReply {
  const SupportReply(this.text, this.sources, this.suggestEmail);
  final String text;
  final List<(String, Uri)> sources;
  final bool suggestEmail;
}

Future<SupportReply> fetchSupportReply(
  http.Client client,
  List<Map<String, String>> messages,
  Map<String, String> context,
) async {
  final url = Uri.parse(supportChatUrl);
  if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty) {
    throw const FormatException('Invalid support URL');
  }
  final response = await client.send(
    http.Request('POST', url)
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        'X-Liso-Client': 'app',
      })
      ..body = jsonEncode({'messages': messages, 'clientContext': context}),
  );
  final rawBody = await response.stream.bytesToString();
  if (response.statusCode != 200) {
    String? code;
    try {
      final err = jsonDecode(rawBody);
      if (err is Map && err['code'] is String) code = err['code'] as String;
    } on Object {
      code = null;
    }
    throw SupportChatException(code);
  }
  final data = jsonDecode(rawBody) as Map;
  return SupportReply(data['reply'] as String, [
    for (final source in (data['sources'] as List? ?? const []))
      if (source case {'title': final String title, 'url': final String url})
        if (Uri.tryParse(url) case final link?
            when link.scheme == 'https' &&
                link.userInfo.isEmpty &&
                const {
                  'docs.lisovault.com',
                  'lisovault.com',
                  'www.lisovault.com',
                }.contains(link.host))
          (title, link),
  ], data['suggestEmail'] == true);
}
