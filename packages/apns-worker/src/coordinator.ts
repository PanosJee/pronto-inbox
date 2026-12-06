import { DurableObject } from "cloudflare:workers";
import { sendPush, type LiveActivity, type Push } from "./apns";
import { sha256Hex } from "./auth";
import { isHostEvent, isOutcome, isRegistration, type ActivityContentState, type DeviceRegistration, type PushHostEvent, type TaskEvent } from "./contracts";
import { providerToken } from "./jwt";

type Activity = {
  task_key: string;
  host_id: string;
  task_id: string;
  content: string | null;
  turn_at: number | null;
  generation: number;
  lifecycle_at: number;
  last_seen_at: number;
  stale_ms: number;
  stale_at: number | null;
  marked_offline: number;
};
type Recipient = {
  device_id: string;
  bundle_id: string;
  environment: DeviceRegistration["environment"];
  alert_token: string | null;
  start_token: string | null;
  push_token: string | null;
  start_sent: number | null;
};
type Delivery = {
  activity: Activity;
  content: ActivityContentState;
} & (
  | { kind: "end"; recipients: Recipient[]; dismissNow: boolean; late: boolean }
  | { kind: "refresh" }
  | { kind: "lifecycle"; notifyPermission: boolean }
);

const ok = { ok: true } as const;
const maxFutureSkewMs = 30_000;
const terminalRetentionMs = 5 * 60_000;

export class UserPushCoordinator extends DurableObject<Cloudflare.Env> {
  #delivery = Promise.resolve();

  constructor(ctx: DurableObjectState, env: Cloudflare.Env) {
    super(ctx, env);
    void ctx.blockConcurrencyWhile(async () => {
      ctx.storage.sql.exec(`
        CREATE TABLE IF NOT EXISTS devices (
          device_id TEXT PRIMARY KEY, bundle_id TEXT NOT NULL, environment TEXT NOT NULL,
          alert_token TEXT, start_token TEXT, updated_at INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE IF NOT EXISTS live_activities (
          task_key TEXT PRIMARY KEY, host_id TEXT NOT NULL, task_id TEXT NOT NULL,
          content TEXT, turn_at INTEGER, generation INTEGER NOT NULL, lifecycle_at INTEGER NOT NULL,
          last_seen_at INTEGER NOT NULL, stale_ms INTEGER NOT NULL, stale_at INTEGER,
          marked_offline INTEGER NOT NULL
        ) STRICT;
        CREATE INDEX IF NOT EXISTS activity_deadlines ON live_activities(stale_at)
          WHERE marked_offline = 0 AND stale_at IS NOT NULL;
        CREATE INDEX IF NOT EXISTS activity_hosts ON live_activities(host_id) WHERE stale_at IS NOT NULL;
        CREATE TABLE IF NOT EXISTS activity_tokens (
          device_id TEXT NOT NULL REFERENCES devices(device_id), task_key TEXT NOT NULL,
          push_token TEXT, start_sent INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (device_id, task_key)
        ) STRICT;
        CREATE INDEX IF NOT EXISTS tokens_by_task ON activity_tokens(task_key);
        CREATE TABLE IF NOT EXISTS recent_ends (
          task_key TEXT PRIMARY KEY, content TEXT NOT NULL, expires_at INTEGER NOT NULL, dismiss_now INTEGER NOT NULL
        ) STRICT;
        CREATE INDEX IF NOT EXISTS recent_end_deadlines ON recent_ends(expires_at);
        CREATE TABLE IF NOT EXISTS end_attempts (
          task_key TEXT NOT NULL REFERENCES recent_ends(task_key) ON DELETE CASCADE,
          token_hash TEXT NOT NULL, PRIMARY KEY (task_key, token_hash)
        ) STRICT;
      `);
    });
  }

