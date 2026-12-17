/// Mermaid diagrams in Markdown replies (AV-148).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:shireitou/src/session_detail/timeline_parts.dart';

const _flow = 'flowchart LR\n  A[Start] --> B[Finish]';

Widget _app(String markdown, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SelectionArea(child: MarkdownText(markdown)),
        ),
      ),
    );

final _paint = find.byWidgetPredicate(
  (widget) => widget is CustomPaint && widget.painter is ScenePainter,
);

void main() {
  testWidgets('renders a flowchart and can copy and reveal its source', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await tester.pumpWidget(_app('Plan:\n\n```mermaid\n$_flow\n```\n\nDone.'));
    expect(_paint, findsOne);
    expect(find.text(_flow, findRichText: true), findsNothing);
    await tester.tap(find.byTooltip('Copy code'));
    await tester.pump();
    expect(copied, _flow);

    await tester.tap(find.byTooltip('Show source'));
    await tester.pump();
    expect(_paint, findsNothing);
    expect(find.text(_flow, findRichText: true), findsOne);
    await tester.tap(find.byTooltip('Show diagram'));
    await tester.pump();
    expect(_paint, findsOne);
    await tester.pumpAndSettle();
  });

  testWidgets('waits for a matching closing fence as a reply streams', (
    tester,
  ) async {
    const partial = '~~~~Mermaid\n$_flow';
    await tester.pumpWidget(_app(partial));
    expect(find.byType(MermaidDiagram), findsNothing);
    expect(find.text(_flow, findRichText: true), findsOne);
    await tester.pumpWidget(_app('$partial\n~~~'));
    expect(find.byType(MermaidDiagram), findsNothing);
    await tester.pumpWidget(_app('$partial\n~~~~'));
    expect(_paint, findsOne);
  });

  testWidgets('invalid Mermaid replaces the previous diagram with source', (
    tester,
  ) async {
    await tester.pumpWidget(_app('```mermaid\n$_flow\n```'));
    expect(_paint, findsOne);
    await tester.pumpWidget(_app('```mermaid\nunknownDiagram XYZ\n```'));
    expect(_paint, findsNothing);
    expect(find.text('Could not render diagram'), findsOne);
    expect(find.text('unknownDiagram XYZ', findRichText: true), findsOne);
  });

  testWidgets('only Mermaid fences render, including wide sequence diagrams', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(240, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        '```text\n$_flow\n```\n\n'
        '```mermaid\nsequenceDiagram\n  Client->>Server: Request\n'
        '  Server->>Database: Query\n```',
        brightness: Brightness.dark,
      ),
    );
    expect(find.text(_flow, findRichText: true), findsOne);
    expect(_paint, findsOne);
    expect(find.byTooltip('Show source'), findsOne);
    final scroll = Scrollable.of(tester.element(_paint), axis: Axis.horizontal);
    expect(scroll.position.maxScrollExtent, greaterThan(0));
  });
}
