/// Syntax highlighting (AV-061, AV-101) with `re_highlight`, a Dart port
/// of highlight.js, and the code block widget with a copy button used in
/// markdown replies.
library;

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/shell.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';

import '../theme/app_colors.dart';
import 'copy_button.dart';
import 'timeline_selection.dart';

/// The languages this app highlights, a common subset of highlight.js
/// (the full set would add every grammar to the web build).
final Highlight _highlighter = Highlight()
  ..registerLanguages({
    'bash': langBash,
    'c': langC,
    'cpp': langCpp,
    'csharp': langCsharp,
    'css': langCss,
    'dart': langDart,
    'diff': langDiff,
    'dockerfile': langDockerfile,
    'go': langGo,
    'java': langJava,
    'javascript': langJavascript,
    'json': langJson,
    'kotlin': langKotlin,
    'markdown': langMarkdown,
    'php': langPhp,
    'python': langPython,
    'ruby': langRuby,
    'rust': langRust,
    'shell': langShell,
    'sql': langSql,
    'swift': langSwift,
    'typescript': langTypescript,
    'xml': langXml,
    'yaml': langYaml,
  });

/// Whether [language] (a name or alias such as `js`) can be highlighted.
bool canHighlight(String? language) =>
    language != null && _highlighter.getLanguage(language) != null;

/// The highlight.js language for a file [path], from its name or
/// extension; null when unknown.
String? languageForPath(String path) {
  final name = path.split('/').last.toLowerCase();
  if (name == 'dockerfile') return 'dockerfile';
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  final ext = name.substring(dot + 1);
  final language = switch (ext) {
    'html' || 'htm' || 'svg' || 'xml' || 'plist' => 'xml',
    'yml' => 'yaml',
    'sh' || 'zsh' => 'bash',
    'h' => 'c',
    'hpp' || 'cc' || 'cxx' => 'cpp',
    'cs' => 'csharp',
    'kt' || 'kts' => 'kotlin',
    'md' => 'markdown',
    'mjs' || 'cjs' || 'jsx' => 'javascript',
    'tsx' => 'typescript',
    _ => ext,
  };
  return canHighlight(language) ? language : null;
}

final _highlightCache = <_HighlightKey, TextSpan>{};

class _HighlightKey {
  const _HighlightKey(this.code, this.language, this.base, this.theme);

  final String code;
  final String language;
  final TextStyle base;
  final Map<String, TextStyle> theme;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _HighlightKey &&
          language == other.language &&
          code == other.code &&
          base == other.base &&
          identical(theme, other.theme);

  @override
  int get hashCode =>
      Object.hash(code, language, base, identityHashCode(theme));
}

/// [code] as styled spans for [language] in the highlight [theme] (the
/// colour theme's `AppColors.syntax`), or plain text in [base] when the
/// language is unknown.
TextSpan highlightCode(
  String code, {
  required String? language,
  required TextStyle base,
  required Map<String, TextStyle> theme,
}) {
  if (!canHighlight(language)) return TextSpan(text: code, style: base);
  final lang = language!;
  if (code.length <= 50000) {
    final key = _HighlightKey(code, lang, base, theme);
    final cached = _highlightCache.remove(key);
    if (cached != null) {
      _highlightCache[key] = cached;
      return cached;
    }
    final result = _highlighter.highlight(code: code, language: lang);
    final renderer = TextSpanRenderer(base, theme);
    result.render(renderer);
    final span = renderer.span ?? TextSpan(text: code, style: base);
    _highlightCache[key] = span;
    if (_highlightCache.length > 256) {
      _highlightCache.remove(_highlightCache.keys.first);
    }
    return span;
  }
  final result = _highlighter.highlight(code: code, language: lang);
  final renderer = TextSpanRenderer(base, theme);
  result.render(renderer);
  return renderer.span ?? TextSpan(text: code, style: base);
}

/// The monospace style code is shown in.
TextStyle codeStyle(BuildContext context) => Theme.of(context)
    .textTheme
    .bodySmall!
    .copyWith(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Menlo', 'Consolas', 'DejaVu Sans Mono'],
      height: 1.4,
    );

/// A highlighted code block with its language and a copy button (AV-061).
class CodeBlock extends StatefulWidget {
  /// Creates a [CodeBlock] for [code] in [language].
  const CodeBlock({
    super.key,
    required this.code,
    this.language,
    this.renderMermaid = false,
  });

  /// The code, without a trailing newline.
  final String code;

  /// The fence's language, if any.
  final String? language;

  /// Whether this is a complete Mermaid fence (AV-148).
  final bool renderMermaid;

  @override
  State<CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<CodeBlock> {
  bool _showSource = false;
  MermaidTheme? _diagramTheme;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // MermaidDiagram re-lays out the scene when given a new theme. Reuse
    // it as the rest of the reply streams in.
    _diagramTheme = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = Text.rich(
      highlightCode(
        widget.code,
        language: widget.language,
        base: codeStyle(context),
        theme: AppColors.of(context).syntax,
      ),
    );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border.all(color: AppColors.of(context).hairline),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The label is not part of the code a selection copies.
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.language ?? 'code',
                      style: theme.textTheme.labelSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.renderMermaid)
                    IconButton(
                      icon: Icon(
                        _showSource ? Icons.account_tree_outlined : Icons.code,
                      ),
                      tooltip: _showSource ? 'Show diagram' : 'Show source',
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          setState(() => _showSource = !_showSource),
                    ),
                  CopyButton(text: () => widget.code, tooltip: 'Copy code'),
                ],
              ),
            ),
          ),
          ScrollSelection(
            child: HorizontalScrollPassthrough(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: widget.renderMermaid && !_showSource
                  ? MermaidDiagram(
                      source: widget.code,
                      theme: _diagramTheme ??= MaterialMermaidTheme.fromTheme(
                        theme,
                      ),
                      semanticNodes: true,
                      keepLastGoodSceneOnError: false,
                      errorBuilder: (_, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectionContainer.disabled(
                            child: Text(
                              'Could not render diagram',
                              style: theme.textTheme.labelSmall,
                            ),
                          ),
                          source,
                        ],
                      ),
                    )
                  : source,
            ),
          ),
        ],
      ),
    );
  }
}

/// Markdown accepts EOF as a closing fence. While a reply is streaming,
/// wait for an actual closer before running Mermaid's synchronous layout.
class ReplyFenceSyntax extends md.FencedCodeBlockSyntax {
  static final _marker = RegExp(r'^ {0,3}(`{3,}|~{3,})');
  static final _closer = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*$');

  @override
  md.Node parse(md.BlockParser parser) {
    final opener = parser.current.content;
    final block = super.parse(parser) as md.Element;
    if (parser.isDone) {
      final marker = _marker.firstMatch(opener)![1]!;
      final last = _closer.firstMatch(parser.lines.last.content)?[1];
      if (last == null || !last.startsWith(marker)) {
        block.attributes['unclosed'] = 'true';
      }
    }
    return block;
  }
}

/// Renders fenced and indented code blocks in markdown as [CodeBlock]s.
class CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.children?.whereType<md.Element>().firstOrNull;
    final language = switch (code?.attributes['class']) {
      final String c when c.startsWith('language-') => c.substring(9),
      _ => null,
    };
    var text = element.textContent;
    if (text.endsWith('\n')) text = text.substring(0, text.length - 1);
    return CodeBlock(
      code: text,
      language: language,
      renderMermaid:
          language?.toLowerCase() == 'mermaid' &&
          !element.attributes.containsKey('unclosed') &&
          text.trim().isNotEmpty,
    );
  }
}
