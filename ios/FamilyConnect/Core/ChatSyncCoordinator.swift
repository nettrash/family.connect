//
//  ChatSyncCoordinator.swift
//  FamilyConnect
//
//  The one place where the wire (REST + WebSocket) meets the store
//  (SwiftData). Owns the APIClient and the ChatSocket, consumes the
//  socket's event stream, and applies every inbound message through a
//  single dedup matrix so nothing else in the app ever has to reason
//  about duplicates:
//
//    inbound MessageDTO →
//      1. (chat_id, client_msg_id) matches a local row  → OUR message
//         coming back: update in place (serverID, server createdAt,
//         status → sent). The bubble keeps its "c:" identity.
//      2. a "s:<id>" row exists                         → re-delivery
//         (resync page overlapping a live frame): idempotent update.
//      3. otherwise                                     → insert "s:<id>".
//
//  SEND PIPELINE (optimistic): `send` inserts a pending row immediately
//  (the bubble appears before any network I/O), then a background deliver
//  races the socket ack against a 10 s clock; on loss it falls back to
//  REST *with the same client_msg_id* — the server dedups, so the worst
//  case of "ack was in flight while we POSTed" is the same message twice
//  on the wire and once in the store. Failure marks the row `failed` for
//  tap-to-retry (same uuid again — still idempotent).
//
//  RESYNC (protocol.md §Best-effort delivery, the socket is a live wire
//  not a queue): on every (re)connect and foregrounding —
//    1. GET /me           — membership reconcile (kicked → AppSession),
//    2. GET /families/mine — roster upsert for name resolution,
//    3. GET /chats        — chat upsert; server unread_count wins; the
//                           caller's own last_read_message_id is applied
//                           monotonically and any chat whose marker MOVED
//                           has its stale banners taken down (it was read
//                           on another of this person's devices); local
//                           DIRECT chats the response does not list are
//                           dropped with their messages (the general
//                           repair for an account deletion this device
//                           was offline for),
//    4. SyncPlan after_id  — per-chat catch-up loops (limit 100) until a
//                           short page,
//    5. SyncPlan after_seq — per-chat reaction, edit and poll catch-up
//                           loops, each where the server's max_*_seq is
//                           ahead of the cursor we hold for it,
//    6. outbox sweep      — pending rows older than 30 s re-delivered.
//
//  UNREAD: a chat is read when — and only when — someone is looking at
//  its newest message with the app in front of them. That is ChatPresence,
//  published by the conversation views and consulted here in exactly two
//  places: the live-message path (which suppresses the bump instead of
//  bumping and clearing, so the icon badge does not flicker) and
//  `markRead`. Nothing else in this file may mark anything read — see
//  ChatPresence for what a mistaken read costs, which is the badge on
//  every device that person owns, forever.
//
//  @MainActor because it mutates ModelContainer.mainContext and
//  @Observable state that SwiftUI reads; the blocking work all lives in
//  the APIClient / ChatSocket actors it awaits into.
//

import Foundation
import Observation
import os
import SwiftData

/// What asking the assistant for an event's backdrop came to
/// (docs/protocol.md, "Board").
nonisolated enum BackdropOutcome: Equatable, Sendable {
    /// The picture's id — the NEW attachment a redraw makes, which the
    /// sheet that asked has to be told, since it holds the note as it was.
    case drawn(attachmentID: Int64)
    /// `picture_refused`: the provider's own filter would not draw this
    /// title. Terminal — the same title gets the same refusal.
    case refused
    /// `assistant_consent_required` (403): the author has not agreed that
    /// their words may go to the model, and the title is their words.
    /// Nothing was sent. Not a failure to report but the consent question
    /// to ask — the screen asks before it offers, and this is the backstop
    /// for a consent withdrawn on another device (protocol.md, "Consenting
    /// to the assistant").
    case consentRequired
    /// `ai_allowance_used` (403): a paid family past this month's pictures
    /// (docs/protocol.md, "Paid families"). The note is untouched; asking
    /// again works once the allowance renews on `renewsAt`.
    case allowanceUsed(renewsAt: Date)
    /// Anything else: no images deployment, a transport failure, the
    /// provider's own failure (`internal`), a picture that never landed.
    case failed

    /// Sorted from what the request threw. Only the protocol's code decides
    /// a refusal; a 400 with any other code is an ordinary failure, and so
    /// is a 403 with any code but the consent and allowance ones.
    init(error: Error, now: Date = .now) {
        switch error {
        case APIError.conflict(let code, _) where code == "picture_refused":
            self = .refused
        case APIError.forbidden(let code) where code == "assistant_consent_required":
            self = .consentRequired
        case APIError.forbidden(let code) where code == "ai_allowance_used":
            self = .allowanceUsed(renewsAt: PaidFamilies.nextMonthStartUTC(after: now))
        default:
            self = .failed
        }
    }

    /// Does the screen answer this by showing the consent sheet — and
    /// drawing again on a yes?
    ///
    /// Only for the consent refusal, and only where this client can ask
    /// the question at all: a server that names no processor cannot be
    /// consented to (`AssistantConsent.isAvailable`), so there the answer
    /// is the failure it always was.
    func asksForConsent(processor: String?) -> Bool {
        self == .consentRequired && AssistantConsent.isAvailable(processor: processor)
    }

    /// What the sheet says, nil when there is nothing to say. A refusal
    /// reads as a refused answer does (protocol.md, "Board"), because it
    /// is the same thing: asking again in the same words will not help.
    var failureMessage: String? {
        switch self {
        case .drawn: nil
        case .refused:
            String(localized: "The assistant's provider refused that. Try putting it another way.")
        case .allowanceUsed(let renewsAt):
            PaidFamilies.assistantAllowanceUsed(renewsAt: renewsAt)
        // Shown only where the question cannot be asked
        // (`asksForConsent`): then it is simply the backdrop failing.
        case .consentRequired, .failed: String(localized: "Couldn't draw that.")
        }
    }
}

@MainActor @Observable
final class ChatSyncCoordinator {

    enum ConnectionState: Equatable {
        case connected
        case connecting
        case offline
    }

    // MARK: - Observable state

    private(set) var connectionState: ConnectionState = .offline

    /// chatID → (userID → last typing frame). Never persisted; entries
    /// older than 5 s are pruned so "X is typing…" can't get stuck.
    private(set) var typingByChat: [Int64: [Int64: Date]] = [:]

    /// Who is looking at what, right now — see ChatPresence, which is the
    /// only definition of that in this app. Published by whichever
    /// conversation view is on screen; read by the unread rule in
    /// `updateChat` and by the Mac's local notification in `announce`,
    /// which must never disagree about it.
    ///
    /// This replaced a plain `activeChatID` whose `didSet` marked the chat
    /// read, i.e. a chat was read by APPEARING. Mounting the view on a Mac
    /// that launched behind every other window read the family chat;
    /// clicking the Dock icon to see what had arrived destroyed the count
    /// in the same gesture; and because the claim survived backgrounding on
    /// iOS, the next resync walked every missed message through the read
    /// path and threw away the count it had just fetched from the server.
    private(set) var presence: ChatPresence?

    /// Publish what the person in front of `chatID` can currently see, and
    /// read the chat when all of it is true.
    ///
    /// The view calls this from every hook that can change one of the three
    /// facts — appearing, the bottom sentinel's geometry, the opening
    /// settle, new messages, and the scene or window becoming (un)frontmost
    /// — rather than deciding for itself what "read" means. Unconditional
    /// on purpose: `markRead` is a cheap no-op when there is nothing to
    /// read, and re-asking on an unchanged presence is what catches the
    /// case where the thread scrolled to a new message without the sentinel
    /// ever leaving the viewport.
    func updatePresence(chatID: Int64, isAtNewest: Bool, isFrontmost: Bool) {
        presence = ChatPresence(chatID: chatID, isAtNewest: isAtNewest, isFrontmost: isFrontmost)
        if isAtNewest && isFrontmost { markRead(chatID: chatID) }
    }

    /// Give up the claim — but only if it is still ours, because on the Mac
    /// another window may have taken it since. Without that guard, closing
    /// one window clears the claim of another that is still on screen, and
    /// every message arriving in it starts bumping the badge of a chat the
    /// user is looking at.
    func releasePresence(chatID: Int64) {
        if presence?.chatID == chatID { presence = nil }
    }

    /// Is the user genuinely reading this chat this instant? The one
    /// question, asked in the one way.
    func isReading(_ chatID: Int64) -> Bool {
        presence?.isReading(chatID) ?? false
    }

    // MARK: - Collaborators

    let api: APIClient
    private let socket: ChatSocket
    private let modelContext: ModelContext
    private(set) weak var session: AppSession?
    private weak var callManager: CallManager?
    /// Where the scene is, as `enterBackground`/`resumeForeground` last
    /// said — consulted when a call ends to decide whether the socket it
    /// kept alive should now go.
    private var isInBackground = false
    private weak var attachmentStore: AttachmentStore?

    /// Told the id of every chat this device drops, after its rows are gone
    /// — so whatever keeps per-chat state OUTSIDE the store (the parked "not
    /// sent" voice notes) can let it go too. Wired by the app; a test leaves
    /// it nil and touches nothing on disk.
    var onChatDropped: (@MainActor (Int64) -> Void)?

    /// Called after a family roster has been written to the store — a
    /// member joined, left, was renamed or deleted their account — and
    /// after this device dropped a family it is no longer in. Set by
    /// the composition root, which uses it to tell the system that the
    /// people its Shortcuts phrases name have changed (MessageIntents); the
    /// coordinator itself knows nothing about Shortcuts.
    var onRosterChanged: (@MainActor () -> Void)?

    /// Groups that changed by frame or by this device's own request while a
    /// `GET /chats` was in flight, and so cannot be judged by that response
    /// (docs/protocol.md, "Groups", 2026-10-22). The list was built before
    /// it was sent: a group created or joined since is ABSENT from it and
    /// must not be pruned for that, and a group left or deleted since is
    /// still PRESENT in it and must not be brought back. Cleared as each
    /// request starts; nil while none is running, so nothing collects.
    private var chatsUpsertedDuringList: Set<Int64>?
    private var chatsRemovedDuringList: Set<Int64>?

    // MARK: - Internals

    private var socketTask: Task<Void, Never>?
    private var typingPruneTask: Task<Void, Never>?
    /// clientMsgID → the deliver call awaiting its ack.
    private var ackWaiters: [String: CheckedContinuation<Bool, Never>] = [:]
    /// localIDs with a deliver in flight, so the outbox sweep can't
    /// double-race a message that is already being delivered.
    private var deliveriesInFlight: Set<String> = []
    /// chatID → when we last sent a typing frame (client-side throttle).
    private var lastTypingSentAt: [Int64: Date] = [:]
    private var isResyncing = false

    /// Whether a resync has read the chat list since this account signed
    /// in, and whether the last one that tried could not. Until the first
    /// read lands, an empty list means "not read yet", and after a failed
    /// one it means "couldn't read" — never "no chats", which every member
    /// of a family has at least the family chat to contradict (#211).
    private(set) var hasListedChats = false
    private(set) var chatListFailed = false

    /// A new account starts unread: the sign-out path wipes the store.
    func forgetChatList() {
        hasListedChats = false
        chatListFailed = false
    }

    /// chatID → the ids of the messages a live `message` frame has bumped
    /// its unread count for, and which no `GET /chats` response has been
    /// shown to have counted yet.
    ///
    /// IDS RATHER THAN A COUNT, and that is the whole correction. The
    /// repair in resync step 3 used to be a counter difference across the
    /// await, which assumes the server's `unread_count` always predates a
    /// message delivered mid-flight. It does not: the server commits a
    /// message and THEN broadcasts it, and the chat-list query is served
    /// concurrently — so a message can be in the count AND arrive as a
    /// frame before the response lands, and adding a blind delta counted it
    /// twice. A badge of 2 for one unread message, until something else
    /// refreshed it. An id can be checked against what the response says
    /// the server had seen; a number cannot.
    ///
    /// See `uncountedBumps`, which is also where they are forgotten.
    private var liveBumpedMessageIDs: [Int64: Set<Int64>] = [:]

    /// Chats with a read report on the wire. The local marker no longer
    /// advances before the post succeeds (see `markRead`), so this is what
    /// stops a reader who scrolls while the network is slow from stacking a
    /// report per scroll event.
    private var readPostsInFlight: Set<Int64> = []

    /// chatID → the highest read target that became due while that chat's
    /// report was still on the wire.
    ///
    /// Coalescing is the point of the in-flight set; DROPPING is not, and
    /// dropping is what it did. Two messages landing 200 ms apart in a chat
    /// somebody is reading produce two `markRead` calls, and the second one
    /// used to return and be forgotten: nothing re-enters `markRead` on its
    /// own afterwards, because the sentinel's geometry did not change, the
    /// scene did not change, and no further message arrived. The server's
    /// marker then stayed one message behind a reader who had seen it — a
    /// stale read receipt for the sender, and a badge the next `GET /chats`
    /// re-inflated onto the conversation they were looking at.
    private var pendingReadTargets: [Int64: Int64] = [:]

    /// How long the socket ack may take before REST wins the race.
    /// Internal + variable so the send-pipeline tests don't wait 10 s.
    var ackTimeout: TimeInterval = 10

    /// Pending rows older than this are re-sent by the outbox sweep —
    /// the floor for a row that has never been attempted (the app died
    /// mid-send). A row whose attempt FAILED carries its own schedule in
    /// `nextAttemptAt` and is not held behind this.
    var outboxAge: TimeInterval = 30

    /// Automatic re-sends before a transient failure is finally shown to
    /// the user as a red bubble (docs/protocol.md, "Sending on an
    /// unreliable network"). Bounded, and it gives up VISIBLY: a failed
    /// row with a retry affordance is this app promising that nothing
    /// else is coming.
    var maxSendAttempts = 6

    /// Backoff between those attempts, full jitter, the same shape the
    /// reconnect loop uses — a family's devices come back at the same
    /// instant and must not re-send in lockstep.
    var sendBackoff = ReconnectBackoff(base: 2, cap: 60)

    /// Wakes the outbox when the earliest `nextAttemptAt` comes due. One
    /// task at a time; rescheduled whenever a nearer deadline appears.
    private var outboxWake: Task<Void, Never>?

    /// Retained so the context can never outlive its store — see `init`.
    private let modelContainer: ModelContainer

    /// Chats with a media upload running. Keeps two sets in one chat from
    /// racing each other into the wrong order.
    private var mediaUploadsInFlight: Set<Int64> = []

    /// "The network came back" — a trigger this app did not have. Owned
    /// here because both things it drives live here: the socket's backoff,
    /// which is cut short, and the outbox, which is flushed.
    let reachability: NetworkReachability

    /// Push-registration hook (PushRegistrar.ensureRegistered), injected
    /// at composition time and awaited at the end of every resync — see
    /// step 6 there. A closure so the coordinator stays UIKit-free; the
    /// no-op default keeps coordinator tests inert.
    var ensurePushRegistration: () async -> Void = {}

    /// Test seam: lets tests attribute "mine" without touching the app's
    /// real UserDefaults. The app never sets it.
    var currentUserIDOverride: Int64?

    /// Test seam: where a counted reaction is written (#135), so tests need
    /// neither the app's real UserDefaults nor a signed-in account. The app
    /// never sets it.
    var reactionUsageOverride: (store: ReactionUsage, account: ReactionRecents.Account)?

    /// Moves each time a reaction is counted (#135). The Mac's "React"
    /// submenu reads it, so a menu built before the count is rebuilt with
    /// the new quick row; the number itself means nothing.
    private(set) var reactionUsageRevision = 0

    /// Test seam: `connectionState` is `private(set)` and every real path to
    /// it runs through the socket, which unit tests do not start. The app
    /// never calls this.
    func overrideConnectionState(_ state: ConnectionState) {
        connectionState = state
    }
    /// Who "mine" means. Internal rather than private: the Mac's message
    /// row decides which side a balloon sits on, and asking the session
    /// for it there would be a second source of the same truth.
    var currentUserID: Int64 { currentUserIDOverride ?? AppSettings.currentUserID ?? -1 }

    /// The delivery started by the most recent `send`/`sendMedia`.
    ///
    /// Test seam, and a sharp one: those two return as soon as the row is
    /// enqueued, leaving delivery running in a detached Task. A test whose
    /// ModelContainer goes out of scope while that Task is still touching
    /// the context does not fail — SwiftData TRAPS, taking the whole test
    /// process with it. Awaiting this is how a test stays alive until the
    /// row has settled. Nothing in the app reads it.
    private(set) var pendingDelivery: Task<Void, Never>?

    /// The read markers the most recent resync TO REACH THE CHAT LIST
    /// found further along than this device had recorded — the chats
    /// somebody read on another of this person's devices, and so exactly
    /// the chats whose delivered banners it took down. A resync that fell
    /// over before GET /chats leaves the previous answer standing, because
    /// it learned nothing to replace it with.
    ///
    /// Test seam, and the only way to assert that TRIGGER: what it drives
    /// is UNUserNotificationCenter, which a unit test has nothing to look
    /// at and no way to put anything into. Nothing in the app reads it.
    private(set) var lastResyncReadElsewhere: [Int64: Int64] = [:]

    /// The read report started by the most recent `markRead`.
    ///
    /// Test seam, the twin of `pendingDelivery` and sharp for the same
    /// reason: the local marker now advances INSIDE that task, once the
    /// server has actually taken the read, so a test asserting on
    /// `myLastReadID` without awaiting this is asserting on a value that
    /// has not been written yet. Nothing in the app reads it.
    private(set) var pendingReadPost: Task<Void, Never>?

    /// The resync the most recent `.connected` started.
    ///
    /// Test seam, `pendingDelivery`'s twin and kept for its reason: a test
    /// that delivers a `.connected` event has started a task that touches
    /// the store, and must outlive it. Nothing in the app reads it.
    private(set) var pendingConnectResync: Task<Void, Never>?

    /// The coordinator owns its network collaborators; tests inject
    /// stub-session-backed instances through the same initializer.
    init(
        modelContainer: ModelContainer,
        api: APIClient? = nil,
        socket: ChatSocket? = nil,
        reachability: NetworkReachability? = nil
    ) {
        // The CONTAINER, not only its context. A context whose container
        // has been deallocated traps inside SwiftData on the next fetch,
        // and this object hands work to detached Tasks that outlive their
        // caller by design — a delivery, an upload, the outbox wake. In
        // the app the container is immortal anyway; in a test it lives
        // exactly as long as the harness, and holding it here is what
        // keeps a send still finishing from taking the process down.
        self.modelContainer = modelContainer
        self.modelContext = modelContainer.mainContext
        self.api = api ?? APIClient(serverURL: AppSettings.serverURL)
        self.socket = socket ?? ChatSocket()
        // Constructed but NOT started: `activate()` starts it, so a unit
        // test that never activates never touches the real network stack.
        self.reachability = reachability ?? NetworkReachability()
    }

    func bind(session: AppSession) {
        self.session = session
    }

    /// The call state machine, so signalling frames reach it and so the
    /// socket knows to stay up for the life of a call. Weak: the manager
    /// is owned by the composition root, like the session.
    func bind(callManager: CallManager) {
        self.callManager = callManager
    }

    /// True while a call is ringing, being rung, or talking — the one
    /// thing that keeps the socket open in the background.
    var isCallInProgress: Bool { callManager.map { !$0.isIdle } ?? false }

    /// Bring the socket up from wherever it is: never started (a launch
    /// straight into the background — a VoIP push woke the process, and
    /// no scene has asked for the connected world yet), suspended (the app
    /// was backgrounded), or already live. The replayed `call_offer` only
    /// arrives on a registered socket (docs/protocol.md, "Late arrivals"),
    /// so the incoming-call path calls this before anything else.
    func ensureConnected() async {
        if socketTask == nil {
            await activate()
        } else {
            resumeForeground()
        }
    }

    /// The call ended: if the scene is in the background, do now what
    /// `enterBackground` deliberately did not — suspend the socket.
    func callDidEnd() {
        guard isInBackground, socketTask != nil,
            SocketHold.decide(
                isInBackground: true, isCallInProgress: false,
                listensInBackground: Self.listensInBackground) == .suspend
        else { return }
        connectionState = .offline
        let socket = self.socket
        Task { await socket.suspend() }
    }

    /// The attachment cache, so a sent photo can be drawn from the bytes
    /// this device already made rather than fetched back. Weak: the store
    /// is built from `api`, which this object owns.
    func bind(attachmentStore: AttachmentStore) {
        self.attachmentStore = attachmentStore
    }

    // MARK: - Lifecycle

    /// Enter the connected world: open the socket stream, start consuming
    /// it, and run a full resync. Called when AppSession reaches `.active`.
    func activate() async {
        if socketTask == nil {
            guard let serverURL = await api.currentServerURL,
                  let token = await api.token,
                  let wsURL = Self.webSocketURL(base: serverURL) else {
                AppLog.sync.error("activate() without server/token configured")
                return
            }
            connectionState = .connecting
            reachability.onRestored = { [weak self] in
                guard let self else { return }
                Task { await self.networkRestored() }
            }
            reachability.start()
            let stream = await socket.start(url: wsURL, token: token)
            socketTask = Task { [weak self] in
                for await event in stream {
                    guard let self else { break }
                    self.handle(event: event)
                }
            }
        }
        await resync()
    }

    /// A route appeared where there was none.
    ///
    /// Dial immediately instead of finishing a backoff sized for a network
    /// that no longer exists, and flush the outbox without waiting for the
    /// handshake — the REST leg works the moment the radio does, and a
    /// message queued in a tunnel should leave the phone as the person
    /// walks out of it, not when the socket next gets round to it.
    private func networkRestored() async {
        await socket.kick()
        await sweepOutbox()
    }

    /// Leave the connected world (logout, kicked, server change).
    func deactivate() {
        reachability.stop()
        socketTask?.cancel()
        socketTask = nil
        typingPruneTask?.cancel()
        typingPruneTask = nil
        typingByChat = [:]
        lastTypingSentAt = [:]
        presence = nil
        connectionState = .offline
        let socket = self.socket
        Task { await socket.stop() }
    }

    /// A Mac kept running in the menu bar listens with no window on the
    /// screen (#80); every other background drops the socket.
    private static var listensInBackground: Bool {
        #if os(macOS)
        AppSettings.keepsRunningInMenuBar
        #else
        false
        #endif
    }

    /// Scene went to background: drop the socket (iOS would kill it
    /// anyway); the stream and consumer task survive for `resume`.
    func enterBackground() {
        // Backgrounding revokes the AUTHORITY to read without disturbing
        // the view's claim on the chat — the view is still the owner, it
        // just cannot see anything from here. It has to happen centrally,
        // and before the socket guard: `ConversationView.onDisappear` does
        // NOT fire when the app goes to the background, so the claim used
        // to survive with `isFrontmost` intact and the resync that follows
        // the next foreground read everything it had just downloaded.
        if let presence {
            self.presence = ChatPresence(
                chatID: presence.chatID, isAtNewest: presence.isAtNewest, isFrontmost: false)
        }
        isInBackground = true
        // The bytes go to the system on the way out. `UploadLifeline` only
        // ever bought seconds; this is what finishes a video somebody
        // pressed Send on and walked away from.
        Task { await handOverPendingUploads() }
        guard socketTask != nil else { return }
        // A call holds the socket open: its `call_end`, its candidates and
        // an ICE restart all arrive over it, and the audio session (or the
        // VoIP background mode) is what lets it stay up. `callDidEnd`
        // suspends it afterwards if the scene is still in the background.
        guard SocketHold.decide(
            isInBackground: true, isCallInProgress: isCallInProgress,
            listensInBackground: Self.listensInBackground) == .suspend
        else {
            return
        }
        connectionState = .offline
        let socket = self.socket
        Task { await socket.suspend() }
    }

    /// Scene came back: reconnect and resync (the wire missed everything
    /// while suspended — REST is the source of truth).
    func resumeForeground() {
        isInBackground = false
        guard socketTask != nil else { return }
        let socket = self.socket
        Task {
            // Ask the socket what actually happened rather than assuming.
            // This used to set `.connecting` unconditionally — but `resume()`
            // is a no-op on a socket that was never suspended (coming back
            // from a brief interruption that never tore it down), and nothing
            // else re-emits `.connected`. The banner then read "Connecting…"
            // indefinitely while every message went through perfectly.
            switch await socket.resume() {
            case .alreadyLive:
                self.connectionState = .connected
            case .reconnecting:
                self.connectionState = .connecting
            case .notStarted:
                break
            }
            await self.resync()
        }
    }

    /// `{base}/api/v1/ws?families=1` with https→wss / http→ws scheme swap.
    /// The query is the socket's `X-FC-Families: 1` (docs/protocol.md,
    /// "Several families"): without it the server sends only what concerns
    /// the home family, and every other family's frames are lost to this
    /// connection.
    static func webSocketURL(base: URL) -> URL? {
        var text = base.absoluteString
        if text.hasSuffix("/") { text.removeLast() }
        guard var components = URLComponents(string: text + "/api/v1/ws") else { return nil }
        components.scheme = (components.scheme == "https") ? "wss" : "ws"
        components.queryItems = [URLQueryItem(name: "families", value: "1")]
        return components.url
    }

    // MARK: - Socket event handling

    func handle(event: SocketEvent) {
        switch event {
        case .connected:
            connectionState = .connected
            // Photos whose fetch failed while the network was gone are held
            // back by a `missing` gate that nothing else clears; a reconnect
            // is the signal that retrying them is worth it.
            attachmentStore?.retryAfterReconnect()
            // And the other direction: posters THIS device made that the
            // server never got. A connect is once per launch plus once per
            // recovery, which is exactly when a re-send is worth making —
            // and the only trigger there is, because a repair on a timer
            // would be a poll (issue #54). Android hangs the same pass off
            // `connectivity.onAvailable`.
            attachmentStore?.repairPosters()
            // A NEW connection, and "caught up" belongs to one
            // (docs/protocol.md, "Sticker pack"): whatever pass is still
            // running began under the socket this one replaced, and must
            // not earn the flag for it (`packConnection`).
            packConnection += 1
            pendingConnectResync = Task { await self.resync() }
        case .disconnected:
            // The socket's own loop is retrying; "offline" is reserved for
            // deliberate suspension.
            if connectionState == .connected { connectionState = .connecting }
            // Whatever the pack did while the socket was down was missed,
            // so the next frame's seq says nothing about what came before
            // it — the catch-up on reconnect earns the flag back. Moving
            // the number on, rather than lowering a flag, is what also
            // stops a pass still in flight from raising it again after
            // this line has run.
            packConnection += 1
        case .unauthorized:
            // The token is dead (deleted account, revoked session): the
            // same 401 handling every REST call gets, so this device
            // returns to the sign-in screen instead of reconnecting
            // forever against a session that no longer exists.
            AppLog.sync.info("Socket reports the session is gone; signing out")
            session?.handleUnauthorized()
        case .frame(let frame):
            // A frame in hand is proof the connection is live, so this is
            // what makes a stuck banner self-heal whatever caused it.
            // Deliberately NOT lifting `.offline`: that means the app
            // suspended the socket on purpose, and a frame decoded before
            // teardown can still be sitting in the (unbounded) stream buffer.
            if connectionState == .connecting { connectionState = .connected }
            handle(frame: frame)
        }
    }

