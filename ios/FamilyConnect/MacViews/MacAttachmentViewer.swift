//
//  MacAttachmentViewer.swift
//  FamilyConnect
//
//  A message's photos and videos at full size, in their own window, one
//  at a time with arrows between them.
//
//  The Mac's Save and Share are the platform's own, not the phone's: an
//  NSSavePanel puts the file wherever the person wants it (which is what
//  "save" means on a Mac — there is no single gallery), and
//  NSSharingServicePicker is the same menu every other Mac app shows. Both
//  are MacAttachmentExport's (#183): ⌘S, the panel opening in Downloads
//  with the shared rule's name, "Saved" with Show in Finder afterwards, and
//  the share menu hanging from its button.
//  That is why this is not the iOS viewer with conditionals. Paging is
//  the Mac's idiom too: toolbar arrows and the arrow keys, not a swipe —
//  a Mac window has no pages to drag between.
//

#if os(macOS)

import AVKit
import AppKit
import SwiftUI

struct MacAttachmentViewer: View {
    /// Where the window opened: the message's media and the clicked one.
    /// Copied into state so the arrows move the view, not the window's
    /// key (FamilyConnectApp explains why the key holds the index).
    @State private var album: AttachmentAlbum

    @Environment(ChatSyncCoordinator.self) private var coordinator
    @Environment(AttachmentStore.self) private var store

    @State private var busy = false
    /// Set when a save or a share fails, so the refusal is visible rather
    /// than silent.
    @State private var failure: Failure?
    /// The file just saved, for "Saved" and Show in Finder.
    @State private var saved: URL?

    @State private var copying = false
    @State private var checkedCopy: (source: CopySource, availability: MacAttachmentImageCopy.Availability)?

    private struct CopySource: Equatable {
        let id: Int64
        let version: Int
    }

    /// What the alert says: which door failed, and why.
    private struct Failure {
        let title: String
        let reason: String?
    }

    init(album: AttachmentAlbum) {
        _album = State(initialValue: album)
    }

    private var attachment: AttachmentDTO { album.current }

    private var copySource: CopySource? {
        guard attachment.kind == AttachmentDTO.Kind.photo,
              !attachment.sticker, !attachment.animation else { return nil }
        return CopySource(id: attachment.id, version: store.version(id: attachment.id))
    }

    private func checkCopy(_ source: CopySource?) async {
        guard let source,
              let availability = await MacAttachmentImageCopy.availability(id: source.id, store: store),
              !Task.isCancelled else { return }
        checkedCopy = (source, availability)
    }

    private func copyImage(_ source: CopySource) {
        guard !copying else { return }
        copying = true
        Task {
            let result = await MacAttachmentImageCopy.copy(id: source.id, store: store, to: .general)
            if checkedCopy?.source == source, result != .copied {
                checkedCopy = (source, result == .animated ? .animated : .unavailable)
            }
            copying = false
        }
    }

    /// "2 of 5" while there is somewhere to page; the item's own name when
    /// there is not, as the window has always been titled.
    private var title: String {
        guard album.count > 1 else { return attachment.displayName }
        return String(
            localized: "\(album.index + 1) of \(album.count)",
            comment: "Which photo of an album is being looked at: the first number is its position, the second the album's size.")
    }

