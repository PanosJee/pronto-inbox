import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Presentation surface requested from the T10 detail seam across adaptive poses.
public enum ProntoTaskDetailPresentation: Equatable, Sendable {
    /// Standard full detail column (`NavigationSplitView` detail, iPhone push, or Duo vertical book split).
    case full
    /// Upper viewing pane in a horizontally folded Duo pose (seated / standing).
    case foldedPrimary
    /// Lower touch-control pane in a horizontally folded Duo pose (attention actions + composer).
    case foldedSecondary
}

/// App-level actions surfaced in the primary detail toolbar on wide/unfolded layouts.
@MainActor
public struct ProntoAppToolbarActions {
    public let onNewTask: @MainActor () -> Void
    public let onSearch: @MainActor () -> Void
    public let onShowHosts: @MainActor () -> Void

    public init(
        onNewTask: @escaping @MainActor () -> Void,
        onSearch: @escaping @MainActor () -> Void,
        onShowHosts: @escaping @MainActor () -> Void
    ) {
        self.onNewTask = onNewTask
        self.onSearch = onSearch
        self.onShowHosts = onShowHosts
    }
}

/// Typed context handed from T9 `ProntoAdaptiveShell` into the T10 selected-task detail seam.
@MainActor
public struct ProntoTaskSelectionContext {
    public let taskKey: ProntoTaskKey
    public let summary: TaskSummary?
    public let host: Host?
    public let reachability: HostReachabilityPresentation?
    public let feedGeneratedAt: Date?
    public let pendingPermission: PendingPermission?
    public let presentation: ProntoTaskDetailPresentation
    public let appToolbarActions: ProntoAppToolbarActions?
    public let onSelectTask: @MainActor (ProntoTaskKey) -> Void
    public let onClearSelection: @MainActor () -> Void
    public let onInspectHost: @MainActor (String) -> Void

    public var hostName: String {
        host?.hostname ?? taskKey.hostId
    }

    public var isHostOffline: Bool {
        guard let status = reachability?.status else { return true }
        return status == .offline || status == .tailscaleOff
    }

    public init(
        taskKey: ProntoTaskKey,
        summary: TaskSummary?,
        host: Host?,
        reachability: HostReachabilityPresentation?,
        feedGeneratedAt: Date?,
        pendingPermission: PendingPermission?,
        presentation: ProntoTaskDetailPresentation,
        appToolbarActions: ProntoAppToolbarActions? = nil,
        onSelectTask: @escaping @MainActor (ProntoTaskKey) -> Void,
        onClearSelection: @escaping @MainActor () -> Void,
        onInspectHost: @escaping @MainActor (String) -> Void
    ) {
        self.taskKey = taskKey
        self.summary = summary
        self.host = host
        self.reachability = reachability
        self.feedGeneratedAt = feedGeneratedAt
        self.pendingPermission = pendingPermission
        self.presentation = presentation
        self.appToolbarActions = appToolbarActions
        self.onSelectTask = onSelectTask
        self.onClearSelection = onClearSelection
        self.onInspectHost = onInspectHost
    }
}

/// SwiftUI composition seam allowing T10 (`TaskDetail/`) to plug full unfolded task details,
/// folded upper reading view, and folded lower attention+composer controls into `ProntoAdaptiveShell`
/// without altering Duo layout or feed state ownership.
@MainActor
public protocol ProntoTaskDetailProvider {
    associatedtype FullDetailView: View
    associatedtype FoldedPrimaryView: View
    associatedtype FoldedSecondaryView: View

    @ViewBuilder
    func makeFullDetail(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> FullDetailView

    @ViewBuilder
    func makeFoldedPrimaryDetail(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> FoldedPrimaryView

    @ViewBuilder
    func makeFoldedSecondaryControls(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> FoldedSecondaryView
}
