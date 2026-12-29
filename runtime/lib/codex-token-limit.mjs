export function withCodexTokenLimit(bundle) {
  const signature = 'function resolveCodexStartOptions(prefs, config, sandboxAvailable, mcpServers)';
  const args = 'deps.host.sandboxAvailable, deps.host.mcpServers);';
  const config = 'const threadConfig = prefs.effort === void 0 ? {} : { model_reasoning_effort: prefs.effort };';
  if (!bundle.includes(signature) || bundle.split(args).length !== 3 || !bundle.includes(config)) {
    throw new Error('Review upstream Codex thread options before bundling');
  }
  return bundle
    .replace(signature, signature.slice(0, -1) + ', tokenLimit)')
    .replaceAll(args, 'deps.host.sandboxAvailable, deps.host.mcpServers, deps.host.codexTokenLimit);')
    .replace(config, config + '\n  if (tokenLimit != null) threadConfig.model_auto_compact_token_limit = tokenLimit;');
}
