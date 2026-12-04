#if os(iOS) && !targetEnvironment(macCatalyst)
import AppIntents
import Foundation
import ProntoIntents
import ProntoModels
import SwiftUI
import WidgetKit

struct ProntoActivityDetail: View {
    enum Surface: Equatable {
        case banner, standBy, expandedIsland
    }

    let activity: ProntoActivityPresentation
    let surface: Surface

    var body: some View {
        VStack(alignment: .leading, spacing: surface == .standBy ? 10 : 6) {
            header
            VStack(alignment: .leading, spacing: 2) {
                status
                if let feedback = activity.state.intentFeedback {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .invalidatableContent()
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                origin
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()

                Group {
                    if let title = activity.state.title {
                        Text(title).privacySensitive()
                    } else {
                        Text("Paseo task")
                    }
                }
                .font(surface == .standBy ? .title3.weight(.semibold) : .headline)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if surface != .expandedIsland, let since = activity.runningSince {
                ProntoActivityClock(since: since)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if let ratio = activity.contextUsed {
                contextRing(ratio)
            }
        }
    }

    private var origin: some View {
        HStack(spacing: 5) {
            Image(systemName: "server.rack")
                .accessibilityHidden(true)
            Text(activity.state.hostName)
            if let project = activity.state.projectName {
                Text("·").accessibilityHidden(true)
                Text(project)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        if activity.phase == .offline {
            Label {
                if let lastSeen = activity.lastSeen {
                    Text("Host unreachable · last seen \(lastSeen, style: .relative) ago")
                } else {
                    Text(activity.status)
                }
            } icon: {
                Image(systemName: activity.symbol).foregroundStyle(activity.tint)
            }
            .font(.footnote.weight(.semibold))
            .lineLimit(2)
        } else if let permission = activity.permission {
            permissionSummary(permission.kind)
                .font(.footnote.weight(.semibold))
        } else if surface != .expandedIsland {
            HStack(spacing: 6) {
                Circle()
                    .fill(activity.tint)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(activity.status)
            }
            .font(.footnote.weight(.semibold))
        }
    }

    private func permissionSummary(_ kind: PermissionKind) -> some View {
        let (title, symbol): (LocalizedStringKey, String) = switch kind {
        case .command: ("Run a command", "terminal")
        case .diff: ("Apply code changes", "doc.badge.plus")
        case .question: ("Answer required", "questionmark.bubble")
        case .other: ("Permission request", "hand.raised")
        }
        return Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.orange)
        }
    }

    private func contextRing(_ ratio: Double) -> some View {
        Gauge(value: ratio) {
            Text("Context used")
        } currentValueLabel: {
            Text(ratio, format: .percent.precision(.fractionLength(0)))
                .font(.caption2.weight(.semibold).monospacedDigit())
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(ratio > 0.8 ? .orange : .blue)
    }

    @ViewBuilder
    private var actions: some View {
        if activity.phase == .offline {
            Button(intent: RefreshFleetIntent(hostId: activity.attributes.hostId)) {
                Label("Retry", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityHint("Checks for a connection and refreshes the task status.")
        } else if let permission = activity.permission, permission.kind != .question {
            HStack(spacing: 8) {
                Button(intent: DenyPermissionIntent(hostId: activity.attributes.hostId,
                                                    taskId: activity.attributes.taskId, permissionId: permission.id)) {
                    Text("Deny").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Rejects this permission request.")

                Button(intent: ApprovePermissionIntent(hostId: activity.attributes.hostId,
                                                       taskId: activity.attributes.taskId, permissionId: permission.id)) {
                    Text("Approve").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .accessibilityHint("Allows this permission request.")
            }
            .buttonBorderShape(.capsule)
        } else if activity.phase == .waitingPermission, let destination = activity.destination {
            Link(destination: destination) {
                Label(activity.permission?.kind == .question ? "Answer in Pronto" : "Review in Pronto",
                      systemImage: "arrow.up.forward")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
    }
}

struct ProntoActivityClock: View {
    let since: Date

    var body: some View {
        Text(timerInterval: min(since, .now)...Date.distantFuture, countsDown: false)
            .monospacedDigit()
            .accessibilityHint("Time since the turn started.")
            .fixedSize(horizontal: true, vertical: false)
    }
}
#endif
