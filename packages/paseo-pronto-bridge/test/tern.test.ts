import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { parseOmpSessionJsonl } from '../server/omp-session.js';
import { createTernAdapter, mergeFeeds, parseGitNumstat, type CommandRunner, type TernInspect } from '../server/tern.js';
import type { Feed } from '../server/projector.js';

const cleanups: (() => Promise<void> | void)[] = [];
afterEach(async () => {
  for (const fn of cleanups.splice(0).reverse()) await fn();
});

const sampleInspect = (overrides?: Partial<TernInspect>): TernInspect => ({
  sessions: [
    {
      id: 100,
      name: 'Main',
      shown: true,
      tabs: [
        {
          id: 200,
          number: 1,
          shown: true,
          blocks: [
            { id: 4294967298, title: 'omp', cwd: '/Users/dev/paseo-pronto', program: '/bin/zsh', live: true },
            { id: 8589934595, title: '/tmp', cwd: '/tmp', program: '/bin/zsh', live: true },
          ],
        },
      ],
    },
  ],
  panes: [
    {
      pane: 4294967298,
      program: '/bin/zsh',
      cwd: '/Users/dev/paseo-pronto',
      exited: null,
      title: 'omp',
      omp_session_file: null,
      quiet_ms: 1200,
      working: false,
    },
    {
      pane: 8589934595,
      program: '/bin/zsh',
      cwd: '/tmp',
      exited: null,
      title: '/tmp',
      omp_session_file: null,
      quiet_ms: 45_000,
      working: false,
    },
  ],
  ...overrides,
});

it('parses omp JSONL transcripts into title, model, usage, workSummary, and timeline', () => {
  const jsonl = [
    JSON.stringify({ type: 'session', id: 's1', timestamp: '2026-12-13T18:00:00.000Z', cwd: '/repo' }),
    JSON.stringify({ type: 'title', title: 'Add Tern support', updatedAt: '2026-12-13T18:01:00.000Z' }),
    JSON.stringify({ type: 'model_change', model: 'claude-sonnet-4-6', timestamp: '2026-12-13T18:00:01.000Z' }),
    JSON.stringify({ type: 'thinking_level_change', thinkingLevel: 'high', timestamp: '2026-12-13T18:00:02.000Z' }),
    JSON.stringify({
      type: 'message',
      timestamp: '2026-12-13T18:00:05.000Z',
      message: { role: 'user', content: [{ type: 'text', text: 'Wire Tern panes into Pronto' }] },
    }),
    JSON.stringify({
      type: 'message',
      timestamp: '2026-12-13T18:00:25.000Z',
      message: {
        role: 'assistant',
        provider: 'anthropic',
        model: 'claude-sonnet-4-6',
        duration: 18_500,
        usage: { input: 1200, output: 340, cacheRead: 800, cost: { total: 0.042 } },
        contextSnapshot: { usedTokens: 40_000, maxTokens: 200_000 },
        content: [
          { type: 'toolCall', id: 'c1', name: 'edit', arguments: { path: 'server/tern.ts' } },
          { type: 'text', text: 'Added the Tern adapter and tests.' },
        ],
      },
    }),
    '{ truncated mid-write line',
  ].join('\n');

  const parsed = parseOmpSessionJsonl(jsonl);
  expect(parsed.title).toBe('Add Tern support');
  expect(parsed.model).toBe('claude-sonnet-4-6');
  expect(parsed.thinkingLevel).toBe('high');
  expect(parsed.firstPrompt).toBe('Wire Tern panes into Pronto');
  expect(parsed.lastReply).toBe('Added the Tern adapter and tests.');
  expect(parsed.usage).toEqual({
    inputTokens: 1200,
    outputTokens: 340,
    cachedTokens: 800,
    totalCostUsd: 0.042,
    contextRatio: 0.2,
    lastTurnDurationMs: 18_500,
  });
  expect(parsed.workSummary).toEqual({
    stepCount: 2,
    toolCallCount: 1,
    editedFileCount: 1,
    linesAdded: 0,
    linesRemoved: 0,
    files: [{ path: 'server/tern.ts', linesAdded: 0, linesRemoved: 0 }],
  });
  expect(parsed.timeline.map((e) => [e.kind, e.title ?? e.text])).toEqual([
    ['user', 'Wire Tern panes into Pronto'],
    ['tool', 'edit server/tern.ts'],
    ['assistant', 'Added the Tern adapter and tests.'],
  ]);
});

