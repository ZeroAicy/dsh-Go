part of 'agent_session_list.dart';

enum _CodexSessionAction { rename, delete }

class AgentSessionMore extends StatelessWidget {
  const AgentSessionMore({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: context.l10n.commonMore,
    icon: Icon(AppIcons.more, size: 18, color: DshColors.of(context).textTertiary),
    onPressed: onPressed,
  );
}

Future<void> showAgentSessionActions(BuildContext context, AgentSessionSummary session) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final host = container.read(activeHostProvider);
  final client = container.read(agentBackendsConnectionProvider)?.client;
  final scope = container.read(agentHistoryScopeProvider);
  var catalog = AgentSessionsController._catalog(host, 'codex');
  if (host.kind == HostKind.ssh) catalog += '@${scope.sshTarget ?? 'unbound'}';
  final l10n = context.l10n;
  final name = agentSessionTitle(session);
  final action = await showAppSheet<_CodexSessionAction>(
    context,
    builder: (sheet) => SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetTitleBar(name),
          SheetGroup(
            margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
            children: [
              ListPageRow(
                icon: AppIcons.rename,
                title: l10n.commonRename,
                chevron: false,
                onTap: () => Navigator.pop(sheet, _CodexSessionAction.rename),
              ),
              ListPageRow(
                icon: AppIcons.delete,
                title: l10n.commonDelete,
                danger: true,
                chevron: false,
                onTap: () => Navigator.pop(sheet, _CodexSessionAction.delete),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  String? title;
  if (action == _CodexSessionAction.rename) {
    title = await showTextPrompt(context, title: l10n.commonRename, initial: session.title, maxLength: 80);
    if (title == null || title.isEmpty || title == session.title) return;
  } else if (!await confirmDelete(context, title: name, body: l10n.agentHistoryDeleteBody)) {
    return;
  }
  if (!context.mounted ||
      container.read(activeHostProvider) != host ||
      container.read(activeAgentBackendProvider) != 'codex') {
    return;
  }
  try {
    if (client == null || !identical(client, container.read(agentBackendsConnectionProvider)?.client)) {
      throw DshTransportException(l10n.agentBackendOffline);
    }
    final chat = container.read(agentChatProvider.notifier);
    if (action == _CodexSessionAction.delete) {
      await chat.deleteSavedSession(session.id, confirmed: true);
    } else {
      await chat.renameSavedSession(session.id, title!);
    }
    await _updateSessionLists(context.mounted ? container : null, host, catalog, session.id, title);
  } on DshException catch (error) {
    if (!context.mounted) return;
    final message = switch (error) {
      DshRemoteException(code: 'agent-backends/unknown-op') => l10n.agentHistoryHostOutdated,
      DshRemoteException(code: 'agent-backends/unsupported') => l10n.agentHistoryUnsupported,
      DshRemoteException(code: 'agent-backends/session-busy') => l10n.agentHistoryBusy,
      _ => error.message,
    };
    await showAppDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(name),
        content: Text(message),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: Text(l10n.commonClose))],
      ),
    );
  }
}

Future<void> _updateSessionLists(
  ProviderContainer? container,
  HostRef host,
  String name,
  String sessionId,
  String? title,
) async {
  final memory = AgentSessionsController._memory;
  for (final id in memory.keys.where((key) => key.startsWith('$name\n'))) {
    memory[id] = [
      for (final row in memory[id]!)
        if (row.id != sessionId)
          row
        else if (title != null)
          AgentSessionSummary(id: row.id, title: title, cwd: row.cwd, updatedAt: row.updatedAt, model: row.model),
    ];
    AgentSessionsController._askedAt.remove(id);
  }
  if (container != null && container.read(activeHostProvider) == host) container.invalidate(agentSessionsProvider);
  try {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(name);
    if (stored == null) return;
    final lists = jsonDecode(stored) as Map;
    for (final list in lists.values) {
      final rows = list['rows'] as List;
      if (title == null) {
        rows.removeWhere((row) => row['id'] == sessionId);
      } else {
        for (final row in rows.where((row) => row['id'] == sessionId)) {
          row['title'] = title;
        }
      }
    }
    await prefs.setString(name, jsonEncode(lists));
  } catch (_) {}
}
