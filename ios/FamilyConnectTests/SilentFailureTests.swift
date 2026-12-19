//
//  SilentFailureTests.swift
//  FamilyConnectTests
//
//  #211, the iPhone's first round of #137: things that failed without a
//  word, said in the app's own words — and the empty states that claimed
//  "nothing here" when nothing had been read.
//
//  The board's writes, an edit, the first page of a chat and the chat
//  list each answer WHY now, and these pin the answers: a board-full
//  refusal is never swallowed, an unanswered request is not passed off as
//  a refusal, a failed read is told apart from an empty one, and the
//  server's English never reaches a translated screen.
//

import Foundation
import SwiftData
import Testing
@testable import FamilyConnect

@MainActor
@Suite("Silent failures, said (#211)")
struct SilentFailureTests {

    private struct Harness {
        let coordinator: ChatSyncCoordinator
        let context: ModelContext
        let host: String

        func notes() -> [NoteEntity] {
            (try? context.fetch(FetchDescriptor<NoteEntity>())) ?? []
        }

        func tearDown() { StubURLProtocol.unregister(host: host) }
    }

    private func makeHarness(
        host: String, handler: @escaping StubURLProtocol.Handler
    ) throws -> Harness {
        StubURLProtocol.register(host: host, handler: handler)
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: ChatEntity.self, MessageEntity.self, MemberEntity.self, NoteEntity.self,
            PendingMediaItemEntity.self, GoneNoteEntity.self,
            configurations: configuration)
        let api = APIClient(
            serverURL: URL(string: "https://\(host)")!,
            session: StubURLProtocol.makeSession())
        let coordinator = ChatSyncCoordinator(modelContainer: container, api: api)
        coordinator.currentUserIDOverride = 7
        let chat = ChatEntity(chatID: 42, kind: "family", pinRank: 0, title: "The Smiths")
        container.mainContext.insert(chat)
        try container.mainContext.save()
        return Harness(coordinator: coordinator, context: container.mainContext, host: host)
    }

    nonisolated private static func refusal(_ status: Int, code: String, message: String = "nope") -> StubResponse {
        .json(status, #"{"error": {"code": "\#(code)", "message": "\#(message)"}}"#)
    }

    nonisolated private static let note = """
        {"note": {"id": 1, "author_id": 7, "text": "Milk", "color": "yellow",
                  "x": 0.2, "y": 0.3, "board_seq": 10,
                  "created_at": "2026-08-22T12:00:00Z", "updated_at": "2026-08-22T12:00:00Z"}}
        """

    // MARK: - The board

    @Test("a note the board has no room for says so, and nothing is stored")
    func boardFullIsSaid() async throws {
        let harness = try makeHarness(host: "silent-board-full.test") { request in
            request.method == "POST" ? Self.refusal(409, code: "board_full") : .empty(204)
        }
        defer { harness.tearDown() }

        let failure = await harness.coordinator.addNote(
            text: "Milk", color: "yellow", size: "medium", font: "plain", x: 0.2, y: 0.3)

        #expect(failure == String(localized: "The board is full. Take a note down to make room for this one."))
        #expect(harness.notes().isEmpty)
    }

    @Test("a note that landed answers nil and is on the wall")
    func savedNoteAnswersNil() async throws {
        let harness = try makeHarness(host: "silent-board-saved.test") { request in
            request.method == "POST" ? .json(201, Self.note) : .empty(204)
        }
        defer { harness.tearDown() }

        let failure = await harness.coordinator.addNote(
            text: "Milk", color: "yellow", size: "medium", font: "plain", x: 0.2, y: 0.3)

        #expect(failure == nil)
        #expect(harness.notes().map(\.noteID) == [1])
    }

    @Test("an unanswered request is said as that, not as a refusal")
    func offlineIsNotARefusal() async throws {
        let harness = try makeHarness(host: "silent-board-offline.test") { _ in
            .failure(URLError(.notConnectedToInternet))
        }
        defer { harness.tearDown() }

        let failure = await harness.coordinator.addNote(
            text: "Milk", color: "yellow", size: "medium", font: "plain", x: 0.2, y: 0.3)

        #expect(failure == String(localized: "Can't reach the server. Check your connection."))
    }

    @Test("a refused delete leaves the note and says why; a refused move and answer say theirs")
    func refusedWritesSayWhich() async throws {
        let harness = try makeHarness(host: "silent-board-refused.test") { _ in
            Self.refusal(400, code: "validation")
        }
        defer { harness.tearDown() }
        harness.coordinator.applyNote(NoteDTO(
            id: 1, authorID: 7, text: "Milk", color: "yellow", size: "medium", font: nil,
            kind: nil, attachment: nil, startsAt: nil, endsAt: nil, place: nil, rsvps: nil,
            items: nil, mentions: nil, x: 0.2, y: 0.3,
            createdAt: .now, updatedAt: .now, boardSeq: 10, contentSeq: nil, deleted: nil))

        #expect(await harness.coordinator.deleteNote(id: 1)
            == String(localized: "Couldn't delete that. Try again."))
        #expect(harness.notes().map(\.noteID) == [1])
        #expect(await harness.coordinator.updateNote(id: 1, x: 0.5, y: 0.5)
            == String(localized: "Couldn't move that note. Try again."))
        #expect(await harness.coordinator.updateNote(id: 1, text: "Eggs")
            == String(localized: "Couldn't save that. Try again."))
        #expect(await harness.coordinator.answerEvent(id: 1, answer: "going")
            == String(localized: "Couldn't save your answer. Try again."))
    }

    @Test("a wall that couldn't be read says so, and one that was read says that")
    func loadBoardAnswersWhetherItRead() async throws {
        let failing = try makeHarness(host: "silent-board-load-fail.test") { _ in
            .failure(URLError(.timedOut))
        }
        #expect(await failing.coordinator.loadBoard() == false)
        failing.tearDown()

        let reading = try makeHarness(host: "silent-board-load.test") { _ in
            .json(200, #"{"notes": [], "max_board_seq": 0}"#)
        }
        defer { reading.tearDown() }
        #expect(await reading.coordinator.loadBoard() == true)
    }

    // MARK: - Editing

    @Test("a refused edit comes back with its reason")
    func editRefusals() async throws {
        let harness = try makeHarness(host: "silent-edit.test") { request in
            request.method == "PATCH" ? Self.refusal(400, code: "message_too_long") : .empty(204)
        }
        defer { harness.tearDown() }

        let refusal = await harness.coordinator.edit(messageServerID: 100, in: 42, body: "Dinner at 8?")
        #expect(refusal == .tooLong)
        #expect(refusal?.notice == String(localized: "The edit is longer than this server allows."))
    }

    @Test("each refusal of an edit is said as what it is")
    func editRefusalMapping() {
        #expect(EditRefusal(URLError(.notConnectedToInternet)) == .other)
        #expect(EditRefusal(APIError.transport(URLError(.notConnectedToInternet))) == .unreachable)
        #expect(EditRefusal(APIError.conflict(code: "message_too_long", message: nil)) == .tooLong)
        #expect(EditRefusal(APIError.conflict(code: "not_message_author", message: nil)) == .gone)
        #expect(EditRefusal(APIError.conflict(code: "message_not_found", message: nil)) == .gone)
        #expect(EditRefusal(APIError.notFound(code: "message_not_found")) == .gone)
        #expect(EditRefusal(APIError.server(status: 500, message: nil)) == .other)
    }

    // MARK: - Empty is not the same as unread

    @Test("a first page that couldn't be read is told apart from an empty chat")
    func firstPageFailureIsNotEmpty() async throws {
        let failing = try makeHarness(host: "silent-first-page-fail.test") { _ in
            .failure(URLError(.notConnectedToInternet))
        }
        #expect(await failing.coordinator.loadOlderPage(chatID: 42) == nil)
        // The old door still answers a count, for the callers that page.
        #expect(await failing.coordinator.loadOlder(chatID: 42) == 0)
        failing.tearDown()

        let empty = try makeHarness(host: "silent-first-page-empty.test") { _ in
            .json(200, #"{"messages": []}"#)
        }
        defer { empty.tearDown() }
        #expect(await empty.coordinator.loadOlderPage(chatID: 42) == 0)
    }

    @Test("a resync that couldn't read the chat list says so, and a new account starts unread")
    func chatListFailureIsRemembered() async throws {
        let harness = try makeHarness(host: "silent-chat-list.test") { _ in
            .failure(URLError(.notConnectedToInternet))
        }
        defer { harness.tearDown() }
        #expect(!harness.coordinator.hasListedChats)
        #expect(!harness.coordinator.chatListFailed)

        await harness.coordinator.resync()

        #expect(harness.coordinator.chatListFailed)
        #expect(!harness.coordinator.hasListedChats)

        harness.coordinator.forgetChatList()
        #expect(!harness.coordinator.chatListFailed)
    }

    // MARK: - Words

    @Test("a chat that couldn't be opened says why")
    func openChatFailure() {
        #expect(ChatSyncCoordinator.openChatFailure(APIError.transport(URLError(.timedOut)))
            == String(localized: "Can't reach the server. Check your connection."))
        #expect(ChatSyncCoordinator.openChatFailure(APIError.server(status: 502, message: nil))
            == String(localized: "The server couldn't open a chat with them. Try again."))
    }

    @Test("registration never shows the server's English")
    func authRefusalsAreTheAppsOwn() {
        let english = "username must be 3-32 characters"
        #expect(AuthView.describe(
            APIError.conflict(code: "validation", message: english), isLogin: false)
            == String(localized: "Usernames are 3–32 letters, digits, dots or underscores. Passwords need at least 8 characters."))
        #expect(AuthView.describe(
            APIError.conflict(code: "something_new", message: english), isLogin: false)
            == String(localized: "The server rejected the request."))
        #expect(AuthView.describe(
            APIError.conflict(code: "username_taken", message: english), isLogin: false)
            == String(localized: "That username is taken."))
    }

    @Test("in a thread, a reply's quote of the root goes; any other quote stays")
    func rootQuoteDropped() {
        let toRoot = MessageSnapshot(
            localID: "s:101", serverID: 101, chatID: 42, senderID: 9, body: "Yes",
            createdAt: .now, state: .sent,
            replyTo: ReplyToSnapshot(messageID: 100, senderID: 7, excerpt: "Dinner?"),
            threadRootID: 100)
        let toReply = MessageSnapshot(
            localID: "s:102", serverID: 102, chatID: 42, senderID: 7, body: "Great",
            createdAt: .now, state: .sent,
            replyTo: ReplyToSnapshot(messageID: 101, senderID: 9, excerpt: "Yes"),
            threadRootID: 100)

        #expect(MessagePresentation.droppingRootQuote(toRoot, rootID: 100).replyTo == nil)
        #expect(MessagePresentation.droppingRootQuote(toReply, rootID: 100).replyTo?.messageID == 101)
    }
}

#if os(iOS)
@MainActor
@Suite("Settings names the join policy (#211)")
struct SettingsJoinPolicyTests {
    @Test("all three policies, in Manage Family's words")
    func threePolicies() {
        #expect(SettingsView.joinPolicyLabel("open") == String(localized: "Join immediately"))
        #expect(SettingsView.joinPolicyLabel("approval") == String(localized: "Need approval"))
        // It said "Approval" for a family nobody may join.
        #expect(SettingsView.joinPolicyLabel("closed") == String(localized: "Nobody"))
        #expect(SettingsView.joinPolicyLabel("invite_only") == "invite_only")
    }
}
#endif
