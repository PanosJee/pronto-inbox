import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { promisify } from 'node:util';
import { z } from 'zod';
import { idPattern, type CreateTaskRequest, type PermissionResponse, type TaskAction } from '../shared/wire.js';
import { HttpError } from './http.js';
import { createOmpSessionReader, type OmpSessionProjection } from './omp-session.js';
import type { Feed, PendingPermission } from './projector.js';
import type { RunningAgentCandidate, SummarizableTask } from './summarizer.js';
import { listTaskCreationFolders, resolveFolderTarget, type TaskCreationProject, type TaskCreationService } from './task-creation.js';
import type { TimelineEntry, WorkSummary } from './work.js';

const execFileAsync = promisify(execFile);

export const TERN_TASK_PREFIX = 'tern-';
export const TERN_PROJECT_PREFIX = 'tern-dir-';
export const TERN_PROVIDER_PREFIX = 'tern/';
const KNOWN_AGENTS: Record<string, true> = {
  omp: true, claude: true, codex: true, opencode: true, gemini: true, copilot: true, agy: true, pi: true, aider: true,
};

const KNOWN_SHELLS: Record<string, true> = {
  zsh: true, bash: true, fish: true, sh: true, nu: true, nushell: true, dash: true, ksh: true, tcsh: true, csh: true,
};

const AGENT_MODELS: readonly { id: string; bin: string; label: string }[] = [
  { id: 'tern/omp', bin: 'omp', label: 'omp (Tern)' },
  { id: 'tern/claude', bin: 'claude', label: 'Claude Code (Tern)' },
  { id: 'tern/codex', bin: 'codex', label: 'Codex (Tern)' },
  { id: 'tern/opencode', bin: 'opencode', label: 'OpenCode (Tern)' },
  { id: 'tern/shell', bin: 'zsh', label: 'Shell (Tern)' },
];

const ternBlockSchema = z.object({
  id: z.number().int(),
  title: z.string().nullable().optional(),
  cwd: z.string().nullable().optional(),
  program: z.string().nullable().optional(),
  args: z.array(z.string()).optional(),
  command: z.string().nullable().optional(),
  exited: z.number().int().nullable().optional(),
  focused: z.boolean().optional(),
  live: z.boolean().optional(),
});

const ternTabSchema = z.object({
  id: z.number().int(),
  number: z.number().int().optional(),
  name: z.string().nullable().optional(),
  shown: z.boolean().optional(),
  blocks: z.array(ternBlockSchema),
});

const ternSessionSchema = z.object({
  id: z.number().int(),
  name: z.string(),
  shown: z.boolean().optional(),
  tabs: z.array(ternTabSchema),
});

const ternPaneSchema = z.object({
  pane: z.number().int(),
  program: z.string().nullable().optional(),
  args: z.array(z.string()).optional(),
  cwd: z.string().nullable().optional(),
  exited: z.number().int().nullable().optional(),
  title: z.string().nullable().optional(),
  omp_session_file: z.string().nullable().optional(),
  quiet_ms: z.number().nonnegative().optional(),
  working: z.boolean().optional(),
});

const ternInspectSchema = z.object({
  sessions: z.array(ternSessionSchema).default([]),
  panes: z.array(ternPaneSchema).default([]),
});

const ternProcessSchema = z.object({
  pane: z.number().int(),
  foreground: z.object({
    pid: z.number().int().optional(),
    name: z.string().optional(),
    argv: z.array(z.string()).optional(),
    cwd: z.string().nullable().optional(),
  }).nullable().optional(),
});

export type TernInspect = z.output<typeof ternInspectSchema>;
type TernPane = z.output<typeof ternPaneSchema>;
type TernSession = z.output<typeof ternSessionSchema>;

export type CommandRunner = (
  command: string,
  args: readonly string[],
  options?: { timeout?: number; maxBuffer?: number; signal?: AbortSignal; cwd?: string },
) => Promise<{ stdout: string; stderr: string }>;

export interface TernAdapterOptions {
  hostId: string;
  stateFile?: string;
  ternBin?: string;
  includeShells?: boolean;
  pollIntervalMs?: number;
  run?: CommandRunner;
  spawnEvents?: (bin: string) => ChildProcess | undefined;
  git?: (cwd: string) => Promise<{ branch?: string; gitAhead?: number; gitBehind?: number; gitDirty?: boolean }>;
  askDismissDelayMs?: number;
  readOmpSession?: (path: string) => Promise<OmpSessionProjection | undefined>;
  now?: () => Date;
  onChange?: (feed: Feed) => void;
  onTurnStarted?: (event: { hostId: string; taskId: string; turnStartedAt: string }) => void;
  onTurnFinished?: (event: { hostId: string; taskId: string; turnEndedAt: string; outcome: 'completed' | 'failed' | 'canceled' }) => void;
}

type PersistedState = {
  archived: Record<string, true>;
  readKeys: Record<string, string>;
  createdRequests: Record<string, { targetKey: string; provider: string; prompt: string; taskId: string }>;
};

type PaneTracking = {
  paneId: number;
  sessionId: number;
  sessionName: string;
  pane: TernPane;
  foregroundName?: string;
  createdAt: string;
  updatedAt: string;
  turnStartedAt?: string;
  turnEndedAt?: string;
  turnCount: number;
  wasWorking: boolean;
  omp?: OmpSessionProjection;
  git?: { branch?: string; gitAhead?: number; gitBehind?: number; gitDirty?: boolean };
  diffStat?: { linesAdded: number; linesRemoved: number; files: { path: string; linesAdded: number; linesRemoved: number }[] };
  createdByPronto?: boolean;
};

