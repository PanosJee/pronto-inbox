import Foundation

/// Observable store behind the UI. Populated from live `paseo-pronto-bridge`
/// `/v1/feed` when connected, falling back to `SampleData.sessions` offline.
@MainActor
final class SessionStore: ObservableObject {
    @Published var sessions: [AgentSession] = SampleData.sessions
    @Published var activity: [ActivityEntry] = [
        ActivityEntry(message: "Connecting to live paseo-pronto-bridge…")
    ]
    @Published var selectedSessionID: AgentSession.ID?
    @Published private(set) var isLive = false

    var approvalCount: Int {
        sessions.filter { $0.status == .needsApproval }.count
    }

    func session(id: String) -> AgentSession? {
        sessions.first { $0.id == id }
    }

    func applyLiveSessions(_ liveSessions: [AgentSession]) {
        sessions = liveSessions
        if !isLive {
            isLive = true
            log("Loaded \(liveSessions.count) live session(s) from paseo-pronto-bridge.")
        }
    }

    // MARK: - Actions dispatched from the rendered spec / sidebar

    func approve(sessionID: String) {
        mutate(sessionID) { session in
            session.approval = nil
            session.status = .working
            session.summary = "Approved — continuing"
        }
        log("Approved request in \(sessionID)")
    }

    func reject(sessionID: String) {
        mutate(sessionID) { session in
            session.approval = nil
            session.status = .paused
            session.summary = "Request rejected — paused for your instructions"
        }
        log("Rejected request in \(sessionID)")
    }

    func steer(sessionID: String) {
        log("Steer requested for \(sessionID)")
    }

    func pause(sessionID: String) {
        mutate(sessionID) { $0.status = .paused }
        log("Paused \(sessionID)")
    }

    func resume(sessionID: String) {
        mutate(sessionID) { session in
            session.status = session.approval == nil ? .working : .needsApproval
        }
        log("Resumed \(sessionID)")
    }

    func handleAction(_ name: String, paramsDescription: String) {
        guard let sessionID = sessions.map(\.id).first(where: { paramsDescription.contains($0) }) else {
            log("Action '\(name)' received without a recognisable sessionId: \(paramsDescription)")
            return
        }
        switch name {
        case "approve": approve(sessionID: sessionID)
        case "reject": reject(sessionID: sessionID)
        case "steer": steer(sessionID: sessionID)
        case "pause": pause(sessionID: sessionID)
        case "resume": resume(sessionID: sessionID)
        default: log("Unknown action '\(name)' for \(sessionID)")
        }
    }

    func log(_ message: String) {
        activity.insert(ActivityEntry(message: message), at: 0)
    }

    private func mutate(_ sessionID: String, _ change: (inout AgentSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        change(&sessions[index])
    }
}
