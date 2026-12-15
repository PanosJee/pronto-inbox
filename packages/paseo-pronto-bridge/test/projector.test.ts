import { afterEach, expect, it, vi } from 'vitest';
import { applyAction, createLocalStop, respond } from '../server/actions.js';
import { archiveKey, createProjector, parentKey, projectDetail, projectFeed, readKey, toWirePermissionId, type Agent, type AgentHandle, type Paseo } from '../server/projector.js';
import { idPattern } from '../shared/wire.js';
import type { Entry as TimelineRow } from '../server/work.js';

const now = '2026-12-04T10:00:00.000Z';
const earlier = '2026-12-04T09:00:00.000Z';
const middle = '2026-12-04T09:30:00.000Z';
const request = { id: 'perm', provider: 'codex', kind: 'tool', name: 'shell', detail: { type: 'shell', command: 'print test' } } as const;
const project = { projectKey: 'example', projectName: 'Example', checkout: {
  cwd: '/fixture', worktreeRoot: null, isGit: false, currentBranch: null, remoteUrl: null, isPaseoOwnedWorktree: false, mainRepoRoot: null,
} } as const;
function agent(id: string, patch: Partial<Agent> = {}): Agent {
  return { id, provider: 'codex', model: 'test-model', cwd: '/fixture', createdAt: earlier, updatedAt: middle,
    lastUserMessageAt: null, status: 'idle', pendingPermissions: [], currentModeId: null,
    capabilities: { supportsStreaming: false, supportsSessionPersistence: false, supportsDynamicModes: false,
      supportsMcpServers: false, supportsReasoningStream: false, supportsToolInvocations: false },
    availableModes: [], persistence: null, title: id, labels: {}, ...patch };
}
function projection(...agents: Agent[]) {
  return projectFeed({ hostId: 'host', entries: agents.map((agent) => ({ agent, project })), now,
    workspaces: new Map(), projects: new Map(), turns: new Map(), permissionTimes: new Map() });
}

afterEach(() => vi.unstubAllEnvs());

it('sorts oldest waits and longest runs, propagates active subtasks and counts archived separately', () => {
  const { feed } = projection(agent('parent', { metadata: { [archiveKey]: true } }),
    agent('child', { status: 'running', metadata: { [parentKey]: 'parent' }, activeTurn: { turnId: 'turn1', startedAt: earlier } }),
    agent('new-run', { status: 'running', activeTurn: { turnId: 'turn2', startedAt: middle } }),
    agent('new-wait', { status: 'running', pendingPermissions: [request] }),
    agent('old-wait', { pendingPermissions: [request], attentionReason: 'permission', attentionTimestamp: earlier }),
    agent('failed', { status: 'error' }), agent('background', { background: true, status: 'running' }),
    agent('done'), agent('pronto-hidden', { metadata: { [archiveKey]: true } }),
    agent('paseo-archive', { archivedAt: earlier }));
  expect(feed.lanes.waiting.map(({ id }) => id)).toEqual(['old-wait', 'new-wait']);
  expect(feed.lanes.running.map(({ id }) => id)).toEqual(['child', 'parent', 'new-run']);
  expect(feed.lanes.running[1]?.subtaskCounts).toEqual({ running: 1, waiting: 0, failed: 0, done: 0 });
  expect(feed.lanes.review.map(({ id }) => id)).toEqual(['failed']);
  expect(feed.lanes.done.map(({ id, lane }) => [id, lane])).toEqual([['done', 'done'], ['paseo-archive', 'archived'], ['pronto-hidden', 'archived']]);
  expect(feed.counts).toEqual({ waiting: 2, running: 3, review: 1, done: 1, archived: 2 });
});

function timeline(seq: number, item: TimelineRow['item']): TimelineRow {
  return { provider: 'codex', item, timestamp: now, seqStart: seq, seqEnd: seq, sourceSeqRanges: [], collapsed: [] };
}

