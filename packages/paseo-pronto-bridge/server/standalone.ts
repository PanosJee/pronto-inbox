import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { homedir, hostname } from 'node:os';
import { join, resolve } from 'node:path';
import { promisify } from 'node:util';
import { createDeviceStore } from './device-store.js';
import { createDiscovery, type Host } from './discovery.js';
import { createGitStatus } from './git.js';
import { createBridgeHttp, HttpError, type BridgeHttp } from './http.js';
import { createSessionSummarizer, defaultSummaryCacheFile } from './summarizer.js';
import { createTernCliRunner } from './summarizer-runners.js';
import { createTernAdapter } from './tern.js';

const execFileAsync = promisify(execFile);

export interface StandaloneOptions {
  bindPort?: number;
  tailscaleServePort?: number;
  stateDir?: string;
  includeShells?: boolean;
  allowedTailnetLogins?: readonly string[];
  ternBin?: string;
}

export async function startStandaloneTernBridge(options: StandaloneOptions = {}) {
  const bindPort = options.bindPort ?? (Number(process.env.PRONTO_BIND_PORT) || 6789);
  const tailscaleServePort = options.tailscaleServePort ?? (Number(process.env.PRONTO_SERVE_PORT) || 6789);
  const stateDir = resolve(options.stateDir ?? process.env.PRONTO_STATE_DIR ?? join(homedir(), '.pronto-bridge'));
  const includeShells = options.includeShells ?? process.env.PRONTO_INCLUDE_SHELLS === '1';
  const allowedTailnetLogins = options.allowedTailnetLogins
    ?? process.env.PRONTO_ALLOWED_TAILNET_LOGINS?.split(',').map((s) => s.trim()).filter(Boolean);

  const hostId = `pronto-tern-${createHash('sha256').update(hostname()).update('\0').update(stateDir).digest('hex').slice(0, 32)}`;
  const store = createDeviceStore(join(stateDir, 'devices.json'));
  const git = createGitStatus();
  let eventId = 0;
  let http: BridgeHttp | undefined;

  const tern = createTernAdapter({
    hostId,
    stateFile: join(stateDir, 'tern-state.json'),
    ternBin: options.ternBin,
    includeShells,
    git,
    onChange: (feed) => http?.publish('feed_patch', feed),
    onTurnStarted: (event) => http?.publish('turn_started', event),
    onTurnFinished: (event) => http?.publish('turn_finished', event),
  });

  const discovery = createDiscovery({
    port: tailscaleServePort,
    onChange: (host) => http?.publish('host_changed', host),
    runStatus: async (signal) => {
      const { stdout } = await execFileAsync('tailscale', ['status', '--json'], {
        signal,
        maxBuffer: 8 * 1024 * 1024,
        windowsHide: true,
      });
      return String(stdout);
    },
  });

  const self = () => {
    const node = discovery.snapshot().self;
    return {
      hostname: node?.hostname ?? hostname(),
      dnsName: node?.dnsName ?? 'localhost',
      online: node?.online ?? false,
    };
  };

  function bridgeVersion(): string {
    return tern.version() ? `tern-${tern.version()}` : 'tern';
  }

  function selfHost(): Host {
    const local = self();
    const counts = tern.feed().counts;
    return {
      hostId,
      ...local,
      baseUrl: local.dnsName === 'localhost'
        ? `http://127.0.0.1:${bindPort}`
        : `https://${local.dnsName}:${tailscaleServePort}`,
      bridgeReachable: true,
      paseoVersion: bridgeVersion(),
      waitingCount: counts.waiting,
      runningCount: counts.running,
      reviewCount: counts.review,
    };
  }

  const summarizer = createSessionSummarizer({
    enabled: process.env.PRONTO_ENABLE_AI_SUMMARY !== '0',
    stateFile: defaultSummaryCacheFile(stateDir),
    agentRunner: createTernCliRunner({
      listRunningCandidates: () => tern.runningAgents(),
    }),
  });

  http = createBridgeHttp({
    port: bindPort,
    servePort: tailscaleServePort,
    hostId,
    nextEventId: () => ++eventId,
    allowedTailnetLogins,
    tailnetDnsName: () => discovery.snapshot().self?.dnsName,
    health: () => {
      const local = self();
      return {
        version: 1,
        hostId,
        hostname: local.hostname,
        tailnetDnsName: local.dnsName,
        paseoVersion: bridgeVersion(),
        ok: true,
        serverTime: new Date().toISOString(),
      };
    },
    hosts: () => ({
      selfHost: selfHost(),
      discoveredHosts: discovery.snapshot().peers.filter((peer) => peer.hostId !== hostId),
    }),
    feed: async () => {
      if (!tern.isAvailable()) {
        // One failed poll (a transient `tern inspect` error) must not 503 clients that
        // land inside the poll interval; re-probe Tern once before giving up.
        await tern.refresh();
      }
      if (!tern.isAvailable()) {
        throw new HttpError(503, 'tern_unavailable', 'Tern daemon is not reachable on this host.');
      }
      return tern.feed();
    },
    detail: async (id, opts) => {
      const result = await tern.detail(id);
      if (!result) throw new HttpError(404, 'task_not_found', 'Tern pane not found on this host.');
      const sessionSummary = await summarizer.summarize(result, { mode: opts?.summaryMode ?? 'async' });
      return sessionSummary ? { ...result, sessionSummary } : result;
    },
    summary: async (id, opts) => {
      const result = await tern.detail(id);
      if (!result) throw new HttpError(404, 'task_not_found', 'Tern pane not found on this host.');
      return summarizer.summarize(result, { mode: opts?.mode ?? 'sync', force: opts?.force });
    },
    taskCreation: tern.taskCreation,
    action: (id, action) => tern.action(id, action),
    permission: async () => {
      throw new HttpError(409, 'permission_already_resolved', 'Tern panes do not expose brokered mid-turn permissions.');
    },
    registerDevice: store.register,
  });

  await tern.start();
  // The local HTTP authority accepts only loopback or the verified MagicDNS name; a
  // request arriving before the first `tailscale status` resolves self would 403. Start
  // discovery first and give the initial scan a short head start before opening the port.
  discovery.start();
  await Promise.race([
    discovery.refresh().then(() => undefined),
    new Promise<void>((resolve) => setTimeout(resolve, 2_000).unref()),
  ]);
  const port = await http.listen();

  const close = async () => {
    discovery.stop();
    await tern.stop();
    await http?.close();
  };

  return { port, hostId, tern, close };
}

const isMain = process.argv[1] && import.meta.url === `file://${resolve(process.argv[1])}`;
if (isMain) {
  startStandaloneTernBridge().then(({ port, hostId, tern }) => {
    console.log(`Pronto standalone Tern bridge listening on http://127.0.0.1:${port} (${hostId}, tern ${tern.version() ?? 'unavailable'})`);
    const shutdown = () => { process.exit(0); };
    process.once('SIGINT', shutdown);
    process.once('SIGTERM', shutdown);
  }).catch((error: unknown) => {
    console.error('Pronto standalone Tern bridge failed to start:', error);
    process.exit(1);
  });
}
