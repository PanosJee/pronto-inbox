import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { afterEach, expect, it, vi } from "vitest";
import activityState from "../../../contracts/fixtures/activity-state.json";
import devicesFixture from "../../../contracts/fixtures/do-device-register.json";
import permission from "../../../contracts/fixtures/do-host-event.json";
import { sha256Hex } from "../src/auth";
import type { DeviceRegistration, TaskEvent } from "../src/contracts";
import type { UserPushCoordinator } from "../src/coordinator";
import worker from "../src/index";

const devices = "/v1/devices";
const events = "/v1/push/events";
const registered = { ...devicesFixture, environment: "sandbox" } satisfies DeviceRegistration;
const { hostId, hostName, taskId } = permission;
const taskKey = hostId + "/" + taskId;
const updateToken = Object.values(registered.activityTokens)[0];
const iso = (time: number) => new Date(time).toISOString();
const heartbeat = (time: number, host = hostId) => ({
  hostId: host, hostName: "Heartbeat name must not override state", eventType: "host_heartbeat" as const,
  staleAfterSeconds: 120, sentAt: iso(time),
});
function event(type: TaskEvent["eventType"], time: number, fields: Partial<TaskEvent> = {}): TaskEvent {
  return { hostId, hostName, taskId, eventType: type, staleAfterSeconds: 120, sentAt: iso(time), ...fields };
}
function post(path: string, value: unknown, secret?: string) {
  return worker.fetch(new Request("https://pronto.test" + path, {
    method: "POST",
    headers: secret ? { authorization: "Bearer " + secret } : undefined,
    body: JSON.stringify(value),
  }), env);
}
async function user(secret = crypto.randomUUID()) {
  const key = await sha256Hex("test-pepper:" + secret);
  return { secret, stub: env.USER_PUSH_COORDINATOR.getByName(key) };
}
function mockApns(statusForToken: (token: string) => Response = () => new Response(null)) {
  return vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    const request = new Request(input, init);
    expect(new URL(request.url).hostname).toMatch(/^api(?:\.sandbox)?\.push\.apple\.com$/);
    return statusForToken(new URL(request.url).pathname.split("/").at(-1) ?? "");
  });
}
async function formatted(call: Parameters<typeof fetch> | undefined) {
  if (!call) throw new Error("Expected APNs request");
  const request = new Request(...call);
  return { url: request.url, headers: Object.fromEntries(request.headers), body: await request.json() };
}

afterEach(() => vi.restoreAllMocks());

it("initializes SQLite and routes bearer-authenticated requests to deterministic per-user RPC", async () => {
  const a = await user();
  const b = await user();
  expect(await (await worker.fetch(new Request("https://pronto.test/health"), env)).json()).toEqual({ ok: true });
  expect((await post(devices, registered)).status).toBe(401);
  expect(await (await post(devices, registered, a.secret)).json()).toEqual({ ok: true });
  expect(await a.stub.getStatus()).toEqual({ devices: 1, active: 0, offline: 0 });
  expect(await (await user(a.secret)).stub.getStatus()).toEqual(await a.stub.getStatus());
  expect(await b.stub.getStatus()).toEqual({ devices: 0, active: 0, offline: 0 });
  expect(await runInDurableObject(a.stub, async (_instance, ctx) => ({
    devices: ctx.storage.sql.exec("SELECT device_id, environment FROM devices").toArray(),
    tokens: ctx.storage.sql.exec("SELECT task_key FROM activity_tokens").toArray(),
    alarm: await ctx.storage.getAlarm(),
  }))).toEqual({ devices: [{ device_id: registered.deviceId, environment: "sandbox" }], tokens: [{ task_key: taskKey }], alarm: null });
});

