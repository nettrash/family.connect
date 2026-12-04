//
//  ReactionUsageTests.swift
//  FamilyConnectTests
//
//  The quick row's habits (#135): the counting rule, the list it yields,
//  where it is stored, and the capsule that has to hold the longer list.
//  The expected values are the shared vectors' (`reaction_usage` and
//  `capsule`, generated from web/text), written out here.
//

import CoreGraphics
import Foundation
import Testing
@testable import FamilyConnect

@Suite("Reaction usage")
struct ReactionUsageTests {
    private typealias Entry = ReactionUsage.Entry

    private func usage(_ pairs: [(String, UInt32)]) -> [Entry] {
        pairs.map { Entry(emoji: $0.0, count: $0.1) }
    }

    private let stored: [(String, UInt32)] = [("🚀", 1), ("🎉", 2), ("🔥", 9), ("🤖", 4), ("🌈", 3)]
    private let tied: [(String, UInt32)] = [("🚀", 1), ("🎉", 2), ("🔥", 2), ("🤖", 2), ("🌈", 2)]
    /// A bare U+2600, not an emoji, a quick reaction, a zero count, and the
    /// first one again in its catalogue spelling.
    private let dirty: [(String, UInt32)] = [
        ("\u{2600}", 3), ("x", 9), ("👍", 4), ("🚀", 0), ("\u{2600}\u{FE0F}", 7),
    ]

