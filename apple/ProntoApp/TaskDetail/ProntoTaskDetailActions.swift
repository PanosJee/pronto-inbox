import Foundation
import ProntoModels
import SwiftUI

struct ProntoTaskPermissionPreview: View {
    let permission: PendingPermission
    let isSelectable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ProntoDetailHeading(
                title: permission.kind == .question ? "Question for You" : "Approval Required",
                icon: permission.kind == .question ? "questionmark.bubble" : "hand.raised"
            )
            .foregroundStyle(RelayColors.waiting)

            if showsSummaryLine {
                Text(verbatim: permission.summary)
                    .font(.subheadline)
                    .foregroundStyle(RelayColors.inkPrimary)
            }

            if let command = prontoDetailNonblank(permission.command) {
                ProntoDetailCode(source: command, isSelectable: isSelectable)
                    .accessibilityLabel("Proposed command")
            }
            if let diff = prontoDetailNonblank(permission.diff) {
                ProntoDetailCode(source: diff, isDiff: true, isSelectable: isSelectable)
                    .accessibilityIdentifier("pronto.detail.permissionDiff")
            }
            if !isSelectable, let questions = permission.questions {
                ForEach(questions) { question in
                    ProntoDetailMarkdown(source: question.prompt, isSelectable: false)
                }
            }
        }
    }

    /// Avoid repeating the exact same text twice when the single question's prompt matches the summary.
    private var showsSummaryLine: Bool {
        let summary = permission.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return false }
        if isSelectable,
           permission.kind == .question,
           let questions = permission.questions,
           questions.count == 1,
           questions[0].prompt.trimmingCharacters(in: .whitespacesAndNewlines) == summary {
            return false
        }
        return true
    }
}

