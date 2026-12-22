//
//  PlatformStyle.swift
//  FamilyConnect
//
//  The handful of places where the same intent has two spellings.
//
//  Deliberately small. Anything genuinely different between the platforms
//  — navigation shape, the composer, tap-and-hold menus — belongs in views
//  written for that platform, not behind a shim. What is here is the
//  vocabulary a shared screen needs: system colours that exist on both
//  under different names, and one modifier that means something on iOS and
//  nothing on the Mac.
//

import SwiftUI

extension Color {
    /// The window/page background. `systemBackground` on iOS,
    /// `windowBackgroundColor` on the Mac — the same role, two names.
    static var appBackground: Color {
        #if os(iOS)
        Color(.systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// The recessed fill behind an input field or a chip.
    static var appSecondaryFill: Color {
        #if os(iOS)
        Color(.secondarySystemFill)
        #else
        Color(nsColor: .quaternaryLabelColor)
        #endif
    }

    /// A hairline between things — a card's border, a divider.
    static var appSeparator: Color {
        #if os(iOS)
        Color(.separator)
        #else
        Color(nsColor: .separatorColor)
        #endif
    }

    /// The grouped-list backdrop a settings screen sits on.
    static var appGroupedBackground: Color {
        #if os(iOS)
        Color(.systemGroupedBackground)
        #else
        Color(nsColor: .underPageBackgroundColor)
        #endif
    }
}

extension View {
    /// Text entry that must not be "helped": usernames, invite codes,
    /// server addresses. macOS has no autocapitalisation to switch off,
    /// so there the modifier is just autocorrection.
    @ViewBuilder
    func literalTextEntry(uppercased: Bool = false) -> some View {
        #if os(iOS)
        self
            .textInputAutocapitalization(uppercased ? .characters : .never)
            .autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    /// Text entry somebody writes SENTENCES in — the composer, a thread
    /// reply, a note, a list's line, a poll, a report's note (#97,
    /// docs/capitals-and-rich-markdown-2026-10-17.md, "Who already has
    /// them"). iOS's keyboard capitalises sentences by default already;
    /// this says so explicitly, so the list of prose fields is written
    /// down in the code rather than inherited from a default that could
    /// change, and matches Android's `KeyboardCapitalization.Sentences`
    /// field for field. The Mac has no keyboard capitalisation to ask for —
    /// MacCapitalKeys does it there, on the multi-line fields.
    ///
    /// Emoji as you type (#101) runs on the same fields. On the Mac this
    /// marks the field for it (MacProseFieldMark): every multi-line field
    /// is prose already, and the mark is how MacCapitalKeys tells a
    /// single-line prose field — a list's line, a poll's option — from a
    /// search or a username. On iOS it is the field's binding instead
    /// (EmojiTypingField), because a phone's keyboard sends no keys.
    @ViewBuilder
    func proseTextEntry() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.sentences)
        #else
        background(MacProseFieldMark())
        #endif
    }

    /// `navigationBarTitleDisplayMode(.inline)`, which does not exist on
    /// macOS — a Mac window title has no large/inline distinction.
    @ViewBuilder
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Hold a setup screen to a readable column, centred in the window.
    ///
    /// The screens before the chat itself — server address, log in, join a
    /// family — are the phone's, and rightly so: they are four fields and a
    /// button, and writing them twice would buy nothing. But a phone form
    /// stretched across a thousand points of Mac window is the "iPad app on
    /// a Mac" look, a label at one edge and its field at the other. Every
    /// Mac setup sheet answers this the same way, so this does too.
    ///
    /// The same holds on a big iPad, which is why this is no longer a
    /// no-op there. On a phone the window really IS the column — 460pt is
    /// wider than every iPhone, so the clamp never binds and the phone
    /// renders exactly as it always has. On a 13-inch iPad it was binding
    /// on nothing: the server-address field ran 992pt in portrait and
    /// 1344pt in landscape, roughly four times the width of the one line
    /// of help text beneath it, with the button a second full-bleed pill
    /// under it.
    ///
    /// Applied here, OUTSIDE each screen's NavigationStack, rather than
    /// inside the six screens: measured, the large title then sits inside
    /// the centred column, and the bar is transparent at rest so no chrome
    /// floats. Clamping inside the Form instead strands the title at the
    /// far left of the window, hundreds of points from the form it names.
    ///
    /// The backdrop ignores the KEYBOARD's safe area on purpose. The
    /// outer frame shrinks when a keyboard (or its shortcut bar, with a
    /// hardware keyboard) rises, and a background that stopped with it
    /// left the window's white showing either side of the column below
    /// the fields — measured on a 13-inch iPad with a keyboard attached.
    @ViewBuilder
    func setupColumn() -> some View {
        #if os(iOS)
        frame(maxWidth: 460)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Color(.systemGroupedBackground).ignoresSafeArea() }
        #else
        frame(maxWidth: 460)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.appBackground)
        #endif
    }
}

