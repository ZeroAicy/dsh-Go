// The bundled Codex store revalidates profiles on save and reload. Keep its
// credential and path checks intact. Gateway policy lives in agents/api-keys.js.
export function allowDirectHttp(bundle) {
  const guard = '!(url.protocol === "http:" && (url.hostname === "localhost" || url.hostname === "127.0.0.1"))';
  const start = bundle.indexOf('function validateCodexBaseUrl(');
  const end = bundle.indexOf("\n}", start);
  const index = bundle.indexOf(guard, start);
  if (start < 0 || index < start || index >= end) throw new Error('Review upstream Codex URL validation before bundling');
  return bundle.slice(0, index) + 'url.protocol !== "http:"' + bundle.slice(index + guard.length);
}
