import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'domain.dart';
import 'server.dart';

enum CarVoiceState { idle, listening, thinking, speaking, error }

enum CarCommand {
  status('Check project status', 'Estado del proyecto'),
  capture('Capture new app idea', 'Capturar nueva idea'),
  question('Read next clarifying question', 'Leer siguiente pregunta'),
  summary('Read worksheet summary', 'Leer resumen de hoja de trabajo');

  const CarCommand(this.en, this.es);
  final String en, es;
  String label(String locale) => locale == 'es' ? es : en;
}

String drivingReply(String input) {
  final text = input.replaceAll(RegExp(r'\s+'), ' ').trim();
  final sentences = RegExp(r'[^.!?。！？]+[.!?。！？]*')
      .allMatches(text)
      .take(2)
      .map((match) => match[0]!.trim())
      .join(' ');
  if (sentences.length <= 220) return sentences;
  final buffer = StringBuffer();
  for (final character in sentences.characters) {
    if (buffer.length + character.length > 219) break;
    buffer.write(character);
  }
  return '${buffer.toString().trimRight()}…';
}

class CarVoiceBridge {
  const CarVoiceBridge();
  static const channel = MethodChannel('dev.blasto.vibe_app/car_voice');
  static CarVoiceController? _owner;

  void attach(CarVoiceController controller) {
    _owner = controller;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'getTemplates':
          return controller.templates;
        case 'voiceCommand':
          final args = call.arguments;
          if (args is! Map ||
              args['command'] is! String ||
              (args['idea'] != null && args['idea'] is! String)) {
            throw PlatformException(code: 'invalid_command');
          }
          return controller.run(args['command'],
              idea: args['idea'] as String?, siri: args['source'] == 'siri');
        default:
          throw MissingPluginException();
      }
    });
  }

  void detach(CarVoiceController controller) {
    if (_owner != controller) return;
    _owner = null;
    channel.setMethodCallHandler(null);
    send('disconnect', const {});
  }

  Future<String?> send(String method, Json data) async {
    try {
      return await channel.invokeMethod<String>(method, data);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

class CarVoiceController extends ChangeNotifier {
  CarVoiceController(this.prefs, this.project,
      {this.worker,
      this.microphoneBusy,
      this.scope = 'demo',
      this.bridge = const CarVoiceBridge()})
      : locale = prefs.getString('car.locale') == 'es' ? 'es' : 'en',
        autoRead = prefs.getBool('car.read') ?? true {
    bridge.attach(this);
    refresh();
  }

  final SharedPreferences prefs;
  final Project Function() project;
  final Worker? worker;
  final bool Function()? microphoneBusy;
  final String scope;
  final CarVoiceBridge bridge;
  String locale;
  bool autoRead;
  String? platform;
  String reply = '';
  CarVoiceState state = CarVoiceState.idle;
  bool _closed = false;
  bool get busy => state != CarVoiceState.idle && state != CarVoiceState.error;
  String tr(String en, String es) => locale == 'es' ? es : en;
  String get title => tr('Voice & Car Mode', 'Voz y modo coche');
  String _key(Project p) => 'car.idea:$scope:${p.id}';
  String? get lastIdea => prefs.getString(_key(project()));
  Json get templates => {
        'locale': locale,
        'listen': tr('Speak a command', 'Di un comando'),
        'items': [
          for (final action in CarCommand.values)
            {'id': action.name, 'title': action.label(locale)}
        ]
      };

  Future<void> refresh() async {
    platform = await bridge.send('templates', templates);
    if (!_closed) notifyListeners();
  }

  Future<void> language(String value) async {
    if (busy || (value != 'en' && value != 'es')) return;
    locale = value;
    reply = '';
    _set(CarVoiceState.idle);
    await prefs.setString('car.locale', value);
    if (!_closed) await refresh();
  }

  Future<void> readAloud(bool value) async {
    autoRead = value;
    notifyListeners();
    await prefs.setBool('car.read', value);
  }

  void _set(CarVoiceState value) {
    state = value;
    if (!_closed) notifyListeners();
  }

  Future<String> _listen(String prompt) async {
    reply = prompt;
    _set(CarVoiceState.listening);
    final text = await bridge.send('listen', {'locale': locale, 'text': prompt});
    return text?.trim() ?? '';
  }

  Future<String> run(String command, {String? idea, bool siri = false}) async {
    if (busy || _closed) return tr('Please wait.', 'Espera un momento.');
    if (microphoneBusy?.call() ?? false) {
      reply = tr('End the voice conversation first.',
          'Termina primero la conversación de voz.');
      _set(CarVoiceState.error);
      return reply;
    }
    final p = project();
    reply = '';
    try {
      final input = command == 'listen'
          ? await _listen(templates['listen'] as String)
          : command;
      String normalize(String s) =>
          s.toLowerCase().replaceAll(RegExp(r'[¿?¡!.]'), '').trim();
      final phrase = normalize(input);
      CarCommand? action;
      for (final item in CarCommand.values) {
        if ([item.name, item.en, item.es].map(normalize).contains(phrase)) {
          action = item;
          break;
        }
      }
      if (_closed) return '';
      if (action == null) {
        reply = tr('Command unavailable. Check microphone access or try again.',
            'Comando no disponible. Revisa el micrófono o inténtalo de nuevo.');
        _set(CarVoiceState.error);
      } else {
        if (action == CarCommand.capture) {
          final prompt = tr(
              'What is your app idea?', '¿Cuál es tu idea de aplicación?');
          idea = idea?.trim() ?? await _listen(prompt);
          if (_closed) return '';
          _set(CarVoiceState.thinking);
          if (idea.isEmpty || !await prefs.setString(_key(p), idea)) {
            throw StateError('capture');
          }
          if (_closed) return '';
        } else {
          _set(CarVoiceState.thinking);
        }
        reply = await _answer(
            p, action, action == CarCommand.capture ? idea : null);
      }
    } catch (_) {
      reply = tr('Could not capture the idea. Please try again.',
          'No se pudo guardar la idea. Inténtalo de nuevo.');
      _set(CarVoiceState.error);
    }
    if (_closed) return '';
    final failed = state == CarVoiceState.error;
    if (autoRead && !siri) {
      _set(CarVoiceState.speaking);
      final result = await bridge.send('speak', {'locale': locale, 'text': reply});
      if (result == null) {
        _set(CarVoiceState.error);
        return reply;
      }
    }
    _set(failed ? CarVoiceState.error : CarVoiceState.idle);
    return reply;
  }

  Future<String> _answer(Project p, CarCommand action, String? idea) async {
    final api = worker;
    if (api != null) {
      try {
        final prompt = tr('Reply in English in at most two short sentences.',
            'Responde en español con dos frases cortas como máximo.');
        final result = await api.request('/chat', data: {
          'projectId': p.id,
          'flow': 'chat',
          'model': resolve(FlowMode.chat).model.id,
          'message': '$prompt ${action.label(locale)}${idea == null ? '' : ': $idea'}'
        }).timeout(const Duration(seconds: 7));
        final answer = drivingReply(result['reply'] as String);
        if (answer.isNotEmpty) return answer;
      } catch (_) {
        // Keep local capture available even if the Worker cannot respond.
      }
    }
    final prefix = tr('Offline.', 'Sin conexión.');
    final saved = prefs.getString(_key(p));
    final local = switch (action) {
      CarCommand.status => tr('${p.name} has ${p.assets.length} assets',
          '${p.name} tiene ${p.assets.length} archivos'),
      CarCommand.capture => tr('Idea saved on this device', 'Idea guardada en este dispositivo'),
      CarCommand.question => tr('Who will use the app?', '¿Quién usará la aplicación?'),
      CarCommand.summary => saved == null
          ? tr('No local idea yet', 'Todavía no hay una idea local')
          : tr('Latest idea: $saved', 'Última idea: $saved'),
    };
    return drivingReply('$prefix $local');
  }

  @override
  void dispose() {
    _closed = true;
    bridge.detach(this);
    super.dispose();
  }
}

class CarVoiceModeScreen extends StatelessWidget {
  const CarVoiceModeScreen(this.controller, {super.key});
  final CarVoiceController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final tr = c.tr;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(c.title)),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            ListTile(
              leading: const Icon(Icons.directions_car_outlined),
              title: Text(c.platform ?? tr('Bridge unavailable', 'Conexión no disponible')),
              trailing: IconButton(
                tooltip: tr('Refresh', 'Actualizar'),
                onPressed: c.busy ? null : c.refresh,
                icon: const Icon(Icons.refresh),
              ),
            ),
            Text(tr('Voice language', 'Idioma de voz')),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'en', label: Text(tr('English', 'Inglés'))),
                ButtonSegment(value: 'es', label: Text(tr('Spanish', 'Español'))),
              ],
              selected: {c.locale},
              onSelectionChanged: c.busy ? null : (s) => c.language(s.single),
            ),
            SwitchListTile(
              title: Text(tr('Auto-read replies', 'Leer respuestas en voz alta')),
              value: c.autoRead,
              onChanged: c.busy ? null : c.readAloud,
            ),
            Card(child: ListTile(
              title: Text(switch (c.state) {
                CarVoiceState.idle => tr('Ready', 'Listo'),
                CarVoiceState.listening => tr('Listening', 'Escuchando'),
                CarVoiceState.thinking => tr('Thinking', 'Pensando'),
                CarVoiceState.speaking => tr('Speaking', 'Hablando'),
                CarVoiceState.error => tr('Voice error', 'Error de voz'),
              }),
              subtitle: c.reply.isEmpty ? null : Text(c.reply),
            )),
            FilledButton.icon(
              onPressed: c.busy ? null : () => c.run('listen'),
              icon: const Icon(Icons.mic),
              label: Text(tr('Speak a command', 'Di un comando')),
            ),
            for (final action in CarCommand.values)
              ListTile(
                title: Text(action.label(c.locale)),
                trailing: const Icon(Icons.play_arrow),
                onTap: c.busy ? null : () => c.run(action.name),
              ),
            if (c.lastIdea case final String idea)
              ListTile(title: Text(tr('Latest idea', 'Última idea')), subtitle: Text(idea)),
          ]),
        ),
      ),
    );
  }
}
