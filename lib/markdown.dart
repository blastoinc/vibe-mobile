import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';

const markdownMono = 'Menlo';
const markdownMonoFallback = ['monospace'];
const _maxNesting = 12, _maxOpen = 30;

/// GitHub-Flavored Markdown from an assistant. Markup stays text: HTML is never
/// parsed, and only http, https and mailto links can open.
class MarkdownView extends StatelessWidget {
  const MarkdownView(this.text,
      {super.key, this.style, this.onLink, this.compact = false});
  final String text;
  final TextStyle? style;
  final Future<void> Function(Uri uri)? onLink;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = BlastoTokens.of(context);
    final prose = style ??
        TextStyle(
            fontSize: 16, height: 1.5, color: tokens.ink);
    return SelectionArea(
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          for (final block in parseMarkdown(text))
            _block(context, block, prose, tokens)
        ]));
  }

  Widget _block(
      BuildContext context, MdNode node, TextStyle prose, BlastoTokens tokens) {
    switch (node.tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.parse(node.tag.substring(1));
        final size = compact
            ? (prose.fontSize ?? 16) + (level <= 2 ? 2 : 1)
            : [22.0, 20.0, 18.0, 17.0, 16.0, 16.0][level - 1];
        final heading = prose.copyWith(
            fontSize: size,
            height: 1.3,
            fontWeight: FontWeight.w600,
            fontFamily: prose.fontFamily);
        return Padding(
            padding: EdgeInsets.only(top: compact ? 8 : 12, bottom: 6),
            child: Text.rich(_inline(context, node.children, heading, tokens),
                style: heading));
      case 'p':
        return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text.rich(_inline(context, node.children, prose, tokens),
                style: prose));
      case 'pre':
        final code = node.children.isEmpty
            ? ''
            : _plain(node.children.first);
        return Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
                color: tokens.surface,
                border: Border.all(color: tokens.line),
                borderRadius: BorderRadius.circular(inputRadius)),
            child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(12),
                child: SelectableText(code.trimRight(),
                    style: const TextStyle(
                        fontFamily: markdownMono,
                        fontFamilyFallback: markdownMonoFallback,
                        fontSize: 12.5,
                        height: 1.65))));
      case 'blockquote':
        return Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(vertical: 8),
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
            decoration: BoxDecoration(
                border: Border(
                    left: BorderSide(color: tokens.lineStrong, width: 3))),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final child in node.nodes)
                    _block(context, child, prose.copyWith(color: tokens.soft),
                        tokens)
                ]));
      case 'ul':
      case 'ol':
        final start = node.props['start'] as int? ?? 1;
        return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, item) in node.nodes.indexed)
                    _item(context, item, prose, tokens,
                        ordered: node.tag == 'ol', index: start + i)
                ]));
      case 'table':
        return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Table(
                    defaultColumnWidth: const IntrinsicColumnWidth(),
                    border: TableBorder.all(color: tokens.line),
                    children: [
                      for (final section in node.nodes)
                        for (final row in section.nodes)
                          TableRow(children: [
                            for (final cell in row.nodes)
                              Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 6),
                                  child: Text.rich(
                                      _inline(
                                          context,
                                          cell.children,
                                          cell.tag == 'th'
                                              ? prose.copyWith(
                                                  fontWeight: FontWeight.w600)
                                              : prose,
                                          tokens),
                                      style: cell.tag == 'th'
                                          ? prose.copyWith(
                                              fontWeight: FontWeight.w600)
                                          : prose))
                          ])
                    ])));
      case 'hr':
        return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Divider(color: tokens.line, height: 1));
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _item(BuildContext context, MdNode item, TextStyle prose,
      BlastoTokens tokens,
      {required bool ordered, required int index}) {
    final task = item.props['task'] as bool?;
    final marker = task != null
        ? (task ? '☑' : '☐')
        : ordered
            ? '$index.'
            : '•';
    final hasBlocks =
        item.children.any((child) => child is MdNode && _isBlock(child.tag));
    return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 28,
              child: Text(marker, style: prose.copyWith(color: tokens.soft))),
          Expanded(
              child: hasBlocks
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: _itemBlocks(context, item.children, prose, tokens))
                  : Text.rich(_inline(context, item.children, prose, tokens),
                      style: prose))
        ]));
  }

  List<Widget> _itemBlocks(BuildContext context, List<Object> children,
      TextStyle prose, BlastoTokens tokens) {
    final widgets = <Widget>[];
    final inline = <Object>[];
    void flush() {
      if (inline.isEmpty) return;
      widgets.add(Text.rich(_inline(context, List.of(inline), prose, tokens),
          style: prose));
      inline.clear();
    }

    for (final child in children) {
      if (child is MdNode && _isBlock(child.tag)) {
        flush();
        widgets.add(_block(context, child, prose, tokens));
      } else {
        inline.add(child);
      }
    }
    flush();
    return widgets;
  }

  TextSpan _inline(BuildContext context, List<Object> children, TextStyle prose,
      BlastoTokens tokens) {
    return TextSpan(style: prose, children: [
      for (final child in children) _span(context, child, prose, tokens)
    ]);
  }

  InlineSpan _span(BuildContext context, Object child, TextStyle prose,
      BlastoTokens tokens) {
    if (child is String) return TextSpan(text: child);
    final node = child as MdNode;
    switch (node.tag) {
      case 'strong':
        return TextSpan(
            style: const TextStyle(fontWeight: FontWeight.w700),
            children: [
              for (final item in node.children)
                _span(context, item, prose, tokens)
            ]);
      case 'em':
        return TextSpan(
            style: const TextStyle(fontStyle: FontStyle.italic),
            children: [
              for (final item in node.children)
                _span(context, item, prose, tokens)
            ]);
      case 'del':
        return TextSpan(
            style: const TextStyle(decoration: TextDecoration.lineThrough),
            children: [
              for (final item in node.children)
                _span(context, item, prose, tokens)
            ]);
      case 'code':
        return TextSpan(
            text: _plain(node),
            style: TextStyle(
                fontFamily: markdownMono,
                fontFamilyFallback: markdownMonoFallback,
                fontSize: (prose.fontSize ?? 16) - 1.5,
                backgroundColor: tokens.hover,
                color: tokens.ink));
      case 'a':
        final href = node.props['href'] as String?;
        final uri = href == null ? null : Uri.tryParse(href);
        return TextSpan(
            text: _plain(node),
            style: TextStyle(
                color: tokens.accentStrong,
                decoration: TextDecoration.underline,
                decorationColor: tokens.accentStrong),
            recognizer: uri == null
                ? null
                : (TapGestureRecognizer()
                  ..onTap = () {
                    final open = onLink;
                    if (open != null) {
                      open(uri);
                    } else {
                      launchUrl(uri, mode: LaunchMode.externalApplication);
                    }
                  }));
      case 'br':
        return const TextSpan(text: '\n');
      default:
        return TextSpan(children: [
          for (final item in node.children) _span(context, item, prose, tokens)
        ]);
    }
  }
}

