import { mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { afterEach, expect, it } from 'vitest';
import { createBridgeHttp } from '../server/http.js';
import { createMediaRegistry, extractEntryMediaCandidates } from '../server/media.js';
import { projectDetail, projectFeed, type Agent, type AgentHandle } from '../server/projector.js';
import { createTaskCreation } from '../server/task-creation.js';
import type { Entry as TimelineRow } from '../server/work.js';

const validPng = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  'base64',
);
const validJpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01]);
const cleanup: (() => Promise<unknown>)[] = [];
afterEach(async () => { for (const step of cleanup.splice(0).reverse()) await step(); });

it('extracts and serves verified markdown, file URL, workspace-relative, and MCP image media while rejecting spoofed images', async () => {
  const workDir = await mkdtemp(join(tmpdir(), 'pronto-media-'));
  cleanup.push(() => rm(workDir, { recursive: true, force: true }));
  await mkdir(join(workDir, 'artifacts'), { recursive: true });

  const absPngPath = join(workDir, 'capture.png');
  const relJpgPath = join(workDir, 'artifacts/preview.jpg');
  const fileUrlPngPath = join(workDir, 'artifacts/url-shot.png');
  const spoofedPngPath = join(workDir, 'spoofed.png');

  await writeFile(absPngPath, validPng);
  await writeFile(relJpgPath, validJpeg);
  await writeFile(fileUrlPngPath, validPng);
  await writeFile(spoofedPngPath, Buffer.from('not really a png file'));

  const now = '2026-12-04T10:00:00.000Z';
  const row = (seq: number, item: TimelineRow['item']): TimelineRow => ({
    provider: 'codex', item, timestamp: now, seqStart: seq, seqEnd: seq, sourceSeqRanges: [], collapsed: [],
  });

  const rows: TimelineRow[] = [
    row(1, { type: 'user_message', text: `Check ![Spoof](${spoofedPngPath}) and ${pathToFileURL(fileUrlPngPath).href}` }),
    row(2, {
      type: 'tool_call',
      callId: 'c1',
      name: 'mcp_screenshot',
      status: 'completed',
      error: null,
      detail: {
        type: 'unknown',
        input: {},
        output: { content: [{ type: 'image', data: validPng.toString('base64'), mimeType: 'image/png', filename: 'mcp-shot.png' }] },
      },
    }),
    row(3, { type: 'assistant_message', text: `Rendered ![Hero](${absPngPath}) and [Preview](artifacts/preview.jpg)` }),
  ];

  expect(extractEntryMediaCandidates(rows[2]!).length).toBeGreaterThanOrEqual(2);

  const agent: Agent = {
    id: 'task-media-1',
    provider: 'codex',
    model: 'gpt-5.4',
    cwd: workDir,
    createdAt: now,
    updatedAt: now,
    lastUserMessageAt: null,
    status: 'idle',
    pendingPermissions: [],
    currentModeId: null,
    capabilities: {
      supportsStreaming: false, supportsSessionPersistence: false, supportsDynamicModes: false,
      supportsMcpServers: false, supportsReasoningStream: false, supportsToolInvocations: false,
    },
    availableModes: [],
    persistence: null,
    title: 'Media task',
    labels: {},
  };
  const project = {
    projectKey: 'p',
    projectName: 'Pronto',
    checkout: { cwd: workDir, worktreeRoot: null, isGit: false, currentBranch: null, remoteUrl: null, isPaseoOwnedWorktree: false, mainRepoRoot: null },
  } as const;
  const feedState = projectFeed({
    hostId: 'host-test', entries: [{ agent, project }], workspaces: new Map(), projects: new Map(),
    turns: new Map(), permissionTimes: new Map(), now,
  });

  const media = createMediaRegistry();
  const handle = { id: 'task-media-1', timeline: { refetch: async () => ({ entries: rows, hasOlder: false, epoch: 'e1' }) } } as unknown as AgentHandle;
  const detail = await projectDetail(handle, feedState, undefined, async () => ({}), media);

  expect(detail?.timeline).toHaveLength(3);
  expect(detail?.timeline[0]?.images).toHaveLength(1); // spoofed.png rejected, file:// accepted
  expect(detail?.timeline[1]?.images).toHaveLength(1); // inline base64 MCP screenshot accepted
  expect(detail?.timeline[1]?.images?.[0]?.mimeType).toBe('image/png');
  expect(detail?.timeline[2]?.images).toHaveLength(2); // abs png + relative jpg accepted

  const bridge = createBridgeHttp({
    port: 0,
    servePort: 6789,
    hostId: 'host-test',
    tailnetDnsName: () => 'host.test.ts.net',
    health: () => ({ version: 1, hostId: 'host-test', hostname: 'host', ok: true, serverTime: now }),
    hosts: () => ({ selfHost: {}, discoveredHosts: [] }),
    feed: () => feedState.feed,
    detail: async () => detail,
    media: (taskId, mediaId) => media.readTaskMedia(taskId, mediaId),
    taskCreation: createTaskCreation(() => { throw new Error('unused'); }),
    action: async () => {},
    permission: async () => {},
    registerDevice: async (d) => d,
  });
  const port = await bridge.listen();
  cleanup.push(() => bridge.close());
  const base = `http://127.0.0.1:${port}`;

  const inlineImage = detail!.timeline[1]!.images![0]!;
  const res = await fetch(`${base}${inlineImage.mediaPath}`);
  expect(res.status).toBe(200);
  expect(res.headers.get('content-type')).toBe('image/png');
  expect(res.headers.get('x-content-type-options')).toBe('nosniff');
  expect(Buffer.from(await res.arrayBuffer())).toEqual(validPng);

  const relImage = detail!.timeline[2]!.images![1]!;
  const resJpg = await fetch(`${base}${relImage.mediaPath}`);
  expect(resJpg.status).toBe(200);
  expect(resJpg.headers.get('content-type')).toBe('image/jpeg');
  expect(Buffer.from(await resJpg.arrayBuffer())).toEqual(validJpeg);

  expect((await fetch(`${base}/v1/tasks/task-media-1/media/missing-id`)).status).toBe(404);
  expect((await fetch(`${base}/v1/tasks/task-media-1/media/%2e%2e`)).status).toBe(404);
  expect((await fetch(`${base}/v1/tasks/task-media-1/media/%2F`)).status).toBe(400);
  expect((await fetch(`${base}/v1/tasks/task-media-1/media/.bad`)).status).toBe(400);
  expect((await fetch(`${base}${inlineImage.mediaPath}`, { headers: { 'Tailscale-Funnel-Request': '?1' } })).status).toBe(403);
});
