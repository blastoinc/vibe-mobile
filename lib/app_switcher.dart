import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import 'domain.dart';
import 'server.dart';

const _catalog = {
  'command-center': ('Command Center', 'blasto-command-center://'),
  'core': ('Blasto Core', null),
  'vibe': ('Blasto Vibe', 'blasto-vibe://'),
  'pulse': ('Blasto Pulse', 'blasto-pulse://'),
  'bots': ('Blasto Bots', 'blasto-bots://'),
  'admin': ('Blasto Admin', null),
};

Uri? switcherOrigin(
  Object? value, {
  bool local = const bool.fromEnvironment('BLASTO_LOCAL_MODE'),
}) {
  if (value is! String ||
      !RegExp(r'^https?://([a-zA-Z0-9.-]+|\[[a-fA-F0-9:.]+\])(:[0-9]+)?/?$')
          .hasMatch(value)) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || uri.port < 1 || uri.port > 65535) return null;
  final host = uri.host;
  if (uri.scheme == 'http' &&
      !(local && (host == 'localhost' || host == '127.0.0.1'))) {
    return null;
  }
  if (host.contains(':')) {
    return InternetAddress.tryParse(host) == null ? null : uri;
  }
  final labels = host.split('.');
  if (host.length > 253 ||
      labels.any(
        (s) =>
            !RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(s) ||
            const {
              'placeholder',
              'changeme',
              'your-domain',
              'example',
              'invalid',
            }.contains(s),
      ) ||
      RegExp(r'^\d+$').hasMatch(labels.last) &&
          InternetAddress.tryParse(host) == null) {
    return null;
  }
  return uri;
}

class SwitcherApp {
  const SwitcherApp._(
    this.id,
    this.name,
    this.web,
    this.native,
    this.ssoHandoff,
  );
  final String id, name;
  final Uri web;
  final Uri? native;
  final bool ssoHandoff;

  static List<SwitcherApp> parse(List<dynamic> rows) {
    final apps = <SwitcherApp>[];
    final seen = <String>{};
    for (final row in rows.whereType<Json>()) {
      final id = row['id'];
      final entry = _catalog[id];
      final web = switcherOrigin(row['web_url']);
      final sso = row['sso_handoff'];
      if (id is! String ||
          entry == null ||
          web == null ||
          sso is! bool ||
          row['icon_key'] != id ||
          row['name'] != entry.$1 ||
          !row.containsKey('uri_scheme') ||
          row['uri_scheme'] != entry.$2 ||
          !seen.add(id)) {
        continue;
      }
      apps.add(
        SwitcherApp._(
          id,
          entry.$1,
          web,
          entry.$2 == null ? null : Uri.parse('${entry.$2}open'),
          sso,
        ),
      );
    }
    return List.unmodifiable(apps);
  }
}

Future<bool> _launch(Uri uri, LaunchMode mode) => launchUrl(uri, mode: mode);

/// One instance per authenticated Worker. Never persist or share its results.
class AppSwitcher extends ChangeNotifier {
  AppSwitcher(this.worker, {this.probe = canLaunchUrl, this.launch = _launch}) {
    worker?.onSuspended = suspend;
    worker?.onEntitlementRevision = revisionChanged;
    worker?.onLogout = clear;
  }

  final Worker? worker;
  final Future<bool> Function(Uri) probe;
  final Future<bool> Function(Uri, LaunchMode) launch;
  List<SwitcherApp> _apps = const [];
  List<SwitcherApp> get apps => _apps;
  int _revision = -1, _generation = 0;
  DateTime? _last;
  bool _closed = false;
  bool suspended = false;
  Uri? renewal;

  void clear() {
    if (_closed) return;
    _closed = true;
    _generation++;
    _apps = const [];
    renewal = null;
    notifyListeners();
  }

  @override
  void dispose() {
    worker?.onSuspended = null;
    worker?.onEntitlementRevision = null;
    worker?.onLogout = null;
    _closed = true;
    _generation++;
    _apps = const [];
    super.dispose();
  }

  void suspend(Json body) {
    if (_closed) return;
    _generation++;
    suspended = true;
    _apps = const [];
    final raw = body['renewUrl'];
    final url = raw is String ? Uri.tryParse(raw) : null;
    renewal =
        url != null &&
            url.scheme == 'https' &&
            url.host.isNotEmpty &&
            url.userInfo.isEmpty &&
            !url.hasQuery &&
            !url.hasFragment
        ? url
        : null;
    notifyListeners();
  }

  void revisionChanged(int revision) {
    if (_closed || revision <= _revision) return;
    // A push is only a hint. Only the authenticated response sets the revision.
    unawaited(refresh());
  }

  Future<Json> _fetch(Worker api) async {
    try {
      final data = await api.request('/app-switcher');
      if (data.containsKey('switcher')) return data;
    } on WorkerError catch (e) {
      if (e.status != 404 && e.status != 405) rethrow;
    } on FormatException {
      // Older hosts may serve the web shell for unknown routes.
    }
    if (_closed) return {};
    return api.request('/entitlements');
  }

  Future<void> refresh({bool resumed = false}) async {
    final api = worker;
    if (_closed || api == null || api.token == null) return;
    final now = DateTime.now();
    if (resumed &&
        _last != null &&
        now.difference(_last!) < const Duration(minutes: 1)) {
      return;
    }
    _last = now;
    final generation = ++_generation;
    try {
      final data = await _fetch(api);
      if (_generation != generation) return;
      final block = data['switcher'];
      if (data['api_version'] != '1' ||
          block is! Json ||
          block['current_app'] != 'vibe' ||
          block['revision'] is! int ||
          block['revision'] < 0 ||
          block['entitled_apps'] is! List) {
        throw const FormatException();
      }
      final revision = block['revision'] as int;
      if (revision < _revision) return;
      _revision = revision;
      _apps = SwitcherApp.parse(block['entitled_apps']);
      suspended = false;
      renewal = null;
    } on WorkerError catch (e) {
      if (generation != _generation || e.status >= 500) return;
      _apps = const [];
    } on TypeError {
      // The Worker response was not a JSON object.
      if (generation != _generation) return;
      _apps = const [];
    } on FormatException {
      if (generation != _generation) return;
      _apps = const [];
    } catch (_) {
      // Keep the session snapshot through transport failures.
      return;
    }
    notifyListeners();
  }

  Future<bool> open(SwitcherApp app) async {
    bool allowed() =>
        !_closed &&
        !suspended &&
        apps.length > 1 &&
        apps.contains(app) &&
        app.id != 'vibe';
    if (!allowed()) return false;
    final uri = app.native;
    if (uri != null) {
      try {
        if (await probe(uri) &&
            allowed() &&
            await launch(uri, LaunchMode.externalApplication)) {
          return true;
        }
      } catch (_) {
        // The handler may disappear between the probe and launch.
      }
    }
    try {
      return allowed() && await launch(app.web, LaunchMode.inAppBrowserView);
    } catch (_) {
      return false;
    }
  }
}