it('marks an unanswered ask tool call as a pending question and resolves it once answered', () => {
  const mk = (asked: boolean, answered: boolean) => parseOmpSessionJsonl([
    JSON.stringify({ type: 'message', timestamp: '2026-12-15T10:00:00.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Deploy it' }] } }),
    JSON.stringify({
      type: 'message',
      timestamp: '2026-12-15T10:01:00.000Z',
      message: {
        role: 'assistant',
        content: asked
          ? [{ type: 'toolCall', id: 'ask-1', name: 'ask', arguments: { i: 'Pick a region', html: '<p>Where should <b>it</b> deploy?</p>' } }]
          : [{ type: 'text', text: 'Deployed.' }],
      },
    }),
    ...(answered ? [JSON.stringify({
      type: 'message',
      timestamp: '2026-12-15T10:02:00.000Z',
      message: { role: 'toolResult', toolCallId: 'ask-1', toolName: 'ask', content: [{ type: 'text', text: 'User answers: {"region": "eu"}' }] },
    })] : []),
  ].join('\n'));

  const pending = mk(true, false);
  expect(pending.pendingAsk).toEqual({
    prompt: 'Pick a region',
    requestedAt: '2026-12-15T10:01:00.000Z',
    callId: 'ask-1',
    questions: [{ id: 'q1', prompt: 'Where should it deploy?', options: [], multiple: false }],
  });

  // Falls back to stripped HTML text when no intent is present.
  const noIntent = parseOmpSessionJsonl([
    JSON.stringify({ type: 'message', timestamp: '2026-12-15T10:00:00.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Deploy it' }] } }),
    JSON.stringify({
      type: 'message',
      timestamp: '2026-12-15T10:01:00.000Z',
      message: { role: 'assistant', content: [{ type: 'toolCall', id: 'ask-2', name: 'ask', arguments: { html: '<p>Use <b>us-east</b>?</p>' } }] },
    }),
  ].join('\n'));
  expect(noIntent.pendingAsk?.prompt).toBe('Use us-east?');

  expect(mk(true, true).pendingAsk).toBeUndefined();
  expect(mk(false, false).pendingAsk).toBeUndefined();
});

it('projects topPermission onto both Tern feed summary and task detail with unique callId IDs', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'pronto-tern-ask-'));
  cleanups.push(() => rm(dir, { recursive: true, force: true }));
  const ompFile = join(dir, 'session.jsonl');
  const html = `<form>
    <p>Sessions live in memory.</p>
    <fieldset>
      <legend>Session store</legend>
      <label><input type="radio" name="store" value="sqlite" checked> SQLite</label>
      <label><input type="radio" name="store" value="redis"> Redis</label>
    </fieldset>
  </form>`;
  await writeFile(ompFile, [
    JSON.stringify({ type: 'title', title: 'Pick store' }),
    JSON.stringify({
      type: 'message',
      timestamp: '2026-12-15T10:01:00.000Z',
      message: {
        role: 'assistant',
        content: [{ type: 'toolCall', id: 'call-store-1', name: 'ask', arguments: { i: 'Choose session store', html } }],
      },
    }),
  ].join('\n'));

  const run: CommandRunner = async (command, args) => {
    if (command === 'tern' && args[0] === '--version') return { stdout: 'tern 0.9.56\n', stderr: '' };
    if (command === 'tern' && args[0] === 'inspect') {
      const inspect = sampleInspect();
      inspect.panes[0]!.omp_session_file = ompFile;
      inspect.panes[0]!.working = true;
      return { stdout: JSON.stringify(inspect), stderr: '' };
    }
    if (command === 'tern' && args[0] === 'process') return { stdout: JSON.stringify({ pane: Number(args[1]), foreground: { name: 'zsh' } }), stderr: '' };
    if (command === 'git') return { stdout: '', stderr: '' };
    throw new Error(`Unexpected: ${command} ${args.join(' ')}`);
  };

  const adapter = createTernAdapter({
    hostId: 'host-1',
    stateFile: join(dir, 'tern-state.json'),
    run,
    spawnEvents: () => undefined,
    pollIntervalMs: 60_000,
  });
  cleanups.push(() => adapter.stop());
  await adapter.start();

  const feed = adapter.feed();
  expect(feed.counts.waiting).toBe(1);
  const summary = feed.lanes.waiting[0]!;
  expect(summary.topPermission).toBeDefined();
  expect(summary.topPermission).toEqual(feed.pendingPermissions[0]);
  expect(summary.topPermission?.questions).toEqual([
    { id: 'q1', prompt: 'Session store', options: ['SQLite', 'Redis'], multiple: false },
  ]);

  const detail = await adapter.detail(summary.id);
  expect(detail?.topPermission).toEqual(summary.topPermission);
});

