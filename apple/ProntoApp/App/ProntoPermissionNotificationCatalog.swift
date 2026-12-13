import Foundation
import ProntoModels
@preconcurrency import UserNotifications

nonisolated enum ProntoPermissionNotificationCatalog {
    enum Action: String, Sendable {
        case approve = "pronto.permission.approve"
        case deny = "pronto.permission.deny"
        case yes = "pronto.permission.yes"
        case no = "pronto.permission.no"
        case openAnswer = "pronto.permission.openAnswer"
        case open
    }

    static let approvalCategory = "pronto.permission"
    static let yesNoCategory = "pronto.permission.yesno"
    static let questionCategory = "pronto.permission.question"
    static let reviewCategory = "pronto.permission.review"

    static let permissionCategories: Set<String> = [
        approvalCategory,
        yesNoCategory,
        questionCategory,
        reviewCategory,
    ]

    static func makeCategories() -> Set<UNNotificationCategory> {
        let approve = UNNotificationAction(
            identifier: Action.approve.rawValue,
            title: String(localized: "Approve"),
            options: .authenticationRequired
        )
        let deny = UNNotificationAction(
            identifier: Action.deny.rawValue,
            title: String(localized: "Deny"),
            options: [.authenticationRequired, .destructive]
        )
        let yes = UNNotificationAction(
            identifier: Action.yes.rawValue,
            title: String(localized: "Yes"),
            options: .authenticationRequired
        )
        let no = UNNotificationAction(
            identifier: Action.no.rawValue,
            title: String(localized: "No"),
            options: [.authenticationRequired, .destructive]
        )
        let openAnswer = UNNotificationAction(
            identifier: Action.openAnswer.rawValue,
            title: String(localized: "Answer in Pronto"),
            options: .foreground
        )

        return [
            UNNotificationCategory(
                identifier: approvalCategory,
                actions: [approve, deny],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: yesNoCategory,
                actions: [yes, no],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: questionCategory,
                actions: [openAnswer, deny],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: reviewCategory,
                actions: [],
                intentIdentifiers: [],
                options: []
            ),
        ]
    }

    static func categoryIdentifier(
        readOnly: Bool,
        kind: PermissionKind,
        binaryMode: PendingPermission.BinaryPermissionMode?
    ) -> String {
        if readOnly {
            return reviewCategory
        }
        switch binaryMode {
        case .directApproval:
            return approvalCategory
        case .binaryQuestion:
            return yesNoCategory
        case nil:
            return kind == .question ? questionCategory : approvalCategory
        }
    }

    static func zeroPIIContent(
        readOnly: Bool,
        kind: PermissionKind,
        binaryMode: PendingPermission.BinaryPermissionMode?,
        hasMultipleAnswers: Bool
    ) -> (title: String, body: String) {
        if readOnly {
            return (
                String(localized: "Pronto permission requested"),
                String(localized: "Open Pronto to review this read-only subtask request.")
            )
        }
        switch binaryMode {
        case .binaryQuestion:
            return (
                String(localized: "Pronto yes/no question"),
                String(localized: "Respond Yes or No from this notification, or open Pronto to review.")
            )
        case .directApproval:
            return (
                String(localized: "Pronto permission requested"),
                String(localized: "Approve or deny here, or open Pronto to inspect details.")
            )
        case nil:
            if hasMultipleAnswers {
                return (
                    String(localized: "Pronto question requested"),
                    String(localized: "Multiple answers required — open Pronto to respond.")
                )
            }
            if kind == .question {
                return (
                    String(localized: "Pronto question requested"),
                    String(localized: "Open Pronto to select an answer.")
                )
            }
            return (
                String(localized: "Pronto permission requested"),
                String(localized: "Open Pronto to review the request.")
            )
        }
    }
}
