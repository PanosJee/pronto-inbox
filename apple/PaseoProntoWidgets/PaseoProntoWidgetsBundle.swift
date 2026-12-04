import AppIntents
import ProntoIntents
import ProntoModels
import ProntoState
import SwiftUI
import WidgetKit

struct PaseoProntoWidgetsIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [ProntoIntentsPackage.self]
    }
}

/// Initial multiplatform WidgetBundle so both `PaseoProntoWidgets-iOS` and `PaseoProntoWidgets-macOS`
/// compile and embed cleanly. T6 adds `ProntoLiveActivity` (`#if os(iOS)`) and T7 expands the
/// interactive widget set.
@main
struct PaseoProntoWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ProntoFleetStatusWidget()
    }
}

nonisolated struct ProntoFleetStatusEntry: WidgetKit.TimelineEntry, Sendable {
    let date: Date
    let hostCount: Int
    let waitingCount: Int
    let runningCount: Int
    let reviewCount: Int
    let savedAt: Date?

    static var empty: ProntoFleetStatusEntry {
        ProntoFleetStatusEntry(
            date: .now,
            hostCount: 0,
            waitingCount: 0,
            runningCount: 0,
            reviewCount: 0,
            savedAt: nil
        )
    }

    static func from(snapshot: CachedFleetSnapshot?, now: Date = .now) -> ProntoFleetStatusEntry {
        guard let snapshot else {
            return ProntoFleetStatusEntry(
                date: now,
                hostCount: 0,
                waitingCount: 0,
                runningCount: 0,
                reviewCount: 0,
                savedAt: nil
            )
        }
        var waiting = 0
        var running = 0
        var review = 0
        for feed in snapshot.feeds {
            waiting += feed.counts.waiting
            running += feed.counts.running
            review += feed.counts.review
        }
        return ProntoFleetStatusEntry(
            date: now,
            hostCount: snapshot.hosts.count,
            waitingCount: waiting,
            runningCount: running,
            reviewCount: review,
            savedAt: snapshot.savedAt
        )
    }
}

nonisolated struct ProntoFleetStatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProntoFleetStatusEntry {
        .empty
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (ProntoFleetStatusEntry) -> Void) {
        Task {
            let entry = await loadEntry()
            completion(entry)
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ProntoFleetStatusEntry>) -> Void) {
        Task {
            let entry = await loadEntry()
            let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: entry.date) ?? entry.date.addingTimeInterval(900)
            completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }

    private func loadEntry() async -> ProntoFleetStatusEntry {
        do {
            let store = try OfflineSnapshotStore()
            let snapshot = try await store.loadFleet()
            return .from(snapshot: snapshot)
        } catch {
            return .empty
        }
    }
}

struct ProntoFleetStatusWidgetView: View {
    let entry: ProntoFleetStatusEntry

    var body: some View {
        RelayFleetFace(hostCount: entry.hostCount, waiting: entry.waitingCount,
                      running: entry.runningCount, review: entry.reviewCount, savedAt: entry.savedAt)
    }
}

struct ProntoFleetStatusWidget: Widget {
    let kind = "app.pronto.client.widget.fleet-status"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ProntoFleetStatusProvider()) { entry in
            ProntoFleetStatusWidgetView(entry: entry)
                .containerBackground(Color("Canvas"), for: .widget)
        }
        .configurationDisplayName("Fleet Status")
        .description("Shows cached Paseo waiting, running, and review counts.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium])
        #endif
    }
}
