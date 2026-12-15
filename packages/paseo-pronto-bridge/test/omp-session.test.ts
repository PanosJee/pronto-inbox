import { createOmpSessionParser, createOmpSessionReader, parseAskHtmlForm, parseOmpSessionJsonl } from '../server/omp-session.js';
import { mkdtemp, rm, writeFile, utimes } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterAll, describe, expect, it } from 'vitest';

const cleanups: (() => Promise<void>)[] = [];
afterAll(async () => {
  await Promise.all(cleanups.map((fn) => fn()));
});

describe('omp session parsing', () => {
  it('parses a full transcript one-shot', () => {
    const projection = parseOmpSessionJsonl([
      JSON.stringify({ type: 'session', timestamp: '2026-12-13T18:00:00.000Z' }),
      JSON.stringify({ type: 'title', title: 'T' }),
      JSON.stringify({ type: 'message', timestamp: '2026-12-13T18:00:01.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Hi' }] } }),
    ].join('\n'));
    expect(projection.title).toBe('T');
    expect(projection.firstPrompt).toBe('Hi');
  });

  it('streams the same transcript through the incremental parser with split chunks', () => {
    const parser = createOmpSessionParser();
    const full = [
      JSON.stringify({ type: 'title', title: 'Streamed' }),
      JSON.stringify({ type: 'message', timestamp: '2026-12-13T18:00:01.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Hi' }] } }),
      JSON.stringify({ type: 'message', timestamp: '2026-12-13T18:00:02.000Z', message: { role: 'assistant', content: [{ type: 'text', text: 'Hello' }] } }),
    ].join('\n');
    // Deliberately split mid-line and without trailing newlines.
    parser.push([full.slice(0, 40)]);
    parser.push([full.slice(40, 90)]);
    parser.push([full.slice(90) + "\n"]);
    const projection = parser.projection();
    expect(projection.title).toBe('Streamed');
    expect(projection.firstPrompt).toBe('Hi');
    expect(projection.lastReply).toBe('Hello');
  });

  it('reads a growing session incrementally and surfaces a pending ask appended later', async () => {
    const dir = await mkdtemp(join(tmpdir(), 'pronto-omp-'));
    cleanups.push(() => rm(dir, { recursive: true, force: true }));
    const file = join(dir, 'session.jsonl');
    const base = [
      JSON.stringify({ type: 'title', title: 'Grower' }),
      JSON.stringify({ type: 'message', timestamp: '2026-12-15T10:00:00.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Deploy it' }] } }),
    ].join('\n');
    await writeFile(file, base);
    const read = createOmpSessionReader();

    const first = await read(file);
    expect(first?.title).toBe('Grower');
    expect(first?.pendingAsk).toBeUndefined();

    // Simulate the agent appending an ask row while the user has not answered yet.
    const askRow = `\n${JSON.stringify({
      type: 'message',
      timestamp: '2026-12-15T10:01:00.000Z',
      message: { role: 'assistant', content: [{ type: 'toolCall', id: 'ask-9', name: 'ask', arguments: { i: 'Which region?' } }] },
    })}\n`;
    await writeFile(file, base + askRow);
    const mtime = new Date();
    await utimes(file, mtime, mtime);

    const second = await read(file);
    expect(second?.pendingAsk).toEqual({
      prompt: 'Which region?',
      requestedAt: '2026-12-15T10:01:00.000Z',
      callId: 'ask-9',
      questions: [{ id: 'q1', prompt: 'Which region?', options: [], multiple: false }],
    });
    expect(second?.title).toBe('Grower');
    expect(second?.firstPrompt).toBe('Deploy it');

    // Answer lands: pendingAsk clears, other state survives the incremental fold.
    const answerRow = `\n${JSON.stringify({
      type: 'message',
      timestamp: '2026-12-15T10:02:00.000Z',
      message: { role: 'toolResult', toolCallId: 'ask-9', toolName: 'ask', content: [{ type: 'text', text: 'eu' }] },
    })}\n`;
    await writeFile(file, base + askRow + answerRow);
    await utimes(file, new Date(), new Date());

    const third = await read(file);
    expect(third?.pendingAsk).toBeUndefined();
    expect(third?.title).toBe('Grower');
  });

  it('parses radio, checkbox, text, select, and booldeck HTML ask forms into structured questions', () => {
    const form = parseAskHtmlForm(`
      <form>
        <p>Sessions live in memory and are lost on restart.</p>
        <fieldset>
          <legend>Session store</legend>
          <label><input type="radio" name="store" value="sqlite" checked> SQLite: one file</label>
          <label><input type="radio" name="store" value="redis"> Redis: shared across instances</label>
        </fieldset>
        <fieldset>
          <legend>Enable features</legend>
          <label><input type="checkbox" name="feat" value="a"> Metrics</label>
          <label><input type="checkbox" name="feat" value="b"> Traces</label>
        </fieldset>
        <label>Session lifetime (days) <input type="number" name="ttl_days" value="30"></label>
      </form>
    `, 'Configure sessions');
    expect(form.summary).toBe('Configure sessions');
    expect(form.questions).toEqual([
      { id: 'q1', prompt: 'Session store', options: ['SQLite: one file', 'Redis: shared across instances'], multiple: false },
      { id: 'q2', prompt: 'Enable features', options: ['Metrics', 'Traces'], multiple: true },
      { id: 'q3', prompt: 'Session lifetime (days)', options: [], multiple: false },
    ]);

    const deck = parseAskHtmlForm(`
      <form>
        <p>Which findings should I fix?</p>
        <booldeck yes="Fix" no="Ignore">
          <card name="n_plus_one"><p>N+1 queries in /orders</p></card>
        </booldeck>
      </form>
    `, undefined);
    expect(deck.summary).toBe('Which findings should I fix?');
    expect(deck.questions).toEqual([
      { id: 'q1', prompt: 'N+1 queries in /orders', options: ['Fix', 'Ignore'], multiple: false },
    ]);
  });

  it('keeps routine tool failures as failed tool entries rather than top-level error banners', () => {
    const projection = parseOmpSessionJsonl([
      JSON.stringify({ type: 'message', timestamp: '2026-12-15T10:00:00.000Z', message: { role: 'user', content: [{ type: 'text', text: 'Check build' }] } }),
      JSON.stringify({
        type: 'message',
        timestamp: '2026-12-15T10:00:05.000Z',
        message: { role: 'assistant', content: [{ type: 'toolCall', id: 'tc-1', name: 'bash', arguments: { command: 'grep foo' } }] },
      }),
      JSON.stringify({
        type: 'message',
        timestamp: '2026-12-15T10:00:06.000Z',
        message: { role: 'toolResult', toolCallId: 'tc-1', toolName: 'bash', isError: true, content: [{ type: 'text', text: '(no output)\n[exit code 1]' }] },
      }),
    ].join('\n'));
    expect(projection.lastError).toBeUndefined();
    expect(projection.timeline.filter((e) => e.kind === 'error')).toHaveLength(0);
    expect(projection.timeline.find((e) => e.kind === 'tool')).toMatchObject({
      title: 'bash',
      status: 'failed',
      text: '(no output)\n[exit code 1]',
    });
  });
});
