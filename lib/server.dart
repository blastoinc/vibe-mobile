import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'domain.dart';

String normalize(String input) {
  final raw = input.trim();
  final value = raw.contains('://') ? raw : 'https://$raw';
  const error =
      FormatException('Enter a valid HTTPS host, such as vibe.blasto.dev');
  if (!RegExp(r'^https?://[a-zA-Z0-9.-]+(:[0-9]+)?/*$', caseSensitive: false)
      .hasMatch(value)) {
    throw error;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || uri.port < 1 || uri.port > 65535) throw error;
  final host = uri.host;
  final local = host == 'localhost' || host == '127.0.0.1';
  if (!local &&
      (uri.scheme != 'https' ||
          !host.contains('.') ||
          RegExp(r'^\d+$').hasMatch(host.split('.').last) &&
              InternetAddress.tryParse(host) == null)) {
    throw error;
  }
  if (host.length > 253 ||
      host.split('.').any((s) =>
          !RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(s))) {
    throw error;
  }
  return uri.origin;
}

class Servers {
  Servers(this.prefs);
  final SharedPreferences prefs;
  List<String> get saved => prefs.getStringList('servers') ?? [];
  String? get active => prefs.getString('active');
  bool get demo => prefs.getBool('demo') ?? false;
  Future<void> select(String input) async {
    final url = normalize(input);
    await prefs.setStringList('servers', {...saved, url}.toList());
    await prefs.setString('active', url);
    await offline(false);
  }

  Future<void> offline(bool value) => prefs.setBool('demo', value);
}

const native = MethodChannel('dev.blasto.vibe/mobile');

class Worker {
  Worker(this.origin, {this.token, http.Client? client})
      : client = client ?? http.Client();
  final String origin;
  final String? token;
  final http.Client client;
  Future<Json> registerPushToken(Json device) =>
      request("/push/register", data: device);
  Future<Json> unregisterPushToken(Json device) =>
      request("/push/unregister", data: device);
  Future<bool> healthy() async {
    try {
      final response = await request('/health');
      return response['ok'] != false && response['status'] != 'error';
    } catch (_) {
      return false;
    }
  }

  Future<ServerCapabilities> fetchCapabilities() async =>
      ServerCapabilities.read(
          await request('/vibe/capabilities', allowMissing: true));

  Future<List<Project>> fetchSharedProjects() async {
    final data = await request('/vibe/projects', allowMissing: true);
    return (data['projects'] as List? ?? [])
        .whereType<Json>()
        .map(Project.read)
        .toList();
  }

  String _contextPath(String id) =>
      '/vibe/projects/${Uri.encodeComponent(id)}/context';

  Future<ProjectContext> fetchProjectContext(String projectId) async =>
      ProjectContext.read(await request(_contextPath(projectId)));

  Future<SharedContextEntry> postProjectContext(
      String projectId, SharedContextEntry entry) async {
    final result = await request(_contextPath(projectId), data: entry.toJson());
    if (result['ok'] == false) throw const HttpException('Note rejected');
    return SharedContextEntry.read(
        {...entry.toJson(), ...?(result['entry'] as Json?)});
  }

  Future<RemoteStorageConfig> fetchStorageConfig() async =>
      RemoteStorageConfig.read(await request('/storage/config'));

  Future<RemoteStorageConfig> updateStorageConfig(
      RemoteStorageConfig config) async {
    final result =
        await request('/storage/config', method: 'PUT', data: config.toJson());
    if (result['ok'] == false) throw const HttpException('Update rejected');
    return result.containsKey('config') || result.containsKey('database')
        ? RemoteStorageConfig.read(result)
        : config;
  }

  Future<StorageTestResult> testStorageConfig(
          RemoteStorageConfig config) async =>
      StorageTestResult.read(await request('/storage/test',
          data: config.toJson(), validation: true));

  Future<Json> request(String path,
      {Json? data,
      Asset? upload,
      String? method,
      bool allowMissing = false,
      bool validation = false}) async {
    final uri = Uri.parse('$origin/api$path');
    final http.BaseRequest req;
    if (upload != null) {
      req = http.MultipartRequest('POST', uri)
        ..fields.addAll(data!.cast<String, String>())
        ..files.add(await http.MultipartFile.fromPath('file', upload.path,
            filename: upload.name));
    } else {
      final r = http.Request(method ?? (data == null ? 'GET' : 'POST'), uri);
      if (data != null) {
        r.headers['content-type'] = 'application/json';
        r.body = jsonEncode(data);
      }
      req = r;
    }
    req.followRedirects = false;
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    final response = await client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(Duration(seconds: path == '/health' ? 6 : 90));
    if (allowMissing && response.statusCode == 404) return {};
    if (validation && [400, 422].contains(response.statusCode)) {
      return {
        ...jsonDecode(utf8.decode(response.bodyBytes)) as Json,
        'ok': false
      };
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('Worker returned ${response.statusCode}');
    }
    if (response.bodyBytes.isEmpty) return {};
    return jsonDecode(utf8.decode(response.bodyBytes)) as Json;
  }
}