it('reads complete paginated timeline but folds only the latest turn', async () => {
  const older = [timeline(1, { type: 'user_message', text: 'first prompt' }), timeline(2, { type: 'assistant_message', text: 'old reply' })];
  const latest = [timeline(3, { type: 'user_message', text: 'follow-up' }), timeline(4, { type: 'assistant_message', text: 'last reply' })];
  const refetch = vi.fn().mockResolvedValueOnce({ entries: latest, hasOlder: true, startCursor: { epoch: 'one', seq: 3 }, epoch: 'one' })
    .mockResolvedValueOnce({ entries: older, hasOlder: false, startCursor: { epoch: 'one', seq: 1 }, epoch: 'one' });
  // Use only the handle surface the detail projector requests.
  const handle = { id: 'task', timeline: { refetch } } as unknown as AgentHandle;
  const detail = await projectDetail(handle, projection(agent('task')), undefined, async () => ({ branch: 'test' }));
  expect(detail).toMatchObject({ firstPrompt: 'first prompt', lastReply: 'last reply', properties: { branch: 'test' } });
  expect(detail?.timeline.map(({ text }) => text)).toEqual(['first prompt', 'old reply', 'follow-up', 'last reply']);
  expect(refetch).toHaveBeenNthCalledWith(1, { direction: 'tail', limit: 1, wholeTurns: true });
  expect(refetch).toHaveBeenNthCalledWith(2, { direction: 'before', cursor: { epoch: 'one', seq: 3 }, limit: 200 });
});

it('hydrates cursor pages before publishing the replacement feed and applies deltas over page results', async () => {
  const first = { agent: agent('first'), project };
  const second = { agent: agent('second'), project };
  const release = vi.fn(async () => {});
  const stop = vi.fn();
  const list = vi.fn(async (options: { page?: { cursor: string } }) => {
    if (options.page) return { entries: [second], pageInfo: { nextCursor: null } };
    return { subscription: { release, subscribe(observer: {
      snapshot(value: { entries: typeof first[]; pageInfo: { nextCursor: string } }): void;
      update(message: unknown): void;
    }) {
      observer.snapshot({ entries: [first], pageInfo: { nextCursor: 'next-page' } });
      observer.update({ type: 'agent_update', payload: { kind: 'remove', agentId: second.agent.id } });
      return stop;
    } } };
  });
  const sdk = { agents: { list }, workspaces: { list: async () => ({ subscription: { release,
    subscribe(observer: { snapshot(value: { entries: []; pageInfo: { nextCursor: null } }): void }) {
      observer.snapshot({ entries: [], pageInfo: { nextCursor: null } }); return stop;
    } } }) }, projects: { list: async () => ({ projects: [] }), subscribe: () => stop } } as unknown as Paseo;
  const publish = vi.fn();
  const projector = createProjector({ hostId: 'host', changed: publish, failed: vi.fn() });
  try {
    await projector.attach(sdk);
    expect(list).toHaveBeenLastCalledWith(expect.objectContaining({ page: { cursor: 'next-page', limit: 200 } }));
    expect(projector.current().feed.lanes.done.map(({ id }) => id)).toEqual(['first']);
    expect(publish).toHaveBeenCalledTimes(1);
  } finally { await projector.stop(); }
});

it('shares startup observation, uses owned snapshots and releases both observations even when unload races attach', async () => {
  const restore = vi.fn();
  const releaseAgents = vi.fn(async () => {}), releaseWorkspaces = vi.fn(async () => {});
  let resolveDirectory: (value: unknown) => void = () => { throw new Error('SDK attach did not start'); };
  const directory = new Promise((resolve) => { resolveDirectory = resolve; });
  const subscription = (release: () => Promise<void>, entries: unknown[]) => ({ release,
    subscribe(observer: { snapshot(value: { entries: unknown[]; pageInfo: { nextCursor: null } }): void }) {
      observer.snapshot({ entries, pageInfo: { nextCursor: null } }); return restore;
    } });
  const list = vi.fn(() => directory);
  const removeProjects = vi.fn();
  // A typed projector uses only these SDK namespaces; the fake supplies their observation protocol.
  const sdk = { agents: { list }, workspaces: { list: async () => ({ subscription: subscription(releaseWorkspaces, []) }) },
    projects: { list: async () => ({ projects: [] }), subscribe: () => removeProjects } } as unknown as Paseo;
  const changed = vi.fn();
  const projector = createProjector({ hostId: 'host', changed, failed: vi.fn() });
  const attached = projector.attach(sdk);
  expect(projector.attach(sdk)).toBe(attached);
  await Promise.resolve();
  const closing = projector.stop();
  resolveDirectory({ subscription: subscription(releaseAgents, [{ agent: agent('task'), project }]) });
  await closing;
  expect(list).toHaveBeenCalledTimes(1);
  expect(releaseAgents).toHaveBeenCalledTimes(1);
  expect(releaseWorkspaces).toHaveBeenCalledTimes(1);
  expect(removeProjects).toHaveBeenCalledTimes(1);
  expect(changed).not.toHaveBeenCalled();
  expect(projector.hasFeed()).toBe(false);
});

