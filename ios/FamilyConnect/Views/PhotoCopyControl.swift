//
//  PhotoCopyControl.swift
//  FamilyConnect
//
//  Copies a still photo from the iOS viewer's full attachment cache.
//

#if os(iOS)
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum PhotoClipboard {
    enum Availability: Equatable {
        case checking
        case available
        case unavailable
        case animated
    }

    static func copy(id: Int64, from store: AttachmentStore, to pasteboard: UIPasteboard) async -> Bool {
        guard let data = await store.cachedBytes(id: id),
              let type = await stillImageType(data) else { return false }

        // An eager data item stays usable after the viewer and cache are gone.
        pasteboard.setItems([[type: data]], options: [.localOnly: true])
        return true
    }

    @concurrent
    static func availability(of data: Data?, isFetching: Bool = false) async -> Availability {
        guard let data else { return isFetching ? .checking : .unavailable }
        guard !StickerPack.isAnimated(data) else { return .animated }
        return await stillImageType(data, rejectAnimated: false) == nil ? .unavailable : .available
    }

    static func availability(id: Int64, in store: AttachmentStore) async -> Availability {
        // `AttachmentStore` intentionally publishes no change for an
        // unsettled transport failure. Wait for its existing request to end
        // so this selected-photo task can show Unavailable without making
        // `finish` redraw every viewer and restart the fetch while offline.
        while !Task.isCancelled {
            if store.isFetching(id: id, preview: false) {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return .checking
                }
                continue
            }

            let data = await store.cachedBytes(id: id)
            guard !Task.isCancelled else { return .checking }
            // A successful fetch can finish between the first status check
            // and the disk read. Recheck before deciding that the cache is
            // empty so the next iteration sees the completed bytes.
            if store.isFetching(id: id, preview: false) { continue }
            return await availability(of: data)
        }
        return .checking
    }

    @concurrent
    private static func stillImageType(_ data: Data, rejectAnimated: Bool = true) async -> String? {
        // The cache uses .jpg for every format. Check the bytes and reject a
        // damaged or animated file before replacing the pasteboard. Animation
        // classification uses the local container type, so static multi-image
        // containers stay valid.
        if rejectAnimated && StickerPack.isAnimated(data) { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 8,
              ] as CFDictionary) != nil else { return nil }
        return identifier
    }
}

struct PhotoCopyControl: View {
    let attachment: AttachmentDTO
    let messageMaxWidth: CGFloat

    @Environment(AttachmentStore.self) private var store
    @State private var copying = false
    @State private var feedback: Feedback?
    @State private var checkedAvailability: CheckedAvailability?

    private enum Feedback {
        case copied, unavailable

        var message: String {
            switch self {
            case .copied: String(localized: "Image copied")
            case .unavailable: String(localized: "Full image unavailable")
            }
        }
    }

    private struct AvailabilityKey: Equatable {
        let attachmentID: Int64
        let version: Int
    }

    private struct CheckedAvailability {
        let key: AvailabilityKey
        let value: PhotoClipboard.Availability
    }

    private var availabilityKey: AvailabilityKey {
        // Observe only this selected full entry. The asynchronous task reads
        // and classifies local bytes off the main actor; no filesystem stat
        // runs in the viewer's render path.
        AvailabilityKey(attachmentID: attachment.id, version: store.version(id: attachment.id))
    }

    var body: some View {
        let key = availabilityKey
        let availability = checkedAvailability?.key == key
            ? checkedAvailability?.value ?? .checking
            : .checking
        Group {
            if attachment.kind == AttachmentDTO.Kind.photo && !attachment.sticker && availability != .animated {
                let available = availability == .available
                Button(action: copy) {
                    Image(systemName: "document.on.document")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(available && !copying ? 1 : 0.45))
                        .padding(10)
                        .background(.black.opacity(0.45), in: Circle())
                        .contentShape(Circle().inset(by: -6))
                }
                .disabled(!available || copying)
                .accessibilityLabel("Copy Image")
                .accessibilityValue(availability == .unavailable ? Feedback.unavailable.message : "")
                .accessibilityIdentifier("attachment-viewer-copy-image")
                .task(id: feedback) {
                    guard feedback != nil else { return }
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { feedback = nil }
                }
            }
        }
        // Reserve the available space to the left of Save and Share. The
        // button itself stays trailing, while its message can wrap across
        // the reserved width instead of inheriting the icon's 36pt width.
        .frame(width: messageMaxWidth, alignment: .trailing)
        .overlay(alignment: .topTrailing) {
            let unavailable = availability == .unavailable ? Feedback.unavailable : nil
            if let message = (feedback ?? unavailable)?.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.8), in: Capsule())
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: messageMaxWidth, alignment: .trailing)
                    // Keep the message below the page count row as well as
                    // below the three-button action group.
                    .offset(y: 92)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task(id: key) {
            let result = await PhotoClipboard.availability(id: key.attachmentID, in: store)
            guard !Task.isCancelled else { return }
            checkedAvailability = CheckedAvailability(key: key, value: result)
        }
    }

    private func copy() {
        let id = attachment.id
        copying = true
        feedback = nil
        Task {
            let copied = await PhotoClipboard.copy(id: id, from: store, to: .general)
            let result: Feedback = copied ? .copied : .unavailable
            feedback = result
            copying = false
            AccessibilityNotification.Announcement(result.message).post()
        }
    }
}
#endif
