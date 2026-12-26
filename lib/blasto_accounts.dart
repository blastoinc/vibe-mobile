import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'domain.dart';

const blastoAccountsKey = 'blasto_accounts_v1';
const blastoAccountsChannel = MethodChannel('dev.blasto.vibe_app/accounts');

bool get _nativeAccounts =>
    !kIsWeb && (Platform.isIOS || Platform.isAndroid);

/// One saved Blasto sign-in shared by the four mobile apps.
class BlastoAccount {
  const BlastoAccount({
    required this.id,
    required this.blastoUrl,
    required this.email,
    required this.displayName,
    required this.accessToken,
    required this.refreshToken,
    required this.idToken,
    required this.expiresAt,
    required this.addedAt,
  });

  final String id, blastoUrl, email, displayName;
  final String accessToken, refreshToken, idToken, expiresAt, addedAt;

  Json toJson() => {
        'id': id,
        'blastoUrl': blastoUrl,
        'email': email,
        'displayName': displayName,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'idToken': idToken,
        'expiresAt': expiresAt,
        'addedAt': addedAt,
      };

  static BlastoAccount? parse(Object? value) {
    if (value is! Json) return null;
    String text(String key) => value[key] is String ? value[key] as String : '';
    final id = text('id');
    if (id.isEmpty) return null;
    return BlastoAccount(
      id: id,
      blastoUrl: text('blastoUrl'),
      email: text('email'),
      displayName: text('displayName'),
      accessToken: text('accessToken'),
      refreshToken: text('refreshToken'),
      idToken: text('idToken'),
      expiresAt: text('expiresAt'),
      addedAt: text('addedAt'),
    );
  }
}

/// Shared `blasto_accounts_v1` document.
class BlastoAccountStore {
  const BlastoAccountStore({this.activeAccountId = '', this.accounts = const []});

  final String activeAccountId;
  final List<BlastoAccount> accounts;

  BlastoAccount? get active {
    for (final account in accounts) {
      if (account.id == activeAccountId) return account;
    }
    return accounts.isEmpty ? null : accounts.first;
  }

  Json toJson() => {
        'activeAccountId': active?.id ?? '',
        'accounts': [for (final account in accounts) account.toJson()],
      };

  String encode() => jsonEncode(toJson());

  static BlastoAccountStore parse(Object? value) {
    Json data = const {};
    if (value is String && value.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Json) data = decoded;
      } on FormatException {
        return const BlastoAccountStore();
      }
    } else if (value is Json) {
      data = value;
    }
    final accounts = <BlastoAccount>[];
    final seen = <String>{};
    for (final item in data['accounts'] is List ? data['accounts'] as List : const []) {
      final account = BlastoAccount.parse(item);
      if (account != null && seen.add(account.id)) accounts.add(account);
    }
    final active = data['activeAccountId'] is String
        ? data['activeAccountId'] as String
        : '';
    return BlastoAccountStore(activeAccountId: active, accounts: accounts);
  }
}

/// Combines two stores. Later [addedAt] or [expiresAt] wins for the same id.
BlastoAccountStore mergeAccountStores(
    BlastoAccountStore local, BlastoAccountStore peer) {
  final byId = <String, BlastoAccount>{
    for (final account in local.accounts) account.id: account,
  };
  for (final account in peer.accounts) {
    final current = byId[account.id];
    if (current == null || _newer(account, current)) byId[account.id] = account;
  }
  final accounts = byId.values.toList();
  var active = local.activeAccountId;
  if (active.isEmpty || accounts.every((account) => account.id != active)) {
    active = peer.activeAccountId;
  }
  if (active.isEmpty || accounts.every((account) => account.id != active)) {
    active = accounts.isEmpty ? '' : accounts.first.id;
  }
  return BlastoAccountStore(activeAccountId: active, accounts: accounts);
}

bool _newer(BlastoAccount next, BlastoAccount current) {
  final nextTime = next.expiresAt.isNotEmpty ? next.expiresAt : next.addedAt;
  final currentTime =
      current.expiresAt.isNotEmpty ? current.expiresAt : current.addedAt;
  return nextTime.compareTo(currentTime) >= 0;
}

/// Reads and writes the shared account store on this device.
class BlastoAccounts {
  BlastoAccounts(this.prefs);
  final SharedPreferences prefs;
  BlastoAccountStore store = const BlastoAccountStore();

  Future<BlastoAccountStore> load() async {
    store = BlastoAccountStore.parse(await _read());
    return store;
  }

  Future<BlastoAccountStore> sync() async {
    await load();
    for (final peer in await _peers()) {
      store = mergeAccountStores(store, BlastoAccountStore.parse(peer));
    }
    await save(store);
    return store;
  }

  Future<void> save(BlastoAccountStore next) async {
    store = next;
    final json = next.encode();
    if (!_nativeAccounts) {
      await prefs.setString(blastoAccountsKey, json);
      return;
    }
    try {
      await blastoAccountsChannel.invokeMethod<void>('write', json);
      await prefs.remove(blastoAccountsKey);
    } on MissingPluginException {
      await prefs.setString(blastoAccountsKey, json);
    } on PlatformException {
      // Native storage can be unavailable before the first unlock.
      await prefs.setString(blastoAccountsKey, json);
    }
  }

  Future<void> upsert(BlastoAccount account, {bool makeActive = true}) async {
    await load();
    final accounts = [
      for (final item in store.accounts)
        if (item.id != account.id) item,
      account,
    ];
    await save(BlastoAccountStore(
      activeAccountId: makeActive ? account.id : store.activeAccountId,
      accounts: accounts,
    ));
  }

  Future<BlastoAccount?> remove(String id) async {
    await load();
    final accounts = [
      for (final item in store.accounts)
        if (item.id != id) item
    ];
    final next = accounts.isEmpty
        ? const BlastoAccountStore()
        : BlastoAccountStore(
            activeAccountId: store.activeAccountId == id
                ? accounts.first.id
                : store.activeAccountId,
            accounts: accounts,
          );
    await save(next);
    return next.active;
  }

  Future<void> activate(String id) async {
    await load();
    if (store.accounts.every((account) => account.id != id)) return;
    await save(BlastoAccountStore(activeAccountId: id, accounts: store.accounts));
  }

  Future<String?> _read() async {
    if (_nativeAccounts) {
      try {
        final native = await blastoAccountsChannel.invokeMethod<String>('read');
        if (native != null && native.trim().isNotEmpty) return native;
      } on MissingPluginException {
        // Fall through to the local copy.
      } on PlatformException {
        // Fall through when Keychain or the provider is unavailable.
      }
    }
    return prefs.getString(blastoAccountsKey);
  }

  Future<List<String>> _peers() async {
    if (!_nativeAccounts) return const [];
    try {
      final peers =
          await blastoAccountsChannel.invokeMethod<List<dynamic>>('peers');
      return [
        for (final peer in peers ?? const [])
          if (peer is String && peer.trim().isNotEmpty) peer
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }
}

Json idTokenClaims(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return const {};
  try {
    final data = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    return data is Json ? data : const {};
  } on FormatException {
    return const {};
  }
}
