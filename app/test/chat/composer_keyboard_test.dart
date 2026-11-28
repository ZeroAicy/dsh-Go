import 'package:dsh_app/ui/chat/composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

void main() {
  Future<(TextEditingController, FocusNode)> pump(
    WidgetTester tester, {
    String text = '',
    bool running = false,
    bool enterSends = false,
    bool connected = true,
    bool busy = false,
    bool sessionReady = true,
    VoidCallback? send,
    VoidCallback? stop,
  }) async {
    final input = TextEditingController(text: text);
    final focus = FocusNode();
    addTearDown(input.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Composer(
            controller: input,
            focusNode: focus,
            connected: connected,
            busy: busy,
            sessionReady: sessionReady,
            hardwareEnterSends: enterSends,
            running: running,
            onSend: send ?? () {},
            onStop: stop ?? () {},
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).contentInsertionConfiguration, isNull);
    return (input, focus);
  }

  // Dispatch through FocusManager with exactly the state seen in the IME log:
  // a raw Android Shift bit but no Shift pressed in HardwareKeyboard.
  // ignore: deprecated_member_use
  bool androidArrow(LogicalKeyboardKey logical, {bool up = false, bool repeat = false}) {
    final keyData = KeyEventSimulator.getKeyData(logical, platform: 'android', isDown: !up);
    // ignore: deprecated_member_use
    final physical = RawKeyEvent.fromMessage(keyData).physicalKey;
    // Keep raw scanCode unset, as in the IME event, and inject only raw Shift.
    // ignore: deprecated_member_use
    final data = RawKeyEventDataAndroid(
      keyCode: keyData['keyCode'] as int,
      // ignore: deprecated_member_use
      metaState: RawKeyEventDataAndroid.modifierShift,
      deviceId: -1,
      flags: 6,
    );
    final KeyEvent event = up
        ? KeyUpEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero)
        : repeat
        ? KeyRepeatEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero)
        : KeyDownEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero);
    // ignore: deprecated_member_use
    final raw = up ? RawKeyUpEvent(data: data) : RawKeyDownEvent(data: data, repeat: repeat);
    // ignore: deprecated_member_use
    return ServicesBinding.instance.keyEventManager.keyMessageHandler!(KeyMessage([event], raw));
  }

  testWidgets('Android raw Shift arrows extend once, preserve graphemes and reverse across the anchor', (tester) async {
    final (input, _) = await pump(tester, text: 'a😀bc');
    input.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    expect(HardwareKeyboard.instance.isShiftPressed, isFalse);
    expect(androidArrow(LogicalKeyboardKey.arrowLeft), isTrue);
    expect(input.selection, const TextSelection(baseOffset: 3, extentOffset: 1));
    androidArrow(LogicalKeyboardKey.arrowLeft, up: true);
    expect(input.selection, const TextSelection(baseOffset: 3, extentOffset: 1));
    expect(androidArrow(LogicalKeyboardKey.arrowLeft, repeat: true), isTrue);
    expect(input.selection, const TextSelection(baseOffset: 3, extentOffset: 0));
    androidArrow(LogicalKeyboardKey.arrowRight);
    expect(input.selection, const TextSelection(baseOffset: 3, extentOffset: 1));
    androidArrow(LogicalKeyboardKey.arrowRight);
    expect(input.selection, const TextSelection.collapsed(offset: 3));
    androidArrow(LogicalKeyboardKey.arrowRight);
    expect(input.selection, const TextSelection(baseOffset: 3, extentOffset: 4));
    androidArrow(LogicalKeyboardKey.arrowRight);
    androidArrow(LogicalKeyboardKey.arrowRight);
    expect(input.selection, const TextSelection(baseOffset: 3, extentOffset: 5));
    expect(input.text, 'a😀bc');
  });

  for (final text in ['abcd\nefgh\nijkl', 'word ' * 80]) {
    testWidgets('Android raw Shift up/down uses editor layout (${text.contains('\n') ? 'newlines' : 'wrap'})', (
      tester,
    ) async {
      final (input, _) = await pump(tester, text: text);
      input.selection = const TextSelection.collapsed(offset: 2);
      await tester.pump();
      expect(androidArrow(LogicalKeyboardKey.arrowDown), isTrue);
      final nextLine = input.selection.extentOffset;
      expect(input.selection.baseOffset, 2);
      expect(nextLine, greaterThan(2));
      expect(androidArrow(LogicalKeyboardKey.arrowDown), isTrue);
      expect(input.selection.baseOffset, 2);
      expect(input.selection.extentOffset, greaterThan(nextLine));
      expect(androidArrow(LogicalKeyboardKey.arrowUp), isTrue);
      expect(input.selection, TextSelection(baseOffset: 2, extentOffset: nextLine));
      expect(androidArrow(LogicalKeyboardKey.arrowUp), isTrue);
      expect(input.selection, const TextSelection.collapsed(offset: 2));
    });
  }

  testWidgets('normal Shift arrows and plain arrows retain the standard shortcut path', (tester) async {
    final (input, _) = await pump(tester, text: 'abcd');
    input.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(input.selection, const TextSelection(baseOffset: 2, extentOffset: 1));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(input.selection, const TextSelection.collapsed(offset: 2));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(input.selection, const TextSelection.collapsed(offset: 3));
  });

  for (final modifier in [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.metaLeft]) {
    testWidgets('${modifier.keyLabel} + Enter sends once without adding a newline', (tester) async {
      var sends = 0;
      final (input, _) = await pump(tester, text: '草稿', send: () => sends++);
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(modifier);
      expect(sends, 1);
      expect(input.text, '草稿');
    });
  }

  testWidgets('opt-in Enter sends once; Shift+Enter and software IME keep newlines', (tester) async {
    var sends = 0;
    final (input, _) = await pump(tester, text: '草稿', enterSends: true, send: () => sends++);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sends, 1);
    expect(input.text, '草稿');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(sends, 1);
    expect(tester.widget<TextField>(find.byType(TextField)).textInputAction, TextInputAction.newline);
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    expect(sends, 1);
  });

  testWidgets('holding Enter does not send repeatedly or insert repeat newlines', (tester) async {
    var sends = 0;
    final (_, node) = await pump(tester, text: '草稿', enterSends: true, send: () => sends++);
    final focus = tester.widget<Focus>(
      find.byWidgetPredicate((w) => w is Focus && !w.canRequestFocus && w.skipTraversal && w.onKeyEvent != null).first,
    );
    expect(
      focus.onKeyEvent!(
        node,
        const KeyRepeatEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration(milliseconds: 30),
        ),
      ),
      KeyEventResult.handled,
    );
    expect(sends, 0);
  });

  testWidgets('opt-in Enter leaves IME composition alone and supports numpad Enter', (tester) async {
    var sends = 0;
    final (input, _) = await pump(tester, text: '拼', enterSends: true, send: () => sends++);
    input.value = const TextEditingValue(text: '拼', composing: TextRange(start: 0, end: 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sends, 0);
    input.clearComposing();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    expect(sends, 1);
  });

  for (final disabled in ['disconnected', 'busy', 'unready', 'empty']) {
    testWidgets('opt-in Enter cannot send when $disabled', (tester) async {
      var sends = 0;
      await pump(
        tester,
        text: disabled == 'empty' ? '' : '草稿',
        enterSends: true,
        connected: disabled != 'disconnected',
        busy: disabled == 'busy',
        sessionReady: disabled != 'unready',
        send: () => sends++,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sends, 0);
    });
  }

  testWidgets('empty running composer swallows Ctrl+Enter; ordinary Enter does not send', (tester) async {
    var sends = 0;
    var stops = 0;
    await pump(tester, running: true, send: () => sends++, stop: () => stops++);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(sends, 0);
    expect(stops, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sends, 0);
  });

  testWidgets('Escape requires two down events within 500ms and swallows the first', (tester) async {
    var stops = 0;
    final (_, node) = await pump(tester, running: true, stop: () => stops++);
    final focus = tester.widget<Focus>(
      find.byWidgetPredicate((w) => w is Focus && !w.canRequestFocus && w.skipTraversal && w.onKeyEvent != null).first,
    );
    KeyEventResult escape(int ms) => focus.onKeyEvent!(
      node,
      KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.escape,
        logicalKey: LogicalKeyboardKey.escape,
        timeStamp: Duration(milliseconds: ms),
      ),
    );
    expect(escape(0), KeyEventResult.handled);
    expect(stops, 0);
    expect(escape(600), KeyEventResult.handled);
    expect(stops, 0);
    expect(escape(900), KeyEventResult.handled);
    expect(stops, 1);
  });

  testWidgets('idle Escape and composing Enter are ignored', (tester) async {
    final (input, node) = await pump(tester);
    final focus = tester.widget<Focus>(
      find.byWidgetPredicate((w) => w is Focus && !w.canRequestFocus && w.skipTraversal && w.onKeyEvent != null).first,
    );
    expect(
      focus.onKeyEvent!(
        node,
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.escape,
          logicalKey: LogicalKeyboardKey.escape,
          timeStamp: Duration.zero,
        ),
      ),
      KeyEventResult.ignored,
    );
    input.value = const TextEditingValue(text: '拼', composing: TextRange(start: 0, end: 1));
    expect(
      focus.onKeyEvent!(
        node,
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
      ),
      KeyEventResult.ignored,
    );
  });
}
