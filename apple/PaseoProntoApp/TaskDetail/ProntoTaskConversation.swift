import Foundation
import ProntoModels
import SwiftUI

struct ProntoTaskConversation: View {
    @Bindable var state: ProntoTaskDetailState
    let detail: TaskDetail
    let isInteractive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProntoDetailHeading(title: "Latest Reply", icon: "bubble.left")
                    Spacer(minLength: 0)
                    if isInteractive, let reply = prontoDetailNonblank(detail.lastReply) {
                        ProntoDetailCopyButton(title: "Copy latest reply", value: reply)
                    }
                }
                if let reply = prontoDetailNonblank(detail.lastReply) {
                    ProntoDetailMarkdown(source: reply, isSelectable: isInteractive)
                        .accessibilityIdentifier("pronto.detail.latestReply")
                } else {
                    Text("No reply recorded yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .prontoDetailSurface()

            ProntoTaskWorkSummary(state: state, work: detail.workSummary, isInteractive: isInteractive)

            if let prompt = prontoDetailNonblank(detail.firstPrompt) {
                VStack(alignment: .leading, spacing: 6) {
                    if isInteractive {
                        HStack {
                            detailDisclosure("First Prompt", icon: "text.alignleft", isExpanded: $state.showsFirstPrompt)
                            Spacer(minLength: 0)
                            ProntoDetailCopyButton(title: "Copy first prompt", value: prompt)
                        }
                    }
                    if state.showsFirstPrompt {
                        if !isInteractive { ProntoDetailHeading(title: "First Prompt", icon: "text.alignleft") }
                        ProntoDetailMarkdown(source: prompt, isSelectable: isInteractive)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !detail.timeline.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if isInteractive {
                        detailDisclosure("Timeline (\(detail.timeline.count))", icon: "clock", isExpanded: $state.showsTimeline)
                    }
                    if state.showsTimeline {
                        if !isInteractive { ProntoDetailHeading(title: "Timeline", icon: "clock") }
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(detail.timeline) { entry in
                                ProntoTaskTimelineRow(entry: entry, isInteractive: isInteractive)
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ProntoTaskWorkSummary: View {
    @Bindable var state: ProntoTaskDetailState
    let work: WorkSummary
    let isInteractive: Bool

    var body: some View {
        if work.stepCount > 0 || work.toolCallCount > 0 || work.editedFileCount > 0 || !work.files.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                if work.editedFileCount > 0 || !work.files.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        if work.files.isEmpty || !isInteractive {
                            ProntoDetailHeading(title: "Edited \(work.editedFileCount) files", icon: "doc.on.doc")
                        } else {
                            detailDisclosure("Edited \(work.editedFileCount) files", icon: "doc.on.doc",
                                             isExpanded: $state.showsChangedFiles)
                        }
                        if work.linesAdded > 0 || work.linesRemoved > 0 {
                            ProntoDetailLineCounts(added: work.linesAdded, removed: work.linesRemoved)
                        }
                    }
                    if state.showsChangedFiles && !work.files.isEmpty {
                        Divider()
                        ProntoTaskChangedFiles(files: work.files)
                    }
                }
                if work.stepCount > 0 || work.toolCallCount > 0 {
                    Text("\(work.stepCount) steps · \(work.toolCallCount) tool calls")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                ProntoDetailHeading(title: "Changed Files", icon: "doc.on.doc")
                Text("Recorded on \(hostName). Local file contents aren’t available here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !detail.workSummary.files.isEmpty {
                    ProntoTaskChangedFiles(files: detail.workSummary.files)
                }
            }
            .prontoDetailSurface()

            ForEach(detail.timeline) { entry in
                if let diff = prontoDetailNonblank(entry.diff) {
                    VStack(alignment: .leading, spacing: 10) {
                        ProntoDetailHeading(title: "Recorded Diff", icon: "plus.forwardslash.minus")
                        if let title = prontoDetailNonblank(entry.title) { Text(verbatim: title).font(.footnote) }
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
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) lines added, \(removed) lines removed")
    }
}

private struct ProntoTaskTimelineRow: View {
    let entry: TimelineEntry
    let isInteractive: Bool

    private var kind: (title: LocalizedStringKey, icon: String) {
        switch entry.kind {
        case .user: ("Prompt", "person")
        case .assistant: ("Reply", "bubble.left")
        case .tool: ("Tool", "terminal")
        case .plan: ("Plan", "list.bullet.indent")
        case .checklist: ("Checklist", "checklist")
        case .error: ("Error", "exclamationmark.triangle")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Label(kind.title, systemImage: kind.icon).fontWeight(.semibold)
                if let title = prontoDetailNonblank(entry.title) { Text(verbatim: title) }
                Spacer(minLength: 4)
                Text(entry.at, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
            }
            .font(.footnote)
            if let status = prontoDetailNonblank(entry.status) {
                Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
            }
            if let text = prontoDetailNonblank(entry.text) {
                ProntoDetailMarkdown(source: text, isSelectable: isInteractive)
            }
            if let diff = prontoDetailNonblank(entry.diff) {
                ProntoDetailCode(source: diff, isDiff: true, isSelectable: isInteractive)
            }
        }
        .padding(.vertical, 8)
    }
}

func detailDisclosure(_ title: LocalizedStringKey, icon: String, isExpanded: Binding<Bool>) -> some View {
    Button {
        isExpanded.wrappedValue.toggle()
    } label: {
        HStack {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 4)
            Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")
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
                        if let prefix = block.prefix { Text(verbatim: prefix).foregroundStyle(.secondary) }
                        if isSelectable { paragraph(block).textSelection(.enabled) }
                        else { paragraph(block) }
                    }
                }
            }
        }
        .font(.callout)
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
    @ScaledMetric(relativeTo: .footnote) private var lineHeight: CGFloat = 17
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
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: min(208, lineHeight * CGFloat(source.split(separator: "\n", omittingEmptySubsequences: false).count) + 22))
        .scrollBounceBehavior(.basedOnSize)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }

    private var text: Text {
        guard isDiff else { return Text(verbatim: source) }
        let palette = ProntoDetailPalette(colorScheme)
        var result = AttributedString()
        for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            var segment = AttributedString(String(line))
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") || line.hasPrefix("diff ") {
                segment.foregroundColor = Color.secondary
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