it('dismisses the omp ask modal with Escape and delivers ordered structured answers via bracketed paste + Enter', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'pronto-tern-answer-'));
  cleanups.push(() => rm(dir, { recursive: true, force: true }));
  const ompFile = join(dir, 'session.jsonl');
  const html = `<form>
    <fieldset><legend>Store</legend><label><input type="radio" name="s" value="a"> SQLite</label><label><input type="radio" name="s" value="b"> Redis</label></fieldset>
    <fieldset><legend>Flags</legend><label><input type="checkbox" name="f" value="1"> Metrics</label><label><input type="checkbox" name="f" value="2"> Traces</label></fieldset>
  </form>`;
  await writeFile(ompFile, JSON.stringify({
    type: 'message',
    timestamp: '2026-12-15T10:01:00.000Z',
    message: { role: 'assistant', content: [{ type: 'toolCall', id: 'call-99', name: 'ask', arguments: { i: 'Config', html } }] },
  }) + '\n');

  const sent: string[][] = [];
  const run: CommandRunner = async (command, args) => {
    if (command === 'tern' && args[0] === '--version') return { stdout: 'tern 0.9.56\n', stderr: '' };
    if (command === 'tern' && args[0] === 'inspect') {
      const inspect = sampleInspect();
      inspect.panes[0]!.omp_session_file = ompFile;
      inspect.panes[0]!.working = true;
      return { stdout: JSON.stringify(inspect), stderr: '' };
    }
    if (command === 'tern' && args[0] === 'process') return { stdout: JSON.stringify({ pane: Number(args[1]), foreground: { name: 'zsh' } }), stderr: '' };
    if (command === 'tern' && args[0] === 'send') { sent.push([...args]); return { stdout: '', stderr: '' }; }
    if (command === 'git') return { stdout: '', stderr: '' };
    throw new Error(`Unexpected: ${command} ${args.join(' ')}`);
  };

  const adapter = createTernAdapter({
    hostId: 'host-1',
    stateFile: join(dir, 'tern-state.json'),
    run,
    spawnEvents: () => undefined,
    pollIntervalMs: 60_000,
    askDismissDelayMs: 0,
  });
  cleanups.push(() => adapter.stop());
  await adapter.start();

  const perm = adapter.feed().pendingPermissions[0]!;
  // Reject stale permission ID
  await expect(adapter.permission('ask-stale', { agentId: perm.agentId, behavior: 'allow', answers: { q1: ['SQLite'] } }))
    .rejects.toMatchObject({ code: 'permission_already_resolved' });

  // Submit in reversed dictionary order (q2 before q1) — bridge restores q1 then q2 order.
  await adapter.permission(perm.id, {
    agentId: perm.agentId,
    behavior: 'allow',
    answers: { q2: ['Metrics', 'Traces'], q1: ['SQLite'] },
  });
  expect(sent).toEqual([
    ['send', '4294967298', 'keys', 'Escape'],
    ['send', '4294967298', 'paste', '[Answered in Pronto] Store -> SQLite | Flags -> Metrics, Traces'],
    ['send', '4294967298', 'keys', 'Enter'],
  ]);
});

