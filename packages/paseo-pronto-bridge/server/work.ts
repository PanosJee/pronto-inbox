import type { PluginHandlerContext } from "@getpaseo/plugin/server";

import type { TimelineImage } from './media.js';

type Agent = ReturnType<PluginHandlerContext["paseo"]["agents"]["ref"]>;
export type Entry = Awaited<ReturnType<Agent["timeline"]["refetch"]>>["entries"][number];
type Item = Entry["item"];
type Tool = Extract<Item, { type: "tool_call" }>;

type Counts = { linesAdded: number; linesRemoved: number };
type FileWork = Counts & { path: string };

/// Tool-failure text is transcript noise (stack traces, npm output). Keep the first lines that
/// identify the failure and drop the rest; full text stays in the session/transcript file.
export function compactError(raw: string): string {
  const lines = raw.split('\n').map((line) => line.trimEnd()).filter((line) => line.trim().length > 0);
  if (lines.length === 0) return 'Tool returned an error.';
  const keep = lines.slice(0, 4).join('\n');
  const dropped = lines.length - 4;
  return dropped > 0 ? `${keep}\n… +${dropped} more line${dropped === 1 ? '' : 's'}` : keep;
}

export type WorkSummary = Counts & {
  stepCount: number;
  toolCallCount: number;
  editedFileCount: number;
  files: FileWork[];
};

export type TimelineEntry = {
  id: string;
  at: string;
  kind: "user" | "assistant" | "tool" | "plan" | "checklist" | "error";
  title?: string;
  text?: string;
  diff?: string;
  status?: string;
  images?: TimelineImage[];
};

function kindOf(item: Item): TimelineEntry["kind"] | undefined {
  switch (item.type) {
    case "user_message": return "user";
    case "assistant_message": return "assistant";
    case "todo": return "checklist";
    case "tool_call": return item.detail.type === "plan" ? "plan" : "tool";
    case "error": return "error";
    case "notification": return item.level === "error" ? "error" : undefined;
  }
}

// A projected Paseo page already merges tool lifecycles. Canonical pages can
// still contain updates: retain the original position and latest tool state.
export function visibleEntries(entries: readonly Entry[]): Entry[] {
  const visible: Entry[] = [];
  const toolIndices = new Map<string, number>();
  for (const entry of entries) {
    const { item } = entry;
    if (item.type === "provider_switch") toolIndices.clear();
    if (!kindOf(item)) continue;
    if (item.type === "tool_call") {
      const key = `${entry.provider}\0${item.callId}`;
      const index = toolIndices.get(key);
      if (index !== undefined) {
        const previous = visible[index];
        if (previous?.item.type === "tool_call" && entry.seqEnd >= previous.seqEnd) {
          visible[index] = {
            ...entry,
            seqStart: previous.seqStart,
            item: item.detail.type === "unknown" ? { ...item, detail: previous.item.detail } : item,
          };
        }
        continue;
      }
      toolIndices.set(key, visible.length);
    }
    visible.push(entry);
  }
  return visible;
}

function addFile(files: Map<string, FileWork>, path: string, linesAdded: number, linesRemoved: number) {
  if (!path) return;
  const existing = files.get(path);
  if (existing) {
    existing.linesAdded += linesAdded;
    existing.linesRemoved += linesRemoved;
  } else {
    files.set(path, { path, linesAdded, linesRemoved });
  }
}

function unquotePath(path: string): string {
  if (!path.startsWith('"') || !path.endsWith('"')) return path;
  // Git's core.quotePath escapes non-ASCII UTF-8 bytes with three octal digits.
  const escapes: Record<string, string> = { a: "\x07", b: "\b", f: "\f", n: "\n", r: "\r", t: "\t", v: "\v" };
  return path.slice(1, -1).replace(/(?:\\[0-7]{3})+|\\(.)/g, (token, char: string | undefined) => {
    if (char !== undefined) return escapes[char] ?? char;
    return Buffer.from(token.split("\\").slice(1).map((octal) => parseInt(octal, 8))).toString("utf8");
  });
}

function headerPath(raw: string, side: "a" | "b"): string {
  const path = unquotePath(raw.split("\t", 1)[0] ?? "");
  if (path === "/dev/null") return "";
  return path.startsWith(`${side}/`) ? path.slice(2) : path;
}

