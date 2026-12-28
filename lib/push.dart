import 'dart:convert';
import 'dart:io';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'domain.dart';
import 'server.dart';

enum Permission { notDetermined, granted, denied }

abstract interface class PushAdapter {
  Future<Permission> request();
  Future<String?> token();
}

class FirebasePush implements PushAdapter {
  Future<void>? _started;
  Future<void> start(Inbox inbox) => _started ??= _start(inbox);

  Future<void> _start(Inbox inbox) async {
    await Firebase.initializeApp();
    void receive(RemoteMessage m, [bool opened = false]) {
      if (!inbox.enabled) return;
      inbox.receive({
        'title': m.notification?.title,
        'body': m.notification?.body,
        'id': m.messageId,
        if (m.sentTime != null)
          'sentTime': m.sentTime!.toUtc().toIso8601String(),
        ...m.data
      }, opened: opened);
    }

    FirebaseMessaging.onMessage.listen(receive);
    FirebaseMessaging.onMessageOpenedApp.listen((m) => receive(m, true));
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial != null) receive(initial, true);
  }

  @override
  Future<Permission> request() async {
    // Settings can ask before the start is done.
    await _started;
    return switch ((await FirebaseMessaging.instance.requestPermission())
        .authorizationStatus) {
      AuthorizationStatus.denied => Permission.denied,
      AuthorizationStatus.notDetermined => Permission.notDetermined,
      _ => Permission.granted
    };
  }

  @override
  Future<String> token() async {
    final messaging = FirebaseMessaging.instance;
    final registration = messaging.onRegistered.first;
    await messaging.register();
    return registration.timeout(const Duration(seconds: 20));
  }
}

Future<void> updateBadge(int count) async {
  try {
    await const MethodChannel('dev.blasto.vibe_app/badges')
        .invokeMethod<void>('setBadgeCount', count);
  } on MissingPluginException {
    return;
  } on PlatformException {
    return;
  }
}

enum PageTab { workspace, assets, vcs, notifications, settings }

class Notice {
  DateTime? get sentTime =>
      DateTime.tryParse(data['sentTime']?.toString() ?? '')?.toLocal();
  Notice(this.data);
  final Json data;
  String get id => data['id'];
  String get project => data['projectId'];
  String get title => data['title']?.toString() ?? 'Blasto Vibe';
  String get body => data['body']?.toString() ?? '';
  int get count => data['read'] == true
      ? 0
      : (int.tryParse('${data["unreadDelta"]}') ?? 1).clamp(0, 999999);
  PageTab get tab =>
      PageTab.values
          .where((t) => t.name == '${data["tab"]}'.toLowerCase())
          .firstOrNull ??
      PageTab.workspace;
  FlowMode get flow =>
      FlowMode.values
          .where(
              (f) => f.name == '${data["flow"] ?? data["tab"]}'.toLowerCase())
          .firstOrNull ??
      FlowMode.chat;
}

class Inbox extends ChangeNotifier {
  Inbox(this.prefs, this.adapter, {this.badge = updateBadge}) {
    load();
  }
  final SharedPreferences prefs;
  final PushAdapter adapter;
  final Future<void> Function(int) badge;
  final items = <Notice>[];
  Notice? target;
  String get scope =>
      Servers(prefs).demo ? 'demo' : Servers(prefs).active ?? 'setup';
  void load() {
    target = null;
    items
      ..clear()
      ..addAll((prefs.getStringList('inbox:$scope') ?? [])
          .map((s) => Notice(jsonDecode(s))));
    badge(total);
  }

  Permission get permission => Permission.values
      .byName(prefs.getString('permission') ?? 'notDetermined');
  bool get enabled => prefs.getBool('push') ?? false;
  String? get registered => prefs.getString('registered');
  Json device(String token) => {
        'token': token,
        'platform': Platform.operatingSystem,
        'deviceId': prefs.getString('deviceId')
      };
  Future<void> enable(Worker worker) async {
    final result = await adapter.request();
    await prefs.setString('permission', result.name);
    notifyListeners();
    if (result != Permission.granted) {
      if (enabled) await disable(worker);
      return;
    }
    final token = await adapter.token();
    if (token == null || token.isEmpty) {
      throw StateError('Push token unavailable');
    }
    if (!prefs.containsKey('deviceId')) {
      await prefs.setString('deviceId', newId());
    }
    if (registered != null && registered != token) await disable(worker);
    await worker.registerPushToken(device(token));
    await prefs.setString('registered', token);
    await prefs.setBool('push', true);
    notifyListeners();
  }

  Future<void> disable(Worker worker) async {
    if (registered != null) {
      await worker.unregisterPushToken(device(registered!));
    }
    await prefs.remove('registered');
    await prefs.setBool('push', false);
    notifyListeners();
  }

  int unread({String? project, PageTab? tab, FlowMode? flow}) => items
      .where((n) =>
          (project == null || n.project == project) &&
          (tab == null || n.tab == tab) &&
          (flow == null || n.flow == flow))
      .fold(0, (sum, n) => sum + n.count);
  int get total => unread();
  void Function(int)? onEntitlementRevision;

  /// Tells that a new notification for a session arrived in the open app.
  void Function(String session)? onArrival;

  void receive(Json data, {bool opened = false}) {
    final revision = int.tryParse(data['entitlements_revision'].toString());
    if (revision != null) onEntitlementRevision?.call(revision);
    if (data['projectId'] is! String || data['id'] is! String) return;
    final existing = items.where((n) => n.id == data['id']).firstOrNull;
    final n = existing ?? Notice({...data, 'read': false});
    if (existing == null) items.insert(0, n);
    if (opened) {
      open(n);
    } else {
      sync();
      if (existing == null) onArrival?.call(n.project);
    }
  }

  void open(Notice n) {
    target = n;
    read(n.project);
  }

  void read([String? project]) {
    for (final n in items) {
      if (project == null || n.project == project) n.data['read'] = true;
    }
    sync();
  }

  void prune(Set<String> ids) {
    items.removeWhere((n) => ids.contains(n.project));
    sync();
  }

  void sync() {
    prefs.setStringList(
        'inbox:$scope', items.map((n) => jsonEncode(n.data)).toList());
    badge(total);
    notifyListeners();
  }
}
