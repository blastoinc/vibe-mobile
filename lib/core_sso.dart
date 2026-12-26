import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'domain.dart';

const coreClientId = 'vibe-mobile';
const coreRedirectUri = 'blasto-vibe://auth/callback';
const coreLoginPath = '/api/auth/sso/login';

class CoreSsoException implements Exception {
  const CoreSsoException(this.message, {this.refused = false});
  final String message;

  /// True when Core ended the grant, so only a new sign-in can help.
  final bool refused;
  @override
  String toString() => 'CoreSsoException: $message';
}

Future<http.Response> _fetch(
  http.Client client,
  Uri url, [
  Map<String, String>? fields,
]) {
  final request = http.Request(fields == null ? 'GET' : 'POST', url)
    ..followRedirects = false
    ..headers['Accept'] = 'application/json';
  if (fields != null) request.bodyFields = fields;
  return client
      .send(request)
      .then(http.Response.fromStream)
      .timeout(const Duration(seconds: 10));
}

Json _object(List<int> bytes) {
  try {
    final data = jsonDecode(utf8.decode(bytes));
    return data is Json ? data : <String, dynamic>{};
  } on FormatException {
    return <String, dynamic>{};
  }
}

bool _secure(Uri uri) =>
    uri.isScheme('https') &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

bool _text(Object? value) =>
    value is String && RegExp(r'^[!-~]+$').hasMatch(value);

