//
//  ReactionUsage.swift
//  FamilyConnect
//
//  Counts the reactions a person sets, per account and server (#135).
//

import Foundation

/// A device-local record of the emoji the reader reacts with: what the
/// quick row adds to `MessagePresentation.quickReactions`. Beside
/// `ReactionRecents` and scoped like it, but a different list — recents
/// remember what was chosen in the full picker, in order; this counts
/// every reaction set, from wherever it was set.
///
/// The rule is `usage_with` / `quick_extras` in web/text/src/emoji_search.rs,
/// the same on every client.
nonisolated struct ReactionUsage {
    /// One emoji and how many times it was set. `UInt32` because the
    /// reference counts in `u32` and a count saturates rather than wraps.
    struct Entry: Equatable, Sendable {
        let emoji: String
        let count: UInt32
    }

    private static let key = "v1.reactionUsage"
    /// How many emoji are remembered.
    static let limit = 32
    /// How many frequent emoji follow the last used one in the quick row.
    static let quickFrequent = 3

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stored record, most recent first.
    func entries(for account: ReactionRecents.Account) -> [Entry] {
        Self.usage(Self.decode(defaults.dictionary(forKey: Self.key)?[account.storageKey]), with: "")
    }

    /// What the quick row adds for this account.
    func quickExtras(for account: ReactionRecents.Account) -> [String] {
        Self.quickExtras(entries(for: account))
    }

    /// Count one more use. A quick-set emoji, or anything outside the
    /// catalogue, is dropped by the rule and nothing is written.
    func record(_ emoji: String, for account: ReactionRecents.Account) {
        let before = entries(for: account)
        let after = Self.usage(before, with: emoji)
        guard after != before else { return }
        var accounts = defaults.dictionary(forKey: Self.key) ?? [:]
        accounts[account.storageKey] = after.map { [$0.emoji, NSNumber(value: $0.count)] as [Any] }
        defaults.set(accounts, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }

    // MARK: - The rule

    /// The record after `picked` was used once more: most recent first,
    /// each emoji once with its count.
    ///
    /// Only what the quick row could ADD is kept: a catalogue emoji that is
    /// not one of the quick set, which is offered anyway. Anything else in
    /// the stored list is dropped, and such a pick changes nothing — so
    /// `picked: ""` only cleans. Variants resolve to the catalogue's exact
    /// sequence, a repeated entry keeps its first (most recent) count, and
    /// a count never wraps.
    static func usage(_ usage: [Entry], with picked: String) -> [Entry] {
        let picked = addable(picked)
        var seen: Set<String> = []
        var cleaned: [Entry] = []
        var before: UInt32 = 0
        for entry in usage {
            guard let glyph = addable(entry.emoji), entry.count > 0,
                  seen.insert(glyph).inserted
            else { continue }
            if glyph == picked {
                before = entry.count
            } else {
                cleaned.append(Entry(emoji: glyph, count: entry.count))
            }
        }
        if let picked {
            let (count, overflow) = before.addingReportingOverflow(1)
            cleaned.insert(Entry(emoji: picked, count: overflow ? .max : count), at: 0)
        }
        return Array(cleaned.prefix(limit))
    }

    /// What the quick row adds to the quick set: the emoji used last, then
    /// up to `quickFrequent` others, the most used first. Between two used
    /// equally often, the one used more recently comes first.
    static func quickExtras(_ usage: [Entry]) -> [String] {
        let cleaned = Self.usage(usage, with: "")
        guard let last = cleaned.first else { return [] }
        // `sort` is not documented as stable, so the stored position (most
        // recent first) is the explicit second key.
        let others = cleaned.dropFirst().enumerated().sorted { a, b in
            a.element.count != b.element.count
                ? a.element.count > b.element.count
                : a.offset < b.offset
        }
        return [last.emoji] + others.prefix(quickFrequent).map(\.element.emoji)
    }

    /// The catalogue's sequence for `emoji` when the quick row could add
    /// it — in the catalogue, and not a quick reaction in either spelling
    /// (U+FE0F is ignored on both sides, as the catalogue lookup does).
    private static func addable(_ emoji: String) -> String? {
        guard let glyph = ReactionEmojiSearch.catalogEmoji(for: emoji),
              !quickKeys.contains(bare(glyph))
        else { return nil }
        return glyph
    }

    private static let quickKeys = Set(MessagePresentation.quickReactions.map(bare))

    private static func bare(_ emoji: String) -> String {
        emoji.replacingOccurrences(of: "\u{FE0F}", with: "", options: .literal)
    }

    /// One account's stored value: `[emoji, count]` pairs. Anything of
    /// another shape reads as absent, and a count past `UInt32` as the
    /// largest one.
    private static func decode(_ stored: Any?) -> [Entry] {
        guard let pairs = stored as? [[Any]] else { return [] }
        return pairs.compactMap { pair in
            guard pair.count == 2, let emoji = pair[0] as? String,
                  let count = (pair[1] as? NSNumber)?.int64Value, count > 0
            else { return nil }
            return Entry(emoji: emoji, count: UInt32(clamping: count))
        }
    }
}