    func handle(frame: ServerFrame) {
        switch frame {
        case .ack(let clientMsgID, let message):
            _ = upsert(message, bumpUnread: false, live: true)
            resolveAckWaiter(clientMsgID, delivered: true)

        case .message(let message):
            _ = upsert(message, bumpUnread: true, live: true)
            noteAssistantAnswerStarted(message)
            announce(message)

        case .boardNote(let note):
            let applied = applyNote(note)
            saveContext()
            if applied { announce(note) }

        case .packItem(let item):
            // Whose pack, by the item's own `family_id` (docs/protocol.md,
            // "Several families"); the pack on screen from an older server.
            let familyKey = familyKey(named: item.familyID)
            applyPackItem(item, familyKey: familyKey)
            // The frame moves the cursor ONLY once this connection has
            // caught up (docs/protocol.md, "Sticker pack"): before that, a
            // frame's seq sits above changes the catch-up has not fetched
            // yet, and a cursor moved to it would skip them for good.
            if packCaughtUp(for: familyKey) {
                setPackCursor(max(packCursor(for: familyKey), item.packSeq), for: familyKey)
            }
            saveContext()

        case .aiDelta(_, let messageID, let text):
            appendAssistantDelta(messageID: messageID, text: text)

        case .aiError(_, let messageID, let reason):
            // Whatever arrived is already on the row and stays there — a
            // partial answer is worth more than a bubble that never
            // resolves. Just stop showing it as still being written.
            streamingMessageIDs.remove(messageID)
            // …and REMEMBER that it stopped. A text answer that failed
            // midway has its partial text to show for itself; a picture
            // answer has nothing at all, because an image model streams no
            // deltas and the body of such a reply stays empty by design
            // (protocol.md, "How a picture comes back"). Without this the
            // row that "has to have somewhere to fail" fails into a
            // completely blank bubble.
            //
            // WHICH failure is remembered with it: a refusal by the
            // provider's own filter says so instead of "ask again", and
            // must go on saying so on every redraw (protocol.md, "The
            // assistant"). An unknown reason arrives here as nil already.
            failedAssistantAnswers[messageID] = AssistantFailure(reason: reason)

        case .messageEdited(let message):
            // The authoritative body: whatever was accumulated from deltas
            // is replaced, and the row stops being "still being written".
            //
            // The whole Message is applied, not the body alone, and this is
            // the one frame where that matters: the assistant's own reply
            // gains its GENERATED PICTURE as an attachment through exactly
            // this path (protocol.md, "Editing" and "How a picture comes
            // back"). `upsert` has always applied the whole object —
            // attachments through `applyAttachment`, under the rule that an
            // absent field never wipes — so a picture answer draws the
            // moment the edit lands rather than at the next history page.
            streamingMessageIDs.remove(message.id)
            // An answer that arrived is not a failed one. It cannot
            // normally un-fail (asking again makes a NEW message), but a
            // late edit racing an `ai_error` must not leave the row
            // apologising underneath a finished answer.
            failedAssistantAnswers[message.id] = nil
            // bumpUnread: false — an edit is not new mail. The body write
            // itself is guarded by edit_seq inside upsert, and the chat's
            // cursor advances so a later catch-up does not replay it.
            let entity = upsert(message, bumpUnread: false)
            if let seq = message.editSeq,
               let chat = fetchChat(message.chatID),
               seq > chat.maxEditSeq {
                chat.maxEditSeq = seq
            }
            // The preview follows only when this IS the newest message —
            // editing an old one must not reorder or relabel the chat list.
            if let chat = fetchChat(message.chatID),
               chat.lastMessageDate == entity.createdAt {
                chat.lastMessagePreview = Self.preview(
                    body: message.body, attachments: message.attachmentList,
                    call: message.call, isMine: message.senderID == currentUserID)
            }
            saveContext()

        case .read(let chatID, let userID, let lastReadMessageID):
            guard let chat = fetchChat(chatID) else { return }
            if userID == currentUserID {
                // Our own read relayed back (or from another device).
                //
                // The marker is per-USER and always was, so this frame is
                // this person reading on their laptop — and the badge on
                // THIS device has to follow, or it sits there wrong until
                // something else makes it resync (protocol.md, WebSocket
                // "Semantics"). Raising the marker alone was the whole of
                // this branch and left the count untouched.
                chat.myLastReadID = max(chat.myLastReadID, lastReadMessageID)
                // Re-read rather than reused: `max` may have kept a HIGHER
                // marker this device already had, and recounting against the
                // incoming one would resurrect messages it has already read.
                // (Android's applyMyReadMarker says the same, and this is the
                // same operation.)
                chat.unreadCount = inboundCount(chatID: chatID, after: chat.myLastReadID)
                // The mark is a filter over the unread rows: nothing unread,
                // nothing marked.
                if chat.unreadCount == 0 {
                    chat.hasUnreadMention = false
                    liveMentionedMessageIDs[chat.chatID] = nil
                }
                // The banners are the same statement as the badge, and they
                // come down through the THRESHOLD door — every banner at or
                // below the marker — not only at zero. A partial read on the
                // other device (twenty of thirty) used to leave all thirty
                // banners standing here, because the marker had been raised
                // and the resync's own threshold door, which keys on a marker
                // that moved, no longer had anything to notice. This is that
                // door, called directly with the marker that won.
                ChatNotifier.dismissDelivered(readMarkers: [chatID: chat.myLastReadID])
                if chat.unreadCount == 0 {
                    // And the whole-chat door too, for the rows a threshold
                    // cannot name — a banner for a message still pending
                    // locally has no server id to compare. `markRead` does
                    // the same for a local read.
                    ChatNotifier.dismissDelivered(chatID: chatID)
                }
            } else {
                // Stored in EVERY chat kind, drawn in only one. In a family
                // chat this is roster data that no bubble may draw
                // (docs/protocol.md, "Frames") — `MessagePresentation.isRead`
                // is the gate, and it takes `isFamilyChat` undefaulted so a
                // new surface cannot start drawing it by accident. Keeping
                // the value is deliberate: it is a real fact about the
                // roster, and dropping it here would only move the question.
                chat.othersReadUpTo = max(chat.othersReadUpTo, lastReadMessageID)
            }
            saveContext()

        case .typing(let chatID, let userID):
            guard userID != currentUserID else { return }
            typingByChat[chatID, default: [:]][userID] = Date()
            scheduleTypingPrune()

        case .memberJoined(let payload):
            // To THAT family's roster (docs/protocol.md, "Several families").
            // One naming this account, for a family it does not hold — an
            // approval, an accepted invitation, a family created on another
            // device — means "you are in a new family": `/me` and that
            // family are read again, which is what a resync does first.
            if payload.user.id == currentUserID,
               let session, !session.families.contains(where: { $0.id == payload.familyID }) {
                Task { await self.resync() }
                return
            }
            // The owner's copy carries `password_reset`, so a newcomer —
            // approved, invited or through the open door — is never offered
            // a reset the server would refuse. Everybody else's copy, and an
            // older server's, does not: then whatever flag this device holds
            // for the member stands (`.none`), never cleared by a frame that
            // did not mention it — which `.some(nil)` would do.
            var passwordReset: Bool?? = .none
            if let flag = payload.passwordReset { passwordReset = .some(flag) }
            // The frame carries no role, so "member" is only what a NEW row
            // on that family's roster starts as — anybody who joins is one
            // (`keepsHeldRole`). A member this device already holds there
            // keeps the role it holds. The case that needs it: "New Family…"
            // from inside the app makes the server send `member_joined`
            // naming the CREATOR, who is the family's OWNER; by then
            // `createFamily` has adopted the family and the resync it starts
            // may already have read the roster with the creator as owner,
            // and writing "member" over that demoted them on this device
            // until the next roster read. The same goes for a duplicate or
            // late frame about anybody whose role has since moved
            // (`family_owner`).
            upsertMember(
                userID: payload.user.id,
                username: payload.user.username,
                displayName: payload.user.displayName,
                role: "member",
                avatarVersion: payload.user.avatarVersion,
                familyKey: familyKey(named: payload.familyID),
                passwordReset: passwordReset,
                keepsHeldRole: true)

        case .reaction(let payload):
            // Full-state apply under the per-message seq guard; the chat
            // cursor MAX-advances regardless of whether the row is held,
            // so resync knows this seq needs no re-fetch (a dropped state
            // is re-delivered embedded on the Message by history paging).
            applyReactionState(
                messageServerID: payload.messageID,
                seq: payload.reactionSeq,
                reactions: payload.reactions)
            if let chat = fetchChat(payload.chatID), payload.reactionSeq > chat.maxReactionSeq {
                chat.maxReactionSeq = payload.reactionSeq
                saveContext()
            }

        case .chatUpdated(let dto):
            // A group as it now stands — created, renamed, members or admin
            // changed (docs/protocol.md, "Groups"). Only the chat's own
            // fields move: the preview, the count and the cursors are the
            // message pipeline's, and a rename is not a message. A member
            // just added gets the group from this frame and its history
            // when they open it, starting with nothing unread.
            // Its `family_ids` may have changed with it — a direct chat
            // listed in fewer families once two people stop sharing one
            // (docs/protocol.md, "Several families") — and `applyChat`
            // writes them like every other field.
            applyChat(dto)
            saveContext()

        case .chatRemoved(let chatID):
            // Left, removed, or deleted by its admin: the chat goes, with
            // its messages and anything drafted there. An open thread is
            // closed by the list's own vanish hook (ChatListView, MacChatView).
            dropChat(chatID: chatID)

        case .invitation(let invitation):
            // An invitation to this account, or — on the owner's devices —
            // one their family sent (docs/protocol.md, "Several families").
            session?.applyInvitation(invitation)

        case .invitationRemoved(let invitationID):
            session?.removeInvitation(id: invitationID)

        case .familyPlan(let familyID, let plan, let deleteAt):
            // A paid family stopped, or started again, being covered by its
            // owner's subscription (docs/protocol.md, "Paid families"). To
            // the family it NAMES: the banner over that family's chat list
            // appears or goes with it, live.
            session?.applyFamilyPlan(familyID: familyID, plan: plan, deleteAt: deleteAt)

        case .poll(let payload):
            // The reaction case's twin, and deliberately identical: full
            // state under the per-message seq guard, and the chat cursor
            // MAX-advances whether or not the row is held, so a resync
            // does not re-fetch a seq this client has already seen. A
            // dropped state comes back embedded on the Message when
            // history pages there.
            applyPollState(messageServerID: payload.messageID, poll: payload.poll)
            advancePollCursor(chatID: payload.chatID, seq: payload.poll.pollSeq)

        case .memberDeleted(let payload):
            // The one frame whose job is to WIPE stored fields, so it is
            // applied deliberately and NOT through upsertMember — that
            // path exists to make sure an absent field never clears a
            // stored one, which is the opposite of what is wanted here.
            applyMemberTombstone(payload.member)
            // Their direct chat with us went with the account, both halves
            // (protocol.md, "Deleting an account"), so it goes here too —
            // now, rather than at the next resync. Left standing it is a
            // row in the list under the peer's OLD name that answers 404
            // to everything, including the message somebody types into it.
            // The tombstone is written FIRST and survives this: their
            // messages are still in the family chat and still need a name.
            dropDirectChat(peerUserID: payload.member.id)

        case .familyOwner(let familyID, let userID):
            // An owner deleted their account and ownership passed on. The
            // roster row moves first, then the session — a client that has
            // just become the owner gains the owner-only screens now
            // rather than at its next GET /me.
            applyFamilyOwner(familyID: familyID, userID: userID)

        case .memberBlocked(let userID, let blocked):
            // A state-set, not an event: an unblock is this same frame with
            // `false`. It reaches this device and this account only — never
            // the person blocked — so there is nothing to fan out and
            // nothing to reconcile against a roster.
            applyBlock(userID: userID, blocked: blocked)

        case .memberLeft(let familyID, let userID):
            if userID == currentUserID {
                // We are out of THAT family (docs/protocol.md, "Several
                // families"): its chats, board, pack, roster and cursors go
                // — and only its. A family this device holds is dropped at
                // once; the resync then reconciles the rest. When it was the
                // last family, `removeFamily` purges and routes the session
                // itself — to the gate, or to the waiting screen while a
                // join request is pending elsewhere, whose own `/me` poll
                // takes over from there — and the socket closes with the
                // phase, so there is nothing for a resync to do.
                //
                // This frame also reaches the device that sent a leave,
                // possibly before the leave's own answer does
                // (`AppSession.leaveFamily`, which is written to come to the
                // same end whichever arrives first).
                if let familyID, let session, session.families.contains(where: { $0.id == familyID }) {
                    session.removeFamily(familyID)
                    guard session.phase == .active else { return }
                }
                Task { await self.resync() }
            } else if let member = fetchMember(userID) {
                // Off THAT family's roster, never "my family": somebody
                // leaving one family is still in the others.
                var roles = member.familyRoles
                roles[familyKey(named: familyID)] = nil
                member.familyRoles = roles
                member.project(onto: currentFamilyKey)
                saveContext()
            }

        case .callOffer, .callRinging, .callAnswer, .callIce, .callEnd:
            // Signalling never touches the store: the manager applies it to
            // the one call it holds, or ignores it (docs/protocol.md,
            // "Voice calls"). The record of the call arrives later as an
            // ordinary `message`.
            callManager?.handle(frame: frame)

        case .pong:
            break // liveness handled inside ChatSocket

        case .error(let code, let message, let clientMsgID, let callID):
            AppLog.socket.error("Server error frame: \(code, privacy: .public) \(message, privacy: .public)")
            if callID != nil {
                callManager?.handle(frame: frame)
            }
            if let clientMsgID {
                // A TERMINAL code is the server having read the send and
                // refused it, and the bubble goes red. Anything else —
                // `internal`, or a code this build has never heard of — is
                // treated exactly as no answer at all, so the REST leg
                // still runs and the outbox still owns the row. Writing
                // `.failed` for every error frame put a red bubble on a
                // message a momentary hiccup would have delivered a second
                // later (docs/protocol.md, "Sending on an unreliable
                // network").
                if Self.terminalSendCodes.contains(code),
                   let row = fetchMessage(clientMsgID: clientMsgID), row.state != .sent {
                    row.state = .failed
                    row.nextAttemptAt = nil
                    saveContext()
                }
                resolveAckWaiter(clientMsgID, delivered: false)
            }

        case .unknown(let type):
            // Forward compatibility: never fatal, never noisy above debug.
            AppLog.socket.debug("Ignoring unknown frame type \(type, privacy: .public)")
        }
    }

    // MARK: - Message upsert (the dedup matrix)

    // MARK: - Board

    /// Assistant replies still being written, by server id.
    ///
    /// ONE of the two things `isAwaitingAssistant` consults, and the one
    /// that answers what the row cannot: a text answer part-way through has
    /// a body, so it no longer "carries nothing" while its cursor still
    /// belongs after the last fragment. Cleared when the final
    /// `message_edited` lands (or an `ai_error` does), so a row that was
    /// mid-stream when the app was killed is not stuck looking live
    /// forever — nothing here survives a launch, and nothing needs to: the
    /// ROW is what says an empty answer is still coming.
    private(set) var streamingMessageIDs: Set<Int64> = []

    /// Assistant replies an `ai_error` frame named, by server id, and
    /// which failure it was — the frame's `reason`, read into the sentence
    /// the bubble says (protocol.md, "The assistant").
    ///
    /// Read by the bubble so an answer that stopped says so where it would
    /// otherwise show nothing. In memory only, exactly like the set above
    /// and for the same reason: a row that failed while the app was running
    /// has a bubble to correct, and a row from a previous launch has no
    /// business claiming a failure this process never saw. The reason lives
    /// and dies with the failure it belongs to, never on its own.
    private(set) var failedAssistantAnswers: [Int64: AssistantFailure] = [:]

    /// Is this row an assistant answer that has not arrived yet?
    ///
    /// The two states a waiting row can be in, answered together because a
    /// bubble draws them in the same place: still coming, or stopped. An
    /// EMPTY row is the "still working" state — which is what it already
    /// was before the first delta of a text answer, and the only state a
    /// picture answer ever has, since an image model produces no token
    /// stream and there is nothing honest to stream (protocol.md, "How a
    /// picture comes back").
    ///
    /// **Answered from the ROW first and from the set second**, and that
    /// order is the whole point. `streamingMessageIDs` records what THIS
    /// PROCESS watched arrive; protocol.md's rule is about the message, and
    /// says so without scoping it to one launch. Quitting while a `/draw`
    /// was still generating and reopening used to draw the row completely
    /// blank — no cursor, no error, nothing, for as long as it never
    /// arrived — because a history page and a cold start populate no set.
    ///
    /// The set is still consulted, because it answers the case the row
    /// cannot: a TEXT answer part-way through has a body, so the row no
    /// longer "carries nothing" while the cursor still belongs after its
    /// last fragment.
    ///
    /// A FAILURE outranks both. The two are drawn in the same place and an
    /// `ai_error` this process saw is newer information than the row's own
    /// shape, so a row that stopped says so rather than pulsing forever.
    /// After a relaunch that knowledge is gone and the row reads as working
    /// again — which is exactly what protocol.md says an empty row means,
    /// and the member's remedy is the one it names: ask again.
    func isAwaitingAssistant(messageID: Int64) -> Bool {
        guard failedAssistantAnswers[messageID] == nil else { return false }
        if streamingMessageIDs.contains(messageID) { return true }
        guard let row = fetchMessage(serverID: messageID) else { return false }
        return MessagePresentation.isAwaitedAssistantAnswer(
            carriesNothing: row.body.isEmpty && row.attachmentList.isEmpty
                && row.poll == nil && row.callSnapshot == nil,
            senderID: row.senderID,
            isAssistantChat: fetchChat(row.chatID)?.kind == "ai",
            assistantUserID: AppSettings.assistantUserID,
            currentUserID: currentUserID)
    }

    /// The same question of a laid-out row, which is what a bubble has.
    ///
    /// The bubble already holds the snapshot and the chat's kind, so this
    /// asks nothing of the store — a `ForEach` body over a screenful of
    /// rows must not fetch one message and one chat per row per frame.
    func isAwaitingAssistant(_ message: MessageSnapshot, isAssistantChat: Bool) -> Bool {
        if let serverID = message.serverID {
            guard failedAssistantAnswers[serverID] == nil else { return false }
            if streamingMessageIDs.contains(serverID) { return true }
        }
        return MessagePresentation.isAwaitedAssistantAnswer(
            message,
            isAssistantChat: isAssistantChat,
            assistantUserID: AppSettings.assistantUserID,
            currentUserID: currentUserID)
    }

    /// True once an `ai_error` named this row.
    func assistantAnswerFailed(messageID: Int64) -> Bool {
        failedAssistantAnswers[messageID] != nil
    }

    /// How this row's answer failed, once an `ai_error` named it — nil
    /// while it has not. What the bubble draws its sentence from.
    func assistantFailure(messageID: Int64) -> AssistantFailure? {
        failedAssistantAnswers[messageID]
    }

    /// An empty assistant reply has just been fanned out: the row exists so
    /// a bubble appears at once, and there is nothing in it yet.
    ///
    /// Marked as working HERE rather than on the first `ai_delta`, because
    /// a picture answer has no deltas at all — the empty row IS the
    /// progress indicator, and without this it would sit blank until the
    /// picture landed (protocol.md, "How a picture comes back", step 3).
    /// A text answer gains the same thing a beat earlier, which is right:
    /// the row was already the "still working" state before its first
    /// fragment.
    ///
    /// Deliberately narrow, and the SAME rule `isAwaitingAssistant` reads
    /// off a stored row — one predicate, asked here of the object arriving
    /// and there of the object kept, so a live frame and a history page
    /// cannot disagree about what an empty row means.
    ///
    /// What this still adds over the row rule alone is the CLEARING of a
    /// stale failure: an id is never reused, so this only fires for a row
    /// this device marked failed and the server then re-fanned, but leaving
    /// the mark would draw "ask again" under an answer that is coming.
    private func noteAssistantAnswerStarted(_ dto: MessageDTO) {
        let isWaiting = MessagePresentation.isAwaitedAssistantAnswer(
            carriesNothing: dto.body.isEmpty && dto.attachmentList.isEmpty
                && dto.poll == nil && dto.call == nil,
            senderID: dto.senderID,
            isAssistantChat: fetchChat(dto.chatID)?.kind == "ai",
            assistantUserID: AppSettings.assistantUserID,
            currentUserID: currentUserID)
        guard isWaiting else { return }
        streamingMessageIDs.insert(dto.id)
        failedAssistantAnswers[dto.id] = nil
    }

    /// Append one fragment to the assistant's row.
    ///
    /// Deltas carry no `edit_seq`, so this never fights the edit guard: the
    /// final body arrives as an edit with a real seq and overwrites
    /// whatever was accumulated, which is also how a client that missed
    /// every delta ends up correct.
    private func appendAssistantDelta(messageID: Int64, text: String) {
        guard let row = fetchMessage(serverID: messageID) else { return }
        row.body += text
        streamingMessageIDs.insert(messageID)
        saveContext()
    }

    // MARK: - Families (docs/protocol.md, "Several families", 2026-10-22)

    /// The family on screen, as the store keys it: `0` when none is known —
    /// a test with no session, or an offline launch before the first `/me`.
    /// Every family-level thing a frame or a request does not attribute
    /// itself (a server that predates `family_id`) is the current family's.
    var currentFamilyKey: Int64 { session?.currentFamilyID ?? 0 }

    /// The family id a request for `familyKey` names in its path: nil — the
    /// home family's old form — for `0`, and on a server that predates
    /// several families (`AppSession.apiFamilyID(for:)`).
    private func pathFamily(_ familyKey: Int64) -> Int64? {
        guard familyKey != 0, let session else { return nil }
        return session.apiFamilyID(for: familyKey)
    }

    /// The family a frame or a read names, as the store keys it. Only while
    /// the session holds a family list does a `family_id` stand for itself;
    /// before that — a test with no session, a launch before the first
    /// `/me` — there is one family as far as this device can tell, and
    /// everything is the current key's, as it was before several families.
    func familyKey(named familyID: Int64?) -> Int64 {
        guard let familyID, let families = session?.families, !families.isEmpty else {
            return currentFamilyKey
        }
        return familyID
    }

    /// Every family this device holds, by id — the session's list, or the
    /// current key alone when there is no session to ask.
    private var heldFamilyKeys: [Int64] {
        if let families = session?.families, !families.isEmpty { return families.map(\.id) }
        return [currentFamilyKey]
    }

    /// Re-point every roster row's `role` and `hasLeft` at the family on
    /// screen — what a switch does (`AppSession.onCurrentFamilyChanged`), so
    /// every roster, picker and predicate in the app reads the current
    /// family without knowing there is more than one.
    func projectRoster(onto familyKey: Int64? = nil) {
        let familyKey = familyKey ?? currentFamilyKey
        for member in (try? modelContext.fetch(FetchDescriptor<MemberEntity>())) ?? [] {
            member.project(onto: familyKey)
        }
        saveContext()
    }

    /// The families a held chat is listed in, or `.none` when this device
    /// does not hold it — for a push that names no family. `.some(nil)` is a
    /// held chat whose `family_ids` nobody sent, the HOME family's; flattened
    /// into one nil, as `fetchChat(id)?.familyIDs` does, it read as "not
    /// held" and the push stayed wherever the app was
    /// (`AppSession.resolvePendingPushFamily`).
    func chatFamilyIDs(of chatID: Int64) -> [Int64]?? {
        guard let chat = fetchChat(chatID) else { return .none }
        return .some(chat.familyIDs)
    }

    /// Whether this device holds anything that is a family's at all: a chat,
    /// a roster row, a note, a sticker — or a board or pack mark, which live
    /// in the defaults and can outlast rows that went without them. What a
    /// `/me` listing NO family asks before it purges (`AppSession
    /// .holdsFamilyData`): on a cold launch the session's list is still
    /// empty, and only what was persisted can say a family's data is here.
    /// Every one of these goes with a purge, so the answer is "no" after one.
    func holdsFamilyData() -> Bool {
        func holds<Model: PersistentModel>(_: Model.Type) -> Bool {
            var descriptor = FetchDescriptor<Model>()
            descriptor.fetchLimit = 1
            return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
        }
        return holds(ChatEntity.self) || holds(MemberEntity.self) || holds(NoteEntity.self)
            || holds(PackItemEntity.self) || AppSettings.holdsFamilyMarks
    }

