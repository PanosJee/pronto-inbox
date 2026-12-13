import { z } from 'zod';
import type { Feed, PendingPermission } from './projector.js';

export interface JsonRenderActionBinding {
  action: string;
  params?: Record<string, unknown>;
}

export interface JsonRenderElement {
  type: string;
  props: Record<string, unknown>;
  children?: string[];
  on?: Record<string, JsonRenderActionBinding>;
}

export interface JsonRenderSpec {
  root: string;
  elements: Record<string, JsonRenderElement>;
  state: Record<string, unknown>;
}

export interface JsonPatchOperation {
  op: 'add' | 'replace' | 'remove';
  path: string;
  value?: unknown;
}

export const uiActionRequest = z.discriminatedUnion('action', [
  z.object({
    action: z.literal('permission.respond'),
    params: z.object({
      permissionId: z.string().min(1),
      agentId: z.string().min(1),
      behavior: z.enum(['allow', 'deny']),
    }),
  }),
  z.object({
    action: z.literal('task.action'),
    params: z.object({
      taskId: z.string().min(1),
      type: z.enum(['stop', 'mark_read', 'keep_unread', 'archive', 'unarchive']),
    }),
  }),
]);

export type UiActionRequest = z.infer<typeof uiActionRequest>;

type FeedTask = Feed['lanes']['waiting'][number];

function resolveTaskMeta(task: { id: string; provider?: string; model?: string; projectName?: string; workspaceName?: string }) {
  const isTern = task.id.startsWith('tern-') || Boolean(task.provider?.startsWith('tern/'));
  const environment: 'Tern' | 'Paseo' = isTern ? 'Tern' : 'Paseo';
  const rawProvider = task.provider?.trim();
  const agent = rawProvider?.startsWith('tern/') ? rawProvider.slice('tern/'.length) : rawProvider;
  const project = task.projectName?.trim() || undefined;
  const workspace = task.workspaceName?.trim() || undefined;
  const model = task.model?.trim() || undefined;
  return { environment, agent, model, project, workspace };
}

function formatTaskSubtitle(task: { id: string; provider?: string; model?: string; projectName?: string; workspaceName?: string }): string {
  const meta = resolveTaskMeta(task);
  const parts: string[] = [meta.environment];
  if (meta.project) {
    parts.push(meta.workspace && meta.workspace !== meta.project ? `${meta.project} (${meta.workspace})` : meta.project);
  } else if (meta.workspace) {
    parts.push(meta.workspace);
  }
  if (meta.agent) {
    parts.push(meta.model ? `${meta.agent} · ${meta.model}` : meta.agent);
  } else if (meta.model) {
    parts.push(meta.model);
  }
  return parts.join(' · ') || task.id;
}

export type UiEnvironmentFilter = 'all' | 'paseo' | 'tern';

export interface ProjectUiSpecOptions {
  hostLabel?: string;
  readOnly?: boolean;
  envFilter?: UiEnvironmentFilter;
  projectFilter?: string;
}

export function normalizeEnvFilter(value: string | null | undefined): UiEnvironmentFilter {
  const lower = value?.trim().toLowerCase();
  if (lower === 'paseo' || lower === 'tern') return lower;
  return 'all';
}

function addElement(
  elements: Record<string, JsonRenderElement>,
  id: string,
  element: JsonRenderElement,
): string {
  elements[id] = element;
  return id;
}

function laneIcon(lane: string): string {
  switch (lane) {
    case 'waiting': return 'exclamationmark.shield.fill';
    case 'running': return 'bolt.fill';
    case 'review': return 'eye.fill';
    default: return 'checkmark.circle.fill';
  }
}

function laneTint(lane: string): string {
  switch (lane) {
    case 'waiting': return 'orange';
    case 'running': return 'blue';
    case 'review': return 'purple';
    default: return 'green';
  }
}

function statusBadgeVariant(status: string, failed: boolean): string {
  if (failed || status === 'failed') return 'destructive';
  if (status === 'waitingPermission') return 'warning';
  if (status === 'running') return 'default';
  if (status === 'completed') return 'success';
  return 'secondary';
}

