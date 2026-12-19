//
//  Snapshots.swift
//  FamilyConnect
//
//  Plain value-type mirrors of the SwiftData entities plus the pure
//  presentation rules of the conversation screen (day sectioning, when a
//  sender name shows, when a bubble counts as read).
//
//  Why value types at all: @Model classes are MainActor-bound live objects;
//  the grouping/labelling rules below are pure functions that the unit
//  tests want to hammer with synthetic data and no ModelContainer. Views
//  convert entities → snapshots at render time (cheap: a handful of value
//  copies per visible message) and feed these functions.
//

import Foundation

// MARK: - Value mirrors

nonisolated struct ChatSnapshot: Equatable, Sendable, Identifiable {
    var id: Int64 { chatID }
    let chatID: Int64
    let kind: String
    let title: String
    let peerUserID: Int64?
    let unreadCount: Int
    let othersReadUpTo: Int64
    /// An unread message here names this reader (docs/protocol.md,
    /// "Mentioning a member").
    var hasUnreadMention: Bool = false

    var isFamilyChat: Bool { kind == ChatRules.family }
    /// The family chat or a group — the surface they share (`ChatRules`).
    var isFamilyOrGroup: Bool { ChatRules.isFamilyOrGroup(kind) }
}

/// One user's reaction to one message. Codable in the wire shape
/// (`{"user_id":9,"emoji":"❤️"}`) because MessageEntity persists its full
/// reaction state as exactly this JSON — one spelling, no translation.
nonisolated struct ReactionSnapshot: Equatable, Sendable, Codable {
    let userID: Int64
    let emoji: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case emoji
    }

    init(userID: Int64, emoji: String) {
        self.userID = userID
        self.emoji = emoji
    }
}

/// One option of a poll, as the store holds it and the bubble draws it.
///
/// Codable in the WIRE shape (`{"id":5,"text":"Pizza","votes":[7,9]}`)
/// because MessageEntity persists a poll as exactly the JSON object the
/// server sent — one spelling, no translation, and a stored poll that can
/// be diffed against the protocol document.
nonisolated struct PollOptionSnapshot: Equatable, Sendable, Codable, Identifiable {
    let id: Int64
    let text: String
    /// The full current list of user ids that chose this option, in the
    /// order the server holds them (which is the order they voted).
    var votes: [Int64] = []

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case votes
    }

    init(id: Int64, text: String, votes: [Int64] = []) {
        self.id = id
        self.text = text
        self.votes = votes
    }
}

/// A poll's full current state, in the wire shape. See PollOptionSnapshot.
nonisolated struct PollSnapshot: Equatable, Sendable, Codable {
    /// The sequence the state was stamped with — 0 on a poll this device
    /// has only sent optimistically and the server has never confirmed.
    var pollSeq: Int64
    var closed: Bool
    var options: [PollOptionSnapshot]

    enum CodingKeys: String, CodingKey {
        case pollSeq = "poll_seq"
        case closed
        case options
    }

    init(pollSeq: Int64, closed: Bool, options: [PollOptionSnapshot]) {
        self.pollSeq = pollSeq
        self.closed = closed
        self.options = options
    }
}

nonisolated struct MessageSnapshot: Equatable, Sendable, Identifiable {
    var id: String { localID }
    let localID: String
    let serverID: Int64?
    let chatID: Int64
    let senderID: Int64
    let body: String
    let createdAt: Date
    let state: MessageStatus
    /// Full current reaction state; [] both for "never reacted" and
    /// "cleared" — the view only cares whether there is anything to draw.
    var reactions: [ReactionSnapshot] = []
    /// The quoted message when this one is a reply. nil otherwise.
    var replyTo: ReplyToSnapshot?
    /// The chain (docs/protocol.md, "Threads"): the root this reply names,
    /// and how many replies this message roots — 0 when none.
    var threadRootID: Int64?
    var replyCount: Int64 = 0
    /// The members this message names (docs/protocol.md, "Mentioning a
    /// member"); [] for none.
    var mentions: [MentionDTO] = []
    /// True once the body has been edited — the bubble says so.
    var isEdited: Bool = false
    /// The FIRST attachment — kept because a dozen call sites (and the
    /// share path, which shares one file) want "the" attachment. Always
    /// `attachments.first` when the bridge built this snapshot.
    var attachment: AttachmentDTO?
    /// EVERY attachment this message carries, in the sender's order —
    /// 1 to 10 of them, [] for a message that carries none.
    var attachments: [AttachmentDTO] = []
    /// The poll this message IS, when it is one — the body being its
    /// question (docs/protocol.md, "Polls"). nil for every other message.
    var poll: PollSnapshot?
    /// The voice call this message records, when it is one. The bubble
    /// then draws the outcome and never the body (docs/protocol.md,
    /// "Voice calls").
    var call: CallDTO?
}

