//
//  MessageMenuAccessTests.swift
//  FamilyConnectTests
//
//  The floating message menu at every text size and in every language, and
//  the message's way into it for VoiceOver (#137).
//
//  The menu was a fixed 220 × 44 pt, so a long translation or a larger
//  text size was cut. It is now measured from its words
//  (`FloatingMenuRows`), and the overlay still places it from that size
//  BEFORE layout — so the measured size must be the size SwiftUI then
//  draws. The tests below lay the real menu out and hold the two together,
//  at the default size and at the large accessibility sizes.
//
//  iOS ONLY, like the menu itself: the Mac draws native context menus.
//

#if os(iOS)

import SwiftUI
import Testing
import UIKit
@testable import FamilyConnect

@Suite("Message menu: sizes and VoiceOver")
@MainActor
struct MessageMenuAccessTests {
    typealias Row = FloatingMenuRows.Row

    // MARK: - Measured rows

    @Test("short words keep the menu it always was: 220 wide, 44 a row")
    func shortWordsKeepTheOldMenu() {
        let rows = FloatingMenuRows([Row(title: "Reply"), Row(title: "Copy")])
        #expect(rows.width == 220)
        #expect(rows.heights == [44, 44])
        #expect(rows.size == CGSize(width: 220, height: 89))
        #expect(!rows.scrolls)
        #expect(FailedMessageMenu.size() == CGSize(width: 220, height: 89))
    }

    @Test("a long word widens the menu instead of being cut")
    func aLongWordWidensTheMenu() {
        // German's Playback Speed, with its value beside it.
        let rows = FloatingMenuRows([
            Row(title: "Antworten"),
            Row(title: "Wiedergabegeschwindigkeit", trailing: "1,5×"),
        ])
        #expect(rows.width > 220)
        #expect(rows.heights == [44, 44], "and it stays one line")
        let alone = FloatingMenuRows([Row(title: "Wiedergabegeschwindigkeit", trailing: "1,5×")])
        #expect(alone.width == rows.width, "the widest row decides")
    }

    @Test("past the screen the words wrap, and the row is taller")
    func pastTheScreenTheWordsWrap() {
        let long = "Пожаловаться на этот ответ…"
        let free = FloatingMenuRows([Row(title: long)])
        let narrow = FloatingMenuRows([Row(title: long)], maxWidth: 160)
        #expect(narrow.width == 160)
        #expect(narrow.heights[0] > free.heights[0])
        // A file's own name truncates by design, in the middle: one line.
        let name = FloatingMenuRows([Row(title: long, wraps: false)], maxWidth: 160)
        #expect(name.heights == [44])
    }

    @Test("a larger text size makes larger rows, and too many of them scroll")
    func largerTextMakesLargerRows() {
        let words = ["Reply", "View Thread", "Edit", "Copy", "Add to Family Facts", "Share",
                     "Save to Photos", "Save to Files"].map { Row(title: $0) }
        let normal = FloatingMenuRows(words)
        let large = FloatingMenuRows(words, typeSize: .accessibility3)
        #expect(large.heights.allSatisfy { $0 > 44 })
        #expect(large.width > normal.width)
        #expect(large.icon > normal.icon, "the icon column grows with the words")
        // The phone's room, not the rows', decides: and they scroll.
        let capped = FloatingMenuRows(words, typeSize: .accessibility5, maxWidth: 374, maxHeight: 400)
        #expect(capped.height == 400)
        #expect(capped.naturalHeight > 400)
        #expect(capped.scrolls)
        #expect(capped.width == 374)
    }

    @Test("the assistant's longer Report row is measured with its own words")
    func theAssistantsReportRowIsMeasured() {
        let member = MessageContextMenu.size(
            canReply: false, canCopy: false, canReport: true, page: .safety, canShare: false)
        let assistant = MessageContextMenu.size(
            canReply: false, canCopy: false, canReport: true, reportsAssistant: true,
            page: .safety, canShare: false)
        #expect(member.height == assistant.height, "the same rows")
        #expect(assistant.width >= member.width)
    }

    // MARK: - The size it is placed by is the size it is drawn at

