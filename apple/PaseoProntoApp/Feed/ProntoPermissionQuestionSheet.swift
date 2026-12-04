import Foundation
import ProntoModels
import SwiftUI

/// Structured-answer sheet required before approving `.question` permissions.
/// Enforces required answers for `allow` while keeping `deny` answer-free per v1 wire contract.
public struct ProntoPermissionQuestionSheet: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    private let request: ProntoPermissionQuestionRequest
    private let actionController: ProntoTaskActionController

    @State private var selectedByQuestionId: [String: [String]] = [:]
    @State private var freeformByQuestionId: [String: String] = [:]
    @State private var fallbackAnswer = ""
    @State private var denyReason = ""
    @State private var inlineError: String?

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
            Form {
                if request.isHostOffline {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Host offline")
                                    .font(.subheadline.weight(.semibold))
                                Text("\(request.hostName) is currently unreachable. Submitting will report an offline error until reconnected.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "icloud.slash")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.taskTitle)
                            .font(.headline)
                        Text(request.permission.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Permission Request")
                }

                if questions.isEmpty {
                    Section("Answer Required") {
                        TextField("Enter your response", text: $fallbackAnswer, axis: .vertical)
                            .lineLimit(2...5)
                            .disabled(isSubmitting)
                            .accessibilityIdentifier("pronto.questionSheet.fallbackInput")
                    }
                } else {
                    ForEach(questions) { question in
                        Section {
                            Text(question.prompt)
                                .font(.subheadline.weight(.medium))

                            if question.options.isEmpty {
                                TextField(
                                    "Enter answer",
                                    text: freeformBinding(for: question.id),
                                    axis: .vertical
                                )
                                .lineLimit(2...4)
                                .disabled(isSubmitting)
                            } else {
                                ForEach(question.options, id: \.self) { option in
                                    optionRow(option, for: question)
                                }
                            }
                        } footer: {
                            Text(question.multiple ? "Select one or more options." : "Select one option.")
                        }
                    }
                }

                Section("Optional Denial Note") {
                    TextField("Reason if denying (optional)", text: $denyReason)
                        .disabled(isSubmitting)
                }

                if let inlineError {
                    Section {
                        Label(inlineError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        submitApprove()
                    } label: {
                        HStack(spacing: 8) {
                            if actionController.pendingAction(for: request.taskKey) == .approving {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(request.isHostOffline ? "Submit & Approve (Host Offline)" : "Submit & Approve")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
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
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isSubmitting)
                    .accessibilityIdentifier("pronto.questionSheet.denyButton")
                }
            }
            .navigationTitle("Answer to Approve")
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
        .frame(minWidth: 460, idealWidth: 520, minHeight: 420, idealHeight: 520)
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
            toggleOption(option, for: question)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbolName)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                Text(option)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .frame(minHeight: 36)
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
