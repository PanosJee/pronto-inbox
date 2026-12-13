import { readFile, stat } from 'node:fs/promises';
import type { TimelineEntry, WorkSummary } from './work.js';

export interface OmpSessionProjection {
  title?: string;
  model?: string;
  thinkingLevel?: string;
  provider?: string;
  createdAt?: string;
  lastMessageAt?: string;
  firstPrompt?: string;
  lastReply?: string;
  lastError?: string;
  usage: {
    contextRatio?: number;
    inputTokens?: number;
    cachedTokens?: number;
    outputTokens?: number;
    totalCostUsd?: number;
    lastTurnDurationMs?: number;
  };
  workSummary: WorkSummary;
  timeline: TimelineEntry[];
}

type CacheEntry = { mtimeMs: number; size: number; projection: OmpSessionProjection };

const MAX_FILE_BYTES = 8 * 1024 * 1024;
const MAX_TIMELINE_ENTRIES = 120;
const MAX_TEXT_CHARS = 8_000;

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function isoTime(value: unknown): string | undefined {
  if (typeof value === 'string') {
    const ms = Date.parse(value);
    return Number.isFinite(ms) ? new Date(ms).toISOString() : undefined;
  }
  if (typeof value === 'number' && Number.isFinite(value) && value > 0) {
    return new Date(value).toISOString();
  }
  return undefined;
}

function nonNegNumber(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : undefined;
}

function nonNegInt(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined;
}

function clampText(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed.length <= MAX_TEXT_CHARS) return trimmed;
  return `${trimmed.slice(0, MAX_TEXT_CHARS - 1)}…`;
}

function extractText(content: unknown): string | undefined {
  if (typeof content === 'string') {
    const trimmed = content.trim();
    return trimmed ? clampText(trimmed) : undefined;
  }
  if (!Array.isArray(content)) return undefined;
  const parts: string[] = [];
  for (const item of content) {
    const block = asRecord(item);
    if (!block) continue;
    if (block.type === 'text' && typeof block.text === 'string' && block.text.trim()) {
      parts.push(block.text.trim());
    }
  }
  if (!parts.length) return undefined;
  return clampText(parts.join('\n\n'));
}

function extractToolCalls(content: unknown): { id: string; name: string; path?: string }[] {
  if (!Array.isArray(content)) return [];
  const calls: { id: string; name: string; path?: string }[] = [];
  for (const item of content) {
    const block = asRecord(item);
    if (!block) continue;
    if (block.type !== 'toolCall' && block.type !== 'tool_use') continue;
    const name = typeof block.name === 'string' && block.name.trim() ? block.name.trim() : undefined;
    if (!name) continue;
    const id = typeof block.id === 'string' && block.id.trim() ? block.id.trim() : `${name}-${calls.length}`;
    const args = asRecord(block.arguments) ?? asRecord(block.input);
    const path = typeof args?.path === 'string' && args.path.trim() ? args.path.trim() : undefined;
    calls.push({ id, name, path });
  }
  return calls;
}

