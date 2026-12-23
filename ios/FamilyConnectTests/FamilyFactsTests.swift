//
//  FamilyFactsTests.swift
//  FamilyConnectTests
//
//  The family's own assistant (#166, docs/protocol.md "The family's own
//  assistant"): the wire, who is offered what, the two limits counted as
//  the server counts, a message cut into a fact, and every refusal in words.
//

import CoreGraphics
import Foundation
import Testing

@testable import FamilyConnect

@Suite("Family facts — the wire")
struct FamilyFactsWireTests {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try APICoding.decoder().decode(T.self, from: Data(json.utf8))
    }

    private static let familyHead = #""id": 3, "name": "S", "join_policy": "open""#

    @Test("the three family fields are read as sent")
    func familyFieldsAreRead() throws {
        let family = try decode(
            FamilyDTO.self,
            #"{\#(Self.familyHead), "ai_instructions": "Be brief.\nNo emoji.", "ai_facts": true, "ai_facts_editors": "members"}"#)
        #expect(family.aiInstructions == "Be brief.\nNo emoji.")
        #expect(family.aiFacts)
        #expect(family.aiFactsEditors == "members")
    }

    /// A server that predates them sends none, which is the protocol's own
    /// default: no instructions, nothing sent, only the owner adds.
    @Test("absent fields are the protocol's defaults")
    func absentFieldsAreTheDefaults() throws {
        let family = try decode(FamilyDTO.self, "{\(Self.familyHead)}")
        #expect(family.aiInstructions == "")
        #expect(family.aiFacts == false)
        #expect(family.aiFactsEditors == "owner")
    }

    /// The family rides on `/me`, which the app bootstraps from: a bad value
    /// must cost the field, never the family.
    @Test("malformed fields cost the field, not the family")
    func malformedFieldsAreTolerated() throws {
        let family = try decode(
            FamilyDTO.self,
            #"{\#(Self.familyHead), "ai_instructions": 7, "ai_facts": "yes", "ai_facts_editors": 1}"#)
        #expect(family.aiInstructions == "")
        #expect(family.aiFacts == false)
        #expect(family.aiFactsEditors == "owner")
    }

    /// The narrower answer: a value this client does not know never offers
    /// an Add the server would refuse.
    @Test("an editors value this client does not know reads as the owner alone")
    func unknownEditorsAreTheOwner() throws {
        let family = try decode(
            FamilyDTO.self, #"{\#(Self.familyHead), "ai_facts_editors": "everyone"}"#)
        #expect(family.aiFactsEditors == "owner")
    }

    /// The app keeps the family it last read; a round trip that dropped a
    /// field would show it reset after the next launch.
    @Test("a family round-trips with all three fields")
    func familyRoundTrips() throws {
        let original = try decode(
            FamilyDTO.self,
            #"{\#(Self.familyHead), "ai_instructions": "Answer in rhyme.", "ai_facts": true, "ai_facts_editors": "members"}"#)
        let again = try APICoding.decoder().decode(
            FamilyDTO.self, from: APICoding.encoder().encode(original))
        #expect(again == original)
    }

    @Test("the server's two flags are read, and absent is false")
    func assistantFlags() throws {
        let head = #""user_id": 1, "display_name": "Assistant", "mention": "@ai""#
        let both = try decode(AssistantDTO.self, #"{\#(head), "instructions": true, "facts": true}"#)
        #expect(both.instructions)
        #expect(both.facts)
        let neither = try decode(AssistantDTO.self, "{\(head)}")
        #expect(neither.instructions == false)
        #expect(neither.facts == false)
        let malformed = try decode(AssistantDTO.self, #"{\#(head), "instructions": "y", "facts": 1}"#)
        #expect(malformed.instructions == false)
        #expect(malformed.facts == false)
    }

    @Test("a fact and the list are read as sent")
    func factsAreRead() throws {
        let list = try decode(
            AssistantFactsResponse.self,
            #"{"facts": [{"id": 9, "text": "Mia is allergic to peanuts.", "added_by": 7, "created_at": "2026-12-11T09:30:00Z"}]}"#)
        #expect(list.facts.count == 1)
        #expect(list.facts[0].id == 9)
        #expect(list.facts[0].text == "Mia is allergic to peanuts.")
        #expect(list.facts[0].addedBy == 7)
        #expect(list.facts[0].createdAt != nil)
        let one = try decode(
            AssistantFactResponse.self,
            #"{"fact": {"id": 10, "text": "Wifi: summerhouse", "added_by": 3, "created_at": "2026-12-11T09:31:00Z"}}"#)
        #expect(one.fact.id == 10)
    }
}

@Suite("Family facts — the text, as the server counts it")
struct FamilyFactsTextTests {

    @Test("line endings fold to one, and both ends are trimmed")
    func normalizeFoldsAndTrims() {
        #expect(FamilyFacts.normalize("a\r\nb\rc\nd") == "a\nb\nc\nd")
        // Unicode whitespace, as Rust's `trim` reads it — a no-break space
        // and an em space included — and the inside left alone.
        #expect(FamilyFacts.normalize(" \u{00A0}\tone  two\u{2003}\n") == "one  two")
        #expect(FamilyFacts.normalize("   ") == "")
    }

    @Test("a fact is at most 500 scalars, whitespace at the ends not counted")
    func factLimit() {
        let fits = String(repeating: "a", count: 500)
        #expect(FamilyFacts.check(fits, limit: 500) == .fits(count: 500))
        #expect(FamilyFacts.check("  \(fits)\n", limit: 500) == .fits(count: 500))
        #expect(FamilyFacts.check(fits + "a", limit: 500) == .tooLong(count: 501))
        #expect(FamilyFacts.canAdd(fits))
        #expect(!FamilyFacts.canAdd(fits + "a"))
    }

    /// The server counts `chars()`, Unicode scalars: a family emoji is five
    /// of them, however one glyph it looks.
    @Test("scalars are counted, not characters")
    func scalarsAreCounted() {
        #expect(FamilyFacts.check("👨‍👩‍👧", limit: 500) == .fits(count: 5))
        #expect(FamilyFacts.length("é") == 1)
        #expect(FamilyFacts.length("e\u{0301}") == 2)
    }

    @Test("an empty fact cannot be added")
    func emptyCannotBeAdded() {
        #expect(FamilyFacts.check("", limit: 500) == .empty)
        #expect(FamilyFacts.check(" \n\t ", limit: 500) == .empty)
        #expect(!FamilyFacts.canAdd(" \n "))
    }

    @Test("a control character is refused, a line break and a tab are not")
    func controlCharacters() {
        #expect(FamilyFacts.check("bell\u{0007}", limit: 500) == .controlCharacter)
        #expect(FamilyFacts.check("a\u{0000}b", limit: 500) == .controlCharacter)
        #expect(FamilyFacts.check("one\ntwo\tthree", limit: 500) == .fits(count: 13))
        #expect(!FamilyFacts.canAdd("a\u{001B}"))
    }

    @Test("instructions are saved only when they change, and may be cleared")
    func instructionsSave() {
        #expect(!FamilyFacts.canSaveInstructions("Be brief.", stored: "Be brief."))
        // The same words once trimmed: nothing to save.
        #expect(!FamilyFacts.canSaveInstructions("Be brief.  \n", stored: "Be brief."))
        #expect(FamilyFacts.canSaveInstructions("Be kind.", stored: "Be brief."))
        // Empty CLEARS them.
        #expect(FamilyFacts.canSaveInstructions("", stored: "Be brief."))
        #expect(!FamilyFacts.canSaveInstructions("  ", stored: ""))
        let limit = String(repeating: "i", count: FamilyFacts.maxInstructionsCharacters)
        #expect(FamilyFacts.canSaveInstructions(limit, stored: ""))
        #expect(!FamilyFacts.canSaveInstructions(limit + "i", stored: ""))
        #expect(!FamilyFacts.canSaveInstructions("x\u{0007}", stored: ""))
    }

    /// Scalar by scalar, as the server compares: two spellings of "é" are
    /// two different texts, and the composed one must be sendable.
    @Test("instructions compare scalar by scalar")
    func instructionsCompareScalars() {
        #expect(FamilyFacts.canSaveInstructions("caf\u{00E9}", stored: "cafe\u{0301}"))
    }
}

@Suite("Family facts — who is offered what")
struct FamilyFactsRulesTests {

    @Test("add: the owner, or every member while the family lets them")
    func mayAdd() {
        #expect(FamilyFacts.mayAdd(serverFacts: true, isOwner: true, editors: "owner"))
        #expect(FamilyFacts.mayAdd(serverFacts: true, isOwner: true, editors: "members"))
        #expect(!FamilyFacts.mayAdd(serverFacts: true, isOwner: false, editors: "owner"))
        #expect(FamilyFacts.mayAdd(serverFacts: true, isOwner: false, editors: "members"))
        #expect(!FamilyFacts.mayAdd(serverFacts: true, isOwner: false, editors: "everyone"))
        // A server that keeps no facts offers no Add, to anybody.
        #expect(!FamilyFacts.mayAdd(serverFacts: false, isOwner: true, editors: "members"))
    }

    @Test("remove: the author, whatever the setting, and the owner, any")
    func mayRemove() {
        #expect(FamilyFacts.mayRemove(addedBy: 7, currentUserID: 7, isOwner: false))
        #expect(!FamilyFacts.mayRemove(addedBy: 7, currentUserID: 9, isOwner: false))
        #expect(FamilyFacts.mayRemove(addedBy: 7, currentUserID: 9, isOwner: true))
        #expect(!FamilyFacts.mayRemove(addedBy: 7, currentUserID: nil, isOwner: false))
    }

    @Test("remove all: the owner, and only with something to remove")
    func mayRemoveAll() {
        #expect(FamilyFacts.mayRemoveAll(isOwner: true, count: 3))
        #expect(!FamilyFacts.mayRemoveAll(isOwner: true, count: 0))
        #expect(!FamilyFacts.mayRemoveAll(isOwner: false, count: 3))
    }

    @Test("who added it: you, a name, or somebody who has left")
    func addedByLine() {
        let names: [Int64: String] = [7: "Anna"]
        #expect(
            FamilyFacts.addedByLine(addedBy: 3, currentUserID: 3, names: names)
                == String(localized: "Added by you"))
        #expect(
            FamilyFacts.addedByLine(addedBy: 7, currentUserID: 3, names: names)
                == String(localized: "Added by \("Anna")"))
        #expect(
            FamilyFacts.addedByLine(addedBy: 99, currentUserID: 3, names: names)
                == String(localized: "Added by a former member"))
    }
}

@Suite("Family facts — a message, as a fact")
struct FamilyFactsMessageTests {

    @Test("offered for words, to somebody who may add")
    func offered() {
        #expect(FamilyFacts.offersFromMessage(body: "Mia is allergic to peanuts.", isMine: true, isRecording: false, isCall: false, mayAdd: true))
        #expect(!FamilyFacts.offersFromMessage(body: "Mia is allergic to peanuts.", isMine: true, isRecording: false, isCall: false, mayAdd: false))
        // Somebody else's words are not the reader's to hand on (#262).
        #expect(!FamilyFacts.offersFromMessage(body: "Mia is allergic to peanuts.", isMine: false, isRecording: false, isCall: false, mayAdd: true))
        // A photo with no caption, or one of only spaces.
        #expect(!FamilyFacts.offersFromMessage(body: "", isMine: true, isRecording: false, isCall: false, mayAdd: true))
        #expect(!FamilyFacts.offersFromMessage(body: " \n ", isMine: true, isRecording: false, isCall: false, mayAdd: true))
        // A recording's words are not its body; a call's body is a placeholder.
        #expect(!FamilyFacts.offersFromMessage(body: "caption", isMine: true, isRecording: true, isCall: false, mayAdd: true))
        #expect(!FamilyFacts.offersFromMessage(body: "Voice call", isMine: true, isRecording: false, isCall: true, mayAdd: true))
    }

    private func snapshot(_ body: String, attachments: [AttachmentDTO] = [], call: CallDTO? = nil) -> MessageSnapshot {
        var message = MessageSnapshot(
            localID: "m:1", serverID: 500, chatID: 42, senderID: 9, body: body,
            createdAt: Date(timeIntervalSince1970: 0), state: .sent,
            attachment: attachments.first, attachments: attachments)
        message.call = call
        return message
    }

    private func voiceNote() -> AttachmentDTO {
        AttachmentDTO(
            id: 77, kind: "audio", mime: "audio/mp4", size: 4096, width: nil, height: nil,
            durationMS: 4_200, hasPreview: false, name: nil, latitude: nil, longitude: nil,
            accuracyM: nil, waveform: VoiceWaveformFlowTests.shape)
    }

    private func photo() -> AttachmentDTO {
        AttachmentDTO(
            id: 34, kind: "photo", mime: "image/jpeg", size: 4096, width: 800, height: 600,
            durationMS: nil, hasPreview: true, name: nil, latitude: nil, longitude: nil,
            accuracyM: nil)
    }

    /// The ONE rule both menus call (#167): the phone's floating panel and
    /// the Mac's native menu cannot disagree on which messages offer it.
    @Test("both menus read the same rule from a message")
    func offersFromASnapshot() {
        // The snapshots are sent by user 9.
        func offers(_ message: MessageSnapshot, me: Int64 = 9, isOwner: Bool = true, editors: String = "owner", server: Bool = true) -> Bool {
            FamilyFacts.offers(message, myID: me, serverFacts: server, isOwner: isOwner, editors: editors)
        }
        #expect(offers(snapshot("Mia is allergic to peanuts.")))
        // A photo's caption is words too.
        #expect(offers(snapshot("The gate code is on the fridge.", attachments: [photo()])))
        // A photo with no caption has nothing to keep.
        #expect(!offers(snapshot("", attachments: [photo()])))
        // A voice note is a recording, and its body is empty.
        #expect(!offers(snapshot("", attachments: [voiceNote()])))
        // A call's record carries the placeholder "Voice call" as its body.
        #expect(!offers(snapshot("Voice call", call: CallDTO(outcome: "answered", durationSecs: 60))))
        // Who may add, and whether the server keeps facts at all.
        #expect(!offers(snapshot("Mia is allergic to peanuts."), isOwner: false))
        #expect(offers(snapshot("Mia is allergic to peanuts."), isOwner: false, editors: "members"))
        #expect(!offers(snapshot("Mia is allergic to peanuts."), server: false))
        // Only on the reader's own message (#262), owner or not.
        #expect(!offers(snapshot("Mia is allergic to peanuts."), me: 10))
        #expect(!offers(snapshot("Mia is allergic to peanuts."), me: 10, editors: "members"))
    }

    @Test("a short message goes in whole, trimmed")
    func shortMessage() {
        let prefill = FamilyFacts.prefill(from: "  Gate code is 4512.\r\n")
        #expect(prefill == FamilyFacts.Prefill(text: "Gate code is 4512.", wasCut: false))
    }

    @Test("a long message is cut to 500, and says so")
    func longMessage() {
        let prefill = FamilyFacts.prefill(from: String(repeating: "a", count: 600))
        #expect(prefill.wasCut)
        #expect(FamilyFacts.length(prefill.text) == 500)
        #expect(FamilyFacts.canAdd(prefill.text))
    }

    /// Never half an emoji: a skin-toned thumb is two scalars, and with one
    /// scalar of room left the cut falls before it, not through it.
    @Test("the cut falls between characters, never inside one")
    func cutAtCharacterBoundary() {
        let body = String(repeating: "a", count: 499) + "👍🏽" + "tail"
        let prefill = FamilyFacts.prefill(from: body)
        #expect(prefill.wasCut)
        #expect(prefill.text == String(repeating: "a", count: 499))
    }

    @Test("a cut that ends on a space is trimmed again")
    func cutTrimsAgain() {
        let body = String(repeating: "a", count: 499) + " " + "bbbb"
        let prefill = FamilyFacts.prefill(from: body)
        #expect(prefill.text == String(repeating: "a", count: 499))
    }

    @Test("exactly 500 is not a cut")
    func exactlyTheLimit() {
        let body = String(repeating: "a", count: 500)
        #expect(FamilyFacts.prefill(from: body) == FamilyFacts.Prefill(text: body, wasCut: false))
    }

    /// The row the menu draws is one the hand-computed size counts — the
    /// panel is placed from `size` before layout (BlockPresentationTests).
    #if os(iOS)
    @Test("the menu grows by exactly the one row it draws")
    func menuCountsTheRow() {
        func height(_ n: Int) -> CGFloat { 44 * CGFloat(n) + CGFloat(n - 1) }
        // Reply + Copy + Share, then Reply + Copy + Add + Share.
        #expect(MessageContextMenu.size(canReply: true, canCopy: true).height == height(3))
        #expect(
            MessageContextMenu.size(canReply: true, canCopy: true, canAddFact: true).height
                == height(4))
        // Own message, the most a message with words can have: Reply, View
        // thread, Edit, Copy, Add and Share.
        #expect(
            MessageContextMenu.size(
                canReply: true, canViewThread: true, canEdit: true, canCopy: true,
                canAddFact: true
            ).height == height(6))
        // Never on a recording, whatever the flag says.
        #expect(
            MessageContextMenu.size(canReply: true, isRecording: true, canAddFact: true).height
                == MessageContextMenu.size(canReply: true, isRecording: true).height)
    }
    #endif
}

@Suite("Family facts — every refusal in words")
struct FamilyFactsFailureTests {

    private func message(_ failure: FamilyFacts.Failure) -> String? {
        if case .message(let text) = failure { return text }
        return nil
    }

    @Test("consent is asked for, not reported")
    func consent() {
        #expect(
            FamilyFacts.failure(APIError.forbidden(code: "assistant_consent_required"), action: .add)
                == .consentRequired)
    }

    @Test("a fact already gone is read again, not reported")
    func alreadyGone() {
        #expect(
            FamilyFacts.failure(APIError.notFound(code: "fact_not_found"), action: .remove)
                == .alreadyGone)
    }

    @Test("each code has its own sentence")
    func eachCode() {
        let full = message(FamilyFacts.failure(APIError.conflict(code: "facts_full", message: nil), action: .add))
        let allowance = message(FamilyFacts.failure(APIError.forbidden(code: "facts_allowance_used"), action: .add))
        let unavailable = message(FamilyFacts.failure(APIError.forbidden(code: "facts_unavailable"), action: .add))
        let author = message(FamilyFacts.failure(APIError.forbidden(code: "not_fact_author"), action: .remove))
        let ownerAdd = message(FamilyFacts.failure(APIError.forbidden(code: "not_family_owner"), action: .add))
        let ownerAll = message(FamilyFacts.failure(APIError.forbidden(code: "not_family_owner"), action: .removeAll))
        let validation = message(FamilyFacts.failure(APIError.conflict(code: "validation", message: "x"), action: .add))
        let sentences = [full, allowance, unavailable, author, ownerAdd, ownerAll, validation]
        #expect(sentences.allSatisfy { $0 != nil && !$0!.isEmpty })
        #expect(Set(sentences.compactMap { $0 }).count == sentences.count)
        #expect(full == String(localized: "The family has as many facts as this server keeps. Remove one to make room."))
        #expect(author == String(localized: "Only whoever added a fact, or the family owner, can remove it."))
    }

    @Test("a connection failure says so, whatever was being done")
    func transport() {
        let expected = String(localized: "Can't reach the server. Check your connection.")
        for action in [FamilyFacts.Action.load, .add, .remove, .removeAll] {
            #expect(message(FamilyFacts.failure(APIError.transport(URLError(.notConnectedToInternet)), action: action)) == expected)
            #expect(message(FamilyFacts.failure(APIError.throttled(retryAfter: nil), action: action)) == expected)
            #expect(message(FamilyFacts.failure(APIError.server(status: 502, message: nil), action: action)) == expected)
        }
    }

    @Test("anything else: the list could not be read, or the server refused")
    func otherwise() {
        #expect(
            message(FamilyFacts.failure(APIError.forbidden(code: "not_in_family"), action: .load))
                == String(localized: "Couldn't load the family's facts."))
        #expect(
            message(FamilyFacts.failure(APIError.forbidden(code: "not_in_family"), action: .add))
                == String(localized: "The server refused it."))
        // Consent is the 403 of ADDING; on another code it is ordinary.
        #expect(
            FamilyFacts.failure(APIError.notFound(code: nil), action: .remove)
                == .message(String(localized: "The server refused it.")))
    }
}
