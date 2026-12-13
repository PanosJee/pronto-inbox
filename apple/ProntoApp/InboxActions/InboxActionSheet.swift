import SwiftUI

struct InboxActionSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss

    let title: LocalizedStringKey
    let closeTitle: LocalizedStringKey
    var canClose = true
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                closeButton
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            .background(RelayColors.canvas)
            Divider()
                .overlay(RelayColors.hairline)
            content
        }
        .background(RelayColors.canvas)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 520)
        #else
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                }
        }
        .interactiveDismissDisabled(!canClose)
        #endif
    }

    private var closeButton: some View {
        Button(role: .cancel, action: { dismiss() }) {
            Text(closeTitle)
        }
        .disabled(!canClose)
        .accessibilityIdentifier("pronto.inbox.closeSheet")
    }
}
