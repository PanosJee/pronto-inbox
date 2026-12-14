import { spawn } from 'node:child_process';
import { mkdir, readFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Agent, Paseo } from './projector.js';
import type { RunningAgentCandidate, SummarizerAgentRunner } from './summarizer.js';
import { defaultHelperDir } from './summarizer.js';

function spawnDetachedStdout(
  command: string,
  args: readonly string[],
  options: { timeout: number; signal: AbortSignal; cwd?: string },
): Promise<{ stdout: string }> {
  return new Promise((resolve, reject) => {
    const child = spawn(command, [...args], {
      cwd: options.cwd,
      stdio: ['ignore', 'pipe', 'pipe'],
      windowsHide: true,
    });
    const chunks: Buffer[] = [];
    let bytes = 0;
    let settled = false;
    const finish = (err?: Error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      options.signal.removeEventListener('abort', onAbort);
      if (err) reject(err);
      else resolve({ stdout: Buffer.concat(chunks).toString('utf8') });
    };
    const onAbort = () => {
      child.kill('SIGTERM');
      finish(new Error('Aborted'));
    };
    if (options.signal.aborted) {
      child.kill('SIGTERM');
      finish(new Error('Aborted'));
      return;
    }
    options.signal.addEventListener('abort', onAbort, { once: true });
    const timer = setTimeout(() => {
      child.kill('SIGTERM');
      finish(new Error('Timed out'));
    }, options.timeout);
    child.stdout?.on('data', (chunk: Buffer) => {
      bytes += chunk.length;
      if (bytes <= 512 * 1024) chunks.push(chunk);
    });
    child.once('error', (err) => finish(err));
    child.once('close', (code) => {
      if (code === 0) finish();
      else finish(new Error(`${command} exited with status ${code ?? 'unknown'}`));
    });
  });
}

export const SUMMARY_HELPER_LABEL = 'pronto.summaryHelper';

interface ModeCandidate {
  id: string;
  label?: string;
  colorTier?: string;
  isUnattended?: boolean;
}

type HelperRestrictions =
  | {
      supported: true;
      modeId?: string;
      options?: Record<string, unknown>;
      mcpServers?: Record<string, { type: 'stdio'; command: string; args: string[] } | { type: 'http'; url: string }>;
    }
  | { supported: false };

const PREFERRED_MODE_IDS: Readonly<Record<string, readonly string[]>> = {
  claude: ['plan'],
  muse: ['denyUnmatched'],
  goose: ['chat'],
};

const READ_ONLY_ID = /^read[-_ ]?only$/i;
const PERMISSIVE_HINT = /full|bypass|yolo|accept|auto|unattended|danger|trust|skip/i;
const CLAUDE_DISALLOWED_TOOLS = [
  'Agent', 'AskUserQuestion', 'Bash', 'BashOutput', 'CronCreate', 'CronDelete', 'CronList', 'Edit',
  'EnterPlanMode', 'EnterWorktree', 'ExitPlanMode', 'ExitWorktree', 'Glob', 'Grep', 'KillShell', 'LSP',
  'ListAgents', 'ListMcpResourcesTool', 'Monitor', 'MultiEdit', 'NotebookEdit', 'NotebookRead', 'Read',
  'ReadMcpResourceDirTool', 'ReadMcpResourceTool', 'RemoteTrigger', 'ReportFindings', 'ScheduleWakeup',
  'SendMessage', 'Skill', 'SlashCommand', 'Task', 'TaskCreate', 'TaskGet', 'TaskList', 'TaskOutput',
  'TaskStop', 'TaskUpdate', 'TodoWrite', 'ToolSearch', 'WebFetch', 'WebSearch', 'Workflow', 'Write',
  'mcp__paseo',
];
const CODEX_MODE_IDS = ['auto', 'auto-review', 'full-access'];
const PASEO_MCP_PLACEHOLDER: Record<string, { type: 'stdio'; command: string; args: string[] }> = {
  paseo: { type: 'stdio', command: '/usr/bin/false', args: [] },
};
const PLACEHOLDER_PROVIDERS: Record<string, true> = { omp: true, antigravity: true };
const UNRESTRICTABLE_PROVIDERS: Record<string, true> = { pi: true };
const DEAD_MCP_URL = 'http://127.0.0.1:9/mcp';
const DENY_MESSAGE = 'Tools are disabled for this summary helper. Output only the requested JSON summary.';
const FAST_THINKING_ORDER = ['off', 'none', 'disabled', 'minimal', 'low'];

function permissionRank(mode: ModeCandidate): number | null {
  if (mode.colorTier === 'dangerous' || mode.isUnattended === true) return null;
  if (READ_ONLY_ID.test(mode.id)) return 0;
  if (mode.colorTier === 'planning') return 1;
  if (mode.colorTier === 'safe') return 2;
  const permissive = PERMISSIVE_HINT.test(`${mode.id} ${mode.label ?? ''}`);
  if (!mode.colorTier && !permissive) return 3;
  if (mode.colorTier === 'moderate') return 4;
  return permissive ? 5 : 4;
}

