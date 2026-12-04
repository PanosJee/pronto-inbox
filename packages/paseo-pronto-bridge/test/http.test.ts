import { mkdtemp, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { createDeviceStore } from '../server/device-store.js';
import { createBridgeHttp, HttpError, type HttpOptions } from '../server/http.js';
import type { Feed } from '../server/projector.js';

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
  const { base, bridge } = await open();
  const stream = await readStream(`${base}/v1/events`);
  expect(await stream.next()).toMatchObject({ id: 1, event: 'heartbeat', data: { hostId } });
  expect(await stream.next()).toEqual({ id: 2, event: 'feed_patch', data: feed });
  const payload = { id: 'perm', agentId: 'task', hostId, requestedAt: generatedAt, kind: 'diff' as const,
    summary: 'Edit', diff: '--- a/file\n+++ b/file\n-old\n+new' };
  bridge.publish('permission_requested', payload);
  expect(await stream.next()).toEqual({ id: 3, event: 'permission_requested', data: payload });
  expect(await stream.next()).toMatchObject({ id: 4, event: 'heartbeat', data: { hostId } });
  await stream.reader.cancel();
  const next = await readStream(`${base}/v1/events`);
  expect((await next.next()).id).toBeGreaterThan(4);
  await next.next();
  await bridge.close();
  expect((await next.reader.read()).done).toBe(true);
  await expect(fetch(`${base}/v1/health`)).rejects.toThrow();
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