function permissionCard(
  elements: Record<string, JsonRenderElement>,
  permission: PendingPermission,
  index: number,
  readOnly: boolean,
  task?: FeedTask,
): string {
  const prefix = `perm-${index}`;
  const children: string[] = [];
  if (permission.command) {
    children.push(addElement(elements, `${prefix}-cmd`, {
      type: 'Text',
      props: { text: permission.command, variant: 'code' },
    }));
  }

  if (!readOnly && permission.kind !== 'question') {
    const allowId = addElement(elements, `${prefix}-allow`, {
      type: 'Button',
      props: { label: 'Allow', variant: 'primary', icon: 'checkmark' },
      on: {
        press: {
          action: 'permission.respond',
          params: { permissionId: permission.id, agentId: permission.agentId, behavior: 'allow' },
        },
      },
    });
    const denyId = addElement(elements, `${prefix}-deny`, {
      type: 'Button',
      props: { label: 'Deny', variant: 'danger', icon: 'xmark' },
      on: {
        press: {
          action: 'permission.respond',
          params: { permissionId: permission.id, agentId: permission.agentId, behavior: 'deny' },
        },
      },
    });
    children.push(addElement(elements, `${prefix}-actions`, {
      type: 'Stack',
      props: { direction: 'horizontal', gap: 'sm' },
      children: [allowId, denyId],
    }));
  } else if (permission.kind === 'question') {
    children.push(addElement(elements, `${prefix}-question-note`, {
      type: 'Text',
      props: { text: 'Open Pronto to answer this interactive question.', variant: 'muted' },
    }));
  }

  return addElement(elements, prefix, {
    type: 'Card',
    props: {
      title: permission.summary,
      description: task
        ? `${formatTaskSubtitle(task)} · ${permission.kind.toUpperCase()}`
        : `${permission.agentId.startsWith('tern-') ? 'Tern' : 'Paseo'} · ${permission.kind.toUpperCase()} · ${permission.agentId}`,
      icon: 'hand.raised.fill',
      tint: 'orange',
    },
    children,
  });
}

