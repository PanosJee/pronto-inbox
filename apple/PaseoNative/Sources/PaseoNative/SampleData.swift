import Foundation

/// Clearly-labeled sample data. Nothing here talks to a real daemon;
/// `PaseoDaemonClient` is where live sessions will come from later.
enum SampleData {
    static let sessions: [AgentSession] = [
        AgentSession(
            id: "fix-auth-refresh",
            title: "fix-auth-refresh",
            agent: "omp",
            status: .working,
            summary: "Running tests — 84/96 passed",
            branch: "agent/fix-auth",
            worktree: "~/code/app/.worktrees/fix-auth",
            progress: 0.72,
            filesChanged: 2, additions: 61, deletions: 18,
            approval: nil
        ),
        AgentSession(
            id: "add-export-csv",
            title: "add-export-csv",
            agent: "agy",
            status: .needsApproval,
            summary: "Wants to add a CSV library before wiring the export button",
            branch: "agent/export",
            worktree: "~/code/app/.worktrees/export",
            progress: 0.45,
            filesChanged: 3, additions: 140, deletions: 12,
            approval: ApprovalRequest(
                id: "approval-export-1",
                command: "npm install papaparse",
                reason: "CSV serialisation for the export feature"
            )
        ),
        AgentSession(
            id: "api-rate-limit",
            title: "api-rate-limit",
            agent: "agy",
            status: .working,
            summary: "Drafting token-bucket middleware and its tests",
            branch: "agent/rate-limit",
            worktree: "~/code/app/.worktrees/rate-limit",
            progress: 0.3,
            filesChanged: 4, additions: 210, deletions: 5,
            approval: nil
        ),
        AgentSession(
            id: "dark-mode-toggle",
            title: "dark-mode-toggle",
            agent: "omp",
            status: .paused,
            summary: "Paused by you — waiting on design tokens",
            branch: "agent/dark-mode",
            worktree: "~/code/app/.worktrees/dark-mode",
            progress: 0.55,
            filesChanged: 6, additions: 320, deletions: 96,
            approval: nil
        ),
        AgentSession(
            id: "docs-readme",
            title: "docs-readme",
            agent: "omp",
            status: .done,
            summary: "Merged-ready — PR draft prepared",
            branch: "agent/docs",
            worktree: "~/code/app/.worktrees/docs",
            progress: 1.0,
            filesChanged: 1, additions: 48, deletions: 9,
            approval: nil
        ),
        AgentSession(
            id: "flaky-test-hunt",
            title: "flaky-test-hunt",
            agent: "agy",
            status: .failed,
            summary: "Gave up after 3 attempts — test still flakes under CI load",
            branch: "agent/flaky",
            worktree: "~/code/app/.worktrees/flaky",
            progress: 0.8,
            filesChanged: 2, additions: 35, deletions: 41,
            approval: nil
        )
    ]

    /// The sample json-render spec, loaded from the bundled
    /// `Resources/SampleSpec.json`. Falls back to a minimal spec if the
    /// resource is missing so the app still launches.
    static var specJSON: String {
        if let url = Bundle.module.url(forResource: "SampleSpec", withExtension: "json"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return """
        {
          "root": "root",
          "elements": {
            "root": {
              "type": "Text",
              "props": { "text": "SampleSpec.json resource missing" }
            }
          },
          "state": {}
        }
        """
    }
}