    /// Everything this device holds that is ONE family's, gone: the account
    /// left it or was removed (docs/protocol.md, "Several families"). Its
    /// family chat, groups and `ai` chat go with their messages; a direct
    /// chat stays while its `family_ids` still name another family this
    /// device holds, and only loses this one. A direct chat the server has
    /// already listed in NO family goes too: that `chat_updated` (`[]`)
    /// reaches the side that left just before this, so the chat no longer
    /// names the family it closed with (`FamilyRules.survivesLeaving`). Its
    /// board and gone notes, its pack and gone items, its roster
    /// memberships, its cursors — and nobody else's.
    func dropFamily(_ familyKey: Int64) {
        let held = Set(heldFamilyKeys).subtracting([familyKey])
        for chat in (try? modelContext.fetch(FetchDescriptor<ChatEntity>())) ?? [] {
            let listed = chat.familyIDs
            if !FamilyRules.survivesLeaving(chatFamilyIDs: listed, left: familyKey, held: held) {
                deleteChat(chat)
            } else if let listed, listed.contains(familyKey) {
                chat.familyIDs = listed.filter { $0 != familyKey }
            }
        }
        for note in notes(of: familyKey) {
            attachmentStore?.forget(attachmentIDs: note.attachmentID.map { [$0] } ?? [])
            modelContext.delete(note)
        }
        let goneNotes = FetchDescriptor<GoneNoteEntity>(predicate: #Predicate { $0.familyID == familyKey })
        for gone in (try? modelContext.fetch(goneNotes)) ?? [] { modelContext.delete(gone) }
        for item in packEntities(of: familyKey) {
            attachmentStore?.forget(attachmentIDs: [item.attachmentID])
        }
        forgetPack(familyKey: familyKey)
        for member in (try? modelContext.fetch(FetchDescriptor<MemberEntity>())) ?? []
        where member.isMember(of: familyKey) {
            var roles = member.familyRoles
            roles[familyKey] = nil
            member.familyRoles = roles
            member.project(onto: currentFamilyKey)
        }
        setBoardCursor(0, for: familyKey)
        AppSettings.setBoardMarks(BoardBadge.Marks(seenNoteID: 0, seenContentSeq: 0), family: familyKey)
        boardContentMarkChecked.remove(familyKey)
        saveContext()
        // A family gone is its chat and its people gone from the Shortcuts
        // recipients too (MessageIntents), and no roster write follows it.
        onRosterChanged?()
    }

    /// The general repair: drop whatever this device holds of a family the
    /// account is no longer in — left on another device, or removed while
    /// the socket was down, so no `member_left` ever reached it.
    private func pruneFamilies(keeping kept: Set<Int64>) {
        guard let families = session?.families, !families.isEmpty else { return }
        var seen: Set<Int64> = []
        for note in (try? modelContext.fetch(FetchDescriptor<NoteEntity>())) ?? [] { seen.insert(note.familyID) }
        for item in (try? modelContext.fetch(FetchDescriptor<PackItemEntity>())) ?? [] { seen.insert(item.familyID) }
        for member in (try? modelContext.fetch(FetchDescriptor<MemberEntity>())) ?? [] {
            seen.formUnion(member.familyRoles.keys)
        }
        for familyKey in seen.subtracting(kept) where familyKey != 0 {
            dropFamily(familyKey)
        }
        // `0` is "no family known yet", which no `/me` can make stale.
        AppSettings.forgetFamilies(except: kept.union([0]))
    }

    /// What a build from before several families cached — the board, the
    /// pack and their gone sets, and the roster — was all the HOME family's:
    /// it read `/families/mine` and nothing else. Handed to it once, at the
    /// first `/me` that names it.
    func adoptUnattributed(into homeKey: Int64) {
        guard homeKey != 0 else { return }
        let notes = FetchDescriptor<NoteEntity>(predicate: #Predicate { $0.familyID == 0 })
        for note in (try? modelContext.fetch(notes)) ?? [] { note.familyID = homeKey }
        let items = FetchDescriptor<PackItemEntity>(predicate: #Predicate { $0.familyID == 0 })
        for item in (try? modelContext.fetch(items)) ?? [] { item.familyID = homeKey }
        let goneNotes = FetchDescriptor<GoneNoteEntity>(predicate: #Predicate { $0.familyID == 0 })
        for gone in (try? modelContext.fetch(goneNotes)) ?? [] { gone.familyID = homeKey }
        let goneItems = FetchDescriptor<GonePackItemEntity>(predicate: #Predicate { $0.familyID == 0 })
        for gone in (try? modelContext.fetch(goneItems)) ?? [] { gone.familyID = homeKey }
        for member in (try? modelContext.fetch(FetchDescriptor<MemberEntity>())) ?? []
        where member.familyRolesText.isEmpty && !member.accountDeleted && !member.hasLeft {
            member.familyRoles = [homeKey: member.role.isEmpty ? "member" : member.role]
        }
        // The pack's caught-up mark was the home pack's too.
        if let caughtUp = packCaughtUpConnection.removeValue(forKey: 0) {
            packCaughtUpConnection[homeKey] = caughtUp
        }
        saveContext()
    }

    /// The board catch-up cursor of the family on screen, persisted so a
    /// relaunch resumes rather than re-reading the whole wall. One per
    /// family (`boardCursor(for:)`).
    var boardCursor: Int64 {
        get { boardCursor(for: currentFamilyKey) }
        set { setBoardCursor(newValue, for: currentFamilyKey) }
    }

    func boardCursor(for familyKey: Int64) -> Int64 {
        AppSettings.boardCursor(family: familyKey)
    }

    func setBoardCursor(_ value: Int64, for familyKey: Int64) {
        AppSettings.setBoardCursor(value, family: familyKey)
    }

    /// The families this launch has already decided about seeding the
    /// badge's content mark for. Not a "seeded" flag: the answer "there was
    /// nothing to seed" is just as final, and re-asking would fetch the
    /// whole board on every applied note.
    private var boardContentMarkChecked: Set<Int64> = []

    /// Apply one note under the per-note seq guard.
    ///
    /// A TOMBSTONE deletes the local row: the server keeps one so its feed
    /// can say "gone", but a client that has been told has nothing left to
    /// remember. The guard still applies — an out-of-order tombstone must
    /// not remove a note that has since been re-created… which cannot
    /// happen (ids are never reused), but the same rule covers an
    /// out-of-order MOVE, which very much can.
    ///
    /// `familyKey` is the board the caller read the note from; the note's
    /// own `family_id` wins over it, and the family on screen stands in for
    /// both on a server that predates several families.
    @discardableResult
    func applyNote(_ dto: NoteDTO, familyKey: Int64? = nil) -> Bool {
        let familyKey = dto.familyID.map { self.familyKey(named: $0) } ?? familyKey ?? currentFamilyKey
        // Before the first note that carries a content seq is written, and
        // only ever once per launch: a device that had shown this board
        // before the field existed needs its content mark seeded, or the
        // server's backfill badges the whole wall (BoardBadge).
        seedBoardContentMarkIfNeeded(familyKey: familyKey)
        // A TOMBSTONE IS THE LAST WORD (docs/protocol.md, "Board"). Board seqs commit out of
        // order and a catch-up page carries the pre-delete copy, so without this an older answer
        // crossing the tombstone on the wire puts a note the family took down back on the wall.
        if noteIsGone(dto.id) { return false }
        let existing = fetchNote(dto.id)
        // STRICTLY older is refused; the SAME seq is written. An equal seq is
        // the same server state, so writing it changes nothing — except for a
        // row this device cached before it knew about a field: a photo note
        // or an event stored by a build from before kinds is a blank text
        // note at that very seq, and refusing the identical copy left it
        // blank on this device for good (issue #69). A board open's full
        // read now repairs it.
        if let existing, dto.boardSeq < existing.boardSeq { return false }

        if dto.isTombstone {
            // The guard above covers deletion too, so a stale tombstone never reaches here and
            // removes nothing. One that does is remembered even when this device held no row for
            // it: the copy it is about may still be on its way.
            rememberNoteGone(dto.id, familyKey: familyKey)
            if let existing { modelContext.delete(existing) }
            return true
        }
        guard let authorID = dto.authorID,
              let text = dto.text,
              let color = dto.color,
              let x = dto.x,
              let y = dto.y
        else {
            // A live note missing content is a server bug; dropping it
            // beats drawing a blank sticker.
            return false
        }
        // A server from before sizes never sends one; "medium" is the size
        // every note had then, so the wall does not change under it.
        let size = dto.size ?? NoteSize.medium.name
        // And from before fonts sends none; "plain" is the face every note
        // was written in then, for the same reason.
        let font = dto.font ?? NoteFont.plain.name
        // A server from before kinds sends none, and every note it has is a
        // text note — which is also what an unknown kind DRAWS as.
        let kind = dto.kind ?? NoteKind.text.name
        // A server from before content seqs sends none either, and 0 is how
        // this store spells "nobody said" — the badge then judges the note
        // by its id, exactly as it always did (BoardBadge).
        let contentSeq = dto.contentSeq ?? 0
        if let existing {
            existing.authorID = authorID
            existing.text = text
            existing.color = color
            existing.size = size
            existing.font = font
            existing.kind = kind
            existing.attachmentID = dto.attachment?.id
            existing.attachmentWidth = dto.attachment?.width
            existing.attachmentHeight = dto.attachment?.height
            existing.startsAt = dto.startsAt
            existing.endsAt = dto.endsAt
            existing.place = dto.place
            existing.rsvpsJSON = dto.rsvps.flatMap(RsvpCodec.encode)
            existing.mentionsJSON = dto.mentions.flatMap(MentionCodec.encode)
            existing.itemsJSON = dto.items.flatMap(TaskCodec.encode)
            existing.x = x
            existing.y = y
            existing.updatedAt = dto.updatedAt ?? existing.updatedAt
            existing.boardSeq = dto.boardSeq
            existing.contentSeq = contentSeq
            if existing.familyID != familyKey { existing.familyID = familyKey }
        } else {
            modelContext.insert(NoteEntity(
                noteID: dto.id,
                authorID: authorID,
                text: text,
                color: color,
                size: size,
                font: font,
                kind: kind,
                attachmentID: dto.attachment?.id,
                attachmentWidth: dto.attachment?.width,
                attachmentHeight: dto.attachment?.height,
                startsAt: dto.startsAt,
                endsAt: dto.endsAt,
                place: dto.place,
                rsvpsJSON: dto.rsvps.flatMap(RsvpCodec.encode),
                mentionsJSON: dto.mentions.flatMap(MentionCodec.encode),
                itemsJSON: dto.items.flatMap(TaskCodec.encode),
                x: x,
                y: y,
                createdAt: dto.createdAt ?? Date(),
                updatedAt: dto.updatedAt ?? Date(),
                boardSeq: dto.boardSeq,
                contentSeq: contentSeq,
                familyID: familyKey))
        }
        return true
    }

    /// One-time repair of the badge marks after the update that brought
    /// content seqs (docs/protocol.md, "Board"). Cheap to ask: the flag
    /// costs one comparison, and the fetch behind it happens at most once
    /// per launch and only on a device that has one to do.
    private func seedBoardContentMarkIfNeeded(familyKey: Int64) {
        guard !boardContentMarkChecked.contains(familyKey) else { return }
        boardContentMarkChecked.insert(familyKey)
        let marks = AppSettings.boardMarks(family: familyKey)
        let notes = notes(of: familyKey)
        guard let seed = BoardBadge.contentMarkSeed(notes: notes, marks: marks) else { return }
        AppSettings.setBoardMarks(
            BoardBadge.Marks(seenNoteID: marks.seenNoteID, seenContentSeq: seed), family: familyKey)
    }

    /// One family's notes, as this device holds them.
    private func notes(of familyKey: Int64) -> [NoteEntity] {
        let descriptor = FetchDescriptor<NoteEntity>(predicate: #Predicate { $0.familyID == familyKey })
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    private func fetchNote(_ noteID: Int64) -> NoteEntity? {
        let descriptor = FetchDescriptor<NoteEntity>(predicate: #Predicate { $0.noteID == noteID })
        return (try? modelContext.fetch(descriptor))?.first
    }

    /// Whether this device has been told that note is gone (`GoneNoteEntity`).
    ///
    /// Asked before anything is written, because the copy still travelling may carry a seq ABOVE
    /// the tombstone's and the per-note guard would let it straight through.
    func noteIsGone(_ id: Int64) -> Bool {
        var descriptor = FetchDescriptor<GoneNoteEntity>(
            predicate: #Predicate { $0.noteID == id })
        descriptor.fetchLimit = 1
        return ((try? modelContext.fetch(descriptor))?.first) != nil
    }

    /// Remember that it is gone, once and for all.
    ///
    /// The guard is belt beside braces and a mutation run says so: `noteID` is `.unique`, so
    /// SwiftData upserts a second insert of the same id rather than duplicating it or throwing.
    /// It stays because a fetch is cheaper than an insert, and because the intent — one row per
    /// note, ever — should be readable without knowing that.
    func rememberNoteGone(_ id: Int64, familyKey: Int64? = nil) {
        guard !noteIsGone(id) else { return }
        modelContext.insert(GoneNoteEntity(noteID: id, familyID: familyKey ?? currentFamilyKey))
    }

    /// Full board read — used the first time a board is opened, and
    /// whenever the local cursor is 0 (nothing applied yet).
    ///
    /// It REPLACES what is held (docs/protocol.md, "Board"): the read never
    /// returns tombstones, so a note it leaves out is a note that is gone,
    /// and merely applying what it did return kept every note deleted while
    /// this device was not listening on the wall for as long as the cache
    /// lived. The one exception is a note held at a seq ABOVE the read's
    /// mark — it arrived after the read was taken — and it stays.
    ///
    /// ONE family's board: the one on screen unless `familyKey` names another
    /// (a resync reads every family's).
    /// Answers whether the wall was read, so a board that failed to load
    /// can say so rather than calling itself empty (#211).
    @discardableResult
    func loadBoard(familyKey: Int64? = nil) async -> Bool {
        let familyKey = familyKey ?? currentFamilyKey
        guard let response = try? await api.board(family: pathFamily(familyKey)) else { return false }
        replaceBoard(with: response, familyKey: familyKey)
        setBoardCursor(max(boardCursor(for: familyKey), response.maxBoardSeq), for: familyKey)
        saveContext()
        return true
    }

    /// The cache half of `loadBoard`: everything but the cursor. It replaces
    /// what is held OF THAT FAMILY — another family's notes are not on this
    /// board, and are not gone because this read left them out.
    func replaceBoard(with response: BoardResponse, familyKey: Int64? = nil) {
        let familyKey = familyKey ?? currentFamilyKey
        let listed = Set(response.notes.map(\.id))
        for note in notes(of: familyKey)
        where !listed.contains(note.noteID) && note.boardSeq <= response.maxBoardSeq {
            // Remembered as well as removed: a note the read left out is a note that is gone,
            // and the next page that carries it must not put it back.
            rememberNoteGone(note.noteID, familyKey: familyKey)
            modelContext.delete(note)
        }
        for note in response.notes { applyNote(note, familyKey: familyKey) }
    }

    /// Board catch-up: after_seq pages until a short page, tombstones
    /// included. Mirrors the reaction and edit loops.
    func catchUpBoard(serverMaxSeq: Int64, familyKey: Int64? = nil) async {
        let familyKey = familyKey ?? currentFamilyKey
        if boardCursor(for: familyKey) == 0 {
            // Nothing applied yet: one full read is cheaper than replaying
            // the whole history of every note that ever existed.
            await loadBoard(familyKey: familyKey)
            return
        }
        guard serverMaxSeq > boardCursor(for: familyKey) else { return }
        let limit = 100
        while true {
            guard let page = try? await api.boardChanges(
                afterSeq: boardCursor(for: familyKey), limit: limit, family: pathFamily(familyKey))
            else { return }
            for note in page { applyNote(note, familyKey: familyKey) }
            if let last = page.last {
                setBoardCursor(max(boardCursor(for: familyKey), last.boardSeq), for: familyKey)
            }
            saveContext()
            if page.count < limit { return }
        }
    }

    // MARK: - Sticker pack

    /// The pack catch-up cursor of the family on screen, persisted like the
    /// board's so a relaunch resumes rather than re-reading the whole pack.
    /// One per family (`packCursor(for:)`).
    var packCursor: Int64 {
        get { packCursor(for: currentFamilyKey) }
        set { setPackCursor(newValue, for: currentFamilyKey) }
    }

    func packCursor(for familyKey: Int64) -> Int64 {
        if let packCursorOverride { return memoryPackCursors[familyKey] ?? packCursorOverride }
        return AppSettings.packCursor(family: familyKey)
    }

    func setPackCursor(_ value: Int64, for familyKey: Int64) {
        if packCursorOverride != nil {
            memoryPackCursors[familyKey] = value
        } else {
            AppSettings.setPackCursor(value, family: familyKey)
        }
    }

    /// Test seam, `currentUserIDOverride`'s twin: a test that sets this
    /// keeps the cursors on the coordinator (starting at this value) and out
    /// of the app's real UserDefaults — which every suite in the bundle
    /// shares, and which a sign-out test wipes. The app never sets it.
    var packCursorOverride: Int64?
    private var memoryPackCursors: [Int64: Int64] = [:]

    /// Which connection this is, counted from launch: it moves on every
    /// `.connected` and every `.disconnected`, and on a purge of the pack.
    ///
    /// "Caught up" belongs to ONE connection (docs/protocol.md, "Sticker
    /// pack"), and a flag cannot say whose it is. A resync is a long chain
    /// of requests; the socket can drop and come back while one is still
    /// running, and that pass — which read `max_pack_seq` and the feed
    /// under the OLD socket — used to finish by setting a plain
    /// `packCaughtUp = true` after the disconnect had cleared it. The new
    /// connection's frames then moved the cursor over whatever the pack did
    /// in the gap, and no later catch-up ever asked for it. So a pass
    /// remembers the number it started under, and earns the flag only for
    /// that number.
    private(set) var packConnection = 0

    /// Per family, the connection whose catch-up of that family's pack ran
    /// to its end. A family absent here has caught up under none.
    private var packCaughtUpConnection: [Int64: Int] = [:]

    /// Whether THIS connection has caught the pack on screen up — the
    /// condition under which a `pack_item` frame may move its cursor.
    var packCaughtUp: Bool { packCaughtUp(for: currentFamilyKey) }

    /// The same for one family's pack. False from launch and from every
    /// disconnect until a catch-up of THAT pack that BEGAN under this
    /// connection has run to its end.
    func packCaughtUp(for familyKey: Int64) -> Bool {
        packCaughtUpConnection[familyKey] == packConnection
    }

    /// A pass finished: the flag goes up for the connection it started
    /// under, which is a no-op when a reconnect has overtaken it.
    private func markPackCaughtUp(for connection: Int, familyKey: Int64) {
        guard connection == packConnection else {
            AppLog.sync.info("Pack catch-up was overtaken by a reconnect; not marking caught up")
            return
        }
        packCaughtUpConnection[familyKey] = connection
    }

    /// Let go of the pack WHOLE: the items, the gone set and the cursor.
    /// What a purge of the chat store calls, whatever the reason for it.
    ///
    /// THE CURSOR IS THE POINT. It lives in UserDefaults and the items live
    /// in the store, and the two are wiped under different scopes: a kick
    /// or a leave keeps the session — and with it every default — and takes
    /// the family's rows. A cursor that outlived its items is a device that
    /// believes it holds a pack it has just deleted. `catchUpPack` would
    /// then find nothing newer than the cursor and fetch nothing, the
    /// change feed would bring only what changed AFTER it, and a full read
    /// of another family's pack — whose mark may well be lower, the
    /// sequence being server-wide — would be refused as stale. The panel
    /// stayed empty until a sign-out. "A client that holds no pack reads
    /// the whole of it" (docs/protocol.md, "The pack"), and 0 is how this
    /// client says it holds none.
    ///
    /// The flag goes too: whatever this connection had caught up with was
    /// the pack that is gone, and a frame must not move a cursor that the
    /// next catch-up has yet to set.
    ///
    /// `familyKey` nil is EVERY family's pack — a purge; a family's id is
    /// that family's alone, which is what leaving one of several takes.
    func forgetPack(familyKey: Int64? = nil) {
        // Row by row, not `delete(model:)`: that is a batch delete against
        // the STORE, and it does not see a row this context has inserted
        // and not yet saved — an item a frame delivered a moment ago would
        // survive its own pack. A pack is a couple of hundred rows at most.
        for item in (try? modelContext.fetch(FetchDescriptor<PackItemEntity>())) ?? []
        where familyKey == nil || item.familyID == familyKey {
            modelContext.delete(item)
        }
        // The gone set with it — ids are the server's, and a different
        // server hands out the same small numbers.
        for gone in (try? modelContext.fetch(FetchDescriptor<GonePackItemEntity>())) ?? []
        where familyKey == nil || gone.familyID == familyKey {
            modelContext.delete(gone)
        }
        if let familyKey {
            setPackCursor(0, for: familyKey)
            packCaughtUpConnection[familyKey] = nil
        } else {
            for key in Set(memoryPackCursors.keys).union([currentFamilyKey]) { setPackCursor(0, for: key) }
            packCaughtUpConnection = [:]
        }
        // A new number and not only a lowered flag: a catch-up of the pack
        // that is gone may still be in flight, and must not raise it.
        packConnection += 1
        saveContext()
    }

    /// Apply one item under the per-item seq guard.
    ///
    /// The board's rule, item for item (docs/protocol.md, "Sticker pack"):
    /// a removed id is never resurrected, an item is written only when the
    /// incoming `pack_seq` is greater than the one held, and a tombstone
    /// deletes the row and remembers the id. Returns whether it changed
    /// anything.
    ///
    /// NOT filtered by blocks, deliberately: an item is a picture the
    /// family keeps, not something a person said, and a panel one sticker
    /// short for one member would be a quantity that moved when they
    /// blocked somebody.
    ///
    /// `familyKey` is the pack the caller read the item from; the item's own
    /// `family_id` wins over it, as on a note.
    @discardableResult
    func applyPackItem(_ dto: PackItemDTO, familyKey: Int64? = nil) -> Bool {
        let familyKey = dto.familyID.map { self.familyKey(named: $0) } ?? familyKey ?? currentFamilyKey
        // A tombstone is the last word, and the seq guard is no defence: a
        // copy still in flight may carry a seq above the tombstone's.
        if packItemIsGone(dto.id) { return false }
        let existing = fetchPackItem(dto.id)
        // STRICTLY greater, as the protocol writes it. An item never
        // changes once added — there is no edit — so unlike a note there is
        // no same-seq copy that could repair a row; the only later state is
        // the tombstone, which always carries a higher seq.
        if let existing, dto.packSeq <= existing.packSeq { return false }

        if dto.isTombstone {
            rememberPackItemGone(dto.id, familyKey: familyKey)
            if let existing {
                // The picture goes with it: the server has dropped the
                // attachment row, and a cached file nothing names is only
                // ever found by somebody looking through the caches.
                attachmentStore?.forget(attachmentIDs: [existing.attachmentID])
                modelContext.delete(existing)
            }
            return true
        }
        guard let attachment = dto.attachment, let addedBy = dto.addedBy else {
            // A live item with no picture is a server bug; dropping it
            // beats drawing an empty cell nobody can send.
            return false
        }
        if let existing {
            existing.addedBy = addedBy
            existing.attachmentID = attachment.id
            existing.mime = attachment.mime
            existing.size = attachment.size
            existing.width = attachment.width
            existing.height = attachment.height
            existing.label = dto.label
            existing.createdAt = dto.createdAt ?? existing.createdAt
            existing.packSeq = dto.packSeq
            if existing.familyID != familyKey { existing.familyID = familyKey }
        } else {
            modelContext.insert(PackItemEntity(
                itemID: dto.id,
                addedBy: addedBy,
                attachmentID: attachment.id,
                mime: attachment.mime,
                size: attachment.size,
                width: attachment.width,
                height: attachment.height,
                label: dto.label,
                createdAt: dto.createdAt ?? Date(),
                packSeq: dto.packSeq,
                familyID: familyKey))
        }
        return true
    }

    private func fetchPackItem(_ itemID: Int64) -> PackItemEntity? {
        let descriptor = FetchDescriptor<PackItemEntity>(
            predicate: #Predicate { $0.itemID == itemID })
        return (try? modelContext.fetch(descriptor))?.first
    }

    /// Everything the pack on screen holds, in the order it was added — the
    /// panel's order, and the list "does the pack already hold this?" is
    /// asked of.
    func packItems() -> [PackItemSnapshot] {
        packEntities(of: currentFamilyKey).map(\.snapshot)
    }

    /// One family's pack, as this device holds it, in the order added.
    private func packEntities(of familyKey: Int64) -> [PackItemEntity] {
        let descriptor = FetchDescriptor<PackItemEntity>(
            predicate: #Predicate { $0.familyID == familyKey }, sortBy: [SortDescriptor(\.itemID)])
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Whether this device has been told that item is gone.
    func packItemIsGone(_ id: Int64) -> Bool {
        var descriptor = FetchDescriptor<GonePackItemEntity>(
            predicate: #Predicate { $0.itemID == id })
        descriptor.fetchLimit = 1
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }

    func rememberPackItemGone(_ id: Int64, familyKey: Int64? = nil) {
        guard !packItemIsGone(id) else { return }
        modelContext.insert(GonePackItemEntity(itemID: id, familyID: familyKey ?? currentFamilyKey))
    }

    /// Full read of one family's pack — the one on screen unless
    /// `familyKey` names another. Answers whether the server was reached.
    @discardableResult
    func loadPack(familyKey: Int64? = nil) async -> Bool {
        let familyKey = familyKey ?? currentFamilyKey
        guard let response = try? await api.pack(family: pathFamily(familyKey)) else { return false }
        guard replacePack(with: response, familyKey: familyKey) else { return true }
        setPackCursor(max(packCursor(for: familyKey), response.maxPackSeq), for: familyKey)
        saveContext()
        return true
    }

    /// The cache half of `loadPack`: everything but the cursor. Answers
    /// false when the read was IGNORED.
    ///
    /// A full read REPLACES what is held — it never returns tombstones, so
    /// an item it leaves out is an item that is gone — with the board's one
    /// exception: an item held at a `pack_seq` ABOVE the read's
    /// `max_pack_seq` arrived after the read was taken, and stays.
    ///
    /// And a read whose mark is below one this device has already applied
    /// is ignored whole. `max_pack_seq` is read before the items and
    /// changes commit in seq order, so such a read is simply OLDER than
    /// what is held, and replacing from it would take away stickers that
    /// exist.
    ///
    /// Only THAT family's items are replaced: another family's pack is not
    /// this read's to judge.
    @discardableResult
    func replacePack(with response: PackResponse, familyKey: Int64? = nil) -> Bool {
        let familyKey = familyKey ?? currentFamilyKey
        guard response.maxPackSeq >= packCursor(for: familyKey) else { return false }
        let listed = Set(response.items.map(\.id))
        for item in packEntities(of: familyKey)
        where !listed.contains(item.itemID) && item.packSeq <= response.maxPackSeq {
            rememberPackItemGone(item.itemID, familyKey: familyKey)
            attachmentStore?.forget(attachmentIDs: [item.attachmentID])
            modelContext.delete(item)
        }
        for item in response.items { applyPackItem(item, familyKey: familyKey) }
        return true
    }

    /// Pack catch-up, after `GET /families/mine` has said where the server
    /// is: a full read when nothing is held, the change feed otherwise —
    /// `after_seq` pages until a short one, tombstones included.
    ///
    /// A pack nobody has written to since this device last looked costs no
    /// request at all, and that includes the pack nobody has EVER written
    /// to: its `max_pack_seq` is omitted, the cursor is 0, and there is
    /// nothing a full read could return.
    ///
    /// `connection` is the connection `serverMaxSeq` was READ under — the
    /// caller takes `packConnection` BEFORE the `GET /families/mine` that
    /// produced the number, because a mark read under the old socket says
    /// nothing about what the pack did before the new one came up. nil is
    /// "this one, now", for a caller that has the mark in hand already.
    /// What the pass reads is applied either way, item by item under the
    /// guard; only the flag is withheld from a connection that did not run
    /// it.
    func catchUpPack(serverMaxSeq: Int64, connection: Int? = nil, familyKey: Int64? = nil) async {
        let connection = connection ?? packConnection
        let familyKey = familyKey ?? currentFamilyKey
        guard serverMaxSeq > packCursor(for: familyKey) else {
            markPackCaughtUp(for: connection, familyKey: familyKey)
            return
        }
        if packCursor(for: familyKey) == 0 {
            // First sight: the current state in one request rather than
            // the history of every sticker that ever came and went.
            if await loadPack(familyKey: familyKey) {
                markPackCaughtUp(for: connection, familyKey: familyKey)
            }
            return
        }
        let limit = 200
        while true {
            guard let page = try? await api.packChanges(
                afterSeq: packCursor(for: familyKey), limit: limit, family: pathFamily(familyKey))
            else { return }
            for item in page { applyPackItem(item, familyKey: familyKey) }
            if let last = page.last {
                setPackCursor(max(packCursor(for: familyKey), last.packSeq), for: familyKey)
            }
            saveContext()
            if page.count < limit { break }
        }
        markPackCaughtUp(for: connection, familyKey: familyKey)
    }

    /// The pack's step of a resync: catch up, and when a reconnect
    /// overtook the pass, run it again for the connection that did.
    ///
    /// The second half is what keeps "overtaken" from meaning "late". A
    /// resync already running swallows the one the new connection asks for
    /// (`isResyncing`), so without it the new connection would simply never
    /// catch up: safe — its frames move no cursor — but whatever the pack
    /// did in the gap would wait for the next reconnect. Bounded, because a
    /// socket that flaps faster than a request answers is not something to
    /// chase; the next `.connected` has a resync of its own.
    func catchUpPackForThisConnection(
        connection: Int, mine: FamilyMineResponse, familyKey: Int64? = nil
    ) async {
        let familyKey = familyKey ?? currentFamilyKey
        var connection = connection
        var mine = mine
        for _ in 0..<3 {
            // Only against a server that has packs: one that predates them
            // has no endpoint to ask.
            guard mine.maxPackItems != nil else { return }
            await catchUpPack(
                serverMaxSeq: mine.maxPackSeq ?? 0, connection: connection, familyKey: familyKey)
            // Not overtaken — caught up, or a request failed and the next
            // resync tries again. Either way there is nothing to redo.
            guard connection != packConnection else { return }
            connection = packConnection
            guard let again = try? await api.myFamily(family: pathFamily(familyKey)) else { return }
            mine = again
        }
    }

    /// What became of an attempt to add a sticker.
    enum PackAddOutcome: Equatable {
        case added
        /// The pack already held those bytes (the server's `200`). Not a
        /// failure and not a second sticker.
        case alreadyHeld
        /// Said to the person, in words they can act on.
        case failed(String)
    }

    /// Add a sticker to the family's pack: upload the bytes AS THEY ARE,
    /// then claim them (docs/protocol.md, "The pack").
    ///
    /// No `MediaPrep`, no preview, no re-encode — `made` is either what
    /// somebody picked, byte for byte, or the PNG `StickerPack.make` drew
    /// from a picture that was not a sticker yet. Anybody in the family
    /// may; the limits are the family's and are checked here first so the
    /// refusal arrives beside the picker, with the server as the backstop.
    func addSticker(_ made: StickerPack.Made, label: String?) async -> PackAddOutcome {
        // The pack on screen when the person pressed Add, held for the whole
        // attempt: a switch mid-upload must not file it under another family.
        let familyKey = currentFamilyKey
        // The label first, because it is the one refusal that needs no
        // request at all: over 64 is `validation` on the server, and asked
        // there it would arrive after the picture had been uploaded for
        // nothing. The sheet says the same sentence while it is typed; this
        // is the backstop for any other way in.
        let cleanLabel: String?
        switch StickerPack.label(label) {
        case .none: cleanLabel = nil
        case .text(let text): cleanLabel = text
        case .tooLong: return .failed(StickerPack.labelTooLongNotice)
        }
        if let ceiling = AppSettings.packMaxItemBytes, made.data.count > ceiling {
            return .failed(Self.packFailure(APIError.payloadTooLarge))
        }
        guard StickerPack.hasRoom(count: packItems().count, limit: AppSettings.packMaxItems) else {
            return .failed(Self.packFailure(APIError.conflict(code: "pack_full", message: nil)))
        }
        let fileURL = MediaPrep.temporaryURL(extension: made.mime == "image/png" ? "png" : "webp")
        do {
            try made.data.write(to: fileURL, options: .atomic)
        } catch {
            return .failed(Self.packFailure(error))
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }

        // Twice at most. `attachment_expired` means the unclaimed sweep
        // took the upload between the two requests — the answer is "upload
        // again", and the bytes are still in hand. ONCE, automatically and
        // without a word; a second `attachment_expired` is no longer a
        // race, and falls to the ordinary failure below and is shown.
        for attempt in 0..<2 {
            do {
                // For the pack on screen, and uploaded for that family: a
                // sticker may only use an attachment uploaded for its own
                // family's pack (docs/protocol.md, "Several families").
                let uploaded = try await api.uploadAttachment(
                    fileURL: fileURL,
                    mime: made.mime,
                    kind: AttachmentDTO.Kind.photo,
                    width: made.width,
                    height: made.height,
                    durationMS: nil,
                    family: pathFamily(familyKey))
                let answer = try await api.addPackItem(
                    attachmentID: uploaded.id, label: cleanLabel, family: pathFamily(familyKey))
                // Applied under the per-item guard, and the cursor does NOT
                // move: the answer to this client's own add says nothing
                // about another member's change with a lower seq that this
                // device has not heard yet (the board's rule, and its
                // reason).
                applyPackItem(answer.item, familyKey: familyKey)
                saveContext()
                // The item's attachment id is the one to cache under — on a
                // `200` it is the pack's EXISTING id, not the upload's.
                if let id = answer.item.attachment?.id {
                    attachmentStore?.seed(made.data, id: id, preview: false)
                }
                return answer.alreadyHeld ? .alreadyHeld : .added
            } catch APIError.unauthorized {
                session?.handleUnauthorized()
                return .failed(Self.packFailure(APIError.unauthorized))
            } catch APIError.notFound(let code) where code == "attachment_expired" && attempt == 0 {
                continue
            } catch {
                AppLog.sync.info("Adding a sticker failed: \(Self.reason(error), privacy: .public)")
                return .failed(Self.packFailure(error))
            }
        }
        return .failed(Self.packFailure(APIError.decoding))
    }

    /// Why an add or a removal did not happen, as a person would be told
    /// it. `pack_full` and `pack_item_too_large` are SAID, never swallowed:
    /// the limit is the family's, and a sticker that silently did not
    /// appear is one its adder will go looking for.
    nonisolated static func packFailure(_ error: Error) -> String {
        switch error as? APIError {
        case .conflict(code: "pack_full"?, message: _):
            return String(localized: "The family's stickers are full. Remove one to make room.")
        case .payloadTooLarge:
            return String(localized: "That picture is too big to be a sticker.")
        case .conflict(code: "invalid_attachment"?, message: _):
            return String(localized: "A sticker has to be a WebP or PNG picture.")
        case .forbidden(code: "not_pack_item_author"?):
            return String(localized: "Only whoever added a sticker, or the family owner, can remove it.")
        case .forbidden(code: "storage_allowance_used"?):
            return PaidFamilies.storageAllowanceUsed
        case .transport, .throttled, .server:
            return String(localized: "The sticker didn't reach the server. Check your connection and try again.")
        default:
            return String(localized: "The server refused it.")
        }
    }

    /// Remove a sticker from the pack. Offered to whoever added it and to
    /// the family's owner (`StickerPack.canRemove`); the server is the one
    /// that decides. Answers nil when it is gone, or the sentence to show.
    ///
    /// Nothing that was ever SENT changes: a sticker message carries its
    /// own copy of the picture under its own attachment id.
    func removeSticker(id: Int64) async -> String? {
        let familyKey = fetchPackItem(id)?.familyID ?? currentFamilyKey
        do {
            try await api.deletePackItem(id: id, family: pathFamily(familyKey))
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
            return Self.packFailure(APIError.unauthorized)
        } catch APIError.notFound(code: "pack_item_not_found"?) {
            // ALREADY GONE, which is what was asked for: somebody else
            // removed it, or whoever added it has left the family. Whatever
            // this device is still drawing is not the family's any more, so
            // it is dropped below exactly as a `204` drops it — and nothing
            // is said, because nothing went wrong. By its CODE and not by
            // the bare 404: a path this server does not have is a 404 too,
            // and that one is a failure the person should hear about.
        } catch {
            AppLog.sync.info("Removing a sticker failed: \(Self.reason(error), privacy: .public)")
            return Self.packFailure(error)
        }
        // Remembered as well as deleted, so the answer to somebody else's
        // change that was already in flight cannot put it back in the
        // panel. The tombstone frame arrives too, and finds nothing to do.
        rememberPackItemGone(id, familyKey: familyKey)
        if let existing = fetchPackItem(id) {
            attachmentStore?.forget(attachmentIDs: [existing.attachmentID])
            modelContext.delete(existing)
        }
        saveContext()
        return nil
    }

    /// Send a pack item as a sticker: one tap, no caption, no confirmation
    /// (docs/protocol.md, "Sending one").
    ///
    /// The message is a COPY — it uploads the item's cached bytes again
    /// (identical bytes are one file per family, so the copy costs an
    /// upload and no disk) and the server never checks they are still in
    /// the pack. Which is why this reads the bytes and then lets go of the
    /// item: a sticker removed between the tap and the send still goes.
    ///
    /// Answers nil when there is nothing to send — the bytes are not on
    /// this device and the server could not be asked for them.
    func sendSticker(
        _ item: PackItemSnapshot, replyTo: ReplyToDTO? = nil, in chatID: Int64
    ) async -> String? {
        guard let bytes = await attachmentStore?.originalBytes(id: item.attachmentID) else {
            return nil
        }
        let localID = sendSticker(
            bytes: bytes, mime: item.mime, width: item.width, height: item.height,
            replyTo: replyTo, in: chatID)
        if localID != nil {
            AppSettings.packRecents = StickerRecents.noting(item.id, in: AppSettings.packRecents)
        }
        return localID
    }

    /// The send itself, from bytes in hand — the ordinary media outbox with
    /// one flag, so a sticker sent with no network waits in the queue like
    /// any photo does and goes on the next connect.
    ///
    /// The bytes are written out UNTOUCHED and handed over with no preview:
    /// `MediaPrep.preparePhoto` is the door every photograph leaves by, and
    /// a sticker does not go through it (docs/protocol.md, "A sticker is
    /// never prepared").
    @discardableResult
    func sendSticker(
        bytes: Data, mime: String, width: Int?, height: Int?,
        replyTo: ReplyToDTO? = nil, in chatID: Int64
    ) -> String? {
        guard AttachmentDTO.stickerMIMEs.contains(mime), !bytes.isEmpty else { return nil }
        let fileURL = MediaPrep.temporaryURL(extension: mime == "image/png" ? "png" : "webp")
        guard (try? bytes.write(to: fileURL, options: .atomic)) != nil else { return nil }
        let prepared = MediaPrep.Prepared(
            fileURL: fileURL,
            mime: mime,
            kind: AttachmentDTO.Kind.photo,
            width: width,
            height: height,
            durationMS: nil,
            previewJPEG: nil)
        guard let localID = sendMedia(
            [prepared], caption: "", replyTo: replyTo, in: chatID, sticker: true)
        else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        // The chat list says what it is from the moment it is queued —
        // `enqueue` wrote the empty body, which reads as a blank row.
        if let chat = fetchChat(chatID) {
            chat.lastMessagePreview = String(localized: "Sticker")
            saveContext()
        }
        return localID
    }

    /// Send a recorded clip as a VIDEO MESSAGE (#79, docs/protocol.md,
    /// "Video messages"): the ordinary media outbox with one flag, as a
    /// sticker is — so it waits in the queue with no network, resumes after
    /// a relaunch still round, and the pending bubble draws the circle at
    /// once from the clip's own poster (S5.6).
    ///
    /// The clip goes up AS RECORDED: it was made to the profile, and the
    /// planner's rules are for a picked file (protocol.md, "Preparing media
    /// before upload"). No caption — a circle has no balloon to hold one.
    ///
    /// Whether the server takes video messages at all (`max_round_video_ms`
    /// on `GET /families/mine`) is the CALLER's door: an old server would
    /// ignore the flag and deliver a square video.
    @discardableResult
    func sendRoundVideo(
        _ prepared: MediaPrep.Prepared, replyTo: ReplyToDTO? = nil, in chatID: Int64
    ) -> String? {
        guard prepared.kind == AttachmentDTO.Kind.video else { return nil }
        guard let localID = sendMedia(
            [prepared], caption: "", replyTo: replyTo, in: chatID, round: true)
        else { return nil }
        // `enqueue` wrote the empty body, which reads as a blank row.
        if let chat = fetchChat(chatID) {
            chat.lastMessagePreview = String(localized: "Video message")
            saveContext()
        }
        return localID
    }

    /// The members a note's text names (docs/protocol.md, "Board").
    ///
    /// Resolved HERE rather than in each board view, because both of them
    /// would otherwise do it and the two would drift: the names are read
    /// off the text against the live roster, exactly as a message's are, so
    /// a name typed by hand names somebody and a name deleted after being
    /// picked from the strip names nobody.
    func namedMembers(in text: String) -> [MentionDTO] {
        guard text.contains("@") else { return [] }
        let roster = (try? modelContext.fetch(FetchDescriptor<MemberEntity>()))?
            .filter { !$0.hasLeft && !$0.accountDeleted }
            .map { MentionDTO(userID: $0.userID, name: $0.resolvedDisplayName) } ?? []
        return MemberMentions.resolve(body: text, roster: roster)
    }

    func addNote(
        text: String,
        color: String,
        size: String,
        font: String,
        x: Double,
        y: Double,
        /// The picture, on a photo note: uploaded and unclaimed. The kind
        /// rides with it — the two arrive together or not at all
        /// (docs/protocol.md, "Board").
        attachmentID: Int64? = nil,
        /// An event's own three. `startsAt` is what makes this an event.
        startsAt: Date? = nil,
        endsAt: Date? = nil,
        place: String? = nil,
        /// A task list's lines — what makes this a list, the way `startsAt`
        /// makes a note an event (docs/protocol.md, "Board"). Empty is
        /// still a list; nil is not one.
        items: [APIClient.TaskLineRequest]? = nil
    ) async -> String? {
        let kind: String? = if startsAt != nil {
            NoteKind.event.name
        } else if attachmentID != nil {
            NoteKind.photo.name
        } else if items != nil {
            NoteKind.tasks.name
        } else {
            nil
        }
        // On the board on screen (docs/protocol.md, "Several families").
        let familyKey = currentFamilyKey
        let dto: NoteDTO
        do {
            dto = try await api.createNote(
                text: text, color: color, size: size, font: font, x: x, y: y,
                kind: kind, attachmentID: attachmentID,
                startsAt: startsAt, endsAt: endsAt, place: place,
                mentions: namedMembers(in: text), items: items, family: pathFamily(familyKey))
        } catch {
            return Self.noteFailure(error, otherwise: String(localized: "Couldn't save that. Try again."))
        }
        // The answer to this device's own change moves NO cursor
        // (docs/protocol.md, "Board"): it says nothing about another note's
        // lower seq, and REST works while the socket is down — exactly when
        // the frames carrying those were missed.
        applyNote(dto, familyKey: familyKey)
        saveContext()
        return nil
    }

    /// The board a note this device holds is on — the one on screen for a
    /// note it does not hold, which is the only board it could be acting on.
    private func familyKey(ofNote noteID: Int64) -> Int64 {
        fetchNote(noteID)?.familyID ?? currentFamilyKey
    }

    /// Pin a prepared photo to the board: upload, preview, note — in that
    /// order, because the server claims the upload inside the transaction
    /// that writes the note (docs/protocol.md, "Board"). Answers nil once it
    /// is on the wall, and otherwise why not, in words.
    ///
    /// One flow for the phone and the Mac (issue #69). The picture's own
    /// preview goes into the attachment cache on the way, as a chat send's
    /// does, so the pinning device draws its sticker from bytes it already
    /// holds rather than fetching back what it just sent.
    func pinPhoto(_ prepared: MediaPrep.Prepared, color: String, x: Double, y: Double) async -> String? {
        // Uploaded FOR this family's board: a note may only use an
        // attachment uploaded for its own family (docs/protocol.md,
        // "Several families").
        let familyKey = currentFamilyKey
        let uploaded: AttachmentDTO
        do {
            uploaded = try await api.uploadAttachment(
                fileURL: prepared.fileURL,
                mime: prepared.mime,
                kind: prepared.kind,
                width: prepared.width,
                height: prepared.height,
                durationMS: nil,
                family: pathFamily(familyKey))
        } catch {
            return Self.pinFailure(error)
        }
        if let previewJPEG = prepared.previewJPEG {
            attachmentStore?.seed(previewJPEG, id: uploaded.id, preview: true)
            try? await api.uploadPreview(attachmentID: uploaded.id, jpeg: previewJPEG)
        }
        do {
            let dto = try await api.createNote(
                text: "", color: color, size: NoteSize.medium.name, font: NoteFont.plain.name,
                x: x, y: y, kind: NoteKind.photo.name, attachmentID: uploaded.id,
                family: pathFamily(familyKey))
            applyNote(dto, familyKey: familyKey)
            saveContext()
            return nil
        } catch {
            return Self.pinFailure(error)
        }
    }

    /// Why a pin did not go up, as a person would be told it. `board_full`
    /// is said, never swallowed (docs/protocol.md, "Board"), and a request
    /// that never got an answer is not reported as a refusal.
    nonisolated static func pinFailure(_ error: Error) -> String {
        switch error as? APIError {
        case .conflict(code: "board_full"?, message: _):
            return String(localized: "The board is full. Take a note down to make room for this one.")
        case .forbidden(code: "storage_allowance_used"?):
            return PaidFamilies.storageAllowanceUsed
        case .transport, .throttled, .server:
            return String(localized: "The photo didn't reach the server. Check your connection and try again.")
        case .payloadTooLarge:
            return String(localized: "That photo is too large to pin.")
        default:
            return String(localized: "The server refused it.")
        }
    }

    /// Why a note write did not land, as a person would be told it — the
    /// board's own refusal by name, an unanswered request as just that, and
    /// `otherwise` for the rest. Said, never swallowed: a note that failed
    /// to save used to close its editor and vanish with its text (#211).
    nonisolated static func noteFailure(_ error: Error, otherwise: String) -> String {
        AppLog.sync.info("Board write failed: \(String(describing: error))")
        switch error as? APIError {
        case .conflict(code: "board_full"?, message: _):
            return String(localized: "The board is full. Take a note down to make room for this one.")
        case .transport:
            return String(localized: "Can't reach the server. Check your connection.")
        case .server, .throttled:
            return String(localized: "The server had a problem. Try again in a moment.")
        default:
            return otherwise
        }
    }

    /// Move (anyone) or rewrite (the author) — which fields are sent is
    /// what the server checks permission against. Text, colour, size and
    /// font are the author's; a MOVE must therefore send x/y and nothing
    /// else, or a non-author's drag comes back `not_note_author`.
    @discardableResult
    func updateNote(
        id: Int64,
        text: String? = nil,
        color: String? = nil,
        size: String? = nil,
        font: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        /// An event's own three. `endsAt` is a DOUBLE option: absent leaves
        /// it alone, `.some(nil)` clears it (docs/protocol.md, "Board").
        startsAt: Date? = nil,
        endsAt: Date?? = nil,
        place: String? = nil,
        /// REPLACES a task list's lines, and the author's like its title: a
        /// line carrying its id keeps its TICK (docs/protocol.md, "Board").
        items: [APIClient.TaskLineRequest]? = nil
    ) async -> String? {
        // A text edit carries the names again — they are re-decided on
        // every one, and a text patch without them clears them
        // (docs/protocol.md, "Board"). A move sends none, so a note that
        // was only dragged keeps the names it had.
        let named = text.map { namedMembers(in: $0) }
        let familyKey = familyKey(ofNote: id)
        let dto: NoteDTO
        do {
            dto = try await api.patchNote(
                id: id, text: text, color: color, size: size, font: font, x: x, y: y,
                startsAt: startsAt, endsAt: endsAt, place: place, mentions: named,
                items: items, family: pathFamily(familyKey))
        } catch {
            // A drag sends x/y and nothing else, and is said as what it was.
            let isMove = text == nil && color == nil && size == nil && font == nil
                && startsAt == nil && endsAt == nil && place == nil && items == nil
            return Self.noteFailure(error, otherwise: isMove
                ? String(localized: "Couldn't move that note. Try again.")
                : String(localized: "Couldn't save that. Try again."))
        }
        // The answer to this device's own change moves NO cursor
        // (docs/protocol.md, "Board"): it says nothing about another note's
        // lower seq, and REST works while the socket is down — exactly when
        // the frames carrying those were missed.
        applyNote(dto)
        saveContext()
        return nil
    }

    /// Say whether you are coming — `going`, `maybe`, `no`, or nil to
    /// retract. ANY member may, which is why this is not `updateNote`
    /// (docs/protocol.md, "Board").
    @discardableResult
    func answerEvent(id: Int64, answer: String?) async -> String? {
        let dto: NoteDTO
        do {
            dto = try await api.answerNote(
                id: id, answer: answer, family: pathFamily(familyKey(ofNote: id)))
        } catch {
            return Self.noteFailure(error, otherwise: String(localized: "Couldn't save your answer. Try again."))
        }
        // The answer to this device's own change moves NO cursor
        // (docs/protocol.md, "Board"): it says nothing about another note's
        // lower seq, and REST works while the socket is down — exactly when
        // the frames carrying those were missed.
        applyNote(dto)
        saveContext()
        return nil
    }

    /// Tick or untick one line of a task list. ANY member may, which is
    /// why this is not `updateNote` — ticking is not authorship, and it is
    /// a STATE rather than a toggle (docs/protocol.md, "Board").
    @discardableResult
    func tickTask(noteID: Int64, itemID: Int64, done: Bool) async -> Bool {
        guard let dto = try? await api.tickTask(
            noteID: noteID, itemID: itemID, done: done, family: pathFamily(familyKey(ofNote: noteID)))
        else { return false }
        applyNote(dto)
        saveContext()
        return true
    }

    /// Ask the assistant for a picture to sit behind an event. The
    /// AUTHOR's, and drawn from the note's own title — there is nothing to
    /// send (docs/protocol.md, "Board").
    @discardableResult
    /// Ask the assistant for an event's backdrop, and answer with the
    /// picture's id — nil when it did not arrive.
    ///
    /// The ID rather than a Bool, because a REDRAW replaces the picture with
    /// a NEW attachment (docs/protocol.md, "Board") and the sheet that asked
    /// holds a snapshot of the note as it was: without the new id it would
    /// keep drawing the old picture, or none, which is what made asking
    /// again look like nothing happening.
    ///
    /// A REFUSAL is told apart from every other failure: the provider's own
    /// filter refusing the title answers `picture_refused`, which is
    /// terminal — the same title gets the same refusal — so the sheet says
    /// to put it another way instead of "Couldn't draw that." (protocol.md,
    /// "Board").
    func drawBackdrop(noteID: Int64) async -> BackdropOutcome {
        let dto: NoteDTO
        do {
            dto = try await api.drawBackdrop(
                noteID: noteID, family: pathFamily(familyKey(ofNote: noteID)))
        } catch {
            return BackdropOutcome(error: error)
        }
        applyNote(dto)
        saveContext()
        guard let attachmentID = dto.attachment?.id else { return .failed }
        return .drawn(attachmentID: attachmentID)
    }

    /// Answers nil once the note is gone, and otherwise why it isn't.
    @discardableResult
    func deleteNote(id: Int64) async -> String? {
        let familyKey = familyKey(ofNote: id)
        do {
            try await api.deleteNote(id: id, family: pathFamily(familyKey))
        } catch {
            return Self.noteFailure(error, otherwise: String(localized: "Couldn't delete that. Try again."))
        }
        // The third of the protocol's three doors to "gone": a tombstone, a full read that left
        // it out, and this client's own DELETE. The frame confirming it arrives later and finds
        // the id already remembered, which is the point.
        rememberNoteGone(id, familyKey: familyKey)
        if let existing = fetchNote(id) { modelContext.delete(existing) }
        saveContext()
        return nil
    }

    /// Write the body ONLY when the incoming copy is at least as new as
    /// the stored one.
    ///
    /// This is the guard the protocol calls load-bearing. Message
    /// deliveries are not ordered: a history page fetched BEFORE an edit
    /// can arrive after the `message_edited` frame that carries it, and an
    /// unguarded write would quietly restore the old text — on one device
    /// and not another, so the family disagrees about what was said.
    /// Absent seq counts as 0, which is exactly right: a message that was
    /// never edited carries no seq and can never lose to one that was.
    private func applyBody(_ dto: MessageDTO, to entity: MessageEntity) {
        let incoming = dto.editSeq ?? 0
        guard incoming >= entity.editSeq else { return }
        let bodyChanged = entity.body != dto.body
        entity.body = dto.body
        entity.editSeq = incoming
        entity.editedAt = dto.editedAt
        // A quote is a snapshot of the body, so every local reply pointing
        // at this message is now stale. The server recomputes it on its
        // next read; until then this keeps the two consistent on-screen.
        if bodyChanged, let serverID = entity.serverID {
            refreshQuotes(of: serverID, body: dto.body)
        }
    }

    /// Re-cut the excerpt on every locally-held reply that quotes this
    /// message, the same way the server would.
    private func refreshQuotes(of quotedID: Int64, body: String) {
        let excerpt = ReplyToSnapshot.excerpt(of: body)
        let direct = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { $0.replyToMessageID == quotedID })
        for row in (try? modelContext.fetch(direct)) ?? [] {
            row.replyExcerpt = excerpt
        }
        // The edited message may also be the SECOND level of somebody
        // else's quote. Without this pass that excerpt silently goes stale
        // — the quote block would show text its author had already changed,
        // which is the exact failure recomputing-on-read exists to prevent.
        let grand = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { $0.replyParentMessageID == quotedID })
        for row in (try? modelContext.fetch(grand)) ?? [] {
            row.replyParentExcerpt = excerpt
        }
    }

    /// The server recomputes the quote on every read, so the newest copy
    /// always wins — including when it is absent, which is the honest
    /// answer for a message that is not a reply. (Unlike reactions, where
    /// ABSENT means "no data" and must never wipe: a reply cannot stop
    /// being one, so there is no state to protect here.)
    ///
    /// The SECOND level is blanket-overwritten too, and unlike the first it
    /// legitimately BECOMES absent: retention sweeping a grandparent leaves
    /// the reply intact and its `parent` gone. Leaving a stale copy behind
    /// would draw a quote of a message that no longer exists.
    private func applyReply(_ dto: MessageDTO, to entity: MessageEntity) {
        entity.replyToMessageID = dto.replyTo?.messageID
        entity.replySenderID = dto.replyTo?.senderID
        entity.replyExcerpt = dto.replyTo?.excerpt
        entity.replyParentMessageID = dto.replyTo?.parent?.messageID
        entity.replyParentSenderID = dto.replyTo?.parent?.senderID
        entity.replyParentExcerpt = dto.replyTo?.parent?.excerpt
        applyAttachment(dto, to: entity)
    }

    /// The chain fields, on every server copy — and the root's count raised
    /// by one the first time a reply is seen LIVE (docs/protocol.md,
    /// "Threads").
    ///
    /// `threadRootID` is the server's to say and never changes, so it is
    /// overwritten like the quote. `replyCount` is overwritten too: a page,
    /// a catch-up copy or the thread read carries the recomputed truth, and
    /// ABSENT on the wire means nobody has answered, which is 0 here. The
    /// bump is the live half — the root's own frame is never re-sent, so a
    /// client holding the root counts the reply itself — and it happens
    /// once: on the LIVE ack of a pending row, or on a live first sight of
    /// a message never held (see `upsert`'s `live`). The REST echo and the
    /// socket's frame are two copies of one reply, and counting both would
    /// show "2 replies" under a message with one; a page — the thread read
    /// included, which answers the root first with a count that already
    /// holds the reply — must not count it either.
    private func applyThread(_ dto: MessageDTO, to entity: MessageEntity, firstSight: Bool) {
        entity.threadRootID = dto.threadRootID
        entity.replyCount = dto.replyCount ?? 0
        guard firstSight, let rootID = dto.threadRootID,
              let root = fetchMessage(serverID: rootID) else { return }
        root.replyCount += 1
    }

    /// The members a message names: the server's list, decided at send
    /// time and never changed, overwrites whatever the pending row guessed
    /// — and absent means nobody, which is what [] stores (docs/protocol.md,
    /// "Mentioning a member").
    private func applyMentions(_ dto: MessageDTO, to entity: MessageEntity) {
        entity.setMentions(dto.mentions ?? [])
    }

    /// An attachment set is fixed at send time and never changes — except
    /// `has_preview`, which flips once the client's preview upload lands,
    /// so a non-empty incoming copy always wins wholesale. The read rule
    /// is MessageDTO.attachmentList (prefer `attachments`, fall back to
    /// the legacy `attachment`), and an ABSENT field never wipes stored
    /// state — the third-time rule, now on its fourth field.
    private func applyAttachment(_ dto: MessageDTO, to entity: MessageEntity) {
        let list = dto.attachmentList
        guard !list.isEmpty else { return }
        entity.applyAttachmentList(list)
    }

    /// A call record is written once by the server and never changes, and
    /// an incoming copy WITHOUT one says nothing about a record already
    /// stored — the absent-field rule, third time this project has been
    /// bitten by it. So the record is only ever set, never cleared. All
    /// three columns move together: the video flag is part of the record,
    /// and this is also the path that repairs a row cached before the
    /// flag was stored at all.
    private func applyCall(_ dto: MessageDTO, to entity: MessageEntity) {
        guard let call = dto.call else { return }
        entity.callOutcome = call.outcome
        entity.callDurationSecs = call.durationSecs
        entity.callVideo = call.video
    }

    /// Apply one server message. `bumpUnread` is true only for live
    /// `message` frames — resync trusts the server's unread_count from
    /// GET /chats instead of counting for itself.
    @discardableResult
    /// - `live`: this copy is the FIRST this device could have seen of the
    ///   message — the socket's frame, this device's own send answered, or
    ///   the `after_id` catch-up that stands in for the frames missed while
    ///   away, which by construction delivers only what is newer than
    ///   everything held. It decides the chain's count and nothing else
    ///   (protocol.md, "Threads"): a history page, the edits catch-up and
    ///   the thread read are not live, because the root's own recomputed
    ///   copy already counts the replies they carry.
    /// - `movesCursors`: false for the thread read, which may fetch rows
    ///   OUTSIDE the contiguous window — a root older than it, a reply
    ///   newer — and must not drag the history or catch-up cursor to them,
    ///   or the next page would skip everything in between, for good.
    /// - `saves`: false for a caller applying a whole PAGE, which then saves
    ///   once after the last row (`savePage`). A save is a store transaction
    ///   plus the icon badge's fetch of every chat (`refreshUnreadBadge`),
    ///   and paying both per message is what made a catch-up after a long
    ///   absence — a hundred rows a page, several pages — hold the main
    ///   actor for whole seconds while the reader watched the thread stutter
    ///   its way down. The rows a page leaves unsaved are still found by the
    ///   next row's dedup lookups (a fetch includes pending changes), and
    ///   the cursors written alongside them are saved in the same
    ///   transaction, so a crash mid-page loses the page AND its cursor
    ///   together and the next catch-up simply asks again.
    func upsert(
        _ dto: MessageDTO,
        bumpUnread: Bool,
        live: Bool = false,
        movesCursors: Bool = true,
        saves: Bool = true
    ) -> MessageEntity {
        let entity: MessageEntity
        if let clientMsgID = dto.clientMsgID,
           let existing = fetchMessage(clientMsgID: clientMsgID, chatID: dto.chatID) {
            // Case 1/2a: reconcile in place (ours pending, or re-delivery).
            // A pending row taking its server id is the one moment an own
            // reply is FIRST seen as sent — the live half of the chain —
            // unless the copy came on a page, whose root already counts it.
            let firstSight = existing.serverID == nil && live
            existing.serverID = dto.id
            existing.createdAt = dto.createdAt
            applyBody(dto, to: existing)
            existing.senderID = dto.senderID
            existing.state = .sent
            entity = existing
            // It landed: the staged bytes and the item rows have no further
            // job, and holding 100 MB for a message the family has already
            // read is the leak this whole design has to avoid.
            existing.pendingAttachmentCount = 0
            clearPendingMedia(for: existing.localID)
            resolveAckWaiter(clientMsgID, delivered: true)
            applyReply(dto, to: existing)
            applyCall(dto, to: existing)
            applyThread(dto, to: existing, firstSight: firstSight)
            applyMentions(dto, to: existing)
        } else if let existing = fetchMessage(localID: "s:\(dto.id)") {
            // Case 2b: idempotent re-delivery of a server-keyed row.
            applyBody(dto, to: existing)
            existing.createdAt = dto.createdAt
            existing.senderID = dto.senderID
            existing.state = .sent
            entity = existing
            applyReply(dto, to: existing)
            applyCall(dto, to: existing)
            applyThread(dto, to: existing, firstSight: false)
            applyMentions(dto, to: existing)
        } else {
            // Case 3: first sight — insert under the server key.
            entity = MessageEntity(
                localID: "s:\(dto.id)",
                serverID: dto.id,
                clientMsgID: dto.clientMsgID,
                chatID: dto.chatID,
                senderID: dto.senderID,
                body: dto.body,
                createdAt: dto.createdAt,
                status: .sent,
                pollJSON: Self.pollJSON(dto.poll),
                pollSeq: dto.poll?.pollSeq ?? 0,
                replyToMessageID: dto.replyTo?.messageID,
                replySenderID: dto.replyTo?.senderID,
                replyExcerpt: dto.replyTo?.excerpt,
                mentions: dto.mentions,
                editSeq: dto.editSeq ?? 0,
                editedAt: dto.editedAt,
                attachment: dto.attachment,
                attachments: dto.attachmentList,
                call: dto.call)
            modelContext.insert(entity)
            pageLookup?.noteInserted(entity)
            // First sight counts for the chain only when it is LIVE (see
            // `live` above): a history page or the thread read deliver
            // replies the root's own recomputed count already includes.
            applyThread(dto, to: entity, firstSight: live)
        }
        // Embedded reaction state (history/resync pages): the same seq
        // guard as live frames, so a page fetched before a live frame can
        // never clobber newer state — and ABSENT fields never wipe.
        if let seq = dto.reactionSeq, seq > entity.reactionSeq {
            entity.reactionSeq = seq
            entity.reactionList = Self.reactionSnapshots(dto.reactions ?? [])
        }
        // An embedded POLL gets the same guard and one extra rule: it must
        // NOT advance the chat's poll cursor. A history page proves
        // nothing about other polls' lower seqs, and a cursor moved on
        // that evidence would skip states the catch-up feed still owes us.
        // An absent poll is silence, never an erasure — a poll dies only
        // with its message.
        if let poll = dto.poll, poll.pollSeq > entity.pollSeq {
            entity.pollSeq = poll.pollSeq
            entity.pollJSON = Self.pollJSON(poll)
        }
        updateChat(after: dto, bumpUnread: bumpUnread, movesCursors: movesCursors)
        if saves { saveContext() }
        return entity
    }

    private func updateChat(after dto: MessageDTO, bumpUnread: Bool, movesCursors: Bool) {
        guard let chat = fetchChat(dto.chatID) else { return }
        // The two paging cursors follow only what a page or a frame
        // delivered: a row the thread read fetched may sit outside the
        // window, and a cursor moved to it would skip the gap for good.
        if movesCursors {
            if dto.id > chat.maxServerMessageID { chat.maxServerMessageID = dto.id }
            if chat.oldestLoadedMessageID == nil || dto.id < (chat.oldestLoadedMessageID ?? 0) {
                chat.oldestLoadedMessageID = dto.id
            }
        }
        if chat.lastMessageDate == nil || dto.createdAt >= (chat.lastMessageDate ?? .distantPast) {
            chat.lastMessagePreview = Self.preview(
                body: dto.body, attachments: dto.attachmentList,
                call: dto.call, isMine: dto.senderID == currentUserID)
            chat.lastMessageDate = dto.createdAt
            chat.lastMessageSenderID = dto.senderID
        }
        guard dto.senderID != currentUserID else { return }
        // A catch-up page is HISTORY, not mail arriving in front of
        // anybody: `bumpUnread: false` means the server's unread_count from
        // GET /chats is the truth, so this path must neither add to it nor
        // — and this is the one that cost the badge — clear it. The resync
        // that follows a foregrounding used to walk every missed message
        // through here while the view still held the claim, marking them
        // read one at a time and throwing away the count step 3 had written
        // from the server seconds earlier.
        guard bumpUnread else { return }
        if isReading(chat.chatID) {
            // Seen as it lands: the newest message is on screen with the
            // app in front of the reader, and the thread follows it down.
            // Suppressing the bump rather than bumping and then clearing is
            // deliberate — the round trip flickers the app-icon badge.
            markRead(chatID: chat.chatID)
        } else {
            chat.unreadCount += 1
            liveBumpedMessageIDs[chat.chatID, default: []].insert(dto.id)
            // The "@" mark: an unread message that names this reader AND
            // comes from somebody they have not blocked — the server's
            // `mentioned` is that same filter. A blocked member's frame
            // DOES reach here (the message arrives unfiltered so the
            // "Hidden — blocked member" row has something to reveal, and so
            // the read cursor keeps moving), so without this test the mark
            // would advertise the one person a block is meant to remove,
            // and the next `GET /chats` would take it away again
            // (protocol.md, "Mentioning a member").
            if !blockedUserIDs.contains(dto.senderID),
               dto.mentions?.contains(where: { $0.userID == currentUserID }) == true {
                chat.hasUnreadMention = true
                liveMentionedMessageIDs[chat.chatID, default: []].insert(dto.id)
            }
        }
    }

    /// Tell the person at the Mac that something arrived, when they are not
    /// already looking at it.
    ///
    /// A phone and an Android device hear about this from APNs/FCM. A Mac
    /// cannot: it holds its socket open for as long as the app runs, and
    /// the server pushes only to a device whose session is not live — so
    /// the app that received the frame is the only thing that can say
    /// anything, and until now it said nothing at all.
    ///
    /// "Not already looking at it" is `isReading` and nothing else, which
    /// is the same answer the unread rule above just used. A message that
    /// counts as unread is exactly a message worth telling somebody about;
    /// if the two ever disagreed the loser would be a message silently
    /// marked read AND silently not announced.
    /// The subset of `liveBumpedMessageIDs` whose messages NAME this
    /// reader — the mark's own ledger, kept and pruned exactly like the
    /// count's, so a frame that races an in-flight `GET /chats` keeps its
    /// mark as well as its place in the count (protocol.md, "Mentioning a
    /// member": the two "cannot drift").
    var liveMentionedMessageIDs: [Int64: Set<Int64>] = [:]

    /// Whether the Mac's board window is the one in front of somebody — a
    /// note landing on a wall they are looking at is not news to tell them
    /// about (#84). Set by MacBoardView, the way a conversation window
    /// publishes ChatPresence.
    var boardInFront = false

    private func announce(_ dto: MessageDTO) {
        #if os(macOS)
        let chat = fetchChat(dto.chatID)
        let verdict = DesktopNotificationRules.message(
            senderID: dto.senderID,
            me: currentUserID,
            blocked: blockedUserIDs,
            assistantID: AppSettings.assistantUserID,
            repliesTo: dto.replyTo?.senderID,
            isReading: isReading(dto.chatID),
            chatKnown: chat != nil,
            wanted: AppSettings.desktopNotificationsEnabled)
        // Ids and the decision only — never a name or a word: this is what
        // says why a Mac stayed silent (`log stream` on the push category).
        AppLog.push.info("Message \(dto.id, privacy: .public) in chat \(dto.chatID, privacy: .public): \(String(describing: verdict), privacy: .public)")
        guard verdict == .announce, let chat else { return }
        // Who wrote, never what (DesktopNotificationRules): the body is the
        // one a server withholding message bodies would send.
        ChatNotifier.announce(
            chatID: dto.chatID,
            messageID: dto.id,
            title: ChatNotifier.title(
                chatKind: chat.kind,
                // A family chat is titled with THAT chat's family's name —
                // with several families, "the" family is only whichever one
                // happens to be on screen (docs/protocol.md, "Several
                // families").
                chatTitle: chat.kind == ChatRules.family
                    ? FamilyRules.familyName(
                        chatFamilyIDs: chat.familyIDs ?? [], families: session?.families ?? [],
                        fallback: chat.title) ?? chat.title
                    : chat.title,
                senderName: displayName(of: dto.senderID),
                namesMe: dto.mentions?.contains { $0.userID == currentUserID } == true),
            body: String(localized: "New message"))
        #endif
    }

    /// A board note's banner (#84): only a note the board badge counts as
    /// new, from somebody this reader has not blocked, while the board is
    /// not in front of them.
    private func announce(_ note: NoteDTO) {
        #if os(macOS)
        guard !note.isTombstone, let authorID = note.authorID else { return }
        // Whose board: the note's own family, or the one on screen.
        let familyKey = familyKey(named: note.familyID)
        let verdict = DesktopNotificationRules.note(
            authorID: authorID,
            me: currentUserID,
            blocked: blockedUserIDs,
            isNews: BoardBadge.isUnread(
                noteID: note.id, contentSeq: note.contentSeq ?? 0,
                marks: AppSettings.boardMarks(family: familyKey)),
            // The board in front is the CURRENT family's; another family's
            // note is news whatever is on screen.
            boardInFront: boardInFront && familyKey == currentFamilyKey,
            wanted: AppSettings.desktopNotificationsEnabled)
        AppLog.push.info("Note \(note.id, privacy: .public): \(String(describing: verdict), privacy: .public)")
        guard verdict == .announce else { return }
        let author = displayName(of: authorID)
        let family = session?.families.first { $0.id == familyKey }?.name ?? session?.family?.name
        ChatNotifier.announceNote(
            noteID: note.id,
            title: family.map { "\($0) — \(author)" } ?? author,
            familyID: familyKey == 0 ? nil : familyKey)
        #endif
    }

    /// Who a sender is, by the same rules the views use: the roster, then
    /// the assistant (which belongs to no family and is therefore in no
    /// roster by design), then a name for somebody we have not met yet.
    private func displayName(of userID: Int64) -> String {
        if let assistantID = AppSettings.assistantUserID, userID == assistantID {
            return AppSettings.assistantName ?? String(localized: "Assistant")
        }
        return fetchMember(userID)?.resolvedDisplayName ?? String(localized: "Someone")
    }

    // MARK: - Reactions

    /// [ReactionDTO] → the entity's stored value shape.
    private static func reactionSnapshots(_ reactions: [ReactionDTO]) -> [ReactionSnapshot] {
        reactions.map { ReactionSnapshot(userID: $0.userID, emoji: $0.emoji) }
    }

    /// THE seq-guarded apply path for one message's full reaction state —
    /// live `reaction` frames, catch-up pages and toggle responses all
    /// land here (embedded fields on a fetched Message get the same guard
    /// inside `upsert`). The state is full, never a delta, so applying is
    /// a plain rewrite; a seq at or below what the row holds is a stale
    /// re-delivery and a no-op. Returns false when the message isn't held
    /// locally — the state is dropped silently (history paging
    /// re-delivers it embedded on the Message objects).
    ///
    /// `saves: false` is a catch-up page applying many, which saves once
    /// after the last (`upsert` has why).
    @discardableResult
    func applyReactionState(
        messageServerID: Int64, seq: Int64, reactions: [ReactionDTO], saves: Bool = true
    ) -> Bool {
        guard let row = fetchMessage(serverID: messageServerID) else { return false }
        if seq > row.reactionSeq {
            row.reactionSeq = seq
            row.reactionList = Self.reactionSnapshots(reactions)
            if saves { saveContext() }
        }
        return true
    }

    private func countReactionUse(_ emoji: String) {
        guard let target = reactionUsageOverride
            ?? ReactionRecents.Account.current.map({ (store: ReactionUsage(), account: $0) })
        else { return }
        target.store.record(emoji, for: target.account)
        reactionUsageRevision &+= 1
    }

    /// Toggle the current user's reaction from the UI: tapping the emoji
    /// they already set removes it (DELETE), anything else sets/replaces
    /// it (PUT — the server keeps one reaction per user per message).
    /// Optimistic: the local list is rewritten before the REST call, but
    /// `reactionSeq` is NOT touched — only the server mints seqs — so the
    /// authoritative response (seq greater) applies through the normal
    /// guarded path, and a no-op response (seq equal) changes nothing the
    /// optimistic write didn't already show. On a REST error the
    /// pre-toggle state is restored — unless a newer authoritative state
    /// landed meanwhile (the seq moved), which the revert must not
    /// clobber. No retry: reactions are cheap to re-tap, and APIClient
    /// deliberately auto-retries GETs only.
    ///
    /// `countsUse` is true where the reader CHOSE the emoji from a list —
    /// the capsule, the Mac's "React" submenu, the full picker — and
    /// feeds the quick row's habits (#135). It is counted here because
    /// this is the one place that knows whether the tap sets or removes,
    /// and at once, not when the server answers: the habit is the
    /// reader's, whatever becomes of the request. A chip or a double-tap
    /// repeats what is already on show and is not a choice.
    func toggleReaction(localID: String, emoji: String, countsUse: Bool = false) async {
        guard let row = fetchMessage(localID: localID),
              let serverID = row.serverID else { return }
        let chatID = row.chatID
        let userID = currentUserID
        let previousJSON = row.reactionsJSON
        let seqAtToggle = row.reactionSeq

        var list = row.reactionList
        let removing = list.first(where: { $0.userID == userID })?.emoji == emoji
        if countsUse, !removing { countReactionUse(emoji) }
        list.removeAll { $0.userID == userID }
        if !removing { list.append(ReactionSnapshot(userID: userID, emoji: emoji)) }
        row.reactionList = list
        saveContext()

        do {
            let state = removing
                ? try await api.removeReaction(chatID: chatID, messageID: serverID)
                : try await api.setReaction(chatID: chatID, messageID: serverID, emoji: emoji)
            applyReactionState(
                messageServerID: state.messageID,
                seq: state.reactionSeq,
                reactions: state.reactions)
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
        } catch {
            AppLog.sync.info("Reaction toggle failed for \(localID, privacy: .public): \(String(describing: error))")
            if let current = fetchMessage(localID: localID), current.reactionSeq == seqAtToggle {
                current.reactionsJSON = previousJSON
                saveContext()
            }
        }
    }

    // MARK: - Polls

    /// A poll as the store holds it: the wire object, verbatim.
    ///
    /// Re-encoded rather than passed through as the received bytes,
    /// because the same function has to serve a poll this device made up
    /// optimistically — but the KEYS are the wire's (PollSnapshot spells
    /// them out), so a stored poll still diffs against protocol.md.
    private static func pollJSON(_ poll: PollDTO?) -> String? {
        guard let poll else { return nil }
        return pollJSON(pollSnapshot(poll))
    }

    private static func pollJSON(_ poll: PollSnapshot) -> String? {
        guard let data = try? pollEncoder.encode(poll) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// One encoder, not one per apply — the rule MessageEntity's reaction
    /// coders already record, for the same measured reason.
    private static let pollEncoder = JSONEncoder()

    /// PollDTO → the entity's stored value shape.
    private static func pollSnapshot(_ poll: PollDTO) -> PollSnapshot {
        PollSnapshot(
            pollSeq: poll.pollSeq,
            closed: poll.closed,
            options: poll.options.map {
                PollOptionSnapshot(id: $0.id, text: $0.text, votes: $0.votes)
            })
    }

    /// THE seq-guarded apply path for one message's full poll state —
    /// live `poll` frames, catch-up pages and the vote/close responses all
    /// land here (a poll embedded on a fetched Message gets the same guard
    /// inside `upsert`). The state is full, never a delta, so applying is
    /// a plain rewrite; a seq at or below what the row holds is a stale
    /// re-delivery and a no-op. Returns false when the message isn't held
    /// locally — the state is dropped silently, exactly as a reaction
    /// state is (history paging re-delivers it embedded on the Message).
    ///
    /// `saves: false` is a catch-up page applying many, which saves once
    /// after the last (`upsert` has why).
    @discardableResult
    func applyPollState(messageServerID: Int64, poll: PollDTO, saves: Bool = true) -> Bool {
        guard let row = fetchMessage(serverID: messageServerID) else { return false }
        if poll.pollSeq > row.pollSeq {
            row.pollSeq = poll.pollSeq
            row.pollJSON = Self.pollJSON(poll)
            if saves { saveContext() }
        }
        return true
    }

    /// MAX-advance a chat's poll cursor. Live frames and catch-up pages
    /// only: never an embedded poll (see `upsert`).
    private func advancePollCursor(chatID: Int64, seq: Int64) {
        guard let chat = fetchChat(chatID), seq > chat.maxPollSeq else { return }
        chat.maxPollSeq = seq
        saveContext()
    }

    /// A tap on an option: the one this user already holds retracts,
    /// anything else sets.
    ///
    /// The protocol's vote is an idempotent state-set rather than a toggle
    /// and says outright that whether tapping your current choice means
    /// "keep it" or "clear it" is each client's decision — this one
    /// clears, because the bubble has no other way to un-vote.
    ///
    /// Optimistic, the exact shape `toggleReaction` has: the local poll is
    /// rewritten before the REST call but `pollSeq` is NOT touched — only
    /// the server mints sequences, so the authoritative response (a
    /// greater seq) still applies through the guarded path, where a
    /// bumped one would have been dropped as stale. On failure the
    /// pre-vote state is restored unless a newer authoritative state
    /// landed meanwhile, which the revert must not clobber. No retry:
    /// a vote is cheap to re-tap.
    func vote(localID: String, optionID: Int64) async {
        guard let row = fetchMessage(localID: localID),
              let serverID = row.serverID,
              let poll = row.poll
        else { return }
        // A closed poll refuses votes server-side (`poll_closed`), so
        // there is nothing to be optimistic about.
        guard !poll.closed, poll.options.contains(where: { $0.id == optionID }) else { return }

        let chatID = row.chatID
        let userID = currentUserID
        let previousJSON = row.pollJSON
        let seqAtVote = row.pollSeq
        let retracting = PollPresentation.tapRetracts(
            optionID: optionID, in: poll, currentUserID: userID)

        row.poll = PollPresentation.applyingVote(
            poll, optionID: optionID, userID: userID, retracting: retracting)
        saveContext()

        do {
            let state = retracting
                ? try await api.retractVote(chatID: chatID, messageID: serverID)
                : try await api.vote(chatID: chatID, messageID: serverID, optionID: optionID)
            // The ROW moves; the CHAT CURSOR deliberately does not — the
            // rule the reaction reply follows, and the one the protocol
            // asks for ("the cursor advancing exactly as the reaction one
            // does"). A cursor is a chat-wide watermark, and one poll's
            // seq is no evidence about another's: REST works while the
            // socket is down, so a vote answered with seq 100 would push
            // the cursor past somebody else's seq 99 whose frame was
            // never delivered, and the next resync — comparing
            // max_poll_seq against a cursor already at 100 — would ask
            // for nothing. That state would then be lost until the poll
            // holding it next changed. One redundant catch-up page is the
            // cheaper mistake.
            applyPollState(messageServerID: state.messageID, poll: state.poll)
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
        } catch {
            AppLog.sync.info("Vote failed for \(localID, privacy: .public): \(String(describing: error))")
            if let current = fetchMessage(localID: localID), current.pollSeq == seqAtVote {
                current.pollJSON = previousJSON
                saveContext()
            }
        }
    }

    /// Close a poll: the author's act, and one-way. The family owner does
    /// not outrank them here, exactly as with editing — the UI hides the
    /// action for everybody else, and this is the author's own device.
    ///
    /// Deliberately NOT optimistic: a refusal (not the author, message
    /// gone) would otherwise leave a poll on screen refusing votes it
    /// would in fact still take. Returns false so the caller can say so.
    @discardableResult
    func closePoll(localID: String) async -> Bool {
        guard let row = fetchMessage(localID: localID), let serverID = row.serverID else {
            return false
        }
        let chatID = row.chatID
        do {
            let state = try await api.closePoll(chatID: chatID, messageID: serverID)
            // The row only — see `vote` for why a REST reply must not move
            // the chat-wide cursor.
            applyPollState(messageServerID: state.messageID, poll: state.poll)
            return true
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
            return false
        } catch {
            AppLog.sync.info("Close poll failed for \(localID, privacy: .public): \(String(describing: error))")
            return false
        }
    }

    /// Start a poll: an ordinary message whose BODY is the question, with
    /// the options riding beside it (docs/protocol.md, "Polls").
    ///
    /// Optimistic like `send` and unlike `sendMedia`, because there is
    /// nothing to upload first — and the pending row carries a poll of its
    /// own, so the bubble draws as a poll straight away rather than as a
    /// bare question that turns into one. That local copy uses NEGATIVE
    /// option ids (the server's are positive, so the two can never be
    /// confused) and `pollSeq: 0`: nothing may be voted on before the
    /// message has a server id anyway, and a zero seq is exactly what lets
    /// the ack's authoritative poll pass the guard.
    ///
    /// The question is the body, so the chat-list preview, the push and a
    /// reply excerpt all need no new case.
    ///
    /// It takes a quote like every other send door, because a poll may be
    /// a reply: `POST /chats/{id}/messages` accepts `reply_to_message_id`
    /// beside `poll` (only `poll` and `attachment_id` are mutually
    /// exclusive). Without it a poll started while a reply was primed
    /// dropped the quote AND left the banner armed, so the next ordinary
    /// message silently became that reply — the pair of bugs the media and
    /// location doors were fixed for.
    @discardableResult
    func sendPoll(
        question: String,
        options: [String],
        in chatID: Int64,
        replyTo: ReplyToDTO? = nil,
        mentions: [MentionDTO]? = nil
    ) -> String? {
        // A poll's body may NOT be empty, unlike a message carrying an
        // attachment: `message_empty` applies to a poll with no question.
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let sanitized = PollPresentation.sanitizedOptions(options)
        else { return nil }
        guard let localID = enqueue(
            body: question, in: chatID, replyTo: replyTo, pollOptions: sanitized, mentions: mentions)
        else {
            return nil
        }
        pendingDelivery = Task { await self.deliver(localID: localID) }
        return localID
    }

    /// The options a not-yet-acked poll must be re-sent with — read back
    /// off the row, so a retry after a relaunch still carries them.
    private func pendingPollOptions(of row: MessageEntity) -> [String]? {
        guard row.serverID == nil, let poll = row.poll, !poll.options.isEmpty else { return nil }
        return poll.options.map(\.text)
    }

    /// One poll catch-up loop: after_seq pages until a short page, each
    /// state applied under the per-message seq guard. Byte for byte the
    /// shape the reaction and edit loops have — the cursor advances to
    /// every page's max seq EVEN when the message it names is not held
    /// (those states are dropped; history paging re-delivers them embedded
    /// on the Message objects), because the cursor is what we have
    /// PROCESSED, never what we have kept.
    private func runPollCatchUp(_ step: SyncPlan.ReactionFetchStep) async {
        let limit = 100
        var afterSeq = step.afterSeq
        while true {
            guard let page = try? await api.polls(chatID: step.chatID, afterSeq: afterSeq, limit: limit)
            else { return }
            // One save per page: the cursor's own save below carries every
            // state applied above it.
            for state in page {
                applyPollState(messageServerID: state.messageID, poll: state.poll, saves: false)
            }
            if let last = page.last { afterSeq = max(afterSeq, last.poll.pollSeq) }
            advancePollCursor(chatID: step.chatID, seq: afterSeq)
            savePage(page.count)
            if page.count < limit { return }
        }
    }

    // MARK: - Send pipeline

    /// Optimistic send: the pending bubble exists before this returns.
    /// Returns the new row's localID (nil for an empty body).
    @discardableResult
    func send(
        body: String, in chatID: Int64, replyTo: ReplyToDTO? = nil, mentions: [MentionDTO]? = nil
    ) -> String? {
        guard let localID = enqueue(body: body, in: chatID, replyTo: replyTo, mentions: mentions)
        else { return nil }
        pendingDelivery = Task { await self.deliver(localID: localID) }
        return localID
    }

    /// Send a photo or video.
    ///
    /// The upload happens FIRST and the message is enqueued only once it
    /// has an id — a message referring to bytes that never arrived would be
    /// a bubble pointing at nothing. Which is also why this is not
    /// optimistic: the composer holds the picked media, with progress,
    /// until the server has it.
    ///
    /// The preview upload is deliberately best-effort and AFTER the send:
    /// a bubble with no preview is a bubble that fetches the full image,
    /// which is worse but not broken — whereas delaying the message on a
    /// thumbnail would be silly.
    /// What went wrong, with nothing identifying in it.
    ///
    /// A `URLError`'s description embeds the failing URL, which for an
    /// attachment upload is metadata in a query string. The code alone says
    /// what happened without saying what it was about.
    nonisolated static func reason(_ error: Error) -> String {
        switch error {
        case let APIError.transport(urlError):
            return "transport(\(urlError.code.rawValue))"
        case let apiError as APIError:
            // The protocol's own error shapes carry a machine code and no
            // payload, so these are safe as they are.
            return String(describing: apiError)
        default:
            return String(describing: type(of: error))
        }
    }

    /// Share a place.
    ///
    /// The same shape as `sendMedia` — upload first, enqueue the message
    /// only once the attachment has an id — and for the same reason: a
    /// bubble pointing at an upload that failed is worse than a composer
    /// that is visibly busy. What differs is that there is nothing to
    /// upload, no file to seed a cache with and none to delete afterwards
    /// (docs/protocol.md, "Locations").
    /// Share a place. One item, no bytes, same queue as everything else.
    ///
    /// The three numbers are persisted BEFORE the upload, exactly as a
    /// photo's file is: a location has nothing to fall back on, so a fix
    /// that was never written down is a fix that is lost.
    @discardableResult
    func sendLocation(
        latitude: Double,
        longitude: Double,
        accuracyM: Int?,
        label: String?,
        caption: String = "",
        replyTo: ReplyToDTO? = nil,
        /// The members the caption names — a caption is a body like any
        /// other (docs/protocol.md, "Mentioning a member").
        mentions: [MentionDTO]? = nil,
        in chatID: Int64
    ) -> String? {
        guard let localID = enqueue(
            body: caption, in: chatID, replyTo: replyTo, allowEmpty: true, mentions: mentions)
        else { return nil }
        let item = PendingMediaItemEntity(
            messageLocalID: localID,
            chatID: chatID,
            position: 0,
            mime: "application/json",
            kind: AttachmentDTO.Kind.location,
            name: label,
            latitude: latitude,
            longitude: longitude,
            accuracyM: accuracyM)
        modelContext.insert(item)
        fetchMessage(localID: localID)?.pendingAttachmentCount = 1
        saveContext()
        pendingDelivery = Task { await self.uploadAndDeliver(localID: localID) }
        return localID
    }

    /// The one-attachment spelling, kept for its callers and tests.
    @discardableResult
    func sendMedia(
        _ prepared: MediaPrep.Prepared,
        caption: String,
        replyTo: ReplyToDTO? = nil,
        mentions: [MentionDTO]? = nil,
        in chatID: Int64
    ) -> String? {
        sendMedia([prepared], caption: caption, replyTo: replyTo, mentions: mentions, in: chatID)
    }

    /// Queue up to ten attachments as ONE message, in the order given.
    ///
    /// ENQUEUE FIRST, UPLOAD AFTER, and that inversion is the whole point.
    /// This used to upload every attachment and only then write the message
    /// row, which meant a send in flight existed nowhere but a running
    /// Task: suspend the app, lose the process or run out of background
    /// allowance and the send was gone — no bubble, no error, nothing to
    /// retry, and for a camera capture or a voice note the staging file was
    /// the only copy of the content. Now the row and its item rows are
    /// written before a single byte leaves, the bytes are moved somewhere
    /// the system will not reclaim, and the ordinary outbox finishes the
    /// job on whatever trigger comes next (docs/protocol.md, "Sending on an
    /// unreliable network").
    ///
    /// Returns the localID of the bubble, or nil when nothing could be
    /// staged — the caller has already been given a row to point at, so
    /// there is no "did it send" answer to wait for any more.
    @discardableResult
    func sendMedia(
        _ prepared: [MediaPrep.Prepared],
        caption: String,
        replyTo: ReplyToDTO? = nil,
        mentions: [MentionDTO]? = nil,
        in chatID: Int64,
        /// The set is ONE picture going as a sticker (`sendSticker` is the
        /// only caller that says so). It rides on the item row, so a send
        /// resumed after a relaunch still says `sticker: true`.
        sticker: Bool = false,
        /// The set is ONE square video going as a VIDEO MESSAGE
        /// (`sendRoundVideo` is the only caller that says so; #79). Held on
        /// the item row for the sticker's reason.
        round: Bool = false
    ) -> String? {
        guard !prepared.isEmpty else { return nil }
        // An ANIMATION is one attachment carrying the flag — the server's
        // own test, and a refusal (`invalid_attachment`) for anything else
        // (docs/protocol.md, "Animations", #96). So the flag is the SET's:
        // an animation staged beside other items goes as the ordinary video
        // it also is, and plays like one.
        let animation = !sticker && !round && prepared.count == 1 && prepared[0].animation
            && prepared[0].kind == AttachmentDTO.Kind.video
        guard let localID = enqueue(
            body: caption, in: chatID, replyTo: replyTo, allowEmpty: true, mentions: mentions)
        else { return nil }

        // Armed before a single file is touched. `enqueue` has already
        // saved the row, so everything after this point is a moment in
        // which the process can die — and a media row with a count of zero
        // and no items is exactly the empty send that loses the pictures
        // and looks delivered.
        fetchMessage(localID: localID)?.pendingAttachmentCount = prepared.count
        saveContext()

        var staged = 0
        for (position, item) in prepared.enumerated() {
            let itemID = UUID().uuidString.lowercased()
            guard let adopted = try? PendingMediaStaging.adopt(item, itemID: itemID) else {
                AppLog.sync.error("Could not stage attachment \(position, privacy: .public) of a send")
                continue
            }
            modelContext.insert(PendingMediaItemEntity(
                itemID: itemID,
                messageLocalID: localID,
                chatID: chatID,
                position: position,
                fileName: adopted.fileName,
                previewFileName: adopted.previewFileName,
                mime: item.mime,
                kind: item.kind,
                width: item.width,
                height: item.height,
                durationMS: item.durationMS,
                name: item.name,
                sticker: sticker,
                isRound: round,
                animation: animation,
                // Audio only: the server refuses a waveform on anything
                // else (docs/protocol.md, "A voice note's waveform").
                waveform: item.kind == AttachmentDTO.Kind.audio ? item.waveform : nil))
            staged += 1
        }
        guard staged > 0 else {
            // Nothing could be staged, so there is nothing to send and the
            // bubble would never resolve. Take it back rather than leave a
            // row that can only ever fail.
            deleteLocalMessage(localID: localID)
            return nil
        }
        let items = pendingMediaItems(for: localID)
        if let row = fetchMessage(localID: localID) {
            row.pendingAttachmentCount = staged
            // The bubble draws NOW, from the bytes this device already
            // holds, under provisional negative ids. Without this the row
            // exists with nothing on it and the sender watches an empty
            // bubble for the length of the upload — which is worse than
            // the old behaviour, where at least the composer still showed
            // the photos. The real ids replace these the moment they
            // arrive, and the ack replaces them again.
            row.applyAttachmentList(items.map(\.provisionalDTO))
        }
        saveContext()
        seedProvisionalPixels(items)
        pendingDelivery = Task { await self.uploadAndDeliver(localID: localID) }
        return localID
    }

    /// Put a queued item's own pixels in the cache under its provisional
    /// id, so the pending bubble draws from disk instead of asking the
    /// server for an id the server has never heard of.
    private func seedProvisionalPixels(_ items: [PendingMediaItemEntity]) {
        for item in items {
            // A sticker has no preview by design (a preview is a JPEG), so
            // the guard below would skip it and the pending bubble would
            // ask the server for an id the server has never heard of. Its
            // own bytes are its only pixels, and they are what it draws.
            if item.sticker {
                if let fileName = item.fileName,
                   let full = PendingMediaStaging.url(for: fileName),
                   let bytes = try? Data(contentsOf: full) {
                    attachmentStore?.seed(bytes, id: item.provisionalAttachmentID, preview: false)
                }
                continue
            }
            guard let previewName = item.previewFileName,
                  let url = PendingMediaStaging.url(for: previewName),
                  let jpeg = try? Data(contentsOf: url)
            else { continue }
            attachmentStore?.seed(jpeg, id: item.provisionalAttachmentID, preview: true)
            // An animation's tile plays its own video (#96): the staged
            // MP4 is it.
            if item.animation, let fileName = item.fileName,
               let full = PendingMediaStaging.url(for: fileName) {
                attachmentStore?.seedAnimation(copying: full, id: item.provisionalAttachmentID)
            }
            if item.kind == AttachmentDTO.Kind.photo,
               let fileName = item.fileName,
               let full = PendingMediaStaging.url(for: fileName),
               let bytes = try? Data(contentsOf: full) {
                attachmentStore?.seed(bytes, id: item.provisionalAttachmentID, preview: false)
            }
        }
    }

    /// Push up whatever a queued media send still owes, then deliver it.
    ///
    /// Resumable by construction: an item whose upload has landed carries
    /// its `attachmentID`, so a second pass skips it — the id stays good
    /// for the server's unclaimed grace, and re-uploading 100 MB because
    /// the network died on item four is exactly what made a large set
    /// unsendable on a flaky link.
    func uploadAndDeliver(localID: String) async {
        guard !deliveriesInFlight.contains(localID) else { return }
        guard let chatID = fetchMessage(localID: localID)?.chatID else { return }
        // ONE MEDIA UPLOAD PER CHAT. Two sets uploading at once would be
        // acked in whichever order finished first, so a photo queued second
        // could land ahead of the video queued first — visibly, for
        // everyone, because the family chat is ordered by server id. The
        // one left waiting is picked up by the next sweep.
        guard !mediaUploadsInFlight.contains(chatID) else { return }
        mediaUploadsInFlight.insert(chatID)
        deliveriesInFlight.insert(localID)
        defer {
            // Idempotent with the hand-over below, which releases both
            // BEFORE delivering rather than after.
            mediaUploadsInFlight.remove(chatID)
            deliveriesInFlight.remove(localID)
        }

        guard let row = fetchMessage(localID: localID), row.state != .sent else { return }
        row.state = .pending
        saveContext()
        // The caches directory is evictable, so a send resumed after a
        // relaunch may have lost the pixels it seeded when it was queued.
        // The staged bytes are still here; put them back.
        seedProvisionalPixels(pendingMediaItems(for: localID).filter { $0.attachmentID == nil })

        // Held awake for the duration. The send is durable now, so losing
        // the allowance merely postpones it to the next trigger rather than
        // destroying it — but finishing an upload already in progress is
        // still far better than starting it again later.
        // What had already landed before this pass — the system's uploader
        // brought these back while the app was away, so their previews are
        // still owed here. Anything uploaded BELOW keeps the send path's
        // own best-effort-once rule, whose second chance is the poster
        // repair pass (issue #54).
        let landedElsewhere = Set(
            pendingMediaItems(for: localID)
                .filter { $0.attachmentID != nil && !$0.previewUploaded }
                .map(\.itemID))

        // One uploader per item: bytes the system is already carrying are
        // not uploaded again here — two copies of one video cost somebody
        // their data allowance and leave the server holding an unclaimed
        // one until the sweep (docs/protocol.md, "Sending on an unreliable
        // network").
        #if os(iOS)
        let handedOver = await BackgroundUploads.shared.inFlightItemIDs()
        #else
        let handedOver: Set<String> = []
        #endif
        await UploadLifeline.withLifeline {
            for item in self.pendingMediaItems(for: localID) where item.attachmentID == nil {
                if handedOver.contains(item.itemID) { continue }
                guard await self.upload(item: item, localID: localID) else { return }
            }
        }

        // A preview still owed for bytes that landed somewhere else — the
        // system's uploader, or an attempt whose PUT failed. The poster is
        // the one picture with no second source of pixels, so it is not
        // left to the repair pass alone (issue #54).
        for item in pendingMediaItems(for: localID)
        where landedElsewhere.contains(item.itemID) && item.previewFileName != nil {
            guard let attachmentID = item.attachmentID, !item.previewUploaded else { continue }
            let jpeg = item.previewFileName.flatMap(PendingMediaStaging.url(for:))
                .flatMap { try? Data(contentsOf: $0) }
            guard jpeg != nil else { continue }
            await sendPreview(for: item, attachmentID: attachmentID, jpeg: jpeg)
        }

        // Everything landed? Write the set onto the row and hand it to the
        // ordinary delivery path, which from here cannot tell this message
        // from a text one.
        let items = pendingMediaItems(for: localID)
        guard let row = fetchMessage(localID: localID), row.state != .sent else { return }
        guard items.allSatisfy({ $0.attachmentID != nil }) else { return }
        row.applyAttachmentList(items.compactMap(\.uploadedDTO))
        row.pendingAttachmentCount = 0
        saveContext()

        // Hand over to the ordinary delivery leg IN THIS TASK. The two
        // guards are released first because `deliver` takes the same
        // `deliveriesInFlight` and would refuse itself; doing it here
        // rather than from a second Task keeps one send one unit of work,
        // which is what makes it observable from a test and what stops a
        // relaunch racing its own resume.
        mediaUploadsInFlight.remove(chatID)
        deliveriesInFlight.remove(localID)
        await deliver(localID: localID)
    }

    /// One item's bytes, its preview and its bookkeeping. Answers whether
    /// the caller should carry on with the rest of the set.
    /// The family an upload for a message in `chatID` is for
    /// (`POST /attachments?family_id=`, docs/protocol.md "Several
    /// families"): the family on screen when the chat is listed there, else
    /// the first family that lists it — a message may only claim an
    /// attachment uploaded for a family in its chat's `family_ids`. Nil (no
    /// parameter, the home family) on a server that predates several
    /// families, and when no family is known at all.
    func uploadFamily(forChat chatID: Int64) -> Int64? {
        let chatFamilies = fetchChat(chatID)?.familyIDs ?? []
        guard let family = FamilyRules.uploadFamily(
            chatFamilyIDs: chatFamilies, current: session?.currentFamilyID)
        else { return nil }
        return pathFamily(family)
    }

    private func upload(item: PendingMediaItemEntity, localID: String) async -> Bool {
        let attachment: AttachmentDTO
        let family = uploadFamily(forChat: item.chatID)
        do {
            if item.kind == AttachmentDTO.Kind.location {
                attachment = try await api.uploadLocation(
                    latitude: item.latitude ?? 0,
                    longitude: item.longitude ?? 0,
                    accuracyM: item.accuracyM,
                    name: item.name,
                    family: family)
            } else {
                guard let fileName = item.fileName,
                      let fileURL = PendingMediaStaging.url(for: fileName)
                else {
                    // The bytes are gone and nothing can bring them back:
                    // an evicted staging directory, or a store restored
                    // without its files. Better a red bubble that says so
                    // than a queue that retries nothing forever.
                    AppLog.sync.error("Staged bytes missing for a queued attachment")
                    recordSendFailure(localID: localID, error: APIError.conflict(
                        code: "invalid_attachment", message: nil))
                    return false
                }
                attachment = try await api.uploadAttachment(
                    fileURL: fileURL,
                    mime: item.mime,
                    kind: item.kind,
                    width: item.width,
                    height: item.height,
                    durationMS: item.durationMS,
                    name: item.name,
                    waveform: item.waveform,
                    family: family)
            }
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
            return false
        } catch {
            // The ERROR only for a location, never `String(describing:)`:
            // its coordinates ride in the upload's query string, and a
            // URLError carries the failing URL in its userInfo — so
            // describing it writes a family member's position into the
            // unified log, where any profile-enabled Mac can read it.
            let described = item.kind == AttachmentDTO.Kind.location
                ? Self.reason(error) : String(describing: error)
            AppLog.sync.error("Attachment upload failed: \(described, privacy: .public)")
            item.uploadAttempts += 1
            recordSendFailure(localID: localID, error: error)
            return false
        }

        // Seed the cache with what this device already holds, so its own
        // bubble draws from those bytes instead of fetching back what it
        // just produced.
        let previewJPEG = item.previewFileName.flatMap(PendingMediaStaging.url(for:))
            .flatMap { try? Data(contentsOf: $0) }
        if let previewJPEG {
            attachmentStore?.seed(previewJPEG, id: attachment.id, preview: true)
        }
        if item.kind == "photo", let fileName = item.fileName,
           let url = PendingMediaStaging.url(for: fileName),
           let full = try? Data(contentsOf: url) {
            attachmentStore?.seed(full, id: attachment.id, preview: false)
        }
        if item.animation, let fileName = item.fileName,
           let url = PendingMediaStaging.url(for: fileName) {
            attachmentStore?.seedAnimation(copying: url, id: attachment.id)
        }

        // The id and the count move in ONE save. Writing the count without
        // the id — or before it — leaves a row that will be delivered with
        // an attachment missing: the set arrives short and looks complete.
        item.attachmentID = attachment.id
        fetchMessage(localID: localID)?.pendingAttachmentCount -= 1
        saveContext()

        await sendPreview(for: item, attachmentID: attachment.id, jpeg: previewJPEG)
        return true
    }

    /// The poster or thumbnail that rides with an item whose bytes have
    /// landed — from either uploader.
    ///
    /// Split out of `upload(item:)` because the bytes and the preview no
    /// longer always go up together: the system's uploader carries the
    /// bytes alone (`BackgroundUploads`), so the resume leg has to be able
    /// to finish the preview for an item it never uploaded itself.
    /// Idempotent through `previewUploaded`.
    private func sendPreview(
        for item: PendingMediaItemEntity, attachmentID: Int64, jpeg: Data?
    ) async {
        var hasPreview = false
        if let jpeg {
            // Best-effort: a bubble with no preview fetches the full image,
            // which is worse but not broken. The RESULT is what the row
            // records — claiming a preview that failed would leave the
            // bubble waiting for bytes that are not there.
            do {
                try await api.uploadPreview(attachmentID: attachmentID, jpeg: jpeg)
                hasPreview = true
            } catch {
                AppLog.sync.error("Preview upload failed: \(String(describing: error), privacy: .public)")
            }
        } else if item.kind == "video" {
            // Distinguishable on purpose from the line above: a video that
            // never HAD a poster and one whose poster upload failed need
            // different fixes.
            AppLog.sync.error("Video \(attachmentID, privacy: .public) sent with no poster frame")
        }
        if item.kind == "video" {
            // Best-effort ONCE was the bug (issue #54): a poster is the only
            // image with no second source of pixels, so a lost one is a grey
            // tile for every recipient, forever.
            attachmentStore?.notePosterUpload(id: attachmentID, landed: hasPreview)
        }
        item.previewUploaded = hasPreview
        saveContext()
    }

    // MARK: - Uploads the app is not around for

    /// Hand every upload still owed to the system, so a send survives
    /// somebody leaving the app (docs/protocol.md, "Sending on an
    /// unreliable network"; `BackgroundUploads` for why it is only the
    /// bytes). iOS only — a Mac app is not suspended for being in the
    /// background, and its in-process leg is already the right answer.
    func handOverPendingUploads() async {
        #if os(iOS)
        let descriptor = FetchDescriptor<PendingMediaItemEntity>(
            predicate: #Predicate { $0.attachmentID == nil },
            sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.position)])
        guard let items = try? modelContext.fetch(descriptor), !items.isEmpty else { return }
        // Read off the store on this actor, then build the requests on
        // the API client's: a `PendingMediaItemEntity` is a model object
        // and does not leave the main actor.
        struct Owed {
            let itemID: String
            let fileURL: URL
            let mime: String
            let kind: String
            let width: Int?
            let height: Int?
            let durationMS: Int?
            let name: String?
            let waveform: String?
            let family: Int64?
        }
        let owed: [Owed] = items.compactMap { item in
            // A location has no bytes to upload and a missing file has none
            // left; both are the in-process leg's business.
            guard item.kind != AttachmentDTO.Kind.location,
                  let fileName = item.fileName,
                  let fileURL = PendingMediaStaging.url(for: fileName),
                  FileManager.default.fileExists(atPath: fileURL.path)
            else { return nil }
            return Owed(
                itemID: item.itemID, fileURL: fileURL, mime: item.mime, kind: item.kind,
                width: item.width, height: item.height, durationMS: item.durationMS,
                name: item.name, waveform: item.waveform,
                family: uploadFamily(forChat: item.chatID))
        }
        var handovers: [BackgroundUploads.Handover] = []
        for item in owed {
            guard let request = try? await api.attachmentUploadRequest(
                mime: item.mime,
                kind: item.kind,
                width: item.width,
                height: item.height,
                durationMS: item.durationMS,
                name: item.name,
                waveform: item.waveform,
                family: item.family)
            else { continue }
            handovers.append(BackgroundUploads.Handover(
                itemID: item.itemID, request: request, fileURL: item.fileURL))
        }
        await BackgroundUploads.shared.hand(over: handovers)
        #endif
    }

    /// Write down an upload the system finished while the app was away.
    ///
    /// The same two fields `upload(item:)` writes in one save, and for the
    /// same reason: a count decremented without the id is a row that will
    /// be delivered with an attachment missing. The preview and the message
    /// itself are left to the ordinary leg, which the caller kicks.
    func recordBackgroundUpload(itemID: String, attachment: AttachmentDTO) {
        let descriptor = FetchDescriptor<PendingMediaItemEntity>(
            predicate: #Predicate { $0.itemID == itemID })
        guard let item = (try? modelContext.fetch(descriptor))?.first,
              item.attachmentID == nil
        else { return }
        item.attachmentID = attachment.id
        fetchMessage(localID: item.messageLocalID)?.pendingAttachmentCount -= 1
        saveContext()
        // What this device already holds, so its own bubble draws from
        // those bytes rather than fetching back what it just sent.
        if let previewJPEG = item.previewFileName.flatMap(PendingMediaStaging.url(for:))
            .flatMap({ try? Data(contentsOf: $0) }) {
            attachmentStore?.seed(previewJPEG, id: attachment.id, preview: true)
            // A marker, in case nothing else gets the chance: the resume
            // leg normally PUTs this poster within the second, but a
            // process that is killed again before it runs would otherwise
            // leave a video with no poster for everybody else, forever
            // (issue #54). `repairPosters()` clears it on success.
            if item.kind == AttachmentDTO.Kind.video {
                attachmentStore?.notePosterUpload(id: attachment.id, landed: false)
            }
        }
        AppLog.sync.info("A background upload landed for a queued send")
    }

    /// The unfinished attachments of one send, in the sender's order.
    func pendingMediaItems(for localID: String) -> [PendingMediaItemEntity] {
        let descriptor = FetchDescriptor<PendingMediaItemEntity>(
            predicate: #Predicate { $0.messageLocalID == localID },
            sortBy: [SortDescriptor(\.position)])
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Drop a finished send's item rows and the bytes they own.
    func clearPendingMedia(for localID: String) {
        let items = pendingMediaItems(for: localID)
        guard !items.isEmpty else { return }
        let ids = items.map(\.itemID)
        for item in items { modelContext.delete(item) }
        saveContext()
        // Rows first, files second: a crash in between leaves directories
        // nothing names, which the orphan sweep collects. The other order
        // leaves rows naming files that are gone, which is a send that can
        // never finish.
        for id in ids { PendingMediaStaging.remove(itemID: id) }
    }

    /// A local URL for a file attachment, downloading it if this device
    /// does not have it yet.
    ///
    /// The file is written under its REAL NAME inside a per-attachment
    /// directory, because the name is what Quick Look puts in its title
    /// bar and what Share hands to the next app — a cache keyed
    /// "34.bin" would send "34.bin" to the recipient. The directory is
    /// what keeps two files called `Invoice.pdf` apart.
    ///
    /// Returns nil when the bytes could not be fetched; the caller says so.
    ///
    /// `named` is the name a save or a share hands the file over under
    /// (#138: `AttachmentSaving.fileName`, "Photo 2026-12-15 08.00.12.jpg"),
    /// because the document picker and the share sheet both take the name
    /// from the URL. It is a second link to the same bytes in the same
    /// per-attachment directory, so the cache keeps ONE copy and
    /// `cachedFileURL` stays the one shape a drag-out checks.
    func localFileURL(for attachment: AttachmentDTO, named: String? = nil) async -> URL? {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let destination = Self.cachedFileURL(for: attachment, in: caches)
        let directory = destination.deletingLastPathComponent()

        if !FileManager.default.fileExists(atPath: destination.path) {
            guard let data = try? await api.attachmentData(id: attachment.id, preview: false) ?? nil
            else {
                // A 404 (gone, or not ours) and a transport failure look the
                // same to the caller: it says "couldn't download" either way.
                return nil
            }
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
            } catch {
                AppLog.sync.info("Caching attachment failed: \(String(describing: error))")
                return nil
            }
        }
        guard let named else { return destination }
        return Self.linkedCopy(of: destination, named: named)
    }

    /// `file` under another name beside it: a hard link, so no second copy
    /// of a 100 MB video, and a plain copy where a link is refused. Falls
    /// back to the file itself — saved under its cache name is still saved.
    nonisolated static func linkedCopy(of file: URL, named name: String) -> URL {
        let target = file.deletingLastPathComponent().appendingPathComponent(safeFileName(name))
        guard target.lastPathComponent != file.lastPathComponent else { return file }
        let manager = FileManager.default
        if manager.fileExists(atPath: target.path) { return target }
        do {
            try manager.linkItem(at: file, to: target)
            return target
        } catch {
            do {
                try manager.copyItem(at: file, to: target)
                return target
            } catch {
                AppLog.sync.info("Naming a saved attachment failed: \(String(describing: error))")
                return file
            }
        }
    }

    /// What an attachment's bytes are called once they are on disk — and
    /// therefore what Quick Look titles its window, what Share hands the
    /// next app, and (issue #47) what a drag out drops in the Finder.
    ///
    /// Split out of `localFileURL` so there is exactly ONE spelling of it.
    /// `DraggedAttachment` has to know the name of a file it has not
    /// downloaded yet, and a second spelling is precisely how a dragged
    /// photo arrives called something Save… would never have called it.
    nonisolated static func cachedFileName(for attachment: AttachmentDTO) -> String {
        safeFileName(attachment.name ?? fallbackName(for: attachment))
    }

    /// Where those bytes live under a caches directory.
    ///
    /// Split out for the same reason and one more: `DraggedAttachment`
    /// CHECKS the URL it is about to promise against this shape, because
    /// `AttachmentStore`'s `<id>.jpg` — which is a 600px preview under a
    /// `.jpg` extension whatever the real type — is otherwise an easy and
    /// completely silent substitution. The per-attachment id directory is
    /// what that flat cache has no equivalent of.
    nonisolated static func cachedFileURL(for attachment: AttachmentDTO, in caches: URL) -> URL {
        caches
            .appendingPathComponent("files", isDirectory: true)
            .appendingPathComponent(String(attachment.id), isDirectory: true)
            .appendingPathComponent(cachedFileName(for: attachment))
    }

    /// What to call a photo, a video or a voice message, which carry no
    /// name of their own.
    ///
    /// The EXTENSION is the part that matters: Photos refuses a video
    /// whose file does not look like one, and a share sheet decides what
    /// it can offer from it. A voice message saved to Files or the Finder
    /// is a sound file, named as one (#79) — not "photo-77.jpg" with sound
    /// inside. Mirrors Android's `AttachmentDto.fallbackFileName`.
    ///
    /// The extension table is `AttachmentSaving.fileExtension`, the one the
    /// saved name uses too, so the two can never disagree (#138: WebP fell
    /// through to `.jpg` here).
    nonisolated static func fallbackName(for attachment: AttachmentDTO) -> String {
        let ext = AttachmentSaving.fileExtension(for: attachment)
        let stem = attachment.isVideo ? "video" : attachment.isAudio ? "voice" : "photo"
        return "\(stem)-\(attachment.id).\(ext)"
    }

    /// A filename safe to create on this device. The server sanitises what
    /// goes in its header; this is about the local filesystem — a name
    /// with a slash in it would silently become a path.
    nonisolated static func safeFileName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Leading dots hide the file from every picker it is handed to —
        // all of them, so "..\u{2009}/x" style names cannot leave one behind.
        let visible = String(cleaned.drop(while: { $0 == "." }))
        return visible.isEmpty ? "file" : String(visible.prefix(255))
    }

    /// What the chat list shows on its second line.
    ///
    /// A photo is normally sent with no caption, and an empty string is not
    /// nil — so the row rendered blank rather than falling back to "No
    /// messages yet". What arrived is the useful thing to say.
    ///
    /// The single-attachment spelling, kept for the callers (and tests)
    /// that hold one attachment or none. The array version below is the
    /// real rule.
    nonisolated static func preview(
        body: String,
        attachment: AttachmentDTO?,
        call: CallDTO? = nil,
        isMine: Bool = false
    ) -> String {
        preview(
            body: body, attachments: attachment.map { [$0] } ?? [],
            call: call, isMine: isMine)
    }

    /// The plural rule, mirroring the server's push summaries
    /// (docs/protocol.md, "Push notifications"): a caption always wins;
    /// ONE attachment says what it is by name or kind; several of one
    /// kind become a count ("3 Photos" — names give way to the count);
    /// a mixed set is "N attachments".
    nonisolated static func preview(
        body: String,
        attachments: [AttachmentDTO],
        call: CallDTO? = nil,
        isMine: Bool = false
    ) -> String {
        // A call record's body is an English placeholder for clients that
        // predate calls; this one knows the object and never shows it.
        if let call { return CallRecordText.label(call, isMine: isMine) }
        if !body.isEmpty { return body }
        guard let attachment = attachments.first else { return body }
        if attachments.count > 1 {
            let kinds = Set(attachments.map(\.kind))
            guard kinds.count == 1 else {
                return String(localized: "\(attachments.count) attachments")
            }
            switch attachment.kind {
            case AttachmentDTO.Kind.photo:
                return String(localized: "\(attachments.count) Photos")
            case AttachmentDTO.Kind.video:
                return String(localized: "\(attachments.count) Videos")
            case AttachmentDTO.Kind.audio:
                return String(localized: "\(attachments.count) Audio")
            case AttachmentDTO.Kind.file:
                return String(localized: "\(attachments.count) Files")
            default:
                // A location is always alone (the server refuses it in
                // company), so this is a future kind — the honest word.
                return String(localized: "\(attachments.count) attachments")
            }
        }
        // A sticker says so, where a photo's row says "Photo" — the same
        // word the server puts in the push (docs/protocol.md, "Sending
        // one"). Before the video arm only for reading order: a sticker is
        // always a photo.
        if attachment.sticker { return String(localized: "Sticker") }
        // A video message says so, BEFORE the plain video's word — the
        // same word the server puts in its push (#79, S5.7). Only here,
        // past the plural arm and the caption: S5.1's test is one
        // attachment and no body, and both are already settled.
        if attachment.isVideo, attachment.isRound { return String(localized: "Video message") }
        // An animation says "GIF" where a video says "Video" — the word
        // every messenger uses, and the server's in its push (#96).
        if attachment.isAnimation { return String(localized: "GIF") }
        if attachment.isVideo { return String(localized: "Video") }
        if attachment.isAudio {
            return attachment.name.flatMap { $0.isEmpty ? nil : $0 }
                ?? String(localized: "Audio")
        }
        // A location's label, or the word — never its coordinates. A chat
        // list is one line, and a row of digits says nothing about where.
        if attachment.isLocation {
            return attachment.name.flatMap { $0.isEmpty ? nil : $0 }
                ?? String(localized: "Location")
        }
        if attachment.isFile {
            return attachment.name.flatMap { $0.isEmpty ? nil : $0 }
                ?? String(localized: "File")
        }
        return String(localized: "Photo")
    }

    /// Edit a message's body. Author-only server-side; the UI hides the
    /// action for anyone else, and this is the ack path for the author's
    /// own device — the other members hear it as `message_edited`.
    ///
    /// Deliberately NOT optimistic: an edit that the server refuses (too
    /// long, not the author, message gone) would otherwise leave the
    /// wrong text on screen with nothing to reconcile it, and unlike a
    /// send there is no pending row to mark failed.
    ///
    /// Returns nil once the server has taken the edit, and otherwise why it
    /// didn't, for the composer to say: a refusal nobody hears leaves
    /// "Editing message" up while Save does nothing, however often it is
    /// tapped (#211).
    func edit(messageServerID: Int64, in chatID: Int64, body: String) async -> EditRefusal? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .other }
        do {
            let dto = try await api.editMessage(chatID: chatID, messageID: messageServerID, body: trimmed)
            // The ROW only. `upsert` applies `edit_seq` under the
            // per-message guard; the CHAT-WIDE cursor deliberately does not
            // move, which is the rule `vote`, `closePoll` and
            // `toggleReaction` already follow and the one protocol.md sets
            // out under "Best-effort delivery": only a live frame and a
            // catch-up page may advance a chat cursor, never the HTTP reply
            // to this client's own change.
            //
            // It used to move here, and that is a lost edit rather than a
            // tidiness point. REST goes on working while the socket is
            // down, which is exactly when the frames carrying LOWER seqs
            // were missed: my edit answered with `edit_seq` 100 pushed this
            // cursor past somebody else's 99, the next resync's
            // `max_edit_seq > cursor` test then asked for nothing, and
            // their rewrite never arrived — until that message happened to
            // be edited again. One redundant catch-up page is the cheaper
            // mistake.
            _ = upsert(dto, bumpUnread: false)
            saveContext()
            return nil
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
            return .other
        } catch {
            AppLog.sync.info("Edit failed for \(messageServerID, privacy: .public): \(String(describing: error))")
            return EditRefusal(error)
        }
    }

    /// Insert the pending row only (split from `send` so tests can drive
    /// `deliver` deterministically).
    func enqueue(
        body: String,
        in chatID: Int64,
        replyTo: ReplyToDTO? = nil,
        allowEmpty: Bool = false,
        /// The options that make this message a poll. The row gets a
        /// provisional poll built from them — negative ids, no votes,
        /// `pollSeq: 0` — so the bubble draws as a poll immediately and
        /// the ack's real one still passes the guard. See `sendPoll`.
        pollOptions: [String]? = nil,
        /// The members the body names, resolved by the composer (protocol.md,
        /// "Mentioning a member"). Held on the row so a retry re-sends them.
        mentions: [MentionDTO]? = nil
    ) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        // A photo needs no caption (docs/protocol.md) — but only an
        // attachment may waive the non-empty rule.
        guard !trimmed.isEmpty || allowEmpty else { return nil }
        let uuid = UUID().uuidString.lowercased()
        let now = Date()
        let provisionalPoll = pollOptions.map { options in
            PollSnapshot(
                pollSeq: 0,
                closed: false,
                options: options.enumerated().map { index, text in
                    PollOptionSnapshot(id: -Int64(index + 1), text: text)
                })
        }
        let entity = MessageEntity(
            localID: "c:\(uuid)",
            serverID: nil,
            clientMsgID: uuid,
            chatID: chatID,
            senderID: currentUserID,
            body: trimmed,
            createdAt: now,
            status: .pending,
            pollJSON: provisionalPoll.flatMap(Self.pollJSON),
            // Held on the pending row so the bubble shows its quote the
            // instant it appears, not once the server answers.
            replyToMessageID: replyTo?.messageID,
            replySenderID: replyTo?.senderID,
            replyExcerpt: replyTo?.excerpt,
            // The chain, derived from the quoted row this client holds so
            // the thread surface shows the reply the instant it is sent;
            // the ack's copy overwrites it with the server's own answer.
            threadRootID: replyTo.flatMap { quote in
                fetchMessage(serverID: quote.messageID).map { $0.threadRootID ?? quote.messageID }
            },
            mentions: mentions)
        modelContext.insert(entity)
        if let chat = fetchChat(chatID) {
            chat.lastMessagePreview = trimmed
            chat.lastMessageDate = now
            chat.lastMessageSenderID = currentUserID
        }
        saveContext()
        return entity.localID
    }

    /// Deliver one pending row: socket send → ack race → REST fallback →
    /// failed. Safe to call again for the same row (idempotent server-side
    /// and guarded by `deliveriesInFlight` client-side).
    func deliver(localID: String) async {
        guard !deliveriesInFlight.contains(localID) else { return }
        deliveriesInFlight.insert(localID)
        defer { deliveriesInFlight.remove(localID) }

        guard let row = fetchMessage(localID: localID),
              row.state != .sent,
              let clientMsgID = row.clientMsgID else { return }
        // THE ONE THAT DESTROYS DATA. A media row whose uploads have not
        // finished has no attachment list yet, so this would POST with no
        // `attachment_ids` at all — and for a photo WITH a caption the
        // server accepts a perfectly good text-only message. The bubble
        // goes green, the pictures are gone, and nothing says so. Four
        // paths reach this function, so the guard lives here rather than
        // at the call sites.
        //
        // It simply RETURNS: this function is already holding
        // `deliveriesInFlight` for this row, so calling the upload leg from
        // here would be refused by its own guard and silently do nothing.
        // The outbox is what routes a media row to the upload leg, and it
        // will come back round.
        guard row.pendingAttachmentCount == 0 else { return }
        let chatID = row.chatID
        let body = row.body
        let replyToMessageID = row.replyToMessageID
        // Off the row for the same reason as the poll options below: a
        // retry must still name whom the sender named.
        let mentions = row.mentionList.isEmpty ? nil : row.mentionList
        // The whole set's ids, in the sender's order — the array spelling
        // is the only one this client sends (`attachment_ids`).
        let ids = row.attachmentList.map(\.id)
        let attachmentIDs = ids.isEmpty ? nil : ids
        // Read off the row rather than passed in, so a retry — a sweep, a
        // tap on a failed bubble, a relaunch — still carries the options a
        // poll cannot be created without.
        let pollOptions = pendingPollOptions(of: row)
        // A sticker is exactly one attachment carrying the flag, and the
        // flag is read off the ROW for the reason everything above is: a
        // retry — a sweep, a relaunch, a tap on a failed bubble — must
        // still say `sticker: true`, or the same bytes arrive as a
        // photograph in a bubble (docs/protocol.md, "Sending one").
        let stickerID: Int64? = {
            let list = row.attachmentList
            guard list.count == 1, let only = list.first, only.sticker else { return nil }
            return only.id
        }()
        // A video message, read off the row for the same reason (#79): a
        // retry must still say `round: true`, or the clip arrives as a
        // square video. One video and nothing else — the server's own test.
        let roundID: Int64? = {
            let list = row.attachmentList
            guard stickerID == nil, list.count == 1, let only = list.first,
                  only.isRound, only.isVideo
            else { return nil }
            return only.id
        }()
        // An animation, read off the row for the same reason (#96): a retry
        // must still say `animation: true`, or the clip arrives as an
        // ordinary video. One video carrying the flag — the server's test.
        let animationID: Int64? = {
            let list = row.attachmentList
            guard stickerID == nil, roundID == nil, list.count == 1, let only = list.first,
                  only.isAnimation
            else { return nil }
            return only.id
        }()
        row.state = .pending
        saveContext()

        // Leg 1: the socket, if it is up. A thrown notConnected skips the
        // ack race entirely and goes straight to REST.
        do {
            if let stickerID {
                try await socket.send(.sendSticker(
                    chatID: chatID,
                    clientMsgID: clientMsgID,
                    replyToMessageID: replyToMessageID,
                    attachmentID: stickerID))
            } else if let roundID {
                try await socket.send(.sendRound(
                    chatID: chatID,
                    clientMsgID: clientMsgID,
                    replyToMessageID: replyToMessageID,
                    attachmentID: roundID))
            } else if let animationID {
                try await socket.send(.sendAnimation(
                    chatID: chatID,
                    clientMsgID: clientMsgID,
                    body: body,
                    replyToMessageID: replyToMessageID,
                    attachmentID: animationID,
                    mentions: mentions))
            } else {
                try await socket.send(.send(
                    chatID: chatID,
                    clientMsgID: clientMsgID,
                    body: body,
                    replyToMessageID: replyToMessageID,
                    attachmentIDs: attachmentIDs,
                    pollOptions: pollOptions,
                    mentions: mentions))
            }
            if await waitForAck(clientMsgID: clientMsgID, timeout: ackTimeout) { return }
        } catch {
            // fall through to REST
        }

        // A racing echo/resync may have confirmed the row meanwhile.
        if let current = fetchMessage(localID: localID), current.state == .sent { return }

        // Leg 2: REST with the SAME client_msg_id — the server dedups, so
        // this can never create a duplicate no matter what leg 1 did.
        do {
            let dto = try await api.sendMessage(
                chatID: chatID,
                clientMsgID: clientMsgID,
                body: body,
                replyToMessageID: replyToMessageID,
                attachmentIDs: attachmentIDs,
                pollOptions: pollOptions,
                mentions: mentions,
                sticker: stickerID != nil,
                round: roundID != nil,
                animation: animationID != nil)
            _ = upsert(dto, bumpUnread: false, live: true)
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
        } catch {
            recordSendFailure(localID: localID, error: error)
        }
    }

    /// What a failed delivery does to the row — the whole of the
    /// transient/terminal rule (docs/protocol.md, "Sending on an
    /// unreliable network").
    ///
    /// A transient failure says nothing about the request: the message may
    /// well be in the family chat already. Turning the bubble red there is
    /// this app's oldest network bug — the row left PENDING is retried by
    /// the sweep and by every connect, the row left FAILED is retried by
    /// nobody until a person notices it and taps, which on the chat list
    /// looks exactly like a message that was sent.
    /// Codes that mean the server READ the send and refused it. Every
    /// other answer leaves the outcome unknown, and an unknown outcome is
    /// never a red bubble (docs/protocol.md, "Error shape").
    nonisolated static let terminalSendCodes: Set<String> = [
        "validation", "message_empty", "message_too_long", "not_chat_member",
        "chat_not_found", "blocked", "invalid_poll", "invalid_attachment",
        "attachment_not_found", "attachment_already_used",
        // Nobody agreed that this member's words may go to the model
        // (protocol.md, "Consenting to the assistant"). Terminal like
        // `blocked` is: the server read it and refused, and retrying
        // changes nothing until the person answers the question. The
        // composer asks before it ever gets here — this is the backstop
        // for the paths that did not, and for a consent withdrawn from
        // another device while a send was in the outbox.
        "assistant_consent_required",
    ]

    private func recordSendFailure(localID: String, error: Error) {
        guard let row = fetchMessage(localID: localID), row.state != .sent else { return }
        // An upload this device made and the server's unclaimed sweep took
        // (docs/protocol.md, "Sending on an unreliable network"). It is
        // ordinary on a send that sat in the outbox past the grace, and it
        // means "upload the bytes again", not "give up" — which is exactly
        // what `attachment_not_found` cannot say. Only possible because the
        // bytes are staged durably; without them there is nothing to send
        // and the refusal stands.
        if case APIError.notFound(let code) = error, code == "attachment_expired" {
            let items = pendingMediaItems(for: localID)
            let recoverable = !items.isEmpty && items.allSatisfy { item in
                item.kind == AttachmentDTO.Kind.location
                    || item.fileName.flatMap(PendingMediaStaging.url(for:)) != nil
            }
            if recoverable {
                AppLog.sync.info("Uploads expired for \(localID, privacy: .public); sending the bytes again")
                for item in items {
                    item.attachmentID = nil
                    item.previewUploaded = false
                }
                row.clearAttachments()
                row.pendingAttachmentCount = items.count
                row.state = .pending
                row.nextAttemptAt = Date()
                saveContext()
                scheduleOutboxWake()
                return
            }
        }
        let apiError = error as? APIError
        let transient = apiError?.isTransient ?? (error is CancellationError ? true : false)
        row.sendAttempts += 1
        if transient && row.sendAttempts < maxSendAttempts {
            var backoff = sendBackoff
            backoff.advance(to: row.sendAttempts)
            // The server's own Retry-After wins when it sent one: it knows
            // how long its bucket needs, and guessing shorter just spends
            // the next attempt on another 429.
            let delay = max(backoff.nextDelay(), apiError?.retryAfter ?? 0)
            row.state = .pending
            row.nextAttemptAt = Date().addingTimeInterval(delay)
            AppLog.sync.info(
                "Send \(localID, privacy: .public) failed transiently (attempt \(row.sendAttempts, privacy: .public)); retrying in \(Int(delay), privacy: .public)s")
            saveContext()
            scheduleOutboxWake()
        } else {
            row.state = .failed
            row.nextAttemptAt = nil
            AppLog.sync.info(
                "Send failed for \(localID, privacy: .public) after \(row.sendAttempts, privacy: .public) attempt(s): \(String(describing: error))")
            // A refusal the red bubble cannot explain on its own: the
            // family's storage, not this message, is what stops it — and
            // trying again changes nothing until there is room
            // (docs/protocol.md, "Paid families"). Said once, by the chat
            // list, over whatever is on screen.
            if case APIError.forbidden(let code) = error, code == "storage_allowance_used" {
                sendRefusalNotice = PaidFamilies.storageAllowanceUsed
            }
            saveContext()
        }
    }

    /// A sentence about a send the server refused for a reason the failed
    /// bubble cannot say — today only a paid family's used storage
    /// (`storage_allowance_used`). The chat list shows it as an alert and
    /// clears it.
    var sendRefusalNotice: String?

    /// Re-fetch locations this device stored without their coordinates.
    ///
    /// **Catch-up only ever ADDS.** `after_id` asks for messages newer than
    /// the newest one held, so a message already in the cache is never read
    /// again — which means a row written by a build that dropped the
    /// coordinates stays broken FOREVER, on a device that has otherwise
    /// been fixed. A location has no bytes to fall back on, so such a row
    /// is a bubble with nothing in it at all.
    ///
    /// `before_id = serverID + 1, limit = 1` asks for exactly that one
    /// message through an endpoint that already exists, and `upsert` puts
    /// it back through the same path a live delivery takes. Bounded: at
    /// most `repairBatch` of them per resync, so a cache full of them
    /// cannot turn a reconnect into a storm of requests.
    private func repairLocationsMissingCoordinates() async {
        let kind = AttachmentDTO.Kind.location
        var descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { row in
                row.attachmentKind == kind && row.attachmentLatitude == nil && row.serverID != nil
            })
        descriptor.fetchLimit = Self.repairBatch
        guard let broken = try? modelContext.fetch(descriptor), !broken.isEmpty else { return }
        AppLog.sync.info("Repairing \(broken.count, privacy: .public) location(s) with no coordinates")
        for row in broken {
            guard let serverID = row.serverID else { continue }
            guard
                let page = try? await api.messages(
                    chatID: row.chatID, beforeID: serverID + 1, limit: 1),
                let dto = page.first(where: { $0.id == serverID })
            else { continue }
            upsert(dto, bumpUnread: false)
        }
    }

    /// Most broken locations repaired per resync — see the note above.
    private static let repairBatch = 25

    /// Read again, once, the stored messages that may be VIDEO MESSAGES but
    /// were cached by a build that did not know the flag (#79, S5.8).
    ///
    /// A build before #79 wrote a received circle back as a plain video:
    /// its encoder knew no `round`. Upgraded, this build would draw that
    /// message square for good, because the catch-up only ever ADDS — the
    /// person who tested a circle on an old phone, upgraded and looked
    /// again would see the same square. So every row such a build wrote
    /// (`attachmentsKnowRound` false) that could be a circle — one video,
    /// no body, on the server — is read once more through the location
    /// repair's `before_id = id + 1, limit = 1` and put back through
    /// `upsert`, which rewrites its set and marks it known. Newest first,
    /// at most `repairBatch` per resync; a message the server no longer
    /// has, or one that is not a single video after all, is marked known
    /// so it is never asked for again.
    ///
    /// One failed read is about ONE message, and the pass goes on past it,
    /// as the location repair does: a refusal (403 for a chat this device
    /// still caches but may no longer read, 404 for a message the server has
    /// lost) is settled like a message that is gone, and a 5xx is left for
    /// the next resync. Ending on either used to block every older
    /// candidate for good — the pass goes newest first, so the same
    /// unreadable message was asked FIRST on every resync. Only a failure
    /// that says nothing about the one message ends the pass (no network,
    /// a lost session, a server asking us to slow down): the rest wait for
    /// the next resync.
    func repairUnknownRoundFlags() async {
        let video = AttachmentDTO.Kind.video
        var descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { row in
                !row.attachmentsKnowRound && row.attachmentKind == video && row.body == ""
                    && row.serverID != nil
            },
            sortBy: [SortDescriptor(\.serverID, order: .reverse)])
        descriptor.fetchLimit = Self.repairBatch
        guard let unknown = try? modelContext.fetch(descriptor), !unknown.isEmpty else { return }
        AppLog.sync.info("Reading \(unknown.count, privacy: .public) cached video(s) again for the video-message flag")
        rows: for row in unknown {
            guard let serverID = row.serverID, row.attachmentList.count == 1 else {
                row.attachmentsKnowRound = true
                continue
            }
            let page: [MessageDTO]
            do {
                page = try await api.messages(chatID: row.chatID, beforeID: serverID + 1, limit: 1)
            } catch {
                switch Self.roundRepairOutcome(of: error) {
                case .settled:
                    row.attachmentsKnowRound = true
                    continue rows
                case .askAgainLater:
                    continue rows
                case .endPass:
                    break rows
                }
            }
            if let dto = page.first(where: { $0.id == serverID }), !dto.attachmentList.isEmpty {
                // No cursor moves on this one copy: the row may lie outside
                // the contiguous window (a thread read put it there), and a
                // cursor dragged to it would skip the gap for good.
                upsert(dto, bumpUnread: false, movesCursors: false)
            }
            row.attachmentsKnowRound = true
        }
        saveContext()
    }

    /// What one failed read means to `repairUnknownRoundFlags`.
    nonisolated enum RoundRepairOutcome: Equatable {
        /// The server read the request and refused it — asking again would
        /// only be refused again. Marked known, never asked again.
        case settled
        /// No answer about this message (a 5xx): asked again next resync,
        /// and the pass goes on to the others.
        case askAgainLater
        /// Nothing about this message at all — the network, the session or
        /// the server's patience: every other read would fail the same way.
        case endPass
    }

    nonisolated static func roundRepairOutcome(of error: any Error) -> RoundRepairOutcome {
        guard let apiError = error as? APIError else { return .endPass }  // cancelled
        switch apiError {
        case .forbidden, .notFound, .conflict, .payloadTooLarge, .decoding:
            return .settled
        case .server:
            return .askAgainLater
        case .transport, .throttled, .unauthorized, .notConfigured:
            return .endPass
        }
    }

    /// Tap-to-retry on a failed bubble: same row, same client_msg_id.
    func retry(localID: String) {
        guard let row = fetchMessage(localID: localID), row.state == .failed else { return }
        row.state = .pending
        // A person asking again is a fresh budget: the automatic attempts
        // were spent on a network that has probably changed since. The
        // per-item upload budgets are reset for the same reason.
        row.sendAttempts = 0
        row.nextAttemptAt = nil
        let owesUploads = row.pendingAttachmentCount > 0
        if owesUploads {
            for item in pendingMediaItems(for: localID) { item.uploadAttempts = 0 }
        }
        saveContext()
        Task {
            if owesUploads {
                await self.uploadAndDeliver(localID: localID)
            } else {
                await self.deliver(localID: localID)
            }
        }
    }

    /// Delete a (typically failed) local message. Only rows without a
    /// serverID can truly disappear — the server has no delete endpoint.
    func deleteLocalMessage(localID: String) {
        guard let row = fetchMessage(localID: localID), row.serverID == nil else { return }
        // The staged bytes go with the bubble. This is the one place a
        // person can say "I do not want this after all", and it is the
        // only thing standing between a queued 100 MB video and disk that
        // nothing ever reclaims.
        clearPendingMedia(for: localID)
        modelContext.delete(row)
        saveContext()
    }

    // MARK: - Ack race plumbing

    private func waitForAck(clientMsgID: String, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            ackWaiters[clientMsgID] = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.resolveAckWaiter(clientMsgID, delivered: false)
            }
        }
    }

    private func resolveAckWaiter(_ clientMsgID: String, delivered: Bool) {
        guard let continuation = ackWaiters.removeValue(forKey: clientMsgID) else { return }
        continuation.resume(returning: delivered)
    }

    // MARK: - Resync

    func resync() async {
        guard !isResyncing else { return }
        isResyncing = true
        defer { isResyncing = false }

        // 0. The outbox, BEFORE anything can fail.
        //
        // It used to be step 6, at the tail of this function, behind two
        // `return`s — so on the network most likely to have stranded a
        // message, the one operation that recovers it never ran. It is not
        // a step of the read pipeline at all and is ordered against nothing
        // below (docs/protocol.md, "Best-effort delivery"): re-sending is
        // idempotent on `client_msg_id`, so doing it first is never wrong.
        await sweepOutbox()

        // 1. Membership reconcile. A missing family routes the session to
        // needsFamily (kicked) and there is nothing further to sync.
        do {
            let me = try await api.me()
            session?.apply(me: me)
            guard !FamilyRules.families(from: me).isEmpty else { return }
        } catch APIError.unauthorized {
            session?.handleUnauthorized()
            return
        } catch {
            AppLog.sync.info("Resync /me failed: \(String(describing: error))")
            chatListFailed = true
            return
        }

        // The general repair for a family this account left while this
        // device was not listening: whatever it still holds of a family
        // `/me` no longer lists goes (docs/protocol.md, "Several families").
        let familyKeys = heldFamilyKeys
        pruneFamilies(keeping: Set(familyKeys))

        // 2. Rosters — EVERY family's, for sender-name resolution and the
        // member pickers (docs/protocol.md, resync step 1, 2026-10-22).
        //
        // Each family's read is kept for step 7 as well, which needs only
        // its board and pack marks: one `GET /families/{id}` per family per
        // resync, not two. With it goes the connection number taken BEFORE
        // the read (`packConnection`), because a mark is a promise about the
        // connection it was read under — and step 7 trusts the read only
        // while that connection is still the one up.
        var mines: [Int64: FamilyMineResponse] = [:]
        var packConnectionsAtRead: [Int64: Int] = [:]
        var familyGone = false
        for familyKey in familyKeys {
            let packConnectionAtRead = packConnection
            do {
                let mine = try await api.myFamily(family: pathFamily(familyKey))
                mines[familyKey] = mine
                packConnectionsAtRead[familyKey] = packConnectionAtRead
                // Both arrays, one store: the tombstones are what let a
                // stored message still name its sender. Only `members` is a
                // roster (protocol.md, "Deleting an account").
                upsertMembers(mine.members, formerMembers: mine.formerMembers, familyKey: familyKey)
            } catch {
                // `family_not_found`: the family is gone for this account
                // (left elsewhere, removed). `/me` says so below.
                if FamilyRules.isFamilyGone(error) { familyGone = true }
            }
        }
        if familyGone, let me = try? await api.me() { session?.apply(me: me) }
        // What the server says about itself rides on every family's read
        // and is the same in each; the family on screen's is taken.
        if let mine = mines[currentFamilyKey] ?? familyKeys.lazy.compactMap({ mines[$0] }).first {
            // The assistant is NOT a member and is not upserted as one —
            // it belongs to no family, so it appears in no roster. It is
            // kept aside purely so the family chat can put a name on its
            // messages and the composer knows whether to offer `@ai`.
            AppSettings.assistantUserID = mine.assistant?.userID
            AppSettings.assistantName = mine.assistant?.displayName
            // What this server's assistant can do beyond words. Both
            // false when the object is absent, which is the same answer a
            // server with neither deployment configured gives — and the
            // one that makes every picture surface disappear rather than
            // sit there disabled, lying about what would happen
            // (protocol.md, "Pictures").
            AppSettings.assistantVision = mine.assistant?.vision ?? false
            AppSettings.assistantImages = mine.assistant?.images ?? false
            AppSettings.assistantDraw = mine.assistant?.draw
            // WHO answers, for the consent screen to name verbatim. Nil
            // turns the assistant off in this client entirely: a screen
            // that cannot say where the words go cannot ask the question
            // (protocol.md, "Consenting to the assistant").
            AppSettings.assistantProcessor = mine.assistant?.processor
            // Whether "Show Text" exists at all, and how big a stored
            // recording may be to be sent as it is (protocol.md,
            // "Transcripts on request"). False/nil when the object is
            // absent, which takes the action away rather than leaving one
            // that answers `transcripts_unavailable`.
            AppSettings.assistantTranscribe = mine.assistant?.transcribe ?? false
            AppSettings.assistantTranscribeMaxBytes = mine.assistant?.transcribeMaxBytes
            // Which providers the assistant may look things up in, for the
            // consent line, the owner's switch and its footnote to name
            // (protocol.md, "Looking things up"). Nil when the object or
            // the key is absent, which takes every lookup surface away.
            AppSettings.assistantLookups = mine.assistant?.lookups
            // Whether the owner's place list for the greeting's weather is
            // offered at all (protocol.md, "Today's weather, for places the
            // owner chose"). False when the object or the key is absent.
            AppSettings.assistantGreetingWeather = mine.assistant?.greetingWeather ?? false
            // Whether the owner's instructions and the family's facts are
            // offered at all (protocol.md, "The family's own assistant").
            // False when the object or the key is absent.
            AppSettings.assistantInstructions = mine.assistant?.instructions ?? false
            AppSettings.assistantFacts = mine.assistant?.facts ?? false
            // The pack's two limits, which double as the capability check:
            // a server that predates the pack sends neither, and nil here
            // is what takes the sticker button and the Family screen's pack
            // away rather than leaving a door that answers 404
            // (protocol.md, "What old clients and old servers do").
            AppSettings.packMaxItems = mine.maxPackItems
            AppSettings.packMaxItemBytes = mine.maxPackItemBytes
            // Video messages: the two discovery keys, which double as the
            // capability check — nil takes the video button, the paperclip
            // item and the menu items away (#79, S1.2, "Discovery and
            // limits").
            AppSettings.roundVideoMaxMS = mine.maxRoundVideoMS
            AppSettings.roundVideoMaxBytes = mine.maxRoundVideoBytes
        }

        // 3. Chat list: server unread wins; chats the server no longer
        // lists go, whatever their kind — with their messages and everything
        // else keyed by their id (see `dropChats`, and `deleteChat` under
        // it).
        //
        // "Wins" with one correction. `unread_count` is computed on the
        // server BEFORE the response is sent, so a live `message` frame
        // applied while it was in flight may not be in it — and assigning
        // the response flat dropped that message from the count for good,
        // because the catch-up in step 4 never bumps. Add back exactly the
        // live messages the response shows the server had not counted.
        //
        // The response also carries this caller's OWN read marker per chat
        // (protocol.md, resync step 2). Since #61 the live `read` frame
        // reaches a reader's own other devices too, so this is no longer the
        // only way a device learns the chat was read elsewhere — it is the
        // way a device that had NO SOCKET at the time learns it, which is
        // what a resync is for. The count corrects itself from
        // `unread_count` either way; what needs the marker is Notification
        // Center, which would otherwise still be showing banners for
        // messages this person read on their phone while this one was off.
        chatsUpsertedDuringList = []
        chatsRemovedDuringList = []
        let listed = try? await api.chats()
        let upsertedSince = chatsUpsertedDuringList ?? []
        let removedSince = chatsRemovedDuringList ?? []
        chatsUpsertedDuringList = nil
        chatsRemovedDuringList = nil
        guard let chatList = listed else {
            chatListFailed = true
            return
        }
        hasListedChats = true
        chatListFailed = false
        var readElsewhere: [Int64: Int64] = [:]
        // A group this device has already been told it left is not
        // re-created from a list built before it did.
        for item in chatList.chats where !removedSince.contains(item.chat.id) {
            if let marker = upsertChat(
                item,
                uncountedLiveMessages: uncountedBumps(in: item),
                uncountedMention: uncountedMention(in: item)
            ) {
                readElsewhere[item.chat.id] = marker
            }
        }
        // A chat a frame listed in NO family while the list was in flight
        // (`family_ids: []`, a direct chat that closed for this reader) is
        // not kept for having changed: it is gone for this reader, and the
        // list that omits it is right about that.
        dropChats(
            absentFrom: chatList.chats,
            keeping: upsertedSince.filter { fetchChat($0)?.familyIDs?.isEmpty != true })
        saveContext()
        // After the save, so the icon is already showing the server's number
        // when the banners go.
        lastResyncReadElsewhere = readElsewhere
        ChatNotifier.dismissDelivered(readMarkers: readElsewhere)

        // 4. Per-chat catch-up: after_id loops until a short page.
        let cursors = chatList.chats.map {
            SyncPlan.ChatCursor(
                chatID: $0.chat.id,
                serverLatestMessageID: $0.lastMessage?.id,
                serverMaxReactionSeq: $0.maxReactionSeq ?? 0,
                serverMaxEditSeq: $0.maxEditSeq ?? 0,
                serverMaxPollSeq: $0.maxPollSeq ?? 0)
        }
        for step in SyncPlan.make(chats: cursors, localCursors: localCursors()) {
            await runCatchUp(step)
        }

        // 5. Reaction catch-up, after the messages so freshly fetched
        // rows exist to receive their states: after_seq loops for every
        // chat whose server max_reaction_seq is ahead of our stored
        // cursor.
        for step in SyncPlan.makeReactionSteps(chats: cursors, localCursors: localReactionCursors()) {
            await runReactionCatchUp(step)
        }

        // 6. Edit catch-up, on its own cursor. `after_id` is WHERE id >
        // cursor and can never see a change to an OLDER row, so this is
        // the only way a client that was away learns a message it already
        // holds was rewritten.
        for step in SyncPlan.makeEditSteps(chats: cursors, localCursors: localEditCursors()) {
            await runEditCatchUp(step)
        }

        // 6a. Poll catch-up, on the fourth cursor and for the same reason
        // the other two exist: `after_id` is WHERE id > cursor and can
        // never see a vote cast on an older message. Gated on the chat's
        // max_poll_seq from step 2, so a family that has never run a poll
        // costs no request at all.
        for step in SyncPlan.makePollSteps(chats: cursors, localCursors: localPollCursors()) {
            await runPollCatchUp(step)
        }

        // 7. Board catch-up, on the third cursor — EVERY family's board,
        // each against its own cursor. The family read already told us the
        // server's max, so a board nothing has happened on costs no request
        // at all.
        //
        // That read is step 2's, with the connection number taken BEFORE
        // it: the mark below is only a promise about the connection it was
        // read under (`packConnection`). A family step 2 has no read of (its
        // read failed, or the family arrived since) is read here, as every
        // family used to be.
        //
        // And so is one whose read a reconnect has overtaken. The resync the
        // new connection starts finds this one running and returns
        // (`isResyncing`), so a board change made while the socket was down
        // — note 51 over a step-2 mark of 50 — reached this device by no
        // frame, and the old mark, equal to the cursor, let the catch-up skip
        // it until some later resync. A mark read under the connection that
        // is still up is only a gate — the catch-up pages from the cursor to
        // a short page whatever it says — and is reused; `packConnection`
        // moves on at every connect and disconnect (and every purge of a
        // pack), so one that has moved since step 2 is read again, under the
        // connection that is up now. One read per family on an ordinary
        // resync, two only for a family a reconnect made stale. (The pack
        // noticed on its own — `catchUpPackForThisConnection` re-reads when
        // overtaken — but only after a first pass under the old mark.)
        for familyKey in heldFamilyKeys {
            let read: (mine: FamilyMineResponse, packConnection: Int)?
            if let mine = mines[familyKey], packConnectionsAtRead[familyKey] == packConnection {
                read = (mine, packConnection)
            } else {
                let connection = packConnection
                read = (try? await api.myFamily(family: pathFamily(familyKey))).map { ($0, connection) }
            }
            if let read {
                await catchUpBoard(serverMaxSeq: read.mine.maxBoardSeq ?? 0, familyKey: familyKey)
                // 7a. The sticker pack, on its own cursor and by the board's
                // own rule.
                await catchUpPackForThisConnection(
                    connection: read.packConnection, mine: read.mine, familyKey: familyKey)
            }
        }

        // 6a. Repair any location that was stored without its coordinates.
        await repairLocationsMissingCoordinates()
        // 6b. And any possible video message an older build cached without
        // its flag (#79, S5.8).
        await repairUnknownRoundFlags()

        // 7. Push registration: the first pass asks for notification
        // permission (we're .active, so the user is in a family and the
        // prompt has context); later passes re-POST a rotated token or
        // retry a registration that failed.
        await ensurePushRegistration()

        AppLog.sync.info("Resync complete")
    }

    /// Whether a row arriving on an `after_id` catch-up counts for its
    /// thread root — the one thing the pass's opening cursor decides
    /// (docs/protocol.md, "Threads" -> Live).
    ///
    /// A row that is not a reply has no root to count for and is a
    /// live-equivalent arrival like any other. A reply counts only for a
    /// root the client ALREADY HELD when the pass opened: a root above
    /// that cursor rides on the pass itself, carrying a recomputed count
    /// that already holds every reply with it, and counting them again
    /// drew "8 replies" under a message with four — on every first sync,
    /// where the cursor is 0 and root and replies always arrive together.
    static func catchUpCounts(forRootOf dto: MessageDTO, heldThrough: Int64) -> Bool {
        guard let rootID = dto.threadRootID else { return true }
        return rootID <= heldThrough
    }

    private func runCatchUp(_ step: SyncPlan.FetchStep) async {
        let limit = 100
        // THE CURSOR THE PASS OPENED WITH. Everything this client held is
        // at or below it, so a thread root above it arrives on this very
        // pass — with a recomputed count that already holds every reply
        // riding with it. Counting those replies again is what drew
        // "8 replies" under a message with four, on every first sync,
        // where the cursor is 0 and root and replies always arrive
        // together (docs/protocol.md, "Threads" → Live).
        let heldThrough = step.afterID
        var afterID = step.afterID
        while true {
            guard let page = try? await api.messages(chatID: step.chatID, afterID: afterID, limit: limit) else { return }
            // One save per page, not per row — see `upsert`'s `saves` — and
            // the page's dedup lookups answered from two queries rather than
            // two per row (`applyPage`).
            applyPage(page) { dto in
                _ = upsert(dto, bumpUnread: false,
                           live: Self.catchUpCounts(forRootOf: dto, heldThrough: heldThrough),
                           saves: false)
            }
            savePage(page.count)
            if let last = page.last { afterID = max(afterID, last.id) }
            if page.count < limit { return }
        }
    }

    /// One reaction catch-up loop: after_seq pages until a short page,
    /// each state applied under the per-message seq guard. The chat's
    /// stored cursor advances to every page's max seq EVEN when entries
    /// referenced messages we don't hold (those states are dropped —
    /// history paging re-delivers them embedded on the Message objects);
    /// the cursor is what we've processed, never what we've kept.
    /// One edit catch-up loop: after_seq pages until a short page, each
    /// message applied through the ordinary upsert — so the edit_seq guard
    /// and the quote refresh come for free. The cursor advances to every
    /// page's max seq, whether or not we held the messages it named.
    private func runEditCatchUp(_ step: SyncPlan.ReactionFetchStep) async {
        let limit = 100
        var afterSeq = step.afterSeq
        while true {
            guard let page = try? await api.edits(chatID: step.chatID, afterSeq: afterSeq, limit: limit) else { return }
            // Saved once, below, with the cursor.
            applyPage(page) { dto in _ = upsert(dto, bumpUnread: false, saves: false) }
            if let last = page.last, let seq = last.editSeq { afterSeq = max(afterSeq, seq) }
            if let chat = fetchChat(step.chatID), afterSeq > chat.maxEditSeq {
                chat.maxEditSeq = afterSeq
            }
            saveContext()
            if page.count < limit { return }
        }
    }

    private func runReactionCatchUp(_ step: SyncPlan.ReactionFetchStep) async {
        let limit = 100
        var afterSeq = step.afterSeq
        while true {
            guard let page = try? await api.reactions(chatID: step.chatID, afterSeq: afterSeq, limit: limit) else { return }
            // One save per page, with the cursor — see `upsert`'s `saves`.
            for state in page {
                applyReactionState(
                    messageServerID: state.messageID,
                    seq: state.reactionSeq,
                    reactions: state.reactions,
                    saves: false)
            }
            if let last = page.last { afterSeq = max(afterSeq, last.reactionSeq) }
            if let chat = fetchChat(step.chatID), afterSeq > chat.maxReactionSeq {
                chat.maxReactionSeq = afterSeq
            }
            savePage(page.count)
            if page.count < limit { return }
        }
    }

    /// Re-send everything the outbox owes, in send order.
    ///
    /// Two kinds of row are due: one scheduled by a transient failure whose
    /// `nextAttemptAt` has passed, and one that was never attempted at all
    /// and is older than `outboxAge` — the app died between the insert and
    /// the send. Filtered in memory rather than in the predicate because
    /// the outbox is a handful of rows and an optional date comparison in
    /// `#Predicate` is not worth the obscurity.
    func sweepOutbox() async {
        let now = Date()
        let cutoff = now.addingTimeInterval(-outboxAge)
        let pendingRaw = MessageStatus.pending.rawValue
        let descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { $0.status == pendingRaw },
            sortBy: [SortDescriptor(\.createdAt)])
        guard let pending = try? modelContext.fetch(descriptor), !pending.isEmpty else { return }
        let due = pending.filter { row in
            if let next = row.nextAttemptAt { return next <= now }
            return row.createdAt < cutoff
        }
        if !due.isEmpty {
            AppLog.sync.info("Outbox sweep re-sending \(due.count, privacy: .public) message(s)")
            for row in due {
                // A media send still owing uploads goes through the upload
                // leg, which finishes what it can and then delivers. This
                // is the whole of the resume: because a queued media send
                // IS a pending message row, it inherits every trigger the
                // text outbox has — the connect, the foreground, the
                // network returning, the wake timer.
                if row.pendingAttachmentCount > 0 {
                    // NOT awaited. This same sweep is step 0 of `resync()`
                    // and runs on the network-restored edge, and a 100 MB
                    // video would otherwise hold the entire read pipeline
                    // open for as long as it takes to upload. The guards
                    // inside make a second call a no-op, so firing and
                    // forgetting is safe.
                    Task { await self.uploadAndDeliver(localID: row.localID) }
                } else {
                    await deliver(localID: row.localID)
                }
            }
        }
        scheduleOutboxWake()
    }

    /// Arm a timer for the earliest row that is not due yet, so a message
    /// scheduled eight seconds out is actually sent eight seconds out
    /// rather than at the next reconnect.
    private func scheduleOutboxWake() {
        outboxWake?.cancel()
        outboxWake = nil
        let pendingRaw = MessageStatus.pending.rawValue
        let descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { $0.status == pendingRaw })
        guard let pending = try? modelContext.fetch(descriptor) else { return }
        let now = Date()
        guard let next = pending.compactMap(\.nextAttemptAt).filter({ $0 > now }).min() else { return }
        let delay = next.timeIntervalSince(now)
        outboxWake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0.1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.sweepOutbox()
        }
    }

