import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';

// A deterministic UI test host. It cannot reach Paseo, Tailscale, the Worker or APNs.
const port = Number(process.argv[2] ?? 16789);
if (!Number.isInteger(port) || (port !== 0 && (port < 1024 || port > 65535))) {
  throw new Error('Specify a loopback port between 1024 and 65535, or 0 to choose a free port.');
}
const fixtures = new URL('../contracts/fixtures/', import.meta.url);
const fixture = async name => JSON.parse(await readFile(new URL(`${name}.json`, fixtures), 'utf8'));
const [health, hosts, feed, detail] = await Promise.all(['health', 'hosts', 'feed', 'task-detail'].map(fixture));
hosts.discoveredHosts = [];
const now = () => new Date().toISOString();
const turnStartedAt = new Date(Date.now() - 150_000).toISOString();
for (const task of [detail, feed.lanes.waiting[0]]) {
  task.turnStartedAt = turnStartedAt;
  task.waitingSince = turnStartedAt;
  task.topPermission.requestedAt = turnStartedAt;
}
feed.pendingPermissions[0].requestedAt = turnStartedAt;
detail.activity.turnStartedAt = turnStartedAt;
detail.activity.waitingSince = turnStartedAt;
let sequence = 0;
const streams = new Set();
function publish(event, data, clients = streams) {
  const frame = `id: ${++sequence}\nevent: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
  for (const client of clients) client.write(frame);
}
const currentFeed = () => ({ ...feed, generatedAt: now() });
function json(res, value, status = 200) {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' }).end(JSON.stringify(value));
}
const fixtureSummary = {
  status: 'ready',
  headline: 'Updated project notes; waiting for diff approval',
  bullets: [
    'Drafted updated notes in notes.txt (+2 / -1 lines).',
    'Prepared next-step checklist and paused for edit review.',
    'Subtask checks completed with zero errors.',
  ],
  nextStep: 'Approve or deny the notes.txt diff.',
  source: 'local_model',
  provider: 'local-llama',
  model: 'qwen-4b',
  generatedAt: now(),
};

const server = createServer(async (req, res) => {
  const path = req.url?.split('?', 1)[0];
  if (req.method === 'GET') {
    if (path === '/v1/health') return json(res, { ...health, serverTime: now() });
    if (path === '/v1/hosts') return json(res, { ...hosts, selfHost: { ...hosts.selfHost, lastSeenAt: now() } });
    if (path === '/v1/feed') return json(res, currentFeed());
    if (path === `/v1/tasks/${detail.id}`) return json(res, { ...detail, sessionSummary: fixtureSummary });
    if (path === `/v1/tasks/${detail.id}/summary`) return json(res, fixtureSummary);
    if (path === '/v1/events') {
      res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-store' });
      streams.add(res);
      res.once('close', () => streams.delete(res));
      publish('heartbeat', { hostId: health.hostId, serverTime: now() }, [res]);
      publish('feed_patch', currentFeed(), [res]);
      return;
    }
  }
  if (req.method === 'POST' && path === `/v1/permissions/${feed.pendingPermissions[0]?.id}/respond`) {
    let body = '';
    for await (const chunk of req) {
      body += chunk.toString('utf8');
      if (body.length > 4096) return json(res, { error: 'body_too_large', message: 'Fixture body exceeds 4 KiB.' }, 413);
    }
    let response;
    try { response = JSON.parse(body); } catch { /* Invalid fixture request below. */ }
    if (response?.agentId !== detail.id || !['allow', 'deny'].includes(response?.behavior)) {
      return json(res, { error: 'invalid_request', message: 'Expected allow/deny for the fixture task.' }, 400);
    }
    const [permission] = feed.pendingPermissions.splice(0, 1);
    const [task] = feed.lanes.waiting.splice(0, 1);
    delete task.topPermission;
    delete detail.topPermission;
    task.lane = detail.lane = 'running';
    task.status = detail.status = 'running';
    feed.lanes.running.push(task);
    feed.counts.waiting = hosts.selfHost.waitingCount = 0;
    feed.counts.running = hosts.selfHost.runningCount = 1;
    publish('permission_resolved', { hostId: health.hostId, agentId: detail.id, permissionId: permission.id });
    publish('feed_patch', currentFeed());
    return json(res, { ok: true });
  }
  if (req.method === 'POST' && path === `/v1/tasks/${detail.id}/summary`) {
    req.resume();
    return json(res, { ...fixtureSummary, generatedAt: now() });
  }
  if (req.method === 'POST' && path === '/v1/devices') {
    req.resume();
    return json(res, { ok: true });
  }
  json(res, { error: 'not_found', message: 'No matching fixture.' }, 404);
});
const heartbeat = setInterval(() => {
  if (streams.size) publish('heartbeat', { hostId: health.hostId, serverTime: now() });
}, 15_000);
process.once('SIGINT', stop);
process.once('SIGTERM', stop);
function stop() {
  clearInterval(heartbeat);
  for (const response of streams) response.end();
  server.close();
  server.closeAllConnections();
}
server.listen(port, '127.0.0.1', () => {
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  hosts.selfHost.baseUrl = baseUrl;
  console.log(`Fixture host: ${baseUrl}`);
});
