import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';

enum TerminalEnvironmentChoice { host, android }

Future<TerminalEnvironmentChoice?> showTerminalEnvironmentPicker(BuildContext context, WidgetRef ref) {
  final host = ref.read(activeHostProvider);
  final label = host.isLocal
      ? context.l10n.terminalUbuntuEnvironment
      : ref.read(activeConnectionProvider).value?.label ?? hostLabel(host.kind, host.name);
  return showAppSheet<TerminalEnvironmentChoice>(
    context,
    builder: (sheet) => SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetTitleBar(context.l10n.botsTerminalNew),
          SheetGroup(
            margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 16),
            children: [
              ListPageRow(
                key: const ValueKey('terminal-environment-host'),
                icon: AppIcons.terminal,
                title: label,
                subtitle: host.isLocal ? context.l10n.terminalUbuntuHint : null,
                onTap: () => Navigator.of(sheet).pop(TerminalEnvironmentChoice.host),
              ),
              ListPageRow(
                key: const ValueKey('terminal-environment-android'),
                icon: AppIcons.phoneLayout,
                title: context.l10n.systemTerminalTitle,
                subtitle: context.l10n.systemTerminalHint,
                subtitleMaxLines: 2,
                onTap: () => Navigator.of(sheet).pop(TerminalEnvironmentChoice.android),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