it('keeps archive reversible in Pronto, preserves upstream archive, and guards active descendants', async () => {
  const setMetadata = vi.fn(async () => {});
  const handle = { id: 'task', setMetadata } as unknown as AgentHandle;
  const stop = vi.fn();
  const idle = agent(handle.id);
  await expect(applyAction(handle, { ...idle, pendingPermissions: [request] }, { action: 'archive' }, false, stop)).rejects.toMatchObject({ code: 'task_active' });
  await expect(applyAction(handle, idle, { action: 'archive' }, true, stop)).rejects.toMatchObject({ code: 'task_active' });
  await expect(applyAction(handle, { ...idle, archivedAt: earlier }, { action: 'unarchive' }, false, stop)).rejects.toMatchObject({ code: 'paseo_archived' });
  expect(setMetadata).not.toHaveBeenCalled();
  await applyAction(handle, idle, { action: 'archive' }, false, stop);
  await applyAction(handle, { ...idle, metadata: { [archiveKey]: true } }, { action: 'unarchive' }, false, stop);
  await applyAction(handle, idle, { action: 'mark_read' }, false, stop);
  expect(setMetadata.mock.calls).toEqual([[{ [archiveKey]: true }], [{ [archiveKey]: null }], [{ [readKey]: earlier }]]);
  await applyAction(handle, idle, { action: 'stop' }, false, stop);
  expect(stop).not.toHaveBeenCalled();
});

it('uses a bounded local CLI stop and refuses partial IDs and unconfirmed cancellation', async () => {
  vi.stubEnv('PASEO_HOST', 'remote.invalid:6767');
  const id = '11111111-2222-4333-8444-555555555555';
  const run = vi.fn().mockResolvedValueOnce({ stdout: JSON.stringify({ stoppedCount: 1, agentIds: [id] }), stderr: '' })
    .mockResolvedValueOnce({ stdout: '{"stoppedCount":0,"agentIds":[]}', stderr: 'Warning: failed to stop' });
  const stop = createLocalStop('/local-home', run);
  await expect(stop('11111111')).rejects.toMatchObject({ code: 'unsupported_task_id' });
  expect(run).not.toHaveBeenCalled();
  await stop(id);
  expect(run).toHaveBeenCalledWith('paseo', ['agent', 'stop', '--home', '/local-home', '--json', '--', id],
    expect.objectContaining({ shell: false, timeout: 5000 }));
  expect(run.mock.calls[0]?.[2].env).not.toHaveProperty('PASEO_HOST');
  await expect(stop(id)).rejects.toMatchObject({ code: 'stop_not_confirmed' });
});

it('uses real SDK question response shape and does not send responses for already-resolved permissions', async () => {
  const respondToPermission = vi.fn(async () => {});
  const handle = { id: 'task', respondToPermission } as unknown as AgentHandle;
  const form = { id: 'q1', provider: 'codex', kind: 'question' as const, name: 'AskUserQuestion', input: {
    questions: [{ question: 'Choose', header: 'provider label', multiSelect: true, options: [{ label: 'One' }, { label: 'Two' }] }],
  } };
  const payload = { agentId: 'task', behavior: 'allow' as const, answers: { q1: ['One', 'Two'] } };
  await expect(respond(handle, agent(handle.id), 'q1', payload)).rejects.toMatchObject({ code: 'permission_already_resolved' });
  expect(respondToPermission).not.toHaveBeenCalled();
  await respond(handle, agent(handle.id, { pendingPermissions: [form] }), 'q1', payload);
  expect(respondToPermission).toHaveBeenCalledWith({ requestId: 'q1', response: { behavior: 'allow',
    updatedInput: { ...form.input, answers: { 'provider label': 'One, Two' } } } });
});