bool _isBlock(String tag) => const {
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'p',
      'pre',
      'blockquote',
      'ul',
      'ol',
      'table',
      'hr'
    }.contains(tag);

String _plain(Object node) {
  if (node is String) return node;
  final item = node as MdNode;
  if (item.tag == 'br') return '\n';
  return item.children.map(_plain).join();
}

class MdNode {
  const MdNode(this.tag, [this.children = const [], this.props = const {}]);
  final String tag;
  final List<Object> children;
  final Map<String, Object?> props;

  List<MdNode> get nodes => children.whereType<MdNode>().toList();
}

class _Mark {
  _Mark(this.mark, this.count, this.index,
      {required this.opens, required this.closes});
  final String mark;
  int count;
  final int index;
  final bool opens, closes;
}

final _space = RegExp(r'\s');
final _punctuation = RegExp(r'[\p{P}\p{S}]', unicode: true);
final _tokens = RegExp(
    r'\\([!-/:-@\[-`{-~\n])|(`+)|(\*+|_+|~+)|(!?\[)|(\])|<((?:https?:\/\/|mailto:)[^\s<>]+)>|(https?:\/\/[^\s<>\[\]`|"]+)|\n',
    caseSensitive: false);
final _destination = RegExp(
    r'\(\s*(?:<([^<>\n]*)>|((?:[^\s()\\]|\\.|\([^\s()]*\))*))(?:\s+(?:"[^"]*"|'
    r"'[^']*'))?\s*\)");
final _fence = RegExp(r'^\s*(`{3,}|~{3,})[^`]*$');
final _heading = RegExp(r'^\s*(#{1,6})(?:\s+(.*))?$');
final _quote = RegExp(r'^\s*>\s?');
final _bullet = RegExp(r'^([ \t]*)([-*+]|\d{1,9}[.)])(?:[ \t]+(.*))?$');
final _rule = RegExp(r'^(?:-{3,}|\*{3,}|_{3,})$');

