//
//  MacSettingsView.swift
//  FamilyConnect
//
//  Settings on the Mac, in four panes (#257, m22): General, Account,
//  Family and Privacy.
//
//  THE Settings scene (FamilyConnectApp), which is what ⌘, and the App
//  menu's "Settings…" open — not the sheet this used to be. It held that
//  shape because most of what is here is account state (who you are, which
//  family, which server) rather than preferences, and a Mac keeps account
//  state in a window it can reach from anywhere; a sheet on the main window
//  was neither. The two standard doors were simply missing, and pressing ⌘,
//  in a Mac app and having nothing happen reads as a broken app.
//
//  The toolbar's gear survives the move and now calls `openSettings()`, so
//  there is still exactly ONE panel: a Settings scene is a singleton, so the
//  gear raises the window the menu item opens rather than making a second
//  copy of this view. That matters beyond tidiness — `mapPreviewsEnabled`
//  and `linkPreviewsEnabled` below are @State MIRRORS of non-observable
//  defaults, so two live copies would show each other's toggles stale.
//
//  There is no Done button any more. A window is closed the way every Mac
//  window is closed (the red button, ⌘W); a Done button that dismissed a
//  sheet is, in a window, a second Close that also steals Return.
//

#if os(macOS)

import SwiftUI

struct MacSettingsView: View {
    @Environment(AppSession.self) private var session
    @Environment(ChatSyncCoordinator.self) private var coordinator

    @State private var changingPassword = false
    @State private var editingBirthday = false
    @State private var showingStatistics = false
    @State private var confirmLogout = false
    /// Leave Family: the roster read before the dialog (who inherits is
    /// a prediction any join or leave changes), the dialog, who it went
    /// to, and why it failed — the phone's SettingsModel, in four fields.
    @State private var confirmLeave = false
    @State private var leaveRoster: [MemberDTO] = []
    @State private var leaveNextOwnerID: Int64?
    @State private var handedOverTo: String?
    @State private var leaveError: String?
    /// The roster read before the dialog, on its way.
    @State private var checkingLeave = false
    @State private var deletingAccount = false
    /// The two ways in to another family (docs/protocol.md, "Several
    /// families"), beside Leave Family as on the phone.
    @State private var showsNewFamily = false
    @State private var showsJoinAnother = false
    /// Mirrors AppSettings — defaults are not observable, so the view
    /// holds its own copy and writes through on change.
    @State private var mapPreviewsEnabled = AppSettings.mapPreviewsEnabled
    @State private var linkPreviewsEnabled = AppSettings.linkPreviewsEnabled
    /// The menu bar (#80): this Mac's, mirrored the same way — and Open at
    /// Login read back from SMAppService after every change, because macOS
    /// can refuse it or have it switched off in System Settings.
    @State private var keepsRunningInMenuBar = AppSettings.keepsRunningInMenuBar
    @State private var opensWithHotKey = AppSettings.opensWithHotKey
    @State private var hotKeyTaken = MacHotKey.shared.isTaken
    @State private var loginItem = MacLoginItem.state
    /// The Mac's own notifications (#84): the switch, and what macOS itself
    /// allows — read again whenever the app comes back to the front, since
    /// the place it is changed is System Settings.
    @State private var desktopNotifications = AppSettings.desktopNotificationsEnabled
    @State private var notificationAccess = MacNotificationAccess.unknown
    /// The assistant question, and what went wrong answering it — the
    /// phone's two fields (protocol.md, "Consenting to the assistant").
    @State private var reviewingAssistant = false
    @State private var assistantConsentError: String?
    /// Paid families — the phone's two fields (docs/protocol.md, "Paid
    /// families"): Manage Subscription, and the screen an owner renews on.
    @State private var managingSubscription = false
    @State private var renewingSubscription = false

