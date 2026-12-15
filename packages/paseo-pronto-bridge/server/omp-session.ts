import { open, readFile, stat } from 'node:fs/promises';
import { compactError, type TimelineEntry, type WorkSummary } from './work.js';

export interface PendingAskQuestion {
  id: string;
  prompt: string;
  options: string[];
  multiple: boolean;
}

export interface PendingAsk {
  prompt: string;
  requestedAt: string;
  callId: string;
  questions: PendingAskQuestion[];
}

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
  pendingAsk?: PendingAsk;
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

type CacheEntry = { mtimeMs: number; size: number; projection: OmpSessionProjection; state: OmpSessionParserState };

// Guard against pathological files, not real sessions: live agent transcripts reach tens of
// MB, and the reader parses growth incrementally, so the full-file cost is paid only once.
const MAX_FILE_BYTES = 64 * 1024 * 1024;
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

function decodeHtmlEntities(raw: string): string {
  return raw
    .replace(/&nbsp;/gi, ' ')
    .replace(/&amp;/gi, '&')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&#(\d+);/g, (_, code) => {
      const n = Number(code);
      return Number.isFinite(n) && n > 0 ? String.fromCodePoint(n) : '';
    });
}

function stripHtml(html: string | undefined): string | undefined {
  if (!html) return undefined;
  const text = decodeHtmlEntities(
    html
      .replace(/<(script|style|svg)[\s\S]*?<\/\1>/gi, ' ')
      .replace(/<[^>]+>/g, ' '),
  )
    .replace(/\s+([,.!?;:])/g, '$1')
    .replace(/\s+/g, ' ')
    .trim();
  return text ? clampText(text) : undefined;
}

function parseTagAttrs(rawAttrs: string): Record<string, string> {
  const attrs: Record<string, string> = {};
  const attrRe = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
  let match: RegExpExecArray | null;
  while ((match = attrRe.exec(rawAttrs)) !== null) {
    const key = match[1]!.toLowerCase();
    const value = match[2] ?? match[3] ?? match[4] ?? '';
    attrs[key] = decodeHtmlEntities(value);
  }
  return attrs;
}

function humanizeFieldName(name: string): string {
  const spaced = name.replace(/[_-]+/g, ' ').replace(/([a-z])([A-Z])/g, '$1 $2').trim();
  return spaced ? spaced[0]!.toUpperCase() + spaced.slice(1) : 'Question';
}

