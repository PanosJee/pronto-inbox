import { execFileSync } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";
import { createGitStatus, parseGitStatus } from "../server/git.js";
import { foldWork, projectTimeline, type Entry } from "../server/work.js";

describe("Git task metadata", () => {
  it("ignores rename source paths that look like branch headers", () => {
    const porcelain = [
      "# branch.head feature/rename",
      "# branch.ab +0 -4",
      "2 R. N... 100644 100644 100644 abc def R100 new\nname",
      "# branch.head bogus",
      "",
    ].join("\0");
    expect(parseGitStatus(porcelain)).toEqual({ branch: "feature/rename", gitAhead: 0, gitBehind: 4, gitDirty: true });
    expect(parseGitStatus("# branch.head (detached)\0! ignored\0")).toEqual({ gitDirty: false });
  });

  it("reads a real workspace, shares requests, and refreshes the cached state after ten seconds", async () => {
    const cwd = await mkdtemp(join(tmpdir(), "pronto-git-"));
    const git = (...args: string[]) => execFileSync("git", [
      "-c", "user.name=Pronto test", "-c", "user.email=test@example.invalid",
      "-c", "commit.gpgsign=false", "-c", `core.hooksPath=${join(cwd, "unused-hooks")}`,
      ...args,
    ], { cwd, stdio: "pipe", timeout: 2_000 });
    try {
      vi.useFakeTimers({ toFake: ["performance", "setTimeout", "clearTimeout"] });
      expect(await createGitStatus()(cwd)).toEqual({});
      git("init", "-b", "base");
      git("commit", "--allow-empty", "-m", "initial");
      git("branch", "feature");
      git("commit", "--allow-empty", "-m", "base advance");
      git("checkout", "feature");
      git("branch", "--set-upstream-to=base");
      git("commit", "--allow-empty", "-m", "feature advance");
      git("config", "status.showUntrackedFiles", "no");
      const status = createGitStatus();
      const clean = status(cwd);
      expect(status(cwd + "/.")).toBe(clean);
      expect(await clean).toEqual({ branch: "feature", gitAhead: 1, gitBehind: 1, gitDirty: false });

      await writeFile(join(cwd, "untracked.txt"), "not ignored\n");
      vi.advanceTimersByTime(9_999);
      expect(await status(cwd)).toEqual({ branch: "feature", gitAhead: 1, gitBehind: 1, gitDirty: false });
      vi.advanceTimersByTime(1);
      expect(await status(cwd)).toEqual({ branch: "feature", gitAhead: 1, gitBehind: 1, gitDirty: true });
    } finally {
      vi.useRealTimers();
      await rm(cwd, { force: true, recursive: true });
    }
  });
});

function entry(seq: number, item: Entry["item"]): Entry {
  return {
    provider: "codex", timestamp: "2026-12-04T10:00:00+02:00", turnId: "turn-1",
    seqStart: seq, seqEnd: seq, sourceSeqRanges: [{ startSeq: seq, endSeq: seq }], collapsed: [], item,
  };
}

type Tool = Extract<Entry["item"], { type: "tool_call" }>;

function completed(callId: string, detail: Tool["detail"]): Extract<Tool, { status: "completed" }> {
  return { type: "tool_call", callId, name: "tool", status: "completed", detail, error: null };
}

const patch = [
  "diff --git a/notes.txt b/notes.txt",
  "--- a/notes.txt",
  "+++ b/notes.txt",
  "@@ -1,2 +1,3 @@",
  " stable context",
  "--- old content that resembles a header",
  "+++ new content that resembles a header",
  "+next step",
  "\\ No newline at end of file",
  "@@ -9 +10 @@",
  "-another old line",
  "+another new line",
  'diff --git "a/caf\\303\\251.txt" "b/caf\\303\\251.txt"',
  "deleted file mode 100644",
  '--- "a/caf\\303\\251.txt"',
  "+++ /dev/null",
  "@@ -1 +0,0 @@",
  "-removed file",
  "diff --git a/old.md b/new.md",
  "similarity index 100%",
  "rename from old.md",
  "rename to new.md",
].join("\r\n");