it('projects workspace diffStat line counts onto TaskSummary', () => {
  const ws = { id: 'ws-1', name: 'feat/checkout', projectId: 'proj-1', projectDisplayName: 'Storefront',
    diffStat: { additions: 248, deletions: 61 } } as never;
  const { feed } = projectFeed({
    hostId: 'host',
    entries: [{ agent: agent('task-diffstat', { workspaceId: 'ws-1' }), project }],
    workspaces: new Map([['ws-1', ws]]),
    projects: new Map(),
    turns: new Map(),
    permissionTimes: new Map(),
    now,
  });
  expect(feed.lanes.done[0]).toMatchObject({ id: 'task-diffstat', linesAdded: 248, linesRemoved: 61 });
});

it('flags read-only and plan-mode child subagents as isSubagentReadOnly while keeping masters and normal subagents false', () => {
  const { feed } = projection(
    agent('master', { status: 'running', currentModeId: 'read-only', activeTurn: { turnId: 't1', startedAt: earlier } }),
    agent('sub-edit', { status: 'running', currentModeId: 'bypassPermissions', metadata: { [parentKey]: 'master' }, activeTurn: { turnId: 't2', startedAt: earlier } }),
    agent('sub-ro', { status: 'running', currentModeId: 'read-only', metadata: { [parentKey]: 'master' }, activeTurn: { turnId: 't3', startedAt: earlier } }),
    agent('sub-plan', { status: 'running', currentModeId: 'Plan', metadata: { [parentKey]: 'master' }, activeTurn: { turnId: 't4', startedAt: earlier } }),
  );
  const byId = new Map(feed.lanes.running.map((item) => [item.id, item]));
  expect(byId.get('master')?.isSubagentReadOnly).toBe(false);
  expect(byId.get('sub-edit')?.isSubagentReadOnly).toBe(false);
  expect(byId.get('sub-ro')?.isSubagentReadOnly).toBe(true);
  expect(byId.get('sub-plan')?.isSubagentReadOnly).toBe(true);
});

it('keeps agents with waitingOn > 0 or nextTurnPending in running lane and blocks archiving them', async () => {
  const { feed } = projection(
    agent('waiting-jobs', { status: 'idle', waitingOn: 2 }),
    agent('queued-next', { status: 'idle', nextTurnPending: true }),
  );
  expect(feed.lanes.running.map(({ id, status }) => [id, status])).toEqual([
    ['queued-next', 'running'],
    ['waiting-jobs', 'running'],
  ]);
  const handle = { id: 'waiting-jobs', setMetadata: vi.fn() } as unknown as AgentHandle;
  await expect(applyAction(handle, agent('waiting-jobs', { waitingOn: 1 }), { action: 'archive' }, false, vi.fn()))
    .rejects.toMatchObject({ code: 'task_active' });
  await expect(applyAction(handle, agent('queued-next', { nextTurnPending: true }), { action: 'archive' }, false, vi.fn()))
    .rejects.toMatchObject({ code: 'task_active' });
});

it('steers or queues replies on running agents instead of interrupting, and sends directly when idle', async () => {
  const send = vi.fn(async () => {});
  const handle = { id: 'task', send } as unknown as AgentHandle;
  const steerable = agent('task', {
    status: 'running',
    capabilities: { ...agent('task').capabilities, supportsActiveTurnSteering: true },
  });
  const queueOnly = agent('task', {
    status: 'running',
    capabilities: { ...agent('task').capabilities, supportsActiveTurnSteering: false },
  });
  await applyAction(handle, steerable, { action: 'reply', text: 'steer now' }, false, vi.fn());
  await applyAction(handle, queueOnly, { action: 'reply', text: 'queue next' }, false, vi.fn());
  await applyAction(handle, agent('task', { status: 'idle' }), { action: 'reply', text: 'start fresh' }, false, vi.fn());
  expect(send.mock.calls).toEqual([
    ['steer now', { activeTurnBehavior: 'steer' }],
    ['queue next', { activeTurnBehavior: 'queue' }],
    ['start fresh'],
  ]);
});

it('includes structured MCP server and tool identity in permission summaries', () => {
  const mcpReq = {
    id: 'perm-mcp',
    provider: 'claude',
    kind: 'tool' as const,
    name: 'mcp__github__create_pull_request',
    mcp: { server: 'github', tool: 'create_pull_request' },
    title: 'Create a pull request',
  };
  const { feed } = projection(agent('mcp-task', { pendingPermissions: [mcpReq] }));
  expect(feed.pendingPermissions[0]?.summary).toBe('github · create_pull_request: Create a pull request');
});