type TaskSummary = Feed['lanes']['waiting'][number];

export type TernTaskDetail = SummarizableTask & TaskSummary & {
  properties: NonNullable<SummarizableTask['properties']> & {
    gitAhead?: number;
    gitBehind?: number;
    gitDirty?: boolean;
    labels: { name: string; color?: string }[];
  };
  usage: {
    contextRatio?: number;
    inputTokens?: number;
    cachedTokens?: number;
    outputTokens?: number;
    totalCostUsd?: number;
    lastTurnDurationMs?: number;
  };
  activity: {
    createdAt: string;
    lastMessageAt?: string;
    turnStartedAt?: string;
    waitingSince?: string;
    lastErrorAt?: string;
  };
  workSummary: WorkSummary;
  subtasks: TaskSummary[];
  timeline: TimelineEntry[];
};

export interface TernAdapter {
  isTernTaskId(id: string): boolean;
  isTernProjectId(id: string): boolean;
  isAvailable(): boolean;
  version(): string | undefined;
  feed(): Feed;
  runningAgents(): RunningAgentCandidate[];
  hasTask(id: string): boolean;
  detail(id: string): Promise<TernTaskDetail | undefined>;
  action(id: string, action: TaskAction): Promise<void>;
  permission(id: string, response: PermissionResponse): Promise<void>;
  taskCreation: TaskCreationService;
  refresh(): Promise<boolean>;
  start(): Promise<void>;
  stop(): Promise<void>;
}

const defaultRunner: CommandRunner = async (command, args, options) => {
  const { stdout, stderr } = await execFileAsync(command, [...args], {
    timeout: options?.timeout ?? 5_000,
    maxBuffer: options?.maxBuffer ?? 2 * 1024 * 1024,
    signal: options?.signal,
    cwd: options?.cwd,
    windowsHide: true,
  });
  return { stdout: String(stdout), stderr: String(stderr) };
};

/// Shared helper used by both the Paseo plugin authority and the standalone server so Tern
/// question answers follow the exact same dismissal + delivery path.
export async function respondToTernPermission(
  tern: TernAdapter,
  response: PermissionResponse,
  permissionId?: string,
): Promise<void> {
  await tern.permission(permissionId ?? '', response);
}

export function parseGitNumstat(stdout: string): { linesAdded: number; linesRemoved: number; files: { path: string; linesAdded: number; linesRemoved: number }[] } {
  let linesAdded = 0;
  let linesRemoved = 0;
  const files: { path: string; linesAdded: number; linesRemoved: number }[] = [];
  for (const line of stdout.split('\n')) {
    if (!line.trim()) continue;
    const parts = line.split('\t');
    if (parts.length < 3) continue;
    const added = Number.parseInt(parts[0]!, 10);
    const removed = Number.parseInt(parts[1]!, 10);
    const path = parts.slice(2).join('\t').trim();
    if (!path) continue;
    const a = Number.isFinite(added) && added >= 0 ? added : 0;
    const r = Number.isFinite(removed) && removed >= 0 ? removed : 0;
    linesAdded += a;
    linesRemoved += r;
    files.push({ path, linesAdded: a, linesRemoved: r });
  }
  return { linesAdded, linesRemoved, files };
}

const PRIVATE_USE_GLYPHS = /[\uE000-\uF8FF]|[\u{F0000}-\u{FFFFD}]|[\u{100000}-\u{10FFFD}]/gu;

function cleanTitle(input: string | null | undefined): string | undefined {
  if (!input) return undefined;
  const cleaned = input.replace(PRIVATE_USE_GLYPHS, '').replace(/\s+/g, ' ').trim();
  return cleaned || undefined;
}

function stripAnsi(input: string): string {
  return input
    .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, '')
    .replace(/\x1b[@-Z\\-_]/g, '')
    .replace(/\r\n/g, '\n');
}

function normalizeProcessName(raw?: string | null): string | undefined {
  if (!raw) return undefined;
  const base = basename(raw.trim()).replace(/^-/, '').toLowerCase();
  return base || undefined;
}

function detectHarness(pane: TernPane, foregroundName?: string): string {
  if (pane.omp_session_file) return 'omp';
  const fg = normalizeProcessName(foregroundName);
  if (fg && KNOWN_AGENTS[fg]) return fg;
  const titleToken = pane.title?.trim().toLowerCase().split(/[\s:/-]+/, 1)[0];
  if (titleToken && KNOWN_AGENTS[titleToken]) return titleToken;
  const prog = normalizeProcessName(pane.program);
  if (prog && KNOWN_AGENTS[prog]) return prog;
  return 'tern';
}

function isAgentOrActivePane(pane: TernPane, foregroundName: string | undefined, includeShells: boolean, createdByPronto: boolean): boolean {
  if (createdByPronto || includeShells) return true;
  if (pane.omp_session_file) return true;
  if (pane.working === true) return true;
  if (pane.exited != null && pane.exited !== 0) return true;
  const fg = normalizeProcessName(foregroundName);
  if (fg && KNOWN_AGENTS[fg]) return true;
  const prog = normalizeProcessName(pane.program);
  if (prog && !KNOWN_SHELLS[prog]) return true;
  const titleToken = pane.title?.trim().toLowerCase().split(/[\s:/-]+/, 1)[0];
  if (titleToken && KNOWN_AGENTS[titleToken]) return true;
  return false;
}

