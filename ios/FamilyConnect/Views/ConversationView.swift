//
//  ConversationView.swift
//  FamilyConnect
//
//  One chat's message thread. Structure:
//
//    ScrollView + LazyVStack + defaultScrollAnchor(.bottom): opens at the
//    newest message like every messenger; LazyVStack keeps long histories
//    cheap. ScrollViewReader drives the two programmatic scrolls we need:
//    "stay in place after older messages are prepended" and "follow the
//    bottom when something new arrives".
//
//    History pagination: an invisible sentinel row above the oldest
//    message; when it appears, one before_id page is fetched and the view
//    scrolls back to the previously-topmost bubble (anchor: .top), so the
//    content the user was reading doesn't jump. A short page flips the
//    chat's hasFullHistory and the sentinel stops rendering — that's the
//    `atStart` state.
//
//    The input bar lives in safeAreaInset(edge: .bottom) on .bar material
//    — it rides the keyboard for free and the scroll view's own insets
//    stay correct, which hand-rolled bottom bars always get wrong. The
//    bar's height must stay CONSTANT: anything that grows it (the typing
//    line used to) grows the scroll view's bottom inset, and inset
//    changes are not content changes, so defaultScrollAnchor(.bottom)
//    does not re-anchor — the newest messages slide under the bar. The
//    typing indicator therefore renders as the nav-bar subtitle (fixed
//    height, and where the Android app already shows it).
//
//  The view publishes coordinator.updatePresence — which chat is open,
//  whether the bottom sentinel says the newest message is actually on
//  screen, and whether the scene is active. That triple is the ONLY thing
//  that marks a chat read (ChatPresence); the view never decides for
//  itself, and appearing is not one of the three.
//
//  Long-pressing a bubble floats a Tapback-style menu directly over it:
//  the quick-reaction capsule (+ "+" into the full EmojiPickerView sheet)
//  for messages the server knows (a reaction needs a server message id),
//  and Retry/Delete for failed ones (which never have a server id — the
//  two gates are disjoint). Pending-but-unfailed bubbles get no menu.
//  Mechanically: every bubble publishes its frame through BubbleAnchorKey
//  and the overlay below resolves the pressed one's rect, dims the rest,
//  and springs the menu out of the bubble — above it normally, below it
//  when the bubble hugs the top edge, always clamped on-screen. The menu
//  reads the LIVE entity (not a captured snapshot), so a state change
//  while it is up — the ack landing, say — shows current truth.
//

// iOS only — the Mac has its own views (MacViews/).
#if os(iOS)

import GameController
import PhotosUI
import QuickLook
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class ConversationModel {
    /// Pagination state machine: idle (sentinel armed) → loadingOlder
    /// (one page in flight, sentinel ignored) → back to idle, or atStart
    /// once the top of history is reached (sentinel gone for good).
    enum State: Equatable {
        case idle
        case loadingOlder
        case atStart
    }

    var state: State = .idle
    var draft = ""
}

struct ConversationView: View {
    let chatID: Int64

    /// Identity of the bubble the full emoji picker is up for. A tiny
    /// Identifiable wrapper because `.sheet(item:)` wants one and the
    /// stable identity of a bubble is its localID string.
    private struct ReactionTarget: Identifiable {
        let localID: String
        let account: ReactionRecents.Account
        var id: String { localID }
    }

    /// One message's text on its way to the share sheet — a wrapper
    /// because `.sheet(item:)` wants something Identifiable.
    private struct ShareText: Identifiable {
        let text: String
        var id: String { text }
    }

    @Environment(ChatSyncCoordinator.self) private var coordinator
    /// The transcripts a recording's menu asks about (#79).
    @Environment(AttachmentStore.self) private var attachmentStore
    @Environment(LinkPreviewLoader.self) private var previewLoader
    /// For `callsEnabled` — whether this server rings anybody at all.
    @Environment(AppSession.self) private var session
    @Environment(CallManager.self) private var calls
    /// Which way the leading edge is — where slide-to-cancel slides (S1.1).
    @Environment(\.layoutDirection) private var layoutDirection
    /// The voice rows' cross-fades, and none under Reduce Motion (S1.1).
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The reader's text size: the floating menus are measured in it
    /// (`FloatingMenuRows`, #137), here for `size(...)` and in the menu
    /// for its rows.
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The "app is frontmost" half of ChatPresence. Read here rather than
    /// taken from RootView because this is where the other two facts are,
    /// and all three have to be published together.
    @Environment(\.scenePhase) private var scenePhase
    /// The window's round-video recorder (#79, Phase 3): a layer of the
    /// root, opened from here (`VideoMessageRecorderHost`).
    @Environment(VideoMessagePresenter.self) private var videoRecorder: VideoMessagePresenter?
    @Query private var messages: [MessageEntity]
    @Query private var chats: [ChatEntity]
    @Query private var members: [MemberEntity]
    @State private var model = ConversationModel()
    /// The composer's emoji as you type (#101): its live swap.
    @State private var emojiTyping = EmojiTypingField()
    /// The open-polls surface, reached from this chat's toolbar.
    @State private var showsOpenPolls = false
    /// The chain open on its own sheet (docs/protocol.md, "Threads").
    @State private var threadTarget: ThreadTarget?
    /// False until the opening layout settled where this open was meant to
    /// land (the convergence loop in `.task`, or the anchored scroll that
    /// replaces it); a history-load scroll-restore before that would yank a
    /// freshly opened chat away from where it was going.
    @State private var hasSettled = false
    /// Where this open landed, decided ONCE by UnreadAnchor before the
    /// first scroll and never recomputed — nil only until it is decided.
    ///
    /// Never derived per pass, and that is the whole design: both of its
    /// inputs move while the reader reads. The count is zeroed by the read
    /// path the instant they reach the bottom and the marker advances
    /// behind it, so a divider computed on every body evaluation would
    /// disappear at exactly the moment the person it was drawn for arrived
    /// at it.
    @State private var openAnchor: OpenAnchor?

    /// The two ways a chat can open.
    private enum OpenAnchor: Equatable {
        /// The ordinary open: at the newest message.
        case newest
        /// At the oldest unread message, under a divider carrying the
        /// count as the store held it at open.
        case unread(serverID: Int64, count: Int)
    }

    /// Did this open deliberately land the reader in history? Read by
    /// every hook that would otherwise pin the thread to the bottom.
    ///
    /// True from the moment the anchor is decided, which is BEFORE any
    /// scrolling happens — so the opening window is covered too, which is
    /// where the fight actually is.
    private var opensInHistory: Bool {
        if case .unread = openAnchor { return true }
        return false
    }

    /// Is an anchored open still LANDING? True only between the anchor
    /// being decided and the opening scroll finishing.
    ///
    /// The window where nothing else may move the thread: the opening
    /// scroll has already run (so it will not run again), the reader has
    /// not touched anything, and any content change in between — a
    /// prepended history page, above all — slides the viewport away from
    /// the divider with nothing left to put it back.
    private var openingAnchorPending: Bool { opensInHistory && !hasSettled }
    /// True while the bottom sentinel (the row after the newest message)
    /// is materialized — the ground-truth "the user is at the bottom"
    /// signal that the convergence loop and the re-pin hooks key on.
    @State private var isPinnedToBottom = false
    /// The thread's own width, watched because on an iPad it CHANGES —
    /// the split view's sidebar toggles and the device rotates. See the
    /// geometry hook on the scroll view (PIN HOOK 4 of 4).
    @State private var threadWidth: CGFloat = 0
    /// Focus of the input field. Focusing raises the keyboard; both that
    /// and a growing multi-line draft change the bottom INSET, which
    /// defaultScrollAnchor does not re-anchor for — the snaps below do.
    @FocusState private var inputFocused: Bool

    /// Side of the attach and send buttons.
    ///
    /// It matches the one-line height of the text capsule (body line height
    /// plus its 7pt of padding each side), which is what makes the two icons
    /// optically level with the last line of text rather than sitting below
    /// it against the capsule's bottom edge. Scaled, because the capsule
    /// grows with Dynamic Type and a hard-coded 36 would drift apart from it.
    @ScaledMetric(relativeTo: .body) private var composerControl: CGFloat = 36
    /// The glyphs inside those controls scale with them: fixed point
    /// sizes left a 20pt paperclip in a 52pt control at the largest
    /// accessibility sizes, and a 26pt arrow in a 36pt one at the
    /// smallest.
    @ScaledMetric(relativeTo: .body) private var attachGlyph: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var sendGlyph: CGFloat = 26
    /// The width of a glyph INSIDE the field — the stickers, the video
    /// button, the paintbrush (#106). Narrower than a row control because
    /// the capsule's own padding is its margin; its height is the row
    /// control's, so it sits centred on the field's line.
    @ScaledMetric(relativeTo: .body) private var fieldGlyph: CGFloat = 30
    /// The shortest text run the field keeps beside the paperclip and the
    /// slot before it takes a line of its own — the same seven-odd
    /// characters at every text size (`ComposerRow.shortestTextRun`).
    @ScaledMetric(relativeTo: .body) private var shortestTextRun: CGFloat = ComposerRow.shortestTextRun

    /// Live height of the input bar; changes exactly when the draft wraps
    /// to more (or fewer) lines.
    @State private var inputBarHeight: CGFloat = 0
    /// The message being answered, while the composer is primed. Held as
    /// the wire snapshot so send() can hand it straight to the coordinator
    /// and the pending bubble can draw its quote before the server answers.
    @State private var replyDraft: ReplyToDTO?
    /// What the message being replied to carries, looked up once per
    /// reply target rather than per keystroke — the family composer's
    /// picture strip reads it (`mentionPictureNotice`), and a scan of the
    /// chat's rows inside a body property would run on every character.
    @State private var quotedAttachments: [AttachmentDTO] = []
    /// The message being rewritten, while the composer is in edit mode.
    /// Mutually exclusive with replyDraft: you are either answering a
    /// message or rewriting one.
    @State private var editTarget: (messageID: Int64, original: String)?
    /// Briefly tinted after a jump, so the eye lands on the right bubble.
    @State private var highlightedMessageID: String?
    /// Rows peeked at, keyed by `message.localID`.
    ///
    /// A REVEAL IS A PEEK: per row, per device, never on the wire and never
    /// stored. It lives here rather than in the bubble for two reasons —
    /// `@State` inside a bubble is destroyed when the ~60-row window slides
    /// the row out and back, which the protocol forbids ("a revealed row
    /// stays revealed … including when newer messages arrive after it"),
    /// and the jump gate needs to read it. `.id(chatID)` on the
    /// navigationDestination tears this whole view down on a chat switch,
    /// which is exactly "once on demand".
    @State private var revealedMessageIDs: Set<String> = []
    /// Quote levels peeked at, keyed by HOST + LEVEL — never by the quoted
    /// message's id. The same blocked message quoted by three bubbles is
    /// three independent peeks, and revealing a quote must not reveal the
    /// row it points at.
    @State private var revealedQuoteIDs: Set<String> = []
    /// True while a reply that was STARTED FROM HISTORY is being composed.
    ///
    /// Both pin rules below fire on the two things beginReply does — it
    /// focuses the field (opening the keyboard) and adds the banner
    /// (growing the bar) — so without this, tapping Reply on an old
    /// message throws the reader to the newest one, away from the very
    /// message they are answering. Suppressed only when they were not at
    /// the bottom already; ends with the draft.
    @State private var replyStartedFromHistory = false
    /// The picked photos and videos, while they are being prepared. A
    /// LIST since the picker went multi-select (up to the message cap);
    /// they stage in the order picked, which is the order sent.
    @State private var pickedMedia: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    /// The consent screen, and the send it interrupted (protocol.md,
    /// "Consenting to the assistant"). The draft is left exactly as typed
    /// while it is up, so agreeing finishes the send the person already
    /// asked for rather than making them type it again.
    @State private var showAssistantConsent = false
    @State private var afterAssistantConsent: (() -> Void)?
    @State private var showCamera = false
    /// The voice half of the composer (#79, Phase 1): the recorder and the
    /// shared recording rules. Its `id` is this composer's
    /// name to the app's one-recording rule (VoiceRecordingArbiter), stable
    /// for the life of the view, so a late tap can never end another
    /// composer's recording.
    @State private var voice = VoiceComposer()
    /// Where this conversation lies in the window — what the video
    /// recorder lays itself out over (S3.3).
    @State private var conversationFrame: CGRect?
    /// When the video button last appeared: it ignores activation for
    /// 600 ms after (S1.1, S1.4).
    @State private var videoDoorShownAtMS: UInt64 = 0
    /// A line the voice flow shows — the too-short and five-minute
    /// sentences (S2.5) — and when it goes again.
    @State private var voiceHint: RecordGesture.Hint?
    @State private var voiceHintToken = UUID()
    /// The notice line is the microphone's denial: it offers Open Settings
    /// (S2.2).
    @State private var noticeOpensSettings = false
    @State private var showFilePicker = false
    @State private var mediaState: MediaSendState = .idle
    /// Every preparation in flight, so that one can be STOPPED — by the
    /// strip's Cancel, or by this conversation going away.
    ///
    /// Until issue #74 nobody needed to: preparing a video was reading its
    /// size, and a clip that fitted was staged as it was. Now every clip
    /// outside the profile — every camera clip, QuickTime never being
    /// within it — is transcoded before it is staged, which is seconds for
    /// a short one and a minute for a long one, and a bare `Task { }` left
    /// the composer at "Preparing…" with no way out and carried on encoding
    /// for a view that had gone. `MediaTranscoder` always honoured a
    /// cancel; this is what finally sends one.
    @State private var preparations: [UUID: Task<Void, Never>] = [:]
    /// A one-line answer to something the person just tried that this
    /// composer could not do — a ⌘V while an upload is running, a pasted
    /// wall of text over the body limit, an empty clipboard.
    ///
    /// Deliberately NOT `mediaState = .failed`. That state IS the upload:
    /// overwriting it would both lose "Sending…" and un-gate
    /// `composerIsBusy`, which reads it — so the guard that produced the
    /// message would be gone the moment the message appeared.
    @State private var composerNotice: String?
    /// An edit on its way to the server (see `submitEdit`).
    @State private var editInFlight = false
    /// The first page of an uncached chat couldn't be read (`loadInitial`).
    @State private var firstPageFailed = false
    /// One fix, on demand — never a running location service.
    @State private var locationProvider = LocationProvider()
    /// True while the poll form is up. A sheet rather than a banner over
    /// the field: a question plus up to ten options is a form, not a line.
    @State private var showPollComposer = false
    /// The album being viewed full-screen: the message's media and the
    /// one that was tapped. A lone photo is an album of one.
    @State private var viewingAlbum: AttachmentAlbum?
    /// The sticker being shown larger (docs/protocol.md, "Tapping one shows
    /// it larger") — its own small sheet, not a page of the photo viewer.
    @State private var viewingSticker: AttachmentDTO?
    /// A downloaded file on its way to Quick Look.
    @State private var previewedFile: URL?

    /// What the composer is doing with a picked photo or video. Sending is
    /// NOT optimistic: the message appears once the server has the bytes,
    /// because a bubble pointing at an upload that failed is worse than a
    /// composer that is visibly busy.
    enum MediaSendState: Equatable {
        case idle
        case preparing
        /// A send in flight. The associated text is the multi-item
        /// progress ("Uploading 2 of 5…"); nil keeps the plain
        /// "Sending…". Progress rides INSIDE this case, never through
        /// `.working`, because `.working` is the download/share state
        /// and leaves the composer usable — only a send closes the
        /// attach and paste doors.
        case uploading(String?)
        /// A download/save the user asked for, with its own wording — the
        /// same strip reports it, since it is the one place this screen
        /// already says what it is busy with.
        case working(String)
        case failed(String)
        /// A save that finished (#138): "Saved to Photos", "Saved to
        /// Files". It goes by itself after a moment (`confirm`).
        case done(String)

        /// Whether this state closes the attachment doors — the pure
        /// rule behind `composerIsBusy`, split out so it can be tested.
        /// A send blocks (staging more mid-send would allow a second,
        /// concurrent send); a download or a dismissible failure does not.
        var blocksComposer: Bool {
            switch self {
            case .preparing, .uploading: return true
            case .idle, .working, .failed, .done: return false
            }
        }
    }

    /// Files on their way to the share sheet.
    private struct SharePayload: Identifiable {
        let id = UUID()
        let items: [Any]
    }
    private struct ExportFile: Identifiable {
        let id = UUID()
        let url: URL
    }
    /// localID of the bubble the floating reaction picker is up over;
    /// nil = no picker. Set/cleared inside withAnimation so the capsule
    /// springs in and out.
    @State private var reactionPickerID: String?
    /// Which page the message menu is showing. Owned here, not by the
    /// menu, so `MessageContextMenu.size` and the menu itself agree.
    @State private var menuPage: MessageContextMenu.Page = .main
    /// The member a report sheet is open for, if any.
    @State private var reportTarget: ReportTarget?
    /// The assistant reply being reported, if any — a separate target from
    /// `reportTarget` because it goes to a separate endpoint and a separate
    /// reader (docs/protocol.md, "Reporting the assistant").
    @State private var assistantReportTarget: AssistantReportTarget?
    /// The bubble the "+" full emoji picker sheet is up for.
    @State private var fullPickerTarget: ReactionTarget?
    @State private var fullPickerDetent: PresentationDetent = .medium
    /// Text handed to the share sheet, nil while it is closed.
    @State private var shareText: ShareText?
    /// A message's words on their way to the family's facts (#166).
    @State private var addingFact: FamilyFactDraft?
    /// An attachment (and any caption) handed to the share sheet.
    @State private var sharePayload: SharePayload?
    /// An attachment on its way to "Save to Files" (#138; recordings #79).
    @State private var exportFile: ExportFile?

    /// Media that is prepared and waiting for the user to press Send —
    /// up to StagedAttachment.maxPerMessage of it, in the order staged,
    /// which is the order the message will carry (docs/protocol.md,
    /// "Photos, videos, audio, files and locations"). A pick APPENDS; at
    /// the cap a brief notice says so. The type and its chips are shared
    /// with the Mac composer — see Views/StagedAttachment.swift.
    @State private var staged: [StagedAttachment] = []

