import 'domain.dart';
import 'l10n/app_localizations.dart';
import 'server.dart';

const helpRelease = '2026-12-27.2';

/// Guides about screens that differ on the phone. They stay as bundled.
const _phoneGuides = {'start', 'planning', 'apps', 'support'};
const helpLimit = 4000;
const helpHistory = 24;

class HelpArticle {
  const HelpArticle(this.id, this.title, this.category, this.summary, this.body,
      this.keywords);
  final String id, title, category, summary, body, keywords;
}

List<HelpArticle> frozenDocs(AppLocalizations strings) => [
      HelpArticle('start', strings.helpStartTitle, strings.helpStartCategory,
          strings.helpStartSummary, strings.helpStartBody, strings.helpStartKeywords),
      HelpArticle('core', strings.helpCoreTitle, strings.helpCoreCategory,
          strings.helpCoreSummary, strings.helpCoreBody, strings.helpCoreKeywords),
      HelpArticle('planning', strings.helpPlanningTitle, strings.helpPlanningCategory,
          strings.helpPlanningSummary, strings.helpPlanningBody, strings.helpPlanningKeywords),
      HelpArticle('git', strings.helpGitTitle, strings.helpGitCategory,
          strings.helpGitSummary, strings.helpGitBody, strings.helpGitKeywords),
      HelpArticle('apps', strings.helpAppsTitle, strings.helpAppsCategory,
          strings.helpAppsSummary, strings.helpAppsBody, strings.helpAppsKeywords),
      HelpArticle('support', strings.helpSupportTitle, strings.helpSupportCategory,
          strings.helpSupportSummary, strings.helpSupportBody, strings.helpSupportKeywords),
    ];

String _fold(String text) => text.toLowerCase()
    .replaceAll('á', 'a').replaceAll('é', 'e').replaceAll('í', 'i')
    .replaceAll('ó', 'o').replaceAll(RegExp('[úü]'), 'u');

Set<String> _terms(String query) {
  const stop = {
    'how', 'can', 'the', 'with', 'for', 'my', 'do', 'i', 'to', 'a', 'is',
    'como', 'puedo', 'que', 'con', 'de', 'mi', 'el', 'la', 'en', 'un',
    'blasto', 'vibe'
  };
  return _fold(query).split(RegExp('[^a-z0-9ñ]+'))
      .where((word) => word.isNotEmpty && !stop.contains(word)).toSet();
}

List<HelpArticle> searchDocs(List<HelpArticle> docs, String query) {
  final terms = _terms(query);
  if (terms.isEmpty) return docs;
  final scores = <HelpArticle, int>{};
  for (final doc in docs) {
    final title = _fold(doc.title);
    final keywords = _fold(doc.keywords);
    final text = _fold('${doc.category} ${doc.summary} ${doc.body}');
    var score = 0;
    for (final term in terms) {
      if (title.contains(term)) score += 4;
      if (keywords.contains(term)) score += 3;
      if (text.contains(term)) score++;
    }
    if (score > 0) scores[doc] = score;
  }
  return scores.keys.toList()
    ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
}

String _clip(String text) {
  if (text.length <= helpLimit) return text;
  final last = text.codeUnitAt(helpLimit - 1);
  return text.substring(0, last >= 0xd800 && last <= 0xdbff
      ? helpLimit - 1 : helpLimit);
}

typedef Citation = ({String id, String title, String category});

class HelpMessage {
  HelpMessage(String text, {this.assistant = false, this.citations = const [],
      this.aiConfigured = false, this.provider, this.model, this.local = false})
      : content = _clip(text.trim());

  final String content;
  final bool assistant, aiConfigured, local;
  final String? provider, model;
  final List<Citation> citations;

  Json toJson() => {'role': assistant ? 'assistant' : 'user', 'content': content};
}

HelpMessage offlineAnswer(AppLocalizations strings, String question) {
  final docs = frozenDocs(strings);
  final hits = searchDocs(docs, question);
  final sources = (hits.isEmpty ? docs : hits).take(2);
  final terms = _terms(question);
  String excerpt(HelpArticle doc) {
    final paragraphs = doc.body.split('\n\n');
    var best = paragraphs.first;
    var score = 0;
    for (final paragraph in paragraphs) {
      final matches = terms.where(_fold(paragraph).contains).length;
      if (matches > score) {
        score = matches;
        best = paragraph;
      }
    }
    return best;
  }

  return HelpMessage([
    strings.helpFallback,
    for (final doc in sources) '${doc.title}\n${excerpt(doc)}'
  ].join('\n\n'), assistant: true, local: true, citations: [
    for (final doc in sources)
      (id: doc.id, title: doc.title, category: doc.category)
  ]);
}

String? _field(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

extension HelpApi on Worker {
  Future<List<HelpArticle>> helpDocs(AppLocalizations strings) async {
    final bundled = frozenDocs(strings);
    final lang = strings.localeName;
    try {
      final data = await request('/help/docs?lang=$lang')
          .timeout(const Duration(seconds: 8));
      final rows = data['articles'];
      if (data['ok'] == false || data['app_version'] != helpRelease ||
          (data['language'] ?? lang) != lang || rows is! List) {
        return bundled;
      }
      final byId = {for (final row in rows.whereType<Json>()) row['id']: row};
      return bundled.map((doc) {
        final row = byId[doc.id];
        if (row == null || _phoneGuides.contains(doc.id)) return doc;
        return HelpArticle(doc.id, _field(row['title']) ?? doc.title,
            _field(row['category']) ?? doc.category,
            _field(row['summary']) ?? doc.summary,
            _field(row['body']) ?? doc.body,
            doc.keywords);
      }).toList();
    } catch (_) {
      return bundled;
    }
  }

  Future<HelpMessage> askHelp(AppLocalizations strings,
      List<HelpMessage> messages, {String page = 'help'}) async {
    final question = messages.last.content;
    try {
      final data = await request('/help/ask', data: {
        'messages': messages.skip(messages.length > helpHistory
            ? messages.length - helpHistory : 0).map((m) => m.toJson()).toList(),
        'language': strings.localeName,
        'platform': 'mobile',
        'page': page,
      }).timeout(const Duration(seconds: 35));
      final answer = _field(data['answer']);
      if (data['ok'] != false && answer != null &&
          (data['language'] ?? strings.localeName) == strings.localeName) {
        final rows = data['citations'];
        final docs = {for (final doc in frozenDocs(strings)) doc.id: doc};
        final citations = <Citation>[];
        if (rows is List) {
          for (final row in rows.whereType<Json>()) {
            final doc = docs[row['id']];
            if (doc == null) continue;
            citations.add((id: doc.id, title: _field(row['title']) ?? doc.title,
                category: _field(row['category']) ?? doc.category));
          }
        }
        return HelpMessage(answer, assistant: true, citations: citations,
            aiConfigured: data['ai_configured'] == true,
            provider: _field(data['provider']), model: _field(data['model']));
      }
    } catch (_) {
      // Legacy servers and interrupted connections use the same local search.
    }
    return offlineAnswer(strings, question);
  }
}