describe("Paseo task work", () => {
  it("aggregates changed hunk lines by file, preferring patch evidence over replacement snippets", () => {
    const edit = completed("update", {
      type: "edit", filePath: "notes.txt", oldString: "unused old", newString: "unused new", unifiedDiff: patch,
    });
    const entries = [
      entry(1, { type: "user_message", text: "Update the notes" }),
      entry(2, { ...edit, status: "running" }),
      entry(3, { type: "reasoning", text: "Private reasoning" }),
      entry(4, edit),
      entry(5, completed("insert", { type: "edit", filePath: "notes.txt", oldString: "stay\n", newString: "stay\ninserted\n" })),
      entry(6, { type: "assistant_message", text: "Updated the notes" }),
    ];
    expect(foldWork(entries)).toEqual({
      stepCount: 3, toolCallCount: 2, editedFileCount: 3, linesAdded: 4, linesRemoved: 3,
      files: [
        { path: "notes.txt", linesAdded: 4, linesRemoved: 2 },
        { path: "café.txt", linesAdded: 0, linesRemoved: 1 },
        { path: "new.md", linesAdded: 0, linesRemoved: 0 },
      ],
    });
    expect(projectTimeline(entries)[1]).toEqual({
      id: "entry-2", at: "2026-12-04T08:00:00.000Z", kind: "tool", title: "tool: notes.txt",
      status: "completed", diff: patch,
    });
  });

  it("counts real Codex hunk bodies and does not invent changes from writes, shell output or failed edits", () => {
    const entries = [
      entry(1, completed("patch", { type: "edit", filePath: "real.txt", unifiedDiff: "@@ some context\n-old\n+new\n" })),
      entry(2, completed("write", { type: "write", filePath: "written.txt", content: "might have overwritten this\n" })),
      entry(3, completed("shell", { type: "shell", command: "git diff", output: patch })),
      entry(4, { ...completed("failed", { type: "edit", filePath: "not-edited.txt", unifiedDiff: patch }), status: "running" }),
      entry(5, { ...completed("failed", { type: "unknown", input: null, output: null }), status: "failed", error: "denied" }),
      entry(6, completed("no-op", { type: "edit", filePath: "unchanged.txt", oldString: "same", newString: "same" })),
    ];
    expect(foldWork(entries)).toEqual({
      stepCount: 5, toolCallCount: 5, editedFileCount: 2, linesAdded: 1, linesRemoved: 1,
      files: [
        { path: "real.txt", linesAdded: 1, linesRemoved: 1 },
        { path: "written.txt", linesAdded: 0, linesRemoved: 0 },
      ],
    });
  });

  it("counts OMP's structured numbered gutter instead of just the first replacement", () => {
    const edit = completed("gutter", {
      type: "edit", filePath: "notes.txt", oldString: "old first", newString: "new first",
      unifiedDiff: " 1|context\n-2|old first\n+2|new first\n-9|old last\n+9|new last",
    });
    const { files } = foldWork([{ ...entry(1, edit), provider: "omp" }]);
    expect(files).toEqual([{ path: "notes.txt", linesAdded: 2, linesRemoved: 2 }]);
  });

  it("projects native plans, checklists, messages and errors without mining prose", () => {
    const entries = [
      entry(1, { type: "user_message", text: "Plan the work" }),
      entry(2, completed("plan", { type: "plan", text: "Review and implement" })),
      entry(3, { type: "todo", items: [{ text: "Review", completed: true }, { text: "Implement", completed: false }] }),
      entry(4, { type: "assistant_message", text: "I might edit imaginary.txt" }),
      entry(5, { type: "error", message: "Session unavailable" }),
    ];
    expect(foldWork(entries)).toEqual({ stepCount: 4, toolCallCount: 1, editedFileCount: 0, linesAdded: 0, linesRemoved: 0, files: [] });
    expect(projectTimeline(entries).map(({ kind, text }) => [kind, text])).toEqual([
      ["user", "Plan the work"], ["plan", "Review and implement"], ["checklist", "- [x] Review\n- [ ] Implement"],
      ["assistant", "I might edit imaginary.txt"], ["error", "Session unavailable"],
    ]);
  });
});
