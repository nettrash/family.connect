//
//  ThreadView.swift
//  FamilyConnect
//
//  A chain of replies on a surface of its own (docs/protocol.md, "Threads").
//
//  WHY A QUERY AND NOT A LIST OF DTOs. The thread read answers whole
//  messages and they go through the same upsert a page of history does, so
//  this surface reads the STORE — the root and every row that names it —
//  and is live for free: a reply arriving on the socket, a reaction, an
//  edit, the reader's own send from the composer below, all land in the
//  store and this view redraws. A list held from one fetch would be stale
//  the moment the family answered again.
//
//  WHY THE CHAT'S OWN ROW. Rows draw with MessageBubbleView on the phone
//  and MacMessageRow on the Mac — the same bubbles, the same quotes, the
//  same hidden-row rule for a blocked member, the same reactions — because
//  a second, simpler renderer here is a second place for those rules to
//  drift.
//
//  A SHEET EVERYWHERE, like the open polls: a list of messages reads the
//  same at any width. On the Mac it is as big as the conversation it hangs
//  from (MacSheetSize.thread), since a sheet there cannot be resized.
//
//  Android counterpart: ui/thread/ThreadScreen.kt
//

#if os(iOS)
import QuickLook
#endif
import SwiftData
import SwiftUI

/// What the sheet opens on: the chat and the root of the chain.
struct ThreadTarget: Identifiable, Hashable {
    let chatID: Int64
    let rootID: Int64
    var id: Int64 { rootID }
}

#if os(iOS)
/// The message whose full emoji picker is open — the chat's own pair.
private struct ThreadReactionTarget: Identifiable {
    let localID: String
    let account: ReactionRecents.Account
    var id: String { localID }
}

/// Words or a file on their way to the share sheet.
private struct ThreadShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

/// A file on its way to the system's export picker (Save to Files).
private struct ThreadExportFile: Identifiable {
    let url: URL
    var id: URL { url }
}

#endif

/// A reply being rewritten in the reply field, and what the field held
/// before it was borrowed — the chat's own rule.
private struct ThreadEditTarget {
    let messageID: Int64
    let original: String
}

struct ThreadView: View {
    let chatID: Int64
    let rootID: Int64

    @Environment(ChatSyncCoordinator.self) private var coordinator
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    /// The reader's text size: the floating menus are measured in it
    /// (`FloatingMenuRows`, #137).
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var rows: [MessageEntity]
    @Query private var chats: [ChatEntity]
    @Query private var members: [MemberEntity]

    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var draft = ""
    /// The reply field's emoji as you type (#101).
    @State private var emojiTyping = EmojiTypingField()
    /// Rows this reader has peeked at — per row, per surface, never stored
    /// (protocol.md, "Blocking a member").
    @State private var revealed: Set<String> = []
    /// Quote levels peeked at — "<localID>#reply" / "<localID>#parent",
    /// the chat's own key (protocol.md, "Blocking a member").
    @State private var revealedQuotes: Set<String> = []
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    /// An attachment just saved from a row's menu, for "Saved" and Show in
    /// Finder above the composer (#183).
    @State private var savedFile: URL?
    #else
    @State private var viewingAlbum: AttachmentAlbum?
    /// A file from the chain on its way to Quick Look, as in the chat
    /// (#138 — a tap on a file here did nothing).
    @State private var previewedFile: URL?
    #endif
    /// A sticker in the chain, shown larger — the chat's own small sheet,
    /// on both platforms.
    @State private var viewingSticker: AttachmentDTO?
    /// The one thing a send from here can fail at before it is queued: a
    /// sticker whose bytes are neither on this device nor reachable.
    @State private var composerNotice: String?
    /// The consent screen, and the sticker it interrupted — the chat's own
    /// pair (docs/protocol.md, "Consenting to the assistant"). Only a
    /// thread in the assistant's chat ever raises it.
    @State private var showAssistantConsent = false
    @State private var afterAssistantConsent: (() -> Void)?
    @FocusState private var composerFocused: Bool
    #if os(iOS)
    /// The chat's message menu, here too (#211): the pressed row and the
    /// page its menu is on. A long press in a thread used to do nothing —
    /// not even Copy.
    @State private var menuID: String?
    @State private var menuPage: MessageContextMenu.Page = .main
    @State private var fullPickerTarget: ThreadReactionTarget?
    @State private var fullPickerDetent: PresentationDetent = .medium
    @State private var shareItems: ThreadShareItems?
    @State private var exportFile: ThreadExportFile?
    /// The transcripts a recording's menu asks about (#79).
    @Environment(AttachmentStore.self) private var attachmentStore: AttachmentStore?
    #endif
    /// What the message menu opens, on both platforms — the Mac thread
    /// offered no Edit, Report or Add to Family Facts (#211, #213).
    @State private var reportTarget: ReportTarget?
    @State private var assistantReportTarget: AssistantReportTarget?
    @State private var addingFact: FamilyFactDraft?
    @State private var editTarget: ThreadEditTarget?
    @State private var editInFlight = false
    /// The row a tapped quote jumped to, tinted for a moment.
    @State private var highlightedID: String?
    /// How something from the menu went when it went well — a save, a
    /// report — in the line above the field, for a moment.
    @State private var confirmation: String?
    /// Where a name clicked in the chain goes: the caller's way to show a
    /// chat. Nil routes it, which the phone's chat list follows; the Mac
    /// passes its own, because a route only moves the main window, which
    /// may not be the one this sheet is over (#213).
    private let onOpenChat: ((Int64) -> Void)?

