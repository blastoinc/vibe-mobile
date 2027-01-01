import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/blasto_login.dart';
import 'package:vibe_mobile/server.dart';

void main() {
  test('normalizes and remembers the customer Blasto URL', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final servers = Servers(prefs);
    expect(displayBlastoUrl(null, null), '');
    expect(normalize('blasto.yourdomain.com/'), 'https://blasto.yourdomain.com');
    await servers.select('https://vibe.yourdomain.com',
        blastoUrl: 'blasto.yourdomain.com');
    expect(servers.active, 'https://vibe.yourdomain.com');
    expect(servers.blastoUrl, 'blasto.yourdomain.com');
    expect(displayBlastoUrl(servers.blastoUrl, servers.active),
        'blasto.yourdomain.com');
  });

  test('derives sibling Vibe and Core hosts from a base domain', () {
    expect(
        vibeCandidates('https://blasto.yourdomain.com'),
        containsAll([
          'https://blasto.yourdomain.com',
          'https://vibe.yourdomain.com',
          'https://vibe.blasto.yourdomain.com',
        ]));
    expect(
        coreCandidates(
            'https://blasto.yourdomain.com', 'https://vibe.yourdomain.com'),
        containsAll([
          'https://core.yourdomain.com',
          'https://core.blasto.yourdomain.com',
        ]));
    for (final app in ['core', 'admin']) {
      expect(vibeCandidates('https://$app.yourdomain.com'),
          contains('https://vibe.yourdomain.com'));
    }
  });

  test('resolves Vibe and Core from a customer base URL', () async {
    final client = MockClient((request) async {
      final origin = request.url.origin;
      final path = request.url.path;
      if (origin == 'https://core.yourdomain.com' &&
          path == '/.well-known/openid-configuration') {
        return http.Response(
            jsonEncode({
              'issuer': origin,
              'authorization_endpoint': '$origin/authorize',
              'token_endpoint': '$origin/token',
              'code_challenge_methods_supported': ['S256'],
            }),
            200);
      }
      if (origin == 'https://core.yourdomain.com' &&
          path == '/api/capabilities') {
        return http.Response('{"ok":true,"service":"core"}', 200);
      }
      if (origin == 'https://vibe.yourdomain.com' && path == '/api/health') {
        return http.Response('{"ok":true}', 200);
      }
      if (origin == 'https://vibe.yourdomain.com' &&
          (path == '/api/auth/status' || path == '/api/auth/session')) {
        return http.Response(
            '{"sso_enabled":true,"sso_login_url":"/api/auth/sso/login"}', 200);
      }
      if (origin == 'https://vibe.yourdomain.com' &&
          path == '/api/auth/sso/login') {
        return http.Response('', 302, headers: {
          'location': 'https://core.yourdomain.com/authorize?client_id=vibe'
        });
      }
      return http.Response('missing', 404);
    });
    addTearDown(client.close);

    final targets = await resolveBlasto('blasto.yourdomain.com', client);
    expect(targets.vibe, 'https://vibe.yourdomain.com');
    expect(targets.core, 'https://core.yourdomain.com');
  });
}
