import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/terminal/terminal_session.dart';
import 'package:xterm/xterm.dart';

void main() {
  group('ShiftSelectsMouseHandler', () {
    // A terminal whose program reads clicks (mouse reporting on).
    Terminal reporting() => Terminal()..setMouseMode(MouseMode.clickOnly);

    TerminalMouseEvent click(Terminal terminal) => TerminalMouseEvent(
      button: TerminalMouseButton.left,
      buttonState: TerminalMouseButtonState.down,
      position: const CellOffset(1, 1),
      state: terminal,
      platform: TerminalTargetPlatform.linux,
    );

    test('reports clicks to the program when Shift is up', () {
      final terminal = reporting();
      final handler = ShiftSelectsMouseHandler(() => false);
      expect(handler(click(terminal)), isNotNull);
    });

    test('sends no click to the program while Shift is held', () {
      final terminal = reporting();
      final handler = ShiftSelectsMouseHandler(() => true);
      expect(handler(click(terminal)), isNull);
    });

    test('follows Shift as it changes', () {
      final terminal = reporting();
      var shift = false;
      final handler = ShiftSelectsMouseHandler(() => shift);
      expect(handler(click(terminal)), isNotNull);
      shift = true;
      expect(handler(click(terminal)), isNull);
      shift = false;
      expect(handler(click(terminal)), isNotNull);
    });

    test('sends nothing when the program does not read the mouse', () {
      final terminal = Terminal();
      final handler = ShiftSelectsMouseHandler(() => false);
      expect(handler(click(terminal)), isNull);
    });
  });

  test('a new terminal keeps the mouse for selecting text under Shift', () {
    final session = TerminalSession(
      hostKey: 'host',
      host: '10.0.0.5',
      spawner: (
        _,
        _, {
        required environment,
        required rows,
        required columns,
      }) => throw UnimplementedError(),
      environment: const {},
    );
    expect(session.terminal.mouseHandler, isA<ShiftSelectsMouseHandler>());
    session.close();
  });
}
