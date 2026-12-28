import 'core/i18n/date_time_format.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app.dart';
import 'domain.dart';
import 'push.dart';

Future<Asset?> pickAsset() async {
  final file = (await FilePicker.platform.pickFiles())?.files.single;
  if (file == null || file.path == null) return null;
  return Asset(newId(), file.name, file.path!, file.size,
      lookupMimeType(file.name) ?? 'application/octet-stream');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDates();
  final prefs = await SharedPreferences.getInstance();
  final push = FirebasePush();
  final inbox = Inbox(prefs, push);
  runApp(VibeApp(inbox, pickAsset));
  // The first screen does not wait for notifications. One that started the app
  // opens its session as soon as it is read here.
  await WidgetsBinding.instance.endOfFrame;
  try {
    await push.start(inbox);
  } catch (e) {
    debugPrint('Push unavailable: $e');
  }
}
