// Exercise the actual Host settings channel on a phone-sized Codex page.
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/agent_settings_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/model_channels_state.dart';
import 'package:dsh_app/ui/chat/agent/agent_usage_sheet.dart';
import 'package:dsh_app/ui/remote/agent_settings_page.dart';
import 'package:dsh_app/ui/remote/codex_compaction_card.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';

class _Host extends DshCarrier {
  Object? policy = {
    'enabled': true,
    'compactAt': 90,
    'stopAt': 95,
    'autoResume': false,
    'forceStop': false,
    'tokenLimit': null,
  };
  int writes = 0;
  bool rejectWrites = false;

  @override
  String get kind => 'fixture';
  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    final request = args['request'] as Map;
    expect(endpoint, agentBackendsCallEndpoint);
    expect(request['op'], 'settings');
    if (request.containsKey('codexCompaction')) {
      writes++;
      if (rejectWrites) {
        return const RpcOk({
          'ok': false,
          'error': {'code': 'failed', 'message': 'save failed'},
        });
      }
      policy = request['codexCompaction'];
    }
    return RpcOk({
      'ok': true,
      'result': {'idleMinutes': 10, 'maxLive': 2, 'codexCompaction': ?policy},
    });
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw UnimplementedError();
  @override
  Future<void> close() async {}
}

class _Chat extends AgentChatController {
  @override
  AgentChatView build() => AgentChatView(backendId: 'codex', codexReplies: 72);

  void resetCount() => state = AgentChatView(backendId: 'codex', codexReplies: 0);
}

Future<_Chat> _open(WidgetTester tester, _Host host, {String backend = 'codex'}) async {
  usePhoneView(tester);
  final chat = _Chat();
  final connection = HostConnection(client: DshClient.withCarrier(host), isLocal: true);
  final snapshot = AgentBackendsSnapshot(
    backends: [AgentBackendInfo(id: backend, label: backend, acp: false, installed: true, auth: 'ok')],
    live: const [],
  );
  await tester.pumpWidget(
    testApp(
      AgentSettingsPage(backendId: backend),
      overrides: [
        agentBackendsConnectionProvider.overrideWithValue(connection),
        agentBackendsProvider.overrideWith((ref) async => snapshot),
        modelChannelsProvider.overrideWith((ref) async => null),
        agentApiKeysProvider.overrideWith((ref, id) async => null),
        agentInventoryProvider.overrideWith((ref, id) async => null),
        agentChatProvider.overrideWith(() => chat),
      ],
    ),
  );
  await tester.pumpAndSettle();
  return chat;
}