  registerDevice(payload: DeviceRegistration) {
    if (!isRegistration(payload)) throw new TypeError("Invalid device registration.");
    const sql = this.ctx.storage.sql;
    const now = Date.now();
    const deliveries = this.ctx.storage.transactionSync(() => {
      sql.exec(`DELETE FROM activity_tokens WHERE device_id IN (
        SELECT device_id FROM devices WHERE device_id = ? AND (bundle_id <> ? OR environment <> ?)
      )`, payload.deviceId, payload.bundleId, payload.environment);
      sql.exec(`INSERT INTO devices VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(device_id) DO UPDATE SET
          alert_token = CASE WHEN bundle_id = excluded.bundle_id AND environment = excluded.environment
            THEN COALESCE(excluded.alert_token, alert_token) ELSE excluded.alert_token END,
          start_token = CASE WHEN bundle_id = excluded.bundle_id AND environment = excluded.environment
            THEN COALESCE(excluded.start_token, start_token) ELSE excluded.start_token END,
          bundle_id = excluded.bundle_id, environment = excluded.environment, updated_at = excluded.updated_at`,
      payload.deviceId, payload.bundleId, payload.environment, payload.alertToken?.toLowerCase() ?? null,
      payload.liveActivityStartToken?.toLowerCase() ?? null, now);
      const deliveries: Delivery[] = [];
      for (const [key, registeredToken] of Object.entries(payload.activityTokens ?? {})) {
        const token = registeredToken.toLowerCase();
        const [terminal] = sql.exec<Activity & { end_content: string | null; dismiss_now: number | null }>(`
          SELECT activity.*, recent_ends.content AS end_content, dismiss_now
          FROM live_activities AS activity LEFT JOIN recent_ends
            ON activity.task_key = recent_ends.task_key AND expires_at > ?
          WHERE activity.task_key = ? AND activity.stale_at IS NULL`, now, key).toArray();
        if (terminal) {
          if (terminal.end_content !== null) {
            const content: ActivityContentState = JSON.parse(terminal.end_content);
            deliveries.push({
              kind: "end", activity: terminal, content, dismissNow: terminal.dismiss_now === 1, late: true,
              recipients: [{ device_id: payload.deviceId, bundle_id: payload.bundleId, environment: payload.environment,
                push_token: token, alert_token: null, start_token: null, start_sent: null }],
            });
          }
          continue;
        }
        // v1 carries only host/task identity, so a token arriving during a newer
        // active turn follows ordinary registration; it cannot safely receive the old end.
        sql.exec(`INSERT INTO activity_tokens(device_id, task_key, push_token) VALUES (?, ?, ?)
          ON CONFLICT(device_id, task_key) DO UPDATE SET push_token = excluded.push_token`, payload.deviceId, key, token);
      }
      return deliveries;
    });
    return this.#dispatch(deliveries).then(() => ok);
  }

  getStatus() {
    const sql = this.ctx.storage.sql;
    return sql.exec<{ devices: number; active: number; offline: number }>(`SELECT
      (SELECT count(*) FROM devices) AS devices,
      (SELECT count(*) FROM live_activities WHERE stale_at IS NOT NULL AND marked_offline = 0) AS active,
      (SELECT count(*) FROM live_activities WHERE marked_offline = 1) AS offline`).one();
  }

