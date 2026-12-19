//
//  ReactionPickerOverlay.swift
//  FamilyConnect
//
//  The pieces of the Tapback-style floating reaction picker. Bubbles
//  publish their frames through `BubbleAnchorKey` (localID → bounds
//  anchor); ConversationView reads the pressed bubble's anchor in an
//  `overlayPreferenceValue` and floats one of the two menus here over a
//  dimmed scrim, clamped to the screen and growing out of the bubble.
//
//  Two menus because the long-press gates are disjoint (a failed message
//  never has a server id, and reacting needs one):
//
//    ReactionCapsule    the quick-emoji row + "+" for the full picker —
//                       messages the server knows
//    FailedMessageMenu  Retry / Delete — failed local messages
//
//  Both expose their exact size as statics (fixed per-item frames, no
//  measurement pass) so the overlay can place and clamp them before the
//  first layout — a measured size would land a frame late and jump. The
//  capsule's width is also limited to the screen's (#135), and its emoji
//  scroll inside it when there are more than fit.
//

// iOS only — the Mac has its own views (MacViews/).
#if os(iOS)

import SwiftUI

/// localID → bubble bounds, merged across all visible bubbles. Only the
/// pressed bubble's entry is ever read, so lazily-recycled rows dropping
/// out of the dictionary is fine.
nonisolated struct BubbleAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Where the floating panels go against a pressed bubble — the
/// conversation's and the thread's, which must not drift apart (#211).
@MainActor
enum FloatingMenuLayout {
    /// The gap a floating menu keeps from the screen's edges. Named
    /// because the capsule's width is limited by it BEFORE `place`
    /// places it (#135) — the horizontal clamp there assumes a menu that
    /// fits between the two margins.
    static let margin: CGFloat = 8

    /// Places one floating menu of a known size against the pressed
    /// bubble's rect: above it (below when the bubble hugs the top
    /// edge), centered on it but clamped inside the horizontal bounds,
    /// and springing out of the nearest point of the bubble.
    /// `atCenterY` overrides the default placement for a panel that has
    /// to be positioned relative to another one (see menuCenterY).
    static func place<Content: View>(
        size: CGSize,
        over rect: CGRect,
        in proxy: GeometryProxy,
        atCenterY explicitY: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let placeBelow = explicitY != nil
            ? explicitY! > rect.midY
            : rect.minY - size.height - margin < proxy.safeAreaInsets.top + margin
        let x = min(max(rect.midX, size.width / 2 + margin), proxy.size.width - size.width / 2 - margin)
        let y = explicitY ?? panelCenterY(size: size, over: rect, in: proxy)
        // The unit point of the menu nearest the bubble: the scale grows
        // from there, so the menu sprouts out of the bubble even after
        // the horizontal clamp shifted it.
        let anchorX = min(max((rect.midX - (x - size.width / 2)) / size.width, 0), 1)
        return content()
            .transition(
                .scale(scale: 0.1, anchor: UnitPoint(x: anchorX, y: placeBelow ? 0 : 1))
                    .combined(with: .opacity))
            .position(x: x, y: y)
    }

    /// Vertical centre of a panel placed against the bubble: above it,
    /// below it when the bubble hugs the top edge, and never past the
    /// bottom of the viewport.
    static func panelCenterY(size: CGSize, over rect: CGRect, in proxy: GeometryProxy) -> CGFloat {
        let placeBelow = rect.minY - size.height - margin < proxy.safeAreaInsets.top + margin
        return placeBelow
            ? min(rect.maxY + margin + size.height / 2, proxy.size.height - size.height / 2 - margin)
            : rect.minY - margin - size.height / 2
    }

