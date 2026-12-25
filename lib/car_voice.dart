import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/i18n/locale_controller.dart';
import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'server.dart';

enum CarVoiceState { idle, listening, thinking, speaking, error }

enum CarCommand {
  status, capture, question, summary;

  String get en => label('en');
  String get es => label('es');

  String label(String locale) {
    final strings = lookupAppLocalizations(Locale(locale == 'es' ? 'es' : 'en'));
    return switch (this) {
      CarCommand.status => strings.carStatus,
      CarCommand.capture => strings.carCapture,
      CarCommand.question => strings.carQuestion,
      CarCommand.summary => strings.carSummary,
    };
  }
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
      this.locales,
      this.microphoneBusy,
      this.scope = 'demo',
      this.bridge = const CarVoiceBridge()})
      : locale = prefs.getString('car.locale') ?? locales?.language ?? 'en',
        autoRead = prefs.getBool('car.read') ?? true {
    if (locale != 'es') locale = 'en';
    locales?.addListener(_followAppLanguage);
    bridge.attach(this);
    refresh();
  }

  final SharedPreferences prefs;
  final Project Function() project;
  final Worker? worker;
  final LocaleController? locales;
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
  AppLocalizations get strings => lookupAppLocalizations(Locale(locale));

  void _followAppLanguage() {
    if (_closed || busy || prefs.containsKey('car.locale')) return;
    final language = locales?.language;
    if (language == null || locale == language) return;
    locale = language;
    reply = '';
    state = CarVoiceState.idle;
    refresh();
  }

  String get title => strings.carTitle;
  String _key(Project p) => 'car.idea:$scope:${p.id}';
  String? get lastIdea => prefs.getString(_key(project()));
  Json get templates => {
        'locale': locale,
        'listen': strings.carSpeak,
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
    if (busy || _closed) return strings.carWait;
    try {
      return await _run(command, idea: idea, siri: siri);
    } finally {
      _followAppLanguage();
    }
  }

  Future<String> _run(String command, {String? idea, required bool siri}) async {
    if (microphoneBusy?.call() ?? false) {
      reply = strings.carEndConversation;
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
        reply = strings.carUnavailable;
        _set(CarVoiceState.error);
      } else {
        if (action == CarCommand.capture) {
          final prompt = strings.carIdeaPrompt;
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
      reply = strings.carCaptureFailed;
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
        final prompt = strings.carInstructions;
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
    final prefix = strings.carOffline;
    final saved = prefs.getString(_key(p));
    final name = p.id == 'root' && (p.name.isEmpty || p.name == 'My project')
        ? strings.myProject
        : p.name.isEmpty
            ? strings.newSession
            : p.name;
    final local = switch (action) {
      CarCommand.status => strings.carAssetCount(name, p.assets.length),
      CarCommand.capture => strings.carSaved,
      CarCommand.question => strings.carSampleQuestion,
      CarCommand.summary => saved == null
          ? strings.carNoIdea
          : strings.carIdeaSummary(saved),
    };
    return drivingReply('$prefix $local');
  }

  @override
  void dispose() {
    _closed = true;
    locales?.removeListener(_followAppLanguage);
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
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final strings = c.strings;
        return Scaffold(
          appBar: AppBar(title: Text(c.title)),
          body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(16), children: [
              ListTile(
                leading: const Icon(Icons.directions_car_outlined),
                title: Text(c.platform ?? strings.carBridgeUnavailable),
                trailing: IconButton(
                  tooltip: strings.refresh,
                  onPressed: c.busy ? null : c.refresh,
                  icon: const Icon(Icons.refresh),
                ),
              ),
              Text(strings.carLanguage),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: 'en', label: Text(strings.carEnglish)),
                  ButtonSegment(value: 'es', label: Text(strings.carSpanish)),
                ],
                selected: {c.locale},
                onSelectionChanged: c.busy ? null : (s) => c.language(s.single),
              ),
              SwitchListTile(
                title: Text(strings.carAutoRead),
                value: c.autoRead,
                onChanged: c.busy ? null : c.readAloud,
              ),
              Card(child: ListTile(
                title: Text(switch (c.state) {
                  CarVoiceState.idle => strings.carReady,
                  CarVoiceState.listening => strings.carListening,
                  CarVoiceState.thinking => strings.carThinking,
                  CarVoiceState.speaking => strings.carSpeaking,
                  CarVoiceState.error => strings.carError,
                }),
                subtitle: c.reply.isEmpty ? null : Text(c.reply),
              )),
              FilledButton.icon(
                onPressed: c.busy ? null : () => c.run('listen'),
                icon: const Icon(Icons.mic),
                label: Text(strings.carSpeak),
              ),
              for (final action in CarCommand.values)
                ListTile(
                  title: Text(action.label(c.locale)),
                  trailing: const Icon(Icons.play_arrow),
                  onTap: c.busy ? null : () => c.run(action.name),
                ),
              if (c.lastIdea case final String idea)
                ListTile(title: Text(strings.carLatestIdea), subtitle: Text(idea)),
            ]),
          ),
        );
      },
    );
  }
}
