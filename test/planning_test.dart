import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/push.dart';
import 'domain_test.dart' show FakePush;
import 'package:vibe_mobile/context.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/features.dart';
import 'package:vibe_mobile/ideas.dart';
import 'package:vibe_mobile/questions.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/worksheets.dart';
import 'helpers.dart';

Future<void> tap(WidgetTester t, String title) async {
  final target = find.text(title).first;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  test('server worksheet selections and text round-trip with mobile fields',
      () {
    final sheet = PlanningWorksheet.read({
      'id': 'garden',
      'title': 'Garden',
      'sections': [
        {
          'id': 'scope',
          'title': 'Scope',
          'questions': [
            {
              'id': 'language',
              'prompt': 'Stack',
              'input_type': 'select',
              'options': ['guardrail', 'blasto']
            },
            {'id': 'rules', 'prompt': 'Rules'},
          ],
        }
      ],
      'answers': {
        'language': {'value': 'guardrail'},
        'rules': {'value': 'Keep orders private'},
      },
    });
    expect(sheet.requestAnswers['language']['selected'], ['guardrail']);
    expect(sheet.requestAnswers['language']['value'], 'guardrail');
    expect(sheet.requestAnswers['rules']['value'], 'Keep orders private');
    expect(Walkthrough.read({}).ruleExample, isNull);
    expect(
        Walkthrough.read({
          'rule_example': {'article': 'planning'}
        }).ruleExample?['article'],
        'planning');
  });

  const question = {
    'id': 'platform',
    'question': 'Which platform?',
    'input_type': 'select',
    'options': [
      {'value': 'web', 'label': 'Web', 'recommended': true},
      'Mobile'
    ],
    'allow_custom': true
  };
  test('legacy questions and session round trips preserve option values', () {
    final legacy = StructuredQuestion.read('Who?');
    expect(legacy.text, isTrue);
    expect(legacy.answer([], ' Me ')['answer'], 'Me');
    final session = IdeaGeneratorSession.read({
      'session': {
        'id': 'i',
        'ideas': [
          {'id': 'idea'}
        ]
      },
      'next_question': question
    });
    final restored = IdeaGeneratorSession.read(jsonDecode(jsonEncode(session)));
    expect(restored.id, 'i');
    expect(restored.ideas.single['id'], 'idea');
    final q = restored.nextQuestion!;
    expect(q.toJson(), question);
    expect(q.initial()['selected'], ['web']);
    expect(q.answer(['web'], 'Responsive')['answer'], 'Web, Responsive');
  });
  test('context metadata survives serialization', () {
    final data = {
      'id': 'x',
      'content': 'Use Dart',
      'category': 'preference',
      'confidence': 0.8,
      'pinned': true,
      'active': false,
      'source_ref': 'project',
      'source_service': 'Blasto Vibe',
      'version': 2,
      'updated_at': '2026-12-22',
      'extra': true
    };
    final entry = SystemContextEntry.read(data);
    expect(entry.active, isFalse);
    expect(entry.pinned, isTrue);
    expect(jsonDecode(jsonEncode(entry)), data);
  });
  test(
      'worksheet preserves decisions over defaults and exports labels and notes',
      () {
    final sheet = PlanningWorksheet.read({
      'id': 's',
      'title': 'Plan',
      'summary': 'Launch',
      'sections': [
        {
          'id': 'a',
          'title': 'Scope',
          'questions': [
            question,
            {'id': 'b', 'prompt': 'Why?', 'note': 'Explain'}
          ]
        }
      ]
    });
    sheet.answers['platform'] =
        sheet.questions.first.answer(['Mobile'], 'Android');
    final restored = PlanningWorksheet.read(jsonDecode(jsonEncode(sheet)));
    expect(restored.answered, 1);
    expect(restored.toJson()['kind'], 'worksheet');
    final md = exportWorksheetMarkdown(restored);
    for (final text in [
      '# Plan',
      'Launch',
      '## Scope',
      'Mobile, Android',
      'Explain',
      'Unanswered'
    ]) {
      expect(md, contains(text));
    }
  });
  testWidgets('mixed clarification prompts accept a custom fallback',
      (t) async {
    await t.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Clarifications(['Who?', question])));
    await tap(t, 'Clear selection');
    await t.enterText(find.byType(TextField).first, 'Teams');
    await t.enterText(find.byType(TextField).last, 'Desktop');
    await t.pumpAndSettle();
    expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
  });
  testWidgets('interview, multiple choices, refinement and project creation',
      (t) async {
    t.view.physicalSize = const Size(1024, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({'demo': true});
    final prefs = await SharedPreferences.getInstance();
    await t.pumpWidget(VibeApp(Inbox(prefs, FakePush()), () async => null,
        features: const {Feature.ideas}));
    await t.pumpAndSettle();
    await openSettings(t, more: true);
    await tap(t, 'Vibe Idea Generator');
    await t.tap(find.byType(DropdownButton<Object>));
    await t.pumpAndSettle();
    await tap(t, 'Students');
    await tap(t, 'Continue');
    await tap(t, 'Reminders');
    await tap(t, 'Shared lists');
    await t.enterText(find.byType(TextField), 'Calendar');
    await tap(t, 'Continue');
    await tap(t, 'Generate ideas');
    expect(find.text('Create Vibe project'), findsNWidgets(3));
    expect(
        find.textContaining('Reminders, Shared lists, Calendar'), findsWidgets);
    await t.enterText(find.byType(TextField).first, 'Work offline');
    await tap(t, 'Refine');
    expect(find.textContaining('Work offline'), findsOneWidget);
    await tap(t, 'Create Vibe project');
    final root = Project.read(jsonDecode(prefs.getString('tree:demo')!));
    expect(root.subprojects.single.name, 'Daily Compass');
    expect(find.widgetWithText(AppBar, 'Daily Compass'), findsOneWidget);
  });
  testWidgets('worksheet navigation, progress, submit and clipboard',
      (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Worksheets(null, [])));
    await t.pumpAndSettle();
    await tap(t, 'New worksheet');
    expect(find.text('Web · Recommended'), findsOneWidget);
    expect(find.text('2 of 3 answered'), findsOneWidget);
    await tap(t, 'Sharing');
    await tap(t, 'Release');
    expect(find.text('How will we measure success?').hitTestable(),
        findsOneWidget);
    await t.enterText(find.byType(TextField).last, '100 users');
    await t.pumpAndSettle();
    expect(
        t
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        1);
    await tap(t, 'Submit & Apply Decisions');
    expect(find.text('Submitted'), findsOneWidget);
    await tap(t, 'Copy Markdown');
    expect(copied, contains('100 users'));
    expect(copied, contains('Search, Sharing'));
  });
  testWidgets('learn, pin, edit, search, forget, restore and auto-learn',
      (t) async {
    final demo = DemoContext();
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SystemContextScreen(null, demo)));
    await t.pumpAndSettle();
    await tap(t, 'Auto-learn');
    expect(demo.autoLearn, isTrue);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await tap(t, 'Add context');
    await t.enterText(find.byType(TextFormField), 'Dart');
    await t.pumpAndSettle();
    await tap(t, 'Save');
    await t.ensureVisible(find.byTooltip('Pin'));
    await t.tap(find.byTooltip('Pin'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Unpin'), findsOneWidget);
    await tap(t, 'Edit');
    await t.enterText(find.byType(TextFormField), 'Flutter');
    await tap(t, 'Save');
    expect(find.text('Flutter'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Dart');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(find.text('Flutter'), findsNothing);
    await t.enterText(find.byType(TextField), '');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    await tap(t, 'Forget');
    expect(demo.entries.single.active, isFalse);
    await tap(t, 'Include forgotten');
    await tap(t, 'Restore');
    expect(demo.entries.single.active, isTrue);
  });
  testWidgets('connected interview sends authenticated structured decisions',
      (t) async {
    final requests = <http.Request>[];
    final api = Worker('https://vibe.blasto.dev', token: 'test',
        client: MockClient((r) async {
      requests.add(r);
      return http.Response(
          jsonEncode(requests.length == 1
              ? {
                  'session': {'id': 'a/b'},
                  'next_question': question
                }
              : {'next_question': null}),
          200);
    }));
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: IdeaGenerator(api)));
    await t.pumpAndSettle();
    await tap(t, 'Continue');
    expect(requests.first.url.path, '/api/idea-generator/sessions');
    final r = requests.last;
    expect(r.url.path, '/api/idea-generator/sessions/a%2Fb/answer');
    expect(r.headers['Authorization'], 'Bearer test');
    expect(r.headers['X-API-Version'], '2026-12-22');
    expect(jsonDecode(r.body), {
      'question_id': 'platform',
      'answer': 'Web',
      'selected': ['web']
    });
    expect(find.text('Generate ideas'), findsOneWidget);
  });
  testWidgets('peer settings preserve auto-learn and sync reloads context',
      (t) async {
    final requests = <http.Request>[];
    final api = Worker('https://vibe.blasto.dev', client: MockClient((r) async {
      requests.add(r);
      return http.Response(
          jsonEncode(r.method == 'GET'
              ? {
                  'entries': [
                    {'id': 'a', 'category': 'interest', 'content': 'Art'}
                  ],
                  'settings': {
                    'auto_learn': true,
                    'peers': {'bots_url': 'https://bots.blasto.dev'}
                  }
                }
              : {}),
          200);
    }));
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: SystemContextScreen(api, DemoContext())));
    await t.pumpAndSettle();
    expect(requests.single.url.queryParameters['include_forgotten'], 'false');
    await tap(t, 'Peer URLs');
    await t.enterText(find.byType(TextFormField).first, 'core.blasto.dev');
    await tap(t, 'Save');
    final put = requests.last;
    expect(put.method, 'PUT');
    expect(put.url.path, '/api/context/system/settings');
    expect(jsonDecode(put.body), {
      'auto_learn': true,
      'peers': {
        'core_url': 'https://core.blasto.dev',
        'vibe_url': '',
        'bots_url': 'https://bots.blasto.dev'
      }
    });
    await tap(t, 'Sync now');
    expect(requests[2].url.path, '/api/context/system/sync');
    expect(requests.last.method, 'GET');
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byTooltip('Pin'));
    await t.tap(find.byTooltip('Pin'));
    await t.pumpAndSettle();
    expect(requests[4].method, 'PATCH');
    expect(jsonDecode(requests[4].body), {'pinned': true});
    await tap(t, 'Forget');
    expect(requests[6].method, 'DELETE');
    expect(requests[6].url.path, '/api/context/system/a');
  });
  testWidgets('server worksheet list, details and submission', (t) async {
    final requests = <http.Request>[];
    final api = Worker('https://vibe.blasto.dev', client: MockClient((r) async {
      requests.add(r);
      const item = {'id': 'a', 'title': 'Launch'};
      return http.Response(
          jsonEncode(switch (r.url.path) {
            '/api/worksheets' => [item],
            '/api/worksheets/a' => {
                'worksheet': {
                  ...item,
                  'sections': [
                    {
                      'id': 'one',
                      'title': 'Scope',
                      'questions': [question]
                    }
                  ]
                }
              },
            _ => {}
          }),
          200);
    }));
    await t.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Worksheets(api, [])));
    await t.pumpAndSettle();
    await tap(t, 'Launch');
    await tap(t, 'Submit & Apply Decisions');
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '/api/worksheets/a/submit');
    expect(jsonDecode(requests.last.body)['answers']['platform']['selected'],
        ['web']);
  });
}
