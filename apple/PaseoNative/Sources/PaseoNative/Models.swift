import Foundation

/// Lifecycle state of one coding-agent session, as shown in the sidebar and
/// in the json-render dashboard. Mirrors the states Paseo surfaces for its
/// agents (working / waiting on the user / finished / failed), reduced to
/// what this client needs for a first version.
enum SessionStatus: String, Codable, CaseIterable {
    case working
    case needsApproval
    case paused
    case done
    case failed

    var label: String {
        switch self {
        case .working: return "Working"
        case .needsApproval: return "Needs approval"
        case .paused: return "Paused"
        case .done: return "Done"
        case .failed: return "Failed"
        }
    }

    /// SF Symbol used in the sidebar and status badges.
    var symbolName: String {
        switch self {
        case .working: return "circle.dotted"
        case .needsApproval: return "hand.raised.fill"
        case .paused: return "pause.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }
}

/// A pending request from an agent that only the user can resolve
/// (e.g. running a command, installing a package, touching a file
/// outside the worktree).
struct ApprovalRequest: Identifiable, Codable, Equatable {
    var id: String
    var command: String
    var reason: String
}

/// One omp/agy (or other provider) session managed by the Paseo daemon.
/// In the real client these come from the daemon over WebSocket; here they
/// are seeded from `SampleData` so the UI can be exercised offline.
struct AgentSession: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    /// Provider name as Paseo calls it, e.g. "omp" or "agy".
    var agent: String
    var status: SessionStatus
    var summary: String
    var branch: String
    var worktree: String
    /// 0...1, best-effort progress for display only.
    var progress: Double
    var filesChanged: Int
    var additions: Int
    var deletions: Int
    var approval: ApprovalRequest?
}

/// One line in the activity log pane. Every action dispatched from the
/// rendered spec (approve / reject / steer / pause / resume) lands here so
/// you can see the json-render action wiring actually firing.
struct ActivityEntry: Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var message: String
}