    // MARK: - History pagination (scroll-up)

    /// Load one older page for a chat. Returns the number of messages
    /// fetched; flips `hasFullHistory` on a short page.
    func loadOlder(chatID: Int64, limit: Int = 50) async -> Int {
        await loadOlderPage(chatID: chatID, limit: limit) ?? 0
    }

    /// `loadOlder`, telling a failed read (nil) from an empty one: a chat
    /// whose first page couldn't be read is not a chat with "No messages
    /// yet" (#211).
    func loadOlderPage(chatID: Int64, limit: Int = 50) async -> Int? {
        guard let chat = fetchChat(chatID), !chat.hasFullHistory else { return 0 }
        let beforeID = chat.oldestLoadedMessageID
        do {
            // No cursor yet (fresh chat): fetch the newest page instead.
            let page = try await api.messages(chatID: chatID, beforeID: beforeID, limit: limit)
            // One save for the page — see `upsert`'s `saves`.
            applyPage(page) { dto in _ = upsert(dto, bumpUnread: false, saves: false) }
            if page.count < limit {
                // Even an EMPTY short page changed something: the flag.
                chat.hasFullHistory = true
                saveContext()
            } else {
                savePage(page.count)
            }
            return page.count
        } catch {
            AppLog.sync.info("loadOlder(\(chatID)) failed: \(String(describing: error))")
            return nil
        }
    }