    /// The answer to the assistant question, and the way back out of it
    /// — the phone's section, in the Mac's window (protocol.md,
    /// "Consenting to the assistant"). Absent when this server has no
    /// assistant: there is nothing to have agreed to.
    @ViewBuilder
    private var assistantConsentSection: some View {
        if AssistantConsent.isAvailable(processor: AppSettings.assistantProcessor),
            let processor = AppSettings.assistantProcessor
        {
            Section {
                if let agreed = session.assistantConsentAt {
                    LabeledContent(
                        String(localized: "Agreed"),
                        value: agreed.formatted(date: .abbreviated, time: .shortened))
                    Button("Stop Sending My Messages", role: .destructive) {
                        Task { await setAssistantConsent(false) }
                    }
                } else {
                    Button("Review and Agree…") { reviewingAssistant = true }
                }
                if let assistantConsentError {
                    Label(assistantConsentError, systemImage: "xmark.circle")
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Assistant")
            } footer: {
                if session.assistantConsentAt == nil {
                    Text("Until you agree, nothing you write is sent to \(processor) and the assistant does not answer you.")
                } else {
                    Text("What you write to the assistant is sent to \(processor). Stopping takes effect at once; what has already been sent cannot be taken back.")
                }
            }
        }
    }

    /// Write the answer through the session, which holds the server's own
    /// timestamp; a failure is shown rather than swallowed.
    private func setAssistantConsent(_ granted: Bool) async {
        do {
            try await session.setAssistantConsent(granted)
            assistantConsentError = nil
        } catch {
            assistantConsentError = String(localized: "Couldn't save your answer. Try again.")
        }
    }

    /// Who you are, at the top, with a face — the rows underneath are then
    /// only the things you can DO, which is what a settings sheet is for.
    private var identityHeader: some View {
        HStack(spacing: 12) {
            InitialsAvatar(
                title: session.currentUser?.displayName ?? "?",
                userID: session.currentUser?.id,
                avatarVersion: session.currentUser?.avatarVersion ?? 0,
                size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.currentUser?.displayName ?? "—")
                    .font(.title3.weight(.semibold))
                if let user = session.currentUser {
                    Text("@\(user.username)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if session.isOwner {
                    Text("Owner")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: Capsule())
                        .padding(.top, 2)
                }
            }
            Spacer()
        }
        .padding(16)
    }

    /// The birthday as the family sees it, or the plain fact that there
    /// isn't one.
    private var birthdayText: String {
        session.currentUser?.birthday?.formatted() ?? String(localized: "Not set")
    }

    /// "Tell me when a message arrives" (#84) — Windows' switch — and, under
    /// it, what macOS is doing with them: a Mac where the app was never
    /// allowed, or where its banners were turned to None, shows nothing at
    /// all and says nothing about why, which is how this issue was found.
    private var notificationsSection: some View {
        Section {
            Toggle("Tell me when a message arrives", isOn: $desktopNotifications)
                .onChange(of: desktopNotifications) { _, newValue in
                    AppSettings.desktopNotificationsEnabled = newValue
                    // Off is off for the server's pushes too: this Mac's
                    // device is withdrawn, and switching on registers it
                    // again — asking macOS first if it never has (PR #86).
                    Task {
                        await MacAppDelegate.registrar?.ensureRegistered()
                        notificationAccess = await MacNotificationAccess.current()
                    }
                }
            if desktopNotifications, notificationAccess.needsSystemSettings {
                Button("Open Notification Settings…") { MacNotificationAccess.openSystemSettings() }
            }
        } header: {
            Text("Notifications")
        } footer: {
            switch notificationAccess {
            case .denied:
                Text("macOS is not showing notifications for Family Connect. Allow them in System Settings, under Notifications.")
            case .noBanners:
                Text("macOS keeps Family Connect's notifications out of sight. Choose Banners or Alerts in System Settings, under Notifications.")
            case .unknown, .allowed:
                Text("When a message arrives in a chat you are not reading, a notification says who wrote — never what they wrote.")
            }
        }
        .task { notificationAccess = await MacNotificationAccess.current() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { notificationAccess = await MacNotificationAccess.current() }
        }
    }

