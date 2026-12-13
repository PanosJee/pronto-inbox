import SwiftUI

/// Paseo Native — native macOS client for paseo-pronto-bridge.
@main
struct PaseoNativeApp: App {
    @StateObject private var store = SessionStore()
    @StateObject private var daemon = PaseoDaemonClient()
    @StateObject private var bridge = PaseoBridgeClient()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(daemon)
                .environmentObject(bridge)
                .frame(minWidth: 920, minHeight: 620)
        }
        .windowToolbarStyle(.unified)
        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(bridge)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var bridge: PaseoBridgeClient
    @AppStorage("bridgeURL") private var bridgeURL = "http://127.0.0.1:6789"

    var body: some View {
        TabView {
            connectionTab
                .tabItem { Label("Connection", systemImage: "network") }
            activityTab
                .tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
            bridgeLogTab
                .tabItem { Label("Bridge Log", systemImage: "terminal") }
        }
        .frame(width: 520, height: 340)
        .padding(12)
    }

    private var connectionTab: some View {
        Form {
            TextField("Bridge URL", text: $bridgeURL)
                .textFieldStyle(.roundedBorder)
            Text("Base URL of paseo-pronto-bridge serving /v1/feed, /v1/tasks/:id, /v1/ui/spec, /v1/ui/stream, and /v1/ui/action.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Circle()
                    .fill(bridge.state == .live ? .green : (bridge.state == .failed ? .red : .orange))
                    .frame(width: 8, height: 8)
                Text(bridge.state.rawValue)
                    .font(.caption.bold())
                Spacer()
                Button("Reconnect") {
                    bridge.connect(baseURLString: bridgeURL, store: store)
                }
                .buttonStyle(.borderedProminent)
                Button("Disconnect") {
                    bridge.disconnect()
                }
            }
            .padding(.top, 8)
        }
        .padding(16)
    }

    private var activityTab: some View {
        List(store.activity) { entry in
            HStack(alignment: .firstTextBaseline) {
                Text(entry.date, style: .time)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(entry.message)
                    .font(.caption)
            }
        }
    }

    private var bridgeLogTab: some View {
        List(bridge.eventLog, id: \.self) { line in
            Text(line)
                .font(.caption.monospaced())
                .textSelection(.enabled)
        }
    }
}