it("rejects private and unknown fields including nested extras, invalid heartbeat shapes and oversized streams", async () => {
  const { secret, stub } = await user();
  const valid = { ...permission, sentAt: iso(Date.now()) };
  for (const [path, value] of [
    [devices, { ...registered, firstPrompt: "private" }],
    [devices, { ...registered, activityTokens: { "task-42": "AB" } }],
    [events, { ...valid, lastReply: "private" }],
    [events, { ...valid, permissionSummary: { ...permission.permissionSummary, command: "private" } }],
    [events, { ...heartbeat(Date.now()), taskId }],
    [events, { ...heartbeat(Date.now()), model: "sonnet-4.5" }],
    [events, { ...valid, planTotal: 0 }],
    [events, { ...valid, linesAdded: -1 }],
    [events, { ...valid, activeSubtasks: -1 }],
    [events, { ...valid, model: "m".repeat(81) }],
    [events, { ...valid, branch: "b".repeat(121) }],
    [events, { ...valid, sentAt: "2026-02-31T10:00:00Z" }],
  ] as const) {
    const response = await post(path, value, secret);
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "invalid_payload", message: "Payload does not match the v1 contract." });
  }
  const badRegistration = { ...registered, ...{ prompt: "private" } };
  await runInDurableObject(stub, (instance: UserPushCoordinator) =>
    expect(() => instance.registerDevice(badRegistration)).toThrow("Invalid device registration"));
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new Uint8Array(20_000));
      controller.enqueue(new Uint8Array(20_000));
      controller.close();
    },
  });
  const oversized = await worker.fetch(new Request("https://pronto.test" + events, {
    method: "POST", headers: { authorization: "Bearer " + secret }, body: stream,
  }), env);
  expect(oversized.status).toBe(413);
  expect(await stub.getStatus()).toEqual({ devices: 0, active: 0, offline: 0 });
});

it("routes Push-to-Start, update and end with ActivityKit shapes, headers and per-task collapse", async () => {
  const apns = mockApns();
  const { secret, stub } = await user();
  const now = Date.now() - 3_000;
  const { activityTokens, ...initial } = registered;
  expect((await post(devices, initial, secret)).status).toBe(200);
  const waiting = { ...permission, turnStartedAt: iso(now), sentAt: iso(now) };
  expect((await post(events, waiting, secret)).status).toBe(200);
  expect((await post(events, waiting, secret)).status).toBe(200);
  expect(apns).toHaveBeenCalledTimes(1);
  const start = await formatted(apns.mock.calls[0]);
  expect(start.url).toBe("https://api.sandbox.push.apple.com/3/device/" + registered.liveActivityStartToken);
  expect(start.headers).toMatchObject({
    "apns-topic": "app.pronto.client.push-type.liveactivity", "apns-push-type": "liveactivity", "apns-priority": "10",
    "apns-collapse-id": await sha256Hex(taskKey), "apns-expiration": String(Math.ceil((now + 300_000) / 1000)),
  });
  expect(start.body).toEqual({ aps: {
    event: "start", timestamp: expect.any(Number), "relevance-score": 100, "stale-date": Math.floor((now + 300_000) / 1000),
    "attributes-type": "ProntoActivityAttributes", "input-push-token": 1, attributes: { taskId, hostId }, alert: expect.any(Object),
    "content-state": { ...activityState, lastSeenAt: iso(now), turnStartedAt: iso(now) },
  } });
  await stub.registerDevice({ deviceId: initial.deviceId, bundleId: initial.bundleId, environment: initial.environment, activityTokens });
  await stub.ingestHostEvent(event("permission_resolved", now + 1_000));
  await stub.ingestHostEvent(event("turn_finished", now + 2_000, { outcome: "failed" }));
  expect(apns).toHaveBeenCalledTimes(3);
  const update = await formatted(apns.mock.calls[1]);
  const end = await formatted(apns.mock.calls[2]);
  expect(update.url).toBe("https://api.sandbox.push.apple.com/3/device/" + updateToken);
  expect(update.headers["apns-collapse-id"]).toBe(start.headers["apns-collapse-id"]);
  expect(update.body).toEqual({ aps: {
    event: "update", timestamp: expect.any(Number), "relevance-score": 50, "stale-date": Math.floor((now + 121_000) / 1000),
    "content-state": { hostName, phase: "running", title: permission.title, projectName: permission.projectName,
      turnStartedAt: iso(now), lastSeenAt: iso(now + 1_000), contextUsageRatio: permission.contextUsageRatio },
  } });
  expect(end.url).toBe(update.url);
  expect(end.body).toMatchObject({ aps: { event: "end", "dismissal-date": expect.any(Number), "content-state": { phase: "failed" } } });
  expect(end.body).not.toHaveProperty("aps.alert");
  await stub.ingestHostEvent(heartbeat(now + 2_500));
  await stub.ingestHostEvent(event("turn_started", now + 500));
  await stub.registerDevice(registered); // A token that already received end must not receive it again.
  expect(apns).toHaveBeenCalledTimes(3);
  expect(await stub.getStatus()).toEqual({ devices: 1, active: 0, offline: 0 });
  expect(await runInDurableObject(stub, (_instance, ctx) => ctx.storage.getAlarm())).toBeGreaterThan(now + 120_000);
});

