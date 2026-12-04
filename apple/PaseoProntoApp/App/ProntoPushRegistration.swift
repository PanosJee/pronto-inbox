#if os(iOS)
import ActivityKit
import Foundation
import Observation
import ProntoModels
import ProntoState
import UIKit
import os

extension DeviceRegistration.Environment {
    // Set exactly one of these conditions in the signed iOS build's
    // SWIFT_ACTIVE_COMPILATION_CONDITIONS. Match the final aps-environment entitlement:
    // development → sandbox, production (including TestFlight) → production.
    // Debug/Release alone is not an APNs environment. Simulator builds never opt in.
    static var configuredForDevice: Self? {
        #if PRONTO_APNS_SANDBOX && PRONTO_APNS_PRODUCTION
        #error("Choose exactly one Pronto APNs environment for the signed build.")
        #elseif !targetEnvironment(simulator) && PRONTO_APNS_SANDBOX
        .sandbox
        #elseif !targetEnvironment(simulator) && PRONTO_APNS_PRODUCTION
        .production
        #else
        nil
        #endif
    }
}

@MainActor
final class ProntoPushRegistration {
    private typealias LiveActivity = Activity<ProntoActivityAttributes>

    private struct UpdateToken {
        let attributes: ProntoActivityAttributes
        let token: String
    }

    private let environment: DeviceRegistration.Environment
    private let bundleID: String
    private let deviceID: String
    private let logger = Logger(subsystem: "app.pronto.client", category: "push-registration")
    private var startToken: String?
    private var updateTokens: [String: UpdateToken] = [:]
    private var activityObservers: [String: Task<Void, Never>] = [:]

    init(environment: DeviceRegistration.Environment, bundleID: String) {
        self.environment = environment
        self.bundleID = bundleID
        let defaults = UserDefaults.standard
        let key = "ProntoPushDeviceID"
        if let saved = defaults.string(forKey: key) {
            deviceID = saved
        } else {
            deviceID = UUID().uuidString.lowercased()
            defaults.set(deviceID, forKey: key)
        }
    }

    func run(services: ProntoAppServices) async {
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let starts = Task { await watchStartToken(signal) }
        let activities = Task { await watchActivities(signal) }
        let observation = Task {
            let inputs = Observations {
                let seed = services.verifiedSeedHost
                let connected = seed.flatMap { services.reachabilityByHost[$0.hostId]?.status } == .connected
                return (seed, connected, services.hosts, ProntoNotificationState.shared.alertToken)
            }
            for await _ in inputs { signal.yield() }
        }
        let center = NotificationCenter.default
        let foreground = center.addObserver(for: UIApplication.DidBecomeActiveMessage.self) { _ in
            signal.yield()
        }
        defer {
            center.removeObserver(foreground)
            observation.cancel()
            starts.cancel()
            activities.cancel()
            for observer in activityObservers.values { observer.cancel() }
        }
        await registerChanges(changes, signal: signal, services: services)
    }

    private func watchStartToken(_ signal: AsyncStream<Void>.Continuation) async {
        let updates = LiveActivity.pushToStartTokenUpdates
        if let current = LiveActivity.pushToStartToken {
            startToken = current.hexToken
            signal.yield()
        }
        for await token in updates {
            startToken = token.hexToken
            signal.yield()
        }
    }

    private func watchActivities(_ signal: AsyncStream<Void>.Continuation) async {
        let updates = LiveActivity.activityUpdates
        for activity in LiveActivity.activities { observe(activity, signal: signal) }
        for await activity in updates {
            guard !Task.isCancelled else { break }
            observe(activity, signal: signal)
        }
    }

    private func observe(_ activity: LiveActivity, signal: AsyncStream<Void>.Continuation) {
        let id = activity.id
        guard activityObservers[id] == nil else { return }
        activityObservers[id] = Task {
            defer { activityObservers[id] = nil }
            await watchActivity(activity, signal: signal)
        }
    }

