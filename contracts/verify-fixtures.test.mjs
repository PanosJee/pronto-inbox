import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

const read = path => readFileSync(new URL(path, import.meta.url), 'utf8');
const json = path => JSON.parse(read(path));
const schema = json('./pronto-api-v1.schema.json');
const defs = schema.$defs;
const own = Object.hasOwn;

// Deliberately limited to the vocabulary used by the contract. Unknown keywords
// fail even if the fixture would not otherwise visit that branch.
const keywords = new Set([
  '$ref', 'type', 'properties', 'required', 'additionalProperties', 'items',
  'propertyNames', 'enum', 'const', 'pattern', 'format', 'minimum', 'maximum',
  'minLength', 'maxLength', 'oneOf',
]);
function checkVocabulary(rule) {
  for (const key of Object.keys(rule)) assert.ok(keywords.has(key), `Unsupported keyword ${key}`);
  if (rule.$ref) assert.ok(own(defs, rule.$ref.replace(/^#\/\$defs\//, '')), rule.$ref);
  if (rule.type) assert.ok(['object', 'array', 'string', 'integer', 'number', 'boolean'].includes(rule.type));
  if (rule.format) assert.ok(['date-time', 'uri'].includes(rule.format));
  for (const key of rule.required ?? []) assert.ok(own(rule.properties, key), key);
  for (const child of [...Object.values(rule.properties ?? {}), ...(rule.oneOf ?? []), rule.items,
    rule.propertyNames, rule.additionalProperties]) {
    if (child && typeof child === 'object') checkVocabulary(child);
  }
}

function validationError(rule, value, path = '$') {
  if (rule.$ref) return validationError(defs[rule.$ref.split('/').at(-1)], value, path);
  if (rule.oneOf) {
    const results = rule.oneOf.map(branch => validationError(branch, value, path));
    if (results.filter(result => !result).length !== 1) return `${path}: expected exactly one matching alternative (${results.filter(Boolean).join('; ')})`;
  }
  if (own(rule, 'const') && value !== rule.const) return `${path}: expected ${rule.const}`;
  if (rule.enum && !rule.enum.includes(value)) return `${path}: expected one of ${rule.enum.join(', ')}`;
  switch (rule.type) {
    case 'object':
      if (!value || typeof value !== 'object' || Array.isArray(value)) return `${path}: expected object`;
      for (const key of rule.required ?? []) if (!own(value, key)) return `${path}.${key}: required`;
      for (const [key, item] of Object.entries(value)) {
        const field = `${path}.${key}`;
        if (rule.propertyNames) {
          const error = validationError(rule.propertyNames, key, field);
          if (error) return error;
        }
        const child = rule.properties && own(rule.properties, key) ? rule.properties[key] : rule.additionalProperties;
        if (child === false) return `${field}: unexpected field`;
        if (child && child !== true) {
          const error = validationError(child, item, field);
          if (error) return error;
        }
      }
      break;
    case 'array':
      if (!Array.isArray(value)) return `${path}: expected array`;
      for (const [index, item] of value.entries()) {
        const error = validationError(rule.items, item, `${path}[${index}]`);
        if (error) return error;
      }
      break;
    case 'string': {
      if (typeof value !== 'string') return `${path}: expected string`;
      const length = [...value].length;
      if (length < rule.minLength || length > rule.maxLength) return `${path}: invalid length`;
      if (rule.pattern && !new RegExp(rule.pattern, 'u').test(value)) return `${path}: invalid pattern`;
      if (rule.format === 'date-time') {
        const date = new Date(value);
        if (!/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z$/.test(value) ||
            !Number.isFinite(date.getTime()) || date.toISOString().slice(0, 19) !== value.slice(0, 19)) {
          return `${path}: expected a valid UTC timestamp`;
        }
      }
      if (rule.format === 'uri' && (!URL.canParse(value) || /\s/.test(value))) return `${path}: invalid URI`;
      break;
    }
    case 'number':
    case 'integer':
      if (!(rule.type === 'integer' ? Number.isSafeInteger(value) : Number.isFinite(value))) return `${path}: expected ${rule.type}`;
      if (value < rule.minimum || value > rule.maximum) return `${path}: out of range`;
      break;
    case 'boolean':
      if (typeof value !== 'boolean') return `${path}: expected boolean`;
      break;
  }
}

const fixtures = {
  'health.json': 'Health', 'hosts.json': 'Hosts', 'feed.json': 'Feed',
  'task-detail.json': 'TaskDetail', 'do-host-event.json': 'PushHostEvent',
  'do-device-register.json': 'DeviceRegistration', 'activity-state.json': 'ActivityContentState',
  'cached-fleet.json': 'CachedFleetSnapshot', 'cached-task.json': 'CachedTaskDetail',
  'task-creation-projects.json': 'TaskCreationOptions', 'task-creation-models.json': 'TaskCreationOptions',
  'task-creation-folders.json': 'TaskCreationFoldersResponse',
  'create-task-request.json': 'CreateTaskRequest', 'create-task-result.json': 'CreateTaskResult',
};
function valid(name, value) { assert.equal(validationError(defs[name], value), undefined); }

test('schema vocabulary and fixture coverage', () => {
  for (const rule of Object.values(defs)) checkVocabulary(rule);
  assert.deepEqual(readdirSync(new URL('./fixtures/', import.meta.url)).sort(),
    [...Object.keys(fixtures), 'sse-events.ndjson'].sort());
});
for (const [file, name] of Object.entries(fixtures)) {
  test(`${file} matches ${name}`, () => valid(name, json(`./fixtures/${file}`)));
}
test('new task creation rejects overrides, whitespace-only prompts, and non-UUID keys', () => {
  const request = json('./fixtures/create-task-request.json');
  for (const extra of ['cwd', 'env', 'modeId', 'toolPolicy', 'config', 'workspaceId']) {
    assert.ok(validationError(defs.CreateTaskRequest, { ...request, [extra]: 'injected' }));
  }
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, path: '/private/storefront' }));
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, isolation: 'invalid' }));
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, prompt: ' \t\n' }));
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, requestId: 'not-a-uuid' }));
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, requestId: `${request.requestId}\n` }));
  const options = json('./fixtures/task-creation-projects.json');
  options.projects[0].extra = 'disallowed';
  assert.ok(validationError(defs.TaskCreationOptions, options));
});
test('all SSE event kinds have monotonically increasing IDs', () => {
  const events = read('./fixtures/sse-events.ndjson').trimEnd().split('\n').map(line => JSON.parse(line));
  assert.deepEqual(new Set(events.map(event => event.event)),
    new Set(defs.SSEEvent.oneOf.map(rule => rule.properties.event.const)));
  let previous = 0;
  for (const event of events) {
    valid('SSEEvent', event);
    assert.ok(event.id > previous);
    previous = event.id;
  }
});
test('cloud rejects private fields at either level and malformed identifiers', () => {
  const event = json('./fixtures/do-host-event.json');
  for (const field of ['diff', 'command', 'prompt', 'firstPrompt', 'lastReply', 'transcript']) {
    const error = validationError(defs.PushHostEvent, { ...event, [field]: 'private' });
    assert.ok(error.includes(`.${field}: unexpected field`), error);
  }
  assert.match(validationError(defs.PushHostEvent, {
    ...event, permissionSummary: { ...event.permissionSummary, command: 'private' },
  }), /permissionSummary\.command: unexpected field/);
  const registration = json('./fixtures/do-device-register.json');
  assert.match(validationError(defs.DeviceRegistration, {
    ...registration, activityTokens: { '../../task': registration.alertToken },
  }), /invalid pattern/);
});
test('heartbeat is host-wide; reply and structured approvals have distinct payloads', () => {
  const { hostId, hostName, sentAt, staleAfterSeconds } = json('./fixtures/do-host-event.json');
  valid('PushHostEvent', { hostId, hostName, sentAt, staleAfterSeconds, eventType: 'host_heartbeat' });
  valid('TaskAction', { action: 'reply', text: 'Continue.' });
  assert.match(validationError(defs.TaskAction, { action: 'reply' }), /text: required/);
  valid('PermissionResponse', { behavior: 'allow', agentId: 'task-42', answers: { 'q-1': ['yes'] } });
  assert.match(validationError(defs.PermissionResponse, { behavior: 'deny', agentId: 'task-42', answers: {} }), /answers: unexpected field/);
});
test('timeline entries accept verified task media refs and reject traversal or unknown mime types', () => {
  valid('TimelineEntry', {
    id: 'entry-9',
    at: '2026-12-04T10:00:00Z',
    kind: 'assistant',
    text: 'Captured screenshot',
    images: [{
      id: 'img-1234abcd',
      mediaPath: '/v1/tasks/task-42/media/img-1234abcd',
      mimeType: 'image/png',
      alt: 'Inbox screenshot',
      filename: 'inbox.png',
    }],
  });
  assert.match(validationError(defs.TimelineImage, {
    id: 'img-1',
    mediaPath: '/v1/tasks/../etc/media/img-1',
    mimeType: 'image/png',
  }), /invalid pattern/);
  assert.match(validationError(defs.TimelineImage, {
    id: 'img-1',
    mediaPath: '/v1/tasks/task-42/media/img-1',
    mimeType: 'image/svg+xml',
  }), /expected one of/);
});