it.each([200, 410])("sends exactly one end to a late Push-to-Start token (APNs %i)", async status => {
  const token = "abcd";
  const apns = mockApns(value => new Response(null, { status: value === token ? status : 200 }));
  const { secret, stub } = await user();
  const now = Date.now() - 3_000;
  const { activityTokens: _, ...initial } = registered;
  await stub.registerDevice(initial);
  if (status === 410) {
    await stub.registerDevice({ deviceId: "other-phone", bundleId: initial.bundleId, environment: initial.environment,
      alertToken: token, activityTokens: { [hostId + "/another"]: token } });
  }
  await stub.ingestHostEvent(event("turn_started", now, { title: "Keep terminal title", turnStartedAt: iso(now) }));
  expect((await formatted(apns.mock.calls[0])).body).toMatchObject({ aps: { event: "start" } });
  await stub.ingestHostEvent(event("turn_finished", now + 1_000, { outcome: "failed" }));
  expect(apns).toHaveBeenCalledTimes(1);
  const late = { deviceId: initial.deviceId, bundleId: initial.bundleId, environment: initial.environment,
    activityTokens: { [taskKey]: token } };
  const responses = await Promise.all([post(devices, late, secret),
    post(devices, { ...late, activityTokens: { [taskKey]: token.toUpperCase() } }, secret)]);
  expect(responses.map(response => response.status)).toEqual([200, 200]);
  expect(apns).toHaveBeenCalledTimes(2);
  expect(await formatted(apns.mock.calls[1])).toMatchObject({
    url: "https://api.sandbox.push.apple.com/3/device/" + token,
    body: { aps: { event: "end", "content-state": { title: "Keep terminal title", phase: "failed", lastSeenAt: iso(now + 1_000) } } },
  });
  expect(await runInDurableObject(stub, (_instance, ctx) => ({
    activityTokens: ctx.storage.sql.exec("SELECT push_token FROM activity_tokens").toArray(),
    invalidDeviceTokens: ctx.storage.sql.exec("SELECT device_id FROM devices WHERE alert_token = ?", token).toArray(),
  }))).toEqual({ activityTokens: [], invalidDeviceTokens: [] });

  await runInDurableObject(stub, (_instance, ctx) => {
    ctx.storage.sql.exec("UPDATE recent_ends SET expires_at = ?", Date.now() - 1);
  });
  expect(await runDurableObjectAlarm(stub)).toBe(true);
  await stub.registerDevice({ ...late, activityTokens: { [taskKey]: "1234" } });
  expect(apns).toHaveBeenCalledTimes(2);
  expect(await runInDurableObject(stub, async (_instance, ctx) => ({
    alarm: await ctx.storage.getAlarm(),
    terminalContent: ctx.storage.sql.exec("SELECT content FROM recent_ends").toArray(),
    endAttempts: ctx.storage.sql.exec("SELECT token_hash FROM end_attempts").toArray(),
  }))).toEqual({ alarm: null, terminalContent: [], endAttempts: [] });
});

it("does not apply the previous turn's end to a token registered during a newer active turn", async () => {
  const apns = mockApns();
  const { stub } = await user();
  const { activityTokens, ...initial } = registered;
  const now = Date.now() - 3_000;
  await stub.registerDevice(initial);
  await stub.ingestHostEvent(event("turn_started", now));
  await stub.ingestHostEvent(event("turn_finished", now + 500));
  await stub.ingestHostEvent(event("turn_started", now + 1_000));
  await stub.registerDevice({ deviceId: initial.deviceId, bundleId: initial.bundleId, environment: initial.environment, activityTokens });
  expect(apns).toHaveBeenCalledTimes(2);
  expect((await formatted(apns.mock.calls[1])).body).toMatchObject({ aps: { event: "start" } });
  expect((await stub.getStatus()).active).toBe(1);
});

