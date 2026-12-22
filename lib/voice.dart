import 'dart:convert';
import 'dart:io';
import 'package:record/record.dart';
import 'server.dart';
import 'domain.dart';

class Conversation {
  final recorder = AudioRecorder();
  WebSocket? socket;
  bool muted = false, closed = false;
  Future<void> start(Worker worker, Json settings,
      void Function(String) transcript, void Function() done) async {
    if (!await recorder.hasPermission()) {
      throw StateError('Microphone access required');
    }
    final url = worker.origin.replaceFirst('http', 'ws');
    final ws = await WebSocket.connect('$url/api/voice', headers: {
      'Accept-Language': worker.language,
      if (worker.token != null) 'Authorization': 'Bearer ${worker.token}'
    }).timeout(const Duration(seconds: 10));
    if (closed) {
      await ws.close();
      return;
    }
    socket = ws;
    ws.add(jsonEncode(settings));
    ws.listen((event) {
      if (event is String) transcript(event);
    }, onDone: done, onError: (_) => done(), cancelOnError: true);
    final audio = await recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits, numChannels: 1, sampleRate: 24000));
    audio.listen((chunk) {
      if (!muted && !closed) ws.add(chunk);
    }, onError: (_) => done());
  }

  void stop() {
    closed = true;
    socket?.close();
    recorder.dispose();
  }
}