struct ProntoTaskPermissionControls: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let permission: PendingPermission
    let controller: ProntoTaskActionController
    @FocusState private var focusedQuestionId: String?

    private var requiresAnswers: Bool { controller.requiresStructuredAnswers(permission) }
    private var questions: [Question] { permission.questions ?? [] }
    private var isBusy: Bool { controller.isPending(for: state.key) }
    private var disabled: Bool { isBusy || state.mutationBlock(in: context) != nil }

    private var answers: [String: [String]] {
        guard state.questionID == permission.id else { return [:] }
        var values = state.selectedAnswers
        for question in questions where question.options.isEmpty {
            if let text = state.textAnswers[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                values[question.id] = [text]
            }
        }
        return values
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let binaryMode = permission.binaryMode, case .binaryQuestion(_, let positive, let negative) = binaryMode {
                ForEach(questions) { question in
                    ProntoDetailMarkdown(source: question.prompt, isSelectable: false)
                }
                .disabled(disabled)

                HStack(spacing: 10) {
                    Button {
                        respondBinary(approve: true)
                    } label: {
                        Label(positive, systemImage: "checkmark")
                    }
                    .buttonStyle(RelayPrimaryButtonStyle(compact: false))
                    .accessibilityIdentifier("pronto.detail.allow")

                    Button(role: .destructive) {
                        respondBinary(approve: false)
                    } label: {
                        Label(negative, systemImage: "xmark")
                    }
                    .buttonStyle(RelayDestructiveButtonStyle(compact: false))
                    .accessibilityIdentifier("pronto.detail.deny")
                }
                .disabled(disabled)

                if !disabled {
                    Text("← Swipe left: \(negative)  ·  Swipe right: \(positive) →")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .accessibilityHidden(true)
                }
            } else {
                if requiresAnswers, questions.isEmpty {
                    Text("This request has no answer form. It can only be denied here.")
                        .font(.footnote)
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                ForEach(questions) { question in
                    VStack(alignment: .leading, spacing: 6) {
                        ProntoDetailMarkdown(source: question.prompt, isSelectable: false)
                        if question.options.isEmpty {
                            let answer = Binding(
                                get: { state.textAnswers[question.id] ?? "" },
                                set: { state.textAnswers[question.id] = $0 }
                            )
                            TextField("Answer", text: answer, axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.body)
                                .foregroundStyle(RelayColors.inkPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .frame(minHeight: 44)
                                .relayInputSurface(isFocused: focusedQuestionId == question.id, cornerRadius: 11)
                                .focused($focusedQuestionId, equals: question.id)
                        } else {
                            Text(question.multiple ? "Select one or more" : "Select one")
                                .font(.caption)
                                .foregroundStyle(RelayColors.inkSecondary)
                            ForEach(question.options, id: \.self) { option in
                                optionButton(option, question: question)
                            }
                        }
                    }
                    .disabled(disabled)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
                .disabled(disabled)
            }
        }
        .onChange(of: permission.id, initial: true) { _, id in state.selectQuestion(id) }
    }

    @ViewBuilder private var buttons: some View {
        Button {
            respond(allow: true)
        } label: {
            Label(requiresAnswers ? "Submit Answers" : "Allow", systemImage: "checkmark")
        }
        .buttonStyle(RelayPrimaryButtonStyle(compact: false))
        .disabled(requiresAnswers && !ProntoTaskActionController.validateAnswers(answers, for: permission))
        .accessibilityIdentifier("pronto.detail.allow")

        Button(role: .destructive) {
            respond(allow: false)
        } label: {
            Label("Deny", systemImage: "xmark")
        }
        .buttonStyle(RelayDestructiveButtonStyle(compact: false))
        .accessibilityIdentifier("pronto.detail.deny")
    }

    private func optionButton(_ option: String, question: Question) -> some View {
        let selected = state.questionID == permission.id && state.selectedAnswers[question.id, default: []].contains(option)
        return Button {
            withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                state.selectQuestion(permission.id)
                if selected {
                    state.selectedAnswers[question.id]?.removeAll { $0 == option }
                    if state.selectedAnswers[question.id]?.isEmpty == true { state.selectedAnswers[question.id] = nil }
                } else if question.multiple {
                    state.selectedAnswers[question.id, default: []].append(option)
                } else {
                    state.selectedAnswers[question.id] = [option]
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected
                      ? (question.multiple ? "checkmark.square.fill" : "largecircle.fill.circle")
                      : (question.multiple ? "square" : "circle"))
                    .foregroundStyle(selected ? Color.accentColor : RelayColors.inkSecondary)
                    .accessibilityHidden(true)
                Text(verbatim: option)
                    .foregroundStyle(RelayColors.inkPrimary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 46)
            .background(
                selected ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10) : RelayColors.surfaceSunken,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(selected ? Color.accentColor.opacity(0.65) : RelayColors.hairline, lineWidth: selected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func respondBinary(approve: Bool) {
        Task {
            guard state.canSend(in: context, services: services), !isBusy,
                  state.permission(in: context)?.id == permission.id,
                  let task = state.summary(in: context) else { return }
            if await controller.respondBinary(
                taskKey: state.key,
                task: task,
                hostName: context.hostName,
                isHostOffline: false,
                permission: permission,
                approve: approve,
                services: services
            ) {
                state.selectQuestion(nil)
                state.recordResolution(permission.id, services: services)
            }
        }
    }

    private func respond(allow: Bool) {
        let submission = allow && requiresAnswers ? answers : nil
        if allow && requiresAnswers && !ProntoTaskActionController.validateAnswers(submission, for: permission) { return }
        Task {
            guard state.canSend(in: context, services: services), !isBusy,
                  state.permission(in: context)?.id == permission.id,
                  let task = state.summary(in: context) else { return }
            let ok: Bool
            if allow {
                ok = await controller.approvePermission(taskKey: state.key, task: task, hostName: context.hostName,
                                                        isHostOffline: false, permission: permission, answers: submission, services: services)
            } else {
                ok = await controller.denyPermission(taskKey: state.key, task: task, permission: permission, services: services)
            }
            if ok {
                state.selectQuestion(nil)
                state.recordResolution(permission.id, services: services)
            }
        }
    }
}

struct ProntoTaskComposer: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Bindable var state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let controller: ProntoTaskActionController
    @State private var sentCue = false
    @FocusState private var isDraftFocused: Bool

    var body: some View {
        let task = state.summary(in: context)
        let reason = state.mutationBlock(in: context)
        let isSending = controller.pendingAction(for: state.key) == .replying
        let steering = task?.status == .running || task?.lane == .running
        let canSubmit = reason == nil && !controller.isPending(for: state.key) && prontoDetailNonblank(state.draft) != nil
        let isLocked = task?.isSubagentReadOnly == true || task?.lane == .archived || task?.status == .archived

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(steering ? "Steer Active Turn" : "Add Comment", systemImage: "text.badge.plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                Spacer(minLength: 4)
                Text(steering ? "Guides running turn" : "Steers next turn")
                    .font(.caption2)
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            TextField(
                steering ? "Add guidance to steer this turn…" : "Add a comment to steer this session…",
                text: $state.draft,
                axis: .vertical
            )
            .font(.callout)
            .foregroundStyle(RelayColors.inkPrimary)
            .textFieldStyle(.plain)
            .lineLimit(2...6)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(minHeight: 46)
            .relayInputSurface(isFocused: isDraftFocused, cornerRadius: 12)
            .focused($isDraftFocused)
            .disabled(isLocked)
            .accessibilityIdentifier("pronto.detail.replyDraft")

            HStack(spacing: 8) {
                if let reason {
                    Label(reason, systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(RelayColors.inkSecondary)
                } else if isSending {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Posting…")
                            .font(.caption)
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                    .contentTransition(.opacity)
                }

                Spacer(minLength: 4)

                Button(action: send) {
                    Label(steering ? "Steer Turn" : "Post Comment", systemImage: "paperplane.fill")
                }
                .buttonStyle(RelayPrimaryButtonStyle(compact: true))
                .disabled(!canSubmit)
                .accessibilityLabel(steering ? "Send steering message" : "Post steering comment")
                .accessibilityIdentifier("pronto.detail.replySend")
            }
        }
        .animation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion), value: canSubmit)
        .sensoryFeedback(.success, trigger: sentCue)
    }

    private func send() {
        let original = state.draft
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        Task {
            guard state.canSend(in: context, services: services), state.draft == original,
                  let task = state.summary(in: context), !controller.isPending(for: state.key) else { return }
            if await controller.performTaskAction(.reply(text: text), taskKey: state.key, task: task, services: services) {
                if state.draft == original { state.draft = "" }
                sentCue.toggle()
                state.refreshAfterAction(services: services)
            }
        }
    }
}
