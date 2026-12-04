import type { ActivityAttributes, ActivityContentState, DeviceRegistration } from "./contracts";

type Alert = { title: string; body: string };
type Timeline = { timestamp: number; "content-state": ActivityContentState; "relevance-score": number };
export type LiveActivity = (
  | { event: "start"; attributes: ActivityAttributes; "attributes-type": "ProntoActivityAttributes"; "input-push-token": 1; alert: Alert; "stale-date": number }
  | { event: "update"; "stale-date": number; alert?: Alert }
  | { event: "end"; "dismissal-date": number }
) & Timeline;
export type Push = {
  token: string;
  bundleId: string;
  environment: DeviceRegistration["environment"];
  collapseId: string;
  expiration: number;
  priority: 5 | 10;
} & ({ type: "liveactivity"; aps: LiveActivity } | { type: "alert"; aps: { alert: Alert } });

type Result = { ok: boolean; status: number; reason: string | null; invalidToken: boolean };

export async function sendPush(push: Push, jwt: string): Promise<Result> {
  const host = push.environment === "sandbox" ? "api.sandbox.push.apple.com" : "api.push.apple.com";
  const topic = push.type === "liveactivity" ? push.bundleId + ".push-type.liveactivity" : push.bundleId;
  try {
    const response = await fetch(`https://${host}/3/device/${push.token}`, {
      method: "POST",
      redirect: "manual",
      signal: AbortSignal.timeout(5_000),
      headers: {
        authorization: "bearer " + jwt,
        "content-type": "application/json",
        "apns-topic": topic,
        "apns-push-type": push.type,
        "apns-priority": String(push.priority),
        "apns-collapse-id": push.collapseId,
        "apns-expiration": String(push.expiration),
      },
      body: JSON.stringify({ aps: push.aps }),
    });
    let reason: string | null = null;
    if (!response.ok) {
      // APNs error bodies are small, and only the documented reason is used.
      const body: unknown = await response.json().catch(() => null);
      if (body && typeof body === "object" && "reason" in body && typeof body.reason === "string") reason = body.reason;
    }
    return { ok: response.ok, status: response.status, reason,
      invalidToken: response.status === 410 || (response.status === 400 && reason === "BadDeviceToken") };
  } catch {
    // Fetch exceptions can include the token-bearing URL. Never propagate or log them.
    return { ok: false, status: 0, reason: null, invalidToken: false };
  }
}
