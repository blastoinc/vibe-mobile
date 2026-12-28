import 'dart:async';
import 'dart:convert';

import 'coding.dart';
import 'domain.dart';
import 'server.dart';

/// Follows one session on the event stream of the server, which sends the job
/// each time it changes. The server closes the connection after a while, and
/// the next one starts by itself.
class JobStream {
  JobStream(this.worker, this.id, {required this.onJob, required this.onEnd}) {
    unawaited(_connect());
  }
  final Worker worker;
  final String id;
  final void Function(CodingSession) onJob;

  /// Nothing more comes, because the server ended the stream, has none or is
  /// out of reach.
  final void Function() onEnd;

  /// The first job arrived, so nobody needs to ask for the next one.
  bool open = false;

  bool _closed = false, _heard = false, _reading = false, _ended = false;
  String _event = '', _data = '';

  /// The newest job that was not read yet. An older one is skipped.
  String? _latest;
  Duration _pause = const Duration(seconds: 2);
  StreamSubscription<String>? _lines;
  Timer? _timer;

  void close() {
    _closed = true;
    _timer?.cancel();
    unawaited(_lines?.cancel());
  }

  void _end() {
    if (_closed) return;
    close();
    onEnd();
  }

  /// The server speaks at least every 10 seconds. After a longer silence the
  /// connection is lost, or something on the way holds the answer back.
  void _wait() {
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 25), _end);
  }

  Future<void> _connect() async {
    _heard = false;
    _event = _data = '';
    _wait();
    try {
      final events = await worker.jobEvents(id);
      if (_closed) {
        unawaited(events.listen(null).cancel());
        return;
      }
      _lines = const LineSplitter()
          .bind(utf8.decoder.bind(events))
          .listen(_read, onError: (_) => _end(), onDone: _next);
    } catch (_) {
      _end();
    }
  }

  void _next() {
    if (_closed) return;
    if (!_heard) return _end();
    _timer?.cancel();
    _timer = Timer(_pause, _connect);
  }

  void _read(String line) {
    if (_closed) return;
    _wait();
    if (line.startsWith('event:')) {
      _event = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      _data += line.substring(5);
    } else if (line.startsWith('retry:')) {
      // Connecting again and again must not cost more than asking did.
      final pause = int.tryParse(line.substring(6).trim()) ?? 0;
      _pause = Duration(milliseconds: pause.clamp(2000, 30000));
    } else if (line.isEmpty) {
      final event = _event, data = _data;
      _event = _data = '';
      if (event == 'end') {
        _ended = true;
        if (!_reading) _end();
        return;
      }
      if (event != 'job') return;
      _heard = true;
      _latest = data;
      if (!_reading) unawaited(_take());
    }
  }

  Future<void> _take() async {
    _reading = true;
    for (var data = _latest; data != null && !_closed; data = _latest) {
      _latest = null;
      final CodingSession session;
      try {
        final job = data.length > largeAnswer
            ? await readAside(data)
            : jsonDecode(data);
        session = CodingSession.read(job as Json);
      } catch (_) {
        return _end();
      }
      if (_closed) return;
      open = true;
      onJob(session);
    }
    _reading = false;
    if (_ended) _end();
  }
}
