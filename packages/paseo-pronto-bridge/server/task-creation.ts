import { readdir, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, dirname, isAbsolute, join, resolve } from 'node:path';
import type { CreateTaskRequest } from '../shared/wire.js';
import { HttpError } from './http.js';
import type { Paseo } from './projector.js';

export type TaskCreationTarget = { projectId: string } | { path: string };
export type TaskCreationProject = {
  id: string;
  name: string;
  path: string;
  kind: 'git' | 'directory';
};
export type TaskCreationFolder = {
  name: string;
  path: string;
  kind: 'git' | 'directory';
};
export type TaskCreationModel = { id: string; label: string };
export type TaskCreationOptions = {
  projects: TaskCreationProject[];
  models: TaskCreationModel[];
  folder?: TaskCreationFolder;
};
export type TaskCreationFolderEntry = {
  name: string;
  path: string;
  isGit: boolean;
};
export type TaskCreationFoldersResponse = {
  currentPath: string;
  parentPath?: string;
  currentIsGit: boolean;
  folders: TaskCreationFolderEntry[];
};

export interface TaskCreationService {
  options(target?: TaskCreationTarget): Promise<TaskCreationOptions>;
  folders(path?: string): Promise<TaskCreationFoldersResponse>;
  create(request: CreateTaskRequest): Promise<{ taskId: string }>;
}

const offline = () => new HttpError(503, 'paseo_offline', 'Pronto cannot reach the local Paseo SDK.');
const missingProject = () => new HttpError(404, 'project_not_found', 'Project not found on this host.');
const missingFolder = () => new HttpError(404, 'folder_not_found', 'Folder not found on this host.');
const inaccessibleFolder = () => new HttpError(403, 'folder_not_accessible', 'Folder is not accessible on this host.');

export function expandUserPath(rawPath: string, home = homedir()): string {
  if (!rawPath || rawPath.includes('\0') || /^\s*$/.test(rawPath)) {
    throw new HttpError(400, 'invalid_request', 'Folder path must not be empty.');
  }
  const expanded = rawPath === '~'
    ? home
    : rawPath.startsWith('~/')
      ? join(home, rawPath.slice(2))
      : rawPath;
  if (!isAbsolute(expanded)) {
    throw new HttpError(400, 'invalid_request', 'Folder path must be absolute or start with ~/.');
  }
  return resolve(expanded);
}

export async function resolveFolderTarget(rawPath: string, home = homedir()): Promise<TaskCreationFolder> {
  const resolvedPath = expandUserPath(rawPath, home);
  let info;
  try {
    info = await stat(resolvedPath);
  } catch (error) {
    const code = (error as NodeJS.ErrnoException | undefined)?.code;
    if (code === 'EACCES' || code === 'EPERM') throw inaccessibleFolder();
    throw missingFolder();
  }
  if (!info.isDirectory()) throw missingFolder();
  const isGit = await stat(join(resolvedPath, '.git')).then(() => true, () => false);
  return {
    name: basename(resolvedPath) || resolvedPath,
    path: resolvedPath,
    kind: isGit ? 'git' : 'directory',
  };
}

export async function listTaskCreationFolders(rawPath?: string, home = homedir()): Promise<TaskCreationFoldersResponse> {
  const current = await resolveFolderTarget(rawPath ?? home, home);
  let entries;
  try {
    entries = await readdir(current.path, { withFileTypes: true });
  } catch (error) {
    const code = (error as NodeJS.ErrnoException | undefined)?.code;
    if (code === 'EACCES' || code === 'EPERM') throw inaccessibleFolder();
    throw missingFolder();
  }

  const folders: TaskCreationFolderEntry[] = [];
  await Promise.all(entries.map(async (entry) => {
    if (entry.name.startsWith('.')) return;
    const entryPath = join(current.path, entry.name);
    let isDirectory = entry.isDirectory();
    if (!isDirectory && entry.isSymbolicLink()) {
      isDirectory = await stat(entryPath).then((s) => s.isDirectory(), () => false);
    }
    if (!isDirectory) return;
    const isGit = await stat(join(entryPath, '.git')).then(() => true, () => false);
    folders.push({ name: entry.name, path: entryPath, isGit });
  }));

  folders.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }) || a.path.localeCompare(b.path));
  const parent = dirname(current.path);
  return {
    currentPath: current.path,
    ...(parent !== current.path ? { parentPath: parent } : {}),
    currentIsGit: current.kind === 'git',
    folders,
  };
}

async function listProjects(paseo: Paseo): Promise<TaskCreationProject[]> {
  const result = await paseo.projects.list().catch(() => { throw offline(); });
  return result.projects
    .map((project) => ({
      id: project.projectId,
      name: project.projectCustomName || project.projectDisplayName,
      path: project.projectRootPath,
      kind: project.projectKind === 'git' ? ('git' as const) : ('directory' as const),
    }))
    .sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }) || a.path.localeCompare(b.path));
}

