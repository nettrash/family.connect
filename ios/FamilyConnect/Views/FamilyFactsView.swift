//
//  FamilyFactsView.swift
//  FamilyConnect
//
//  The facts the family saved for its assistant to know (docs/protocol.md,
//  "The family's own assistant", #166): the list, a way to add one and a
//  way to take one out.
//
//  Nothing is trained. The server keeps these, and with each question it
//  sends the five closest to that question as background — only while the
//  owner's "Use the family's facts" is on. Off, they are kept and none is
//  sent, which the screen says in one line above the list.
//
//  THE RULES (`FamilyFacts`): every member READS the list; the owner adds,
//  or everyone while the family lets every member add; whoever added a fact
//  removes it, and the owner removes any, or all of them at once.
//
//  Facts take no frame and no sequence, so nothing here is stored: the list
//  is read again every time the screen opens, and after every change.
//
//  Shared by both platforms. The phone pushes it from the Family screen;
//  the Mac raises it as a sheet from the Family window, with its Add in
//  the content and a visible Remove on each row it may remove (#167).
//

import SwiftData
import SwiftUI

struct FamilyFactsView: View {
    @Environment(ChatSyncCoordinator.self) private var coordinator
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    @Query private var members: [MemberEntity]

    @State private var facts: [AssistantFactDTO] = []
    @State private var loaded = false
    /// The last read failed: the notice says so, and the list must not
    /// then claim there are no facts (#211).
    @State private var loadFailed = false
    @State private var busy = false
    /// A one-line answer to something that could not be done.
    @State private var notice: String?
    @State private var adding: FamilyFactDraft?
    /// The fact somebody asked to remove, while the question is up.
    @State private var removing: AssistantFactDTO?
    @State private var confirmRemove = false
    @State private var confirmRemoveAll = false

    private var family: FamilyDTO? { session.family }

    private var mayAdd: Bool {
        FamilyFacts.mayAdd(
            serverFacts: AppSettings.assistantFacts,
            isOwner: session.isOwner,
            editors: family?.aiFactsEditors ?? "owner")
    }

    private var names: [Int64: String] {
        Dictionary(
            members.map { ($0.userID, $0.resolvedDisplayName) },
            uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        List {
            // A Mac sheet's bar holds its closing action and little else, so
            // the way IN sits in the content there, as the stickers' does; a
            // phone's navigation bar has the corner for it.
            #if os(macOS)
            if mayAdd {
                HStack {
                    Spacer()
                    Button {
                        startAdding()
                    } label: {
                        Label("Add a Fact", systemImage: "plus")
                    }
                    .disabled(busy)
                }
            }
            #endif
            if let notice {
                Section {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .accessibilityElement(children: .combine)
                }
            }
            // Kept but not sent: said above the list, where it is read
            // before the facts rather than instead of them.
            if family?.aiFacts == false {
                Section {
                    Label(offNote, systemImage: "pause.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if !loaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else if facts.isEmpty, loadFailed {
                // Under the notice that says what failed: the way to try
                // again, on the Mac too, which has no pull to refresh.
                Button("Retry") { Task { await load() } }
            } else if facts.isEmpty {
                ContentUnavailableView(
                    "No facts yet",
                    systemImage: "lightbulb",
                    description: Text(mayAdd ? emptyForAdders : emptyForReaders))
            } else {
                Section {
                    ForEach(facts) { fact in row(fact) }
                } footer: {
                    Text(explanation)
                }
            }
            if FamilyFacts.mayRemoveAll(isOwner: session.isOwner, count: facts.count) {
                Section {
                    Button("Remove All Facts…", role: .destructive) {
                        confirmRemoveAll = true
                    }
                    .disabled(busy)
                }
            }
        }
        .navigationTitle("Family Facts")
        .inlineNavigationTitle()
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            #else
            if mayAdd {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        startAdding()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(busy)
                    .accessibilityLabel("Add a Fact")
                }
            }
            #endif
        }
        .overlay {
            if busy || !loaded { ProgressView() }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $adding) { draft in
            FamilyFactAddSheet(draft: draft) { fact in
                facts.append(fact)
                // Read again behind it: somebody else may have added or
                // removed one meanwhile, and nothing else would say so.
                Task { await load() }
            }
        }
        .confirmationDialog(
            "Remove this fact?",
            isPresented: $confirmRemove,
            titleVisibility: .visible,
            presenting: removing
        ) { fact in
            Button("Remove", role: .destructive) { remove(fact) }
        } message: { _ in
            Text("The assistant will no longer know it.")
        }
        .confirmationDialog(
            "Remove all of the family's facts?",
            isPresented: $confirmRemoveAll,
            titleVisibility: .visible
        ) {
            Button("Remove All Facts", role: .destructive) { removeAll() }
        } message: {
            Text("The assistant will no longer know any of them. This can't be undone.")
        }
        #if os(macOS)
        .frame(width: 520, height: 520)
        #endif
    }

    // MARK: - Rows

    private func row(_ fact: AssistantFactDTO) -> some View {
        let removable = FamilyFacts.mayRemove(
            addedBy: fact.addedBy,
            currentUserID: coordinator.currentUserID,
            isOwner: session.isOwner)
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: fact.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: byline(fact))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // A visible control on the Mac as well as the context menu: a
            // swipe needs a trackpad, and a right click is not something a
            // screen reader's user is told exists (StickerPackView).
            #if os(macOS)
            if removable {
                Spacer(minLength: 0)
                Button {
                    askToRemove(fact)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                .help(Text("Remove"))
                .accessibilityLabel("Remove")
            }
            #endif
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if removable {
                Button("Remove", role: .destructive) { askToRemove(fact) }
            }
        }
        .contextMenu {
            if removable {
                Button("Remove", role: .destructive) { askToRemove(fact) }
            }
        }
    }

