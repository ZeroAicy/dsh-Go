import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/agent_live_state.dart';
import '../common/app_dialog.dart';
import '../common/list_page_row.dart';
import '../features/feature_widgets.dart';
import '../theme/app_icons.dart';

class CodexCompactionCard extends ConsumerStatefulWidget {
  const CodexCompactionCard({super.key});

  @override
  ConsumerState<CodexCompactionCard> createState() => _CodexCompactionCardState();
}

class _CodexCompactionCardState extends ConsumerState<CodexCompactionCard> {
  bool _saving = false;

  Future<void> _save(CodexCompactionSettings next) async {
    setState(() => _saving = true);
    final failure = await setAgentHostSettings(ref, codexCompaction: next);
    if (!mounted) return;
    setState(() => _saving = false);
    if (failure != null) {
      final l10n = context.l10n;
      final message = failure.isEmpty ? l10n.commonSaveFailedRetry : l10n.agentLimitsFailed(failure);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = ref.watch(agentHostSettingsProvider);
    final policy = settings.value?.codexCompaction;
    final count = ref.watch(agentChatProvider.select((v) => v.backendId == 'codex' ? v.codexReplies : null));
    final busy = _saving || settings.isLoading;

    Future<void> toggle({bool? enabled, bool? forceStop, bool? autoResume}) => _save((
      enabled: enabled ?? policy!.enabled,
      compactAt: policy!.compactAt,
      stopAt: policy.stopAt,
      forceStop: autoResume == true ? false : forceStop ?? policy.forceStop,
      autoResume: autoResume ?? policy.autoResume,
      tokenLimit: policy.tokenLimit,
    ));

    Future<void> edit() async {
      if (policy == null) return;
      final next = await _editThresholds(context, policy);
      if (mounted && next != null && next != policy) await _save(next);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListPageCard(
            title: l10n.activityUsageContext,
            children: [
              if (policy == null)
                ListPageRow(
                  icon: AppIcons.compact,
                  title: l10n.agentCodexAutoCompact,
                  subtitle: busy
                      ? null
                      : settings.value == null
                      ? l10n.commonRetry
                      : l10n.agentInventoryUpdateHost,
                  onTap: busy || settings.value != null ? null : () => ref.invalidate(agentHostSettingsProvider),
                )
              else ...[
                ListPageRow(
                  icon: AppIcons.compact,
                  title: l10n.agentCodexAutoCompact,
                  titleMaxLines: 2,
                  trailingSemanticLabel: l10n.agentCodexAutoCompact,
                  trailing: Switch(
                    value: policy.enabled,
                    onChanged: busy ? null : (value) => toggle(enabled: value),
                  ),
                  onTap: busy ? null : () => toggle(enabled: !policy.enabled),
                ),
                ListPageRow(
                  icon: AppIcons.time,
                  title: l10n.agentCodexCompactAt,
                  titleMaxLines: 2,
                  value: '${policy.compactAt}',
                  onTap: busy ? null : edit,
                ),
                ListPageRow(
                  icon: AppIcons.chat,
                  title: l10n.agentCodexAutoResume,
                  titleMaxLines: 2,
                  trailingSemanticLabel: l10n.agentCodexAutoResume,
                  trailing: Switch(
                    value: policy.autoResume,
                    onChanged: busy || !policy.enabled ? null : (value) => toggle(autoResume: value),
                  ),
                  onTap: busy || !policy.enabled ? null : () => toggle(autoResume: !policy.autoResume),
                ),
                if (!policy.autoResume) ...[
                  ListPageRow(
                    icon: AppIcons.stop,
                    title: l10n.agentCodexForceStop,
                    titleMaxLines: 2,
                    trailingSemanticLabel: l10n.agentCodexForceStop,
                    trailing: Switch(
                      value: policy.forceStop,
                      onChanged: busy || !policy.enabled ? null : (value) => toggle(forceStop: value),
                    ),
                    onTap: busy || !policy.enabled ? null : () => toggle(forceStop: !policy.forceStop),
                  ),
                  ListPageRow(
                    icon: AppIcons.time,
                    title: l10n.agentCodexStopAt,
                    titleMaxLines: 2,
                    value: '${policy.stopAt}',
                    onTap: busy ? null : edit,
                  ),
                ],
                ListPageRow(
                  icon: AppIcons.compact,
                  title: l10n.agentCodexTokenLimit,
                  titleMaxLines: 2,
                  value: policy.tokenLimit?.toString() ?? l10n.commonDefault,
                  onTap: busy ? null : edit,
                ),
              ],
              if (count != null) ListPageRow(icon: AppIcons.chat, title: l10n.agentCodexReplies, value: '$count'),
            ],
          ),
          if (policy != null) FeatureNote(l10n.agentCodexCompactionHint),
        ],
      ),
    );
  }
}

Future<CodexCompactionSettings?> _editThresholds(BuildContext context, CodexCompactionSettings policy) {
  final l10n = context.l10n;
  int? compactAt = policy.compactAt, stopAt = policy.stopAt, tokenLimit = policy.tokenLimit;
  return showAppDialog<CodexCompactionSettings>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, setState) {
        final valid = validCodexThresholds(compactAt ?? 0, stopAt ?? 0, tokenLimit);
        return AlertDialog(
          scrollable: true,
          title: Text(l10n.agentCodexAutoCompact),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: '${policy.compactAt}',
                decoration: InputDecoration(labelText: l10n.agentCodexCompactAt),
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                onChanged: (text) => setState(() => compactAt = int.tryParse(text, radix: 10)),
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: '${policy.stopAt}',
                decoration: InputDecoration(labelText: l10n.agentCodexStopAt),
                keyboardType: TextInputType.number,
                onChanged: (text) => setState(() => stopAt = int.tryParse(text, radix: 10)),
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: policy.tokenLimit?.toString(),
                decoration: InputDecoration(labelText: l10n.agentCodexTokenLimit, hintText: l10n.commonDefault),
                keyboardType: TextInputType.number,
                onChanged: (text) =>
                    setState(() => tokenLimit = text.trim().isEmpty ? null : int.tryParse(text, radix: 10) ?? 0),
              ),
              if (!valid) ...[
                const SizedBox(height: 8),
                Text(l10n.agentCodexThresholdError, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: Text(l10n.commonCancel)),
            FilledButton(
              onPressed: valid
                  ? () => Navigator.pop(dialog, (
                      enabled: policy.enabled,
                      compactAt: compactAt!,
                      stopAt: stopAt!,
                      forceStop: policy.forceStop,
                      autoResume: policy.autoResume,
                      tokenLimit: tokenLimit,
                    ))
                  : null,
              child: Text(l10n.commonSave),
            ),
          ],
        );
      },
    ),
  );
}
