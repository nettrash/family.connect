//
//  MacConversationView.swift
//  FamilyConnect
//
//  One chat's thread on the Mac.
//
//  This used to say the Mac needed none of the phone's scroll-anchoring
//  apparatus, because a Mac window does not resize under a keyboard. The
//  premise was true and the conclusion was wrong, in two ways that showed
//  up as two different bugs:
//
//  1. A Mac window DOES resize — every time the sidebar is toggled, by the
//     240–380pt of the sidebar's width. A ScrollView keeps a point offset
//     across that, not a message, so the thread came back at the wrong
//     place.
//  2. An UNBOUNDED LazyVStack inside a ScrollView is not lazy where it
//     matters. Asking the scroll view for its height walks the whole
//     nested ForEach to estimate every row, and SwiftUI's own
//     `LazyLayoutViewCache.signalPrefetch` schedules another transaction
//     from inside that pass — so with a long thread the update never
//     converges. Two captured hang reports show 36 of 38 main-thread
//     samples inside `LazyStack.measureEstimates`, with an animation
//     demanding a fresh layout on every display frame. That is the
//     beachball, and it needed a Force Quit.
//
//  So the Mac now renders the same BOUNDED, NON-LAZY window the phone
//  does — real heights, an exact bottom anchor, every id a valid scroll
//  target — grown by a top sentinel, locally first and then over the
//  network. It keeps a bottom sentinel too, which is both the truth about
//  whether the reader is at the bottom and the target to put them back
//  there after a resize.
//
//  Sending: Return sends, Shift-Return makes a new line, which is what
//  every Mac chat app does and what a hardware keyboard makes possible.
//
//  Voice messages (#79, Phase 1): with nothing typed or staged the Send
//  button is a microphone. A click records hands-free and the same button
//  sends it; the recording row takes the field's place; Esc stops into
//  review; File ▸ Record Voice Message (⌥⌘R) records, or stops into review.
//  Return never records — it is the slot only while there is something to
//  send, save, or stop (MacRecordSendSlot, MacVoiceCommands).
//
//  Attachments render through the SAME AttachmentStore the phone uses;
//  only the picker differs (an open panel rather than PhotosPicker).
//

#if os(macOS)

import AppKit
import PhotosUI
import SwiftData
import SwiftUI

struct MacConversationView: View {
    let chatID: Int64
    /// In a window of its own ("Open in New Window") rather than the main
    /// window's detail pane. A name clicked there opens its chat in another
    /// window: the main window's selection, which is all a route changes,
    /// may be hidden behind this one or closed (#213).
    let isStandalone: Bool
    /// Put the cursor in the composer as the chat opens (m20): a chat
    /// clicked in the sidebar, chosen from New Chat, opened from a banner or
    /// in a window of its own is one to type into, and the field had to be
    /// clicked first. Not when the sidebar's arrow keys arrived here — see
    /// MacChatView.keyboardSelectedChatID.
    let focusesComposerOnOpen: Bool

    @Environment(ChatSyncCoordinator.self) private var coordinator

    /// For `callsEnabled` — whether this server rings anybody at all.
    @Environment(AppSession.self) private var session
    @Environment(CallManager.self) private var calls
    /// Watched only for `generation`: a card landing grows a bubble, and a
    /// bubble growing above the viewport moves everything below it.
    @Environment(LinkPreviewLoader.self) private var previewLoader
    /// `.key` when this window is the frontmost one. With several
    /// conversation windows open, this is what decides which chat is the
    /// one in front of the user — one of the three facts that make a chat
    /// READ (ChatPresence), and on its own not enough to read anything.
    @Environment(\.controlActiveState) private var windowActivation
    /// The window's round-video recorder (#79, Phase 3), over the window's
    /// root — the sidebar included (S8.3).
    @Environment(VideoMessagePresenter.self) private var videoRecorder: VideoMessagePresenter?
    @Query private var messages: [MessageEntity]
    @Query private var chats: [ChatEntity]
    @Query private var members: [MemberEntity]

    @State private var draft = ""
    /// The open-polls surface, reached from this conversation's toolbar.
    @State private var showsOpenPolls = false
    /// The chain open on its own sheet (docs/protocol.md, "Threads").
    @State private var threadTarget: ThreadTarget?
    /// This conversation's size, which the thread sheet takes its own from
    /// (#137 m14, MacSheetSize.thread).
    @State private var conversationSize: CGSize = .zero
    @State private var isSending = false
    /// The one line this composer uses to say what it is doing or what
    /// went wrong.
    ///
    /// A VALUE rather than a bare String, and that is the fix for a real
    /// asymmetry with the phone: this line carried progress AND errors —
    /// media errors, paste errors, location errors — with no way to
    /// dismiss any of them, so a failed paste sat above the field for the
    /// rest of the conversation until some other door happened to
    /// overwrite it. The phone's strip has always offered Dismiss on a
    /// failure and only on a failure; knowing which kind this is, is what
    /// lets this one do the same.
    @State private var mediaNotice: Notice?
    /// Every preparation in flight, so that one can be stopped — by the
    /// notice's Cancel, or by this conversation going away. The phone's
    /// `preparations`, for the phone's reason: since issue #74 preparing a
    /// video is a transcode, and nothing could stop one.
    @State private var preparations: [UUID: Task<Void, Never>] = [:]
    /// Prepared and waiting for Send — up to StagedAttachment.maxPerMessage
    /// items, in the order staged, which is the order the message will
    /// carry. The Mac used to have no staging step at all — every door
    /// sent the moment it had bytes — and paste forced the question,
    /// because a paste that sent by itself would be a trap. Now every
    /// attachment door APPENDS here first, which is also what lets a
    /// caption be written while looking at the things.
    @State private var staged: [StagedAttachment] = []
    /// "Photo or Video" (#78): the system photo picker, the phone's own
    /// modifier, and what it handed over until `stagePickedMedia` has it.
    @State private var showPhotoPicker = false
    @State private var pickedMedia: [PhotosPickerItem] = []
    /// The message being answered, while the composer is primed.
    @State private var replyDraft: ReplyToDTO?
    /// What the message being replied to carries, looked up once per reply
    /// target — the family composer's picture strip reads it
    /// (`mentionPictureNotice`), and the phone's reason applies here too.
    @State private var quotedAttachments: [AttachmentDTO] = []
    /// Live height of the composer, watched for the same reason the phone
    /// watches its input bar: the thread and the composer are siblings in
    /// one VStack, so anything that GROWS the composer — a reply banner, an
    /// edit banner, the recording row, a draft wrapping to another line —
    /// shrinks the thread's viewport under content that does not move, and
    /// the newest message slides away behind it.
    @State private var composerHeight: CGFloat = 0
    /// How the composer was primed, and what the reader could see the
    /// moment it happened — nil when nothing is primed.
    ///
    /// Captured in `beginReply` and `beginEdit`, BEFORE either banner
    /// exists, and that is the whole trick: growing the composer takes the
    /// bottom sentinel out of the viewport, so by the time the height
    /// change lands `isPinnedToBottom` has already flipped to false and can
    /// no longer answer "were they at the bottom a moment ago?". Without
    /// it, priming the composer from an old message throws the reader to
    /// the newest one — away from the very message they are answering or
    /// rewriting. Same reason as the phone's flag.
    ///
    /// A VALUE rather than a Bool because the Bool was set at only one of
    /// the two doors: `beginReply` captured it and `beginEdit` did not, so
    /// editing a message from last week yanked the thread to the bottom
    /// while the author was typing into it. Constructing this is the only
    /// way to prime the composer, and it takes the answer as an argument,
    /// so a third kind of banner cannot forget it either.
    @State private var composerPriming: ComposerPriming?
    /// The sticker being shown larger (docs/protocol.md, "Tapping one shows
    /// it larger").
    @State private var viewingSticker: AttachmentDTO?
    /// The message being rewritten; mutually exclusive with a reply, the
    /// same rule the phone has — you are answering or rewriting, not both.
    @State private var editTarget: (messageID: Int64, original: String)?
    /// An edit on its way: Return again would send it twice.
    @State private var editInFlight = false
    /// Whether a chat with nothing cached has had its first page answered,
    /// and whether that failed: until then it is not "No messages yet",
    /// and after a failure it is not either (#213).
    @State private var firstPageLoaded = false
    @State private var firstPageFailed = false
    @Environment(\.openWindow) private var openWindow
    @FocusState private var composerFocused: Bool
    /// The voice half of the composer (#79, Phase 1): the recorder, the
    /// shared rules and the reducer's state — the phone's VoiceComposer,
    /// driven by a click where the phone has a finger (S8.3). Its `id` is
    /// this composer's name to the app's one-recording rule
    /// (VoiceRecordingArbiter), stable for the life of the view: one
    /// recording at a time across every window.
    @State private var voice = VoiceComposer()
    /// Where this conversation lies in the window, for the video recorder
    /// (S3.3).
    @State private var conversationFrame: CGRect?
    /// When the video button last appeared (S1.1, S1.4).
    @State private var videoDoorShownAtMS: UInt64 = 0
    /// A line the voice flow shows — "That recording was too short.",
    /// "Recording stopped at five minutes." (S2.5) — and when it goes again.
    @State private var voiceHint: RecordGesture.Hint?
    @State private var voiceHintToken = UUID()
    /// Return, once per key press: the field's `onSubmit` and the slot's
    /// shortcut can both see one press (MacReturnKey).
    @State private var returnKey = MacReturnKey()
    /// The window this conversation is drawn in, so minimising THAT window
    /// stops its recording and minimising another does not (S4).
    @State private var hostWindow = MacWindowBox()
    /// True while the poll form is up. A sheet, sized in the view itself:
    /// a macOS sheet cannot be resized by the person using it.
    @State private var showPollComposer = false
    /// The consent screen, and the send it interrupted (protocol.md,
    /// "Consenting to the assistant"). The draft is left as typed while it
    /// is up, so agreeing finishes the send rather than asking for it
    /// again — the phone's arrangement.
    @State private var showAssistantConsent = false
    @State private var afterAssistantConsent: (() -> Void)?
    /// Owned by the window rather than by a row, which scrolls away.
    @State private var reportTarget: ReportTarget?
    /// A message's words on their way to the family's facts (#167).
    @State private var addingFact: FamilyFactDraft?
    /// The assistant reply being reported, if any — its own target, because
    /// it goes to its own endpoint and its own reader (docs/protocol.md,
    /// "Reporting the assistant").
    @State private var assistantReportTarget: AssistantReportTarget?
    /// One fix, on demand — never a running location service.
    @State private var locationProvider = LocationProvider()
    /// A drag is over this window and would be accepted. Drawn, because a
    /// drop target that gives no feedback is one nobody discovers: the
    /// pointer says "copy" over every window on the Mac, so only the window
    /// itself can say that THIS one will take it.
    @State private var isDropTargeted = false

    /// What the composer is saying above the field.
    ///
    /// Three cases, because they are different things to look at and
    /// different things to do about them: progress goes away by itself when
    /// the work finishes, a failure does not go away at all until somebody
    /// is done reading it, and a save (#183) says so for a few seconds with
    /// the way to the file.
    enum Notice: Equatable {
        /// Something is running. Cleared by whatever is running.
        case busy(String)
        /// Something went wrong, and it is on screen until dismissed.
        case failed(String)
        /// An attachment was saved here: "Saved", with Show in Finder.
        case saved(URL)
        /// Something from a message's menu went through — "Report sent." —
        /// said for a moment (#213).
        case done(String)

        var text: String {
            switch self {
            case .busy(let text), .failed(let text), .done(let text): return text
            case .saved: return String(localized: "Saved")
            }
        }

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    /// Side of the attach and send buttons — one box for both, so they sit
    /// level. Matches the composer's one-line height.
    private let composerControl: CGFloat = 24

    /// How many of the locally cached messages are RENDERED.
    ///
    /// The whole cure for the hang. See the header: an unbounded lazy stack
    /// estimates every row's height on every layout negotiation and never
    /// settles. A bounded window in a plain VStack has real heights, costs
    /// a page of rows to lay out, and makes every id a scroll target.
    @State private var visibleCount = MacConversationView.windowStep
    /// True while the newest message is on screen. Ground truth from the
    /// bottom sentinel's geometry, not from a guess about scroll offset.
    @State private var isPinnedToBottom = true
    /// False until the opening routine has finished placing the thread —
    /// the phone's flag, which this window did not have, and its absence
    /// was the single thing most likely to defeat an anchored open here.
    ///
    /// Two jobs, and both matter:
    ///
    /// 1. NOTHING IS READ WHILE IT IS FALSE. Every publication of presence
    ///    goes through `publishPresence`, which ANDs the sentinel's answer
    ///    with this. Until now the Mac's opening position was accidental:
    ///    `isPinnedToBottom` starts optimistically `true` (so the first pin
    ///    has a target), the opening routine passed a hard-coded `false`
    ///    for the claim, and every OTHER publication in between — the
    ///    sentinel's own first geometry, a window becoming key, a message
    ///    arriving — believed the optimistic guess. The server's read
    ///    marker is monotonic, so believing it once is permanent and
    ///    reaches every device the person owns.
    /// 2. It is what re-arms the pin hooks, so an open that deliberately
    ///    lands in history is not immediately undone by one of them.
    @State private var hasSettled = false
    /// Where this open landed, decided ONCE before the first scroll and
    /// never recomputed — the phone's `openAnchor`, same reasons (see
    /// UnreadAnchor's header: both inputs move while the reader reads).
    @State private var openAnchor: OpenAnchor?
    /// The row a quote jump just landed on, tinted briefly so the eye
    /// finds it in a wall of text — the phone's flag, same fade.
    @State private var highlightedMessageID: String?
    /// Quote peeks, keyed by host + level. See MacMessageRow's props.
    @State private var revealedQuoteIDs: Set<String> = []
    /// Rows peeked at. Owned here rather than by a row for the reason the
    /// quote peeks are: this thread renders a SLIDING SUFFIX that drops old
    /// rows while the reader sits at the bottom, so per-row `@State` dies
    /// in exactly the case the protocol names.
    @State private var revealedMessageIDs: Set<String> = []

    /// The two ways a chat can open. The phone's twin.
    private enum OpenAnchor: Equatable {
        case newest
        case unread(serverID: Int64, count: Int)
    }
    /// The thread's width, watched because the SIDEBAR TOGGLE changes it.
    @State private var threadWidth: CGFloat = 0
    /// Set while an older page is in flight, so the sentinel does not ask
    /// again and the reader sees that something is happening.
    @State private var isLoadingOlder = false
    /// This member pressed Send, and the row it produces has not landed yet.
    ///
    /// The one hook that follows an own send used to INFER this, from
    /// `messages.last?.senderID == coordinator.currentUserID`, and that
    /// answers a different question: "is the newest row mine", not "did I
    /// just send one". The two come apart in this app, in three ways that
    /// all end with Send being pressed and nothing moving:
    ///
    /// - The optimistic row is stamped with THIS Mac's clock
    ///   (`ChatSyncCoordinator.enqueue`) while every acked row carries the
    ///   SERVER's (`upsert`), and the thread sorts on that key — so a
    ///   message somebody else sent a moment earlier can legitimately sort
    ///   after mine, on nothing worse than the two clocks disagreeing.
    /// - In the family chat the assistant answers a mention by streaming a
    ///   row of its own, which then IS the newest one.
    /// - Media and location travel through an upload first, so the row
    ///   appears seconds after the click, by which time anything may have
    ///   arrived.
    ///
    /// Declared at the door instead, where the answer is not in doubt, and
    /// spent by the arrival it was declared for. It is deliberately NOT
    /// `isPinnedToBottom`: that is an observation about the viewport, and
    /// every send spoils it before this can be read (see `ComposerPriming`
    /// for the same trap on the composer's side).
    @State private var owesSendPin = false

    /// Rows per window, and per widening step. The phone's number, for the
    /// same reasons — big enough that scrolling rarely reaches the top
    /// sentinel, small enough that laying all of it out is cheap.
    private static let windowStep = 60
    /// Most rows rendered at once. The stack is NON-lazy, so this is a real
    /// bound on main-thread layout work rather than a hint — which is the
    /// whole reason the window exists. Roughly five pages: far more history
    /// than a reader scrolls back through in one sitting, and still cheap
    /// enough to lay out. The phone caps its own jump window the same way.
    private static let maxWindow = 300
    /// Rows kept ABOVE a jumped-to message. Enough that the target does
    /// not land against the top sentinel, whose appearance fires a history
    /// page whose own restore scroll would fight the jump — the phone's
    /// number, from the same shared source.
    private static let jumpMargin = UnreadAnchor.margin
    /// The bottom sentinel's scroll id. A constant rather than the last
    /// message's, because aiming a pin at the last BUBBLE parks the row
    /// just off-screen and then reads as unpinned.
    private static let bottomAnchor = "mac-thread-bottom"


