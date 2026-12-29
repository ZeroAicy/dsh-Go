export function withCodexQueueEvents(bundle) {
  const start = bundle.indexOf('function createInputQueue(deps) {');
  const end = bundle.indexOf('\n}', start);
  const queue = bundle.slice(start, end);
  const push = 'queue.push(entry);';
  const pending = 'const pendingEvent = (change) => ({ type: "pending.changed", items: snapshot(), ...change });';
  const steer = /await deps\.call\(CLIENT\.turnSteer, .+\);/;
  const requeued = 'for (const entry of leftover) entry.settled = "requeued";';
  if (start < 0 || end < 0 || queue.split(push).length !== 5 || !queue.includes(pending) || !steer.test(queue) || !queue.includes(requeued)) {
    throw new Error('Review upstream Codex queue notifications before bundling');
  }
  const updated = queue
    .replaceAll(push, 'queueFollowup(entry);')
    .replace(pending, pending + `
  const queueFollowup = (entry) => {
    queue.push({ ...entry, placement: "followup" });
    deps.emit([pendingEvent()]);
  };`)
    .replace(steer, '$&\n      if (steered.has(entry.id)) deps.emit([pendingEvent()]);')
    .replace(requeued, requeued + '\n        events.push(pendingEvent());');
  return bundle.slice(0, start) + updated + bundle.slice(end);
}
