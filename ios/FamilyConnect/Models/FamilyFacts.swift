//
//  FamilyFacts.swift
//  FamilyConnect
//
//  The rules of the family's own assistant that this device decides
//  (docs/protocol.md, "The family's own assistant", #166): the owner's
//  instructions, and the facts the family saves for its assistant to know.
//
//  Nothing is trained. The server keeps the facts, and with each question
//  it sends the five closest to that question as background. What this
//  device decides is only who is OFFERED what, how long a text may be, and
//  what each refusal says:
//
//    * The facts screen exists where the server keeps facts
//      (`assistant.facts`). Every member may READ the list.
//    * ADD is the owner's, or every member's while the family's
//      `ai_facts_editors` is "members" (`mayAdd`).
//    * REMOVE is whoever added the fact, whatever that setting now says,
//      and the owner on every fact (`mayRemove`); REMOVE ALL is the
//      owner's (`mayRemoveAll`).
//    * A fact is at most 500 characters and the instructions 2,000, both
//      counted as the server counts them (`check`).
//
//  The server enforces every one of these; the client's copy is there so
//  nobody is offered a button that can only be refused.
//

import Foundation

nonisolated enum FamilyFacts {

    /// The longest fact, in Unicode scalars once trimmed — the server's
    /// `AssistantFact::MAX_CHARS`.
    static let maxFactCharacters = 500
    /// The longest instructions — the server's `MAX_AI_INSTRUCTIONS_CHARS`.
    static let maxInstructionsCharacters = 2000

    // MARK: - The text, as the server keeps it

    /// The text as the server will keep it: every line ending made one
    /// "\n", and both ends trimmed of whitespace (the server's `normalized`).
    ///
    /// Scalar by scalar on purpose. Swift reads "\r\n" as ONE Character, so
    /// a Character-level replace would miss the pair the server folds.
    static func normalize(_ raw: String) -> String {
        var folded: [Unicode.Scalar] = []
        var afterReturn = false
        for scalar in raw.unicodeScalars {
            if scalar == "\r" {
                folded.append("\n")
                afterReturn = true
                continue
            }
            if scalar == "\n", afterReturn {
                afterReturn = false
                continue
            }
            afterReturn = false
            folded.append(scalar)
        }
        // Rust's `str::trim`: the Unicode White_Space property, both ends.
        var start = 0
        var end = folded.count
        while start < end, folded[start].properties.isWhitespace { start += 1 }
        while end > start, folded[end - 1].properties.isWhitespace { end -= 1 }
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: folded[start..<end])
        return String(kept)
    }

    /// The length the server counts: Unicode scalars.
    static func length(_ text: String) -> Int {
        text.unicodeScalars.count
    }

    /// A control character the server refuses: any but a line break or a
    /// tab, the two a person types into a paragraph.
    private static func isRefused(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t"
    }

    /// What a typed text would be, measured against a limit.
    enum Check: Equatable, Sendable {
        /// Nothing but whitespace. A fact cannot be empty; instructions
        /// can, and empty CLEARS them.
        case empty
        case fits(count: Int)
        /// Over the limit, by the server's count. Refused in words beside
        /// the field and never cut as it is typed: a pasted paragraph
        /// quietly made shorter is a different paragraph.
        case tooLong(count: Int)
        /// A control character nobody types, from a paste. Refused in
        /// words, as the server would refuse it.
        case controlCharacter
    }

    static func check(_ raw: String, limit: Int) -> Check {
        let text = normalize(raw)
        if text.unicodeScalars.contains(where: isRefused) { return .controlCharacter }
        let count = length(text)
        if count == 0 { return .empty }
        return count > limit ? .tooLong(count: count) : .fits(count: count)
    }

    /// Whether a fact as typed can be sent.
    static func canAdd(_ raw: String) -> Bool {
        if case .fits = check(raw, limit: maxFactCharacters) { return true }
        return false
    }

    /// Whether the instructions as typed can be saved over what the server
    /// holds: different from it (scalar by scalar, as the server compares),
    /// and not refused. Empty may be saved — it clears them.
    static func canSaveInstructions(_ draft: String, stored: String) -> Bool {
        switch check(draft, limit: maxInstructionsCharacters) {
        case .tooLong, .controlCharacter:
            return false
        case .empty, .fits:
            return Array(normalize(draft).unicodeScalars) != Array(stored.unicodeScalars)
        }
    }

    // MARK: - Who is offered what

    /// Add: the server keeps facts, and the caller is the owner or the
    /// family lets every member add. Anything but "members" is the owner
    /// alone — the narrower answer, so a value this client does not know
    /// never offers an Add the server refuses.
    static func mayAdd(serverFacts: Bool, isOwner: Bool, editors: String) -> Bool {
        serverFacts && (isOwner || editors == "members")
    }

    /// Remove one: the owner, any fact; anybody else, the facts they added.
    static func mayRemove(addedBy: Int64, currentUserID: Int64?, isOwner: Bool) -> Bool {
        if isOwner { return true }
        guard let currentUserID else { return false }
        return addedBy == currentUserID
    }

    /// Remove all: the owner, and only when there is something to remove.
    static func mayRemoveAll(isOwner: Bool, count: Int) -> Bool {
        isOwner && count > 0
    }

    /// Who added a fact, for the line under it. A fact outlives its author
    /// leaving the family, so a name the roster no longer has is said as
    /// such rather than as "Someone", which could be anybody.
    static func addedByLine(addedBy: Int64, currentUserID: Int64?, names: [Int64: String]) -> String {
        if addedBy == currentUserID { return String(localized: "Added by you") }
        if let name = names[addedBy] { return String(localized: "Added by \(name)") }
        return String(localized: "Added by a former member")
    }

    // MARK: - A message, as a fact

    /// Does a message's menu offer "Add to family facts"? For somebody who
    /// may add, on their OWN message (#262) — somebody else's words, maybe
    /// from a chat the rest of the family cannot see, are not theirs to hand
    /// to the family and its assistant; a fact about anyone can still be
    /// typed on Family Facts — and for a message with words in it: never a
    /// recording, whose words are not its body, and never a call's record,
    /// whose body is a placeholder.
    static func offersFromMessage(body: String, isMine: Bool, isRecording: Bool, isCall: Bool, mayAdd: Bool) -> Bool {
        mayAdd && isMine && !isRecording && !isCall && !normalize(body).isEmpty
    }

    /// The same, read from a message as both platforms hold it — ONE call
    /// for the phone's menu and the Mac's, so the two cannot disagree on
    /// which messages offer it.
    static func offers(
        _ message: MessageSnapshot, myID: Int64, serverFacts: Bool, isOwner: Bool, editors: String
    ) -> Bool {
        offersFromMessage(
            body: message.body,
            isMine: message.senderID == myID,
            isRecording: MessagePresentation.isRecordingMessage(message),
            isCall: message.call != nil,
            mayAdd: mayAdd(serverFacts: serverFacts, isOwner: isOwner, editors: editors))
    }

    /// A message's text, ready for the Add field.
    struct Prefill: Equatable, Sendable {
        let text: String
        /// The message was longer than a fact holds. The sheet SAYS so: the
        /// text is cut where the person can see it, never quietly.
        let wasCut: Bool
    }

    /// The text as the server will keep it, cut to the most a fact holds —
    /// at a CHARACTER boundary, so an emoji or an accented letter is never
    /// split into a broken one — and trimmed again where the cut fell.
    static func prefill(from body: String) -> Prefill {
        let text = normalize(body)
        guard length(text) > maxFactCharacters else { return Prefill(text: text, wasCut: false) }
        var kept = ""
        var count = 0
        for character in text {
            let scalars = character.unicodeScalars.count
            if count + scalars > maxFactCharacters { break }
            kept.append(character)
            count += scalars
        }
        return Prefill(text: normalize(kept), wasCut: true)
    }

    // MARK: - Refusals

    enum Action: Equatable, Sendable {
        case load, add, remove, removeAll
    }

    /// What a failed request becomes on screen.
    enum Failure: Equatable, Sendable {
        /// `assistant_consent_required`: a fact is the adder's words going
        /// to the model, so it needs their consent, as asking does. The
        /// screen asks the question the app already asks, and adds again
        /// on a yes.
        case consentRequired
        /// `fact_not_found`: somebody removed it already. Not an error to
        /// show — the list is read again.
        case alreadyGone
        case message(String)
    }

    /// Sorted from what the request threw. Only the protocol's code decides
    /// a refusal; anything else is an ordinary failure.
    static func failure(_ error: Error, action: Action) -> Failure {
        switch error as? APIError {
        case .forbidden(code: "assistant_consent_required"?):
            return .consentRequired
        case .notFound(code: "fact_not_found"?):
            return .alreadyGone
        case .conflict(code: "facts_full"?, message: _):
            return .message(String(localized: "The family has as many facts as this server keeps. Remove one to make room."))
        case .forbidden(code: "facts_allowance_used"?):
            return .message(String(localized: "This family has used its allowance of facts. Remove one to make room."))
        case .forbidden(code: "facts_unavailable"?):
            return .message(String(localized: "This server can't keep new facts for the assistant right now."))
        case .forbidden(code: "not_fact_author"?):
            return .message(String(localized: "Only whoever added a fact, or the family owner, can remove it."))
        case .forbidden(code: "not_family_owner"?):
            return .message(
                action == .removeAll
                    ? String(localized: "Only the family owner can remove every fact.")
                    : String(localized: "Only the family owner can add facts now."))
        case .conflict(code: "validation"?, message: _):
            return .message(String(localized: "A fact can't be empty, and can be at most 500 characters."))
        case .transport, .throttled, .server:
            return .message(String(localized: "Can't reach the server. Check your connection."))
        default:
            return .message(
                action == .load
                    ? String(localized: "Couldn't load the family's facts.")
                    : String(localized: "The server refused it."))
        }
    }
}