/// The quote a reply draws above its own text.
///
/// `excerpt` is normally the SERVER's — recomputed on every read — but a
/// client cuts its own while a send is still pending, and must cut it the
/// same way or the quote visibly changes length when the ack lands. A flat snapshot, not a
/// reference: the quoted message may be far outside the cached window, or
/// never have been fetched at all.
nonisolated struct ReplyToSnapshot: Equatable, Sendable {
    let messageID: Int64
    let senderID: Int64
    let excerpt: String
    /// One more level, and no more (docs/protocol.md, "Replies").
    var parent: QuotedParentSnapshot?

    /// Longest excerpt, in Unicode scalar values — matching
    /// `ReplyTo::MAX_EXCERPT_CHARS` on the server and `MAX_EXCERPT_CHARS`
    /// on Android.
    static let maxExcerptScalars = 120

    /// Cut like the server does: by SCALARS, not by Swift Characters.
    /// `String.prefix` counts extended grapheme clusters, so a body of
    /// family emoji (7 scalars each) would keep ~7x more text than the
    /// server returns and the quote would visibly shrink on ack.
    static func excerpt(of body: String) -> String {
        String(String.UnicodeScalarView(body.unicodeScalars.prefix(maxExcerptScalars)))
    }
}

/// The second and LAST level of a quote. A distinct type from
/// `ReplyToSnapshot` on purpose: with no `parent` of its own, there is
/// nothing for a third level to live in.
nonisolated struct QuotedParentSnapshot: Equatable, Sendable {
    let messageID: Int64
    let senderID: Int64
    let excerpt: String
}

nonisolated struct MemberSnapshot: Equatable, Sendable, Identifiable {
    var id: Int64 { userID }
    let userID: Int64
    let username: String
    let displayName: String
    let role: String
    let isCurrentUser: Bool
    let hasLeft: Bool
    var avatarVersion: Int64 = 0
    /// True for a deleted account's tombstone — see MemberEntity.
    var accountDeleted: Bool = false

    /// The name to draw: the translated placeholder for a deleted
    /// account, the stored name for everybody else (MemberEntity's
    /// `resolvedDisplayName`, in value form).
    var resolvedDisplayName: String {
        accountDeleted ? MemberDisplay.deletedAccountName : displayName
    }
}

// MARK: - Entity → snapshot bridges (MainActor: entities live there)

extension MessageSnapshot {
    init(_ entity: MessageEntity) {
        self.init(
            localID: entity.localID,
            serverID: entity.serverID,
            chatID: entity.chatID,
            senderID: entity.senderID,
            body: entity.body,
            createdAt: entity.createdAt,
            state: entity.state,
            reactions: entity.reactionList,
            replyTo: entity.replySnapshot,
            threadRootID: entity.threadRootID,
            replyCount: entity.replyCount,
            mentions: entity.mentionList,
            isEdited: entity.editSeq > 0,
            attachment: entity.attachmentSnapshot,
            attachments: entity.attachmentList,
            poll: entity.poll,
            call: entity.callSnapshot
        )
    }
}

extension ChatSnapshot {
    init(_ entity: ChatEntity) {
        self.init(
            chatID: entity.chatID,
            kind: entity.kind,
            title: entity.title,
            peerUserID: entity.peerUserID,
            unreadCount: entity.unreadCount,
            othersReadUpTo: entity.othersReadUpTo,
            hasUnreadMention: entity.hasUnreadMention
        )
    }
}

extension MemberSnapshot {
    init(_ entity: MemberEntity) {
        self.init(
            userID: entity.userID,
            username: entity.username,
            displayName: entity.displayName,
            role: entity.role,
            isCurrentUser: entity.isCurrentUser,
            hasLeft: entity.hasLeft,
            avatarVersion: entity.avatarVersion,
            accountDeleted: entity.accountDeleted
        )
    }
}

// MARK: - Conversation presentation rules

/// One calendar day's worth of messages, in order. `day` is the start of
/// day in the grouping calendar, used both as the section id and to format
/// the "Today / Yesterday / date" pill.
nonisolated struct DaySection: Equatable, Sendable, Identifiable {
    var id: Date { day }
    let day: Date
    let messages: [MessageSnapshot]
    /// `localID` of the row in THIS section that the "N new messages"
    /// divider is drawn above, or nil when the boundary is not in this
    /// section (or not on screen at all).
    ///
    /// Carried by the section rather than worked out again in each thread
    /// for the reason day sectioning itself is: iOS and macOS draw the
    /// same conversation from this one builder, and a boundary computed
    /// twice is a boundary that eventually lands in two different places.
    /// At most one section can carry it — the builder stops looking once
    /// it has been placed.
    var unreadDividerAbove: String? = nil
}

/// One aggregated chip in the reaction row under a bubble: an emoji, how
/// many members chose it, and whether the current user is among them
/// (tints the chip and flips the tap from set to remove).
nonisolated struct ReactionChip: Equatable, Sendable, Identifiable {
    var id: String { emoji }
    let emoji: String
    let count: Int
    let includesMe: Bool
}

/// One emoji's row in the "who reacted" popover: the emoji plus the
/// display names of everyone who chose it, current user rendered as
/// "You" and listed first.
nonisolated struct ReactionDetail: Equatable, Sendable, Identifiable {
    var id: String { emoji }
    let emoji: String
    let names: [String]
    /// The first reactor listed, so the row can lead with their face.
    /// Nil only when the row somehow has no reactors. Android carries the
    /// same thing as its `reactorIds` map.
    let leadUserID: Int64?

    /// Explicit so the ~dozen construction sites that predate the avatar
    /// (tests included) stay valid.
    init(emoji: String, names: [String], leadUserID: Int64? = nil) {
        self.emoji = emoji
        self.names = names
        self.leadUserID = leadUserID
    }
}

