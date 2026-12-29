import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/state/chat_state.dart' show PendingPrompt, SendMode;
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/engine_settings_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/chat/agent_chat_screen.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';

class _Settings extends EngineSettingsController {
  _Settings(this.busyEnter);
  final String? busyEnter;

  @override
  Future<EngineSettings?> build() async => busyEnter == null
      ? null
      : EngineSettings(
          namespaces: {
            'ui-conversation': SettingsNamespaceView.fromJson({
              'ns': 'ui-conversation',
              'value': {'busyEnter': busyEnter},
            }),
          },
        );
}

class _Chat extends AgentChatController {
  _Chat(this.backend);
  final String backend;
  final transcript = AgentTranscript()
    ..apply([
      {'type': 'user.message', 'id': 'first', 'seq': 1, 'text': 'First'},
      {'type': 'turn.start', 'turn': 1},
    ]);

  @override
  AgentChatView build() => AgentChatView(backendId: backend, transcript: transcript);

  @override
  Future<bool> send(String text, {bool steer = false, List<DraftAttachment> images = const []}) async {
    state = AgentChatView(
      backendId: backend,
      transcript: transcript,
      pending: PendingPrompt(
        requestId: 'second',
        text: text,
        time: DateTime.now(),
        mode: steer ? SendMode.steer : SendMode.queue,
      ),
    );
    return true;
  }

  void update(List<Map<String, Object?>> events, {bool beforeReceipt = false}) {
    transcript.apply(events);
    state = AgentChatView(backendId: backend, transcript: transcript, pending: beforeReceipt ? state.pending : null);
  }
}

Future<_Chat> _open(WidgetTester tester, {String? busyEnter, String backend = 'codex'}) async {
  usePhoneView(tester);
  final chat = _Chat(backend);
  await tester.pumpWidget(
    testApp(
      const AgentChatScreen(),
      overrides: [
        localConnectionProvider.overrideWith(NoLocalEngine.new),
        activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
        agentBackendsConnectionProvider.overrideWithValue(fakeConnection),
        agentBackendsProvider.overrideWith((ref) async => null),
        agentChatProvider.overrideWith(() => chat),
        engineSettingsProvider.overrideWith(() => _Settings(busyEnter)),
        settingsProvider.overrideWith(() => TestSettings()),
        sessionsProvider.overrideWith(() => FakeSessions()),
        nativeBridgeProvider.overrideWithValue(null),
      ],
    ),
  );
  await pumpFrames(tester);
  return chat;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final preference in [null, 'queue', 'steer']) {
    testWidgets('Codex busy send previews and submits the same mode: $preference', (tester) async {
      final chat = await _open(tester, busyEnter: preference);
      final steer = preference == 'steer';
      final mode = steer ? appL10n.chatSteer : appL10n.chatQueue;
      final hint = steer ? appL10n.chatSteerHint : appL10n.chatQueueHint;
      expect(tester.widget<Composer>(find.byType(Composer)).modeLabel, isNull);
      await tester.enterText(find.byType(TextField), 'Second');
      await pumpFrames(tester);
      expect(find.text('$mode · $hint'), findsOneWidget);
      await tester.tap(find.byIcon(AppIcons.send));
      await pumpFrames(tester);
      expect(find.text('${appL10n.chatSending} · $mode'), findsOneWidget);

      Map<String, Object?> snapshot(String placement) => {
        'type': 'pending.changed',
        'items': [
          {'id': 'second', 'text': 'Second', 'placement': placement},
        ],
      };
      chat.update([snapshot(steer ? 'steer' : 'followup')], beforeReceipt: true);
      await pumpFrames(tester);
      expect(find.text('Second'), findsOneWidget);
      expect(find.text('${appL10n.chatSending} · $mode'), findsNothing);
      expect(find.text(steer ? appL10n.chatSteerNextStep : appL10n.chatQueuedAfterTurn), findsOneWidget);

      chat.update([snapshot('followup')]);
      await pumpFrames(tester);
      expect(find.text(appL10n.chatSteerNextStep), findsNothing);
      expect(find.text(appL10n.chatQueuedAfterTurn), findsOneWidget);
      chat.update([
        {
          'type': 'pending.changed',
          'items': [],
          'claimed': ['second'],
        },
        {'type': 'user.message', 'id': 'second', 'seq': 2, 'text': 'Second'},
      ]);
      await pumpFrames(tester);
      expect(find.text(appL10n.chatQueuedAfterTurn), findsNothing);
      expect(find.text('Second'), findsOneWidget);
    });
  }

  testWidgets('Codex commands and idle drafts do not promise a busy send', (tester) async {
    final chat = await _open(tester);
    await tester.enterText(find.byType(TextField), '/export');
    await pumpFrames(tester);
    expect(tester.widget<Composer>(find.byType(Composer)).modeLabel, isNull);
    chat.update([
      {
        'type': 'turn.end',
        'turn': 1,
        'reason': {'kind': 'completed'},
      },
    ]);
    await tester.enterText(find.byType(TextField), 'Next');
    await pumpFrames(tester);
    expect(tester.widget<Composer>(find.byType(Composer)).modeLabel, isNull);
  });

  testWidgets('other agents keep their existing draft presentation', (tester) async {
    await _open(tester, backend: 'claude');
    await tester.enterText(find.byType(TextField), 'Next');
    await pumpFrames(tester);
    expect(tester.widget<Composer>(find.byType(Composer)).modeLabel, isNull);
  });
}
