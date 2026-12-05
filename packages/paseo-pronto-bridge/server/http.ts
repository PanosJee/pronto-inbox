import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import type { z } from 'zod';
import { createTaskRequest, deviceRegistration, idPattern, permissionResponse, taskAction, taskCreationWorkspaceId, type DeviceRegistration, type PermissionResponse, type TaskAction } from '../shared/wire.js';
import type { Host } from './discovery.js';
import type { MediaPayload } from './media.js';
import type { Feed, PendingPermission } from './projector.js';
import type { TaskCreationService } from './task-creation.js';

export class HttpError extends Error {
  constructor(readonly status: number, readonly code: string, message: string) { super(message); }
}

type Events = {
  heartbeat: { hostId: string; serverTime: string };
  feed_patch: Feed;
  permission_requested: PendingPermission;
  permission_resolved: { hostId: string; agentId: string; permissionId: string };
  turn_started: { hostId: string; taskId: string; turnStartedAt: string };
  turn_finished: { hostId: string; taskId: string; turnEndedAt: string; outcome: 'completed' | 'failed' | 'canceled' };
  host_changed: Host;
};

export interface HttpOptions {
  port: number;
  servePort: number;
  hostId: string;
  tailnetDnsName(): string | undefined;
  allowedTailnetLogins?: readonly string[];
  heartbeatMs?: number;
  nextEventId?(): number;
  health(): unknown;
  hosts(): unknown;
  feed(): Feed;
  detail(id: string): Promise<unknown>;
  media?(taskId: string, mediaId: string): Promise<MediaPayload | undefined>;
  taskCreation: TaskCreationService;
  action(id: string, action: TaskAction): Promise<void>;
  permission(id: string, response: PermissionResponse): Promise<void>;
  registerDevice(payload: DeviceRegistration): Promise<DeviceRegistration>;
  forwardDeviceRegistration?(device: DeviceRegistration): Promise<void>;
}

const bodyLimit = 64 * 1024;
async function readJson<T>(req: IncomingMessage, schema: z.ZodType<T>): Promise<T> {
  if (req.headers['content-type']?.split(';', 1)[0]?.trim().toLowerCase() !== 'application/json') {
    throw new HttpError(415, 'content_type_required', 'Expected application/json.');
  }
  if (Number(req.headers['content-length']) > bodyLimit) throw new HttpError(413, 'body_too_large', 'Request body exceeds 64 KiB.');
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    size += chunk.length;
    if (size > bodyLimit) throw new HttpError(413, 'body_too_large', 'Request body exceeds 64 KiB.');
    chunks.push(chunk);
  }
  let value: unknown;
  try { value = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
  catch { throw new HttpError(400, 'invalid_json', 'Malformed JSON body.'); }
  const parsed = schema.safeParse(value);
  if (!parsed.success) throw new HttpError(400, 'invalid_request', 'Request does not match the v1 contract.');
  return parsed.data;
}

function sendJson(res: ServerResponse, status: number, value: unknown) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(JSON.stringify(value));
}

function routeId(value: string) {
  let id: string;
  try { id = decodeURIComponent(value); }
  catch { throw new HttpError(400, 'invalid_id', 'Invalid ID.'); }
  if (!idPattern.test(id)) throw new HttpError(400, 'invalid_id', 'Invalid ID.');
  return id;
}