    /// "Added by Anna · 12 Dec 2026".
    private func byline(_ fact: AssistantFactDTO) -> String {
        let who = FamilyFacts.addedByLine(
            addedBy: fact.addedBy, currentUserID: coordinator.currentUserID, names: names)
        guard let when = fact.createdAt else { return who }
        return who + " · " + when.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: - The sentences

    private var offNote: String {
        session.isOwner
            ? String(localized: "These facts are kept, but the assistant isn't using them until you turn on Use the family's facts.")
            : String(localized: "These facts are kept, but the assistant isn't using them until the family owner turns on Use the family's facts.")
    }

    private var emptyForAdders: String {
        String(localized: "Add things the assistant should know about your family — names, birthdays, allergies, house rules.")
    }

    private var emptyForReaders: String {
        String(localized: "Nobody has saved anything for the assistant to know yet.")
    }

    /// What is sent, and who can read them — the two facts a member adding
    /// one ought to know.
    private var explanation: String {
        String(localized: "With each question, the assistant is sent the few facts closest to it. Everyone in the family can read these facts, and the assistant may repeat any of them to anyone in the family.")
    }

    // MARK: - Reading and removing

    private func load() async {
        do {
            facts = try await coordinator.api.assistantFacts(family: session.apiFamilyID)
            loadFailed = false
            if notice == FamilyFactsView.loadFailure { notice = nil }
        } catch APIError.unauthorized {
            session.handleUnauthorized()
        } catch {
            loadFailed = true
            if case .message(let text) = FamilyFacts.failure(error, action: .load) {
                notice = text
            }
        }
        loaded = true
    }

    private static var loadFailure: String {
        String(localized: "Couldn't load the family's facts.")
    }

    private func startAdding() {
        notice = nil
        adding = FamilyFactDraft(text: "", wasCut: false)
    }

    private func askToRemove(_ fact: AssistantFactDTO) {
        removing = fact
        confirmRemove = true
    }

    private func remove(_ fact: AssistantFactDTO) {
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await coordinator.api.removeAssistantFact(id: fact.id, family: session.apiFamilyID)
                facts.removeAll { $0.id == fact.id }
            } catch APIError.unauthorized {
                session.handleUnauthorized()
                return
            } catch {
                switch FamilyFacts.failure(error, action: .remove) {
                case .alreadyGone, .consentRequired:
                    break
                case .message(let text):
                    notice = text
                }
            }
            await load()
        }
    }

    private func removeAll() {
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await coordinator.api.removeAllAssistantFacts(family: session.apiFamilyID)
                facts = []
            } catch APIError.unauthorized {
                session.handleUnauthorized()
                return
            } catch {
                if case .message(let text) = FamilyFacts.failure(error, action: .removeAll) {
                    notice = text
                }
            }
            await load()
        }
    }
}

/// A fact being written, and where its text came from.
struct FamilyFactDraft: Identifiable {
    let id = UUID()
    let text: String
    /// The text came from a message too long for one fact, and was cut.
    let wasCut: Bool

