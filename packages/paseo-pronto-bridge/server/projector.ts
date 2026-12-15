import { createHash } from 'node:crypto';
import type { PluginHandlerContext } from '@getpaseo/plugin/server';
import { z } from 'zod';
import { idPattern } from '../shared/wire.js';
import { extractEntryMediaCandidates, type MediaRegistry } from './media.js';
import { parseAskHtmlForm } from './omp-session.js';
import { foldWork, projectTimeline, visibleEntries } from './work.js';

export type Paseo = PluginHandlerContext['paseo'];
export type AgentHandle = ReturnType<Paseo['agents']['ref']>;
export type Agent = NonNullable<ReturnType<AgentHandle['current']>>;
type AgentList = Awaited<ReturnType<Paseo['agents']['list']>>;
type WorkspaceList = Awaited<ReturnType<Paseo['workspaces']['list']>>;
type Workspace = WorkspaceList['entries'][number];
type Project = Awaited<ReturnType<Paseo['projects']['list']>>['projects'][number];
type Entry = AgentList['entries'][number];
type Request = Agent['pendingPermissions'][number];
type Lane = 'waiting' | 'running' | 'review' | 'done' | 'archived';
export const archiveKey = 'pronto.archived';
export const readKey = 'pronto.readTurn';
export const parentKey = 'pronto.parentAgentId';
export const readOnlyKey = 'pronto.readOnly';
export function isReadOnlySubagent(
  agent: { metadata?: Record<string, unknown>; currentModeId?: string | null },
  resolvedParentId?: string | null,
): boolean {
  if (!resolvedParentId) return false;
  if (agent.metadata?.[readOnlyKey] === true) return true;
  const mode = agent.currentModeId?.trim().toLowerCase();
  return mode === 'read-only' || mode === 'plan';
}
export type Outcome = 'completed' | 'failed' | 'canceled';
type Turn = { startedAt?: string; endedAt?: string; outcome?: Outcome };
const timestamp = (value: string | null | undefined) => {
  const epoch = value ? Date.parse(value) : NaN;
  return Number.isFinite(epoch) ? new Date(epoch).toISOString() : undefined;
};
const nonnegative = (n: number | undefined) => n !== undefined && Number.isFinite(n) && n >= 0 ? n : undefined;
const count = (n: number | undefined) => Number.isSafeInteger(n) ? nonnegative(n) : undefined;
export const visible = (agent: Agent) => !agent.background && !agent.internal && idPattern.test(agent.id);
const parentId = (agent: Agent) => {
  const id = agent.metadata?.[parentKey];
  return typeof id === 'string' && id !== agent.id && idPattern.test(id) ? id : undefined;
};
export const turnKey = (agent: Agent) => agent.lastUserMessageAt ?? agent.attentionTimestamp ?? agent.createdAt;

// Paseo's question card sends answers keyed by the provider's question header; the bridge uses
// safe positional wire IDs so real provider labels never need to match the ID grammar.
const rawQuestions = z.object({ questions: z.array(z.object({
  question: z.string().min(1),
  header: z.string().optional(),
  multiSelect: z.boolean().optional(),
  options: z.array(z.object({ label: z.string().min(1) })).optional(),
})) });
const rawHtmlAsk = z.object({
  html: z.string().min(1),
  i: z.string().optional(),
});
export function permissionQuestions(request: Request) {
  const parsed = rawQuestions.safeParse(request.input);
  if (parsed.success) {
    return parsed.data.questions.map((q) => ({
      question: q.question,
      header: q.header ?? q.question,
      multiSelect: q.multiSelect ?? false,
      options: q.options ?? [],
    }));
  }
  const htmlAsk = rawHtmlAsk.safeParse(request.input);
  if (htmlAsk.success) {
    const form = parseAskHtmlForm(htmlAsk.data.html, htmlAsk.data.i);
    return form.questions.map((q) => ({
      question: q.prompt,
      header: q.prompt,
      multiSelect: q.multiple,
      options: q.options.map((label) => ({ label })),
    }));
  }
  return [];
}
const encodedPermissionPrefix = 'perm_';
const hashedPermissionPrefix = 'permh_';

