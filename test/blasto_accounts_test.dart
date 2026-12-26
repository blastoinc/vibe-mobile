import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/blasto_accounts.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parses the shared blasto_accounts_v1 schema', () {
    final store = BlastoAccountStore.parse({
      'activeAccountId': 'a1',
      'accounts': [
        {
          'id': 'a1',
          'blastoUrl': 'https://blasto.yourdomain.com',
          'email': 'ada@example.com',
          'displayName': 'Ada',
          'accessToken': 'access',
          'refreshToken': 'refresh',
          'idToken': 'id',
          'expiresAt': '2026-12-26T12:00:00Z',
          'addedAt': '2026-12-26T11:00:00Z',
        }
      ],
    });
    expect(store.active?.email, 'ada@example.com');
    expect(store.encode(), contains('"activeAccountId":"a1"'));
  });

  test('merges peer accounts and keeps a usable active id', () {
    final local = BlastoAccountStore.parse({
      'activeAccountId': 'a1',
      'accounts': [
        {
          'id': 'a1',
          'blastoUrl': 'https://one.example.com',
          'email': 'one@example.com',
          'displayName': 'One',
          'accessToken': 'old',
          'refreshToken': '',
          'idToken': '',
          'expiresAt': '2026-01-01T00:00:00Z',
          'addedAt': '2026-01-01T00:00:00Z',
        }
      ],
    });
    final peer = BlastoAccountStore.parse({
      'activeAccountId': 'a2',
      'accounts': [
        {
          'id': 'a1',
          'blastoUrl': 'https://one.example.com',
          'email': 'one@example.com',
          'displayName': 'One',
          'accessToken': 'new',
          'refreshToken': '',
          'idToken': '',
          'expiresAt': '2026-12-01T00:00:00Z',
          'addedAt': '2026-12-01T00:00:00Z',
        },
        {
          'id': 'a2',
          'blastoUrl': 'https://two.example.com',
          'email': 'two@example.com',
          'displayName': 'Two',
          'accessToken': 'two',
          'refreshToken': '',
          'idToken': '',
          'expiresAt': '2026-12-01T00:00:00Z',
          'addedAt': '2026-12-01T00:00:00Z',
        }
      ],
    });
    final merged = mergeAccountStores(local, peer);
    expect(merged.accounts, hasLength(2));
    expect(merged.accounts.firstWhere((account) => account.id == 'a1').accessToken,
        'new');
    expect(merged.activeAccountId, 'a1');
  });

  test('saves and removes accounts in the local fallback store', () async {
    SharedPreferences.setMockInitialValues({});
    final accounts = BlastoAccounts(await SharedPreferences.getInstance());
    await accounts.upsert(const BlastoAccount(
      id: 'a1',
      blastoUrl: 'https://blasto.yourdomain.com',
      email: 'ada@example.com',
      displayName: 'Ada',
      accessToken: 'access',
      refreshToken: '',
      idToken: '',
      expiresAt: '2026-12-26T12:00:00Z',
      addedAt: '2026-12-26T11:00:00Z',
    ));
    expect((await accounts.load()).active?.id, 'a1');
    expect(await accounts.remove('a1'), isNull);
    expect((await accounts.load()).accounts, isEmpty);
  });

  testWidgets('launch restores the active shared account', (t) async {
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
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url,
            client: MockClient((_) async => http.Response('{"ok":true}', 200)))));
    await t.pumpAndSettle();
    expect(find.text('Sign in with Blasto Core'), findsNothing);
    expect(find.text('My project'), findsOneWidget);
    await openSettings(t);
    expect(find.text('Ada'), findsWidgets);
    expect(find.text('Add another account'), findsOneWidget);
    expect(find.text('Scan QR to sign in another device'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('add another account can sign in with email and password',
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
    await t.pumpWidget(VibeApp(box, () async => null,
        factory: (url) => Worker(url, client: MockClient((request) async {
              if (request.url.path == '/api/auth/login') {
                return http.Response('{"token":"second-token"}', 200);
              }
              return http.Response('{"ok":true}', 200);
            }))));
    await t.pumpAndSettle();
    await openSettings(t);
    await t.tap(find.text('Add another account'));
    await t.pumpAndSettle();
    expect(find.text('Sign in with Blasto Core'), findsOneWidget);
    await t.tap(find.text('More options'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Email'), 'bob@example.com');
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'secret');
    await t.ensureVisible(find.text('Sign in'));
    await t.pumpAndSettle();
    await t.tap(find.text('Sign in'));
    await t.pumpAndSettle();
    expect(find.text('My project'), findsOneWidget);
    final stored = jsonDecode(box.prefs.getString('blasto_accounts_v1')!);
    expect(stored['accounts'], hasLength(2));
    expect(stored['accounts'].last['accessToken'], 'second-token');
  });
}
