import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/state/commands_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/chat/agent/agent_commands.dart';
import 'package:dsh_app/ui/chat/agent_chat_screen.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/chat/slash_palette.dart';
import 'package:dsh_app/ui/replay/conversation_out.dart';
import 'package:dsh_app/ui/share/share_panel_pages.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';

class _Chat extends AgentChatController {
  _Chat(this.view);
  final AgentChatView view;
  final sent = <String>[];

  @override
  AgentChatView build() => view;

  @override
  Future<bool> send(String text, {bool steer = false, List<DraftAttachment> images = const []}) async {
    sent.add(text);
    return true;
  }
}

class _Out extends ConversationOut {
  _Out() : super(files: const FilesChannel());
  final saved = <(String, String, ConversationFormat)>[];

  @override
  Future<String> save(String name, String content, ConversationFormat format) async {
    saved.add((name, content, format));
    return name;
  }
}

Future<void> _open(WidgetTester tester, _Chat chat, _Out out) async {
  usePhoneView(tester);
  await tester.pumpWidget(
    testApp(
      const AgentChatScreen(),
      overrides: [
        localConnectionProvider.overrideWith(NoLocalEngine.new),
        activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
        agentBackendsConnectionProvider.overrideWithValue(fakeConnection),
        agentBackendsProvider.overrideWith((ref) async => null),
        agentChatProvider.overrideWith(() => chat),
        settingsProvider.overrideWith(() => TestSettings()),
        sessionsProvider.overrideWith(() => FakeSessions()),
        nativeBridgeProvider.overrideWithValue(null),
        conversationOutProvider.overrideWithValue(out),
      ],
    ),
  );
  await pumpFrames(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadTestFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('only Codex owns /export locally, even if the backend lists it too', () {
    const caps = AgentSessionCapabilities(
      commands: [AgentCommand(name: 'export', argumentHint: 'file')],
    );
    SlashCommand command(String backend) {
      final view = AgentChatView(backendId: backend, capabilities: caps);
      return agentSlashCommands(appL10n, view, agent: backend).singleWhere((c) => c.name == 'export');
    }

    expect(command('codex').kind, SlashCommandKind.app);
    expect(command('codex').takesInput, isFalse);
    expect(command('claude').kind, SlashCommandKind.host);
    expect(command('claude').hint, 'file');
    expect(agentSlashAction('export', backendId: 'acp:custom'), isNull);
  });

  testWidgets('sending /export after closing the palette saves the redacted Codex transcript locally', (tester) async {
    final transcript = AgentTranscript()
      ..apply([
        {'type': 'session.ready', 'model': 'test-model', 'title': 'Codex chat'},
        {'type': 'user.message', 'seq': 1, 'id': 'u1', 'text': 'Find /home/alice/project'},
        {
          'type': 'assistant.message',
          'seq': 2,
          'attemptId': 'a1',
          'blocks': [
            {'type': 'text', 'text': 'Found it'},
          ],
        },
        {'type': 'user.message', 'seq': 3, 'id': 'u2', 'text': 'Next question'},
      ]);
    final chat = _Chat(AgentChatView(backendId: 'codex', transcript: transcript));
    final out = _Out();
    await _open(tester, chat, out);
    await tester.enterText(find.byType(TextField), '/export');
    await pumpFrames(tester);
    expect(find.textContaining(appL10n.agentCmdExportHint), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFrames(tester);
    expect(find.byType(SlashPalette), findsNothing);
    tester.widget<Composer>(find.byType(Composer)).onSend();
    await pumpFrames(tester);

    expect(chat.sent, isEmpty);
    expect(find.byType(ShareFilePage), findsOneWidget);
    expect(out.saved, isEmpty);
    await tester.tap(find.byKey(const ValueKey('share-file-save')));
    await pumpFrames(tester);
    final (name, text, format) = out.saved.single;
    expect(name, 'Codex chat.md');
    expect(format, ConversationFormat.markdown);
    expect(text, contains('test-model'));
    expect(text, contains('Find ~/project'));
    expect(text, isNot(contains('alice')));
    expect(text, contains('Found it'));
    expect(text, contains('Next question'));
    expect(text, isNot(contains('/export')));
  });

  testWidgets('picking /export in an empty Codex chat shows a notice and never starts a turn', (tester) async {
    final chat = _Chat(AgentChatView(backendId: 'codex'));
    final out = _Out();
    await _open(tester, chat, out);
    await tester.enterText(find.byType(TextField), '/exp');
    await pumpFrames(tester);
    await tester.tap(find.textContaining(appL10n.agentCmdExportHint));
    await pumpFrames(tester);
    expect(find.text(appL10n.viewShareEmpty), findsOneWidget);
    expect(find.byType(ShareFilePage), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(chat.sent, isEmpty);
    expect(out.saved, isEmpty);
  });

  testWidgets('the send button exports during a turn and leaves ordinary text alone', (tester) async {
    final transcript = AgentTranscript()
      ..apply([
        {'type': 'user.message', 'seq': 1, 'id': 'u1', 'text': 'A question'},
        {'type': 'turn.start', 'turn': 1},
      ]);
    final chat = _Chat(AgentChatView(backendId: 'codex', transcript: transcript));
    final out = _Out();
    await _open(tester, chat, out);
    await tester.enterText(find.byType(TextField), '  /export  ');
    await pumpFrames(tester);
    await tester.tap(find.byIcon(AppIcons.send));
    await pumpFrames(tester);
    expect(find.byType(ShareFilePage), findsOneWidget);
    expect(chat.sent, isEmpty);
    expect(transcript.running, isTrue);
    Navigator.pop(tester.element(find.byType(ShareFilePage)));
    await pumpFrames(tester);
    expect(out.saved, isEmpty);

    await tester.enterText(find.byType(TextField), 'Explain /export');
    await pumpFrames(tester);
    tester.widget<Composer>(find.byType(Composer)).onSend();
    await pumpFrames(tester);
    expect(chat.sent, ['Explain /export']);
  });
}