  async ingestHostEvent(event: PushHostEvent) {
    if (!isHostEvent(event)) throw new TypeError("Invalid host event.");
    const now = Date.now();
    const sentAt = Date.parse(event.sentAt);
    if (sentAt > now + maxFutureSkewMs) return ok;
    const deliveries = this.ctx.storage.transactionSync(() => {
      if (event.eventType === "host_heartbeat") return this.#heartbeat(event, sentAt, now);
      const delivery = this.#transition(event, sentAt, now);
      return delivery ? [delivery] : [];
    });
    const alarm = this.#scheduleAlarm();
    await Promise.all([alarm, this.#dispatch(deliveries)]);
    return ok;
  }

  #heartbeat(event: Extract<PushHostEvent, { eventType: "host_heartbeat" }>, sentAt: number, now: number): Delivery[] {
    if (sentAt + event.staleAfterSeconds * 1_000 <= now) return [];
    const sql = this.ctx.storage.sql;
    const activities = sql.exec<Activity>(`SELECT * FROM live_activities
      WHERE host_id = ? AND stale_at IS NOT NULL AND last_seen_at < ? AND lifecycle_at < ?
        AND (marked_offline = 0 OR stale_at < ?)`, event.hostId, sentAt, sentAt, sentAt).toArray();
    const deliveries: Delivery[] = [];
    for (const activity of activities) {
      const staleAt = Math.min(now, sentAt) + activity.stale_ms;
      if (!activity.content || staleAt <= now || (activity.stale_at !== null && staleAt < activity.stale_at)) continue;
      const content: ActivityContentState = JSON.parse(activity.content);
      content.lastSeenAt = event.sentAt;
      activity.content = JSON.stringify(content);
      activity.last_seen_at = sentAt;
      activity.stale_at = staleAt;
      activity.marked_offline = 0;
      sql.exec(`UPDATE live_activities SET content = ?, last_seen_at = ?, stale_at = ?, marked_offline = 0
        WHERE task_key = ?`, activity.content, sentAt, staleAt, activity.task_key);
      deliveries.push({ kind: "refresh", activity, content });
    }
    return deliveries;
  }

  #transition(event: TaskEvent, sentAt: number, now: number): Delivery | undefined {
    const sql = this.ctx.storage.sql;
    const key = event.hostId + "/" + event.taskId;
    const [previous] = sql.exec<Activity>("SELECT * FROM live_activities WHERE task_key = ?", key).toArray();
    const ending = event.eventType === "turn_finished" || event.eventType === "task_closed";
    const starting = event.eventType === "turn_started";
    const explicitTurnAt = event.turnStartedAt === undefined ? undefined : Date.parse(event.turnStartedAt);
    if (previous && (sentAt <= previous.lifecycle_at ||
      (previous.stale_at === null && !starting && !ending) ||
      (explicitTurnAt !== undefined && previous.turn_at !== null && explicitTurnAt < previous.turn_at && event.eventType !== "task_closed"))) return;

    const old: ActivityContentState | undefined = !starting && previous?.content ? JSON.parse(previous.content) : undefined;
    const lastSeen = !starting && previous && previous.last_seen_at > sentAt && old ? old.lastSeenAt : event.sentAt;
    const phase = ending ? event.outcome ?? (isOutcome(event.phase) ? event.phase : "completed") :
      event.eventType === "permission_requested" ? "waitingPermission" : "running";
    const content: ActivityContentState = { hostName: event.hostName, lastSeenAt: lastSeen, phase };
    const {
      title = old?.title,
      projectName = old?.projectName,
      turnStartedAt = old?.turnStartedAt,
      contextUsageRatio = old?.contextUsageRatio,
      model = old?.model,
      branch = old?.branch,
      planCompleted = old?.planCompleted,
      planTotal = old?.planTotal,
      planLabel = old?.planLabel,
      linesAdded = old?.linesAdded,
      linesRemoved = old?.linesRemoved,
      activeSubtasks = old?.activeSubtasks,
    } = event;
    if (title !== undefined) content.title = title;
    if (projectName !== undefined) content.projectName = projectName;
    if (turnStartedAt !== undefined) content.turnStartedAt = turnStartedAt;
    if (contextUsageRatio !== undefined) content.contextUsageRatio = contextUsageRatio;
    if (model !== undefined) content.model = model;
    if (branch !== undefined) content.branch = branch;
    if (planCompleted !== undefined) content.planCompleted = planCompleted;
    if (planTotal !== undefined) content.planTotal = planTotal;
    if (planLabel !== undefined) content.planLabel = planLabel;
    if (linesAdded !== undefined) content.linesAdded = linesAdded;
    if (linesRemoved !== undefined) content.linesRemoved = linesRemoved;
    if (activeSubtasks !== undefined) content.activeSubtasks = activeSubtasks;
    if (phase === "waitingPermission" && event.permissionSummary !== undefined) content.permissionSummary = event.permissionSummary;

    const seenAt = Date.parse(lastSeen);
    const staleMs = event.staleAfterSeconds * 1_000;
    const activity: Activity = {
      task_key: key, host_id: event.hostId, task_id: event.taskId,
      content: ending ? null : JSON.stringify(content),
      turn_at: explicitTurnAt ?? (starting ? null : previous?.turn_at ?? null),
      generation: starting ? sentAt : previous?.generation ?? sentAt, lifecycle_at: sentAt,
      last_seen_at: seenAt, stale_ms: ending ? 0 : staleMs,
      stale_at: ending ? null : Math.min(now, seenAt) + staleMs, marked_offline: 0,
    };
    sql.exec(`INSERT OR REPLACE INTO live_activities VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      key, event.hostId, event.taskId, activity.content, activity.turn_at, activity.generation, sentAt,
      activity.last_seen_at, activity.stale_ms, activity.stale_at, activity.marked_offline);
    if (ending) {
      const dismissNow = event.eventType === "task_closed";
      if (previous?.stale_at != null) {
        sql.exec("INSERT INTO recent_ends VALUES (?, ?, ?, ?)", key, JSON.stringify(content), now + terminalRetentionMs, Number(dismissNow));
      } else if (dismissNow) {
        sql.exec("UPDATE recent_ends SET dismiss_now = 1 WHERE task_key = ?", key);
      }
      const recipients = this.#recipients(key).filter(device => device.push_token !== null);
      sql.exec("DELETE FROM activity_tokens WHERE task_key = ?", key);
      return { kind: "end", activity, content, recipients, dismissNow, late: false };
    }
    if (starting && previous?.stale_at === null) sql.exec("DELETE FROM recent_ends WHERE task_key = ?", key);
    if (activity.stale_at !== null && activity.stale_at > now) {
      return { kind: "lifecycle", activity, content, notifyPermission: event.eventType === "permission_requested" };
    }
  }

  async alarm() {
    const sql = this.ctx.storage.sql;
    const deliveries = this.ctx.storage.transactionSync(() => {
      const now = Date.now();
      sql.exec("DELETE FROM recent_ends WHERE expires_at <= ?", now);
      const due = sql.exec<Activity>(`UPDATE live_activities SET marked_offline = 1
        WHERE marked_offline = 0 AND stale_at <= ? RETURNING *`, now).toArray();
      return due.flatMap((activity): Delivery[] => {
        if (!activity.content) return [];
        const content: ActivityContentState = JSON.parse(activity.content);
        content.phase = "offline";
        return [{ kind: "refresh", activity, content }];
      });
    });
    await Promise.all([this.#scheduleAlarm(), this.#dispatch(deliveries)]);
  }

  #scheduleAlarm(): Promise<void> {
    const storage = this.ctx.storage;
    const { next } = storage.sql.exec<{ next: number | null }>(`SELECT min(deadline) AS next FROM (
      SELECT min(stale_at) AS deadline FROM live_activities WHERE marked_offline = 0 AND stale_at IS NOT NULL
      UNION ALL SELECT min(expires_at) FROM recent_ends
    )`).one();
    return next === null ? storage.deleteAlarm() : storage.setAlarm(next);
  }

  #recipients(key: string) {
    return this.ctx.storage.sql.exec<Recipient>(`SELECT devices.device_id, bundle_id, environment,
      alert_token, start_token, push_token, start_sent FROM devices
      LEFT JOIN activity_tokens ON devices.device_id = activity_tokens.device_id AND task_key = ?`, key).toArray();
  }

  #dispatch(deliveries: Delivery[]): Promise<void> {
    if (!deliveries.length) return Promise.resolve();
    // Persist first; serialize only outbound APNs work, never hold an input gate across fetch.
    const next = this.#delivery.then(async () => {
      for (const delivery of deliveries) await this.#deliver(delivery);
    });
    this.#delivery = next.catch(() => undefined);
    return next;
  }

  async #deliver(delivery: Delivery) {
    const { activity: { task_key, host_id, task_id, stale_at, generation }, content, kind } = delivery;
    const recipients = kind === "end" ? delivery.recipients : this.#recipients(task_key);
    if (!recipients.length) return;
    let jwt: string;
    try {
      jwt = await providerToken(this.env);
    } catch {
      console.error(JSON.stringify({ event: "apns_signing_failed" }));
      return;
    }
    const collapseId = await sha256Hex(task_key);
    const timestamp = Math.floor(Date.now() / 1_000);
    const expiration = kind === "end" || content.phase === "offline" ? timestamp + 60 : Math.ceil((stale_at ?? 0) / 1_000);
    if (expiration <= timestamp) return;
    const notify = kind === "lifecycle" && delivery.notifyPermission;
    const alert = notify ? { title: "Permission requested", body: "Open Pronto to review the request." } :
      { title: "Task started", body: "Open Pronto to view the task." };
    const timeline = { timestamp, "relevance-score": notify || content.phase === "waitingPermission" ? 100 : kind === "end" || content.phase === "offline" ? 0 : 50, "content-state": content };
    const invalidTokens = new Set<string>();

    for (const device of recipients) {
      if (kind !== "end" && !this.#isCurrentTurn(task_key, generation)) return;
      const target = { bundleId: device.bundle_id, environment: device.environment, collapseId, expiration };
      const staleDate = Math.floor((stale_at ?? 0) / 1_000);
      let delivered = false;
      if (device.push_token && kind === "end") {
        const tokenHash = await sha256Hex(device.push_token);
        if (!this.#claimEnd(task_key, generation, tokenHash, delivery.late)) continue;
        await this.#send({ ...target, token: device.push_token, type: "liveactivity", priority: 10,
          aps: { ...timeline, event: "end", "dismissal-date": timestamp + (delivery.dismissNow ? 0 : 60) } }, jwt, invalidTokens);
      } else if (device.push_token) {
        delivered = await this.#send({ ...target, token: device.push_token, type: "liveactivity", priority: notify ? 10 : 5,
          aps: { ...timeline, event: "update", "stale-date": staleDate, ...(notify ? { alert } : {}) } }, jwt, invalidTokens);
      } else if (kind === "lifecycle" && device.start_token && !device.start_sent) {
        const aps: LiveActivity = { ...timeline, event: "start", "stale-date": staleDate, alert, "input-push-token": 1,
          "attributes-type": "ProntoActivityAttributes", attributes: { hostId: host_id, taskId: task_id } };
        delivered = await this.#send({ ...target, token: device.start_token, type: "liveactivity", priority: 10, aps }, jwt, invalidTokens);
        if (delivered && this.#isCurrentTurn(task_key, generation)) {
          this.ctx.storage.sql.exec(`INSERT INTO activity_tokens(device_id, task_key, start_sent)
            SELECT device_id, ?, 1 FROM devices WHERE device_id = ? AND bundle_id = ? AND environment = ?
            ON CONFLICT(device_id, task_key) DO UPDATE SET start_sent = 1`, task_key, device.device_id, device.bundle_id, device.environment);
        }
      }
      if (notify && !delivered && device.alert_token && this.#isCurrentTurn(task_key, generation)) {
        await this.#send({ ...target, token: device.alert_token, type: "alert", priority: 10, aps: { alert } }, jwt, invalidTokens);
      }
    }
  }

  #claimEnd(key: string, generation: number, tokenHash: string, late: boolean): boolean {
    const sql = this.ctx.storage.sql;
    // v1 registrations have no turn/Activity ID. Never send a queued late end
    // once the task has reopened, even if it has since ended again.
    const terminal = sql.exec(`SELECT 1 FROM recent_ends JOIN live_activities USING (task_key)
      WHERE task_key = ? AND generation = ? AND stale_at IS NULL AND expires_at > ?`, key, generation, Date.now()).toArray();
    if (!terminal.length) return !late; // A normal end already captured its token before clearing the turn.
    return sql.exec(`INSERT INTO end_attempts VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING token_hash`,
      key, tokenHash).toArray().length > 0;
  }

  #isCurrentTurn(key: string, generation: number): boolean {
    return this.ctx.storage.sql.exec("SELECT 1 FROM live_activities WHERE task_key = ? AND generation = ? AND stale_at IS NOT NULL", key, generation).toArray().length > 0;
  }

  async #send(push: Push, jwt: string, invalidTokens: Set<string>): Promise<boolean> {
    if (invalidTokens.has(push.token)) return false;
    const result = await sendPush(push, jwt);
    if (result.invalidToken) {
      invalidTokens.add(push.token);
      const sql = this.ctx.storage.sql;
      this.ctx.storage.transactionSync(() => {
        sql.exec("UPDATE devices SET alert_token = NULL WHERE alert_token = ?", push.token);
        sql.exec("UPDATE devices SET start_token = NULL WHERE start_token = ?", push.token);
        sql.exec("DELETE FROM activity_tokens WHERE push_token = ? AND start_sent = 0", push.token);
        sql.exec("UPDATE activity_tokens SET push_token = NULL WHERE push_token = ?", push.token);
      });
    } else if (!result.ok) {
      console.error(JSON.stringify({ event: "apns_delivery_failed", status: result.status }));
    }
    return result.ok;
  }
}