/// Parses an omp `ask` HTML `<form>` into structured Pronto questions (radios, checkboxes,
/// selects, booldecks, text/number inputs) plus a concise summary without duplicating prompts.
export function parseAskHtmlForm(
  html: string | undefined,
  intent: string | undefined,
): { summary: string; questions: PendingAskQuestion[] } {
  const cleanIntent = intent?.trim() || undefined;
  if (!html || !html.trim()) {
    const fallback = cleanIntent ?? 'The agent asked a question in the terminal.';
    return {
      summary: fallback,
      questions: [{ id: 'q1', prompt: fallback, options: [], multiple: false }],
    };
  }

  const questions: PendingAskQuestion[] = [];
  const nextId = () => `q${questions.length + 1}`;
  const contextParagraphs: string[] = [];

  // Strip code/svg/pre blocks from plain paragraph scanning while keeping structure intact.
  const sanitized = html.replace(/<(script|style|svg)[\s\S]*?<\/\1>/gi, ' ');

  // 1. Booldeck (<booldeck yes="..." no="..."><card name="...">...</card></booldeck>)
  const booldeckMatch = /<booldeck\b([^>]*)>([\s\S]*?)<\/booldeck>/i.exec(sanitized);
  if (booldeckMatch) {
    const deckAttrs = parseTagAttrs(booldeckMatch[1] ?? '');
    const yesLabel = deckAttrs.yes?.trim() || 'Yes';
    const noLabel = deckAttrs.no?.trim() || 'No';
    const deckBody = booldeckMatch[2] ?? '';
    const beforeDeck = sanitized.slice(0, booldeckMatch.index);
    const intro = stripHtml(beforeDeck);
    if (intro) contextParagraphs.push(intro);

    const cardRe = /<card\b([^>]*)>([\s\S]*?)<\/card>/gi;
    let cardMatch: RegExpExecArray | null;
    while ((cardMatch = cardRe.exec(deckBody)) !== null) {
      const attrs = parseTagAttrs(cardMatch[1] ?? '');
      const cardInner = (cardMatch[2] ?? '').replace(/<pre\b[^>]*>[\s\S]*?<\/pre>/gi, ' ');
      const prompt = stripHtml(cardInner) ?? (attrs.name ? humanizeFieldName(attrs.name) : undefined);
      if (prompt) {
        questions.push({ id: nextId(), prompt, options: [yesLabel, noLabel], multiple: false });
      }
    }
    const summary = contextParagraphs[0] ?? cleanIntent ?? questions[0]?.prompt ?? 'Question';
    if (questions.length > 0) return { summary, questions };
  }

  // Helper to collect radio/checkbox/select/text controls from a fragment.
  const parseControlGroup = (fragment: string, fallbackPrompt?: string) => {
    // Track radio/checkbox groups by `name` in document order.
    type ChoiceGroup = { kind: 'radio' | 'checkbox'; options: string[]; prompt?: string };
    const choiceGroups = new Map<string, ChoiceGroup>();
    const groupOrder: string[] = [];

    const addChoice = (name: string, kind: 'radio' | 'checkbox', label: string, prompt?: string) => {
      let group = choiceGroups.get(name);
      if (!group) {
        group = { kind, options: [], prompt };
        choiceGroups.set(name, group);
        groupOrder.push(name);
      }
      if (label && !group.options.includes(label)) group.options.push(label);
    };

    // Match <label>...</label> blocks that wrap an input, select, or textarea.
    const labelRe = /<label\b[^>]*>([\s\S]*?)<\/label>/gi;
    let labelMatch: RegExpExecArray | null;
    const consumedNames = new Set<string>();

    while ((labelMatch = labelRe.exec(fragment)) !== null) {
      const inner = labelMatch[1] ?? '';

      const inputMatch = /<input\b([^>]*)\/?>/i.exec(inner);
      if (inputMatch) {
        const attrs = parseTagAttrs(inputMatch[1] ?? '');
        const type = (attrs.type ?? 'text').toLowerCase();
        const name = attrs.name?.trim();
        if (!name || type === 'submit' || type === 'button' || type === 'hidden') continue;
        const labelText = stripHtml(inner.replace(inputMatch[0], ' ')) ?? '';
        consumedNames.add(name);
        if (type === 'radio' || type === 'checkbox') {
          const optionLabel = labelText || attrs.value?.trim() || humanizeFieldName(name);
          addChoice(name, type, optionLabel, fallbackPrompt);
        } else {
          const prompt = labelText || attrs.placeholder?.trim() || fallbackPrompt || humanizeFieldName(name);
          questions.push({ id: nextId(), prompt, options: [], multiple: false });
        }
        continue;
      }

      const selectMatch = /<select\b([^>]*)>([\s\S]*?)<\/select>/i.exec(inner);
      if (selectMatch) {
        const attrs = parseTagAttrs(selectMatch[1] ?? '');
        const name = attrs.name?.trim();
        if (!name) continue;
        consumedNames.add(name);
        const labelText = stripHtml(inner.replace(selectMatch[0], ' ')) ?? fallbackPrompt ?? humanizeFieldName(name);
        const options = extractSelectOptions(selectMatch[2] ?? '');
        questions.push({
          id: nextId(),
          prompt: labelText,
          options,
          multiple: 'multiple' in attrs,
        });
        continue;
      }

      const textareaMatch = /<textarea\b([^>]*)>[\s\S]*?<\/textarea>/i.exec(inner);
      if (textareaMatch) {
        const attrs = parseTagAttrs(textareaMatch[1] ?? '');
        const name = attrs.name?.trim();
        if (!name) continue;
        consumedNames.add(name);
        const labelText = stripHtml(inner.replace(textareaMatch[0], ' '))
          ?? attrs.placeholder?.trim()
          ?? fallbackPrompt
          ?? humanizeFieldName(name);
        questions.push({ id: nextId(), prompt: labelText, options: [], multiple: false });
      }
    }

    // Also catch bare <select> or <textarea> or <input> outside <label>.
    const strippedLabels = fragment.replace(/<label\b[^>]*>[\s\S]*?<\/label>/gi, ' ');
    const bareSelectRe = /<select\b([^>]*)>([\s\S]*?)<\/select>/gi;
    let bareSelect: RegExpExecArray | null;
    while ((bareSelect = bareSelectRe.exec(strippedLabels)) !== null) {
      const attrs = parseTagAttrs(bareSelect[1] ?? '');
      const name = attrs.name?.trim();
      if (!name || consumedNames.has(name)) continue;
      consumedNames.add(name);
      questions.push({
        id: nextId(),
        prompt: fallbackPrompt ?? humanizeFieldName(name),
        options: extractSelectOptions(bareSelect[2] ?? ''),
        multiple: 'multiple' in attrs,
      });
    }

    const bareTextRe = /<(?:textarea|input)\b([^>]*)(?:\/>|>[\s\S]*?<\/textarea>|>)/gi;
    let bareText: RegExpExecArray | null;
    while ((bareText = bareTextRe.exec(strippedLabels)) !== null) {
      const attrs = parseTagAttrs(bareText[1] ?? '');
      const type = (attrs.type ?? 'text').toLowerCase();
      const name = attrs.name?.trim();
      if (!name || consumedNames.has(name) || type === 'submit' || type === 'button' || type === 'hidden') continue;
      if (type === 'radio' || type === 'checkbox') {
        addChoice(name, type, attrs.value?.trim() || humanizeFieldName(name), fallbackPrompt);
      } else {
        consumedNames.add(name);
        questions.push({
          id: nextId(),
          prompt: attrs.placeholder?.trim() || fallbackPrompt || humanizeFieldName(name),
          options: [],
          multiple: false,
        });
      }
    }

    for (const name of groupOrder) {
      const group = choiceGroups.get(name)!;
      if (group.kind === 'checkbox' && group.options.length === 1) {
        questions.push({
          id: nextId(),
          prompt: group.options[0] || group.prompt || humanizeFieldName(name),
          options: ['Yes', 'No'],
          multiple: false,
        });
      } else {
        questions.push({
          id: nextId(),
          prompt: group.prompt || humanizeFieldName(name),
          options: group.options,
          multiple: group.kind === 'checkbox',
        });
      }
    }
  };

  function extractSelectOptions(body: string): string[] {
    const opts: string[] = [];
    const optRe = /<option\b([^>]*)>([\s\S]*?)<\/option>/gi;
    let m: RegExpExecArray | null;
    while ((m = optRe.exec(body)) !== null) {
      const attrs = parseTagAttrs(m[1] ?? '');
      const text = stripHtml(m[2]) ?? attrs.value?.trim();
      if (text && !opts.includes(text)) opts.push(text);
    }
    return opts;
  }

  // 2. Walk top-level <fieldset> blocks and remaining controls in document order.
  const fieldsetRe = /<fieldset\b[^>]*>([\s\S]*?)<\/fieldset>/gi;
  let lastIdx = 0;
  let fsMatch: RegExpExecArray | null;
  let lastContextP: string | undefined;

  const extractParagraphs = (chunk: string) => {
    const pRe = /<p\b[^>]*>([\s\S]*?)<\/p>/gi;
    let pm: RegExpExecArray | null;
    let last: string | undefined;
    while ((pm = pRe.exec(chunk)) !== null) {
      const text = stripHtml(pm[1]);
      if (text) {
        contextParagraphs.push(text);
        last = text;
      }
    }
    return last;
  };

  while ((fsMatch = fieldsetRe.exec(sanitized)) !== null) {
    const between = sanitized.slice(lastIdx, fsMatch.index);
    const prevP = extractParagraphs(between);
    if (prevP) lastContextP = prevP;
    parseControlGroup(between, prevP);

    const fsBody = fsMatch[1] ?? '';
    const legendMatch = /<legend\b[^>]*>([\s\S]*?)<\/legend>/i.exec(fsBody);
    const legend = legendMatch ? stripHtml(legendMatch[1]) : undefined;
    const fsWithoutLegend = legendMatch ? fsBody.replace(legendMatch[0], ' ') : fsBody;
    parseControlGroup(fsWithoutLegend, legend ?? lastContextP ?? cleanIntent);
    lastIdx = fsMatch.index + fsMatch[0].length;
  }

  const tail = sanitized.slice(lastIdx);
  const tailP = extractParagraphs(tail);
  parseControlGroup(tail, tailP ?? cleanIntent);

  if (questions.length > 0) {
    // Prefer a short context intro or intent as summary; avoid repeating a single question verbatim.
    const introContext = contextParagraphs.find((p) => p !== questions[0]?.prompt);
    const summary = cleanIntent ?? introContext ?? questions[0]!.prompt;
    return { summary, questions };
  }

  const fallbackPrompt = cleanIntent ?? stripHtml(sanitized) ?? 'The agent asked a question in the terminal.';
  return {
    summary: fallbackPrompt,
    questions: [{ id: 'q1', prompt: stripHtml(sanitized) ?? fallbackPrompt, options: [], multiple: false }],
  };
}