    init(chatID: Int64) {
        self.chatID = chatID
        // Ordering is the dual-id design from MessageEntity: server time
        // first, stable localID as the tiebreaker.
        _messages = Query(
            filter: #Predicate<MessageEntity> { $0.chatID == chatID },
            sort: [SortDescriptor(\MessageEntity.createdAt), SortDescriptor(\MessageEntity.localID)])
        _chats = Query(filter: #Predicate<ChatEntity> { $0.chatID == chatID })
    }

    private var chat: ChatEntity? { chats.first }
    /// The family chat or a group — the one surface they share: sender
    /// names, member mentions, polls, `@ai`, and no "seen" tick
    /// (docs/protocol.md, "Groups"; `ChatRules`).
    private var isFamilyOrGroup: Bool { ChatRules.isFamilyOrGroup(chat?.kind) }

    /// Whether there is somebody to ring from here. A direct chat only — a
    /// group has no single person to ring and the protocol has no group
    /// calls (`ChatRules.offersCalls`).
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

    /// The assistant's own chat. Its replies come from a reserved account
    /// that is deliberately not in the roster, so the sender is named from
    /// the chat rather than looked up (docs/protocol.md, "The assistant").
    private var isAssistantChat: Bool { chat?.kind == "ai" }
    private var currentUserID: Int64 { AppSettings.currentUserID ?? -1 }

    /// Extracted rather than written inline in the `.sheet` closure: `body`
    /// here is already close to the type-checker's budget, and adding a
    /// conditional builder inside it tipped it over ("unable to type-check
    /// this expression in reasonable time"). One named property costs
    /// nothing and keeps that expression the size it was.
    @ViewBuilder
    private var openPollsSheet: some View {
        if let chatID = chat?.chatID {
            OpenPollsView(chatID: chatID)
        }
    }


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

    /// What the strip offers for the prefix being typed: the assistant
    /// FIRST where it is offered (#106 — its button left the row, and this
    /// is where people look for it), then the roster: never the reader
    /// themself, never the blocked. Picking the assistant writes `@ai `.
    private func mentionCandidates(matching query: String) -> [MentionSuggestion] {
        MemberMentions.suggestions(
            in: mentionRoster, matching: query,
            excluding: coordinator.blockedUserIDs.union([currentUserID]),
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
        guard userID != currentUserID,
              let member = members.first(where: { $0.userID == userID }),
              !member.hasLeft, !member.accountDeleted
        else { return }
        Task {
            do {
                let chatID = try await coordinator.openDirectChat(with: userID)
                session.pendingPushRoute = .chat(chatID)
            } catch {
                composerNotice = ChatSyncCoordinator.openChatFailure(error)
            }
        }
    }

    /// The chain this message belongs to, on its own sheet: the root it
    /// names when it is a reply, itself when it is the root.
    private func openThread(serverID: Int64?, threadRootID: Int64?) {
        guard let serverID else { return }
        threadTarget = ThreadTarget(chatID: chatID, rootID: threadRootID ?? serverID)
    }

    /// How many of the locally cached messages are RENDERED. The thread
    /// deliberately renders a bounded window (grown by the top sentinel —
    /// locally first, then over the network): an unbounded lazy stack over
    /// a long history full of very tall bubbles estimates its heights so
    /// badly that the opening bottom-anchor can land the viewport in blank
    /// space — and `scrollTo` cannot repair it, because an unmaterialized
    /// row's id is not a scroll target. A ~60-row window keeps estimates
    /// honest, every pin target materialized, and rendering cheap.
    @State private var visibleCount = ConversationView.windowStep

    private static let windowStep = 60
    /// Rows kept ABOVE a jumped-to message. Enough that the target does
    /// not land against the top sentinel, whose appearance triggers a
    /// history page whose scroll restore would undo the jump.
    ///
    /// One number, in one place: the anchored open needs exactly this and
    /// for exactly this reason, and the Mac — which has no quote jump —
    /// needs it too.
    private static let jumpMargin = UnreadAnchor.margin
    /// Most rows rendered at once, by ANY path that widens the window.
    ///
    /// The stack is non-lazy, so this is a real bound on main-thread
    /// layout work rather than a hint — it is the Mac's `maxWindow` and it
    /// is a hang fix (see MacConversationView's header: two captured hang
    /// reports ending in a Force Quit). Roughly five pages.
    ///
    /// It used to bound the quote jump alone, under the name
    /// `maxJumpWindow`, while the three paths that widen the window on
    /// their own — an arrival, a local page back, a fetched page back —
    /// were uncapped on the phone and capped on the Mac. Over a long
    /// session that is the same drift back towards the unbounded stack the
    /// window exists to prevent, and starting the window MUCH wider (which
    /// is what an anchored open does) makes it materially worse.
    private static let maxWindow = 300
    /// The cap on the centred container that holds the thread's column
    /// (#21/#44, widened by #106), named because the floating
    /// jump-to-newest button and the composer have to line up with the SAME
    /// column — see the overlay for why that is not a cosmetic choice.
    ///
    /// It is the column, 1024, plus the 12-pt inset each container pads
    /// inside it, so what is left for content is `min(pane − 24, 1024)`
    /// (`ComposerRow.column`) with no measured width anywhere: on a 13"
    /// iPad in landscape with the sidebar shown (a 1056-pt detail) the
    /// column is 1024, and every iPhone is narrower than the cap, so its
    /// column is the pane less the inset it always had. #44's 560 used to
    /// be here, and squeezed the iPad's composer to 360 points; it lives on
    /// as the BUBBLE's cap (`MessageBubbleView`), which is where its
    /// concern — a phone-sized card inside a pane-wide balloon — was.
    static let threadMaxWidth: CGFloat = ComposerRow.containerCap()

    private var visibleMessages: ArraySlice<MessageEntity> {
        messages.suffix(visibleCount)
    }

    private var sections: [DaySection] {
        // An explicit closure rather than `map(MessageSnapshot.init)`: the
        // bridge initializer reads MainActor-bound @Model properties, and
        // handing it over UNAPPLIED makes it a nonisolated function value —
        // which the compiler has been warning about here for a while. The
        // closure is inferred with this view's isolation, so the call is
        // the same call, made where it was always being made.
        // A reply quoting a video message says "Video message" (#79, S5.7):
        // the quote's excerpt is a cut of a body the circle does not have.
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

    /// What the composer's reply banner says the quoted message was — its
    /// excerpt, or "Video message" for a circle, which has no words.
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

    /// "Open Full Screen" on a video message: the existing viewer, with
    /// scrubbing (S5.4). Whatever plays in place lets go first.
    private func openFullScreen(_ message: MessageSnapshot) {
        let media = AttachmentAlbum.media(of: message.attachments)
        guard !media.isEmpty else { return }
        NowPlaying.shared.pauseAll()
        viewingAlbum = AttachmentAlbum(items: media, index: 0, sentAt: message.createdAt)
    }

    /// The server id the "N new messages" rule is drawn above, and the
    /// count on it — both nil/absent unless this open resolved to an
    /// unread anchor.
    private var unreadDividerServerID: Int64? {
        if case .unread(let serverID, _) = openAnchor { return serverID }
        return nil
    }

    private var unreadDividerCount: Int? {
        if case .unread(_, let count) = openAnchor { return count }
        return nil
    }

    /// What the link-card and drawing pin hook watches: either counter
    /// moving means a bubble's art landed and its height changed.
    private var bubbleArtGenerations: [Int] {
        [previewLoader.generation, RichRenderer.shared.generation]
    }

    /// Is the floating jump-to-newest button up? The rule is shared with
    /// the Mac (and, in intent, with Android) — see ThreadFollow.
    private var showsJumpToNewest: Bool {
        ThreadFollow.showsJumpToNewest(isAtNewest: isPinnedToBottom, hasSettled: hasSettled)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain (non-lazy) VStack, on purpose: the window bounds
                // it to ~a page of rows, and real heights are what make
                // opening at the bottom EXACT. A lazy stack here estimates
                // unmaterialized row heights, and with tall pasted-text
                // bubbles the estimates are wrong by screens — the bottom
                // anchor then lands the viewport in blank space, and
                // scrollTo cannot repair it because an unmaterialized
                // row's id is not a scroll target.
                VStack(spacing: 4) {
                    if !messages.isEmpty
                        && (visibleCount < messages.count
                            || (model.state != .atStart && chat?.hasFullHistory != true)) {
                        // Top sentinel: scrolling it into view means the
                        // reader reached the oldest rendered message.
                        // Geometry-triggered — in a non-lazy stack every
                        // row "appears" at creation, so onAppear would
                        // fire a page load on every open.
                        HStack {
                            if model.state == .loadingOlder {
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

                    bubbleRows(proxy: proxy)

                    // Bottom sentinel: drives `isPinnedToBottom` and is the
                    // TARGET of every pin-to-bottom scroll (aiming at the
                    // last bubble would park this row just off-screen and
                    // read as unpinned). Visibility comes from GEOMETRY in
                    // the scroll view's space — onAppear would lie: a short
                    // thread materializes ALL rows, sentinel included, no
                    // matter where the viewport actually is.
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomSentinelID)
                        .onGeometryChange(for: Bool.self) { geometry in
                            guard let viewport = geometry.bounds(of: .scrollView) else { return false }
                            let y = geometry.frame(in: .scrollView).minY
                            return y >= -32 && y <= viewport.height + 32
                        } action: { visible in
                            isPinnedToBottom = visible
                            // The one fact only this geometry knows. It is
                            // also the fact that decides whether anything is
                            // read, so it is published the moment it moves.
                            publishPresence()
                        }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                // The conversation column on a big screen (#21, #44, #106):
                // min(pane − 24, 1024), centred — see `threadMaxWidth`. The
                // container sets the COLUMN; the bubble's own 560 cap sits
                // OUTSIDE its balloon in MessageBubbleView, so the
                // greedy-frame question that shipped a full-width slab
                // twice stays out of the balloon, and ReplyBalloonLayout —
                // shared with macOS, carrying no #if os(iOS) — is
                // untouched. The cap is above every iPhone width, so the
                // bubble subtree there sees exactly the proposal it always
                // had.
                .frame(maxWidth: Self.threadMaxWidth)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // The Mac's empty state, on the phone: a thread with nothing
            // in it was a blank screen here. An OVERLAY only — the scroll
            // geometry and the opening routine are untouched, and it
            // takes no hits so it cannot swallow a gesture meant for the
            // thread. While the first page is still on its way
            // (`loadInitial` parks the model in `.loadingOlder`) a
            // spinner, not a claim there is nothing to see.
            //
            // A first page that couldn't be read says so, with the way to
            // read it again — the one state here that takes a tap, and one
            // with nothing under it to take a gesture from (#211).
            .overlay {
                if messages.isEmpty {
                    if model.state == .loadingOlder {
                        ProgressView()
                            .allowsHitTesting(false)
                    } else if firstPageFailed {
                        ContentUnavailableView {
                            Label("Couldn't load the messages", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        } description: {
                            Text("Check your connection and try again.")
                        } actions: {
                            Button("Retry") { Task { await loadInitial() } }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        ContentUnavailableView(
                            "No messages yet",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text("Say something to get started."))
                        .allowsHitTesting(false)
                    }
                }
            }
            // The way back down, for a reader the anchored open has
            // deliberately left in history — and for anyone who scrolled
            // there themselves. Android's button, Android's icon, and the
            // trigger rule ported to what an Apple thread can actually
            // observe (ThreadFollow.showsJumpToNewest).
            //
            // The animation is scoped to this container rather than hung on
            // the scroll view: `value:` on the ScrollView itself would put
            // every content change that happens to coincide with it inside
            // an animation transaction, which is how a thread starts
            // sliding for reasons nobody asked for.
            .overlay(alignment: .bottom) {
                // Aligned to the trailing edge of the THREAD COLUMN, not
                // of the viewport.
                //
                // The thread's content is capped to a readable column
                // (#21/#44) and centred, so on an iPad's detail column the
                // viewport's trailing edge is 100pt-odd of empty margin
                // away from the last bubble — a control pinned there is
                // nowhere near the thing it acts on, which is the same
                // "phone app stretched across a display" complaint issue
                // #43 is about. On the phone NOTHING moves: every iPhone
                // is narrower than the cap, so the column IS the viewport
                // (measured, iPhone 17: the button's frame is
                // 353.75,731.75 before and after, to the quarter-point).
                //
                // The button's own hit shape is a separate matter and a
                // real bug; it is fixed where it lives, in
                // JumpToNewestButton.
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ZStack {
                        if showsJumpToNewest {
                            JumpToNewestButton { pinToBottom(proxy, animated: true) }
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .animation(.spring(duration: 0.25), value: showsJumpToNewest)
                }
                .frame(maxWidth: Self.threadMaxWidth)
            }
            .task {
                // Un-park a draft an earlier identity of this chat's view
                // stashed on its way out — before the opening routine, so
                // the composer is whole by the time the thread lands.
                if model.draft.isEmpty, let parked = ComposerDrafts.take(for: chatID) {
                    model.draft = parked
                }
                // Files shared into the app and addressed to THIS chat
                // land in the composer, staged — the ordinary arrival,
                // since the picker routes here and this view is then
                // built fresh (`.id(chatID)`).
                consumeShareImport()
                await openThread(proxy: proxy)
            }
            .onChange(of: messages.count) { oldCount, newCount in
                // A reader away from the bottom keeps their place: arriving
                // messages widen the render window instead of sliding the
                // suffix out from under them — CAPPED, because this stack
                // is not lazy and an uncapped count creeps up over a long
                // session until the layout cost the window exists to bound
                // comes back. Past the cap the suffix SLIDES, which is also
                // what eventually carries an old divider off the top of a
                // very long session; see `openThread`.
                visibleCount = ThreadFollow.windowAfterArrival(
                    current: visibleCount,
                    cached: newCount,
                    arrived: newCount - oldCount,
                    isAtNewest: isPinnedToBottom,
                    cap: Self.maxWindow)
                // Re-ask what this reader can see: a message arriving for
                // somebody already at the bottom scrolls the thread WITHOUT
                // the sentinel ever leaving the viewport, so the geometry
                // hook above may not fire, and this is what reads the
                // message they just watched land.
                publishPresence()
                // Follow the bottom for new messages — for my own sends
                // from anywhere, otherwise only while actually pinned (a
                // reader deep in history must not be yanked down) — and
                // never while a history page is being prepended above.
                //
                // PIN HOOK 1 of 4. The `!hasSettled` clause is the one that
                // had to be gated: it exists so a message landing during
                // the opening window keeps a normal open at the bottom
                // (where `isPinnedToBottom` is still false because no
                // geometry has been reported yet), and it would just as
                // happily undo an anchored open — which spends its whole
                // opening window deliberately NOT at the bottom. An own
                // send still wins from anywhere, as it must.
                guard model.state == .idle, let last = messages.last else { return }
                guard last.senderID == currentUserID
                    || isPinnedToBottom
                    || (!hasSettled && !opensInHistory) else { return }
                pinToBottom(proxy, animated: true)
            }
            .onChange(of: bubbleArtGenerations) {
                // A link-preview card just landed, or a formula, a diagram
                // or a graph was drawn in place of its source (#97): the
                // bubble hosting it changed height, and a bubble above the
                // viewport growing slides the visible region into older
                // content — same problem as reaction catch-up below, same
                // repair. One hook for both, not two: this chain is at the
                // length where CI's type checker gives up on `body`.
                guard isPinnedToBottom else { return }
                pinToBottom(proxy, animated: false)
            }
            .onChange(of: chats.first?.maxReactionSeq) {
                // Reaction catch-up landed: chip rows above the viewport
                // grew, and the preserved pixel offset would slide the
                // visible region into older content. While pinned, re-pin
                // over the new heights.
                guard isPinnedToBottom else { return }
                pinToBottom(proxy, animated: false)
            }
            .onChange(of: chats.first?.maxPollSeq) {
                // Poll catch-up landed, and it grows bubbles for the same
                // reason: an option gaining its FIRST vote adds a row of
                // faces under it. Same repair as the reaction cursor above.
                guard isPinnedToBottom else { return }
                pinToBottom(proxy, animated: false)
            }
            .onChange(of: coordinator.blockedUserIDs) {
                // A live `member_blocked` frame COLLAPSES every row of that
                // sender in the window in one layout pass — the same
                // problem as a link card landing, in reverse and at scale.
                // The preserved pixel offset then throws a reader who was
                // at the bottom into the middle of nowhere.
                guard isPinnedToBottom else { return }
                pinToBottom(proxy, animated: false)
            }
            .onChange(of: revealedMessageIDs) {
                // And a reveal is the same thing the other way: a thin row
                // becomes a full bubble with an album, a link card and two
                // chip rows, which dwarfs every growth the three hooks
                // above exist for.
                guard isPinnedToBottom else { return }
                pinToBottom(proxy, animated: false)
            }
            .onChange(of: inputFocused) {
                // The keyboard rising is an inset change, and the system's
                // own avoidance is best-effort — deterministically pin the
                // newest message above it (twice: as the animation starts
                // and after it lands; standard messenger behavior).
                //
                // PIN HOOK 3 of 4, and deliberately NOT gated on the
                // opening anchor. Nothing focuses this field on open, so it
                // cannot fire during the opening window; when it does fire
                // a person has just tapped into the composer, and a person
                // who taps the composer is done reading history. Answering
                // from an old message keeps its own suppression
                // (`replyStartedFromHistory`), which is the case where that
                // is not true.
                guard inputFocused, !replyStartedFromHistory else { return }
                Task {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    pinToBottom(proxy, animated: true)
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    pinToBottom(proxy, animated: false)
                }
            }
            .onChange(of: inputBarHeight) {
                // The draft wrapped to another line: the bar grew into the
                // thread — keep the newest message above it while writing.
                guard inputFocused, !replyStartedFromHistory else { return }
                pinToBottom(proxy, animated: false)
            }
            // The thread can now be RESIZED HORIZONTALLY under a reader:
            // on an iPad it lives in a split view's detail column (issue
            // #43), so hiding or showing the sidebar and rotating the
            // device both change its width. A ScrollView keeps a POINT
            // OFFSET across that, not a message, and every row re-wraps at
            // the new width — so a reader sitting at the newest message
            // comes back somewhere above it.
            //
            // The Mac hit this first and fixed it the same way; its
            // header spells out the reasoning (MacConversationView, "A Mac
            // window DOES resize"). Only the BOTTOM is restorable without
            // tracking per-row geometry, and it is the case that actually
            // bites; away from the bottom the bounded window keeps any
            // drift to genuine re-wrapping of a page of rows.
            //
            // The measure is the width CONTENT can use, not the view's
            // own — and on this platform they are different things. The
            // Mac watches `size.width` because there a sidebar toggle
            // really does resize the detail view. On iPadOS 26 the sidebar
            // floats OVER a detail column that stays the full width of the
            // window (verified: the thread's ScrollView reports
            // {0,0,1032,1376} with the sidebar both shown and hidden), and
            // what moves is the safe area. Subtracting the horizontal
            // insets is what makes this hook see the toggle at all; it
            // also still sees a rotation and a Split View resize, which
            // move the frame itself.
            //
            // PIN HOOK 4 of 4. Inert on the phone by construction: its
            // width changes only on rotation, and the guard fires only
            // for a reader who is ALREADY at the newest message, whose
            // request is "be at the newest message".
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width - $0.safeAreaInsets.leading - $0.safeAreaInsets.trailing
            } action: { width in
                // The first report is the opening layout, not a resize:
                // record it and do nothing, or this would scroll a thread
                // that is still deciding where to open.
                guard threadWidth != 0, width != threadWidth else {
                    threadWidth = width
                    return
                }
                threadWidth = width
                guard isPinnedToBottom else { return }
                pinToBottom(proxy, animated: false)
            }
        }
        .safeAreaInset(edge: .bottom) {
            // Not there at all while the window's video recorder is open
            // (decision 41): on the owner's iPhone this inset was drawn OVER
            // the root's recorder layer, undimmed, the composer's Send on top
            // of Record. Its height stays, so the thread does not move.
            ComposerUnlessRecording(open: videoRecorder?.isOpen ?? false, height: inputBarHeight) {
                inputBar
            }
        }
        .overlayPreferenceValue(BubbleAnchorKey.self) { anchors in
            reactionPickerOverlay(anchors: anchors)
        }
        // A selection tick when the floating picker opens (not when it
        // closes — that's just the scrim fading).
        .sensoryFeedback(.selection, trigger: reactionPickerID) { _, newValue in
            newValue != nil
        }
        // Grouped into one modifier: the chain here is long enough that
        // the type checker gives up on it as separate steps.
        .modifier(attachmentSurfaces)
        .sheet(item: $reportTarget) { target in
            ReportSheet(
                target: target,
                onSubmit: { reason in
                    reportTarget = nil
                    Task {
                        let sent = await coordinator.report(
                            reportedUserID: target.senderID,
                            // The RAW value: the untranslated wire string,
                            // never the label somebody reads.
                            reason: reason.rawValue,
                            messageID: target.messageID)
                        reportOutcome(sent: sent)
                    }
                },
                onCancel: { reportTarget = nil })
        }
        .sheet(item: $assistantReportTarget) { target in
            AssistantReportSheet(
                target: target,
                onSubmit: { reason, note in
                    assistantReportTarget = nil
                    Task {
                        let sent = await coordinator.reportAssistant(
                            messageID: target.messageID,
                            // The RAW value: the untranslated wire string,
                            // never the label somebody reads.
                            reason: reason.rawValue,
                            note: note)
                        reportOutcome(sent: sent)
                    }
                },
                onCancel: { assistantReportTarget = nil })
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
                    // The draft stays where it is. Declining is "not this
                    // one", not "lose what I typed".
                    afterAssistantConsent = nil
                })
        }
        .sheet(item: $shareText) { share in
            ShareSheet(text: share.text)
        }
        .sheet(item: $addingFact) { draft in
            FamilyFactAddSheet(draft: draft)
        }
        .sheet(item: $exportFile) { file in
            FileExportPicker(url: file.url, onExported: { report(.savedToFiles) })
                .ignoresSafeArea()
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(items: payload.items)
        }
        .sheet(isPresented: $showPollComposer) {
            PollComposerView(
                onCreate: { question, options in
                    showPollComposer = false
                    sendPoll(question: question, options: options)
                },
                onCancel: { showPollComposer = false })
        }
        .sheet(item: $fullPickerTarget) { target in
            EmojiPickerView(account: target.account, onSearchFocus: { fullPickerDetent = .large }) { emoji in
                fullPickerTarget = nil
                Task {
                    guard target.account == ReactionRecents.Account.current else { return }
                    await coordinator.toggleReaction(
                        localID: target.localID, emoji: emoji, countsUse: true)
                }
            }
            .presentationDetents([.medium, .large], selection: $fullPickerDetent)
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        }
        .navigationTitle(chat?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Title + typing subtitle in the fixed-height nav bar: the
            // indicator can come and go without moving any chat content
            // (see the header comment; Android shows it the same way). In a
            // group the title is the way into Group Info (GroupViews.swift),
            // which carries its own sheet so nothing is added to this chain.
            ToolbarItem(placement: .principal) {
                ConversationHeaderTitle(
                    chatID: chatID,
                    title: chat?.title ?? "",
                    isGroup: chat?.kind == ChatRules.group,
                    typingLine: typingLine)
            }
            // A direct chat's peer can be rung (docs/protocol.md, "Voice
            // calls"); the family chat has no single person to ring, and
            // the button hides behind the server's `calls_enabled`.
            if canCall {
                // The video button sits beside the phone one and hides
                // behind its OWN server switch (`video_calls_enabled`,
                // docs/protocol.md, "Video") — an operator whose relay is
                // sized for voice can say no to video alone.
                if session.videoCallsEnabled {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            startVideoCall()
                        } label: {
                            Image(systemName: "video.fill")
                        }
                        .accessibilityLabel("Video Call")
                        // Nor while a voice message is being recorded,
                        // anywhere in the app: no recording during a call,
                        // and two microphones have no right answer (#79,
                        // S1.7). The arbiter knows about every window.
                        .disabled(!calls.isIdle || VoiceRecordingArbiter.shared.isRecording)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        startCall()
                    } label: {
                        Image(systemName: "phone.fill")
                    }
                    .accessibilityLabel("Call")
                    .disabled(!calls.isIdle || VoiceRecordingArbiter.shared.isRecording)
                }
            }
            // The way back to a decision the family has scrolled past
            // (docs/protocol.md, "Finding the open ones"). The family chat
            // or a group only, because polls exist nowhere else — which is
            // also why this slot was empty here: `canCall` is false in both,
            // so it had no trailing item at all.
            //
            // The badge counts open polls THIS READER has not voted in,
            // derived from the votes already on every poll (OpenPollsBadge).
            // Not "all open polls": that stays lit after you have answered
            // everything, until somebody else closes them, and a badge that
            // cannot be cleared by doing the thing it asks for stops meaning
            // anything within a day.
            if ChatRules.offersPolls(chat?.kind) {
                ToolbarItem(placement: .topBarTrailing) {
                    // Counts from its own narrow query, once per pass of its
                    // own body (OpenPollsToolbarButton says why).
                    OpenPollsToolbarButton(chatID: chatID) { showsOpenPolls = true }
                }
            }
        }
        .sheet(isPresented: $showsOpenPolls) { openPollsSheet }
        .sheet(item: $threadTarget) { target in
            ThreadView(chatID: target.chatID, rootID: target.rootID)
        }
        .onAppear {
            // The voice flow's half of the composer, wired before anything
            // can be pressed (#79, Phase 1).
            wireVoice()
            // Claims the chat, and claims NOTHING about having seen it:
            // `hasSettled` is still false, so this publishes "not at the
            // newest message" no matter where the opening layout happens to
            // have landed. Appearing used to be the whole test, which meant
            // a chat was read by being pushed onto the stack.
            publishPresence()
            // The first page is fetched by `openThread` rather than here.
            // It has to be: the anchor is arithmetic over the CACHED rows,
            // and a chat opened with an empty cache would resolve every
            // time to "fewer cached rows than the count" and give up — so
            // the one open that most needs an anchor would never get one.
        }
        .modifier(VideoPaneReporter(frame: $conversationFrame, presenter: videoRecorder))
        .onDisappear {
            coordinator.releasePresence(chatID: chatID)
            // Leaving the chat stops a recording and keeps it, and a voice
            // note still in review goes with it, taking the words in the
            // field as its caption (#79, S2.8, S4) — BEFORE the draft is
            // stashed, so a caption that left with its note is not also
            // handed back to the field.
            parkOnLeaving()
            // The view's identity dies with the route (`.id(chatID)` in
            // ChatListView) and the draft is @State: park it, or a tapped
            // notification for another chat discards a half-typed message.
            ComposerDrafts.stash(model.draft, for: chatID)
            // And whatever was still being prepared is not wanted by a
            // composer that has gone: an encoder left running would finish
            // into a view nobody can see, and its file would sit in tmp.
            cancelPreparations()
        }
        .onChange(of: hasSettled) {
            // The opening convergence finished: whatever the sentinel says
            // now is real, and if it says the newest message is on screen
            // then the reader has genuinely seen it.
            publishPresence()
        }
        .onChange(of: scenePhase) { previous, phase in
            // Backgrounding revokes the authority to read (the coordinator
            // does that centrally, because onDisappear does NOT fire here);
            // coming back re-establishes it from the same geometry, without
            // the act of returning reading anything by itself.
            publishPresence()
            // And it stops a recording, kept as "not sent" — the BACKGROUND
            // only, never the inactive
            // flicker an alert, Control Centre or a permission prompt causes
            // (#79, S4). A note in review stays in review.
            if phase == .background {
                voice.interrupt()
                // And whatever of the app's plays, pauses: the `audio`
                // background mode is the calls' alone, and a note played
                // through `.playback` would otherwise go on behind the lock
                // screen (S4, S5.3).
                NowPlaying.shared.pauseAll()
            }
            // Coming back from the BACKGROUND specifically — not from the
            // inactive flicker a Control Centre pull or an alert causes —
            // is the one moment iOS has certainly thrown away a permission
            // alert that was up, and it does not put it back. Tell the
            // provider, so a share parked on that prompt stops waiting for
            // an answer that can no longer arrive. It re-reads the status
            // first, so a permission granted in Settings while we were away
            // still continues the share.
            if previous == .background { locationProvider.promptWasAbandoned() }
        }
        .onChange(of: model.draft) { _, newValue in
            guard !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            coordinator.sendTyping(in: chatID)
        }
        // The share picker chose THIS chat while it was already open —
        // `.id(chatID)` rebuilds nothing then, so `.task` will not run
        // again and this is what stages the files instead.
        .onChange(of: session.shareImportTarget) {
            consumeShareImport()
        }
    }

    /// Stage files shared into the app, if any are addressed to this
    /// chat. `takeShareImport` hands them over exactly once and only for
    /// the chat the picker chose, so a conversation that merely appears
    /// while a share is pending cannot swallow it. Nothing auto-sends —
    /// the files sit staged until Send.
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
                    stageIfWanted(prepared, moreToCome: index < urls.count - 1)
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

    /// What every row of one pass looks up, computed ONCE per pass.
    ///
    /// Each of these used to be a computed property read from inside the
    /// row builder — so for a window of N rows, every pass of the body
    /// rebuilt the name and picture dictionaries N times over, scanned the
    /// roster linearly for each sender, and read the current user and the
    /// assistant's id out of UserDefaults per row. Over a window widened
    /// across a few hundred unread rows that was the bulk of a pass. The
    /// answers cannot differ between two rows of the same pass, so they are
    /// taken once, here, and handed down.
    private struct RowLookups {
        let currentUserID: Int64
        /// The coordinator's idea of the reader, which the assistant-chat
        /// naming rule has always compared against.
        let coordinatorUserID: Int64
        /// userID → display name and → picture version, first row wins —
        /// the same answer `members.first(where:)` gave.
        let names: [Int64: String]
        let avatarVersions: [Int64: Int64]
        let memberCount: Int
        let blocked: Set<Int64>
        let isFamilyOrGroup: Bool
        let isAssistantChat: Bool
        let assistantChatTitle: String?
        let assistantID: Int64?
        let assistantName: String?
        let othersReadUpTo: Int64
        let canCall: Bool

        /// `ConversationView.displayName(for:)`, from the precomputed table.
        func displayName(for userID: Int64) -> String? {
            if isAssistantChat, userID != coordinatorUserID {
                return assistantChatTitle
            }
            if let assistantID, userID == assistantID {
                return assistantName
            }
            return names[userID]
        }
    }

    private var rowLookups: RowLookups {
        RowLookups(
            currentUserID: currentUserID,
            coordinatorUserID: coordinator.currentUserID,
            names: memberNames,
            avatarVersions: avatarVersions,
            memberCount: familyMemberCount,
            blocked: coordinator.blockedUserIDs,
            isFamilyOrGroup: isFamilyOrGroup,
            isAssistantChat: isAssistantChat,
            assistantChatTitle: chat?.title,
            assistantID: AppSettings.assistantUserID,
            assistantName: AppSettings.assistantName,
            othersReadUpTo: chat?.othersReadUpTo ?? 0,
            canCall: canCall)
    }

    /// The message rows — split out so the scroll container above stays
    /// type-checkable at a glance.
    @ViewBuilder
    private func bubbleRows(proxy: ScrollViewProxy) -> some View {
        let lookups = rowLookups
        ForEach(sections) { section in
            DayPill(day: section.day)
                .padding(.vertical, 6)
            ForEach(Array(section.messages.enumerated()), id: \.element.id) { index, message in
                // "N new messages", above the oldest message
                // this reader has not seen. Which row that is
                // comes from the section (one shared builder
                // for both Apple threads); the count is the
                // one captured at open.
                if section.unreadDividerAbove == message.localID,
                    let unreadDividerCount {
                    UnreadDivider(count: unreadDividerCount)
                        .id(UnreadDivider.scrollID)
                }
                bubbleRow(message, index: index, rows: section.messages, lookups: lookups, proxy: proxy)
            }
        }
    }

    /// One row: the bubble, its scroll id and the jump highlight.
    ///
    /// `.equatable()` is what lets SwiftUI SKIP a row whose inputs did not
    /// change. Without it every bubble's body re-ran on every pass of the
    /// thread — a message arriving, a reaction landing, the typing line —
    /// because a bubble takes a dozen closures and SwiftUI cannot compare
    /// closures, so it never knew a row was unchanged. `MessageBubbleView`'s
    /// `==` compares every input that is not a closure, and the closures
    /// built here read only the message (part of that comparison) and this
    /// view's state through its storage, which is always current — so a
    /// skipped row's closures do the same thing a rebuilt row's would.
    private func bubbleRow(
        _ message: MessageSnapshot, index: Int, rows: [MessageSnapshot],
        lookups: RowLookups, proxy: ScrollViewProxy
    ) -> some View {
            MessageBubbleView(
                message: message,
                isMine: message.senderID == lookups.currentUserID,
                isStreaming: coordinator.isAwaitingAssistant(
                    message, isAssistantChat: lookups.isAssistantChat),
                assistantFailure: message.serverID.flatMap {
                    coordinator.assistantFailure(messageID: $0)
                },
                showsSenderName: MessagePresentation.showsSenderName(
                    at: index,
                    in: rows,
                    isFamilyOrGroup: lookups.isFamilyOrGroup,
                    currentUserID: lookups.currentUserID,
                    blockedUserIDs: lookups.blocked),
                senderName: lookups.displayName(for: message.senderID),
                senderID: message.senderID,
                senderAvatarVersion: lookups.avatarVersions[message.senderID] ?? 0,
                // The Mac's run rule (MacConversationView.rows):
                // a run is one sender's consecutive messages
                // within the day section.
                isRunStart: index == 0
                    || rows[index - 1].senderID != message.senderID,
                isRunEnd: index == rows.count - 1
                    || rows[index + 1].senderID != message.senderID,
                isRead: MessagePresentation.isRead(
                    message,
                    othersReadUpTo: lookups.othersReadUpTo,
                    isFamilyOrGroup: lookups.isFamilyOrGroup),
                reactionChips: MessagePresentation.reactionChips(
                    message.reactions,
                    currentUserID: lookups.currentUserID),
                reactionDetails: MessagePresentation.reactionDetails(
                    message.reactions,
                    names: lookups.names,
                    currentUserID: lookups.currentUserID,
                    // The CHIPS above are deliberately not
                    // given this: their count must not move.
                    blockedUserIDs: lookups.blocked),
                avatarVersions: lookups.avatarVersions,
                memberNames: lookups.names,
                currentUserID: lookups.currentUserID,
                onTapQuote: { jumpToMessage($0, proxy: proxy) },
                onTapMention: { openMember($0) },
                replyCount: message.replyCount,
                onOpenThread: {
                    openThread(serverID: message.serverID, threadRootID: message.threadRootID)
                },
                onOpenAttachment: { attachment in
                    if MessagePresentation.isSticker(message) {
                        viewingSticker = attachment
                    } else if MessagePresentation.isRoundVideo(message) {
                        // A tap plays a circle in place;
                        // this is its "Open Full Screen"
                        // (#79, S5.4).
                        openFullScreen(message)
                    } else if attachment.isFile {
                        openFile(attachment)
                    } else {
                        // The whole message's media, opened
                        // at the one that was tapped — the
                        // viewer pages through the rest.
                        let media = AttachmentAlbum.media(of: message.attachments)
                        let index = media.firstIndex { $0.id == attachment.id } ?? 0
                        viewingAlbum = AttachmentAlbum(
                            items: media, index: index, sentAt: message.createdAt)
                    }
                },
                onVote: { optionID in
                    Task {
                        await coordinator.vote(
                            localID: message.localID, optionID: optionID)
                    }
                },
                onClosePoll: {
                    Task { await coordinator.closePoll(localID: message.localID) }
                },
                memberCount: lookups.memberCount,
                onCallBack: lookups.canCall ? { startCall() } : nil,
                onRetry: { coordinator.retry(localID: message.localID) },
                onDelete: { coordinator.deleteLocalMessage(localID: message.localID) },
                onToggleReaction: { emoji in
                    toggleReaction(localID: message.localID, emoji: emoji)
                },
                onLongPress: {
                    // Nothing to offer on a pending bubble:
                    // no server id to react to, no failure
                    // to retry.
                    guard message.serverID != nil || message.state == .failed else { return }
                    // A hidden row opens nothing. One
                    // missing clause here is three leaks
                    // at once: the capsule floats over a
                    // placeholder, Copy puts the blocked
                    // body on the pasteboard, and Share
                    // hands the blocked attachment to the
                    // share sheet. Reveal is a TAP.
                    guard
                        !MessagePresentation.isHiddenByBlock(
                            message,
                            blockedUserIDs: lookups.blocked,
                            currentUserID: lookups.currentUserID)
                            || revealedMessageIDs.contains(message.localID)
                    else { return }
                    withAnimation(.spring(duration: 0.3, bounce: 0.25)) {
                        reactionPickerID = message.localID
                    }
                },
                publishesAnchor: reactionPickerID == message.localID,
                blockedUserIDs: lookups.blocked,
                isHiddenByBlock: MessagePresentation.isHiddenByBlock(
                    message,
                    blockedUserIDs: lookups.blocked,
                    currentUserID: lookups.currentUserID),
                isRevealed: revealedMessageIDs.contains(message.localID),
                // Never persisted, never sent, never
                // written to SwiftData: a peek is not a
                // fact anybody else may read.
                onReveal: { revealedMessageIDs.insert(message.localID) },
                isReplyQuoteRevealed: revealedQuoteIDs.contains(
                    "\(message.localID)#reply"),
                isParentQuoteRevealed: revealedQuoteIDs.contains(
                    "\(message.localID)#parent"),
                onRevealQuote: { level in
                    revealedQuoteIDs.insert(
                        level == .reply
                            ? "\(message.localID)#reply"
                            : "\(message.localID)#parent")
                })
            .equatable()
            .id(message.localID)
            // A jumped-to bubble is briefly tinted, so
            // the eye lands on the right one in a wall
            // of text.
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(
                        highlightedMessageID == message.localID ? 0.14 : 0))
                    .padding(.horizontal, -4))
            .animation(.easeOut(duration: 0.25), value: highlightedMessageID)
    }

    /// Open the chat: fetch a first page if there is nothing cached,
    /// decide ONCE where this open lands, and put the thread there.
    ///
    /// Runs in `.task`, so a back-swipe cancels it with the view; every
    /// sleep below is followed by a cancellation check for the reason
    /// ChatPresenceOpening's header spells out at length — a `try?` sleep
    /// in a torn-down view runs the line after it anyway.
    ///
    /// WHAT HAPPENS TO THE DIVIDER OVER A LONG SESSION. The window is a
    /// suffix, arrivals widen it from the TOP, and once it reaches
    /// `maxWindow` it slides — so after a few hundred messages in one
    /// sitting the divider's row leaves the rendered window and the
    /// divider goes with it. That is deliberate and it is the only
    /// coherent answer: the divider marks one row, the row is no longer
    /// drawn, and re-anchoring it to something else would be inventing a
    /// boundary rather than remembering one. The anchor is not recomputed
    /// to chase it, and the reader is not moved.
    private func openThread(proxy: ScrollViewProxy) async {
        // ONCE per open — and "once" is two questions, not one, because
        // `.task` runs again every time this view re-appears (a full-screen
        // attachment viewer closing is enough). The anchor must not be
        // re-decided; the opening scroll must not be re-run once it has
        // landed; but a scroll that was CANCELLED half way through has to be
        // finished, and asking only "is there an anchor" cannot tell that
        // apart from a completed open. See ThreadFollow.openingStep.
        let step = ThreadFollow.openingStep(
            hasSettled: hasSettled, hasAnchor: openAnchor != nil)
        guard step != .done else { return }

        if messages.isEmpty {
            await loadInitial()
            // One runloop tick for the @Query to reflect the inserts — the
            // same tick the pagination path takes, and here for a sharper
            // reason: the anchor below is arithmetic over exactly these
            // rows, and over an empty array it always gives up.
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !Task.isCancelled else { return }

        // Decided ONCE, before anything scrolls, and never re-decided by a
        // re-appear: by then the chat may have been read, and the answer
        // would be `.newest` — silently erasing a divider still in use.
        if step == .decideAndPlace {
            let chat = self.chat
            let unreadCount = chat?.unreadCount ?? 0
            let target = UnreadAnchor.openAnchor(
                unreadCount: unreadCount,
                myLastReadID: chat?.myLastReadID ?? 0,
                // The suffix, not the whole cache: anything further back
                // than the cap is refused by the rule anyway, and this is
                // a per-row read through SwiftData.
                cachedNewestFirst: messages.suffix(Self.maxWindow).reversed().map {
                    UnreadAnchor.Row(serverID: $0.serverID, senderID: $0.senderID)
                },
                myUserID: currentUserID,
                cap: Self.maxWindow)
            switch target {
            case .newest:
                openAnchor = .newest
            case .message(let serverID):
                openAnchor = .unread(serverID: serverID, count: unreadCount)
            }
        }

        if case .unread(let serverID, _) = openAnchor {
            await settleAtUnread(serverID: serverID, proxy: proxy)
        } else {
            await settleAtBottom(proxy: proxy)
        }
    }

    /// Put the thread at the oldest unread message, with its divider at the
    /// top of the viewport.
    ///
    /// The shape is the quote jump's, copied rather than reinvented, and
    /// each step of it is a bug that has already happened here:
    ///
    /// - WIDEN FIRST. The window is a bounded SUFFIX, so a row far enough
    ///   back is not in the view tree at all, and `scrollTo` at an
    ///   unmaterialized id is a SILENT no-op — no error, no log, nothing
    ///   moves and nothing says why.
    /// - WITH MARGIN. Landing the target against the top sentinel fires a
    ///   history page whose own restore scroll fights this one.
    /// - YIELD, THEN SCROLL, TWICE. Rows widened into existence in this
    ///   turn have no frames yet; the second pass is for the layout that
    ///   lands after the first.
    /// - AT THE DIVIDER, not the message. `.top` on the message parks the
    ///   divider one row above the edge, and the reader arrives at their
    ///   unread messages with nothing saying where the boundary was.
    ///
    /// Anything that cannot be reached falls back to the ordinary open.
    private func settleAtUnread(serverID: Int64, proxy: ScrollViewProxy) async {
        guard let index = messages.firstIndex(where: { $0.serverID == serverID }) else {
            openAnchor = .newest
            await settleAtBottom(proxy: proxy)
            return
        }
        // BEFORE the widen and before the highlight, and the order is
        // load-bearing: the widen is the "page history in" half and the
        // tint is the "flash" half, so a check placed after it fixes only
        // one of the two. Without this, tapping a masked quote materialises
        // up to 300 non-lazy rows and then tints a thin "Hidden"
        // placeholder for 1.6 seconds — pointing the eye at exactly the
        // thing the feature is hiding.
        let target = messages[index]
        // Bridged through the seam rather than hand-writing
        // `blockedUserIDs.contains(target.senderID)`, which would drop the
        // `senderID != currentUserID` guard `isHiddenByBlock` carries.
        if MessagePresentation.isHiddenByBlock(
            MessageSnapshot(target),
            blockedUserIDs: coordinator.blockedUserIDs, currentUserID: currentUserID),
            !revealedMessageIDs.contains(target.localID)
        {
            return
        }
        let needed = UnreadAnchor.rowsToRender(distanceFromNewest: messages.count - 1 - index)
        guard needed <= Self.maxWindow else {
            openAnchor = .newest
            await settleAtBottom(proxy: proxy)
            return
        }
        if needed > visibleCount {
            visibleCount = min(needed, messages.count)
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        guard !Task.isCancelled else { return }
        proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
        // Only now: `hasSettled` is what re-arms the pin hooks and what
        // lets the bottom sentinel's geometry mean anything. It is set even
        // though this open is NOT at the newest message — it means "the
        // opening scroll has finished", not "the reader is at the bottom",
        // and `publishPresence` still asks the sentinel where they are.
        hasSettled = true
    }

    /// Opening convergence: defaultScrollAnchor positions from ESTIMATED
    /// row heights, and on a long multi-day history (especially on slower
    /// devices) the estimate can land the viewport in blank unmaterialized
    /// space, with follow-up layout passes drifting it further — one
    /// delayed snap loses that race. Keep snapping to the real newest row
    /// until the bottom sentinel reports the bottom is actually on screen
    /// (or ~2.4 s pass), then hand over to the pin hooks.
    private func settleAtBottom(proxy: ScrollViewProxy) async {
        pinToBottom(proxy, animated: false)
        for _ in 0..<16 {
            if isPinnedToBottom || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { break }
            if model.state != .loadingOlder {
                pinToBottom(proxy, animated: false)
            }
        }
        hasSettled = true
    }

    /// Tell the coordinator what this reader can actually see — the only
    /// thing that marks a chat read (ChatPresence). Called from every hook
    /// that can move one of the three facts, and from nowhere that cannot.
    ///
    /// The guard is for the iPad, where the app can have two scenes: a
    /// scene that is not frontmost may only speak when the claim is already
    /// its own or nobody holds one, or a thread sitting in a background
    /// window would overwrite what the scene the user IS looking at
    /// published — purely because a message landed in it.
    /// **There is deliberately no block filter anywhere in this function,
    /// and none in `markRead`.** The read marker advances THROUGH hidden
    /// rows exactly as if they were visible.
    ///
    /// It is satisfied by construction — presence is three geometric and
    /// lifecycle facts with no message identity in it, and `markRead`
    /// targets the chat's newest server id, which is sender-agnostic — so
    /// the absence of code here looks like an oversight and is not. The
    /// failure mode is a well-meaning addition: filter hidden rows out of
    /// the rendered list so the unread divider "looks right", or hold the
    /// marker at an unrevealed row, and the client rebuilds the exact
    /// oracle the server refuses one layer above it. A marker that freezes
    /// at the id before a blocked message and then leaps forward the
    /// moment a third member posts is a perfect, repeatable signal for the
    /// blocked person watching the other end (protocol.md, "Blocking a
    /// member").
    private func publishPresence() {
        let isFrontmost = scenePhase == .active
        guard isFrontmost || coordinator.presence == nil
                || coordinator.presence?.chatID == chatID else { return }
        coordinator.updatePresence(
            chatID: chatID,
            // `hasSettled` matters as much as the sentinel does: until the
            // convergence loop above has finished pinning, `isPinnedToBottom`
            // describes a layout that is still moving, and the server's read
            // marker never comes back once it has been advanced on a guess.
            isAtNewest: hasSettled && isPinnedToBottom,
            isFrontmost: isFrontmost)
    }

    /// Scroll target for every "be at the newest message" path: the bottom
    /// sentinel, so being pinned and reporting pinned coincide.
    static let bottomSentinelID = "bottom-sentinel"

    private func pinToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        guard !messages.isEmpty else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom)
        }
    }

