//
//  MacFileMenuTests.swift
//  FamilyConnectTests
//
//  #137 m8: ⌘N is File ▸ New Chat, ⇧⌘N New Group, ⌥⌘N New Window, and
//  Window ▸ Board has ⇧⌘B.
//
//  These read the REAL menu bar — the one SwiftUI built for the app hosting
//  this bundle — because the thing at stake is not a rule this file could
//  restate. The #52 launch safety net (LaunchWindowBackstop) and the menu bar
//  icon (#80, MacMenuBar.openNewMain) open a main window by pressing File ▸
//  New Window from AppKit, found by its shortcut. Before #137 that item was
//  SwiftUI's own; now it is a Button in MacFileCommands, and only the live
//  menu can say that SwiftUI gave it the ⌥⌘N the lookup expects, and that
//  pressing it from AppKit still opens a window.
//

#if os(macOS)

import AppKit
import Testing
@testable import FamilyConnect

@MainActor
@Suite(.serialized)
struct MacFileMenuTests {

    /// The app's menu bar once SwiftUI has put the File menu in it.
    private func mainMenu() async throws -> NSMenu {
        for _ in 0..<50 {
            if let menu = NSApp.mainMenu, LaunchWindowBackstop.newWindowMenuItem(in: menu) != nil {
                return menu
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try #require(NSApp.mainMenu, "the test host has no menu bar")
    }

    /// The one item with `key` and ⇧⌘, however AppKit spells a shifted key:
    /// as the lowercase key with Shift in the mask, or as the uppercase key.
    private func shiftCommandItem(_ key: String, in menu: NSMenu) -> NSMenuItem? {
        var found: [NSMenuItem] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                let mask = item.keyEquivalentModifierMask
                if (item.keyEquivalent == key && mask == [.command, .shift])
                    || (item.keyEquivalent == key.uppercased() && mask.subtracting(.shift) == .command)
                {
                    found.append(item)
                }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(menu)
        return found.count == 1 ? found[0] : nil
    }

    @Test("⌥⌘N is New Window, one item the safety net can find, and ⌘N is New Chat")
    func newWindowKeepsADoor() async throws {
        let menu = try await mainMenu()
        let newWindow = try #require(
            LaunchWindowBackstop.newWindowMenuItem(in: menu),
            "no single ⌥⌘N item with an action: #52's backstop would fall back to LaunchServices")
        let newChat = try #require(
            LaunchWindowBackstop.commandItem(key: "n", in: menu), "no single ⌘N item")
        #expect(newChat !== newWindow)
        #expect(newWindow.title == String(localized: "New Window"))
        #expect(newChat.title == String(localized: "New Chat"))
    }

    /// Every item whose key is `key` in either case, and the menu each sits
    /// in — what a failure needs to say.
    private func describeItems(_ key: String, in menu: NSMenu) -> String {
        var lines: [String] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if item.keyEquivalent.lowercased() == key {
                    lines.append(
                        "\(menu.title) ▸ \(item.title) key=\(item.keyEquivalent) "
                            + "mask=\(item.keyEquivalentModifierMask.rawValue) action=\(item.action.map(NSStringFromSelector) ?? "nil")")
                }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(menu)
        let window = NSApp.windowsMenu?.items.map { "\($0.title)[\($0.keyEquivalent)]" } ?? []
        return "items: \(lines); Window menu: \(window)"
    }

    /// Each menu as it is just before it shows: a menu with a delegate is
    /// filled in by `menuNeedsUpdate`, which AppKit calls when the menu opens
    /// and before it looks up a key equivalent in it.
    private func fillMenus(_ menu: NSMenu) {
        for item in menu.items {
            guard let submenu = item.submenu else { continue }
            submenu.delegate?.menuNeedsUpdate?(submenu)
            submenu.update()
            fillMenus(submenu)
        }
    }

    @Test("⇧⌘N is New Group and ⇧⌘B opens the Board")
    func shiftedShortcuts() async throws {
        let menu = try await mainMenu()
        #expect(shiftCommandItem("n", in: menu)?.title == String(localized: "New Group"))
        let before = describeItems("b", in: menu)
        fillMenus(menu)
        #expect(
            shiftCommandItem("b", in: menu)?.title == String(localized: "Board"),
            Comment(rawValue: "before filling: \(before) — after: \(describeItems("b", in: menu))"))
    }

    @Test("pressing New Window from AppKit opens a main window, as the safety net does")
    func newWindowOpensAMainWindow() async throws {
        let item = try #require(LaunchWindowBackstop.newWindowMenuItem(in: try await mainMenu()))
        let action = try #require(item.action)
        let before = Set(NSApp.windows.filter(MacMenuBar.isMain).map(ObjectIdentifier.init))

        // Exactly what LaunchWindowBackstop.start and MacMenuBar.openNewMain do.
        #expect(NSApp.sendAction(action, to: item.target, from: item))

        var opened: NSWindow?
        for _ in 0..<50 where opened == nil {
            opened = NSApp.windows.first { MacMenuBar.isMain($0) && !before.contains(ObjectIdentifier($0)) }
            if opened == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let window = try #require(opened, "File ▸ New Window opened no main window within 5 s")
        window.close()
    }

    @Test("a File menu request is taken once, by one window, and the newest wins")
    func requestsAreTakenOnce() {
        let requests = MacMainWindowRequests()
        requests.ask(.newGroup)
        requests.ask(.newChat)
        #expect(requests.take() == .newChat)
        #expect(requests.take() == nil)
        #expect(requests.pending == nil)
    }
}

#endif