/// The pure rules a poll bubble and the poll composer both need, kept out
/// of the views so they can be tested as a table (docs/protocol.md,
/// "Polls" and "Limits").
nonisolated enum PollPresentation {

    /// The protocol's own bounds, so the composer refuses locally what the
    /// server would refuse with `invalid_poll`.
    static let minOptions = 2
    static let maxOptions = 10
    static let maxOptionCharacters = 100

    /// The option this user currently holds, if any. One choice per
    /// member — there is no multiple choice — so the first hit is it.
    static func myOptionID(in poll: PollSnapshot, currentUserID: Int64) -> Int64? {
        poll.options.first { $0.votes.contains(currentUserID) }?.id
    }

    /// Everyone who has voted, counted once. A member can only hold one
    /// option, so this is normally just the sum — but a Set is what makes
    /// the footer honest against a state that somehow said otherwise.
    static func voterIDs(in poll: PollSnapshot) -> Set<Int64> {
        Set(poll.options.flatMap(\.votes))
    }

    /// How full one option's bar is drawn: its share of the votes CAST,
    /// not of the family. 0 while nobody has voted — a poll opens with
    /// every bar empty rather than every bar full.
    static func fraction(of option: PollOptionSnapshot, in poll: PollSnapshot) -> Double {
        let total = poll.options.reduce(0) { $0 + $1.votes.count }
        guard total > 0 else { return 0 }
        return Double(option.votes.count) / Double(total)
    }

    /// The voters on one option whose FACES and NAMES may be drawn — the
    /// full list minus anyone this reader has blocked.
    ///
    /// **Identity only. The arithmetic above is untouched**, and that is the
    /// whole rule: `fraction`, `voterIDs` and the "N of M voted" line all go
    /// on counting a blocked member's vote, because integers are not
    /// presence and a tally that moved when you blocked somebody would tell
    /// you they had voted (protocol.md, "Blocking a member").
    ///
    /// Filtering the votes into the snapshot instead — one filtered list
    /// that both the faces and the sums read — is the tempting shape and
    /// the wrong one: it makes the bars stop summing to the total and turns
    /// every count on the poll into a signal.
    static func drawableVoters(
        of option: PollOptionSnapshot,
        blockedUserIDs: Set<Int64>
    ) -> [Int64] {
        guard !blockedUserIDs.isEmpty else { return option.votes }
        return option.votes.filter { !blockedUserIDs.contains($0) }
    }

    /// What a tap on `optionID` means for this reader: the option they
    /// already hold clears their vote, anything else casts it. The
    /// protocol leaves this to each client deliberately — its own vote is
    /// an idempotent state-set, not a toggle.
    static func tapRetracts(optionID: Int64, in poll: PollSnapshot, currentUserID: Int64) -> Bool {
        myOptionID(in: poll, currentUserID: currentUserID) == optionID
    }

    /// The optimistic local rewrite of a vote: one member holds one
    /// option, so their id comes off every option first and goes back on
    /// exactly one unless they are retracting.
    ///
    /// APPENDED, not inserted: the server orders votes by when they were
    /// cast, and this one has just been.
    ///
    /// The caller must NOT bump `pollSeq` when storing this — only the
    /// server mints sequences, and a bumped one would make the
    /// authoritative reply fail the guard and be dropped.
    static func applyingVote(
        _ poll: PollSnapshot,
        optionID: Int64,
        userID: Int64,
        retracting: Bool
    ) -> PollSnapshot {
        var updated = poll
        updated.options = poll.options.map { option in
            var option = option
            option.votes.removeAll { $0 == userID }
            if !retracting && option.id == optionID { option.votes.append(userID) }
            return option
        }
        return updated
    }

    /// The options as the wire wants them, or nil when they are not a
    /// legal poll: 2–10 of them, each trimmed and non-empty and at most
    /// 100 characters, no two the same ignoring case.
    ///
    /// Returning the CLEANED list rather than a Bool is what stops the
    /// composer validating one string and sending another.
    static func sanitizedOptions(_ options: [String]) -> [String]? {
        let trimmed = options
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard (minOptions...maxOptions).contains(trimmed.count) else { return nil }
        guard trimmed.allSatisfy({ $0.count <= maxOptionCharacters }) else { return nil }
        // Case-insensitively distinct, the server's rule — and folded the
        // way the SERVER folds, not the way the reader's language would.
        // `lowercased()` is Unicode's locale-independent mapping on
        // purpose: `lowercased(with: .current)` would make "I" and "ı"
        // collide for a Turkish reader and not for anybody else, so the
        // same two options would be legal on one phone and refused on the
        // next, and only the server's answer would ever be the real one.
        let folded = Set(trimmed.map { $0.lowercased() })
        guard folded.count == trimmed.count else { return nil }
        return trimmed
    }
}

