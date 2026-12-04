import Foundation

/// Dedicated platform-services lifecycle extension point for downstream tasks.
///
/// T6 owns wiring `#if os(iOS)` `Activity<ProntoActivityAttributes>.pushToStartTokenUpdates`
/// and `pushTokenUpdates` registration here without editing `PaseoProntoApp.swift` or
/// `ProntoAppServices.swift`.
extension ProntoAppServices {
    func runPlatformServices() async {
        // Platform-specific observers (e.g. iOS ActivityKit token streams in T6) attach here.
    }
}
