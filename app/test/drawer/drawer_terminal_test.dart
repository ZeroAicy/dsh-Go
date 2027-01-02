// The drawer's direct terminal entry also works while the engine is offline.

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/root/root_terminal_backend.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/terminal_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/terminal/terminal_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import '../terminal/support.dart';
import '../workspace/support.dart';
import 'support.dart';

Future<void> _settle(WidgetTester tester) async {
  await settleTerminal(tester);
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('labelled drawer entry can cancel without a chat and open Android while offline', (tester) async {
    SharedPreferences.setMockInitialValues({});
    TerminalWorkspace.viewSizeWait = Duration.zero;
    TerminalWorkspace.resizeSettle = Duration.zero;
    addTearDown(() {
      TerminalWorkspace.viewSizeWait = const Duration(milliseconds: 400);
      TerminalWorkspace.resizeSettle = const Duration(milliseconds: 150);
    });
    final host = DrawerHost();
    final connection = workspaceHost(host);
    addTearDown(connection.client.close);
    final android = FakeTerminalBackend();
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        overrides: [
          ...workspaceOverrides(
            host,
            current: null,
            prefs: const WorkspacePrefs(loaded: true),
            connection: connection,
          ).skip(1),
          activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
          operatingSystemProvider.overrideWithValue('android'),
          terminalBackendProvider.overrideWith((ref, id) => id == systemTerminalOwner ? android : null),
        ],
        home: HomeShell(
          initiallyOpen: true,
          chatBuilder: (openDrawer) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey('open-drawer'),
                onPressed: openDrawer,
                child: const Text('open drawer'),
              ),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(HomeShell)));
    final entry = find.byKey(const ValueKey('drawer-terminal'));
    expect(entry.hitTestable(), findsOneWidget);
    expect(find.descendant(of: entry, matching: find.text(appL10n.botsTerminal)), findsOneWidget);
    expect(container.read(activeConnectionProvider).value, isNull);

    await tester.tap(entry);
    await _settle(tester);
    expect(find.byKey(const ValueKey('terminal-environment-host')), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-environment-android')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(TerminalPage), findsNothing);
    expect(android.calls, isEmpty);
    expect(container.read(currentSessionProvider), isNull);
    expect(host.argsOf('session/create'), isEmpty);

    await tester.tap(find.byKey(const ValueKey('open-drawer')));
    await _settle(tester);
    await tester.tap(entry);
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('terminal-environment-android')));
    await _settle(tester);
    expect(tester.widget<TerminalPage>(find.byType(TerminalPage)).sessionId, systemTerminalOwner);
    expect(android.created, hasLength(1));
    expect(container.read(activeConnectionProvider).value, isNull);
    expect(container.read(currentSessionProvider), isNull);
    expect(host.argsOf('session/create'), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