    var body: some View {
        let source = copySource
        let availability = source == checkedCopy?.source ? checkedCopy?.availability : nil
        MacAttachmentViewerMedia(attachment: attachment)
            // A page turn resets zoom and scroll position.
            .id(album.index)
            .frame(minWidth: 480, minHeight: 360)
            .navigationTitle(title)
            .overlay(alignment: .bottom) {
                if let saved {
                    MacSavedNotice(url: saved)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 16)
                        .transition(.opacity)
                        // Long enough to reach Show in Finder; a confirmation
                        // that stays forever is one more thing to close.
                        .task(id: saved) {
                            try? await Task.sleep(for: .seconds(8))
                            if self.saved == saved { self.saved = nil }
                        }
                }
            }
            .alert(failure?.title ?? "",
                   isPresented: Binding(get: { failure != nil },
                                        set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) { failure = nil }
            } message: {
                if let reason = failure?.reason { Text(verbatim: reason) }
            }
            .toolbar {
                if let source, availability == .still || availability == .unavailable {
                    ToolbarItem {
                        Button { copyImage(source) } label: {
                            Label("Copy Image", systemImage: "document.on.document")
                        }
                        .help("Copy Image")
                        .disabled(availability != .still || copying)
                    }
                }
                ToolbarItem {
                    if busy { ProgressView().controlSize(.small) }
                }
                if album.count > 1 {
                    ToolbarItem {
                        Button {
                            album = album.previous()
                        } label: {
                            Label("Previous", systemImage: "chevron.left")
                        }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled(!album.hasPrevious)
                        .help("Previous")
                    }
                    ToolbarItem {
                        Button {
                            album = album.next()
                        } label: {
                            Label("Next", systemImage: "chevron.right")
                        }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(!album.hasNext)
                        .help("Next")
                    }
                }
                ToolbarItem {
                    Button {
                        run(.save)
                    } label: {
                        Label("Save…", systemImage: "square.and.arrow.down")
                    }
                    // The Mac's own key for it, as in every other app.
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(busy)
                    .help("Save a copy")
                }
                ToolbarItem {
                    Button {
                        run(.share)
                    } label: {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(busy)
                    .help("Share")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if availability == .unavailable {
                    Text("Full image unavailable")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
            .background {
                if let source, availability == .still || availability == .unavailable {
                    MacViewerCopyShortcut(menuEnabled: availability == .still && !copying,
                                          copyImage: { copyImage(source) })
                }
            }
            .task(id: source) { await checkCopy(source) }
    }

    /// Save… or Share… the page that is up when the button is clicked,
    /// even if the person pages on while the bytes are fetched. The name is
    /// the shared rule's (#138): the album holds every photo, video and GIF
    /// of the message, so it numbers them as the message's menu does.
    private func run(_ action: MacAttachmentExport.Action) {
        let attachment = attachment
        let name = AttachmentSaving.fileName(
            for: attachment, in: album.items, sentAt: album.sentAt ?? .now)
        let anchor = MacAttachmentExport.Anchor.here()
        Task {
            let outcome = await MacAttachmentExport.perform(
                action, on: attachment, named: name, from: anchor,
                coordinator: coordinator, busy: { busy = $0 })
            switch outcome {
            case .saved(let url):
                withAnimation { saved = url }
            case .failed(let reason):
                failure = action == .save
                    ? Failure(title: String(localized: "Couldn't save that file"), reason: reason)
                    : Failure(title: reason, reason: nil)
            case .cancelled, .handedOver:
                break
            }
        }
    }
}

/// Keep image loading in its own view so publishing a Copy result does not
/// redraw the image and start another fetch after a transient failure.
private struct MacAttachmentViewerMedia: View {
    let attachment: AttachmentDTO

    @Environment(AttachmentStore.self) private var store

    /// 1 = the whole picture fits the window. Above that it is scrollable.
    @State private var zoom: CGFloat = 1
    /// Where the last pinch ended: a MagnifyGesture's magnification is
    /// relative to the pinch's start, so used as the zoom itself every
    /// pinch snapped the picture back to 1x before growing again.
    @State private var pinchBase: CGFloat = 1

    var body: some View {
        if attachment.isAnimation {
            // An animation (#96): larger, playing, muted and looping, with
            // no player controls. Keyed by its attachment, as the video
            // player is, so paging away stops it.
            AnimationViewerPlayer(attachment: attachment)
                .id(attachment.id)
        } else if attachment.isVideo {
            MacVideoPlayer(attachment: attachment)
        } else if let image = store.image(id: attachment.id, preview: false)
            ?? store.image(id: attachment.id, preview: true) {
            // The picture is sized to the WINDOW, times the zoom — which is
            // what makes 1x show all of it. Left to its own ideal size
            // inside a ScrollView (which is what `.aspectRatio(.fit)` plus
            // an infinite frame amounts to), a 4000px photo lays itself out
            // at 4000px and the window shows a corner of it.
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            width: geometry.size.width * zoom,
                            height: geometry.size.height * zoom)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { zoom = min(max(pinchBase * $0.magnification, 1), 6) }
                                .onEnded { _ in pinchBase = zoom })
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.15)) {
                                zoom = zoom > 1 ? 1 : 2
                                pinchBase = zoom
                            }
                        }
                }
                // Scrollable only when there is something to scroll to.
                .scrollDisabled(zoom <= 1)
            }
            .background(Color.black.opacity(0.85))
        } else if store.isGone(id: attachment.id) {
            // The server has neither size any more: said, not a spinner
            // that never stops (#213).
            ContentUnavailableView("Attachment unavailable", systemImage: "photo")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// AVKit's own player view, wrapped for SwiftUI.
///
/// NOT SwiftUI's `VideoPlayer`, and that is a crash fix rather than a
/// preference: on macOS `VideoPlayer` is itself an `NSViewRepresentable`
/// living in `_AVKit_SwiftUI`, and building it aborted the app in the Swift
/// runtime — `getSuperclassMetadata` fatal-errored while instantiating its
/// generic metadata, before a single frame was decoded. The crash report
/// is unambiguous: `NSViewRepresentable._makeView` →
/// `PlatformViewRepresentableFeature.modifyViewOutputs` →
/// `swift_getAssociatedTypeWitness` → `_AVKit_SwiftUI` → `abort()`.
///
/// `AVPlayerView` is what a Mac video player is anyway: real transport
/// controls, Picture in Picture and full-screen, none of which SwiftUI's
/// wrapper exposes on this platform.
private struct MacPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    /// Drop the player when the view goes, or the stream keeps running
    /// behind a closed window.
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

/// Streams with the session token attached, like the iOS player. Keyed by
/// its attachment in the viewer, so paging away from a clip tears this
/// down (`onDisappear`) and the stream stops with the page.
private struct MacVideoPlayer: View {
    let attachment: AttachmentDTO

    @Environment(ChatSyncCoordinator.self) private var coordinator
    /// Same loader as the iOS page, for the same reason: the stream URL
    /// comes from the API actor, so building the player suspends. This
    /// view has only ONE reason to start (it appears), so it cannot
    /// double-start the way the iOS pager can — but the other half of the
    /// problem is entirely real here. The viewer is keyed by attachment,
    /// so a fast arrow-key page turn or closing the window tears this down
    /// while the load is suspended, and the load must be abandoned rather
    /// than hand a playing player to a window that has gone. Keeping the
    /// two platforms on one loader is also how this stays fixed: only the
    /// macOS build compiles this file.
    @State private var stream = AttachmentStreamPlayer()

    var body: some View {
        Group {
            if let player = stream.player {
                MacPlayerSurface(player: player)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            stream.start(attachment: attachment.id, from: coordinator.api)
        }
        .onDisappear {
            stream.stop()
        }
    }
}

#endif