/// Maps provider permission IDs (such as Paseo ACP's `elicitation:...` IDs containing `:`)
/// into deterministic `idPattern`-compliant wire IDs without changing already-compliant IDs.
export function toWirePermissionId(rawId: string): string {
  if (idPattern.test(rawId) && !rawId.startsWith(encodedPermissionPrefix) && !rawId.startsWith(hashedPermissionPrefix)) {
    return rawId;
  }
  const encoded = `${encodedPermissionPrefix}${Buffer.from(rawId, 'utf8').toString('base64url')}`;
  if (encoded.length <= 128) return encoded;
  return `${hashedPermissionPrefix}${createHash('sha256').update(rawId).digest('base64url')}`;
}

export interface PendingPermission {
  id: string;
  agentId: string;
  hostId: string;
  requestedAt: string;
  kind: 'command' | 'diff' | 'question' | 'other';
  summary: string;
  command?: string;
  diff?: string;
  questions?: { id: string; prompt: string; options: string[]; multiple: boolean }[];
}
export function projectPermission(hostId: string, agentId: string, request: Request, requestedAt: string): PendingPermission {
  const command = request.detail?.type === 'shell' ? request.detail.command : undefined;
  const diff = request.detail?.type === 'edit' ? request.detail.unifiedDiff : undefined;
  const isQuestion = request.kind === 'question';
  const kind = isQuestion ? 'question' : command !== undefined ? 'command' : request.detail?.type === 'edit' ? 'diff' : 'other';
  const mcpLabel = request.mcp ? `${request.mcp.server} · ${request.mcp.tool}` : undefined;
  const rawSummary = request.title?.trim() || request.description?.trim() || mcpLabel || request.name.trim() || 'Permission requested';
  const summary = mcpLabel && request.mcp && rawSummary !== mcpLabel
    && !rawSummary.toLowerCase().includes(request.mcp.tool.toLowerCase())
    ? `${mcpLabel}: ${rawSummary}`
    : rawSummary;
  return {
    id: toWirePermissionId(request.id), agentId, hostId, requestedAt, kind,
    summary,
    command, diff,
    questions: isQuestion ? permissionQuestions(request).map((question, index) => ({
      id: `q${index + 1}`, prompt: question.question, options: question.options.map(({ label }) => label), multiple: question.multiSelect ?? false,
    })) : undefined,
  };
}

function contextRatio(agent: Agent) {
  const max = agent.lastUsage?.contextWindowMaxTokens;
  const used = nonnegative(agent.lastUsage?.contextWindowUsedTokens);
  return max && max > 0 && used !== undefined ? Math.min(1, used / max) : undefined;
}

