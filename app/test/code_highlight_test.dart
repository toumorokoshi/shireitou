import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/session_detail/code_highlight.dart';
import 'package:shireitou/src/session_detail/timeline_parts.dart';
import 'package:shireitou/src/theme/app_colors.dart';

void main() {
  group('highlightCode', () {
    test('caches highlighted TextSpan for identical inputs', () {
      const base = TextStyle(fontSize: 13);
      const theme = <String, TextStyle>{
        'keyword': TextStyle(color: Colors.blue),
      };
      final first = highlightCode(
        'void main() {}',
        language: 'dart',
        base: base,
        theme: theme,
      );
      final second = highlightCode(
        'void main() {}',
        language: 'dart',
        base: base,
        theme: theme,
      );
      expect(identical(first, second), isTrue);
    });

    test('distinguishes different themes by identity', () {
      const base = TextStyle(fontSize: 13);
      const themeA = <String, TextStyle>{
        'keyword': TextStyle(color: Colors.blue),
      };
      final themeB = <String, TextStyle>{
        'keyword': const TextStyle(color: Colors.red),
      };
      final a = highlightCode(
        'final x = 1;',
        language: 'dart',
        base: base,
        theme: themeA,
      );
      final b = highlightCode(
        'final x = 1;',
        language: 'dart',
        base: base,
        theme: themeB,
      );
      expect(identical(a, b), isFalse);
    });
  });

  group('markdownStyle', () {
    test('caches MarkdownStyleSheet per ThemeData instance', () {
      final theme = ThemeData(textTheme: Typography.material2021().englishLike);
      final colors = theme.extension<AppColors>() ?? AppColors.light;
      final first = markdownStyle(theme, colors);
      final second = markdownStyle(theme, colors);
      expect(identical(first, second), isTrue);
    });
  });
}
