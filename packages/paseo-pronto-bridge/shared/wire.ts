import { z } from 'zod';

export const idPattern = /^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$/;
const id = z.string().regex(idPattern);
const token = z.string().regex(/^(?:[0-9a-fA-F]{2}){1,512}$/);
const activityKey = z.string().refine((value) => {
  const [host, task, extra] = value.split('/');
  return host !== undefined && task !== undefined && extra === undefined && idPattern.test(host) && idPattern.test(task);
});
export const deviceRegistration = z.strictObject({
  deviceId: id,
  bundleId: z.string().regex(/^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/),
  environment: z.enum(['production', 'sandbox']),
  alertToken: token.optional(),
  liveActivityStartToken: token.optional(),
  activityTokens: z.record(activityKey, token).optional(),
});
export type DeviceRegistration = z.infer<typeof deviceRegistration>;

export const permissionResponse = z.discriminatedUnion('behavior', [
  z.strictObject({ agentId: id, behavior: z.literal('allow'), message: z.string().optional(), answers: z.record(id, z.array(z.string())).optional() }),
  z.strictObject({ agentId: id, behavior: z.literal('deny'), message: z.string().optional() }),
]);
export type PermissionResponse = z.infer<typeof permissionResponse>;

export const taskAction = z.discriminatedUnion('action', [
  z.strictObject({ action: z.enum(['stop', 'mark_read', 'keep_unread', 'archive', 'unarchive']) }),
  z.strictObject({ action: z.literal('reply'), text: z.string().min(1) }),
]);
export type TaskAction = z.infer<typeof taskAction>;

export const taskCreationTarget = z.string().regex(/\S/);
export const taskCreationIsolation = z.enum(['worktree', 'local']);
export const createTaskRequest = z.strictObject({
  projectId: taskCreationTarget.optional(),
  path: taskCreationTarget.optional(),
  isolation: taskCreationIsolation.optional(),
  provider: z.string().regex(/\S/),
  prompt: z.string().regex(/\S/),
  requestId: z.string().length(36).regex(/^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/).toLowerCase(),
}).refine(
  (value) => (value.projectId !== undefined) !== (value.path !== undefined),
  { message: 'Provide either projectId or path, not both.' },
);
export type CreateTaskRequest = z.infer<typeof createTaskRequest>;

export const sessionSummaryStatus = z.enum(['ready', 'pending', 'unavailable', 'failed']);
export const sessionSummarySource = z.enum(['local_model', 'running_agent', 'fallback']);
export const sessionSummary = z.strictObject({
  status: sessionSummaryStatus,
  headline: z.string().optional(),
  bullets: z.array(z.string().min(1)),
  nextStep: z.string().optional(),
  source: sessionSummarySource.optional(),
  provider: z.string().optional(),
  model: z.string().optional(),
  generatedAt: z.string().optional(),
  fingerprint: z.string().optional(),
  error: z.string().optional(),
});
export type SessionSummary = z.infer<typeof sessionSummary>;

export const summaryQueryMode = z.enum(['sync', 'async', 'cached', 'none']);
export type SummaryQueryMode = z.infer<typeof summaryQueryMode>;