function gitDestination(line: string): string {
  const names = line.slice("diff --git ".length);
  const quoted = /^(?:"(?:[^"\\]|\\.)*"|a\/.*) ("b\/(?:[^"\\]|\\.)*")$/.exec(names)?.[1];
  if (quoted) return headerPath(quoted, "b");
  // Mode/binary changes have no ---/+++ pair. For unchanged names, splitting
  // at the midpoint also handles a pathname that itself contains " b/".
  const middle = names.length >> 1;
  const left = names.slice(0, middle);
  const right = names.slice(middle + 1);
  if (names[middle] === " " && left.startsWith("a/") && right === `b/${left.slice(2)}`) {
    return right.slice(2);
  }
  const delimiter = names.indexOf(" b/");
  return delimiter < 0 ? "" : names.slice(delimiter + 3);
}

const rangeHeader = /^@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@(?: |$)/;

function foldDiff(diff: string, fallbackPath: string, files: Map<string, FileWork>): boolean {
  let path = "";
  let oldHeader: string | undefined;
  let added = 0;
  let removed = 0;
  let sawPatch = false;
  let sawSection = false;
  let oldLeft = 0;
  let newLeft = 0;
  let headerOnlyAdd = false;
  let headerOnlyDelete = false;

  function finishSection() {
    if (sawSection) {
      addFile(files, path || fallbackPath, added, removed);
      sawPatch = true;
    }
    path = "";
    oldHeader = undefined;
    added = removed = oldLeft = newLeft = 0;
    sawSection = headerOnlyAdd = headerOnlyDelete = false;
  }

  for (const line of diff.split(/\r?\n/)) {
    // Scan actual hunk body lines, not its advertised lengths: context counts
    // towards both lengths, and upstream previews can truncate a hunk.
    if (oldLeft > 0 || newLeft > 0) {
      if (line.startsWith("\\ No newline at end of file")) continue;
      if (line[0] === "+" && newLeft > 0) {
        added++;
        newLeft--;
        continue;
      }
      if (line[0] === "-" && oldLeft > 0) {
        removed++;
        oldLeft--;
        continue;
      }
      if (line[0] === " " && oldLeft > 0 && newLeft > 0) {
        oldLeft--;
        newLeft--;
        continue;
      }
      oldLeft = newLeft = 0;
    }
    if (line.startsWith("diff --git ")) {
      finishSection();
      path = gitDestination(line);
      sawSection = Boolean(path);
    } else if (headerOnlyAdd && line.startsWith("+")) {
      added++;
    } else if (headerOnlyDelete && line.startsWith("-")) {
      removed++;
    } else if (line.startsWith("--- ")) {
      if (oldHeader !== undefined) finishSection();
      oldHeader = headerPath(line.slice(4), "a");
    } else if (oldHeader !== undefined && line.startsWith("+++ ")) {
      const newPath = headerPath(line.slice(4), "b");
      path = newPath || oldHeader || path;
      sawSection = true;
      headerOnlyAdd = !oldHeader && Boolean(newPath);
      headerOnlyDelete = !newPath && Boolean(oldHeader);
    } else if (line.startsWith("rename to ") || line.startsWith("copy to ")) {
      path = unquotePath(line.slice(line.indexOf(" to ") + 4));
      sawSection = true;
    } else if (line.startsWith("@@")) {
      const range = rangeHeader.exec(line);
      if (range) {
        oldLeft = Number(range[1] ?? 1);
        newLeft = Number(range[2] ?? 1);
        sawSection = true;
      } else if (line === "@@" || line.startsWith("@@ ")) {
        // Codex normalizes native apply_patch markers to @@ [context] without
        // numeric ranges. Count through the end of that contiguous hunk.
        oldLeft = newLeft = Infinity;
        sawSection = true;
      }
      headerOnlyAdd = headerOnlyDelete = false;
    } else if (line.startsWith("\\ No newline at end of file")) {
      continue;
    } else {
      headerOnlyAdd = headerOnlyDelete = false;
    }
  }
  finishSection();
  return sawPatch;
}

