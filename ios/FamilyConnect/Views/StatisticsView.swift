//
//  StatisticsView.swift
//  FamilyConnect
//
//  What the family has actually sent (docs/protocol.md, "Family
//  statistics"). Every member sees the same numbers — it is a shared
//  curiosity, not an owner's dashboard.
//
//  Platform-free: the same screen on iOS and macOS, presented as a sheet by
//  both. Nothing here is cached — it is a page you open occasionally, and a
//  stale count would be worse than a moment's spinner.
//

import SwiftUI

struct StatisticsView: View {
    @Environment(AppSession.self) private var session
    @Environment(ChatSyncCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss

    @State private var stats: FamilyStatsDTO?
    @State private var failed = false

    var body: some View {
        Group {
            if let stats {
                content(stats)
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn't load statistics", systemImage: "chart.bar")
                } description: {
                    Text("Check your connection and try again.")
                } actions: {
                    // The copy says "try again"; this is the way to.
                    Button("Retry") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Statistics")
        .inlineNavigationTitle()
        .task { await load() }
        #if os(iOS)
        // Every other sheet in the app has one. On an iPad this is a
        // centred form sheet, and a reader with a trackpad or a keyboard
        // had nothing to click to leave it.
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        #endif
        #if os(macOS)
        // Inside the 460-wide Settings window it hangs from — a 520x560
        // sheet was wider and taller than its own window.
        .frame(width: 440, height: 500)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        // Esc closes the sheet too; Return was the only key bound.
        .onExitCommand { dismiss() }
        #endif
    }

    @ViewBuilder
    private func content(_ stats: FamilyStatsDTO) -> some View {
        Form {
            Section("The family") {
                LabeledContent("Members", value: stats.totals.members, format: .number)
                LabeledContent("Messages", value: stats.totals.messages, format: .number)
                LabeledContent("Board notes", value: stats.totals.boardNotes, format: .number)
            }

            Section("Attachments") {
                LabeledContent("Photos", value: stats.totals.attachments.photo, format: .number)
                LabeledContent("Videos", value: stats.totals.attachments.video, format: .number)
                LabeledContent("Audio", value: stats.totals.attachments.audio, format: .number)
                LabeledContent("Files", value: stats.totals.attachments.file, format: .number)
                LabeledContent("Sent", value: Self.bytes(stats.totals.attachments.bytes))
                if let stored = stats.totals.attachments.storedBytes {
                    LabeledContent("On disk", value: Self.bytes(stored))
                    let saved = stats.totals.attachments.bytes - stored
                    if saved > 0 {
                        // The gap is the point: identical bytes are kept
                        // once per family, so this is what that saved.
                        Text("\(Self.bytes(saved)) saved by storing one copy of identical files.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if stats.totals.ai.questions > 0 || stats.totals.ai.images > 0
                || stats.totals.ai.transcripts > 0 || stats.totals.ai.searches > 0 {
                Section("Assistant") {
                    LabeledContent("Questions", value: stats.totals.ai.questions, format: .number)
                    LabeledContent(
                        "Tokens",
                        value: stats.totals.ai.promptTokens + stats.totals.ai.completionTokens,
                        format: .number)
                    // Its own row, next to the tokens rather than folded
                    // into them, because it is a different bill: an image
                    // model reports no tokens at all, so a family shown
                    // only the two numbers above would see the expensive
                    // half of their assistant as free (protocol.md,
                    // "Family statistics"). Hidden at zero, which is what
                    // every server that has never drawn one reports —
                    // including every server that cannot.
                    if stats.totals.ai.images > 0 {
                        LabeledContent("Pictures", value: stats.totals.ai.images, format: .number)
                    }
                    // A third bill of its own: a speech model is paid by
                    // the length of the sound, not by tokens, so the count
                    // and the time are both shown (protocol.md, "Family
                    // statistics"). Hidden at zero, which is every server
                    // that has never been asked — and every one that can't.
                    if stats.totals.ai.transcripts > 0 {
                        LabeledContent("Recordings as text", value: stats.totals.ai.transcripts, format: .number)
                        LabeledContent(
                            "Recording time",
                            value: Self.duration(milliseconds: stats.totals.ai.transcriptDurationMS))
                    }
                    // A fourth bill: paid web searches, per search
                    // (protocol.md, "Family statistics"). Weather and
                    // Wikipedia are free and not counted. Hidden at zero,
                    // which is every server that cannot look things up.
                    if stats.totals.ai.searches > 0 {
                        LabeledContent("Web searches", value: stats.totals.ai.searches, format: .number)
                    }
                }
            }

            // A PAID family's allowance (docs/protocol.md, "Family
            // statistics", amended 2026-10-30): one row per limit the server
            // reported, and when the monthly ones start again. No section at
            // all for a free family or a server that does not charge.
            if let allowance = stats.allowance {
                Section {
                    ForEach(PaidFamilies.allowanceRows(allowance)) { row in
                        LabeledContent(row.label, value: row.value)
                    }
                } header: {
                    Text("This Month’s Allowance")
                } footer: {
                    Text(PaidFamilies.allowanceRenews(allowance))
                }
            }

            Section("Who sends what") {
                ForEach(stats.members) { member in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(member.displayName)
                                .font(.body.weight(.medium))
                            Spacer()
                            Text(member.messages, format: .number)
                                .font(.body.monospacedDigit())
                        }
                        Text(Self.summary(for: member))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// One line under a member: what they sent besides words. Internal
    /// rather than private so the counted phrases — plural forms come from
    /// the catalogue — can be pinned.
    static func summary(for member: MemberStatsDTO) -> String {
        var parts: [String] = []
        if member.attachments.count > 0 {
            parts.append(String(
                localized: "\(member.attachments.count) attachments, \(bytes(member.attachments.bytes))"))
        }
        if member.ai.questions > 0 {
            parts.append(String(localized: "\(member.ai.questions) questions to the assistant"))
        }
        if member.ai.images > 0 {
            parts.append(String(localized: "\(member.ai.images) pictures from the assistant"))
        }
        if member.ai.transcripts > 0 {
            parts.append(String(localized: "\(member.ai.transcripts) recordings as text"))
        }
        if member.ai.searches > 0 {
            parts.append(String(localized: "\(member.ai.searches) web searches"))
        }
        if parts.isEmpty { return String(localized: "Words only") }
        return parts.joined(separator: " · ")
    }

    /// `1 hr, 4 min`, in the reader's own language — the length of the
    /// recordings a speech model was paid to hear.
    static func duration(milliseconds: Int64) -> String {
        let seconds = Double(max(0, milliseconds)) / 1000
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: seconds.rounded()) ?? ""
    }

    /// `1.2 MB`, in the reader's own units and language.
    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func load() async {
        failed = false
        do {
            stats = try await coordinator.api.familyStats(family: session.apiFamilyID)
        } catch {
            failed = true
        }
    }
}
