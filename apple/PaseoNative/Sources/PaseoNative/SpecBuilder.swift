import Foundation

/// Builds a json-render spec from the current session list. This is the
/// "generative UI" seam: in the real client an LLM (or deterministic code,
/// as here) emits this JSON constrained to the catalog in
/// `CatalogComponents.swift`, and the same spec renders on macOS (SwiftUI),
/// iOS (SwiftUI) and web (React).
enum SpecBuilder {
    static func specJSON(sessions: [AgentSession]) -> String {
        var elements: [String: Any] = [:]
        var cardIDs: [String] = []

        for session in sessions {
            let cardID = "card-\(session.id)"
            let diffID = "diff-\(session.id)"
            cardIDs.append(cardID)

            var children = [diffID]
            elements[diffID] = [
                "type": "DiffSummary",
                "props": [
                    "files": String(session.filesChanged),
                    "additions": String(session.additions),
                    "deletions": String(session.deletions)
                ]
            ]

            if let approval = session.approval {
                let approvalID = "approval-\(session.id)"
                children.append(approvalID)
                elements[approvalID] = [
                    "type": "ApprovalPrompt",
                    "props": [
                        "sessionId": session.id,
                        "command": approval.command,
                        "reason": approval.reason
                    ]
                ]
            }

            elements[cardID] = [
                "type": "SessionCard",
                "props": [
                    "sessionId": session.id,
                    "title": session.title,
                    "agent": session.agent,
                    "status": session.status.rawValue,
                    "summary": session.summary,
                    "branch": session.branch,
                    "progress": String(format: "%.2f", session.progress)
                ],
                "children": children
            ]
        }

        elements["header"] = [
            "type": "HeadingText",
            "props": ["text": "Agent sessions (sample data)", "level": "1"]
        ]
        elements["subheader"] = [
            "type": "Text",
            "props": [
                "text": [
                    "$template": "${/workingCount} working · ${/approvalCount} waiting for approval · ${/doneCount} done — ${/hostLabel}"
                ]
            ]
        ]
        elements["dashboard"] = [
            "type": "VStack",
            "props": ["spacing": "14"],
            "children": ["header", "subheader"] + cardIDs
        ]

        let spec: [String: Any] = [
            "root": "dashboard",
            "state": [
                "workingCount": sessions.filter { $0.status == .working }.count,
                "approvalCount": sessions.filter { $0.status == .needsApproval }.count,
                "doneCount": sessions.filter { $0.status == .done }.count,
                "hostLabel": "always-on machine · via Tailscale"
            ],
            "elements": elements
        ]

        guard let data = try? JSONSerialization.data(
            withJSONObject: spec,
            options: [.prettyPrinted, .sortedKeys]
        ), let text = String(data: data, encoding: .utf8) else {
            return SampleData.specJSON
        }
        return text
    }
}
