import { bearerSecret, userKey } from "./auth";
import { isHostEvent, isRegistration } from "./contracts";

export { UserPushCoordinator } from "./coordinator";

const bodyLimit = 32 * 1024;
const headers = { "cache-control": "no-store" };

function error(status: number, error: string, message: string, extra?: Record<string, string>) {
  return Response.json({ error, message }, { status, headers: { ...headers, ...extra } });
}

async function readJson(request: Request): Promise<{ value: unknown } | { error: Response }> {
  const tooLarge = () => error(413, "body_too_large", "Request body exceeds 32 KiB.");
  if (Number(request.headers.get("content-length")) > bodyLimit) return { error: tooLarge() };
  const reader = request.body?.getReader();
  if (!reader) return { error: error(400, "invalid_json", "Expected a JSON body.") };
  const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: false });
  let length = 0;
  let text = "";
  try {
    for (let chunk = await reader.read(); !chunk.done; chunk = await reader.read()) {
      length += chunk.value.byteLength;
      if (length > bodyLimit) return { error: tooLarge() };
      text += decoder.decode(chunk.value, { stream: true });
    }
    return { value: JSON.parse(text + decoder.decode()) };
  } catch {
    return { error: error(400, "invalid_json", "Expected a JSON body.") };
  } finally {
    await reader.cancel().catch(() => undefined);
  }
}

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === "/health") {
      if (request.method !== "GET") return error(405, "method_not_allowed", "Expected GET.", { allow: "GET" });
      return Response.json({ ok: true }, { headers });
    }
    if (pathname !== "/v1/devices" && pathname !== "/v1/push/events") return error(404, "not_found", "Unknown route.");
    if (request.method !== "POST") return error(405, "method_not_allowed", "Expected POST.", { allow: "POST" });
    const secret = bearerSecret(request.headers.get("authorization"));
    if (!secret) return error(401, "unauthorized", "A bearer capability is required.", { "www-authenticate": "Bearer" });
    const body = await readJson(request);
    if ("error" in body) return body.error;
    try {
      if (pathname === "/v1/devices" && isRegistration(body.value)) {
        const stub = env.USER_PUSH_COORDINATOR.getByName(await userKey(secret, env.ACCESS_SHARED_PEPPER));
        const result = await stub.registerDevice(body.value);
        return Response.json(result, { headers });
      }
      if (pathname === "/v1/push/events" && isHostEvent(body.value)) {
        const stub = env.USER_PUSH_COORDINATOR.getByName(await userKey(secret, env.ACCESS_SHARED_PEPPER));
        const result = await stub.ingestHostEvent(body.value);
        return Response.json(result, { headers });
      }
      return error(400, "invalid_payload", "Payload does not match the v1 contract.");
    } catch {
      return error(500, "internal_error", "The request could not be processed.");
    }
  },
} satisfies ExportedHandler<Cloudflare.Env>;