    /// Vertical centre of the action menu: under the bubble, but never
    /// overlapping the capsule. A bubble taller than the viewport pins
    /// BOTH panels against the same edge — the menu is drawn second, so
    /// without this it would simply cover the capsule and take the
    /// reactions with it. Stack under the capsule when there is room,
    /// otherwise above it.
    static func menuCenterY(
        menu: CGSize,
        capsule: CGSize,
        over rect: CGRect,
        in proxy: GeometryProxy
    ) -> CGFloat {
        let gap: CGFloat = 8
        let capsuleCenter = panelCenterY(size: capsule, over: rect, in: proxy)
        let capsuleTop = capsuleCenter - capsule.height / 2
        let capsuleBottom = capsuleCenter + capsule.height / 2
        let preferred = min(
            rect.maxY + margin + menu.height / 2,
            proxy.size.height - menu.height / 2 - margin)
        let overlaps = preferred - menu.height / 2 < capsuleBottom + gap
            && preferred + menu.height / 2 > capsuleTop - gap
        guard overlaps else { return preferred }
        if capsuleBottom + gap + menu.height <= proxy.size.height - margin {
            return capsuleBottom + gap + menu.height / 2
        }
        return max(margin + menu.height / 2, capsuleTop - gap - menu.height / 2)
    }
}

/// The floating quick-reaction capsule: the quick set, the reader's
/// habits and their current reaction when it is none of those, so it can
/// be tapped off (`MessagePresentation.capsuleEmojis`), then "+" for the
/// full picker. The parent owns dismissal.
struct ReactionCapsule: View {
    /// The emoji to offer, in order.
    let emojis: [String]
    /// My current reaction, highlighted (tap = remove).
    let selected: String?
    /// The widest the capsule may be: the screen less its margins. The
    /// SAME value the parent gave `size(emojiCount:maxWidth:)`, so the
    /// capsule is drawn at the size it was placed for.
    var maxWidth: CGFloat = .infinity
    let onPick: (String) -> Void
    let onMore: () -> Void

    private static let itemSide: CGFloat = 40
    private static let itemSpacing: CGFloat = 2
    private static let capsulePadding: CGFloat = 6

    /// The width `emojiCount` emoji and the "+" item take side by side —
    /// every item has a fixed frame, so this is arithmetic, not layout.
    private static func naturalWidth(emojiCount: Int) -> CGFloat {
        let items = CGFloat(emojiCount + 1)
        return items * itemSide + (items - 1) * itemSpacing + capsulePadding * 2
    }

    /// Exact rendered size for `emojiCount` emoji plus the "+" item, no
    /// wider than `maxWidth`.
    ///
    /// The quick set alone always fitted a phone; with the reader's habits
    /// (#135) there can be eleven emoji, which do not. Past `maxWidth` the
    /// capsule stops growing and its emoji scroll instead — but it never
    /// shrinks below one emoji and the "+", so a degenerate width cannot
    /// produce a capsule with nothing in it.
    static func size(emojiCount: Int, maxWidth: CGFloat = .infinity) -> CGSize {
        CGSize(
            width: min(
                naturalWidth(emojiCount: emojiCount),
                max(maxWidth, naturalWidth(emojiCount: 1))),
            height: itemSide + capsulePadding * 2)
    }

    /// Whether `emojiCount` emoji have to scroll at this width. When they
    /// do not, the capsule is the plain row it always was.
    static func scrolls(emojiCount: Int, maxWidth: CGFloat) -> Bool {
        size(emojiCount: emojiCount, maxWidth: maxWidth).width < naturalWidth(emojiCount: emojiCount)
    }

