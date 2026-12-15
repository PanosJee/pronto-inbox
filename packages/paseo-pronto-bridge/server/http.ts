import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import type { z } from 'zod';
import { createTaskRequest, deviceRegistration, idPattern, permissionResponse, summaryQueryMode, taskAction, taskCreationTarget, type DeviceRegistration, type PermissionResponse, type SummaryQueryMode, type TaskAction } from '../shared/wire.js';
import type { Host } from './discovery.js';
import type { MediaPayload } from './media.js';
import type { Feed, PendingPermission } from './projector.js';
import type { TaskCreationService } from './task-creation.js';
import { normalizeEnvFilter, projectFeedToSpec, projectTaskDetailToSpec, renderMuseHtmlPage, specToJsonlPatches, uiActionRequest, type JsonRenderSpec, type TaskDetailLike, type UiEnvironmentFilter } from './json-render.js';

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
  readOnlyUi?: boolean;
  heartbeatMs?: number;
  nextEventId?(): number;
  health(): unknown;
  hosts(): unknown;
  feed(): Feed | Promise<Feed>;
  detail(id: string, options?: { summaryMode?: SummaryQueryMode }): Promise<unknown>;
  summary?(id: string, options?: { mode?: SummaryQueryMode; force?: boolean }): Promise<unknown>;
  media?(taskId: string, mediaId: string): Promise<MediaPayload | undefined>;
  taskCreation: TaskCreationService;
  action(id: string, action: TaskAction): Promise<void>;
  permission(id: string, response: PermissionResponse): Promise<void>;
  registerDevice(payload: DeviceRegistration): Promise<DeviceRegistration>;
  forwardDeviceRegistration?(device: DeviceRegistration): Promise<void>;
}

