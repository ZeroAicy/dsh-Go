import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/session/agent_conversation_panel.dart';
import 'package:dsh_app/ui/session/agent_session_rename.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';

class _Chat extends AgentChatController {
  _Chat(this.initial);

  final AgentChatView initial;

  @override
  AgentChatView build() => initial;

  void show(AgentChatView view) => state = view;
}

class _LocalHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

AgentChatView _view({
  int first = 36,
  int count = 30,
  bool hasEarlier = true,
  bool running = false,
  bool asleep = false,
}) {
  final events = <Map<String, Object?>>[];
  for (var turn = first; turn < first + count; turn++) {
    events.add({'type': 'turn.start', 'turn': turn});
    events.add({'type': 'user.message', 'id': 'user-$turn', 'text': 'Question $turn'});
    if (!running || turn < first + count - 1) {
      events.add({
        'type': 'turn.end',
        'turn': turn,
        'reason': {'kind': 'completed'},
      });
    }
  }
  return AgentChatView(
    backendId: 'codex',
    transcript: AgentTranscript()..reset(events),
    hasEarlier: hasEarlier,
    saved: asleep ? (sessionId: 'history', cwd: '/work', title: 'History') : null,
    session: asleep
        ? null
        : AgentLiveSession(
            key: 'codex/history',
            backendId: 'codex',
            sessionId: 'history',
            cwd: '/work',
            status: running ? 'running' : 'idle',
          ),
  );
}

Future<_Chat> _open(WidgetTester tester, AgentChatView view) async {
  usePhoneView(tester);
  final chat = _Chat(view);
  await tester.pumpWidget(
    testApp(
      const Scaffold(body: AgentConversationPanel()),
      overrides: [
        activeHostProvider.overrideWith(_LocalHost.new),
        activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
        nativeBridgeProvider.overrideWithValue(null),
        agentBackendsProvider.overrideWith((ref) async => null),
        agentSessionAliasesProvider.overrideWithValue(const {}),
        agentChatProvider.overrideWith(() => chat),
      ],
    ),
  );
  await pumpFrames(tester);
  return chat;
}

void main() {
  setUpAll(loadTestFonts);
  setUp(() {
    AppLocale.use(AppLocale.zhCN);
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('round counts describe loaded history even after the last earlier page arrives', (tester) async {
    final chat = await _open(tester, _view());
    expect(find.text('已加载 30 轮'), findsOneWidget);
    expect(find.text('共 30 轮'), findsNothing);
    chat.show(_view(first: 6, count: 60));
    await pumpFrames(tester);
    expect(find.text('已加载 60 轮'), findsOneWidget);
    chat.show(_view(first: 1, count: 65, hasEarlier: false));
    await pumpFrames(tester);
    expect(find.text('已加载 65 轮'), findsOneWidget);
    expect(find.text('共 65 轮'), findsNothing);
    expect(find.text('已加载 30 轮'), findsNothing);
  });

  testWidgets('both partial and complete round counts retain the running indication', (tester) async {
    final chat = await _open(tester, _view(running: true));
    expect(find.text('已加载 30 轮 · 进行中'), findsOneWidget);
    expect(find.text('共 30 轮 · 进行中'), findsNothing);
    chat.show(_view(first: 1, count: 65, hasEarlier: false, running: true));
    await pumpFrames(tester);
    expect(find.text('已加载 65 轮 · 进行中'), findsOneWidget);
    expect(find.text('共 65 轮 · 进行中'), findsNothing);
  });

  testWidgets('sleeping cached history remains labelled as loaded without an earlier-page cursor', (tester) async {
    await _open(tester, _view(hasEarlier: false, asleep: true));
    expect(find.text('已加载 30 轮'), findsOneWidget);
    expect(find.text('共 30 轮'), findsNothing);
  });

  testWidgets('an empty started window does not claim the conversation has no rounds', (tester) async {
    final chat = await _open(tester, _view(count: 0));
    expect(find.text('已加载 0 轮'), findsOneWidget);
    expect(find.text(appL10n.hubSessionNoTurns), findsNothing);
    chat.show(_view(count: 0, hasEarlier: false));
    await pumpFrames(tester);
    expect(find.text('已加载 0 轮'), findsOneWidget);
    expect(find.text(appL10n.hubSessionNoTurns), findsNothing);
  });
}
