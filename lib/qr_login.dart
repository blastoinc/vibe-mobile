import 'dart:convert';

import 'package:http/http.dart' as http;

import 'blasto_accounts.dart';
import 'domain.dart';
import 'server.dart';

const qrLoginScheme = 'blasto';
const qrLoginHost = 'qr-login';

class QrLoginLink {
  const QrLoginLink({
    required this.core,
    required this.mode,
    this.code = '',
    this.challenge = '',
  });

  final String core, mode, code, challenge;
  bool get isLink => mode == 'link';
  bool get isApprove => mode == 'approve';
  String get host => Uri.parse(core).authority;
}

/// Parses `blasto://qr-login?v=1&core=...&mode=link|approve`.
QrLoginLink parseQrLogin(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      uri.scheme != qrLoginScheme ||
      uri.host != qrLoginHost ||
      uri.queryParameters['v'] != '1') {
    throw const FormatException('Invalid QR login link');
  }
  final core = uri.queryParameters['core'] ?? '';
  final mode = uri.queryParameters['mode'] ?? '';
  final code = uri.queryParameters['code'] ?? '';
  final challenge = uri.queryParameters['challenge'] ?? '';
  if (core.isEmpty || (mode != 'link' && mode != 'approve')) {
    throw const FormatException('Invalid QR login link');
  }
  if (mode == 'link' && code.isEmpty || mode == 'approve' && challenge.isEmpty) {
    throw const FormatException('Invalid QR login link');
  }
  return QrLoginLink(
    core: normalize(core),
    mode: mode,
    code: code,
    challenge: challenge,
  );
}

Json _object(List<int> bytes) {
  try {
    final data = jsonDecode(utf8.decode(bytes));
    return data is Json ? data : <String, dynamic>{};
  } on FormatException {
    return <String, dynamic>{};
  }
}

String _text(Json data, List<String> keys) {
  for (final key in keys) {
    final value = data[key];
    if (value is String && value.isNotEmpty) return value;
  }
  return '';
}

/// Redeems a link-mode QR code at the customer's Core origin.
Future<BlastoAccount> redeemQrLogin(
  QrLoginLink link,
  http.Client client,
) async {
  final response = await client
      .post(
        Uri.parse('${link.core}/api/auth/qr/redeem'),
        headers: const {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'code': link.code}),
      )
      .timeout(const Duration(seconds: 10));
  final data = _object(response.bodyBytes);
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw const FormatException('QR sign-in failed');
  }
  final nested = data['account'] is Json ? data['account'] as Json : data;
  final access = _text(nested, const ['accessToken', 'access_token', 'token']);
  if (access.isEmpty) throw const FormatException('QR sign-in failed');
  final email = _text(nested, const ['email']);
  final name = _text(nested, const ['displayName', 'display_name', 'name']);
  final id = _text(nested, const ['id', 'sub']);
  final expires = _text(nested, const ['expiresAt', 'expires_at']);
  return BlastoAccount(
    id: id.isNotEmpty
        ? id
        : 'qr:${email.isEmpty ? link.host : email}:${link.host}',
    blastoUrl: _text(nested, const ['blastoUrl', 'blasto_url']).isNotEmpty
        ? _text(nested, const ['blastoUrl', 'blasto_url'])
        : link.core,
    email: email,
    displayName: name.isNotEmpty ? name : (email.isNotEmpty ? email : link.host),
    accessToken: access,
    refreshToken: _text(nested, const ['refreshToken', 'refresh_token']),
    idToken: _text(nested, const ['idToken', 'id_token']),
    expiresAt: expires.isNotEmpty
        ? expires
        : DateTime.now().add(const Duration(hours: 1)).toUtc().toIso8601String(),
    addedAt: DateTime.now().toUtc().toIso8601String(),
  );
}

/// Approves another device after the signed-in user confirms the Core host.
Future<void> approveQrLogin(
  QrLoginLink link,
  String token,
  http.Client client,
) async {
  final response = await client
      .post(
        Uri.parse('${link.core}/api/auth/qr/approve'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'challenge': link.challenge,
          'challengeId': link.challenge,
        }),
      )
      .timeout(const Duration(seconds: 10));
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw const FormatException('QR approval failed');
  }
}
