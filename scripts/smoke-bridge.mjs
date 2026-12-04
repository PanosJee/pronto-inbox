import assert from 'node:assert/strict';

// Read-only smoke test. Never log content or send a mutation to a live agent.
const seed = new URL(process.argv[2] ?? 'http://127.0.0.1:6789');
if (seed.username || seed.password || seed.search || seed.hash || seed.pathname !== '/' ||
    !(seed.protocol === 'https:' || (seed.protocol === 'http:' && seed.hostname === '127.0.0.1'))) {
  throw new Error('Use an HTTPS bridge origin or http://127.0.0.1:<port>.');
}
const route = (path, accept) => fetch(new URL(`/v1/${path}`, seed), {
  redirect: 'error', signal: AbortSignal.timeout(6000), headers: { accept },
});
async function read(path) {
  const response = await route(path, 'application/json');
  if (!response.ok) {
    await response.body?.cancel();
    throw new Error(`GET /v1/${path.split('/')[0]} returned HTTP ${response.status}`);
  }
  return response.json();
}

const [health, hosts, feed] = await Promise.all(['health', 'hosts', 'feed'].map(read));
assert.equal(health.version, 1);
assert.equal(health.ok, true);
assert.equal(hosts.selfHost.hostId, health.hostId);
assert.equal(feed.hostId, health.hostId);
assert.ok(Array.isArray(hosts.discoveredHosts));
assert.ok(Array.isArray(feed.pendingPermissions));
for (const lane of ['waiting', 'running', 'review', 'done']) assert.ok(Array.isArray(feed.lanes[lane]));

const task = feed.lanes.waiting[0] ?? feed.lanes.running[0] ?? feed.lanes.review[0] ?? feed.lanes.done[0];
assert.ok(task, 'A visible Paseo task is required to exercise task detail.');
assert.match(task.id, /^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$/);
const detail = await read(`tasks/${encodeURIComponent(task.id)}`);
assert.equal(detail.id, task.id);
assert.equal(detail.hostId, health.hostId);
assert.ok(detail.workSummary && detail.properties && detail.usage && detail.activity);
assert.ok(Array.isArray(detail.subtasks) && Array.isArray(detail.timeline));

const stream = await route('events', 'text/event-stream');
assert.equal(stream.status, 200);
assert.match(stream.headers.get('content-type') ?? '', /^text\/event-stream\b/);
const reader = stream.body.getReader();
try {
  const decoder = new TextDecoder();
  let buffer = '';
  let previousID = 0;
  const seen = new Set();
  while (!seen.has('heartbeat') || !seen.has('feed_patch')) {
    const { done, value } = await reader.read();
    assert.equal(done, false, 'SSE ended before heartbeat and feed_patch.');
    buffer += decoder.decode(value, { stream: true });
    assert.ok(buffer.length < 4 * 1024 * 1024, 'SSE frame exceeds the smoke check limit.');
    for (let boundary; (boundary = buffer.indexOf('\n\n')) !== -1;) {
      const frame = buffer.slice(0, boundary);
      buffer = buffer.slice(boundary + 2);
      const match = /^id: (\d+)\nevent: ([a-z_]+)\ndata: (.+)$/u.exec(frame);
      assert.ok(match, 'Expected one complete v1 SSE frame.');
      const id = Number(match[1]);
      assert.ok(Number.isSafeInteger(id) && id > previousID, 'SSE IDs must increase within the connection.');
      previousID = id;
      if (match[2] !== 'heartbeat' && match[2] !== 'feed_patch') continue;
      assert.equal(JSON.parse(match[3]).hostId === health.hostId, true, 'SSE host differs from health.');
      seen.add(match[2]);
    }
  }
} finally {
  await reader.cancel();
}
console.log('PASS health, hosts, feed, task detail, and live SSE (heartbeat and feed_patch)');
