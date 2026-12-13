import AppIntents
import Foundation
import ProntoIntents
import ProntoModels
import ProntoState

struct ProntoAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CheckProntoAgentsIntent(),
                    phrases: ["Check Pronto agents with \(.applicationName)", "Show agent counts in \(.applicationName)"],
                    shortTitle: "Check Pronto Agents", systemImageName: "tray.full")
        AppShortcut(intent: RefreshFleetIntent(),
                    phrases: ["Refresh Pronto hosts with \(.applicationName)", "Refresh hosts in \(.applicationName)"],
                    shortTitle: "Refresh Pronto Hosts", systemImageName: "arrow.clockwise")
    }
}

struct CheckProntoAgentsIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Pronto Agents"
    static let description = IntentDescription("Read the waiting, running, and review counts from Pronto’s on-device snapshot.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = try OfflineSnapshotStore()
        guard let snapshot = try await store.loadFleet(), !snapshot.feeds.isEmpty else {
            return .result(dialog: "No saved fleet yet. Open Pronto to sync a host.")
        }
        var waiting = 0
        var running = 0
        var review = 0
        for feed in snapshot.feeds {
            waiting += feed.counts.waiting
            running += feed.counts.running
            review += feed.counts.review
        }
        let age = snapshot.savedAt.formatted(.relative(presentation: .named))
        if snapshot.feeds.count < snapshot.hosts.count {
            return .result(dialog: "Partial snapshot saved \(age): \(waiting) waiting, \(running) running, \(review) for review.")
        }
        return .result(dialog: "Snapshot saved \(age): \(waiting) waiting, \(running) running, \(review) for review.")
    }
}