    @Test("a pick moves to the front with one more use")
    func countsAndMovesToFront() {
        #expect(ReactionUsage.usage([], with: "") == [])
        #expect(ReactionUsage.usage([], with: "🔥") == usage([("🔥", 1)]))
        #expect(ReactionUsage.usage(usage([("🔥", 1)]), with: "🔥") == usage([("🔥", 2)]))
        #expect(ReactionUsage.usage(usage([("🔥", 1)]), with: "🚀") == usage([("🚀", 1), ("🔥", 1)]))
        #expect(
            ReactionUsage.usage(usage(stored), with: "🔥")
                == usage([("🔥", 10), ("🚀", 1), ("🎉", 2), ("🤖", 4), ("🌈", 3)]))
        #expect(
            ReactionUsage.usage(usage(stored), with: "🚀")
                == usage([("🚀", 2), ("🎉", 2), ("🔥", 9), ("🤖", 4), ("🌈", 3)]))
        // A variant is stored as the catalogue spells it.
        #expect(
            ReactionUsage.usage(usage([("🔥", 1)]), with: "\u{2600}")
                == usage([("\u{2600}\u{FE0F}", 1), ("🔥", 1)]))
    }

    @Test("the quick set and anything outside the catalogue are never counted")
    func quickAndUnknownChangeNothing() {
        for picked in ["👍", "\u{2764}", "\u{2764}\u{FE0F}", "not emoji", ""] {
            #expect(ReactionUsage.usage([], with: picked) == [], "\(picked)")
            #expect(ReactionUsage.usage(usage(stored), with: picked) == usage(stored), "\(picked)")
        }
        #expect(ReactionUsage.usage(usage([("👍", 50), ("🚀", 1)]), with: "") == usage([("🚀", 1)]))
        #expect(
            ReactionUsage.usage(usage([("👍", 50), ("🚀", 1)]), with: "🔥")
                == usage([("🔥", 1), ("🚀", 1)]))
        #expect(ReactionUsage.quickExtras(usage([("👍", 50), ("🚀", 1)])) == ["🚀"])
    }

    @Test("stored junk is dropped: unknown, quick, zero, and a second entry")
    func cleansADirtyList() {
        let sun = "\u{2600}\u{FE0F}"
        #expect(ReactionUsage.usage(usage(dirty), with: "") == usage([(sun, 3)]))
        #expect(ReactionUsage.usage(usage(dirty), with: "👍") == usage([(sun, 3)]))
        #expect(ReactionUsage.usage(usage(dirty), with: "\u{2600}") == usage([(sun, 4)]))
        #expect(ReactionUsage.usage(usage(dirty), with: "🚀") == usage([("🚀", 1), (sun, 3)]))
        #expect(ReactionUsage.quickExtras(usage(dirty)) == [sun])
        // What comes out is exactly the catalogue's bytes, not an equal-looking string.
        #expect(
            ReactionUsage.usage(usage(dirty), with: "").map { Array($0.emoji.unicodeScalars) }
                == [Array(sun.unicodeScalars)])
    }

    @Test("a count saturates and the record is bounded")
    func saturatesAndIsBounded() throws {
        #expect(
            ReactionUsage.usage(usage([("🔥", .max)]), with: "🔥") == usage([("🔥", .max)]))
        #expect(
            ReactionUsage.usage(usage([("🔥", .max - 1)]), with: "🔥") == usage([("🔥", .max)]))

        let quick = Set(MessagePresentation.quickReactions)
        var seen: Set<String> = []
        let many = EmojiCatalog.categories.flatMap(\.emoji)
            .filter { !quick.contains($0) && ReactionEmojiSearch.catalogEmoji(for: $0) == $0 }
            .filter { seen.insert($0).inserted }
            .prefix(ReactionUsage.limit + 1)
            .map { Entry(emoji: $0, count: 2) }
        try #require(many.count == ReactionUsage.limit + 1)
        #expect(ReactionUsage.usage(many, with: "").count == ReactionUsage.limit)

        let picked = try #require(many.last).emoji
        let result = ReactionUsage.usage(many, with: picked)
        #expect(result.count == ReactionUsage.limit)
        #expect(result[0] == Entry(emoji: picked, count: 3))
        #expect(result[1] == many[0])
        // The pick took a place, so the oldest that still fitted is gone.
        #expect(!result.contains(many[ReactionUsage.limit - 1]))
    }

    @Test("the quick row adds the last used, then the three most used")
    func quickExtras() {
        #expect(ReactionUsage.quickExtras([]) == [])
        #expect(ReactionUsage.quickExtras(usage([("🔥", 1)])) == ["🔥"])
        #expect(ReactionUsage.quickExtras(usage(stored)) == ["🚀", "🔥", "🤖", "🌈"])
        // Used equally often: the more recent — earlier in the record — first.
        #expect(ReactionUsage.quickExtras(usage(tied)) == ["🚀", "🎉", "🔥", "🤖"])
        // A long tie is where an unstable sort would show.
        let level = EmojiCatalog.categories[0].emoji.prefix(20).map { Entry(emoji: $0, count: 5) }
        let cleaned = ReactionUsage.usage(level, with: "")
        #expect(ReactionUsage.quickExtras(level) == Array(cleaned.prefix(4).map(\.emoji)))
        #expect(ReactionUsage.quickExtras(cleaned).count == 1 + ReactionUsage.quickFrequent)
    }

    @Test("the capsule: quick set, then habits, then my own reaction")
    func capsuleEmojis() {
        let quick = MessagePresentation.quickReactions
        #expect(MessagePresentation.capsuleEmojis(mine: nil, extras: []) == quick)
        #expect(MessagePresentation.capsuleEmojis(mine: "❤️", extras: []) == quick)
        #expect(MessagePresentation.capsuleEmojis(mine: "🤖", extras: []) == quick + ["🤖"])
        #expect(MessagePresentation.capsuleEmojis(mine: nil, extras: ["🔥", "🎉"]) == quick + ["🔥", "🎉"])
        #expect(MessagePresentation.capsuleEmojis(mine: "❤️", extras: ["🔥", "🎉"]) == quick + ["🔥", "🎉"])
        #expect(
            MessagePresentation.capsuleEmojis(mine: "🤖", extras: ["🔥", "🎉"]) == quick + ["🔥", "🎉", "🤖"])
        #expect(MessagePresentation.capsuleEmojis(mine: "🎉", extras: ["🔥", "🎉"]) == quick + ["🔥", "🎉"])
        // An extra that is already a quick reaction is not offered twice.
        #expect(MessagePresentation.capsuleEmojis(mine: nil, extras: ["👍", "🔥"]) == quick + ["🔥"])
        #expect(MessagePresentation.capsuleEmojis(mine: "🎉", extras: ["👍", "🔥"]) == quick + ["🔥", "🎉"])
    }

    @Test func usageIsCountedScopedAndClearedWithTheSession() throws {
        let domain = "ReactionUsageTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let record = ReactionUsage(defaults: defaults)
        let server = try #require(URL(string: "https://example.test/one"))
        let otherServer = try #require(URL(string: "https://example.test/two"))
        let me = ReactionRecents.Account(server: server, userID: 1)
        let otherUser = ReactionRecents.Account(server: server, userID: 2)
        let elsewhere = ReactionRecents.Account(server: otherServer, userID: 1)

        #expect(record.entries(for: me).isEmpty)
        #expect(record.quickExtras(for: me).isEmpty)

        for emoji in ["🔥", "🎉", "🔥", "👍", "❤", "not emoji", "🚀"] { record.record(emoji, for: me) }
        #expect(record.entries(for: me) == usage([("🚀", 1), ("🔥", 2), ("🎉", 1)]))
        #expect(record.quickExtras(for: me) == ["🚀", "🔥", "🎉"])
        // A second store over the same defaults reads what the first wrote.
        #expect(ReactionUsage(defaults: defaults).entries(for: me) == record.entries(for: me))
        #expect(record.entries(for: otherUser).isEmpty)
        #expect(record.entries(for: elsewhere).isEmpty)

        // The picker's recents are another list under another key.
        #expect(ReactionRecents(defaults: defaults).choices(for: me).isEmpty)
        ReactionRecents(defaults: defaults).remember("🌈", for: me)
        #expect(record.entries(for: me).count == 3)

        record.record("🤖", for: otherUser)
        #expect(record.entries(for: me).count == 3)
        record.clear()
        #expect(record.entries(for: me).isEmpty)
        #expect(record.entries(for: otherUser).isEmpty)
        #expect(ReactionRecents(defaults: defaults).choices(for: me) == ["🌈"])
    }

    @Test("a stored value of another shape reads as empty, and a huge count as the largest")
    func toleratesForeignStoredValues() throws {
        let domain = "ReactionUsageTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let server = try #require(URL(string: "https://example.test/one"))
        let me = ReactionRecents.Account(server: server, userID: 1)
        let record = ReactionUsage(defaults: defaults)

        defaults.set([me.storageKey: ["🔥", "🎉"]], forKey: "v1.reactionUsage")
        #expect(record.entries(for: me).isEmpty)
        defaults.set(
            [me.storageKey: [["🔥", Int64(UInt32.max) + 5], ["🎉", -2], ["🚀"], ["🌈", 3]]],
            forKey: "v1.reactionUsage")
        #expect(record.entries(for: me) == usage([("🔥", .max), ("🌈", 3)]))
        record.record("🔥", for: me)
        #expect(record.entries(for: me) == usage([("🔥", .max), ("🌈", 3)]))
    }

    // The capsule is the phone's; the Mac lists the same emoji in a menu.
    #if os(iOS)
    @Test("the capsule is never wider than the screen allows")
    func capsuleSizeIsClampedToTheAvailableWidth() {
        // 40 pt items, 2 pt apart, 6 pt of padding at each end, plus "+".
        #expect(ReactionCapsule.size(emojiCount: 6) == CGSize(width: 304, height: 52))
        #expect(ReactionCapsule.size(emojiCount: 11).width == 514)

        // A phone, less the overlay's 8 pt margins: the quick set fits as
        // it always did, the full list does not.
        let phone: CGFloat = 393 - 16
        #expect(ReactionCapsule.size(emojiCount: 6, maxWidth: phone) == ReactionCapsule.size(emojiCount: 6))
        #expect(!ReactionCapsule.scrolls(emojiCount: 6, maxWidth: phone))
        #expect(!ReactionCapsule.scrolls(emojiCount: 7, maxWidth: phone))
        for count in 8...11 {
            #expect(ReactionCapsule.size(emojiCount: count, maxWidth: phone) == CGSize(width: phone, height: 52))
            #expect(ReactionCapsule.scrolls(emojiCount: count, maxWidth: phone))
        }

        // A tablet has room for all of it: nothing scrolls, nothing shrinks.
        let tablet: CGFloat = 820 - 16
        #expect(ReactionCapsule.size(emojiCount: 11, maxWidth: tablet).width == 514)
        #expect(!ReactionCapsule.scrolls(emojiCount: 11, maxWidth: tablet))
        // Exactly fitting is fitting.
        #expect(!ReactionCapsule.scrolls(emojiCount: 11, maxWidth: 514))
        #expect(ReactionCapsule.scrolls(emojiCount: 11, maxWidth: 513))

        // No width, however small or odd, yields less than one emoji and "+".
        for width: CGFloat in [0, -40, 10] {
            #expect(ReactionCapsule.size(emojiCount: 11, maxWidth: width).width == 94)
        }
    }
    #endif
}
