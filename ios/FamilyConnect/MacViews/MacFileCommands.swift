//
//  MacFileCommands.swift
//  FamilyConnect
//
//  File ▸ New Chat ⌘N, New Group ⇧⌘N and New Window ⌥⌘N (#137 m8).
//
//  ⌘N used to be SwiftUI's own New Window, which opened a second main
//  window — the one thing nobody pressing ⌘N in a chat app wants. ⌘N is New
//  Message in Mail and Messages, and the iPad's New Chat already carried it
//  as "the Mac's shortcut". New Window keeps a shortcut, ⌥⌘N, Mail's New
//  Viewer Window — and that shortcut is load-bearing: the launch safety net
//  (#52, LaunchWindowBackstop) and the menu bar icon (#80, MacMenuBar) press
//  this item to open a main window, and find it by ⌥⌘N because its title is
//  localized and its action selector is SwiftUI's.
//
//  New Chat and New Group belong to the MAIN window — its selection is
//  where the chat they make opens — whichever window is key when they are
//  chosen. So the command leaves its request with MacMainWindowRequests and
//  brings the main window forward; MacChatView takes the request when it
//  can show it, which is also how a request made while that window is
//  hidden in the menu bar, or not open at all, still lands.
//

#if os(macOS)

import SwiftUI

/// File ▸ New Chat or New Group, waiting for a main window to show it.
@Observable
final class MacMainWindowRequests {
    static let shared = MacMainWindowRequests()

    enum Request: Equatable {
        case newChat
        case newGroup
    }

    /// The request no main window has taken yet; the newest wins.
    private(set) var pending: Request?

    func ask(_ request: Request) {
        pending = request
    }

    /// The pending request, cleared — one window takes it, once.
    func take() -> Request? {
        defer { pending = nil }
        return pending
    }
}

/// The File menu's first group, in place of SwiftUI's New Window.
struct MacFileCommands: Commands {
    /// Nil only when the store could not be opened.
    let session: AppSession?

    @FocusedValue(\.macRecorderOpen) private var recorderOpen
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { ask(.newChat) }
                .keyboardShortcut("n", modifiers: .command)
                // The key window's recorder owns it (#79, S8.3), as the
                // toolbar's New Group and Family are disabled under it.
                .disabled(recorderOpen == true)
            Button("New Group") { ask(.newGroup) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(recorderOpen == true)
            Divider()
            Button("New Window") { openWindow(id: MacWindow.main) }
                .keyboardShortcut(
                    "n", modifiers: EventModifiers(LaunchWindowBackstop.newWindowModifiers))
        }
    }

    /// Only in a family: signed out there is no main window to show it, and
    /// a request left pending would open New Chat after the next sign-in.
    private func ask(_ request: MacMainWindowRequests.Request) {
        guard session?.phase == .active else { return }
        MacMainWindowRequests.shared.ask(request)
        MacMenuBar.shared.showMainWindow()
    }
}

extension EventModifiers {
    /// The SwiftUI spelling of an AppKit shortcut's modifiers — so New
    /// Window's shortcut and the lookup that presses it are one constant.
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.control) { insert(.control) }
    }
}

#endif