bool _isSpace(String char) => char.isEmpty || _space.hasMatch(char);
bool _isPunctuation(String char) =>
    char.isNotEmpty && _punctuation.hasMatch(char);

String _unescape(String text) =>
    text.replaceAllMapped(RegExp(r'\\([!-/:-@\[-`{-~])'), (m) => m[1]!);

/// Only web and mail addresses. Control characters and backslashes are refused.
String? safeMarkdownLink(String value) {
  if (RegExp(r'[\u0000-\u0020\u007f\\]').hasMatch(value)) return null;
  return RegExp(r'^(?:https?:\/\/[^/]|mailto:.)', caseSensitive: false)
          .hasMatch(value)
      ? value
      : null;
}

String _trimAddress(String text) {
  var end = text.length;
  var extra = ')'.allMatches(text).length - '('.allMatches(text).length;
  for (; end > 0; end--) {
    final char = text[end - 1];
    if (char == ')' ? extra-- <= 0 : !'?!.,:;*_~\'"'.contains(char)) break;
  }
  return text.substring(0, end);
}

List<Object> _settled(List<Object> items) => [
      for (final item in items)
        if (item is _Mark) item.mark * item.count else item
    ];

List<Object> _emphasis(List<Object> items) {
  final out = <Object>[], open = <_Mark>[];
  for (final item in items) {
    if (item is! _Mark) {
      out.add(item);
      continue;
    }
    final mark = item.mark;
    var count = item.count;
    while (item.closes && count > 0) {
      final at = open.lastIndexWhere((row) => row.mark == mark);
      if (at < 0) break;
      final start = open[at], used = [start.count, count, 2].reduce((a, b) => a < b ? a : b);
      open.length = at + 1;
      final inner = out.sublist(start.index + 1);
      out.removeRange(start.index + 1, out.length);
      out.add(MdNode(mark == '~' ? 'del' : used == 2 ? 'strong' : 'em',
          _settled(inner)));
      start.count -= used;
      count -= used;
      if (start.count > 0) continue;
      out.removeAt(start.index);
      open.removeLast();
    }
    if (count == 0) continue;
    final rest = _Mark(mark, count, out.length,
        opens: item.opens, closes: item.closes);
    out.add(rest);
    if (item.opens) {
      open.add(rest);
      if (open.length > _maxOpen) open.removeAt(0);
    }
  }
  return _settled(out);
}

List<Object> parseInline(String text) {
  final out = <Object>[];
  var brackets = <int>[];
  var last = 0;
  final unclosed = <int>{};
  while (last < text.length) {
    final match = _tokens.matchAsPrefix(text, last) ??
        _tokens.allMatches(text, last).firstOrNull;
    if (match == null) break;
    if (match.start > last) out.add(text.substring(last, match.start));
    last = match.end;
    final escaped = match[1],
        ticks = match[2],
        run = match[3],
        opening = match[4],
        closing = match[5],
        angle = match[6],
        bare = match[7];
    if (escaped != null && escaped != '\n') {
      out.add(escaped);
    } else if (ticks != null) {
      final from = match.end;
      Match? end;
      if (!unclosed.contains(ticks.length)) {
        final next = RegExp('`+');
        for (final found in next.allMatches(text, from)) {
          if (found[0]!.length == ticks.length) {
            end = found;
            break;
          }
        }
      }
      if (end != null) {
        var code = text.substring(from, end.start).replaceAll('\n', ' ');
        if (RegExp(r'^ .*[^ ].* $').hasMatch(code)) {
          code = code.substring(1, code.length - 1);
        }
        out.add(MdNode('code', [code]));
        last = end.end;
      } else {
        unclosed.add(ticks.length);
        out.add(ticks);
      }
    } else if (run != null) {
      final before = match.start == 0 ? ' ' : text[match.start - 1];
      final after = match.end >= text.length ? ' ' : text[match.end];
      final mark = run[0];
      final left = !_isSpace(after) &&
          (!_isPunctuation(after) ||
              _isSpace(before) ||
              _isPunctuation(before));
      final right = !_isSpace(before) &&
          (!_isPunctuation(before) ||
              _isSpace(after) ||
              _isPunctuation(after));
      final inWord = mark == '_' && left && right;
      if (mark == '~' ? run.length != 2 : run.length > 3) {
        out.add(run);
      } else {
        out.add(_Mark(mark, run.length, out.length,
            opens: left && (!inWord || _isPunctuation(before)),
            closes: right && (!inWord || _isPunctuation(after))));
      }
    } else if (opening != null) {
      brackets.add(out.length);
      out.add(opening);
    } else if (closing != null) {
      final from = brackets.isEmpty ? null : brackets.removeLast();
      final target =
          from == null ? null : _destination.matchAsPrefix(text, match.end);
      if (from == null || target == null) {
        out.add(']');
      } else {
        last = target.end;
        final href = safeMarkdownLink(_unescape(target[1] ?? target[2] ?? ''));
        final label = out.sublist(from + 1).expand((item) {
          if (item is MdNode && item.tag == 'a') return item.children;
          return [item];
        }).toList();
        out.removeRange(from, out.length);
        if (href != null) {
          out.add(MdNode(
              'a', label.isEmpty ? [href] : _emphasis(label), {'href': href}));
          brackets = [];
        } else {
          out.addAll(label);
        }
      }
    } else if (angle != null || bare != null) {
      final address = angle ?? _trimAddress(bare!);
      if (bare != null) last = match.start + address.length;
      final href = safeMarkdownLink(address);
      out.add(href == null
          ? address
          : MdNode('a', [address], {'href': href}));
    } else {
      out.add(const MdNode('br'));
    }
  }
  if (last < text.length) out.add(text.substring(last));
  return _emphasis(out);
}