function foldOmpDiff(diff: string, path: string, files: Map<string, FileWork>): boolean {
  let added = 0;
  let removed = 0;
  for (const line of diff.replace(/\r?\n$/, "").split(/\r?\n/)) {
    // OMP emits numbered edit-gutter rows rather than unified ranges.
    if (!/^[ +\-]\s*\d+\|/.test(line)) return false;
    if (line[0] === "+") added++;
    if (line[0] === "-") removed++;
  }
  if (!added && !removed) return false;
  addFile(files, path, added, removed);
  return true;
}

function replacementCounts(before: string, after: string): [number, number] {
  const lines = (text: string) => text.match(/[^\n]*\n|[^\n]+$/g) ?? [];
  const oldLines = lines(before);
  const newLines = lines(after);
  let start = 0;
  let oldEnd = oldLines.length;
  let newEnd = newLines.length;
  while (start < oldEnd && start < newEnd && oldLines[start] === newLines[start]) start++;
  while (oldEnd > start && newEnd > start && oldLines[oldEnd - 1] === newLines[newEnd - 1]) {
    oldEnd--;
    newEnd--;
  }
  return [newEnd - start, oldEnd - start];
}

function foldEdit(item: Tool, provider: string, files: Map<string, FileWork>) {
  if (item.status !== "completed") return;
  const { detail } = item;
  if (detail.type === "edit") {
    if (detail.unifiedDiff) {
      if (foldDiff(detail.unifiedDiff, detail.filePath, files)) return;
      if (provider === "omp" && foldOmpDiff(detail.unifiedDiff, detail.filePath, files)) return;
    }
    if (detail.oldString !== undefined && detail.newString !== undefined) {
      if (detail.oldString === detail.newString) return;
      const [added, removed] = replacementCounts(detail.oldString, detail.newString);
      addFile(files, detail.filePath, added, removed);
      return;
    }
    addFile(files, detail.filePath, 0, 0);
  } else if (detail.type === "write") {
    // Write can overwrite a file. Without its previous content there is no
    // basis for claiming the new content consists of additions.
    addFile(files, detail.filePath, 0, 0);
  }
}

export function foldWork(entries: readonly Entry[]): WorkSummary {
  let stepCount = 0;
  let toolCallCount = 0;
  const files = new Map<string, FileWork>();
  for (const { item, provider } of visibleEntries(entries)) {
    if (item.type === "user_message") continue;
    stepCount++;
    if (item.type === "tool_call") {
      toolCallCount++;
      foldEdit(item, provider, files);
    }
  }
  let linesAdded = 0;
  let linesRemoved = 0;
  for (const file of files.values()) {
    linesAdded += file.linesAdded;
    linesRemoved += file.linesRemoved;
  }
  return { stepCount, toolCallCount, editedFileCount: files.size, linesAdded, linesRemoved, files: [...files.values()] };
}

export function projectTimeline(entries: readonly Entry[]): TimelineEntry[] {
  const projected: TimelineEntry[] = [];
  for (const { item, seqStart, timestamp } of visibleEntries(entries)) {
    const kind = kindOf(item);
    const at = new Date(timestamp);
    if (!kind || !Number.isFinite(at.getTime())) continue;
    const row: TimelineEntry = { id: `entry-${seqStart}`, at: at.toISOString(), kind };
    switch (item.type) {
      case "user_message":
      case "assistant_message":
        row.text = item.text;
        break;
      case "error":
      case "notification":
        row.text = compactError(item.message);
        break;
      case "todo":
        row.text = item.items.map(({ completed, status, text }) => `- [${(status ? status === "completed" : completed) ? "x" : " "}] ${text}`).join("\n");
        break;
      case "tool_call": {
        const { detail } = item;
        row.title = item.name;
        row.status = item.status;
        if (detail.type === "edit" || detail.type === "write" || detail.type === "read") {
          if (detail.filePath) row.title = `${item.name}: ${detail.filePath}`;
        }
        if (detail.type === "edit" && detail.unifiedDiff !== undefined) row.diff = detail.unifiedDiff;
        if (detail.type === "plan" || detail.type === "plain_text") {
          if (detail.text !== undefined) row.text = detail.text;
        }
        if (detail.type === "shell") row.text = detail.command;
        break;
      }
    }
    projected.push(row);
  }
  return projected;
}
