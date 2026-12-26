import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibe_mobile/chat.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/markdown.dart';
import 'package:vibe_mobile/theme.dart';

const sample = '''
# Heading one
## Heading two

A paragraph with **bold**, *italic*, and ~~struck~~ text plus `code`.

- unordered
- second

1. ordered
2. next

> quoted line

See [Blasto](https://blasto.dev) and https://blasto.dev/docs.

```dart
main();
```

| Name | Role |
| --- | --- |
| Ada | Admin |
''';

String plain(MdNode node) {
  if (node.tag == 'br') return '\n';
  return node.children.map((child) {
    if (child is String) return child;
    return plain(child as MdNode);
  }).join();
}

MdNode? findTag(List<MdNode> nodes, String tag) {
  for (final node in nodes) {
    if (node.tag == tag) return node;
    final nested = findTag(node.nodes, tag);
    if (nested != null) return nested;
    for (final child in node.children.whereType<MdNode>()) {
      if (child.tag == tag) return child;
      final inner = findTag([child], tag);
      if (inner != null) return inner;
    }
  }
  return null;
}

Future<void> pumpMarkdown(WidgetTester tester, String text,
    {Future<void> Function(Uri uri)? onLink}) async {
  await tester.pumpWidget(MaterialApp(
      theme: palette(false),
      home: Scaffold(
          body: SingleChildScrollView(
              child: MarkdownView(text, onLink: onLink)))));
  await tester.pumpAndSettle();
}

void main() {
  test('parses headings, emphasis, lists, quotes, code, links and tables', () {
    final blocks = parseMarkdown(sample);
    expect(blocks.map((b) => b.tag), containsAll(['h1', 'h2', 'p', 'ul', 'ol', 'blockquote', 'pre', 'table']));
    expect(plain(blocks.firstWhere((b) => b.tag == 'h1')), 'Heading one');
    expect(plain(blocks.firstWhere((b) => b.tag == 'h2')), 'Heading two');
    final paragraph = blocks.firstWhere((b) =>
        b.tag == 'p' && plain(b).contains('bold'));
    expect(findTag([paragraph], 'strong'), isNotNull);
    expect(findTag([paragraph], 'em'), isNotNull);
    expect(findTag([paragraph], 'del'), isNotNull);
    expect(findTag([paragraph], 'code'), isNotNull);
    expect(plain(findTag(blocks, 'ul')!), contains('unordered'));
    expect(plain(findTag(blocks, 'ol')!), contains('ordered'));
    expect(plain(findTag(blocks, 'blockquote')!), contains('quoted line'));
    expect(plain(findTag(blocks, 'pre')!), 'main();');
    final link = findTag(blocks, 'a')!;
    expect(link.props['href'], 'https://blasto.dev');
    expect(plain(link), 'Blasto');
    final table = findTag(blocks, 'table')!;
    expect(plain(table), contains('Ada'));
    expect(plain(table), contains('Admin'));
    expect(parseMarkdown('| a\\|b | c |\n| --- | --- |\n| 1 | 2 |').single.tag,
        'table');
  });

  test('unsafe links stay text and HTML is not parsed', () {
    final unsafe = parseMarkdown('[click](javascript:alert(1))');
    expect(findTag(unsafe, 'a'), isNull);
    expect(plain(unsafe.single), contains('click'));
    final html = parseMarkdown('<script>alert(1)</script>');
    expect(plain(html.single), '<script>alert(1)</script>');
    expect(safeMarkdownLink('javascript:alert(1)'), isNull);
    expect(safeMarkdownLink('https://blasto.dev'), 'https://blasto.dev');
    expect(safeMarkdownLink('mailto:help@blasto.dev'), 'mailto:help@blasto.dev');
  });

  testWidgets('renders every Markdown element', (tester) async {
    Uri? opened;
    await pumpMarkdown(tester, sample, onLink: (uri) async => opened = uri);
    expect(find.text('Heading one'), findsOneWidget);
    expect(find.text('Heading two'), findsOneWidget);
    expect(find.textContaining('bold'), findsOneWidget);
    expect(find.textContaining('italic'), findsOneWidget);
    expect(find.textContaining('struck'), findsOneWidget);
    expect(find.textContaining('code'), findsWidgets);
    expect(find.text('unordered'), findsOneWidget);
    expect(find.text('ordered'), findsOneWidget);
    expect(find.text('quoted line'), findsOneWidget);
    expect(find.text('main();'), findsOneWidget);
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);
    expect(find.textContaining('Blasto'), findsWidgets);
    await pumpMarkdown(tester, '[Blasto](https://blasto.dev)',
        onLink: (uri) async => opened = uri);
    await tester.tap(find.text('Blasto'));
    await tester.pump();
    expect(opened, Uri.parse('https://blasto.dev'));
  });

  testWidgets('assistant chat replies render Markdown and user messages stay plain',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: palette(false),
        home: const Scaffold(
            body: Column(children: [
          MessageView(ChatMessage('**typed**', <Selection>[], mine: true)),
          MessageView(ChatMessage(
              'Done.\n```dart\nmain();\n```\nTests passed.', <Selection>[])),
        ]))));
    await tester.pumpAndSettle();
    expect(find.text('**typed**'), findsOneWidget);
    expect(find.text('Done.'), findsOneWidget);
    expect(find.text('main();'), findsOneWidget);
    expect(find.text('Tests passed.'), findsOneWidget);
    expect(find.textContaining('```'), findsNothing);
  });
}