    // MARK: - Input bar

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // One order on every client, top to bottom, the nearest to the
            // field being what is being written (#106, docs/composer-and-
            // wide-layout-2026-10-20.md, 2.4): notices, voice messages not
            // sent, the reply or edit banner, staged attachments, mention
            // suggestions — then the voice line and the busy/failure strip
            // directly above the row.
            //
            // First of the notices: nothing goes to the model until this
            // member has said so (protocol.md, "Consenting to the
            // assistant"). Shown rather than a silent refusal, and shown
            // as the draft becomes one that would travel — in the
            // assistant's own chat that is from the first character, and
            // in the family chat it is the moment `@ai` is typed.
            if assistantConsentNeeded, let processor = AppSettings.assistantProcessor {
                AssistantConsentBar(processor: processor) {
                    afterAssistantConsent = { send() }
                    showAssistantConsent = true
                }
            } else if assistantIsUnnamed {
                // Nothing to agree TO on such a server, so there is no
                // screen to raise — only this, and a send that does not
                // happen (protocol.md, "Consenting to the assistant").
                assistantPictureNotice(AssistantConsent.unnamedProcessorNotice)
            }
            // Two strips, never both: the assistant's own chat says what a
            // staged photo will meet; the family chat says the same for a
            // photo an `@ai` draft is about to carry (#56).
            if let notice = pictureNotice ?? mentionPictureNotice {
                assistantPictureNotice(notice)
            }
            // While the draft is a `/draw` request: the picture provider's
            // filter refuses most real names and brands, so say so where
            // the description is being written (`PictureRequestHint`).
            if showsPictureRequestHint {
                pictureRequestHint
            }
            // Voice messages something else stopped, each in its own row,
            // above everything that belongs to the field — they carry their
            // own reply and caption, and no other Send carries them (#79,
            // S2.8).
            ForEach(notSentHere) { entry in
                NotSentVoiceRow(
                    entry: entry,
                    replyAuthor: entry.replyTo.map { quoteAuthorName($0.senderID) },
                    onSend: { sendParked(entry) },
                    onDelete: { deleteParked(entry) })
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let replyDraft {
                replyBanner(replyDraft)
            }
            if editTarget != nil {
                editBanner()
            }
            if !staged.isEmpty {
                stagedRow
            }
            // The roster, while a member is being named (protocol.md,
            // "Mentioning a member") — the family chat or a group only, and
            // only while the draft ends in an `@` token.
            if isFamilyOrGroup, let query = MemberMentions.query(in: model.draft) {
                let candidates = mentionCandidates(matching: query)
                if !candidates.isEmpty {
                    MentionSuggestions(suggestions: candidates) { name in
                        model.draft = MemberMentions.accept(draft: model.draft, name: name)
                        // A suggestion taken is a change the person made (S1.1).
                        voice.otherAction()
                    }
                }
            }
            // What the voice flow has to say: the silence warning while a
            // recording runs, otherwise its latest hint (S2.3, S2.9).
            if let line = voiceLine {
                voiceLineView(line)
            }
            // Directly above the row on every client (#106, doc 2.4).
            if mediaState != .idle || composerNotice != nil {
                mediaStrip
            }
            inputRow
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        // The same column the thread is held to (#21/#44/#106), centred the
        // same way and padded by the same 12 points, so the composer is
        // exactly as wide as the messages above it: on an iPad's detail
        // column the bar used to run the full width while the bubbles sat
        // in a centred band, so the attach button was 200pt left of the
        // messages it attaches to and the send button 100pt right of them.
        // The bar's material still spans the pane — only its controls are
        // held. Every iPhone is narrower than the cap, so nothing moves
        // there.
        .frame(maxWidth: Self.threadMaxWidth)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .background { keyboardShortcuts }
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { height in
            inputBarHeight = height
        }
        // On the input bar rather than the thread's own chain, which is
        // already at the type-checker's limit; it is the bar that reads it.
        .onChange(of: replyDraft?.messageID, initial: true) { _, messageID in
            quotedAttachments = quotedAttachmentList(for: messageID)
        }
        // A call rang, started or was placed — any phase but idle: no
        // recording during a call, so one running stops and is kept, never
        // sent (#79, S1.7, S4). On the
        // bar for the reason above.
        .onChange(of: calls.isIdle) { _, isIdle in
            guard !isIdle else { return }
            voice.interrupt()
            // A call pauses playback too (S4, Decision 23).
            NowPlaying.shared.pauseAll()
        }
        .modifier(voiceSurfaces)
    }

