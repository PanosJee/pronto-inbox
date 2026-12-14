import { describe, expect, it, vi } from 'vitest';
import { createBridgeHttp } from '../server/http.js';
import { projectFeedToSpec, projectTaskDetailToSpec, specToJsonlPatches } from '../server/json-render.js';
import type { Feed } from '../server/projector.js';

function sampleFeed(): Feed {
  return {
    hostId: 'pronto-host-1',
    generatedAt: '2026-12-13T10:00:00.000Z',
    counts: { waiting: 1, running: 1, review: 0, done: 0, archived: 0 },
    lanes: {
      waiting: [
        {
          id: 'agent-wait',
          hostId: 'pronto-host-1',
          lane: 'waiting',
          status: 'waitingPermission',
          failed: false,
          title: 'Deploy worker',
          projectName: 'paseo-pronto',
          workspaceName: 'main',
          provider: 'codex',
          model: 'gpt-5',
          thinkingLevel: undefined,
          mode: undefined,
          turnStartedAt: '2026-12-13T09:58:00.000Z',
          turnEndedAt: undefined,
          waitingSince: '2026-12-13T09:59:00.000Z',
          contextUsageRatio: 0.4,
          subtaskCounts: { running: 0, waiting: 0, failed: 0, done: 0 },
          parentId: undefined,
          isSubagentReadOnly: false,
          unread: true,
          topPermission: {
            id: 'perm-1',
            agentId: 'agent-wait',
            hostId: 'pronto-host-1',
            requestedAt: '2026-12-13T09:59:00.000Z',
            kind: 'command',
            summary: 'Run wrangler deploy',
            command: 'wrangler deploy',
            diff: undefined,
            questions: undefined,
          },
          lastError: undefined,
          linesAdded: 12,
          linesRemoved: 3,
        },
      ],
      running: [
        {
          id: 'tern-block-1',
          hostId: 'pronto-host-1',
          lane: 'running',
          status: 'running',
          failed: false,
          title: 'Refactor projector',
          projectName: 'paseo-pronto',
          workspaceName: 'main',
          provider: 'tern/omp',
          model: 'sonnet',
          thinkingLevel: undefined,
          mode: undefined,
          turnStartedAt: '2026-12-13T09:55:00.000Z',
          turnEndedAt: undefined,
          waitingSince: undefined,
          contextUsageRatio: 0.2,
          subtaskCounts: { running: 0, waiting: 0, failed: 0, done: 0 },
          parentId: undefined,
          isSubagentReadOnly: false,
          unread: false,
          topPermission: undefined,
          lastError: undefined,
          linesAdded: 0,
          linesRemoved: 0,
        },
      ],
      review: [],
      done: [],
    },
    pendingPermissions: [
      {
        id: 'perm-1',
        agentId: 'agent-wait',
        hostId: 'pronto-host-1',
        requestedAt: '2026-12-13T09:59:00.000Z',
        kind: 'command',
        summary: 'Run wrangler deploy',
        command: 'wrangler deploy',
        diff: undefined,
        questions: undefined,
      },
    ],
  };
}

