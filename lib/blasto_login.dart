import 'dart:convert';

import 'package:http/http.dart' as http;

import 'core_sso.dart';
import 'domain.dart';
import 'server.dart';

const _appLabels = {'core', 'vibe', 'bots', 'pulse', 'command', 'admin'};

/// Resolved Vibe workspace and optional Blasto Core origins.
class BlastoTargets {
  const BlastoTargets({required this.vibe, this.core});
  final String vibe;
  final String? core;
}

/// Host shown in the Blasto URL field, without a scheme.
String displayBlastoUrl(String? saved, String? active) {
  for (final value in [saved, active]) {
    if (value == null || value.trim().isEmpty) continue;
    try {
      return Uri.parse(normalize(value)).authority;
    } on FormatException {
      final trimmed = value.trim().replaceFirst(RegExp(r'^https?://'), '');
      if (trimmed.isNotEmpty) return trimmed.replaceAll(RegExp(r'/+$'), '');
    }
  }
  return '';
}

String _origin(Uri base, String host) => base.replace(host: host).origin;

List<String> _unique(Iterable<String> values) {
  final seen = <String>{};
  return [
    for (final value in values)
      if (seen.add(value)) value
  ];
}

/// Candidate Vibe origins derived from the entered Blasto URL.
List<String> vibeCandidates(String origin) {
  final uri = Uri.parse(origin);
  final labels = uri.host.split('.');
  final first = labels.first;
  return _unique([
    origin,
    if (_appLabels.contains(first) && first != 'vibe' && labels.length >= 2)
      _origin(uri, ['vibe', ...labels.skip(1)].join('.')),
    if (first == 'blasto' && labels.length >= 3)
      _origin(uri, ['vibe', ...labels.skip(1)].join('.')),
    if (first != 'vibe') _origin(uri, 'vibe.${uri.host}'),
  ]);
}

/// Candidate Core origins derived from the entered Blasto URL and Vibe origin.
List<String> coreCandidates(String origin, [String? vibe]) {
  final uri = Uri.parse(origin);
  final labels = uri.host.split('.');
  final first = labels.first;
  final vibeUri = vibe == null ? null : Uri.tryParse(vibe);
  final vibeLabels = vibeUri?.host.split('.') ?? const <String>[];
  return _unique([
    origin,
    if (vibe != null) vibe,
    if (_appLabels.contains(first) && first != 'core' && labels.length >= 2)
      _origin(uri, ['core', ...labels.skip(1)].join('.')),
    if (first == 'blasto' && labels.length >= 3)
      _origin(uri, ['core', ...labels.skip(1)].join('.')),
    if (first != 'core') _origin(uri, 'core.${uri.host}'),
    if (vibeUri != null &&
        vibeLabels.isNotEmpty &&
        vibeLabels.first == 'vibe' &&
        vibeLabels.length >= 2)
      vibeUri.replace(host: ['core', ...vibeLabels.skip(1)].join('.')).origin,
  ]);
}

Future<Json?> _read(http.Client client, Uri url) async {
  try {
    final response = await client
        .get(url, headers: const {'Accept': 'application/json'}).timeout(
            const Duration(seconds: 6));
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    return data is Json ? data : null;
  } catch (_) {
    return null;
  }
}

Future<bool> isCoreOrigin(String origin, http.Client client) async {
  try {
    await CoreProvider.discover(origin, client);
    return true;
  } on Exception {
    // Fall through to public capabilities when discovery is unavailable.
  }
  final caps = await _read(client, Uri.parse('$origin/api/capabilities'));
  return caps != null && caps['service'] == 'core';
}

Future<bool> isVibeOrigin(String origin, http.Client client) async {
  if (await isCoreOrigin(origin, client)) return false;
  final caps = await _read(client, Uri.parse('$origin/api/capabilities'));
  if (caps != null && caps['service'] is String && caps['service'] != 'vibe') {
    return false;
  }
  return Worker(origin, client: client).healthy();
}

/// Finds the Vibe workspace and Core sign-in origin for a customer Blasto URL.
Future<BlastoTargets> resolveBlasto(String input, http.Client client) async {
  final origin = normalize(input);
  String? vibe;
  for (final candidate in vibeCandidates(origin)) {
    if (await isVibeOrigin(candidate, client)) {
      vibe = candidate;
      break;
    }
  }
  if (vibe == null) {
    throw const FormatException(invalidHostMessage);
  }

  String? core;
  try {
    if (await usesCore(vibe, client)) {
      core = (await CoreProvider.find(vibe, client)).issuer;
    }
  } on Exception {
    // Sibling discovery still runs when the workspace redirect is missing.
  }
  if (core == null) {
    for (final candidate in coreCandidates(origin, vibe)) {
      if (await isCoreOrigin(candidate, client)) {
        core = candidate;
        break;
      }
    }
  }
  return BlastoTargets(vibe: vibe, core: core);
}