    /// What the paperclip offers: `AttachMenu`'s groups, in its order, with
    /// a divider between groups (#78, docs/attachment-menu-2026-10-07.md).
    /// Which items appear is the shared rule's; whether one is ENABLED stays
    /// here, with the facts it reads.
    @ViewBuilder
    private var attachMenuContent: some View {
        let groups = AttachMenu.groups(
            isAssistantChat: isAssistantChat,
            showsPictureAttach: showsPictureAttach,
            // Hidden rather than disabled where there is no camera
            // (Simulator, camera-less device): presenting the picker
            // there shows an empty black sheet.
            hasCamera: CameraPicker.isAvailable,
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
            Button {
                voice.otherAction()
                showPhotoPicker = true
            } label: {
                Label("Photo or Video…", systemImage: "photo.on.rectangle")
            }
        case .assistantPhoto:
            // In the assistant's chat this door NAMES what it does. The
            // switch lives on a settings screen somebody read once; this is
            // where the photograph is actually chosen, and it is the last
            // place the consequence can be said before it happens. A video
            // never reaches the model either — the server sends photographs
            // and nothing else — so the wording is honest about that too.
            // Same sentence the Mac's panel uses. The picker below is
            // filtered to images in this chat.
            Button {
                voice.otherAction()
                showPhotoPicker = true
            } label: {
                Label("Show the Assistant a Photo…", systemImage: "photo")
            }
        case .camera:
            Button {
                voice.otherAction()
                showCamera = true
            } label: {
                Label("Camera", systemImage: "camera")
            }
        case .file:
            Button {
                voice.otherAction()
                showFilePicker = true
            } label: {
                Label("File…", systemImage: "doc")
            }
        case .paste:
            // Inside the menu on purpose: the guard on the menu disables
            // attaching while an edit or an upload is in flight, and an
            // item here inherits it for free. It is also the door that
            // works when the field is NOT focused, which is where a
            // keyboard ⌘V cannot reach.
            //
            // Through `pasteFromClipboard` like every other door, and that
            // is the fix: this item used to call `pasteAttachment`
            // directly, so it answered "There's nothing to paste." to a
            // clipboard full of words and attached the picture out of a
            // clipboard the rule says is text.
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
            // message that was not sent (S1.5, S2.8).
            .disabled(slotInputs.blocked != nil)
        case .videoMessage:
            // Right below voice, where round video is available (S1.5).
            // Works with words typed or items staged: a video message
            // travels alone, and they stay here.
            Button {
                openVideoRecorder()
            } label: {
                Label("Record Video Message", systemImage: "video.circle")
            }
            // Busy, editing (the menu's own guard) and a call; NOT a
            // waiting voice message — that rule is about voice.
            .disabled(slotInputs.call)
        case .askAssistant:
            // The `@ai` button that stood in the row until #106, worded:
            // it types `@ai ` and gives the field back, exactly as the
            // button did. The menu's own guard covers an edit, which the
            // button was disabled for.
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
            // else is `invalid_poll` (docs/protocol.md, "Polls"). A poll is
            // a family deciding something together; between two people it
            // is a question, and the answer is the next message.
            Button {
                voice.otherAction()
                showPollComposer = true
            } label: {
                Label("Poll…", systemImage: "chart.bar")
            }
        }
    }

    /// The input row (#106, docs/composer-and-wide-layout-2026-10-20.md,
    /// 2.1): the paperclip, alone; the field, with the stickers and the
    /// video button (or, in the assistant's chat, the paintbrush) INSIDE it
    /// at its trailing edge; and the slot, which never moves (#79, S1.3).
    /// While a voice message records, its row covers the paperclip and the
    /// field, which keep their places — and the field its focus — underneath
    /// (S2.3). `ComposerRowLayout` puts the field on a line of its own when
    /// the text size leaves it too little room beside the controls.
    private var inputRow: some View {
        ComposerRowLayout(spacing: 8, fieldChrome: fieldChromeForLayout, textRun: shortestTextRun) {
            paperclipMenu
                .modifier(CoveredWhileRecording(
                    covered: voiceRowCoversControls, animation: voiceRowAnimation, key: voiceRowKey))
                .composerRowRole(.paperclip)
            messageField
                .modifier(CoveredWhileRecording(
                    covered: voiceRowCoversControls, animation: voiceRowAnimation, key: voiceRowKey))
                .composerRowRole(.field)
            recordSendSlot
                .composerRowRole(.slot)
            // Always one child, empty or not, so the layout always has its
            // cover and the row's own transition plays inside it.
            ZStack(alignment: .bottom) {
                voiceRow
            }
            .animation(voiceRowAnimation, value: voiceRowKey)
            .composerRowRole(.cover)
        }
    }