int _columns(String line) =>
    RegExp(r'^[ \t]*').firstMatch(line)![0]!.replaceAll('\t', '    ').length;

String _outdent(String line, int count) =>
    '${' ' * (_columns(line) - count).clamp(0, 1 << 20)}${line.trimLeft()}';

List<String> _cells(String line) {
  final text = line.trim(), row = <String>[], cell = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    if (text[i] == r'\' && i + 1 < text.length && text[i + 1] == '|') {
      cell.write('|');
      i++;
    } else if (text[i] == '|') {
      row.add(cell.toString());
      cell.clear();
    } else {
      cell.write(text[i]);
    }
  }
  row.add(cell.toString());
  if (row.length > 1 && row.first.trim().isEmpty) row.removeAt(0);
  if (row.length > 1 && row.last.trim().isEmpty) row.removeLast();
  return [for (final value in row) value.trim()];
}

List<String>? _tableAt(List<String> lines, int index) {
  if (index + 1 >= lines.length) return null;
  final line = lines[index + 1];
  if (!line.contains('-') ||
      !line.contains('|') ||
      !lines[index].contains('|')) {
    return null;
  }
  final marks = _cells(line), width = _cells(lines[index]).length;
  if (!marks.every((mark) => RegExp(r'^:?-+:?$').hasMatch(mark))) return null;
  return marks.length == width ||
          index + 2 == lines.length && marks.length < width
      ? marks
      : null;
}

bool _startsBlock(List<String> lines, int index) {
  final line = lines[index], item = _bullet.firstMatch(line);
  return _fence.hasMatch(line) ||
      _heading.hasMatch(line) ||
      _quote.hasMatch(line) ||
      _rule.hasMatch(line.replaceAll(RegExp(r'\s'), '')) ||
      (item != null &&
          (item[3] ?? '').isNotEmpty &&
          (!RegExp(r'\d').hasMatch(item[2]!) || int.parse(item[2]!.replaceAll(RegExp(r'[.)]'), '')) == 1)) ||
      _tableAt(lines, index) != null;
}

bool _isRule(String line) => _rule.hasMatch(line.replaceAll(RegExp(r'\s'), ''));

MdNode _table(List<String> lines, int index, List<String> _) {
  final head = _cells(lines[index]);
  MdNode row(String tag, List<String> values) => MdNode('tr', [
        for (var column = 0; column < head.length; column++)
          MdNode(tag, parseInline(column < values.length ? values[column] : ''))
      ]);
  final rows = <MdNode>[];
  for (var i = index + 2; i < lines.length && lines[i].contains('|'); i++) {
    rows.add(row('td', _cells(lines[i])));
  }
  return MdNode('table', [
    MdNode('thead', [row('th', head)]),
    if (rows.isNotEmpty) MdNode('tbody', rows)
  ]);
}

int _tableEnd(List<String> lines, int index) {
  var i = index + 2;
  while (i < lines.length && lines[i].contains('|')) {
    i++;
  }
  return i;
}