function projectNameForCwd(cwd?: string | null): string | undefined {
  if (!cwd) return undefined;
  const cleaned = cwd.replace(/\/+$/, '');
  if (!cleaned || cleaned === '/') return undefined;
  return basename(cleaned) || undefined;
}

function makeTaskId(paneId: number): string {
  return `${TERN_TASK_PREFIX}${paneId}`;
}

function parsePaneId(taskId: string): number | undefined {
  if (!taskId.startsWith(TERN_TASK_PREFIX)) return undefined;
  const raw = taskId.slice(TERN_TASK_PREFIX.length);
  if (!/^\d+$/.test(raw)) return undefined;
  const id = Number(raw);
  return Number.isSafeInteger(id) && id > 0 ? id : undefined;
}

function makeTernProjectId(dirPath: string): string {
  return `${TERN_PROJECT_PREFIX}${Buffer.from(dirPath, 'utf8').toString('base64url')}`;
}

export function mergeFeeds(hostId: string, feeds: readonly Feed[], now = new Date().toISOString()): Feed {
  const waiting: TaskSummary[] = [];
  const running: TaskSummary[] = [];
  const review: TaskSummary[] = [];
  const done: TaskSummary[] = [];
  const pendingPermissions: Feed['pendingPermissions'] = [];
  let archived = 0;
  let doneCount = 0;

  for (const feed of feeds) {
    waiting.push(...feed.lanes.waiting);
    running.push(...feed.lanes.running);
    review.push(...feed.lanes.review);
    done.push(...feed.lanes.done);
    pendingPermissions.push(...feed.pendingPermissions);
    archived += feed.counts.archived;
    doneCount += feed.counts.done;
  }

  waiting.sort((a, b) => (a.waitingSince ?? now).localeCompare(b.waitingSince ?? now) || a.id.localeCompare(b.id));
  running.sort((a, b) => (a.turnStartedAt ?? now).localeCompare(b.turnStartedAt ?? now) || a.id.localeCompare(b.id));
  review.sort((a, b) => (b.turnEndedAt ?? b.turnStartedAt ?? '').localeCompare(a.turnEndedAt ?? a.turnStartedAt ?? '') || a.id.localeCompare(b.id));
  done.sort((a, b) => {
    const aArch = a.lane === 'archived' ? 1 : 0;
    const bArch = b.lane === 'archived' ? 1 : 0;
    if (aArch !== bArch) return aArch - bArch;
    return (b.turnEndedAt ?? b.turnStartedAt ?? '').localeCompare(a.turnEndedAt ?? a.turnStartedAt ?? '') || a.id.localeCompare(b.id);
  });
  pendingPermissions.sort((a, b) => a.requestedAt.localeCompare(b.requestedAt) || a.id.localeCompare(b.id) || a.agentId.localeCompare(b.agentId));

  return {
    hostId,
    generatedAt: now,
    counts: {
      waiting: waiting.length,
      running: running.length,
      review: review.length,
      done: doneCount,
      archived,
    },
    lanes: { waiting, running, review, done },
    pendingPermissions,
  };
}