test('task summaries accept non-negative line counts and reject negative counts', () => {
  const validSummary = {
    id: 'task-42',
    hostId: 'host-1',
    lane: 'running',
    status: 'running',
    failed: false,
    title: 'Checkout redesign',
    linesAdded: 248,
    linesRemoved: 61,
    subtaskCounts: { running: 0, waiting: 0, failed: 0, done: 0 },
    isSubagentReadOnly: false,
    unread: true,
  };
  valid('TaskSummary', validSummary);
  assert.match(validationError(defs.TaskSummary, { ...validSummary, linesAdded: -1 }), /out of range/);
  assert.match(validationError(defs.TaskSummary, { ...validSummary, linesRemoved: -5 }), /out of range/);
});

test('activity states accept optional telemetry and reject out-of-range plan/diff values', () => {
  const base = json('./fixtures/activity-state.json');
  valid('ActivityContentState', {
    ...base,
    model: 'sonnet-4.5',
    branch: 'release/beta',
    planCompleted: 2,
    planTotal: 3,
    planLabel: 'Confirm upload',
    linesAdded: 248,
    linesRemoved: 61,
    activeSubtasks: 2,
  });
  assert.match(validationError(defs.ActivityContentState, { ...base, planTotal: 0 }), /out of range/);
  assert.match(validationError(defs.ActivityContentState, { ...base, linesAdded: -1 }), /out of range/);
  assert.match(validationError(defs.ActivityContentState, { ...base, activeSubtasks: -1 }), /out of range/);
});

