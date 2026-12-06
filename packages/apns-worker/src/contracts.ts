// The public shapes are defined by contracts/pronto-api-v1.schema.json.
const kinds = ["command", "diff", "question", "other"] as const;
const outcomes = ["completed", "failed", "canceled"] as const;
const phases = ["running", "waitingPermission", ...outcomes, "offline"] as const;
const taskEvents = ["turn_started", "permission_requested", "permission_resolved", "turn_finished", "task_closed"] as const;

type PermissionSummary = { id: string; kind: (typeof kinds)[number] };
export type Outcome = (typeof outcomes)[number];
export type ActivityAttributes = { hostId: string; taskId: string };
export type ActivityContentState = {
  hostName: string;
  phase: (typeof phases)[number];
  lastSeenAt: string;
  title?: string;
  projectName?: string;
  turnStartedAt?: string;
  contextUsageRatio?: number;
  permissionSummary?: PermissionSummary;
  intentFeedback?: string;
  model?: string;
  branch?: string;
  planCompleted?: number;
  planTotal?: number;
  planLabel?: string;
  linesAdded?: number;
  linesRemoved?: number;
  activeSubtasks?: number;
};
export type DeviceRegistration = {
  deviceId: string;
  bundleId: string;
  environment: "production" | "sandbox";
  alertToken?: string;
  liveActivityStartToken?: string;
  activityTokens?: Record<string, string>;
};
type HostFields = { hostId: string; hostName: string; staleAfterSeconds: number; sentAt: string };
export type TaskEvent = HostFields & ActivityAttributes & {
  eventType: (typeof taskEvents)[number];
  title?: string;
  projectName?: string;
  phase?: ActivityContentState["phase"];
  turnStartedAt?: string;
  contextUsageRatio?: number;
  permissionSummary?: PermissionSummary;
  outcome?: Outcome;
  model?: string;
  branch?: string;
  planCompleted?: number;
  planTotal?: number;
  planLabel?: string;
  linesAdded?: number;
  linesRemoved?: number;
  activeSubtasks?: number;
};
export type PushHostEvent = TaskEvent | (HostFields & { eventType: "host_heartbeat" });

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value) &&
  (Object.getPrototypeOf(value) === Object.prototype || Object.getPrototypeOf(value) === null);
const text = (value: unknown, min: number, max: number) => {
  if (typeof value !== "string") return false;
  const length = Array.from(value).length;
  return length >= min && length <= max;
};
const matches = (value: unknown, pattern: RegExp) => typeof value === "string" && pattern.test(value);
const idPattern = "[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}";
const id = new RegExp(`^${idPattern}$(?![\\s\\S])`);
const taskKey = new RegExp(`^${idPattern}/${idPattern}$(?![\\s\\S])`);
const token = (value: unknown) => matches(value, /^(?:[0-9a-f]{2}){1,512}$(?![\s\S])/i);
const nonNegInt = (value: unknown) => typeof value === "number" && Number.isInteger(value) && value >= 0;
const oneOf = <T>(value: unknown, values: readonly T[]): value is T => values.some(item => item === value);
export const isOutcome = (value: unknown): value is Outcome => oneOf(value, outcomes);

function utc(value: unknown): boolean {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$(?![\s\S])/.test(value)) return false;
  const time = Date.parse(value);
  return Number.isFinite(time) && new Date(time).toISOString().slice(0, 19) === value.slice(0, 19).toUpperCase();
}

type Validator = (value: unknown) => boolean;
function shape<T extends object>(value: unknown, required: Partial<Record<keyof T, Validator>>, optional: Partial<Record<keyof T, Validator>> = {}): value is T {
  if (!record(value)) return false;
  for (const key of Object.keys(required)) if (!Object.hasOwn(value, key)) return false;
  return Object.entries(value).every(([key, member]) => {
    const field = key as keyof T;
    const validate = Object.hasOwn(required, field) ? required[field] : Object.hasOwn(optional, field) ? optional[field] : undefined;
    return validate?.(member) === true;
  });
}

export function isRegistration(value: unknown): value is DeviceRegistration {
  return shape<DeviceRegistration>(value, {
    deviceId: value => matches(value, id),
    bundleId: value => matches(value, /^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$(?![\s\S])/),
    environment: value => value === "sandbox" || value === "production",
  }, {
    alertToken: token,
    liveActivityStartToken: token,
    activityTokens: value => record(value) && Object.entries(value).every(([key, member]) => taskKey.test(key) && token(member)),
  });
}

const hostFields = {
  hostId: (value: unknown) => matches(value, id),
  hostName: (value: unknown) => text(value, 1, 80),
  staleAfterSeconds: (value: unknown) => typeof value === "number" && Number.isInteger(value) && value >= 30 && value <= 900,
  sentAt: utc,
};

export function isHostEvent(value: unknown): value is PushHostEvent {
  if (!record(value)) return false;
  if (value.eventType === "host_heartbeat") {
    return shape<Extract<PushHostEvent, { eventType: "host_heartbeat" }>>(value, { ...hostFields, eventType: type => type === "host_heartbeat" });
  }
  return shape<TaskEvent>(value, {
    ...hostFields,
    eventType: value => oneOf(value, taskEvents),
    taskId: value => matches(value, id),
  }, {
    title: value => text(value, 0, 100),
    projectName: value => text(value, 0, 80),
    phase: value => oneOf(value, phases),
    turnStartedAt: utc,
    contextUsageRatio: value => typeof value === "number" && value >= 0 && value <= 1,
    permissionSummary: value => shape<PermissionSummary>(value, {
      id: value => matches(value, id),
      kind: value => oneOf(value, kinds),
    }),
    outcome: isOutcome,
    model: value => text(value, 0, 80),
    branch: value => text(value, 0, 120),
    planCompleted: nonNegInt,
    planTotal: value => typeof value === "number" && Number.isInteger(value) && value >= 1,
    planLabel: value => text(value, 0, 80),
    linesAdded: nonNegInt,
    linesRemoved: nonNegInt,
    activeSubtasks: nonNegInt,
  });
}
