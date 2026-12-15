import { createHash } from "node:crypto";
import { execCommand } from "@getpaseo/plugin/server";
import { z } from "zod";

export interface Host {
  hostId: string;
  hostname: string;
  dnsName: string;
  baseUrl: string;
  online: boolean;
  bridgeReachable: boolean;
  lastSeenAt?: string;
  paseoVersion?: string;
  waitingCount: number;
  runningCount: number;
  reviewCount: number;
}

interface Self {
  hostname: string;
  dnsName: string;
  online: boolean;
  nodeId?: string;
}

interface Options {
  port: number;
  onChange?: (host: Host) => void;
  runStatus?: (signal: AbortSignal) => Promise<string>;
  fetcher?: typeof fetch;
  intervalMs?: number;
  probeTimeoutMs?: number;
}

interface Status {
  self?: Self;
  peers: Peer[];
}

interface Peer extends Self {
  provisionalId: string;
}

interface Observation {
  provisionalId: string;
  host: Host;
}

const PROBE_CONCURRENCY = 4;
const STATUS_TIMEOUT_MS = 3_000;
const MAX_HEALTH_BYTES = 8_192;
const NON_HOST_OS: Record<string, true> = {
  ios: true,
  ipados: true,
  android: true,
  tvos: true,
  watchos: true,
};
const hostIdPattern = /^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$/;
const dnsLabelPattern = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const healthSchema = z.strictObject({
  version: z.literal(1),
  hostId: z.string().regex(hostIdPattern),
  hostname: z.string().min(1),
  tailnetDnsName: z.string().min(1),
  paseoVersion: z.string().min(1),
  ok: z.literal(true),
  serverTime: z.iso.datetime().regex(/T\d{2}:\d{2}:\d{2}/),
});

