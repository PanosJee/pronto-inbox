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
  'task-creation-workspaces.json': 'TaskCreationOptions', 'task-creation-models.json': 'TaskCreationOptions',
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
  for (const extra of ['cwd', 'env', 'modeId', 'toolPolicy', 'config']) {
    assert.ok(validationError(defs.CreateTaskRequest, { ...request, [extra]: 'injected' }));
  }
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, prompt: ' \t\n' }));
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, requestId: 'not-a-uuid' }));
  assert.ok(validationError(defs.CreateTaskRequest, { ...request, requestId: `${request.requestId}\n` }));
  const options = json('./fixtures/task-creation-workspaces.json');
  options.workspaces[0].workspaceDirectory = '/private/checkout';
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