export function parseOmpSessionJsonl(raw: string): OmpSessionProjection {
  let title: string | undefined;
  let model: string | undefined;
  let thinkingLevel: string | undefined;
  let provider: string | undefined;
  let createdAt: string | undefined;
  let lastMessageAt: string | undefined;
  let firstPrompt: string | undefined;
  let lastReply: string | undefined;
  let lastError: string | undefined;
  const usage: OmpSessionProjection['usage'] = {};
  const timeline: TimelineEntry[] = [];
  const editedFiles = new Set<string>();
  let toolCallCount = 0;
  let stepCount = 0;
  let seq = 0;

  for (const line of raw.split('\n')) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let parsed: unknown;
    try { parsed = JSON.parse(trimmed); }
    catch { continue; }
    const row = asRecord(parsed);
    if (!row) continue;

    const type = row.type;
    const at = isoTime(row.timestamp) ?? isoTime(row.updatedAt);

    if (type === 'session') {
      createdAt ??= at;
      continue;
    }
    if (type === 'title' && typeof row.title === 'string' && row.title.trim()) {
      title = row.title.trim();
      continue;
    }
    if (type === 'model_change' && typeof row.model === 'string' && row.model.trim()) {
      model = row.model.trim();
      continue;
    }
    if (type === 'thinking_level_change' && typeof row.thinkingLevel === 'string' && row.thinkingLevel.trim()) {
      thinkingLevel = row.thinkingLevel.trim();
      continue;
    }
    if (type !== 'message') continue;

    const msg = asRecord(row.message);
    if (!msg) continue;
    const role = msg.role;
    const msgAt = isoTime(msg.timestamp) ?? at ?? createdAt ?? new Date(0).toISOString();

    if (role === 'user') {
      const text = extractText(msg.content);
      if (!text) continue;
      firstPrompt ??= text;
      lastMessageAt = msgAt;
      timeline.push({ id: `omp-${++seq}`, at: msgAt, kind: 'user', text });
      continue;
    }

    if (role === 'assistant') {
      if (typeof msg.provider === 'string' && msg.provider.trim()) provider = msg.provider.trim();
      if (typeof msg.model === 'string' && msg.model.trim()) model = msg.model.trim();
      const duration = nonNegInt(msg.duration);
      if (duration !== undefined) usage.lastTurnDurationMs = duration;

      const u = asRecord(msg.usage);
      if (u) {
        const input = nonNegInt(u.input ?? u.inputTokens);
        const output = nonNegInt(u.output ?? u.outputTokens);
        const cached = nonNegInt(u.cacheRead ?? u.cachedInputTokens);
        const costObj = asRecord(u.cost);
        const totalCost = nonNegNumber(costObj?.total ?? u.totalCostUsd);
        if (input !== undefined) usage.inputTokens = input;
        if (output !== undefined) usage.outputTokens = output;
        if (cached !== undefined) usage.cachedTokens = cached;
        if (totalCost !== undefined) usage.totalCostUsd = totalCost;
      }

      const ctx = asRecord(msg.contextSnapshot);
      const ratio = nonNegNumber(ctx?.ratio ?? ctx?.usageRatio);
      if (ratio !== undefined) usage.contextRatio = Math.min(1, ratio);
      else {
        const used = nonNegNumber(ctx?.usedTokens ?? ctx?.tokens);
        const max = nonNegNumber(ctx?.maxTokens ?? ctx?.contextWindow);
        if (used !== undefined && max !== undefined && max > 0) usage.contextRatio = Math.min(1, used / max);
      }

      const calls = extractToolCalls(msg.content);
      for (const call of calls) {
        toolCallCount += 1;
        stepCount += 1;
        if (call.path && (call.name === 'edit' || call.name === 'write')) {
          editedFiles.add(call.path);
        }
        timeline.push({
          id: `omp-${++seq}`,
          at: msgAt,
          kind: 'tool',
          title: call.path ? `${call.name} ${call.path}` : call.name,
          status: 'completed',
        });
      }

      const text = extractText(msg.content);
      if (text) {
        lastReply = text;
        lastMessageAt = msgAt;
        stepCount += 1;
        timeline.push({ id: `omp-${++seq}`, at: msgAt, kind: 'assistant', text });
      }
      if (msg.stopReason === 'error') {
        const errText = typeof msg.errorMessage === 'string' && msg.errorMessage.trim()
          ? msg.errorMessage.trim()
          : 'Turn ended with an error.';
        lastError = errText;
        timeline.push({ id: `omp-${++seq}`, at: msgAt, kind: 'error', text: errText });
      } else if (text) {
        lastError = undefined;
      }
      continue;
    }

    if (role === 'toolResult' && msg.isError === true) {
      const toolName = typeof msg.toolName === 'string' && msg.toolName.trim() ? msg.toolName.trim() : 'tool';
      const text = extractText(msg.content);
      timeline.push({
        id: `omp-${++seq}`,
        at: msgAt,
        kind: 'error',
        title: `${toolName} failed`,
        text: text ?? 'Tool returned an error.',
      });
    }
  }

  const trimmedTimeline = timeline.length > MAX_TIMELINE_ENTRIES
    ? timeline.slice(timeline.length - MAX_TIMELINE_ENTRIES)
    : timeline;

  return {
    title,
    model,
    thinkingLevel,
    provider,
    createdAt,
    lastMessageAt,
    firstPrompt,
    lastReply,
    lastError,
    usage,
    workSummary: {
      stepCount,
      toolCallCount,
      editedFileCount: editedFiles.size,
      linesAdded: 0,
      linesRemoved: 0,
      files: [...editedFiles].map((path) => ({ path, linesAdded: 0, linesRemoved: 0 })),
    },
    timeline: trimmedTimeline,
  };
}

export function createOmpSessionReader() {
  const cache = new Map<string, CacheEntry>();

  return async (filePath: string): Promise<OmpSessionProjection | undefined> => {
    try {
      const info = await stat(filePath);
      if (!info.isFile() || info.size > MAX_FILE_BYTES) return undefined;
      const hit = cache.get(filePath);
      if (hit && hit.mtimeMs === info.mtimeMs && hit.size === info.size) {
        return hit.projection;
      }
      const raw = await readFile(filePath, 'utf8');
      const projection = parseOmpSessionJsonl(raw);
      cache.set(filePath, { mtimeMs: info.mtimeMs, size: info.size, projection });
      if (cache.size > 64) {
        const oldest = cache.keys().next();
        if (!oldest.done) cache.delete(oldest.value);
      }
      return projection;
    } catch {
      return undefined;
    }
  };
}