    /// The menu laid out by SwiftUI, at the text size given.
    private func laidOut(_ view: some View, typeSize: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, typeSize))
        return host.sizeThatFits(in: CGSize(width: 2000, height: 4000))
    }

    @Test(
        "the measured menu is the drawn menu",
        arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility2, .accessibility5])
    func theMeasuredMenuIsTheDrawnMenu(typeSize: DynamicTypeSize) {
        let menu = MessageContextMenu(
            onReply: {}, onEdit: {}, onCopy: {}, onShare: {},
            canViewThread: true, canEdit: true, canAddFact: true)
        let measured = MessageContextMenu.size(
            canReply: true, canViewThread: true, canEdit: true, canAddFact: true,
            typeSize: typeSize)
        let drawn = laidOut(menu, typeSize: typeSize)
        #expect(drawn.width == measured.width, "\(typeSize)")
        #expect(abs(drawn.height - measured.height) <= 1, "\(typeSize): drawn \(drawn), measured \(measured)")

        let failed = laidOut(FailedMessageMenu(onRetry: {}, onDelete: {}), typeSize: typeSize)
        let failedMeasured = FailedMessageMenu.size(typeSize: typeSize)
        #expect(failed.width == failedMeasured.width)
        #expect(abs(failed.height - failedMeasured.height) <= 1, "\(typeSize)")
    }

    @Test("a voice message's menu, with its speed beside the words, is measured as drawn")
    func theSpeedRowIsMeasuredAsDrawn() {
        let menu = MessageContextMenu(
            onReply: {}, onEdit: {}, onCopy: {}, onShare: {},
            isRecording: true, offersSpeed: true, speedLabel: VoicePlaybackSpeed.label(1.5),
            fileChoices: [])
        let measured = MessageContextMenu.size(canReply: true, isRecording: true, offersSpeed: true)
        let drawn = laidOut(menu, typeSize: .large)
        #expect(drawn.width == measured.width)
        #expect(abs(drawn.height - measured.height) <= 1)
    }

    @Test("rows that would not fit the room scroll inside it")
    func rowsThatDoNotFitScroll() {
        let menu = MessageContextMenu(
            onReply: {}, onEdit: {}, onCopy: {}, onShare: {},
            canViewThread: true, canEdit: true, canAddFact: true, maxHeight: 300)
        let measured = MessageContextMenu.size(
            canReply: true, canViewThread: true, canEdit: true, canAddFact: true,
            typeSize: .accessibility5, maxHeight: 300)
        #expect(measured.height == 300)
        #expect(laidOut(menu, typeSize: .accessibility5).height == 300)
    }

    // MARK: - VoiceOver

    /// Every accessibility element under `root`, depth first.
    private func elements(under root: NSObject) -> [NSObject] {
        var found: [NSObject] = []
        func walk(_ node: NSObject) {
            if node.isAccessibilityElement { found.append(node) }
            if let children = node.accessibilityElements as? [NSObject] {
                children.forEach(walk)
            } else {
                let count = node.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    for index in 0..<count {
                        if let child = node.accessibilityElement(at: index) as? NSObject { walk(child) }
                    }
                }
            }
            if let view = node as? UIView { view.subviews.forEach(walk) }
        }
        walk(root)
        return found
    }

    private func message(serverID: Int64?, state: MessageStatus) -> MessageSnapshot {
        MessageSnapshot(
            localID: "local-1",
            serverID: serverID,
            chatID: 42,
            senderID: 8,
            body: "Dinner at seven",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            state: state,
            replyTo: nil,
            attachment: nil,
            attachments: [],
            poll: nil)
    }

    /// SwiftUI builds its accessibility elements only for an assistive
    /// client, and a test process has none: this tells the accessibility
    /// runtime that one is attached (the switch UI automation uses), for as
    /// long as `body` runs. Test-only SPI — the app never calls it.
    private func withAccessibilityClient<T>(_ body: () throws -> T) rethrows -> T {
        typealias Switch = @convention(c) (Bool) -> Void
        let set = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
            .flatMap { dlsym($0, "_AXSSetAutomationEnabled") }
            .map { unsafeBitCast($0, to: Switch.self) }
        set?(true)
        defer { set?(false) }
        return try body()
    }

    /// The real bubble, hosted in a window and laid out, and the names of
    /// the custom actions VoiceOver offers on its elements.
    private func actionNames(
        for snapshot: MessageSnapshot, onLongPress: @escaping () -> Void = {}
    ) -> [(name: String, action: UIAccessibilityCustomAction)] {
        let bubble = MessageBubbleView(
            message: snapshot,
            isMine: false,
            showsSenderName: false,
            senderName: nil,
            isRead: true,
            memberNames: [7: "You", 8: "Anna"],
            currentUserID: 7,
            onLongPress: onLongPress)
            .frame(width: 390)
            .environment(LinkPreviewLoader())
            .environment(
                AttachmentStore(
                    api: APIClient(serverURL: URL(string: "https://attachments.invalid")),
                    directory: URL(fileURLWithPath: NSTemporaryDirectory())
                        .appendingPathComponent("menu-access-\(UUID().uuidString)")))
            .environment(AvatarStore(api: APIClient(serverURL: URL(string: "https://avatars.invalid"))))
        let host = UIHostingController(rootView: bubble)
        let canvas = CGRect(x: 0, y: 0, width: 390, height: 300)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: canvas)
        window.frame = canvas
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        return withAccessibilityClient {
            for _ in 0..<3 {
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            return elements(under: host.view).flatMap { element in
                (element.accessibilityCustomActions ?? []).map { (name: $0.name, action: $0) }
            }
        }
    }

    @Test("VoiceOver offers Message actions on a message, and it opens the menu")
    func voiceOverOffersMessageActions() throws {
        var opened = 0
        let actions = actionNames(for: message(serverID: 1338, state: .sent)) { opened += 1 }
        let name = String(localized: "Message actions")
        let found = try #require(
            actions.first { $0.name == name },
            "no Message actions among \(actions.map(\.name))")
        if let handler = found.action.actionHandler {
            #expect(handler(found.action))
        } else {
            let target = try #require(found.action.target as? NSObject)
            target.perform(found.action.selector, with: found.action)
        }
        #expect(opened == 1, "the action is the long press")
    }

    @Test("a failed message offers it too: its menu is Try Again and Delete")
    func aFailedMessageOffersIt() {
        let actions = actionNames(for: message(serverID: nil, state: .failed))
        #expect(actions.contains { $0.name == String(localized: "Message actions") })
    }

    @Test("a message still being sent has no menu, so no action")
    func aSendingMessageHasNone() {
        let actions = actionNames(for: message(serverID: nil, state: .pending))
        #expect(!actions.contains { $0.name == String(localized: "Message actions") })
    }
}

#endif
