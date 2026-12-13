import Foundation
import ProntoModels
import SwiftUI

/// Structured-answer sheet required before approving `.question` permissions.
/// Enforces required answers for `allow` while keeping `deny` answer-free per v1 wire contract.
public struct ProntoPermissionQuestionSheet: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let request: ProntoPermissionQuestionRequest
    private let actionController: ProntoTaskActionController

    private enum FocusField: Hashable {
        case fallback
        case question(String)
        case denyReason
    }

    @State private var selectedByQuestionId: [String: [String]] = [:]
    @State private var freeformByQuestionId: [String: String] = [:]
    @State private var fallbackAnswer = ""
    @State private var denyReason = ""
    @State private var inlineError: String?
    @FocusState private var focusedField: FocusField?

    public init(
        request: ProntoPermissionQuestionRequest,
        actionController: ProntoTaskActionController
    ) {
        self.request = request
        self.actionController = actionController
    }

    private var questions: [Question] {
        request.permission.questions ?? []
    }

    private var isSubmitting: Bool {
        actionController.isPending(for: request.taskKey)
    }

    private var assembledAnswers: [String: [String]] {
        if questions.isEmpty {
            let trimmed = fallbackAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [:] : ["response": [trimmed]]
        }

        var result: [String: [String]] = [:]
        for question in questions {
            if question.options.isEmpty {
                let trimmed = (freeformByQuestionId[question.id] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result[question.id] = [trimmed]
                }
            } else if let selected = selectedByQuestionId[question.id], !selected.isEmpty {
                result[question.id] = selected
            }
        }
        return result
    }

    private var canSubmitApproval: Bool {
        !isSubmitting && ProntoTaskActionController.validateAnswers(assembledAnswers, for: request.permission)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if request.isHostOffline {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "icloud.slash")
                                .foregroundStyle(RelayColors.waiting)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Host offline")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(RelayColors.inkPrimary)
                                Text("\(request.hostName) is currently unreachable. Submitting will report an offline error until reconnected.")
                                    .font(.footnote)
                                    .foregroundStyle(RelayColors.inkSecondary)
                            }
                        }
                        .relayCardSurface(cornerRadius: 14, padding: 14)
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(RelayColors.waiting.opacity(0.38), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.taskTitle)
                            .font(.headline)
                            .foregroundStyle(RelayColors.inkPrimary)
                            .accessibilityAddTraits(.isHeader)
                        if request.permission.summary != request.taskTitle {
                            Text(request.permission.summary)
                                .font(.subheadline)
                                .foregroundStyle(RelayColors.inkSecondary)
                        }
                    }
                    .relayCardSurface(cornerRadius: 14, padding: 14)

                    if questions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Answer Required")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RelayColors.inkPrimary)

                            TextField("Enter your response", text: $fallbackAnswer, axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.body)
                                .foregroundStyle(RelayColors.inkPrimary)
                                .lineLimit(2...5)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .frame(minHeight: 46)
                                .relayInputSurface(isFocused: focusedField == .fallback, cornerRadius: 11)
                                .focused($focusedField, equals: .fallback)
                                .disabled(isSubmitting)
                                .accessibilityIdentifier("pronto.questionSheet.fallbackInput")
                        }
                        .relayCardSurface(cornerRadius: 14, padding: 14)
                    } else {
                        ForEach(questions) { question in
                            VStack(alignment: .leading, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(question.prompt)
                                        .font(.headline)
                                        .foregroundStyle(RelayColors.inkPrimary)
                                        .accessibilityAddTraits(.isHeader)

                                    if !question.options.isEmpty {
                                        Text(question.multiple ? "Select one or more" : "Select one")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(RelayColors.inkSecondary)
                                    }
                                }

                                if question.options.isEmpty {
                                    TextField(
                                        "Enter answer",
                                        text: freeformBinding(for: question.id),
                                        axis: .vertical
                                    )
                                    .textFieldStyle(.plain)
                                    .font(.body)
                                    .foregroundStyle(RelayColors.inkPrimary)
                                    .lineLimit(2...4)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 11)
                                    .frame(minHeight: 46)
                                    .relayInputSurface(isFocused: focusedField == .question(question.id), cornerRadius: 11)
                                    .focused($focusedField, equals: .question(question.id))
                                    .disabled(isSubmitting)
                                } else {
                                    VStack(spacing: 8) {
                                        ForEach(question.options, id: \.self) { option in
                                            optionRow(option, for: question)
                                        }
                                    }
                                }
                            }
                            .relayCardSurface(cornerRadius: 14, padding: 14)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Optional Denial Note")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RelayColors.inkPrimary)
                        TextField("Reason if denying (optional)", text: $denyReason)
                            .textFieldStyle(.plain)
                            .font(.body)
                            .foregroundStyle(RelayColors.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .frame(minHeight: 44)
                            .relayInputSurface(isFocused: focusedField == .denyReason, cornerRadius: 11)
                            .focused($focusedField, equals: .denyReason)
                            .disabled(isSubmitting)
                    }
                    .relayCardSurface(cornerRadius: 14, padding: 14)

                    if let inlineError {
                        Label(inlineError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(RelayColors.danger)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RelayColors.danger.opacity(colorScheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(RelayColors.canvas.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    Button {
                        submitApprove()
                    } label: {
                        HStack(spacing: 8) {
                            if actionController.pendingAction(for: request.taskKey) == .approving {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(RelayColors.primaryButtonInk)
                            }
                            Text(request.isHostOffline ? "Submit & Approve (Host Offline)" : "Submit & Approve")
                        }
                        .contentTransition(.opacity)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(RelayPrimaryButtonStyle(compact: false, fullWidth: true))
                    .disabled(!canSubmitApproval)
                    .accessibilityIdentifier("pronto.questionSheet.approveButton")

                    Button(role: .destructive) {
                        submitDeny()
                    } label: {
                        HStack(spacing: 8) {
                            if actionController.pendingAction(for: request.taskKey) == .denying {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Deny Permission")
                        }
                        .contentTransition(.opacity)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(RelayDestructiveButtonStyle(compact: false, fullWidth: true))
                    .disabled(isSubmitting)
                    .accessibilityIdentifier("pronto.questionSheet.denyButton")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RelayColors.surface)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(RelayColors.hairline)
                        .frame(height: 1)
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle("Answer Questions")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 560)
        #endif
        .interactiveDismissDisabled(isSubmitting)
    }

    private func optionRow(_ option: String, for question: Question) -> some View {
        let isSelected = selectedByQuestionId[question.id]?.contains(option) == true
        let symbolName: String = if question.multiple {
            isSelected ? "checkmark.square.fill" : "square"
        } else {
            isSelected ? "largecircle.fill.circle" : "circle"
        }

        return Button {
            withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                toggleOption(option, for: question)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbolName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : RelayColors.inkSecondary)
                    .accessibilityHidden(true)

                Text(option)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 48)
            .background(
                isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10) : RelayColors.surfaceSunken,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : RelayColors.hairline, lineWidth: isSelected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isSubmitting)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func toggleOption(_ option: String, for question: Question) {
        var current = selectedByQuestionId[question.id] ?? []
        if question.multiple {
            if let index = current.firstIndex(of: option) {
                current.remove(at: index)
            } else {
                current.append(option)
            }
        } else {
            current = [option]
        }
        selectedByQuestionId[question.id] = current
        actionController.emitSelectionHaptic()
    }

    private func freeformBinding(for questionId: String) -> Binding<String> {
        Binding(
            get: { freeformByQuestionId[questionId] ?? "" },
            set: { freeformByQuestionId[questionId] = $0 }
        )
    }

    private func submitApprove() {
        guard let task = resolveCurrentTask() else {
            inlineError = "This task is no longer in the local feed snapshot."
            return
        }
        inlineError = nil
        let answers = assembledAnswers
        Task {
            let ok = await actionController.approvePermission(
                taskKey: request.taskKey,
                task: task,
                hostName: request.hostName,
                isHostOffline: request.isHostOffline,
                permission: request.permission,
                answers: answers,
                services: services
            )
            if ok {
                dismiss()
            } else {
                inlineError = actionController.feedbackMessage(for: request.taskKey, services: services)?.message
                    ?? "Could not submit approval."
            }
        }
    }

    private func submitDeny() {
        guard let task = resolveCurrentTask() else {
            inlineError = "This task is no longer in the local feed snapshot."
            return
        }
        inlineError = nil
        let note = denyReason
        Task {
            let ok = await actionController.denyPermission(
                taskKey: request.taskKey,
                task: task,
                permission: request.permission,
                message: note,
                services: services
            )
            if ok {
                dismiss()
            } else {
                inlineError = actionController.feedbackMessage(for: request.taskKey, services: services)?.message
                    ?? "Could not deny permission."
            }
        }
    }

    private func resolveCurrentTask() -> TaskSummary? {
        ProntoFeedQuery.resolveItem(
            for: request.taskKey,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost
        )?.task
    }
}
