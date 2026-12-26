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
  test('legacy questions preserve option values', () {
    final legacy = StructuredQuestion.read('Who?');
    expect(legacy.text, isTrue);
    expect(legacy.answer([], ' Me ')['answer'], 'Me');
    final q = StructuredQuestion.read(question);
    expect(q.toJson(), question);
    expect(q.initial()['selected'], ['web']);
    expect(q.answer(['web'], 'Responsive')['answer'], 'Web, Responsive');
    expect(Walkthrough.read({}).ruleExample, isNull);
    expect(
        Walkthrough.read({
          'rule_example': {'article': 'planning'}
        }).ruleExample?['article'],
        'planning');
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