    private func watchActivity(_ activity: LiveActivity, signal: AsyncStream<Void>.Continuation) async {
        func record(_ bytes: Data) {
            updateTokens[activity.id] = UpdateToken(attributes: activity.attributes, token: bytes.hexToken)
            signal.yield()
        }
        let lifecycle = activity.activityStateUpdates
        guard activity.activityState != .ended && activity.activityState != .dismissed else { return }
        let tokens = Task {
            let updates = activity.pushTokenUpdates
            if let current = activity.pushToken { record(current) }
            for await token in updates {
                guard !Task.isCancelled else { break }
                record(token)
            }
        }
        for await state in lifecycle where state == .ended || state == .dismissed { break }
        tokens.cancel()
        if updateTokens.removeValue(forKey: activity.id) != nil { signal.yield() }
    }

    private func registerChanges(
        _ changes: AsyncStream<Void>, signal: AsyncStream<Void>.Continuation, services: ProntoAppServices
    ) async {
        var lastSent: (VerifiedSeedHost, DeviceRegistration)?
        var lastAttempt: (VerifiedSeedHost, DeviceRegistration)?
        var wasConnected = false
        var retry: Task<Void, Never>?
        var retryAt: ContinuousClock.Instant?
        var delay = 2
        let clock = ContinuousClock()
        var alertRequest: Task<Void, Never>?
        defer {
            retry?.cancel()
            alertRequest?.cancel()
        }

        for await _ in changes {
            guard !Task.isCancelled else { break }
            guard let seed = services.verifiedSeedHost else {
                lastSent = nil
                lastAttempt = nil
                retry?.cancel()
                continue
            }
            if alertRequest == nil, UIApplication.shared.applicationState == .active {
                alertRequest = Task { await ProntoNotificationState.shared.requestRegistration() }
            }
            let connected = services.reachabilityByHost[seed.hostId]?.status == .connected
            defer { wasConnected = connected }
            guard let payload = payload(seed: seed, services: services) else { continue }
            if lastSent?.0 == seed, lastSent?.1 == payload { continue }
            if lastAttempt?.0 != seed || lastAttempt?.1 != payload || (connected && !wasConnected) {
                retry?.cancel()
                retryAt = nil
                delay = 2
            }
            if let retryAt, clock.now < retryAt { continue }
            lastAttempt = (seed, payload)
            lastSent = nil
            do {
                try await services.registerDevice(payload)
                lastSent = (seed, payload)
                retryAt = nil
            } catch {
                guard !Task.isCancelled else { break }
                // A request/error can contain token material. Log neither.
                logger.notice("Push registration failed; retry scheduled")
                let deadline = clock.now.advanced(by: .seconds(delay))
                retryAt = deadline
                delay = min(delay * 2, 30)
                retry = Task {
                    do { try await clock.sleep(until: deadline) } catch { return }
                    signal.yield()
                }
            }
        }
    }

    private func payload(seed: VerifiedSeedHost, services: ProntoAppServices) -> DeviceRegistration? {
        let alertToken = ProntoNotificationState.shared.alertToken
        let knownHosts = Set(services.hosts.map(\.hostId)).union([seed.hostId])
        var byTask: [String: String] = [:]
        // The wire format has one token per host/task. Prefer the system's current activity
        // order if it reports duplicates, rather than a random dictionary traversal.
        for activity in LiveActivity.activities {
            guard let update = updateTokens[activity.id], knownHosts.contains(update.attributes.hostId) else { continue }
            let key = "\(update.attributes.hostId)/\(update.attributes.taskId)"
            if byTask[key] == nil { byTask[key] = update.token }
        }
        guard alertToken != nil || startToken != nil || !byTask.isEmpty else { return nil }
        return DeviceRegistration(deviceId: deviceID, bundleId: bundleID, environment: environment,
                                  alertToken: alertToken, liveActivityStartToken: startToken,
                                  activityTokens: byTask.isEmpty ? nil : byTask)
    }
}

extension Data {
    var hexToken: String { map { String(format: "%02x", $0) }.joined() }
}
#endif
