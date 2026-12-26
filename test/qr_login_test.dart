import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/blasto_accounts.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/qr_login.dart';
import 'package:vibe_mobile/server.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

void main() {
  test('parses canonical v=1 link and approve QR URIs', () {
    final link = parseQrLogin(
        'blasto://qr-login?v=1&core=${Uri.encodeComponent('https://core.yourdomain.com')}&mode=link&code=abc');
    expect(link.core, 'https://core.yourdomain.com');
    expect(link.code, 'abc');
    expect(link.isLink, isTrue);

    final approve = parseQrLogin(
        'blasto://qr-login?v=1&core=${Uri.encodeComponent('core.yourdomain.com')}&mode=approve&challenge=ch-1');
    expect(approve.core, 'https://core.yourdomain.com');
    expect(approve.challenge, 'ch-1');
    expect(approve.host, 'core.yourdomain.com');
    expect(approve.isApprove, isTrue);

    expect(() => parseQrLogin('https://example.com'), throwsFormatException);
    expect(
        () => parseQrLogin('blasto://qr-login?v=2&core=https://core.yourdomain.com&mode=link&code=abc'),
        throwsFormatException);
  });

  test('redeems a link code at the customer Core origin', () async {
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.toString(),
          'https://core.yourdomain.com/api/auth/qr/redeem');
      expect(jsonDecode(request.body), {'code': 'abc'});
      return http.Response(
          jsonEncode({
            'account': {
              'id': 'qr-1',
              'email': 'ada@example.com',
              'displayName': 'Ada',
              'accessToken': 'qr-token',
              'refreshToken': 'refresh',
              'idToken': 'id',
            }
          }),
          200);
    });
    addTearDown(client.close);
    final account = await redeemQrLogin(
        parseQrLogin(
            'blasto://qr-login?v=1&core=${Uri.encodeComponent('https://core.yourdomain.com')}&mode=link&code=abc'),
        client);
    expect(account.id, 'qr-1');
    expect(account.accessToken, 'qr-token');
    expect(account.blastoUrl, 'https://core.yourdomain.com');
  });

  test('approves a challenge with the active account token', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/auth/qr/approve');
      expect(request.headers['Authorization'], 'Bearer saved-token');
      expect(jsonDecode(request.body)['challenge'], 'ch-1');
      return http.Response('{"ok":true}', 200);
    });
    addTearDown(client.close);
    await approveQrLogin(
        parseQrLogin(
            'blasto://qr-login?v=1&core=${Uri.encodeComponent('https://core.yourdomain.com')}&mode=approve&challenge=ch-1'),
        'saved-token',
        client);
  });

  testWidgets('signed-out scan redeems into the shared account store',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final box = Inbox(await SharedPreferences.getInstance(), FakePush());
    final requests = <http.Request>[];
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url, client: MockClient((request) async {
              requests.add(request);
              if (request.url.path == '/api/auth/qr/redeem') {
                return http.Response(
                    jsonEncode({
                      'id': 'qr-1',
                      'email': 'ada@example.com',
                      'displayName': 'Ada',
                      'accessToken': 'qr-token',
                    }),
                    200);
              }
              if (request.url.path == '/api/health' ||
                  request.url.path == '/.well-known/openid-configuration' ||
                  request.url.path == '/api/capabilities') {
                return http.Response('{"ok":true}', 200);
              }
              return http.Response('{"ok":true}', 200);
            }))));
    await t.pumpAndSettle();
    await t.tap(find.text('Scan QR code'));
    await t.pumpAndSettle();
    await t.enterText(
        find.byType(TextField),
        'blasto://qr-login?v=1&core=${Uri.encodeComponent('https://vibe.example.com')}&mode=link&code=abc');
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(find.text('My project'), findsOneWidget);
    final stored = jsonDecode(box.prefs.getString(blastoAccountsKey)!);
    expect(stored['activeAccountId'], 'qr-1');
    expect(stored['accounts'].single['accessToken'], 'qr-token');
    expect(
        requests.any((request) =>
            request.method == 'POST' &&
            request.url.toString() ==
                'https://vibe.example.com/api/auth/qr/redeem'),
        isTrue);
  });

  testWidgets('signed-in scan approves another device after confirmation',
      (t) async {
    SharedPreferences.setMockInitialValues({
      'blasto_accounts_v1': jsonEncode({
        'activeAccountId': 'a1',
        'accounts': [
          {
            'id': 'a1',
            'blastoUrl': 'https://vibe.example.com',
            'email': 'ada@example.com',
            'displayName': 'Ada',
            'accessToken': 'saved-token',
            'refreshToken': '',
            'idToken': '',
            'expiresAt': '2026-12-26T12:00:00Z',
            'addedAt': '2026-12-26T11:00:00Z',
          }
        ],
      }),
    });
    final box = Inbox(await SharedPreferences.getInstance(), FakePush());
    http.Request? approved;
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url, client: MockClient((request) async {
              if (request.url.path == '/api/auth/qr/approve') {
                approved = request;
                return http.Response('{"ok":true}', 200);
              }
              return http.Response('{"ok":true}', 200);
            }))));
    await t.pumpAndSettle();
    await openSettings(t);
    await t.tap(find.text('Scan QR to sign in another device'));
    await t.pumpAndSettle();
    await t.enterText(
        find.byType(TextField),
        'blasto://qr-login?v=1&core=${Uri.encodeComponent('https://core.yourdomain.com')}&mode=approve&challenge=ch-1');
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(find.text('Sign in on another device?'), findsOneWidget);
    expect(find.text('core.yourdomain.com'), findsOneWidget);
    await t.tap(find.text('Approve'));
    await t.pumpAndSettle();
    expect(approved, isNotNull);
    expect(approved!.headers['Authorization'], 'Bearer saved-token');
    expect(jsonDecode(approved!.body)['challenge'], 'ch-1');
    expect(find.text('The other device can now sign in.'), findsOneWidget);
  });
}