export function projectFeed(input: {
  hostId: string; entries: Iterable<Entry>; workspaces: ReadonlyMap<string, Workspace>;
  projects: ReadonlyMap<string, Project>; turns: ReadonlyMap<string, Turn>;
  permissionTimes: ReadonlyMap<string, ReadonlyMap<string, string>>; now: string;
  parents?: ReadonlyMap<string, string>;
}) {
  const entries = new Map<string, Entry>();
  for (const entry of input.entries) if (visible(entry.agent)) entries.set(entry.agent.id, entry);
  const children = new Map<string, string[]>();
  const parents = new Map<string, string>();
  for (const { agent } of entries.values()) {
    const parent = input.parents?.get(agent.id) ?? parentId(agent);
    if (!parent || !entries.has(parent) || parent === agent.id) continue;
    parents.set(agent.id, parent);
    const siblings = children.get(parent);
    if (siblings) siblings.push(agent.id);
    else children.set(parent, [agent.id]);
  }
  const active = new Map<string, string>();
  for (const { agent } of entries.values()) {
    const waitingOnWork = (agent.waitingOn ?? 0) > 0 || agent.nextTurnPending === true;
    if (agent.archivedAt || (agent.status !== 'running' && !agent.pendingPermissions.length && !waitingOnWork)) continue;
    const started = timestamp(agent.activeTurn?.startedAt ?? input.turns.get(agent.id)?.startedAt ?? agent.updatedAt) ?? input.now;
    for (let id: string | undefined = agent.id; id; id = parents.get(id)) {
      const previous = active.get(id);
      if (previous !== undefined && previous <= started) break;
      active.set(id, started);
    }
  }
  function summary({ agent, project }: Entry) {
    const workspace = agent.workspaceId ? input.workspaces.get(agent.workspaceId) : undefined;
    const projectInfo = workspace && input.projects.get(workspace.projectId);
    const turn = input.turns.get(agent.id);
    const pending = agent.pendingPermissions.map((request) => projectPermission(
      input.hostId, agent.id, request, input.permissionTimes.get(agent.id)?.get(request.id) ??
      timestamp(agent.attentionReason === 'permission' ? agent.attentionTimestamp : agent.updatedAt) ?? input.now,
    )).sort((a, b) => a.requestedAt.localeCompare(b.requestedAt) || a.id.localeCompare(b.id));
    const topPermission = pending[0];
    const runningSince = active.get(agent.id);
    const archived = Boolean(agent.archivedAt || (agent.metadata?.[archiveKey] === true && !runningSince && !pending.length));
    const failed = !archived && (agent.status === 'error' || agent.attentionReason === 'error' || (agent.status !== 'running' && turn?.outcome === 'failed'));
    const read = agent.metadata?.[readKey];
    const unread = read === 'unread' || (read !== turnKey(agent) && Boolean(agent.requiresAttention || failed || turn?.outcome === 'completed'));
    const lane: Lane = archived ? 'archived' : topPermission ? 'waiting' : runningSince ? 'running' : unread ? 'review' : 'done';
    const waitingOnWork = (agent.waitingOn ?? 0) > 0 || agent.nextTurnPending === true;
    const status = archived ? 'archived' : topPermission ? 'waitingPermission' : (agent.status === 'running' || waitingOnWork) ? 'running' : failed ? 'failed' :
      turn?.outcome === 'canceled' ? 'canceled' : turn?.outcome === 'completed' || agent.attentionReason === 'finished' ? 'completed' : 'idle';
    const subtaskCounts = { running: 0, waiting: 0, failed: 0, done: 0 };
    for (const id of children.get(agent.id) ?? []) {
      const child = entries.get(id)?.agent;
      if (!child) continue;
      if (!child.archivedAt && child.pendingPermissions.length) subtaskCounts.waiting++;
      else if (active.has(id)) subtaskCounts.running++;
      else if (!child.archivedAt && (child.status === 'error' || input.turns.get(id)?.outcome === 'failed')) subtaskCounts.failed++;
      else subtaskCounts.done++;
    }
    const ownStartedAt = timestamp(agent.activeTurn?.startedAt ?? turn?.startedAt);
    return {
      summary: {
        id: agent.id, hostId: input.hostId, lane, status, failed, title: agent.title?.trim() || 'Untitled agent',
        projectName: projectInfo?.projectDisplayName ?? workspace?.projectDisplayName ?? project?.projectName,
        workspaceName: workspace?.name ?? project?.workspaceName ?? undefined,
        provider: agent.provider, model: agent.runtimeInfo?.model ?? agent.model ?? undefined,
        thinkingLevel: agent.effectiveThinkingOptionId ?? agent.thinkingOptionId ?? undefined,
        mode: agent.currentModeId ?? undefined,
        turnStartedAt: lane === 'running' ? runningSince : ownStartedAt,
        turnEndedAt: !runningSince ? turn?.endedAt ?? timestamp(agent.attentionReason === 'finished' || failed ? agent.attentionTimestamp : undefined) : undefined,
        waitingSince: topPermission?.requestedAt, contextUsageRatio: contextRatio(agent), subtaskCounts,
        parentId: parents.get(agent.id), isSubagentReadOnly: isReadOnlySubagent(agent, parents.get(agent.id)), unread, topPermission,
        lastError: agent.lastError,
        linesAdded: count(workspace?.diffStat?.additions),
        linesRemoved: count(workspace?.diffStat?.deletions),
      }, pending, activity: agent.updatedAt,
    } as const;
  }
  const nodes = new Map(Array.from(entries.values(), (entry) => [entry.agent.id, summary(entry)]));
  type Node = (typeof nodes extends Map<string, infer Value> ? Value : never);
  const groups: Record<Lane, Node[]> = { waiting: [], running: [], review: [], done: [], archived: [] };
  for (const node of nodes.values()) groups[node.summary.lane].push(node);
  const lanes: Record<Exclude<Lane, 'archived'>, Node['summary'][]> = { waiting: [], running: [], review: [], done: [] };
  let archived = 0;
  const pendingPermissions: PendingPermission[] = [];
  // Sort within each lane only; a mixed comparator across lanes isn't transitive.
  for (const lane of ['waiting', 'running', 'review', 'done', 'archived'] as const) {
    const group = groups[lane];
    group.sort((a, b) => {
      const left = a.summary, right = b.summary;
      return (lane === 'waiting' ? (left.waitingSince ?? input.now).localeCompare(right.waitingSince ?? input.now) :
        lane === 'running' ? (left.turnStartedAt ?? input.now).localeCompare(right.turnStartedAt ?? input.now) :
        b.activity.localeCompare(a.activity)) || left.id.localeCompare(right.id);
    });
    if (lane === 'archived') archived = group.length;
    for (const node of group) {
      lanes[lane === 'archived' ? 'done' : lane].push(node.summary);
      pendingPermissions.push(...node.pending);
    }
  }
  pendingPermissions.sort((a, b) => a.requestedAt.localeCompare(b.requestedAt) || a.id.localeCompare(b.id) || a.agentId.localeCompare(b.agentId));
  return { entries, nodes, children, feed: {
    hostId: input.hostId, generatedAt: input.now, counts: { waiting: lanes.waiting.length, running: lanes.running.length,
      review: lanes.review.length, done: lanes.done.length - archived, archived }, lanes, pendingPermissions,
  } };
}
export type Feed = ReturnType<typeof projectFeed>['feed'];