export function projectFeedToSpec(feed: Feed, options: ProjectUiSpecOptions = {}): JsonRenderSpec {
  const elements: Record<string, JsonRenderElement> = {};
  const readOnly = options.readOnly ?? false;
  const envFilter = normalizeEnvFilter(options.envFilter);
  const projectFilter = options.projectFilter?.trim() || undefined;
  const projectFilterLower = projectFilter?.toLowerCase();
  const hostTitle = options.hostLabel?.trim() || feed.hostId;
  const rootChildren: string[] = [];

  rootChildren.push(addElement(elements, 'header', {
    type: 'Stack',
    props: { direction: 'vertical', gap: 'xs' },
    children: [
      addElement(elements, 'header-title', {
        type: 'Heading',
        props: { text: `Pronto · ${hostTitle}`, level: 'h1' },
      }),
      addElement(elements, 'header-subtitle', {
        type: 'Text',
        props: {
          text: readOnly
            ? `Read-only live surface · Updated ${feed.generatedAt}`
            : `Live Tailscale surface · Updated ${feed.generatedAt}`,
          variant: 'muted',
        },
      }),
    ],
  }));

  rootChildren.push(addElement(elements, 'metrics-grid', {
    type: 'Grid',
    props: { columns: 4, gap: 'sm' },
    children: [
      addElement(elements, 'metric-waiting', {
        type: 'Metric',
        props: { label: 'Waiting', value: String(feed.counts.waiting), icon: 'exclamationmark.shield.fill', tint: 'orange' },
      }),
      addElement(elements, 'metric-running', {
        type: 'Metric',
        props: { label: 'Running', value: String(feed.counts.running), icon: 'bolt.fill', tint: 'blue' },
      }),
      addElement(elements, 'metric-review', {
        type: 'Metric',
        props: { label: 'Review', value: String(feed.counts.review), icon: 'eye.fill', tint: 'purple' },
      }),
      addElement(elements, 'metric-done', {
        type: 'Metric',
        props: { label: 'Done', value: String(feed.counts.done), icon: 'checkmark.circle.fill', tint: 'green' },
      }),
    ],
  }));

  const tasksById = new Map<string, FeedTask>();
  const envCounts = { paseo: 0, tern: 0 };
  const projectSet = new Set<string>();
  for (const laneTasks of [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done]) {
    for (const task of laneTasks) {
      tasksById.set(task.id, task);
      const meta = resolveTaskMeta(task);
      if (meta.environment === 'Tern') envCounts.tern++;
      else envCounts.paseo++;
      if (meta.project) projectSet.add(meta.project);
    }
  }
  const availableProjects = Array.from(projectSet).sort((a, b) => a.localeCompare(b));
  const matchesFilter = (task: FeedTask): boolean => {
    const meta = resolveTaskMeta(task);
    if (envFilter !== 'all' && meta.environment.toLowerCase() !== envFilter) return false;
    if (projectFilterLower && meta.project?.toLowerCase() !== projectFilterLower) return false;
    return true;
  };
  const filteredPermissions = feed.pendingPermissions.filter((permission) => {
    const task = tasksById.get(permission.agentId);
    if (task) return matchesFilter(task);
    if (envFilter !== 'all') {
      const permEnv = permission.agentId.startsWith('tern-') ? 'tern' : 'paseo';
      if (permEnv !== envFilter) return false;
    }
    return !projectFilterLower;
  });

  if (filteredPermissions.length > 0) {
    const permChildren = filteredPermissions.map((permission, index) =>
      permissionCard(elements, permission, index, readOnly, tasksById.get(permission.agentId)),
    );
    rootChildren.push(addElement(elements, 'permissions-section', {
      type: 'Stack',
      props: { direction: 'vertical', gap: 'sm' },
      children: [
        addElement(elements, 'permissions-heading', {
          type: 'Heading',
          props: { text: `Pending Permissions (${filteredPermissions.length})`, level: 'h2' },
        }),
        ...permChildren,
      ],
    }));
  }

  const laneOrder = [
    { key: 'waiting', title: 'Waiting' },
    { key: 'running', title: 'Running' },
    { key: 'review', title: 'Review' },
    { key: 'done', title: 'Done' },
  ] as const;

  let anyTasks = false;
  for (const { key, title } of laneOrder) {
    const tasks = feed.lanes[key].filter(matchesFilter);
    if (!tasks.length) continue;
    anyTasks = true;

    const itemIds = tasks.slice(0, 20).map((task, idx) => {
      const itemId = `lane-${key}-item-${idx}`;
      const meta = resolveTaskMeta(task);
      const envBadgeId = addElement(elements, `${itemId}-env`, {
        type: 'Badge',
        props: {
          text: meta.environment,
          variant: meta.environment === 'Tern' ? 'outline' : 'secondary',
        },
      });
      const trailingChildren = [envBadgeId];
      if (meta.project) {
        trailingChildren.push(addElement(elements, `${itemId}-project`, {
          type: 'Badge',
          props: {
            text: meta.project,
            variant: 'secondary',
          },
        }));
      }
      const badgeId = addElement(elements, `${itemId}-badge`, {
        type: 'Badge',
        props: {
          text: task.failed ? 'Failed' : task.status,
          variant: statusBadgeVariant(task.status, task.failed),
        },
      });
      trailingChildren.push(badgeId);
      if (!readOnly && key === 'running') {
        trailingChildren.push(addElement(elements, `${itemId}-stop`, {
          type: 'Button',
          props: { label: 'Stop', variant: 'secondary', icon: 'stop.fill' },
          on: {
            press: {
              action: 'task.action',
              params: { taskId: task.id, type: 'stop' },
            },
          },
        }));
      } else if (!readOnly && key === 'review') {
        trailingChildren.push(addElement(elements, `${itemId}-read`, {
          type: 'Button',
          props: { label: 'Mark Read', variant: 'secondary', icon: 'checkmark' },
          on: {
            press: {
              action: 'task.action',
              params: { taskId: task.id, type: 'mark_read' },
            },
          },
        }));
      }

      return addElement(elements, itemId, {
        type: 'ListItem',
        props: {
          title: task.title,
          subtitle: formatTaskSubtitle(task),
          icon: laneIcon(key),
          tint: laneTint(key),
        },
        children: trailingChildren,
      });
    });

    rootChildren.push(addElement(elements, `lane-${key}`, {
      type: 'List',
      props: { title: `${title} (${tasks.length})` },
      children: itemIds,
    }));
  }

  if (!anyTasks) {
    rootChildren.push(addElement(elements, 'empty-alert', {
      type: 'Alert',
      props: {
        title: 'All clear',
        message: 'No active or recent Paseo agents on this host.',
        type: 'info',
      },
    }));
  }

  addElement(elements, 'root', {
    type: 'Stack',
    props: { direction: 'vertical', gap: 'md' },
    children: rootChildren,
  });

  return {
    root: 'root',
    elements,
    state: {
      hostId: feed.hostId,
      generatedAt: feed.generatedAt,
      counts: feed.counts,
      environments: envCounts,
      availableProjects,
      filters: { env: envFilter, project: projectFilter ?? null },
      readOnly,
    },
  };
}