    var body: some View {
        HStack(spacing: Self.itemSpacing) {
            if Self.scrolls(emojiCount: emojis.count, maxWidth: maxWidth) {
                // Only the emoji scroll. "+" stays at the trailing edge:
                // it is the way to every other emoji, and must not be
                // something to scroll to first.
                ScrollViewReader { scroller in
                    ScrollView(.horizontal) {
                        emojiRow
                    }
                    .scrollIndicators(.hidden)
                    // The row's own rounded ends, or a glyph passing under
                    // the capsule's curve would be cut square.
                    .clipShape(Capsule())
                    .onAppear {
                        // My reaction can be the LAST item; it is on show
                        // so that it can be tapped off, so bring it in.
                        if let selected, emojis.contains(selected) {
                            scroller.scrollTo(selected, anchor: .trailing)
                        }
                    }
                }
            } else {
                emojiRow
            }
            Button {
                onMore()
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.itemSide, height: Self.itemSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More reactions")
        }
        .padding(Self.capsulePadding)
        .frame(width: Self.size(emojiCount: emojis.count, maxWidth: maxWidth).width)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    private var emojiRow: some View {
        HStack(spacing: Self.itemSpacing) {
            ForEach(emojis, id: \.self) { emoji in
                Button {
                    onPick(emoji)
                } label: {
                    Text(emoji)
                        .font(.system(size: 26))
                        .frame(width: Self.itemSide, height: Self.itemSide)
                        .background {
                            if selected == emoji {
                                Circle().fill(.tint.opacity(0.2))
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(emoji)
                .id(emoji)
            }
        }
    }
}

/// UIActivityViewController in SwiftUI clothing. ShareLink would do for
/// a link, but this shares plain message text from a `.sheet(item:)`
/// rather than from a button the user taps directly.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    init(text: String) {
        items = [text]
    }

    /// A file (and optionally its caption). A URL is what lets the sheet
    /// offer "Save to Files", AirDrop and every document app — sharing an
    /// attachment as a UIImage would strip it back to pixels.
    init(items: [Any]) {
        self.items = items
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The actions under the bubble, beside the reaction capsule above it.
/// All three are local — the message text is already in hand, and Reply
/// only primes the composer — so none waits on the network. The parent
/// owns dismissal.
struct MessageContextMenu: View {
    let onReply: () -> Void
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onShare: () -> Void
    /// Open the chain this message belongs to (docs/protocol.md, "Threads").
    var onViewThread: () -> Void = {}
    /// The existing viewer, with scrubbing — offered on a video message,
    /// which a tap plays in place instead (#79, S5.4).
    var onOpenFullScreen: () -> Void = {}
    /// Reply needs a server id to quote, so it is hidden on a message that
    /// has not been acked yet rather than shown and doing nothing. The
    /// menu's height follows, since the overlay places it by size.
    var canReply: Bool = true
    /// A message that is in a chain — a reply, or a root somebody answered.
    var canViewThread: Bool = false
    /// The message is a video message (`MessagePresentation.isRoundVideo`).
    var canOpenFullScreen: Bool = false
    /// The message IS a recording — a voice message or a video message
    /// (`MessagePresentation.isRecordingMessage`, #79): no Copy, no Edit and
    /// no Share, which have no text or nothing more to act on; "Save to
    /// Files" puts the recording itself where the person wants it.
    var isRecording: Bool = false
    /// Show text / Hide text for the recording, when the transcript door
    /// offers it (`TranscriptStore.menuRow`).
    var transcriptRow: TranscriptStore.MenuRow? = nil
    /// A voice message: Playback speed, with the device's speed beside it.
    var offersSpeed: Bool = false
    var speedLabel: String = ""
    var onTranscript: () -> Void = {}
    /// Moves round 1× → 1.5× → 2×; the menu stays open to show it.
    var onSpeed: () -> Void = {}
    /// What the message's save rows act on (#138, `AttachmentSaving`):
    /// the attachments Photos takes, and the ones with a file at all. One
    /// saves at a tap; several open the save page, which lists them so the
    /// person picks one. A recording's Save to Files is its one file.
    var photoChoices: [AttachmentSaving.Choice] = []
    var fileChoices: [AttachmentSaving.Choice] = []
    var onSave: (AttachmentSaving.Choice, AttachmentSaving.Destination) -> Void = { _, _ in }
    /// False when there is nothing to hand the share sheet: no words and no
    /// attachment with a file — a location on its own (#138).
    var canShare: Bool = true
    /// Only the author may edit, and only once the message has an id.
    var canEdit: Bool = false
    /// A photo sent without a caption has nothing to copy.
    var canCopy: Bool = true
    /// "Add to Family Facts": the message's words, for somebody who may add
    /// a fact (`FamilyFacts.offersFromMessage`, #166).
    var canAddFact: Bool = false
    var onAddFact: () -> Void = {}
    /// Somebody else's acked message, from a real member. Never the
    /// assistant: its reserved account is deliberately absent from the
    /// roster, so reporting or blocking it would name a non-member and the
    /// server would refuse — a VISIBLE refusal in a feature whose whole
    /// design is that every refusal is aimed at the blocker and looks
    /// innocent.
    var canReport: Bool = false
    /// Whether the Report row reports the ASSISTANT rather than a member —
    /// the LABEL only, deliberately: the row count must not change with it,
    /// because `size(...)` and `body` agree on rows and not on wording
    /// (docs/protocol.md, "Reporting the assistant").
    var reportsAssistant: Bool = false
    /// `nil` when blocking does not apply to this message at all (own, or
    /// the assistant's); otherwise which way the row reads.
    var blockState: BlockState?
    var onReport: () -> Void = {}
    var onBlock: () -> Void = {}
    var onUnblock: () -> Void = {}
    /// Which page to draw, owned by the caller so the panel's placement
    /// and its contents cannot disagree.
    var page: Page = .main
    /// Ask the caller to change pages.
    var onPage: (Page) -> Void = { _ in }

    enum BlockState { case blocked, notBlocked }

    /// The rows this menu draws, in order.
    ///
    /// ONE list, read by both the body and `size`. They used to be
    /// separate — a sum of booleans here and a stack of `if`s there — and
    /// that only added up because Share was UNCONDITIONAL and LAST: the
    /// body emits a `Divider()` after every row except the last, so the
    /// `(n - 1)` hairline term was exact only by that accident. Appending
    /// anything after Share broke it two ways at once, a missing divider
    /// (1pt, invisible) and a stale row count (45pt, not).
    private enum Item: Hashable {
        case reply, thread, showText, hideText, speed, saveToFiles, fullScreen, edit, copy, addFact, share
        case saveToPhotos
        case safety, back, report, block, unblock
        /// A row of the save page: the n-th choice for its destination.
        case saveChoice(Int)
    }

    /// Which page the menu is showing.
    ///
    /// HOISTED to the caller rather than held here, and that is the same
    /// rule the size/initializer pair already follows: the overlay places
    /// the panel from `size(...)` BEFORE this view lays out, so a page it
    /// cannot see is a panel placed for one row count and drawn with
    /// another.
    enum Page: Hashable {
        case main, safety
        /// The save page (#138): which of the message's attachments to save
        /// there, when it has more than one.
        case save(AttachmentSaving.Destination)
    }

    private static func items(
        canReply: Bool, canViewThread: Bool, canOpenFullScreen: Bool, canEdit: Bool,
        canCopy: Bool, canReport: Bool, blockState: BlockState?, page: Page,
        isRecording: Bool = false, transcriptRow: TranscriptStore.MenuRow? = nil,
        offersSpeed: Bool = false, canAddFact: Bool = false,
        canShare: Bool = true, photoTargets: Int = 0, fileTargets: Int = 0
    ) -> [Item] {
        let hasSafety = canReport || blockState != nil
        switch page {
        case .main:
            var items: [Item] = []
            if canReply { items.append(.reply) }
            if canViewThread { items.append(.thread) }
            if isRecording {
                // A recording's menu (#79, the approved design): only what
                // acts on a recording.
                switch transcriptRow {
                case .show: items.append(.showText)
                case .hide: items.append(.hideText)
                case nil: break
                }
                if offersSpeed { items.append(.speed) }
                items.append(.saveToFiles)
                if canOpenFullScreen { items.append(.fullScreen) }
            } else {
                if canOpenFullScreen { items.append(.fullScreen) }
                if canEdit { items.append(.edit) }
                if canCopy { items.append(.copy) }
                if canAddFact { items.append(.addFact) }
                if canShare { items.append(.share) }
                // Saving (#138): every attachment with a file, not only a
                // recording's. Photos first, where Photos takes it — it is
                // where a phone keeps pictures.
                if photoTargets > 0 { items.append(.saveToPhotos) }
                if fileTargets > 0 { items.append(.saveToFiles) }
            }
            if hasSafety { items.append(.safety) }
            return items
        case .save(let destination):
            // `back` first, as on the Safety page.
            let count = destination == .photos ? photoTargets : fileTargets
            return [.back] + (0..<count).map(Item.saveChoice)
        case .safety:
            // `back` first: on a page reached by a tap, the way out is the
            // first thing to find, and it keeps the two destructive rows
            // away from where the finger already was.
            var items: [Item] = [.back]
            if canReport { items.append(.report) }
            switch blockState {
            case .blocked: items.append(.unblock)
            case .notBlocked: items.append(.block)
            case nil: break
            }
            return items
        }
    }

    private static let rowHeight: CGFloat = 44
    private static let menuWidth: CGFloat = 220

    /// Exact rendered size — fixed-height rows and their hairlines. The
    /// overlay needs the size up front to place the menu, BEFORE layout, so
    /// a row the body draws and this does not count mis-places the whole
    /// panel with no error anywhere.
    ///
    /// The main page has at most EIGHT rows: `canEdit` requires the message
    /// to be the reader's own and `canReport`/`blockState` require it not to
    /// be, so Edit can never coexist with Report or Block — and a recording
    /// offers none of Edit, Copy or Share: Reply, View thread, Show text,
    /// then Playback speed (voice) or Open Full Screen (video), Save to Files
    /// and Safety. A photo with words reaches eight: Reply, View thread,
    /// Edit or Safety, Copy, Add to Family Facts, Share, Save to Photos and
    /// Save to Files (#138). The save page is Back and one row per
    /// attachment.
    static func size(
        canReply: Bool,
        canViewThread: Bool = false,
        canOpenFullScreen: Bool = false,
        canEdit: Bool = false,
        canCopy: Bool = true,
        canReport: Bool = false,
        blockState: BlockState? = nil,
        page: Page = .main,
        isRecording: Bool = false,
        transcriptRow: TranscriptStore.MenuRow? = nil,
        offersSpeed: Bool = false,
        canAddFact: Bool = false,
        canShare: Bool = true,
        photoTargets: Int = 0,
        fileTargets: Int = 0
    ) -> CGSize {
        let n = CGFloat(
            items(
                canReply: canReply, canViewThread: canViewThread,
                canOpenFullScreen: canOpenFullScreen, canEdit: canEdit,
                canCopy: canCopy, canReport: canReport, blockState: blockState, page: page,
                isRecording: isRecording, transcriptRow: transcriptRow, offersSpeed: offersSpeed,
                canAddFact: canAddFact, canShare: canShare,
                photoTargets: photoTargets, fileTargets: fileTargets
            ).count)
        return CGSize(width: menuWidth, height: rowHeight * n + (n - 1))
    }

    var body: some View {
        let items = Self.items(
            canReply: canReply, canViewThread: canViewThread,
            canOpenFullScreen: canOpenFullScreen, canEdit: canEdit,
            canCopy: canCopy, canReport: canReport, blockState: blockState, page: page,
            isRecording: isRecording, transcriptRow: transcriptRow, offersSpeed: offersSpeed,
            canAddFact: canAddFact, canShare: canShare,
            photoTargets: photoChoices.count, fileTargets: fileChoices.count)
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                self.row(for: item)
                // BETWEEN adjacent rows only — never after the last, which
                // is what `size`'s `(n - 1)` counts.
                if index < items.count - 1 { Divider() }
            }
        }
        .frame(width: Self.menuWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    /// Titles are BARE — "Report…", "Block", never "Block Anna". The
    /// VStack is a hard 220pt with 16pt padding and a symbol, leaving about
    /// 188pt, and `rowHeight` is a hard 44 so a truncated label cannot
    /// recover onto a second line. A truncated destructive row is the one
    /// place somebody must be certain what they are pressing; the member's
    /// name goes in the confirmation, where there is room.
    @ViewBuilder
    private func row(for item: Item) -> some View {
        switch item {
        case .reply:
            row("Reply", systemImage: "arrowshape.turn.up.left", action: onReply)
        case .thread:
            row("View Thread", systemImage: "text.bubble", action: onViewThread)
        case .showText:
            row("Show Text", systemImage: "text.alignleft", action: onTranscript)
        case .hideText:
            row("Hide Text", systemImage: "text.badge.minus", action: onTranscript)
        case .speed:
            // The value beside the words, where a person looks for it; a tap
            // moves round the cycle and the menu stays to show the new one.
            Button(action: onSpeed) {
                HStack {
                    Label("Playback Speed", systemImage: "gauge.with.dots.needle.67percent")
                    Spacer(minLength: 8)
                    Text(verbatim: speedLabel)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityLabel(Text(String(localized: "Playback speed, \(speedLabel)")))
        case .saveToPhotos:
            row("Save to Photos", systemImage: "photo.badge.arrow.down", action: { save(to: .photos) })
        case .saveToFiles:
            row("Save to Files", systemImage: "folder", action: { save(to: .files) })
        case .saveChoice(let index):
            if case .save(let destination) = page {
                let choices = destination == .photos ? photoChoices : fileChoices
                if choices.indices.contains(index) {
                    let choice = choices[index]
                    // The label is a file's own name, or a kind word and a
                    // number already in the reader's language — VERBATIM,
                    // never looked up again.
                    Button {
                        onSave(choice, destination)
                    } label: {
                        Label {
                            Text(verbatim: choice.label)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } icon: {
                            Image(systemName: choice.systemImage)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                }
            }
        case .fullScreen:
            row(
                "Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right",
                action: onOpenFullScreen)
        case .edit:
            row("Edit", systemImage: "pencil", action: onEdit)
        case .copy:
            row("Copy", systemImage: "doc.on.doc", action: onCopy)
        case .addFact:
            row("Add to Family Facts", systemImage: "lightbulb", action: onAddFact)
        case .share:
            row("Share", systemImage: "square.and.arrow.up", action: onShare)
        case .safety:
            // Groups Report and Block one level down. The label is a
            // NOUN for the area rather than either verb, so neither
            // action's name is visible until it opens — the App Review
            // notes have to say where these live (docs/appstore.md).
            row("Safety", systemImage: "shield", action: { onPage(.safety) })
        case .back:
            row("Back", systemImage: "chevron.backward", action: { onPage(.main) })
        case .report:
            // Two labels, one row: the assistant's reply is reported down a
            // different endpoint to a different reader, and a row that said
            // "Report…" for both would tell somebody their family owner was
            // about to read their private thread.
            row(
                reportsAssistant ? "Report This Reply…" : "Report…",
                systemImage: "exclamationmark.bubble", action: onReport)
        case .block:
            row("Block", systemImage: "hand.raised", action: onBlock, isDestructive: true)
        case .unblock:
            row("Unblock", systemImage: "hand.raised.slash", action: onUnblock)
        }
    }

    /// One of the save rows: straight to `onSave` when there is one thing to
    /// save, the save page when there are several.
    private func save(to destination: AttachmentSaving.Destination) {
        let choices = destination == .photos ? photoChoices : fileChoices
        if choices.count == 1, let only = choices.first {
            onSave(only, destination)
        } else if choices.count > 1 {
            onPage(.save(destination))
        }
    }

    /// `LocalizedStringKey`, NOT `String`. With a `String` variable
    /// `Label(_:systemImage:)` picks the VERBATIM `StringProtocol`
    /// overload, so every row here drew English in all nine languages —
    /// invisibly, because the keys exist in the catalogue anyway, having
    /// been extracted from the Mac's native `Button("Reply")` calls. The
    /// same trap `LocationAttachmentView` records for `Text`.
    private func row(
        _ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void,
        isDestructive: Bool = false
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
    }
}

/// The floating menu for a failed bubble: Retry / Delete (the actions a
/// message without a server id can offer). The parent owns dismissal.
struct FailedMessageMenu: View {
    let onRetry: () -> Void
    let onDelete: () -> Void

    private static let rowHeight: CGFloat = 44
    private static let menuWidth: CGFloat = 220

    /// Exact rendered size — two fixed-height rows and a hairline.
    static var size: CGSize {
        CGSize(width: menuWidth, height: rowHeight * 2 + 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                onRetry()
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .frame(height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("Delete", systemImage: "trash")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .frame(height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: Self.menuWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}

#endif