function extractToolCalls(content: unknown): { id: string; name: string; path?: string; args?: Record<string, unknown> }[] {
  if (!Array.isArray(content)) return [];
  const calls: { id: string; name: string; path?: string; args?: Record<string, unknown> }[] = [];
  for (const item of content) {
    const block = asRecord(item);
    if (!block) continue;
    if (block.type !== 'toolCall' && block.type !== 'tool_use') continue;
    const name = typeof block.name === 'string' && block.name.trim() ? block.name.trim() : undefined;
    if (!name) continue;
    const id = typeof block.id === 'string' && block.id.trim() ? block.id.trim() : `${name}-${calls.length}`;
    const args = asRecord(block.arguments) ?? asRecord(block.input);
    const path = typeof args?.path === 'string' && args.path.trim() ? args.path.trim() : undefined;
    calls.push({ id, name, path, args });
  }
  return calls;
}

/// Incremental JSONL parser: feed chunks in file order (usually only the freshly appended
/// tail of a live session), then call `projection()` for the current view. Also used by
/// `parseOmpSessionJsonl` for a one-shot full parse.
export interface OmpSessionParserState {
  push: (chunks: string[]) => void;
  projection: () => OmpSessionProjection;
}

export function createOmpSessionParser(): OmpSessionParserState {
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
  const toolEntriesByCallId = new Map<string, TimelineEntry>();
  const editedFiles = new Set<string>();
  let toolCallCount = 0;
  let stepCount = 0;
  let seq = 0;
  // `ask` tool calls block the agent until the user answers. The latest ask without a
  // matching toolResult (or any later user message) is the question the pane is parked on.
  let pendingAsk: OmpSessionProjection['pendingAsk'];
  let carry: string | undefined;

  function push(chunks: string[]) {
    const raw = carry !== undefined ? [carry + chunks[0], ...chunks.slice(1)] : chunks;
    carry = undefined;
    if (!raw[raw.length - 1]!.endsWith('\n')) carry = raw.pop();
    for (const chunk of raw) {
      for (const line of chunk.split('\n')) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        let parsed: unknown;
        try { parsed = JSON.parse(trimmed); }
        catch { continue; }
        const row = asRecord(parsed);
        if (!row) continue;
        processRow(row);
      }
    }
  }

  function processRow(row: Record<string, unknown>) {

    const type = row.type;
    const at = isoTime(row.timestamp) ?? isoTime(row.updatedAt);

    if (type === 'session') {
      createdAt ??= at;
      return;
    }
    if (type === 'title' && typeof row.title === 'string' && row.title.trim()) {
      title = row.title.trim();
      return;
    }
    if (type === 'model_change' && typeof row.model === 'string' && row.model.trim()) {
      model = row.model.trim();
      return;
    }
    if (type === 'thinking_level_change' && typeof row.thinkingLevel === 'string' && row.thinkingLevel.trim()) {
      thinkingLevel = row.thinkingLevel.trim();
      return;
    }
    if (type !== 'message') return;

    const msg = asRecord(row.message);
    if (!msg) return;
    const role = msg.role;
    const msgAt = isoTime(msg.timestamp) ?? at ?? createdAt ?? new Date(0).toISOString();

    if (role === 'user') {
      const text = extractText(msg.content);
      if (!text) return;
      firstPrompt ??= text;
      lastMessageAt = msgAt;
      // A user message after a pending ask means the answer arrived out-of-band.
      pendingAsk = undefined;
      timeline.push({ id: `omp-${++seq}`, at: msgAt, kind: 'user', text });
      return;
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
        if (call.name === 'ask') {
          const intent = typeof call.args?.i === 'string' && call.args.i.trim() ? call.args.i.trim() : undefined;
          const html = typeof call.args?.html === 'string' ? call.args.html : undefined;
          const parsedForm = parseAskHtmlForm(html, intent);
          pendingAsk = {
            prompt: parsedForm.summary,
            requestedAt: msgAt,
            callId: call.id,
            questions: parsedForm.questions,
          };
          const askEntry: TimelineEntry = {
            id: `omp-${++seq}`,
            at: msgAt,
            kind: 'tool',
            title: parsedForm.summary ? `ask — ${parsedForm.summary}` : 'ask — waiting for your answer',
            status: 'running',
          };
          timeline.push(askEntry);
          toolEntriesByCallId.set(call.id, askEntry);
          continue;
        }
        const toolEntry: TimelineEntry = {
          id: `omp-${++seq}`,
          at: msgAt,
          kind: 'tool',
          title: call.path ? `${call.name} ${call.path}` : call.name,
          status: 'completed',
        };
        timeline.push(toolEntry);
        toolEntriesByCallId.set(call.id, toolEntry);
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
      return;
    }

    if (role === 'toolResult') {
      const resultId = typeof msg.toolCallId === 'string' ? msg.toolCallId : undefined;
      if (resultId && pendingAsk?.callId === resultId) pendingAsk = undefined;
      const existingTool = resultId ? toolEntriesByCallId.get(resultId) : undefined;
      if (msg.isError === true) {
        const toolName = typeof msg.toolName === 'string' && msg.toolName.trim() ? msg.toolName.trim() : 'tool';
        const text = compactError(extractText(msg.content) ?? 'Tool returned an error.');
        if (existingTool) {
          existingTool.status = 'failed';
          existingTool.text = text;
        } else {
          // Keep routine non-zero tool exit codes as failed tool steps rather than
          // top-level session error banners.
          timeline.push({
            id: `omp-${++seq}`,
            at: msgAt,
            kind: 'tool',
            title: `${toolName} failed`,
            status: 'failed',
            text,
          });
        }
      } else if (existingTool && existingTool.status === 'running') {
        existingTool.status = 'completed';
      }
    }
  }

  function projection(): OmpSessionProjection {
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
      pendingAsk,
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

  return { push, projection };
}