it("prunes 410 or BadDeviceToken across device and activity tokens and falls back to a production alert", async () => {
  const apns = mockApns(token => token === "ab" ? new Response('{"reason":"Unregistered"}', { status: 410 }) :
    token === "cd" ? new Response('{"reason":"BadDeviceToken"}', { status: 400 }) : new Response(null));
  const { stub } = await user();
  const now = Date.now() - 3_000;
  await stub.registerDevice({ deviceId: "first", bundleId: registered.bundleId, environment: "production",
    alertToken: "ef", liveActivityStartToken: "ab", activityTokens: { [taskKey]: "AB" } });
  await stub.registerDevice({ deviceId: "second", bundleId: registered.bundleId, environment: "production",
    alertToken: "ab", liveActivityStartToken: "cd", activityTokens: { [hostId + "/another"]: "cd" } });
  await stub.ingestHostEvent(event("permission_requested", now));
  const pushes = await Promise.all(apns.mock.calls.map(formatted));
  expect(pushes.map(push => push.url)).toEqual([
    "https://api.push.apple.com/3/device/ab", "https://api.push.apple.com/3/device/ef", "https://api.push.apple.com/3/device/cd",
  ]);
  expect(pushes[1]).toMatchObject({ headers: { "apns-topic": registered.bundleId, "apns-push-type": "alert" },
    body: { aps: { alert: { title: "Permission requested" } } } });
  await stub.ingestHostEvent(event("turn_started", now + 1_000, { taskId: "another" }));
  expect(apns).toHaveBeenCalledTimes(3);
  expect(await runInDurableObject(stub, (_instance, ctx) => ({
    devices: ctx.storage.sql.exec("SELECT alert_token, start_token FROM devices ORDER BY device_id").toArray(),
    tokens: ctx.storage.sql.exec("SELECT push_token FROM activity_tokens").toArray(),
  }))).toEqual({ devices: [{ alert_token: "ef", start_token: null }, { alert_token: null, start_token: null }], tokens: [] });
});

it("keeps permission-specific staleness and ignores duplicate, expired and reordered host heartbeats", async () => {
  const apns = mockApns();
  const { stub } = await user();
  const now = Date.now() - 5_000;
  await stub.registerDevice(registered);
  await stub.ingestHostEvent(event("permission_requested", now - 150_000, { staleAfterSeconds: 300, title: "Keep me", permissionSummary: { id: "p1", kind: "diff" } }));
  const alarm = () => runInDurableObject(stub, (_instance, ctx) => ctx.storage.getAlarm());
  await stub.ingestHostEvent(heartbeat(now - 130_000));
  expect(apns).toHaveBeenCalledTimes(1);
  const permissionUpdate = await formatted(apns.mock.calls[0]);
  expect(permissionUpdate.headers).toMatchObject({ "apns-push-type": "liveactivity", "apns-priority": "10" });
  expect(permissionUpdate.body).toMatchObject({ aps: {
    event: "update", alert: { title: "Permission requested", body: "Open Pronto to review the request." },
  } });
  expect(await alarm()).toBe(now + 150_000);
  await stub.ingestHostEvent(heartbeat(now + 2_000));
  await stub.ingestHostEvent(heartbeat(now + 2_000));
  await stub.ingestHostEvent(heartbeat(now + 1_000));
  await stub.ingestHostEvent(heartbeat(now - 1_000));
  await stub.ingestHostEvent(heartbeat(now + 1_000, "other-host"));
  expect(apns).toHaveBeenCalledTimes(2);
  expect(await alarm()).toBe(now + 302_000);
  const heartbeatUpdate = await formatted(apns.mock.calls[1]);
  expect(heartbeatUpdate.body).not.toHaveProperty("aps.alert");
  expect(heartbeatUpdate.body).toMatchObject({ aps: { event: "update", "relevance-score": 100,
    "content-state": { hostName, title: "Keep me", phase: "waitingPermission", lastSeenAt: iso(now + 2_000), permissionSummary: { id: "p1", kind: "diff" } } } });
  await stub.ingestHostEvent(event("permission_resolved", now + 1_000));
  expect(await alarm()).toBe(now + 122_000);
  expect((await formatted(apns.mock.calls[2])).body).toMatchObject({ aps: { "content-state": { phase: "running", lastSeenAt: iso(now + 2_000) } } });
});

it("fires a real SQLite-backed alarm without a host event, sends offline once, and schedules the next deadline", async () => {
  const apns = mockApns();
  const { stub } = await user();
  await stub.registerDevice(registered);
  const now = Date.now();
  await stub.ingestHostEvent(event("turn_started", now - 29_000, { staleAfterSeconds: 30 }));
  await stub.ingestHostEvent(event("turn_started", now, { taskId: "other-task" }));
  expect(await runInDurableObject(stub, (_instance, ctx) => ctx.storage.getAlarm())).toBe(now + 1_000);
  await expect.poll(async () => (await stub.getStatus()).offline, { timeout: 4_000 }).toBe(1);
  await expect.poll(() => apns.mock.calls.length, { timeout: 2_000 }).toBe(3);
  expect((await formatted(apns.mock.calls[2])).body).toMatchObject({ aps: { event: "update", "relevance-score": 0,
    "content-state": { phase: "offline", lastSeenAt: iso(now - 29_000) } } });
  expect(await runInDurableObject(stub, (_instance, ctx) => ctx.storage.getAlarm())).toBe(now + 120_000);
  await stub.ingestHostEvent(heartbeat(now - 15_000));
  expect((await stub.getStatus()).offline).toBe(1);
  expect(apns).toHaveBeenCalledTimes(3);
  await stub.ingestHostEvent(event("task_closed", now + 2_000, { taskId: "other-task" }));
  expect(await runInDurableObject(stub, (_instance, ctx) => ctx.storage.getAlarm())).toBeGreaterThan(now + 120_000);
});