    /// Fill in the chain `rootID` heads — the root and every reply, oldest
    /// first, page after page until a short one — through the same upsert
    /// a page of history goes through, so the thread surface reads it from
    /// the store exactly as the chat does (docs/protocol.md, "Threads").
    /// Answers whether the read completed; whatever it fetched is in the
    /// store either way.
    func loadThread(chatID: Int64, rootID: Int64, limit: Int = 50) async -> Bool {
        var afterID: Int64?
        do {
            while true {
                let page = try await api.thread(
                    chatID: chatID, messageID: rootID, afterID: afterID, limit: limit)
                // Saved PER PAGE, never once at the end: rows left unsaved
                // slow every later lookup (each fetch has to merge them in),
                // and across a long chain that cost grows with the square
                // of the rows held back.
                applyPage(page) { dto in
                    _ = upsert(dto, bumpUnread: false, movesCursors: false, saves: false)
                }
                savePage(page.count)
                guard page.count == limit, let last = page.last else { break }
                afterID = last.id
            }
            saveContext()
            return true
        } catch {
            AppLog.sync.info("loadThread(\(chatID), \(rootID)) failed: \(String(describing: error))")
            saveContext()
            return false
        }
    }

    // MARK: - Read markers

    /// Report everything currently held for `chatID` as read.
    ///
    /// Reached from exactly two places, both of which have already
    /// established that the person is LOOKING at the newest message with
    /// the app in front of them: `updatePresence`, and the live-message
    /// path for a chat they are reading. Never from appearing, selecting,
    /// foregrounding or resyncing — see ChatPresence for why the bar is
    /// that high.
    ///
    /// The local marker advances only once the server has actually taken
    /// the read. It used to advance first and swallow both failures, so a
    /// report that never reached the server left the marker permanently
    /// ahead of it: the next GET /chats re-inflated the badge, and the
    /// monotonic guard here then refused to send it again — a badge no
    /// amount of opening the chat could clear. The local count is zeroed
    /// immediately either way, because that is display, not truth, and must
    /// never be held hostage by the wire.
    func markRead(chatID: Int64) {
        guard let chat = fetchChat(chatID) else { return }
        let target = chat.maxServerMessageID
        let advances = target > chat.myLastReadID
        // A no-op read is a real case, not a defensive one: the view
        // re-publishes its presence on every scroll settle and every new
        // message, and most of those have nothing left to read.
        guard chat.unreadCount > 0 || advances else { return }
        chat.unreadCount = 0
        chat.hasUnreadMention = false
        // And the ledger with it: a mark this device has just read must not
        // be added back by the next `GET /chats` that races it.
        liveMentionedMessageIDs[chatID] = nil
        saveContext()
        // The banners are the same statement as the badge; leaving them in
        // Notification Center contradicts an icon that now says nothing.
        ChatNotifier.dismissDelivered(chatID: chatID)
        guard advances else { return }
        // Remember it instead of losing it: the report on the wire is for an
        // older message, and when it settles this is what gets sent.
        guard !readPostsInFlight.contains(chatID) else {
            pendingReadTargets[chatID] = max(pendingReadTargets[chatID] ?? 0, target)
            return
        }
        readPostsInFlight.insert(chatID)
        let socket = self.socket
        let api = self.api
        pendingReadPost = Task { [weak self] in
            var delivered = true
            do {
                try await socket.send(.read(chatID: chatID, lastReadMessageID: target))
            } catch {
                // REST is the fallback for a socket that is down, and its
                // answer is the one that decides — the old code discarded
                // it and assumed success.
                do {
                    try await api.markRead(chatID: chatID, lastReadMessageID: target)
                } catch {
                    delivered = false
                    AppLog.sync.info("Read report for chat \(chatID, privacy: .public) failed: \(String(describing: error))")
                }
            }
            guard let self else { return }
            self.readPostsInFlight.remove(chatID)
            // Only now may the throttle move: a failed report leaves the
            // marker where it was, so the next presence update sends it
            // again instead of the read being lost for good.
            if delivered, let chat = self.fetchChat(chatID), target > chat.myLastReadID {
                chat.myLastReadID = target
                self.saveContext()
            }
            // A newer message became due while this one was in flight. Send
            // it now — nothing else will ask: the reader is still at the
            // bottom, so no geometry moves, and the message that would have
            // re-asked has already arrived. `markRead` re-reads the chat, so
            // this posts whatever is newest rather than the remembered
            // number, and it is a no-op if the reader has since left.
            guard let queued = self.pendingReadTargets.removeValue(forKey: chatID),
                queued > (self.fetchChat(chatID)?.myLastReadID ?? 0)
            else { return }
            self.markRead(chatID: chatID)
        }
    }