    init(chatID: Int64, isStandalone: Bool = false, focusesComposerOnOpen: Bool = true) {
        self.chatID = chatID
        self.isStandalone = isStandalone
        self.focusesComposerOnOpen = focusesComposerOnOpen
        _messages = Query(
            filter: #Predicate<MessageEntity> { $0.chatID == chatID },
            sort: [SortDescriptor(\MessageEntity.createdAt), SortDescriptor(\MessageEntity.localID)])
        _chats = Query(filter: #Predicate<ChatEntity> { $0.chatID == chatID })
    }

    private var chat: ChatEntity? { chats.first }

    /// The family chat or a group — the surface they share: sender names,
    /// member mentions, polls, `@ai`, and no "seen" tick, because the
    /// marker there is a max over N members and means nobody (`ChatRules`,
    /// `MessagePresentation.isRead`; docs/protocol.md, "Groups").
    private var isFamilyOrGroup: Bool { ChatRules.isFamilyOrGroup(chat?.kind) }


    // MARK: - Member mentions (docs/protocol.md, "Mentioning a member")

    /// Everybody a mention may name: the current roster, by the name the
    /// app calls them — in a group, only its own members (`ChatRules`).
    private var mentionRoster: [MentionDTO] {
        ChatRules.mentionRoster(
            members.filter { !$0.hasLeft && !$0.accountDeleted }
                .map { MentionDTO(userID: $0.userID, name: $0.resolvedDisplayName) },
            kind: chat?.kind,
            groupMemberIDs: chat?.groupMemberIDs ?? [])
    }

    /// What the strip offers for the prefix being typed: never the reader
    /// themself, never the blocked, and never the assistant — which is not
    /// in the roster and has its own button.
    #if DEBUG
    /// The Mac App Store capture's one-screen-per-launch hook
    /// (MacScreenshotRoute): the sheets over a conversation, which only this
    /// view can raise. Does nothing without `-v1.showScreen`, which no
    /// Release build can be given.
    @MainActor
    private func presentScreenshotRoute() async {
        switch MacScreenshotRoute.requested {
        case .polls:
            showsOpenPolls = true
        case .thread:
            // WAITS for the chain, because this runs on a cold launch: the
            // cache is empty until the first sync lands, and a chat with no
            // rows yet has no answered message to open. Ten seconds is far
            // longer than the fixture takes and still finite, so a capture
            // against a server with no thread fails as an empty sheet
            // rather than hanging.
            for _ in 0..<20 {
                // The NEWEST answered message, which is the chip a person
                // would click.
                let root = messages
                    .filter { $0.chatID == chatID && $0.replyCount > 0 }
                    .max { ($0.serverID ?? 0) < ($1.serverID ?? 0) }
                if let rootID = root?.serverID {
                    threadTarget = ThreadTarget(chatID: chatID, rootID: rootID)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        case .family, .board, .settings, .none:
            break
        }
    }
    #endif

    /// The phone's strip: the assistant FIRST where it is offered (#106),
    /// then the roster less the reader and the blocked.
    private func mentionCandidates(matching query: String) -> [MentionSuggestion] {
        MemberMentions.suggestions(
            in: mentionRoster, matching: query,
            excluding: coordinator.blockedUserIDs.union([coordinator.currentUserID]),
            assistantName: offersAssistant
                ? (AppSettings.assistantName ?? String(localized: "Assistant")) : nil)
    }

    /// The members the text names, resolved at send — the family chat or a
    /// group only, nil when it names nobody so the wire stays as it was.
    private func resolvedMentions(in body: String) -> [MentionDTO]? {
        guard isFamilyOrGroup else { return nil }
        let found = MemberMentions.resolve(body: body, roster: mentionRoster)
        return found.isEmpty ? nil : found
    }

    /// A tap on a name opens the one-to-one chat with that member — the
    /// reader's own name, a member who has left and a deleted account are
    /// highlighted and not tappable.
    private func openMember(_ userID: Int64) {
        guard userID != coordinator.currentUserID,
              let member = members.first(where: { $0.userID == userID }),
              !member.hasLeft, !member.accountDeleted
        else { return }
        Task {
            do {
                show(chatID: try await coordinator.openDirectChat(with: userID))
            } catch {
                mediaNotice = .failed(ChatSyncCoordinator.openChatFailure(error))
            }
        }
    }

    /// Another chat, where this one is: the main window's selection, or a
    /// window of its own from a window of its own.
    private func show(chatID: Int64) {
        if isStandalone {
            openWindow(id: MacWindow.conversation, value: chatID)
        } else {
            session.pendingPushRoute = .chat(chatID)
        }
    }

    /// A chat with nothing to show: still reading its first page, couldn't
    /// read it, or — only once it has been read — empty (#213).
    @ViewBuilder
    private var emptyThread: some View {
        if !firstPageLoaded {
            ProgressView()
        } else if firstPageFailed {
            ContentUnavailableView {
                Label("Couldn't load the messages", systemImage: "bubble.left.and.exclamationmark.bubble.right")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Retry") {
                    Task {
                        firstPageFailed = await coordinator.loadOlderPage(chatID: chatID) == nil
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "No messages yet",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Say something to get started."))
        }
    }

    /// A report closes its sheet at once; this says how it went.
    private func reportOutcome(sent: Bool) {
        mediaNotice = sent
            ? .done(String(localized: "Report sent."))
            : .failed(String(localized: "Couldn't send the report. Try again."))
    }

    /// The chain this message belongs to, on its own sheet: the root it
    /// names when it is a reply, itself when it is the root.
    private func openThread(of message: MessageSnapshot) {
        guard let serverID = message.serverID else { return }
        threadTarget = ThreadTarget(chatID: chatID, rootID: message.threadRootID ?? serverID)
    }

    /// Extracted from the `.sheet` closure for the reason `ConversationView`
    /// records: these bodies are large, and a conditional builder inline in
    /// one costs more type-checking than a named property.
    @ViewBuilder
    private var openPollsSheet: some View {
        if let chatID = chat?.chatID {
            OpenPollsView(chatID: chatID)
        }
    }

    /// Whether there is somebody to ring from here (docs/protocol.md,
    /// "Voice calls"): a direct chat, on a server that has calls on.
    private var canCall: Bool {
        session.callsEnabled && ChatRules.offersCalls(chat?.kind) && chat?.peerUserID != nil
            // The blocker calling somebody they blocked is refused with
            // `blocked`, so the button does not offer it. Defence in depth
            // behind the direct-chat prune: if the prune landed this is
            // unreachable, and if it did not this stops the one visible
            // refusal.
            && !(chat?.peerUserID.map { coordinator.blockedUserIDs.contains($0) } ?? false)
    }

    private func startCall() {
        guard let chat, let peerUserID = chat.peerUserID else { return }
        calls.startCall(chatID: chat.chatID, peerUserID: peerUserID, video: false)
    }

    private func startVideoCall() {
        guard let chat, let peerUserID = chat.peerUserID else { return }
        calls.startCall(chatID: chat.chatID, peerUserID: peerUserID, video: true)
    }

    /// Is either banner up — a reply being answered or a message being
    /// rewritten? What the priming above lives and dies with.
    private var composerIsPrimed: Bool { replyDraft != nil || editTarget != nil }

    private var avatarVersions: [Int64: Int64] {
        Dictionary(members.map { ($0.userID, $0.avatarVersion) }, uniquingKeysWith: { first, _ in first })
    }

    /// uniquingKeysWith, like `avatarVersions` right above it and like the
    /// phone's twin: `uniqueKeysWithValues` TRAPS on a duplicate key, so a
    /// roster that somehow held two rows for one person would crash the
    /// window rather than name a message twice. This map is read for every
    /// quote author and, now, for every face beside a poll option.
    private var memberNames: [Int64: String] {
        Dictionary(
            members.map { ($0.userID, $0.resolvedDisplayName) },
            uniquingKeysWith: { first, _ in first })
    }

    /// How many people a poll could hear from: the live roster, which is
    /// neither the people who have left nor the accounts that were deleted
    /// — a tally must not go on counting somebody who no longer exists. In a
    /// group, its members (`ChatRules.pollAudience`).
    private var familyMemberCount: Int {
        ChatRules.pollAudience(
            kind: chat?.kind,
            groupMemberIDs: chat?.groupMemberIDs ?? [],
            liveFamilyMembers: members.filter { !$0.hasLeft && !$0.accountDeleted }.count)
    }

    /// "Add to Family Facts" on this message (#167): the phone's rule
    /// (`FamilyFacts.offers`), for somebody who may add a fact in this
    /// family, on their own message (#262) — words, never a recording or a
    /// call record's placeholder.
    private func offersAddFact(_ message: MessageSnapshot) -> Bool {
        FamilyFacts.offers(
            message,
            myID: coordinator.currentUserID,
            serverFacts: AppSettings.assistantFacts,
            isOwner: session.isOwner,
            editors: session.family?.aiFactsEditors ?? "owner")
    }

    var body: some View {
        VStack(spacing: 0) {
            thread
            Divider()
            // Not drawn and not hittable while the window's video recorder
            // is open (decision 41) — the phone's composer showed through
            // its recorder, and the Mac's must not be able to.
            composer
                .hiddenWhileRecorderOpen(recorderOpen)
        }
        // "Connecting…" / "Offline" in a chat's own window, top edge (#137
        // m11): the main window draws it over its detail column, and a
        // window of one chat has no sidebar or detail of anybody else's.
        .safeAreaInset(edge: .top) {
            if isStandalone {
                ConnectionBanner()
            }
        }
        // Narrower than this and a balloon has nowhere to go; the split
        // view honours it too, so the sidebar cannot squeeze the thread.
        .frame(minWidth: 420, minHeight: 320)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { conversationSize = $0 }
        // Files dragged onto the window, which on a Mac is how people move
        // a file into a conversation. The WHOLE window is the target — the
        // thread and the composer both — because the composer is one line
        // tall and a strip that thin is a target nobody hits.
        //
        // `for: URL.self` and not a wider type on purpose. It is the
        // narrowest thing that catches a Finder drag, and it also settles
        // the not-a-file cases by not matching them: dragging selected TEXT
        // out of another app offers `public.utf8-plain-text` and no URL, so
        // this modifier never highlights and never fires, and the drag
        // springs back where it came from. What DOES match and is not a
        // file is a link, and what matches and is not sendable is a folder
        // — DroppedAttachment.decide settles both.
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(2)
                    // Feedback only; the drop is the window's, and a shape
                    // that ate the pointer would be the drop target.
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        // ⌘V, and deliberately NOT a ⌘V keyboard shortcut on a button: a
        // shortcut would outrank the field editor and steal every ordinary
        // text paste. This reaches the view only when the responder chain
        // gets past the composer's field — so words typed into the field
        // still paste as words, and ⌘V anywhere else in the window attaches.
        // The attach menu's Paste is the door that always works.
        //
        // The type list stays as it is. It is a filter on when the command
        // is ENABLED, not a preference order, so widening it to text types
        // would make this fire on every text paste anywhere in the window —
        // including the one the field editor was about to handle correctly.
        // The `_` payload is ignored on purpose: what to do with the
        // clipboard is the rule's answer, not this list's.
        .onPasteCommand(of: ClipboardAttachment.pasteCommandTypes) { _ in
            pasteFromClipboard()
        }
        .sheet(item: $assistantReportTarget) { target in
            AssistantReportSheet(
                target: target,
                onSubmit: { reason, note in
                    assistantReportTarget = nil
                    Task {
                        let sent = await coordinator.reportAssistant(
                            messageID: target.messageID,
                            reason: reason.rawValue,
                            note: note)
                        reportOutcome(sent: sent)
                    }
                },
                onCancel: { assistantReportTarget = nil })
        }
        .sheet(item: $addingFact) { draft in
            FamilyFactAddSheet(draft: draft)
        }
        .sheet(item: $reportTarget) { target in
            ReportSheet(
                target: target,
                onSubmit: { reason in
                    reportTarget = nil
                    Task {
                        let sent = await coordinator.report(
                            reportedUserID: target.senderID,
                            reason: reason.rawValue,
                            messageID: target.messageID)
                        reportOutcome(sent: sent)
                    }
                },
                onCancel: { reportTarget = nil })
        }
        .sheet(isPresented: $showAssistantConsent) {
            AssistantConsentSheet(
                processor: AppSettings.assistantProcessor ?? "",
                familyHistory: session.family?.aiHistory == true,
                familyVision: session.family?.aiVision == true,
                onAgree: { answer in
                    try await session.agreeToAssistant(answer)
                    showAssistantConsent = false
                    let resume = afterAssistantConsent
                    afterAssistantConsent = nil
                    resume?()
                },
                onDecline: {
                    showAssistantConsent = false
                    afterAssistantConsent = nil
                })
        }
        .sheet(isPresented: $showPollComposer) {
            PollComposerView(
                onCreate: { question, options in
                    showPollComposer = false
                    sendPoll(question: question, options: options)
                },
                onCancel: { showPollComposer = false })
        }
        .sheet(item: $viewingSticker) { sticker in
            StickerViewer(attachment: sticker)
        }
        .navigationTitle(chat?.title ?? "")
        .navigationSubtitle(typingLine ?? "")
        .toolbar {
            // This view's own item, so it rides with the conversation
            // whether it is the split view's detail or a window of its own.
            if canCall {
                ToolbarItem {
                    Button {
                        startCall()
                    } label: {
                        Label("Call", systemImage: "phone.fill")
                    }
                    .help("Call \(chat?.title ?? "")")
                    // Nor while a voice message is being recorded in any
                    // window: no recording during a call (#79, S1.7) — nor
                    // while this window's video recorder is open (S8.3).
                    .disabled(!calls.isIdle || VoiceRecordingArbiter.shared.isRecording || recorderOpen)
                }
                // Beside the phone button, behind its own server switch
                // (`video_calls_enabled`, docs/protocol.md, "Video").
                if session.videoCallsEnabled {
                    ToolbarItem {
                        Button {
                            startVideoCall()
                        } label: {
                            Label("Video Call", systemImage: "video.fill")
                        }
                        .accessibilityLabel("Video Call")
                        .help("Video call \(chat?.title ?? "")")
                        .disabled(!calls.isIdle || VoiceRecordingArbiter.shared.isRecording || recorderOpen)
                    }
                }
            }
            // The way back to a decision the family has scrolled past
            // (docs/protocol.md, "Finding the open ones"). The family chat
            // or a group only, because polls exist nowhere else — which is
            // also why this slot was empty here: `canCall` is false in both,
            // so it carried no item at all.
            //
            // The badge counts open polls THIS READER has not voted in
            // (OpenPollsBadge, shared with the phone and mirrored on
            // Android), not all open polls: a count that stays lit after you
            // have answered everything, until somebody else closes them,
            // stops meaning anything within a day.
            if isFamilyOrGroup {
                ToolbarItem {
                    // The phone's button: its own narrow query, counted once
                    // per pass of its own body (OpenPollsToolbarButton).
                    OpenPollsToolbarButton(chatID: chatID) { showsOpenPolls = true }
                        .disabled(recorderOpen)
                }
            }
            // A group's name, members and the admin's controls
            // (docs/protocol.md, "Groups") — where a phone reader taps the
            // title. Its own view, carrying its own sheet.
            if chat?.kind == ChatRules.group {
                ToolbarItem {
                    GroupInfoToolbarButton(chatID: chatID)
                        .disabled(recorderOpen)
                }
            }
        }
        .sheet(isPresented: $showsOpenPolls) { openPollsSheet }
        .sheet(item: $threadTarget) { target in
            // A name clicked in the thread closes it and opens the chat
            // where the thread was — not in a main window that may be
            // behind this one (#213).
            ThreadView(chatID: target.chatID, rootID: target.rootID) { chatID in
                threadTarget = nil
                show(chatID: chatID)
            }
            // As big as the window it hangs from allows (#137 m14) — it was
            // a fixed 520x600 a long reply or a photo could not open out of.
            .frame(
                width: MacSheetSize.thread(in: conversationSize).width,
                height: MacSheetSize.thread(in: conversationSize).height)
        }
        // Presence is ONE value and a Mac can have several conversation
        // windows, so ownership has to be explicit: the frontmost window
        // claims it, and a window only ever releases a claim it still
        // holds. Without that guard, closing one window clears the claim of
        // another that is still on screen — and every message arriving in
        // it starts bumping the unread badge of a chat the user is looking
        // at.
        //
        // Becoming key no longer marks anything read by itself. It used to,
        // and that was the complaint in one sentence: a Mac keeps its
        // socket open in the background, so messages arrive live and light
        // the Dock badge — and clicking the Dock icon to see what arrived
        // destroyed the count in the same gesture. Now focus is only one of
        // the three facts, and the newest message still has to be on screen.
        .onChange(of: windowActivation) { _, _ in
            publishPresence(isAtNewest: isPinnedToBottom)
        }
        // A call rang, started or was placed — its own window opens and this
        // composer stays usable beside it, which is why it matters most
        // here: no recording during a call, in any phase (#79, S1.7, S8.3).
        // A recording stops and is kept, never sent; and whatever of the
        // app's plays, pauses (S4, Decision 23).
        .onChange(of: calls.isIdle) { _, isIdle in
            guard !isIdle else { return }
            voice.interrupt()
            NowPlaying.shared.pauseAll()
        }
        .onAppear {
            // The voice flow's half of the composer, wired before anything
            // can be clicked (#79, Phase 1).
            wireVoice()
            // ⌘Q gives no `onDisappear`: say now how a quit keeps what this
            // composer holds unsent (S4, "A window really closes or the app
            // quits").
            VoiceRecordingArbiter.shared.keepOnQuit(voice.id) { parkOnLeaving() }
        }
        // File ▸ Record Voice Message ⌥⌘R acts on the KEY window's
        // conversation, and is disabled where the microphone is dimmed
        // (S8.3, MacVoiceCommands).
        .focusedSceneValue(\.macVoiceMessage, MacVoiceMessageTarget(
            isEnabled: MacVoiceMenu.isEnabled(slotInputs),
            record: { recordVoiceMessage() },
            offersVideo: roundAvailable,
            videoIsEnabled: MacVoiceMenu.videoIsEnabled(slotInputs, roundAvailable: roundAvailable),
            recordVideo: { openVideoRecorder() }))
        .modifier(VideoPaneReporter(frame: $conversationFrame, presenter: videoRecorder))
        .background(MacHostWindowReader(box: hostWindow))
        .onDisappear {
            coordinator.releasePresence(chatID: chatID)
            // Another chat picked, the window closed (⌘W, the close
            // button): a recording stops and is kept, and a voice note in
            // review goes with it, taking the words in the field as its
            // caption (#79, S2.8, S4) — before the draft is stashed, so a
            // caption that left with its note is not handed back as well.
            parkOnLeaving()
            VoiceRecordingArbiter.shared.forgetOnQuit(voice.id)
            // The sidebar's `.id(selectedChatID)` kills this identity on
            // every chat switch, and the draft with it — parked instead,
            // and handed back when the reader returns.
            ComposerDrafts.stash(draft, for: chatID)
            // A transcode still running belongs to a composer that no
            // longer exists; left alone it would encode to the end and
            // leave its file in tmp.
            cancelPreparations()
        }
        // The suppression ends with the banner it was captured for, and it
        // is cleared HERE rather than beside each of the seven places a
        // reply draft or an edit is dropped (cancel, send, the swap between
        // the two, three handoffs) — an eighth would silently leave the
        // thread refusing to follow new messages for the rest of the
        // session. Keyed on "either banner is up" and not on the reply
        // alone: keyed on the reply, starting an edit FROM a primed reply
        // cleared the priming the edit had just captured.
        .onChange(of: composerIsPrimed) { _, isPrimed in
            if !isPrimed { composerPriming = nil }
        }
        // The share picker chose THIS chat while it was already selected —
        // `.id(selectedChatID)` rebuilds nothing then, so `.task` will not
        // run again and this is what stages the files instead.
        .onChange(of: session.shareImportTarget) {
            consumeShareImport()
        }
    }

    /// Stage files shared into the app, if any are addressed to this
    /// chat. Handed over exactly once and only for the chosen chat, so a
    /// window that merely appears while a share is pending cannot swallow
    /// it. Nothing auto-sends — the files sit staged until Send.
    private func consumeShareImport() {
        guard let urls = session.takeShareImport(for: chatID), !urls.isEmpty else { return }
        prepare {
            // Said when the batch is over, where the next item's `stage`
            // cannot clear it (#252).
            var failures = BatchFailures()
            for (index, url) in urls.enumerated() {
                // Cancelled: the imports not reached yet are nobody's now,
                // and nothing else would ever sweep them.
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    continue
                }
                do {
                    let prepared = try await MediaPrep.prepare(
                        fileAt: url, limit: MediaPrep.sizeLimit, animates: !isAssistantChat)
                    // `prepare` may hand back the source itself (a video
                    // that goes as it is — within the profile, or after a
                    // transcode that failed or did not help); only delete
                    // the import — the whole per-import `fc-shared-<id>`
                    // directory, so no empty husk survives — when a new
                    // file was made from it. (When the source IS the staged
                    // file, its directory lives until the file is consumed.)
                    if prepared.fileURL != url || Task.isCancelled {
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    }
                    // The cap (and its notice) lives in `stage`.
                    if !stageIfWanted(prepared, moreToCome: index < urls.count - 1) {
                        noteRefusal(in: &failures)
                    }
                } catch MediaPrep.PrepError.tooLargeAfterCompression {
                    failures.add(String(localized: "That file is over the 100 MB limit."))
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                } catch {
                    failures.add(String(localized: "Couldn't read that file."))
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
            }
            if let failure = failures.message { preparationFailed(failure) }
        }
    }

    /// Day sections and sender runs, through the SAME rules the phone
    /// uses (MessagePresentation) — a Mac that grouped messages its own
    /// way would show the same conversation with different breaks in it.
    /// The unread divider's placement rides along for the same reason.
    private var sections: [DaySection] {
        // The closure spelling is deliberate — see the phone's twin. So is
        // the quote naming: a reply to a video message says so (#79, S5.7).
        let snapshots = visibleMessages.map { MessageSnapshot($0) }
        let roundIDs = MessagePresentation.roundMessageIDs(snapshots)
        // ...and one quoting an animation with no caption says "GIF" (#96).
        let animationIDs = MessagePresentation.animationMessageIDs(snapshots)
        return MessagePresentation.daySections(
            snapshots.map {
                MessagePresentation.namingRoundQuotes(
                    $0, roundIDs: roundIDs, animationIDs: animationIDs)
            },
            firstUnreadID: unreadDividerServerID)
    }

    /// What the composer's reply banner says the quoted message was — the
    /// phone's rule.
    private func quoteWord(_ quote: ReplyToDTO) -> String {
        guard quote.excerpt.isEmpty,
              let quoted = messages.first(where: { $0.serverID == quote.messageID })
        else { return quote.excerpt }
        let snapshot = MessageSnapshot(quoted)
        if MessagePresentation.isRoundVideo(snapshot) { return String(localized: "Video message") }
        // An animation with no caption says "GIF" (#96).
        if MessagePresentation.isAnimation(snapshot) { return String(localized: "GIF") }
        return quote.excerpt
    }

    /// Did this open deliberately land the reader in history? Read by
    /// every hook that would otherwise pin the thread to the bottom. True
    /// from the moment the anchor is decided, which is before anything
    /// scrolls — the opening window is where the fight is.
    private var opensInHistory: Bool {
        if case .unread = openAnchor { return true }
        return false
    }

    /// Is an anchored open still LANDING? True only between the anchor
    /// being decided and the opening scroll finishing — the window in
    /// which nothing else may move the thread. The phone's twin.
    private var openingAnchorPending: Bool { opensInHistory && !hasSettled }

    private var unreadDividerServerID: Int64? {
        if case .unread(let serverID, _) = openAnchor { return serverID }
        return nil
    }

    private var unreadDividerCount: Int? {
        if case .unread(_, let count) = openAnchor { return count }
        return nil
    }

    /// May a hook pin the thread to the bottom right now?
    ///
    /// `isPinnedToBottom` alone is not enough on this platform, because it
    /// starts optimistically `true` and stays that way until the sentinel
    /// first reports — which is the whole opening window, and exactly when
    /// an anchored open is trying to hold a position in history. Every
    /// re-pin hook asks this instead of the raw flag.
    private var followsBottom: Bool {
        isPinnedToBottom && !openingAnchorPending
    }

    /// Is the floating jump-to-newest button up? Shared rule, shared
    /// button, shared icon — see ThreadFollow.showsJumpToNewest.
    private var showsJumpToNewest: Bool {
        ThreadFollow.showsJumpToNewest(isAtNewest: isPinnedToBottom, hasSettled: hasSettled)
    }

    /// The rendered slice — the newest `visibleCount` of what is cached.
    private var visibleMessages: ArraySlice<MessageEntity> {
        messages.suffix(visibleCount)
    }

    /// Is there anything older to reach, either in the cache or on the
    /// server? Decides whether the top sentinel is drawn at all.
    private var hasOlder: Bool {
        !messages.isEmpty && (visibleCount < messages.count || chat?.hasFullHistory != true)
    }

    /// One row's worth of presentation, worked out ONCE.
    ///
    /// Inline in the ForEach this was four index expressions per row and
    /// the type checker gave up on the whole body — "unable to type-check
    /// in reasonable time", which is what SwiftUI says instead of pointing
    /// at the arithmetic.
    private struct Row: Identifiable {
        let message: MessageSnapshot
        let isMine: Bool
        let showsSenderName: Bool
        let isRunStart: Bool
        let isRunEnd: Bool
        /// Computed here rather than at the call site: the row builder is
        /// already a big enough expression for the type checker.
        let isHiddenByBlock: Bool
        var id: String { message.localID }
    }

    private func rows(in section: DaySection) -> [Row] {
        let me = coordinator.currentUserID
        let isFamily = ChatRules.showsSenderNames(chat?.kind)
        return section.messages.enumerated().map { index, message in
            let previous = index > 0 ? section.messages[index - 1] : nil
            let next = index < section.messages.count - 1 ? section.messages[index + 1] : nil
            return Row(
                message: message,
                isMine: message.senderID == me,
                showsSenderName: MessagePresentation.showsSenderName(
                    at: index,
                    in: section.messages,
                    isFamilyOrGroup: isFamily,
                    currentUserID: me,
                    blockedUserIDs: coordinator.blockedUserIDs),
                isRunStart: previous?.senderID != message.senderID,
                // The last of a run carries the time, so a burst of four
                // messages is stamped once rather than four times.
                isRunEnd: next?.senderID != message.senderID,
                isHiddenByBlock: MessagePresentation.isHiddenByBlock(
                    message,
                    blockedUserIDs: coordinator.blockedUserIDs,
                    currentUserID: me))
        }
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain VStack, NOT a LazyVStack, and that is the fix
                // rather than a preference. The window above bounds this to
                // about a page of rows, so laying all of them out is cheap
                // and their heights are REAL — which is what makes the
                // bottom anchor exact and every row's id something
                // `scrollTo` can actually reach. A lazy stack here has to
                // estimate the height of every row it has not built, on
                // every layout negotiation, and re-arms itself while doing
                // it (see the header).
                VStack(alignment: .leading, spacing: 0) {
                    if hasOlder { topSentinel(proxy: proxy) }
                    ForEach(sections) { section in
                        MacDayPill(day: section.day)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        ForEach(rows(in: section)) { row in
                            // "N new messages", above the oldest message
                            // this reader has not seen. Which row that is
                            // comes from the shared section builder; the
                            // count is the one captured at open.
                            if section.unreadDividerAbove == row.message.localID,
                                let unreadDividerCount {
                                UnreadDivider(count: unreadDividerCount)
                                    .frame(maxWidth: .infinity)
                                    .id(UnreadDivider.scrollID)
                            }
                            MacMessageRow(
                                message: row.message,
                                senderName: senderName(for: row.message.senderID),
                                nameFor: quoteAuthorName,
                                avatarVersionFor: { avatarVersions[$0] ?? 0 },
                                isStreaming: coordinator.isAwaitingAssistant(
                                    row.message, isAssistantChat: isAssistantChat),
                                assistantFailure: row.message.serverID.flatMap {
                                    coordinator.assistantFailure(messageID: $0)
                                },
                                isMine: row.isMine,
                                showsSenderName: row.showsSenderName,
                                showsTimestamp: row.isRunEnd,
                                isRunStart: row.isRunStart,
                                isRunEnd: row.isRunEnd,
                                isRead: MessagePresentation.isRead(
                                    row.message,
                                    othersReadUpTo: chat?.othersReadUpTo ?? 0,
                                    isFamilyOrGroup: isFamilyOrGroup),
                                onReply: { beginReply(row.message) },
                                onEdit: { beginEdit(row.message) },
                                replyCount: row.message.replyCount,
                                canViewThread: row.message.serverID != nil
                                    && (row.message.threadRootID != nil || row.message.replyCount > 0),
                                onOpenThread: { openThread(of: row.message) },
                                onReport: {
                                    reportTarget = ReportTarget(
                                        senderID: row.message.senderID,
                                        senderName: senderName(for: row.message.senderID)
                                            ?? String(localized: "Someone"),
                                        messageID: row.message.serverID)
                                },
                                onReportAssistant: {
                                    if let serverID = row.message.serverID {
                                        assistantReportTarget = AssistantReportTarget(
                                            messageID: serverID,
                                            isPrivateThread: isAssistantChat)
                                    }
                                },
                                onBlockFailed: {
                                    mediaNotice = .failed(String(localized: "Couldn't change that right now. Try again."))
                                },
                                isAssistantChat: isAssistantChat,
                                isHiddenByBlock: row.isHiddenByBlock,
                                isRevealed: revealedMessageIDs.contains(row.message.localID),
                                onReveal: {
                                    revealedMessageIDs.insert(row.message.localID)
                                },
                                isReplyQuoteRevealed: revealedQuoteIDs.contains(
                                    "\(row.message.localID)#reply"),
                                isParentQuoteRevealed: revealedQuoteIDs.contains(
                                    "\(row.message.localID)#parent"),
                                onRevealQuote: { isReply in
                                    revealedQuoteIDs.insert(
                                        isReply
                                            ? "\(row.message.localID)#reply"
                                            : "\(row.message.localID)#parent")
                                },
                                onTapQuote: { jumpToMessage($0, proxy: proxy) },
                                onTapMention: { openMember($0) },
                                onOpenAttachment: { attachment in
                                    if MessagePresentation.isRoundVideo(row.message) {
                                        // A click plays a circle in place;
                                        // this is its "Open Full Screen"
                                        // (#79, S5.4), and what plays in
                                        // place lets go first.
                                        NowPlaying.shared.pauseAll()
                                        openWindow(
                                            id: MacWindow.attachment,
                                            value: AttachmentAlbum(
                                                items: [attachment], index: 0,
                                                sentAt: row.message.createdAt))
                                    } else if MessagePresentation.isSticker(row.message) {
                                        // Shown larger on a small sheet of
                                        // its own, not in the photo
                                        // window: a sticker has one thing
                                        // to do about it, and that window
                                        // pages, zooms and saves.
                                        viewingSticker = attachment
                                    } else if attachment.isFile {
                                        openFile(attachment)
                                    } else {
                                        // Its own window, which is what
                                        // makes it resizable — holding the
                                        // whole message's media, opened at
                                        // the one that was clicked, so the
                                        // arrows page through the rest.
                                        let media = AttachmentAlbum.media(of: row.message.attachments)
                                        let index = media.firstIndex { $0.id == attachment.id } ?? 0
                                        openWindow(
                                            id: MacWindow.attachment,
                                            value: AttachmentAlbum(
                                                items: media, index: index,
                                                sentAt: row.message.createdAt))
                                    }
                                },
                                onAttachmentAction: { attachment, action in
                                    perform(action, on: attachment, of: row.message)
                                },
                                onAttachmentDragFailed: {
                                    // The same strip a failed drop, a
                                    // failed paste and a failed recording
                                    // use, and the same words the viewer's
                                    // Save… uses for the same three causes
                                    // (offline, gone, swept) — which
                                    // `localFileURL` cannot tell apart and
                                    // neither can anybody reading this.
                                    //
                                    // It matters that this says ANYTHING: a
                                    // thrown file promise just springs the
                                    // drag back, which looks exactly like a
                                    // drag that never took hold.
                                    mediaNotice = .failed(
                                        String(localized: "The file could not be downloaded."))
                                },
                                memberCount: familyMemberCount,
                                onCallBack: canCall ? { startCall() } : nil,
                                onAddFact: offersAddFact(row.message)
                                    ? { addingFact = FamilyFactDraft(message: row.message.body) }
                                    : nil)
                                .id(row.message.localID)
                                // A jumped-to row is briefly tinted, so
                                // the eye lands on the right one — the
                                // phone's highlight, same visual language.
                                .background(
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color.accentColor.opacity(
                                            highlightedMessageID == row.message.localID
                                                ? 0.14 : 0))
                                        .padding(.horizontal, -4))
                                .animation(
                                    .easeOut(duration: 0.25), value: highlightedMessageID)
                        }
                    }
                    bottomSentinel
                }
                // The conversation column (#106, 2.2): min(pane − 32, 1024),
                // centred — a 16-pt margin padded inside a container capped
                // at 1024 + 32, so no width is measured anywhere. The
                // composer below is held to the same column. Until #106
                // nothing was capped here: at 1920 wide the field ran
                // ~1400 pt while bubbles stopped at 460, and a reply sat a
                // screen's width from the message it answered.
                .padding(.horizontal, ComposerRow.margin)
                .padding(.vertical, 12)
                .frame(maxWidth: ComposerRow.containerCap())
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            // The way back down, for a reader an anchored open has
            // deliberately left in history — and for anyone who scrolled
            // there themselves. The phone's overlay, Android's button and
            // icon, one trigger rule (ThreadFollow.showsJumpToNewest).
            .overlay(alignment: .bottom) {
                // At the trailing edge of the COLUMN, not of the window —
                // the phone's placement (ConversationView): on a wide window
                // the window's edge is far from the last bubble, and a
                // control there is nowhere near the thing it acts on.
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ZStack {
                        if showsJumpToNewest {
                            JumpToNewestButton {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                                }
                            }
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .animation(.spring(duration: 0.25), value: showsJumpToNewest)
                }
                .frame(maxWidth: ComposerRow.containerCap())
            }
            // INSIDE the ScrollViewReader, because the opening routine now
            // has a step that scrolls. It is otherwise the same task, in
            // the same place in the view's lifetime: torn down with the
            // view, which is the whole reason it is written the way it is.
            //
            // Through ChatPresenceOpening rather than inline, and that is
            // the whole point of it: this task is cancelled the moment the
            // window closes or the sidebar selection changes, and a
            // cancelled sleep written `try?` would run the line after it in
            // a view that is already gone — re-claiming the chat it used to
            // show, at the optimistic `isPinnedToBottom` it started with,
            // with nothing left to release it. See the note there; it ends
            // in a permanently and silently read conversation.
            .task(id: chatID) {
                if draft.isEmpty, let parked = ComposerDrafts.take(for: chatID) {
                    draft = parked
                }
                if focusesComposerOnOpen { composerFocused = true }
                #if DEBUG
                await presentScreenshotRoute() // -v1.showScreen, DEBUG only
                #endif
                // Files shared into the app and addressed to THIS chat
                // land in the composer, staged — the ordinary arrival,
                // since the picker selects the chat and the sidebar's
                // `.id(selectedChatID)` builds this view fresh.
                consumeShareImport()
                await ChatPresenceOpening.run(
                    // Claim the chat, and claim NOTHING about what is
                    // visible: `isPinnedToBottom` starts optimistically true
                    // so the first pin has a target, and believing that guess
                    // here would read the family chat on every cold start —
                    // before a single row had been laid out. MacChatView
                    // auto-selects the family chat when nothing is selected,
                    // so this ran on every launch.
                    claim: { publishPresence(isAtNewest: false) },
                    // One page is enough to open with; the phone's paging
                    // sentinel is a scroll-position mechanism this window
                    // does not need yet.
                    loadOlder: {
                        if messages.isEmpty {
                            firstPageFailed = await coordinator.loadOlderPage(chatID: chatID) == nil
                        }
                        firstPageLoaded = true
                    },
                    // Decide where this open lands, and go there if it is
                    // not the bottom. After the page above, because the
                    // anchor is arithmetic over the rows that page brings in.
                    place: { await placeOpeningAnchor(proxy: proxy) },
                    // The thread opens at the bottom by construction, but "by
                    // construction" is not "on screen". The wait defers the
                    // question, it does not answer it, and the answer is
                    // still geometry plus a key window.
                    //
                    // `hasSettled` first, and only here: from this point the
                    // sentinel's answer is believed, and before it nothing
                    // this window publishes can read anything.
                    settled: {
                        hasSettled = true
                        publishPresence(isAtNewest: isPinnedToBottom)
                    })
            }
            // The sidebar toggle is a WIDTH change, and a ScrollView keeps
            // a point offset across one rather than a message. Watching the
            // width is what lets the thread be put back where the reader
            // left it (protocol-free — this is purely a client concern).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                guard threadWidth != 0, width != threadWidth else {
                    threadWidth = width
                    return
                }
                threadWidth = width
                // Only the bottom is restorable without tracking per-row
                // geometry, and it is the case that actually bit: a reader
                // at the newest message expects to still be there when the
                // sidebar comes back. Away from the bottom the bounded
                // window keeps any drift to genuine re-wrapping of a page
                // of rows, rather than thousands of re-estimated ones.
                if followsBottom {
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
            .overlay {
                if messages.isEmpty {
                    emptyThread
                }
            }
            // A send for this chat failed. Whichever composer is on screen
            // adopts it — including this one right after its own send
            // failed, which is how the in-place restore happens now.
            .onChange(of: composerHeight) {
                // The composer just grew or shrank into the thread. Re-pin,
                // so the newest message stays above it — this is the phone's
                // `onChange(of: inputBarHeight)`, which the Mac never had,
                // and its absence is why clicking Reply left the thread
                // parked behind the banner and — because the sentinel had
                // left the viewport — no longer following new messages at
                // all.
                //
                // Deliberately does NOT consult `isPinnedToBottom`: this
                // fires after the layout pass that already invalidated it.
                // The one case that must not pin is a composer primed from
                // history — answering or rewriting — and that was decided
                // before the banner appeared.
                //
                // PIN HOOK 3 of 3, and the one this window has that the
                // phone does not: the composer's height goes from 0 to its
                // real value on the FIRST layout pass, so this fires once
                // during every open — right on top of an anchored open's
                // scroll. Suppressed until that open has settled. After it
                // has, this hook keeps its existing behaviour (a growing
                // composer pins the newest message above it), which for a
                // reader parked in history is a pre-existing asymmetry with
                // the phone rather than anything this feature introduced.
                guard composerPriming?.suppressesRePin != true else { return }
                guard !openingAnchorPending else { return }
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
            .onChange(of: previewLoader.generation) {
                // A link-preview card just landed: the bubble hosting it
                // GREW, and a bubble growing above the viewport slides the
                // visible region into older content. Re-pin, but only for a
                // reader who was at the bottom — the same rule, and the
                // same repair, the phone makes.
                guard followsBottom else { return }
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
            .onChange(of: RichRenderer.shared.generation) {
                // A formula, a diagram or a graph was drawn (#97): its
                // bubble changed height, as one does when a card lands.
                // The same rule and the same repair.
                guard followsBottom else { return }
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
            .onChange(of: messages.count) { oldCount, newCount in
                // Grow the window over what just arrived, or new messages
                // fall outside the rendered slice and the thread looks
                // stuck. Only ever forward — a reader who paged back keeps
                // what they widened to — but CAPPED, which is the point of
                // having a window at all: this stack is non-lazy, so an
                // uncapped count would creep up over a long session until
                // the layout cost that caused the hang came back. Past the
                // cap the window SLIDES instead, keeping the newest rows.
                //
                // Only for a reader who is NOT at the bottom, which is the
                // phone's rule (ConversationView) and was the one piece of it
                // the Mac did not copy. For a reader at the bottom widening
                // buys nothing — the suffix already ends at the newest row —
                // and it costs a SECOND content change: this write lands in
                // the next update, so the pass that renders the arrival drops
                // the oldest rendered row and the pass after it puts that row
                // back, moving the thread twice for one message. Away from
                // the bottom it is still exactly right: arriving messages
                // widen the window instead of sliding the suffix out from
                // under somebody reading history.
                visibleCount = ThreadFollow.windowAfterArrival(
                    current: visibleCount,
                    cached: newCount,
                    arrived: newCount - oldCount,
                    isAtNewest: followsBottom,
                    cap: Self.maxWindow)
                // Follow the newest message for a reader who was ALREADY at
                // the bottom — yanking somebody out of history because
                // somebody else typed is the bug the phone fixed long ago —
                // OR when this member is the one who pressed Send. Pressing
                // Send and watching nothing happen is worse than either.
                // Re-ask what this reader can see: a message arriving for
                // somebody already at the bottom scrolls the thread WITHOUT
                // the sentinel ever leaving the viewport, so the geometry
                // hook may not fire, and this is what reads the message
                // they just watched land.
                publishPresence(isAtNewest: isPinnedToBottom)
                // Read and clear together: the declaration belongs to the
                // send that made it, and one left armed would yank the next
                // reader out of history for a message somebody else sent.
                //
                // PIN HOOK 1 of 3. `followsBottom` rather than the raw flag:
                // this window's `isPinnedToBottom` is optimistically true
                // for the whole opening window, so a message arriving while
                // an anchored open is landing used to pin the thread to the
                // bottom and undo it. An own send still wins from anywhere.
                let didSend = owesSendPin
                owesSendPin = false
                guard ThreadFollow.followsArrival(
                    isAtNewest: followsBottom, didSend: didSend) else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
        }
    }

    /// Reaching the oldest rendered message asks for more.
    ///
    /// Geometry-triggered rather than `onAppear`, because in a NON-lazy
    /// stack every row appears at creation — an `onAppear` here would fire
    /// a history page on every open.
    private func topSentinel(proxy: ScrollViewProxy) -> some View {
        HStack {
            if isLoadingOlder {
                ProgressView().controlSize(.small)
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 24)
        .onGeometryChange(for: Bool.self) { geometry in
            guard let viewport = geometry.bounds(of: .scrollView) else { return false }
            let y = geometry.frame(in: .scrollView).maxY
            return y >= -200 && y <= viewport.height + 200
        } action: { visible in
            if visible { loadOlder(proxy: proxy) }
        }
    }

    /// The truth about whether the newest message is on screen, and the
    /// target of every pin. One view, one geometry read — cheap enough to
    /// keep even though the window made everything else cheap.
    private var bottomSentinel: some View {
        Color.clear
            .frame(height: 1)
            .id(Self.bottomAnchor)
            .onGeometryChange(for: Bool.self) { geometry in
                // The rule itself is in ThreadFollow, where it is arithmetic
                // and has tests. Two things it decides that this closure used
                // to get wrong on its own: a missing viewport answers NO
                // rather than yes (this value marks a conversation READ, and
                // the server's marker is monotonic — the safe guess is the
                // one that reads nothing), and the band is bounded at BOTH
                // ends, so a sentinel far above the viewport is not reported
                // as "the newest message is on screen".
                ThreadFollow.isAtNewest(
                    sentinelMinY: geometry.frame(in: .scrollView).minY,
                    viewportHeight: geometry.bounds(of: .scrollView)?.height)
            } action: { visible in
                isPinnedToBottom = visible
                // The one fact only this geometry knows, and the one that
                // decides whether anything is read — published the moment
                // it moves, in both directions, and from the value just
                // computed rather than the state it was written to.
                publishPresence(isAtNewest: visible)
            }
    }

    /// Decide where this open lands, and put the thread there.
    ///
    /// Called once per open, between the first page and the settle wait
    /// (ChatPresenceOpening). For the ordinary open it does nothing at all
    /// — `defaultScrollAnchor(.bottom)` already opens at the newest
    /// message, and a redundant scroll here would only fight it.
    ///
    /// The anchored branch is the phone's, step for step, and each step is
    /// a bug that has already happened on one platform or the other:
    ///
    /// - WIDEN FIRST. The window is a bounded SUFFIX, so a row far enough
    ///   back is not in the view tree at all, and `scrollTo` at an
    ///   unmaterialized id is a SILENT no-op.
    /// - WITH MARGIN (UnreadAnchor.margin). Landing the target against the
    ///   top sentinel fires a history page whose own restore scroll fights
    ///   this one.
    /// - YIELD, THEN SCROLL, TWICE. Rows widened into existence in this
    ///   turn have no frames yet.
    /// - AT THE DIVIDER, not the message: `.top` on the message parks the
    ///   divider one row above the edge, and the reader arrives at their
    ///   unread messages with nothing saying where the boundary was.
    ///
    /// WHAT HAPPENS TO THE DIVIDER OVER A LONG SESSION: arrivals widen the
    /// window from the TOP and, at the cap, slide it — so after a few
    /// hundred messages in one sitting the divider's row leaves the
    /// rendered window and the divider goes with it. Deliberate: the
    /// divider marks one row, and re-anchoring it to a different one would
    /// be inventing a boundary rather than remembering one.
    private func placeOpeningAnchor(proxy: ScrollViewProxy) async {
        // ONCE per open — and "once" is two questions, not one. `.task(id:)`
        // runs again if this window is re-shown for the same chat: the
        // anchor must not be re-decided (by then the chat may have been
        // read, and the answer would be `.newest`, silently erasing a
        // divider still in use), but a placement CANCELLED half way through
        // has to be finished. Asking only "is there an anchor" cannot tell
        // those apart, and on this platform getting it wrong is the worse
        // half: `settled` is the step AFTER this one, so a re-appear that
        // skipped the scroll settled a thread still sitting at the BOTTOM
        // and read messages nobody had seen. See ThreadFollow.openingStep.
        let step = ThreadFollow.openingStep(
            hasSettled: hasSettled, hasAnchor: openAnchor != nil)
        guard step != .done else { return }
        // One runloop tick for the @Query to reflect any page the step
        // before this one fetched: the anchor is arithmetic over exactly
        // those rows, and over an empty array it always gives up. Free
        // here — this window has no eager pin waiting on it, and the settle
        // wait after it is six times longer.
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard !Task.isCancelled else { return }
        if step == .decideAndPlace {
            let chat = self.chat
            let unreadCount = chat?.unreadCount ?? 0
            switch UnreadAnchor.openAnchor(
                unreadCount: unreadCount,
                myLastReadID: chat?.myLastReadID ?? 0,
                cachedNewestFirst: messages.suffix(Self.maxWindow).reversed().map {
                    UnreadAnchor.Row(serverID: $0.serverID, senderID: $0.senderID)
                },
                myUserID: coordinator.currentUserID,
                cap: Self.maxWindow
            ) {
            case .newest:
                openAnchor = .newest
            case .message(let serverID):
                openAnchor = .unread(serverID: serverID, count: unreadCount)
            }
        }
        guard case .unread(let serverID, _) = openAnchor else { return }
        guard let index = messages.firstIndex(where: { $0.serverID == serverID }) else {
            openAnchor = .newest
            return
        }
        let needed = UnreadAnchor.rowsToRender(distanceFromNewest: messages.count - 1 - index)
        guard needed <= Self.maxWindow else {
            openAnchor = .newest
            return
        }
        if needed > visibleCount { visibleCount = min(needed, messages.count) }

        try? await Task.sleep(nanoseconds: 50_000_000)
        guard !Task.isCancelled else { return }
        proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
    }

    /// Scroll to a quoted message when this Mac actually holds it — the
    /// phone's quote jump, through the same idiom the anchored open above
    /// already proved on this platform.
    ///
    /// Best-effort by design: the thread renders a bounded window and the
    /// quoted message may be thousands of rows back, so rather than paging
    /// the whole history to chase it, this widens the window once to cover
    /// what is cached and scrolls if the row is there. A quote that cannot
    /// be reached simply does nothing — the excerpt is already on screen,
    /// which is most of what the click was asking for.
    ///
    /// Each step is a bug that has already happened on one platform or the
    /// other (see `placeOpeningAnchor` right above): WIDEN FIRST, because
    /// `scrollTo` at an unmaterialized id is a silent no-op; WITH MARGIN,
    /// so the target does not land against the top sentinel; YIELD, THEN
    /// SCROLL, TWICE, because rows widened into existence in this turn
    /// have no frames yet.
    private func jumpToMessage(_ serverID: Int64, proxy: ScrollViewProxy) {
        guard let index = messages.firstIndex(where: { $0.serverID == serverID }) else { return }
        let target = messages[index]
        // BEFORE the widen, and the Mac's widen is the worse of the two:
        // up to `maxWindow` non-lazy rows in one layout pass, the hang this
        // file was rewritten to avoid. Jumping to a hidden row would also
        // tint a thin placeholder for 1.6 seconds, pointing the eye at the
        // thing the feature is hiding.
        if MessagePresentation.isHiddenByBlock(
            MessageSnapshot(target),
            blockedUserIDs: coordinator.blockedUserIDs,
            currentUserID: coordinator.currentUserID),
            !revealedMessageIDs.contains(target.localID)
        {
            return
        }

        let needed = messages.count - index + Self.jumpMargin
        // The window is a SUFFIX and the rows are non-lazy, so reaching a
        // message thousands back would materialize everything after it in
        // one layout pass. Past the cap the jump simply does not happen —
        // the phone and Android give up the same way.
        guard needed <= Self.maxWindow else { return }
        if needed > visibleCount { visibleCount = min(needed, messages.count) }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(target.localID, anchor: .center)
            }
            highlight(target.localID)
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            proxy.scrollTo(target.localID, anchor: .center)
        }
    }

    /// Tint the jumped-to row, then let it fade. The token guards the
    /// clear so a second jump before the first fades does not wipe the
    /// newer highlight — the phone's rule.
    private func highlight(_ localID: String) {
        highlightedMessageID = localID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if highlightedMessageID == localID { highlightedMessageID = nil }
        }
    }

    /// Widen the window, and page over the network once the cache runs out.
    ///
    /// Local first: messages already downloaded but outside the rendered
    /// slice cost nothing to show, so a reader scrolling back gets them
    /// instantly and the server is only asked when there is nothing left.
    private func loadOlder(proxy: ScrollViewProxy) {
        guard !isLoadingOlder else { return }
        if visibleCount < messages.count {
            let anchorID = visibleMessages.first?.localID
            let widened = ThreadFollow.windowAfterPagingBack(
                current: visibleCount, cached: messages.count, step: Self.windowStep,
                cap: Self.maxWindow)
            // At the cap this branch widens by nothing, and it used to
            // schedule its restore scroll anyway: no row appeared, so
            // putting the oldest rendered row back at the TOP simply threw
            // the reader up there. The top sentinel is still on screen
            // afterwards (`hasOlder` stays true while the cache runs past
            // the cap), so it fired again, and again. Leave quietly instead
            // — the cap is a deliberate bound on layout cost, and refusing
            // to widen is the honest answer to it.
            guard widened > visibleCount else { return }
            visibleCount = widened
            // Two turns, like the phone's: rows widened into existence in
            // this pass are not laid out yet, and a scrollTo at a row that
            // has no frame is a silent no-op.
            //
            // WHICH row, though. Widening a SUFFIX adds rows above the
            // viewport and slides the visible region into older content;
            // normally the repair is to put the previously-topmost row back
            // at the top. During an anchored open that row is the one 15
            // ABOVE the divider — the margin — so restoring it would scroll
            // the reader past the very boundary they were brought here for.
            // Re-assert the divider instead.
            let restoreID = openingAnchorPending ? UnreadDivider.scrollID : anchorID
            if let restoreID {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    proxy.scrollTo(restoreID, anchor: .top)
                }
            }
            return
        }
        guard chat?.hasFullHistory != true else { return }
        isLoadingOlder = true
        let anchorID = visibleMessages.first?.localID
        Task { @MainActor in
            let fetched = await coordinator.loadOlder(chatID: chatID)
            isLoadingOlder = false
            // Restore the reading position ONLY when rows really were
            // prepended: the sentinel can fire during the opening layout
            // pass, and scrolling the old top row back to the top would
            // yank a freshly opened chat away from the newest messages.
            guard fetched > 0 else { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
            visibleCount = min(min(messages.count, visibleCount + fetched), Self.maxWindow)
            // PIN HOOK 2 of 3, in its `else`. An anchored open spends its
            // whole opening window away from the bottom on purpose, and
            // this is the branch that used to fire then — the top sentinel
            // is far more likely to be on screen when a thread opens in
            // history, so a page landed and threw the reader down to the
            // newest message, which is the bug the feature exists to fix
            // arriving a fraction of a second later. It now takes the same
            // repair as the local branch instead. Outside the opening
            // window nothing here has changed.
            if openingAnchorPending {
                proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
            } else if let anchorID, !isPinnedToBottom {
                proxy.scrollTo(anchorID, anchor: .top)
            } else {
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            // One order on every client, top to bottom, the nearest to the
            // field being what is being written (#106, docs/composer-and-
            // wide-layout-2026-10-20.md, 2.4): notices, voice messages not
            // sent, the reply or edit banner, staged attachments, mention
            // suggestions — then the voice line and the busy/failure line
            // directly above the row, as on the phone.
            //
            // First of the notices: nothing goes to the model until this
            // member has said so (protocol.md, "Consenting to the
            // assistant").
            if assistantConsentNeeded, let processor = AppSettings.assistantProcessor {
                AssistantConsentBar(processor: processor) {
                    afterAssistantConsent = { send() }
                    showAssistantConsent = true
                }
            } else if assistantIsUnnamed {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "hand.raised")
                    Text(AssistantConsent.unnamedProcessorNotice)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .accessibilityElement(children: .combine)
            }
            // Two strips, never both — the phone's arrangement: the
            // assistant's own chat, and (#56) the family chat for a photo
            // an `@ai` draft is about to carry.
            if let notice = pictureNotice ?? mentionPictureNotice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "eye")
                    Text(notice)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            // While the draft is a `/draw` request — the phone's hint, by
            // the phone's rule (`PictureRequestHint`).
            if showsPictureRequestHint {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "paintbrush")
                        .accessibilityHidden(true)
                    Text(PictureRequestHint.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            // Voice messages something else stopped — a call, the Mac
            // locking or sleeping, the window minimised or closed — each in
            // its own row, with its own reply and caption, carried by no
            // other Send (#79, S2.8).
            ForEach(notSentHere) { entry in
                NotSentVoiceRow(
                    entry: entry,
                    replyAuthor: entry.replyTo.map { quoteAuthorName($0.senderID) },
                    onSend: { sendParked(entry) },
                    onDelete: { deleteParked(entry) })
            }
            if let replyDraft {
                MacComposerBanner(
                    icon: "arrowshape.turn.up.left",
                    title: String(localized: "Replying to \(quoteAuthorName(replyDraft.senderID))"),
                    text: quoteWord(replyDraft),
                    cancelLabel: String(localized: "Cancel reply"),
                    onCancel: { self.replyDraft = nil })
            }
            if editTarget != nil {
                MacComposerBanner(
                    icon: "pencil",
                    // The banner's `text` is a String (the reply's is an
                    // excerpt), so this one is localized by hand.
                    text: String(localized: "Editing message"),
                    cancelLabel: String(localized: "Cancel editing"),
                    onCancel: { cancelEdit() })
            }
            if !staged.isEmpty {
                StagedAttachmentRow(items: staged) { item in
                    // Taken off by the person: the guard lifts, and a
                    // recording is "Recording deleted" (#79, S1.1, S6 —
                    // VoiceComposer.tookOff, the phone's own).
                    voice.tookOff(voiceNote: item.isVoiceNote) { discardStaged(item) }
                }
            }
            // The roster, while a member is being named (protocol.md,
            // "Mentioning a member") — the phone's strip.
            if isFamilyOrGroup, let query = MemberMentions.query(in: draft) {
                let candidates = mentionCandidates(matching: query)
                if !candidates.isEmpty {
                    MentionSuggestions(suggestions: candidates) { name in
                        draft = MemberMentions.accept(draft: draft, name: name)
                        // A suggestion taken is a change the person made
                        // (#79, S1.1).
                        voice.otherAction()
                    }
                }
            }
            // What the voice flow has to say: the silence warning while a
            // recording runs, otherwise its latest hint (S2.5, S2.9).
            if let line = voiceLine {
                voiceLineView(line)
            }
            // The busy/failure line: directly above the row on every client
            // (#106, doc 2.4).
            //
            // Phase 0's recording strip stood here, above the row, with a
            // Stop that was the window's default button. The recording row
            // is IN the row now (MacVoiceRecordingRow, #79 S2.4, S8.3).
            if case .saved(let url) = mediaNotice {
                MacSavedNotice(url: url)
                    // A few seconds, long enough to reach Show in Finder —
                    // and only if nothing has replaced it meanwhile.
                    .task(id: url) {
                        try? await Task.sleep(for: .seconds(8))
                        if mediaNotice == .saved(url) { mediaNotice = nil }
                    }
            } else if case .done(let text) = mediaNotice {
                Label(text, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Long enough to read; and only if nothing has
                    // replaced it meanwhile.
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(4))
                        if mediaNotice == .done(text) { mediaNotice = nil }
                    }
            } else if let mediaNotice {
                HStack(spacing: 6) {
                    if mediaNotice.isFailure {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    } else {
                        // Every working state animates, as the phone's
                        // strip does — without it a long upload looks
                        // stalled.
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(mediaNotice.text)
                        .font(.callout)
                        .foregroundStyle(mediaNotice.isFailure ? Color.red : Color.secondary)
                    Spacer(minLength: 0)
                    // Only on a failure, exactly as the phone's strip does
                    // it: there is nothing to dismiss about "Sending…", and
                    // an error with no way out is one that outlives what it
                    // was about.
                    if mediaNotice.isFailure {
                        // The microphone's denial points at the one place it
                        // can be turned back on (#79, S2.2).
                        if mediaNotice == Self.microphoneDeniedNotice {
                            Button("Open System Settings") { openMicrophoneSettings() }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                        Button("Dismiss") { self.mediaNotice = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    } else if mediaNotice == Self.preparingNotice, !preparations.isEmpty {
                        // The one working state with a way out: a transcode
                        // of a long clip dropped by mistake should not have
                        // to run to the end to be got rid of. "Sending…" and
                        // a download say busy too, and are not this.
                        Button("Cancel") { cancelPreparations() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
            }
            // The input row: the controls and the field — or, while a voice
            // message records, the row that takes their place — and the
            // slot, which never moves (#79, S1.3, S2.4, S8.3). The field is
            // GONE while a recording runs, not hidden: nothing can be typed
            // into it unseen, and Return can reach nothing but the slot.
            HStack(alignment: .bottom, spacing: 8) {
                if voice.isRecording {
                    MacVoiceRecordingRow(
                        elapsed: voice.recorder.elapsed,
                        litBars: AudioRecorder.litBars(peak: voice.recorder.peakLevel),
                        peaks: voice.recorder.peaks,
                        besideDraft: voice.isBesideDraft,
                        warning: voice.showsThirtySecondsLeft,
                        height: composerControl,
                        onDelete: { voice.delete() },
                        onStop: { voice.stop() })
                } else {
                    composerControls
                }
                recordSendSlot
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.appSecondaryFill.opacity(0.5)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(composerFocused ? Color.accentColor.opacity(0.6) : .clear))
        }
        // The thread's column (#106): the same margin inside the same cap,
        // so the composer is exactly as wide as the messages above it.
        .padding(.vertical, 12)
        .padding(.horizontal, ComposerRow.margin)
        .frame(maxWidth: ComposerRow.containerCap())
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { height in
            composerHeight = height
        }
        // On the composer, which reads it — the phone's placement.
        .onChange(of: replyDraft?.messageID, initial: true) { _, messageID in
            quotedAttachments = quotedAttachmentList(for: messageID)
        }
        // Return and Esc, as window shortcuts — see `keyboardDoors`.
        .background { keyboardDoors }
        // The field is back: keyboard focus goes to it, and VoiceOver, which
        // follows keyboard focus on a Mac, with it — so a second Return
        // cannot reach anything but the field (S2.4), and a note in review
        // gets its caption where the person left off (S2.7).
        .onChange(of: voice.isRecording) { _, recording in
            if !recording { composerFocused = true }
        }
        // A recording of ten seconds or more is stopped first, then asked
        // about (S2.5). Dismissed without an answer is Keep: it loses nothing.
        .confirmationDialog(
            "Delete this recording?",
            isPresented: Binding(
                get: { voice.isAskingDelete },
                set: { shown in if !shown, voice.isAskingDelete { voice.answerDelete(false) } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { voice.answerDelete(true) }
            Button("Keep", role: .cancel) { voice.answerDelete(false) }
        }
    }

    /// What the paperclip offers: `AttachMenu`'s groups, in its order, with
    /// a separator between groups (#78, docs/attachment-menu-2026-10-07.md)
    /// — the phone's list without the camera, which the Mac does not hand
    /// off to. Which items appear is the shared rule's; whether one is
    /// ENABLED stays here, with the facts it reads.
    @ViewBuilder
    private var attachMenuContent: some View {
        let groups = AttachMenu.groups(
            isAssistantChat: isAssistantChat,
            showsPictureAttach: showsPictureAttach,
            hasCamera: false,
            offersVoice: offersVoiceMessages,
            roundAvailable: roundAvailable,
            isFamilyOrGroup: isFamilyOrGroup,
            offersAssistant: offersAssistant)
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.self) { item in
                attachMenuButton(item)
            }
        }
    }

    @ViewBuilder
    private func attachMenuButton(_ item: AttachMenu.Item) -> some View {
        switch item {
        case .photoOrVideo:
            // The Photos library through the system picker, the phone's
            // door (#78). Everything else a Mac attaches lives in the file
            // system, and "File" below covers it.
            Button {
                voice.otherAction()
                showPhotoPicker = true
            } label: {
                Label("Photo or Video…", systemImage: "photo.on.rectangle")
            }
        case .assistantPhoto:
            // The Mac's answer to the phone's assistant photo picker: its
            // own open panel, filtered to images and capped at the four the
            // model is shown (MacFilePicker.pickPictures). Present only
            // when BOTH locks are open — the operator configured a
            // deployment that can see, and this family's owner turned
            // `ai_vision` on — and absent rather than disabled when they
            // are not, because a server without the deployment must show
            // no surface at all rather than one that lies (protocol.md,
            // "Pictures").
            Button {
                pickPictures()
            } label: {
                Label("Show the Assistant a Photo…", systemImage: "photo")
            }
        case .camera:
            // Never offered here (`hasCamera: false`): the Mac has no
            // system camera to hand off to (S1.5 of
            // docs/audio-video-messages-2026-10-04.md).
            EmptyView()
        case .file:
            Button {
                pickAttachment()
            } label: {
                Label("File…", systemImage: "doc")
            }
        case .paste:
            // Inside the menu on purpose: the guard on the menu disables
            // attaching while an edit is in progress, and an item here
            // inherits it for free.
            //
            // Through `pasteFromClipboard` like every other door. This item
            // used to call `pasteAttachment` directly, so it answered
            // "There's nothing to paste." to a clipboard full of words —
            // and it is the ONLY door on this window that a text paste can
            // reach, because `.onPasteCommand` is filtered to non-text
            // types.
            Button {
                pasteFromClipboard()
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
            }
        case .voiceMessage:
            // Family and direct chats only — the assistant's chat has no
            // microphone and no recording at all (#79, S1.5, Decision 24).
            // With words typed or items staged it records beside them, and
            // the slot is Stop (row 3).
            Button {
                recordVoiceMessage()
            } label: {
                Label("Record Voice Message", systemImage: "mic")
            }
            // Not during a call, and not while this chat holds a voice
            // message that was not sent (S1.5, S2.8) — the menu's own guard
            // already covers an edit and a send in flight.
            .disabled(slotInputs.blocked != nil)
        case .videoMessage:
            // Right below voice, where round video is available (S1.5).
            Button {
                openVideoRecorder()
            } label: {
                Label("Record Video Message", systemImage: "video.circle")
            }
            .disabled(slotInputs.call)
        case .askAssistant:
            // The `@ai` button that stood in the row until #106, worded —
            // it types `@ai ` and puts the caret back in the field, as the
            // button did. The menu's guard covers an edit.
            Button {
                insertAssistantMention()
            } label: {
                Label("Ask the Assistant", systemImage: "sparkles")
            }
        case .location:
            Button {
                shareLocation()
            } label: {
                Label("Location", systemImage: "mappin.and.ellipse")
            }
        case .poll:
            // The family chat only, and the server agrees: a poll anywhere
            // else is `invalid_poll` (docs/protocol.md, "Polls").
            Button {
                voice.otherAction()
                showPollComposer = true
            } label: {
                Label("Poll…", systemImage: "chart.bar")
            }
        }
    }

    /// The paperclip and the field, with the stickers and the video button
    /// (or the paintbrush) INSIDE the field at its trailing edge — one view,
    /// so that the recording row can take its place whole (#79, S2.4).
    ///
    /// #106 (docs/composer-and-wide-layout-2026-10-20.md, 2.1): the phone's
    /// row. The `@ai` button left it for the `@` list and the paperclip's
    /// "Ask the Assistant"; the stickers moved from the front of the row to
    /// the field's trailing edge, where the video button — a sibling beside
    /// the slot until now — joins them as the outline glyph every other
    /// client draws. The field gets the width the chain of buttons took.
    private var composerControls: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                attachMenuContent
            } label: {
                Image(systemName: "paperclip")
                    .font(.system(size: 16))
                    // The accent colour, as every other control in the row
                    // and the phone's paperclip; dimmed by hand, because an
                    // explicit colour is not dimmed for it.
                    .foregroundStyle(composerIsBusy ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                    // Same box as the send button, so the two are
                    // optically level with each other and with the last
                    // line of text — bottom-aligning glyphs of different
                    // sizes lines up their edges, not their centres.
                    .frame(width: composerControl, height: composerControl)
                    .contentShape(Rectangle())
            }
            // A button-style menu drawn by SwiftUI, not `.borderlessButton`:
            // that one is an AppKit pop-up, which ignores the label's colour
            // AND its box — it drew the paperclip gray and sized to the bare
            // glyph, so bottom alignment left it lower than everything else.
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Attach a photo, video or file")
            // A tooltip is not a name: VoiceOver read this as "paperclip"
            // (#106, 3.7). The phone's label, which the UI tests find the
            // composer by.
            .accessibilityLabel("Attach a photo, video or file")
            // The Photos library, as on the phone (#78). Only outside the
            // assistant's chat — there "Show the Assistant a Photo…" is the
            // door, an images-only open panel — so photos AND videos here.
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $pickedMedia,
                maxSelectionCount: StagedAttachment.maxPerMessage,
                matching: .any(of: [.images, .videos]),
                // The library's own bytes, so a GIF arrives as a GIF and
                // can become an animation (#96) — the phone's reason.
                preferredItemEncoding: .current)
            .onChange(of: pickedMedia) { _, items in
                guard !items.isEmpty else { return }
                stagePickedMedia(items)
            }
            // Editing borrows the composer to rewrite an existing
            // message; there is no second attachment to add, and
            // attaching would post it as a new message while leaving the
            // edit banner armed. iOS and Android already gated this —
            // and a running send gates it too, or staging more media
            // mid-upload would arm a second, concurrent send.
            .disabled(composerIsBusy)

            messageField
        }
        .onChange(of: videoDoor == .hidden, initial: true) { _, hidden in
            if !hidden { videoDoorShownAtMS = VoiceComposer.uptimeMS() }
        }
    }

    /// The text and the glyphs at its trailing edge, in
    /// `ComposerRow.fieldGlyphs`' order: the stickers innermost, so the
    /// video button leaving at the first character never moves them.
    private var messageField: some View {
        HStack(alignment: .bottom, spacing: 4) {
            // Through `typedDraft`: only the person's own edits lift the
            // slot's activation guard (#79, S1.1).
            TextField("Message", text: typedDraft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                // The backstop for the door this side does not own: a
                // text paste into the focused field is handled by the
                // field editor, and intercepting it would mean an
                // NSViewRepresentable composer or a
                // CommandGroup(replacing: .pasteboard) that then owes
                // the whole text branch. The draft it leaves behind can
                // always be seen, so the protocol's 4000-character
                // ceiling is applied here for those, with the same
                // sentence the paste doors use.
                .onChange(of: draft) { _, updated in
                    guard let clamped = ComposerText.clamping(updated) else { return }
                    draft = clamped
                    mediaNotice = .failed(String(
                        localized: "A message can be at most \(ComposerText.bodyLimit) characters."))
                }
                .lineLimit(1...8)
                .focused($composerFocused)
                // Return is the slot on rows 2 to 5 only — Send or Save
                // here — and never a microphone: Return in an empty field
                // records nothing (#79, S1.3, S8.3).
                .onSubmit { returnPressed() }
                // Escape backs out of what the composer is primed
                // with, the phone's two cancel buttons from the
                // keyboard: an edit first (it borrowed the field and
                // gives the draft back), else the reply. Nothing
                // primed, nothing happens.
                .onExitCommand {
                    if editTarget != nil {
                        cancelEdit()
                    } else {
                        replyDraft = nil
                    }
                }
                // The text keeps the field's height while it is one line,
                // so the glyphs beside it sit level with it.
                .frame(minHeight: composerControl)
            fieldGlyphs
        }
    }

    /// The glyphs inside the field (`ComposerRow.fieldGlyphs`).
    @ViewBuilder
    private var fieldGlyphs: some View {
        let glyphs = ComposerRow.fieldGlyphs(
            stickers: showsStickers, paintbrush: showsPictureRequest, video: videoDoor != .hidden)
        if glyphs.contains(.stickers) {
            // The family's stickers, one click from the composer
            // (docs/protocol.md, "In the panel, one tap sends"). Absent
            // rather than disabled where there is nothing behind it —
            // see `showsStickers`.
            StickerComposerButton(side: composerControl, glyph: 16) { item in
                sendSticker(item)
            }
            .disabled(composerIsBusy)
        }
        if glyphs.contains(.paintbrush) {
            Button {
                insertDrawToken()
            } label: {
                Image(systemName: "paintbrush")
                    .font(.system(size: 15))
                    // The accent colour, as the stickers beside it and the
                    // phone's paintbrush; dimmed by hand while editing.
                    .foregroundStyle(editTarget == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .frame(width: composerControl, height: composerControl)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Ask for a picture")
            // The tooltip was its only name (#106, 3.7).
            .accessibilityLabel("Ask for a picture")
            .disabled(editTarget != nil)
        }
        // The video button, at the field's trailing edge (S1.4).
        if glyphs.contains(.video) {
            videoDoorButton
        }
    }

    private var canSend: Bool {
        guard !isSending else { return false }
        // Something staged is enough on its own: an attachment does not
        // need a caption, which is the phone's rule too.
        if !staged.isEmpty { return true }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Send where this Mac is, once.
    ///
    /// The same one-tap shape as the phone: "share my location" is what
    /// people mean, and a map to drag a pin around is a different feature.
    /// A sandboxed Mac additionally needs the
    /// `com.apple.security.personal-information.location` entitlement, or
    /// CoreLocation refuses without explaining itself.
    private func shareLocation() {
        guard !isSending else { return }
        voice.otherAction()
        Task {
            // Permission is settled BEFORE `isSending`, which here disables
            // the attach menu AND `canSend` — the Send button itself. A
            // person reading the system alert would otherwise find the
            // composer bricked for as long as they took over it, and the
            // Mac's alert has no time limit at all. The phone does the same
            // thing for the same reason (#41).
            switch await locationProvider.requestPermission() {
            case .allowed:
                break
            case .denied:
                mediaNotice = .failed(String(
                    localized:
                        "Family needs permission to use your location. Turn it on in System Settings."
                ))
                return
            case .unanswered:
                // Nothing was taken and nothing is running: the menu item
                // is still there and asking again is one click. On the Mac
                // this is rare — the alert stays up until it is answered —
                // and there is deliberately no "became active" hook here to
                // manufacture it, because a cmd-tab would then declare
                // silence over an alert still on screen.
                return
            }
            guard !isSending else { return }
            isSending = true
            defer { isSending = false }
            do {
                let fix = try await locationProvider.currentFix()
                // Read and clear together, so a caption typed while the fix
                // was arriving travels with the pin rather than being lost
                // — and so a primed reply is not left armed for the next
                // ordinary message. That pair of bugs has been fixed here
                // once already, on the media path.
                let caption = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                let quote = replyDraft
                draft = ""
                replyDraft = nil
                owesSendPin = true
                let queued = coordinator.sendLocation(
                    latitude: fix.latitude,
                    longitude: fix.longitude,
                    accuracyM: fix.accuracyM,
                    label: nil,
                    caption: caption,
                    replyTo: quote,
                    mentions: resolvedMentions(in: caption),
                    in: chatID)
                if queued == nil {
                    // Through the guarded restore, like every other send
                    // here: a location fix can take twenty seconds, and
                    // assigning unconditionally would wipe whatever was
                    // typed while it was being acquired.
                    restoreComposer(caption: caption, quote: quote)
                    mediaNotice = .failed(String(localized: "Could not share your location."))
                }
            } catch LocationProvider.Failure.denied {
                // The prompt was settled above; reaching here means the
                // permission was taken away in System Settings while the
                // hunt was running.
                mediaNotice = .failed(String(
                    localized:
                        "Family needs permission to use your location. Turn it on in System Settings."
                ))
            } catch {
                mediaNotice = .failed(String(localized: "Could not find your location."))
            }
        }
    }

    /// Offer the mention only where it does something: the family chat,
    /// on a server that actually has an assistant. An absent `assistant`
    /// on `GET /families/mine` is the whole capability check
    /// (docs/protocol.md, "Mentioning the assistant in the family chat").
    /// Whether the composer offers the sticker button at all — the phone's
    /// rule (`StickerDoor`): in EVERY chat a message can be sent in, the
    /// assistant's own included, and absent only where there is nothing
    /// behind it — a server that predates the pack omits its limits, and a
    /// button there would open onto a 404.
    private var showsStickers: Bool { stickerDoor != .absent }

    private var stickerDoor: StickerDoor {
        StickerDoor.of(
            offersStickers: AppSettings.offersStickers,
            chatKind: chat?.kind,
            hasAssistant: AppSettings.assistantUserID != nil,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt)
    }

    /// The sticker door, and a send door like any other — so it reads the
    /// quote and clears it together. The draft is NOT touched: a sticker is
    /// its own message. The quote goes only once the send is QUEUED; a
    /// sticker whose bytes are neither here nor reachable leaves the
    /// composer as it was, with a sentence saying why.
    ///
    /// In the assistant's chat, before a member has agreed, it goes through
    /// the consent question exactly as words do (`send`) — the sheet holds
    /// the sticker and it goes on a yes — never around it.
    private func sendSticker(_ item: PackItemSnapshot) {
        // Somebody did something else: the slot's activation guard goes
        // (#79, S1.1).
        voice.otherAction()
        switch stickerDoor {
        case .absent:
            return
        case .asksFirst:
            afterAssistantConsent = { sendSticker(item) }
            showAssistantConsent = true
            return
        case .open:
            break
        }
        let quote = replyDraft
        Task {
            guard await coordinator.sendSticker(item, replyTo: quote, in: chatID) != nil else {
                mediaNotice = .failed(String(
                    localized: "Couldn't send that sticker. Check your connection and try again."))
                return
            }
            if replyDraft == quote { replyDraft = nil }
        }
    }

    /// Where `@ai` does something — the first entry of the `@` list and the
    /// paperclip's "Ask the Assistant" since #106 took its button out of the
    /// row. The phone's rule (ConversationView.offersAssistant).
    private var offersAssistant: Bool {
        ChatRules.offersAssistantMention(chat?.kind) && AppSettings.assistantUserID != nil
            // And a server that names nobody offers no assistant here
            // either: a consent screen with a hole where the recipient
            // goes is not consent (protocol.md, "Consenting to the
            // assistant").
            && AssistantConsent.isAvailable(processor: AppSettings.assistantProcessor)
    }

    /// Would this draft reach an assistant this server refuses to name?
    private var assistantIsUnnamed: Bool {
        guard editTarget == nil else { return false }
        return AssistantConsent.isWithheldFromAnUnnamedAssistant(
            chatKind: chat?.kind,
            body: draft,
            hasAssistant: AppSettings.assistantUserID != nil,
            processor: AppSettings.assistantProcessor)
    }

    /// Would this draft go to the model with nobody having agreed yet?
    private var assistantConsentNeeded: Bool {
        // Not while the composer is borrowed for an edit — see the phone.
        guard editTarget == nil else { return false }
        return AssistantConsent.isRequired(
            chatKind: chat?.kind,
            body: draft,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt)
    }

    /// The assistant's own chat: two participants, so a message that is
    /// not mine is its.
    private var isAssistantChat: Bool { chat?.kind == "ai" }

    /// Both locks, and only in the assistant's own chat — the phone's rule,
    /// from the same two facts, so a family that turned pictures on cannot
    /// find them on one device and not the other.
    ///
    /// Neither lock is consent for a particular photograph: that is the
    /// third thing, and it is the member choosing this one in this panel
    /// for this question (protocol.md, "Pictures").
    private var showsPictureAttach: Bool {
        AssistantSurfaces.offersPictureAttach(
            isAssistantChat: isAssistantChat,
            serverCanSee: AppSettings.assistantVision,
            familyAllows: session.family?.aiVision == true)
    }

    /// The `/draw` affordance. No family switch, deliberately: what leaves
    /// on such a request is the words after the token and nothing else.
    private var showsPictureRequest: Bool {
        isAssistantChat && AppSettings.offersPictureRequests
    }

    /// What the composer says out loud before a photograph goes — the
    /// phone's sentences, because it is the same disclosure and a family
    /// reading two different ones would reasonably wonder which is true.
    private var pictureNotice: String? {
        guard isAssistantChat else { return nil }
        // EVERY staged photograph, before any bound — the phone's rule and
        // the phone's reason (ConversationView.pictureNotice).
        let photos = staged.filter { $0.prepared.kind == AttachmentDTO.Kind.photo }
        guard !photos.isEmpty else { return nil }
        guard showsPictureAttach else {
            return String(localized: "The assistant on this server can't look at pictures, so it will be told a photo is here but won't be shown it.")
        }
        let carried = AssistantPictureLimits.carried(
            photos,
            kind: { $0.prepared.kind },
            mime: { $0.assistantWireMIME },
            bytes: { $0.assistantWireBytes })
        if carried.count < photos.count {
            return String(localized: "A photo here is too large, or in a format the model can't read, so it will be told it's here but won't be shown it.")
        }
        if photos.count > AssistantPictureLimits.maxPerQuestion {
            return String(localized: "The first \(AssistantPictureLimits.maxPerQuestion) photos go to the model your server is set up to use. The rest are named to it, not shown.")
        }
        return String(localized: "This goes to the model your server is set up to use, with your question. Nothing else from this chat does.")
    }

    /// The family composer's sentence for an `@ai` draft about to carry a
    /// photo (#56) — the phone's rule, `MentionPictureNotice`, for the
    /// phone's reason: one disclosure, one sentence, on both platforms.
    /// With the owner's `ai_history_photos` on it also says that the chat's
    /// most recent photos may go, "up to N", and shows for a bare `@ai`
    /// draft (protocol.md, "Recent photos from the family chat").
    private var mentionPictureNotice: String? {
        guard isFamilyOrGroup else { return nil }
        return MentionPictureNotice.of(
            draft: draft,
            staged: staged.map(\.assistantPictureCandidate),
            quoted: quotedAttachments.map(AssistantPictureCandidate.init(attachment:)),
            serverCanSee: AppSettings.assistantVision,
            familyAllows: session.family?.aiVision == true,
            familyHistory: session.family?.aiHistory == true,
            familyHistoryPhotos: session.family?.aiHistoryPhotos == true,
            serverCanDraw: AppSettings.offersPictureRequests
        )?.sentence
    }

    /// The attachments of the message a reply is primed on, from this
    /// chat's own rows — `ReplyToDTO` carries an excerpt and nothing else.
    private func quotedAttachmentList(for serverID: Int64?) -> [AttachmentDTO] {
        guard let serverID else { return [] }
        return messages.first { $0.serverID == serverID }?.attachmentList ?? []
    }

    /// The picture door: an image-only open panel, then the ordinary
    /// ingestion path so the downscale, the ceiling and the cap all still
    /// apply. Not a second staging path — that is the whole rule `ingest`
    /// exists to keep.
    private func pickPictures() {
        voice.otherAction()
        ingest(MacFilePicker.pickPictures())
    }

    /// Whether the draft is being written as a picture request, on a
    /// server that can draw, in a chat where it reaches the assistant — the
    /// phone's rule, `PictureRequestHint`, for the phone's reason.
    private var showsPictureRequestHint: Bool {
        PictureRequestHint.showsInComposer(
            chatKind: chat?.kind,
            draft: draft,
            isEditing: editTarget != nil,
            offersPictures: AppSettings.offersPictureRequests)
    }

    /// Put `/draw ` at the FRONT of the draft and put the caret back.
    ///
    /// At the front rather than appended, which is the one place this
    /// differs from the mention button: the token is only a request when it
    /// is the first thing in the body (protocol.md, "Pictures").
    private func insertDrawToken() {
        voice.otherAction()
        let token = AssistantMention.drawToken
        guard !AssistantMention.asksForPicture(draft) else {
            composerFocused = true
            return
        }
        let rest = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = rest.isEmpty ? "\(token) " : "\(token) \(rest)"
        composerFocused = true
    }

    /// Put `@ai ` in the draft and put the caret back in the field.
    ///
    /// Appended rather than inserted at the caret, for the reason the phone
    /// has: SwiftUI's TextField publishes no selection, so "at the caret"
    /// is not knowable, and moving somebody's cursor is worse than adding
    /// to the end of what they were writing.
    private func insertAssistantMention() {
        voice.otherAction()
        let token = AssistantMention.token
        guard !AssistantMention.mentions(draft) else {
            composerFocused = true
            return
        }
        if draft.isEmpty {
            draft = "\(token) "
        } else if draft.hasSuffix(" ") {
            draft += "\(token) "
        } else {
            draft += " \(token) "
        }
        composerFocused = true
    }

    /// The name above a bubble in the family chat.
    ///
    /// The roster alone is not enough any more: the assistant answers here
    /// whenever somebody mentions it, and its reserved account belongs to
    /// no family, so it is in no roster by design. Without this the run
    /// head would draw a bubble with no name at all.
    private func senderName(for userID: Int64) -> String? {
        if let assistantID = AppSettings.assistantUserID, userID == assistantID {
            return AppSettings.assistantName ?? String(localized: "Assistant")
        }
        return memberNames[userID]
    }

    /// Who a quoted sender is, matching the phone's wording.
    private func quoteAuthorName(_ userID: Int64) -> String {
        if userID == coordinator.currentUserID { return String(localized: "You") }
        // In the FAMILY chat the assistant answers whenever somebody
        // mentions it, and there is no "the other participant" shortcut
        // there. Its id comes from `GET /families/mine`.
        if let assistantID = AppSettings.assistantUserID, userID == assistantID {
            return AppSettings.assistantName ?? String(localized: "Assistant")
        }
        // In its OWN chat the account is deliberately not in the roster, so
        // anyone who is not me is it.
        if chat?.kind == "ai" { return chat?.title ?? String(localized: "Someone") }
        return memberNames[userID] ?? String(localized: "Someone")
    }

    private var typingLine: String? {
        let ids = coordinator.typingUserIDs(in: chatID)
        guard !ids.isEmpty else { return nil }
        let names = ids.map { memberNames[$0] ?? String(localized: "Someone") }
        return names.count == 1
            ? String(localized: "\(names[0]) is typing…")
            : String(localized: "\(names.joined(separator: ", ")) are typing…")
    }

    /// Tell the coordinator what the person at this window can actually
    /// see — the only thing that marks a chat read (ChatPresence).
    ///
    /// `isAtNewest` is the bottom sentinel's geometry, and it is passed in
    /// rather than read from state so the sentinel can hand over the value
    /// it just computed. It is also why nothing calls this from
    /// `onChange(of: composerHeight)`: a reply banner GROWS the composer,
    /// which takes the sentinel out of the viewport before the re-pin puts
    /// it back, so for one layout pass the flag is false. False is the safe
    /// direction — it reads nothing — and the sentinel publishes the truth
    /// again the moment the re-pin lands.
    ///
    /// The guard is what makes several conversation windows work. Presence
    /// is ONE value, so a window that is not key may only speak when the
    /// claim is already its own or nobody holds one — otherwise a window
    /// sitting behind everything else would overwrite what the window the
    /// user IS looking at published, purely because a message landed in it,
    /// and stop that window reading anything.
    private func publishPresence(isAtNewest: Bool) {
        let isKey = windowActivation == .key
        guard isKey || coordinator.presence == nil || coordinator.presence?.chatID == chatID else {
            return
        }
        // ANDed with `hasSettled`, which is what makes the initial value
        // of `isPinnedToBottom` stop mattering: before the opening routine
        // has placed the thread, every caller here — the sentinel's first
        // geometry, a window becoming key, a message arriving — is
        // describing a layout that has not happened yet.
        coordinator.updatePresence(
            chatID: chatID, isAtNewest: hasSettled && isAtNewest, isFrontmost: isKey)
    }

    private func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)

        // Ask before anything reaches the model. The server refuses it
        // with `assistant_consent_required` regardless; asking here is
        // what keeps the message in hand while the question is answered
        // (protocol.md, "Consenting to the assistant").
        if editTarget == nil,
            AssistantConsent.isRequired(
                chatKind: chat?.kind,
                body: body,
                processor: AppSettings.assistantProcessor,
                agreedAt: session.assistantConsentAt)
        {
            afterAssistantConsent = { send() }
            showAssistantConsent = true
            return
        }
        // A server that will not say who answers gets nothing at all.
        if editTarget == nil, assistantIsUnnamed { return }

        // Edit mode borrows the composer. The field clears only once the
        // server takes it — a refused edit leaves the text there to fix,
        // which is the phone's rule too.
        if let target = editTarget {
            guard !body.isEmpty, !editInFlight else { return }
            editInFlight = true
            Task {
                let refusal = await coordinator.edit(
                    messageServerID: target.messageID, in: chatID, body: body)
                editInFlight = false
                // A refusal is said, with the words left to fix — it used
                // to leave the banner up and say nothing (#213).
                if let refusal {
                    mediaNotice = .failed(refusal.notice)
                    return
                }
                if mediaNotice?.isFailure == true { mediaNotice = nil }
                editTarget = nil
                draft = target.original
            }
            return
        }

        // Attachments take whatever is typed as their caption, so this
        // comes BEFORE the empty-body guard: attachments on their own are
        // a perfectly good message.
        if !staged.isEmpty {
            sendStaged(staged, caption: body)
            return
        }
        guard !body.isEmpty else { return }

        // Read and clear together: the quote belongs to the message being
        // sent, and leaving it primed would silently quote the next one.
        let quote = replyDraft
        draft = ""
        replyDraft = nil
        // Declared before the row exists, because that is the only moment
        // this is knowable without guessing (see `owesSendPin`).
        owesSendPin = true
        coordinator.send(body: body, in: chatID, replyTo: quote, mentions: resolvedMentions(in: body))
    }

    /// The poll door, and a send door like any other.
    ///
    /// Two things every other door on this window already does. The quote
    /// is read and cleared together, because a poll may be a reply and
    /// leaving the banner armed would silently quote the next ordinary
    /// message. And the pin is DECLARED here, not inferred later: the Mac
    /// follows an arrival only for somebody who pressed Send
    /// (`ThreadFollow.followsArrival`), so a poll created from up in
    /// history would otherwise land off-screen and pressing Create would
    /// look like nothing happened.
    ///
    /// Armed only on a localID: `sendPoll` refuses an empty question or a
    /// bad option list and returns nil, and a pin left armed with no row
    /// coming would spend itself on somebody else's next message — the
    /// case `restoreComposer` exists for.
    private func sendPoll(question: String, options: [String]) {
        // A poll's QUESTION is the body, so an `@ai` in it asks the
        // assistant exactly as a typed message does.
        if AssistantConsent.isRequired(
            chatKind: chat?.kind,
            body: question,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt)
        {
            afterAssistantConsent = { sendPoll(question: question, options: options) }
            showAssistantConsent = true
            return
        }
        let quote = replyDraft
        guard coordinator.sendPoll(
            question: question, options: options, in: chatID, replyTo: quote,
            mentions: resolvedMentions(in: question)) != nil
        else {
            // Nothing was queued — no row will say so either.
            mediaNotice = .failed(String(localized: "Couldn't send that — try again."))
            return
        }
        replyDraft = nil
        owesSendPin = true
    }

    private func beginReply(_ message: MessageSnapshot) {
        guard let serverID = message.serverID else { return }
        voice.otherAction()
        editTarget = nil
        // Decided HERE, before the banner grows the composer: afterwards the
        // sentinel has left the viewport and the answer would always be
        // "they were not at the bottom".
        composerPriming = .reply(isPinnedToBottom: isPinnedToBottom)
        replyDraft = ReplyToDTO(
            messageID: serverID,
            senderID: message.senderID,
            // Cut the way the server cuts (scalars, not graphemes) so the
            // quote does not visibly change length when the ack lands.
            excerpt: ReplyToSnapshot.excerpt(of: message.body))
        composerFocused = true
    }

    private func beginEdit(_ message: MessageSnapshot) {
        guard let serverID = message.serverID else { return }
        voice.otherAction()
        replyDraft = nil
        // The same capture a reply makes, for the same reason and at the
        // same moment: the edit banner and the prefilled (often multi-line)
        // draft grow the composer just as a reply banner does, and a reader
        // rewriting something from history must not be thrown to the newest
        // message. The phone has always done this; the Mac forgot.
        composerPriming = .edit(isPinnedToBottom: isPinnedToBottom)
        // The draft in progress is not thrown away: it comes back when the
        // edit is cancelled or lands.
        editTarget = (messageID: serverID, original: draft)
        draft = message.body
        composerFocused = true
    }

    private func cancelEdit() {
        guard let target = editTarget else { return }
        editTarget = nil
        draft = target.original
    }

    /// A file has nothing to view: hand it to whatever opens it — and say
    /// so when that fails, which it used to do in silence (#183).
    private func openFile(_ attachment: AttachmentDTO) {
        run(.open, on: attachment, named: attachment.name ?? "")
    }

    /// Save… or Share… from a message's menu (#183), under the name the
    /// shared rule gives (#138): its kind and when the message was sent.
    private func perform(
        _ action: MacAttachmentExport.Action, on attachment: AttachmentDTO,
        of message: MessageSnapshot
    ) {
        run(action, on: attachment, named: AttachmentSaving.fileName(
            for: attachment, in: message.attachments, sentAt: message.createdAt))
    }

    /// One attachment door, said in the strip: "Preparing…" while the bytes
    /// come, then "Saved" or what went wrong. The end of the download clears
    /// "Preparing…" by the preparations' own rule — not while a dropped clip
    /// is still being encoded, whose Cancel lives on that line.
    private func run(
        _ action: MacAttachmentExport.Action, on attachment: AttachmentDTO, named name: String
    ) {
        let anchor = MacAttachmentExport.Anchor.here()
        Task {
            let outcome = await MacAttachmentExport.perform(
                action, on: attachment, named: name, from: anchor, coordinator: coordinator,
                busy: { working in
                    if working {
                        mediaNotice = Self.preparingNotice
                    } else if preparations.isEmpty, mediaNotice == Self.preparingNotice {
                        mediaNotice = nil
                    }
                })
            switch outcome {
            case .saved(let url): mediaNotice = .saved(url)
            case .failed(let reason): mediaNotice = .failed(reason)
            case .cancelled, .handedOver: break
            }
        }
    }

    /// "File": the open panel. On the Mac most of what people attach lives
    /// in the file system, and the same panel covers photos, videos and
    /// documents alike; the Photos library has its own door, "Photo or
    /// Video" (#78). Multi-select since a message carries up to ten. What
    /// happens to the chosen files is `ingest`'s, which is also what a drop
    /// lands in.
    private func pickAttachment() {
        voice.otherAction()
        ingest(MacFilePicker.pickMany())
    }

    /// "Photo or Video": prepare and stage what the photo picker handed
    /// over, in picked order — the phone's path (`PickedMediaPrep`, the
    /// same code), into this window's `stageIfWanted`, so the downscale,
    /// the ceiling and the ten-per-message cap all apply exactly as they
    /// do for `ingest`. Like `ingest` it stops at the cap rather than
    /// preparing items it is about to throw away.
    private func stagePickedMedia(_ items: [PhotosPickerItem]) {
        prepare {
            defer { pickedMedia = [] }
            let limit = MediaPrep.sizeLimit
            // Said when the batch is over, where the next item's `stage`
            // cannot clear it (#252).
            var failures = BatchFailures()
            for (index, item) in items.enumerated() {
                guard !Task.isCancelled else { break }
                let prepared: MediaPrep.Prepared
                do {
                    // An animated picture becomes an animation (#96),
                    // except in the assistant's chat.
                    prepared = try await PickedMediaPrep.prepare(
                        item, limit: limit, animates: !isAssistantChat)
                } catch PickedMediaPrep.Failure.unreadableVideo {
                    failures.add(String(localized: "Couldn't read that video."))
                    continue
                } catch PickedMediaPrep.Failure.unreadableItem {
                    failures.add(String(localized: "Couldn't read that item."))
                    continue
                } catch MediaPrep.PrepError.tooLargeAfterCompression {
                    failures.add(String(localized: "Still too large after compressing — try a shorter clip."))
                    continue
                } catch {
                    guard !Task.isCancelled else { break }
                    failures.add(String(localized: "Couldn't prepare that item."))
                    continue
                }
                guard stageIfWanted(prepared, moreToCome: index < items.count - 1) else {
                    noteRefusal(in: &failures)
                    break
                }
            }
            if let failure = failures.message { preparationFailed(failure) }
        }
    }

    /// THE file-ingestion path on this window: prepare each file and stage
    /// it, in order, one at a time.
    ///
    /// Extracted so the drop destination cannot become a second one. That
    /// is the whole risk in adding drag and drop — a parallel path that
    /// skips the 100 MB ceiling, or the photo downscale, or the animated-GIF
    /// rule, or the ten-per-message cap, and then differs from the attach
    /// panel in ways nobody notices until a send fails. Every one of those
    /// lives below `MediaPrep.prepare(fileAt:)` and `stage`, so both doors
    /// inherit all of them by construction.
    ///
    /// Sequential, because ten re-encodes at once is how a machine stalls.
    private func ingest(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        prepare {
            // Said when the batch is over, where the next item's `stage`
            // cannot clear it (#252).
            var failures = BatchFailures()
            for (index, url) in urls.enumerated() {
                do {
                    // Stop at the cap instead of preparing the rest and
                    // throwing them away: `stage` refuses past ten and says
                    // so, and a drop of twenty videos would otherwise spend
                    // minutes re-encoding ten it is about to delete. The cap
                    // and its notice stay `stage`'s — this only asks whether
                    // the last one landed. (A cancelled one did not, which
                    // ends the batch the same way.)
                    guard stageIfWanted(
                        try await MediaPrep.prepare(
                            fileAt: url, limit: MediaPrep.sizeLimit, animates: !isAssistantChat),
                        moreToCome: index < urls.count - 1)
                    else {
                        noteRefusal(in: &failures)
                        break
                    }
                } catch MediaPrep.PrepError.tooLargeAfterCompression {
                    failures.add(String(localized: "That file is over the 100 MB limit."))
                } catch {
                    guard !Task.isCancelled else { break }
                    failures.add(String(localized: "Couldn't read that file."))
                }
            }
            if let failure = failures.message { preparationFailed(failure) }
        }
    }

    /// What the notice says while something is being prepared — one value,
    /// because the Cancel button and the end of a preparation both have to
    /// recognise it among the other things the notice says it is busy with.
    private static var preparingNotice: Notice { .busy(String(localized: "Preparing…")) }

    /// Run one door's preparation: "Preparing…" in the notice, and a handle
    /// in `preparations` for as long as it runs. Several can run at once on
    /// this window — a second drop while the first is still encoding — which
    /// is why they are counted rather than held in one slot.
    private func prepare(_ work: @escaping @MainActor () async -> Void) {
        mediaNotice = Self.preparingNotice
        let id = UUID()
        preparations[id] = Task {
            await work()
            preparations[id] = nil
            // A batch that ended on a cancelled or skipped item, with
            // nothing else still running, has nothing left to say.
            if preparations.isEmpty, mediaNotice == Self.preparingNotice { mediaNotice = nil }
        }
    }

    /// Stop everything being prepared. Each door's own `catch` cleans up
    /// what it was working on; `stageIfWanted` and `preparationFailed` are
    /// what keep a cancelled one from staging or complaining.
    private func cancelPreparations() {
        guard !preparations.isEmpty else { return }
        for task in preparations.values { task.cancel() }
        preparations = [:]
        if mediaNotice == Self.preparingNotice { mediaNotice = nil }
    }

    /// `stage`, from inside a preparation — unless that preparation was
    /// cancelled while the item was being made, in which case the item is
    /// thrown away instead (`MediaPrep.discard`, which never deletes the
    /// person's own file): a cancel can land after the last `await`
    /// returned, where nothing throws.
    ///
    /// `moreToCome` keeps "Preparing…" (and its Cancel) up between the
    /// items of a batch. `stage` clears the notice, which was right when
    /// the next item took no time; with a transcode per clip it left the
    /// second of three videos encoding behind a composer that said nothing.
    @discardableResult
    private func stageIfWanted(_ prepared: MediaPrep.Prepared, moreToCome: Bool = false, voiceNote: Bool = false) -> Bool {
        guard !Task.isCancelled else {
            MediaPrep.discard(prepared)
            return false
        }
        let took = stage(prepared, voiceNote: voiceNote)
        if took, moreToCome, mediaNotice == nil { mediaNotice = Self.preparingNotice }
        return took
    }

    /// Say what went wrong with a preparation — unless it was cancelled,
    /// which is not something going wrong.
    private func preparationFailed(_ message: String) {
        guard !Task.isCancelled else { return }
        mediaNotice = .failed(message)
    }

    /// An item `stageIfWanted` turned away, counted with the batch's other
    /// failures (#252). At the cap `stage` has just said "You can attach up
    /// to 10 items."; the batch's own report would otherwise replace that,
    /// or an earlier failure would be lost under it. Counted together they
    /// become the summary. A cancelled item says nothing, as ever.
    private func noteRefusal(in failures: inout BatchFailures) {
        if case .failed(let refusal) = mediaNotice { failures.addOnce(refusal) }
    }

    /// Something was dropped on the window. True when this view took it.
    ///
    /// The rule is `DroppedAttachment.decide` and lives outside this view so
    /// it can be tested; this is only the doing.
    ///
    /// THE SANDBOX: a dropped file needs no entitlement this app is missing.
    /// `com.apple.security.files.user-selected.read-write` is already in
    /// FamilyConnect-macOS.entitlements (widened from read-only on
    /// 2026-08-31 for the viewer's Save a copy) and read-write subsumes the
    /// read a drop needs — a drag is a user-selection gesture like the open
    /// panel, and AppKit hands the pasteboard's sandbox extension over with
    /// the URL. Security-scoping is handled where it always was: both
    /// `MediaPrep.prepareFile` and `prepareAudio` bracket their copy in
    /// start/stopAccessingSecurityScopedResource, and the photo branch of
    /// `prepare(fileAt:)` brackets its read. Those calls are correct for a
    /// dragged URL without knowing it is one — `startAccessing…` returns
    /// false for a panel or drag URL and true for a bookmark, and the guard
    /// on the Bool is what makes both right.
    private func drop(_ urls: [URL]) -> Bool {
        guard !composerIsBusy else {
            mediaNotice = .failed(composerBusyNotice)
            return false
        }
        // A drop is the person's own change: staging is never guarded
        // (#79, S1.1).
        voice.otherAction()
        switch DroppedAttachment.decide(urls, isDirectory: isDirectory) {
        case .attach(let files):
            ingest(files)
            return true
        case .link(let links):
            // Nothing to attach — the bytes are on somebody else's server —
            // so it goes where the clipboard already sends a link: into the
            // draft, as words, through the one appender that knows the
            // 4000-character ceiling. Nothing is sent; it sits in the field
            // to be edited or deleted.
            appendToDraft(links.map(\.absoluteString).joined(separator: "\n"))
            return true
        case .nothing:
            // A folder, or a bundle, or an empty drop. Refusing it is the
            // answer AND the feedback: the drag springs back to where it
            // came from, which is what every Mac app does with something it
            // cannot take, and is more honest than a notice under a
            // composer the person was not looking at.
            return false
        }
    }

    /// The one piece of file-system IO the drop rule needs, done here
    /// because here is where the drag's sandbox grant applies.
    ///
    /// Unreadable counts as a directory — i.e. as "not something to
    /// attach". A URL this cannot even probe is one `MediaPrep` could not
    /// have read either, and refusing it springs the drag back instead of
    /// staging something that fails later.
    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? true
    }

    /// The guard every attachment door carries: the composer is borrowed
    /// for an edit, or a send is already running. Named once so the menu,
    /// the paste command and the rule's `busy` branch cannot drift apart.
    private var composerIsBusy: Bool {
        editTarget != nil || isSending
    }

    /// WHICH busy it is, because the two have different ways out. Said by
    /// the paste door and the drop door from one place, so a person who
    /// drops a file mid-upload reads the same sentence as one who pastes.
    private var composerBusyNotice: String {
        editTarget != nil
            ? String(localized: "Finish editing before attaching something.")
            : String(localized: "Wait until the current attachment is done.")
    }

    /// EVERY paste door on this window, and the only one.
    ///
    /// The attach menu's Paste item and ⌘V both end up here, and neither
    /// repeats a word of the policy: `ClipboardAttachment.door` reads the
    /// pasteboard's free probes, applies the one rule, and names the single
    /// thing to do. Both doors used to decide for themselves — one answered
    /// "There's nothing to paste." to a clipboard of words, the other
    /// returned in silence whenever the composer was busy.
    private func pasteFromClipboard() {
        // A paste is the person's own change (#79, S1.1).
        voice.otherAction()
        switch ClipboardAttachment.door(composerIsBusy: composerIsBusy) {
        case .attach:
            pasteAttachment()
        case .type:
            pasteText()
        case .busy:
            mediaNotice = .failed(composerBusyNotice)
        case .nothing:
            mediaNotice = .failed(String(localized: "There's nothing to paste."))
        }
    }

    /// The clipboard's words, into the draft.
    ///
    /// Appended rather than inserted at the caret, for the reason
    /// `insertAssistantMention` has right above: SwiftUI's TextField
    /// publishes no selection before macOS 15, the deployment target is 14,
    /// and appending is what this composer already does everywhere else.
    ///
    /// This runs when ⌘V reached the window without the field editor taking
    /// it — a paste with the focus somewhere else — and whenever the attach
    /// menu's Paste item is chosen. A text paste INTO the focused field is
    /// still the field's own, and is not intercepted.
    ///
    /// The ceiling is the protocol's (docs/protocol.md, "Limits": 4000
    /// characters), refused here rather than by a Send that comes back
    /// `message_too_long` long after the clipboard has moved on.
    private func pasteText() {
        guard let text = ClipboardAttachment.pendingText, !text.isEmpty else {
            mediaNotice = .failed(String(localized: "There's nothing to paste."))
            return
        }
        appendToDraft(text)
    }

    /// Words onto the end of the draft, against the protocol's ceiling.
    ///
    /// Shared by the paste door and by a dropped link, so both refuse at the
    /// same 4000 characters with the same sentence. The wording still says
    /// "pasted" for the truncation case: a dropped link is a handful of
    /// characters and can only hit it against a draft that was already
    /// nearly full, which is the paste story anyway.
    private func appendToDraft(_ text: String) {
        switch ComposerText.appending(text, to: draft) {
        case .appended(let updated):
            draft = updated
            mediaNotice = nil
        case .truncated(let updated):
            draft = updated
            mediaNotice = .failed(String(
                localized: "A message can be at most \(ComposerText.bodyLimit) characters. The rest wasn't pasted."))
        case .full:
            mediaNotice = .failed(String(
                localized: "The message is already at the \(ComposerText.bodyLimit)-character limit."))
        }
        composerFocused = true
    }

    /// Attach whatever is on the clipboard.
    ///
    /// Reached only once the rule has said `.attachment`: `prepare` takes
    /// the best representation it can find, which on a clipboard holding
    /// both words and a picture is the picture — so leaving it to arbitrate
    /// would quietly contradict the rule.
    ///
    /// Staged, never sent: a paste that posted a message by itself would be
    /// a trap, because ⌘V is a reflex and the clipboard is not always what
    /// its owner thinks it is.
    private func pasteAttachment() {
        prepare {
            do {
                stageIfWanted(try await ClipboardAttachment.prepare(
                    limit: MediaPrep.sizeLimit, animates: !isAssistantChat))
            } catch ClipboardAttachment.Failure.nothingToPaste {
                preparationFailed(String(localized: "There's nothing to paste."))
            } catch MediaPrep.PrepError.tooLargeAfterCompression {
                // The same ceiling and the same wording every other door
                // uses; a pasted item is not a special kind of too big.
                preparationFailed(String(localized: "That file is over the 100 MB limit."))
            } catch {
                preparationFailed(String(localized: "Couldn't prepare that item."))
            }
        }
    }

    // MARK: - Voice messages from the Send slot (#79, Phase 1)

    /// What the composer is, for the slot (S1.2). Recording only ever comes
    /// from the voice flow's own state, so the slot, the menu bar and the
    /// reducer cannot disagree about whether something records.
    ///
    /// **busy** is the Mac's own attachment guard: a send in flight
    /// (`isSending` — a location being found). An edit is not busy here; it
    /// is S1.3's row 4, which comes first.
    private var slotInputs: ComposerSlot.Inputs {
        ComposerSlot.Inputs(
            recorderOpen: videoRecorder?.isOpen ?? false,
            recording: voice.state.recording,
            editing: editTarget != nil,
            draftBlank: draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            staged: !staged.isEmpty,
            assistantChat: isAssistantChat,
            canRecord: true,
            call: !calls.isIdle,
            busy: isSending,
            notSent: !notSentHere.isEmpty)
    }

    /// The trailing slot (S1.3).
    private var slot: ComposerSlot { ComposerSlot.of(slotInputs) }

    /// The dimmed row a recording would meet now — the same precedence as
    /// rows 7 to 9 — read without the chat's query, so the voice flow can
    /// ask it from a closure.
    private var slotBlocked: ComposerSlot.Dimmed? {
        ComposerSlot.Inputs(call: !calls.isIdle, busy: isSending, notSent: !notSentHere.isEmpty).blocked
    }

    /// Family and direct chats record; the assistant's chat has no
    /// microphone and no Record Voice Message (S1.3 row 6, S1.5).
    private var offersVoiceMessages: Bool { !isAssistantChat }

    /// The slot itself (S1.3, S8.3).
    private var recordSendSlot: some View {
        MacRecordSendSlot(
            slot: slot,
            canSend: canSend,
            side: composerControl,
            focusRequest: voice.slotFocusRequest,
            onActivate: { activateSlot() },
            onRecordFromMenu: { recordVoiceMessage() },
            offersVideo: roundAvailable,
            onRecordVideo: { openVideoRecorder() },
            onStopAndListen: { voice.stop() },
            onDelete: { voice.delete() },
            onEscape: { _ = voice.escape() })
    }

    /// The slot activated: a click on Send, Save, the microphone, the Send
    /// arrow or the Stop square; VO-Space; Full Keyboard Access's Space; or
    /// Return on rows 2 to 5 (`returnPressed`). A click records hands-free
    /// (S8.3).
    private func activateSlot() {
        // A double click on the Stop square must not send what it staged
        // (S1.1) — the one guard a text Send asks (MacRecordSlot.activation).
        switch MacRecordSlot.activation(of: slot, sendGuarded: voice.sendIsGuarded) {
        case .send:
            send()
            voice.emptied()
        case .save:
            send()
            voice.emptied()
        case .voice:
            voice.activate()
        case .nothing:
            break
        }
    }

    /// Return, from the field's `onSubmit` or the slot's shortcut (S1.3,
    /// S8.3): empty and idle — nothing; typing — Send; editing — Save;
    /// recording — the slot only. Asked of the slot as it is NOW, at the key
    /// press, and acted on once per press: two bindings can see one Return,
    /// and the send the first one makes turns the slot into a microphone the
    /// second one must not reach.
    private func returnPressed() {
        let press = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0.timestamp : nil }
        guard returnKey.acts(onPressAt: press, slot: slot, canSend: canSend) else { return }
        activateSlot()
    }

    // MARK: - Video messages (#79, Phase 3)

    /// The key window's recorder is open (S8.3): the toolbar items are
    /// disabled, and no sheet opens over it.
    private var recorderOpen: Bool { videoRecorder?.isOpen ?? false }

    /// S1.2's **round available**, in a family or a direct chat.
    private var roundAvailable: Bool {
        !isAssistantChat && videoRecorder != nil && videoDoorInputs.roundAvailable
    }

    private var videoDoorInputs: VideoDoor.Inputs {
        VideoDoor.Inputs(
            slot: slotInputs,
            familyOrDirectChat: !isAssistantChat,
            serverOffersRound: AppSettings.offersRoundVideo,
            hasCamera: VideoMessageRecorder.hasCamera,
            encoderProbePasses: true)
    }

    private var videoDoor: VideoDoor {
        guard videoRecorder != nil else { return .hidden }
        return VideoDoor.of(videoDoorInputs)
    }

    private var videoDoorButton: some View {
        Button {
            let now = VoiceComposer.uptimeMS()
            guard now >= videoDoorShownAtMS + RecordRules.activationGuardMS else { return }
            openVideoRecorder()
        } label: {
            Image(systemName: "video.circle")
                .font(.system(size: 18))
                .foregroundStyle(videoDoor == .shown ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: composerControl, height: composerControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(verbatim: VideoDoor.label))
        .accessibilityValue(videoDoor.noticeKey == nil ? Text("") : Text(verbatim: slotBlocked?.notice ?? ""))
        .help(Text(verbatim: VideoDoor.tooltip))
    }

    /// The video button, the paperclip's and the File menu's Record Video
    /// Message, the microphone's menu and its accessibility action (S3.1).
    /// Rows 7 and 8 say why instead; row 9 opens (S1.4, S1.6).
    private func openVideoRecorder() {
        guard let videoRecorder, roundAvailable, !videoRecorder.isOpen else { return }
        if let reason = slotBlocked, reason != .notSent {
            mediaNotice = .failed(reason.notice)
            announce(reason.notice)
            return
        }
        guard editTarget == nil, !isSending, !voice.isRecording else { return }
        voice.otherAction()
        composerFocused = false
        let reply = replyDraft
        videoRecorder.paneFrame = conversationFrame
        videoRecorder.open(VideoMessageSession.Request(
            chatID: chatID,
            reply: reply,
            replyTitle: reply.map { String(localized: "Replying to \(quoteAuthorName($0.senderID))") },
            replyText: reply.map { quoteWord($0) },
            maxRoundVideoMS: AppSettings.roundVideoMaxMS ?? RecordRules.defaultMaxRoundVideoMS,
            maxRoundVideoBytes: AppSettings.roundVideoMaxBytes,
            notSent: { !ParkedRecordings.shared.entries(for: chatID).isEmpty },
            send: { prepared, quote, round in sendVideoMessage(prepared, replyTo: quote, round: round) },
            dropReply: { replyDraft = nil },
            startVoice: { voice.record(besideDraft: !slotInputs.isEmpty) },
            closed: { composerFocused = true }))
    }

    /// The recorder's Send: the Phase 2 path with `round: true`, or over
    /// `max_round_video_bytes` an ordinary video (S3.6).
    private func sendVideoMessage(_ prepared: MediaPrep.Prepared, replyTo: ReplyToDTO?, round: Bool) -> Bool {
        let queued = round
            ? coordinator.sendRoundVideo(prepared, replyTo: replyTo, in: chatID)
            : coordinator.sendMedia([prepared], caption: "", replyTo: replyTo, in: chatID)
        if queued == nil {
            mediaNotice = .failed(String(localized: "Couldn't send that — try again."))
        } else {
            owesSendPin = true
        }
        return queued != nil
    }

    /// Record Voice Message — the paperclip, the microphone's menu, File ▸
    /// Record Voice Message (⌥⌘R), which pressed during a recording stops it
    /// into review. Beside words or staged items the slot becomes Stop
    /// (row 3).
    private func recordVoiceMessage() {
        voice.record(besideDraft: !slotInputs.isEmpty)
    }

    /// The composer's keyboard doors, zero-sized and unlabelled: Return is
    /// the slot on rows 2 to 5 and only there; Esc stops a recording into
    /// review (S2.4, S8.3) — never deletes it — and is otherwise the field's
    /// own, cancelling an edit or a reply as it always has.
    private var keyboardDoors: some View {
        ZStack {
            if MacRecordSlot.takesReturn(slot, canSend: canSend) {
                Button {
                    returnPressed()
                } label: {
                    Text(verbatim: MacRecordSlot.label(for: slot))
                        .frame(width: 0, height: 0)
                        .clipped()
                        .opacity(0)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: [])
                .accessibilityHidden(true)
            }
            if voice.isRecording {
                Button {
                    voice.stop()
                } label: {
                    Text("Stop")
                        .frame(width: 0, height: 0)
                        .clipped()
                        .opacity(0)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityHidden(true)
            }
        }
        .frame(width: 0, height: 0)
    }

    /// What the voice flow has to say above the row.
    private enum VoiceLine: Equatable {
        /// "We can't hear anything. Is the microphone muted?" — 3 s into a
        /// recording that has heard nothing, until sound arrives (S2.9).
        case silence
        case hint(RecordGesture.Hint)
    }

    private var voiceLine: VoiceLine? {
        if voice.showsSilenceWarning { return .silence }
        if let voiceHint { return .hint(voiceHint) }
        return nil
    }

    /// A neutral line, as the phone's: a hint is not a failure, and the red
    /// notice line above it stays for what went wrong.
    private func voiceLineView(_ line: VoiceLine) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: line == .silence ? "mic.slash" : "info.circle")
                .foregroundStyle(line == .silence ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Group {
                switch line {
                case .silence:
                    Text("We can't hear anything. Is the microphone muted?")
                case .hint(let hint):
                    Text(verbatim: hint.text)
                }
            }
            .foregroundStyle(line == .silence ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if case .hint = line {
                Button("Dismiss") { voiceHint = nil }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        .font(.callout)
    }

    /// A hint stays a few seconds, or until the next one.
    private func showVoiceHint(_ hint: RecordGesture.Hint) {
        voiceHint = hint
        let token = UUID()
        voiceHintToken = token
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if voiceHintToken == token { voiceHint = nil }
        }
    }

    /// The voice flow's half of the composer: what only this view knows and
    /// can do. Closures over `@State` and the environment only — never the
    /// chat's query, which a closure kept past an update may read stale.
    private func wireVoice() {
        var hooks = VoiceComposer.Hooks()
        hooks.blocked = { slotBlocked }
        hooks.takeReply = { takeReplyForVoice() }
        hooks.send = { recording, reply in sendVoiceNote(recording, replyTo: reply) }
        hooks.review = { recording in stageRecording(recording) }
        hooks.park = { recording in keepParked(recording, replyTo: replyDraft, caption: nil) }
        hooks.explain = { reason in
            mediaNotice = .failed(reason.notice)
            announce(reason.notice)
        }
        hooks.denied = { mediaNotice = Self.microphoneDeniedNotice }
        hooks.hint = { hint in showVoiceHint(hint) }
        hooks.startFailed = { failure in
            mediaNotice = .failed(AudioRecorder.message(for: failure))
        }
        hooks.stoppedUnexpectedly = {
            mediaNotice = .failed(String(localized: "The recording stopped unexpectedly."))
        }
        hooks.startedHandsFree = { composerFocused = false }
        hooks.returnFocus = { composerFocused = true }
        voice.hooks = hooks
        // Minimising or closing THIS window stops its recording; another
        // window's does not (S4, VoiceRecordingArbiter.windowWentAway).
        let box = hostWindow
        voice.window = { box.window }
    }

    /// The message field's binding: the person's own edits lift the slot's
    /// activation guard; the composer's own writes to `draft` (a Send
    /// clearing it, an edit giving it back, the clamp) do not (S1.1,
    /// VoiceComposer.typedBinding).
    private var typedDraft: Binding<String> {
        VoiceComposer.typedBinding($draft) { voice.otherAction() }
    }

    /// The reply goes with a voice message that leaves (S2.5).
    private func takeReplyForVoice() -> ReplyToDTO? {
        let reply = replyDraft
        replyDraft = nil
        return reply
    }

    /// The Send arrow's note, to the outbox as it was recorded — the profile
    /// already, so nothing is re-encoded — with the primed reply; the row is
    /// written before the first byte (S2.5). If it cannot be queued it lands
    /// in review with the error, never lost.
    private func sendVoiceNote(_ recording: AudioRecorder.Recording, replyTo: ReplyToDTO?) -> Bool {
        var prepared = MediaPrep.Prepared(
            fileURL: recording.url,
            mime: MediaPrep.audioMIME(for: recording.url),
            kind: AttachmentDTO.Kind.audio,
            durationMS: Int((recording.duration * 1000).rounded()),
            name: nil)
        // Its shape, from the recorder's meter, goes up with it (#79).
        prepared.waveform = recording.waveform
        // Declared at the door, like every other send here (`owesSendPin`).
        owesSendPin = true
        if coordinator.sendMedia([prepared], caption: "", replyTo: replyTo, mentions: nil, in: chatID) != nil {
            return true
        }
        owesSendPin = false
        if replyDraft == nil, let replyTo { replyDraft = replyTo }
        stageRecording(recording, notice: String(localized: "Couldn't send that — try again."))
        return false
    }

    /// The microphone's denial: the Mac's System Settings sentence, with
    /// [Open System Settings] beside it (S2.2).
    private static var microphoneDeniedNotice: Notice {
        .failed(AudioRecorder.message(for: .microphoneDenied))
    }

    /// System Settings › Privacy & Security › Microphone (S2.2).
    private func openMicrophoneSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Put a finished recording into review. The phone's `stageRecording`,
    /// for the phone's reasons: the recorder's `fc-voice-*` file is deleted
    /// once its upload copy is staged (#79), and a recording that cannot be
    /// staged waits as "not sent" rather than being lost (S2.8).
    private func stageRecording(_ recording: AudioRecorder.Recording, notice: String? = nil) {
        let url = recording.url
        prepare {
            do {
                // No name: a voice note's identity is its length, and the
                // scratch file it was recorded into is called
                // `fc-voice-<UUID>.m4a`. And a voice note: recorded to the
                // profile already, so the audio rules for picked files do
                // not apply to it.
                var prepared = try await MediaPrep.prepareAudio(
                    from: url, limit: MediaPrep.sizeLimit, isVoiceNote: true)
                prepared.waveform = recording.waveform
                guard !Task.isCancelled else {
                    // The chat was left while the copy was being made.
                    MediaPrep.discard(prepared)
                    keepParked(recording, replyTo: nil, caption: nil)
                    return
                }
                guard StagedAttachment.canAdd(to: staged.count) else {
                    // Ten items already wait; the note waits on its own.
                    MediaPrep.discard(prepared)
                    keepParked(recording, replyTo: replyDraft, caption: nil)
                    mediaNotice = .failed(String(
                        localized: "You can attach up to \(StagedAttachment.maxPerMessage) items."))
                    return
                }
                try? FileManager.default.removeItem(at: url)
                stageIfWanted(prepared, voiceNote: true)
                if let notice { mediaNotice = .failed(notice) }
            } catch {
                preparationFailed(String(localized: "Couldn't prepare that item."))
                keepParked(recording, replyTo: replyDraft, caption: nil)
            }
        }
    }

    // MARK: - Voice messages nobody finished deciding about (#79, Phase 0)

    /// This chat's voice messages that were not sent.
    private var notSentHere: [ParkedRecordings.Entry] {
        ParkedRecordings.shared.entries(for: chatID)
    }

    /// The chat is being left, or the app is quitting: a running recording
    /// and every voice note still in review become "not sent", the first
    /// note taking the words in the field as its caption (S2.8). Not after
    /// a sign-out or a leave — the store was emptied for the session that
    /// ended. The recording stops through the voice flow, the one way out
    /// of the recorder (VoiceComposer) — idempotent, so a quit that already
    /// parked it through the arbiter finds nothing left to stop.
    private func parkOnLeaving() {
        voice.interrupt()
        guard LeavingChatDoor.parksReviewNotes(
            signedIn: session.phase == .active, callInProgress: !calls.isIdle) else { return }
        let notes = staged.filter(\.isVoiceNote)
        guard !notes.isEmpty else { return }
        // The composer's own words — not the message being rewritten, which
        // an edit borrows the field for and gives back on its way out.
        let caption = editTarget?.original ?? draft
        var captionTaken = false
        for note in notes {
            let duration = Double(note.prepared.durationMS ?? 0) / 1000
            let parked = ParkedRecordings.shared.park(
                fileAt: note.prepared.fileURL,
                duration: duration,
                chatID: chatID,
                replyTo: replyDraft,
                caption: captionTaken ? nil : caption,
                waveform: note.prepared.waveform)
            guard parked != nil else { continue }
            captionTaken = true
            staged.removeAll { $0.id == note.id }
        }
        if captionTaken, editTarget == nil { draft = "" }
    }

    /// Keep a recording in the store, or delete it when nobody is signed in
    /// any more or the disk will not take it — saying so in the second case.
    private func keepParked(_ recording: AudioRecorder.Recording, replyTo: ReplyToDTO?, caption: String?) {
        guard session.phase == .active else {
            try? FileManager.default.removeItem(at: recording.url)
            return
        }
        if ParkedRecordings.shared.park(
            fileAt: recording.url, duration: recording.duration, chatID: chatID,
            replyTo: replyTo, caption: caption, waveform: recording.waveform) == nil
        {
            try? FileManager.default.removeItem(at: recording.url)
            mediaNotice = .failed(String(localized: "The recording stopped unexpectedly."))
        }
    }

    /// The "not sent" row's Send: THAT note, with ITS reply and caption, and
    /// nothing else (S2.8).
    private func sendParked(_ entry: ParkedRecordings.Entry) {
        let caption = entry.caption ?? ""
        switch NotSentSendDoor.of(
            caption: caption,
            chatKind: chat?.kind,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt,
            hasAssistant: AppSettings.assistantUserID != nil)
        {
        case .asksConsent:
            afterAssistantConsent = { sendParked(entry) }
            showAssistantConsent = true
            return
        case .withheld:
            mediaNotice = .failed(AssistantConsent.unnamedProcessorNotice)
            return
        case .send:
            break
        }
        // Declared at the door, like every other send here (`owesSendPin`).
        owesSendPin = true
        guard let prepared = ParkedRecordings.shared.prepared(for: entry),
              coordinator.sendMedia(
                  [prepared], caption: caption, replyTo: entry.replyTo,
                  mentions: resolvedMentions(in: caption), in: chatID) != nil
        else {
            owesSendPin = false
            mediaNotice = .failed(String(localized: "Couldn't send that."))
            return
        }
        ParkedRecordings.shared.remove(entry)
        announce(String(localized: "Voice message sent"))
    }

    /// The "not sent" row's ✕, once the row has asked where it must.
    private func deleteParked(_ entry: ParkedRecordings.Entry) {
        ParkedRecordings.shared.remove(entry)
        announce(String(localized: "Recording deleted"))
    }

    /// A state change said out loud, politely (S6).
    private func announce(_ sentence: String) {
        AccessibilityNotification.Announcement(sentence).post()
    }

    /// Hold prepared media in the composer, APPENDING behind whatever is
    /// already staged — up to the protocol's ten per message. At the cap
    /// the pick is refused with a dismissible notice and the prepared
    /// file cleaned up, because nothing else owns it now.
    ///
    /// Returns whether it took the item, which is how a BATCH door — the
    /// attach panel, a drop, a share import — knows to stop rather than
    /// prepare nine more it would only delete. Discardable, because the
    /// single-item doors (paste, the recorder) have nothing to do with the
    /// answer: the notice has already been shown.
    @discardableResult
    private func stage(_ prepared: MediaPrep.Prepared, voiceNote: Bool = false) -> Bool {
        guard StagedAttachment.canAdd(to: staged.count) else {
            MediaPrep.discard(prepared)
            mediaNotice = .failed(String(
                localized: "You can attach up to \(StagedAttachment.maxPerMessage) items."))
            return false
        }
        mediaNotice = nil
        staged.append(StagedAttachment(prepared: prepared, isVoiceNote: voiceNote))
        composerFocused = true
        return true
    }

    /// Throw away ONE staged item, and its temp file if it has one.
    ///
    /// Usually the file is ours — `MediaPrep` wrote it into a temp
    /// directory, and nothing else will clean it up because the delete
    /// that normally consumes it lives in `sendMedia`, which never ran. But
    /// a video that goes as it is (rules A, C and D) is staged as the
    /// person's OWN file, and `MediaPrep.discard` is what knows not to
    /// delete that.
    private func discardStaged(_ item: StagedAttachment) {
        MediaPrep.discard(item.prepared)
        staged.removeAll { $0.id == item.id }
    }

    /// Commit the staged attachment with whatever the composer holds.
    ///
    /// Caption and quote are taken NOW, before the await, and put back only
    /// if the send never happens — the phone's rule
    /// (ConversationView.takeComposer). It fixed two Mac-only bugs when it
    /// lived at the picker, and both would come straight back if this read
    /// `draft` after the upload: anything typed while it ran was swallowed
    /// into the caption, and the primed reply was dropped entirely while
    /// its banner stayed armed, so the NEXT ordinary message silently
    /// became that reply.
    private func sendStaged(_ items: [StagedAttachment], caption: String) {
        let quote = replyDraft
        draft = ""
        replyDraft = nil
        staged = []
        // Declared at the door, because that is the only moment this is
        // knowable without guessing (see `owesSendPin`).
        owesSendPin = true
        // Nothing is awaited and nothing can be lost: the coordinator
        // writes the message row and the item rows — and moves the files
        // somewhere the system will not reclaim — before the first byte
        // goes out. That matters more here than on the phone, where
        // `.id(selectedChatID)` replaces this view the moment the reader
        // clicks another chat, and an upload started here routinely
        // outlived it. A failure is now a red bubble with tap-to-retry.
        if coordinator.sendMedia(
            items.map(\.prepared),
            caption: caption,
            replyTo: quote,
            mentions: resolvedMentions(in: caption),
            in: chatID) == nil
        {
            // Only when not one item could be staged.
            restoreComposer(caption: caption, quote: quote)
            owesSendPin = false
            mediaNotice = .failed(String(localized: "Couldn't send that."))
        } else {
            mediaNotice = nil
        }
    }

    /// Put the composer back when the send never happened — but never over
    /// something typed in the meantime.
    private func restoreComposer(caption: String, quote: ReplyToDTO?) {
        if draft.isEmpty { draft = caption }
        if replyDraft == nil { replyDraft = quote }
        // No row is coming, so the pin declared at the door has nothing to
        // spend itself on. Left armed it would sit there until the NEXT
        // message arrived — somebody else's — and pull a reader out of
        // history for it. The upload doors are the only ones that can fail
        // this way; a text send is optimistic and always produces its row.
        owesSendPin = false
    }
}

/// "Replying to…" / "Editing message" above the field, with the way out.
private struct MacComposerBanner: View {
    let icon: String
    /// The tinted "who" line above the excerpt — the phone's reply banner
    /// leads with it, and without it two banners look alike.
    var title: String? = nil
    let text: String
    /// What the X does, for VoiceOver and the tooltip — a bare
    /// xmark.circle.fill is "button" to both.
    let cancelLabel: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                if let title {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Text(text)
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                onCancel()
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(cancelLabel)
            .help(cancelLabel)
        }
    }
}

/// "Today / Yesterday / Mon, Aug 17" between day sections — the same
/// labels the phone uses.
struct MacDayPill: View {
    let day: Date

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Color.appSecondaryFill.opacity(0.6), in: Capsule())
    }

    private var label: String {
        DayPillText.label(for: day)
    }
}

#endif