/// How an assistant answer failed, as far as its bubble needs to know: which
/// of the two sentences it says (docs/protocol.md, "The assistant").
///
/// Remembered per row for exactly as long as the failure itself is, so a
/// redraw says the same sentence it said the first time — the row does not
/// fall back to "ask again" under a refusal just because SwiftUI asked for
/// its body once more.
nonisolated enum AssistantFailure: Equatable, Sendable {
    /// Any failure the server gave no reason for: the provider could not be
    /// reached, the stream broke, a picture could not be stored. Asking
    /// again may well work.
    case stopped
    /// The provider's own filter refused the question, the answer or the
    /// picture's description. Asking again in the same words will not work,
    /// so the sentence does not tell the member to.
    case refused
    /// A paid family has used this month's assistant allowance (`reason:
    /// "allowance_used"`, docs/protocol.md "Paid families"). Asking again
    /// will not work until `renewsAt`, so the sentence names that day.
    case allowanceUsed(renewsAt: Date)

    /// The frame's reason, read. Nil — absent, or a value this client does
    /// not know — is `.stopped`, the sentence every client showed before
    /// `reason` existed. An allowance with no `renews_at` renews when the
    /// server's month does: the 1st of the next one, UTC.
    init(reason: AIErrorReason?, now: Date = .now) {
        switch reason {
        case .refused: self = .refused
        case .allowanceUsed(let renewsAt):
            self = .allowanceUsed(renewsAt: renewsAt ?? PaidFamilies.nextMonthStartUTC(after: now))
        case nil: self = .stopped
        }
    }

    /// The sentence drawn where the answer would have been — the bubble,
    /// the Mac's row, and so what VoiceOver reads for it.
    var sentence: LocalizedStringResource {
        switch self {
        case .stopped: "Couldn't answer that. Ask again."
        case .refused: "The assistant's provider refused that. Try putting it another way."
        case .allowanceUsed(let renewsAt):
            "This family has used this month’s assistant allowance. It renews on \(PaidFamilies.renewalDay(renewsAt))."
        }
    }
}

