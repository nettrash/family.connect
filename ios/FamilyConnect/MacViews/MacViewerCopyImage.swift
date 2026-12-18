#if os(macOS)
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum MacAttachmentImageCopy {
    enum Availability: Equatable {
        case still, animated, unavailable
    }

    enum Result: Equatable {
        case copied, animated, unavailable
    }

    static func availability(id: Int64, store: AttachmentStore) async -> Availability? {
        // The viewer starts the fetch. Wait for it without requesting bytes
        // again, including after a transient failure that leaves the version unchanged.
        while !Task.isCancelled {
            if store.isFetching(id: id, preview: false) {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return nil
                }
                continue
            }

            let version = store.version(id: id)
            let bytes = await store.cachedBytes(id: id)
            guard !Task.isCancelled else { return nil }
            // A fetch can start or finish during the disk read.
            guard !store.isFetching(id: id, preview: false), store.version(id: id) == version else { continue }
            guard let bytes else { return .unavailable }
            return await inspect(bytes)
        }
        return nil
    }

    static func copy(id: Int64, store: AttachmentStore, to pasteboard: NSPasteboard) async -> Result {
        guard let bytes = await store.cachedBytes(id: id) else { return .unavailable }
        let (availability, png) = await encodeStillPNG(bytes)
        if availability == .animated { return .animated }
        guard let png else { return .unavailable }

        // Give the pasteboard data now. Reading it later needs no viewer.
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return .unavailable }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item]) ? .copied : .unavailable
    }

    @concurrent
    private static func inspect(_ bytes: Data) async -> Availability {
        classify(bytes).0
    }

    private nonisolated static func classify(_ bytes: Data) -> (Availability, CGImageSource?) {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else {
            return (.unavailable, nil)
        }
        let count = CGImageSourceGetCount(source)
        if count > 1 && StickerPack.isAnimated(bytes) { return (.animated, nil) }
        guard count == 1, CGImageSourceGetStatus(source) == .statusComplete else {
            return (.unavailable, nil)
        }
        return (.still, source)
    }

    @concurrent
    private static func encodeStillPNG(_ bytes: Data) async -> (Availability, Data?) {
        let (availability, source) = classify(bytes)
        guard let source,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { return (availability, nil) }

        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { return (.unavailable, nil) }
        CGImageDestinationAddImage(destination, image, nil)
        return (.still, CGImageDestinationFinalize(destination) ? png as Data : nil)
    }
}

/// The attachment window answers native Edit > Copy after its own views.
/// The key monitor also handles Cmd+C when a toolbar control takes the key.
struct MacViewerCopyShortcut: NSViewRepresentable {
    let menuEnabled: Bool
    let copyImage: () -> Void

    func makeNSView(context: Context) -> Observer { Observer() }

    func updateNSView(_ view: Observer, context: Context) {
        view.responder.menuEnabled = menuEnabled
        view.responder.copyImage = copyImage
    }

    static func dismantleNSView(_ view: Observer, coordinator: ()) {
        view.detach()
    }

    final class CopyResponder: NSResponder, NSUserInterfaceValidations {
        weak var window: NSWindow?
        var menuEnabled = false
        var copyImage: () -> Void = {}

        var canHandleCopy: Bool {
            guard let window, window.isKeyWindow else { return false }
            return !(window.firstResponder is NSTextView)
        }

        @objc func copy(_ sender: Any?) {
            if menuEnabled && canHandleCopy { copyImage() }
        }

        func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            item.action == #selector(copy(_:)) && menuEnabled && canHandleCopy
        }
    }

    final class Observer: NSView {
        let responder = CopyResponder()
        // NSResponder.nextResponder is unretained.
        private weak var previousResponder: NSResponder?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            previousResponder = window.nextResponder
            responder.window = window
            responder.nextResponder = previousResponder
            window.nextResponder = responder
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, responder.canHandleCopy, event.window === responder.window,
                      event.modifierFlags.intersection([.shift, .control, .option, .command]) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "c"
                else { return event }
                if !event.isARepeat { responder.copyImage() }
                return nil
            }
        }

        func detach() {
            if let window = responder.window, window.nextResponder === responder {
                window.nextResponder = previousResponder
            }
            responder.window = nil
            responder.nextResponder = nil
            previousResponder = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