    /// The paperclip and the menu it opens. A Menu rather than several
    /// buttons: the composer is narrow, and "attach" is one intent with
    /// several sources.
    private var paperclipMenu: some View {
        Menu {
            attachMenuContent
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: attachGlyph))
                .foregroundStyle(.tint)
                .frame(width: composerControl, height: composerControl)
                // A 44-pt target around the 36-pt box (S1.1 "Targets"): it
                // reaches into the gaps on either side, and costs the row
                // no width.
                .contentShape(Rectangle().inset(by: -ComposerRow.targetOverhang(side: composerControl)))
        }
        // Editing borrows the composer to rewrite an existing
        // message, which has no second attachment to add — and
        // attaching would have posted the edit as a new message
        // while leaving the banner armed. Android already gated
        // this; iOS did not.
        .disabled(composerIsBusy)
        .accessibilityLabel("Attach a photo, video or file")
        // Top to bottom, as on every other client (#78): `.automatic`
        // turned the list round on the iPhone, so the first item sat
        // at the bottom, next to the paperclip.
        .menuOrder(.fixed)
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $pickedMedia,
            maxSelectionCount: StagedAttachment.maxPerMessage,
            // No `photoLibrary:` — see the note in SettingsView. The
            // out-of-process picker needs no PhotoKit reference and
            // no usage description, and nothing here reads a PHAsset.
            matching: isAssistantChat ? .images : .any(of: [.images, .videos]),
            // The bytes as they are in the library (#96): a GIF has to
            // arrive as a GIF to become an animation, and `.automatic`
            // is allowed to hand over something more compatible.
            // Everything else is prepared from its original either way.
            preferredItemEncoding: .current)
    }

    /// The glyphs inside the field, in order (`ComposerRow.fieldGlyphs`).
    private var fieldGlyphList: [ComposerRow.FieldGlyph] {
        ComposerRow.fieldGlyphs(
            stickers: showsStickers, paintbrush: showsPictureRequest, video: videoDoor != .hidden)
    }

    /// The text run's trailing inset for the glyphs showing NOW, so a
    /// placeholder or a line of text never runs under them (S1.4).
    private var fieldTrailingInset: CGFloat {
        ComposerRow.trailingInset(
            glyphs: fieldGlyphList.count, glyphWidth: fieldGlyph, spacing: Self.fieldGlyphSpacing,
            endInset: Self.fieldGlyphEndInset, bareInset: Self.fieldLeadingInset)
    }

    /// What the field spends on chrome at its WIDEST in this chat — every
    /// glyph it can show here, the video button included while typing has
    /// sent it away — so the row's arrangement is decided once per text
    /// size and chat, never by a keystroke.
    private var fieldChromeForLayout: CGFloat {
        let widest = (stickerDoor != .absent ? 1 : 0)
            + (showsPictureRequest || roundAvailable ? 1 : 0)
        return Self.fieldLeadingInset + ComposerRow.trailingInset(
            glyphs: widest, glyphWidth: fieldGlyph, spacing: Self.fieldGlyphSpacing,
            endInset: Self.fieldGlyphEndInset, bareInset: Self.fieldLeadingInset)
    }

    /// The field's text inset on its leading side — and on its trailing
    /// side when no glyph sits there.
    private static let fieldLeadingInset: CGFloat = 12
    /// Between two glyphs, and after the last one.
    private static let fieldGlyphSpacing: CGFloat = 2
    private static let fieldGlyphEndInset: CGFloat = 6

    /// The message field: the capsule, the text, and the glyphs inside it.
    private var messageField: some View {
        TextField("Message", text: typedDraft, axis: .vertical)
            .proseTextEntry()
            .focused($inputFocused)
            // The backstop for the door this side does not own:
            // the field's OWN paste — the edit menu's Paste item,
            // a drag into the field — happens inside UIKit, and
            // reaching it would mean replacing this composer with a
            // UIViewRepresentable. The draft it leaves behind can
            // always be seen, so the protocol's 4000-character
            // ceiling is applied here for those, with the same
            // sentence the paste doors use.
            .onChange(of: model.draft) { _, draft in
                guard let clamped = ComposerText.clamping(draft) else { return }
                model.draft = clamped
                composerNotice = String(
                    localized: "A message can be at most \(ComposerText.bodyLimit) characters.")
            }
            // A hardware keyboard's Return sends, Shift+Return breaks the
            // line (#106, 2.3). That Return reaches SwiftUI as a SUBMIT on a
            // multi-line field — measured on iOS 27: `onKeyPress` never sees
            // it, Shift+Return included, and a keyboard shortcut on plain
            // Return loses to the field — while the on-screen keyboard's
            // Return never submits at all: it types the new line it always
            // has, so a phone or a tablet without a keyboard is unchanged.
            .onSubmit { hardwareReturn() }
            // …and Shift+Return, taken before the field can submit it.
            .background(ReturnKeyCommands(active: inputFocused) { appendLine() })
            .lineLimit(1...5)
            .padding(.leading, Self.fieldLeadingInset)
            // Room for the glyphs while they show, so a placeholder
            // never runs under them (S1.4).
            .padding(.trailing, fieldTrailingInset)
            .padding(.vertical, 7)
            .composerFieldBackground()
            .overlay(alignment: .bottomTrailing) {
                fieldGlyphs
            }
            .onChange(of: videoDoor == .hidden, initial: true) { _, hidden in
                if !hidden { videoDoorShownAtMS = VoiceComposer.uptimeMS() }
            }
    }

    /// The glyphs at the field's trailing edge, each centred on the LAST
    /// line — level with the paperclip and the slot, which sit on the row's
    /// bottom edge — in the order `ComposerRow.fieldGlyphs` gives: the
    /// stickers innermost, so the video button leaving at the first
    /// character never moves them.
    @ViewBuilder
    private var fieldGlyphs: some View {
        let glyphs = fieldGlyphList
        if !glyphs.isEmpty {
            HStack(spacing: Self.fieldGlyphSpacing) {
                if glyphs.contains(.stickers) {
                    // The family's stickers, one tap from the composer
                    // (docs/protocol.md, "In the panel, one tap sends") —
                    // empty or typing since #106, so nothing moves under
                    // the thumb. Absent rather than disabled where there is
                    // nothing behind it — see `showsStickers`.
                    StickerComposerButton(
                        side: composerControl, glyph: attachGlyph, width: fieldGlyph,
                        hitOverhang: fieldGlyphOverhang, onOpen: { voice.otherAction() }
                    ) { item in
                        sendSticker(item)
                    }
                    // The same guard the attach menu carries: an edit has
                    // borrowed the composer, or a send is already running.
                    .disabled(composerIsBusy)
                }
                if glyphs.contains(.paintbrush) {
                    paintbrushButton
                }
                if glyphs.contains(.video) {
                    videoDoorButton
                }
            }
            .padding(.trailing, Self.fieldGlyphEndInset)
        }
    }

    /// How far an in-field glyph's hit area reaches past its box: to 44
    /// points across (S1.1). Neighbours overlap by the difference, and the
    /// trailing one — drawn last — takes the overlap.
    private var fieldGlyphOverhang: CGFloat {
        ComposerRow.targetOverhang(side: fieldGlyph)
    }

    /// The assistant chat's `/draw` — inside the field, beside the stickers
    /// (#106). A button and not a menu line, as decided on 2026-10-07.
    private var paintbrushButton: some View {
        Button {
            insertDrawToken()
        } label: {
            Image(systemName: "paintbrush")
                .font(.system(size: 19))
                .foregroundStyle(.tint)
                .frame(width: fieldGlyph, height: composerControl)
                .contentShape(Rectangle().inset(by: -fieldGlyphOverhang))
        }
        .buttonStyle(.plain)
        .disabled(editTarget != nil)
        .accessibilityLabel("Ask for a picture")
    }

    /// A HARDWARE Return in the field (2.3), arriving as the field's submit:
    /// the slot on rows 2 to 5 and nothing else (S1.3), a new line with
    /// Shift (⌥ and ⌃ too), and ⌘↩ left to the hidden shortcut that has
    /// always been the iPad's Send. The submit names no modifier, so they
    /// are read off the keyboard itself (`HardwareReturn.held`).
    ///
    /// A submit takes the focus away; every outcome gives it back — the
    /// person is still typing, and a keyboard-only iPad has no other way
    /// back into the field.
    private func hardwareReturn() {
        // A Shift+Return the key command saw: a line, never a send.
        if ReturnKeyCommands.takeShiftReturn() {
            appendLine()
            inputFocused = true
            return
        }
        let held = HardwareReturn.held()
        switch ComposerRow.hardwareReturn(
            shift: held.shift, option: held.option, command: held.command, control: held.control,
            slotTakesReturn: slot.takesReturn && slot != .save(enabled: false)) {
        case .activateSlot:
            activateSlot()
        case .newLine:
            appendLine()
        case .nothing, .shortcut:
            break
        }
        inputFocused = true
    }

    /// A line break from Shift+Return (⌥↩, ⌃↩). At the END: SwiftUI's field
    /// publishes no caret before iOS 18 (see `insertAssistantMention`), and
    /// the end is where a line break is being typed in all but the rarest
    /// case. The person's own edit, so it lifts the slot's guard (S1.1).
    private func appendLine() {
        guard let extended = HardwareReturn.appendingLine(to: model.draft) else { return }
        model.draft = extended
        voice.otherAction()
    }

    /// The draft as the FIELD writes it: every character typed, deleted,
    /// pasted, dictated or autocorrected comes through this setter, and none
    /// of the composer's own writes do — the deferred clear after a Send, the
    /// draft a Save gives back, the clamp below. So only the person's own
    /// change lifts the slot's activation guard (S1.1: "ok" typed and sent at
    /// once is never slowed, while a double tap on Send still cannot open
    /// the microphone it turned into).
    ///
    /// Emoji as you type (#101) wrap it: `:)` typed at the end becomes 😊
    /// (EmojiTypingField), written through this same setter.
    private var typedDraft: Binding<String> {
        emojiTyping.binding(Binding(
            get: { model.draft },
            set: { newValue in
                guard newValue != model.draft else { return }
                model.draft = newValue
                voice.otherAction()
            }))
    }

    /// ⌘V from a hardware keyboard, for the pastes a text field will not
    /// take.
    ///
    /// Zero-sized and unlabelled: the DISCOVERABLE door is the Paste item
    /// in the attach menu, and this exists only so the gesture people
    /// already have in their fingers does the obvious thing on an iPad.
    ///
    /// It is written to be correct under BOTH possible orders of the
    /// responder chain, because which one UIKit picks is not something this
    /// side can assert. If the focused field claims ⌘V — which is what a
    /// standard edit action does against a key command declared further up
    /// the chain — this never runs and an ordinary text paste is untouched.
    /// If it runs instead, the rule answers `.type` for a clipboard of
    /// words and `pasteText` appends them, so a text paste is not swallowed
    /// either way.
    ///
    /// NOT `.disabled` during an edit or an upload any more, and that is a
    /// fix rather than a relaxation. Disabled, ⌘V of a picture mid-upload
    /// did nothing and said nothing — the one outcome a keyboard gesture
    /// must never have. The guard now lives in the rule, where it gates the
    /// ATTACHMENT branch only: `.busy` says so out loud, and words still
    /// land in the draft, which during an edit is precisely what was meant.
    private var pasteShortcut: some View {
        Button {
            pasteFromClipboard()
        } label: {
            // A real title, clipped to nothing: iPadOS reads the label when
            // it draws the ⌘-held shortcut list, and a blank row there
            // would be worse than no row.
            Text("Paste")
                .frame(width: 0, height: 0)
                .clipped()
                .opacity(0)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("v", modifiers: .command)
        .accessibilityHidden(true)
    }

    /// "Replying to X" above the field, with the way out. Its appearance
    /// changes the input bar's height, which the thread already watches
    /// (onChange(of: inputBarHeight)) and re-pins for — the same path a
    /// multi-line draft takes.
    @ViewBuilder
    private func replyBanner(_ quote: ReplyToDTO) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor)
                .frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(quoteAuthorName(quote.senderID))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                Text(quoteWord(quote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                // Animated, so the banner leaves the way it arrived; a
                // bare assignment plays no transition on the way out.
                withAnimation(.spring(duration: 0.25)) {
                    replyDraft = nil
                }
                replyStartedFromHistory = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    // Tap slack only, the poll's idiom: a negative inset,
                    // so the banner's height stays exactly what it is —
                    // it feeds the inputBarHeight re-pin.
                    .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// "Editing message" above the field, with the way out. Cancelling
    /// puts the draft back the way it was — the composer was borrowed for
    /// the edit, and giving it back unchanged is the least surprising
    /// thing it can do.
    @ViewBuilder
    private func editBanner() -> some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil")
                .font(.caption)
                .foregroundStyle(.tint)
            Text("Editing message")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
            Spacer(minLength: 0)
            Button {
                cancelEdit()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    // Tap slack only — see the reply banner.
                    .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel editing")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Borrow the composer to rewrite an existing message: prefill it with
    /// what is there now, so an edit starts from the text rather than from
    /// nothing.
    private func beginEdit(serverID: Int64?, body: String) {
        guard let serverID else { return }
        voice.otherAction()
        replyStartedFromHistory = !isPinnedToBottom
        withAnimation(.spring(duration: 0.25)) {
            replyDraft = nil
            editTarget = (messageID: serverID, original: model.draft)
        }
        model.draft = body
        inputFocused = true
    }

    private func cancelEdit() {
        let restored = editTarget?.original ?? ""
        withAnimation(.spring(duration: 0.25)) {
            editTarget = nil
        }
        model.draft = restored
        replyStartedFromHistory = false
    }

    private func quoteAuthorName(_ senderID: Int64) -> String {
        if senderID == currentUserID { return String(localized: "You") }
        return displayName(for: senderID) ?? String(localized: "Someone")
    }

    /// Scroll to a quoted message when this device actually holds it.
    ///
    /// Best-effort by design: the thread renders a bounded window and the
    /// quoted message may be thousands of rows back, so rather than paging
    /// the whole history to chase it, this widens the window once to cover
    /// what is cached and scrolls if the row is there. A quote that cannot
    /// be reached simply does nothing — the excerpt is already on screen,
    /// which is most of what the tap was asking for.
    private func jumpToMessage(_ serverID: Int64, proxy: ScrollViewProxy) {
        guard let index = messages.firstIndex(where: { $0.serverID == serverID }) else { return }
        let target = messages[index]

        // Widen with MARGIN, not to exactly the target: the top sentinel
        // triggers pagination when it appears, so parking the target one
        // row below it fires a history load whose own scroll restore
        // fights the jump.
        let needed = messages.count - index + Self.jumpMargin
        // The window is a SUFFIX and the rows are non-lazy, so reaching a
        // message thousands back would materialize everything after it in
        // one layout pass. Past the cap the jump simply does not happen —
        // the excerpt is already on screen, which is most of what the tap
        // was asking for. (Android gives up the same way, after
        // MAX_JUMP_PAGES.)
        guard needed <= Self.maxWindow else { return }
        if needed > visibleCount {
            visibleCount = min(needed, messages.count)
        }

        // Scrolling in the same turn as the window change silently
        // no-ops: the rows the widened window adds have not been laid out
        // yet, and scrollTo to an id that does not exist does nothing.
        // Twice, like the opening pin: once as layout lands, once after
        // it settles.
        Task { @MainActor in
            withAnimation { proxy.scrollTo(target.localID, anchor: .center) }
            highlight(target.localID)
            try? await Task.sleep(nanoseconds: 350_000_000)
            proxy.scrollTo(target.localID, anchor: .center)
        }
    }

    /// Tint the jumped-to bubble, then let it fade. The token guards the
    /// clear so a second jump before the first fades does not wipe the
    /// newer highlight.
    private func highlight(_ localID: String) {
        highlightedMessageID = localID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if highlightedMessageID == localID { highlightedMessageID = nil }
        }
    }

    /// Prime the composer to answer this message, and put the keyboard up:
    /// the user chose Reply because they intend to type.
    private func beginReply(serverID: Int64?, senderID: Int64, body: String) {
        guard let serverID else { return }
        // A released note keeps the reply it was released under: it leaves
        // now, before the composer is primed for another (S2.6).
        voice.otherAction()
        // Decided BEFORE the keyboard opens: afterwards the thread has
        // already moved and the answer would always be "pinned".
        replyStartedFromHistory = !isPinnedToBottom
        withAnimation(.spring(duration: 0.25)) {
            replyDraft = ReplyToDTO(
                messageID: serverID,
                senderID: senderID,
                // Cut exactly as the server will, so the banner and the
                // final bubble agree.
                excerpt: ReplyToSnapshot.excerpt(of: body))
        }
        inputFocused = true
    }

    // MARK: - Voice messages from the Send slot (#79, Phase 1)

    /// What the composer is, for the slot (S1.2). Recording only ever comes
    /// from the voice flow's own state, so the slot and the reducer cannot
    /// disagree about whether something records.
    private var slotInputs: ComposerSlot.Inputs {
        ComposerSlot.Inputs(
            recorderOpen: videoRecorder?.isOpen ?? false,
            recording: voice.state.recording,
            editing: editTarget != nil,
            draftBlank: model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            staged: !staged.isEmpty,
            assistantChat: isAssistantChat,
            canRecord: true,
            call: !calls.isIdle,
            busy: mediaState.blocksComposer,
            notSent: !notSentHere.isEmpty)
    }

    /// The trailing slot (S1.3).
    private var slot: ComposerSlot { ComposerSlot.of(slotInputs) }

    /// The dimmed row a recording would meet now — the same precedence as
    /// rows 7 to 9 — read without the chat's query, so the voice flow can
    /// ask it from a closure.
    private var slotBlocked: ComposerSlot.Dimmed? {
        ComposerSlot.Inputs(
            call: !calls.isIdle, busy: mediaState.blocksComposer, notSent: !notSentHere.isEmpty
        ).blocked
    }

    /// Family and direct chats record; the assistant's chat has no
    /// microphone and no Record Voice Message (S1.3 row 6, S1.5).
    private var offersVoiceMessages: Bool { !isAssistantChat }

    /// The recording row covers the controls and the field.
    private var voiceRowCoversControls: Bool { voice.isRecording }

    /// The row that takes the controls' place while a voice message records.
    @ViewBuilder
    private var voiceRow: some View {
        if voice.isHandsFree {
            VoiceRecordingRow(
                elapsed: voice.recorder.elapsed,
                litBars: AudioRecorder.litBars(peak: voice.recorder.peakLevel),
                peaks: voice.recorder.peaks,
                besideDraft: voice.isBesideDraft,
                warning: voice.showsThirtySecondsLeft,
                control: composerControl,
                onDelete: { voice.delete() },
                onStop: { voice.stop() },
                onMagicTap: { _ = voice.magicTap() })
                .transition(.opacity)
        }
    }

    /// Which row the input row shows — what its 150 ms cross-fade follows
    /// (S1.1 "Motion"; none under Reduce Motion).
    private var voiceRowKey: Int {
        voice.isHandsFree ? 1 : 0
    }

    /// The composer's cross-fade between the field and the voice rows.
    private var voiceRowAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: Double(RecordRules.slotCrossfadeMS) / 1000)
    }

    /// The slot itself (S1.3, S8.1).
    private var recordSendSlot: some View {
        RecordSendSlot(
            slot: slot,
            focusRequest: voice.slotFocusRequest,
            side: composerControl,
            glyph: sendGlyph,
            events: slotEvents,
            offersVideo: roundAvailable)
    }

    /// What the slot reports, as reducer events.
    private var slotEvents: RecordSendEvents {
        RecordSendEvents(
            activated: { activateSlot() },
            recordFromMenu: { recordVoiceMessage() },
            recordVideo: { openVideoRecorder() },
            stopAndListen: { voice.stop() },
            deleteRecording: { voice.delete() },
            magicTap: { voice.magicTap() },
            escape: { voice.escape() },
            // S1.1: a press that goes down inside the guard is ignored whole.
            // Typing since lifts the guard (VoiceComposer.otherAction), so a
            // Send of new words is never held back.
            pressIgnored: { voice.sendIsGuarded })
    }

    /// The slot activated: a tap (however long it was held) on any state;
    /// VoiceOver, Switch Control or Full Keyboard Access; ⌘↩ on rows 2 to 5.
    private func activateSlot() {
        switch slot {
        case .send:
            // A double tap on the Stop square must not send what it staged
            // (S1.1) — the one guard a text Send asks.
            guard !voice.sendIsGuarded else { return }
            send()
            voice.emptied()
        case .save(enabled: true):
            send()
            voice.emptied()
        case .sendVoice, .stopRecording, .microphone, .dimmed:
            voice.activate()
        case .save(enabled: false), .sendDisabled, .recorder:
            break
        }
    }

    // MARK: - Video messages (#79, Phase 3)

    /// S1.2's **round available**: the server sends `max_round_video_ms`,
    /// the device has a camera, this build records — in a family or a
    /// direct chat (S1.4, S1.5).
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

    /// The video button inside the empty field (S1.4).
    private var videoDoor: VideoDoor {
        guard videoRecorder != nil else { return .hidden }
        return VideoDoor.of(videoDoorInputs)
    }

    /// A 22-point glyph in a 44-point target at the field's trailing edge,
    /// centred on its line (S1.4) — the first line and the last are one
    /// line while it shows, since it leaves at the first character.
    private var videoDoorButton: some View {
        Button {
            // It appears beside the slot the moment a text Send empties the
            // field: a second tap that drifts left must not turn the camera
            // on (S1.1).
            let now = VoiceComposer.uptimeMS()
            guard now >= videoDoorShownAtMS + RecordRules.activationGuardMS else { return }
            openVideoRecorder()
        } label: {
            Image(systemName: "video.circle")
                .font(.system(size: 22))
                .foregroundStyle(videoDoor == .shown ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: fieldGlyph, height: composerControl)
                .contentShape(Rectangle().inset(by: -fieldGlyphOverhang))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: VideoDoor.label))
        .accessibilityValue(videoDoor.noticeKey == nil ? Text("") : Text(verbatim: slotBlocked?.notice ?? ""))
        .help(Text(verbatim: VideoDoor.tooltip))
    }

    /// The video button, the paperclip's Record Video Message, the
    /// microphone's menu and its accessibility action (S3.1). Rows 7 and 8
    /// say why instead (S1.4, S1.6); row 9 opens — that rule is voice's.
    private func openVideoRecorder() {
        guard let videoRecorder, roundAvailable, !videoRecorder.isOpen else { return }
        if let reason = slotBlocked, reason != .notSent {
            composerNotice = reason.notice
            noticeOpensSettings = false
            announce(reason.notice)
            return
        }
        guard editTarget == nil, !mediaState.blocksComposer else { return }
        // The keyboard is dismissed (S3.3).
        inputFocused = false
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
            dropReply: {
                withAnimation(.spring(duration: 0.25)) { replyDraft = nil }
                replyStartedFromHistory = false
            },
            startVoice: { voice.record(besideDraft: !slotInputs.isEmpty) },
            closed: {
                // Focus back where it came from — the field, with a keyboard.
                if GCKeyboard.coalesced != nil { inputFocused = true }
            }))
    }

    /// The recorder's Send: the Phase 2 path with `round: true` — or, over
    /// `max_round_video_bytes`, an ordinary video (S3.6). The words typed and
    /// the items staged stay in the composer: a video message travels alone.
    private func sendVideoMessage(_ prepared: MediaPrep.Prepared, replyTo: ReplyToDTO?, round: Bool) -> Bool {
        let queued = round
            ? coordinator.sendRoundVideo(prepared, replyTo: replyTo, in: chatID)
            : coordinator.sendMedia([prepared], caption: "", replyTo: replyTo, in: chatID)
        if queued == nil {
            composerNotice = String(localized: "Couldn't send that — try again.")
        }
        return queued != nil
    }

    /// Record Voice Message — the paperclip, the microphone's menu, ⌥⌘R.
    /// Beside words or staged items the slot becomes Stop (row 3).
    private func recordVoiceMessage() {
        voice.record(besideDraft: !slotInputs.isEmpty)
    }

    /// The hidden keyboard doors, all zero-sized and unlabelled except for
    /// the title iPadOS reads into its ⌘-held list.
    private var keyboardShortcuts: some View {
        ZStack {
            pasteShortcut
            // ⌥⌘R (S1.6, Decision 32): records, and pressed during a
            // recording stops it into review — a shortcut never sends. In the
            // ⌘ overlay as "Record Voice Message".
            Button {
                recordVoiceMessage()
            } label: {
                Text("Record Voice Message")
                    .frame(width: 0, height: 0)
                    .clipped()
                    .opacity(0)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(!offersVoiceMessages || (editTarget != nil && !voice.isRecording))
            .accessibilityHidden(true)
            // ⌘↩ is the slot on rows 2 to 5 only: it sends, saves, sends the
            // voice message or stops it — never a microphone, so Return in an
            // empty field never records (S1.3).
            Button {
                activateSlot()
            } label: {
                Text(verbatim: slot.label ?? "")
                    .frame(width: 0, height: 0)
                    .clipped()
                    .opacity(0)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!slot.takesReturn || slot == .save(enabled: false))
            .accessibilityHidden(true)
            // Esc stops a recording into review (S2.4) — and is nobody's
            // business here otherwise.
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
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityHidden(true)
            }
        }
    }

    /// What the voice flow has to say above the field.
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

    private func voiceLineView(_ line: VoiceLine) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: line == .silence ? "mic.slash" : "info.circle")
                .font(.caption)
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
            .font(.caption)
            .foregroundStyle(line == .silence ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if case .hint = line {
                Button { voiceHint = nil } label: {
                    Text("Dismiss").minimumTapTarget()
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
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

    /// The haptics, "Delete this recording?" and the coach mark's two rules.
    private var voiceSurfaces: VoiceSurfaces {
        VoiceSurfaces(voice: voice)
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
            composerNotice = reason.notice
            noticeOpensSettings = false
            announce(reason.notice)
        }
        hooks.denied = { showMicrophoneDenied() }
        hooks.hint = { hint in showVoiceHint(hint) }
        hooks.startFailed = { failure in
            if failure == .microphoneDenied {
                showMicrophoneDenied()
            } else {
                mediaState = .failed(AudioRecorder.message(for: failure))
            }
        }
        hooks.stoppedUnexpectedly = {
            composerNotice = String(localized: "The recording stopped unexpectedly.")
            noticeOpensSettings = false
        }
        hooks.startedHandsFree = { inputFocused = false }
        hooks.returnFocus = {
            // Keyboard focus back to the field, so a second Return cannot
            // open the microphone again (S2.4). Only with a keyboard: on a
            // touch screen it would raise the on-screen one for nothing.
            if GCKeyboard.coalesced != nil { inputFocused = true }
        }
        voice.hooks = hooks
    }

    /// The reply goes with a voice message that leaves (S2.5).
    private func takeReplyForVoice() -> ReplyToDTO? {
        let reply = replyDraft
        if reply != nil {
            withAnimation(.spring(duration: 0.25)) { replyDraft = nil }
        }
        replyStartedFromHistory = false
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
        if coordinator.sendMedia([prepared], caption: "", replyTo: replyTo, mentions: nil, in: chatID) != nil {
            return true
        }
        if replyDraft == nil, let replyTo { replyDraft = replyTo }
        stageRecording(recording, notice: String(localized: "Couldn't send that — try again."))
        return false
    }

    /// "Family needs permission to use your microphone. Turn it on in
    /// Settings." with [Open Settings] (S2.2).
    private func showMicrophoneDenied() {
        composerNotice = AudioRecorder.message(for: .microphoneDenied)
        noticeOpensSettings = true
    }

    /// Put a finished recording into review — the staged chip.
    ///
    /// The recorder's own `fc-voice-*` file is deleted once its upload copy
    /// is staged (#79): it used to stay in tmp for good after every voice
    /// note. And nothing recorded is lost on the way: a composer that went
    /// away while the note was being staged, or a copy the disk would not
    /// take, keeps the recording as "not sent" instead (S2.8).
    private func stageRecording(_ recording: AudioRecorder.Recording, notice: String? = nil) {
        let url = recording.url
        prepare {
            do {
                // A voice note: recorded to the profile already, so the
                // audio rules for picked files do not apply to it.
                var prepared = try await MediaPrep.prepareAudio(
                    from: url, limit: MediaPrep.sizeLimit, isVoiceNote: true)
                prepared.waveform = recording.waveform
                guard !Task.isCancelled else {
                    // The chat was left while the copy was being made: a
                    // note in review whose chat was left is not sent (S2.8).
                    MediaPrep.discard(prepared)
                    keepParked(recording, replyTo: nil, caption: nil)
                    return
                }
                guard StagedAttachment.canAdd(to: staged.count) else {
                    // Ten items already wait for Send. The note cannot join
                    // them, and a recording refused at the cap would be a
                    // recording lost: it waits on its own instead.
                    MediaPrep.discard(prepared)
                    keepParked(recording, replyTo: replyDraft, caption: nil)
                    composerNotice = String(
                        localized: "You can attach up to \(StagedAttachment.maxPerMessage) items.")
                    return
                }
                try? FileManager.default.removeItem(at: url)
                stageIfWanted(prepared, voiceNote: true)
                if let notice { composerNotice = notice }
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

    /// The chat is being left: a running recording becomes "not sent" (S4),
    /// and every voice note still in review becomes "not sent" too (S2.8). The
    /// first note in review takes the words in the field along as its
    /// caption and leaves the field empty; each carries the reply the
    /// composer was primed with.
    ///
    /// Not after a sign-out or a leave (`LeavingChatDoor`) — but a call
    /// going is no reason to keep them: this runs only when the chat really
    /// goes, and a call placed from outside the app leaves idle in the very
    /// turn that opens another chat.
    private func parkOnLeaving() {
        voice.interrupt()
        guard LeavingChatDoor.parksReviewNotes(
            signedIn: session.phase == .active, callInProgress: !calls.isIdle) else { return }
        let notes = staged.filter(\.isVoiceNote)
        guard !notes.isEmpty else { return }
        // The composer's own words — not the message being rewritten, which
        // an edit borrows the field for and gives back on its way out.
        let caption = editTarget?.original ?? model.draft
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
        if captionTaken, editTarget == nil { model.draft = "" }
    }

    /// Keep a recording in the store, or — when nobody is signed in any more
    /// or the disk will not take it — delete it, saying so in the second case.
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
            composerNotice = String(localized: "The recording stopped unexpectedly.")
        }
    }

    /// The "not sent" row's Send: THAT note, with ITS reply and caption, and
    /// nothing else — never the composer's draft or its staged items (S2.8).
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
            composerNotice = AssistantConsent.unnamedProcessorNotice
            return
        case .send:
            break
        }
        guard let prepared = ParkedRecordings.shared.prepared(for: entry),
              coordinator.sendMedia(
                  [prepared], caption: caption, replyTo: entry.replyTo,
                  mentions: resolvedMentions(in: caption), in: chatID) != nil
        else {
            mediaState = .failed(String(localized: "Couldn't send that — try again."))
            return
        }
        // Queued: the outbox holds a copy now, and its row was written
        // before the first byte (docs/protocol.md, "Sending on an unreliable
        // network").
        withAnimation(.spring(duration: 0.25)) {
            ParkedRecordings.shared.remove(entry)
        }
        announce(String(localized: "Voice message sent"))
    }

    /// The "not sent" row's ✕, once the row has asked where it must.
    private func deleteParked(_ entry: ParkedRecordings.Entry) {
        withAnimation(.spring(duration: 0.25)) {
            ParkedRecordings.shared.remove(entry)
        }
        announce(String(localized: "Recording deleted"))
    }

    /// A state change said out loud, politely (S6).
    private func announce(_ sentence: String) {
        AccessibilityNotification.Announcement(sentence).post()
    }

    /// The guard every attachment door carries: the composer is borrowed
    /// for an edit, or already busy with a file. Named once so the attach
    /// menu, the ⌘V door and the rule's `busy` branch cannot drift apart.
    private var composerIsBusy: Bool {
        mediaState.blocksComposer || editTarget != nil
    }

    /// Whether Send has anything to do: words, or something staged, or both.
    private var canSend: Bool {
        if !staged.isEmpty { return true }
        return !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The staged attachments sitting above the field, each with its own
    /// way out — the familiar chip for one, a scrolling row for several.
    @ViewBuilder
    private var stagedRow: some View {
        StagedAttachmentRow(items: staged) { item in
            // Taken off by the person: the guard lifts, and a recording is
            // "Recording deleted" (S1.1, S6 — VoiceComposer.tookOff).
            voice.tookOff(voiceNote: item.isVoiceNote) {
                withAnimation(.spring(duration: 0.25)) { discardStaged(item) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The one line this composer uses to say what it is doing or what
    /// went wrong.
    ///
    /// A paste-time notice takes precedence over the media state and does
    /// not replace it: "you can't attach that while this is uploading" is
    /// said WHILE the upload is running, and dismissing it has to leave the
    /// upload exactly where it was. Every failure here has a way out — an
    /// error nothing clears sits in the composer for the rest of the
    /// conversation.
    private var mediaStrip: some View {
        HStack(spacing: 8) {
            if let composerNotice {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.red)
                Text(composerNotice)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                switch mediaState {
                case .preparing:
                    ProgressView()
                        .controlSize(.small)
                    Text("Preparing…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .uploading(let progress):
                    ProgressView()
                        .controlSize(.small)
                    Text(progress ?? String(localized: "Sending…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .working(let label):
                    ProgressView()
                        .controlSize(.small)
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .failed(let reason):
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.red)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                case .done(let message):
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.green)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .idle:
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
            if composerNotice != nil {
                // The microphone's denial points at the one place it can be
                // turned back on (S2.2).
                if noticeOpensSettings,
                   composerNotice == AudioRecorder.message(for: .microphoneDenied)
                    || composerNotice == AttachmentExport.Outcome.photosDenied.message,
                   let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button {
                        UIApplication.shared.open(settings)
                    } label: {
                        Text("Open Settings").minimumTapTarget()
                    }
                    .font(.caption)
                }
                Button {
                    composerNotice = nil
                    noticeOpensSettings = false
                } label: {
                    Text("Dismiss").minimumTapTarget()
                }
                .font(.caption)
            } else if case .failed = mediaState {
                Button { mediaState = .idle } label: {
                    Text("Dismiss").minimumTapTarget()
                }
                .font(.caption)
            } else if mediaState == .preparing, !preparations.isEmpty {
                // The way out of a transcode: a long clip picked by mistake
                // should not have to be encoded to the end to be got rid of.
                // (Not on a location fix, which says "Preparing…" too and
                // has its own timeout — there is no preparation to stop.)
                Button { cancelPreparations() } label: {
                    Text("Cancel").minimumTapTarget()
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    /// The three things attachments hang off the thread: the photo
    /// picker's result, the document picker, and the two ways an
    /// attachment opens (Quick Look for a file, the viewer for media).
    private var attachmentSurfaces: some ViewModifier {
        AttachmentSurfaces(
            pickedMedia: $pickedMedia,
            showFilePicker: $showFilePicker,
            previewedFile: $previewedFile,
            viewingAlbum: $viewingAlbum,
            viewingSticker: $viewingSticker,
            showCamera: $showCamera,
            onPickedMedia: stagePickedMedia,
            onPickedFiles: stagePickedFiles,
            onCapturedPhoto: stageCapturedPhoto,
            onCapturedVideo: stageCapturedVideo,
            onImportFailed: { mediaState = .failed(String(localized: "Couldn't read that file.")) })
    }

    /// Save one of a message's attachments from its menu (#138; a
    /// recording's "Save to Files" since #79): downloaded if it has to be,
    /// under its saved name, then put in Photos or handed to the system's
    /// own export picker as a copy. The strip says how it went.
    func save(_ attachment: AttachmentDTO, to destination: AttachmentSaving.Destination, of message: MessageEntity) {
        let name = AttachmentSaving.fileName(
            for: attachment, in: message.attachmentList, sentAt: message.createdAt)
        Task {
            mediaState = .working(
                destination == .photos ? String(localized: "Saving…") : String(localized: "Preparing…"))
            guard let url = await coordinator.localFileURL(for: attachment, named: name) else {
                report(.notDownloaded)
                return
            }
            switch destination {
            case .photos:
                report(await AttachmentExport.saveToPhotos(fileAt: url, attachment: attachment))
            case .files:
                mediaState = .idle
                exportFile = ExportFile(url: url)
            }
        }
    }

    /// How a save went, in the strip: a success for a moment, a failure
    /// until dismissed, and a refused Photos with the way to Settings.
    private func report(_ outcome: AttachmentExport.Outcome) {
        switch outcome {
        case .savedToPhotos, .savedToFiles:
            confirm(outcome.message)
        case .photosDenied:
            mediaState = .idle
            composerNotice = outcome.message
            noticeOpensSettings = true
        case .notDownloaded, .failed:
            mediaState = .failed(outcome.message)
        }
    }

    /// Show a finished save, then clear it — unless something else has
    /// taken the strip in the meantime.
    private func confirm(_ message: String) {
        let shown = MediaSendState.done(message)
        mediaState = shown
        Task {
            try? await Task.sleep(for: .seconds(3))
            if mediaState == shown { mediaState = .idle }
        }
    }

    /// What the menu offers for a recording's text: the section's own door,
    /// asked for this message (#79).
    private func recordingTranscriptRow(
        for attachment: AttachmentDTO, message: MessageEntity
    ) -> TranscriptStore.MenuRow? {
        let subject = TranscriptSubject(
            chatID: message.chatID, messageID: message.serverID, senderID: message.senderID)
        let door = TranscriptSection.door(
            attachment: attachment, subject: subject, session: session, coordinator: coordinator)
        return attachmentStore.transcripts.menuRow(for: attachment.id, door: door)
    }

    /// Share an attachment as a FILE, downloading it first if this device
    /// does not have the bytes yet.
    ///
    /// A URL rather than a UIImage: it is what lets the sheet offer Save
    /// to Files, AirDrop and every document app, and it keeps the original
    /// bytes rather than re-encoding them on the way out.
    func shareAttachment(_ attachment: AttachmentDTO, caption: String) {
        Task {
            mediaState = .working(String(localized: "Preparing…"))
            guard let url = await coordinator.localFileURL(for: attachment) else {
                mediaState = .failed(String(localized: "Couldn't download that to share."))
                return
            }
            mediaState = .idle
            var items: [Any] = [url]
            if !caption.isEmpty { items.append(caption) }
            sharePayload = SharePayload(items: items)
        }
    }

    /// What the composer was holding when a media send started.
    ///
    /// Read and CLEARED up front, exactly as a text send does. Reading the
    /// draft after the upload instead meant anything typed while it ran was
    /// wiped when the photo posted, and a primed reply was dropped on the
    /// floor with its banner left armed — so the next ordinary message
    /// silently became the reply.
    private struct ComposerHandoff {
        let caption: String
        let replyTo: ReplyToDTO?
    }

    private func takeComposer() -> ComposerHandoff {
        let handoff = ComposerHandoff(caption: model.draft, replyTo: replyDraft)
        model.draft = ""
        replyDraft = nil
        replyStartedFromHistory = false
        return handoff
    }

    /// Put it back when the send never happened, so nothing is lost.
    private func restore(_ handoff: ComposerHandoff) {
        if model.draft.isEmpty { model.draft = handoff.caption }
        if replyDraft == nil { replyDraft = handoff.replyTo }
    }

    /// EVERY paste door on this screen, and the only one.
    ///
    /// The attach menu's Paste item and the hardware ⌘V both end up here,
    /// and neither repeats a word of the policy: `ClipboardAttachment.door`
    /// reads the free probes, applies the one rule, and names the single
    /// thing to do. A door that decided for itself is what produced the two
    /// behaviours this replaces — a menu item that said "There's nothing to
    /// paste." to a clipboard of words, and a ⌘V that went silent whenever
    /// the composer was busy.
    ///
    /// The payload is read exactly once, after the answer, by whichever of
    /// `prepare` or `pendingText` the answer names — which is what keeps
    /// iOS's "Allow Paste?" alert down to one, at the moment somebody
    /// actually asked for a paste.
    private func pasteFromClipboard() {
        // A paste is "any other action": a released note goes first (S2.6).
        voice.otherAction()
        switch ClipboardAttachment.door(composerIsBusy: composerIsBusy) {
        case .attach:
            pasteAttachment()
        case .type:
            pasteText()
        case .busy:
            // Which busy it is, because the two have different ways out.
            composerNotice = editTarget != nil
                ? String(localized: "Finish editing before attaching something.")
                : String(localized: "Wait until the current attachment is done.")
        case .nothing:
            composerNotice = String(localized: "There's nothing to paste.")
        }
    }

    /// The clipboard's words, into the draft.
    ///
    /// Appended rather than inserted at the caret, for the reason
    /// `insertAssistantMention` has: SwiftUI's TextField publishes no
    /// selection before iOS 18, the deployment target is 17, and appending
    /// is what this composer already does everywhere else.
    ///
    /// The ceiling is the protocol's (docs/protocol.md, "Limits": 4000
    /// characters). Refusing here is the whole difference between a
    /// sentence saying why and a Send that comes back `message_too_long`
    /// long after the clipboard has moved on.
    private func pasteText() {
        guard let text = ClipboardAttachment.pendingText, !text.isEmpty else {
            composerNotice = String(localized: "There's nothing to paste.")
            return
        }
        switch ComposerText.appending(text, to: model.draft) {
        case .appended(let draft):
            model.draft = draft
            composerNotice = nil
        case .truncated(let draft):
            model.draft = draft
            composerNotice = String(
                localized: "A message can be at most \(ComposerText.bodyLimit) characters. The rest wasn't pasted.")
        case .full:
            composerNotice = String(
                localized: "The message is already at the \(ComposerText.bodyLimit)-character limit.")
        }
        inputFocused = true
    }

    /// Attach whatever is on the clipboard.
    ///
    /// Reached only once the rule has said `.attachment`: `prepare` takes
    /// the best representation it can find, which on a clipboard holding
    /// both words and a picture is the picture — so leaving it to arbitrate
    /// would quietly contradict the rule.
    ///
    /// Through `stage`, like every other door: one attachment per message,
    /// nothing is sent until Send is pressed, and the caption can be
    /// written while looking at the chip.
    private func pasteAttachment() {
        composerNotice = nil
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

    /// Stage picked documents, in the order picked. Nothing is re-encoded
    /// — a file goes as it is. Sequential on purpose: preparing is a copy
    /// (an iCloud download, possibly), and ten at once would stampede.
    private func stagePickedFiles(_ urls: [URL]) {
        prepare {
            // Said when the batch is over, where the next item's `stage`
            // cannot clear it (#252).
            var failures = BatchFailures()
            for (index, url) in urls.enumerated() {
                guard !Task.isCancelled else { break }
                do {
                    stageIfWanted(
                        // An animated picture becomes an animation (#96);
                        // anything else goes as the file it is.
                        try await MediaPrep.preparePickedFile(
                            from: url, limit: MediaPrep.sizeLimit, animates: !isAssistantChat),
                        moreToCome: index < urls.count - 1)
                } catch MediaPrep.PrepError.tooLargeAfterCompression {
                    // A document cannot be compressed the way a video can,
                    // so the advice is different: there is nothing to try.
                    failures.add(String(localized: "That file is over the 100 MB limit."))
                } catch {
                    failures.add(String(localized: "Couldn't read that file."))
                }
            }
            if let failure = failures.message { preparationFailed(failure) }
        }
    }

    /// A still from the camera. It arrives as encoded bytes rather than a
    /// file — the one source that has no URL — so it goes straight into the
    /// same photo path a library pick uses.
    private func stageCapturedPhoto(_ data: Data) {
        prepare {
            do {
                stageIfWanted(try await MediaPrep.preparePhoto(from: data, limit: MediaPrep.sizeLimit))
            } catch MediaPrep.PrepError.tooLargeAfterCompression {
                // A photo is not a clip, so the video's advice does not fit
                // it (#252); the ceiling's own sentence, as other doors say.
                preparationFailed(String(localized: "That file is over the 100 MB limit."))
            } catch {
                preparationFailed(String(localized: "Couldn't prepare that item."))
            }
        }
    }

    /// A clip from the camera: a real file in tmp, same as a library video.
    private func stageCapturedVideo(_ url: URL) {
        prepare {
            do {
                let prepared = try await MediaPrep.prepareVideo(from: url, limit: MediaPrep.sizeLimit)
                // prepareVideo hands back the source itself when the clip
                // goes as it is (within the profile, or after a transcode
                // that failed or did not help — rules A, C and D); only
                // delete the capture when it made a new file.
                if prepared.fileURL != url {
                    try? FileManager.default.removeItem(at: url)
                }
                stageIfWanted(prepared)
            } catch MediaPrep.PrepError.tooLargeAfterCompression {
                preparationFailed(String(localized: "Still too large after compressing — try a shorter clip."))
                try? FileManager.default.removeItem(at: url)
            } catch {
                // A cancel lands here too, and the capture goes with it.
                preparationFailed(String(localized: "Couldn't prepare that item."))
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Run one door's preparation: "Preparing…" in the strip, a handle in
    /// `preparations` for as long as it runs, and — on the phone — the few
    /// seconds a departing app is given, so that a clip picked just before
    /// switching apps is not abandoned half-encoded (`UploadLifeline`; past
    /// that allowance the app is suspended, the encoder's session does not
    /// survive it, and rule C sends the original when the app comes back).
    private func prepare(_ work: @escaping @MainActor () async -> Void) {
        mediaState = .preparing
        let id = UUID()
        preparations[id] = Task {
            await UploadLifeline.withLifeline(name: "FamilyConnect.prepare") {
                await work()
            }
            preparations[id] = nil
            // A batch that ended on a cancelled or skipped item, with
            // nothing else still running, has nothing left to say.
            if preparations.isEmpty, mediaState == .preparing { mediaState = .idle }
        }
    }

    /// Stop everything being prepared. Each door's own `catch` cleans up
    /// the file it was working on; `stageIfWanted` and `preparationFailed`
    /// are what keep a cancelled one from staging or complaining.
    private func cancelPreparations() {
        // With nothing being prepared, "Preparing…" is somebody else's — a
        // location fix — and not this function's to clear.
        guard !preparations.isEmpty else { return }
        for task in preparations.values { task.cancel() }
        preparations = [:]
        if mediaState == .preparing { mediaState = .idle }
    }

    /// `stage`, from inside a preparation — unless that preparation was
    /// cancelled while the item was being made, in which case the item is
    /// thrown away instead: a cancel can land after the last `await`
    /// returned, where nothing throws.
    ///
    /// `moreToCome` keeps "Preparing…" (and its Cancel) up between the
    /// items of a batch. `stage` clears the strip, which was right when the
    /// next item took no time; with a transcode per clip it left the second
    /// of three videos encoding behind a composer that said nothing.
    private func stageIfWanted(_ prepared: MediaPrep.Prepared, moreToCome: Bool = false, voiceNote: Bool = false) {
        guard !Task.isCancelled else {
            MediaPrep.discard(prepared)
            return
        }
        stage(prepared, voiceNote: voiceNote)
        if moreToCome, mediaState == .idle { mediaState = .preparing }
    }

    /// Say what went wrong with a preparation — unless it was cancelled,
    /// which is not something going wrong.
    private func preparationFailed(_ message: String) {
        guard !Task.isCancelled else { return }
        mediaState = .failed(message)
    }

    /// Hold prepared media in the composer, APPENDING behind whatever is
    /// already staged — a message carries up to ten attachments, in the
    /// order staged. At the cap the pick is refused with a notice (the
    /// house style for something the composer could not do) and the
    /// prepared file cleaned up, because nothing else owns it now.
    private func stage(_ prepared: MediaPrep.Prepared, voiceNote: Bool = false) {
        guard StagedAttachment.canAdd(to: staged.count) else {
            MediaPrep.discard(prepared)
            mediaState = .idle
            composerNotice = String(
                localized: "You can attach up to \(StagedAttachment.maxPerMessage) items.")
            return
        }
        mediaState = .idle
        composerNotice = nil
        withAnimation(.spring(duration: 0.25)) {
            staged.append(StagedAttachment(prepared: prepared, isVoiceNote: voiceNote))
        }
        inputFocused = true
    }

    /// Commit the staged set with whatever the composer holds.
    ///
    /// The composer is taken atomically FIRST — caption, quote and the
    /// staged files together — so nothing typed during the upload is
    /// swallowed into the caption and a primed reply cannot leak onto the
    /// next message. Everything goes back if the send never lands.
    /// Hand a staged set to the outbox and get the composer back.
    ///
    /// Nothing is awaited and nothing can be lost here any more: the
    /// coordinator writes the message row and the item rows — and moves the
    /// files somewhere the system will not reclaim — before the first byte
    /// goes out, so the send belongs to the store from this instant. A
    /// failure is a red bubble with tap-to-retry, exactly like a text
    /// message, rather than a set this view has to catch and hold.
    private func sendStaged(_ items: [StagedAttachment], caption: String) {
        let handoff = takeComposer()
        withAnimation(.spring(duration: 0.25)) { staged = [] }
        if coordinator.sendMedia(
            items.map(\.prepared),
            caption: handoff.caption,
            replyTo: handoff.replyTo,
            mentions: resolvedMentions(in: handoff.caption),
            in: chatID) == nil
        {
            // Only when not one item could be staged — a full disk, or a
            // file that vanished between picking and sending.
            restore(handoff)
            mediaState = .failed(String(localized: "Couldn't send that — try again."))
        } else {
            mediaState = .idle
        }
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

    /// Throw away the whole staged set.
    private func discardStaged() {
        for item in staged {
            MediaPrep.discard(item.prepared)
        }
        staged = []
    }

    /// Fetch a file's bytes and hand them to Quick Look, which previews
    /// what it can and offers Share for everything else.
    private func openFile(_ attachment: AttachmentDTO) {
        Task {
            guard let url = await coordinator.localFileURL(for: attachment) else {
                mediaState = .failed(String(localized: "Couldn't download that file."))
                return
            }
            previewedFile = url
        }
    }

    /// Prepare and stage the picked photos and videos, in picked order.
    ///
    /// Preparation happens off the main actor: re-encoding a video is
    /// seconds of work, and the thread has to keep scrolling while it
    /// runs. Sequential rather than concurrent — several 4K clips
    /// re-encoding at once is how a phone falls over.
    private func stagePickedMedia(_ items: [PhotosPickerItem]) {
        prepare {
            defer { pickedMedia = [] }
            let limit = MediaPrep.sizeLimit
            // Said when the batch is over, where the next item's `stage`
            // cannot clear it (#252).
            var failures = BatchFailures()
            for (index, item) in items.enumerated() {
                guard !Task.isCancelled else { break }
                // What the item is, which transfer to ask for and who
                // deletes the movie copy are `PickedMediaPrep`'s — the Mac's
                // "Photo or Video" runs the same code (#78).
                let prepared: MediaPrep.Prepared
                do {
                    // The assistant is shown a photo: there, a GIF is its still.
                    // Everywhere else an animated picture becomes an
                    // animation (#96).
                    prepared = try await PickedMediaPrep.prepare(
                        item, limit: limit, keepsAnimated: !isAssistantChat,
                        animates: !isAssistantChat)
                } catch PickedMediaPrep.Failure.unreadableVideo {
                    failures.add(String(localized: "Couldn't read that video."))
                    continue
                } catch PickedMediaPrep.Failure.unreadableItem {
                    failures.add(String(localized: "Couldn't read that item."))
                    continue
                } catch MediaPrep.PrepError.tooLargeAfterCompression {
                    // The one case the user has to act on: compression was not
                    // enough, so say what would help rather than just refusing.
                    failures.add(String(localized: "Still too large after compressing — try a shorter clip."))
                    continue
                } catch {
                    failures.add(String(localized: "Couldn't prepare that item."))
                    continue
                }

                stageIfWanted(prepared, moreToCome: index < items.count - 1)
            }
            if let failure = failures.message { preparationFailed(failure) }
        }
    }

    private var typingLine: String? {
        let ids = coordinator.typingUserIDs(in: chatID)
        guard !ids.isEmpty else { return nil }
        let names = ids.map { displayName(for: $0) ?? String(localized: "Someone") }
        switch names.count {
        case 1: return String(localized: "\(names[0]) is typing…")
        default: return String(localized: "\(names.joined(separator: ", ")) are typing…")
        }
    }

    // MARK: - Floating reaction picker

    /// The Tapback-style layer over the thread: empty until a bubble is
    /// long-pressed, then a dimmed scrim (tap = dismiss) plus one
    /// floating menu over the pressed bubble — the reaction capsule for
    /// messages the server knows, Retry/Delete for failed ones (no
    /// server id, so the two gates never show together).
    @ViewBuilder
    private func reactionPickerOverlay(anchors: [String: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let localID = reactionPickerID,
                   let message = messages.first(where: { $0.localID == localID }),
                   let anchor = anchors[localID] {
                    MenuScrim(anchor: anchor) { dismissReactionPicker() }
                        .transition(.opacity)

                    let rect = proxy[anchor]
                    let maxWidth = FloatingMenuLayout.panelMaxWidth(in: proxy)
                    if message.state == .failed {
                        let maxHeight = FloatingMenuLayout.panelMaxHeight(in: proxy)
                        FloatingMenuLayout.place(
                            size: FailedMessageMenu.size(
                                typeSize: typeSize, maxWidth: maxWidth, maxHeight: maxHeight),
                            over: rect, in: proxy
                        ) {
                            FailedMessageMenu(
                                onRetry: {
                                    coordinator.retry(localID: localID)
                                    dismissReactionPicker()
                                },
                                onDelete: {
                                    coordinator.deleteLocalMessage(localID: localID)
                                    dismissReactionPicker()
                                },
                                maxWidth: maxWidth,
                                maxHeight: maxHeight)
                        }
                    } else if message.serverID != nil {
                        // Reacting needs a server message id to PUT against.
                        let mine = message.reactionList.first { $0.userID == currentUserID }?.emoji
                        // The reader's habits join the quick set (#135).
                        // Read here, as the capsule opens: it is drawn only
                        // while one bubble is pressed.
                        let extras = ReactionRecents.Account.current
                            .map { ReactionUsage().quickExtras(for: $0) } ?? []
                        let emojis = MessagePresentation.capsuleEmojis(mine: mine, extras: extras)
                        // Up to eleven emoji no longer fit a phone, so the
                        // capsule is as wide as the screen allows and
                        // scrolls inside that (see ReactionCapsule).
                        let capsuleWidth = proxy.size.width - FloatingMenuLayout.margin * 2
                        let capsuleSize = ReactionCapsule.size(
                            emojiCount: emojis.count, maxWidth: capsuleWidth)
                        FloatingMenuLayout.place(size: capsuleSize, over: rect, in: proxy) {
                            ReactionCapsule(
                                emojis: emojis,
                                selected: mine,
                                maxWidth: capsuleWidth,
                                onPick: { emoji in
                                    toggleReaction(localID: localID, emoji: emoji, countsUse: true)
                                    dismissReactionPicker()
                                },
                                onMore: {
                                    dismissReactionPicker()
                                    if let account = ReactionRecents.Account.current {
                                        fullPickerDetent = .medium
                                        fullPickerTarget = ReactionTarget(localID: localID, account: account)
                                    }
                                })
                        }
                        // The actions go UNDER the bubble, so the capsule
                        // above it stays where the thumb already expects
                        // it — and under the capsule when that had to
                        // flip down too, so the two never overlap.
                        let canReply = message.serverID != nil
                        // In a chain: a reply, or a root somebody answered.
                        let canViewThread = message.serverID != nil
                            && (message.threadRootID != nil || message.replyCount > 0)
                        // Never on a sticker or a video message — see
                        // `offersEdit`.
                        let canEdit = MessagePresentation.offersEdit(
                            MessageSnapshot(message), currentUserID: currentUserID)
                        // A video message plays in place on a tap; its
                        // menu is where the viewer is (#79, S5.4).
                        let isRound = MessagePresentation.isRoundVideo(MessageSnapshot(message))
                        let attachment = message.attachmentSnapshot
                        // A photo sent without a caption has nothing to copy.
                        let canCopy = !message.body.isEmpty
                        // Somebody else's message, from a real member.
                        // NEVER the assistant: its reserved account is
                        // deliberately absent from the roster, so blocking
                        // it would name a non-member and the server would
                        // refuse — a VISIBLE refusal in a feature whose
                        // whole design is that refusals look innocent.
                        let isOther = message.senderID != currentUserID
                        let isAssistantSender = isAssistantChat
                            || message.senderID == AppSettings.assistantUserID
                        let canReportMember = SafetyRules.canReportMember(
                            senderID: message.senderID, currentUserID: currentUserID,
                            isAssistant: isAssistantSender, hasServerID: message.serverID != nil)
                        // THE ASSISTANT'S OWN PATH (docs/protocol.md,
                        // "Reporting the assistant"): a reply may be
                        // reported, to the people who run the server rather
                        // than to the family owner. There is still nothing to
                        // BLOCK — the assistant is not a member — so the
                        // Safety page holds one row for it.
                        let canReportAssistant = SafetyRules.canReportAssistant(
                            senderID: message.senderID, currentUserID: currentUserID,
                            isAssistant: isAssistantSender, hasServerID: message.serverID != nil)
                        // ONE value for the size call and the menu, as the
                        // note below insists: a row counted here and drawn
                        // there places the panel for the wrong height.
                        let canReport = canReportMember || canReportAssistant
                        let blockState: MessageContextMenu.BlockState? =
                            (isOther && !isAssistantSender)
                            ? (coordinator.blockedUserIDs.contains(message.senderID)
                                ? .blocked : .notBlocked)
                            : nil
                        // The SAME two values feed the size call and the
                        // initializer below. Out of step, the overlay
                        // places one menu and draws another.
                        // A recording's menu (#79): Show text, Playback
                        // speed on a voice message, Save to Files — and no
                        // Copy, Edit or Share.
                        let snapshot = MessageSnapshot(message)
                        let isRecording = MessagePresentation.isRecordingMessage(snapshot)
                        let isVoice = MessagePresentation.isVoiceMessage(snapshot)
                        let transcriptRow: TranscriptStore.MenuRow? = isRecording
                            ? attachment.flatMap { recordingTranscriptRow(for: $0, message: message) }
                            : nil
                        // "Add to Family Facts" (#166): the message's words,
                        // for somebody who may add a fact in this family.
                        let canAddFact = FamilyFacts.offers(
                            snapshot,
                            myID: currentUserID,
                            serverFacts: AppSettings.assistantFacts,
                            isOwner: session.isOwner,
                            editors: session.family?.aiFactsEditors ?? "owner")
                        // Saving (#138): every attachment with a file, to
                        // Photos where Photos takes it. A recording keeps
                        // its one Save to Files (#79).
                        let attachments = message.attachmentList
                        let photoChoices = isRecording
                            ? [] : AttachmentSaving.choices(attachments, to: .photos)
                        let fileChoices = AttachmentSaving.choices(attachments, to: .files)
                        // Nothing to share: no words and nothing with a
                        // file — a location on its own.
                        let canShare = !message.body.isEmpty
                            || AttachmentSaving.shareTarget(attachments) != nil
                        let menuMaxHeight = FloatingMenuLayout.menuMaxHeight(
                            capsule: capsuleSize, over: rect, in: proxy)
                        let menuSize = MessageContextMenu.size(
                            canReply: canReply,
                            canViewThread: canViewThread,
                            canOpenFullScreen: isRound,
                            canEdit: canEdit,
                            canCopy: canCopy,
                            canReport: canReport,
                            reportsAssistant: canReportAssistant,
                            blockState: blockState,
                            page: menuPage,
                            isRecording: isRecording,
                            transcriptRow: transcriptRow,
                            offersSpeed: isVoice,
                            canAddFact: canAddFact,
                            canShare: canShare,
                            photoTargets: photoChoices.count,
                            fileTargets: fileChoices.count,
                            typeSize: typeSize,
                            maxWidth: maxWidth,
                            maxHeight: menuMaxHeight)
                        FloatingMenuLayout.place(
                            size: menuSize,
                            over: rect,
                            in: proxy,
                            atCenterY: FloatingMenuLayout.menuCenterY(
                                menu: menuSize,
                                capsule: capsuleSize,
                                over: rect,
                                in: proxy)
                        ) {
                            MessageContextMenu(
                                onReply: {
                                    dismissReactionPicker()
                                    beginReply(
                                        serverID: message.serverID,
                                        senderID: message.senderID,
                                        body: message.body)
                                },
                                onEdit: {
                                    dismissReactionPicker()
                                    beginEdit(serverID: message.serverID, body: message.body)
                                },
                                onCopy: {
                                    UIPasteboard.general.string = message.body
                                    dismissReactionPicker()
                                },
                                onShare: {
                                    dismissReactionPicker()
                                    if let shared = AttachmentSaving.shareTarget(message.attachmentList) {
                                        // The file, plus the caption when
                                        // there is one — sharing a photo's
                                        // empty body would share nothing.
                                        shareAttachment(shared, caption: message.body)
                                    } else {
                                        // Words alone — and a location,
                                        // which has no file to hand over
                                        // (#138), shares its caption.
                                        shareText = ShareText(text: message.body)
                                    }
                                },
                                onViewThread: {
                                    dismissReactionPicker()
                                    openThread(serverID: message.serverID, threadRootID: message.threadRootID)
                                },
                                onOpenFullScreen: {
                                    dismissReactionPicker()
                                    openFullScreen(MessageSnapshot(message))
                                },
                                canReply: canReply,
                                canViewThread: canViewThread,
                                canOpenFullScreen: isRound,
                                isRecording: isRecording,
                                transcriptRow: transcriptRow,
                                offersSpeed: isVoice,
                                speedLabel: VoicePlaybackSpeed.shared.label,
                                onTranscript: {
                                    dismissReactionPicker()
                                    if let attachment, let transcriptRow {
                                        attachmentStore.transcripts.performMenuRow(
                                            transcriptRow, for: attachment.id)
                                    }
                                },
                                onSpeed: { VoicePlaybackSpeed.shared.cycle() },
                                photoChoices: photoChoices,
                                fileChoices: fileChoices,
                                onSave: { choice, destination in
                                    dismissReactionPicker()
                                    save(choice.attachment, to: destination, of: message)
                                },
                                canShare: canShare,
                                canEdit: canEdit,
                                canCopy: canCopy,
                                canAddFact: canAddFact,
                                onAddFact: {
                                    dismissReactionPicker()
                                    addingFact = FamilyFactDraft(message: message.body)
                                },
                                canReport: canReport,
                                reportsAssistant: canReportAssistant,
                                blockState: blockState,
                                onReport: {
                                    dismissReactionPicker()
                                    if canReportAssistant, let serverID = message.serverID {
                                        assistantReportTarget = AssistantReportTarget(
                                            messageID: serverID,
                                            isPrivateThread: isAssistantChat)
                                        return
                                    }
                                    reportTarget = ReportTarget(
                                        senderID: message.senderID,
                                        senderName: displayName(for: message.senderID)
                                            ?? String(localized: "Someone"),
                                        messageID: message.serverID)
                                },
                                // Through the coordinator's wrappers, never
                                // `coordinator.api`: they own the
                                // request-then-write ordering and the
                                // direct-chat prune.
                                onBlock: {
                                    dismissReactionPicker()
                                    let userID = message.senderID
                                    Task {
                                        // Never silent: a block that failed
                                        // looks exactly like one that worked
                                        // until their next message arrives.
                                        if !(await coordinator.block(userID: userID)) {
                                            composerNotice = Self.blockFailedNotice
                                        }
                                    }
                                },
                                onUnblock: {
                                    dismissReactionPicker()
                                    let userID = message.senderID
                                    Task {
                                        if !(await coordinator.unblock(userID: userID)) {
                                            composerNotice = Self.blockFailedNotice
                                        }
                                    }
                                },
                                page: menuPage,
                                onPage: { menuPage = $0 },
                                maxWidth: maxWidth,
                                maxHeight: menuMaxHeight)
                        }
                    }
                }
            }
            .floatingMenuAccessibility(isOpen: reactionPickerID != nil) { dismissReactionPicker() }
        }
    }

    /// Apply an edit. The field is cleared only once the server has taken
    /// it: a refused edit (too long, no longer the author's, message gone)
    /// leaves the text in the composer to fix rather than dropping it.
    private func submitEdit(target: (messageID: Int64, original: String), body: String) {
        // One Save at a time: a second tap while the first is on its way
        // would send the same edit twice and could report the first one's
        // refusal over the second one's success.
        guard !editInFlight else { return }
        editInFlight = true
        Task { @MainActor in
            let refusal = await coordinator.edit(messageServerID: target.messageID, in: chatID, body: body)
            editInFlight = false
            if let refusal {
                composerNotice = refusal.notice
                return
            }
            composerNotice = nil
            withAnimation(.spring(duration: 0.25)) {
                editTarget = nil
            }
            model.draft = target.original
            replyStartedFromHistory = false
        }
    }

    /// The roster's own words for a block that didn't take
    /// (FamilyManageView), so the two doors to the same action agree.
    static var blockFailedNotice: String {
        String(localized: "Couldn't change that right now. Try again.")
    }

    /// A report closes its sheet at once; this is what says how it went.
    private func reportOutcome(sent: Bool) {
        if sent {
            confirm(String(localized: "Report sent."))
        } else {
            composerNotice = String(localized: "Couldn't send the report. Try again.")
        }
    }

    private func dismissReactionPicker() {
        withAnimation(.spring(duration: 0.3, bounce: 0.25)) {
            reactionPickerID = nil
        }
        // Every menu opens on its first page. Without this a reader who
        // left it on Safety last time reopens into Safety on an unrelated
        // message, one tap from Block.
        menuPage = .main
    }

    // MARK: - Actions

    private func send() {
        let body = model.draft
        // Nothing reaches the model unasked. The server refuses this with
        // `assistant_consent_required` anyway; asking here is what turns
        // that refusal into a question with the message still in hand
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
        // And a server that will not say who answers gets nothing at all:
        // there is no honest way to ask, so there is nothing to send.
        if editTarget == nil, assistantIsUnnamed { return }
        // An attachment can travel with no words at all — that is how a
        // photo is normally sent — so an empty draft is only a reason to
        // stop when there is nothing staged either.
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !staged.isEmpty else {
            return
        }
        if let target = editTarget {
            submitEdit(target: target, body: body)
            return
        }
        if !staged.isEmpty {
            sendStaged(staged, caption: body)
            return
        }
        coordinator.send(
            body: body, in: chatID, replyTo: replyDraft, mentions: resolvedMentions(in: body))
        withAnimation(.spring(duration: 0.25)) {
            replyDraft = nil
        }
        // Sending moves the thread to my own new message by the normal
        // path, so the suppression ends here.
        replyStartedFromHistory = false
        // Cleared on the NEXT main-actor turn, not synchronously in the
        // button action: clearing a focused multi-line field in the same
        // turn can leave the sent text sitting in the field — UIKit may
        // re-commit in-flight marked text / autocorrect over a same-turn
        // programmatic clear, and a repeat write of the same "" would not
        // invalidate the view. One deferred write lands after those
        // events and actually empties the field.
        Task { @MainActor in
            model.draft = ""
        }
    }

    /// Whether the composer offers the sticker button at all.
    ///
    /// In EVERY chat a message can be sent in — the family's, a one-to-one,
    /// and the assistant's own (docs/protocol.md, "Sending one"). "Absent
    /// rather than disabled" where there is nothing behind it: a server
    /// that predates the pack says so by omitting its limits, and a button
    /// there would open onto a 404 ("What old clients and old servers do").
    /// `StickerDoor` holds the rule, for this composer, the Mac's and the
    /// thread's alike.
    ///
    /// In the assistant's chat a sticker is a photo to the assistant as it
    /// is to everything else on the server, under the rules in "Pictures" —
    /// and a message like any other, so it goes through the consent
    /// question (`sendSticker`), never around it.
    ///
    /// It used to step aside on a phone while there was something in the
    /// composer — a sticker is its own message, and the width was the
    /// field's — and the `@ai` button slid into its place at the first
    /// character. That was the row moving under the thumb, and #106 stopped
    /// it: the glyph is INSIDE the field now, costs the text 32 points
    /// rather than a control and its gap, and stays, typing or not, as it
    /// always did on the Mac (docs/composer-and-wide-layout-2026-10-20.md,
    /// decision 3). A sticker still goes on its own; the words stay.
    private var showsStickers: Bool {
        stickerDoor != .absent
    }

    private var stickerDoor: StickerDoor {
        StickerDoor.of(
            offersStickers: AppSettings.offersStickers,
            chatKind: chat?.kind,
            hasAssistant: AppSettings.assistantUserID != nil,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt)
    }

    /// The sticker door, and a send door like any other — so it reads the
    /// quote and clears it together (a sticker may be a reply, which is how
    /// one answers something). The draft is NOT touched: a sticker is its
    /// own message, and words already typed are still going somewhere else.
    ///
    /// The quote is cleared only once the send is QUEUED. The one way it is
    /// not is a sticker whose bytes are neither on this device nor
    /// reachable, and that leaves the composer exactly as it was, with a
    /// sentence saying why.
    ///
    /// In the assistant's chat, before a member has agreed, it is the SAME
    /// question words get and by the same road (`send`): the consent sheet,
    /// holding the sticker, which goes when the answer is yes. The server
    /// would refuse it with `assistant_consent_required` regardless; asking
    /// here is what keeps the sticker in hand.
    private func sendSticker(_ item: PackItemSnapshot) {
        // A sticker is the person's own action: it lifts the slot's guard (S1.1).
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
                composerNotice = String(
                    localized: "Couldn't send that sticker. Check your connection and try again.")
                return
            }
            if replyDraft == quote {
                withAnimation(.spring(duration: 0.25)) { replyDraft = nil }
            }
            replyStartedFromHistory = false
        }
    }

    /// The poll door, and a send door like any other — so it reads the
    /// quote and clears it together.
    ///
    /// A poll may be a reply (the server takes `reply_to_message_id` beside
    /// `poll`), and leaving the banner armed is the failure `takeComposer`
    /// exists to prevent: the quote was dropped on the floor and the next
    /// ordinary message silently became that reply. The draft is NOT
    /// touched — the question came from the sheet, and anything typed in
    /// the composer is still going somewhere else.
    private func sendPoll(question: String, options: [String]) {
        // The poll's QUESTION is the message body, so an `@ai` in it asks
        // the assistant exactly as a typed one does — and the draft this
        // screen holds has nothing to do with it.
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
        coordinator.sendPoll(
            question: question, options: options, in: chatID, replyTo: quote,
            mentions: resolvedMentions(in: question))
        withAnimation(.spring(duration: 0.25)) {
            replyDraft = nil
        }
        replyStartedFromHistory = false
    }

    private func toggleReaction(localID: String, emoji: String, countsUse: Bool = false) {
        Task {
            await coordinator.toggleReaction(localID: localID, emoji: emoji, countsUse: countsUse)
        }
    }

    private func loadOlder(proxy: ScrollViewProxy) {
        guard model.state == .idle else { return }
        // Local-first: older messages already cached but outside the
        // render window just widen it — instant, no network.
        if visibleCount < messages.count {
            let anchorID = visibleMessages.first?.localID
            // Capped, through the Mac's rule. At the cap this widens by
            // nothing and the restore below must not run either: no row
            // appeared, so putting the oldest rendered row back at the TOP
            // simply throws the reader up there — and the top sentinel,
            // still on screen, asks again.
            let widened = ThreadFollow.windowAfterPagingBack(
                current: visibleCount, cached: messages.count, step: Self.windowStep,
                cap: Self.maxWindow)
            guard widened > visibleCount else { return }
            visibleCount = widened
            if hasSettled, let anchorID {
                Task {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    proxy.scrollTo(anchorID, anchor: .top)
                }
            } else if openingAnchorPending {
                // Widening a SUFFIX adds rows above the viewport, which
                // slides the visible region into older content — the same
                // movement the restore above exists to undo. During an
                // anchored open there is no reading position to restore
                // yet, and the opening scroll has already run, so nothing
                // else would put the divider back. Re-assert it.
                Task {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
                }
            }
            return
        }
        model.state = .loadingOlder
        // The bubble to restore to: the current topmost rendered message.
        let anchorID = visibleMessages.first?.localID
        Task {
            let fetched = await coordinator.loadOlder(chatID: chatID)
            // Restore the reading position ONLY when rows were actually
            // prepended. An empty page must not scroll: the sentinel can
            // fire during the OPENING layout pass (before the bottom
            // anchor lands), and scrolling the old top row "back" to the
            // top would yank a freshly opened chat away from the newest
            // messages.
            if fetched > 0 {
                // Give the @Query one runloop tick to reflect the inserts,
                // and widen the window over the fetched page so it renders
                // — capped, like every other path that widens it.
                try? await Task.sleep(nanoseconds: 50_000_000)
                visibleCount = min(min(messages.count, visibleCount + fetched), Self.maxWindow)
                if hasSettled, let anchorID {
                    // A real scroll-up: put the previous top bubble back
                    // at the top so the reading position holds.
                    proxy.scrollTo(anchorID, anchor: .top)
                } else if openingAnchorPending {
                    // Same repair as the local branch: prepended rows moved
                    // the viewport, and during an anchored open the divider
                    // is what it has to be moved back to.
                    proxy.scrollTo(UnreadDivider.scrollID, anchor: .top)
                } else {
                    // Fired during the opening pass: the user never left
                    // the bottom — keep them there over the grown content.
                    //
                    // PIN HOOK 2 of 4. Gated, because an anchored open
                    // spends its whole opening window away from the bottom
                    // ON PURPOSE, and this branch is exactly the one that
                    // fires then: the top sentinel is much more likely to
                    // be on screen when the thread opens in history, so a
                    // page lands and this used to throw the reader down to
                    // the newest message — the bug the feature exists to
                    // fix, arriving a fraction of a second later.
                    pinToBottom(proxy, animated: false)
                }
            }
            model.state = (chat?.hasFullHistory == true) ? .atStart : .idle
        }
    }

    /// The first page of a chat with nothing cached.
    ///
    /// Awaited by `openThread` rather than fired and forgotten from
    /// `onAppear`, because the opening anchor is arithmetic over the rows
    /// this returns: deciding before it lands means deciding over an empty
    /// cache, which always gives up to `.newest`.
    private func loadInitial() async {
        guard model.state == .idle else { return }
        model.state = .loadingOlder
        firstPageFailed = await coordinator.loadOlderPage(chatID: chatID) == nil
        model.state = (chat?.hasFullHistory == true) ? .atStart : .idle
    }

    /// Send where this device is, once.
    ///
    /// One tap rather than a map to drag a pin around: "share my location"
    /// is what people mean, and a picker for anywhere else is a different
    /// feature. The composer shows it working, and a refusal says which
    /// kind of refusal it was — a denied permission and a fix that never
    /// arrived need different things from the reader.
    private func shareLocation() {
        // The gate every other attachment door uses, rather than
        // `== .idle`: a dismissible `.failed` left over from the last try
        // must not swallow the next tap. It did — only the strip's Dismiss
        // button returns this to `.idle` — so a reader told to turn the
        // permission on in Settings, who did exactly that and came back and
        // tapped Location, got silence.
        guard !composerIsBusy else { return }
        voice.otherAction()
        Task {
            // Settle permission FIRST, outside everything that says the
            // composer is busy. The prompt is a system alert somebody may
            // take a minute over, or never answer at all, and `.preparing`
            // closes the attach menu and the paste door for as long as it
            // is set. Android has never had this problem: `ChatScreen.kt`
            // asks for the permission and only calls the view model once it
            // is held, so its composer stays live under the dialog. This is
            // that shape — and it needs no timeout, because nothing here is
            // waiting on a machine.
            switch await locationProvider.requestPermission() {
            case .allowed:
                break
            case .denied:
                mediaState = .failed(String(
                    localized:
                        "Family needs permission to use your location. Turn it on in Settings."))
                return
            case .unanswered:
                // The alert went away unanswered — backgrounding tears it
                // down, and Location Services switched off system-wide may
                // mean it never appeared. Nothing was taken from the
                // composer and nothing is in flight, so there is nothing to
                // report and nothing to restore: Location is still in the
                // menu, still enabled, and tapping it asks again. A line of
                // copy here would be nagging somebody for an answer they
                // deliberately withheld — and any copy that said "try
                // again" would have to be a lie the guard above refused.
                return
            }
            // That wait was a real suspension. Whatever the composer was
            // doing when the alert went up may have finished or started in
            // the meantime, so the door is checked again on the way in.
            guard !composerIsBusy else { return }
            mediaState = .preparing
            do {
                let fix = try await locationProvider.currentFix()
                mediaState = .uploading(nil)
                // Take-then-restore, like every other send here: whatever
                // was typed travels with the pin, and comes back if the
                // send never happened.
                let composer = takeComposer()
                if coordinator.sendLocation(
                    latitude: fix.latitude,
                    longitude: fix.longitude,
                    accuracyM: fix.accuracyM,
                    label: nil,
                    caption: composer.caption,
                    replyTo: composer.replyTo,
                    mentions: resolvedMentions(in: composer.caption),
                    in: chatID) == nil
                {
                    restore(composer)
                    mediaState = .failed(String(localized: "Could not share your location."))
                } else {
                    mediaState = .idle
                }
            } catch LocationProvider.Failure.denied {
                // Not the prompt any more — that was settled above. This is
                // the switch being thrown in Settings, or an "Allow Once"
                // lapsing, while the hunt was running.
                mediaState = .failed(String(
                    localized:
                        "Family needs permission to use your location. Turn it on in Settings."))
            } catch {
                mediaState = .failed(String(localized: "Could not find your location."))
            }
        }
    }

    /// Offer the assistant only where `@ai` does something — the first
    /// entry of the `@` list and the paperclip's "Ask the Assistant" (#106).
    ///
    /// The family chat is the only place `@ai` is answered (a direct chat
    /// is two people who each already have a private assistant, and the
    /// assistant's own chat answers everything), and only when the server
    /// actually has one — which is exactly what an absent `assistant` on
    /// `GET /families/mine` says (docs/protocol.md).
    ///
    /// It used to be a button of its own in the row, on the reasoning that
    /// one name to complete deserves a button rather than a list. It was
    /// the control that cost the field most and the one used least, so the
    /// owner moved it (docs/composer-and-wide-layout-2026-10-20.md, 4.2):
    /// typing `@` is where people look for a name, and the menu is where
    /// they look for words.
    private var offersAssistant: Bool {
        ChatRules.offersAssistantMention(chat?.kind) && AppSettings.assistantUserID != nil
            // A server that names nobody is one whose assistant this
            // client does not offer: the consent screen would have a hole
            // exactly where the person needs to read (protocol.md,
            // "Consenting to the assistant").
            && AssistantConsent.isAvailable(processor: AppSettings.assistantProcessor)
    }

    /// Would this draft reach an assistant this server refuses to name?
    /// Then it goes nowhere, and the composer says why.
    private var assistantIsUnnamed: Bool {
        guard editTarget == nil else { return false }
        return AssistantConsent.isWithheldFromAnUnnamedAssistant(
            chatKind: chat?.kind,
            body: model.draft,
            hasAssistant: AppSettings.assistantUserID != nil,
            processor: AppSettings.assistantProcessor)
    }

    /// Would this draft go to the model, with nobody having agreed to that
    /// yet? The composer says so above the field and the send waits.
    private var assistantConsentNeeded: Bool {
        // Not while the composer is borrowed for an edit: rewriting an old
        // message calls no model, and the draft holding an `@ai` there is
        // the message being fixed rather than a question being asked.
        guard editTarget == nil else { return false }
        return AssistantConsent.isRequired(
            chatKind: chat?.kind,
            body: model.draft,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt)
    }

    /// Both locks, and only in the assistant's own chat.
    ///
    /// The operator configured a deployment that can SEE
    /// (`assistant.vision`), and this family's owner turned `ai_vision` on.
    /// Neither is consent for a particular photograph — that is the third
    /// thing, and it is the member attaching it to this one question, which
    /// is deliberately not a setting anywhere (protocol.md, "Pictures").
    ///
    /// `@ai` in the FAMILY chat is not here, and that is a statement about
    /// this DOOR rather than about what travels: since #56 a photo on an
    /// `@ai` message, or on the message it replies to, goes to the model
    /// under the same two locks, through the ordinary photo picker and the
    /// reply affordance the family composer has always had (protocol.md,
    /// "Showing the assistant a picture from the family chat"). What still
    /// never goes is a photo the member did not point the assistant at —
    /// somebody else's picture elsewhere in the window stays `[photo]`.
    private var showsPictureAttach: Bool {
        AssistantSurfaces.offersPictureAttach(
            isAssistantChat: isAssistantChat,
            serverCanSee: AppSettings.assistantVision,
            familyAllows: session.family?.aiVision == true)
    }

    /// The `/draw` affordance: this server can generate a picture, and we
    /// are somewhere it would be answered.
    ///
    /// No family switch, deliberately — what leaves on such a request is
    /// the words after the token and nothing else, which is a SMALLER
    /// disclosure than an ordinary text question.
    private var showsPictureRequest: Bool {
        isAssistantChat && AppSettings.offersPictureRequests
    }

    /// What the composer has to say out loud before a photograph goes.
    ///
    /// The switch lives on a settings screen somebody read once; the
    /// photograph is chosen here, later, possibly by somebody else. So the
    /// sentence is said HERE, at the moment it matters, and it names the
    /// two things a reader can act on: that the picture leaves for whatever
    /// model this server talks to, and anything of theirs that will NOT go.
    private var pictureNotice: String? {
        guard isAssistantChat else { return nil }
        // EVERY staged photograph, before any bound is applied — the
        // sentence is about what the member is looking at, so what they are
        // looking at is what it counts.
        let photos = staged.filter { $0.prepared.kind == AttachmentDTO.Kind.photo }
        guard !photos.isEmpty else { return nil }
        guard showsPictureAttach else {
            // Not an error and not refused — the server takes it, stores
            // it, and tells the assistant a photo was attached that it was
            // not shown. Saying so is the whole of the honesty here.
            return String(localized: "The assistant on this server can't look at pictures, so it will be told a photo is here but won't be shown it.")
        }
        // The server's own rules, applied to what will actually be ON THE
        // WIRE: JPEG or PNG, and 5 MiB at most, judged on the PREVIEW where
        // there is one because that is the copy the server prefers
        // (protocol.md, "Pictures"). Without this the notice below promised
        // that a photograph the server will leave out "goes to the model".
        let carried = AssistantPictureLimits.carried(
            photos,
            kind: { $0.prepared.kind },
            mime: { $0.assistantWireMIME },
            bytes: { $0.assistantWireBytes })
        if carried.count < photos.count {
            // Ahead of the cap below, on the rare send that trips both: a
            // member who staged five photos half expects a limit, and
            // nobody expects a photograph to be left out for its bytes.
            return String(localized: "A photo here is too large, or in a format the model can't read, so it will be told it's here but won't be shown it.")
        }
        if photos.count > AssistantPictureLimits.maxPerQuestion {
            // Named rather than silently dropped, the same way the server
            // names them to the model.
            return String(localized: "The first \(AssistantPictureLimits.maxPerQuestion) photos go to the model your server is set up to use. The rest are named to it, not shown.")
        }
        return String(localized: "This goes to the model your server is set up to use, with your question. Nothing else from this chat does.")
    }

    /// The FAMILY composer's own sentence, for the case that did not exist
    /// before #56: an `@ai` draft with a photo staged on it, or replying to
    /// a message that carries one, is about to send that photo to the model
    /// under the same two locks a private question needs. The doctrine is
    /// the one above — say it here, now, where the photo is — and the rule
    /// is `MentionPictureNotice`, shared with the Mac and pinned by tests:
    /// absent with either lock shut, absent without a mention, absent for
    /// `@ai /draw`, and counting the four exactly as the server does.
    ///
    /// With the owner's third switch on (`ai_history_photos`, and
    /// `ai_history` with it) the same rule also says that the chat's most
    /// recent photos may go — "up to N", N being what the draft and the
    /// quote left of the four — and it then shows for an `@ai` draft with
    /// no photo of its own at all, since that is the mention on which every
    /// one of the four may be somebody else's picture (protocol.md, "Recent
    /// photos from the family chat").
    private var mentionPictureNotice: String? {
        guard isFamilyOrGroup else { return nil }
        return MentionPictureNotice.of(
            draft: model.draft,
            staged: staged.map(\.assistantPictureCandidate),
            quoted: quotedAttachments.map(AssistantPictureCandidate.init(attachment:)),
            serverCanSee: AppSettings.assistantVision,
            familyAllows: session.family?.aiVision == true,
            familyHistory: session.family?.aiHistory == true,
            familyHistoryPhotos: session.family?.aiHistoryPhotos == true,
            serverCanDraw: AppSettings.offersPictureRequests
        )?.sentence
    }

    /// The attachments of the message a reply is primed on — from this
    /// chat's own rows, because `ReplyToDTO` carries an excerpt and nothing
    /// else. [] when nothing is primed, or the row is not held here.
    private func quotedAttachmentList(for serverID: Int64?) -> [AttachmentDTO] {
        guard let serverID else { return [] }
        return messages.first { $0.serverID == serverID }?.attachmentList ?? []
    }

    /// The notice itself. Not red and not an error: it is what is about to
    /// happen, said plainly.
    private func assistantPictureNotice(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "eye")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    /// Whether the draft is being written as a picture request, on a
    /// server that can draw, in a chat where it reaches the assistant — the
    /// rule is `PictureRequestHint`'s, shared with the Mac and pinned by
    /// tests. From the moment the paintbrush types `/draw `, before any
    /// description follows it.
    private var showsPictureRequestHint: Bool {
        PictureRequestHint.showsInComposer(
            chatKind: chat?.kind,
            draft: model.draft,
            isEditing: editTarget != nil,
            offersPictures: AppSettings.offersPictureRequests)
    }

    /// The hint itself: advice, not a warning — secondary and small, like
    /// the picture notices above it. The glyph is decoration; the sentence
    /// is what VoiceOver reads.
    private var pictureRequestHint: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "paintbrush")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(PictureRequestHint.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    /// Put `/draw ` at the FRONT of the draft and give the field back.
    ///
    /// At the front rather than appended, which is the one place this
    /// differs from the mention button: the token is only a request when it
    /// is the first thing in the body, so appending it would type something
    /// the server will not act on (protocol.md, "Pictures").
    private func insertDrawToken() {
        voice.otherAction()
        let token = AssistantMention.drawToken
        guard !AssistantMention.asksForPicture(model.draft) else {
            inputFocused = true
            return
        }
        let rest = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.draft = rest.isEmpty ? "\(token) " : "\(token) \(rest)"
        inputFocused = true
    }

    /// Put `@ai ` in the draft and give the field back to the keyboard.
    ///
    /// Appended rather than inserted at the caret: SwiftUI's TextField
    /// publishes no selection, so "at the caret" is not knowable here, and
    /// silently moving somebody's cursor would be worse than adding to the
    /// end of what they were writing.
    private func insertAssistantMention() {
        voice.otherAction()
        let token = AssistantMention.token
        var draft = model.draft
        guard !AssistantMention.mentions(draft) else {
            inputFocused = true
            return
        }
        if draft.isEmpty {
            draft = "\(token) "
        } else if draft.hasSuffix(" ") {
            draft += "\(token) "
        } else {
            draft += " \(token) "
        }
        model.draft = draft
        inputFocused = true
    }

    private func displayName(for userID: Int64) -> String? {
        // The assistant's account is not in the roster on purpose, so a
        // lookup would come back "Someone". In its own chat there are
        // exactly two participants, and anyone who is not me is it.
        if isAssistantChat, userID != coordinator.currentUserID {
            return chat?.title
        }
        // In the FAMILY chat there is no such shortcut — many senders, and
        // the assistant answers there whenever somebody mentions it. Its id
        // comes from `GET /families/mine`, which is the only place a client
        // is told it (docs/protocol.md).
        if let assistantID = AppSettings.assistantUserID, userID == assistantID {
            return AppSettings.assistantName
        }
        // resolvedDisplayName, not displayName: a deleted account's
        // stored name is the server's English placeholder, and this is
        // where the translated one is drawn instead.
        return members.first(where: { $0.userID == userID })?.resolvedDisplayName
    }

    /// userID → picture version for every known member, feeding the faces
    /// in the "who reacted" rows and each run's avatar (`RowLookups`) — 0,
    /// by absence, when the sender has no picture or has left the family.
    private var avatarVersions: [Int64: Int64] {
        Dictionary(members.map { ($0.userID, $0.avatarVersion) }, uniquingKeysWith: { first, _ in first })
    }

    /// How many people a poll could hear from: the live roster, which is
    /// neither the people who have left nor the accounts that were
    /// deleted — a tally must not go on counting somebody who no longer
    /// exists (docs/protocol.md, "Deleting an account"). In a group, its
    /// members (`ChatRules.pollAudience`).
    private var familyMemberCount: Int {
        ChatRules.pollAudience(
            kind: chat?.kind,
            groupMemberIDs: chat?.groupMemberIDs ?? [],
            liveFamilyMembers: members.filter { !$0.hasLeft && !$0.accountDeleted }.count)
    }

    /// userID → display name for every known member, feeding the "who
    /// reacted" rows. Tolerates duplicate rows (first wins) rather than
    /// trusting the store never to produce one.
    private var memberNames: [Int64: String] {
        Dictionary(members.map { ($0.userID, $0.resolvedDisplayName) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The "Today / Yesterday / Mon, Aug 17" capsule between day sections.
struct DayPill: View {
    let day: Date

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color(.secondarySystemFill), in: Capsule())
    }

    private var label: String {
        DayPillText.label(for: day)
    }
}

/// The pickers and viewers attachments need, as one modifier.
///
/// Split out of ConversationView's body for a mundane reason: applied
/// inline, the modifier chain there grew past what the Swift type checker
/// will solve in reasonable time. Grouping them also keeps the four
/// bindings that only attachments touch in one place.
private struct AttachmentSurfaces: ViewModifier {
    @Binding var pickedMedia: [PhotosPickerItem]
    @Binding var showFilePicker: Bool
    @Binding var previewedFile: URL?
    @Binding var viewingAlbum: AttachmentAlbum?
    @Binding var viewingSticker: AttachmentDTO?
    @Binding var showCamera: Bool

    let onPickedMedia: ([PhotosPickerItem]) -> Void
    let onPickedFiles: ([URL]) -> Void
    let onCapturedPhoto: (Data) -> Void
    let onCapturedVideo: (URL) -> Void
    let onImportFailed: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: pickedMedia) { _, items in
                guard !items.isEmpty else { return }
                onPickedMedia(items)
            }
            .fileImporter(
                isPresented: $showFilePicker,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                // .item, not a list of types: the whole point of files is
                // that the family is never told what they may send.
                switch result {
                case .success(let urls):
                    guard !urls.isEmpty else { return }
                    onPickedFiles(urls)
                case .failure:
                    onImportFailed()
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker(onPhoto: onCapturedPhoto, onVideo: onCapturedVideo)
                    .ignoresSafeArea()
            }
            .quickLookPreview($previewedFile)
            .fullScreenCover(item: $viewingAlbum) { album in
                AttachmentViewer(album: album)
            }
            .sheet(item: $viewingSticker) { sticker in
                StickerViewer(attachment: sticker)
            }
    }
}

/// The voice flow's surfaces, as one modifier for the type checker's sake:
/// the haptics (S2.9), "Delete this recording?" for a recording of ten
/// seconds or more (S2.5).
private struct VoiceSurfaces: ViewModifier {
    let voice: VoiceComposer

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(trigger: voice.haptic) { _, cue in
                VoiceHaptics.feedback(for: cue)
            }
            .confirmationDialog(
                "Delete this recording?",
                isPresented: Binding(
                    get: { voice.isAskingDelete },
                    // Dismissed without an answer is Keep: it loses nothing.
                    set: { shown in if !shown, voice.isAskingDelete { voice.answerDelete(false) } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { voice.answerDelete(true) }
                Button("Keep", role: .cancel) { voice.answerDelete(false) }
            }
    }
}

extension View {
    /// The message field's backdrop — the chat's composer and the thread's
    /// (#106: one capsule for both). On iOS 26 the system's own text
    /// fields in bars are glass, and a flat grey capsule beside glass
    /// toolbar buttons read as last year's control; earlier systems keep
    /// the fill they have always had.
    @ViewBuilder
    func composerFieldBackground() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            self.background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

/// Hides a composer control under the voice row while a voice message
/// records — still in its place, its focus kept, untouchable and unread —
/// and fades it back with the row's own cross-fade (S1.1 "Motion", S2.3).
/// One modifier for the paperclip and the field alike, which the voice row
/// covered together when they were one HStack.
private struct CoveredWhileRecording: ViewModifier {
    let covered: Bool
    let animation: Animation?
    let key: Int

    func body(content: Content) -> some View {
        content
            .opacity(covered ? 0 : 1)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .animation(animation, value: key)
    }
}

#endif