test('push host task events accept optional telemetry and reject invalid bounds or heartbeat telemetry', () => {
  const base = json('./fixtures/do-host-event.json');
  valid('PushHostEvent', {
    ...base,
    model: 'sonnet-4.5',
    branch: 'release/beta',
    planCompleted: 2,
    planTotal: 3,
    planLabel: 'Confirm upload',
    linesAdded: 248,
    linesRemoved: 61,
    activeSubtasks: 2,
  });
  assert.match(validationError(defs.PushHostEvent, { ...base, planTotal: 0 }), /out of range/);
  assert.match(validationError(defs.PushHostEvent, { ...base, linesAdded: -1 }), /out of range/);
  assert.match(validationError(defs.PushHostEvent, { ...base, activeSubtasks: -1 }), /out of range/);
  assert.match(validationError(defs.PushHostEvent, { ...base, model: 'm'.repeat(81) }), /invalid length/);
  assert.match(validationError(defs.PushHostEvent, { ...base, branch: 'b'.repeat(121) }), /invalid length/);
  const heartbeatError = validationError(defs.PushHostEvent, {
    hostId: base.hostId,
    hostName: base.hostName,
    sentAt: base.sentAt,
    staleAfterSeconds: base.staleAfterSeconds,
    eventType: 'host_heartbeat',
    model: 'sonnet-4.5',
  });
  assert.ok(heartbeatError.includes('.model: unexpected field'), heartbeatError);
});

test('task detail accepts optional AI sessionSummary bullets and rejects invalid sources', () => {
  const detail = json('./fixtures/task-detail.json');
  valid('TaskDetail', {
    ...detail,
    sessionSummary: {
      status: 'ready',
      headline: 'Updated project notes',
      bullets: ['Added new note section', 'Waiting for diff approval'],
      nextStep: 'Approve diff in Pronto',
      source: 'local_model',
      provider: 'local-llama',
      model: 'qwen-4b',
      generatedAt: '2026-12-04T10:01:00.000Z',
      fingerprint: 'abc123',
    },
  });
  const bad = validationError(defs.SessionSummary, { status: 'ready', bullets: ['ok'], source: 'cloud' });
  assert.ok(bad.includes('source'), bad);
});