it('handles Paseo question variants: missing header, free-text options, html ask forms, and free-form fallback', async () => {
  const respondToPermission = vi.fn(async () => {});
  const handle = { id: 'task', respondToPermission } as unknown as AgentHandle;

  // 1. Optional header & empty options (free-text question in Paseo)
  const freeTextReq = {
    id: 'q-free', provider: 'claude', kind: 'question' as const, name: 'AskUserQuestion',
    input: { questions: [{ question: 'Which branch name?' }] },
  };
  const { feed: freeFeed } = projection(agent('task', { pendingPermissions: [freeTextReq] }));
  expect(freeFeed.lanes.waiting[0]?.topPermission?.questions).toEqual([
    { id: 'q1', prompt: 'Which branch name?', options: [], multiple: false },
  ]);
  await respond(handle, agent('task', { pendingPermissions: [freeTextReq] }), 'q-free', {
    agentId: 'task', behavior: 'allow', answers: { q1: ['feat/mobile-ask'] },
  });
  expect(respondToPermission).toHaveBeenLastCalledWith({
    requestId: 'q-free',
    response: { behavior: 'allow', updatedInput: { ...freeTextReq.input, answers: { 'Which branch name?': 'feat/mobile-ask' } } },
  });

  // 2. HTML ask form inside Paseo (e.g. omp running under Paseo)
  const htmlReq = {
    id: 'q-html', provider: 'omp', kind: 'question' as const, name: 'ask',
    input: {
      i: 'Pick database',
      html: '<form><fieldset><legend>Database</legend><label><input type="radio" name="db" value="pg"> Postgres</label><label><input type="radio" name="db" value="sqlite"> SQLite</label></fieldset></form>',
    },
  };
  const { feed: htmlFeed } = projection(agent('task', { pendingPermissions: [htmlReq] }));
  expect(htmlFeed.lanes.waiting[0]?.topPermission?.questions).toEqual([
    { id: 'q1', prompt: 'Database', options: ['Postgres', 'SQLite'], multiple: false },
  ]);

  // 3. Unstructured free-form Paseo question (no `questions` schema) still accepts answers
  const rawReq = {
    id: 'q-raw', provider: 'codex', kind: 'question' as const, name: 'ask', title: 'Confirm target env', input: {},
  };
  await respond(handle, agent('task', { pendingPermissions: [rawReq] }), 'q-raw', {
    agentId: 'task', behavior: 'allow', answers: { response: ['staging'] },
  });
  expect(respondToPermission).toHaveBeenLastCalledWith({
    requestId: 'q-raw',
    response: { behavior: 'allow', updatedInput: { answers: { response: 'staging' } } },
  });
});

it('encodes Paseo ACP elicitation permission IDs with colons into wire-safe IDs and maps responses back', async () => {
  const respondToPermission = vi.fn(async () => {});
  const handle = { id: 'task-acp', respondToPermission } as unknown as AgentHandle;
  const rawId = 'elicitation:call_123:1';
  const req = {
    id: rawId,
    provider: 'better-paseo-antigravity',
    kind: 'question' as const,
    name: 'ask_question',
    title: 'How should interactive questions be presented?',
    input: {
      questions: [{
        question: 'How should interactive questions be presented?',
        header: 'Question',
        multiSelect: false,
        options: [{ label: 'Native sheet' }, { label: 'Inline card' }],
      }],
    },
  };
  const { feed } = projection(agent('task-acp', { pendingPermissions: [req] }));
  const projected = feed.pendingPermissions[0];
  expect(projected).toBeDefined();
  expect(projected!.id).toBe(toWirePermissionId(rawId));
  expect(idPattern.test(projected!.id)).toBe(true);
  expect(feed.lanes.waiting[0]?.topPermission?.id).toBe(projected!.id);

  await respond(handle, agent('task-acp', { pendingPermissions: [req] }), projected!.id, {
    agentId: 'task-acp',
    behavior: 'allow',
    answers: { q1: ['Native sheet'] },
  });
  expect(respondToPermission).toHaveBeenCalledWith({
    requestId: rawId,
    response: { behavior: 'allow', updatedInput: { ...req.input, answers: { Question: 'Native sheet' } } },
  });

  const longId = `elicitation:${'x'.repeat(200)}:99`;
  const longWireId = toWirePermissionId(longId);
  expect(idPattern.test(longWireId)).toBe(true);
  expect(longWireId.length).toBeLessThanOrEqual(128);
});