export function specToJsonlPatches(spec: JsonRenderSpec): string {
  const ops: JsonPatchOperation[] = [
    { op: 'replace', path: '/root', value: spec.root },
    { op: 'replace', path: '/elements', value: spec.elements },
    { op: 'replace', path: '/state', value: spec.state },
  ];
  return ops.map((op) => JSON.stringify(op)).join('\n') + '\n';
}

export function renderMuseHtmlPage(options: {
  readOnly: boolean;
  hostLabel: string;
  envFilter?: UiEnvironmentFilter;
  projectFilter?: string;
}): string {
  const title = `Pronto Live · ${options.hostLabel}`;
  const readOnlyFlag = options.readOnly ? 'true' : 'false';
  const initialEnv = JSON.stringify(normalizeEnvFilter(options.envFilter));
  const initialProject = JSON.stringify(options.projectFilter?.trim() || '');
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${escapeHtml(title)}</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #0b0d12;
      --surface: #141821;
      --border: #252c3b;
      --text: #eef2f8;
      --muted: #9aa5b8;
      --blue: #4f8cff;
      --orange: #f59e0b;
      --purple: #a78bfa;
      --green: #22c55e;
      --red: #ef4444;
    }
    @media (prefers-color-scheme: light) {
      :root {
        --bg: #f6f7fa;
        --surface: #ffffff;
        --border: #e2e6ef;
        --text: #111827;
        --muted: #5b6474;
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      padding: 24px;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", system-ui, sans-serif;
      background: var(--bg);
      color: var(--text);
      line-height: 1.45;
    }
    #app { max-width: 1120px; margin: 0 auto; }
    .stack-v { display: flex; flex-direction: column; gap: 16px; }
    .stack-v.gap-xs { gap: 4px; }
    .stack-v.gap-sm { gap: 10px; }
    .stack-h { display: flex; flex-direction: row; align-items: center; gap: 8px; flex-wrap: wrap; }
    .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 12px; }
    h1 { margin: 0; font-size: 24px; font-weight: 700; letter-spacing: -0.02em; }
    h2 { margin: 8px 0 0; font-size: 16px; font-weight: 600; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }
    .muted { color: var(--muted); font-size: 13px; }
    .code {
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 12px;
      background: rgba(127,127,127,0.12);
      padding: 8px 10px;
      border-radius: 8px;
      overflow-x: auto;
      white-space: pre-wrap;
    }
    .card, .metric, .list-box, .alert {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 14px 16px;
    }
    .metric-label { font-size: 12px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }
    .metric-value { font-size: 28px; font-weight: 700; margin-top: 4px; }
    .list-title { font-size: 13px; font-weight: 600; color: var(--muted); margin-bottom: 10px; text-transform: uppercase; letter-spacing: 0.04em; }
    .list-item {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      padding: 10px 0;
      border-top: 1px solid var(--border);
    }
    .list-item:first-of-type { border-top: none; padding-top: 0; }
    .list-item:last-of-type { padding-bottom: 0; }
    .item-title { font-weight: 600; font-size: 14px; }
    .item-sub { font-size: 12px; color: var(--muted); }
    .badge {
      display: inline-flex;
      align-items: center;
      padding: 2px 8px;
      border-radius: 999px;
      font-size: 11px;
      font-weight: 600;
      background: rgba(127,127,127,0.18);
    }
    .badge.warning { background: rgba(245,158,11,0.2); color: var(--orange); }
    .badge.success { background: rgba(34,197,94,0.2); color: var(--green); }
    .badge.destructive { background: rgba(239,68,68,0.2); color: var(--red); }
    .badge.default { background: rgba(79,140,255,0.2); color: var(--blue); }
    button {
      appearance: none;
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--text);
      padding: 6px 12px;
      border-radius: 8px;
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
    }
    button.primary { background: var(--blue); border-color: var(--blue); color: #fff; }
    button.danger { background: var(--red); border-color: var(--red); color: #fff; }
    button:disabled { opacity: 0.5; cursor: not-allowed; }
    .status-bar { position: fixed; bottom: 12px; right: 16px; font-size: 11px; color: var(--muted); }
    .filters { max-width: 1120px; margin: 0 auto 16px; display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
    .filters button.active { background: var(--blue); border-color: var(--blue); color: #fff; }
    .filters select {
      background: var(--surface);
      color: var(--text);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 6px 10px;
      font-size: 12px;
    }
  </style>
</head>
<body>
  <div class="filters">
    <button type="button" data-env="all">All</button>
    <button type="button" data-env="paseo">Paseo</button>
    <button type="button" data-env="tern">Tern</button>
    <select id="project-filter" aria-label="Filter by project">
      <option value="">All projects</option>
    </select>
  </div>
  <main id="app"><p class="muted">Connecting to Pronto json-render stream…</p></main>
  <div id="status" class="status-bar"></div>
  <script>
    const readOnly = ${readOnlyFlag};
    let envFilter = ${initialEnv};
    let projectFilter = ${initialProject};
    const app = document.getElementById('app');
    const statusEl = document.getElementById('status');
    const projectSelect = document.getElementById('project-filter');
    const envButtons = Array.from(document.querySelectorAll('[data-env]'));
    let currentSpec = null;
    let eventSource = null;
    async function dispatchAction(binding) {
      if (readOnly || !binding) return;
      statusEl.textContent = 'Running ' + binding.action + '…';
      try {
        const res = await fetch('/v1/ui/action', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ action: binding.action, params: binding.params || {} }),
        });
        if (!res.ok) throw new Error('HTTP ' + res.status);
        statusEl.textContent = 'Action applied';
      } catch (err) {
        statusEl.textContent = 'Action failed: ' + err.message;
      }
    }

    function renderNode(spec, id) {
      const el = spec.elements && spec.elements[id];
      if (!el) return document.createDocumentFragment();
      const props = el.props || {};
      const children = (el.children || []).map((cid) => renderNode(spec, cid));

      if (el.type === 'Stack') {
        const div = document.createElement('div');
        div.className = (props.direction === 'horizontal' ? 'stack-h' : 'stack-v') + (props.gap ? ' gap-' + props.gap : '');
        children.forEach((c) => div.appendChild(c));
        return div;
      }
      if (el.type === 'Grid') {
        const div = document.createElement('div');
        div.className = 'grid';
        children.forEach((c) => div.appendChild(c));
        return div;
      }
      if (el.type === 'Heading') {
        const tag = /^h[1-4]$/.test(props.level || '') ? props.level : 'h2';
        const h = document.createElement(tag);
        h.textContent = props.text || '';
        return h;
      }
      if (el.type === 'Text') {
        const p = document.createElement('div');
        p.className = props.variant === 'code' ? 'code' : props.variant === 'muted' ? 'muted' : '';
        p.textContent = props.text || '';
        return p;
      }
      if (el.type === 'Metric') {
        const div = document.createElement('div');
        div.className = 'metric';
        const label = document.createElement('div');
        label.className = 'metric-label';
        label.textContent = props.label || '';
        const value = document.createElement('div');
        value.className = 'metric-value';
        value.textContent = props.value || '0';
        div.append(label, value);
        return div;
      }
      if (el.type === 'Card') {
        const div = document.createElement('div');
        div.className = 'card stack-v gap-sm';
        if (props.title) {
          const t = document.createElement('div');
          t.className = 'item-title';
          t.textContent = props.title;
          div.appendChild(t);
        }
        if (props.description) {
          const d = document.createElement('div');
          d.className = 'item-sub';
          d.textContent = props.description;
          div.appendChild(d);
        }
        children.forEach((c) => div.appendChild(c));
        return div;
      }
      if (el.type === 'List') {
        const div = document.createElement('div');
        div.className = 'list-box';
        if (props.title) {
          const t = document.createElement('div');
          t.className = 'list-title';
          t.textContent = props.title;
          div.appendChild(t);
        }
        children.forEach((c) => div.appendChild(c));
        return div;
      }
      if (el.type === 'ListItem') {
        const row = document.createElement('div');
        row.className = 'list-item';
        const left = document.createElement('div');
        const t = document.createElement('div');
        t.className = 'item-title';
        t.textContent = props.title || '';
        const s = document.createElement('div');
        s.className = 'item-sub';
        s.textContent = props.subtitle || '';
        left.append(t, s);
        const right = document.createElement('div');
        right.className = 'stack-h';
        children.forEach((c) => right.appendChild(c));
        row.append(left, right);
        return row;
      }
      if (el.type === 'Badge') {
        const span = document.createElement('span');
        span.className = 'badge ' + (props.variant || 'secondary');
        span.textContent = props.text || '';
        return span;
      }
      if (el.type === 'Button') {
        const btn = document.createElement('button');
        btn.className = props.variant || 'secondary';
        btn.textContent = props.label || 'Action';
        btn.disabled = Boolean(props.disabled || readOnly);
        if (el.on && el.on.press) btn.addEventListener('click', () => dispatchAction(el.on.press));
        return btn;
      }
      if (el.type === 'Alert') {
        const div = document.createElement('div');
        div.className = 'alert';
        const t = document.createElement('div');
        t.className = 'item-title';
        t.textContent = props.title || '';
        const m = document.createElement('div');
        m.className = 'muted';
        m.textContent = props.message || '';
        div.append(t, m);
        return div;
      }
      const fallback = document.createElement('div');
      children.forEach((c) => fallback.appendChild(c));
      return fallback;
    }

    function syncFilterControls(spec) {
      envButtons.forEach((btn) => btn.classList.toggle('active', btn.dataset.env === envFilter));
      const projects = (spec && spec.state && Array.isArray(spec.state.availableProjects)) ? spec.state.availableProjects : [];
      const prev = projectFilter;
      projectSelect.replaceChildren(new Option('All projects', ''));
      projects.forEach((p) => projectSelect.appendChild(new Option(p, p)));
      projectSelect.value = projects.includes(prev) ? prev : '';
    }

    function buildQuery() {
      const params = new URLSearchParams();
      if (readOnly) params.set('readonly', '1');
      if (envFilter && envFilter !== 'all') params.set('env', envFilter);
      if (projectFilter) params.set('project', projectFilter);
      const qs = params.toString();
      return qs ? '?' + qs : '';
    }

    function render(spec) {
      currentSpec = spec;
      syncFilterControls(spec);
      app.replaceChildren(renderNode(spec, spec.root));
    }

    function connect() {
      if (eventSource) eventSource.close();
      const qs = buildQuery();
      eventSource = new EventSource('/v1/ui/stream' + qs);
      eventSource.addEventListener('spec_patch', (event) => {
        try {
          const spec = JSON.parse(event.data);
          render(spec);
          statusEl.textContent = 'Live · ' + new Date().toLocaleTimeString();
        } catch {}
      });
      eventSource.onerror = () => {
        statusEl.textContent = 'Reconnecting…';
      };
    }

    function reloadFiltered() {
      const qs = buildQuery();
      history.replaceState(null, '', '/ui' + qs);
      fetch('/v1/ui/spec' + qs)
        .then((r) => r.json())
        .then((spec) => { render(spec); connect(); })
        .catch(() => { connect(); });
    }

    envButtons.forEach((btn) => {
      btn.addEventListener('click', () => {
        envFilter = btn.dataset.env || 'all';
        reloadFiltered();
      });
    });
    projectSelect.addEventListener('change', () => {
      projectFilter = projectSelect.value;
      reloadFiltered();
    });

    reloadFiltered();
  </script>
</body>
</html>`;
}

function escapeHtml(value: string): string {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}