describe('json-render projection and HTTP endpoints', () => {
  it('projects a Feed into a valid json-render Spec and JSONL patches', () => {
    const spec = projectFeedToSpec(sampleFeed(), { hostLabel: 'muse.tailnet.ts.net', readOnly: false });
    expect(spec.root).toBe('root');
    expect(spec.elements['root']?.type).toBe('Stack');
    expect(spec.elements['perm-0']?.props.description).toBe('Paseo · paseo-pronto (main) · codex · gpt-5 · COMMAND');
    expect(spec.elements['lane-waiting-item-0-env']?.props.text).toBe('Paseo');
    expect(spec.elements['lane-waiting-item-0-project']?.props.text).toBe('paseo-pronto');
    expect(spec.elements['lane-running-item-0-env']?.props.text).toBe('Tern');
    expect(spec.elements['lane-running-item-0']?.props.subtitle).toBe('Tern · paseo-pronto (main) · omp · sonnet');
    expect(spec.state.environments).toEqual({ paseo: 1, tern: 1 });
    expect(spec.elements['perm-0-allow']?.on?.press).toEqual({
      action: 'permission.respond',
      params: { permissionId: 'perm-1', agentId: 'agent-wait', behavior: 'allow' },
    });
    expect(spec.state.readOnly).toBe(false);

    const patches = specToJsonlPatches(spec).trim().split('\n').map((line) => JSON.parse(line));
    expect(patches).toHaveLength(3);
    expect(patches[0].path).toBe('/root');
    expect(patches[1].path).toBe('/elements');
    expect(patches[2].path).toBe('/state');
  });

  it('omits mutation buttons when readOnly is true', () => {
    const spec = projectFeedToSpec(sampleFeed(), { hostLabel: 'muse.tailnet.ts.net', readOnly: true });
    expect(spec.elements['perm-0-allow']).toBeUndefined();
    expect(spec.elements['lane-running-item-0-stop']).toBeUndefined();
    expect(spec.state.readOnly).toBe(true);
  });

  it('filters by environment (paseo/tern) and project while preserving availableProjects', () => {
    const ternOnly = projectFeedToSpec(sampleFeed(), { envFilter: 'tern' });
    expect(ternOnly.elements['lane-waiting']).toBeUndefined();
    expect(ternOnly.elements['lane-running']).toBeDefined();
    expect(ternOnly.elements['perm-0']).toBeUndefined();
    expect(ternOnly.state.availableProjects).toEqual(['paseo-pronto']);
    expect(ternOnly.state.filters).toEqual({ env: 'tern', project: null });

    const wrongProject = projectFeedToSpec(sampleFeed(), { projectFilter: 'other-repo' });
    expect(wrongProject.elements['lane-waiting']).toBeUndefined();
    expect(wrongProject.elements['lane-running']).toBeUndefined();
    expect(wrongProject.elements['empty-alert']).toBeDefined();
  });

  it('projects TaskDetail into a json-render Spec with metrics, properties, files, and timeline', () => {
    const spec = projectTaskDetailToSpec({
      id: 'tern-block-1',
      hostId: 'pronto-host-1',
      lane: 'running',
      status: 'running',
      title: 'Refactor projector',
      projectName: 'paseo-pronto',
      workspaceName: 'main',
      provider: 'tern/omp',
      model: 'sonnet',
      linesAdded: 42,
      linesRemoved: 7,
      properties: { branch: 'main', directory: '/Users/dev/paseo-pronto', linkedPrNumber: 12 },
      usage: { contextRatio: 0.35, totalCostUsd: 0.42, inputTokens: 12000, outputTokens: 3000 },
      workSummary: { files: [{ path: 'server/json-render.ts', linesAdded: 42, linesRemoved: 7 }] },
      sessionSummary: {
        status: 'ready',
        headline: 'Implemented json-render detail spec',
        bullets: ['Added detail metrics and file breakdown', 'All bridge tests pass'],
        source: 'local_model',
        model: 'qwen-local',
      },
      timeline: [{ id: 'e1', kind: 'user', text: 'Add task detail spec' }],
    });
    expect(spec.root).toBe('root');
    expect(spec.elements['detail-summary']?.props.description).toBe('Local AI · qwen-local');
    expect(spec.elements['detail-summary-headline']?.props.text).toBe('Implemented json-render detail spec');
    expect(spec.elements['detail-summary-bullet-0']?.props.title).toBe('• Added detail metrics and file breakdown');
    expect(spec.elements['detail-metric-context']?.props.value).toBe('35%');
    expect(spec.elements['detail-metric-cost']?.props.value).toBe('$0.42');
    expect(spec.elements['detail-prop-branch']?.props.subtitle).toBe('main');
    expect(spec.elements['detail-file-0']?.props.title).toBe('server/json-render.ts');
    expect(spec.elements['detail-timeline-0']?.props.subtitle).toBe('Add task detail spec');
    expect(spec.elements['detail-action-stop']?.on?.press).toEqual({
      action: 'task.action',
      params: { taskId: 'tern-block-1', type: 'stop' },
    });
  });

  it('serves /ui, /v1/ui/spec, /v1/ui/stream, and dispatches /v1/ui/action', async () => {
    const actionSpy = vi.fn(async () => undefined);
    const permissionSpy = vi.fn(async () => undefined);
    const http = createBridgeHttp({
      port: 0,
      servePort: 6789,
      hostId: 'pronto-host-1',
      tailnetDnsName: () => 'muse.tailnet.ts.net',
      health: () => ({ ok: true }),
      hosts: () => ({ hosts: [] }),
      feed: () => sampleFeed(),
      detail: async (id) => ({
        id,
        hostId: 'pronto-host-1',
        lane: 'running',
        status: 'running',
        title: 'Refactor projector',
        projectName: 'paseo-pronto',
        provider: 'tern/omp',
      }),
      taskCreation: {
        options: async () => ({ projects: [], models: [] }),
        folders: async () => ({ currentPath: '/tmp', currentIsGit: false, folders: [] }),
        create: async () => ({ taskId: 't1' }),
      },
      action: actionSpy,
      permission: permissionSpy,
      registerDevice: async (d) => d,
    });
    const port = await http.listen();
    try {
      const uiRes = await fetch(`http://127.0.0.1:${port}/ui`);
      expect(uiRes.status).toBe(200);
      expect(uiRes.headers.get('content-type')).toContain('text/html');
      expect(await uiRes.text()).toContain('/v1/ui/stream');

      const specRes = await fetch(`http://127.0.0.1:${port}/v1/ui/spec`);
      expect(specRes.status).toBe(200);
      const spec = await specRes.json() as { root: string; elements: Record<string, unknown> };
      expect(spec.root).toBe('root');
      expect(spec.elements['perm-0']).toBeDefined();
      const detailSpecRes = await fetch(`http://127.0.0.1:${port}/v1/ui/tasks/tern-block-1/spec?readonly=1`);
      expect(detailSpecRes.status).toBe(200);
      const detailSpec = await detailSpecRes.json() as { root: string; elements: Record<string, unknown>; state: { readOnly: boolean; taskId: string } };
      expect(detailSpec.root).toBe('root');
      expect(detailSpec.state.taskId).toBe('tern-block-1');
      expect(detailSpec.state.readOnly).toBe(true);
      expect(detailSpec.elements['detail-action-stop']).toBeUndefined();

      const actRes = await fetch(`http://127.0.0.1:${port}/v1/ui/action`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: `http://127.0.0.1:${port}` },
        body: JSON.stringify({
          action: 'permission.respond',
          params: { permissionId: 'perm-1', agentId: 'agent-wait', behavior: 'allow' },
        }),
      });
      expect(actRes.status).toBe(200);
      expect(permissionSpy).toHaveBeenCalledWith('perm-1', { agentId: 'agent-wait', behavior: 'allow' });

      const stopRes = await fetch(`http://127.0.0.1:${port}/v1/ui/action`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: `http://127.0.0.1:${port}` },
        body: JSON.stringify({
          action: 'task.action',
          params: { taskId: 'tern-block-1', type: 'stop' },
        }),
      });
      expect(stopRes.status).toBe(200);
      expect(actionSpy).toHaveBeenCalledWith('tern-block-1', { action: 'stop' });

      // Cross-origin POST must still be rejected.
      const badOriginRes = await fetch(`http://127.0.0.1:${port}/v1/ui/action`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: 'https://evil.example' },
        body: JSON.stringify({ action: 'task.action', params: { taskId: 'agent-run', type: 'stop' } }),
      });
      expect(badOriginRes.status).toBe(403);
    } finally {
      await http.close();
    }
  });
});
