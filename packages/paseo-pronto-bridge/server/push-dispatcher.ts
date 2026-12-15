import type { PluginHookAgent, PluginHookEvents } from '@getpaseo/plugin/server';
import type { z } from 'zod';
import type { bridgeSettings } from '../shared/settings.js';
import { idPattern, type DeviceRegistration } from '../shared/wire.js';
import { isReadOnlySubagent, parentKey, readOnlyKey, toWirePermissionId, visible, type Agent } from './projector.js';

export interface PushTelemetry {
  isSubagentReadOnly?: boolean;
  contextUsageRatio?: number;
  model?: string;
  branch?: string;
  planCompleted?: number;
  planTotal?: number;
  planLabel?: string;
  linesAdded?: number;
  linesRemoved?: number;
  activeSubtasks?: number;
}

type Settings = z.output<typeof bridgeSettings.schema>;
type Outcome = PluginHookEvents['agent.turn.after']['outcome']['kind'];
type TelemetryFields = Omit<PushTelemetry, 'isSubagentReadOnly'>;
type TaskEvent = { taskId: string; turnStartedAt?: string } & TelemetryFields & (
  | { eventType: 'turn_started' | 'permission_resolved'; phase: 'running' }
  | { eventType: 'permission_requested'; phase: 'waitingPermission'; permissionSummary?: { id: string; kind: 'command' | 'diff' | 'question' | 'other' } }
  | { eventType: 'turn_finished'; outcome: Outcome }
  | { eventType: 'task_closed' }
);
type Turn = { id: string | null; startedAt?: string; seeded?: true };
type Destination = { origin: string; secret: string };
type Relay = Destination & { abort: AbortController; tails: Map<string, Promise<boolean>> };
export interface PushDispatcher {
  configure(config?: Settings): void;
  seed(agents: Iterable<Agent>): void;
  start(event: PluginHookEvents['agent.turn.before']): string | undefined;
  finish(event: PluginHookEvents['agent.turn.after']): boolean;
  permissionRequested(event: PluginHookEvents['agent.permission.before']): void;
  permissionResolved(event: PluginHookEvents['agent.permission.after']): void;
  close(event: PluginHookEvents['agent.close.after']): void;
  forwardDeviceRegistration(config: Settings, device: DeviceRegistration): Promise<void>;
  stop(): void;
}
const heartbeatMs = 60_000;
const requestTimeoutMs = 2_000;
const retryDelays = [250, 500];
const maxRememberedFinishes = 1024;
const wireId = (id: string) => idPattern.test(id) && id.trim() === id;
const canPush = (agent: PluginHookAgent) => !agent.background && wireId(agent.id);
const nonNegInt = (value: number | undefined) => (typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined);
const trimText = (value: string | undefined, maxLength: number) => {
  if (typeof value !== 'string') return undefined;
  const trimmed = value.trim();
  return trimmed ? Array.from(trimmed).slice(0, maxLength).join('') : undefined;
};
function sanitizeTelemetry(raw: PushTelemetry | undefined): TelemetryFields {
  if (!raw) return {};
  const result: TelemetryFields = {};
  if (typeof raw.contextUsageRatio === 'number' && Number.isFinite(raw.contextUsageRatio)
      && raw.contextUsageRatio >= 0 && raw.contextUsageRatio <= 1) {
    result.contextUsageRatio = raw.contextUsageRatio;
  }
  const model = trimText(raw.model, 80);
  if (model !== undefined) result.model = model;
  const branch = trimText(raw.branch, 120);
  if (branch !== undefined) result.branch = branch;
  const planTotal = typeof raw.planTotal === 'number' && Number.isSafeInteger(raw.planTotal) && raw.planTotal >= 1
    ? raw.planTotal : undefined;
  const planCompleted = nonNegInt(raw.planCompleted);
  if (planTotal !== undefined) {
    result.planTotal = planTotal;
    if (planCompleted !== undefined) result.planCompleted = Math.min(planCompleted, planTotal);
    const planLabel = trimText(raw.planLabel, 80);
    if (planLabel !== undefined) result.planLabel = planLabel;
  }
  const linesAdded = nonNegInt(raw.linesAdded);
  if (linesAdded !== undefined) result.linesAdded = linesAdded;
  const linesRemoved = nonNegInt(raw.linesRemoved);
  if (linesRemoved !== undefined) result.linesRemoved = linesRemoved;
  const activeSubtasks = nonNegInt(raw.activeSubtasks);
  if (activeSubtasks !== undefined) result.activeSubtasks = activeSubtasks;
  return result;
}
function resolvedMetaParent(agent: PluginHookAgent): string | undefined {
  if (agent.parentAgentId && agent.parentAgentId !== agent.id && wireId(agent.parentAgentId)) return agent.parentAgentId;
  const meta = agent.metadata?.[parentKey];
  return typeof meta === 'string' && meta !== agent.id && wireId(meta) ? meta : undefined;
}
function isSkippedSubagent(agent: PluginHookAgent, telemetry?: PushTelemetry): boolean {
  if (telemetry?.isSubagentReadOnly === true) return true;
  return Boolean(resolvedMetaParent(agent)) && agent.metadata?.[readOnlyKey] === true;
}