    /// Keep running in the menu bar, open at login, and the shortcut that
    /// brings the window forward from any app (#80,
    /// docs/mac-menu-bar-2026-10-07.md) — Windows' two switches, plus the key.
    private var menuBarSection: some View {
        Section {
            Toggle("Keep Running in the Menu Bar", isOn: $keepsRunningInMenuBar)
                .onChange(of: keepsRunningInMenuBar) { _, newValue in
                    AppSettings.keepsRunningInMenuBar = newValue
                    MacMenuBar.shared.apply()
                }
            Toggle(
                "Open at Login",
                isOn: Binding(
                    get: { MenuBarRules.loginSwitchOn(loginItem) },
                    set: { on in
                        MacLoginItem.set(on)
                        loginItem = MacLoginItem.state
                    })
            )
            .disabled(!MenuBarRules.loginSwitchEnabled(loginItem))
            if loginItem == .needsApproval {
                Text("macOS is keeping this off. Turn it back on in System Settings, under Login Items.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Open Login Items…") { MacLoginItem.openSystemSettings() }
            }
            Toggle("Open with \(MacHotKey.shortcut)", isOn: $opensWithHotKey)
                .onChange(of: opensWithHotKey) { _, newValue in
                    AppSettings.opensWithHotKey = newValue
                    MacMenuBar.shared.apply()
                    hotKeyTaken = MacHotKey.shared.isTaken
                }
            if opensWithHotKey, hotKeyTaken {
                Label("Another app is using \(MacHotKey.shortcut).", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Menu Bar")
        } footer: {
            Text("When you close the window, Family Connect stays in the menu bar, so messages and calls still reach you. Quit it from its icon there. At login it opens in the menu bar, and the shortcut brings it forward from any app.")
        }
        .onAppear {
            // Changed in System Settings while this window was closed.
            loginItem = MacLoginItem.state
            hotKeyTaken = MacHotKey.shared.isTaken
        }
    }

    /// The window as a Mac's preferences window: four panes in its toolbar
    /// rather than one form of eleven sections (m22), where the two that
    /// only the Mac has — Notifications and the Menu Bar — sat near the
    /// bottom of a scroll. What each pane holds:
    ///
    /// - General: this Mac's own switches, Notifications and the Menu Bar.
    /// - Account: who you are, your birthday and password, the server, and
    ///   Log Out and Delete Account — everything about the account itself.
    /// - Family: the family on screen — its name, the doors to another,
    ///   leaving, its subscription and its statistics.
    /// - Privacy: what leaves this Mac — the assistant's two questions, and
    ///   the link and map previews — with the policy and support links.
    private var panel: some View {
        TabView {
            generalPane
                .tabItem { Label("General", systemImage: "gearshape") }
            accountPane
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
            familyPane
                .tabItem { Label("Family", systemImage: "person.3") }
            privacyPane
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
        }
    }

    private var generalPane: some View {
        Form {
            notificationsSection
            menuBarSection
        }
        .formStyle(.grouped)
    }

    /// Who you are at the top, with a face, then what you can do about it.
    private var accountPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            identityHeader
            Divider()
            Form {
                Section("Profile") {
                    // Day and month, no year — so it can be shown to the
                    // family without publishing an age (protocol.md,
                    // "Birthdays").
                    LabeledContent("Birthday", value: birthdayText)
                    Button(
                        session.currentUser?.birthday == nil
                            ? "Add Birthday…" : "Change Birthday…"
                    ) { editingBirthday = true }
                    Button("Change Password…") { changingPassword = true }
                }
                Section("Server") {
                    LabeledContent(
                        "Address",
                        value: AppSettings.serverURL?.absoluteString ?? "—")
                }
                Section {
                    Button("Log Out", role: .destructive) { confirmLogout = true }
                    // The shared sheet does the explaining (see
                    // DeleteAccountView); this is the door, next to Log
                    // Out where somebody looks for it.
                    Button("Delete Account…", role: .destructive) { deletingAccount = true }
                } footer: {
                    Text(verbatim: AppVersion.settingsLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
            }
            .formStyle(.grouped)
        }
    }

    private var familyPane: some View {
        Form {
            Section {
                LabeledContent("Name", value: session.family?.name ?? "—")
                FamilyDoorButtons(showsNewFamily: $showsNewFamily, showsJoinAnother: $showsJoinAnother)
                // Net-new on the Mac: the phone has had this since
                // its Settings existed, and a member who wanted out
                // here had no door.
                HStack {
                    Button("Leave Family", role: .destructive) {
                        Task {
                            checkingLeave = true
                            let read = await loadLeaveContext()
                            checkingLeave = false
                            if read { confirmLeave = true }
                        }
                    }
                    .disabled(checkingLeave)
                    if checkingLeave {
                        ProgressView().controlSize(.small)
                    }
                }
            } header: {
                Text("Family")
            } footer: {
                if let leaveError {
                    Label(leaveError, systemImage: "xmark.circle")
                        .foregroundStyle(.red)
                }
            }
            SubscriptionSettingsSection(
                managing: $managingSubscription, renewing: $renewingSubscription)
            Section {
                Button("Statistics…") { showingStatistics = true }
            }
        }
        .formStyle(.grouped)
    }

    private var privacyPane: some View {
        Form {
            assistantConsentSection
            AssistantLookupConsentSection { reviewingAssistant = true }
            // The Mac's only setting that changes who the app talks
            // to, so it says so plainly. Link previews are not drawn
            // here at all, so there is nothing to switch for them; a
            // map on a shared location IS drawn, and drawing one asks
            // Apple for tiles.
            Section {
                Toggle("Link Previews", isOn: $linkPreviewsEnabled)
                    .onChange(of: linkPreviewsEnabled) { _, newValue in
                        AppSettings.linkPreviewsEnabled = newValue
                    }
                Toggle("Map Previews", isOn: $mapPreviewsEnabled)
                    .onChange(of: mapPreviewsEnabled) { _, newValue in
                        AppSettings.mapPreviewsEnabled = newValue
                    }
                // Guideline 5.1.1(i) wants the policy reachable from
                // inside the app, and the Mac app is its own listing
                // with its own review — so it needs its own link.
                Link(destination: URL(string: "https://nettrash.me/appstore/familyconnect/privacy.html")!) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                Link(destination: URL(string: "https://nettrash.me/appstore/familyconnect/support.html")!) {
                    Label("Support", systemImage: "questionmark.circle")
                }
            } header: {
                Text("Privacy")
            } footer: {
                Text("Shows a preview under links in messages, and a map on a shared location. Building either asks somebody else for it — the linked website for its title and image, Apple for the map — so they see a request from this Mac. With maps off, a shared location still shows its pin and opens in Maps when you click it.")
            }
        }
        .formStyle(.grouped)
    }

    /// A fresh read of the family before the dialog names a successor:
    /// `next_owner_user_id` is a prediction any join or leave changes
    /// (docs/protocol.md, `POST /families/leave`).
    ///
    /// Answers whether it was read. A failed read used to go on to the
    /// dialog with no successor, which told an owner with a family around
    /// them that leaving deletes it (#213); now it says so and asks nothing.
    private func loadLeaveContext() async -> Bool {
        leaveError = nil
        do {
            let mine = try await coordinator.api.myFamily(family: session.apiFamilyID)
            leaveRoster = mine.members
            leaveNextOwnerID = mine.nextOwnerUserID
            return true
        } catch {
            leaveRoster = []
            leaveNextOwnerID = nil
            leaveError = String(localized: "Couldn't check the family right now. Try again.")
            return false
        }
    }

    /// Today's title with one family; the family's name with several,
    /// since leaving takes only the one on screen — the phone's rule.
    private var leaveTitle: String {
        FamilyRules.leaveTitle(familyName: session.family?.name ?? "", familyCount: session.families.count)
            ?? String(localized: "Leave the family?")
    }

    /// The phone's rule, same keys: the owner of a paid family whose
    /// subscription is still active is told it goes on renewing.
    private var keepsRenewingOnLeave: Bool {
        PaidFamilies.keepsRenewingOnLeave(
            subscriptionsEnabled: session.subscriptionsEnabled, subscription: session.subscription,
            isOwner: session.isOwner, family: session.family)
    }

    /// What leaving costs — the phone's sentences, same keys.
    private var leaveMessage: LocalizedStringKey {
        let base: LocalizedStringKey = "You'll lose access to the family chat and your direct chats. Your history returns if you rejoin."
        if session.families.count >= 2 {
            if session.isOwner, leaveNextOwnerID == nil {
                return "You're the only member left. Leaving deletes the family and everything in it."
            }
            return LocalizedStringKey(FamilyRules.leaveSeveralMessage)
        }
        guard session.isOwner else { return base }
        guard let successorID = leaveNextOwnerID,
              let successor = leaveRoster.first(where: { $0.id == successorID })?.displayName
        else {
            return "You're the only member left. Leaving deletes the family and everything in it."
        }
        return "\(successor) becomes the owner. You'll lose access to the family chat and your direct chats; your history returns if you rejoin."
    }

    private func leave() {
        leaveError = nil
        Task {
            do {
                let roster = leaveRoster
                let name = try await session.leaveFamily { id in
                    roster.first { $0.id == id }?.displayName
                }
                if let name { handedOverTo = name }
            } catch {
                leaveError = String(localized: "Couldn't leave right now. Try again.")
            }
        }
    }

    var body: some View {
        Group {
            // ⌘, is a GLOBAL shortcut: unlike the toolbar's gear, which only
            // exists once MacChatView is on screen, the App menu offers it at
            // the server-setup and sign-in screens too. Every row below reads
            // `session.currentUser` or acts on a session — "Log Out" and
            // "Delete Account…" most of all — so signed out this drew a panel
            // of em-dashes with two destructive buttons under them. Say what
            // is missing instead.
            if session.phase == .active {
                panel
            } else {
                // ONE new string, not a title and a subtitle: this app is
                // localized into nine languages and every sentence added
                // here is nine sentences somebody has to write.
                ContentUnavailableView(
                    "Sign in to see your settings.",
                    systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        // Sized for a WINDOW, not for the sheet this was. 460x530 is the
        // same pair the sheet was grown to and for the same reason — 460 is
        // the width the grouped Form's longest row needs without wrapping,
        // 530 the height that puts "Delete Account…" on screen without
        // scrolling — but it is now a STARTING size rather than the whole
        // story, which is exactly what the old frame's comment said a sheet
        // could not offer.
        //
        // What actually opens the window at it is `.defaultSize` on the
        // scene: a Settings scene ignores the ideal below and opens at the
        // system's own default, measured here as 882x444 — nearly twice as
        // wide as the Form wants and too short for its last section, which
        // is the one holding Delete Account. The ideal stays as the backstop
        // for a macOS that ever honours it instead.
        //
        // The minimum is deliberately BELOW that: at 420 high the last
        // section scrolls, and somebody who has dragged the window that
        // small has chosen to scroll. `.windowResizability(.contentMinSize)`
        // on the scene is what lets them drag it there at all.
        .frame(minWidth: 460, idealWidth: 460, minHeight: 420, idealHeight: 530)
        .background(Color.appGroupedBackground)
        // These sheets size THEMSELVES (macSheetFrame, PlatformStyle.swift).
        // A frame here would clamp the one inside and put the overflow back.
        .sheet(isPresented: $changingPassword) {
            ChangePasswordView()
        }
        .sheet(isPresented: $editingBirthday) {
            MyBirthdayView()
        }
        .sheet(isPresented: $showingStatistics) {
            StatisticsView()
        }
        .sheet(isPresented: $deletingAccount) {
            DeleteAccountView()
        }
        .sheet(isPresented: $reviewingAssistant) {
            AssistantConsentSheet(
                processor: AppSettings.assistantProcessor ?? "",
                familyHistory: session.family?.aiHistory == true,
                familyVision: session.family?.aiVision == true,
                // Settings raises this for both questions: the first for
                // somebody who has not agreed, and only the lookup one —
                // from "Review and Allow Lookups…" — for somebody who has.
                assistantAgreed: session.assistantConsentAt != nil,
                onAgree: { answer in
                    try await session.agreeToAssistant(answer)
                    assistantConsentError = nil
                    reviewingAssistant = false
                },
                onDecline: { reviewingAssistant = false })
        }
        .familyDoorSheets(showsNewFamily: $showsNewFamily, showsJoinAnother: $showsJoinAnother)
        .manageSubscriptions(isPresented: $managingSubscription)
        .sheet(isPresented: $renewingSubscription) {
            SubscriptionSheet()
        }
        .confirmationDialog(
            Text(leaveTitle),
            isPresented: $confirmLeave,
            titleVisibility: .visible
        ) {
            Button("Leave Family", role: .destructive) { leave() }
            // The phone's rule: leaving a paid family cancels nothing at Apple.
            if keepsRenewingOnLeave {
                Button("Manage Subscription") { managingSubscription = true }
            }
        } message: {
            if keepsRenewingOnLeave {
                Text(leaveMessage) + Text(verbatim: "\n\n")
                    + Text("Your App Store subscription keeps renewing after you leave. Cancel it in the App Store if you no longer need it.")
            } else {
                Text(leaveMessage)
            }
        }
        .alert(
            "Ownership passed on",
            isPresented: Binding(
                get: { handedOverTo != nil },
                set: { if !$0 { handedOverTo = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            if let name = handedOverTo {
                Text("\(name) is now the owner of the family.")
            }
        }
        .confirmationDialog(
            "Log Out?",
            isPresented: $confirmLogout,
            titleVisibility: .visible
        ) {
            Button("Log Out", role: .destructive) {
                Task { await session.logout() }
            }
        } message: {
            Text("Local messages are removed from this Mac.")
        }
    }
}

#endif
