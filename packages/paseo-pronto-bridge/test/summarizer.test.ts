import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  buildSessionDigest,
  createSessionSummarizer,
  parseSummaryResponse,
  type SummarizableTask,
  type SummarizerAgentRunner,
} from '../server/summarizer.js';

const dirs: string[] = [];
afterEach(async () => {
  for (const dir of dirs.splice(0)) await rm(dir, { recursive: true, force: true });
});

function sampleTask(patch: Partial<SummarizableTask> = {}): SummarizableTask {
  return {
    id: 'task-1',
    lane: 'review',
    status: 'completed',
    failed: false,
    title: 'Fix login redirect loop',
    projectName: 'web-app',
    provider: 'omp',
    model: 'gemini-4-hydrogen',
    properties: { branch: 'fix/login-loop' },
    workSummary: {
      stepCount: 4,
      toolCallCount: 6,
      editedFileCount: 2,
      linesAdded: 18,
      linesRemoved: 5,
      files: [
        { path: 'src/auth/session.ts', linesAdded: 12, linesRemoved: 3 },
        { path: 'test/auth.test.ts', linesAdded: 6, linesRemoved: 2 },
      ],
    },
    firstPrompt: 'Fix the redirect loop when session cookie expires.',
    lastReply: 'Updated session middleware to clear expired cookies and added regression test. All 14 auth tests pass.',
    timeline: [
      { id: 'u1', at: '2026-12-14T10:00:00Z', kind: 'user', text: 'Fix the redirect loop when session cookie expires.' },
      { id: 'a1', at: '2026-12-14T10:01:00Z', kind: 'assistant', text: 'Updated session middleware to clear expired cookies and added regression test. All 14 auth tests pass.' },
    ],
    ...patch,
  };
}

describe('parseSummaryResponse', () => {
  it('strips think blocks and fenced JSON and clamps fields', () => {
    const parsed = parseSummaryResponse(`<think>Let me analyze this carefully.</think>
\`\`\`json
{
  "headline": "Fixed login cookie redirect loop",
  "bullets": [
    "- Cleared expired cookies in src/auth/session.ts",
    "Added regression test in test/auth.test.ts (14 passed)"
  ],
  "nextStep": "Review diff and merge PR"
}
\`\`\``);
    expect(parsed).toEqual({
      headline: 'Fixed login cookie redirect loop',
      bullets: [
        'Cleared expired cookies in src/auth/session.ts',
        'Added regression test in test/auth.test.ts (14 passed)',
      ],
      nextStep: 'Review diff and merge PR',
    });
  });

  it('falls back to parsing plain bullet lists when model omits JSON', () => {
    const parsed = parseSummaryResponse(`Session fixed the redirect bug
- Edited session.ts to expire stale cookies
* Ran 14 auth tests (all passing)`);
    expect(parsed?.headline).toBe('Session fixed the redirect bug');
    expect(parsed?.bullets).toEqual([
      'Edited session.ts to expire stale cookies',
      'Ran 14 auth tests (all passing)',
    ]);
  });
});

describe('buildSessionDigest', () => {
  it('compacts long transcripts and keeps files, permissions, and latest output', () => {
    const digest = buildSessionDigest(sampleTask({
      firstPrompt: 'A'.repeat(2000),
      lastReply: 'B'.repeat(3000),
      timeline: [],
    }));
    expect(digest.length).toBeLessThanOrEqual(4800);
    expect(digest).toContain('Title: Fix login redirect loop');
    expect(digest).toContain('src/auth/session.ts (+12/-3)');
    expect(digest).toContain('Initial User Request:');
    expect(digest).toContain('Latest Agent Output:');
  });
});

