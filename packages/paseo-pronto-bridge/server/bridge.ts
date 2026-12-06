import { createHash } from 'node:crypto';
import { hostname, homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { execCommand, type PluginServerContext } from '@getpaseo/plugin/server';
import type { z } from 'zod';
import { attachBridge, bridgeSettings } from '../shared/settings.js';
import { idPattern, type DeviceRegistration } from '../shared/wire.js';
import { applyAction, createLocalStop, freshAgent, respond } from './actions.js';
import { createDeviceStore } from './device-store.js';
import { createDiscovery, type Host } from './discovery.js';
import { createGitStatus } from './git.js';
import { createBridgeHttp, HttpError } from './http.js';
import { createMediaRegistry } from './media.js';
import { createProjector, parentKey, projectDetail, projectPermission, type Paseo } from './projector.js';
import type { PushDispatcher, PushTelemetry } from './push-dispatcher.js';
import { createTaskCreation } from './task-creation.js';

type Settings = z.output<typeof bridgeSettings.schema>;
type Composition = {
  forwardDeviceRegistration?(config: Settings, device: DeviceRegistration): Promise<void>;
  createPushDispatcher?(hostId: string, options?: { telemetry?: (taskId: string) => PushTelemetry | undefined }): PushDispatcher;
};

export function contribute(server: PluginServerContext, composition: Composition = {}) {
  const settings = server.registerSettings(bridgeSettings);
  const home = resolve(process.env.PASEO_HOME || join(homedir(), '.paseo'));
  const hostId = `pronto-${createHash('sha256').update(hostname()).update('\0').update(home).digest('hex')}`;
  const latestPlans = new Map<string, { completed: number; total: number; label?: string }>();
  const projector = createProjector({ hostId, changed: (feed) => http?.publish('feed_patch', feed),
    failed: () => console.error('Pronto: a Paseo directory observation failed.') });
  const push = composition.createPushDispatcher?.(hostId, {
    telemetry(taskId) {
      if (!projector.hasFeed()) return undefined;
      const summary = projector.current().nodes.get(taskId)?.summary;
      if (!summary) return undefined;
      const activeSubtasks = summary.subtaskCounts.running + summary.subtaskCounts.waiting;
      const plan = latestPlans.get(taskId);
      return {
        isSubagentReadOnly: summary.isSubagentReadOnly,
        contextUsageRatio: summary.contextUsageRatio,
        model: summary.model,
        branch: summary.workspaceName,
        linesAdded: summary.linesAdded,
        linesRemoved: summary.linesRemoved,
        activeSubtasks: activeSubtasks > 0 ? activeSubtasks : undefined,
        planCompleted: plan?.completed,
        planTotal: plan?.total,
        planLabel: plan?.label,
      };
    },
  });
  const forwardDeviceRegistration = composition.forwardDeviceRegistration ?? push?.forwardDeviceRegistration;
  const store = createDeviceStore(join(home, 'pronto-bridge', 'devices.json'));
  const git = createGitStatus();
  const stop = createLocalStop(home);
  const media = createMediaRegistry();
  const abort = new AbortController();
  let paseoVersion = 'unknown';
  void execCommand('paseo', ['--version'], { timeout: 2500, maxBuffer: 4096, signal: abort.signal }).then(({ stdout }) => {
    const version = stdout.trim();
    if (/^\d+\.\d+\.\d+(?:[-+][\w.-]+)?$/.test(version)) paseoVersion = version;
  }, () => undefined);
  let http: ReturnType<typeof createBridgeHttp> | undefined;
  let discovery: ReturnType<typeof createDiscovery> | undefined;
  let eventId = 0;
  let pushSeeded = false;
  const unavailable = () => new HttpError(503, 'paseo_unavailable', 'Pronto has not attached to the local Paseo SDK yet.');
  const taskCreation = createTaskCreation(() => {
    const paseo = projector.sdk();
    if (!paseo) throw unavailable();
    return paseo;
  });
  const feed = () => {
    if (!projector.hasFeed()) throw unavailable();
    return projector.current().feed;
  };
  const localAgent = (id: string) => {
    const paseo = projector.sdk();
    if (!paseo) throw unavailable();
    const state = projector.current();
    if (!state.nodes.has(id)) throw new HttpError(404, 'task_not_found', 'Task not found on this host.');
    return { state, agent: paseo.agents.ref(id) };
  };
  const attach = async (paseo: Paseo) => {
    await projector.attach(paseo);
    if (!push || pushSeeded || !projector.hasFeed()) return;
    pushSeeded = true;
    push.seed((function* () {
      for (const { agent } of projector.current().entries.values()) yield agent;
    })());
  };
  const attachFromHook = (paseo: Paseo) => { void attach(paseo).catch(() => console.error('Pronto: failed to attach to the Paseo SDK.')); };
  server.handle(attachBridge, async (_input, { paseo }) => { await attach(paseo); return { ok: true as const }; });
  function noteAgent(agent: { id: string; parentAgentId: string | null }) {
    projector.parent(agent.id, agent.parentAgentId);
  }
  const remove = [
    server.addHook('agent.create.after', async ({ agent }, { paseo }) => {
      attachFromHook(paseo);
      if (agent.background) return;
      noteAgent(agent);
      if (agent.parentAgentId && agent.metadata[parentKey] !== agent.parentAgentId) {
        await paseo.agents.ref(agent.id).setMetadata({ [parentKey]: agent.parentAgentId });
      }
    }),
    server.addHook('workspace.create.after', async (_event, { paseo }) => { attachFromHook(paseo); }),
    server.addHook('agent.close.after', async (event, { paseo }) => {
      attachFromHook(paseo);
      push?.close(event);
      latestPlans.delete(event.agent.id);
    }),
    server.addHook('agent.archive.after', async (event, { paseo }) => {
      attachFromHook(paseo);
      push?.close(event);
      latestPlans.delete(event.agent.id);
    }),
    server.addHook('agent.turn.before', async (event, { paseo }) => {
      const { agent } = event;
      attachFromHook(paseo);
      if (agent.background || !idPattern.test(agent.id)) return;
      noteAgent(agent);
      const turnStartedAt = push ? push.start(event) : new Date().toISOString();
      if (!turnStartedAt) return;
      projector.turn(agent.id, { startedAt: turnStartedAt });
      http?.publish('turn_started', { hostId, taskId: agent.id, turnStartedAt });
    }),
    server.addHook('agent.turn.after', async (event, { paseo }) => {
      const { agent, outcome } = event;
      attachFromHook(paseo);
      if (agent.background || !idPattern.test(agent.id)) return;
      if (push && !push.finish(event)) return;
      noteAgent(agent);
      const turnEndedAt = new Date().toISOString();
      projector.turn(agent.id, { startedAt: projector.startedAt(agent.id), endedAt: turnEndedAt, outcome: outcome.kind });
      http?.publish('turn_finished', { hostId, taskId: agent.id, turnEndedAt, outcome: outcome.kind });
    }),
    server.addHook('agent.permission.before', async (event, { paseo }) => {
      const { agent, request } = event;
      attachFromHook(paseo);
      push?.permissionRequested(event);
      if (agent.background || !idPattern.test(agent.id) || !idPattern.test(request.id)) return;
      noteAgent(agent);
      http?.publish('permission_requested', projectPermission(hostId, agent.id, request, new Date().toISOString()));
    }),
    server.addHook('agent.permission.after', async (event, { paseo }) => {
      const { agent, requestId } = event;
      attachFromHook(paseo);
      push?.permissionResolved(event);
      if (agent.background || !idPattern.test(agent.id) || !idPattern.test(requestId)) return;
      http?.publish('permission_resolved', { hostId, agentId: agent.id, permissionId: requestId });
    }),
  ];
  async function closeHttp() {
    const old = http;
    http = undefined;
    discovery?.stop();
    discovery = undefined;
    await old?.close();
  }
  let pending = Promise.resolve();
  let currentRevision: string | undefined;
  function configure(state: Awaited<ReturnType<typeof settings.read>>) {
    if (abort.signal.aborted || currentRevision === state.revision) return;
    currentRevision = state.revision;
    push?.configure(state.status === 'ready' ? state.values : undefined);
    pending = pending.then(async () => {
      if (abort.signal.aborted || currentRevision !== state.revision) return;
      await closeHttp();
      if (abort.signal.aborted || currentRevision !== state.revision) return;
      if (state.status !== 'ready') { console.error('Pronto: invalid settings; bridge is disabled.'); return; }
      const config = state.values;
      const peers = createDiscovery({ port: config.tailscaleServePort, onChange: (host) => http?.publish('host_changed', host) });
      const self = () => {
        const node = peers.snapshot().self;
        return { hostname: node?.hostname ?? hostname(), dnsName: node?.dnsName ?? 'localhost', online: node?.online ?? false };
      };
      function selfHost(): Host {
        const local = self();
        const counts = projector.hasFeed() ? projector.current().feed.counts : undefined;
        return { hostId, ...local, baseUrl: local.dnsName === 'localhost' ? `http://127.0.0.1:${config.bindPort}` : `https://${local.dnsName}:${config.tailscaleServePort}`,
          bridgeReachable: true, paseoVersion, waitingCount: counts?.waiting ?? 0, runningCount: counts?.running ?? 0, reviewCount: counts?.review ?? 0 };
      }
      const bridge = createBridgeHttp({
        port: config.bindPort, servePort: config.tailscaleServePort, hostId,
        nextEventId: () => ++eventId,
        allowedTailnetLogins: config.allowedTailnetLogins, tailnetDnsName: () => peers.snapshot().self?.dnsName,
        health: () => { const local = self(); return { version: 1, hostId, hostname: local.hostname, tailnetDnsName: local.dnsName,
          paseoVersion, ok: true, serverTime: new Date().toISOString() }; },
        hosts: () => ({ selfHost: selfHost(), discoveredHosts: peers.snapshot().peers.filter((peer) => peer.hostId !== hostId) }),
        feed,
        taskCreation,
        async detail(id) {
          const { state, agent } = localAgent(id);
          const snapshot = state.entries.get(id)?.agent;
          const result = await projectDetail(agent, state, projector.workspace(snapshot?.workspaceId), git, media);
          if (result?.planSummary) latestPlans.set(id, result.planSummary);
          else latestPlans.delete(id);
          return result;
        },
        async media(taskId, mediaId) {
          if (!media.hasTask(taskId)) {
            const { state, agent } = localAgent(taskId);
            const snapshot = state.entries.get(taskId)?.agent;
            await projectDetail(agent, state, projector.workspace(snapshot?.workspaceId), git, media);
          }
          return media.readTaskMedia(taskId, mediaId);
        },
        async action(id, action) {
          const { state, agent } = localAgent(id);
          const snapshot = await freshAgent(agent);
          const active = Boolean(state.nodes.get(id)?.summary.subtaskCounts.running || state.nodes.get(id)?.summary.subtaskCounts.waiting);
          await applyAction(agent, snapshot, action, active, stop);
        },
        async permission(id, response) {
          const { agent } = localAgent(response.agentId);
          await respond(agent, await freshAgent(agent), id, response);
        },
        registerDevice: store.register,
        forwardDeviceRegistration: config.apnsWorkerUrl && forwardDeviceRegistration
          ? forwardDeviceRegistration.bind(undefined, config)
          : undefined,
      });
      await bridge.listen();
      if (abort.signal.aborted || currentRevision !== state.revision) { await bridge.close(); return; }
      discovery = peers;
      http = bridge;
      peers.start();
    }).catch(() => console.error('Pronto: could not start the loopback bridge.'));
  }
  remove.push(settings.subscribe(configure));
  void settings.read().then((state) => { if (currentRevision === undefined) configure(state); }, () => console.error('Pronto: could not read bridge settings.'));
  return async () => {
    abort.abort();
    push?.stop();
    for (const cleanup of remove.reverse()) await cleanup();
    await pending;
    await closeHttp();
    await Promise.all([projector.stop(), store.drain()]);
  };
}
