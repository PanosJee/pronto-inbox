import type { CreateTaskRequest } from '../shared/wire.js';
import { HttpError } from './http.js';
import type { Paseo } from './projector.js';

type Workspace = Awaited<ReturnType<Paseo['workspaces']['list']>>['entries'][number];
type Model = { id: string; label: string };

type TaskCreationOptions = {
  workspaces: { id: string; name: string; projectName?: string }[];
  models: Model[];
};

export interface TaskCreationService {
  options(workspaceId?: string): Promise<TaskCreationOptions>;
  create(request: CreateTaskRequest): Promise<{ taskId: string }>;
}

const offline = () => new HttpError(503, 'paseo_offline', 'Pronto cannot reach the local Paseo SDK.');
const missingWorkspace = () => new HttpError(404, 'workspace_not_found', 'Active workspace not found on this host.');

async function* localWorkspaces(paseo: Paseo, id?: string) {
  const filter = { includeInternal: false, includeBackground: false, idPrefix: id };
  const seen = new Set<string>();
  let cursor: string | undefined;
  do {
    const result = await paseo.workspaces.list({ filter, page: { cursor, limit: 200 } }).catch(() => { throw offline(); });
    // The local SDK directory excludes archived workspaces. Exclude ones being archived too.
    for (const workspace of result.entries) {
      if (!workspace.internal && !workspace.background && !workspace.archivingAt && workspace.workspaceDirectory &&
          (id === undefined || workspace.id === id)) yield workspace;
    }
    cursor = result.pageInfo.nextCursor ?? undefined;
    if (cursor && seen.has(cursor)) throw offline();
    if (cursor) seen.add(cursor);
  } while (cursor);
}

async function modelsFor(paseo: Paseo, workspace: Workspace): Promise<Model[]> {
  const { entries } = await paseo.providers.waitForReady({ cwd: workspace.workspaceDirectory, timeoutMs: 4000 })
    .catch(() => { throw offline(); });
  const models = new Map<string, Model>();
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

export function createTaskCreation(requirePaseo: () => Paseo): TaskCreationService {
  return {
    async options(workspaceId?: string): Promise<TaskCreationOptions> {
      const paseo = requirePaseo();
      const workspaces: TaskCreationOptions['workspaces'] = [];
      let selected: Workspace | undefined;
      for await (const workspace of localWorkspaces(paseo)) {
        const { id, title, name, projectCustomName, projectDisplayName } = workspace;
        const projectName = projectCustomName || projectDisplayName || undefined;
        workspaces.push({ id, name: title || name, projectName });
        if (id === workspaceId) selected = workspace;
      }
      if (workspaceId !== undefined && !selected) throw missingWorkspace();
      return { workspaces, models: selected ? await modelsFor(paseo, selected) : [] };
    },
    async create({ workspaceId, provider, prompt, requestId }: CreateTaskRequest): Promise<{ taskId: string }> {
      const paseo = requirePaseo();
      for await (const workspace of localWorkspaces(paseo, workspaceId)) {
        if (!(await modelsFor(paseo, workspace)).some((model) => model.id === provider)) {
          throw new HttpError(400, 'invalid_model', 'Model is not available in the selected workspace.');
        }
        try {
          const agent = await paseo.workspaces.ref(workspace).agents.create({ config: { provider }, prompt, idempotencyKey: requestId });
          return { taskId: agent.id };
        } catch (error) {
          if (error instanceof Error && 'code' in error &&
              (error.code === 'DAEMON_CONNECTION_LOST' || error.code === 'DAEMON_REQUEST_TIMEOUT')) throw offline();
          if (error instanceof Error && error.message === 'agent_request_key_conflict') {
            throw new HttpError(409, 'request_id_conflict', 'Request ID was already used for a different task.');
          }
          // SDK errors can include the initial prompt. Do not log or return the raw error.
          throw new HttpError(502, 'task_creation_failed', 'Paseo could not create the task.');
        }
      }
      throw missingWorkspace();
    },
  };
}
