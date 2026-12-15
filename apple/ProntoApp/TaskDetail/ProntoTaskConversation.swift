import Foundation
import ProntoModels
import ProntoState
import SwiftUI

struct ProntoTaskConversation: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let controller: ProntoTaskActionController
    let detail: TaskDetail
    let isInteractive: Bool

    @Environment(ProntoAppServices.self) private var services
    @State private var showsEarlierUpdates = false
    @State private var showsFullTranscript = false
    @State private var showsActivityTimeline = false
    @State private var expandedActivityIDs: Set<String> = []
    @State private var showsFullError = false

    private var hasReadyAiSummary: Bool {
        guard let summary = detail.sessionSummary else { return false }
        return summary.status == .ready && !summary.bullets.isEmpty
    }

    private var turnFailureText: String? {
        if let lastError = prontoDetailNonblank(detail.summary.lastError) {
            return lastError
        }
        if detail.summary.failed || detail.summary.status == .failed,
           let err = detail.timeline.last(where: { $0.kind == .error }).flatMap({ prontoDetailNonblank($0.text) }) {
            return err
        }
        return nil
    }

    private var failedToolStepCount: Int {
        detail.timeline.filter {
            ($0.kind == .tool && $0.status == "failed") || $0.kind == .error
        }.count
    }

    private var compactTimelineItems: [CompactTimelineItem] {
        Self.buildCompactTimeline(from: detail.timeline)
    }

    var body: some View {
        let userEntries = visibleUserEntries
        let assistantEntries = visibleAssistantEntries
        let initialBrief = userEntries.first
        let steeringComments = Array(userEntries.dropFirst())
        let latestAssistant = assistantEntries.last
        let earlierAssistants = assistantEntries.count > 1 ? Array(assistantEntries.dropLast()) : []
        let latestRecordedReply = latestAssistant.flatMap { prontoDetailNonblank($0.text) }
        let fallbackReply: String? = if let reply = prontoDetailNonblank(detail.lastReply), reply != latestRecordedReply {
            reply
        } else {
            nil
        }
        let hasTranscript = initialBrief != nil
            || prontoDetailNonblank(detail.firstPrompt) != nil
            || latestAssistant != nil
            || prontoDetailNonblank(detail.lastReply) != nil
            || !earlierAssistants.isEmpty
        let timelineItems = compactTimelineItems

        VStack(alignment: .leading, spacing: 14) {
            aiSummaryCard

            // Only show a prominent error banner when the turn itself failed — routine tool
            // retries (non-zero grep/tsc exit codes) stay tucked inside the compact timeline.
            if let failureText = turnFailureText {
                errorCard(
                    title: "Turn Failed",
                    text: failureText,
                    at: detail.activity.lastErrorAt ?? detail.activity.lastMessageAt
                )
            }

            if !unattachedToolImages.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ProntoDetailHeading(title: "Screenshots & Images", icon: "photo.on.rectangle")
                    ProntoTaskMediaGallery(
                        images: unattachedToolImages,
                        hostId: detail.hostId,
                        taskId: detail.id,
                        isInteractive: isInteractive
                    )
                }
                .prontoDetailSurface()
                .accessibilityIdentifier("pronto.detail.toolScreenshots")
            }

            ProntoTaskWorkSummary(state: state, work: detail.workSummary, isInteractive: isInteractive)

            if !timelineItems.isEmpty {
                activityTimelineCard(timelineItems)
            }

            if !steeringComments.isEmpty || isInteractive {
                steeringCommentsCard(steeringComments)
            }

            if hasTranscript {
                transcriptDisclosure(
                    initialBrief: initialBrief,
                    latestAssistant: latestAssistant,
                    fallbackReply: fallbackReply,
                    earlierAssistants: earlierAssistants
                )
            }
        }
    }

    private var aiSummaryCard: some View {
        let summary = detail.sessionSummary
        let canRefresh = isInteractive

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProntoDetailHeading(title: "AI Summary", icon: "sparkles")
                if let badge = summarySourceLabel(summary) {
                    Text(verbatim: badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RelayColors.surfaceSunken, in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if canRefresh {
                    Button {
                        state.regenerateSummary(services: services)
                    } label: {
                        if state.isSummarizing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RelayColors.inkSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
                    .disabled(state.isSummarizing)
                    .accessibilityLabel("Refresh AI summary")
                    .accessibilityIdentifier("pronto.detail.refreshSummary")
                }
            }

            if let summary, summary.status == .ready, !summary.bullets.isEmpty {
                if let headline = prontoDetailNonblank(summary.headline) {
                    Text(verbatim: headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pronto.detail.summaryHeadline")
                }

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(summary.bullets.enumerated()), id: \.offset) { _, bullet in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                                .font(.callout.weight(.bold))
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            Group {
                                if isInteractive {
                                    Text(verbatim: bullet).textSelection(.enabled)
                                } else {
                                    Text(verbatim: bullet)
                                }
                            }
                            .font(.callout)
                            .foregroundStyle(RelayColors.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityIdentifier("pronto.detail.summaryBullets")

                if let nextStep = prontoDetailNonblank(summary.nextStep) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text(verbatim: nextStep)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(RelayColors.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("pronto.detail.summaryNextStep")
                }
            } else {
                glanceableFallbackBody(summary: summary, canRefresh: canRefresh)
            }
        }
        .prontoDetailSurface()
        .accessibilityIdentifier("pronto.detail.aiSummary")
    }

    @ViewBuilder
    private func glanceableFallbackBody(summary: SessionSummary?, canRefresh: Bool) -> some View {
        let latestOutput = prontoDetailNonblank(visibleAssistantEntries.last?.text)
            ?? prontoDetailNonblank(detail.lastReply)
        let brief = prontoDetailNonblank(visibleUserEntries.first?.text)
            ?? prontoDetailNonblank(detail.firstPrompt)

        VStack(alignment: .leading, spacing: 10) {
            if state.isSummarizing || summary?.status == .pending {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Generating AI summary…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RelayColors.inkSecondary)
                }
            }

            if let latestOutput {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Latest update")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                    Text(verbatim: Self.singleParagraphPreview(latestOutput, limit: 220))
                        .font(.callout)
                        .foregroundStyle(RelayColors.inkPrimary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let brief {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Goal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                    Text(verbatim: Self.singleParagraphPreview(brief, limit: 180))
                        .font(.callout)
                        .foregroundStyle(RelayColors.inkPrimary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if !state.isSummarizing && summary?.status != .pending {
                Text("Waiting for the first agent update.")
                    .font(.callout)
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            glanceMetricsStrip

            if let error = prontoDetailNonblank(state.summaryError ?? summary?.error),
               !state.isSummarizing, summary?.status != .pending {
                HStack(spacing: 8) {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(RelayColors.inkSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if canRefresh {
                        Button("Retry") {
                            state.regenerateSummary(services: services)
                        }
                        .buttonStyle(RelaySecondaryButtonStyle(compact: true))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var glanceMetricsStrip: some View {
        let steps = detail.workSummary.stepCount
        let files = max(detail.workSummary.editedFileCount, detail.workSummary.files.count)
        let retries = failedToolStepCount
        if steps > 0 || files > 0 || retries > 0 {
            HStack(spacing: 6) {
                if steps > 0 {
                    glanceChip("^[\(steps) step](inflect: true)", icon: "bolt.horizontal")
                }
                if files > 0 {
                    glanceChip("^[\(files) file](inflect: true)", icon: "doc.on.doc")
                }
                if retries > 0 {
                    glanceChip("^[\(retries) retry](inflect: true)", icon: "arrow.triangle.2.circlepath")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func glanceChip(_ title: LocalizedStringKey, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption2.weight(.medium).monospacedDigit())
            .foregroundStyle(RelayColors.inkSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RelayColors.surfaceSunken, in: Capsule())
            .lineLimit(1)
    }

    private func summarySourceLabel(_ summary: SessionSummary?) -> String? {
        guard let summary, summary.status == .ready else { return nil }
        switch summary.source {
        case .localModel:
            if summary.provider == "apple-fm" {
                return "Apple Intelligence"
            }
            if let model = prontoDetailNonblank(summary.model) {
                return "Local · \(shortModelName(model))"
            }
            return "Local AI"
        case .runningAgent:
            if let provider = prontoDetailNonblank(summary.provider) {
                return "Agent · \(provider)"
            }
            return "Agent"
        case .fallback:
            return "Quick Summary"
        case nil:
            return nil
        }
    }

    private func shortModelName(_ model: String) -> String {
        let leaf = model.split(separator: "/").last.map(String.init) ?? model
        if leaf.count <= 22 { return leaf }
        return "\(leaf.prefix(20))…"
    }

    private func transcriptDisclosure(
        initialBrief: TimelineEntry?,
        latestAssistant: TimelineEntry?,
        fallbackReply: String?,
        earlierAssistants: [TimelineEntry]
    ) -> some View {
        let expanded = showsFullTranscript || (!hasReadyAiSummary && !state.isSummarizing && detail.sessionSummary == nil)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                    showsFullTranscript.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Label("Full Prompt & Output", systemImage: "text.bubble")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("pronto.detail.fullTranscriptToggle")

            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    if let initialBrief {
                        briefCard(
                            text: prontoDetailNonblank(initialBrief.text),
                            at: initialBrief.at,
                            images: initialBrief.images ?? []
                        )
                    } else if let prompt = prontoDetailNonblank(detail.firstPrompt) {
                        briefCard(text: prompt, at: nil, images: [])
                    }

                    if let latestAssistant {
                        assistantCard(latestAssistant, title: "Latest Output", isLatest: true)
                    } else {
                        latestOutputCard(
                            reply: fallbackReply ?? prontoDetailNonblank(detail.lastReply),
                            at: detail.activity.lastMessageAt
                        )
                    }

                    if latestAssistant != nil, let fallbackReply {
                        latestOutputCard(reply: fallbackReply, at: detail.activity.lastMessageAt)
                    }

                    if !earlierAssistants.isEmpty {
                        earlierUpdatesDisclosure(earlierAssistants)
                    }
                }
            }
        }
        .prontoDetailSurface()
    }

    private var visibleUserEntries: [TimelineEntry] {
        detail.timeline.filter {
            $0.kind == .user && (prontoDetailNonblank($0.text) != nil || !($0.images?.isEmpty ?? true))
        }
    }

    private var visibleAssistantEntries: [TimelineEntry] {
        detail.timeline.filter {
            $0.kind == .assistant && (prontoDetailNonblank($0.text) != nil || !($0.images?.isEmpty ?? true))
        }
    }

    private var unattachedToolImages: [TimelineImage] {
        var seen = Set((visibleUserEntries + visibleAssistantEntries).flatMap { $0.images ?? [] }.map(\.id))
        var images: [TimelineImage] = []
        for entry in detail.timeline where entry.kind == .tool || entry.kind == .plan || entry.kind == .checklist {
            for image in entry.images ?? [] where seen.insert(image.id).inserted {
                images.append(image)
            }
        }
        return images
    }

    private func briefCard(text: String?, at date: Date?, images: [TimelineImage]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProntoDetailHeading(title: "Task Brief", icon: "doc.text")
                Spacer(minLength: 4)
                if let date {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                if isInteractive, let text {
                    ProntoDetailCopyButton(title: "Copy brief", value: text)
                }
            }
            if let text {
                ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
            }
            if !images.isEmpty {
                ProntoTaskMediaGallery(
                    images: images,
                    hostId: detail.hostId,
                    taskId: detail.id,
                    isInteractive: isInteractive
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func assistantCard(_ entry: TimelineEntry, title: LocalizedStringKey, isLatest: Bool) -> some View {
        let text = prontoDetailNonblank(entry.text)
        let images = entry.images ?? []

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProntoDetailHeading(title: title, icon: "text.alignleft")
                Spacer(minLength: 4)
                Text(entry.at, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(RelayColors.inkSecondary)
                if isInteractive, let text {
                    ProntoDetailCopyButton(
                        title: isLatest ? "Copy latest reply" : "Copy output",
                        value: text
                    )
                }
            }
            if let text {
                let markdown = ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
                if isLatest {
                    markdown.accessibilityIdentifier("pronto.detail.latestReply")
                } else {
                    markdown
                }
            }
            if !images.isEmpty {
                ProntoTaskMediaGallery(
                    images: images,
                    hostId: detail.hostId,
                    taskId: detail.id,
                    isInteractive: isInteractive
                )
            }
        }
        .prontoDetailSurface()
    }

    private func errorCard(title: String, text: String, at: Date?) -> some View {
        let dark = colorScheme == .dark
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(title, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RelayColors.danger)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let at {
                    Text(at, format: .dateTime.hour().minute())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                }
            }
            if !text.isEmpty {
                compactedErrorText(text)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RelayColors.danger.opacity(dark ? 0.14 : 0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(RelayColors.danger.opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    /// Long error dumps (npm/tsc output) render only their first lines by default.
    private static let errorPreviewLineLimit = 6

    @ViewBuilder
    private func compactedErrorText(_ text: String) -> some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.count > Self.errorPreviewLineLimit {
            VStack(alignment: .leading, spacing: 6) {
                ProntoDetailMarkdown(
                    source: showsFullError ? text : lines.prefix(Self.errorPreviewLineLimit).joined(separator: "\n"),
                    isSelectable: isInteractive
                )
                Button {
                    withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                        showsFullError.toggle()
                    }
                } label: {
                    Label(
                        showsFullError
                            ? "Hide full error"
                            : "Show full error (\(lines.count - Self.errorPreviewLineLimit) more lines)",
                        systemImage: showsFullError ? "chevron.up" : "chevron.down"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pronto.detail.showFullError")
            }
        } else {
            ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
        }
    }

    private struct CompactTimelineItem: Identifiable {
        enum Tone { case user, assistant, tool, retry }
        let id: String
        let at: Date
        let tone: Tone
        let title: String
        let detailText: String?
        let count: Int
    }

    private func activityTimelineCard(_ items: [CompactTimelineItem]) -> some View {
        let retryCount = failedToolStepCount
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                    showsActivityTimeline.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Label("Activity", systemImage: "list.bullet.indent")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                    Text("\(items.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RelayColors.surfaceSunken, in: Capsule())
                    if retryCount > 0 {
                        Text("^[\(retryCount) retry](inflect: true)")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(RelayColors.waiting)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(RelayColors.waiting.opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    Text(showsActivityTimeline ? "Compact" : "Expand")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RelayColors.inkSecondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .rotationEffect(.degrees(showsActivityTimeline ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 40)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsActivityTimeline ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("pronto.detail.activityTimelineToggle")

            if showsActivityTimeline {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        compactTimelineRow(item, isLast: index == items.count - 1)
                    }
                }
            }
        }
        .prontoDetailSurface()
    }

    private func compactTimelineRow(_ item: CompactTimelineItem, isLast: Bool) -> some View {
        let isExpanded = expandedActivityIDs.contains(item.id)
        let hasDetails = item.detailText != nil
        let dotColor: Color = switch item.tone {
        case .user: .accentColor
        case .assistant: RelayColors.review
        case .tool: RelayColors.inkSecondary.opacity(0.55)
        case .retry: RelayColors.waiting
        }

        return HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)
                if !isLast {
                    Rectangle()
                        .fill(RelayColors.hairline)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 3)
                }
            }
            .frame(width: 10)

            VStack(alignment: .leading, spacing: 4) {
                Button {
                    guard hasDetails else { return }
                    withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                        if isExpanded { expandedActivityIDs.remove(item.id) }
                        else { expandedActivityIDs.insert(item.id) }
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: item.title)
                            .font(item.tone == .tool || item.tone == .retry ? .footnote.weight(.medium) : .footnote.weight(.semibold))
                            .foregroundStyle(item.tone == .retry ? RelayColors.waiting : RelayColors.inkPrimary)
                            .lineLimit(isExpanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Text(item.at, format: .dateTime.hour().minute())
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(RelayColors.inkSecondary)
                        if hasDetails {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RelayColors.inkSecondary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!hasDetails)

                if isExpanded, let detailText = item.detailText {
                    Text(verbatim: detailText)
                        .font(.caption.monospaced())
                        .foregroundStyle(RelayColors.inkSecondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.bottom, isLast ? 2 : 10)
        }
    }

    private static func singleParagraphPreview(_ text: String, limit: Int) -> String {
        let collapsed = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        return "\(collapsed.prefix(limit - 1).trimmingCharacters(in: .whitespaces))…"
    }

    private static func buildCompactTimeline(from entries: [TimelineEntry]) -> [CompactTimelineItem] {
        var result: [CompactTimelineItem] = []
        var pendingTools: [TimelineEntry] = []

        func flushTools() {
            guard !pendingTools.isEmpty else { return }
            let last = pendingTools.last!
            let names = pendingTools.compactMap { entry -> String? in
                guard let raw = prontoDetailNonblank(entry.title) else { return nil }
                return raw.split(separator: " ", maxSplits: 1).first.map(String.init)
            }
            let uniqueNames = Array(NSOrderedSet(array: names).compactMap { $0 as? String }.prefix(3))
            let summary: String = if pendingTools.count == 1, let title = prontoDetailNonblank(last.title) {
                title
            } else if !uniqueNames.isEmpty {
                "\(pendingTools.count) tool steps · \(uniqueNames.joined(separator: ", "))"
            } else {
                "\(pendingTools.count) tool steps"
            }
            let details = pendingTools.count > 1
                ? pendingTools.compactMap { prontoDetailNonblank($0.title) }.joined(separator: "\n")
                : prontoDetailNonblank(last.text)
            result.append(CompactTimelineItem(
                id: "tools-\(last.id)",
                at: last.at,
                tone: .tool,
                title: summary,
                detailText: details,
                count: pendingTools.count
            ))
            pendingTools.removeAll()
        }

        for entry in entries.suffix(40) {
            switch entry.kind {
            case .tool:
                if entry.status == "failed" {
                    flushTools()
                    let label = prontoDetailNonblank(entry.title) ?? "Tool retry"
                    let firstLine = prontoDetailNonblank(entry.text)?.split(separator: "\n").first.map(String.init)
                    let title = firstLine.map { "\(label) · \(singleParagraphPreview($0, limit: 64))" } ?? label
                    result.append(CompactTimelineItem(
                        id: entry.id,
                        at: entry.at,
                        tone: .retry,
                        title: title,
                        detailText: prontoDetailNonblank(entry.text),
                        count: 1
                    ))
                } else {
                    pendingTools.append(entry)
                }
            case .error:
                flushTools()
                let firstLine = prontoDetailNonblank(entry.text)?.split(separator: "\n").first.map(String.init) ?? "Step error"
                result.append(CompactTimelineItem(
                    id: entry.id,
                    at: entry.at,
                    tone: .retry,
                    title: singleParagraphPreview(firstLine, limit: 80),
                    detailText: prontoDetailNonblank(entry.text),
                    count: 1
                ))
            case .user:
                flushTools()
                if let text = prontoDetailNonblank(entry.text) {
                    result.append(CompactTimelineItem(
                        id: entry.id,
                        at: entry.at,
                        tone: .user,
                        title: "You · \(singleParagraphPreview(text, limit: 90))",
                        detailText: text.count > 90 ? text : nil,
                        count: 1
                    ))
                }
            case .assistant:
                flushTools()
                if let text = prontoDetailNonblank(entry.text) {
                    result.append(CompactTimelineItem(
                        id: entry.id,
                        at: entry.at,
                        tone: .assistant,
                        title: singleParagraphPreview(text, limit: 110),
                        detailText: text.count > 110 ? text : nil,
                        count: 1
                    ))
                }
            case .plan, .checklist:
                flushTools()
                if let text = prontoDetailNonblank(entry.title ?? entry.text) {
                    result.append(CompactTimelineItem(
                        id: entry.id,
                        at: entry.at,
                        tone: .tool,
                        title: singleParagraphPreview(text, limit: 90),
                        detailText: prontoDetailNonblank(entry.text),
                        count: 1
                    ))
                }
            }
        }
        flushTools()
        return result.reversed()
    }
    private func earlierUpdatesDisclosure(_ entries: [TimelineEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                    showsEarlierUpdates.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                        .font(.caption.weight(.semibold))
                    Text(showsEarlierUpdates ? "Hide earlier updates" : "Earlier updates (\(entries.count))")
                        .font(.caption.weight(.semibold))
                    Image(systemName: showsEarlierUpdates ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(RelayColors.inkSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RelayColors.surfaceSunken, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(RelayColors.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pronto.detail.earlierUpdatesToggle")

            if showsEarlierUpdates {
                ForEach(entries) { entry in
                    assistantCard(entry, title: "Earlier Update", isLatest: false)
                }
            }
        }
    }

    private func steeringCommentsCard(_ comments: [TimelineEntry]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProntoDetailHeading(title: "Steering Comments", icon: "bubble.left.and.text.bubble.right")
                if !comments.isEmpty {
                    Text("\(comments.count)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RelayColors.surfaceSunken, in: Capsule())
                }
                Spacer(minLength: 4)
            }

            if !comments.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                        if index > 0 {
                            Divider().overlay(RelayColors.hairline)
                        }
                        steeringCommentRow(comment)
                    }
                }
            }

            if isInteractive {
                if !comments.isEmpty {
                    Divider().overlay(RelayColors.hairline)
                }
                ProntoTaskComposer(state: state, context: context, controller: controller)
            }
        }
        .prontoDetailSurface()
        .accessibilityIdentifier("pronto.detail.steeringComments")
    }

    private func steeringCommentRow(_ comment: TimelineEntry) -> some View {
        let text = prontoDetailNonblank(comment.text)
        let images = comment.images ?? []

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("You", systemImage: "person.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                Text(comment.at, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(RelayColors.inkSecondary)
                Spacer(minLength: 4)
                if isInteractive, let text {
                    ProntoDetailCopyButton(title: "Copy comment", value: text)
                }
            }

            if let text {
                ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
            }

            if !images.isEmpty {
                ProntoTaskMediaGallery(
                    images: images,
                    hostId: detail.hostId,
                    taskId: detail.id,
                    isInteractive: isInteractive
                )
            }
        }
    }

    private func latestOutputCard(reply: String?, at date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProntoDetailHeading(title: "Latest Output", icon: "text.alignleft")
                Spacer(minLength: 4)
                if let date {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                if isInteractive, let reply {
                    ProntoDetailCopyButton(title: "Copy latest reply", value: reply)
                }
            }
            if let reply {
                ProntoDetailMarkdown(source: reply, isSelectable: isInteractive)
                    .accessibilityIdentifier("pronto.detail.latestReply")
            } else {
                Text("No output recorded yet.")
                    .font(.callout)
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .prontoDetailSurface()
    }
}

struct ProntoTaskWorkSummary: View {
    @Bindable var state: ProntoTaskDetailState
    let work: WorkSummary
    let isInteractive: Bool

    var body: some View {
        if work.editedFileCount > 0 || !work.files.isEmpty {
            let count = max(work.editedFileCount, work.files.count)
            let editedLabel = LocalizedStringKey("^[\(count) file](inflect: true) edited")
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 3) {
                    if work.files.isEmpty || !isInteractive {
                        ProntoDetailHeading(title: editedLabel, icon: "doc.on.doc")
                    } else {
                        detailDisclosure(editedLabel, icon: "doc.on.doc", isExpanded: $state.showsChangedFiles)
                    }
                    if work.linesAdded > 0 || work.linesRemoved > 0 {
                        ProntoDetailLineCounts(added: work.linesAdded, removed: work.linesRemoved)
                    }
                }
                if state.showsChangedFiles && !work.files.isEmpty {
                    Divider()
                        .overlay(RelayColors.hairline)
                    ProntoTaskChangedFiles(files: work.files)
                }
            }
            .prontoDetailSurface()
        }
    }
}

struct ProntoTaskFiles: View {
    let detail: TaskDetail
    let hostName: String
    let isInteractive: Bool

    var body: some View {
        let images = allTimelineImages
        VStack(alignment: .leading, spacing: 14) {
            if !images.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ProntoDetailHeading(title: "Produced Images", icon: "photo.on.rectangle")
                    ProntoTaskMediaGallery(
                        images: images,
                        hostId: detail.hostId,
                        taskId: detail.id,
                        isInteractive: isInteractive
                    )
                }
                .prontoDetailSurface()
            }

            VStack(alignment: .leading, spacing: 8) {
                ProntoDetailHeading(title: "Changed Files", icon: "doc.on.doc")
                Text("Recorded on \(hostName). Local file contents aren’t available here.")
                    .font(.footnote)
                    .foregroundStyle(RelayColors.inkSecondary)
                if !detail.workSummary.files.isEmpty {
                    ProntoTaskChangedFiles(files: detail.workSummary.files)
                }
            }
            .prontoDetailSurface()

            ForEach(detail.timeline) { entry in
                if let diff = prontoDetailNonblank(entry.diff) {
                    VStack(alignment: .leading, spacing: 10) {
                        ProntoDetailHeading(title: "Recorded Diff", icon: "plus.forwardslash.minus")
                        if let title = prontoDetailNonblank(entry.title) {
                            Text(verbatim: title)
                                .font(.footnote)
                                .foregroundStyle(RelayColors.inkSecondary)
                        }
                        ProntoDetailCode(source: diff, isDiff: true, isSelectable: isInteractive)
                    }
                    .prontoDetailSurface()
                }
            }
        }
    }

    private var allTimelineImages: [TimelineImage] {
        var seen = Set<String>()
        var result: [TimelineImage] = []
        for entry in detail.timeline {
            for image in entry.images ?? [] where seen.insert(image.id).inserted {
                result.append(image)
            }
        }
        return result
    }
}

private struct ProntoTaskChangedFiles: View {
    let files: [WorkSummary.FileChange]

    var body: some View {
        ForEach(files) { file in
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    path(file.path).fixedSize()
                    Spacer(minLength: 0)
                    ProntoDetailLineCounts(added: file.linesAdded, removed: file.linesRemoved)
                }
                VStack(alignment: .leading, spacing: 4) {
                    path(file.path)
                    ProntoDetailLineCounts(added: file.linesAdded, removed: file.linesRemoved)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private func path(_ path: String) -> some View {
        Label(path, systemImage: "doc.text")
            .font(.footnote.monospaced())
            .foregroundStyle(RelayColors.inkPrimary)
    }
}

private struct ProntoDetailLineCounts: View {
    @Environment(\.colorScheme) private var colorScheme
    let added: Int
    let removed: Int

    var body: some View {
        let palette = ProntoDetailPalette(colorScheme)
        HStack(spacing: 8) {
            Text("+\(added)").foregroundStyle(palette.added)
            Text("−\(removed)").foregroundStyle(palette.destructive)
        }
        .font(.caption.monospacedDigit().weight(.medium))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) lines added, \(removed) lines removed")
    }
}

func detailDisclosure(_ title: LocalizedStringKey, icon: String, isExpanded: Binding<Bool>) -> some View {
    DetailDisclosureButton(title: title, icon: icon, isExpanded: isExpanded)
}

private struct DetailDisclosureButton: View {
    let title: LocalizedStringKey
    let icon: String
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                isExpanded.toggle()
            }
        } label: {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

struct ProntoDetailMarkdown: View {
    let source: String
    let isSelectable: Bool

    private struct Block: Identifiable {
        let id: Int
        let heading: Bool
        let code: Bool
        let prefix: String?
        var text: AttributedString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(blocks) { block in
                if block.code {
                    ProntoDetailCode(source: String(block.text.characters), isSelectable: isSelectable)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let prefix = block.prefix {
                            Text(verbatim: prefix).foregroundStyle(RelayColors.inkSecondary)
                        }
                        if isSelectable { paragraph(block).textSelection(.enabled) }
                        else { paragraph(block) }
                    }
                }
            }
        }
        .font(.callout)
        .foregroundStyle(RelayColors.inkPrimary)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
    }

    private func paragraph(_ block: Block) -> some View {
        Text(block.text)
            .fontWeight(block.heading ? .semibold : nil)
            .accessibilityAddTraits(block.heading ? .isHeader : [])
    }

    private var blocks: [Block] {
        guard let parsed = try? AttributedString(markdown: source), !parsed.characters.isEmpty else {
            return [Block(id: 0, heading: false, code: false, prefix: nil, text: AttributedString(source))]
        }
        var blocks: [Block] = []
        for run in parsed.runs {
            // Preserve only visible text and inline emphasis. URL, image and custom
            // attributes never reach SwiftUI, including those from private host URLs.
            var safe = AttributedString(String(parsed[run.range].characters))
            safe.inlinePresentationIntent = run.inlinePresentationIntent
            let components = run.presentationIntent?.components ?? []
            let id = components.first?.identity ?? 0
            if let last = blocks.indices.last, blocks[last].id == id {
                blocks[last].text.append(safe)
                continue
            }
            let heading = components.contains { if case .header = $0.kind { true } else { false } }
            let code = components.contains { if case .codeBlock = $0.kind { true } else { false } }
            let ordered = components.contains { if case .orderedList = $0.kind { true } else { false } }
            let prefix: String? = components.lazy.compactMap { component in
                switch component.kind {
                case .listItem(let ordinal): ordered ? "\(ordinal)." : "•"
                case .blockQuote: "│"
                default: nil
                }
            }.first
            blocks.append(Block(id: id, heading: heading, code: code, prefix: prefix, text: safe))
        }
        return blocks
    }
}

struct ProntoDetailCode: View {
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .footnote) private var lineHeight: CGFloat = 21
    let source: String
    var isDiff = false
    var isSelectable = false

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Group {
                if isSelectable { text.textSelection(.enabled) }
                else { text }
            }
            .font(.footnote.monospaced())
            .foregroundStyle(RelayColors.inkPrimary)
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: min(228, lineHeight * CGFloat(source.split(separator: "\n", omittingEmptySubsequences: false).count) + 22))
        .scrollBounceBehavior(.basedOnSize)
        .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var text: Text {
        guard isDiff else { return Text(verbatim: source) }
        let palette = ProntoDetailPalette(colorScheme)
        var result = AttributedString()
        for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            var segment = AttributedString(String(line))
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") || line.hasPrefix("diff ") {
                segment.foregroundColor = RelayColors.inkSecondary
            } else if line.first == "+" {
                segment.foregroundColor = palette.added
            } else if line.first == "-" {
                segment.foregroundColor = palette.destructive
            }
            result.append(segment)
        }
        return Text(result)
    }
}
