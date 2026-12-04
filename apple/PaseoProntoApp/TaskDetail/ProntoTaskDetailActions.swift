import Foundation
import ProntoModels
import SwiftUI

struct ProntoTaskPermissionPreview: View {
    @Environment(\.colorScheme) private var colorScheme
    let permission: PendingPermission
    let isSelectable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ProntoDetailHeading(title: permission.kind == .question ? "Question for You" : "Approval Required",
                                icon: permission.kind == .question ? "questionmark.bubble" : "hand.raised")
                .foregroundStyle(ProntoDetailPalette(colorScheme).waiting)
            Text(verbatim: permission.summary)
                .font(.subheadline)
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
}

struct ProntoTaskPermissionControls: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    let state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let permission: PendingPermission
    let controller: ProntoTaskActionController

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
        VStack(alignment: .leading, spacing: 8) {
            if requiresAnswers, questions.isEmpty {
                Text("This request has no answer form. It can only be denied here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: 5) {
                    ProntoDetailMarkdown(source: question.prompt, isSelectable: false)
                    if question.options.isEmpty {
                        let answer = Binding(
                            get: { state.textAnswers[question.id] ?? "" },
                            set: { state.textAnswers[question.id] = $0 }
                        )
                        TextField("Answer", text: answer, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .frame(minHeight: 44)
                    } else {
                        Text(question.multiple ? "Select one or more" : "Select one")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
        .onChange(of: permission.id, initial: true) { _, id in state.selectQuestion(id) }
    }

    @ViewBuilder private var buttons: some View {
        Button {
            respond(allow: true)
        } label: {
            Label(requiresAnswers ? "Submit Answers" : "Allow", systemImage: "checkmark")
                .frame(minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(.accentColor)
        .disabled(requiresAnswers && !ProntoTaskActionController.validateAnswers(answers, for: permission))
        .accessibilityIdentifier("pronto.detail.allow")

        Button(role: .destructive) {
            respond(allow: false)
        } label: {
            Label("Deny", systemImage: "xmark")
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(ProntoDetailPalette(colorScheme).destructive)
        .accessibilityIdentifier("pronto.detail.deny")
    }

    private func optionButton(_ option: String, question: Question) -> some View {
        let selected = state.questionID == permission.id && state.selectedAnswers[question.id, default: []].contains(option)
        return Button {
            state.selectQuestion(permission.id)
            if selected {
                state.selectedAnswers[question.id]?.removeAll { $0 == option }
                if state.selectedAnswers[question.id]?.isEmpty == true { state.selectedAnswers[question.id] = nil }
            } else if question.multiple {
                state.selectedAnswers[question.id, default: []].append(option)
            } else {
                state.selectedAnswers[question.id] = [option]
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected
                      ? (question.multiple ? "checkmark.square.fill" : "largecircle.fill.circle")
                      : (question.multiple ? "square" : "circle"))
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                Text(verbatim: option)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(selected ? Color.accentColor.opacity(0.10) : .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
    @Bindable var state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let controller: ProntoTaskActionController

    var body: some View {
        let task = state.summary(in: context)
        let reason = state.mutationBlock(in: context)
        let isSending = controller.pendingAction(for: state.key) == .replying
        let steering = task?.status == .running || task?.lane == .running
        let palette = ProntoDetailPalette(colorScheme)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(steering ? "Steer this turn…" : "Quick reply…", text: $state.draft, axis: .vertical)
                    .font(.callout)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .frame(minHeight: 44)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
                    .disabled(task?.isSubagentReadOnly == true || task?.lane == .archived || task?.status == .archived)
                    .accessibilityIdentifier("pronto.detail.replyDraft")

                Button(action: send) {
                    Label(steering ? "Send steering message" : "Send reply", systemImage: "arrow.up")
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                        .frame(minWidth: 32, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .disabled(reason != nil || controller.isPending(for: state.key) || prontoDetailNonblank(state.draft) == nil)
                .accessibilityIdentifier("pronto.detail.replySend")
            }
            if let reason {
                Label(reason, systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if isSending {
                Text("Sending…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(palette.surface)
        .overlay(alignment: .top) { Divider() }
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
                state.refreshAfterAction(services: services)
            }
        }
    }
}