it('projects active Tern agent panes, filters idle shells, tracks working->review transitions, and runs reply/stop/read/archive actions', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'pronto-tern-'));
  cleanups.push(() => rm(dir, { recursive: true, force: true }));
  const ompFile = join(dir, 'session.jsonl');
  await writeFile(ompFile, [
    JSON.stringify({ type: 'title', title: 'Ship Tern adapter' }),
    JSON.stringify({ type: 'model_change', model: 'glm-5.3-flash' }),
    JSON.stringify({ type: 'message', timestamp: '2026-12-13T18:00:00.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Build Tern support' }] } }),
    JSON.stringify({ type: 'message', timestamp: '2026-12-13T18:01:00.000Z', message: { role: 'assistant', content: [{ type: 'text', text: 'Working on it.' }] } }),
  ].join('\n'));

  let working = true;
  const sentCalls: string[][] = [];
  const run: CommandRunner = async (command, args) => {
    if (command === 'tern' && args[0] === '--version') return { stdout: 'tern 0.9.54 (981a1e3)\n', stderr: '' };
    if (command === 'tern' && args[0] === 'inspect') {
      const inspect = sampleInspect();
      inspect.panes[0]!.omp_session_file = ompFile;
      inspect.panes[0]!.working = working;
      return { stdout: JSON.stringify(inspect), stderr: '' };
    }
    if (command === 'tern' && args[0] === 'process') {
      return { stdout: JSON.stringify({ pane: Number(args[1]), foreground: { name: 'zsh' } }), stderr: '' };
    }
    if (command === 'tern' && args[0] === 'send') {
      sentCalls.push([...args]);
      return { stdout: '', stderr: '' };
    }
    if (command === 'git' && args.includes('--numstat')) {
      return { stdout: '42\t7\tserver/tern.ts\n', stderr: '' };
    }
    throw new Error(`Unexpected command: ${command} ${args.join(' ')}`);
  };

  const turnStarted = vi.fn();
  const turnFinished = vi.fn();
  const adapter = createTernAdapter({
    hostId: 'host-1',
    stateFile: join(dir, 'tern-state.json'),
    run,
    spawnEvents: () => undefined,
    git: async () => ({ branch: 'feat/tern', gitDirty: true }),
    onTurnStarted: turnStarted,
    onTurnFinished: turnFinished,
    pollIntervalMs: 60_000,
  });
  cleanups.push(() => adapter.stop());

  await adapter.start();
  expect(adapter.isAvailable()).toBe(true);
  expect(adapter.version()).toBe('0.9.54');

  // Idle zsh pane filtered out; running omp pane appears in running lane with git + omp metadata.
  const runningFeed = adapter.feed();
  expect(runningFeed.counts).toEqual({ waiting: 0, running: 1, review: 0, done: 0, archived: 0 });
  expect(runningFeed.lanes.running[0]).toMatchObject({
    id: 'tern-4294967298',
    title: 'Ship Tern adapter',
    provider: 'omp',
    model: 'glm-5.3-flash',
    projectName: 'paseo-pronto',
    workspaceName: 'feat/tern',
    linesAdded: 42,
    linesRemoved: 7,
  });
  expect(turnStarted).toHaveBeenCalledTimes(1);

  // Stop sends Ctrl+c; reply sends text + Enter; archive fails while working.
  await expect(adapter.action('tern-4294967298', { action: 'archive' })).rejects.toMatchObject({ code: 'task_active' });
  await adapter.action('tern-4294967298', { action: 'reply', text: 'check git status' });
  await adapter.action('tern-4294967298', { action: 'stop' });
  expect(sentCalls).toEqual([
    ['send', '4294967298', 'text', 'check git status'],
    ['send', '4294967298', 'keys', 'Enter'],
    ['send', '4294967298', 'keys', 'Ctrl+c'],
  ]);

  // Transition working -> false moves task into review (unread) and emits turn_finished.
  working = false;
  await adapter.refresh();
  expect(turnFinished).toHaveBeenCalledTimes(1);
  expect(adapter.feed().lanes.review.map((t) => t.id)).toEqual(['tern-4294967298']);

  // Mark read moves to done; archive moves to archived; unarchive restores.
  await adapter.action('tern-4294967298', { action: 'mark_read' });
  expect(adapter.feed().lanes.done.map((t) => [t.id, t.lane])).toEqual([['tern-4294967298', 'done']]);
  await adapter.action('tern-4294967298', { action: 'archive' });
  expect(adapter.feed().counts.archived).toBe(1);
  await adapter.action('tern-4294967298', { action: 'unarchive' });
  expect(adapter.feed().counts.archived).toBe(0);

  // Detail includes omp timeline + git diff stats.
  const detail = await adapter.detail('tern-4294967298') as { firstPrompt?: string; lastReply?: string; workSummary: { linesAdded: number; linesRemoved: number } };
  expect(detail.firstPrompt).toBe('Build Tern support');
  expect(detail.lastReply).toBe('Working on it.');
  expect(detail.workSummary.linesAdded).toBe(42);
  expect(detail.workSummary.linesRemoved).toBe(7);
});