function destination(config: Settings | undefined): Destination | undefined {
  const url = config?.apnsWorkerUrl ? URL.parse(config.apnsWorkerUrl) : null;
  const secret = config?.userPushSecret;
  if (!url || url.protocol !== 'https:' || url.username || url.password ||
      !secret || !/^[A-Za-z0-9._~+/-]{1,512}={0,2}$/.test(secret) || secret.trim() !== secret) return;
  return { origin: url.origin, secret };
}

async function post(relay: Relay, path: '/v1/push/events' | '/v1/devices', payload: object,
  signal = relay.abort.signal): Promise<boolean> {
  if (signal.aborted) return false;
  const body = JSON.stringify(payload);
  for (let attempt = 0; !signal.aborted; attempt++) {
    const timeout = new AbortController();
    const timer = setTimeout(() => timeout.abort(), requestTimeoutMs);
    try {
      const response = await fetch(new URL(path, relay.origin), {
        method: 'POST', redirect: 'manual', signal: AbortSignal.any([signal, timeout.signal]),
        headers: { authorization: `Bearer ${relay.secret}`, 'content-type': 'application/json' }, body,
      });
      void response.body?.cancel().catch(() => undefined);
      if (response.ok) return true;
      if (response.status !== 408 && response.status !== 429 && response.status < 500) return false;
    } catch {
      // Retry transport errors/timeouts without retaining or logging request or response details.
    } finally { clearTimeout(timer); }
    const delay = retryDelays[attempt];
    if (delay === undefined || signal.aborted) break;
    await new Promise<void>((resolve) => {
      const done = () => { clearTimeout(wait); signal.removeEventListener('abort', done); resolve(); };
      const wait = setTimeout(done, delay);
      signal.addEventListener('abort', done, { once: true });
    });
  }
  return false;
}

function enqueue(relay: Relay, key: string, send: () => Promise<boolean>) {
  const previous = relay.tails.get(key);
  const next = previous ? previous.then(send) : send();
  relay.tails.set(key, next);
  void next.then(() => { if (relay.tails.get(key) === next) relay.tails.delete(key); });
  return next;
}