// MARK: - Shared sheets on the Mac

extension View {
    /// The form style a shared `Form` needs when it is presented as a macOS
    /// sheet. On iOS this is the identity.
    ///
    /// macOS defaults a `Form` to the **columns** style, and a columns form
    /// does not wrap to the width it is offered — it reports a width LARGER
    /// than the proposal and expects the window to grow. Measured on this
    /// app's own password sheet at a 420pt proposal: 435pt in English, 481pt
    /// in German, and at a 460pt proposal it grew to 528pt. A `.frame(width:)`
    /// then centres that oversized content inside the sheet, so it spills
    /// past BOTH edges of the window — which is what "input fields and
    /// comments crossing the border of the window" looks like from outside.
    ///
    /// `.grouped` accepts the width it is offered and wraps instead. **The
    /// fix is the style, not the number** — no width alone repairs a columns
    /// form, because the content grows with the offer.
    @ViewBuilder
    func macSheetForm() -> some View {
        #if os(macOS)
        formStyle(.grouped)
        #else
        self
        #endif
    }

    /// Fields that SCROLL once they pass `maxHeight`, and below it are
    /// exactly as tall as their content (#252, the board's note editor).
    ///
    /// A sheet takes the height its content asks for, and a `ScrollView`
    /// asks for its content's whole height, so the frame's ceiling is what
    /// makes it scroll at all. `.basedOnSize` keeps fields that fit from
    /// bouncing as if they did not.
    func scrollingFields(upTo maxHeight: CGFloat) -> some View {
        ScrollView(.vertical) { self }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxHeight)
    }

    /// The size a shared `NavigationStack { Form { … } }` needs to be a
    /// well-behaved macOS sheet. On iOS this is the identity.
    ///
    /// **A macOS sheet cannot be resized by the person using it**, so it is
    /// sized here or it is wrong for everybody, in every language. Size for
    /// the TALLEST state the sheet can reach, not the state it opens in:
    /// every one of these forms grows an error row only after a failed save,
    /// which is the likeliest moment of all in a password dialog.
    ///
    /// **The size is the sheet, and the frame is smaller than it.** SwiftUI
    /// lays a `NavigationStack`'s `.cancellationAction` and
    /// `.confirmationAction` buttons in a bar BELOW the frame it is given, so
    /// a `.frame(height: 500)` renders a 565pt sheet. That is measured, not
    /// assumed — a 440x380 probe reports `FocusGuideView frame={{0,380},{440,65}}`
    /// under a 440x380 container — and it is exactly how a 500pt constant put
    /// a 565pt Delete Account sheet inside a 530pt Settings window. So
    /// [`MacSheetSize`] holds what the SHEET measures and the action bar is
    /// subtracted here, once, where the mistake cannot be made again.
    ///
    /// **The title is NOT set here.** A `NavigationStack` in a macOS sheet
    /// does render its own bar and its own `.navigationTitle` — measured:
    /// removing `.navigationTitle` from the probe removes a 47.5pt
    /// `_NSGraphicsView` from the tree and the title with it. An earlier
    /// version of this helper added a `safeAreaInset` headline in the belief
    /// that it did not, and drew every title twice. `ReportSheet` is the
    /// in-tree shape that gets this right and always did.
    ///
    /// Apply this OUTSIDE the `NavigationStack`, and `macSheetForm()` on the
    /// `Form` inside it. Nothing may re-frame the result at the call site: an
    /// outer `.frame(width:)` clamps this one, and the overflow survives a fix
    /// that looks applied.
    @ViewBuilder
    func macSheetFrame(_ size: CGSize) -> some View {
        #if os(macOS)
        frame(width: size.width, height: size.height - MacSheetSize.actionBar)
        #else
        self
        #endif
    }
}

