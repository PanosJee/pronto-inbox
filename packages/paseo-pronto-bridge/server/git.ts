import { execFile } from "node:child_process";
import { resolve } from "node:path";
import { promisify } from "node:util";

interface GitStatus {
  branch?: string;
  gitAhead?: number;
  gitBehind?: number;
  gitDirty?: boolean;
}

const run = promisify(execFile);
const ttlMs = 10_000;

export function parseGitStatus(stdout: string): GitStatus {
  const status: GitStatus = { gitDirty: false };
  // Porcelain v2 terminates headers and entries with NUL under -z, including the
  // extra original pathname after a rename. A pathname can itself contain LF.
  for (let start = 0, end = stdout.indexOf("\0"); end !== -1; start = end + 1, end = stdout.indexOf("\0", start)) {
    const record = stdout.slice(start, end);
    if (record.startsWith("# branch.head ")) {
      const branch = record.slice("# branch.head ".length);
      if (branch && branch !== "(detached)") status.branch = branch;
    } else if (record.startsWith("# branch.ab ")) {
      const counts = /^# branch\.ab \+(\d+) -(\d+)$/.exec(record);
      if (counts) {
        status.gitAhead = Number(counts[1]);
        status.gitBehind = Number(counts[2]);
      }
    } else if (/^[12u?] /.test(record)) {
      // All branch headers precede the first path record, so there is no need
      // to examine subsequent paths (including any rename source pathname).
      status.gitDirty = true;
      break;
    }
  }
  return status;
}

export function createGitStatus(): (cwd: string) => Promise<GitStatus> {
  const cache = new Map<string, { result: Promise<GitStatus>; expiresAt: number }>();

  return (cwd) => {
    const directory = resolve(cwd);
    const cached = cache.get(directory);
    if (cached && cached.expiresAt > performance.now()) return cached.result;

    const result = run(
      "git",
      ["--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain=v2", "--branch", "-z", "--ahead-behind", "--untracked-files=normal"],
      { cwd: directory, timeout: 2_000, killSignal: "SIGKILL", maxBuffer: 1024 * 1024, windowsHide: true },
    ).then(
      ({ stdout }) => parseGitStatus(stdout),
      // This enrichment is optional; a non-repository or an unavailable status
      // must not look like a known clean worktree or fail the task detail.
      () => ({}),
    );
    const entry = { result, expiresAt: Infinity };
    cache.set(directory, entry);
    void result.then(() => {
      entry.expiresAt = performance.now() + ttlMs;
      setTimeout(() => {
        if (cache.get(directory) === entry) cache.delete(directory);
      }, ttlMs).unref();
    });
    return result;
  };
}
