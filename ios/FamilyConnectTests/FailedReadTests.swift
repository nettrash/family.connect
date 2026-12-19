//
//  FailedReadTests.swift
//  FamilyConnectTests
//
//  #213, the Mac's first round of #137: a read that failed must not be
//  taken for an answer.
//
//  Two places did exactly that. Leave Family read the roster to name who
//  would inherit, and a failed read left no successor — which the dialog
//  says as "You're the only member left. Leaving deletes the family". And
//  the photo viewer asked the store for a picture, got nil, and could not
//  tell "still on its way" from "the server deleted it", so it spun forever.
//

import Foundation
import Testing
@testable import FamilyConnect

@MainActor
@Suite("A picture the server no longer has (#213)")
struct AttachmentGoneTests {

    private func makeStore(host: String) -> AttachmentStore {
        let api = APIClient(serverURL: URL(string: "https://\(host)"), session: StubURLProtocol.makeSession())
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("attachment-gone-\(UUID().uuidString)")
        return AttachmentStore(api: api, directory: directory)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("both sizes answered 404: gone, and the viewer can say so")
    func bothSizesMissingIsGone() async {
        let host = "attachment-gone-404.test"
        StubURLProtocol.register(host: host) { _ in .empty(404) }
        defer { StubURLProtocol.unregister(host: host) }
        let store = makeStore(host: host)

        // What the viewer asks: the full picture, then the preview.
        #expect(store.image(id: 5, preview: false) == nil)
        #expect(store.image(id: 5, preview: true) == nil)
        #expect(!store.isGone(id: 5), "nothing has answered yet: that is loading, not gone")

        await waitUntil { store.isGone(id: 5) }
        #expect(store.isGone(id: 5))
    }

    @Test("only the preview missing is not gone: the full picture may still come")
    func previewMissingAloneIsNotGone() async {
        let host = "attachment-gone-preview.test"
        StubURLProtocol.register(host: host) { _ in .empty(404) }
        defer { StubURLProtocol.unregister(host: host) }
        let store = makeStore(host: host)

        let before = store.generation
        #expect(store.image(id: 6, preview: true) == nil)
        await waitUntil { store.generation != before }

        #expect(!store.isGone(id: 6))
    }

    @Test("a server that couldn't be reached is not a deleted picture")
    func transportFailureIsNotGone() async {
        let host = "attachment-gone-offline.test"
        StubURLProtocol.register(host: host) { _ in .failure(URLError(.notConnectedToInternet)) }
        defer { StubURLProtocol.unregister(host: host) }
        let store = makeStore(host: host)

        _ = store.image(id: 7, preview: false)
        _ = store.image(id: 7, preview: true)
        await waitUntil {
            !store.isFetching(id: 7, preview: false) && !store.isFetching(id: 7, preview: true)
        }

        #expect(!store.isGone(id: 7))
    }
}

#if os(iOS)
@MainActor
@Suite("Leave Family after a failed read (#213)")
struct LeaveFamilyReadTests {

    @Test("a roster that couldn't be read says so, and does not ask")
    func failedReadDoesNotAsk() async {
        let host = "leave-read-offline.test"
        StubURLProtocol.register(host: host) { _ in .failure(URLError(.notConnectedToInternet)) }
        defer { StubURLProtocol.unregister(host: host) }
        let api = APIClient(serverURL: URL(string: "https://\(host)"), session: StubURLProtocol.makeSession())
        let model = SettingsModel()

        await model.prepareLeave(api: api, familyID: nil)

        // The dialog would have read the nil successor as "you're the only
        // member left" to an owner with a family around them.
        #expect(!model.confirmLeave)
        #expect(model.errorText == String(localized: "Couldn't check the family right now. Try again."))
    }

    @Test("a roster that was read asks, naming who inherits")
    func readAsks() async {
        let host = "leave-read.test"
        StubURLProtocol.register(host: host) { request in
            guard request.url.path() == "/api/v1/families/mine" else { return .empty(404) }
            return .json(200, """
            {"family": {"id": 3, "name": "The Smiths", "join_policy": "open",
                        "created_at": "2026-08-19T17:00:00Z"},
             "members": [{"id": 7, "username": "anna", "display_name": "Anna", "role": "owner"},
                         {"id": 9, "username": "ben", "display_name": "Ben", "role": "member"}],
             "next_owner_user_id": 9}
            """)
        }
        defer { StubURLProtocol.unregister(host: host) }
        let api = APIClient(serverURL: URL(string: "https://\(host)"), session: StubURLProtocol.makeSession())
        let model = SettingsModel()
        model.errorText = "left over"

        await model.prepareLeave(api: api, familyID: nil)

        #expect(model.confirmLeave)
        #expect(model.errorText == nil)
        #expect(model.nextOwnerUserID == 9)
    }
}
#endif
