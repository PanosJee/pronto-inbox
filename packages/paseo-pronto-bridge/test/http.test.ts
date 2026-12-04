import { mkdtemp, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { createDeviceStore } from '../server/device-store.js';
import { createBridgeHttp, HttpError, type HttpOptions } from '../server/http.js';
import type { Feed, Paseo } from '../server/projector.js';
import { createTaskCreation } from '../server/task-creation.js';

const generatedAt = '2026-12-04T10:00:00Z';
const hostId = 'host-test';
const feed: Feed = { hostId, generatedAt, counts: { waiting: 0, running: 0, review: 0, done: 0, archived: 0 },
  lanes: { waiting: [], running: [], review: [], done: [] }, pendingPermissions: [] };
const cleanup: (() => Promise<unknown>)[] = [];
afterEach(async () => { for (const step of cleanup.splice(0).reverse()) await step(); });

async function open(overrides: Partial<HttpOptions> = {}) {
  const bridge = createBridgeHttp({ port: 0, servePort: 6789, hostId, tailnetDnsName: () => 'host.test.ts.net',
    health: () => ({ version: 1, hostId, hostname: 'host', tailnetDnsName: 'host.test.ts.net', paseoVersion: '0.19.1', ok: true, serverTime: generatedAt }),
    hosts: () => ({ selfHost: {}, discoveredHosts: [] }), feed: () => feed, detail: async (id) => ({ id }),
    taskCreation: createTaskCreation(() => { throw new Error('SDK unexpectedly used by this test'); }),
    action: async () => {}, permission: async () => {}, registerDevice: async (device) => device, heartbeatMs: 40, ...overrides,
  });
  const port = await bridge.listen();
  cleanup.push(() => bridge.close());
  return { bridge, base: `http://127.0.0.1:${port}`, port };
}

async function readStream(url: string) {
  const connected = await fetch(url, { signal: AbortSignal.timeout(2000) });
  expect(connected.headers.get('content-type')).toContain('text/event-stream');
  const reader = connected.body!.getReader();
  const decode = new TextDecoder();
  let pending = '';
  return {
    reader,
    async next() {
      while (!pending.includes('\n\n')) {
        const result = await reader.read();
        if (result.done) throw new Error('Expected complete SSE frame');
        pending += decode.decode(result.value, { stream: true });
      }
      const end = pending.indexOf('\n\n');
      const frame = pending.slice(0, end);
      pending = pending.slice(end + 2);
      const match = /^id: (\d+)\nevent: ([a-z_]+)\ndata: (.+)$/.exec(frame);
      if (!match) throw new Error(`Invalid SSE field boundaries: ${frame}`);
      return { id: Number(match[1]), event: match[2], data: JSON.parse(match[3]!) };
    },
  };
}

it('streams separate SSE fields over real TCP, preserves multiline JSON and keeps IDs monotonic across reconnects', async () => {
  vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval'] });
  try {
    const { base, bridge } = await open();
    const stream = await readStream(`${base}/v1/events`);
    expect(await stream.next()).toMatchObject({ id: 1, event: 'heartbeat', data: { hostId } });
    expect(await stream.next()).toEqual({ id: 2, event: 'feed_patch', data: feed });
    const payload = { id: 'perm', agentId: 'task', hostId, requestedAt: generatedAt, kind: 'diff' as const,
      summary: 'Edit', diff: '--- a/file\n+++ b/file\n-old\n+new' };
    vi.advanceTimersByTime(40);
    bridge.publish('permission_requested', payload);
    expect(await stream.next()).toMatchObject({ id: 3, event: 'heartbeat', data: { hostId } });
    expect(await stream.next()).toEqual({ id: 4, event: 'permission_requested', data: payload });
    await stream.reader.cancel();
    const next = await readStream(`${base}/v1/events`);
    expect((await next.next()).id).toBeGreaterThan(4);
    await next.next();
    await bridge.close();
    expect((await next.reader.read()).done).toBe(true);
    await expect(fetch(`${base}/v1/health`)).rejects.toThrow();
  } finally {
    vi.useRealTimers();
  }
});

it('enforces every route when allowlisted and rejects unexpected host authority and browser origins', async () => {
  const { base, port } = await open({ allowedTailnetLogins: ['alice@example.test'] });
  const url = `${base}/v1/health`;
  expect((await fetch(url)).status).toBe(403);
  expect((await fetch(url, { headers: { 'Tailscale-User-Login': 'bob@example.test' } })).status).toBe(403);
  expect((await fetch(url, { headers: { 'Tailscale-User-Login': 'alice@example.test', Origin: 'https://other.example.test' } })).status).toBe(403);
  async function proxy(host: string, logins: string[]) {
    return new Promise<number | undefined>((done, reject) => {
      const req = request({ host: '127.0.0.1', port, path: '/v1/health', headers: { Host: host, 'Tailscale-User-Login': logins } },
        (res) => { res.resume(); done(res.statusCode); });
      req.on('error', reject).end();
    });
  }
  expect(await proxy('host.test.ts.net:6789', ['alice@example.test'])).toBe(200);
  expect(await proxy('host.test.ts.net:6789', ['alice@example.test', 'bob@example.test'])).toBe(403);
  expect(await proxy('other.test.ts.net:6789', ['alice@example.test'])).toBe(403);
  const denyAll = await open({ allowedTailnetLogins: [] });
  expect((await fetch(`${denyAll.base}/v1/events`, { headers: { 'Tailscale-User-Login': 'alice@example.test' } })).status).toBe(403);
});

it('rejects publicly forwarded Funnel traffic even without an identity allowlist', async () => {
  const { base } = await open();
  const url = `${base}/v1/feed`;
  expect((await fetch(url)).status).toBe(200);
  const publicRequest = await fetch(url, { headers: { 'Tailscale-Funnel-Request': '?1' } });
  expect(publicRequest.status).toBe(403);
  expect(await publicRequest.json()).toMatchObject({ error: 'forbidden' });
});

it('validates exact mutation requests and maps resolved permission to the contract error', async () => {
  const action = vi.fn(async () => {});
  const permission = vi.fn(async () => { throw new HttpError(409, 'permission_already_resolved', 'Already resolved'); });
  const { base } = await open({ action, permission });
  const post = (path: string, body: unknown) => fetch(`${base}${path}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  expect((await post('/v1/tasks/task/action', { action: 'archive', text: 'extra' })).status).toBe(400);
  expect((await post('/v1/tasks/%2F/action', { action: 'stop' })).status).toBe(400);
  expect(action).not.toHaveBeenCalled();
  expect(await (await post('/v1/tasks/task/action', { action: 'archive' })).json()).toEqual({ ok: true });
  expect(action).toHaveBeenCalledWith('task', { action: 'archive' });
  expect((await post('/v1/tasks/task/action', { action: 'reply', text: 'x'.repeat(65_536) })).status).toBe(413);
  const raced = await post('/v1/permissions/perm/respond', { agentId: 'task', behavior: 'deny' });
  expect(raced.status).toBe(409);
  expect(await raced.json()).toEqual({ error: 'permission_already_resolved', message: 'Already resolved' });
});

it('serializes device writes, merges token updates, reloads from disk and invokes the hook only after persistence', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'pronto-devices-'));
  cleanup.push(() => rm(directory, { recursive: true, force: true }));
  const file = join(directory, 'private', 'devices.json');
  const store = createDeviceStore(file);
  const common = { bundleId: 'app.pronto.client', environment: 'sandbox' as const };
  await Promise.all([
    store.register({ ...common, deviceId: 'a', alertToken: 'ab' }),
    store.register({ ...common, deviceId: 'b', alertToken: 'cd' }),
    store.register({ ...common, deviceId: 'a', liveActivityStartToken: 'ef' }),
  ]);
  expect(await readdir(join(directory, 'private'))).toEqual(['devices.json']);
  expect((await stat(file)).mode & 0o777).toBe(0o600);
  const next = createDeviceStore(file);
  const forward = vi.fn(async () => expect(JSON.parse(await readFile(file, 'utf8'))).toEqual([
    { ...common, deviceId: 'a', alertToken: 'ab', liveActivityStartToken: 'ef', activityTokens: { 'host/task': '12' } },
    { ...common, deviceId: 'b', alertToken: 'cd' },
  ]));
  const { base } = await open({ registerDevice: next.register, forwardDeviceRegistration: async () => { await forward(); } });
  const submit = (body: unknown) => fetch(`${base}/v1/devices`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  expect((await submit({ ...common, deviceId: 'a', activityTokens: { 'host/task': '12' } })).status).toBe(200);
  expect(forward).toHaveBeenCalledTimes(1);
  await writeFile(file, 'not JSON');
  expect((await submit({ ...common, deviceId: 'b', alertToken: '30' })).status).toBe(500);
  expect(await readFile(file, 'utf8')).toBe('not JSON');
  expect(forward).toHaveBeenCalledTimes(1);
});

const taskFixture = (name: string) => readFile(new URL(`../../../contracts/fixtures/${name}.json`, import.meta.url), 'utf8');
type Workspace = Awaited<ReturnType<Paseo['workspaces']['list']>>['entries'][number];
type CreateOptions = Parameters<ReturnType<Paseo['workspaces']['ref']>['agents']['create']>[0];
type Catalog = Awaited<ReturnType<Paseo['providers']['waitForReady']>>['entries'];
const release = {
  id: 'workspace+team&blue', name: 'storefront', title: 'Release', projectDisplayName: 'Original project',
  projectCustomName: 'Storefront', workspaceDirectory: '/private/release', projectRootPath: '/private/root',
  metadata: { secret: 'private-workspace-metadata' }, archivingAt: null, status: 'done',
} satisfies Partial<Workspace>;
const catalog: Catalog = [
  { provider: 'opencode', enabled: true, status: 'ready', models: [
    { provider: 'opencode', id: 'openai/gpt-5.5', label: 'GPT-5.5', metadata: { internal: 'private-model-meta' } },
    { provider: 'opencode', id: 'hidden', label: 'Hidden', isSelectable: false },
  ] },
  { provider: 'codex', enabled: true, status: 'ready', models: [{ provider: 'codex', id: 'gpt-5.4', label: 'GPT-5.4', isDefault: true }] },
  { provider: 'no-model', enabled: true, status: 'ready' },
  { provider: 'disabled', enabled: false, status: 'ready', models: [{ provider: 'disabled', id: 'default', label: 'Disabled' }] },
  { provider: 'broken', enabled: true, status: 'error', models: [{ provider: 'broken', id: 'default', label: 'Broken' }] },
];

function taskSDK() {
  const list = vi.fn(async (options?: Parameters<Paseo['workspaces']['list']>[0]) => {
    const rows = [release, { ...release, id: 'archiving', archivingAt: generatedAt },
      { ...release, id: 'background', background: true }, { ...release, id: 'internal', internal: true },
      { id: 'workspace-notes', name: 'Notes', workspaceDirectory: '/private/notes' }];
    const filtered = rows.filter((row) => row.id.startsWith(options?.filter?.idPrefix ?? ''));
    return options?.page?.cursor === 'next'
      ? { entries: filtered.slice(1), pageInfo: { nextCursor: null } }
      : { entries: filtered.slice(0, 1), pageInfo: { nextCursor: filtered.length > 1 ? 'next' : null } };
  });
  const waitForReady = vi.fn(async ({ cwd }: { cwd?: string }) => ({ entries: cwd === release.workspaceDirectory ? catalog : [] }));
  const started = new Map<string, { fingerprint: string; id: string }>();
  const create = vi.fn(async (options: CreateOptions) => {
    const key = options.idempotencyKey;
    if (!key) throw new Error('Expected SDK idempotency key');
    const fingerprint = JSON.stringify(options);
    const previous = started.get(key);
    if (previous) {
      if (previous.fingerprint !== fingerprint) throw new Error('agent_request_key_conflict');
      return { id: previous.id };
    }
    const id = started.size ? `task-release-review-${started.size}` : 'task-release-review';
    started.set(key, { fingerprint, id });
    return { id };
  });
  const ref = vi.fn((_workspace: Workspace) => ({ agents: { create } }));
  // Only public SDK methods used by task creation; no daemon connection in tests.
  const sdk = { workspaces: { list, ref }, providers: { waitForReady } } as unknown as Paseo;
  return { taskCreation: createTaskCreation(() => sdk), list, waitForReady, ref, create, started };
}

function postTask(base: string, body: unknown, headers: HeadersInit = {}) {
  const requestHeaders = new Headers(headers);
  requestHeaders.set('Content-Type', 'application/json');
  return fetch(`${base}/v1/tasks`, { method: 'POST', headers: requestHeaders, body: JSON.stringify(body) });
}

it('serves the v1 fixtures over TCP and scopes discovery to the selected registered checkout', async () => {
  const sdk = taskSDK();
  const { base } = await open({ taskCreation: sdk.taskCreation });
  const route = `${base}/v1/task-creation`;
  const unselected = await fetch(route);
  expect(unselected.status).toBe(200);
  expect(await unselected.json()).toEqual(JSON.parse(await taskFixture('task-creation-workspaces')));
  expect(sdk.waitForReady).not.toHaveBeenCalled();
  const selected = await fetch(`${route}?workspaceId=${encodeURIComponent(release.id)}`);
  expect(selected.status).toBe(200);
  expect(await selected.json()).toEqual(JSON.parse(await taskFixture('task-creation-models')));
  expect(sdk.waitForReady).toHaveBeenLastCalledWith({ cwd: release.workspaceDirectory, timeoutMs: 4000 });
  const other = await fetch(`${route}?workspaceId=workspace-notes`);
  expect(await other.json()).toMatchObject({ models: [] });
  expect(sdk.waitForReady).toHaveBeenLastCalledWith({ cwd: '/private/notes', timeoutMs: 4000 });
});

it('launches one agent for concurrent retries with the same UUID and rejects a conflicting reuse', async () => {
  const sdk = taskSDK();
  const { base } = await open({ taskCreation: sdk.taskCreation });
  const request = JSON.parse(await taskFixture('create-task-request'));
  const responses = await Promise.all([
    postTask(base, request),
    postTask(base, { ...request, requestId: request.requestId.toUpperCase() }),
  ]);
  for (const response of responses) {
    expect(response.status).toBe(201);
    expect(await response.json()).toEqual(JSON.parse(await taskFixture('create-task-result')));
  }
  expect(sdk.started.size).toBe(1);
  expect(sdk.ref).toHaveBeenCalledWith(release);
  expect(sdk.create).toHaveBeenCalledWith({
    config: { provider: request.provider }, prompt: request.prompt, idempotencyKey: request.requestId,
  });
  const conflict = await postTask(base, { ...request, prompt: 'Different task' });
  expect(conflict.status).toBe(409);
  expect(await conflict.json()).toMatchObject({ error: 'request_id_conflict' });
});

it('rejects unknown, archived and hidden workspaces, stale models, overrides and oversized requests', async () => {
  const sdk = taskSDK();
  const { base } = await open({ taskCreation: sdk.taskCreation });
  const request = JSON.parse(await taskFixture('create-task-request'));
  const route = `${base}/v1/task-creation`;
  for (const workspaceId of ['archived', 'archiving', 'background', 'internal', '/private/release', `${release.id.slice(0, -1)}`]) {
    const discovered = await fetch(`${route}?workspaceId=${encodeURIComponent(workspaceId)}`);
    expect(discovered.status).toBe(404);
    const created = await postTask(base, { ...request, workspaceId });
    expect(created.status).toBe(404);
  }
  expect(sdk.waitForReady).not.toHaveBeenCalled();
  expect((await fetch(`${route}?workspaceId=one&workspaceId=two`)).status).toBe(400);
  expect((await postTask(base, { ...request, workspaceId: 'workspace-notes' })).status).toBe(400);
  expect((await postTask(base, { ...request, provider: 'opencode/hidden' })).status).toBe(400);
  sdk.waitForReady.mockResolvedValueOnce({ entries: [] });
  const stale = await postTask(base, request);
  expect(stale.status).toBe(400);
  expect(await stale.json()).toMatchObject({ error: 'invalid_model' });
  expect((await postTask(base, { ...request, env: { injected: 'override' } })).status).toBe(400);
  expect((await postTask(base, { ...request, prompt: ' \n ' })).status).toBe(400);
  expect((await postTask(base, { ...request, requestId: 'not-a-uuid' })).status).toBe(400);
  expect((await postTask(base, { ...request, requestId: `${request.requestId}\n` })).status).toBe(400);
  expect((await postTask(base, { ...request, prompt: 'x'.repeat(65_536) })).status).toBe(413);
  expect(sdk.create).not.toHaveBeenCalled();
});

it('guards New Task routes and returns redacted SDK failures without logging or forwarding the prompt', async () => {
  const sdk = taskSDK();
  const { base } = await open({ taskCreation: sdk.taskCreation, allowedTailnetLogins: ['alice@example.test'] });
  const request = JSON.parse(await taskFixture('create-task-request'));
  const auth = { 'Tailscale-User-Login': 'alice@example.test' };
  expect((await fetch(`${base}/v1/task-creation`)).status).toBe(403);
  expect((await postTask(base, request, { ...auth, 'Tailscale-Funnel-Request': '?1' })).status).toBe(403);
  expect(sdk.list).not.toHaveBeenCalled();
  const log = vi.spyOn(console, 'log').mockImplementation(() => {});
  const error = vi.spyOn(console, 'error').mockImplementation(() => {});
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
  const clientFetch = globalThis.fetch;
  const outgoing = vi.spyOn(globalThis, 'fetch').mockRejectedValue(new Error('Unexpected forwarding'));
  try {
    const submit = () => clientFetch(`${base}/v1/tasks`, { method: 'POST',
      headers: { ...auth, 'Content-Type': 'application/json' }, body: JSON.stringify(request) });
    const created = await submit();
    expect(created.status).toBe(201);
    expect(await created.json()).toEqual(JSON.parse(await taskFixture('create-task-result')));
    sdk.create.mockRejectedValueOnce(new Error(request.prompt));
    const response = await submit();
    expect(response.status).toBe(502);
    expect(await response.json()).toEqual({ error: 'task_creation_failed', message: 'Paseo could not create the task.' });
    expect(log).not.toHaveBeenCalled();
    expect(warn).not.toHaveBeenCalled();
    expect(error).not.toHaveBeenCalled();
    expect(outgoing).not.toHaveBeenCalled();
  } finally {
    for (const spy of [log, warn, error, outgoing]) spy.mockRestore();
  }
});

it('distinguishes SDK outage from bad input when listing or creating', async () => {
  const sdk = taskSDK();
  const { base } = await open({ taskCreation: sdk.taskCreation });
  const request = JSON.parse(await taskFixture('create-task-request'));
  const offline = Object.assign(new Error('sensitive upstream context'), { code: 'DAEMON_CONNECTION_LOST' });
  sdk.list.mockRejectedValueOnce(offline);
  sdk.waitForReady.mockRejectedValueOnce(offline);
  sdk.create.mockRejectedValueOnce(offline);
  const route = `${base}/v1/task-creation`;
  for (const response of [await fetch(route), await fetch(`${route}?workspaceId=${encodeURIComponent(release.id)}`), await postTask(base, request)]) {
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: 'paseo_offline', message: 'Pronto cannot reach the local Paseo SDK.' });
  }
});