it('captures terminal output for non-omp agents (claude/codex) and creates idempotent Tern tasks', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'pronto-tern-create-'));
  cleanups.push(() => rm(dir, { recursive: true, force: true }));

  const sent: string[][] = [];
  const inspect = sampleInspect();
  inspect.panes[0]!.title = 'claude';

  const run: CommandRunner = async (command, args) => {
    if (command === 'tern' && args[0] === '--version') return { stdout: 'tern 0.9.54\n', stderr: '' };
    if (command === 'tern' && args[0] === 'inspect') return { stdout: JSON.stringify(inspect), stderr: '' };
    if (command === 'tern' && args[0] === 'process') {
      return { stdout: JSON.stringify({ pane: Number(args[1]), foreground: { name: Number(args[1]) === 4294967298 ? 'claude' : 'zsh' } }), stderr: '' };
    }
    if (command === 'tern' && args[0] === 'capture') {
      return { stdout: '\x1b[32mAll tests passed.\x1b[0m\n', stderr: '' };
    }
    if (command === 'which') {
      if (args[0] === 'omp' || args[0] === 'claude') return { stdout: `/usr/local/bin/${args[0]}\n`, stderr: '' };
      throw new Error('not found');
    }
    if (command === 'tern' && args[0] === 'new') {
      return { stdout: JSON.stringify({ id: 9999 }), stderr: '' };
    }
    if (command === 'tern' && args[0] === 'send') {
      sent.push([...args]);
      return { stdout: '', stderr: '' };
    }
    if (command === 'git') return { stdout: '', stderr: '' };
    throw new Error(`Unexpected: ${command} ${args.join(' ')}`);
  };

  const adapter = createTernAdapter({
    hostId: 'host-1',
    stateFile: join(dir, 'tern-state.json'),
    run,
    spawnEvents: () => undefined,
    pollIntervalMs: 60_000,
  });
  cleanups.push(() => adapter.stop());
  await adapter.start();

  // Detail falls back to stripped tern capture for non-omp panes.
  const detail = await adapter.detail('tern-4294967298') as { lastReply?: string; provider?: string };
  expect(detail.provider).toBe('claude');
  expect(detail.lastReply).toBe('All tests passed.');

  // Task creation lists Tern session folders and detected local harnesses.
  const initialOpts = await adapter.taskCreation.options();
  const repoProject = initialOpts.projects.find((p) => p.path === '/Users/dev/paseo-pronto');
  expect(repoProject).toBeDefined();
  const opts = await adapter.taskCreation.options({ projectId: repoProject!.id });
  expect(opts.models.map((m) => m.id)).toEqual(['tern/omp', 'tern/claude']);

  const req = {
    projectId: repoProject!.id,
    provider: 'tern/omp',
    prompt: 'Audit the auth module',
    requestId: '11111111-2222-4333-8444-555555555555',
  };
  const created = await adapter.taskCreation.create(req);
  expect(created).toEqual({ taskId: 'tern-9999' });
  expect(sent).toEqual([
    ['send', '9999', 'text', 'Audit the auth module'],
    ['send', '9999', 'keys', 'Enter'],
  ]);

  // Same requestId + payload is idempotent; conflicting payload throws 409.
  expect(await adapter.taskCreation.create(req)).toEqual({ taskId: 'tern-9999' });
  await expect(adapter.taskCreation.create({ ...req, prompt: 'Different prompt' }))
    .rejects.toMatchObject({ status: 409, code: 'request_id_conflict' });
});

it('merges Paseo and Tern feeds with unified counts and preserves numstat parsing', () => {
  expect(parseGitNumstat('10\t2\tsrc/a.ts\n-\t-\tbin.png\n5\t0\tsrc/b.ts\n')).toEqual({
    linesAdded: 15,
    linesRemoved: 2,
    files: [
      { path: 'src/a.ts', linesAdded: 10, linesRemoved: 2 },
      { path: 'bin.png', linesAdded: 0, linesRemoved: 0 },
      { path: 'src/b.ts', linesAdded: 5, linesRemoved: 0 },
    ],
  });

  const emptyFeed = (patch: Partial<Feed>): Feed => ({
    hostId: 'h1',
    generatedAt: '2026-12-13T18:00:00.000Z',
    counts: { waiting: 0, running: 0, review: 0, done: 0, archived: 0 },
    lanes: { waiting: [], running: [], review: [], done: [] },
    pendingPermissions: [],
    ...patch,
  });

  const merged = mergeFeeds('h1', [
    emptyFeed({ counts: { waiting: 1, running: 0, review: 0, done: 0, archived: 0 } }),
    emptyFeed({ counts: { waiting: 0, running: 2, review: 1, done: 0, archived: 0 } }),
  ]);
  expect(merged.counts).toEqual({ waiting: 0, running: 0, review: 0, done: 0, archived: 0 });
});