export function createBridgeHttp(options: HttpOptions) {
  const clients = new Set<ServerResponse>();
  const allow = options.allowedTailnetLogins && new Set(options.allowedTailnetLogins);
  let heartbeat: NodeJS.Timeout | undefined;
  let seq = 0;
  function write<Event extends keyof Events>(event: Event, data: Events[Event], client?: ServerResponse) {
    if (!client && !clients.size) return;
    const frame = `id: ${options.nextEventId?.() ?? ++seq}\nevent: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
    for (const res of client ? [client] : clients) {
      // Permit a large feed frame; a reader already backlogged beyond this cap reconnects.
      if (res.writableLength > 256 * 1024) res.destroy();
      else res.write(frame);
    }
  }
  const heartbeatData = () => ({ hostId: options.hostId, serverTime: new Date().toISOString() });
  function detach(res: ServerResponse) {
    clients.delete(res);
    if (!clients.size) { clearInterval(heartbeat); heartbeat = undefined; }
  }
  function stream(res: ServerResponse) {
    res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-cache, no-store, no-transform', 'X-Accel-Buffering': 'no', 'X-Content-Type-Options': 'nosniff' });
    res.flushHeaders();
    clients.add(res);
    res.once('close', () => detach(res));
    if (!heartbeat) heartbeat = setInterval(() => write('heartbeat', heartbeatData()), options.heartbeatMs ?? 15_000);
    write('heartbeat', heartbeatData(), res);
    try { write('feed_patch', options.feed(), res); }
    catch (error) { if (!(error instanceof HttpError) || error.status !== 503) throw error; }
  }
  async function route(req: IncomingMessage, res: ServerResponse) {
    // Browser origins are not clients. Bind HTTP authority to loopback or this verified MagicDNS
    // name so an arbitrary DNS name cannot reach the local service via rebinding.
    // Serve strips client-supplied values and sets this marker on public Funnel requests.
    if (req.headers['tailscale-funnel-request'] !== undefined) {
      throw new HttpError(403, 'forbidden', 'Pronto does not accept public Funnel traffic.');
    }
    const host = req.headers.host?.toLowerCase();
    const port = (server.address() as AddressInfo | null)?.port;
    const dns = options.tailnetDnsName();
    if (req.socket.remoteAddress !== '127.0.0.1' || req.headers.origin !== undefined ||
      (host !== `127.0.0.1:${port}` && host !== `localhost:${port}` &&
        (!dns || (host !== `${dns}:${options.servePort}` && !(options.servePort === 443 && host === dns))))) {
      throw new HttpError(403, 'forbidden', 'Bridge requests must come through loopback or Tailscale Serve.');
    }
    const login = req.headersDistinct['tailscale-user-login'];
    if (allow && (login?.length !== 1 || !allow.has(login[0]!))) {
      throw new HttpError(403, 'forbidden', 'Tailnet login is not allowed.');
    }
    const path = req.url?.split('?', 1)[0];
    if (req.method === 'GET') {
      if (path === '/v1/health') return sendJson(res, 200, options.health());
      if (path === '/v1/hosts') return sendJson(res, 200, options.hosts());
      if (path === '/v1/feed') return sendJson(res, 200, options.feed());
      if (path === '/v1/events') return stream(res);
      if (path === '/v1/task-creation') {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        let workspaceId: string | undefined;
        for (const [key, value] of query) {
          if (key !== 'workspaceId' || workspaceId !== undefined || !taskCreationWorkspaceId.safeParse(value).success) {
            throw new HttpError(400, 'invalid_request', 'Expected a single workspaceId query parameter or none.');
          }
          workspaceId = value;
        }
        return sendJson(res, 200, await options.taskCreation.options(workspaceId));
      }
      const mediaMatch = /^\/v1\/tasks\/([^/]+)\/media\/([^/]+)$/.exec(path ?? '');
      if (mediaMatch) {
        const taskId = routeId(mediaMatch[1]!);
        const mediaId = routeId(mediaMatch[2]!);
        const payload = await options.media?.(taskId, mediaId);
        if (!payload) throw new HttpError(404, 'media_not_found', 'Task media not found.');
        res.writeHead(200, {
          'Content-Type': payload.mimeType,
          'Content-Length': String(payload.data.length),
          'Cache-Control': 'private, max-age=300',
          'Content-Disposition': 'inline',
          'X-Content-Type-Options': 'nosniff',
        });
        res.end(payload.data);
        return;
      }
      const task = /^\/v1\/tasks\/([^/]+)$/.exec(path ?? '')?.[1];
      if (task) return sendJson(res, 200, await options.detail(routeId(task)));
    } else if (req.method === 'POST') {
      if (path === '/v1/tasks') return sendJson(res, 201, await options.taskCreation.create(await readJson(req, createTaskRequest)));
      const actionId = /^\/v1\/tasks\/([^/]+)\/action$/.exec(path ?? '')?.[1];
      const permissionId = /^\/v1\/permissions\/([^/]+)\/respond$/.exec(path ?? '')?.[1];
      if (actionId) await options.action(routeId(actionId), await readJson(req, taskAction));
      else if (permissionId) await options.permission(routeId(permissionId), await readJson(req, permissionResponse));
      else if (path === '/v1/devices') {
        const device = await options.registerDevice(await readJson(req, deviceRegistration));
        if (options.forwardDeviceRegistration) {
          try { await options.forwardDeviceRegistration(device); }
          catch { throw new HttpError(502, 'device_forward_failed', 'Device was saved locally but forwarding failed.'); }
        }
      } else throw new HttpError(404, 'not_found', 'No such bridge route.');
      return sendJson(res, 200, { ok: true });
    }
    throw new HttpError(404, 'not_found', 'No such bridge route.');
  }

  const server = createServer({ headersTimeout: 10_000, requestTimeout: 15_000 }, (req, res) => {
    void route(req, res).catch((error: unknown) => {
      if (res.destroyed || res.headersSent) { res.destroy(); return; }
      if (!req.complete) res.setHeader('Connection', 'close');
      const fault = error instanceof HttpError ? error : new HttpError(500, 'internal_error', 'Bridge operation failed.');
      sendJson(res, fault.status, { error: fault.code, message: fault.message });
    });
  });
  return {
    publish: write,
    async listen(): Promise<number> {
      return new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(options.port, '127.0.0.1', () => {
          server.off('error', reject);
          resolve((server.address() as AddressInfo).port);
        });
      });
    },
    async close(): Promise<void> {
      clearInterval(heartbeat);
      heartbeat = undefined;
      for (const res of clients) res.end();
      clients.clear();
      await new Promise<void>((resolve) => {
        server.close(() => resolve());
        server.closeAllConnections();
      });
    },
  };
}
