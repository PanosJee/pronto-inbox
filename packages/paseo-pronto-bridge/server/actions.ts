import { execCommand } from '@getpaseo/plugin/server';
import { z } from 'zod';
import { idPattern, type PermissionResponse, type TaskAction } from '../shared/wire.js';
import { HttpError } from './http.js';
import { archiveKey, permissionQuestions, readKey, toWirePermissionId, turnKey, visible, type Agent, type AgentHandle } from './projector.js';

const fullId = /^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i;
const result = z.object({ stoppedCount: z.int().nonnegative(), agentIds: z.array(z.string()) });

export function createLocalStop(home: string, run: typeof execCommand = execCommand) {
  return async (id: string) => {
    // The CLI advertises prefix lookup; do not allow partial IDs at this boundary.
    if (!idPattern.test(id) || !fullId.test(id)) throw new HttpError(422, 'unsupported_task_id', 'The Paseo CLI stop fallback requires a full UUID.');
    const env = { ...process.env };
    delete env.PASEO_HOST;
    const { stdout } = await run('paseo', ['agent', 'stop', '--home', home, '--json', '--', id], {
      shell: false, env, timeout: 5000, maxBuffer: 64 * 1024,
    });
    const stopped = result.parse(JSON.parse(stdout));
    if (stopped.stoppedCount !== 1 || stopped.agentIds.length !== 1 || stopped.agentIds[0] !== id) {
      throw new HttpError(409, 'stop_not_confirmed', 'Paseo did not confirm interruption. Refresh the task before retrying.');
    }
  };
}

export async function freshAgent(agent: AgentHandle): Promise<Agent> {
  const snapshot = (await agent.refresh())?.agent;
  if (!snapshot || snapshot.id !== agent.id || !visible(snapshot)) throw new HttpError(404, 'task_not_found', 'Task not found on this host.');
  return snapshot;
}

export async function applyAction(agent: AgentHandle, snapshot: Agent, action: TaskAction,
  activeDescendants: boolean, stop: (id: string) => Promise<void>) {
  if (snapshot.archivedAt && ['reply', 'stop', 'unarchive'].includes(action.action)) {
    throw new HttpError(409, 'paseo_archived', 'This task was archived in Paseo. Restore it in Paseo before acting on it.');
  }
  switch (action.action) {
    case 'stop':
      if (snapshot.status === 'running') await stop(agent.id);
      return;
    case 'archive':
      if (snapshot.archivedAt) return;
      if (snapshot.status === 'running' || snapshot.status === 'initializing' || snapshot.pendingPermissions.length
        || activeDescendants || (snapshot.waitingOn ?? 0) > 0 || snapshot.nextTurnPending === true) {
        throw new HttpError(409, 'task_active', 'A task or subtask is still running or waiting for permission.');
      }
      await agent.setMetadata({ [archiveKey]: true });
      return;
    case 'unarchive':
      if (snapshot.metadata?.[archiveKey] === true) await agent.setMetadata({ [archiveKey]: null });
      return;
    case 'mark_read': await agent.setMetadata({ [readKey]: turnKey(snapshot) }); return;
    case 'keep_unread': await agent.setMetadata({ [readKey]: 'unread' }); return;
    case 'reply':
      if (snapshot.metadata?.[archiveKey] === true) throw new HttpError(409, 'pronto_archived', 'Restore the task in Pronto before replying.');
      if (snapshot.status === 'running') {
        const activeTurnBehavior = snapshot.capabilities.supportsActiveTurnSteering ? 'steer' : 'queue';
        await agent.send(action.text, { activeTurnBehavior });
      } else {
        await agent.send(action.text);
      }
  }
}

const resolved = () => new HttpError(409, 'permission_already_resolved', 'Permission is no longer pending.');
export async function respond(agent: AgentHandle, snapshot: Agent, id: string, response: PermissionResponse) {
  const pending = snapshot.pendingPermissions.find((request) => request.id === id || toWirePermissionId(request.id) === id);
  if (!pending) throw resolved();
  try {
    if (response.behavior === 'deny') {
      await agent.respondToPermission({ requestId: pending.id, response: { behavior: 'deny', message: response.message } });
    } else {
      if (response.message !== undefined) throw new HttpError(422, 'permission_message_unsupported', 'Paseo accepts a message only when denying permission.');
      let updatedInput: Record<string, unknown> | undefined;
      if (response.answers !== undefined) {
        if (pending.kind !== 'question') {
          throw new HttpError(422, 'permission_answers_unsupported', 'This permission does not expose a supported question form.');
        }
        const questions = permissionQuestions(pending);
        const answers = new Map<string, string>();
        if (!questions.length) {
          // Free-form Paseo question with no structured options schema: forward the
          // user's answer text under each submitted key instead of rejecting with 422.
          for (const [key, values] of Object.entries(response.answers)) {
            const joined = values.map((v) => v.trim()).filter(Boolean).join(', ');
            if (joined) answers.set(key, joined);
          }
          if (!answers.size) throw new HttpError(422, 'invalid_answers', 'Answers must not be empty.');
        } else {
          for (const [key, values] of Object.entries(response.answers)) {
            const index = /^q[1-9]\d*$/.test(key) ? Number(key.slice(1)) - 1 : -1;
            const question = questions[index];
            if (!question || (!question.multiSelect && values.length > 1)) throw new HttpError(422, 'invalid_answers', 'Answers must match the pending question form.');
            answers.set(question.header, values.join(', '));
          }
        }
        updatedInput = { ...pending.input, answers: Object.fromEntries(answers) };
      }
      await agent.respondToPermission({ requestId: pending.id, response: { behavior: 'allow', updatedInput } });
    }
  } catch (error) {
    if (error instanceof HttpError) throw error;
    // Approval may have raced a response in another client. Re-check daemon truth before mapping it.
    const latest = await agent.refresh().catch(() => undefined);
    if (latest && !latest.agent.pendingPermissions.some((request) => request.id === pending.id)) throw resolved();
    throw error;
  }
}