function record(value: unknown): Record<string, unknown> | undefined {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function dnsName(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  const name = value.endsWith(".") ? value.slice(0, -1) : value;
  if (name.length > 253 || !name.split(".").every((label) => dnsLabelPattern.test(label))) {
    return undefined;
  }
  return name.toLowerCase();
}

function node(value: Record<string, unknown>, name: string): Self {
  const id = value.ID;
  return {
    hostname:
      typeof value.HostName === "string" && value.HostName.trim()
        ? value.HostName
        : name.slice(0, name.indexOf(".")),
    dnsName: name,
    online: value.Online === true,
    ...(typeof id === "string" && /^[A-Za-z0-9._-]{1,120}$/.test(id) ? { nodeId: id } : {}),
  };
}

function parseStatus(json: string): Status {
  const status = record(JSON.parse(json));
  const local = record(status?.Self);
  const localName = dnsName(local?.DNSName);
  if (!local || !localName) return { peers: [] };

  const firstDot = localName.indexOf(".");
  const suffix = localName.slice(firstDot + 1);
  // Serve uses Tailscale-issued TLS names, not arbitrary/custom DNS zones.
  if (firstDot < 0 || !suffix.endsWith(".ts.net") || suffix.split(".").length !== 3) {
    return { peers: [] };
  }
  const declaredSuffix = record(status?.CurrentTailnet)?.MagicDNSSuffix || status?.MagicDNSSuffix;
  if (declaredSuffix && dnsName(declaredSuffix) !== suffix) return { peers: [] };

  const self = node(local, localName);
  if (status?.BackendState !== undefined && status.BackendState !== "Running") {
    return { self: { ...self, online: false }, peers: [] };
  }
  const peers: Peer[] = [];
  const seen = new Set([localName]);
  for (const value of Object.values(record(status?.Peer) ?? {})) {
    const entry = record(value);
    const name = dnsName(entry?.DNSName);
    if (
      !entry ||
      !name ||
      seen.has(name) ||
      name.slice(name.indexOf(".") + 1) !== suffix ||
      (typeof entry.OS === "string" && NON_HOST_OS[entry.OS.trim().toLowerCase()])
    ) {
      continue;
    }
    const peer = node(entry, name);
    if (peer.nodeId !== undefined && peer.nodeId === self.nodeId) continue;
    seen.add(name);
    peers.push({
      ...peer,
      provisionalId: peer.nodeId
        ? `ts-node-${peer.nodeId}`
        : `ts-dns-${createHash("sha256").update(name).digest("hex")}`,
    });
  }
  return { self, peers };
}

async function runTailscale(signal: AbortSignal): Promise<string> {
  const { stdout } = await execCommand("tailscale", ["status", "--json"], {
    signal,
    shell: false,
    maxBuffer: 8 * 1024 * 1024,
  });
  return stdout;
}

async function withinDeadline<T>(
  parent: AbortSignal,
  timeoutMs: number,
  run: (signal: AbortSignal) => Promise<T>,
): Promise<T> {
  parent.throwIfAborted();
  const deadline = new AbortController();
  const signal = AbortSignal.any([parent, deadline.signal]);
  const timer = setTimeout(() => deadline.abort(), timeoutMs);
  let onAbort!: () => void;
  const interrupted = new Promise<never>((_, reject) => {
    onAbort = () => reject(signal.reason);
    signal.addEventListener("abort", onAbort, { once: true });
  });
  try {
    const operation = Promise.resolve().then(() => {
      signal.throwIfAborted();
      return run(signal);
    });
    return await Promise.race([interrupted, operation]);
  } finally {
    clearTimeout(timer);
    signal.removeEventListener("abort", onAbort);
  }
}

async function readHealth(response: Response, expectedName: string, signal: AbortSignal) {
  const body = response.body;
  if (signal.aborted || !response.ok || response.redirected || !body) {
    if (body) void body.cancel().catch(() => {});
    return undefined;
  }
  const reader = body.getReader();
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener("abort", cancel, { once: true });
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let bytes = 0;
  let text = "";
  let consumed = false;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > MAX_HEALTH_BYTES) return undefined;
      text += decoder.decode(value, { stream: true });
    }
    consumed = true;
    const parsed = healthSchema.safeParse(JSON.parse(text + decoder.decode()));
    signal.throwIfAborted();
    if (parsed.success && dnsName(parsed.data.tailnetDnsName) === expectedName) return parsed.data;
    return undefined;
  } finally {
    signal.removeEventListener("abort", cancel);
    if (!consumed) cancel();
    reader.releaseLock();
  }
}

function changed(before: Host | undefined, after: Host): boolean {
  // A fresh successful probe updates lastSeenAt, but isn't a state change on its own.
  return !before || before.hostId !== after.hostId || before.hostname !== after.hostname ||
    before.online !== after.online || before.bridgeReachable !== after.bridgeReachable ||
    before.paseoVersion !== after.paseoVersion;
}

