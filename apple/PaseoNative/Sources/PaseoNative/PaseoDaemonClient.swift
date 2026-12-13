import Foundation

/// Stub WebSocket client for the Paseo daemon.
///
/// What is real here: the transport. It connects to
/// `ws://<host>:6767/ws` (6767 is the daemon's documented default port;
/// point `host` at your always-on machine's Tailscale name/IP to reach a
/// remote daemon), sends/receives JSON text frames, and publishes
/// connection state plus a log of frames for debugging.
///
/// What is NOT real yet: the protocol. Paseo's message shapes are defined
/// by its daemon and the `@getpaseo/client` TypeScript SDK; this scaffold
/// deliberately does not invent them. Next step is to mirror the SDK's
/// handshake/subscribe/command messages here (see README "Next steps").
@MainActor
final class PaseoDaemonClient: ObservableObject {
    enum ConnectionState: String {
        case disconnected = "Disconnected"
        case connecting = "Connecting…"
        case connected = "Connected"
        case failed = "Failed"
    }

    @Published private(set) var state: ConnectionState = .disconnected
    @Published private(set) var frameLog: [String] = []

    private var task: URLSessionWebSocketTask?

    func connect(host: String, port: Int = 6767) {
        disconnect()
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: "ws://\(trimmed):\(port)/ws") else {
            state = .failed
            frameLog.insert("Invalid host: \(host)", at: 0)
            return
        }
        state = .connecting
        frameLog.insert("Connecting to \(url.absoluteString) …", at: 0)
        let task = URLSession.shared.webSocketTask(with: url)
        self.task = task
        task.resume()
        // TODO(protocol): after the socket opens, perform the Paseo
        // handshake and subscribe to agent/timeline updates, matching
        // @getpaseo/client. Until then we just log whatever arrives.
        receiveLoop(on: task)
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        if state != .disconnected {
            state = .disconnected
            frameLog.insert("Disconnected.", at: 0)
        }
    }

    /// Sends one raw JSON text frame. Used by the debug pane; typed
    /// command methods (create agent, approve, steer, …) belong here once
    /// the protocol messages are mirrored from the SDK.
    func sendRawJSON(_ text: String) {
        guard let task else {
            frameLog.insert("Not connected — frame not sent.", at: 0)
            return
        }
        frameLog.insert("→ \(text)", at: 0)
        task.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.frameLog.insert("Send failed: \(error.localizedDescription)", at: 0)
            }
        }
    }

    private func receiveLoop(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === task else { return }
                switch result {
                case .success(let message):
                    if self.state == .connecting {
                        self.state = .connected
                    }
                    switch message {
                    case .string(let text):
                        self.frameLog.insert("← \(text)", at: 0)
                        // TODO(protocol): decode daemon messages here and
                        // fold them into SessionStore (agent list, timeline
                        // events, approval requests).
                    case .data(let data):
                        self.frameLog.insert("← <\(data.count) bytes binary>", at: 0)
                    @unknown default:
                        self.frameLog.insert("← <unknown frame>", at: 0)
                    }
                    self.receiveLoop(on: task)
                case .failure(let error):
                    self.state = .failed
                    self.frameLog.insert("Receive failed: \(error.localizedDescription)", at: 0)
                }
            }
        }
    }
}
