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
import { createBridgeHttp, HttpError, type BridgeHttp } from './http.js';
import { createMediaRegistry } from './media.js';
import { createProjector, parentKey, projectDetail, projectPermission, type Paseo } from './projector.js';
import type { PushDispatcher, PushTelemetry } from './push-dispatcher.js';
import { createSessionSummarizer, defaultSummaryCacheFile, type SummarizableTask } from './summarizer.js';
import { createPaseoAgentRunner } from './summarizer-runners.js';
import { createTaskCreation, listTaskCreationFolders, type TaskCreationModel, type TaskCreationProject, type TaskCreationService } from './task-creation.js';
import { createTernAdapter, mergeFeeds, TERN_PROVIDER_PREFIX, type TernAdapter, type TernAdapterOptions } from './tern.js';

type Settings = z.output<typeof bridgeSettings.schema>;
type Composition = {
  forwardDeviceRegistration?(config: Settings, device: DeviceRegistration): Promise<void>;
  createPushDispatcher?(hostId: string, options?: {
    telemetry?: (taskId: string) => PushTelemetry | undefined;
    hasPendingWork?: (taskId: string) => boolean;
  }): PushDispatcher;
  createTernAdapter?(options: TernAdapterOptions): TernAdapter;
};

export function contribute(server: PluginServerContext, composition: Composition = {}) {
  const settings = server.registerSettings(bridgeSettings);
  const home = resolve(process.env.PASEO_HOME || join(homedir(), '.paseo'));
  const hostId = `pronto-${createHash('sha256').update(hostname()).update('\0').update(home).digest('hex')}`;
  const latestPlans = new Map<string, { completed: number; total: number; label?: string }>();
  const projector = createProjector({ hostId, changed: () => publishFeed(),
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
    hasPendingWork(taskId) {
      if (!projector.hasFeed()) return false;
      const entry = projector.current().entries.get(taskId)?.agent;
      return Boolean((entry?.waitingOn ?? 0) > 0 || entry?.nextTurnPending === true);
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
  let http: BridgeHttp | undefined;
  let discovery: ReturnType<typeof createDiscovery> | undefined;
  let tern: TernAdapter | undefined;
  let eventId = 0;
  let pushSeeded = false;
  const unavailable = () => new HttpError(503, 'paseo_unavailable', 'Pronto has not attached to the local Paseo SDK yet.');
  const paseoTaskCreation = createTaskCreation(() => {
    const paseo = projector.sdk();
    if (!paseo) throw unavailable();
    return paseo;
  });
  const taskCreation: TaskCreationService = {
    async options(target) {
      const paseoReady = projector.sdk() !== undefined;
      const activeTern = tern?.isAvailable() ? tern : undefined;
      if (!paseoReady && !activeTern) throw unavailable();

      const mergeProjects = (primary: TaskCreationProject[], secondary: TaskCreationProject[]) => {
        const byPath = new Map<string, TaskCreationProject>();
        for (const project of primary) byPath.set(project.path, project);
        for (const project of secondary) {
          if (!byPath.has(project.path)) byPath.set(project.path, project);
        }
        return [...byPath.values()].sort(
          (a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }) || a.path.localeCompare(b.path),
        );
      };
      const mergeModels = (primary: TaskCreationModel[], secondary: TaskCreationModel[]) => {
        const seen = new Set(primary.map((m) => m.id));
        const merged = [...primary];
        for (const model of secondary) {
          if (!seen.has(model.id)) {
            seen.add(model.id);
            merged.push(model);
          }
        }
        return merged;
      };

      if (target && 'projectId' in target && activeTern?.isTernProjectId(target.projectId)) {
        const ternResult = await activeTern.taskCreation.options(target);
        const ternFolder = ternResult.projects.find((p) => p.id === target.projectId);
        const paseoResult = paseoReady && ternFolder
          ? await paseoTaskCreation.options({ path: ternFolder.path })
          : paseoReady
            ? await paseoTaskCreation.options()
            : { projects: [], models: [] };
        return {
          projects: mergeProjects(paseoResult.projects, ternResult.projects),
          models: mergeModels(paseoResult.models, ternResult.models),
        };
      }

      const paseoResult = paseoReady ? await paseoTaskCreation.options(target) : { projects: [], models: [] };
      const ternResult = activeTern
        ? await activeTern.taskCreation.options(target && 'path' in target ? target : target ? undefined : undefined)
        : { projects: [], models: [] };

      if (target && 'projectId' in target && activeTern && paseoReady) {
        const ternModels = (await activeTern.taskCreation.options({ path: paseoResult.projects.find((p) => p.id === target.projectId)?.path ?? '' }).catch(() => ({ models: [] }))).models;
        return {
          projects: mergeProjects(paseoResult.projects, ternResult.projects),
          models: mergeModels(paseoResult.models, ternModels),
          ...(paseoResult.folder ? { folder: paseoResult.folder } : {}),
        };
      }

      return {
        projects: mergeProjects(paseoResult.projects, ternResult.projects),
        models: mergeModels(paseoResult.models, ternResult.models),
        ...(paseoResult.folder ? { folder: paseoResult.folder } : ternResult.folder ? { folder: ternResult.folder } : {}),
      };
    },
    async folders(path) {
      if (projector.sdk() === undefined && !tern?.isAvailable()) throw unavailable();
      return listTaskCreationFolders(path);
    },
    async create(request) {
      if (request.provider.startsWith(TERN_PROVIDER_PREFIX)) {
        if (!tern?.isAvailable()) {
          throw new HttpError(400, 'invalid_model', 'Tern is not available on this host.');
        }
        if (request.projectId !== undefined && !tern.isTernProjectId(request.projectId)) {
          const projectPath = await paseoTaskCreation.resolveProjectPath(request.projectId);
          if (!projectPath) throw new HttpError(404, 'project_not_found', 'Project not found on this host.');
          return tern.taskCreation.create({
            path: projectPath,
            provider: request.provider,
            prompt: request.prompt,
            requestId: request.requestId,
          });
        }
        return tern.taskCreation.create(request);
      }
      return paseoTaskCreation.create(request);
    },
  };
  const feed = () => {
    const feeds = [];
    if (projector.hasFeed()) feeds.push(projector.current().feed);
    if (tern?.isAvailable()) feeds.push(tern.feed());
    if (!feeds.length) throw unavailable();
    return feeds.length === 1 ? feeds[0]! : mergeFeeds(hostId, feeds);
  };
  const publishFeed = () => {
    if (!http) return;
    try { http.publish('feed_patch', feed()); }
    catch (error) { if (!(error instanceof HttpError) || error.status !== 503) throw error; }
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
    const oldTern = tern;
    http = undefined;
    tern = undefined;
    discovery?.stop();
    discovery = undefined;
    await Promise.all([old?.close(), oldTern?.stop()]);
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
        let counts: { waiting: number; running: number; review: number } | undefined;
        try { counts = feed().counts; } catch { counts = undefined; }
        return { hostId, ...local, baseUrl: local.dnsName === 'localhost' ? `http://127.0.0.1:${config.bindPort}` : `https://${local.dnsName}:${config.tailscaleServePort}`,
          bridgeReachable: true, paseoVersion, waitingCount: counts?.waiting ?? 0, runningCount: counts?.running ?? 0, reviewCount: counts?.review ?? 0 };
      }
      const summarizer = createSessionSummarizer({
        enabled: config.enableAiSummary,
        stateFile: defaultSummaryCacheFile(join(home, 'pronto-bridge')),
        localUrl: config.localSummaryUrl,
        localModel: config.localSummaryModel,
        agentRunner: createPaseoAgentRunner({
          home,
          getPaseo: () => projector.sdk(),
          getEntries: () => projector.hasFeed() ? projector.current().entries.values() : [],
        }),
      });
      async function loadBaseDetail(id: string): Promise<SummarizableTask | undefined> {
        if (tern?.isTernTaskId(id)) {
          const result = await tern.detail(id);
          if (!result) throw new HttpError(404, 'task_not_found', 'Tern pane not found on this host.');
          return result;
        }
        const { state, agent } = localAgent(id);
        const snapshot = state.entries.get(id)?.agent;
        const result = await projectDetail(agent, state, projector.workspace(snapshot?.workspaceId), git, media);
        if (result?.planSummary) latestPlans.set(id, result.planSummary);
        else latestPlans.delete(id);
        return result;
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
        async detail(id, opts) {
          const result = await loadBaseDetail(id);
          if (!result) return undefined;
          const sessionSummary = await summarizer.summarize(result, { mode: opts?.summaryMode ?? 'async' });
          return sessionSummary ? { ...result, sessionSummary } : result;
        },
        async summary(id, opts) {
          const result = await loadBaseDetail(id);
          if (!result) throw new HttpError(404, 'task_not_found', 'Task not found on this host.');
          return summarizer.summarize(result, { mode: opts?.mode ?? 'sync', force: opts?.force });
        },
        async media(taskId, mediaId) {
          if (tern?.isTernTaskId(taskId)) return undefined;
          if (!media.hasTask(taskId)) {
            const { state, agent } = localAgent(taskId);
            const snapshot = state.entries.get(taskId)?.agent;
            await projectDetail(agent, state, projector.workspace(snapshot?.workspaceId), git, media);
          }
          return media.readTaskMedia(taskId, mediaId);
        },
        async action(id, action) {
          if (tern?.isTernTaskId(id)) {
            await tern.action(id, action);
            return;
          }
          const { state, agent } = localAgent(id);
          const snapshot = await freshAgent(agent);
          const active = Boolean(state.nodes.get(id)?.summary.subtaskCounts.running || state.nodes.get(id)?.summary.subtaskCounts.waiting);
          await applyAction(agent, snapshot, action, active, stop);
        },
        async permission(id, response) {
          if (tern?.isTernTaskId(response.agentId)) {
            throw new HttpError(409, 'permission_already_resolved', 'Tern panes do not expose brokered mid-turn permissions.');
          }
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
      if (config.enableTern) {
        const adapterFactory = composition.createTernAdapter ?? createTernAdapter;
        const adapter = adapterFactory({
          hostId,
          stateFile: join(home, 'pronto-bridge', 'tern-state.json'),
          includeShells: config.includeTernShells,
          git,
          run: (command, args, opts) => execCommand(command, [...args], {
            timeout: opts?.timeout,
            maxBuffer: opts?.maxBuffer,
            signal: opts?.signal,
            cwd: opts?.cwd,
          }),
          onChange: () => publishFeed(),
          onTurnStarted: (event) => http?.publish('turn_started', event),
          onTurnFinished: (event) => http?.publish('turn_finished', event),
        });
        tern = adapter;
        void adapter.start().catch(() => undefined);
      }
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