export function createTernAdapter(options: TernAdapterOptions): TernAdapter {
  const run = options.run ?? defaultRunner;
  const ternBin = options.ternBin ?? process.env.TERN_BIN ?? 'tern';
  const includeShells = options.includeShells ?? false;
  const pollIntervalMs = options.pollIntervalMs ?? 3_000;
  const askDismissDelayMs = options.askDismissDelayMs ?? 250;
  const now = options.now ?? (() => new Date());
  const sleep = (ms: number) => ms > 0 ? new Promise<void>((r) => setTimeout(r, ms)) : Promise.resolve();
  const readOmpSession = options.readOmpSession ?? createOmpSessionReader();

  const abort = new AbortController();
  const panes = new Map<number, PaneTracking>();
  let sessions: TernSession[] = [];
  let available = false;
  let lastFailureAt = 0;
  let ternVersion: string | undefined;
  let pollTimer: NodeJS.Timeout | undefined;
  let eventChild: ChildProcess | undefined;
  let refreshInFlight: Promise<boolean> | undefined;
  let lastDigest = '';
  let state: PersistedState = { archived: {}, readKeys: {}, createdRequests: {} };
  let stateLoaded = false;

  async function loadState() {
    if (stateLoaded || !options.stateFile) { stateLoaded = true; return; }
    stateLoaded = true;
    try {
      const raw = JSON.parse(await readFile(options.stateFile, 'utf8')) as Partial<PersistedState>;
      state = {
        archived: raw.archived && typeof raw.archived === 'object' ? raw.archived : {},
        readKeys: raw.readKeys && typeof raw.readKeys === 'object' ? raw.readKeys : {},
        createdRequests: raw.createdRequests && typeof raw.createdRequests === 'object' ? raw.createdRequests : {},
      };
    } catch {
      state = { archived: {}, readKeys: {}, createdRequests: {} };
    }
  }

  async function saveState() {
    if (!options.stateFile) return;
    await mkdir(dirname(options.stateFile), { recursive: true });
    const tmp = `${options.stateFile}.${process.pid}.tmp`;
    await writeFile(tmp, JSON.stringify(state, null, 2), 'utf8');
    await rename(tmp, options.stateFile);
  }

  function turnKeyFor(entry: PaneTracking): string {
    return `${entry.turnCount}:${entry.turnEndedAt ?? entry.omp?.lastMessageAt ?? entry.createdAt}`;
  }

  function pendingPermissionFor(entry: PaneTracking, taskId: string, isArchived: boolean): PendingPermission | undefined {
    const ask = !isArchived ? entry.omp?.pendingAsk : undefined;
    if (!ask) return undefined;
    const callSuffix = createHash('sha256').update(ask.callId).digest('hex').slice(0, 12);
    const questions = ask.questions.length > 0
      ? ask.questions
      : [{ id: 'q1', prompt: ask.prompt, options: [], multiple: false }];
    return {
      id: `ask-${taskId}-${callSuffix}`,
      agentId: taskId,
      hostId: options.hostId,
      requestedAt: ask.requestedAt,
      kind: 'question',
      summary: ask.prompt,
      questions,
    };
  }

  function summaryFor(entry: PaneTracking): TaskSummary {
    const taskId = makeTaskId(entry.paneId);
    const working = entry.pane.working === true;
    const exitedCode = entry.pane.exited;
    const failed = exitedCode != null && exitedCode !== 0 || Boolean(entry.omp?.lastError && !working);
    const isArchived = Boolean(state.archived[taskId]) && !working;
    const readMarker = state.readKeys[taskId];
    const currentTurnKey = turnKeyFor(entry);
    const hasFinishedTurn = Boolean(entry.turnEndedAt || entry.omp?.lastReply || failed);
    const unread = !isArchived && (readMarker === 'unread' || (hasFinishedTurn && readMarker !== currentTurnKey));

    const topPermission = pendingPermissionFor(entry, taskId, isArchived);
    const awaitingAnswer = Boolean(topPermission);
    const lane: TaskSummary['lane'] = isArchived
      ? 'archived'
      : awaitingAnswer
        ? 'waiting'
        : working
          ? 'running'
          : unread || failed
            ? 'review'
            : 'done';

    const status: TaskSummary['status'] = isArchived
      ? 'archived'
      : awaitingAnswer
        ? 'waitingPermission'
        : working
          ? 'running'
          : failed
            ? 'failed'
            : entry.turnEndedAt || entry.omp?.lastReply
              ? 'completed'
              : 'idle';

    const harness = detectHarness(entry.pane, entry.foregroundName);
    const title = cleanTitle(entry.omp?.title)
      || cleanTitle(entry.omp?.firstPrompt ? entry.omp.firstPrompt.split('\n', 1)[0]!.slice(0, 80) : undefined)
      || cleanTitle(entry.pane.title)
      || `${harness} · ${projectNameForCwd(entry.pane.cwd) ?? entry.sessionName}`;

    const lastError = exitedCode != null && exitedCode !== 0
      ? `Process exited with status ${exitedCode}.`
      : entry.omp?.lastError;

    return {
      id: taskId,
      hostId: options.hostId,
      lane,
      status,
      failed,
      title,
      projectName: projectNameForCwd(entry.pane.cwd) ?? entry.sessionName,
      workspaceName: entry.git?.branch ?? entry.sessionName,
      provider: harness,
      model: entry.omp?.model,
      thinkingLevel: entry.omp?.thinkingLevel,
      mode: undefined,
      turnStartedAt: entry.turnStartedAt,
      turnEndedAt: !working && !awaitingAnswer ? (entry.turnEndedAt ?? entry.omp?.lastMessageAt) : undefined,
      waitingSince: topPermission?.requestedAt,
      contextUsageRatio: entry.omp?.usage.contextRatio,
      subtaskCounts: { running: 0, waiting: 0, failed: 0, done: 0 },
      parentId: undefined,
      isSubagentReadOnly: false,
      unread,
      topPermission,
      lastError,
      linesAdded: entry.diffStat?.linesAdded,
      linesRemoved: entry.diffStat?.linesRemoved,
    };
  }

  function buildFeed(): Feed {
    const timestamp = now().toISOString();
    const waiting: TaskSummary[] = [];
    const running: TaskSummary[] = [];
    const review: TaskSummary[] = [];
    const done: TaskSummary[] = [];
    let archived = 0;

    const permissions: Feed['pendingPermissions'] = [];
    for (const entry of panes.values()) {
      if (!isAgentOrActivePane(entry.pane, entry.foregroundName, includeShells, Boolean(entry.createdByPronto))) {
        continue;
      }
      const item = summaryFor(entry);
      if (item.lane === 'waiting') {
        waiting.push(item);
        if (item.topPermission) {
          permissions.push(item.topPermission);
        }
      }
      else if (item.lane === 'running') running.push(item);
      else if (item.lane === 'review') review.push(item);
      else {
        done.push(item);
        if (item.lane === 'archived') archived += 1;
      }
    }

    return {
      hostId: options.hostId,
      generatedAt: timestamp,
      counts: {
        waiting: waiting.length,
        running: running.length,
        review: review.length,
        done: done.length - archived,
        archived,
      },
      lanes: { waiting, running, review, done },
      pendingPermissions: permissions,
    };
  }

  function emitIfChanged() {
    const feed = buildFeed();
    const digest = JSON.stringify({ counts: feed.counts, lanes: feed.lanes, pendingPermissions: feed.pendingPermissions });
    if (digest !== lastDigest) {
      lastDigest = digest;
      options.onChange?.(feed);
    }
  }

  async function detectAvailableModels(): Promise<{ id: string; label: string }[]> {
    const found: { id: string; label: string }[] = [];
    await Promise.all(AGENT_MODELS.map(async (entry) => {
      try {
        await run('which', [entry.bin], { timeout: 1_500, signal: abort.signal });
        found.push({ id: entry.id, label: entry.label });
      } catch {
        // Binary not installed on PATH; skip.
      }
    }));
    // Preserve canonical ordering.
    const set = new Set(found.map((item) => item.id));
    return AGENT_MODELS.filter((item) => set.has(item.id)).map(({ id, label }) => ({ id, label }));
  }

  async function readDiffStat(cwd: string) {
    try {
      const { stdout } = await run('git', ['--no-optional-locks', 'diff', '--numstat'], {
        cwd,
        timeout: 2_000,
        signal: abort.signal,
      });
      return parseGitNumstat(stdout);
    } catch {
      return undefined;
    }
  }

  async function refreshOnce(): Promise<boolean> {
    if (abort.signal.aborted) return false;
    await loadState();
    let parsed: TernInspect;
    try {
      const { stdout } = await run(ternBin, ['inspect', '--json'], { timeout: 10_000, signal: abort.signal });
      const raw = JSON.parse(stdout);
      const checked = ternInspectSchema.safeParse(raw);
      if (!checked.success) {
        console.error('[tern] inspect schema mismatch:', JSON.stringify(checked.error.issues).slice(0, 400));
        return false;
      }
      parsed = checked.data;
      if (lastFailureAt) console.error(`[tern] inspect recovered after ${Date.now() - lastFailureAt}ms`);
      available = true;
      lastFailureAt = 0;
    } catch (error) {
      if (!lastFailureAt) lastFailureAt = Date.now();
      available = false;
      let codeSuffix = '';
      if (error && typeof error === 'object' && 'code' in error) codeSuffix = ` code=${String(error.code)}`;
      const detail = `${error instanceof Error ? `${error.name}: ${error.message}` : String(error)}${codeSuffix}`;
      let stderr = '';
      if (error && typeof error === 'object' && 'stderr' in error && typeof error.stderr === 'string') {
        stderr = error.stderr.slice(0, 300);
      }
      console.error(`[tern] ${new Date().toISOString()} inspect failed: ${detail}${stderr ? ` :: ${stderr}` : ''}`);
      // A single failed inspect (tern busy, or killed while the daemon is under load) must NOT
      // wipe the fleet: keep serving the last known panes so tasks don't vanish from Pronto.
      // Mark unavailable so clients can show "stale", and retry on the next poll tick.
      if (lastFailureAt && Date.now() - lastFailureAt > 30_000) {
        // Persistently down (>30s): assume the tern daemon actually restarted/cleared.
        panes.clear();
        sessions = [];
        emitIfChanged();
      }
      return false;
    }

    sessions = parsed.sessions;
    const paneToSession = new Map<number, { id: number; name: string }>();
    for (const session of parsed.sessions) {
      for (const tab of session.tabs) {
        for (const block of tab.blocks) {
          paneToSession.set(block.id, { id: session.id, name: session.name });
        }
      }
    }

    const stamp = now().toISOString();
    const seen = new Set<number>();

    await Promise.all(parsed.panes.map(async (pane) => {
      if (!idPattern.test(makeTaskId(pane.pane))) return;
      seen.add(pane.pane);
      const sessionInfo = paneToSession.get(pane.pane) ?? { id: 0, name: 'Tern' };
      const existing = panes.get(pane.pane);

      // Probe foreground process for non-omp panes so we detect claude/codex/opencode/etc.
      let foregroundName = existing?.foregroundName;
      if (!pane.omp_session_file) {
        try {
          const { stdout } = await run(ternBin, ['process', String(pane.pane), '--json'], { timeout: 1_500, signal: abort.signal });
          const proc = ternProcessSchema.safeParse(JSON.parse(stdout));
          if (proc.success) foregroundName = proc.data.foreground?.name;
        } catch {
          // Optional enrichment.
        }
      }

      const omp = pane.omp_session_file ? await readOmpSession(pane.omp_session_file) : undefined;
      const working = pane.working === true;
      const wasWorking = existing?.wasWorking ?? false;
      let turnStartedAt = existing?.turnStartedAt;
      let turnEndedAt = existing?.turnEndedAt;
      let turnCount = existing?.turnCount ?? 0;

      if (working && !wasWorking) {
        turnStartedAt = stamp;
        turnEndedAt = undefined;
        turnCount += 1;
        options.onTurnStarted?.({ hostId: options.hostId, taskId: makeTaskId(pane.pane), turnStartedAt });
      } else if (!working && wasWorking) {
        turnEndedAt = stamp;
        const outcome = pane.exited != null && pane.exited !== 0 ? 'failed' : 'completed';
        options.onTurnFinished?.({ hostId: options.hostId, taskId: makeTaskId(pane.pane), turnEndedAt, outcome });
      } else if (working && !turnStartedAt) {
        turnStartedAt = stamp;
      }

      const relevant = isAgentOrActivePane(pane, foregroundName, includeShells, Boolean(existing?.createdByPronto));
      const git = relevant && pane.cwd && options.git ? await options.git(pane.cwd) : existing?.git;
      const diffStat = relevant && pane.cwd ? await readDiffStat(pane.cwd) : existing?.diffStat;

      panes.set(pane.pane, {
        paneId: pane.pane,
        sessionId: sessionInfo.id,
        sessionName: sessionInfo.name,
        pane,
        foregroundName,
        createdAt: existing?.createdAt ?? omp?.createdAt ?? stamp,
        updatedAt: stamp,
        turnStartedAt,
        turnEndedAt,
        turnCount,
        wasWorking: working,
        omp,
        git,
        diffStat,
        createdByPronto: existing?.createdByPronto,
      });
    }));

    for (const id of [...panes.keys()]) {
      if (!seen.has(id)) panes.delete(id);
    }

    emitIfChanged();
    return true;
  }

  let refreshQueued = false;
  function refresh(): Promise<boolean> {
    if (refreshInFlight) {
      refreshQueued = true;
      return refreshInFlight;
    }
    refreshInFlight = (async () => {
      let result = false;
      do {
        refreshQueued = false;
        result = await refreshOnce();
      } while (refreshQueued && !abort.signal.aborted);
      return result;
    })().finally(() => { refreshInFlight = undefined; });
    return refreshInFlight;
  }

  function startEventStream() {
    if (abort.signal.aborted) return;
    try {
      const child = options.spawnEvents
        ? options.spawnEvents(ternBin)
        : spawn(ternBin, ['events'], { stdio: ['ignore', 'pipe', 'ignore'] });
      if (!child) return;
      eventChild = child;
      let buffer = '';
      child.stdout?.on('data', (chunk: Buffer) => {
        buffer += chunk.toString('utf8');
        let idx = buffer.indexOf('\n');
        while (idx !== -1) {
          buffer = buffer.slice(idx + 1);
          void refresh();
          idx = buffer.indexOf('\n');
        }
      });
      child.once('error', () => {
        if (eventChild === child) eventChild = undefined;
      });
      child.once('exit', () => {
        if (eventChild === child) eventChild = undefined;
      });
    } catch {
      // Fall back to polling cleanly.
    }
  }

  async function ternProjects(): Promise<TaskCreationProject[]> {
    const cwds = new Set<string>();
    for (const session of sessions) {
      for (const tab of session.tabs) {
        for (const block of tab.blocks) {
          if (block.cwd) cwds.add(block.cwd);
        }
      }
    }
    for (const entry of panes.values()) {
      if (entry.pane.cwd) cwds.add(entry.pane.cwd);
    }
    const projects = await Promise.all([...cwds].map(async (dirPath) => {
      const isGit = await stat(join(dirPath, '.git')).then(() => true, () => false);
      return {
        id: makeTernProjectId(dirPath),
        name: basename(dirPath) || dirPath,
        path: dirPath,
        kind: isGit ? ('git' as const) : ('directory' as const),
      };
    }));
    return projects.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }) || a.path.localeCompare(b.path));
  }

  const taskCreation: TaskCreationService = {
    async options(target) {
      if (!available) await refresh();
      const projects = await ternProjects();
      if (target && 'projectId' in target) {
        if (!projects.some((project) => project.id === target.projectId)) {
          throw new HttpError(404, 'project_not_found', 'Tern folder not found on this host.');
        }
        return { projects, models: await detectAvailableModels() };
      }
      if (target && 'path' in target) {
        const folder = await resolveFolderTarget(target.path);
        return { projects, models: await detectAvailableModels(), folder };
      }
      return { projects, models: [] };
    },
    async folders(path) {
      return listTaskCreationFolders(path);
    },
    async create(request: CreateTaskRequest) {
      await loadState();
      if (!available) await refresh();
      const projects = await ternProjects();
      let cwd: string | undefined;
      let targetKey: string;

      if (request.projectId !== undefined) {
        const project = projects.find((entry) => entry.id === request.projectId);
        if (!project) throw new HttpError(404, 'project_not_found', 'Tern folder not found on this host.');
        cwd = project.path;
        targetKey = `project:${project.id}`;
      } else if (request.path !== undefined) {
        const folder = await resolveFolderTarget(request.path);
        cwd = folder.path;
        targetKey = `path:${cwd}`;
      } else {
        throw new HttpError(400, 'invalid_request', 'Provide either projectId or path.');
      }

      const existing = state.createdRequests[request.requestId];
      if (existing) {
        if (existing.targetKey === targetKey && existing.provider === request.provider && existing.prompt === request.prompt) {
          return { taskId: existing.taskId };
        }
        throw new HttpError(409, 'request_id_conflict', 'Request ID was already used for a different task.');
      }

      const session = sessions.find((s) => s.tabs.some((t) => t.blocks.some((b) => b.cwd === cwd)))
        ?? sessions.find((s) => s.shown)
        ?? sessions[0];
      if (!session) throw new HttpError(404, 'project_not_found', 'No Tern session found on this host.');

      const availableModels = await detectAvailableModels();
      const model = availableModels.find((m) => m.id === request.provider);
      if (!model) throw new HttpError(400, 'invalid_model', 'Harness is not available in Tern on this host.');

      const args = ['new', 'tab', session.name, '--json'];
      if (cwd) args.push('--cwd', cwd);

      const harnessName = request.provider.slice(TERN_PROVIDER_PREFIX.length);
      if (harnessName !== 'shell') {
        args.push('--', harnessName);
      }

      let newPaneId: number | undefined;
      try {
        const { stdout } = await run(ternBin, args, { timeout: 6_000, signal: abort.signal });
        const created = JSON.parse(stdout) as { id?: number; pane?: number; block?: { id?: number } };
        newPaneId = created.pane ?? created.id ?? created.block?.id;
      } catch {
        throw new HttpError(502, 'task_creation_failed', 'Tern could not create a new tab.');
      }

      if (typeof newPaneId !== 'number' || !Number.isSafeInteger(newPaneId)) {
        await refresh();
        const latest = [...panes.values()].sort((a, b) => b.paneId - a.paneId)[0];
        newPaneId = latest?.paneId;
      }
      if (newPaneId === undefined) {
        throw new HttpError(502, 'task_creation_failed', 'Tern did not return a pane ID.');
      }

      // Send the initial prompt into the newly spawned pane.
      try {
        await run(ternBin, ['send', String(newPaneId), 'text', request.prompt], { timeout: 3_000, signal: abort.signal });
        await run(ternBin, ['send', String(newPaneId), 'keys', 'Enter'], { timeout: 3_000, signal: abort.signal });
      } catch {
        throw new HttpError(502, 'task_creation_failed', 'Tern created the pane but could not deliver the prompt.');
      }

      const taskId = makeTaskId(newPaneId);
      state.createdRequests[request.requestId] = {
        targetKey,
        provider: request.provider,
        prompt: request.prompt,
        taskId,
      };
      await saveState();
      await refresh();
      const tracked = panes.get(newPaneId);
      if (tracked) tracked.createdByPronto = true;
      emitIfChanged();
      return { taskId };
    },
  };

  return {
    isTernTaskId: (id) => parsePaneId(id) !== undefined,
    isTernProjectId: (id) => id.startsWith(TERN_PROJECT_PREFIX),
    isAvailable: () => available,
    version: () => ternVersion,
    feed: buildFeed,
    runningAgents: () => {
      const candidates: RunningAgentCandidate[] = [];
      for (const entry of panes.values()) {
        if (entry.pane.exited != null) continue;
        const harness = detectHarness(entry.pane, entry.foregroundName);
        if (!KNOWN_AGENTS[harness]) continue;
        candidates.push({
          id: makeTaskId(entry.paneId),
          status: entry.pane.working ? 'running' : 'idle',
          provider: harness,
          model: entry.omp?.model,
          cwd: entry.pane.cwd,
          updatedAt: entry.updatedAt,
        });
      }
      return candidates;
    },
    hasTask: (id) => {
      const paneId = parsePaneId(id);
      return paneId !== undefined && panes.has(paneId);
    },
    async detail(id: string) {
      const paneId = parsePaneId(id);
      if (paneId === undefined) return undefined;
      if (!panes.has(paneId)) await refresh();
      const entry = panes.get(paneId);
      if (!entry) return undefined;

      const omp = entry.pane.omp_session_file ? await readOmpSession(entry.pane.omp_session_file) : entry.omp;
      if (omp) entry.omp = omp;

      const gitStatus = entry.pane.cwd && options.git ? await options.git(entry.pane.cwd) : (entry.git ?? {});
      const diffStat = entry.pane.cwd ? await readDiffStat(entry.pane.cwd) : entry.diffStat;
      if (diffStat) entry.diffStat = diffStat;

      const summary = summaryFor(entry);

      let timeline: TimelineEntry[] = omp?.timeline ?? [];
      let lastReply = omp?.lastReply;

      if (!timeline.length) {
        try {
          const { stdout } = await run(ternBin, ['capture', String(paneId), '--surfaces', '--scrollback'], {
            timeout: 3_000,
            maxBuffer: 1024 * 1024,
            signal: abort.signal,
          });
          const cleaned = stripAnsi(stdout).trim();
          const tail = cleaned.length > 8_000 ? `…\n${cleaned.slice(-8_000)}` : cleaned;
          if (tail) {
            lastReply = tail;
            timeline = [{
              id: `tern-cap-${paneId}`,
              at: entry.updatedAt,
              kind: 'assistant',
              title: 'Terminal output',
              text: tail,
            }];
          }
        } catch {
          // Capture unavailable; return empty timeline.
        }
      }

      const workSummary: WorkSummary = omp?.workSummary
        ? {
            ...omp.workSummary,
            linesAdded: diffStat?.linesAdded ?? omp.workSummary.linesAdded,
            linesRemoved: diffStat?.linesRemoved ?? omp.workSummary.linesRemoved,
            editedFileCount: Math.max(omp.workSummary.editedFileCount, diffStat?.files.length ?? 0),
            files: diffStat?.files.length ? diffStat.files : omp.workSummary.files,
          }
        : {
            stepCount: timeline.length,
            toolCallCount: 0,
            editedFileCount: diffStat?.files.length ?? 0,
            linesAdded: diffStat?.linesAdded ?? 0,
            linesRemoved: diffStat?.linesRemoved ?? 0,
            files: diffStat?.files ?? [],
          };

      return {
        ...summary,
        properties: {
          workspaceKind: 'tern',
          directory: entry.pane.cwd ?? undefined,
          ...gitStatus,
          labels: [{ name: `tern:${entry.sessionName}` }],
        },
        usage: omp?.usage ?? {
          lastTurnDurationMs: entry.turnStartedAt && entry.turnEndedAt
            ? Math.max(0, Date.parse(entry.turnEndedAt) - Date.parse(entry.turnStartedAt))
            : undefined,
        },
        activity: {
          createdAt: entry.createdAt,
          lastMessageAt: omp?.lastMessageAt ?? entry.turnEndedAt ?? entry.updatedAt,
          turnStartedAt: summary.turnStartedAt,
          waitingSince: summary.waitingSince,
          lastErrorAt: summary.lastError ? entry.updatedAt : undefined,
        },
        workSummary,
        firstPrompt: omp?.firstPrompt,
        lastReply,
        subtasks: [],
        timeline,
      };
    },
    async action(id: string, action: TaskAction) {
      await loadState();
      const paneId = parsePaneId(id);
      if (paneId === undefined || !panes.has(paneId)) {
        throw new HttpError(404, 'task_not_found', 'Tern pane not found on this host.');
      }
      const entry = panes.get(paneId)!;

      switch (action.action) {
        case 'reply': {
          if (state.archived[id]) {
            throw new HttpError(409, 'pronto_archived', 'Restore the task in Pronto before replying.');
          }
          if (entry.omp?.pendingAsk) {
            await run(ternBin, ['send', String(paneId), 'keys', 'Escape'], { timeout: 3_000, signal: abort.signal });
            await sleep(askDismissDelayMs);
          }
          const sendMode = action.text.includes('\n') ? 'paste' : 'text';
          await run(ternBin, ['send', String(paneId), sendMode, action.text], { timeout: 3_000, signal: abort.signal });
          await run(ternBin, ['send', String(paneId), 'keys', 'Enter'], { timeout: 3_000, signal: abort.signal });
          void refresh();
          return;
        }
        case 'stop': {
          if (entry.pane.working) {
            await run(ternBin, ['send', String(paneId), 'keys', 'Ctrl+c'], { timeout: 3_000, signal: abort.signal });
            void refresh();
          }
          return;
        }
        case 'mark_read': {
          state.readKeys[id] = turnKeyFor(entry);
          await saveState();
          emitIfChanged();
          return;
        }
        case 'keep_unread': {
          state.readKeys[id] = 'unread';
          await saveState();
          emitIfChanged();
          return;
        }
        case 'archive': {
          if (entry.pane.working) {
            throw new HttpError(409, 'task_active', 'Tern pane is currently working.');
          }
          state.archived[id] = true;
          await saveState();
          emitIfChanged();
          return;
        }
        case 'unarchive': {
          delete state.archived[id];
          await saveState();
          emitIfChanged();
          return;
        }
      }
    },
    async permission(permissionId: string, response: PermissionResponse) {
      await loadState();
      const paneId = parsePaneId(response.agentId);
      if (paneId === undefined || !panes.has(paneId)) {
        throw new HttpError(404, 'task_not_found', 'Tern pane not found on this host.');
      }
      const entry = panes.get(paneId)!;
      const currentPermission = pendingPermissionFor(entry, response.agentId, Boolean(state.archived[response.agentId]));
      if (!currentPermission) {
        throw new HttpError(409, 'permission_already_resolved', 'Question is no longer pending.');
      }
      if (permissionId && currentPermission.id !== permissionId) {
        throw new HttpError(409, 'permission_already_resolved', 'Question is no longer pending.');
      }

      // omp's interactive `ask` modal holds pane focus: sending raw text while it is open
      // types into an option's note field instead of submitting. Dismiss the modal with a
      // single Escape so focus returns to omp's composer, then deliver the structured answer.
      await run(ternBin, ['send', String(paneId), 'keys', 'Escape'], { timeout: 3_000, signal: abort.signal });

      if (response.behavior === 'deny') {
        const reason = response.message?.trim();
        if (reason) {
          await sleep(askDismissDelayMs);
          await run(ternBin, ['send', String(paneId), 'paste', `[Declined in Pronto] ${reason}`], { timeout: 3_000, signal: abort.signal });
          await sleep(Math.min(askDismissDelayMs, 100));
          await run(ternBin, ['send', String(paneId), 'keys', 'Enter'], { timeout: 3_000, signal: abort.signal });
        }
        void refresh();
        return;
      }

      // Format answers in exact question document order so the agent receives a clear,
      // unambiguous reply regardless of client dictionary iteration order.
      const questions = currentPermission.questions ?? [];
      const parts: string[] = [];
      if (response.answers) {
        const usedKeys = new Set<string>();
        for (const q of questions) {
          const vals = response.answers[q.id]?.map((v) => v.trim()).filter(Boolean) ?? [];
          if (vals.length > 0) {
            usedKeys.add(q.id);
            parts.push(questions.length === 1 ? `${q.prompt}: ${vals.join(', ')}` : `${q.prompt} -> ${vals.join(', ')}`);
          }
        }
        for (const [key, rawVals] of Object.entries(response.answers)) {
          if (usedKeys.has(key)) continue;
          const vals = rawVals.map((v) => v.trim()).filter(Boolean);
          if (vals.length > 0) parts.push(vals.join(', '));
        }
      } else if (response.message?.trim()) {
        parts.push(response.message.trim());
      }

      if (parts.length > 0) {
        const message = `[Answered in Pronto] ${parts.join(' | ')}`;
        await sleep(askDismissDelayMs);
        await run(ternBin, ['send', String(paneId), 'paste', message], { timeout: 3_000, signal: abort.signal });
        await sleep(Math.min(askDismissDelayMs, 100));
        await run(ternBin, ['send', String(paneId), 'keys', 'Enter'], { timeout: 3_000, signal: abort.signal });
      }
      void refresh();
    },
    taskCreation,
    refresh,
    async start() {
      await loadState();
      try {
        const { stdout } = await run(ternBin, ['--version'], { timeout: 2_500, signal: abort.signal });
        const match = /(\d+\.\d+\.\d+(?:[-+][\w.-]+)?)/.exec(stdout);
        if (match) ternVersion = match[1];
      } catch {
        // Tern binary not installed.
      }
      await refresh();
      if (available) startEventStream();
      pollTimer = setInterval(() => { void refresh(); }, pollIntervalMs);
      pollTimer.unref();
    },
    async stop() {
      abort.abort();
      if (pollTimer) { clearInterval(pollTimer); pollTimer = undefined; }
      if (eventChild) {
        try { eventChild.kill(); } catch { /* ignore */ }
        eventChild = undefined;
      }
    },
  };
}