(MdNode, int) _list(List<String> lines, int index, int depth) {
  final first = _bullet.firstMatch(lines[index])!;
  final base = _columns(first[1]!);
  final ordered = RegExp(r'\d').hasMatch(first[2]!);
  final items = <MdNode>[];
  while (index < lines.length) {
    final found = _bullet.firstMatch(lines[index]);
    if (found == null ||
        RegExp(r'\d').hasMatch(found[2]!) != ordered ||
        _isRule(lines[index])) {
      break;
    }
    final task = RegExp(r'^\[([ x])\]\s+', caseSensitive: false)
        .firstMatch(found[3] ?? '');
    final inner = _columns(found[1]!) + found[2]!.length + 1;
    final body = <String>[
      (found[3] ?? '').substring(task == null ? 0 : task[0]!.length)
    ];
    index++;
    for (; index < lines.length; index++) {
      final line = lines[index];
      if (line.trim().isEmpty) {
        body.add('');
      } else if (_columns(line) >= base + 2) {
        body.add(_outdent(line, inner));
      } else if (body.last.isEmpty ||
          _bullet.hasMatch(line) ||
          _startsBlock(lines, index)) {
        break;
      } else {
        body.add(line);
      }
    }
    final parts = parseMarkdownBlocks(body, depth + 1);
    final paragraphs = parts.where((part) => part.tag == 'p').length;
    final children = paragraphs == 1
        ? [
            for (final part in parts)
              if (part.tag == 'p') ...part.children else part
          ]
        : parts;
    items.add(task == null
        ? MdNode('li', children)
        : MdNode('li', children, {'task': task[1] != ' '}));
  }
  final start = ordered
      ? int.parse(first[2]!.replaceAll(RegExp(r'[.)]'), ''))
      : 1;
  return (
    MdNode(ordered ? 'ol' : 'ul', items, ordered ? {'start': start} : const {}),
    index
  );
}

List<MdNode> parseMarkdownBlocks(List<String> lines, [int depth = 0]) {
  final out = <MdNode>[];
  for (var index = 0; index < lines.length;) {
    final line = lines[index];
    final code = _fence.firstMatch(line), title = _heading.firstMatch(line);
    final marks = _tableAt(lines, index), nested = depth < _maxNesting;
    if (line.trim().isEmpty) {
      index++;
    } else if (code != null) {
      final body = <String>[], indent = _columns(line);
      bool ends(String text) =>
          text.startsWith(code[1]!) &&
          text.replaceAll(code[1]![0], '').isEmpty;
      for (index++;
          index < lines.length && !ends(lines[index].trim());
          index++) {
        body.add(indent > 0 ? _outdent(lines[index], indent) : lines[index]);
      }
      index++;
      out.add(MdNode('pre', [MdNode('code', [body.join('\n')])]));
    } else if (title != null) {
      final text = (title[2] ?? '').trim().replaceFirst(RegExp(r'(?:^|\s)#+$'), '');
      out.add(MdNode('h${title[1]!.length}', parseInline(text)));
      index++;
    } else if (_isRule(line)) {
      out.add(const MdNode('hr'));
      index++;
    } else if (nested && _quote.hasMatch(line)) {
      final body = <String>[];
      for (;
          index < lines.length &&
              (_quote.hasMatch(lines[index]) ||
                  (body.isNotEmpty &&
                      body.last.trim().isNotEmpty &&
                      lines[index].trim().isNotEmpty &&
                      !_startsBlock(lines, index)));
          index++) {
        body.add(lines[index].replaceFirst(_quote, ''));
      }
      out.add(MdNode('blockquote', parseMarkdownBlocks(body, depth + 1)));
    } else if (nested && _bullet.hasMatch(line)) {
      final listed = _list(lines, index, depth);
      out.add(listed.$1);
      index = listed.$2;
    } else if (marks != null) {
      out.add(_table(lines, index, marks));
      index = _tableEnd(lines, index);
    } else {
      final body = <String>[line.trim()];
      var tag = 'p';
      for (index++;
          index < lines.length && lines[index].trim().isNotEmpty;
          index++) {
        final under =
            RegExp(r'^\s*(?:(=)=+|--+)\s*$').firstMatch(lines[index]);
        if (under != null) {
          tag = under[1] != null ? 'h1' : 'h2';
          index++;
          break;
        }
        if (_startsBlock(lines, index)) break;
        body.add(lines[index].trim());
      }
      out.add(MdNode(tag, parseInline(body.join('\n'))));
    }
  }
  return out;
}

/// Parse GitHub-Flavored Markdown into a small node tree.
List<MdNode> parseMarkdown(String text) =>
    parseMarkdownBlocks(text.split(RegExp(r'\r\n?|\n')));