    init(chatID: Int64, rootID: Int64, onOpenChat: ((Int64) -> Void)? = nil) {
        self.chatID = chatID
        self.rootID = rootID
        self.onOpenChat = onOpenChat
        // The root and every row that names it — this reader's own pending
        // replies included, which carry the root from the quote they hold
        // — oldest first, which is how a chain reads.
        _rows = Query(
            filter: #Predicate<MessageEntity> {
                $0.chatID == chatID && ($0.serverID == rootID || $0.threadRootID == rootID)
            },
            sort: \.createdAt)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Thread")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        // The Mac's size is its presenter's (MacConversationView): the
        // window it hangs from decides it (#137 m14).
        .task {
            loadFailed = !(await coordinator.loadThread(chatID: chatID, rootID: rootID))
            isLoading = false
        }
        #if !os(macOS)
        .sheet(item: $viewingAlbum) { album in
            AttachmentViewer(album: album)
        }
        .quickLookPreview($previewedFile)
        // What the message menu opens (#211) — the chat's own sheets.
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
        .sheet(item: $shareItems) { share in
            ShareSheet(items: share.items)
        }
        .sheet(item: $exportFile) { file in
            FileExportPicker(url: file.url, onExported: {
                confirm(AttachmentExport.Outcome.savedToFiles.message)
            })
            .ignoresSafeArea()
        }
        #endif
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
                            // The RAW value: the untranslated wire string.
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
                            messageID: target.messageID, reason: reason.rawValue, note: note)
                        reportOutcome(sent: sent)
                    }
                },
                onCancel: { assistantReportTarget = nil })
        }
        .sheet(item: $viewingSticker) { sticker in
            StickerViewer(attachment: sticker)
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
    }

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(
                        "Couldn't load the thread",
                        systemImage: "exclamationmark.triangle",
                        description: Text("Try again in a moment."))
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        // Not lazy: a chain is bounded by a family's patience,
                        // not by scrolling, and the lazy stack's height
                        // estimates are the trap the chat already paid for.
                        // Sectioned by day exactly as the chat is: a chain
                        // that runs over several days needs the pills as
                        // much as the chat does, because a bubble carries
                        // only the time.
                        VStack(spacing: 6) {
                            ForEach(sections) { section in
                                #if os(macOS)
                                MacDayPill(day: section.day)
                                #else
                                DayPill(day: section.day)
                                #endif
                                ForEach(section.messages) { message in
                                    row(message, proxy: proxy)
                                        .id(message.localID)
                                        // A quote's jump lands here, tinted
                                        // so the eye finds it — the chat's
                                        // own highlight.
                                        .background(
                                            RoundedRectangle(cornerRadius: 12)
                                                .fill(Color.accentColor.opacity(
                                                    highlightedID == message.localID ? 0.14 : 0))
                                                .padding(.horizontal, -4))
                                        .animation(.easeOut(duration: 0.25), value: highlightedID)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: rows.count) { _, _ in
                        if let last = snapshots.last {
                            withAnimation { proxy.scrollTo(last.localID, anchor: .bottom) }
                        }
                    }
                }
                if loadFailed {
                    // What is cached is drawn; what could not be fetched is
                    // said, rather than an empty screen over a real chain.
                    Text("Couldn't load the whole thread.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                }
            }
            Divider()
            composer
        }
        #if os(iOS)
        .overlayPreferenceValue(BubbleAnchorKey.self) { anchors in
            menuOverlay(anchors: anchors)
        }
        .sensoryFeedback(.selection, trigger: menuID) { _, newValue in
            newValue != nil
        }
        #endif
    }

    // MARK: - Rows, drawn as the chat draws them

    private var snapshots: [MessageSnapshot] {
        // A reply quoting a video message says "Video message" (#79, S5.7).
        let plain = rows.map { MessageSnapshot($0) }
        let roundIDs = MessagePresentation.roundMessageIDs(plain)
        // ...and one quoting an animation with no caption says "GIF" (#96).
        let animationIDs = MessagePresentation.animationMessageIDs(plain)
        return plain.map {
            MessagePresentation.namingRoundQuotes(
                MessagePresentation.droppingRootQuote($0, rootID: rootID),
                roundIDs: roundIDs, animationIDs: animationIDs)
        }
    }

    private var sections: [DaySection] {
        MessagePresentation.daySections(snapshots)
    }

    private var root: MessageEntity? {
        rows.first { $0.serverID == rootID }
    }

    private var chat: ChatEntity? {
        chats.first { $0.chatID == chatID }
    }

    /// The family chat or a group — the surface a thread inherits from its
    /// chat (docs/protocol.md, "Groups"; `ChatRules`).
    private var isFamilyOrGroup: Bool { ChatRules.isFamilyOrGroup(chat?.kind) }

    private var currentUserID: Int64 { AppSettings.currentUserID ?? -1 }

    /// The "of N" under a poll: the family's live roster, or a group's
    /// members (`ChatRules.pollAudience`).
    private var familyMemberCount: Int {
        ChatRules.pollAudience(
            kind: chat?.kind,
            groupMemberIDs: chat?.groupMemberIDs ?? [],
            liveFamilyMembers: members.filter { !$0.hasLeft && !$0.accountDeleted }.count)
    }

    private var memberNames: [Int64: String] {
        Dictionary(members.map { ($0.userID, $0.resolvedDisplayName) }, uniquingKeysWith: { first, _ in first })
    }

    private var avatarVersions: [Int64: Int64] {
        Dictionary(members.map { ($0.userID, $0.avatarVersion) }, uniquingKeysWith: { first, _ in first })
    }

    private func isHiddenByBlock(_ message: MessageSnapshot) -> Bool {
        MessagePresentation.isHiddenByBlock(
            message, blockedUserIDs: coordinator.blockedUserIDs, currentUserID: currentUserID)
    }

    #if os(macOS)
    /// Save…, Share… or open one attachment of the chain (#183) — the
    /// conversation's doors, said above this composer: "Saved" with Show in
    /// Finder, or what went wrong.
    private func macAttachment(
        _ action: MacAttachmentExport.Action, on attachment: AttachmentDTO,
        of message: MessageSnapshot
    ) {
        let name = AttachmentSaving.fileName(
            for: attachment, in: message.attachments, sentAt: message.createdAt)
        let anchor = MacAttachmentExport.Anchor.here()
        Task {
            let outcome = await MacAttachmentExport.perform(
                action, on: attachment, named: name, from: anchor, coordinator: coordinator)
            switch outcome {
            case .saved(let url):
                composerNotice = nil
                savedFile = url
            case .failed(let reason):
                savedFile = nil
                composerNotice = reason
            case .cancelled, .handedOver:
                break
            }
        }
    }
    #endif

    @ViewBuilder
    private func row(_ message: MessageSnapshot, proxy: ScrollViewProxy) -> some View {
        let isMine = message.senderID == currentUserID
        #if os(macOS)
        MacMessageRow(
            message: message,
            senderName: memberNames[message.senderID],
            nameFor: { memberNames[$0] ?? String(localized: "Someone") },
            avatarVersionFor: { avatarVersions[$0] ?? 0 },
            // A thread is where an @ai answer streams too (it replies to the
            // question), so its preview waits for the finished, filtered body
            // exactly as in the conversation (MessageLinks.previewLink).
            isStreaming: coordinator.isAwaitingAssistant(
                message, isAssistantChat: chat?.kind == "ai"),
            assistantFailure: message.serverID.flatMap {
                coordinator.assistantFailure(messageID: $0)
            },
            isMine: isMine,
            showsSenderName: !isMine && isFamilyOrGroup,
            isRead: MessagePresentation.isRead(
                message, othersReadUpTo: chat?.othersReadUpTo ?? 0, isFamilyOrGroup: isFamilyOrGroup),
            // Reply from a row is the composer below: whatever the row, a
            // reply from this surface answers the root.
            onReply: { composerFocused = true },
            // Edit borrows the reply field, as in the chat (#213).
            onEdit: { beginEdit(serverID: message.serverID, body: message.body) },
            onReport: {
                reportTarget = ReportTarget(
                    senderID: message.senderID,
                    senderName: memberNames[message.senderID] ?? String(localized: "Someone"),
                    messageID: message.serverID)
            },
            onReportAssistant: {
                if let serverID = message.serverID {
                    assistantReportTarget = AssistantReportTarget(
                        messageID: serverID, isPrivateThread: chat?.kind == "ai")
                }
            },
            onBlockFailed: {
                composerNotice = String(localized: "Couldn't change that right now. Try again.")
            },
            isAssistantChat: chat?.kind == "ai",
            isHiddenByBlock: isHiddenByBlock(message),
            isRevealed: revealed.contains(message.localID),
            onReveal: { revealed.insert(message.localID) },
            isReplyQuoteRevealed: revealedQuotes.contains("\(message.localID)#reply"),
            isParentQuoteRevealed: revealedQuotes.contains("\(message.localID)#parent"),
            onRevealQuote: { isReply in
                revealedQuotes.insert(isReply ? "\(message.localID)#reply" : "\(message.localID)#parent")
            },
            onTapQuote: { jump(to: $0, proxy: proxy) },
            onTapMention: { openMember($0) },
            onOpenAttachment: { open($0, of: message) },
            onAttachmentAction: { attachment, action in
                macAttachment(action, on: attachment, of: message)
            },
            memberCount: familyMemberCount,
            onAddFact: FamilyFacts.offers(
                message,
                myID: currentUserID,
                serverFacts: AppSettings.assistantFacts,
                isOwner: session.isOwner,
                editors: session.family?.aiFactsEditors ?? "owner")
                ? { addingFact = FamilyFactDraft(message: message.body) }
                : nil)
        #else
        MessageBubbleView(
            message: message,
            isMine: isMine,
            isStreaming: coordinator.isAwaitingAssistant(
                message, isAssistantChat: chat?.kind == "ai"),
            assistantFailure: message.serverID.flatMap {
                coordinator.assistantFailure(messageID: $0)
            },
            showsSenderName: !isMine && isFamilyOrGroup,
            senderName: memberNames[message.senderID],
            senderID: message.senderID,
            senderAvatarVersion: avatarVersions[message.senderID] ?? 0,
            isRead: MessagePresentation.isRead(
                message, othersReadUpTo: chat?.othersReadUpTo ?? 0, isFamilyOrGroup: isFamilyOrGroup),
            reactionChips: MessagePresentation.reactionChips(
                message.reactions, currentUserID: currentUserID),
            reactionDetails: MessagePresentation.reactionDetails(
                message.reactions,
                names: memberNames,
                currentUserID: currentUserID,
                blockedUserIDs: coordinator.blockedUserIDs),
            avatarVersions: avatarVersions,
            memberNames: memberNames,
            currentUserID: currentUserID,
            onTapQuote: { jump(to: $0, proxy: proxy) },
            onTapMention: { openMember($0) },
            onOpenAttachment: { open($0, of: message) },
            onVote: { optionID in
                Task { await coordinator.vote(localID: message.localID, optionID: optionID) }
            },
            onClosePoll: {
                Task { await coordinator.closePoll(localID: message.localID) }
            },
            memberCount: familyMemberCount,
            // "Tap to retry" under a failed reply, which did nothing here.
            onRetry: { coordinator.retry(localID: message.localID) },
            onDelete: { coordinator.deleteLocalMessage(localID: message.localID) },
            onToggleReaction: { emoji in
                Task { await coordinator.toggleReaction(localID: message.localID, emoji: emoji) }
            },
            onLongPress: { openMenu(for: message) },
            publishesAnchor: menuID == message.localID,
            blockedUserIDs: coordinator.blockedUserIDs,
            isHiddenByBlock: isHiddenByBlock(message),
            isRevealed: revealed.contains(message.localID),
            onReveal: { revealed.insert(message.localID) },
            isReplyQuoteRevealed: revealedQuotes.contains("\(message.localID)#reply"),
            isParentQuoteRevealed: revealedQuotes.contains("\(message.localID)#parent"),
            onRevealQuote: { level in
                revealedQuotes.insert(
                    level == .reply ? "\(message.localID)#reply" : "\(message.localID)#parent")
            })
        #endif
    }

    /// Photos and videos open in the viewer, paged through the message's
    /// media exactly as in the chat — the phone's sheet, the Mac's own
    /// resizable window. A file opens in Quick Look on the phone and in its
    /// own app on the Mac, as in the chat (#138, #183).
    private func open(_ attachment: AttachmentDTO, of message: MessageSnapshot) {
        // A sticker is not a page of the photo viewer (StickerViewer).
        if MessagePresentation.isSticker(message) {
            viewingSticker = attachment
            return
        }
        guard !attachment.isFile else {
            #if os(macOS)
            macAttachment(.open, on: attachment, of: message)
            #else
            Task {
                guard let url = await coordinator.localFileURL(for: attachment) else {
                    composerNotice = String(localized: "Couldn't download that file.")
                    return
                }
                previewedFile = url
            }
            #endif
            return
        }
        // A video message's "Open Full Screen" (#79, S5.4): whatever plays
        // in place lets go before the viewer plays it.
        if MessagePresentation.isRoundVideo(message) { NowPlaying.shared.pauseAll() }
        let media = AttachmentAlbum.media(of: message.attachments)
        guard !media.isEmpty else { return }
        let index = media.firstIndex { $0.id == attachment.id } ?? 0
        let album = AttachmentAlbum(items: media, index: index, sentAt: message.createdAt)
        #if os(macOS)
        openWindow(id: MacWindow.attachment, value: album)
        #else
        viewingAlbum = album
        #endif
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

    /// What the strip offers for the prefix being typed: never the reader
    /// themself, never the blocked, and never the assistant — which is not
    /// in the roster and has its own button.
    private func mentionCandidates(matching query: String) -> [MentionDTO] {
        MemberMentions.candidates(
            in: mentionRoster, matching: query,
            excluding: coordinator.blockedUserIDs.union([currentUserID]))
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
                if let onOpenChat {
                    onOpenChat(chatID)
                } else {
                    session.pendingPushRoute = .chat(chatID)
                }
            } catch {
                composerNotice = ChatSyncCoordinator.openChatFailure(error)
            }
        }
    }

    // MARK: - The composer

    private var canSend: Bool {
        root != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isFamilyOrGroup, let query = MemberMentions.query(in: draft) {
                let candidates = mentionCandidates(matching: query)
                if !candidates.isEmpty {
                    MentionSuggestions(candidates: candidates) { name in
                        draft = MemberMentions.accept(draft: draft, name: name)
                    }
                }
            }
            if let composerNotice {
                Text(composerNotice)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            if composerNotice == nil, let confirmation {
                Label(confirmation, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            if editTarget != nil {
                editBanner
            }
            #if os(macOS)
            if let savedFile {
                MacSavedNotice(url: savedFile)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .task(id: savedFile) {
                        try? await Task.sleep(for: .seconds(8))
                        if self.savedFile == savedFile { self.savedFile = nil }
                    }
            }
            #endif
            composerRow
        }
    }

    /// The chat's own rule (`StickerDoor`): wherever a message can be
    /// written, a thread in the assistant's chat included — and with a
    /// root to answer.
    private var showsStickers: Bool {
        // Not while a reply is being rewritten: a sticker is a new message.
        if editTarget != nil { return false }
        return stickerDoor != .absent && root != nil
    }

    private var stickerDoor: StickerDoor {
        StickerDoor.of(
            offersStickers: AppSettings.offersStickers,
            chatKind: chat?.kind,
            hasAssistant: AppSettings.assistantUserID != nil,
            processor: AppSettings.assistantProcessor,
            agreedAt: session.assistantConsentAt)
    }

    /// The row's sizes — the chat composer's own on each platform, so the
    /// capsule, the sticker glyph and the Send disc are the ones people
    /// already know (#106). Scaled on the phone, as the chat's are.
    #if os(macOS)
    private let control: CGFloat = 24
    private let sendGlyph: CGFloat = 22
    private let stickerGlyph: CGFloat = 16
    private let fieldGlyph: CGFloat = 24
    #else
    @ScaledMetric(relativeTo: .body) private var control: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var sendGlyph: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var stickerGlyph: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var fieldGlyph: CGFloat = 30
    #endif

    /// The thread's row (#106, docs/composer-and-wide-layout-2026-10-20.md,
    /// 2.1): the chat composer's capsule with the sticker glyph inside it at
    /// the trailing edge, and the chat's Send disc — disabled while the
    /// draft is blank. No paperclip and no microphone: a thread has neither
    /// an attach menu nor a recorder (#79, S1.3), and that is unchanged.
    /// It used to be a bare 22-pt arrow beside a plain field, with the
    /// sticker button in front of it — a second product inside the first.
    private var composerRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            replyField
            sendButton
        }
        #if os(macOS)
        // The Mac chat's box around the whole row, its focus ring with it.
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.appSecondaryFill.opacity(0.5)))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(composerFocused ? Color.accentColor.opacity(0.6) : .clear))
        .padding(12)
        #else
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        #endif
    }

    /// The field, with the sticker glyph inside it.
    @ViewBuilder
    private var replyField: some View {
        #if os(macOS)
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Reply in thread", text: emojiTyping.binding($draft), axis: .vertical)
                .proseTextEntry()
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .font(.body)
                .focused($composerFocused)
                // Return sends on the Mac, as in the chat; every modified
                // Return is a new line (#95, MacNewLineKeys).
                .onSubmit(send)
                .frame(minHeight: control)
            if showsStickers {
                stickerGlyphButton
            }
        }
        #else
        TextField("Reply in thread", text: emojiTyping.binding($draft), axis: .vertical)
            .proseTextEntry()
            .lineLimit(1...5)
            .textFieldStyle(.plain)
            .focused($composerFocused)
            // The chat's keys (#106, 2.3): a HARDWARE Return sends and
            // Shift+Return breaks the line. It arrives as the field's submit
            // (HardwareReturn) — the on-screen keyboard's Return never
            // submits a multi-line field, and stays a new line.
            .onSubmit { hardwareReturn() }
            .background(ReturnKeyCommands(active: composerFocused) {
                if let extended = HardwareReturn.appendingLine(to: draft) { draft = extended }
            })
            .padding(.leading, 12)
            .padding(.trailing, ComposerRow.trailingInset(
                glyphs: showsStickers ? 1 : 0, glyphWidth: fieldGlyph, spacing: 2,
                endInset: 6, bareInset: 12))
            .padding(.vertical, 7)
            .composerFieldBackground()
            .overlay(alignment: .bottomTrailing) {
                if showsStickers {
                    stickerGlyphButton
                        .padding(.trailing, 6)
                }
            }
        #endif
    }

    /// A sticker answers from here as words do (docs/protocol.md, "Sending
    /// one": "It may be a reply, which is how one answers something" — and
    /// a thread is nothing but replies). Without it, answering a chain with
    /// a sticker meant leaving the chain, arming a reply in the chat and
    /// sending from there.
    private var stickerGlyphButton: some View {
        StickerComposerButton(
            side: control, glyph: stickerGlyph, width: fieldGlyph,
            hitOverhang: ComposerRow.targetOverhang(side: fieldGlyph)
        ) { item in
            sendSticker(item)
        }
    }

    /// The chat's Send disc: the same glyph, size and tint, dimmed while
    /// there is nothing to send.
    private var sendButton: some View {
        Button(action: send) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: sendGlyph))
                .foregroundStyle(canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: control, height: control)
                #if os(macOS)
                .contentShape(Rectangle())
                #else
                .contentShape(Rectangle().inset(by: -ComposerRow.targetOverhang(side: control)))
                #endif
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        #if !os(macOS)
        // A hardware keyboard's ⌘↩ on iPhone and iPad, as in the chat. On
        // the Mac ⌘↩ is a new line, as every modified Return is (#95), and
        // Return alone already sends through `onSubmit`.
        .keyboardShortcut(.return, modifiers: .command)
        #endif
        .accessibilityLabel(Text("Send"))
    }

    #if !os(macOS)
    /// A hardware Return in the reply field — the chat's rule with this
    /// sheet's Send for the slot (`ComposerRow.threadHardwareReturn`). The
    /// submit took the focus; it is given back, as in the chat.
    private func hardwareReturn() {
        // A Shift+Return the key command saw: a line, never a send.
        if ReturnKeyCommands.takeShiftReturn() {
            if let extended = HardwareReturn.appendingLine(to: draft) { draft = extended }
            composerFocused = true
            return
        }
        let held = HardwareReturn.held()
        switch ComposerRow.threadHardwareReturn(
            shift: held.shift, option: held.option, command: held.command, control: held.control,
            canSend: canSend) {
        case .activateSlot:
            send()
        case .newLine:
            if let extended = HardwareReturn.appendingLine(to: draft) { draft = extended }
        case .nothing, .shortcut:
            break
        }
        composerFocused = true
    }
    #endif

    /// A reply to the ROOT, whatever the reader was looking at — the
    /// iMessage rule, and the one that keeps the root's count honest
    /// (protocol.md, "Answering from the thread").
    private func send() {
        guard let root, canSend else { return }
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editTarget {
            submitEdit(editTarget, body: body)
            return
        }
        guard coordinator.send(
            body: body, in: chatID, replyTo: rootQuote(root),
            mentions: resolvedMentions(in: body)) != nil
        else { return }
        draft = ""
        composerNotice = nil
    }

    /// The quote every send from this surface carries: the root.
    private func rootQuote(_ root: MessageEntity) -> ReplyToDTO {
        ReplyToDTO(
            messageID: root.serverID ?? rootID,
            senderID: root.senderID,
            // Cut exactly as the server will, so the bubble and its ack agree.
            excerpt: ReplyToSnapshot.excerpt(of: root.body))
    }

    /// A sticker, answering the ROOT like everything else sent from here.
    /// The draft is NOT touched: a sticker is its own message, and words
    /// already typed are still going to be sent as words.
    ///
    /// In a thread of the assistant's chat it goes through the consent
    /// question first, as it does in that chat's own composer — never
    /// around it.
    private func sendSticker(_ item: PackItemSnapshot) {
        guard let root else { return }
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
        let quote = rootQuote(root)
        Task {
            guard await coordinator.sendSticker(item, replyTo: quote, in: chatID) != nil else {
                composerNotice = String(
                    localized: "Couldn't send that sticker. Check your connection and try again.")
                return
            }
            composerNotice = nil
        }
    }

    #if os(iOS)
    // MARK: - The message menu (#211)

    /// Open a row's menu — on what the chat opens it on, and never on a
    /// row hidden by a block: Copy and Share would hand over what the
    /// placeholder is there to keep back. Reveal is a tap.
    private func openMenu(for message: MessageSnapshot) {
        guard message.serverID != nil || message.state == .failed else { return }
        guard !isHiddenByBlock(message) || revealed.contains(message.localID) else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.25)) {
            menuID = message.localID
        }
    }

    private func dismissMenu() {
        withAnimation(.spring(duration: 0.3, bounce: 0.25)) {
            menuID = nil
        }
        // Every menu opens on its first page.
        menuPage = .main
    }

    /// The chat's floating panels over the pressed row: Retry and Delete
    /// for a reply that failed, the reactions and the actions for any
    /// other.
    private func menuOverlay(anchors: [String: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let localID = menuID,
                   let message = rows.first(where: { $0.localID == localID }),
                   let anchor = anchors[localID] {
                    Color.black.opacity(0.2)
                        .ignoresSafeArea()
                        .onTapGesture { dismissMenu() }
                        .transition(.opacity)
                    let rect = proxy[anchor]
                    if message.state == .failed {
                        let maxWidth = FloatingMenuLayout.panelMaxWidth(in: proxy)
                        let maxHeight = FloatingMenuLayout.panelMaxHeight(in: proxy)
                        FloatingMenuLayout.place(
                            size: FailedMessageMenu.size(
                                typeSize: typeSize, maxWidth: maxWidth, maxHeight: maxHeight),
                            over: rect, in: proxy
                        ) {
                            FailedMessageMenu(
                                onRetry: {
                                    coordinator.retry(localID: localID)
                                    dismissMenu()
                                },
                                onDelete: {
                                    coordinator.deleteLocalMessage(localID: localID)
                                    dismissMenu()
                                },
                                maxWidth: maxWidth,
                                maxHeight: maxHeight)
                        }
                    } else if message.serverID != nil {
                        menuPanels(for: message, over: rect, in: proxy)
                    }
                }
            }
            .floatingMenuAccessibility(isOpen: menuID != nil) { dismissMenu() }
        }
    }

    /// The capsule above the row and the actions under it — the chat's,
    /// less what a thread has no use for: View Thread (this is it) and the
    /// call-back row.
    @ViewBuilder
    private func menuPanels(
        for message: MessageEntity, over rect: CGRect, in proxy: GeometryProxy
    ) -> some View {
        let localID = message.localID
        let snapshot = MessageSnapshot(message)
        let mine = message.reactionList.first { $0.userID == currentUserID }?.emoji
        let extras = ReactionRecents.Account.current
            .map { ReactionUsage().quickExtras(for: $0) } ?? []
        let emojis = MessagePresentation.capsuleEmojis(mine: mine, extras: extras)
        let capsuleWidth = proxy.size.width - FloatingMenuLayout.margin * 2
        let capsuleSize = ReactionCapsule.size(emojiCount: emojis.count, maxWidth: capsuleWidth)
        FloatingMenuLayout.place(size: capsuleSize, over: rect, in: proxy) {
            ReactionCapsule(
                emojis: emojis,
                selected: mine,
                maxWidth: capsuleWidth,
                onPick: { emoji in
                    Task {
                        await coordinator.toggleReaction(localID: localID, emoji: emoji, countsUse: true)
                    }
                    dismissMenu()
                },
                onMore: {
                    dismissMenu()
                    if let account = ReactionRecents.Account.current {
                        fullPickerDetent = .medium
                        fullPickerTarget = ThreadReactionTarget(localID: localID, account: account)
                    }
                })
        }
        let isAssistantChat = chat?.kind == "ai"
        let canEdit = MessagePresentation.offersEdit(snapshot, currentUserID: currentUserID)
        let isRound = MessagePresentation.isRoundVideo(snapshot)
        let canCopy = !message.body.isEmpty
        let isOther = message.senderID != currentUserID
        let isAssistantSender = isAssistantChat || message.senderID == AppSettings.assistantUserID
        let canReportMember = SafetyRules.canReportMember(
            senderID: message.senderID, currentUserID: currentUserID,
            isAssistant: isAssistantSender, hasServerID: true)
        let canReportAssistant = SafetyRules.canReportAssistant(
            senderID: message.senderID, currentUserID: currentUserID,
            isAssistant: isAssistantSender, hasServerID: true)
        let canReport = canReportMember || canReportAssistant
        let blockState: MessageContextMenu.BlockState? = (isOther && !isAssistantSender)
            ? (coordinator.blockedUserIDs.contains(message.senderID) ? .blocked : .notBlocked)
            : nil
        let isRecording = MessagePresentation.isRecordingMessage(snapshot)
        let isVoice = MessagePresentation.isVoiceMessage(snapshot)
        let attachment = message.attachmentSnapshot
        let transcriptRow: TranscriptStore.MenuRow? = isRecording
            ? attachment.flatMap { recordingTranscriptRow(for: $0, message: message) }
            : nil
        let canAddFact = FamilyFacts.offers(
            snapshot,
            myID: currentUserID,
            serverFacts: AppSettings.assistantFacts,
            isOwner: session.isOwner,
            editors: session.family?.aiFactsEditors ?? "owner")
        let attachments = message.attachmentList
        let photoChoices = isRecording ? [] : AttachmentSaving.choices(attachments, to: .photos)
        let fileChoices = AttachmentSaving.choices(attachments, to: .files)
        let canShare = !message.body.isEmpty || AttachmentSaving.shareTarget(attachments) != nil
        // ONE set of values for the size call and the menu: out of step,
        // the overlay places one menu and draws another.
        let maxWidth = FloatingMenuLayout.panelMaxWidth(in: proxy)
        let menuMaxHeight = FloatingMenuLayout.menuMaxHeight(capsule: capsuleSize, over: rect, in: proxy)
        let menuSize = MessageContextMenu.size(
            canReply: true,
            canViewThread: false,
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
                menu: menuSize, capsule: capsuleSize, over: rect, in: proxy)
        ) {
            MessageContextMenu(
                // Whatever the row, a reply from this sheet answers the
                // root: Reply is the field below.
                onReply: {
                    dismissMenu()
                    composerFocused = true
                },
                onEdit: {
                    dismissMenu()
                    beginEdit(serverID: message.serverID, body: message.body)
                },
                onCopy: {
                    UIPasteboard.general.string = message.body
                    dismissMenu()
                },
                onShare: {
                    dismissMenu()
                    share(message)
                },
                onOpenFullScreen: {
                    dismissMenu()
                    if let attachment { open(attachment, of: snapshot) }
                },
                canReply: true,
                canViewThread: false,
                canOpenFullScreen: isRound,
                isRecording: isRecording,
                transcriptRow: transcriptRow,
                offersSpeed: isVoice,
                speedLabel: VoicePlaybackSpeed.shared.label,
                onTranscript: {
                    dismissMenu()
                    if let attachment, let transcriptRow {
                        attachmentStore?.transcripts.performMenuRow(transcriptRow, for: attachment.id)
                    }
                },
                onSpeed: { VoicePlaybackSpeed.shared.cycle() },
                photoChoices: photoChoices,
                fileChoices: fileChoices,
                onSave: { choice, destination in
                    dismissMenu()
                    save(choice.attachment, to: destination, of: message)
                },
                canShare: canShare,
                canEdit: canEdit,
                canCopy: canCopy,
                canAddFact: canAddFact,
                onAddFact: {
                    dismissMenu()
                    addingFact = FamilyFactDraft(message: message.body)
                },
                canReport: canReport,
                reportsAssistant: canReportAssistant,
                blockState: blockState,
                onReport: {
                    dismissMenu()
                    if canReportAssistant, let serverID = message.serverID {
                        assistantReportTarget = AssistantReportTarget(
                            messageID: serverID, isPrivateThread: isAssistantChat)
                        return
                    }
                    reportTarget = ReportTarget(
                        senderID: message.senderID,
                        senderName: memberNames[message.senderID] ?? String(localized: "Someone"),
                        messageID: message.serverID)
                },
                onBlock: {
                    dismissMenu()
                    let userID = message.senderID
                    Task {
                        if !(await coordinator.block(userID: userID)) {
                            composerNotice = ConversationView.blockFailedNotice
                        }
                    }
                },
                onUnblock: {
                    dismissMenu()
                    let userID = message.senderID
                    Task {
                        if !(await coordinator.unblock(userID: userID)) {
                            composerNotice = ConversationView.blockFailedNotice
                        }
                    }
                },
                page: menuPage,
                onPage: { menuPage = $0 },
                maxWidth: maxWidth,
                maxHeight: menuMaxHeight)
        }
    }

    /// What the menu offers for a recording's text — the chat's door.
    private func recordingTranscriptRow(
        for attachment: AttachmentDTO, message: MessageEntity
    ) -> TranscriptStore.MenuRow? {
        guard let attachmentStore else { return nil }
        let subject = TranscriptSubject(
            chatID: message.chatID, messageID: message.serverID, senderID: message.senderID)
        let door = TranscriptSection.door(
            attachment: attachment, subject: subject, session: session, coordinator: coordinator)
        return attachmentStore.transcripts.menuRow(for: attachment.id, door: door)
    }

    /// Words alone, or the file with its caption — the chat's Share.
    private func share(_ message: MessageEntity) {
        guard let attachment = AttachmentSaving.shareTarget(message.attachmentList) else {
            shareItems = ThreadShareItems(items: [message.body])
            return
        }
        let caption = message.body
        Task {
            guard let url = await coordinator.localFileURL(for: attachment) else {
                composerNotice = String(localized: "Couldn't download that to share.")
                return
            }
            var items: [Any] = [url]
            if !caption.isEmpty { items.append(caption) }
            shareItems = ThreadShareItems(items: items)
        }
    }

    /// Save one attachment from the menu, as the chat does (#138).
    private func save(
        _ attachment: AttachmentDTO, to destination: AttachmentSaving.Destination, of message: MessageEntity
    ) {
        let name = AttachmentSaving.fileName(
            for: attachment, in: message.attachmentList, sentAt: message.createdAt)
        Task {
            guard let url = await coordinator.localFileURL(for: attachment, named: name) else {
                composerNotice = AttachmentExport.Outcome.notDownloaded.message
                return
            }
            switch destination {
            case .photos:
                let outcome = await AttachmentExport.saveToPhotos(fileAt: url, attachment: attachment)
                switch outcome {
                case .savedToPhotos, .savedToFiles:
                    confirm(outcome.message)
                case .photosDenied, .notDownloaded, .failed:
                    composerNotice = outcome.message
                }
            case .files:
                exportFile = ThreadExportFile(url: url)
            }
        }
    }

    #endif

    /// Scroll to the quoted row and tint it. Every row of a chain is drawn
    /// here, so a quote of one is always reachable; a quote of something
    /// outside the chain does nothing, its excerpt already on screen.
    private func jump(to serverID: Int64, proxy: ScrollViewProxy) {
        guard let target = rows.first(where: { $0.serverID == serverID }) else { return }
        let localID = target.localID
        withAnimation { proxy.scrollTo(localID, anchor: .center) }
        highlightedID = localID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if highlightedID == localID { highlightedID = nil }
        }
    }

    /// Borrow the reply field to rewrite a reply — the chat's own way.
    private func beginEdit(serverID: Int64?, body: String) {
        guard let serverID else { return }
        withAnimation(.spring(duration: 0.25)) {
            editTarget = ThreadEditTarget(messageID: serverID, original: draft)
        }
        draft = body
        composerNotice = nil
        composerFocused = true
    }

    private func cancelEdit() {
        let restored = editTarget?.original ?? ""
        withAnimation(.spring(duration: 0.25)) {
            editTarget = nil
        }
        draft = restored
        composerNotice = nil
    }

    /// The field goes back to what it held only once the server has the
    /// edit; a refusal is said, with the words left to fix.
    private func submitEdit(_ target: ThreadEditTarget, body: String) {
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
            draft = target.original
        }
    }

    /// "Editing message" above the field, with the way out.
    private var editBanner: some View {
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
                    .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel editing")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// A report closes its sheet at once; this says how it went.
    private func reportOutcome(sent: Bool) {
        if sent {
            confirm(String(localized: "Report sent."))
        } else {
            composerNotice = String(localized: "Couldn't send the report. Try again.")
        }
    }

    /// Something that worked, said for a moment.
    private func confirm(_ message: String) {
        composerNotice = nil
        confirmation = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if confirmation == message { confirmation = nil }
        }
    }
}
