import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/core_sso.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

const vibe = 'https://vibe.blasto.dev';
const core = 'https://core.blasto.dev';

Map<String, dynamic> configuration() => {
      'issuer': core,
      'authorization_endpoint': '$core/authorize',
      'token_endpoint': '$core/token',
      'end_session_endpoint': '$core/logout',
      'userinfo_endpoint': '$core/userinfo',
      'jwks_uri': '$core/.well-known/jwks.json',
      'code_challenge_methods_supported': ['S256'],
      'future_field': true,
    };

String idToken([Map<String, dynamic> changes = const {}]) {
  String part(Object value) =>
      base64UrlEncode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return [
    part({'alg': 'RS256'}),
    part({
      'iss': core,
      'aud': coreClientId,
      'sub': 'user',
      'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 300,
      ...changes,
    }),
    'signature',
  ].join('.');
}

/// A Vibe server and its Core.
class Fake {
  bool sso = true;
  bool legacyStatus = false;
  Map<String, dynamic> config = configuration();
  String location = '$core/authorize?client_id=vibe';
  Map<String, dynamic> claims = {};
  int expiresIn = 300, issued = 0, workspaceStatus = 200, pairingStatus = 200;
  String? tokenError;
  final requests = <http.Request>[];

  Iterable<http.Request> to(String path) =>
      requests.where((r) => r.url.path == path);

  late final client = MockClient((r) async {
    requests.add(r);
    http.Response json(Object data, [int status = 200]) =>
        http.Response(jsonEncode(data), status);
    if (r.url.origin == core) {
      return switch (r.url.path) {
        '/.well-known/openid-configuration' => json(config),
        '/token' when tokenError != null => json({'error': tokenError}, 400),
        '/token' => json({
            'access_token': 'access-${++issued}',
            'id_token': idToken(claims),
            'refresh_token': 'refresh-$issued',
            'token_type': 'Bearer',
            'expires_in': expiresIn,
          }),
        _ => json({}, 404),
      };
    }
    return switch (r.url.path) {
      '/api/auth/status' when legacyStatus => json({}, 404),
      '/api/auth/status' || '/api/auth/session' => json({
          'sso_enabled': sso,
          if (sso) 'sso_login_url': coreLoginPath,
        }),
      coreLoginPath => http.Response('', 302, headers: {'location': location}),
      '/api/auth/login' => json({'token': 'legacy'}),
      '/api/auth/logout' => json({'ok': true}),
      '/api/setup/walkthrough/progress' => json({'ok': true}, pairingStatus),
      _ => json({'ok': true}, workspaceStatus),
    };
  });

  Future<CoreSession> signIn() async {
    final attempt = CoreSignIn(await CoreProvider.find(vibe, client));
    claims = {'nonce': attempt.nonce};
    return attempt.exchange('code', client);
  }
}

final refused = throwsA(isA<CoreSsoException>());