/// Every shared sheet's size, in one table — the size of the SHEET, as it is
/// drawn.
///
/// They are gathered here rather than left as five pairs of numbers in five
/// files because the constraint that decides them is not local: a macOS sheet
/// cannot be resized by the person using it, and it must also fit inside the
/// window it hangs from. `StatisticsView` records what happens otherwise — a
/// 520x560 sheet inside the 460-wide Settings window was wider and taller than
/// its own window.
///
/// **These are rendered sizes, not frames.** `macSheetFrame` subtracts
/// ``actionBar`` before framing, because a `NavigationStack`'s Cancel/confirm
/// buttons are laid out BELOW the frame it is given. Getting that backwards is
/// how a 500pt constant first shipped a 565pt sheet into a 530pt window.
///
/// The two parents, and therefore the two ceilings — measured against each
/// window's MINIMUM rather than the size it opens at, because a person may drag
/// Settings down to its minimum and a sheet cannot shrink with it:
///
/// - **Settings** is pinned `minWidth 460 / minHeight 420` and opens at 460x530
///   (`MacSettingsView`, `FamilyConnectApp`), so its sheets fit inside 460x420.
/// - **MacFamilyView** is a window that can be made no smaller than 520x520
///   (``familyWindow``, #137 m13), so the two sheets the roster opens have
///   more room.
///
/// Widths are chosen against MEASURED grouped intrinsic widths across the nine
/// shipped languages: zh-Hans 279, sr-Latn 351, en 389, sr 399, fr 405, ja 409,
/// de 425, es 450, ru 476. Russian and Spanish wrap a footer line at these
/// numbers, which costs a line of height and nothing else; widening past the
/// parent window to avoid that would cost the whole dialog.
///
/// Heights are for the TALLEST state each sheet can reach, not the one it opens
/// in — every one of these forms grows an error row only after a failed save,
/// and that is the likeliest moment of all in a password dialog. Where a form
/// still will not fit, it SCROLLS, which is the right failure: a sheet that
/// overhangs its parent window has no graceful one.
enum MacSheetSize {
    /// The bar `NavigationStack` lays out below a sized sheet's frame for the
    /// toolbar's `.cancellationAction` and `.confirmationAction` buttons.
    ///
    /// Measured, not assumed: a 440x380 probe of this exact shape reports
    /// `FocusGuideView frame={{0,380},{440,65}}` beneath a 440x380 container.
    /// Subtracted in one place so every number below can mean the thing a
    /// person actually sees.
    static let actionBar: CGFloat = 65

    /// Settings ▸ Change Password.
    static let changePassword = CGSize(width: 440, height: 415)
    /// Settings ▸ Birthday.
    static let myBirthday = CGSize(width: 440, height: 415)
    /// Settings ▸ Delete Account — four paragraphs of consequences before the
    /// password field, so this is the one that genuinely scrolls. It is held to
    /// the same ceiling as its neighbours rather than given the room it would
    /// like: scrolling costs less than overhanging.
    static let deleteAccount = CGSize(width: 440, height: 415)
    /// The roster's Reset Password — its footer is a whole paragraph carrying
    /// a member's display name.
    static let resetPassword = CGSize(width: 460, height: 460)
    /// The roster's Birthday — its section header carries a display name.
    static let memberBirthday = CGSize(width: 460, height: 440)

