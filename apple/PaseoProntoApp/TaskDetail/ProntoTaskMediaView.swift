import Foundation
import ProntoModels
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
private enum ProntoPlatformMedia {
    static func image(from data: Data) -> Image? {
        #if os(iOS)
        guard let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
        #elseif os(macOS)
        guard let nsImage = NSImage(data: data) else { return nil }
        return Image(nsImage: nsImage)
        #else
        return nil
        #endif
    }

    static func copyImage(data: Data) -> Bool {
        #if os(iOS)
        guard let uiImage = UIImage(data: data) else { return false }
        UIPasteboard.general.image = uiImage
        return true
        #elseif os(macOS)
        guard let nsImage = NSImage(data: data) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([nsImage])
        #else
        return false
        #endif
    }
}

private struct LightboxMediaSelection: Identifiable, Hashable {
    let image: TimelineImage
    var id: String { image.id }
}

/// Inline screenshot & image gallery for agent-produced visuals attached to prompts, replies, or tool runs.
struct ProntoTaskMediaGallery: View {
    let images: [TimelineImage]
    let hostId: String
    let taskId: String
    let isInteractive: Bool

    @State private var selectedImage: LightboxMediaSelection?

    var body: some View {
        Group {
            if images.count == 1, let image = images.first {
                ProntoTaskMediaCard(
                    image: image,
                    hostId: hostId,
                    taskId: taskId,
                    isInteractive: isInteractive,
                    cardWidth: nil,
                    maxHeight: 260,
                    onOpen: {
                        selectedImage = LightboxMediaSelection(image: image)
                    }
                )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(images) { image in
                            ProntoTaskMediaCard(
                                image: image,
                                hostId: hostId,
                                taskId: taskId,
                                isInteractive: isInteractive,
                                cardWidth: 230,
                                maxHeight: 175,
                                onOpen: {
                                    selectedImage = LightboxMediaSelection(image: image)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pronto.detail.mediaGallery")
        .sheet(item: $selectedImage) { selection in
            ProntoImageLightboxSheet(
                image: selection.image,
                hostId: hostId,
                taskId: taskId
            )
        }
    }
}

private struct ProntoTaskMediaCard: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme

    let image: TimelineImage
    let hostId: String
    let taskId: String
    let isInteractive: Bool
    let cardWidth: CGFloat?
    let maxHeight: CGFloat
    let onOpen: () -> Void

    @State private var loadedData: Data?
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var reloadToken = 0

    private var captionText: String? {
        prontoDetailNonblank(image.alt) ?? prontoDetailNonblank(image.filename)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        Group {
            if let data = loadedData ?? services.cachedTaskImageData(hostId: hostId, taskId: taskId, mediaId: image.id),
               let swiftUIImage = ProntoPlatformMedia.image(from: data) {
                imageTile(swiftUIImage, shape: shape)
            } else if isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    if let caption = captionText {
                        Text(verbatim: caption)
                            .font(.caption)
                            .foregroundStyle(RelayColors.inkSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: cardWidth ?? .infinity, minHeight: 120, maxHeight: maxHeight)
                .background(RelayColors.surfaceSunken, in: shape)
                .overlay {
                    shape.strokeBorder(RelayColors.hairline, lineWidth: 1).allowsHitTesting(false)
                }
            } else {
                unavailableTile(shape: shape)
            }
        }
        .frame(width: cardWidth)
        .task(id: "\(hostId)/\(taskId)/\(image.id)/\(reloadToken)") {
            await loadImage()
        }
    }

    @ViewBuilder
    private func imageTile(_ swiftUIImage: Image, shape: RoundedRectangle) -> some View {
        let content = swiftUIImage
            .resizable()
            .scaledToFit()
            .frame(maxWidth: cardWidth ?? .infinity, maxHeight: maxHeight)
            .frame(maxWidth: .infinity)
            .background(RelayColors.surfaceSunken)
            .clipShape(shape)
            .overlay(alignment: .bottomLeading) {
                if let caption = captionText {
                    Text(verbatim: caption)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(RelayColors.inkPrimary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RelayColors.surface.opacity(colorScheme == .dark ? 0.88 : 0.94), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(RelayColors.hairline, lineWidth: 1).allowsHitTesting(false)
                        }
                        .padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isInteractive {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                        .padding(7)
                        .background(RelayColors.surface.opacity(colorScheme == .dark ? 0.88 : 0.94), in: Circle())
                        .overlay {
                            Circle().strokeBorder(RelayColors.hairline, lineWidth: 1).allowsHitTesting(false)
                        }
                        .padding(8)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                shape.strokeBorder(RelayColors.hairline, lineWidth: 1).allowsHitTesting(false)
            }

        if isInteractive {
            Button(action: onOpen) {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel(captionText ?? "Agent screenshot")
            .accessibilityHint("Opens full-screen zoomable preview.")
            .accessibilityIdentifier("pronto.detail.mediaItem.\(image.id)")
        } else {
            content
        }
    }

    private func unavailableTile(shape: RoundedRectangle) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(RelayColors.inkSecondary)
                .accessibilityHidden(true)

            Text(verbatim: captionText ?? "Image unavailable")
                .font(.caption.weight(.medium))
                .foregroundStyle(RelayColors.inkPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            if let loadError {
                Text(verbatim: loadError)
                    .font(.caption2)
                    .foregroundStyle(RelayColors.inkSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }

            if isInteractive {
                Button {
                    reloadToken += 1
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(RelaySecondaryButtonStyle(compact: true))
            }
        }
        .padding(14)
        .frame(maxWidth: cardWidth ?? .infinity, minHeight: 130)
        .background(RelayColors.surfaceSunken, in: shape)
        .overlay {
            shape.strokeBorder(RelayColors.hairline, lineWidth: 1).allowsHitTesting(false)
        }
    }

    private func loadImage() async {
        if let cached = services.cachedTaskImageData(hostId: hostId, taskId: taskId, mediaId: image.id) {
            loadedData = cached
            loadError = nil
            return
        }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            loadedData = try await services.fetchTaskImageData(hostId: hostId, taskId: taskId, mediaId: image.id)
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}

/// Full-screen zoomable lightbox viewer with pill controls for agent-produced screenshots.
struct ProntoImageLightboxSheet: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let image: TimelineImage
    let hostId: String
    let taskId: String

    @State private var data: Data?
    @State private var loadError: String?
    @State private var scale: CGFloat = 1
    @GestureState private var pinchScale: CGFloat = 1
    @State private var copied = false

    private var titleText: String {
        prontoDetailNonblank(image.alt) ?? prontoDetailNonblank(image.filename) ?? "Screenshot"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.opacity(0.94).ignoresSafeArea()

                if let data, let swiftUIImage = ProntoPlatformMedia.image(from: data) {
                    GeometryReader { proxy in
                        let effectiveScale = min(max(scale * pinchScale, 1), 4)
                        let baseWidth = max(proxy.size.width - 24, 100)
                        let baseHeight = max(proxy.size.height - 24, 100)

                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            swiftUIImage
                                .resizable()
                                .scaledToFit()
                                .frame(width: baseWidth * effectiveScale, height: baseHeight * effectiveScale)
                                .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                                .contentShape(Rectangle())
                                .gesture(
                                    MagnifyGesture()
                                        .updating($pinchScale) { value, state, _ in
                                            state = value.magnification
                                        }
                                        .onEnded { value in
                                            scale = min(max(scale * value.magnification, 1), 4)
                                        }
                                )
                                .onTapGesture(count: 2) {
                                    withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                                        scale = scale > 1.2 ? 1 : 2.2
                                    }
                                }
                        }
                    }
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Unable to Load Image", systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(loadError)
                    }
                    .preferredColorScheme(.dark)
                } else {
                    ProgressView()
                        .tint(.white)
                }
            }
            .navigationTitle(titleText)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let data {
                        Button {
                            if ProntoPlatformMedia.copyImage(data: data) {
                                copied = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.4))
                                    copied = false
                                }
                            }
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .accessibilityIdentifier("pronto.detail.mediaLightbox.copy")
                    }

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Close image preview")
                    .accessibilityIdentifier("pronto.detail.mediaLightbox.close")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 500, idealHeight: 680)
        #endif
        .accessibilityIdentifier("pronto.detail.mediaLightbox")
        .task {
            if let cached = services.cachedTaskImageData(hostId: hostId, taskId: taskId, mediaId: image.id) {
                data = cached
                return
            }
            do {
                data = try await services.fetchTaskImageData(hostId: hostId, taskId: taskId, mediaId: image.id)
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}