export function parseOmpSessionJsonl(raw: string): OmpSessionProjection {
  const parser = createOmpSessionParser();
  parser.push(raw.endsWith('\n') ? [raw] : [`${raw}\n`]);
  return parser.projection();
}

/// Reads a live omp session JSONL. Long sessions (tens of MB) are re-read incrementally:
/// on growth only the appended tail is parsed and folded into the previous projection, so
/// a 3s poll over an 8MB session costs microseconds instead of a full re-parse stall.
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

      let projection: OmpSessionProjection;
      if (hit && info.size > hit.size && info.size - hit.size < MAX_FILE_BYTES / 2) {
        // Grown in place: parse only the appended tail.
        const handle = await open(filePath, 'r');
        try {
          const tail = Buffer.alloc(info.size - hit.size);
          await handle.read(tail, 0, tail.length, hit.size);
          const parser = hit.state;
          parser.push([tail.toString('utf8')]);
          projection = parser.projection();
        } finally {
          await handle.close();
        }
      } else {
        // New, replaced, or shrank (rotated): full re-parse.
        const parser = createOmpSessionParser();
        const raw = await readFile(filePath, 'utf8');
        parser.push([raw.endsWith('\n') ? raw : `${raw}\n`]);
        projection = parser.projection();
        cache.set(filePath, { mtimeMs: info.mtimeMs, size: info.size, projection, state: parser });
        if (cache.size > 64) {
          const oldest = cache.keys().next();
          if (!oldest.done) cache.delete(oldest.value);
        }
        return projection;
      }

      cache.set(filePath, { mtimeMs: info.mtimeMs, size: info.size, projection, state: hit.state });
      return projection;
    } catch {
      return undefined;
    }
  };
}