it("carries optional telemetry across start, update, heartbeat refresh, DO alarm offline, end, and resets on a new turn", async () => {
  const apns = mockApns();
  const { stub } = await user();
  const now = Date.now() - 29_000;
  const { activityTokens, ...initial } = registered;
  await stub.registerDevice(initial);
  await stub.ingestHostEvent(event("turn_started", now, {
    staleAfterSeconds: 30,
    turnStartedAt: iso(now),
    model: "sonnet-4.5",
    branch: "feat/live-activity",
    planCompleted: 1,
    planTotal: 4,
    planLabel: "Inspect schema",
    linesAdded: 42,
    linesRemoved: 7,
    activeSubtasks: 2,
  }));
  const startPush = await formatted(apns.mock.calls[0]);
  expect(startPush.body).toMatchObject({
    aps: {
      event: "start",
      "content-state": {
        phase: "running",
        model: "sonnet-4.5",
        branch: "feat/live-activity",
        planCompleted: 1,
        planTotal: 4,
        planLabel: "Inspect schema",
        linesAdded: 42,
        linesRemoved: 7,
        activeSubtasks: 2,
      },
    },
  });

  await stub.registerDevice({ deviceId: initial.deviceId, bundleId: initial.bundleId, environment: initial.environment, activityTokens });
  await stub.ingestHostEvent(event("permission_requested", now + 500, {
    staleAfterSeconds: 30,
    permissionSummary: { id: "perm-1", kind: "diff" },
    planCompleted: 2,
    planLabel: "Approve diff",
    linesAdded: 90,
  }));
  expect((await formatted(apns.mock.calls[1])).body).toMatchObject({
    aps: {
      event: "update",
      "content-state": {
        phase: "waitingPermission",
        model: "sonnet-4.5",
        branch: "feat/live-activity",
        planCompleted: 2,
        planTotal: 4,
        planLabel: "Approve diff",
        linesAdded: 90,
        linesRemoved: 7,
        activeSubtasks: 2,
      },
    },
  });

  await stub.ingestHostEvent(heartbeat(now + 800));
  expect((await formatted(apns.mock.calls[2])).body).toMatchObject({
    aps: {
      event: "update",
      "content-state": {
        phase: "waitingPermission",
        model: "sonnet-4.5",
        planCompleted: 2,
        planTotal: 4,
        linesAdded: 90,
        activeSubtasks: 2,
      },
    },
  });

  await expect.poll(async () => (await stub.getStatus()).offline, { timeout: 4_000 }).toBe(1);
  await expect.poll(() => apns.mock.calls.length, { timeout: 2_000 }).toBe(4);
  expect((await formatted(apns.mock.calls[3])).body).toMatchObject({
    aps: {
      event: "update",
      "content-state": {
        phase: "offline",
        model: "sonnet-4.5",
        branch: "feat/live-activity",
        planCompleted: 2,
        planTotal: 4,
        linesAdded: 90,
        activeSubtasks: 2,
      },
    },
  });

  await stub.ingestHostEvent(event("turn_finished", now + 1_500, { outcome: "completed" }));
  expect((await formatted(apns.mock.calls[4])).body).toMatchObject({
    aps: {
      event: "end",
      "content-state": {
        phase: "completed",
        model: "sonnet-4.5",
        branch: "feat/live-activity",
        planCompleted: 2,
        planTotal: 4,
        linesAdded: 90,
        linesRemoved: 7,
        activeSubtasks: 2,
      },
    },
  });

  await stub.registerDevice(initial);
  await stub.ingestHostEvent(event("turn_started", now + 2_000, { turnStartedAt: iso(now + 2_000), model: "gpt-5.4" }));
  const nextTurnState = (await formatted(apns.mock.calls[5])).body as { aps: { "content-state": Record<string, unknown> } };
  expect(nextTurnState.aps["content-state"]).toEqual({
    hostName,
    lastSeenAt: iso(now + 2_000),
    turnStartedAt: iso(now + 2_000),
    phase: "running",
    model: "gpt-5.4",
  });
});
