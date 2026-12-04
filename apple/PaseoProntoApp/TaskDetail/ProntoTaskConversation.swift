import Foundation
import ProntoModels
import SwiftUI

struct ProntoTaskConversation: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var state: ProntoTaskDetailState
    let detail: TaskDetail
    let isInteractive: Bool

    var body: some View {
        let outputs = outputEntries
        let latestAssistantID = outputs.last(where: { $0.kind == .assistant })?.id
        let latestRecordedReply = outputs.last(where: { $0.kind == .assistant }).flatMap { prontoDetailNonblank($0.text) }
        let trailingReply: String? = if let reply = prontoDetailNonblank(detail.lastReply), reply != latestRecordedReply {
            reply
        } else {
            nil
        }

        VStack(alignment: .leading, spacing: 14) {
            if !outputs.isEmpty {
                ForEach(outputs) { entry in
                    outputEntryCard(entry, isLatestAssistant: entry.id == latestAssistantID)
                }
                if let trailingReply {
                    latestOutputCard(reply: trailingReply, at: detail.activity.lastMessageAt)
                }
            } else {
                if let prompt = prontoDetailNonblank(detail.firstPrompt) {
                    promptBubble(text: prompt, at: nil)
                }
                latestOutputCard(reply: prontoDetailNonblank(detail.lastReply), at: detail.activity.lastMessageAt)
            }

            ProntoTaskWorkSummary(state: state, work: detail.workSummary, isInteractive: isInteractive)
        }
    }

    private var outputEntries: [TimelineEntry] {
        detail.timeline.filter { entry in
            guard prontoDetailNonblank(entry.text) != nil else { return false }
            switch entry.kind {
            case .user, .assistant, .error:
                return true
            case .tool, .plan, .checklist:
                return false
            }
        }
    }

    @ViewBuilder
    private func outputEntryCard(_ entry: TimelineEntry, isLatestAssistant: Bool) -> some View {
        if let text = prontoDetailNonblank(entry.text) {
            switch entry.kind {
            case .user:
                promptBubble(text: text, at: entry.at)
            case .assistant:
                let title: LocalizedStringKey = isLatestAssistant ? "Latest Output" : "Agent Output"
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ProntoDetailHeading(title: title, icon: "text.bubble")
                        Spacer(minLength: 4)
                        Text(entry.at, format: .dateTime.hour().minute())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(RelayColors.inkSecondary)
                        if isInteractive {
                            ProntoDetailCopyButton(
                                title: isLatestAssistant ? "Copy latest reply" : "Copy output",
                                value: text
                            )
                        }
                    }
                    let markdown = ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
                    if isLatestAssistant {
                        markdown.accessibilityIdentifier("pronto.detail.latestReply")
                    } else {
                        markdown
                    }
                }
                .prontoDetailSurface()
            case .error:
                let dark = colorScheme == .dark
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Label("Error", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RelayColors.danger)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 4)
                        Text(entry.at, format: .dateTime.hour().minute())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                    ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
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
            case .tool, .plan, .checklist:
                EmptyView()
            }
        }
    }

    private func promptBubble(text: String, at date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Prompt", systemImage: "person")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let date {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                if isInteractive {
                    ProntoDetailCopyButton(title: "Copy prompt", value: text)
                }
            }
            ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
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

    private func latestOutputCard(reply: String?, at date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProntoDetailHeading(title: "Latest Output", icon: "text.bubble")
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
        VStack(alignment: .leading, spacing: 14) {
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