export function createProjector(options: { hostId: string; changed: (feed: Feed) => void; failed: () => void }) {
  const entries = new Map<string, Entry>();
  const workspaces = new Map<string, Workspace>();
  const projects = new Map<string, Project>();
  const turns = new Map<string, Turn>();
  const parents = new Map<string, string>();
  const permissionTimes = new Map<string, Map<string, string>>();
  const cleanups: (() => void | Promise<void>)[] = [];
  let loaded = false;
  let disposed = false;
  let queued = false;
  let sdk: Paseo | undefined;
  let attaching: Promise<void> | undefined;
  let projection: ReturnType<typeof projectFeed> | undefined;
  const current = () => projection ??= projectFeed({ ...options, entries: entries.values(), workspaces, projects, turns, permissionTimes, parents, now: new Date().toISOString() });
  function changed() {
    projection = undefined;
    if (!loaded || disposed || queued) return;
    queued = true;
    queueMicrotask(() => { queued = false; if (loaded && !disposed) options.changed(current().feed); });
  }
  function upsert(entry: Entry) {
    entries.set(entry.agent.id, entry);
    const old = permissionTimes.get(entry.agent.id);
    const times = new Map<string, string>();
    for (const request of entry.agent.pendingPermissions) {
      const time = old?.get(request.id) ?? timestamp(entry.agent.attentionReason === 'permission' ? entry.agent.attentionTimestamp : entry.agent.updatedAt) ?? new Date().toISOString();
      times.set(request.id, time);
    }
    if (times.size) permissionTimes.set(entry.agent.id, times);
    else permissionTimes.delete(entry.agent.id);
  }
  type Observer = Parameters<NonNullable<AgentList['subscription']>['subscribe']>[0];
  type Message = Parameters<Observer['update']>[0];
  type Page<T> = { entries: T[]; pageInfo: { nextCursor: string | null } };
  async function observeDirectory<T>(
    sub: { release(): Promise<void>; subscribe(observer: { snapshot(page: Page<T>): void; update(message: Message): void; error(error: unknown): void }): () => void },
    getPage: (cursor: string) => Promise<Page<T>>,
    replace: (rows: T[]) => void,
    apply: (message: Message) => void,
  ) {
    if (disposed) { await sub.release(); return; }
    let active: { messages: Message[] } | undefined;
    let hydration: Promise<void> | undefined;
    cleanups.push(() => sub.release(), sub.subscribe({
      snapshot(first) {
        const batch = { messages: [] as Message[] };
        active = batch;
        const rebuild = async () => {
          let cursor = first.pageInfo.nextCursor;
          const rows = first.entries.slice();
          const visited = new Set<string>();
          while (cursor && !disposed && active === batch) {
            if (visited.has(cursor)) throw new Error('Paseo directory repeated a page cursor.');
            visited.add(cursor);
            const page = await getPage(cursor);
            rows.push(...page.entries);
            cursor = page.pageInfo.nextCursor;
          }
          if (disposed || active !== batch) return;
          replace(rows);
          active = undefined;
          for (const message of batch.messages) apply(message);
          changed();
        };
        const result = rebuild();
        if (hydration) void result.catch(options.failed);
        else hydration = result;
      },
      update(message) {
        if (active) active.messages.push(message);
        else { apply(message); changed(); }
      },
      error: options.failed,
    }));
    await hydration;
  }
  async function load(paseo: Paseo) {
    // Owned observations replay the current first page immediately on subscribe and after reconnect.
    const filter = { includeArchived: true };
    const sort = [{ key: 'created_at' as const, direction: 'asc' as const }];
    const agentSetup = async () => {
      const { subscription } = await paseo.agents.list({ filter, sort, subscribe: {} });
      await observeDirectory<Entry>(subscription, (cursor) => paseo.agents.list({ filter, sort, page: { cursor, limit: 200 } }),
        (rows) => { entries.clear(); for (const row of rows) upsert(row); },
        (message) => {
          if (message.type !== 'agent_update') return;
          const update = message.payload;
          if (update.kind === 'remove') {
            entries.delete(update.agentId); turns.delete(update.agentId); parents.delete(update.agentId); permissionTimes.delete(update.agentId);
          } else {
            const project = update.project ?? entries.get(update.agent.id)?.project;
            if (project) upsert({ agent: update.agent, project });
          }
        });
    };
    const workspaceSetup = async () => {
      const { subscription } = await paseo.workspaces.list({ subscribe: {} });
      await observeDirectory<Workspace>(subscription, (cursor) => paseo.workspaces.list({ page: { cursor, limit: 200 } }),
        (rows) => { workspaces.clear(); for (const row of rows) workspaces.set(row.id, row); },
        (message) => {
          if (message.type !== 'workspace_update') return;
          const update = message.payload;
          if (update.kind === 'upsert') workspaces.set(update.workspace.id, update.workspace);
          else workspaces.delete(update.id);
        });
    };
    const projectSetup = async () => {
      const deltas: Parameters<Parameters<Paseo['projects']['subscribe']>[0]>[0][] = [];
      let hydrated = false;
      const apply = (update: (typeof deltas)[number]) => {
        if (update.kind === 'upsert') projects.set(update.project.projectId, update.project);
        else projects.delete(update.projectId);
      };
      cleanups.push(paseo.projects.subscribe((update) => {
        if (!hydrated) deltas.push(update);
        else { apply(update); changed(); }
      }));
      for (const project of (await paseo.projects.list()).projects) projects.set(project.projectId, project);
      for (const delta of deltas) apply(delta);
      hydrated = true;
    };
    const results = await Promise.allSettled([agentSetup(), workspaceSetup(), projectSetup()]);
    const failure = results.find((result) => result.status === 'rejected');
    if (failure) {
      await release();
      throw failure.reason;
    }
    if (!disposed) { sdk = paseo; loaded = true; changed(); }
  }
  async function release() {
    const callbacks = cleanups.splice(0).reverse();
    await Promise.allSettled(callbacks.map(async (cleanup) => cleanup()));
  }
  return {
    attach(paseo: Paseo) {
      if (disposed || loaded) return Promise.resolve();
      return attaching ??= load(paseo).finally(() => { attaching = undefined; });
    },
    hasFeed: () => loaded,
    sdk: () => sdk,
    current,
    workspace: (id: string | undefined) => id ? workspaces.get(id) : undefined,
    parent(agentId: string, parent: string | null) {
      if (parent) parents.set(agentId, parent);
      else parents.delete(agentId);
      changed();
    },
    turn(agentId: string, turn: Turn) { turns.set(agentId, turn); changed(); },
    startedAt(agentId: string) { return turns.get(agentId)?.startedAt; },
    async stop() { disposed = true; loaded = false; sdk = undefined; await release(); await attaching?.catch(() => undefined); },
  };
}