async function modelsFor(paseo: Paseo, cwd: string): Promise<TaskCreationModel[]> {
  const { entries } = await paseo.providers.waitForReady({ cwd, timeoutMs: 4000 })
    .catch(() => { throw offline(); });
  const models = new Map<string, TaskCreationModel>();
  for (const entry of entries) {
    if (!entry.enabled || entry.status !== 'ready') continue;
    // SDK create requires provider/model even for a default; no model rows means no selection.
    for (const model of entry.models ?? []) {
      if (!model.id || model.isSelectable === false) continue;
      const id = `${entry.provider}/${model.id}`;
      if (!models.has(id)) models.set(id, { id, label: model.label });
    }
  }
  return [...models.values()];
}

export function createTaskCreation(requirePaseo: () => Paseo): TaskCreationService & {
  resolveProjectPath(projectId: string): Promise<string | undefined>;
} {
  return {
    async resolveProjectPath(projectId: string): Promise<string | undefined> {
      const paseo = requirePaseo();
      const projects = await listProjects(paseo);
      return projects.find((entry) => entry.id === projectId)?.path;
    },
    async options(target?: TaskCreationTarget): Promise<TaskCreationOptions> {
      const paseo = requirePaseo();
      const projects = await listProjects(paseo);
      if (target && 'projectId' in target) {
        const selected = projects.find((project) => project.id === target.projectId);
        if (!selected) throw missingProject();
        return { projects, models: await modelsFor(paseo, selected.path) };
      }
      if (target && 'path' in target) {
        const folder = await resolveFolderTarget(target.path);
        return { projects, models: await modelsFor(paseo, folder.path), folder };
      }
      return { projects, models: [] };
    },
    async folders(path?: string): Promise<TaskCreationFoldersResponse> {
      requirePaseo();
      return listTaskCreationFolders(path);
    },
    async create(request: CreateTaskRequest): Promise<{ taskId: string }> {
      const paseo = requirePaseo();
      const projects = await listProjects(paseo);
      let project: TaskCreationProject | undefined;
      let cwd: string;
      let isGit: boolean;

      if (request.projectId !== undefined) {
        project = projects.find((entry) => entry.id === request.projectId);
        if (!project) throw missingProject();
        cwd = project.path;
        isGit = project.kind === 'git';
      } else if (request.path !== undefined) {
        const folder = await resolveFolderTarget(request.path);
        cwd = folder.path;
        isGit = folder.kind === 'git';
        project = projects.find((entry) => entry.path === cwd);
      } else {
        throw new HttpError(400, 'invalid_request', 'Provide either projectId or path.');
      }

      const isolation = request.isolation ?? (isGit ? 'worktree' : 'local');
      if (isolation === 'worktree' && !isGit) {
        throw new HttpError(400, 'invalid_request', 'Worktree isolation requires a git repository.');
      }

      if (!(await modelsFor(paseo, cwd)).some((model) => model.id === request.provider)) {
        throw new HttpError(400, 'invalid_model', 'Model is not available in the selected folder.');
      }

      const source = isolation === 'worktree'
        ? {
            kind: 'worktree' as const,
            cwd,
            ...(project ? { projectId: project.id } : {}),
            action: 'branch-off' as const,
          }
        : {
            kind: 'directory' as const,
            path: cwd,
            ...(project ? { projectId: project.id } : {}),
          };

      try {
        let createdAgentId: string | undefined;
        const workspace = await paseo.workspaces.create({
          source,
          idempotencyKey: request.requestId,
          agent: {
            config: { provider: request.provider },
            cwd,
            prompt: request.prompt,
          },
          onEvent: (snapshot) => {
            if (snapshot.agentId) createdAgentId = snapshot.agentId;
          },
        });
        if (!createdAgentId) {
          const existing = await paseo.agents.list({ filter: { workspaceId: workspace.id }, page: { limit: 10 } });
          const sorted = [...existing.entries].sort((a, b) => b.agent.createdAt.localeCompare(a.agent.createdAt));
          createdAgentId = sorted[0]?.agent.id;
        }
        if (!createdAgentId) {
          const agent = await workspace.agents.create({
            config: { provider: request.provider },
            prompt: request.prompt,
            idempotencyKey: `${request.requestId}:agent`,
          });
          createdAgentId = agent.id;
        }
        return { taskId: createdAgentId };
      } catch (error) {
        if (error instanceof Error && 'code' in error &&
            (error.code === 'DAEMON_CONNECTION_LOST' || error.code === 'DAEMON_REQUEST_TIMEOUT')) throw offline();
        if (error instanceof Error &&
            (error.message === 'workspace_request_key_conflict' || error.message === 'agent_request_key_conflict')) {
          throw new HttpError(409, 'request_id_conflict', 'Request ID was already used for a different task.');
        }
        // SDK errors can include the initial prompt. Do not log or return the raw error.
        throw new HttpError(502, 'task_creation_failed', 'Paseo could not create the task.');
      }
    },
  };
}
