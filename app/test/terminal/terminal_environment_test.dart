// Environment selection must create a PTY only on the environment picked.

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/root/root_terminal_backend.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/terminal_state.dart';
import 'package:dsh_app/ui/terminal/terminal_open.dart';
import 'package:dsh_app/ui/terminal/terminal_page.dart';
import 'package:dsh_client/dsh_client.dart' show hostTerminalOwner;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support.dart';

const _hostChoice = ValueKey('terminal-environment-host');
const _androidChoice = ValueKey('terminal-environment-android');
const _newEnvironment = ValueKey('terminal-new-environment');
const _newTab = ValueKey('terminal-new');

Future<void> _pumpEnvironments(
  WidgetTester tester, {
  required FakeTerminalBackend? ubuntu,
  required FakeTerminalBackend android,
  String os = 'android',
  HostRef host = HostRef.local,
  Widget home = const TerminalPage(sessionId: hostTerminalOwner),
}) async {
  usePhoneSurface(tester);
  await tester.pumpWidget(
    goldenApp(
      brightness: Brightness.light,
      overrides: [
        operatingSystemProvider.overrideWithValue(os),
        defaultHostProvider.overrideWithValue(host),
        activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
        hostTerminalsProvider.overrideWith((ref) async => true),
        terminalBackendProvider.overrideWith((ref, id) => id == systemTerminalOwner ? android : ubuntu),
      ],
      home: home,
    ),
  );
  await settleTerminal(tester);
}

class _TerminalEntry extends ConsumerWidget {
  const _TerminalEntry({this.sessionId});

  final String? sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: TextButton(
      onPressed: () => openTerminalPicker(context, ref, sessionId: sessionId),
      child: const Text('open terminal'),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TerminalWorkspace.viewSizeWait = Duration.zero;
    TerminalWorkspace.resizeSettle = Duration.zero;
  });

  tearDown(() {
    TerminalWorkspace.viewSizeWait = const Duration(milliseconds: 400);
    TerminalWorkspace.resizeSettle = const Duration(milliseconds: 150);
  });

  testWidgets('the direct entry waits for an environment and cancellation starts nothing', (tester) async {
    final ubuntu = FakeTerminalBackend();
    final android = FakeTerminalBackend();
    await _pumpEnvironments(tester, ubuntu: ubuntu, android: android, home: const _TerminalEntry());
    await tester.tap(find.text('open terminal'));
    await settleTerminal(tester);
    expect(find.byKey(_hostChoice), findsOneWidget);
    expect(find.byKey(_androidChoice), findsOneWidget);
    expect(find.text(appL10n.terminalUbuntuEnvironment), findsOneWidget);
    expect(ubuntu.calls, isEmpty);
    expect(android.calls, isEmpty);

    await tester.binding.handlePopRoute();
    await settleTerminal(tester);
    expect(find.byKey(_hostChoice), findsNothing);
    expect(ubuntu.created, isEmpty);
    expect(android.created, isEmpty);
  });

  testWidgets('new tab creates in the chosen Ubuntu environment', (tester) async {
    final ubuntu = FakeTerminalBackend(terminals: [infoJson('ubuntu-existing')]);
    final android = FakeTerminalBackend();
    await _pumpEnvironments(tester, ubuntu: ubuntu, android: android);
    await tester.tap(find.byKey(_newTab));
    await settleTerminal(tester);
    expect(ubuntu.created, isEmpty);
    await tester.tap(find.byKey(_hostChoice));
    await settleTerminal(tester);
    expect(ubuntu.created, hasLength(1));
    expect(android.created, isEmpty);
    expect(find.byKey(ValueKey('terminal-tab-${ubuntu.created.single['id']}')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching environments creates a new tab in each independent backend', (tester) async {
    final ubuntu = FakeTerminalBackend(terminals: [infoJson('ubuntu-existing', title: 'ubuntu@bash')]);
    final android = FakeTerminalBackend(terminals: [infoJson('android-existing', title: 'android@sh')]);
    await _pumpEnvironments(tester, ubuntu: ubuntu, android: android);

    await tester.tap(find.byKey(_newTab));
    await settleTerminal(tester);
    await tester.tap(find.byKey(_androidChoice));
    await settleTerminal(tester);
    expect(android.created, hasLength(1), reason: 'an existing Android terminal must not absorb a new-tab request');
    expect(ubuntu.created, isEmpty);
    expect(find.text('android@sh'), findsOneWidget);
    expect(find.text('ubuntu@bash'), findsNothing);
    expect(tester.widget<TerminalPage>(find.byType(TerminalPage)).sessionId, systemTerminalOwner);

    await tester.tap(find.byKey(_newTab));
    await settleTerminal(tester);
    await tester.tap(find.byKey(_hostChoice));
    await settleTerminal(tester);
    expect(ubuntu.created, hasLength(1));
    expect(android.created, hasLength(1));
    expect(find.text('ubuntu@bash'), findsOneWidget);
    expect(find.text('android@sh'), findsNothing);
    expect(ubuntu.calls.where((call) => call.startsWith('close:')), isEmpty);
    expect(android.calls.where((call) => call.startsWith('close:')), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android remains available from the new-terminal button without a Host', (tester) async {
    final android = FakeTerminalBackend();
    await _pumpEnvironments(tester, ubuntu: null, android: android);
    await tester.tap(find.byKey(_newEnvironment));
    await settleTerminal(tester);
    await tester.tap(find.byKey(_androidChoice));
    await settleTerminal(tester);
    expect(android.created, hasLength(1));
    expect(android.created.single['cwd'], isNull, reason: 'a Host directory must not enter Android shell');
    expect(find.text(appL10n.systemTerminalTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('root-terminal-badge')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a remote terminal is labelled with its Host instead of Ubuntu', (tester) async {
    await _pumpEnvironments(
      tester,
      ubuntu: FakeTerminalBackend(terminals: [infoJson('remote')]),
      android: FakeTerminalBackend(),
      host: const HostRef.relay('remote', name: '开发电脑'),
    );
    await tester.tap(find.byKey(_newTab));
    await settleTerminal(tester);
    expect(find.text(appL10n.terminalUbuntuEnvironment), findsNothing);
    expect(find.textContaining('开发电脑'), findsWidgets);
    expect(find.byKey(_androidChoice), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-Android entry keeps the existing Host terminal flow', (tester) async {
    final ubuntu = FakeTerminalBackend(terminals: [infoJson('host-existing')]);
    final android = FakeTerminalBackend();
    await _pumpEnvironments(
      tester,
      ubuntu: ubuntu,
      android: android,
      os: 'windows',
      home: const _TerminalEntry(sessionId: 's1'),
    );
    await tester.tap(find.text('open terminal'));
    await settleTerminal(tester);
    expect(find.byType(TerminalPage), findsOneWidget);
    expect(find.byKey(_hostChoice), findsNothing);
    expect(find.byKey(_androidChoice), findsNothing);
    expect(find.byKey(_newEnvironment), findsNothing);
    expect(android.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