nonisolated enum MessagePresentation {

    /// The quick-set offered by the long-press picker. Client UI only —
    /// the server accepts any emoji (≤ 32 bytes UTF-8), so chips render
    /// whatever arrives; this is just what WE offer to send.
    static let quickReactions = ["❤️", "👍", "👎", "😂", "😮", "😢"]

    /// The quick row's items: the quick set, then the reader's own habits
    /// (#135: the emoji they used last and the ones they use most, as
    /// `ReactionUsage.quickExtras` names them), then their current reaction
    /// when it is none of those — so their own reaction is always on show
    /// and can be tapped off. The quick set never shifts.
    ///
    /// Rust: `capsule_emojis` in web/text/src/emoji.rs.
    static func capsuleEmojis(mine: String?, extras: [String]) -> [String] {
        var emojis = quickReactions
        for extra in extras where !emojis.contains(extra) {
            emojis.append(extra)
        }
        if let mine, !emojis.contains(mine) {
            emojis.append(mine)
        }
        return emojis
    }

    /// The reaction a bubble double-tap toggles (the Tapback-heart
    /// idiom). Kept inside the quick set so the capsule shows it
    /// selected. Same value on Android.
    static let doubleTapReaction = "❤️"

    /// Group an already-sorted message list into calendar-day sections.
    /// The input order is preserved inside each section, and sections come
    /// out in the order their first message appears — so a correctly
    /// sorted input yields chronologically sorted sections without a
    /// second sort.
    ///
    /// `firstUnreadID` is the SERVER id of the oldest message the reader
    /// has not seen, decided once at open (UnreadAnchor) and handed in
    /// here so that the section holding it can say which of its rows the
    /// "N new messages" divider belongs above. nil — the ordinary case,
    /// and every open of a chat with nothing unread — puts a divider
    /// nowhere. An id that is not in `messages` (it fell out of the render
    /// window, or was never in it) likewise places nothing, which is the
    /// honest outcome: the divider marks a row, and the row is not here.
    static func daySections(
        _ messages: [MessageSnapshot],
        firstUnreadID: Int64? = nil,
        calendar: Calendar = .current
    ) -> [DaySection] {
        // Built as (day, rows) pairs and only turned into DaySections at
        // the end. The obvious shape — `sections[last] = DaySection(…,
        // messages: sections[last].messages + [message])` — READS the array
        // it is assigning to, which defeats copy-on-write and makes this
        // quadratic in the number of messages in one day. It went unnoticed
        // while the phone only ever passed it a 60-row window; the Mac
        // passed it the whole thread, on every body evaluation.
        var days: [(day: Date, messages: [MessageSnapshot], dividerAbove: String?)] = []
        // At most one, structurally. The divider carries a CONSTANT scroll
        // id (it is the anchored open's target), so a second one drawn from
        // a duplicate row would make `scrollTo` ambiguous — and an ambiguous
        // scroll target is a silent no-op, which is the one failure mode
        // this whole rule is written to avoid.
        var placed = false
        for message in messages {
            let day = calendar.startOfDay(for: message.createdAt)
            if let last = days.indices.last, days[last].day == day {
                days[last].messages.append(message)
            } else {
                days.append((day: day, messages: [message], dividerAbove: nil))
            }
            // The boundary row, if this is it. Written into whichever
            // section the row landed in — which is why it is placed here
            // rather than searched for afterwards.
            if !placed, let firstUnreadID, message.serverID == firstUnreadID,
                let last = days.indices.last {
                days[last].dividerAbove = message.localID
                placed = true
            }
        }
        return days.map {
            DaySection(day: $0.day, messages: $0.messages, unreadDividerAbove: $0.dividerAbove)
        }
    }

    /// Whether this bubble draws as the "Hidden — blocked member" row.
    ///
    /// One rule in one place, because the alternative is the same `contains`
    /// at forty draw sites and a leak wherever somebody forgets it. A
    /// hidden row draws the placeholder and the timestamp and NOTHING else:
    /// no display name, no avatar, no attachment thumbnail, no reaction
    /// chips — all of which come back with the reveal (protocol.md,
    /// "Blocking a member").
    ///
    /// Own messages are never hidden: blocking yourself is refused, so the
    /// guard is belt-and-braces against a corrupt store rather than a real
    /// case.
    static func isHiddenByBlock(
        _ message: MessageSnapshot,
        blockedUserIDs: Set<Int64>,
        currentUserID: Int64
    ) -> Bool {
        guard message.senderID != currentUserID else { return false }
        return blockedUserIDs.contains(message.senderID)
    }

    /// Whether a board note draws as the "Hidden — blocked member" note.
    ///
    /// The note is the ONE object where a block hides the content as well
    /// as the author (docs/protocol.md, "Board"): a note is a piece of
    /// writing pinned to a shared wall with no bubble to collapse into a
    /// hidden row, so dropping only the name would hide nothing that
    /// mattered. Everything a third member can measure stays put — the
    /// slot, the size, the colour, the tilt — because a note the blocker
    /// hides still occupies its slot and `board_full` is never projected
    /// per reader.
    ///
    /// Deliberately NOT `isHiddenByBlock` overloaded on a note: the two
    /// take different arguments and mean different things about content,
    /// and one name for both invites passing a note where a message is
    /// meant.
    static func isNoteHiddenByBlock(
        authorID: Int64,
        blockedUserIDs: Set<Int64>,
        currentUserID: Int64
    ) -> Bool {
        guard authorID != currentUserID else { return false }
        return blockedUserIDs.contains(authorID)
    }

    /// Whether the sender's name caption shows above a bubble.
    ///
    /// Rules: only in the family chat or a group (`ChatRules.showsSenderNames`
    /// — a direct chat has exactly one other person, and the name would be
    /// noise), never on own bubbles, and only
    /// when the sender *changes* relative to the previous bubble in the
    /// same day section (the first bubble of a section has no previous).
    /// A hidden row draws no name at all, and the RUN GROUPING is
    /// unchanged: a hidden bubble still counts as its sender's run, so the
    /// next visible message from somebody else still gets its caption.
    /// Treating a hidden run head as absent instead would silently merge it
    /// into the run above and drop a caption a reader needs.
    static func showsSenderName(
        at index: Int,
        in section: [MessageSnapshot],
        isFamilyOrGroup: Bool,
        currentUserID: Int64,
        // UNDEFAULTED, deliberately. A default here compiles clean at every
        // call site and silently draws a blocked member's name — the class
        // of bug that has no compiler pressure behind it at all.
        blockedUserIDs: Set<Int64>
    ) -> Bool {
        guard isFamilyOrGroup, section.indices.contains(index) else { return false }
        let message = section[index]
        guard message.senderID != currentUserID else { return false }
        guard !isHiddenByBlock(message, blockedUserIDs: blockedUserIDs, currentUserID: currentUserID)
        else { return false }
        guard index > 0 else { return true }
        return section[index - 1].senderID != message.senderID
    }

    /// Whether an own message counts as read by someone else: it must be
    /// confirmed (has a server id) and covered by the highest read marker
    /// any other member reported. Pending/failed messages are never read.
    ///
    /// NEVER TRUE IN THE FAMILY CHAT OR A GROUP (docs/protocol.md, "Frames";
    /// "Groups" — "'Seen' is not drawn, as in the family chat"): a `read`
    /// frame folds into a displayed "seen" marker only in a DIRECT chat,
    /// where there is exactly one peer and the marker means one person.
    /// `othersReadUpTo` is a MAX over every other member, so in a family
    /// chat the tick means "whoever is furthest ahead has got this far" —
    /// a sentence about nobody. It has to go for the block to be silent:
    /// inward `read` frames from a blocked member are not relayed, so that
    /// max would stop incorporating them, and a tick that slowed down the
    /// day you blocked somebody draws a per-member ABSENCE on screen.
    ///
    /// `isFamilyOrGroup` is deliberately UNDEFAULTED. A default would let a
    /// new surface draw the family tick by saying nothing, which is exactly
    /// how this shipped wrong the first time.
    static func isRead(
        _ message: MessageSnapshot,
        othersReadUpTo: Int64,
        isFamilyOrGroup: Bool
    ) -> Bool {
        guard !isFamilyOrGroup else { return false }
        guard let serverID = message.serverID else { return false }
        return serverID <= othersReadUpTo
    }

    /// Does this ROW read as an assistant answer that has not arrived yet?
    ///
    /// Asked of the row, and of nothing else. The set of ids a live
    /// `ai_delta`/`ai_error` populated is a fact about THIS PROCESS; the
    /// protocol's rule is a fact about the message — *"an EMPTY assistant
    /// message is stored and fanned out, so a bubble appears at once… The
    /// empty row is the 'still working' state"* (docs/protocol.md, "How a
    /// picture comes back"), which it says without scoping to one launch.
    /// Deciding it from a set meant quitting mid-`/draw` and reopening drew
    /// the row completely blank — no cursor, no error, nothing — which is
    /// the exact bubble the working state was added to remove.
    ///
    /// Deliberately narrow, and every clause earns its place:
    ///
    /// - EMPTY and carrying nothing: a body, an attachment, a poll or a
    ///   call is an answer that arrived (a picture answer gains its
    ///   attachment through `message_edited`, and that is what ends this
    ///   state);
    /// - not MINE: my own empty row is a send in flight;
    /// - and from somebody who could be the assistant — its own `ai` chat,
    ///   where two participants mean anything not mine is its, or the
    ///   family chat, where only its reserved account names it.
    ///
    /// A member's own message cannot reach this shape anyway: the server
    /// refuses a send with neither body nor attachment (`message_empty`),
    /// so an empty attachment-less row in an `ai` chat is the placeholder
    /// and nothing else.
    ///
    /// Same rule on Android (`AssistantAnswer.isAwaited` in
    /// AssistantAnswer.kt), pinned by the same cases.
    static func isAwaitedAssistantAnswer(
        carriesNothing: Bool,
        senderID: Int64,
        isAssistantChat: Bool,
        assistantUserID: Int64?,
        currentUserID: Int64
    ) -> Bool {
        guard carriesNothing, senderID != currentUserID else { return false }
        return isAssistantChat || senderID == assistantUserID
    }

    /// The same question of a laid-out row, which is what a bubble holds.
    ///
    /// The one place "carries nothing" is spelled out for a snapshot; the
    /// coordinator spells it once more for a stored row and for an arriving
    /// DTO, because those three types share no field list and a protocol
    /// over four accessors would be more machinery than the sentence is
    /// worth.
    static func isAwaitedAssistantAnswer(
        _ message: MessageSnapshot,
        isAssistantChat: Bool,
        assistantUserID: Int64?,
        currentUserID: Int64
    ) -> Bool {
        isAwaitedAssistantAnswer(
            carriesNothing: message.body.isEmpty && message.attachments.isEmpty
                && message.poll == nil && message.call == nil,
            senderID: message.senderID,
            isAssistantChat: isAssistantChat,
            assistantUserID: assistantUserID,
            currentUserID: currentUserID)
    }

    /// True when a message is nothing but photos and/or videos — no
    /// caption, no quote, no poll, no call, nothing still arriving — and
    /// the bubble therefore draws it BARE: no balloon, the way an
    /// emoji-only body draws.
    ///
    /// The balloon exists to give TEXT a surface. A photo brings its own,
    /// and a photo inside a tinted balloon is a frame around a picture —
    /// which is why every mainstream messenger draws a lone photo bare.
    /// Every one of them also keeps the balloon for voice notes, documents
    /// and places, and so does this rule: a file, audio or location row is
    /// words and controls, which need the surface (and its wash and
    /// hairline are cut FOR a balloon — on the chat background they
    /// vanish). A caption, a quote or a row beside the photo keeps the
    /// balloon for the same reason: the words in it need the surface, and
    /// a photo hanging half out of a balloon is the look everyone moved
    /// away from. Same rule on Android (`isMediaOnly` in ChatItems.kt),
    /// pinned by mirrored vectors.
    static func isMediaOnly(_ message: MessageSnapshot, isStreaming: Bool = false) -> Bool {
        guard !isStreaming, message.body.isEmpty, message.replyTo == nil,
              message.poll == nil, message.call == nil,
              !message.attachments.isEmpty else { return false }
        return AttachmentAlbum.rows(of: message.attachments).isEmpty
    }

    /// True when a message IS a sticker (docs/protocol.md, "How it is
    /// drawn"). It then draws with NO BUBBLE — the picture alone, in one
    /// fixed box, its transparency showing the chat behind it.
    ///
    /// ONE TEST, THE SAME ON EVERY CLIENT, and exactly three conditions:
    /// the message has exactly ONE attachment, that attachment's kind is
    /// `photo`, and it carries `sticker: true`. Nothing else is asked.
    /// This used to ask for an empty body as well, which is a fourth
    /// condition the other four clients do not have — and five clients
    /// that each add a sensible-looking extra are five clients that draw
    /// the same message differently. The server refuses a sticker with a
    /// body, so the two tests never disagreed about a message that exists;
    /// what they disagreed about was what the rule IS. Words that did
    /// arrive beside the flag are still drawn, under the picture, by the
    /// row's ordinary body branch.
    ///
    /// Beside `isMediaOnly` rather than inside it, and differing from it in
    /// one way: a sticker may be a REPLY (that is how one answers
    /// something), and it stays bare when it is. A photo that quotes keeps
    /// its balloon because the quote needs the surface; a sticker in a
    /// balloon is not a sticker, so there the quote sits on the chat's own
    /// background above the picture.
    ///
    /// An OLD message is untouched by all of this: a photo sent before the
    /// pack existed carries no flag, is not a sticker, and draws exactly as
    /// it always did.
    static func isSticker(_ message: MessageSnapshot) -> Bool {
        guard message.attachments.count == 1, let only = message.attachments.first
        else { return false }
        return only.kind == AttachmentDTO.Kind.photo && only.sticker
    }

    /// Whether "Edit" is offered on a message: the reader's own, once the
    /// server has it — and never a sticker.
    ///
    /// "A client offers no 'Edit' on a sticker" (docs/protocol.md, "Sending
    /// one"): `PATCH` on a sticker message is `validation`, because the
    /// edit path would let its author put words on a message that is drawn
    /// with no bubble to hold them. Offering the row anyway opened the
    /// composer on an empty draft and ended in a refusal.
    ///
    /// One rule for both platforms, here rather than at each menu. The
    /// phone's menu asked only "mine, and delivered"; the Mac's happened to
    /// be right because it also wants a body to edit, which a sticker never
    /// has — right by accident is the kind that the next change undoes.
    ///
    /// Nor on a VIDEO MESSAGE (docs/protocol.md, "Video messages"): a circle
    /// has no balloon either, and `PATCH` on one is `validation` too.
    ///
    /// Nor on a VOICE MESSAGE with no words (#79, the approved design's
    /// long-press menu): there is no text to edit, and Edit would open the
    /// composer on an empty draft over a recording.
    static func offersEdit(_ message: MessageSnapshot, currentUserID: Int64) -> Bool {
        message.serverID != nil && message.senderID == currentUserID && !isSticker(message)
            && !isRoundVideo(message) && !isVoiceMessage(message)
    }

    /// True when a message is a recording and nothing else: exactly ONE
    /// audio attachment and no words (#79). Its menu offers what acts on a
    /// recording — Show text, Playback speed, Save — and none of Copy, Edit
    /// or Select Text, which have nothing to act on. Words beside it make it
    /// an ordinary message again, menu and all.
    static func isVoiceMessage(_ message: MessageSnapshot) -> Bool {
        guard message.attachments.count == 1, let only = message.attachments.first,
              only.kind == AttachmentDTO.Kind.audio
        else { return false }
        return message.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A voice message or a video message: a recording, menu-wise.
    static func isRecordingMessage(_ message: MessageSnapshot) -> Bool {
        isVoiceMessage(message) || isRoundVideo(message)
    }

    /// True when a message IS a video message, drawn as a circle with no
    /// balloon (#79, docs/audio-video-messages-2026-10-04.md, S5.1;
    /// docs/protocol.md, "How it is drawn").
    ///
    /// The shared rule, `RoundVideo.isRound` — held to `fc_text::record`'s
    /// `is_round` by the record vectors, so every client draws the same
    /// message the same way: exactly ONE attachment, `kind = video`,
    /// carrying `round: true`, and no body. Anything else — two attachments,
    /// the flag on a photo, words beside it — is the ordinary message it
    /// otherwise is.
    ///
    /// Beside `isSticker`, and bare on the same terms: a video message may
    /// be a reply, and its quote then sits on the chat's own background
    /// above the circle.
    static func isRoundVideo(_ message: MessageSnapshot) -> Bool {
        RoundVideo.isRound(
            body: message.body,
            attachments: message.attachments.map {
                RoundVideo.AttachmentFlags(kind: $0.kind, round: $0.isRound)
            })
    }

    /// The server ids of the video messages among `messages` — what a quote
    /// of one is recognised by (`namingRoundQuotes`).
    static func roundMessageIDs(_ messages: [MessageSnapshot]) -> Set<Int64> {
        Set(messages.lazy.filter(isRoundVideo).compactMap(\.serverID))
    }

    /// True when a message IS an animation (docs/protocol.md, "Animations",
    /// #96): exactly ONE attachment, a `video` carrying `animation: true`.
    /// Unlike a video message it may have words beside it.
    static func isAnimation(_ message: MessageSnapshot) -> Bool {
        message.attachments.count == 1 && message.attachments[0].isAnimation
    }

    /// The server ids of the animations among `messages` — a quote of one
    /// with no words says "GIF" (`quoteWord`).
    static func animationMessageIDs(_ messages: [MessageSnapshot]) -> Set<Int64> {
        Set(messages.lazy.filter(isAnimation).compactMap(\.serverID))
    }

    /// A reply quoting a video message says "Video message" (S5.7;
    /// docs/protocol.md, "How it is drawn").
    ///
    /// The quote carries only the server's excerpt, a cut of the BODY — and
    /// a video message has none, so the excerpt is "". Which message it
    /// quotes is the one thing the quote does say, so a quoted message this
    /// device holds and knows to be round names itself; an excerpt that has
    /// words keeps them, and a quoted message out of the cache stays as the
    /// server sent it.
    ///
    /// An ANIMATION with no caption is named the same way, "GIF" (#96): "a
    /// reply's quote says GIF where a video's says Video".
    static func quoteWord(
        excerpt: String, messageID: Int64, roundIDs: Set<Int64>, animationIDs: Set<Int64> = []
    ) -> String {
        guard excerpt.isEmpty else { return excerpt }
        if roundIDs.contains(messageID) { return String(localized: "Video message") }
        if animationIDs.contains(messageID) { return String(localized: "GIF") }
        return excerpt
    }

    /// The message with both levels of its quote named by `quoteWord`.
    /// A reply, drawn in its own thread, without its quote of the root: the
    /// root is the first row of that very sheet, so the quote said nothing
    /// the reader wasn't already looking at — under every reply, as a
    /// button that went nowhere (#211). A quote of anything else stays: a
    /// reply to a reply is answering that one, and the quote says which.
    static func droppingRootQuote(_ message: MessageSnapshot, rootID: Int64) -> MessageSnapshot {
        guard message.serverID != rootID, message.replyTo?.messageID == rootID else { return message }
        var trimmed = message
        trimmed.replyTo = nil
        return trimmed
    }

    static func namingRoundQuotes(
        _ message: MessageSnapshot, roundIDs: Set<Int64>, animationIDs: Set<Int64> = []
    ) -> MessageSnapshot {
        guard !roundIDs.isEmpty || !animationIDs.isEmpty, let quote = message.replyTo else {
            return message
        }
        var named = message
        named.replyTo = ReplyToSnapshot(
            messageID: quote.messageID,
            senderID: quote.senderID,
            excerpt: quoteWord(
                excerpt: quote.excerpt, messageID: quote.messageID, roundIDs: roundIDs,
                animationIDs: animationIDs),
            parent: quote.parent.map {
                QuotedParentSnapshot(
                    messageID: $0.messageID,
                    senderID: $0.senderID,
                    excerpt: quoteWord(
                        excerpt: $0.excerpt, messageID: $0.messageID, roundIDs: roundIDs,
                        animationIDs: animationIDs))
            })
        return named
    }

    /// Whether a lone photo/video tile draws its hairline.
    ///
    /// ONE sentence covers all three surfaces: a media tile draws a
    /// hairline only where its own pixels are not already the edge —
    /// over a balloon, or before the picture has landed.
    ///
    /// The hairline was cut for a balloon ("so a pale photo does not melt
    /// into a pale balloon"), and on a BARE message there is no balloon to
    /// melt into: what is left is a frame around a picture, which is the
    /// thing the bare treatment exists to remove. But a tile with no
    /// picture yet is not a picture — it is a reserved rectangle holding a
    /// 14%→6% wash, and on the chat background (pure white or pure black
    /// on Apple) its lower corners simply stop existing. So the stroke
    /// stays exactly as long as there is nothing else drawing an edge.
    ///
    /// NOT the album's rule. A pile's cards keep their stroke always,
    /// because there it separates photo from PHOTO: at the 6pt overlap the
    /// front card's top edge is the one line between two shots of the same
    /// scene, and before bytes the two washes stack to within 0.002 alpha
    /// of each other. Same rule on Android (`drawsHairline` in
    /// ChatItems.kt), pinned by mirrored vectors.
    static func drawsHairline(onBalloon: Bool, hasImage: Bool) -> Bool {
        onBalloon || !hasImage
    }

    /// Aggregate a message's raw reaction list into the chips the bubble
    /// draws: one per distinct emoji, in the order each emoji first
    /// appears in the list (the server preserves reaction order, so this
    /// is stable across re-renders — no popularity re-sorting jumps).
    static func reactionChips(
        _ reactions: [ReactionSnapshot],
        currentUserID: Int64
    ) -> [ReactionChip] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var mine: Set<String> = []
        for reaction in reactions {
            if counts[reaction.emoji] == nil { order.append(reaction.emoji) }
            counts[reaction.emoji, default: 0] += 1
            if reaction.userID == currentUserID { mine.insert(reaction.emoji) }
        }
        return order.map { emoji in
            ReactionChip(emoji: emoji, count: counts[emoji] ?? 0, includesMe: mine.contains(emoji))
        }
    }

    /// Expand a message's raw reaction list into the "who reacted"
    /// popover's rows: one per distinct emoji, in the same first-seen
    /// order as `reactionChips` (the two views must agree). Within an
    /// emoji, the current user shows as "You" and comes first; everyone
    /// else keeps reaction-list order under their display name from
    /// `names` ("Someone" when a reactor is no longer a known member).
    /// A blocked reactor is dropped from these ROWS and from nowhere else:
    /// `reactionChips` above keeps its COUNT, so the chip may read 3 while
    /// this popover names two. That gap is deliberate and is visible only
    /// to the blocker, who already knows they blocked somebody — whereas a
    /// count that moved would tell the BLOCKED person they had been
    /// (protocol.md, "Blocking a member").
    static func reactionDetails(
        _ reactions: [ReactionSnapshot],
        names: [Int64: String],
        currentUserID: Int64,
        // Undefaulted for the reason above.
        blockedUserIDs: Set<Int64>
    ) -> [ReactionDetail] {
        var order: [String] = []
        var others: [String: [String]] = [:]
        var otherIDs: [String: [Int64]] = [:]
        var mine: Set<String> = []
        for reaction in reactions {
            if others[reaction.emoji] == nil {
                order.append(reaction.emoji)
                others[reaction.emoji] = []
            }
            if reaction.userID == currentUserID {
                mine.insert(reaction.emoji)
            } else if !blockedUserIDs.contains(reaction.userID) {
                others[reaction.emoji, default: []].append(
                    names[reaction.userID] ?? String(localized: "Someone"))
                otherIDs[reaction.emoji, default: []].append(reaction.userID)
            }
        }
        return order.map { emoji in
            let rest = others[emoji] ?? []
            let isMine = mine.contains(emoji)
            let all = isMine ? [String(localized: "You")] + rest : rest
            // Same rule as the names: "You" leads its emoji, so my own id
            // leads it too.
            let lead = isMine ? currentUserID : otherIDs[emoji]?.first
            return ReactionDetail(emoji: emoji, names: all, leadUserID: lead)
        }
    }

    /// What hovering a chip says on the Mac (issue #134, as the Linux
    /// client has it): who chose that emoji, named exactly as "See who
    /// reacted" names them — the same rows (`reactionDetails`), so "You"
    /// leads and a blocked member is not named — and joined the way that
    /// popover joins them. Nil when the chip has nobody it may name: every
    /// reactor blocked, or no row for the emoji at all — a tooltip that is
    /// empty is noise, not information.
    static func reactorsHelp(
        _ details: [ReactionDetail],
        emoji: String,
        locale: Locale = .current
    ) -> String? {
        guard let names = details.first(where: { $0.emoji == emoji })?.names, !names.isEmpty
        else { return nil }
        return names.formatted(.list(type: .and).locale(locale))
    }
}