function leastPrivilegeModeId(provider: string, modes: readonly ModeCandidate[] | undefined): string | undefined {
  if (!modes || modes.length === 0) return undefined;
  for (const id of PREFERRED_MODE_IDS[provider] ?? []) {
    if (modes.some((mode) => mode.id === id)) return id;
  }
  let best: { id: string; rank: number } | undefined;
  for (const mode of modes) {
    const rank = permissionRank(mode);
    if (rank === null) continue;
    if (!best || rank < best.rank) best = { id: mode.id, rank };
  }
  return best?.id;
}

function isCodexFamily(provider: string, modes: readonly ModeCandidate[] | undefined): boolean {
  if (provider === 'codex') return true;
  const ids = modes?.map((mode) => mode.id) ?? [];
  return ids.length === CODEX_MODE_IDS.length && CODEX_MODE_IDS.every((id) => ids.includes(id));
}

function codexMcpOverrides(configToml: string): Record<string, { type: 'stdio'; command: string; args: string[] } | { type: 'http'; url: string }> {
  const overrides: Record<string, { type: 'stdio'; command: string; args: string[] } | { type: 'http'; url: string }> = {};
  for (const section of configToml.split(/^(?=[ \t]*\[)/m)) {
    const header = /^[ \t]*\[mcp_servers\.(?:"([^"]+)"|([A-Za-z0-9_-]+))\][ \t]*(?:#.*)?$/m.exec(section.split('\n', 1)[0] ?? '');
    const name = header?.[1] ?? header?.[2];
    if (!name) continue;
    overrides[name] = /^[ \t]*url[ \t]*=/m.test(section)
      ? { type: 'http', url: DEAD_MCP_URL }
      : { type: 'stdio', command: '/usr/bin/false', args: [] };
  }
  return overrides;
}

async function resolveHelperRestrictions(
  paseo: Paseo,
  provider: string,
  listedModes: readonly ModeCandidate[] | undefined,
): Promise<HelperRestrictions> {
  if (UNRESTRICTABLE_PROVIDERS[provider]) return { supported: false };
  let modes = listedModes;
  if (!modes) {
    try {
      const result = await paseo.providers.listModes(provider);
      modes = result.error ? undefined : result.modes;
    } catch {
      modes = undefined;
    }
  }
  const modeId = leastPrivilegeModeId(provider, modes);
  if (provider === 'claude') {
    return {
      supported: true,
      modeId: 'plan',
      options: {
        disallowedTools: [...CLAUDE_DISALLOWED_TOOLS],
        extraArgs: { 'strict-mcp-config': null },
        sandbox: { enabled: true, allowUnsandboxedCommands: false, autoAllowBashIfSandboxed: false },
      },
    };
  }
  if (isCodexFamily(provider, modes)) {
    const codexHome = process.env.CODEX_HOME || join(homedir(), '.codex');
    const toml = await readFile(join(codexHome, 'config.toml'), 'utf8').catch(() => null);
    return {
      supported: true,
      ...(modeId ? { modeId } : {}),
      options: { sandbox_mode: 'read-only', approval_policy: 'never', web_search: 'disabled' },
      mcpServers: { ...(toml ? codexMcpOverrides(toml) : {}), ...PASEO_MCP_PLACEHOLDER },
    };
  }
  if (provider === 'opencode') {
    return { supported: true, ...(modeId ? { modeId } : {}), options: { permission: 'deny' } };
  }
  if (provider === 'muse') {
    return { supported: true, ...(modeId ? { modeId } : {}), options: { sandbox: { enabled: true, network: 'restricted' } } };
  }
  if (!modeId) return { supported: false };
  return {
    supported: true,
    modeId,
    ...(PLACEHOLDER_PROVIDERS[provider] ? { mcpServers: PASEO_MCP_PLACEHOLDER } : {}),
  };
}

export interface PaseoSummaryRunnerOptions {
  home: string;
  getPaseo(): Paseo | undefined;
  getEntries(): Iterable<{ agent: Agent; project: { projectKey: string } | null }>;
}

export function createPaseoAgentRunner(options: PaseoSummaryRunnerOptions): SummarizerAgentRunner {
  const helperDir = defaultHelperDir(options.home);

  return {
    listCandidates(): RunningAgentCandidate[] {
      const candidates: RunningAgentCandidate[] = [];
      for (const { agent, project } of options.getEntries()) {
        if (agent.background || agent.internal || agent.archivedAt) continue;
        if (agent.labels?.[SUMMARY_HELPER_LABEL] || agent.metadata?.[SUMMARY_HELPER_LABEL]) continue;
        candidates.push({
          id: agent.id,
          status: agent.status,
          provider: agent.provider,
          model: agent.model,
          cwd: agent.cwd,
          updatedAt: agent.updatedAt,
          thinkingOptionId: agent.thinkingOptionId,
          effectiveThinkingOptionId: agent.effectiveThinkingOptionId,
          projectKey: project?.projectKey ?? null,
        });
      }
      return candidates;
    },
    async runPrompt(candidate, systemPrompt, userPrompt, signal) {
      const paseo = options.getPaseo();
      if (!paseo || signal.aborted) return undefined;

      const snapshot = await paseo.providers.snapshot().catch(() => undefined);
      const providerEntry = snapshot?.entries.find(
        (entry) => entry.provider === candidate.provider && entry.enabled && entry.status === 'ready',
      );
      if (!providerEntry) return undefined;

      const restrictions = await resolveHelperRestrictions(paseo, candidate.provider, providerEntry.modes);
      if (!restrictions.supported) return undefined;

      let model = candidate.model ?? undefined;
      let thinkingOptionId: string | undefined;
      const catalog = await paseo.providers.listModels(candidate.provider).catch(() => undefined);
      const models = catalog?.models?.filter((m) => m.isSelectable !== false) ?? [];
      if (!model) model = models[0]?.id;
      const selectedModel = model ? models.find((m) => m.id === model) : undefined;
      if (selectedModel?.thinkingOptions?.length) {
        thinkingOptionId = FAST_THINKING_ORDER.find((id) =>
          selectedModel.thinkingOptions?.some((opt) => opt.id === id),
        );
      }

      await mkdir(helperDir, { recursive: true });
      const workspace = await paseo.workspaces.create({
        source: {
          kind: 'directory',
          path: helperDir,
          ...(candidate.projectKey ? { projectId: candidate.projectKey } : {}),
        },
        background: true,
        title: 'Pronto Summary',
      });

      try {
        const providerSpec = model ? `${candidate.provider}/${model}` : candidate.provider;
        const helper = await workspace.agents.create({
          background: true,
          autoArchive: true,
          title: 'Pronto Summary Helper',
          labels: { [SUMMARY_HELPER_LABEL]: 'true' },
          metadata: { [SUMMARY_HELPER_LABEL]: true },
          config: {
            provider: providerSpec,
            systemPrompt,
            toolPolicy: { preapproved: [], unmatched: 'deny', denyMessage: DENY_MESSAGE },
            ...(restrictions.modeId ? { modeId: restrictions.modeId } : {}),
            ...(restrictions.options ? { options: restrictions.options } : {}),
            ...(restrictions.mcpServers ? { mcpServers: restrictions.mcpServers } : {}),
            ...(thinkingOptionId ? { thinkingOptionId } : {}),
          },
        });

        const timeoutMs = 25_000;
        const deadline = Date.now() + timeoutMs;
        let result = await helper.run(userPrompt, { timeoutMs });
        let denied = 0;
        while (result.status === 'permission' && !signal.aborted && denied < 6) {
          const pending = result.final?.pendingPermissions?.length
            ? result.final.pendingPermissions
            : (await helper.refresh())?.agent.pendingPermissions ?? [];
          if (!pending.length) break;
          for (const req of pending) {
            denied += 1;
            await helper.respondToPermission({
              requestId: req.id,
              response: { behavior: 'deny', message: DENY_MESSAGE },
            });
          }
          const remaining = deadline - Date.now();
          if (remaining <= 0) break;
          result = await helper.waitForFinish(remaining);
        }

        if (result.status !== 'idle' || !result.lastMessage?.trim()) return undefined;
        return {
          provider: candidate.provider,
          ...(model ? { model } : {}),
          text: result.lastMessage,
        };
      } finally {
        await workspace.archive().catch(() => undefined);
      }
    },
  };
}

export interface TernCliRunnerOptions {
  listRunningCandidates(): RunningAgentCandidate[];
  runCommand?: (
    command: string,
    args: readonly string[],
    options: { timeout: number; signal: AbortSignal },
  ) => Promise<{ stdout: string }>;
}

export function createTernCliRunner(options: TernCliRunnerOptions): SummarizerAgentRunner {
  const runCommand = options.runCommand ?? ((command, args, opts) =>
    spawnDetachedStdout(command, args, { ...opts, cwd: tmpdir() }));

  return {
    listCandidates: options.listRunningCandidates,
    async runPrompt(candidate, systemPrompt, userPrompt, signal) {
      if (candidate.provider === 'omp') {
        const args = [
          '-p',
          '--no-session',
          '--no-tools',
          '--cwd',
          tmpdir(),
          '--system-prompt',
          systemPrompt,
          ...(candidate.model ? ['--model', candidate.model] : []),
          userPrompt,
        ];
        const { stdout } = await runCommand('omp', args, { timeout: 22_000, signal });
        if (!stdout.trim()) return undefined;
        return { provider: 'omp', ...(candidate.model ? { model: candidate.model } : {}), text: stdout };
      }
      if (candidate.provider === 'claude') {
        const args = [
          '-p',
          '--no-session-persistence',
          '--tools',
          '',
          '--system-prompt',
          systemPrompt,
          userPrompt,
        ];
        const { stdout } = await runCommand('claude', args, { timeout: 22_000, signal });
        if (!stdout.trim()) return undefined;
        return { provider: 'claude', ...(candidate.model ? { model: candidate.model } : {}), text: stdout };
      }
      return undefined;
    },
  };
}
