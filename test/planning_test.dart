import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/questions.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';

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
}