export function createPushDispatcher(
  hostId: string,
  options?: {
    telemetry?: (taskId: string) => PushTelemetry | undefined;
    hasPendingWork?: (taskId: string) => boolean;
  },
): PushDispatcher {
  const active = new Map<string, Turn>();
  const finished = new Set<string>();
  // The initial directory replay may lag hooks already received during attachment.
  let touchedBeforeSeed: Set<string> | undefined = new Set();
  let relay: Relay | undefined;
  let heartbeat: { timer: ReturnType<typeof setInterval>; abort: AbortController } | undefined;
  let lastStamp = 0;
  let staleAfterSeconds = 120;
  let stopped = false;
  const stamp = () => new Date(lastStamp = Math.max(Date.now(), lastStamp + 1)).toISOString();
  const finishKey = (taskId: string, id: string) => `${taskId}/${id}`;
  const hostFields = (sentAt: string, staleSeconds: number) => ({
    hostId, hostName: 'Paseo host', sentAt, staleAfterSeconds: staleSeconds,
  });

  function syncHeartbeat() {
    if (active.size && relay) {
      if (heartbeat) return;
      const target = relay;
      const abort = new AbortController();
      const signal = AbortSignal.any([target.abort.signal, abort.signal]);
      let sending = false;
      const timer = setInterval(async () => {
        if (sending || signal.aborted) return;
        sending = true;
        await post(target, '/v1/push/events', {
          ...hostFields(stamp(), staleAfterSeconds), eventType: 'host_heartbeat',
        }, signal);
        sending = false;
      }, heartbeatMs);
      timer.unref();
      heartbeat = { timer, abort };
    } else stopHeartbeat();
  }

  function stopHeartbeat() {
    if (!heartbeat) return;
    clearInterval(heartbeat.timer);
    heartbeat.abort.abort();
    heartbeat = undefined;
  }

  function publish(event: TaskEvent, staleSeconds = staleAfterSeconds, sentAt = stamp()) {
    const target = relay;
    if (!target) return;
    void enqueue(target, `task:${event.taskId}`, async () => {
      const ok = await post(target, '/v1/push/events', { ...hostFields(sentAt, staleSeconds), ...event });
      if (!ok && !target.abort.signal.aborted) console.warn('Pronto: a push lifecycle event could not be delivered.');
      return ok;
    });
  }

  return {
    configure(config?: Settings) {
      if (stopped) return;
      // A stale deadline shorter than the heartbeat interval marks healthy hosts offline.
      staleAfterSeconds = Math.max(61, Math.min(900, config?.staleAfterSeconds ?? 120));
      const next = destination(config);
      if (relay?.origin === next?.origin && relay?.secret === next?.secret) return;
      stopHeartbeat();
      relay?.abort.abort();
      relay = next && { ...next, abort: new AbortController(), tails: new Map() };
      syncHeartbeat();
    },
    seed(agents: Iterable<Agent>) {
      if (!touchedBeforeSeed || stopped) return;
      for (const agent of agents) {
        if (!visible(agent) || !wireId(agent.id) || agent.archivedAt || touchedBeforeSeed.has(agent.id)) continue;
        const metaParent = typeof agent.metadata?.[parentKey] === 'string' && agent.metadata[parentKey] !== agent.id
          && wireId(agent.metadata[parentKey]) ? agent.metadata[parentKey] : undefined;
        if (options?.telemetry?.(agent.id)?.isSubagentReadOnly === true || isReadOnlySubagent(agent, metaParent)) continue;
        if (!agent.activeTurn && agent.status !== 'running' && !agent.pendingPermissions.length && !(agent.waitingOn && agent.waitingOn > 0) && !agent.nextTurnPending) continue;
        const id = agent.activeTurn?.turnId ?? null;
        if (id !== null && finished.has(finishKey(agent.id, id))) continue;
        // The SDK start time and a prior bridge's hook stamp need not match. Keep only the turn ID.
        active.set(agent.id, { id, seeded: true });
      }
      touchedBeforeSeed = undefined;
      syncHeartbeat();
    },
    start({ agent, turnId }) {
      const telemetry = options?.telemetry?.(agent.id);
      if (stopped || !canPush(agent) || isSkippedSubagent(agent, telemetry)) return;
      const previous = active.get(agent.id);
      if (turnId !== null && ((previous?.id === turnId && !previous.seeded) || finished.has(finishKey(agent.id, turnId)))) return;
      if (previous?.id != null && previous.id !== turnId) rememberFinish(agent.id, previous.id);
      touchedBeforeSeed?.add(agent.id);
      const startedAt = stamp();
      active.set(agent.id, { id: turnId, startedAt });
      publish({
        ...sanitizeTelemetry(telemetry), taskId: agent.id, eventType: 'turn_started', phase: 'running', turnStartedAt: startedAt,
      }, staleAfterSeconds, startedAt);
      syncHeartbeat();
      return startedAt;
    },
    finish({ agent, turnId, outcome }: PluginHookEvents['agent.turn.after']): boolean {
      const telemetry = options?.telemetry?.(agent.id);
      if (stopped || !canPush(agent) || isSkippedSubagent(agent, telemetry)) return false;
      if (outcome.kind === 'completed' && options?.hasPendingWork?.(agent.id)) {
        if (turnId !== null) rememberFinish(agent.id, turnId);
        const current = active.get(agent.id);
        if (current) active.set(agent.id, { id: null, startedAt: current.startedAt });
        return false;
      }
      const turn = active.get(agent.id);
      if (turnId !== null) {
        if (finished.has(finishKey(agent.id, turnId))) return false;
        rememberFinish(agent.id, turnId);
        if (turn?.id != null && turn.id !== turnId) return false;
      }
      // A finish without a provider turn ID cannot be matched to the directory snapshot.
      if (turnId === null || turn) touchedBeforeSeed?.add(agent.id);
      active.delete(agent.id);
      syncHeartbeat();
      publish({
        ...sanitizeTelemetry(telemetry), taskId: agent.id, eventType: 'turn_finished', outcome: outcome.kind, turnStartedAt: turn?.startedAt,
      });
      return true;
    },
    permissionRequested({ agent, request }: PluginHookEvents['agent.permission.before']) {
      const telemetry = options?.telemetry?.(agent.id);
      if (stopped || !canPush(agent) || isSkippedSubagent(agent, telemetry)) return;
      const kind = request.kind === 'question' ? 'question' : request.detail?.type === 'shell' ? 'command' :
        request.detail?.type === 'edit' ? 'diff' : 'other';
      publish({
        ...sanitizeTelemetry(telemetry),
        taskId: agent.id,
        eventType: 'permission_requested',
        phase: 'waitingPermission',
        permissionSummary: { id: toWirePermissionId(request.id), kind },
      }, 300);
    },
    permissionResolved({ agent }: PluginHookEvents['agent.permission.after']) {
      const telemetry = options?.telemetry?.(agent.id);
      if (stopped || !canPush(agent) || isSkippedSubagent(agent, telemetry)) return;
      publish({ ...sanitizeTelemetry(telemetry), taskId: agent.id, eventType: 'permission_resolved', phase: 'running' }, 120);
    },
    close({ agent }: PluginHookEvents['agent.close.after']) {
      const telemetry = options?.telemetry?.(agent.id);
      if (stopped || !canPush(agent) || isSkippedSubagent(agent, telemetry)) return;
      touchedBeforeSeed?.add(agent.id);
      const turnId = active.get(agent.id)?.id;
      active.delete(agent.id);
      syncHeartbeat();
      publish({ taskId: agent.id, eventType: 'task_closed' });
      // A terminal hook already queued for the closed turn must not supersede task_closed.
      if (turnId != null) rememberFinish(agent.id, turnId);
    },
    async forwardDeviceRegistration(config: Settings, device: DeviceRegistration) {
      const target = relay;
      const configured = destination(config);
      if (!target || target.origin !== configured?.origin || target.secret !== configured.secret ||
          !await enqueue(target, `device:${device.deviceId}`, () => post(target, '/v1/devices', device))) {
        throw new Error('Pronto: device push registration could not be delivered.');
      }
    },
    stop() {
      stopped = true;
      active.clear();
      finished.clear();
      touchedBeforeSeed = undefined;
      stopHeartbeat();
      relay?.abort.abort();
      relay = undefined;
    },
  };

  function rememberFinish(taskId: string, turnId: string) {
    finished.add(finishKey(taskId, turnId));
    if (finished.size > maxRememberedFinishes) {
      const oldest = finished.values().next();
      if (!oldest.done) finished.delete(oldest.value);
    }
  }
}
