import { createServer } from 'node:net';
import type { PluginHandlerContext, PluginServerContext, PluginSettingsState } from '@getpaseo/plugin/server';
import { afterEach, expect, it, vi } from 'vitest';
import activate from '../index.server.js';
import { bridgeSettings } from '../shared/settings.js';

vi.mock('@getpaseo/plugin/server', async (importOriginal) => ({
  ...await importOriginal<typeof import('@getpaseo/plugin/server')>(),
  execCommand: async (command: string) => {
    if (command === 'paseo') return { stdout: '0.19.1', stderr: '' };
    if (command === 'tailscale') return { stdout: '{}', stderr: '' };
    throw new Error('Unplanned subprocess');
  },
}));
afterEach(() => vi.unstubAllEnvs());

async function freePort() {
  const server = createServer();
  await new Promise<void>((ready) => server.listen(0, '127.0.0.1', ready));
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('Expected TCP address');
  await new Promise<void>((done) => server.close(() => done()));
  return address.port;
}

it('starts health before SDK access, attaches on the authenticated RPC, then unbinds and releases on unload', async () => {
  const port = await freePort();
  const base = `http://127.0.0.1:${port}`;
  type State = PluginSettingsState<typeof bridgeSettings.schema>;
  let notify: ((state: State) => void) | undefined;
  let attach: ((input: Record<string, never>, context: PluginHandlerContext) => Promise<{ ok: true }>) | undefined;
  const removeHook = vi.fn(), stopWatchingSettings = vi.fn(), release = vi.fn(async () => {}), unsubscribe = vi.fn();
  const callbacks = { registerSettings: () => ({
    read: async (): Promise<State> => ({ status: 'ready', revision: '1', values: bridgeSettings.schema.parse({ bindPort: port }) }),
    subscribe: (listener: (state: State) => void) => { notify = listener; return stopWatchingSettings; },
  }), handle: (_contract: unknown, handler: typeof attach) => { attach = handler; }, addHook: () => removeHook };
  // The fake covers the registration surface used by the entry; no live daemon is involved.
  const close = activate(callbacks as unknown as PluginServerContext);
  try {
    await vi.waitFor(async () => expect((await fetch(`${base}/v1/health`)).ok).toBe(true));
    const cold = await fetch(`${base}/v1/feed`);
    expect(cold.status).toBe(503);
    expect(await cold.json()).toMatchObject({ error: 'paseo_unavailable' });
    const coldCreation = await fetch(`${base}/v1/task-creation`);
    expect(coldCreation.status).toBe(503);
    expect(await coldCreation.json()).toMatchObject({ error: 'paseo_unavailable' });
    const list = async (options?: { subscribe?: unknown }) => ({ entries: [], pageInfo: { nextCursor: null }, subscription: options?.subscribe && { release,
      subscribe(observer: { snapshot(value: { entries: []; pageInfo: { nextCursor: null } }): void }) {
        observer.snapshot({ entries: [], pageInfo: { nextCursor: null } }); return unsubscribe;
      } } });
    const api = { agents: { list }, workspaces: { list }, projects: { list: async () => ({ projects: [] }), subscribe: () => unsubscribe } };
    expect(await attach?.({}, { paseo: api as unknown as PluginHandlerContext['paseo'] })).toEqual({ ok: true });
    const warm = await fetch(`${base}/v1/feed`);
    expect(warm.status).toBe(200);
    expect(await warm.json()).toMatchObject({ counts: { waiting: 0, running: 0, review: 0, done: 0, archived: 0 } });
    const warmCreation = await fetch(`${base}/v1/task-creation`);
    expect(warmCreation.status).toBe(200);
    expect(await warmCreation.json()).toEqual({ workspaces: [], models: [] });
    notify?.({ status: 'ready', revision: '2', values: bridgeSettings.schema.parse({ bindPort: port, allowedTailnetLogins: [] }) });
    await vi.waitFor(async () => expect((await fetch(`${base}/v1/health`)).status).toBe(403));
  } finally {
    await close();
  }
  await expect(fetch(`${base}/v1/health`)).rejects.toThrow();
  expect(release).toHaveBeenCalledTimes(2);
  expect(unsubscribe).toHaveBeenCalledTimes(3);
  expect(removeHook).toHaveBeenCalled();
  expect(stopWatchingSettings).toHaveBeenCalledTimes(1);
});