String _base64Url(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

String randomToken() {
  final random = Random.secure();
  return _base64Url(List.generate(32, (_) => random.nextInt(256)));
}

String pkceChallenge(String verifier) =>
    _base64Url(sha256(ascii.encode(verifier)));

bool isCoreCallback(Uri uri) =>
    uri.isScheme('blasto-vibe') &&
    uri.host == 'auth' &&
    uri.path == '/callback';

/// Whether the workspace at [origin] signs in through Blasto Core.
Future<bool> usesCore(String origin, http.Client client) async {
  // Servers may offer the same fields at only one of these paths.
  for (final path in const ['/api/auth/status', '/api/auth/session']) {
    final response = await _fetch(client, Uri.parse('$origin$path'));
    final data = _object(response.bodyBytes);
    if (response.statusCode == 200 && data['sso_enabled'] is bool) {
      return data['sso_enabled'] == true &&
          data['sso_login_url'] == coreLoginPath;
    }
  }
  return false;
}

/// The verified OpenID Connect configuration of one Core.
class CoreProvider {
  const CoreProvider({
    required this.issuer,
    required this.authorization,
    required this.token,
    this.endSession,
  });
  final String issuer;
  final Uri authorization, token;
  final Uri? endSession;

  /// Finds the Core that the workspace redirects its own sign-in to.
  static Future<CoreProvider> find(String origin, http.Client client) async {
    final login = await _fetch(client, Uri.parse('$origin$coreLoginPath'));
    final target = Uri.tryParse(login.headers['location'] ?? '');
    if (target == null || !_secure(target) || target.path != '/authorize') {
      throw const CoreSsoException('Invalid Core redirect');
    }
    return discover(target.origin, client);
  }

  static Future<CoreProvider> discover(
    String issuer,
    http.Client client,
  ) async {
    final base = Uri.tryParse(issuer);
    if (base == null || !_secure(base) || base.origin != issuer) {
      throw const CoreSsoException('Core needs an HTTPS origin');
    }
    final response = await _fetch(
      client,
      base.replace(path: '/.well-known/openid-configuration'),
    );
    final data = _object(response.bodyBytes);
    Uri? endpoint(String name) {
      final value = data[name];
      final uri = value is String ? Uri.tryParse(value) : null;
      return uri != null && _secure(uri) && uri.origin == issuer ? uri : null;
    }

    final authorization = endpoint('authorization_endpoint');
    final token = endpoint('token_endpoint');
    final methods = data['code_challenge_methods_supported'];
    if (response.statusCode != 200 ||
        data['issuer'] != issuer ||
        authorization == null ||
        token == null ||
        methods is List && !methods.contains('S256')) {
      throw const CoreSsoException('Invalid Core configuration');
    }
    return CoreProvider(
      issuer: issuer,
      authorization: authorization,
      token: token,
      endSession: endpoint('end_session_endpoint'),
    );
  }

  /// The page that ends the Core session in the browser and every Blasto app.
  Uri? logoutUrl({String? idToken}) {
    final url = endSession;
    if (url == null) return null;
    return url.replace(
      queryParameters: {
        ...url.queryParameters,
        'client_id': coreClientId,
        if (idToken != null) 'id_token_hint': idToken,
        'post_logout_redirect_uri': coreRedirectUri,
      },
    );
  }
}

/// One sign-in attempt with its own state, nonce and PKCE verifier.
class CoreSignIn {
  CoreSignIn(this.provider);
  final CoreProvider provider;
  final String state = randomToken(),
      nonce = randomToken(),
      verifier = randomToken();

  Uri get url => provider.authorization.replace(
        queryParameters: {
          ...provider.authorization.queryParameters,
          'response_type': 'code',
          'client_id': coreClientId,
          'redirect_uri': coreRedirectUri,
          'scope': 'openid profile email',
          'state': state,
          'nonce': nonce,
          'code_challenge': pkceChallenge(verifier),
          'code_challenge_method': 'S256',
        },
      );

  /// The authorization code of a callback that answers this attempt.
  String code(Uri callback) {
    final query = _query(callback);
    String? single(String name) {
      final values = query[name];
      return values != null && values.length == 1 ? values.first : null;
    }

    final code = single('code');
    if (!isCoreCallback(callback) ||
        single('state') != state ||
        query.containsKey('error') ||
        code == null ||
        !_text(code)) {
      throw const CoreSsoException('Invalid Core callback');
    }
    return code;
  }

  Future<CoreSession> exchange(String code, http.Client client) async =>
      CoreSession._(
        provider,
        client,
        await _requestTokens(
            provider,
            client,
            {
              'grant_type': 'authorization_code',
              'code': code,
              'redirect_uri': coreRedirectUri,
              'code_verifier': verifier,
            },
            nonce: nonce),
      );
}

Map<String, List<String>> _query(Uri uri) {
  try {
    return uri.queryParametersAll;
  } on FormatException {
    return const {};
  }
}

typedef _Tokens = ({
  String access,
  String id,
  String? refresh,
  String subject,
  DateTime expires,
});

Future<_Tokens> _requestTokens(
  CoreProvider provider,
  http.Client client,
  Map<String, String> fields, {
  String? nonce,
  String? subject,
}) async {
  final response = await _fetch(client, provider.token, {
    'client_id': coreClientId,
    ...fields,
  });
  final data = _object(response.bodyBytes);
  if (response.statusCode != 200) {
    throw CoreSsoException(
      'Core refused the token request',
      refused: data['error'] == 'invalid_grant',
    );
  }
  final Object? access = data['access_token'],
      id = data['id_token'],
      refresh = data['refresh_token'],
      seconds = data['expires_in'];
  if (access is! String ||
      id is! String ||
      !_text(access) ||
      !_text(id) ||
      '${data['token_type']}'.toLowerCase() != 'bearer') {
    throw const CoreSsoException('Invalid Core token response');
  }
  return (
    access: access,
    id: id,
    refresh: refresh is String && _text(refresh) ? refresh : null,
    subject: _subject(id, provider.issuer, nonce: nonce, subject: subject),
    expires: DateTime.now().add(
      Duration(seconds: seconds is num && seconds > 0 ? seconds.toInt() : 300),
    ),
  );
}

// The ID token comes straight from the token endpoint over TLS, which OpenID
// Connect Core 3.1.3.7 accepts in place of a signature check. The workspace
// verifies the access token with Core itself.
String _subject(String token, String issuer, {String? nonce, String? subject}) {
  const invalid = CoreSsoException('Invalid Core ID token');
  final parts = token.split('.');
  if (parts.length != 3) throw invalid;
  final Json claims;
  try {
    claims = _object(base64Url.decode(base64Url.normalize(parts[1])));
  } on FormatException {
    throw invalid;
  }
  final Object? audience = claims['aud'],
      party = claims['azp'],
      expires = claims['exp'],
      found = claims['sub'];
  final now = DateTime.now().millisecondsSinceEpoch / 1000;
  if (claims['iss'] != issuer ||
      !(audience == coreClientId ||
          audience is List && audience.contains(coreClientId)) ||
      party != null && party != coreClientId ||
      expires is! num ||
      expires < now - 300 ||
      nonce != null && claims['nonce'] != nonce ||
      found is! String ||
      found.isEmpty ||
      subject != null && found != subject) {
    throw invalid;
  }
  return found;
}

/// The Core tokens of a signed-in workspace.
class CoreSession {
  CoreSession._(this.provider, this._client, this._tokens);

  /// Restores a session saved in the shared account store.
  factory CoreSession.restore(
    CoreProvider provider,
    http.Client client, {
    required String accessToken,
    required String idToken,
    String? refreshToken,
    required DateTime expiresAt,
    required String subject,
  }) =>
      CoreSession._(
        provider,
        client,
        (
          access: accessToken,
          id: idToken,
          refresh: refreshToken,
          subject: subject,
          expires: expiresAt,
        ),
      );
  final CoreProvider provider;
  final http.Client _client;
  _Tokens _tokens;
  Future<void>? _refreshing;
  bool _closed = false;

  /// Called once if Core ends the session, such as after a sign-out elsewhere.
  void Function()? onEnded;

  /// Called after a successful token rotation so the shared store can persist it.
  void Function()? onRenewed;

  String get accessToken => _tokens.access;
  String get idToken => _tokens.id;
  String? get refreshToken => _tokens.refresh;
  DateTime get expiresAt => _tokens.expires;
  String get subject => _tokens.subject;
  Uri? get logoutUrl => provider.logoutUrl(idToken: _tokens.id);

  /// Stops renewals, so a late answer cannot restore the session.
  void close() => _closed = true;

  Future<void> ensureFresh() async {
    final left = _tokens.expires.difference(DateTime.now());
    if (_closed || left > const Duration(seconds: 30)) return;
    try {
      await refresh();
    } on Exception {
      // Core may be briefly out of reach while the token still works.
      if (_closed || left <= Duration.zero) rethrow;
    }
  }

  /// Core accepts each refresh token once, so callers share one renewal.
  Future<void> refresh() => _refreshing ??= _refresh().whenComplete(() {
        _refreshing = null;
      });

  Future<void> _refresh() async {
    const ended = CoreSsoException('Core session ended', refused: true);
    if (_closed) throw ended;
    final current = _tokens, token = current.refresh;
    try {
      if (token == null) throw ended;
      final next = await _requestTokens(
          provider,
          _client,
          {
            'grant_type': 'refresh_token',
            'refresh_token': token,
          },
          subject: current.subject);
      if (_closed) throw ended;
      _tokens = next;
      onRenewed?.call();
    } on CoreSsoException catch (error) {
      if (error.refused && !_closed) {
        _closed = true;
        onEnded?.call();
      }
      rethrow;
    }
  }
}

const _k = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, //
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/// SHA-256 (FIPS 180-4) without another package, for short PKCE verifiers.
Uint8List sha256(List<int> input) {
  final hash = Uint32List.fromList(const [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, //
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  final size = (input.length + 72) ~/ 64 * 64;
  final data = Uint8List(size)
    ..setAll(0, input)
    ..[input.length] = 0x80;
  final view = ByteData.sublistView(data)
    ..setUint32(size - 4, input.length * 8);
  final w = Uint32List(64);
  int rotate(int x, int n) => (x >> n | x << (32 - n)) & 0xffffffff;
  for (var block = 0; block < size; block += 64) {
    for (var i = 0; i < 64; i++) {
      if (i < 16) {
        w[i] = view.getUint32(block + i * 4);
        continue;
      }
      final x = w[i - 15], y = w[i - 2];
      w[i] = w[i - 16] +
          (rotate(x, 7) ^ rotate(x, 18) ^ x >> 3) +
          w[i - 7] +
          (rotate(y, 17) ^ rotate(y, 19) ^ y >> 10);
    }
    final s = Uint32List.fromList(hash);
    for (var i = 0; i < 64; i++) {
      final a = s[0], e = s[4];
      final first = s[7] +
          (rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)) +
          (e & s[5] ^ ~e & s[6]) +
          _k[i] +
          w[i];
      final second = (rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)) +
          (a & s[1] ^ a & s[2] ^ s[1] & s[2]);
      s.setRange(1, 8, s.sublist(0, 7));
      s[4] += first;
      s[0] = first + second;
    }
    for (var i = 0; i < 8; i++) {
      hash[i] += s[i];
    }
  }
  final out = ByteData(32);
  for (var i = 0; i < 8; i++) {
    out.setUint32(i * 4, hash[i]);
  }
  return out.buffer.asUint8List();
}