export interface BridgeHttp {
  publish<Event extends keyof Events>(event: Event, data: Events[Event], client?: ServerResponse): void;
  listen(): Promise<number>;
  close(): Promise<void>;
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

export function createBridgeHttp(options: HttpOptions): BridgeHttp {
  const clients = new Set<ServerResponse>();
  type UiStreamMeta = { readOnly: boolean; envFilter: UiEnvironmentFilter; projectFilter?: string };
  const uiSseClients = new Map<ServerResponse, UiStreamMeta>();
  const uiJsonlClients = new Map<ServerResponse, UiStreamMeta>();
  const allow = options.allowedTailnetLogins && new Set(options.allowedTailnetLogins);
  let heartbeat: NodeJS.Timeout | undefined;
  let seq = 0;
  function writeUiSpec(feed: Feed) {
    if (!uiSseClients.size && !uiJsonlClients.size) return;
    const hostLabel = options.tailnetDnsName() ?? options.hostId;
    const cache = new Map<string, JsonRenderSpec>();
    const specFor = (meta: UiStreamMeta) => {
      const key = `${meta.readOnly ? '1' : '0'}|${meta.envFilter}|${meta.projectFilter ?? ''}`;
      let spec = cache.get(key);
      if (!spec) {
        spec = projectFeedToSpec(feed, { hostLabel, ...meta });
        cache.set(key, spec);
      }
      return spec;
    };
    for (const [res, meta] of uiSseClients) {
      const frame = `id: ${options.nextEventId?.() ?? ++seq}\nevent: spec_patch\ndata: ${JSON.stringify(specFor(meta))}\n\n`;
      if (res.writableLength > 256 * 1024) res.destroy();
      else res.write(frame);
    }
    for (const [res, meta] of uiJsonlClients) {
      const chunk = specToJsonlPatches(specFor(meta));
      if (res.writableLength > 256 * 1024) res.destroy();
      else res.write(chunk);
    }
  }
  function write<Event extends keyof Events>(event: Event, data: Events[Event], client?: ServerResponse) {
    if (!client && event === 'feed_patch') writeUiSpec(data as Feed);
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
  async function stream(res: ServerResponse) {
    res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-cache, no-store, no-transform', 'X-Accel-Buffering': 'no', 'X-Content-Type-Options': 'nosniff' });
    res.flushHeaders();
    clients.add(res);
    res.once('close', () => detach(res));
    if (!heartbeat) heartbeat = setInterval(() => write('heartbeat', heartbeatData()), options.heartbeatMs ?? 15_000);
    write('heartbeat', heartbeatData(), res);
    try { write('feed_patch', await options.feed(), res); }
    catch (error) { if (!(error instanceof HttpError) || error.status !== 503) throw error; }
  }
  async function uiStream(res: ServerResponse, meta: UiStreamMeta, format: 'sse' | 'jsonl') {
    const hostLabel = options.tailnetDnsName() ?? options.hostId;
    if (format === 'jsonl') {
      res.writeHead(200, { 'Content-Type': 'application/x-ndjson; charset=utf-8', 'Cache-Control': 'no-cache, no-store, no-transform', 'X-Accel-Buffering': 'no', 'X-Content-Type-Options': 'nosniff' });
      res.flushHeaders();
      uiJsonlClients.set(res, meta);
      res.once('close', () => uiJsonlClients.delete(res));
      try { res.write(specToJsonlPatches(projectFeedToSpec(await options.feed(), { hostLabel, ...meta }))); }
      catch (error) { if (!(error instanceof HttpError) || error.status !== 503) throw error; }
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-cache, no-store, no-transform', 'X-Accel-Buffering': 'no', 'X-Content-Type-Options': 'nosniff' });
    res.flushHeaders();
    uiSseClients.set(res, meta);
    res.once('close', () => uiSseClients.delete(res));
    try {
      const spec = projectFeedToSpec(await options.feed(), { hostLabel, ...meta });
      res.write(`id: ${options.nextEventId?.() ?? ++seq}\nevent: spec_patch\ndata: ${JSON.stringify(spec)}\n\n`);
    } catch (error) { if (!(error instanceof HttpError) || error.status !== 503) throw error; }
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
    const allowedHost = host === `127.0.0.1:${port}` || host === `localhost:${port}` ||
      Boolean(dns && (host === `${dns}:${options.servePort}` || (options.servePort === 443 && host === dns)));
    const path = req.url?.split('?', 1)[0];
    const origin = req.headers.origin?.toLowerCase();
    const sameOriginUiAction = path === '/v1/ui/action' && origin !== undefined &&
      (origin === `http://${host}` || origin === `https://${host}`);
    if (req.socket.remoteAddress !== '127.0.0.1' || !allowedHost || (origin !== undefined && !sameOriginUiAction)) {
      throw new HttpError(403, 'forbidden', 'Bridge requests must come through loopback or Tailscale Serve.');
    }
    const login = req.headersDistinct['tailscale-user-login'];
    if (allow && (login?.length !== 1 || !allow.has(login[0]!))) {
      throw new HttpError(403, 'forbidden', 'Tailnet login is not allowed.');
    }
    if (req.method === 'GET') {
      if (path === '/v1/health') return sendJson(res, 200, options.health());
      if (path === '/v1/hosts') return sendJson(res, 200, options.hosts());
      if (path === '/v1/feed') return sendJson(res, 200, await options.feed());
      if (path === '/v1/events') return stream(res);
      if (path === '/ui' || path === '/ui/') {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        const readOnly = Boolean(options.readOnlyUi || query.get('readonly') === '1');
        const envFilter = normalizeEnvFilter(query.get('env'));
        const projectFilter = query.get('project')?.trim() || undefined;
        const html = renderMuseHtmlPage({ readOnly, hostLabel: options.tailnetDnsName() ?? options.hostId, envFilter, projectFilter });
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
        res.end(html);
        return;
      }
      if (path === '/v1/ui/spec') {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        const readOnly = Boolean(options.readOnlyUi || query.get('readonly') === '1');
        const envFilter = normalizeEnvFilter(query.get('env'));
        const projectFilter = query.get('project')?.trim() || undefined;
        const spec = projectFeedToSpec(await options.feed(), { hostLabel: options.tailnetDnsName() ?? options.hostId, readOnly, envFilter, projectFilter });
        return sendJson(res, 200, spec);
      }
      if (path === '/v1/ui/stream') {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        const readOnly = Boolean(options.readOnlyUi || query.get('readonly') === '1');
        const envFilter = normalizeEnvFilter(query.get('env'));
        const projectFilter = query.get('project')?.trim() || undefined;
        const format = query.get('format') === 'jsonl' ? 'jsonl' : 'sse';
        return uiStream(res, { readOnly, envFilter, projectFilter }, format);
      }
      const uiTaskId = /^\/v1\/ui\/tasks\/([^/]+)\/spec$/.exec(path ?? '')?.[1];
      if (uiTaskId && path) {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        const readOnly = Boolean(options.readOnlyUi || query.get('readonly') === '1');
        const detail = await options.detail(routeId(uiTaskId), { summaryMode: 'sync' }) as TaskDetailLike;
        return sendJson(res, 200, projectTaskDetailToSpec(detail, { hostLabel: options.tailnetDnsName() ?? options.hostId, readOnly }));
      }
      if (path === '/v1/task-creation') {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        let projectId: string | undefined;
        let folderPath: string | undefined;
        for (const [key, value] of query) {
          if (key === 'projectId' && projectId === undefined && folderPath === undefined && taskCreationTarget.safeParse(value).success) {
            projectId = value;
          } else if (key === 'path' && folderPath === undefined && projectId === undefined && taskCreationTarget.safeParse(value).success) {
            folderPath = value;
          } else {
            throw new HttpError(400, 'invalid_request', 'Expected a single projectId or path query parameter, or none.');
          }
        }
        const target = projectId !== undefined ? { projectId } : folderPath !== undefined ? { path: folderPath } : undefined;
        return sendJson(res, 200, await options.taskCreation.options(target));
      }
      if (path === '/v1/task-creation/folders') {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        let folderPath: string | undefined;
        for (const [key, value] of query) {
          if (key !== 'path' || folderPath !== undefined || !taskCreationTarget.safeParse(value).success) {
            throw new HttpError(400, 'invalid_request', 'Expected a single path query parameter or none.');
          }
          folderPath = value;
        }
        return sendJson(res, 200, await options.taskCreation.folders(folderPath));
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
      const summaryTaskId = /^\/v1\/tasks\/([^/]+)\/summary$/.exec(path ?? '')?.[1];
      if (summaryTaskId && path) {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        const force = query.get('refresh') === '1';
        const id = routeId(summaryTaskId);
        if (options.summary) return sendJson(res, 200, await options.summary(id, { mode: 'sync', force }));
        const detail = await options.detail(id, { summaryMode: 'sync' });
        if (detail && typeof detail === 'object' && 'sessionSummary' in detail && detail.sessionSummary !== undefined) {
          return sendJson(res, 200, detail.sessionSummary);
        }
        throw new HttpError(404, 'summary_not_found', 'Session summary unavailable.');
      }
      const task = /^\/v1\/tasks\/([^/]+)$/.exec(path ?? '')?.[1];
      if (task && path) {
        const query = new URLSearchParams(req.url?.slice(path.length + 1));
        const rawMode = query.get('summary');
        let summaryMode: SummaryQueryMode | undefined;
        if (rawMode !== null) {
          const parsed = summaryQueryMode.safeParse(rawMode);
          if (!parsed.success) throw new HttpError(400, 'invalid_request', 'Invalid summary query parameter.');
          summaryMode = parsed.data;
        }
        return sendJson(res, 200, await options.detail(routeId(task), summaryMode ? { summaryMode } : undefined));
      }
    } else if (req.method === 'POST') {
      if (path === '/v1/tasks') return sendJson(res, 201, await options.taskCreation.create(await readJson(req, createTaskRequest)));
      const summaryRefreshId = /^\/v1\/tasks\/([^/]+)\/summary$/.exec(path ?? '')?.[1];
      if (summaryRefreshId) {
        const id = routeId(summaryRefreshId);
        if (options.summary) return sendJson(res, 200, await options.summary(id, { mode: 'sync', force: true }));
        const detail = await options.detail(id, { summaryMode: 'sync' });
        if (detail && typeof detail === 'object' && 'sessionSummary' in detail && detail.sessionSummary !== undefined) {
          return sendJson(res, 200, detail.sessionSummary);
        }
        throw new HttpError(404, 'summary_not_found', 'Session summary unavailable.');
      }
      if (path === '/v1/ui/action') {
        if (options.readOnlyUi) throw new HttpError(403, 'ui_read_only', 'This json-render surface is read-only.');
        const payload = await readJson(req, uiActionRequest);
        if (payload.action === 'permission.respond') {
          await options.permission(routeId(payload.params.permissionId), {
            agentId: routeId(payload.params.agentId),
            behavior: payload.params.behavior,
          });
        } else {
          await options.action(routeId(payload.params.taskId), { action: payload.params.type });
        }
        return sendJson(res, 200, { ok: true });
      }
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

  const server = createServer({ headersTimeout: 10_000, requestTimeout: 45_000 }, (req, res) => {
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
      for (const res of uiSseClients.keys()) res.end();
      uiSseClients.clear();
      for (const res of uiJsonlClients.keys()) res.end();
      uiJsonlClients.clear();
      await new Promise<void>((resolve) => {
        server.close(() => resolve());
        server.closeAllConnections();
      });
    },
  };
}
