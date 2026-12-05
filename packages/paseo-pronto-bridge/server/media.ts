import { createHash } from 'node:crypto';
import { open, readFile, realpath, stat } from 'node:fs/promises';
import { basename, extname, isAbsolute, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { idPattern } from '../shared/wire.js';
import type { Entry as TimelineRow } from './work.js';

export type ImageMimeType = 'image/png' | 'image/jpeg' | 'image/webp' | 'image/gif' | 'image/heic';

export type TimelineImage = {
  id: string;
  mediaPath: string;
  mimeType: ImageMimeType;
  alt?: string;
  filename?: string;
};

export type MediaPayload = {
  data: Buffer;
  mimeType: ImageMimeType;
  filename?: string;
};

export type MediaCandidate =
  | { kind: 'file'; pathOrUrl: string; alt?: string }
  | { kind: 'inline'; base64: string; declaredMimeType?: string; alt?: string; filename?: string };

const MAX_MEDIA_BYTES = 15 * 1024 * 1024;
const MAX_IMAGES_PER_TASK = 32;
const MAX_CACHED_TASKS = 64;
const IMAGE_EXTENSIONS = new Set(['.png', '.jpg', '.jpeg', '.webp', '.gif', '.heic']);

export function detectImageMimeType(header: Uint8Array): ImageMimeType | undefined {
  if (
    header.length >= 8 &&
    header[0] === 0x89 && header[1] === 0x50 && header[2] === 0x4e && header[3] === 0x47 &&
    header[4] === 0x0d && header[5] === 0x0a && header[6] === 0x1a && header[7] === 0x0a
  ) {
    return 'image/png';
  }
  if (header.length >= 3 && header[0] === 0xff && header[1] === 0xd8 && header[2] === 0xff) {
    return 'image/jpeg';
  }
  if (header.length >= 6) {
    const ascii = Buffer.from(header.subarray(0, 6)).toString('ascii');
    if (ascii === 'GIF87a' || ascii === 'GIF89a') return 'image/gif';
  }
  if (
    header.length >= 12 &&
    Buffer.from(header.subarray(0, 4)).toString('ascii') === 'RIFF' &&
    Buffer.from(header.subarray(8, 12)).toString('ascii') === 'WEBP'
  ) {
    return 'image/webp';
  }
  if (header.length >= 12 && Buffer.from(header.subarray(4, 8)).toString('ascii') === 'ftyp') {
    const brand = Buffer.from(header.subarray(8, 12)).toString('ascii');
    if (['heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1'].includes(brand)) return 'image/heic';
  }
  return undefined;
}

function hasImageExtension(raw: string): boolean {
  const cleaned = raw.split(/[?#]/, 1)[0] ?? raw;
  return IMAGE_EXTENSIONS.has(extname(cleaned).toLowerCase());
}

function cleanTarget(raw: string): string {
  const trimmed = raw.trim().replace(/^<|>$/g, '');
  const titleMatch = /^(.*?)\s+["'][^"']*["']$/.exec(trimmed);
  return (titleMatch?.[1] ?? trimmed).replace(/[),.;:`'"]+$/, '');
}

function addFileCandidate(candidates: MediaCandidate[], rawPath: string, alt?: string) {
  const target = cleanTarget(rawPath);
  if (!target || /^https?:\/\//i.test(target) || /^data:/i.test(target)) return;
  if (!hasImageExtension(target)) return;
  const cleanAlt = alt?.trim();
  candidates.push({ kind: 'file', pathOrUrl: target, alt: cleanAlt || undefined });
}

function extractCandidatesFromText(text: string, candidates: MediaCandidate[]) {
  if (!text) return;
  // Markdown embeds ![alt](target) and links [label](target)
  const markdownLink = /(!?)\[([^\]\n]*)\]\(([^)\n]+)\)/g;
  for (const match of text.matchAll(markdownLink)) {
    const isEmbed = match[1] === '!';
    const label = match[2];
    const target = match[3] ?? '';
    if (isEmbed || hasImageExtension(target)) {
      addFileCandidate(candidates, target, label);
    }
  }
  // Bare file:// URLs or filesystem image paths in text
  const fileUrlPattern = /file:\/\/[^\s"'`<>()[\]]+\.(?:png|jpe?g|webp|gif|heic)/gi;
  for (const match of text.matchAll(fileUrlPattern)) {
    addFileCandidate(candidates, match[0]);
  }
  const pathPattern = /(?:^|[\s"'`([{:>])((?:\/|\.\.?\/|[A-Za-z0-9_.-]+\/)[^\s"'`<>()[\]]+\.(?:png|jpe?g|webp|gif|heic))(?=$|[\s"'`),.:;\]]|$)/gi;
  for (const match of text.matchAll(pathPattern)) {
    if (match[1]) addFileCandidate(candidates, match[1]);
  }
}

function scanUnknownValue(value: unknown, candidates: MediaCandidate[], state: { nodes: number }, depth: number) {
  if (value == null || depth > 5 || state.nodes > 200) return;
  state.nodes++;
  if (typeof value === 'string') {
    if (value.startsWith('data:image/')) {
      const match = /^data:(image\/(?:png|jpeg|webp|gif|heic));base64,([A-Za-z0-9+/=]+)$/i.exec(value);
      if (match?.[2]) candidates.push({ kind: 'inline', base64: match[2], declaredMimeType: match[1]?.toLowerCase() });
      return;
    }
    extractCandidatesFromText(value, candidates);
    return;
  }
  if (Array.isArray(value)) {
    for (const item of value) {
      if (state.nodes > 200) break;
      scanUnknownValue(item, candidates, state, depth + 1);
    }
    return;
  }
  if (typeof value === 'object') {
    const record = value as Record<string, unknown>;
    if (record.type === 'image' && typeof record.data === 'string') {
      candidates.push({
        kind: 'inline',
        base64: record.data,
        declaredMimeType: typeof record.mimeType === 'string' ? record.mimeType : undefined,
        alt: typeof record.alt === 'string' ? record.alt : undefined,
        filename: typeof record.filename === 'string' ? record.filename : undefined,
      });
      return;
    }
    if (typeof record.data === 'string' && typeof record.mimeType === 'string' && record.mimeType.startsWith('image/')) {
      candidates.push({
        kind: 'inline',
        base64: record.data,
        declaredMimeType: record.mimeType,
        filename: typeof record.filename === 'string' ? record.filename : undefined,
      });
      return;
    }
    for (const key of Object.keys(record)) {
      if (state.nodes > 200) break;
      scanUnknownValue(record[key], candidates, state, depth + 1);
    }
  }
}

export function extractEntryMediaCandidates(entry: TimelineRow): MediaCandidate[] {
  const candidates: MediaCandidate[] = [];
  const { item } = entry;
  switch (item.type) {
    case 'user_message': {
      extractCandidatesFromText(item.text, candidates);
      const attachments = (item as { images?: unknown }).images;
      if (attachments !== undefined) scanUnknownValue(attachments, candidates, { nodes: 0 }, 0);
      break;
    }
    case 'assistant_message':
      extractCandidatesFromText(item.text, candidates);
      break;
    case 'tool_call': {
      const { detail } = item;
      if (detail.type === 'edit' || detail.type === 'write' || detail.type === 'read') {
        if (detail.filePath && hasImageExtension(detail.filePath)) {
          addFileCandidate(candidates, detail.filePath, basename(detail.filePath));
        }
      } else if (detail.type === 'plain_text') {
        if (detail.text) extractCandidatesFromText(detail.text, candidates);
      } else if (detail.type === 'shell') {
        extractCandidatesFromText(detail.command, candidates);
      } else if (detail.type === 'unknown') {
        scanUnknownValue(detail.output, candidates, { nodes: 0 }, 0);
        scanUnknownValue(detail.input, candidates, { nodes: 0 }, 0);
      }
      break;
    }
    default:
      break;
  }
  return candidates;
}

type StoredMedia =
  | { kind: 'file'; realPath: string; mimeType: ImageMimeType; filename?: string }
  | { kind: 'inline'; data: Buffer; mimeType: ImageMimeType; filename?: string };

async function readMagicHeader(filePath: string): Promise<Buffer> {
  const handle = await open(filePath, 'r');
  try {
    const buffer = Buffer.alloc(32);
    const { bytesRead } = await handle.read(buffer, 0, 32, 0);
    return buffer.subarray(0, bytesRead);
  } finally {
    await handle.close();
  }
}

function resolveCandidateFilePath(pathOrUrl: string, workspaceDir?: string): string | undefined {
  if (pathOrUrl.startsWith('file://')) {
    try {
      return fileURLToPath(pathOrUrl);
    } catch {
      return undefined;
    }
  }
  if (isAbsolute(pathOrUrl)) return pathOrUrl;
  if (!workspaceDir) return undefined;
  return resolve(workspaceDir, pathOrUrl);
}

function extensionForMime(mimeType: ImageMimeType): string {
  switch (mimeType) {
    case 'image/png': return 'png';
    case 'image/jpeg': return 'jpg';
    case 'image/webp': return 'webp';
    case 'image/gif': return 'gif';
    case 'image/heic': return 'heic';
  }
}

export function createMediaRegistry() {
  const tasks = new Map<string, Map<string, StoredMedia>>();

  function ensureTaskMap(taskId: string): Map<string, StoredMedia> {
    const existing = tasks.get(taskId);
    if (existing) {
      tasks.delete(taskId);
      tasks.set(taskId, existing);
      return existing;
    }
    const created = new Map<string, StoredMedia>();
    tasks.set(taskId, created);
    while (tasks.size > MAX_CACHED_TASKS) {
      const oldest = tasks.keys().next().value;
      if (oldest === undefined) break;
      tasks.delete(oldest);
    }
    return created;
  }

  function putMedia(taskMap: Map<string, StoredMedia>, mediaId: string, item: StoredMedia) {
    if (taskMap.has(mediaId)) {
      taskMap.delete(mediaId);
    } else if (taskMap.size >= MAX_IMAGES_PER_TASK) {
      const oldest = taskMap.keys().next().value;
      if (oldest !== undefined) taskMap.delete(oldest);
    }
    taskMap.set(mediaId, item);
  }

  async function registerEntryMedia(
    taskId: string,
    candidates: readonly MediaCandidate[],
    workspaceDir?: string,
  ): Promise<TimelineImage[]> {
    if (!idPattern.test(taskId) || !candidates.length) return [];
    const taskMap = ensureTaskMap(taskId);
    const seen = new Set<string>();
    const registered: TimelineImage[] = [];

    for (const candidate of candidates) {
      if (registered.length >= MAX_IMAGES_PER_TASK) break;
      try {
        if (candidate.kind === 'file') {
          const resolved = resolveCandidateFilePath(candidate.pathOrUrl, workspaceDir);
          if (!resolved) continue;
          const canonical = await realpath(resolved);
          const info = await stat(canonical);
          if (!info.isFile() || info.size <= 0 || info.size > MAX_MEDIA_BYTES) continue;
          const header = await readMagicHeader(canonical);
          const mimeType = detectImageMimeType(header);
          if (!mimeType) continue;
          const mediaId = `img-${createHash('sha256').update(canonical).digest('hex').slice(0, 16)}`;
          if (!idPattern.test(mediaId) || seen.has(mediaId)) continue;
          seen.add(mediaId);
          const filename = basename(canonical);
          putMedia(taskMap, mediaId, { kind: 'file', realPath: canonical, mimeType, filename });
          registered.push({
            id: mediaId,
            mediaPath: `/v1/tasks/${taskId}/media/${mediaId}`,
            mimeType,
            alt: candidate.alt,
            filename,
          });
        } else {
          const raw = candidate.base64.trim();
          if (!raw) continue;
          const data = Buffer.from(raw, 'base64');
          if (!data.length || data.length > MAX_MEDIA_BYTES) continue;
          const mimeType = detectImageMimeType(data);
          if (!mimeType) continue;
          const mediaId = `img-${createHash('sha256').update(data).digest('hex').slice(0, 16)}`;
          if (!idPattern.test(mediaId) || seen.has(mediaId)) continue;
          seen.add(mediaId);
          const filename = candidate.filename ?? `${mediaId}.${extensionForMime(mimeType)}`;
          putMedia(taskMap, mediaId, { kind: 'inline', data, mimeType, filename });
          registered.push({
            id: mediaId,
            mediaPath: `/v1/tasks/${taskId}/media/${mediaId}`,
            mimeType,
            alt: candidate.alt,
            filename,
          });
        }
      } catch {
        // Skip unreadable or non-existent candidate paths without aborting timeline projection.
      }
    }
    return registered;
  }

  async function readTaskMedia(taskId: string, mediaId: string): Promise<MediaPayload | undefined> {
    if (!idPattern.test(taskId) || !idPattern.test(mediaId)) return undefined;
    const item = tasks.get(taskId)?.get(mediaId);
    if (!item) return undefined;
    if (item.kind === 'inline') {
      return { data: item.data, mimeType: item.mimeType, filename: item.filename };
    }
    try {
      const info = await stat(item.realPath);
      if (!info.isFile() || info.size <= 0 || info.size > MAX_MEDIA_BYTES) return undefined;
      const data = await readFile(item.realPath);
      if (data.length <= 0 || data.length > MAX_MEDIA_BYTES) return undefined;
      const mimeType = detectImageMimeType(data);
      if (!mimeType) return undefined;
      return { data, mimeType, filename: item.filename };
    } catch {
      return undefined;
    }
  }

  return {
    hasTask: (taskId: string) => tasks.has(taskId),
    registerEntryMedia,
    readTaskMedia,
  };
}

export type MediaRegistry = ReturnType<typeof createMediaRegistry>;
