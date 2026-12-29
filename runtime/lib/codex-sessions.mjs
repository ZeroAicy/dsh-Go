function codexResumeConfig(launch, recorded) {
  if (!launch.provider || recorded === launch.provider || !/^dshtui-[a-z0-9][a-z0-9_-]*$/iu.test(recorded)) return;
  const prefix = 'model_providers.' + launch.provider + '.';
  const config = {};
  for (const [key, value] of Object.entries(launch.overrides)) {
    if (key.startsWith(prefix)) config['model_providers.' + recorded + '.' + key.slice(prefix.length)] = value;
  }
  return config;
}

export function withCodexSessions(bundle) {
  const replace = (before, after) => {
    if (bundle.split(before).length !== 2) throw new Error('Review upstream Codex session handling: ' + before);
    bundle = bundle.replace(before, () => after);
  };
  replace('env, injectedEnvKeys: Object.keys(env), provider };', 'env, injectedEnvKeys: Object.keys(env), provider, overrides };');
  replace('async function prepareCodexRuntime(', codexResumeConfig.toString() + '\nasync function prepareCodexRuntime(');
  replace('let locationKnown = true;\n    if (target.kind === "resume" && target.cwd === void 0) {',
    'let locationKnown = true;\n    let resumeConfig;\n    if (target.kind === "resume" && (target.cwd === void 0 || launch.provider)) {');
  replace('const recorded = str3(rec4(answer?.thread)?.cwd);',
    'resumeConfig = codexResumeConfig(launch, answer?.thread?.modelProvider);\n        const recorded = target.cwd ?? str3(rec4(answer?.thread)?.cwd);');
  replace('locationKnown = false;\n      }\n    }\n    let config;',
    'locationKnown = target.cwd !== void 0;\n      }\n    }\n    let config;');
  replace('channelModels,\n      codexHome:', 'channelModels,\n      resumeConfig,\n      codexHome:');
  replace('const startOverrides = resolveCodexStartOptions(startPrefs,',
    'const threadOptions = (...args) => {\n    const options = resolveCodexStartOptions(...args);\n    if (deps.resumeConfig) options.config = { ...options.config, ...deps.resumeConfig };\n    return options;\n  };\n  const startOverrides = threadOptions(startPrefs,');
  replace('const resumeOverrides = () => resolveCodexStartOptions({', 'const resumeOverrides = () => threadOptions({');
  replace('if (threadId !== void 0 && rpcCode(error) === RPC_ERROR.invalidRequest) return codexText("codex-resume-not-found",',
    'if (threadId !== void 0 && rpcCode(error) === RPC_ERROR.invalidRequest && /^(?:no rollout found for thread id|thread (?:not found|does not exist))/iu.test(message)) return codexText("codex-resume-not-found",');
  replace('retainers -= 1;\n        if (retainers === 0 && state !== "closed") scheduleIdle();\n      };\n    },',
    'retainers -= 1;\n        if (retainers === 0 && state !== "closed") scheduleIdle();\n      };\n    },\n    closeUnusedChannel() {\n      if (retainers === 0 && settings.credentialMode === "channel") return hub.close();\n    },');
  replace('detach?.();\n        deps.release();\n        emit([{ type: "session.status", status: "disposed" }]',
    'detach?.();\n        deps.release();\n        await hub.closeUnusedChannel();\n        emit([{ type: "session.status", status: "disposed" }]');
  replace('deleteAction: "archive",\n    ...deps.snapshotKey',
    'deleteAction: "archive",\n    deletePermanently: (threadId, cwd) => borrow(cwd, (hub) => hub.call("thread/delete", { threadId })),\n    ...deps.snapshotKey');
  return bundle;
}