void main() {
  setUp(() {
    AppLocale.use(AppLocale.zhCN);
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Codex saves both thresholds together, accepts over 100, and switches off without losing them', (
    tester,
  ) async {
    final host = _Host();
    final chat = await _open(tester, host);
    await tester.scrollUntilVisible(find.text(appL10n.agentCodexReplies), 160);
    expect(find.text('72'), findsOneWidget);
    chat.resetCount();
    await tester.pump();
    expect(find.text('0'), findsOneWidget);
    expect(find.text('90'), findsOneWidget);
    expect(find.text('95'), findsOneWidget);
    await Scrollable.ensureVisible(tester.element(find.text(appL10n.agentCodexCompactAt)), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(find.text(appL10n.agentCodexCompactAt));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    final save = find.widgetWithText(FilledButton, appL10n.commonSave);
    for (final value in ['', '0', '-2', '2.5', '95', '110']) {
      await tester.enterText(fields.first, value);
      await tester.pump();
      expect(find.text(appL10n.agentCodexThresholdError), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
    }
    expect(host.writes, 0);
    await tester.enterText(fields.at(1), '120');
    await tester.enterText(fields.last, '0');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(fields.last, '80000');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(host.writes, 1);
    expect(host.policy, {
      'enabled': true,
      'compactAt': 110,
      'stopAt': 120,
      'autoResume': false,
      'forceStop': false,
      'tokenLimit': 80000,
    });
    expect(find.text('110'), findsOneWidget);
    expect(find.text('120'), findsOneWidget);
    final toggle = find.descendant(of: find.byType(CodexCompactionCard), matching: find.byType(Switch));
    await tester.ensureVisible(toggle.first);
    await tester.tap(toggle.first);
    await tester.pumpAndSettle();
    expect(host.writes, 2);
    expect(host.policy, {
      'enabled': false,
      'compactAt': 110,
      'stopAt': 120,
      'autoResume': false,
      'forceStop': false,
      'tokenLimit': 80000,
    });
    expect(tester.widget<Switch>(toggle.first).value, isFalse);
  });

  testWidgets('automatic continuation is opt-in and replaces the later forced stop', (tester) async {
    final host = _Host();
    await _open(tester, host);
    final resume = find.text(appL10n.agentCodexAutoResume);
    await tester.scrollUntilVisible(resume, 160);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(host.policy, {
      'enabled': true,
      'compactAt': 90,
      'stopAt': 95,
      'autoResume': true,
      'forceStop': false,
      'tokenLimit': null,
    });
    expect(find.text(appL10n.agentCodexForceStop), findsNothing);
  });

  testWidgets('forced stop is opt-in and clearing the native limit restores Codex defaults', (tester) async {
    final host = _Host()
      ..policy = {
        'enabled': true,
        'compactAt': 90,
        'stopAt': 95,
        'autoResume': false,
        'forceStop': false,
        'tokenLimit': 80000,
      };
    await _open(tester, host);
    final stop = find.text(appL10n.agentCodexForceStop);
    await tester.scrollUntilVisible(stop, 160);
    await tester.tap(stop);
    await tester.pumpAndSettle();
    expect(host.policy, {
      'enabled': true,
      'compactAt': 90,
      'stopAt': 95,
      'autoResume': false,
      'forceStop': true,
      'tokenLimit': 80000,
    });
    final limit = find.text(appL10n.agentCodexTokenLimit);
    await tester.ensureVisible(limit);
    await tester.tap(limit);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, appL10n.commonSave));
    await tester.pumpAndSettle();
    expect(host.policy, {
      'enabled': true,
      'compactAt': 90,
      'stopAt': 95,
      'autoResume': false,
      'forceStop': true,
      'tokenLimit': null,
    });
  });

  testWidgets('a failed save leaves the switch unchanged and allows retry', (tester) async {
    final host = _Host()..rejectWrites = true;
    await _open(tester, host);
    final title = find.text(appL10n.agentCodexAutoCompact);
    await tester.scrollUntilVisible(title, 160);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.textContaining('save failed'), findsOneWidget);
    final toggle = find.descendant(of: find.byType(CodexCompactionCard), matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle.first).value, isTrue);
    host.rejectWrites = false;
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle.first).value, isFalse);
  });

  testWidgets('an older Host offers no fake controls', (tester) async {
    await _open(tester, _Host()..policy = null);
    await tester.scrollUntilVisible(find.text(appL10n.agentCodexAutoCompact), 160);
    expect(find.text(appL10n.agentInventoryUpdateHost), findsOneWidget);
    expect(find.text(appL10n.agentCodexStopAt), findsNothing);
  });

  testWidgets('other backends do not show the Codex card', (tester) async {
    await _open(tester, _Host(), backend: 'claude');
    await tester.scrollUntilVisible(find.text(appL10n.commonVersion), 160);
    expect(find.byType(CodexCompactionCard), findsNothing);
  });

  testWidgets('the context sheet follows live reply counts and a reset to zero', (tester) async {
    final chat = _Chat();
    await tester.pumpWidget(
      testApp(const Scaffold(body: AgentUsageBody(inset: 16)), overrides: [agentChatProvider.overrideWith(() => chat)]),
    );
    await tester.pump();
    expect(find.text(appL10n.agentCodexReplies), findsOneWidget);
    expect(find.text('72'), findsOneWidget);
    chat.resetCount();
    await tester.pump();
    expect(find.text('0'), findsOneWidget);
  });
}
