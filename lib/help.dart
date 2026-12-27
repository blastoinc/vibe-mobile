import 'package:flutter/material.dart';

import 'core/i18n/date_time_format.dart';
import 'help_docs.dart';
import 'l10n/app_localizations.dart';
import 'markdown.dart';
import 'server.dart';

class HelpScreen extends StatelessWidget {
  const HelpScreen(this.worker, {super.key});
  final Worker? worker;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return _HelpSession(worker, strings,
        key: ValueKey((worker, strings.localeName)));
  }
}

class _HelpSession extends StatefulWidget {
  const _HelpSession(this.worker, this.strings, {super.key});
  final Worker? worker;
  final AppLocalizations strings;

  @override
  State<_HelpSession> createState() => _HelpSessionState();
}

class _HelpSessionState extends State<_HelpSession> {
  AppLocalizations get strings => widget.strings;
  late List<HelpArticle> docs = frozenDocs(strings);
  final messages = <HelpMessage>[];
  final draft = TextEditingController();
  final search = TextEditingController();
  String? category;
  bool waiting = false;

  @override
  void initState() {
    super.initState();
    widget.worker?.helpDocs(strings).then((articles) {
      if (!mounted) return;
      setState(() {
        docs = articles;
        if (!docs.any((doc) => doc.category == category)) category = null;
      });
    });
  }

  @override
  void dispose() {
    search.dispose();
    draft.dispose();
    super.dispose();
  }

  void open(HelpArticle article) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => HelpArticleScreen(article)));
  }

  Future<void> send() async {
    final question = draft.text.trim();
    if (waiting || question.isEmpty) return;
    draft.clear();
    FocusScope.of(context).unfocus();
    setState(() {
      waiting = true;
      if (messages.length >= helpHistory) messages.removeRange(0, 2);
      messages.add(HelpMessage(question));
    });
    final worker = widget.worker;
    final answer = worker == null
        ? offlineAnswer(strings, messages.last.content)
        : await worker.askHelp(strings, messages);
    if (!mounted) return;
    setState(() {
      messages.add(answer);
      waiting = false;
    });
  }

  Widget guides() {
    final matches = searchDocs(docs, search.text)
        .where((doc) => category == null || category == doc.category);
    return ListView(padding: const EdgeInsets.all(16), children: [
      TextField(
          controller: search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search), labelText: strings.helpSearch)),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
          key: ValueKey(category),
          initialValue: category ?? '',
          isExpanded: true,
          items: [
            DropdownMenuItem(value: '', child: Text(strings.helpAll)),
            for (final name in docs.map((doc) => doc.category).toSet())
              DropdownMenuItem(value: name, child: Text(name)),
          ],
          onChanged: (value) =>
              setState(() => category = value == '' ? null : value)),
      Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
              '${strings.helpVersion} · ${formatDateOnly(helpRelease.split('.').first, strings.localeName)}',
              style: Theme.of(context).textTheme.labelMedium)),
      if (matches.isEmpty) Text(strings.helpEmpty),
      for (final article in matches)
        Card(
            child: ListTile(
                title: Text(article.title),
                subtitle: Text('${article.category} · ${article.summary}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(article))),
    ]);
  }

  Widget bubble(HelpMessage message) {
    final theme = Theme.of(context);
    final source = [
      if (message.local)
        strings.helpLocal
      else if (!message.aiConfigured)
        strings.helpSources
      else ...[
        strings.helpCoreName,
        if (message.provider != null) message.provider!,
        if (message.model != null) message.model!,
      ],
    ];
    return Align(
        alignment: message.assistant ? Alignment.centerLeft : Alignment.centerRight,
        child: Card(
            color: message.assistant ? theme.cardColor : theme.colorScheme.primary,
            child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (message.assistant)
                        Text(source.join(' · '),
                            style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.primary)),
                      if (message.assistant)
                        MarkdownView(message.content, compact: true)
                      else
                        SelectableText(message.content,
                            style: TextStyle(
                                color: theme.colorScheme.onPrimary)),
                      for (final citation in message.citations)
                        ActionChip(
                            avatar: const Icon(Icons.menu_book_outlined, size: 18),
                            label: Text(citation.title, overflow: TextOverflow.ellipsis),
                            tooltip: citation.category,
                            onPressed: () => open(docs.firstWhere(
                                (doc) => doc.id == citation.id))),
                    ]))));
  }

  Widget assistant() => Column(children: [
        Expanded(
            child: messages.isEmpty
                ? ListView(padding: const EdgeInsets.all(24),
                    children: [Text(strings.helpIntro)])
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    reverse: true,
                    itemCount: messages.length,
                    itemBuilder: (_, index) =>
                        bubble(messages[messages.length - index - 1]))),
        if (waiting) const LinearProgressIndicator(),
        Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              IconButton(
                  tooltip: strings.helpClear,
                  onPressed: waiting || messages.isEmpty
                      ? null : () => setState(messages.clear),
                  icon: const Icon(Icons.delete_outline)),
              Expanded(
                  child: TextField(
                      controller: draft,
                      maxLength: helpLimit,
                      maxLines: 2,
                      minLines: 1,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => send(),
                      decoration: InputDecoration(
                          hintText: strings.helpQuestion, counterText: ''))),
              IconButton.filled(
                  tooltip: strings.send,
                  onPressed: waiting ? null : send,
                  icon: const Icon(Icons.send)),
            ])),
      ]);

  @override
  Widget build(BuildContext context) => DefaultTabController(
      length: 2,
      child: Scaffold(
          appBar: AppBar(
              title: Text(strings.helpOpen),
              bottom: TabBar(tabs: [
                Tab(text: strings.helpDocs),
                Tab(text: strings.helpAssistant),
              ])),
          body: SafeArea(child: TabBarView(children: [guides(), assistant()]))));
}

class HelpArticleScreen extends StatelessWidget {
  const HelpArticleScreen(this.article, {super.key});
  final HelpArticle article;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
        appBar: AppBar(title: Text(article.category)),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(20), children: [
          Text(article.title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 12),
          Text(article.summary, style: theme.textTheme.titleMedium),
          const Divider(height: 32),
          SelectableText(article.body, style: theme.textTheme.bodyLarge),
        ])));
  }
}