export async function projectDetail(agent: AgentHandle, state: ReturnType<ReturnType<typeof createProjector>['current']>,
  workspace: Workspace | undefined, git: (cwd: string) => Promise<{branch?: string}>, media?: MediaRegistry) {
  const node = state.nodes.get(agent.id);
  const snapshot = state.entries.get(agent.id)?.agent;
  if (!node || !snapshot) return undefined;
  const workspaceDir = workspace?.workspaceDirectory ?? snapshot.cwd;
  const [tail, gitStatus] = await Promise.all([agent.timeline.refetch({ direction: 'tail', limit: 1, wholeTurns: true }), git(workspaceDir)]);
  if (tail.error) throw new Error('Paseo timeline unavailable.');
  const rows = [...tail.entries];
  let page = tail;
  while (page.hasOlder && page.startCursor) {
    const before = await agent.timeline.refetch({ direction: 'before', cursor: page.startCursor, limit: 200 });
    if (before.error || before.epoch !== tail.epoch || before.staleCursor || !before.entries.length ||
      (before.startCursor && before.startCursor.seq >= page.startCursor.seq)) throw new Error('Paseo timeline changed during fetch.');
    // Append older pages in reverse order, then reverse once below.
    if (page === tail) rows.reverse();
    for (let index = before.entries.length - 1; index >= 0; index--) {
      const entry = before.entries[index];
      if (entry) rows.push(entry);
    }
    page = before;
  }
  if (page !== tail) rows.reverse();
  const timeline = projectTimeline(rows);
  if (media) {
    const visible = visibleEntries(rows);
    const byId = new Map(visible.map((entry) => [`entry-${entry.seqStart}`, entry]));
    for (const row of timeline) {
      const raw = byId.get(row.id);
      if (!raw) continue;
      const candidates = extractEntryMediaCandidates(raw);
      if (!candidates.length) continue;
      const images = await media.registerEntryMedia(agent.id, candidates, workspaceDir);
      if (images.length) row.images = images;
    }
  }
  const started = node.summary.turnStartedAt, ended = node.summary.turnEndedAt;
  const pr = workspace?.githubRuntime?.pullRequest;
  const labels = new Map(Object.entries(snapshot.labels).filter(([name]) => name.length > 0).map(([name, color]) => [name, { name, color }]));
  for (const name of workspace?.labels ?? []) if (name && !labels.has(name)) labels.set(name, { name, color: '' });
  const parent = node.summary.parentId ? state.nodes.get(node.summary.parentId)?.summary : undefined;
  const checklist = rows.findLast((entry) => entry.item.type === 'todo')?.item;
  const planSummary = checklist?.type === 'todo' ? {
    completed: checklist.items.filter((item) => item.completed || item.status === 'completed').length,
    total: checklist.items.length,
  } : undefined;
  return {
    ...node.summary,
    planSummary,
    properties: {
      workspaceKind: workspace?.workspaceKind, directory: workspace?.workspaceDirectory ?? snapshot.cwd,
      ...gitStatus, linkedPrUrl: pr?.url && /^https?:\/\//i.test(pr.url) ? pr.url : undefined,
      linkedPrNumber: count(pr?.number), labels: [...labels.values()].map(({ name, color }) => ({ name, color: color || undefined })),
      parentTitle: parent?.title, parentArchived: parent ? parent.lane === 'archived' : undefined,
    },
    usage: {
      contextRatio: node.summary.contextUsageRatio, inputTokens: count(snapshot.lastUsage?.inputTokens),
      cachedTokens: count(snapshot.lastUsage?.cachedInputTokens), outputTokens: count(snapshot.lastUsage?.outputTokens),
      totalCostUsd: nonnegative(snapshot.lastUsage?.totalCostUsd),
      lastTurnDurationMs: started && ended ? nonnegative(Date.parse(ended) - Date.parse(started)) : undefined,
    },
    activity: { createdAt: timestamp(snapshot.createdAt) ?? state.feed.generatedAt,
      lastMessageAt: timeline.findLast((entry) => entry.kind === 'user' || entry.kind === 'assistant')?.at ?? timestamp(snapshot.lastUserMessageAt),
      turnStartedAt: started, waitingSince: node.summary.waitingSince, lastErrorAt: snapshot.lastError ? timestamp(snapshot.attentionTimestamp) : undefined },
    workSummary: foldWork(tail.entries), firstPrompt: timeline.find((entry) => entry.kind === 'user')?.text,
    lastReply: timeline.findLast((entry) => entry.kind === 'assistant')?.text,
    subtasks: (state.children.get(agent.id) ?? []).flatMap((id) => {
      const child = state.nodes.get(id);
      return child ? [child.summary] : [];
    }), timeline,
  };
}
