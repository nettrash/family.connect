//
//  AuthView.swift
//  FamilyConnect
//
//  Login/Register on one screen behind a segmented picker — a family app
//  has exactly two entry stories ("I have an account here" / "I'm new")
//  and a segmented switch keeps both visible instead of hiding one behind
//  a link. Errors surface inline under the fields, mapped from the
//  server's stable machine codes (protocol.md §Error shape) so the copy
//  can be specific: `username_taken` → "That username is taken",
//  401 on login → wrong credentials, `validation` on Register → the
//  rules the footer states. The server's own message is English and
//  goes only to the log.
//

import Observation
import os
import SwiftUI

@MainActor @Observable
final class AuthModel {
    enum Mode: String, CaseIterable, Identifiable {
        case login
        case register
        var id: String { rawValue }

        /// The segment's text. Not the raw value: `Text(mode.rawValue)`
        /// is Text(String), which is verbatim, and the picker was the one
        /// English thing on a translated screen.
        var title: String {
            switch self {
            case .login: String(localized: "Log In")
            case .register: String(localized: "Register")
            }
        }
    }

    var mode: Mode = .login
    var username = ""
    var displayName = ""
    var password = ""
    var isWorking = false
    var errorText: String?

    var canSubmit: Bool {
        guard !isWorking else { return false }
        let user = username.trimmingCharacters(in: .whitespaces)
        switch mode {
        case .login:
            return !user.isEmpty && !password.isEmpty
        case .register:
            // Server rules: username 3–32 [a-zA-Z0-9_.], password ≥ 8,
            // display name 1–64. Enforced server-side; we only gate on
            // non-emptiness so the server's message stays authoritative.
            return !user.isEmpty && !password.isEmpty
                && !displayName.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }
}

struct AuthView: View {
    @Environment(AppSession.self) private var session
    @State private var model = AuthModel()

    private enum Field: Hashable {
        case username, displayName, password
    }
    /// Return walks the fields and the last one submits — a form that
    /// ignored the Return key on an iPad with a keyboard, and on the Mac,
    /// made everyone reach for the pointer between every field.
    @FocusState private var focus: Field?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mode", selection: Bindable(model).mode) {
                        ForEach(AuthModel.Mode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    // The two segments are the whole control; a Mac form
                    // drew "Mode:" beside them (m23). VoiceOver keeps it.
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                }

                Section {
                    TextField("Username", text: Bindable(model).username)
                        .textContentType(.username)
                        .literalTextEntry()
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focus = model.mode == .register ? .displayName : .password }
                    if model.mode == .register {
                        TextField("Display name", text: Bindable(model).displayName)
                            .textContentType(.name)
                            .focused($focus, equals: .displayName)
                            .submitLabel(.next)
                            .onSubmit { focus = .password }
                    }
                    SecureField("Password", text: Bindable(model).password)
                        .textContentType(model.mode == .register ? .newPassword : .password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { if model.canSubmit { submit() } }
                } footer: {
                    if let error = model.errorText {
                        Label(error, systemImage: "xmark.circle")
                            .foregroundStyle(.red)
                    } else if model.mode == .register {
                        Text("Usernames are 3–32 letters, digits, dots or underscores. Passwords need at least 8 characters.")
                    }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        Group {
                            if model.isWorking {
                                HStack {
                                    ProgressView()
                                        .tint(.white)
                                    Text(model.mode == .login ? "Logging in…" : "Creating account…")
                                }
                            } else {
                                Text(model.mode == .login ? "Log In" : "Create Account")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .primaryFormButton()
                    .disabled(!model.canSubmit)
                }

                Section {
                    Button("Change Server…") {
                        session.requestServerChange()
                    }
                    .font(.footnote)
                } footer: {
                    if let server = AppSettings.serverURL {
                        Text("Connected to \(server.absoluteString)")
                    }
                }
            }
            .navigationTitle(model.mode == .login ? "Welcome Back" : "Join the Family")
            .onAppear { focusFirstField() }
        }
    }

    /// On the Mac the first field takes focus as the form appears — a
    /// keyboard is the only way in. Not on iOS, an iPad included: with no
    /// keyboard attached that raises the software keyboard over a screen
    /// somebody may only want to read, and there is no reliable way to
    /// tell a Magic Keyboard is present. Return still walks the fields
    /// once the reader has tapped into one.
    private func focusFirstField() {
        #if os(macOS)
        focus = .username
        #endif
    }

    private func submit() {
        model.errorText = nil
        model.isWorking = true
        let username = model.username.trimmingCharacters(in: .whitespaces)
        let displayName = model.displayName.trimmingCharacters(in: .whitespaces)
        let password = model.password
        let isLogin = model.mode == .login
        Task {
            defer { model.isWorking = false }
            do {
                if isLogin {
                    try await session.login(username: username, password: password)
                } else {
                    try await session.register(username: username, displayName: displayName, password: password)
                }
            } catch {
                model.errorText = Self.describe(error, isLogin: isLogin)
            }
        }
    }

    /// Map API errors to inline copy, keyed on the machine codes. Every
    /// sentence goes through the catalog: these are Strings on their way
    /// to a Label, and a String literal is not localized by itself.
    static func describe(_ error: Error, isLogin: Bool) -> String {
        switch error {
        case APIError.unauthorized:
            return isLogin
                ? String(localized: "Wrong username or password.")
                : String(localized: "The server rejected the request. Try again.")
        case APIError.conflict(let code, let message):
            if code == "username_taken" { return String(localized: "That username is taken.") }
            // The server's sentence names the rule, but in English, and
            // this screen is translated. Only Register has rules to break;
            // the footer already says them in the reader's language.
            AppLog.api.info("Sign-in refused: \(code ?? "-", privacy: .public): \(message ?? "-")")
            if !isLogin && code == "validation" {
                return String(localized: "Usernames are 3–32 letters, digits, dots or underscores. Passwords need at least 8 characters.")
            }
            return String(localized: "The server rejected the request.")
        case APIError.transport:
            return String(localized: "Can't reach the server. Check your connection.")
        case APIError.server:
            return String(localized: "The server had a problem. Try again in a moment.")
        default:
            return String(localized: "Something went wrong. Try again.")
        }
    }
}