export function createDiscovery({
  port,
  onChange,
  runStatus = runTailscale,
  fetcher = fetch,
  intervalMs = 15_000,
  probeTimeoutMs = 1_000,
}: Options) {
  let lifecycle = new AbortController();
  let timer: ReturnType<typeof setInterval> | undefined;
  let inFlight: Promise<void> | undefined;
  let nextRefreshAt = 0;
  let self: Self | undefined;
  let observations = new Map<string, Observation>();

  async function observe(peer: Peer, signal: AbortSignal): Promise<Observation | undefined> {
    const { provisionalId, hostname, dnsName, online } = peer;
    const baseUrl = `https://${dnsName}:${port}`;
    const prior = observations.get(dnsName);
    const previous = prior?.provisionalId === provisionalId ? prior.host : undefined;
    let health: z.infer<typeof healthSchema> | undefined;
    if (online) {
      try {
        health = await withinDeadline(signal, probeTimeoutMs, async (probeSignal) => {
          const response = await fetcher(`${baseUrl}/v1/health`, {
            signal: probeSignal,
            redirect: "error",
          });
          return await readHealth(response, dnsName, probeSignal);
        });
      } catch {
        // Tailnet presence does not imply the bridge is listening or healthy.
      }
    }
    if (!health && !previous) {
      return undefined;
    }
    const host: Host = {
      hostId: health?.hostId ?? previous!.hostId,
      hostname,
      dnsName,
      baseUrl,
      online,
      bridgeReachable: Boolean(health),
      waitingCount: 0,
      runningCount: 0,
      reviewCount: 0,
      ...(health ? { lastSeenAt: new Date().toISOString(), paseoVersion: health.paseoVersion } : {
        ...(previous?.lastSeenAt ? { lastSeenAt: previous.lastSeenAt } : {}),
        ...(previous?.paseoVersion ? { paseoVersion: previous.paseoVersion } : {}),
      }),
    };
    return { provisionalId, host };
  }

  function publish(nextSelf: Self | undefined, next: Map<string, Observation>, signal: AbortSignal,
                   options: { keepSelf?: boolean } = {}) {
    if (signal.aborted) return;
    const previous = observations;
    observations = next;
    if (!(options.keepSelf === true && nextSelf === undefined)) self = nextSelf;
    if (!onChange) return;
    for (const [name, { host }] of next) {
      if (signal.aborted) return;
      if (changed(previous.get(name)?.host, host)) onChange({ ...host });
    }
    for (const [name, { host }] of previous) {
      if (signal.aborted) return;
      if (!next.has(name) && (host.online || host.bridgeReachable)) {
        onChange({ ...host, online: false, bridgeReachable: false });
      }
    }
  }

  async function discover(signal: AbortSignal): Promise<void> {
    let status: Status;
    try {
      status = parseStatus(await withinDeadline(signal, STATUS_TIMEOUT_MS, runStatus));
    } catch {
      // A stale successful scan is not evidence that the hosts are still present.
      // Keep the last known self identity: the local HTTP authority depends on it, and
      // a transient scan failure must not 403 valid tailnet requests for a scan interval.
      publish(undefined, new Map(), signal, { keepSelf: true });
      return;
    }
    if (signal.aborted) return;
    // The local HTTP authority must not wait behind peer probe batches.
    self = status.self;
    const results: Array<Observation | undefined> = [];
    const entries = status.peers.entries();
    async function worker() {
      while (!signal.aborted) {
        const entry = entries.next();
        if (entry.done) return;
        const [index, peer] = entry.value;
        results[index] = await observe(peer, signal);
      }
    }
    await Promise.all(Array.from({ length: Math.min(PROBE_CONCURRENCY, status.peers.length) }, worker));
    if (!signal.aborted) {
      const next = new Map<string, Observation>();
      for (const result of results) {
        if (result) next.set(result.host.dnsName, result);
      }
      publish(status.self, next, signal);
    }
  }

  function refresh(): Promise<void> {
    const { signal } = lifecycle;
    if (inFlight) return inFlight;
    if (signal.aborted || Date.now() < nextRefreshAt) return Promise.resolve();
    nextRefreshAt = Date.now() + intervalMs;
    inFlight = discover(signal).finally(() => {
      if (!signal.aborted) inFlight = undefined;
    });
    return inFlight;
  }

  function backgroundRefresh() {
    void refresh().catch((error: unknown) => console.error("Pronto discovery update failed", error));
  }

  return {
    start(): void {
      if (timer !== undefined) return;
      if (lifecycle.signal.aborted) lifecycle = new AbortController();
      timer = setInterval(backgroundRefresh, intervalMs);
      timer.unref();
      backgroundRefresh();
    },
    stop(): void {
      clearInterval(timer);
      timer = undefined;
      lifecycle.abort();
      inFlight = undefined;
      nextRefreshAt = 0;
      self = undefined;
      observations.clear();
    },
    snapshot(): { self?: Self; peers: Host[] } {
      return {
        ...(self ? { self: { ...self } } : {}),
        peers: Array.from(observations.values(), ({ host }) => ({ ...host })),
      };
    },
    refresh,
  };
}