void main() {
  late Fake fake;
  setUp(() => fake = Fake());

  group('discovery', () {
    test('finds Core through either status path', () async {
      expect(await usesCore(vibe, fake.client), isTrue);
      expect(fake.requests, hasLength(1));
      fake.legacyStatus = true;
      expect(await usesCore(vibe, fake.client), isTrue);
      expect(fake.requests.last.url.path, '/api/auth/session');
      fake.sso = false;
      expect(await usesCore(vibe, fake.client), isFalse);
      final older = MockClient((_) async => http.Response('Not found', 404));
      expect(await usesCore(vibe, older), isFalse);
    });

    test('reads the verified endpoints', () async {
      final provider = await CoreProvider.find(vibe, fake.client);
      expect(provider.issuer, core);
      expect('${provider.authorization}', '$core/authorize');
      expect('${provider.token}', '$core/token');
      expect('${provider.endSession}', '$core/logout');
      expect(fake.requests.every((r) => !r.followRedirects), isTrue);
    });

    test('requires HTTPS, the exact issuer and S256', () async {
      for (final issuer in ['http://core.blasto.dev', '$core/', 'core']) {
        await expectLater(CoreProvider.discover(issuer, fake.client), refused);
      }
      expect(fake.requests, isEmpty);
      for (final change in <String, Object?>{
        'issuer': 'https://other.blasto.dev',
        'authorization_endpoint': 'http://core.blasto.dev/authorize',
        'token_endpoint': 'https://other.blasto.dev/token',
        'code_challenge_methods_supported': ['plain'],
      }.entries) {
        fake.config = {...configuration(), change.key: change.value};
        await expectLater(
          CoreProvider.discover(core, fake.client),
          refused,
          reason: change.key,
        );
      }
    });

    test('rejects an unsafe sign-in redirect', () async {
      for (final location in [
        '',
        'http://core.blasto.dev/authorize',
        'https://user@core.blasto.dev/authorize',
        '$core/other',
      ]) {
        fake.location = location;
        await expectLater(
          CoreProvider.find(vibe, fake.client),
          refused,
          reason: location,
        );
      }
    });
  });

  group('PKCE', () {
    String hex(List<int> bytes) =>
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    test('SHA-256 matches known digests across block sizes', () {
      expect(
        hex(sha256([])),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        hex(sha256(ascii.encode('abc'))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        hex(
          sha256(
            ascii.encode(
              'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
            ),
          ),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
    });

    test('S256 challenge matches RFC 7636 and values are random', () {
      expect(
        pkceChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
      final values = List.generate(50, (_) => randomToken());
      expect(values.toSet(), hasLength(50));
      expect(values, everyElement(matches(RegExp(r'^[\w-]{43}$'))));
    });
  });

  test('authorization URL carries the whole request', () async {
    final attempt = CoreSignIn(await CoreProvider.find(vibe, fake.client));
    expect(attempt.url.origin, core);
    expect(attempt.url.path, '/authorize');
    expect(attempt.url.queryParameters, {
      'response_type': 'code',
      'client_id': 'vibe-mobile',
      'redirect_uri': 'blasto-vibe://auth/callback',
      'scope': 'openid profile email',
      'state': attempt.state,
      'nonce': attempt.nonce,
      'code_challenge': pkceChallenge(attempt.verifier),
      'code_challenge_method': 'S256',
    });
    expect({attempt.state, attempt.nonce, attempt.verifier}, hasLength(3));
  });

  test('callback needs this state and a single code', () async {
    final attempt = CoreSignIn(await CoreProvider.find(vibe, fake.client));
    final state = attempt.state;
    expect(
      attempt.code(Uri.parse('$coreRedirectUri?code=abc&state=$state')),
      'abc',
    );
    for (final callback in [
      '$coreRedirectUri?code=abc&state=other',
      '$coreRedirectUri?code=abc',
      '$coreRedirectUri?state=$state',
      '$coreRedirectUri?code=&state=$state',
      '$coreRedirectUri?code=a&code=b&state=$state',
      '$coreRedirectUri?error=access_denied&state=$state',
      '$coreRedirectUri?code=abc&error=access_denied&state=$state',
      'blasto-vibe://other/callback?code=abc&state=$state',
      'blasto-vibe://auth/callback/more?code=abc&state=$state',
      'https://auth/callback?code=abc&state=$state',
    ]) {
      expect(
        () => attempt.code(Uri.parse(callback)),
        refused,
        reason: callback,
      );
    }
  });

  group('tokens', () {
    test('exchanges the code with its verifier', () async {
      final attempt = CoreSignIn(await CoreProvider.find(vibe, fake.client));
      fake.claims = {'nonce': attempt.nonce};
      final session = await attempt.exchange('code', fake.client);
      expect(session.accessToken, 'access-1');
      final request = fake.to('/token').single;
      expect(request.method, 'POST');
      expect(request.bodyFields, {
        'client_id': coreClientId,
        'grant_type': 'authorization_code',
        'code': 'code',
        'redirect_uri': coreRedirectUri,
        'code_verifier': attempt.verifier,
      });
    });

    test('rejects a refused exchange and foreign ID tokens', () async {
      final attempt = CoreSignIn(await CoreProvider.find(vibe, fake.client));
      for (final change in <String, Object?>{
        'nonce': 'other',
        'iss': 'https://other.blasto.dev',
        'aud': 'other',
        'azp': 'other',
        'sub': '',
        'exp': 1,
      }.entries) {
        fake.claims = {'nonce': attempt.nonce, change.key: change.value};
        await expectLater(
          attempt.exchange('code', fake.client),
          refused,
          reason: change.key,
        );
      }
      fake.tokenError = 'invalid_grant';
      await expectLater(attempt.exchange('code', fake.client), refused);
    });

    test('concurrent requests share one renewal', () async {
      fake.expiresIn = 1;
      final session = await fake.signIn();
      fake
        ..expiresIn = 300
        ..claims = {};
      final worker = Worker(vibe, core: session, client: fake.client);
      await Future.wait([worker.request('/one'), worker.request('/two')]);
      expect(fake.to('/token'), hasLength(2));
      expect(fake.to('/token').last.bodyFields, {
        'client_id': coreClientId,
        'grant_type': 'refresh_token',
        'refresh_token': 'refresh-1',
      });
      for (final path in ['/api/one', '/api/two']) {
        expect(
          fake.to(path).single.headers['Authorization'],
          'Bearer access-2',
        );
      }
      expect(worker.token, 'access-2');
      var renewed = 0;
      session.onRenewed = () => renewed++;
      fake.expiresIn = 1;
      await session.refresh();
      expect(renewed, 1);
      expect(session.accessToken, 'access-3');
    });

    test('a renewal for another person is refused', () async {
      final session = await fake.signIn();
      fake.claims = {'sub': 'someone'};
      await expectLater(session.refresh(), refused);
      expect(session.accessToken, 'access-1');
    });

    test('an outage keeps a token that still works', () async {
      fake.expiresIn = 20;
      final session = await fake.signIn();
      var ended = 0;
      session.onEnded = () => ended++;
      fake.tokenError = 'server_error';
      await session.ensureFresh();
      expect(session.accessToken, 'access-1');
      expect(ended, 0);
    });

    test('sign-out in another app ends this session once', () async {
      final session = await fake.signIn();
      var ended = 0;
      session.onEnded = () => ended++;
      final worker = Worker(vibe, core: session, client: fake.client);
      fake
        ..workspaceStatus = 401
        ..tokenError = 'invalid_grant';
      for (var i = 0; i < 2; i++) {
        await expectLater(worker.request('/one'), throwsA(isA<WorkerError>()));
      }
      expect(ended, 1);
      expect(fake.to('/token'), hasLength(2));
    });
  });

  test('sign-out URL ends the Core session with the ID token', () async {
    final session = await fake.signIn();
    final url = session.logoutUrl!;
    expect(url.origin + url.path, '$core/logout');
    expect(url.queryParameters['client_id'], coreClientId);
    expect(url.queryParameters['post_logout_redirect_uri'], coreRedirectUri);
    expect(url.queryParameters['id_token_hint']!.split('.'), hasLength(3));
    expect(
      session.provider.logoutUrl()!.queryParameters.keys,
      isNot(contains('id_token_hint')),
    );

    fake.config = configuration()..remove('end_session_endpoint');
    final provider = await CoreProvider.discover(core, fake.client);
    expect(provider.logoutUrl(), isNull);
  });

  test('repository listing sends the workspace bearer and stays on origin',
      () async {
    late http.Request request;
    final worker = Worker(
      vibe,
      token: 'legacy',
      client: MockClient((r) async {
        request = r;
        return http.Response('[]', 200);
      }),
    );
    expect(await worker.githubRepos(project: 'root'), isEmpty);
    expect(request.url.origin, vibe);
    expect(request.url.path, '/api/coding/github/repos');
    expect(request.headers['Authorization'], 'Bearer legacy');
    expect(request.url.queryParameters['project'], 'root');
  });

  test('sign-out reports what the server confirmed', () async {
    Worker worker(int status) => Worker(
          vibe,
          token: 'legacy',
          client: MockClient((_) async => http.Response('', status)),
        );
    expect(await worker(200).signOut(), isTrue);
    expect(await worker(404).signOut(), isTrue);
    expect(await worker(503).signOut(), isFalse);
  });

  test('iOS and Android declare the callback', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(plist, contains('<string>blasto-vibe</string>'));
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(
      manifest,
      contains(
        'android:scheme="blasto-vibe" android:host="auth" '
        'android:pathPrefix="/callback"',
      ),
    );
    final entitlements =
        File('ios/Runner/Runner.entitlements').readAsStringSync();
    expect(entitlements, contains(r'$(AppIdentifierPrefix)dev.blasto.shared'));
    final project =
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(project, contains('CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements'));
    expect(manifest, contains('dev.blasto.permission.SHARED_ACCOUNTS'));
    expect(manifest, contains(r'${applicationId}.blasto_accounts'));
    expect(manifest, contains('dev.blasto.bots_app'));
    expect(manifest, contains('dev.blasto.pulse_mobile'));
    expect(manifest, contains('dev.blasto.command.center'));
    expect(plist, contains('NSCameraUsageDescription'));
    expect(manifest, contains('android.permission.CAMERA'));
    expect(manifest, contains('com.linusu.flutter_web_auth_2.CallbackActivity'));
  });

  group('app', () {
    late Inbox box;
    final opened = <Uri>[];
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      box = Inbox(await SharedPreferences.getInstance(), FakePush());
      await Servers(box.prefs).select(vibe);
      opened.clear();
    });

    Future<void> launch(WidgetTester t) async {
      await t.pumpWidget(
        VibeApp(
          box,
          () async => null,
          factory: (url) => Worker(url, client: fake.client),
          browse: (url) async {
            opened.add(url);
            return true;
          },
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> tap(WidgetTester t, String text) async {
      await t.ensureVisible(find.text(text));
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    // Delivers a link the way the platform does.
    Future<void> receive(WidgetTester t, String link) async {
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        const JSONMethodCodec().encodeMethodCall(
          MethodCall('pushRouteInformation', {'location': link}),
        ),
        (_) {},
      );
      await t.pumpAndSettle();
    }

    testWidgets('sign-in keeps Core and email and hides token entry', (t) async {
      await launch(t);
      expect(find.text('Sign in with Blasto Core'), findsOneWidget);
      expect(find.text('Scan QR code'), findsOneWidget);
      expect(find.text('Blasto URL'), findsOneWidget);
      expect(find.text('Email'), findsNothing);
      await tap(t, 'More options');
      expect(find.text('Email'), findsOneWidget);
      expect(
        t.widget<TextField>(find.widgetWithText(TextField, 'Email')).autofillHints,
        containsAll([AutofillHints.username, AutofillHints.email]),
      );
      expect(
        t
            .widget<TextField>(find.widgetWithText(TextField, 'Password'))
            .autofillHints,
        [AutofillHints.password],
      );
      expect(find.text('Use token'), findsNothing);
      expect(find.text('Bearer or session token'), findsNothing);
    });

    testWidgets('Core sign-in and sign-out everywhere', (t) async {
      await launch(t);
      await tap(t, 'Sign in with Blasto Core');
      expect(find.textContaining('in your browser'), findsOneWidget);
      final query = opened.single.queryParameters;
      fake.claims = {'nonce': query['nonce']};

      await receive(t, '$coreRedirectUri?code=abc&state=wrong');
      expect(find.textContaining('did not finish'), findsOneWidget);
      expect(fake.to('/token'), isEmpty);

      await receive(t, '$coreRedirectUri?code=abc&state=${query['state']}');
      expect(find.text('auto'), findsOneWidget);
      expect(
        fake.to('/api/app-switcher').single.headers['Authorization'],
        'Bearer access-1',
      );
      expect(
        fake.to('/api/preferences').first.headers['Authorization'],
        'Bearer access-1',
      );
      expect(
        jsonDecode(fake.to('/api/setup/walkthrough/progress').single.body),
        {'client': 'vibe-mobile'},
      );
      expect(
        fake.to('/api/setup/walkthrough/progress').single.headers['Authorization'],
        'Bearer access-1',
      );

      await openSettings(t);
      await tap(t, 'Sign out of all Blasto apps');
      expect(
        fake.to('/api/auth/logout').single.headers['Authorization'],
        'Bearer access-1',
      );
      expect(opened.last.path, '/logout');
      expect(opened.last.queryParameters, contains('id_token_hint'));
      expect(find.text('Sign in with Blasto Core'), findsOneWidget);

      await receive(t, coreRedirectUri);
      expect(find.text('Sign in with Blasto Core'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('Core sign-out ends the browser session before restoring another account',
        (t) async {
      await launch(t);
      await tap(t, 'Sign in with Blasto Core');
      final query = opened.single.queryParameters;
      fake.claims = {'nonce': query['nonce']};
      await receive(t, '$coreRedirectUri?code=abc&state=${query['state']}');
      expect(find.text('auto'), findsOneWidget);
      final stored = jsonDecode(box.prefs.getString('blasto_accounts_v1')!);
      stored['accounts'].add({
        'id': 'other',
        'blastoUrl': vibe,
        'email': 'other@example.com',
        'displayName': 'Other',
        'accessToken': 'other-token',
        'refreshToken': '',
        'idToken': '',
        'expiresAt': '2026-12-26T12:00:00Z',
        'addedAt': '2026-12-26T11:00:00Z',
      });
      await box.prefs.setString('blasto_accounts_v1', jsonEncode(stored));
      await openSettings(t);
      await tap(t, 'Sign out of all Blasto apps');
      expect(opened.last.path, '/logout');
      expect(find.text('auto'), findsOneWidget);
    });

    testWidgets('a session that Core renews at launch is saved', (t) async {
      await box.prefs.setString(
          'blasto_accounts_v1',
          jsonEncode({
            'activeAccountId': 'saved',
            'accounts': [
              {
                'id': 'saved',
                'blastoUrl': vibe,
                'email': 'ada@example.com',
                'displayName': 'Ada',
                'accessToken': 'old-token',
                'refreshToken': 'refresh-0',
                'idToken': idToken(),
                'expiresAt': '2026-01-01T12:00:00Z',
                'addedAt': '2026-01-01T11:00:00Z',
              }
            ],
          }));
      await launch(t);
      expect(find.text('auto'), findsOneWidget);
      final stored = jsonDecode(box.prefs.getString('blasto_accounts_v1')!);
      expect(stored['accounts'].single['id'], 'saved');
      expect(stored['accounts'].single['refreshToken'], 'refresh-1');
      // Three checks of the workspace, two of Core and the renewal.
      expect(
        fake.requests.takeWhile((r) => !r.headers.containsKey('Authorization')),
        hasLength(6),
      );
    });

    testWidgets('pairing acknowledgment errors never block Core sign-in',
        (t) async {
      fake.pairingStatus = 404;
      await launch(t);
      await tap(t, 'Sign in with Blasto Core');
      final query = opened.single.queryParameters;
      fake.claims = {'nonce': query['nonce']};
      await receive(t, '$coreRedirectUri?code=abc&state=${query['state']}');
      expect(find.text('auto'), findsOneWidget);
      expect(fake.to('/api/setup/walkthrough/progress'), hasLength(1));
      expect(t.takeException(), isNull);
    });

    for (final sso in [true, false]) {
      testWidgets('password sign-in works with Core ${sso ? 'on' : 'off'}', (
        t,
      ) async {
        fake.sso = sso;
        await launch(t);
        expect(find.text('Sign in with Blasto Core'), findsOneWidget);
        await tap(t, 'More options');
        await t.enterText(
          find.widgetWithText(TextField, 'Email'),
          'user@blasto.dev',
        );
        await t.enterText(find.widgetWithText(TextField, 'Password'), 'secret');
        await tap(t, 'Sign in');
        expect(jsonDecode(fake.to('/api/auth/login').single.body), {
          'email': 'user@blasto.dev',
          'password': 'secret',
        });
        expect(find.text('auto'), findsOneWidget);
        expect(
          fake.to('/api/preferences').first.headers['Authorization'],
          'Bearer legacy',
        );
        expect(
          jsonDecode(fake.to('/api/setup/walkthrough/progress').single.body),
          {'client': 'vibe-mobile'},
        );

        await openSettings(t);
        await tap(t, 'Sign out');
        expect(fake.to('/api/auth/logout'), hasLength(1));
        expect(opened, isEmpty);
        expect(find.text('Sign in with Blasto Core'), findsOneWidget);
        await tap(t, 'More options');
        expect(find.text('Sign in'), findsOneWidget);
      });
    }
  });
}