describe('createSessionSummarizer', () => {
  it('defaults to local model when available and does not invoke running agents', async () => {
    const fetchMock = vi.fn(async (input: string | URL | Request) => {
      const url = String(input);
      if (url === 'http://127.0.0.1:8080/v1/models') {
        return new Response(JSON.stringify({ data: [{ id: 'qwen-local-4b' }] }), { status: 200 });
      }
      if (url === 'http://127.0.0.1:8080/v1/chat/completions') {
        return new Response(JSON.stringify({
          choices: [{
            message: {
              content: JSON.stringify({
                headline: 'Fixed expired cookie redirect',
                bullets: [
                  'Cleared expired cookies in session middleware',
                  'Added auth regression test (14 passed)',
                ],
              }),
            },
          }],
        }), { status: 200 });
      }
      throw new Error(`unexpected url ${url}`);
    }) as unknown as typeof fetch;

    const agentRunner: SummarizerAgentRunner = {
      listCandidates: () => [{ id: 'a1', status: 'running', provider: 'omp', model: 'gemini-4-hydrogen' }],
      runPrompt: vi.fn(async () => undefined),
    };

    const summarizer = createSessionSummarizer({
      fetch: fetchMock,
      agentRunner,
      now: () => new Date('2026-12-14T10:05:00.000Z'),
    });

    const summary = await summarizer.summarize(sampleTask());
    expect(summary).toMatchObject({
      status: 'ready',
      headline: 'Fixed expired cookie redirect',
      bullets: [
        'Cleared expired cookies in session middleware',
        'Added auth regression test (14 passed)',
      ],
      source: 'local_model',
      provider: 'local-llama',
      model: 'qwen-local-4b',
      generatedAt: '2026-12-14T10:05:00.000Z',
    });
    expect(agentRunner.runPrompt).not.toHaveBeenCalled();
  });

  it('falls back to a currently running agent first when local models are unavailable or fail', async () => {
    const fetchMock = vi.fn(async (input: string | URL | Request) => {
      const url = String(input);
      if (url === 'http://127.0.0.1:1977/health') {
        return new Response(JSON.stringify({ status: 'ok', model: 'apple-fm' }), { status: 200 });
      }
      if (url === 'http://127.0.0.1:1977/api/chat') {
        return new Response(JSON.stringify({ error: 'fetch failed' }), { status: 502 });
      }
      throw new Error('ECONNREFUSED');
    }) as unknown as typeof fetch;

    const runPrompt = vi.fn(async (candidate) => ({
      provider: candidate.provider,
      model: candidate.model ?? undefined,
      text: JSON.stringify({
        headline: 'Auth cookie loop resolved',
        bullets: ['Cleared stale cookie on expiry', '14 auth tests passing'],
        nextStep: 'Merge fix/login-loop',
      }),
    }));

    const agentRunner: SummarizerAgentRunner = {
      listCandidates: () => [
        { id: 'idle-old', status: 'idle', provider: 'claude', model: 'sonnet', updatedAt: '2026-12-14T09:00:00Z' },
        { id: 'running-now', status: 'running', provider: 'omp', model: 'gemini-4-hydrogen', updatedAt: '2026-12-14T10:04:00Z' },
      ],
      runPrompt,
    };

    const summarizer = createSessionSummarizer({ fetch: fetchMock, agentRunner });
    const summary = await summarizer.summarize(sampleTask());

    expect(runPrompt).toHaveBeenCalledTimes(1);
    expect(runPrompt.mock.calls[0]?.[0]).toMatchObject({ id: 'running-now', provider: 'omp' });
    expect(summary).toMatchObject({
      status: 'ready',
      headline: 'Auth cookie loop resolved',
      bullets: ['Cleared stale cookie on expiry', '14 auth tests passing'],
      nextStep: 'Merge fix/login-loop',
      source: 'running_agent',
      provider: 'omp',
      model: 'gemini-4-hydrogen',
    });
  });

  it('returns deterministic fallback bullets when neither local model nor running agent is available', async () => {
    const fetchMock = vi.fn(async () => { throw new Error('ECONNREFUSED'); }) as unknown as typeof fetch;
    const summarizer = createSessionSummarizer({ fetch: fetchMock });

    const summary = await summarizer.summarize(sampleTask());
    expect(summary?.status).toBe('ready');
    expect(summary?.source).toBe('fallback');
    expect(summary?.bullets.length).toBeGreaterThanOrEqual(2);
    expect(summary?.bullets.some((b) => b.includes('session.ts'))).toBe(true);
  });

  it('coalesces concurrent calls, caches by fingerprint, supports async/cached modes, and persists across restarts', async () => {
    const dir = await mkdtemp(join(tmpdir(), 'pronto-sum-'));
    dirs.push(dir);
    const cacheFile = join(dir, 'summaries.json');

    let completions = 0;
    let resolveFirst: () => void = () => undefined;
    const firstGate = new Promise<void>((resolve) => { resolveFirst = resolve; });
    const fetchMock = vi.fn(async (input: string | URL | Request) => {
      const url = String(input);
      if (url === 'http://127.0.0.1:8080/v1/models') {
        return new Response(JSON.stringify({ data: [{ id: 'local-1' }] }), { status: 200 });
      }
      if (url === 'http://127.0.0.1:8080/v1/chat/completions') {
        completions += 1;
        if (completions === 1) await firstGate;
        return new Response(JSON.stringify({
          choices: [{
            message: {
              content: JSON.stringify({
                headline: `Run #${completions}`,
                bullets: ['Bullet one', 'Bullet two'],
              }),
            },
          }],
        }), { status: 200 });
      }
      throw new Error('ECONNREFUSED');
    }) as unknown as typeof fetch;

    const summarizer1 = createSessionSummarizer({ fetch: fetchMock, stateFile: cacheFile });
    const task = sampleTask();

    expect(await summarizer1.summarize(task, { mode: 'cached' })).toMatchObject({ status: 'pending', bullets: [] });

    const pendingA = summarizer1.summarize(task);
    const pendingB = summarizer1.summarize(task);
    resolveFirst();
    const [a, b] = await Promise.all([pendingA, pendingB]);
    expect(completions).toBe(1);
    expect(a).toEqual(b);

    await summarizer1.flush();
    const deadFetch = vi.fn(async () => { throw new Error('offline'); }) as unknown as typeof fetch;
    const summarizer2 = createSessionSummarizer({ fetch: deadFetch, stateFile: cacheFile });
    const reloaded = await summarizer2.summarize(task, { mode: 'cached' });
    expect(reloaded).toMatchObject({ status: 'ready', headline: 'Run #1', source: 'local_model' });

    // Force refresh runs a new completion.
    const forced = await summarizer1.summarize(task, { force: true });
    expect(completions).toBe(2);
    expect(forced?.headline).toBe('Run #2');
  });
});