    /// From a message's "Add to Family Facts".
    init(message body: String) {
        let prefill = FamilyFacts.prefill(from: body)
        text = prefill.text
        wasCut = prefill.wasCut
    }

    init(text: String, wasCut: Bool) {
        self.text = text
        self.wasCut = wasCut
    }
}

/// Write one fact and add it. Raised from the facts screen, and from a
/// message's menu with the message's text in it. Asks for the assistant
/// consent first when the member has not given it: a fact is their words,
/// going to the model.
struct FamilyFactAddSheet: View {
    let draft: FamilyFactDraft
    var onAdded: (AssistantFactDTO) -> Void = { _ in }

    @Environment(ChatSyncCoordinator.self) private var coordinator
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var saving = false
    @State private var errorText: String?
    @State private var showsConsent = false
    @FocusState private var focused: Bool

    init(draft: FamilyFactDraft, onAdded: @escaping (AssistantFactDTO) -> Void = { _ in }) {
        self.draft = draft
        self.onAdded = onAdded
        _text = State(initialValue: draft.text)
    }

    private var check: FamilyFacts.Check {
        FamilyFacts.check(text, limit: FamilyFacts.maxFactCharacters)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // A prompt, with the label hidden: a Mac form would
                    // otherwise set the title in a column beside the field.
                    TextField(
                        text: $text,
                        prompt: Text("Something the assistant should know"),
                        axis: .vertical
                    ) {
                        Text("Something the assistant should know")
                    }
                    .labelsHidden()
                    .lineLimit(4...12)
                    .focused($focused)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        CharacterCounter(text: text, limit: FamilyFacts.maxFactCharacters)
                        if draft.wasCut {
                            Text("The message was cut to 500 characters, the most one fact can hold.")
                        }
                        switch check {
                        case .tooLong:
                            Text("A fact can be at most 500 characters.")
                                .foregroundStyle(.red)
                        case .controlCharacter:
                            Text("This text has a character in it that can't be saved.")
                                .foregroundStyle(.red)
                        case .empty, .fits:
                            EmptyView()
                        }
                        Text("Everyone in the family can read it, and the assistant may repeat it to anyone in the family.")
                    }
                }
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add a Fact")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add() }
                        .disabled(saving || !FamilyFacts.canAdd(text))
                }
            }
            .overlay {
                if saving { ProgressView() }
            }
            .sheet(isPresented: $showsConsent) {
                AssistantConsentSheet(
                    processor: AppSettings.assistantProcessor ?? "",
                    familyHistory: session.family?.aiHistory == true,
                    familyVision: session.family?.aiVision == true,
                    onAgree: { answer in
                        try await session.agreeToAssistant(answer)
                        showsConsent = false
                        add()
                    },
                    onDecline: {
                        // "Not now" leaves the fact as it was written.
                        showsConsent = false
                    })
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 380)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { focused = true }
    }

    private func add() {
        guard FamilyFacts.canAdd(text), !saving else { return }
        // Asked BEFORE the words go anywhere, as the composer asks before
        // a message to the assistant; the server's refusal below is the
        // backstop for a consent withdrawn on another device.
        if AssistantConsent.isAvailable(processor: AppSettings.assistantProcessor),
           session.assistantConsentAt == nil {
            showsConsent = true
            return
        }
        saving = true
        errorText = nil
        let words = FamilyFacts.normalize(text)
        Task {
            defer { saving = false }
            do {
                let fact = try await coordinator.api.addAssistantFact(words, family: session.apiFamilyID)
                onAdded(fact)
                dismiss()
            } catch APIError.unauthorized {
                session.handleUnauthorized()
            } catch {
                switch FamilyFacts.failure(error, action: .add) {
                case .consentRequired:
                    if AssistantConsent.isAvailable(processor: AppSettings.assistantProcessor) {
                        showsConsent = true
                    } else {
                        errorText = String(localized: "The server refused it.")
                    }
                case .alreadyGone:
                    errorText = String(localized: "The server refused it.")
                case .message(let sentence):
                    errorText = sentence
                }
            }
        }
    }
}

/// "123 / 500" under a field, red once over — the server's count, so the
/// number turns red exactly where the server would refuse.
struct CharacterCounter: View {
    let text: String
    let limit: Int

    var body: some View {
        let count = FamilyFacts.length(FamilyFacts.normalize(text))
        Text(verbatim: "\(count) / \(limit)")
            .monospacedDigit()
            .foregroundStyle(count > limit ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .accessibilityLabel(Text("Characters: \(count) of \(limit)"))
    }
}