    /// New Group (#107) — a name field over the family's members, ticked.
    /// Hangs from the main window, whose thread alone is at least 420pt
    /// wide beside a 240pt sidebar, so it has the Family window's room.
    static let newGroup = CGSize(width: 440, height: 520)
    /// File ▸ New Chat (#137 m8) — the phone's picker: New Group over the
    /// family's members. The main window's, with New Group's room.
    static let newChat = CGSize(width: 440, height: 520)
    /// Group Info (#107) — the members with the admin's controls, and the
    /// rename / add / leave / delete rows under them. Also opened from a
    /// conversation's own window; its list scrolls when that is short.
    static let groupInfo = CGSize(width: 440, height: 520)

    /// The subscription screen (docs/protocol.md, "Paid families") — Apple's
    /// store view over what a family gets. Opened from Settings ▸ Renew as
    /// well as from the main window, so it is held to the Settings window's
    /// ceiling like its neighbours, and scrolls.
    static let subscription = CGSize(width: 440, height: 415)

    /// What each sheet's parent offers at its SMALLEST, which is the size the
    /// sheet actually has to fit: Settings and the Family window are both
    /// resizable down to these, and MacFamilyView takes its minimum from here.
    static let settingsWindow = CGSize(width: 460, height: 420)
    static let familyWindow = CGSize(width: 520, height: 520)

    /// The thread sheet's frame (#137 m14) at its smallest — the fixed frame
    /// it had. Like every NavigationStack sheet here, its Done bar is drawn
    /// ``actionBar`` below the frame.
    static let leastThread = CGSize(width: 520, height: 600)
    /// Wider than this and a line of a reply is too long to read.
    static let widestThread: CGFloat = 900
    /// What the thread sheet leaves of its window: the window's edges stay
    /// in sight around it, so it reads as hanging from that window.
    static let threadMargin = CGSize(width: 80, height: 40)

    /// The thread sheet's FRAME inside a conversation of `container` size;
    /// with its Done bar, the sheet as drawn leaves ``threadMargin`` of the
    /// conversation in sight.
    ///
    /// A sheet cannot be resized by the person using it (measured again for
    /// #137 on macOS 27.2: not with a flexible frame, not with
    /// `presentationSizing`), so the thread takes its size from the window it
    /// hangs from — a thread opened in a big window is a big sheet, and one
    /// opened in a small window is no smaller than it always was. It stays a
    /// sheet rather than a window of its own because it is that
    /// conversation's: its composer, its presence, its reads.
    static func thread(in container: CGSize) -> CGSize {
        CGSize(
            width: max(leastThread.width, min(container.width - threadMargin.width, widestThread)),
            height: max(leastThread.height, container.height - threadMargin.height - actionBar))
    }

    /// The board's note editor (#252): what stays OUTSIDE its scrolling
    /// fields, at its tallest. That is the title, a failed save's line
    /// (wrapped at 320pt) and Save/Cancel, with the spacing and the padding.
    /// A probe of the same parts without the failure line measures 96pt.
    static let noteEditorChrome: CGFloat = 160
    /// What the note editor leaves of its board window.
    static let noteEditorMargin: CGFloat = 40
    /// The least the note editor's fields scroll in, however small the board
    /// window: room for the text and a few lines of a list. The board window
    /// at its smallest (480x360) would leave less than this, too little to
    /// write in.
    static let leastNoteFields: CGFloat = 240

    /// How tall the note editor's fields may grow before they SCROLL, in a
    /// board window of `container` size.
    ///
    /// Without a ceiling the editor was as tall as what it held, and a list
    /// of twenty lines (the most a list takes) came to roughly 1,100pt by
    /// the audit's count, past the bottom of a laptop's screen with Save
    /// under it (#137 audit, m18).
    /// Like the thread, it takes its size from the window it hangs from.
    static func noteFields(in container: CGSize) -> CGFloat {
        max(leastNoteFields, container.height - noteEditorMargin - noteEditorChrome)
    }
}