    // MARK: - Typing

    /// Called by the conversation view on every keystroke; throttled here
    /// to one frame per chat per 4 s (the server throttles at 3 s — ours
    /// is deliberately coarser so we never hit the server's limiter).
    func sendTyping(in chatID: Int64) {
        let now = Date()
        if let last = lastTypingSentAt[chatID], now.timeIntervalSince(last) < 4 { return }
        lastTypingSentAt[chatID] = now
        let socket = self.socket
        Task { try? await socket.send(.typing(chatID: chatID)) }
    }

    /// userIDs typing in a chat right now (frames younger than 5 s).
    func typingUserIDs(in chatID: Int64) -> [Int64] {
        let cutoff = Date().addingTimeInterval(-5)
        return (typingByChat[chatID] ?? [:])
            .filter { $0.value > cutoff }
            .keys.sorted()
    }

    private func scheduleTypingPrune() {
        typingPruneTask?.cancel()
        typingPruneTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.pruneTyping()
        }
    }

    private func pruneTyping() {
        let cutoff = Date().addingTimeInterval(-5)
        for (chatID, users) in typingByChat {
            let live = users.filter { $0.value > cutoff }
            typingByChat[chatID] = live.isEmpty ? nil : live
        }
        if !typingByChat.isEmpty { scheduleTypingPrune() }
    }

    // MARK: - Chats & members upserts

    /// Why a member's chat didn't open, as New Chat says it — and an
    /// unanswered request as just that, not as the server's refusal.
    nonisolated static func openChatFailure(_ error: Error) -> String {
        if case APIError.transport = error {
            return String(localized: "Can't reach the server. Check your connection.")
        }
        return String(localized: "The server couldn't open a chat with them. Try again.")
    }

    /// Get-or-create a direct chat and mirror it locally; returns the
    /// chatID for navigation.
    func openDirectChat(with userID: Int64) async throws -> Int64 {
        let dto = try await api.createDirectChat(userID: userID)
        upsertChat(ChatListItemDTO(chat: dto, lastMessage: nil, unreadCount: 0), resetWhenNoLastMessage: false)
        saveContext()
        return dto.id
    }

    // MARK: - Groups (docs/protocol.md, "Groups", 2026-10-22)
    //
    // Every answer that carries the group's Chat is applied at once, so the
    // device that made a change shows it without waiting for its own
    // `chat_updated` (which arrives too, and changes nothing the second
    // time). An answer that ends the group for this member drops it here.
    // Failures are thrown for the screen to say (`GroupRules.createFailure`
    // and `changeFailure`); nothing here retries, because a person is
    // looking at the form and the same tap is the retry.

    /// Create a group and hold it locally; returns its id for navigation.
    func createGroup(title: String, memberIDs: [Int64]) async throws -> Int64 {
        // In the family on screen (docs/protocol.md, "Several families"):
        // its roster is what the member picker offered.
        let dto = try await api.createGroup(
            title: title, memberIDs: memberIDs, family: pathFamily(currentFamilyKey))
        applyChat(dto)
        saveContext()
        return dto.id
    }

    func renameGroup(chatID: Int64, title: String) async throws {
        let dto = try await api.renameGroup(chatID: chatID, title: title)
        applyChat(dto)
        saveContext()
    }

    func addGroupMembers(chatID: Int64, userIDs: [Int64]) async throws {
        let dto = try await api.addGroupMembers(chatID: chatID, userIDs: userIDs)
        applyChat(dto)
        saveContext()
    }

    func removeGroupMember(chatID: Int64, userID: Int64) async throws {
        let dto = try await api.removeGroupMember(chatID: chatID, userID: userID)
        applyChat(dto)
        saveContext()
    }

    /// Leave: the caller's own id, any member, `204`. A group that is
    /// already gone (`chat_not_found` — deleted, or this member removed,
    /// while the screen was open) is the same outcome for this person, so it
    /// is dropped rather than reported as a failure.
    func leaveGroup(chatID: Int64) async throws {
        do {
            try await api.leaveGroup(chatID: chatID, userID: currentUserID)
        } catch APIError.notFound(code: "chat_not_found"?) {
            // Gone already; drop it below.
        }
        dropChat(chatID: chatID)
    }

    /// Delete, for everyone — admin only. Gone already counts as done, for
    /// the reason `leaveGroup` gives.
    func deleteGroup(chatID: Int64) async throws {
        do {
            try await api.deleteGroup(chatID: chatID)
        } catch APIError.notFound(code: "chat_not_found"?) {
            // Gone already; drop it below.
        }
        dropChat(chatID: chatID)
    }

    /// How many of this chat's live bumps the response in `item` cannot
    /// have counted — and forget the ones it can.
    ///
    /// The test is IDENTITY, not arithmetic: `last_message` and
    /// `unread_count` come from the same query, so a message the server had
    /// already stored is at or below `last_message.id` and is therefore
    /// already in the count. Anything above it reached this client before
    /// it reached that query, and is the message the correction exists for.
    /// Re-applying the same response can only ever produce the same answer,
    /// which a counter difference could not promise.
    ///
    /// Bumps at or below the line are dropped here: every later response
    /// carries a `last_message` at least as high, so they can never need
    /// adding back again, and a session that never resyncs is not a reason
    /// to remember every message id it ever received.
    private func uncountedBumps(in item: ChatListItemDTO) -> Int {
        guard let bumped = liveBumpedMessageIDs[item.chat.id] else { return 0 }
        let counted = item.lastMessage?.id ?? 0
        let uncounted = bumped.filter { $0 > counted }
        liveBumpedMessageIDs[item.chat.id] = uncounted.isEmpty ? nil : uncounted
        return uncounted.count
    }

    #if DEBUG
    /// The two ledgers, reachable from tests: the race they exist for is
    /// only visible if a test can ask them the same question `resync` does.
    func uncountedBumpsForTesting(in item: ChatListItemDTO) -> Int { uncountedBumps(in: item) }

    func uncountedMentionForTesting(in item: ChatListItemDTO) -> Bool { uncountedMention(in: item) }
    #endif

    /// The same question for the "@" mark: did any message this client
    /// counted live, and the response did not, NAME the reader? Pruned on
    /// the same line as the count's ledger, because it is a subset of it.
    private func uncountedMention(in item: ChatListItemDTO) -> Bool {
        guard let mentioned = liveMentionedMessageIDs[item.chat.id] else { return false }
        let counted = item.lastMessage?.id ?? 0
        let uncounted = mentioned.filter { $0 > counted }
        liveMentionedMessageIDs[item.chat.id] = uncounted.isEmpty ? nil : uncounted
        return !uncounted.isEmpty
    }

    /// `uncountedLiveMessages`: live messages this client counted that the
    /// server's `unread_count` demonstrably does not include. See resync
    /// step 3 and `uncountedBumps`.
    ///
    /// Returns the chat's `last_read_message_id` if it moved this device's
    /// stored marker FORWARD, and nil otherwise — which is the resync's
    /// only evidence that the chat was read somewhere else. A marker that
    /// did not move proves nothing either way and must cost nothing: it is
    /// what this device already believed.
    @discardableResult
    func upsertChat(
        _ item: ChatListItemDTO,
        resetWhenNoLastMessage: Bool = true,
        uncountedLiveMessages: Int = 0,
        /// Did one of those uncounted messages name the reader? The mark is
        /// a filter over the rows the count counts, so it survives the race
        /// the same way (protocol.md, "Mentioning a member").
        uncountedMention: Bool = false
    ) -> Int64? {
        let chat = applyChat(item.chat)
        chat.unreadCount = item.unreadCount + max(0, uncountedLiveMessages) // server-authoritative
        // Server-authoritative too, and absent means no — plus what named
        // the reader after the server counted, which is the same message
        // the line above is still counting (protocol.md, "Mentioning a
        // member").
        chat.hasUnreadMention = (item.mentioned ?? false) || uncountedMention
        // The caller's OWN read marker, off the same row of the same query
        // as `unread_count` (protocol.md, GET /chats) — so the count and
        // the marker always describe one instant, and the count stays the
        // authority on the number while the marker says how far the person
        // has read.
        //
        // MONOTONICALLY, for the reason the server applies it that way
        // too: this response was built before it was sent, and one still in
        // flight while its owner keeps reading would otherwise walk the
        // local marker BACKWARDS — re-arming `markRead`'s throttle to
        // re-report a read the server already has, and telling the banner
        // teardown below that a chat it just settled is unread again. An
        // absent field (a server older than it) lands in the same place as
        // the `0` that means "has never reported reading anything here":
        // on the stored value, unchanged.
        var readMarkerAdvanced: Int64?
        if let marker = item.lastReadMessageID, marker > chat.myLastReadID {
            chat.myLastReadID = marker
            readMarkerAdvanced = marker
        }
        if let last = item.lastMessage {
            chat.lastMessagePreview = Self.preview(
                body: last.body, attachments: last.attachmentList,
                call: last.call, isMine: last.senderID == currentUserID)
            chat.lastMessageDate = last.createdAt
            chat.lastMessageSenderID = last.senderID
        } else if resetWhenNoLastMessage {
            chat.lastMessagePreview = nil
            chat.lastMessageDate = nil
            chat.lastMessageSenderID = nil
            // An empty chat has no history to page for.
            chat.hasFullHistory = true
        }
        return readMarkerAdvanced
    }

    /// The chat's OWN fields — kind, title, peer, and a group's members and
    /// admin — written onto its row, created if this device has never held
    /// it. Shared by the chat list (`upsertChat`) and the `chat_updated`
    /// frame, which carries a Chat and nothing about its messages.
    @discardableResult
    func applyChat(_ dto: ChatDTO) -> ChatEntity {
        let chat: ChatEntity
        if let existing = fetchChat(dto.id) {
            chat = existing
        } else {
            chat = ChatEntity(
                chatID: dto.id,
                kind: dto.kind,
                pinRank: dto.kind == ChatRules.family ? 0 : 1,
                title: dto.title)
            modelContext.insert(chat)
        }
        chat.kind = dto.kind
        // Family first; every other kind — a group included — below it by
        // recency, the list's own two-key sort.
        chat.pinRank = dto.kind == ChatRules.family ? 0 : 1
        chat.peerUserID = dto.peerUserID
        chat.title = dto.title
        // Present only on a group; absent clears, so a row can never carry
        // members it does not have.
        let members = dto.memberIDs ?? []
        if chat.groupMemberIDs != members { chat.groupMemberIDs = members }
        if chat.groupAdminUserID != dto.adminUserID { chat.groupAdminUserID = dto.adminUserID }
        // The families it is listed in. Absent from a server that predates
        // them — and then nothing held is cleared, because absence there
        // means "the one family", not "none". `[]` IS "none", and is stored
        // as such (`FamilyIDList.encodeListed`), never as the absent value.
        if let familyIDs = dto.familyIDs, chat.familyIDs != familyIDs { chat.familyIDs = familyIDs }
        chatsUpsertedDuringList?.insert(dto.id)
        return chat
    }

    /// THE local delete-by-chat, and the only one: everything this device
    /// holds that is keyed by a chat id goes here, in one place, so the two
    /// callers below cannot prune half of it each.
    ///
    /// Nothing in this protocol needed it until account deletion. A member
    /// leaving does NOT take the family chat away — that history is retained
    /// and resurfaces if they rejoin — so the chats that can genuinely
    /// vanish are a direct one whose peer deleted their account, which goes
    /// in BOTH halves (docs/protocol.md, "Deleting an account"), and since
    /// 2026-10-22 a group this member left, was removed from, or whose admin
    /// deleted it (docs/protocol.md, "Groups").
    ///
    /// The messages go first and by hand: nothing here is a SwiftData
    /// relationship, so deleting the chat row alone would leave every one
    /// of its messages orphaned in the store — invisible, unreachable and
    /// still counted by anything that fetches messages without a chat
    /// predicate. The in-memory state keyed by the same id goes too, or
    /// the id comes back the moment somebody reuses it.
    private func deleteChat(_ chat: ChatEntity) {
        let chatID = chat.chatID
        let messages = (try? modelContext.fetch(
            FetchDescriptor<MessageEntity>(predicate: #Predicate { $0.chatID == chatID }))) ?? []
        // The cached bytes are keyed by attachment id, not chat id, so
        // they can only be found through the rows that are about to go.
        attachmentStore?.forget(attachmentIDs: messages.compactMap(\.attachmentID))
        // A queued media send in this chat goes too, files included. Its
        // rows are keyed by the message's localID, so once the messages
        // are gone nothing could find them and the staged bytes would sit
        // in Application Support with nothing naming them.
        for message in messages { clearPendingMedia(for: message.localID) }
        for message in messages { modelContext.delete(message) }
        modelContext.delete(chat)
        // Everything else this object keys by chat id. The read markers
        // and the sync cursors are columns ON the row, so they go with it.
        releasePresence(chatID: chatID)
        typingByChat[chatID] = nil
        lastTypingSentAt[chatID] = nil
        liveBumpedMessageIDs[chatID] = nil
        liveMentionedMessageIDs[chatID] = nil
        readPostsInFlight.remove(chatID)
        pendingReadTargets[chatID] = nil
        // "…and anything it was drafting there" (docs/protocol.md, "Groups"):
        // the parked text, and whatever the app keeps beside the store.
        ComposerDrafts.forget(chatID: chatID)
        onChatDropped?(chatID)
    }

    /// The IMMEDIATE half for a group: a `chat_removed` frame, or this
    /// device's own leave or delete answered. A chat this device never held
    /// is nothing to drop, and is remembered only so a list already in
    /// flight cannot bring it back.
    func dropChat(chatID: Int64) {
        chatsRemovedDuringList?.insert(chatID)
        chatsUpsertedDuringList?.remove(chatID)
        guard let chat = fetchChat(chatID) else { return }
        deleteChat(chat)
        saveContext()
    }

    /// The GENERAL REPAIR: prune the chats a full `GET /chats` did not
    /// list. This is what heals a device that was asleep when a peer
    /// deleted their account, or when a group it was in was left, emptied
    /// or deleted — the frame that says so was never delivered (the socket
    /// is a live wire, not a queue), and nothing else would ever tell it.
    ///
    /// EVERY KIND, since 2026-10-22 (docs/protocol.md, resync step 2:
    /// "a client drops every chat that leaves `GET /chats`, of any kind").
    /// It used to be direct chats only, on the reasoning that nothing else
    /// could disappear; a group can, and a client that kept an absent one
    /// would keep a deleted group with every message in it forever. The
    /// family chat and the assistant thread are in every complete response,
    /// so pruning on absence costs them nothing.
    ///
    /// `keeping` is the groups that arrived by frame or by this device's own
    /// request while the list was in flight — absent from a response built
    /// before they existed here, and not gone.
    ///
    /// The caller runs this ONLY on a response that actually arrived and
    /// was complete — `GET /chats` is unpaginated, so "complete" is the
    /// same thing as "succeeded". On a network failure resync returns
    /// before reaching here, because pruning on a flaky connection would
    /// wipe somebody's history.
    private func dropChats(absentFrom items: [ChatListItemDTO], keeping: Set<Int64> = []) {
        let serverIDs = Set(items.map { $0.chat.id }).union(keeping)
        guard let locals = try? modelContext.fetch(FetchDescriptor<ChatEntity>()) else { return }
        for chat in locals where !serverIDs.contains(chat.chatID) {
            deleteChat(chat)
        }
    }

    /// The IMMEDIATE half: a peer deleted their account, so the direct
    /// chat with them is already gone on the server — every request from
    /// inside it now answers 404 — and the member watching their chat list
    /// should see it go now rather than at the next resync.
    ///
    /// Keyed on the peer, because that is all `member_deleted` carries: a
    /// direct chat can outlive the family that created it, so the frame
    /// reaches people who share no family with the deleted account and
    /// carries a `family_id` that means nothing to them (protocol.md,
    /// "Server → client").
    private func dropDirectChat(peerUserID: Int64) {
        let peer: Int64? = peerUserID
        let descriptor = FetchDescriptor<ChatEntity>(
            predicate: #Predicate { $0.kind == "direct" && $0.peerUserID == peer })
        guard let chats = try? modelContext.fetch(descriptor), !chats.isEmpty else { return }
        for chat in chats { deleteChat(chat) }
        saveContext()
    }

    /// One family's roster, written as THAT family's (docs/protocol.md,
    /// "Several families"): its members gain the family, anybody this device
    /// holds that it omits loses it, and every row is then re-projected onto
    /// the family on screen.
    private func upsertMembers(
        _ members: [MemberDTO], formerMembers: [MemberDTO] = [], familyKey: Int64? = nil
    ) {
        let familyKey = familyKey ?? currentFamilyKey
        let present = Set(members.map(\.id))
        for member in members {
            upsertMember(
                userID: member.id,
                username: member.username,
                displayName: member.displayName,
                // Every LIVE member carries a role; only a tombstone
                // does not, and tombstones do not come through here.
                role: member.role ?? "member",
                avatarVersion: member.avatarVersion,
                birthday: .some(member.birthday),
                familyKey: familyKey,
                passwordReset: .some(member.passwordReset))
        }
        // Anyone we know locally but the roster omits has left THIS family;
        // keep the row (name resolution on old bubbles), drop the family
        // from it, and let the projection flag it.
        if let locals = try? modelContext.fetch(FetchDescriptor<MemberEntity>()) {
            for local in locals where !present.contains(local.userID) && !local.accountDeleted {
                // A row nobody had described yet is described now: on no
                // roster this device has read, which is what "left" means.
                if local.isMember(of: familyKey) || local.familyRolesText.isEmpty {
                    var roles = local.familyRoles
                    roles[familyKey] = nil
                    local.familyRoles = roles
                }
                local.project(onto: currentFamilyKey)
            }
        }
        // The tombstones last. The sweep above has just flagged every
        // local row the roster omits as having left, and a former member
        // is one of those — but a tombstone says a great deal more than
        // `hasLeft`, so it is written over the top rather than under it.
        for former in formerMembers {
            applyMemberTombstone(former)
        }
        saveContext()
        onRosterChanged?()
    }

    /// Write a deleted account's tombstone, DELIBERATELY.
    ///
    /// Not `upsertMember`, and that is the whole point: that path exists
    /// so an absent field can never clear a stored one, and this is the
    /// one place in the protocol where fields must be cleared — the
    /// picture, the birthday, the role and the name all go, and what is
    /// left is a row that can still put "Deleted account" against a
    /// message somebody still has (protocol.md, "Deleting an account").
    ///
    /// The row is INSERTED when this device never knew the person: their
    /// messages may well be in the family chat regardless, and a missing
    /// row draws them as "Someone".
    ///
    /// `displayName` is stored exactly as the server sent it (the English
    /// placeholder); every screen draws `resolvedDisplayName`, which is
    /// the translated one.
    func applyMemberTombstone(_ dto: MemberDTO) {
        let member = fetchMember(dto.id) ?? {
            let inserted = MemberEntity(
                userID: dto.id,
                username: dto.username,
                displayName: dto.displayName,
                role: "",
                isCurrentUser: false)
            modelContext.insert(inserted)
            return inserted
        }()
        member.username = dto.username
        member.displayName = dto.displayName
        member.accountDeleted = true
        // Not a member of anything any more: no role, and out of every
        // roster, picker and count — in every family.
        member.role = ""
        member.hasLeft = true
        member.familyRolesText = ""
        member.passwordResetDeniedText = ""
        member.isCurrentUser = false
        // Nothing to fetch — the server reports 0 and answers 404 for the
        // bytes, so a request would only cache a miss.
        member.avatarVersion = 0
        member.birthdayMonth = nil
        member.birthdayDay = nil
        saveContext()
    }

    /// Everyone this account has blocked, as the rest of the app reads it.
    ///
    /// Published rather than fetched at each call site because it is
    /// consulted on nearly every row that draws a person, and a
    /// `FetchDescriptor` per bubble is not a thing to do in a list.
    private(set) var blockedUserIDs: Set<Int64> = []

    /// Replace the whole set from a `blocked_user_ids` array.
    ///
    /// WHOLESALE, because the wire field is a complete state-set and never
    /// a delta — which is also why the server always sends it, `[]`
    /// included. Merging instead would leave an unblock made on another
    /// device in force here for ever (protocol.md, "Blocking a member").
    func replaceBlocks(with ids: [Int64]) {
        let incoming = Set(ids)
        guard let rows = try? modelContext.fetch(FetchDescriptor<BlockEntity>()) else { return }
        var held: Set<Int64> = []
        for row in rows {
            if incoming.contains(row.userID) {
                held.insert(row.userID)
            } else {
                modelContext.delete(row)
            }
        }
        for id in incoming.subtracting(held) {
            modelContext.insert(BlockEntity(userID: id))
            // A block made on ANOTHER device arrives here, never through
            // `applyBlock` — so the prune has to happen on this path too or
            // a cold start leaves the stale chat standing. Newly-arrived
            // ids only: re-dropping `held` would delete the chat again on
            // every `GET /me`.
            dropDirectChat(peerUserID: id)
            withdrawCallDonations(peerUserID: id)
        }
        blockedUserIDs = incoming
        saveContext()
    }

    /// Block a member: the request FIRST, then the local write.
    ///
    /// Never optimistic, and that ordering is the point. An optimistic
    /// block that then failed would hide rows the reader does not know are
    /// hidden, in a feature with no error surface and no badge to notice —
    /// they would simply stop seeing somebody and never learn why.
    ///
    /// Returns false when the request threw, having applied nothing.
    @discardableResult
    func block(userID: Int64) async -> Bool {
        do {
            // The form without a family: "anybody I share any family with"
            // (docs/protocol.md, "Several families") — a block is a pair.
            try await api.blockMember(userID: userID)
        } catch {
            return false
        }
        applyBlock(userID: userID, blocked: true)
        return true
    }

    /// Unblock, then RESYNC — because the direct chat this block pruned
    /// locally comes back from `GET /chats`, not from anything held here.
    /// That is the protocol's own recovery path: "unblocking puts the chat
    /// back in `GET /chats` with its true `unread_count` and
    /// `last_read_message_id`".
    @discardableResult
    func unblock(userID: Int64) async -> Bool {
        do {
            try await api.unblockMember(userID: userID)
        } catch {
            return false
        }
        applyBlock(userID: userID, blocked: false)
        await resync()
        return true
    }

    /// File a report. Nothing local changes: a report is a write to the
    /// owner's inbox, and this reader's own view of the family does not
    /// move because of it — blocking and reporting are independent.
    @discardableResult
    func report(reportedUserID: Int64, reason: String, messageID: Int64?) async -> Bool {
        do {
            // To the owner of the family the message was in, or of the
            // family on screen for a report about a person (docs/protocol.md,
            // "Several families").
            let family = messageID
                .flatMap { fetchMessage(serverID: $0)?.chatID }
                .flatMap { uploadFamily(forChat: $0) }
                ?? pathFamily(currentFamilyKey)
            _ = try await api.createReport(
                reportedUserID: reportedUserID, reason: reason, messageID: messageID, family: family)
            return true
        } catch {
            return false
        }
    }

    /// Report an ASSISTANT reply — a separate path from `report` above, and
    /// deliberately so: the assistant belongs to no family, so the
    /// member-report endpoint refuses it, and what a member needs here is to
    /// say that a MODEL got something wrong. The people who run the server
    /// read it, never the family owner (docs/protocol.md, "Reporting the
    /// assistant").
    func reportAssistant(messageID: Int64, reason: String, note: String?) async -> Bool {
        do {
            _ = try await api.createAssistantReport(
                messageID: messageID, reason: reason, note: note)
            return true
        } catch {
            return false
        }
    }

    /// Apply one block or unblock — the `member_blocked` frame, and the
    /// optimistic write behind the Block button.
    func applyBlock(userID: Int64, blocked: Bool) {
        let existing = try? modelContext.fetch(
            FetchDescriptor<BlockEntity>(predicate: #Predicate { $0.userID == userID })
        ).first
        if blocked {
            if existing == nil { modelContext.insert(BlockEntity(userID: userID)) }
            blockedUserIDs.insert(userID)
            // "For the blocker that chat is not merely unlisted; it is gone
            // from every path they can reach it by" (protocol.md, "Blocking
            // a member"). The server already refuses every request in it
            // with `blocked`, which nothing in this app maps to a message —
            // so a chat left in the store is one the reader can open and
            // then watch fail silently.
            //
            // Only on the way IN. Unblocking does not put it back from
            // here: `GET /chats` does, which is why `unblock` resyncs.
            dropDirectChat(peerUserID: userID)
            withdrawCallDonations(peerUserID: userID)
        } else {
            if let existing { modelContext.delete(existing) }
            blockedUserIDs.remove(userID)
        }
        saveContext()
    }

    /// Retract the call suggestions this app donated about one person.
    ///
    /// iOS only, and not because macOS forgot: `Intents` donation is where
    /// Siri's suggestions and the Phone app's sense of who Family can call
    /// come from, and the Mac has neither surface. Called on BOTH block
    /// paths — the local one and a block made on another device — for
    /// newly-blocked ids only (docs/protocol.md, "Calls").
    private func withdrawCallDonations(peerUserID: Int64) {
        #if os(iOS)
        CallDonation.withdraw(peerUserID: peerUserID)
        #endif
    }

    /// Load the set from the store at launch, before the first sync — so a
    /// cold start offline draws hidden rows hidden rather than briefly
    /// showing everything.
    func loadBlocksFromStore() {
        guard let rows = try? modelContext.fetch(FetchDescriptor<BlockEntity>()) else { return }
        blockedUserIDs = Set(rows.map(\.userID))
    }

    /// Apply a `family_owner` frame: the named user is the family's owner
    /// from now on.
    ///
    /// Both halves matter. The roster row is what the members list draws
    /// its "Owner" badge from, and the session's `role` is what unlocks
    /// the owner-only screens — a client that has just been handed the
    /// family would otherwise wait for its next `GET /me` to find out.
    private func applyFamilyOwner(familyID: Int64, userID: Int64) {
        // A frame about a family this device is not in is not ours to
        // apply; ignore it rather than rewriting a roster with it. Applied
        // to THAT family — the owner of one family is nobody's owner in
        // another (docs/protocol.md, "Several families").
        if let families = session?.families, !families.isEmpty,
           !families.contains(where: { $0.id == familyID }) { return }
        let familyKey = familyKey(named: familyID)
        if let locals = try? modelContext.fetch(FetchDescriptor<MemberEntity>()) {
            for local in locals where !local.accountDeleted {
                var roles = local.familyRoles
                if local.userID == userID {
                    roles[familyKey] = "owner"
                } else if roles[familyKey] == "owner" {
                    roles[familyKey] = "member"
                } else if roles.isEmpty, local.role == "owner" {
                    // A row from before several families: its role was this
                    // family's.
                    local.role = "member"
                }
                if roles != local.familyRoles { local.familyRoles = roles }
                local.project(onto: currentFamilyKey)
            }
        }
        saveContext()
        session?.applyFamilyOwner(familyID: familyID, userID: userID)
    }

    private func upsertMember(
        userID: Int64,
        username: String,
        displayName: String,
        role: String,
        avatarVersion: Int64,
        /// Doubly wrapped, and not for fun: `.none` means the caller was
        /// never told anything about a birthday and the stored one must
        /// survive, while `.some(nil)` means the roster says there is
        /// none. The `member_joined` frame carries no birthday at all
        /// (protocol.md, "Server → client"), so a member who leaves and
        /// rejoins would otherwise lose theirs to a frame that never
        /// mentioned it — the same "absent fields never wipe" rule the
        /// reaction upsert follows.
        birthday: BirthdayDTO?? = .none,
        /// The family whose roster says so; the one on screen when nil.
        familyKey: Int64? = nil,
        /// The owner's `password_reset` for this member, doubly wrapped for
        /// the birthday's reason: `.none` was never told, `.some(nil)` is a
        /// read that does not carry it (a member's, or an older server's).
        passwordReset: Bool?? = .none,
        /// True when `role` is a DEFAULT rather than something the server
        /// said — a `member_joined`, which carries no role. It then applies
        /// only to a row new to this family's roster; one already on it
        /// keeps the role it holds, so a frame can never demote an owner.
        /// A roster read says the role outright and leaves this false.
        keepsHeldRole: Bool = false
    ) {
        let familyKey = familyKey ?? currentFamilyKey
        let member: MemberEntity
        if let existing = fetchMember(userID) {
            // Deletion is one-way and ids are never reused, so a live
            // roster entry for a tombstoned row can only be a response
            // that was already in flight when the account went. Applying
            // it would put the person's real name and picture back on a
            // row whose whole job is that they are gone.
            guard !existing.accountDeleted else { return }
            existing.username = username
            existing.displayName = displayName
            existing.isCurrentUser = userID == currentUserID
            existing.avatarVersion = avatarVersion
            if let birthday {
                existing.birthdayMonth = birthday?.month
                existing.birthdayDay = birthday?.day
            }
            member = existing
        } else {
            member = MemberEntity(
                userID: userID,
                username: username,
                displayName: displayName,
                role: role,
                isCurrentUser: userID == currentUserID,
                avatarVersion: avatarVersion,
                birthday: birthday ?? nil)
            modelContext.insert(member)
        }
        // On THIS family's roster, in this role; `role` and `hasLeft` are
        // then the projection onto the family on screen.
        var roles = member.familyRoles
        if !keepsHeldRole || roles[familyKey] == nil { roles[familyKey] = role }
        if roles != member.familyRoles { member.familyRoles = roles }
        if let passwordReset {
            var denied = Set(FamilyIDList.decode(member.passwordResetDeniedText))
            if passwordReset == false { denied.insert(familyKey) } else { denied.remove(familyKey) }
            let text = FamilyIDList.encode(denied.sorted())
            if member.passwordResetDeniedText != text { member.passwordResetDeniedText = text }
        }
        member.project(onto: currentFamilyKey)
        saveContext()
    }

    /// Write a birthday onto a roster row after this device edited one.
    ///
    /// There is no `member_updated` frame and no push for a birthday
    /// (protocol.md, "Birthdays") — every other device learns it on its
    /// next resync — so the device that made the change is the only one
    /// that can show it now, and it has the new value in hand.
    func applyMemberBirthday(userID: Int64, birthday: BirthdayDTO?) {
        guard let member = fetchMember(userID) else { return }
        member.birthdayMonth = birthday?.month
        member.birthdayDay = birthday?.day
        saveContext()
    }

    // MARK: - Fetch helpers

    /// The kind of a chat this device holds — `"family"`, `"direct"`, `"ai"`
    /// or `"group"` — or nil when it holds no such chat. For the one rule that
    /// needs it from inside a bubble, which knows its chat only by id:
    /// whether "Show Text" is offered under a recording (`TranscriptDoor`).
    func chatKind(of chatID: Int64) -> String? {
        fetchChat(chatID)?.kind
    }

    private func fetchChat(_ chatID: Int64) -> ChatEntity? {
        var descriptor = FetchDescriptor<ChatEntity>(predicate: #Predicate { $0.chatID == chatID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func fetchMember(_ userID: Int64) -> MemberEntity? {
        var descriptor = FetchDescriptor<MemberEntity>(predicate: #Predicate { $0.userID == userID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    func fetchMessage(localID: String) -> MessageEntity? {
        // Inside `applyPage`, a key the page prefetched is answered from it
        // — including "not held", which is as authoritative as the query.
        if let page = pageLookup, page.covers(localID: localID) {
            return page.row(localID: localID)
        }
        var descriptor = FetchDescriptor<MessageEntity>(predicate: #Predicate { $0.localID == localID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    /// By server id, regardless of localID prefix: a reaction can target
    /// a message we sent (a "c:" row that has since gained its serverID)
    /// just as well as one first seen from the server ("s:" row).
    private func fetchMessage(serverID: Int64) -> MessageEntity? {
        let target: Int64? = serverID
        var descriptor = FetchDescriptor<MessageEntity>(predicate: #Predicate { $0.serverID == target })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func fetchMessage(clientMsgID: String, chatID: Int64) -> MessageEntity? {
        if let page = pageLookup, page.covers(clientMsgID: clientMsgID, chatID: chatID) {
            return page.row(clientMsgID: clientMsgID, chatID: chatID)
        }
        let target: String? = clientMsgID
        var descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { $0.clientMsgID == target && $0.chatID == chatID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func fetchMessage(clientMsgID: String) -> MessageEntity? {
        let target: String? = clientMsgID
        var descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { $0.clientMsgID == target })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func localCursors() -> [Int64: Int64] {
        guard let chats = try? modelContext.fetch(FetchDescriptor<ChatEntity>()) else { return [:] }
        return Dictionary(uniqueKeysWithValues: chats.map { ($0.chatID, $0.maxServerMessageID) })
    }

    private func localReactionCursors() -> [Int64: Int64] {
        guard let chats = try? modelContext.fetch(FetchDescriptor<ChatEntity>()) else { return [:] }
        return Dictionary(uniqueKeysWithValues: chats.map { ($0.chatID, $0.maxReactionSeq) })
    }

    /// chatID → stored maxEditSeq, for planning the edit catch-up.
    private func localEditCursors() -> [Int64: Int64] {
        let chats = (try? modelContext.fetch(FetchDescriptor<ChatEntity>())) ?? []
        return Dictionary(uniqueKeysWithValues: chats.map { ($0.chatID, $0.maxEditSeq) })
    }

    /// chatID → stored maxPollSeq, for planning the poll catch-up.
    private func localPollCursors() -> [Int64: Int64] {
        let chats = (try? modelContext.fetch(FetchDescriptor<ChatEntity>())) ?? []
        return Dictionary(uniqueKeysWithValues: chats.map { ($0.chatID, $0.maxPollSeq) })
    }

    // MARK: - Applying a page

    /// The rows one page's dedup lookups will ask for, fetched up front.
    ///
    /// `upsert` asks the store up to two questions per row before it writes
    /// anything — "do I hold this client id in this chat?" and "do I hold
    /// `s:<id>`?" — and the first is a scan, because `clientMsgID` has no
    /// index (a `#Index` needs iOS 18). Measured on a Mac over a 5,000-row
    /// chat: a third of a millisecond each, so a hundred-row page spent more
    /// time asking than writing, and a phone spends longer. Here both are
    /// asked ONCE for the whole page — one query whose rows are a superset of
    /// every row the per-row helpers could find (`makePageLookup` has the
    /// argument) — and answered from memory.
    ///
    /// A key the page did not prefetch falls through to the ordinary query,
    /// so nothing outside the page can be answered wrongly; and a row the
    /// page itself inserts is added as it is inserted, so two copies of one
    /// message in one page still dedup exactly as they did.
    private final class PageLookup {
        private let localIDs: Set<String>
        private let clientKeys: Set<String>
        private var byLocalID: [String: MessageEntity] = [:]
        private var byClientKey: [String: MessageEntity] = [:]

        init(localIDs: Set<String>, clientKeys: Set<String>, rows: [MessageEntity]) {
            self.localIDs = localIDs
            self.clientKeys = clientKeys
            for row in rows { noteInserted(row) }
        }

        private static func clientKey(_ clientMsgID: String, _ chatID: Int64) -> String {
            "\(chatID)|\(clientMsgID)"
        }

        func covers(localID: String) -> Bool { localIDs.contains(localID) }

        func covers(clientMsgID: String, chatID: Int64) -> Bool {
            clientKeys.contains(Self.clientKey(clientMsgID, chatID))
        }

        func row(localID: String) -> MessageEntity? { byLocalID[localID] }

        func row(clientMsgID: String, chatID: Int64) -> MessageEntity? {
            byClientKey[Self.clientKey(clientMsgID, chatID)]
        }

        /// Index a row under both keys. The FIRST row seen for a key keeps
        /// it, as `fetchLimit = 1` kept whichever came first.
        func noteInserted(_ row: MessageEntity) {
            if byLocalID[row.localID] == nil { byLocalID[row.localID] = row }
            if let clientMsgID = row.clientMsgID {
                let key = Self.clientKey(clientMsgID, row.chatID)
                if byClientKey[key] == nil { byClientKey[key] = row }
            }
        }
    }

    /// Set only while `applyPage` runs — synchronously, on the main actor,
    /// with no suspension inside — so no other path can ever see it.
    private var pageLookup: PageLookup?

    /// Apply a page of messages with its dedup lookups prefetched
    /// (`PageLookup`). If the prefetch itself fails, the page is applied
    /// exactly as before, one query per lookup.
    private func applyPage(_ page: [MessageDTO], _ apply: (MessageDTO) -> Void) {
        pageLookup = makePageLookup(page)
        defer { pageLookup = nil }
        for dto in page { apply(dto) }
    }

    private func makePageLookup(_ page: [MessageDTO]) -> PageLookup? {
        // One chat per page, which every caller's endpoint guarantees; a
        // mixed page (none exists) simply goes row by row.
        guard page.count > 1, let chatID = page.first?.chatID,
              page.allSatisfy({ $0.chatID == chatID }),
              let low = page.map(\.id).min(), let high = page.map(\.id).max()
        else { return nil }
        let localIDs = Set(page.map { "s:\($0.id)" })
        // An EMPTY client id is left to the ordinary query, exactly as typed.
        let clientKeys = Set(page.compactMap { dto -> String? in
            guard let clientMsgID = dto.clientMsgID, !clientMsgID.isEmpty else { return nil }
            return "\(chatID)|\(clientMsgID)"
        })
        // ONE query covers both lookups, built only from predicate forms this
        // file already relies on (no `contains` over an optional column,
        // which SwiftData can refuse with an exception no `try` catches):
        //
        //   - `s:<id>` is only ever written on a row whose server id IS that
        //     id, so every such row of the page lies in its id range;
        //   - a row holding one of the page's client ids is either still
        //     pending (no server id yet) or already carries the server id
        //     the server gave that client id — the same message, in range.
        //     A retried send is answered with the ORIGINAL message
        //     (docs/protocol.md, "Dedup": `(chat_id, sender, client_msg_id)`
        //     is unique), so no other server id can carry it. The one row
        //     this could miss is another SENDER's with the same random UUID,
        //     which the per-row lookup would have wrongly reconciled into.
        //
        // Rows in range that the page does not name come back too and are
        // simply never asked about.
        let descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { message in
                message.chatID == chatID
                    && (message.serverID == nil
                        || ((message.serverID ?? 0) >= low && (message.serverID ?? 0) <= high))
            })
        do {
            let rows = try modelContext.fetch(descriptor)
            return PageLookup(localIDs: localIDs, clientKeys: clientKeys, rows: rows)
        } catch {
            AppLog.sync.error("Page prefetch failed, applying row by row: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func saveContext() {
        do {
            try modelContext.save()
        } catch {
            AppLog.sync.error("ModelContext save failed: \(String(describing: error))")
        }
        refreshUnreadBadge()
    }

    /// The one save after a page applied with `saves: false`. An empty page
    /// changed nothing and costs nothing.
    private func savePage(_ count: Int) {
        guard count > 0 else { return }
        saveContext()
    }

    /// The number the icon should be showing, according to the store alone.
    ///
    /// Needs no network and no push — which is the point: it is the only
    /// answer that exists on a device that cannot reach the server, and the
    /// answer the app takes over with the moment it starts running
    /// (UnreadBadge's header has the split).
    func storedUnreadTotal() -> Int {
        let chats = (try? modelContext.fetch(FetchDescriptor<ChatEntity>())) ?? []
        return UnreadBadge.total(unreadCounts: chats.map(\.unreadCount))
    }

    /// How many messages in this chat are unread by this reader — inbound
    /// only, and strictly above the marker.
    ///
    /// Inbound only because your own messages are not unread to you, and
    /// strictly above because the marker names the last message READ rather
    /// than the first unread. A message this device holds without a server id
    /// is one it is still sending, which is likewise not unread to its own
    /// author.
    ///
    /// The mirror of Android's `MessageDao.countInboundAfter`, and it exists
    /// for the one caller that needs a recount rather than a reset: a `read`
    /// frame from this person's OTHER device may name a marker part-way up
    /// the chat, where `markRead`'s "set it to zero" would be wrong.
    private func inboundCount(chatID: Int64, after marker: Int64) -> Int {
        let me = currentUserID
        let descriptor = FetchDescriptor<MessageEntity>(
            predicate: #Predicate { message in
                message.chatID == chatID
                    && message.senderID != me
                    && (message.serverID ?? 0) > marker
            })
        return (try? modelContext.fetchCount(descriptor)) ?? 0
    }

    /// Push the total unread onto the app icon.
    ///
    /// Hung off `saveContext` rather than off each of the three places that
    /// write `unreadCount` — the live +1, `markRead`'s reset, and the
    /// server-authoritative overwrite on resync — because every one of them
    /// has to persist, so this is the one seam none of them can skip. A
    /// family has a handful of chats, so summing them is cheaper than
    /// keeping a running total correct across those three paths.
    ///
    /// Internal rather than private for exactly one other caller: RootView
    /// calls it once at launch, because until something saves, this app has
    /// not touched the icon at all and it is still showing whatever the last
    /// push left there — or, on the Mac, nothing.
    func refreshUnreadBadge() {
        UnreadBadge.show(storedUnreadTotal())
    }

}

// MARK: - Call signalling

extension ChatSyncCoordinator: CallSignaling {
    /// The socket is private on purpose — nothing else in the app sends a
    /// frame — so the call machine goes through this one door. Throws when
    /// the socket is not connected: a call cannot be placed over REST, and
    /// the manager shows that as a failure rather than waiting.
    func sendCallFrame(_ frame: ClientFrame) async throws {
        try await socket.send(frame)
    }
}

/// Why an edit didn't land, in the words the composer says it with.
nonisolated enum EditRefusal: Equatable, Sendable {
    /// `message_too_long`: a server configured below the 4000 the composer
    /// already holds the draft to.
    case tooLong
    /// The message is gone, or is no longer this member's to change.
    case gone
    /// The request never reached the server.
    case unreachable
    case other

    init(_ error: Error) {
        switch error {
        case APIError.transport:
            self = .unreachable
        case APIError.conflict(let code, _) where code == "message_too_long":
            self = .tooLong
        case APIError.notFound, APIError.forbidden:
            self = .gone
        case APIError.conflict(let code, _) where code == "not_message_author" || code == "message_not_found":
            self = .gone
        default:
            self = .other
        }
    }

    var notice: String {
        switch self {
        case .tooLong: String(localized: "The edit is longer than this server allows.")
        case .gone: String(localized: "That message can't be edited any more.")
        case .unreachable: String(localized: "Can't reach the server. Check your connection.")
        case .other: String(localized: "Couldn't save the edit. Try again.")
        }
    }
}
